#!/usr/bin/env python3
"""Answer check: the same 66 questions with known answers, at temperature 0, against one server.

Usage: quality_probe.py --base http://127.0.0.1:8000 --label stock --runs 2 --out FILE.json
       quality_probe.py --compare A.json B.json ...      (accuracy per run, agreement between runs, differences)

The questions are generated from a fixed seed, so every server gets exactly the same ones:
arithmetic, weekdays, letter counts, sorting, facts, word problems, and tool calls (tool_choice auto).
Thinking stays at the server's default. Only the server at --base is contacted. Standard library only.
"""
import argparse, concurrent.futures as cf, datetime, json, random, re, sys, time, urllib.request

WEEKDAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
FACTS = [("What is the chemical symbol of tungsten? Reply with the symbol only.", "w"),
         ("What is the capital of Australia? Reply with the city name only.", "canberra"),
         ("How many sides does a dodecagon have? Reply with the number only.", "12"),
         ("Which planet is the fifth from the Sun? Reply with its English name only.", "jupiter"),
         ("In which year did the Berlin Wall fall? Reply with the year only.", "1989"),
         ("What is the square root of 1764? Reply with the number only.", "42"),
         ("What is the boiling point of water at sea level in degrees Fahrenheit? Reply with the number only.", "212"),
         ("Who wrote 'Faust' (both parts)? Reply with the author's surname only.", "goethe"),
         ("What is the binary representation of the decimal number 45? Reply with the binary digits only.", "101101"),
         ("What is the smallest prime number greater than 100? Reply with the number only.", "101")]
NAMES = ["Alice Brandt", "Jonas Weber", "Mira Okafor", "Lena Hoffmann", "Tariq Aziz", "Sofia Rossi", "Paul Schmidt",
         "Yuki Tanaka"]
TOOL = {"type": "function", "function": {
    "name": "book_meeting", "description": "Book a meeting in the calendar.",
    "parameters": {"type": "object", "properties": {
        "person": {"type": "string", "description": "Full name of the other person"},
        "date": {"type": "string", "description": "Date as YYYY-MM-DD"},
        "start": {"type": "string", "description": "Start time as HH:MM, 24-hour clock"},
        "minutes": {"type": "integer", "description": "Length in minutes"}},
        "required": ["person", "date", "start", "minutes"]}}}


def tasks():
    rng = random.Random(20261122)
    out = []
    for i in range(16):
        a, b, c, d = rng.randint(100, 9999), rng.randint(11, 999), rng.randint(1000, 99999), rng.randint(1, 999)
        out.append({"id": f"arith-{i:02d}", "kind": "arithmetic", "check": "int", "expected": a * b - c + d,
                    "prompt": f"Compute {a} * {b} - {c} + {d}. Reply with the final integer only, no words."})
    for i in range(10):
        day = datetime.date(1900, 1, 1) + datetime.timedelta(days=rng.randint(0, 73000))
        out.append({"id": f"weekday-{i:02d}", "kind": "weekday", "check": "weekday",
                    "expected": WEEKDAYS[day.weekday()],
                    "prompt": f"On which day of the week does {day.day} {day.strftime('%B')} {day.year} fall? "
                              "Reply with the English weekday name only."})
    for i in range(8):
        s = "".join(rng.choice("abcdrst") for _ in range(24))
        out.append({"id": f"letters-{i:02d}", "kind": "letter count", "check": "int", "expected": s.count("r"),
                    "prompt": f"How many times does the letter 'r' occur in the string '{s}'? Reply with the number only."})
    for i in range(8):
        xs = [rng.randint(-500, 500) for _ in range(10)]
        out.append({"id": f"sort-{i:02d}", "kind": "sorting", "check": "intlist", "expected": sorted(xs),
                    "prompt": "Sort these integers in ascending order and reply with them separated by commas, "
                              f"nothing else: {', '.join(map(str, xs))}"})
    for i, (q, a) in enumerate(FACTS):
        out.append({"id": f"fact-{i:02d}", "kind": "facts", "check": "word", "expected": a, "prompt": q})
    for i in range(6):
        x, y, z, w, v = rng.randint(500, 5000), rng.randint(10, 90), rng.randint(5, 20), rng.randint(20, 150), rng.randint(2, 4)
        out.append({"id": f"word-{i:02d}", "kind": "word problem", "check": "int", "expected": x - y * z + w * v,
                    "prompt": f"A warehouse holds {x} boxes. It ships {y} boxes per day for {z} days, and on each of "
                              f"the last {v} of those days it also receives {w} boxes. How many boxes does it hold at "
                              "the end? Reply with the final integer only."})
    for i in range(8):
        day = datetime.date(2026, 12, 1) + datetime.timedelta(days=rng.randint(0, 60))
        hh, mm, mins = rng.randint(8, 17), rng.choice([0, 15, 30, 45]), rng.choice([15, 30, 45, 60, 90])
        t12 = f"{(hh - 1) % 12 + 1}:{mm:02d} {'am' if hh < 12 else 'pm'}"
        out.append({"id": f"tool-{i:02d}", "kind": "tool call", "check": "tool",
                    "expected": {"person": NAMES[i], "date": day.isoformat(), "start": f"{hh:02d}:{mm:02d}", "minutes": mins},
                    "prompt": f"Please book a meeting with {NAMES[i]} on {day.day} {day.strftime('%B')} {day.year} "
                              f"at {t12} for {mins} minutes."})
    return out


def last_int(text):
    m = re.findall(r"\\boxed\{([^}]*)\}", text)
    if m:
        text = m[-1]
    nums = re.findall(r"-?\d[\d,]*", text)
    return int(nums[-1].replace(",", "")) if nums else None


def judge(t, msg):
    content = (msg.get("content") or "").strip()
    c = t["check"]
    if c == "tool":
        calls = msg.get("tool_calls") or []
        if not calls:
            return None, False
        f = calls[0].get("function", {})
        try:
            args = json.loads(f.get("arguments") or "{}")
        except ValueError:
            return f.get("arguments"), False
        e = t["expected"]
        ok = (f.get("name") == "book_meeting" and str(args.get("person", "")).strip().lower() == e["person"].lower()
              and args.get("date") == e["date"] and str(args.get("start", "")).zfill(5) == e["start"]
              and str(args.get("minutes")) == str(e["minutes"]))
        return args, ok
    if c == "int":
        v = last_int(content)
        return v, v == t["expected"]
    if c == "intlist":
        v = [int(x) for x in re.findall(r"-?\d+", content)]
        return v, v == t["expected"]
    if c == "weekday":
        found = re.findall(r"monday|tuesday|wednesday|thursday|friday|saturday|sunday", content.lower())
        v = found[-1] if found else None
        return v, v == t["expected"]
    words = re.findall(r"[a-z0-9]+", content.lower())
    return (content[:60], t["expected"] in words and len(content) <= 80)


def ask(base, model, t, max_tokens):
    body = {"model": model, "messages": [{"role": "user", "content": t["prompt"]}], "temperature": 0,
            "max_tokens": max_tokens}
    if t["check"] == "tool":
        body["tools"] = [TOOL]
        body["tool_choice"] = "auto"
    req = urllib.request.Request(base + "/v1/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    t0 = time.time()
    try:
        r = json.load(urllib.request.urlopen(req, timeout=1200))
    except Exception as e:  # an HTTP error or a timeout counts as a wrong answer, with the reason kept
        return {"id": t["id"], "kind": t["kind"], "ok": False, "error": str(e)[:200], "seconds": round(time.time() - t0, 1)}
    ch = r["choices"][0]
    msg = ch.get("message", {})
    got, ok = judge(t, msg)
    reasoning = msg.get("reasoning_content") or msg.get("reasoning") or ""
    return {"id": t["id"], "kind": t["kind"], "ok": bool(ok), "expected": t["expected"], "got": got,
            "content": (msg.get("content") or "")[:300], "finish": ch.get("finish_reason"),
            "completion_tokens": (r.get("usage") or {}).get("completion_tokens"), "reasoning_chars": len(reasoning),
            "seconds": round(time.time() - t0, 1)}


def run(a):
    model = json.load(urllib.request.urlopen(a.base + "/v1/models", timeout=30))["data"][0]["id"]
    ts = tasks()
    res = {"base": a.base, "label": a.label, "model": model, "max_tokens": a.max_tokens, "runs": []}
    for n in range(a.runs):
        t0 = time.time()
        with cf.ThreadPoolExecutor(a.conc) as ex:
            items = list(ex.map(lambda t: ask(a.base, model, t, a.max_tokens), ts))
        res["runs"].append({"started": datetime.datetime.fromtimestamp(t0).isoformat(timespec="seconds"),
                            "wall_s": round(time.time() - t0, 1), "items": items})
        ok = sum(i["ok"] for i in items)
        print(f"{a.label} run {n + 1}: {ok}/{len(items)} correct in {time.time() - t0:.0f} s", flush=True)
        json.dump(res, open(a.out, "w"), indent=1, default=str)
    return 0


def compare(files):
    runs = []
    for f in files:
        d = json.load(open(f))
        for n, r in enumerate(d["runs"]):
            runs.append((f"{d['label']}#{n + 1}", {i["id"]: i for i in r["items"]}, r.get("wall_s")))
    kinds = sorted({i["kind"] for _, items, _ in runs for i in items.values()})
    print("| run | " + " | ".join(kinds) + " | total | median tokens | wall (s) |")
    print("|---" * (len(kinds) + 4) + "|")
    for name, items, wall in runs:
        cells = []
        for k in kinds:
            ks = [i for i in items.values() if i["kind"] == k]
            cells.append(f"{sum(i['ok'] for i in ks)}/{len(ks)}")
        toks = sorted(i.get("completion_tokens") or 0 for i in items.values())
        print(f"| {name} | " + " | ".join(cells) + f" | {sum(i['ok'] for i in items.values())}/{len(items)} | "
              f"{toks[len(toks) // 2]} | {wall} |")
    print("\nagreement of the parsed answers (same answer, right or wrong):")
    for x in range(len(runs)):
        for y in range(x + 1, len(runs)):
            a, b = runs[x][1], runs[y][1]
            same = sum(1 for k in a if k in b and json.dumps(a[k].get("got"), sort_keys=True) == json.dumps(b[k].get("got"), sort_keys=True))
            print(f"  {runs[x][0]} vs {runs[y][0]}: {same}/{len(a)}")
    print("\nquestions not answered correctly by every run:")
    for k in sorted(runs[0][1]):
        row = [(name, items.get(k, {})) for name, items, _ in runs]
        if not all(i.get("ok") for _, i in row):
            exp = row[0][1].get("expected")
            print(f"  {k} expected {json.dumps(exp)}: " + "; ".join(
                f"{n}={'ok' if i.get('ok') else json.dumps(i.get('got', i.get('error')))[:60]}"
                f"{'' if i.get('finish') in (None, 'stop', 'tool_calls') else ' (' + str(i.get('finish')) + ')'}" for n, i in row))
    return 0


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--base")
    p.add_argument("--label", default="server")
    p.add_argument("--runs", type=int, default=1)
    p.add_argument("--conc", type=int, default=8)
    p.add_argument("--max-tokens", type=int, default=16384)
    p.add_argument("--out")
    p.add_argument("--compare", nargs="+")
    a = p.parse_args()
    sys.exit(compare(a.compare) if a.compare else run(a))
