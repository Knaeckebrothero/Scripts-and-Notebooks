#!/usr/bin/env python3
"""Tests of the forwarder's key check against a fake engine (no GPU, no real keys).
keytest.py upstream            -> runs the fake engine on 127.0.0.1:18112 (echoes the request headers it got)
keytest.py check <api> <met>   -> checks the forwarder on 127.0.0.1:18010 (keys required from 127.0.0.1)
keytest.py exempt              -> checks the forwarder on 127.0.0.1:18011 (127.0.0.0/8 exempt from the key)"""
import http.server, json, sys, urllib.error, urllib.request

if sys.argv[1] == "upstream":
    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def send(self, body, ctype="application/json"):
            self.send_response(200); self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body))); self.send_header("Connection", "close")
            self.end_headers(); self.wfile.write(body)

        def echo(self):
            self.send(json.dumps({"path": self.path, "headers": {k.lower(): v for k, v in self.headers.items()}}).encode())

        def do_GET(self):
            self.send(b"fake_engine_metric 1\n", "text/plain; version=0.0.4") if self.path == "/metrics" else self.echo()

        def do_POST(self):
            self.rfile.read(int(self.headers.get("Content-Length") or 0)); self.echo()

        def log_message(self, *a):
            pass
    http.server.ThreadingHTTPServer(("127.0.0.1", 18112), H).serve_forever()


def call(port, method, path, auth=None, body=None):
    h = {"Content-Type": "application/json"}
    if auth is not None:
        h["Authorization"] = auth
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", method=method, headers=h,
                                 data=json.dumps(body).encode() if body is not None else (b"" if method == "POST" else None))
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, dict(r.headers), r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read().decode()


fails = 0


def check(name, cond, detail=""):
    global fails
    fails += 0 if cond else 1
    print(f"{'PASS' if cond else 'FAIL'} {name}{(': ' + detail) if detail else ''}")


if sys.argv[1] == "check":
    api, met = open(sys.argv[2]).read().strip(), open(sys.argv[3]).read().strip()
    P = 18010
    s, h, b = call(P, "GET", "/health"); check("GET /health without a key -> 200", s == 200, str(s))
    s, h, b = call(P, "GET", "/v1/models"); check("GET /v1/models without a key -> 401 + WWW-Authenticate: Bearer",
                                               s == 401 and h.get("www-authenticate", h.get("WWW-Authenticate")) == "Bearer", f"{s} {h.get('www-authenticate')}")
    s, h, b = call(P, "GET", "/v1/models", "Bearer wrong-key"); check("wrong key -> 401", s == 401, str(s))
    s, h, b = call(P, "GET", "/v1/models", "Basic " + api); check("right key with the wrong scheme -> 401", s == 401, str(s))
    s, h, b = call(P, "GET", "/v1/models", "Bearer " + met); check("metrics key on the API -> 401", s == 401, str(s))
    s, h, b = call(P, "GET", "/v1/models", "Bearer " + api)
    seen = json.loads(b).get("headers", {}) if s == 200 else {}
    check("API key on GET /v1/models -> 200", s == 200, str(s))
    check("the engine does not see the Authorization header", "authorization" not in seen, str(sorted(seen)))
    s, h, b = call(P, "POST", "/v1/chat/completions", "bearer " + api, {"model": "x", "messages": []})
    seen = json.loads(b).get("headers", {}) if s == 200 else {}
    check("API key (lower-case scheme) on POST /v1/chat/completions -> 200, no Authorization upstream",
          s == 200 and "authorization" not in seen, str(s))
    s, h, b = call(P, "POST", "/v1/chat/completions", None, {"model": "x", "messages": []}); check("POST without a key -> 401", s == 401, str(s))
    s, h, b = call(P, "GET", "/metrics"); check("GET /metrics without a key -> 401", s == 401, str(s))
    s, h, b = call(P, "GET", "/metrics", "Bearer " + met); check("GET /metrics with the metrics key -> 200 (engine + dsfwd)",
                                                             s == 200 and "fake_engine_metric" in b and "dsfwd_unauthorized_total" in b, str(s))
    s, h, b = call(P, "GET", "/metrics", "Bearer " + api)
    n = next((l.split()[-1] for l in b.splitlines() if l.startswith("dsfwd_unauthorized_total ")), "?")
    check("GET /metrics with the API key -> 200", s == 200, str(s))
    check("dsfwd_unauthorized_total counts the refusals (6 so far)", n in ("6", "6.0"), f"value {n}")
    s, h, b = call(P, "GET", "/nope", "Bearer " + api); check("unknown path with the key -> 404", s == 404, str(s))
    print(f"SUMMARY failed={fails}")

if sys.argv[1] == "exempt":
    P = 18011
    s, h, b = call(P, "GET", "/v1/models"); check("exempt address: GET /v1/models without a key -> 200", s == 200, str(s))
    s, h, b = call(P, "GET", "/metrics"); check("exempt address: GET /metrics without a key -> 200", s == 200, str(s))
    s, h, b = call(P, "GET", "/v1/models", "Bearer anything")
    seen = json.loads(b).get("headers", {}) if s == 200 else {}
    check("exempt address: a sent header is still not passed on", s == 200 and "authorization" not in seen, str(s))
    print(f"SUMMARY failed={fails}")
