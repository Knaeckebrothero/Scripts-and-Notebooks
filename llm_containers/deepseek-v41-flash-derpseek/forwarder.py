#!/usr/bin/env python3
"""ds-forwarder: the only door to the engine container.

The engine container sits on an internal Docker network that has no route out and is not reachable from other
machines. This program runs on the host, accepts HTTP on the addresses in DSF_LISTEN and passes requests on to
the engine. Python standard library only.

What it does:
  * only known paths pass (the OpenAI-compatible endpoints, /health, /metrics); everything else is 404
  * source addresses: DSF_ALLOW_API may use everything, DSF_ALLOW_METRICS only GET /metrics and /health,
    all others get 403
  * keys, as a second lock after the address check: with DSF_API_KEY_FILE set, every request except GET /health
    needs "Authorization: Bearer <key>" (constant-time check; missing or wrong: 401 with WWW-Authenticate: Bearer).
    The API key opens everything, the metrics key (DSF_METRICS_KEY_FILE) only GET /metrics. Addresses in
    DSF_KEY_EXEMPT need no key. The Authorization header is never passed on to the engine and never logged.
  * at most DSF_MAX_ACTIVE generation requests reach the engine at once; further ones wait in arrival order
    (at most DSF_MAX_WAITING, then 503)
  * when a client goes away, the engine's request is closed too, so the engine stops generating
  * GET /metrics returns the engine's metrics plus its own (dsfwd_*), including dsfwd_stack_info
  * GET /stack returns what serves the model (running image, the engine's start command hash, settings and weight
    hashes, this forwarder's hashes) and a stack_id over all of them (record written by ds-stack.sh)
It logs one line per request (never the content; a client's X-Request-Id as rid=...) and keeps nothing.

Settings (environment):
  DSF_UPSTREAM=172.31.250.2:8112   DSF_LISTEN=127.0.0.1:8010[,addr:port...]
  DSF_MAX_ACTIVE=8   DSF_MAX_WAITING=64   DSF_MAX_BODY_MB=32
  DSF_ALLOW_API=127.0.0.0/8[,cidr...]   DSF_ALLOW_METRICS=[cidr,...]   DSF_LOG_PROBES=0
  DSF_API_KEY_FILE=path   DSF_METRICS_KEY_FILE=path   DSF_KEY_EXEMPT=[cidr,...]
  (a key file that is named but missing or empty stops the forwarder: it fails closed)
One request per connection: the forwarder asks the engine to close after each answer and passes that on.
"""
import asyncio, hashlib, hmac, ipaddress, json, os, signal, socket, sys, time


def _nets(s):
    return [ipaddress.ip_network(x.strip(), strict=False) for x in s.split(",") if x.strip()]


def _addrs(s):
    return [(x.strip().rsplit(":", 1)[0], int(x.strip().rsplit(":", 1)[1])) for x in s.split(",") if x.strip()]


UP_HOST, UP_PORT = _addrs(os.environ.get("DSF_UPSTREAM", "172.31.250.2:8112"))[0]
LISTEN = _addrs(os.environ.get("DSF_LISTEN", "127.0.0.1:8010"))
MAX_ACTIVE = int(os.environ.get("DSF_MAX_ACTIVE", "8"))
MAX_WAITING = int(os.environ.get("DSF_MAX_WAITING", "64"))
MAX_BODY = int(os.environ.get("DSF_MAX_BODY_MB", "32")) * 2 ** 20
ALLOW_API = _nets(os.environ.get("DSF_ALLOW_API", "127.0.0.0/8"))
ALLOW_METRICS = _nets(os.environ.get("DSF_ALLOW_METRICS", ""))
LOG_PROBES = os.environ.get("DSF_LOG_PROBES", "0") == "1"
KEY_EXEMPT = _nets(os.environ.get("DSF_KEY_EXEMPT", ""))


def _key(var):
    """A key from the file named in `var` (systemd passes root-only files in through LoadCredential). The variable
    unset: no key. Set, but the file missing or empty: stop, so a broken setup fails closed instead of open."""
    path = os.environ.get(var, "").strip()
    if not path:
        return None
    try:
        k = open(path).read().strip()
    except OSError as e:
        sys.exit(f"ds-forwarder: {var}: cannot read the key file: {e.strerror}")
    if not k:
        sys.exit(f"ds-forwarder: {var}: the key file is empty")
    return hashlib.sha256(k.encode()).digest()


API_KEY = _key("DSF_API_KEY_FILE")          # everything
METRICS_KEY = _key("DSF_METRICS_KEY_FILE")  # GET /metrics only
if METRICS_KEY and not API_KEY:
    sys.exit("ds-forwarder: a metrics key without an API key would leave the API open; set DSF_API_KEY_FILE too")

STACK_FILE = os.environ.get("DSF_STACK_FILE", "/run/deepseek-derpseek/stack.json")   # written by ds-stack.sh


def _sha(path):
    try:
        return hashlib.sha256(open(path, "rb").read()).hexdigest()
    except OSError:
        return None


# This program's own code and settings, read once at start (the engine's part comes from STACK_FILE).
SELF = {"forwarder_py_sha256": _sha(os.path.abspath(__file__)),
        "forwarder_env_sha256": _sha(os.environ.get("DSF_ENV_FILE", "/etc/deepseek-derpseek/forwarder.env"))}


def stack():
    """What serves the model right now; stack_id is a hash of everything except the engine's start time, so it stays
    the same over restarts as long as image, start command, settings, weights and this forwarder stay the same."""
    try:
        d = json.load(open(STACK_FILE))
    except (OSError, ValueError):
        d = {}
    d.update(SELF)
    same = {k: v for k, v in d.items() if k not in ("engine_started", "stack_id")}
    d["stack_id"] = hashlib.sha256(json.dumps(same, sort_keys=True).encode()).hexdigest()[:16] if d.get("image_id") else None
    return d


def _rid(v):
    """a client's X-Request-Id, reduced to safe characters for the log"""
    return "".join(c for c in (v or "")[:80] if c.isalnum() or c in "._:/-") or None


SLOT = {"/v1/chat/completions", "/v1/completions", "/v1/responses", "/v1/messages"}     # these take a slot
FREE = {("GET", "/health"), ("GET", "/v1/models"), ("GET", "/version"), ("GET", "/metrics"),
        ("POST", "/tokenize"), ("POST", "/detokenize"), ("GET", "/stack")}
METRICS_ONLY = {("GET", "/metrics"), ("GET", "/health")}
# "authorization" too: the client's key is for this door and never reaches the engine. "x-request-id" is logged here
# and not passed on: vLLM would use it as its own request id, and two requests with the same id would collide.
HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "proxy-connection", "te", "trailer",
       "upgrade", "expect", "host", "content-length", "x-forwarded-for", "authorization", "x-request-id"}
REASON = {400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 411: "Length Required",
          413: "Payload Too Large", 502: "Bad Gateway", 503: "Service Unavailable", 200: "OK"}


def key_ok(headers, key):
    """Does the request carry a valid key for (method, path)? /health needs none; /metrics takes either key."""
    if API_KEY is None or key == ("GET", "/health"):
        return True
    auth = next((v for k, v in headers if k.lower() == "authorization"), "")
    scheme, _, token = auth.strip().partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        return False
    got = hashlib.sha256(token.strip().encode()).digest()   # equal lengths, so the comparison takes constant time
    ok = hmac.compare_digest(got, API_KEY)
    if key == ("GET", "/metrics") and METRICS_KEY is not None:
        ok = hmac.compare_digest(got, METRICS_KEY) | ok
    return ok


class S:   # counters
    active = 0; waiting = 0; total = 0; ok = 0; client_errors = 0; server_errors = 0
    rejected_queue = 0; denied = 0; upstream_down = 0; client_aborts = 0; unauthorized = 0
    wait_sum = 0.0; wait_count = 0; max_active = 0; max_waiting = 0
    sem = None


def log(msg):
    print(msg, flush=True)


def reply(writer, code, msg, body=None, ctype="application/json", extra=""):
    if body is None:
        body = json.dumps({"error": {"message": msg, "type": "forwarder_error", "code": code}}).encode()
    writer.write((f"HTTP/1.1 {code} {REASON.get(code, 'Error')}\r\ncontent-type: {ctype}\r\ncontent-length: {len(body)}\r\n"
                  f"{extra}connection: close\r\n\r\n").encode() + body)


async def upstream():
    return await asyncio.wait_for(asyncio.open_connection(UP_HOST, UP_PORT, limit=1 << 20), 5)


def dechunk(b):
    out = bytearray(); i = 0
    while True:
        j = b.find(b"\r\n", i)
        if j < 0:
            break
        n = int(b[i:j].split(b";")[0] or b"0", 16)
        if n == 0:
            break
        out += b[j + 2:j + 2 + n]; i = j + 2 + n + 2
    return bytes(out)


async def fetch(target):
    """one whole GET from the engine: (status, content type, body)"""
    r, w = await upstream()
    try:
        w.write(f"GET {target} HTTP/1.1\r\nHost: {UP_HOST}:{UP_PORT}\r\nConnection: close\r\n\r\n".encode())
        await w.drain()
        raw = await asyncio.wait_for(r.read(-1), 20)
    finally:
        w.close()
    head, _, body = raw.partition(b"\r\n\r\n")
    hl = head.decode("latin-1").lower()
    if "transfer-encoding: chunked" in hl:
        body = dechunk(body)
    ctype = next((l.split(":", 1)[1].strip() for l in hl.split("\r\n") if l.startswith("content-type:")), "text/plain")
    return int(head.split(b" ", 2)[1]), ctype, body


def own_metrics(up):
    g = [("dsfwd_upstream_up", "gauge", "1 if the engine answered this scrape", up),
         ("dsfwd_slots", "gauge", "generation requests the forwarder lets through at once", MAX_ACTIVE),
         ("dsfwd_requests_active", "gauge", "generation requests at the engine now", S.active),
         ("dsfwd_requests_waiting", "gauge", "generation requests waiting for a slot now", S.waiting),
         ("dsfwd_requests_total", "counter", "requests accepted and passed on", S.total),
         ("dsfwd_responses_ok_total", "counter", "answers with a status below 400", S.ok),
         ("dsfwd_responses_client_error_total", "counter", "answers with status 400-499 from the engine", S.client_errors),
         ("dsfwd_responses_server_error_total", "counter", "answers with status 500 and above, or none", S.server_errors),
         ("dsfwd_rejected_queue_full_total", "counter", "requests refused because the waiting line was full", S.rejected_queue),
         ("dsfwd_denied_total", "counter", "requests refused by address or path", S.denied),
         ("dsfwd_unauthorized_total", "counter", "requests refused for a missing or wrong key (401)", S.unauthorized),
         ("dsfwd_upstream_unreachable_total", "counter", "requests that found the engine unreachable", S.upstream_down),
         ("dsfwd_client_aborts_total", "counter", "requests whose client went away before the answer ended", S.client_aborts),
         ("dsfwd_slot_wait_seconds_sum", "counter", "seconds requests spent waiting for a slot", round(S.wait_sum, 3)),
         ("dsfwd_slot_wait_seconds_count", "counter", "requests that asked for a slot", S.wait_count)]
    out = "".join(f"# HELP {n} {h}\n# TYPE {n} {t}\n{n} {v}\n" for n, t, h, v in g)
    st = stack()
    lab = ",".join(f'{k}="{str(st.get(k) or "")}"' for k in ("stack_id", "image_id", "image_tag", "engine_started"))
    out += ("# HELP dsfwd_stack_info what serves the model (GET /stack has the full record)\n"
            f"# TYPE dsfwd_stack_info gauge\ndsfwd_stack_info{{{lab}}} 1\n")
    return out.encode()


class Resp:
    """Follows an HTTP/1.1 response as it passes: status, bytes, and whether it is complete (so a client that
    hangs up right after the last byte is not taken for one that left early)."""

    def __init__(self):
        self.n = 0; self.code = 0; self.done = False
        self._buf = b""; self._head = False; self._mode = "eof"; self._left = 0; self._tail = b""

    @property
    def stream_done(self):
        """a streamed answer whose last event has passed; clients stop reading there and hang up"""
        return b"data: [DONE]" in self._tail

    def feed(self, data):
        self.n += len(data); self._tail = (self._tail + data)[-48:]
        if not self._head:
            self._buf += data
            i = self._buf.find(b"\r\n\r\n")
            if i < 0:
                return
            h = self._buf[:i].decode("latin-1").lower(); data = self._buf[i + 4:]; self._buf = b""; self._head = True
            try:
                self.code = int(h.split(" ", 2)[1])
            except (IndexError, ValueError):
                self.code = 0
            if "transfer-encoding: chunked" in h:
                self._mode = "chunked"
            else:
                cl = [l.split(":", 1)[1].strip() for l in h.split("\r\n") if l.startswith("content-length:")]
                if cl and cl[0].isdigit():
                    self._mode = "length"; self._left = int(cl[0])
        if self._mode == "length":
            self._left -= len(data); self.done = self._left <= 0
        elif self._mode == "chunked":
            self._buf += data
            while self._buf and not self.done:
                if self._left:                               # inside a chunk (its data and the CRLF after it)
                    k = min(self._left, len(self._buf)); self._buf = self._buf[k:]; self._left -= k
                    continue
                j = self._buf.find(b"\r\n")
                if j < 0:
                    return
                try:
                    size = int(self._buf[:j].split(b";")[0] or b"0", 16)
                except ValueError:
                    self._mode = "eof"; return               # not what we expect: wait for the engine to close
                self._buf = self._buf[j + 2:]
                if size == 0:
                    self.done = True
                else:
                    self._left = size + 2


async def relay(up_r, writer, resp):
    """engine -> client, byte for byte, until the response is complete or the engine closes"""
    while not resp.done:
        chunk = await up_r.read(65536)
        if not chunk:
            return
        writer.write(chunk)
        await writer.drain()
        resp.feed(chunk)
    if resp._mode == "chunked":                              # the last CRLF of the chunked ending, if it comes separately
        try:
            rest = await asyncio.wait_for(up_r.read(65536), 0.5)
            if rest:
                writer.write(rest); await writer.drain(); resp.n += len(rest)
        except asyncio.TimeoutError:
            pass


async def handle(reader, writer):
    peer = (writer.get_extra_info("peername") or ("?", 0))[0]
    sock = writer.get_extra_info("socket")
    if sock is not None:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
    t0 = time.monotonic(); method = path = "-"; code = 0; waited = 0.0; nin = nout = 0
    slot = False; note = ""; up_w = None; watch = None; rid = None
    try:
        try:
            head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 30)
            lines = head[:-4].decode("latin-1").split("\r\n")
            method, target, _version = lines[0].split(" ", 2)
            method = method.upper()
            headers = [(k.strip(), v.strip()) for k, v in (l.split(":", 1) for l in lines[1:] if ":" in l)]
        except (asyncio.IncompleteReadError, asyncio.TimeoutError, asyncio.LimitOverrunError, ValueError):
            code = 400; note = "bad or no request"; reply(writer, 400, "bad request"); return
        path = target.split("?", 1)[0]
        rid = _rid(next((v for k, v in headers if k.lower() == "x-request-id"), None))
        try:
            ip = ipaddress.ip_address(peer)
        except ValueError:
            ip = None
        key = (method, path)
        if ip is not None and any(ip in n for n in ALLOW_API):
            allowed = key in FREE or (method == "POST" and path in SLOT)
        elif ip is not None and any(ip in n for n in ALLOW_METRICS):
            if key not in METRICS_ONLY:
                code = 403; S.denied += 1; reply(writer, 403, "this address may only read /metrics and /health"); return
            allowed = True
        else:
            code = 403; S.denied += 1; reply(writer, 403, "address not allowed"); return
        if not allowed:
            code = 404; S.denied += 1; reply(writer, 404, f"{method} {path} is not served here"); return
        if not any(ip in n for n in KEY_EXEMPT) and not key_ok(headers, key):
            code = 401; S.unauthorized += 1
            reply(writer, 401, "missing or wrong API key (Authorization: Bearer <key>)", extra="www-authenticate: Bearer\r\n")
            return
        h = {k.lower(): v for k, v in headers}
        if "transfer-encoding" in h:
            code = 411; reply(writer, 411, "send the body with Content-Length"); return
        try:
            n = int(h.get("content-length") or 0)
        except ValueError:
            code = 400; reply(writer, 400, "bad Content-Length"); return
        if n > MAX_BODY:
            code = 413; reply(writer, 413, f"body larger than {MAX_BODY >> 20} MiB"); return
        if h.get("expect", "").lower() == "100-continue":
            writer.write(b"HTTP/1.1 100 Continue\r\n\r\n"); await writer.drain()
        body = await asyncio.wait_for(reader.readexactly(n), 600) if n else b""
        nin = n

        if key == ("GET", "/stack"):
            out = (json.dumps(stack(), indent=1) + "\n").encode(); code = 200; nout = len(out)
            reply(writer, 200, "", body=out); return

        if key == ("GET", "/metrics"):
            try:
                st, ctype, mbody = await fetch(target)
                up = 1 if st == 200 else 0
            except (OSError, asyncio.TimeoutError, ValueError, IndexError):
                up = 0; mbody = b""; ctype = "text/plain; version=0.0.4; charset=utf-8"
            if mbody and not mbody.endswith(b"\n"):
                mbody += b"\n"
            code = 200; out = (mbody if up else b"") + own_metrics(up); nout = len(out)
            reply(writer, 200, "", body=out, ctype=ctype); return

        watch = asyncio.ensure_future(reader.read(1))      # completes when the client goes away
        if path in SLOT:
            if S.waiting >= MAX_WAITING:
                code = 503; S.rejected_queue += 1
                reply(writer, 503, "all slots busy and the waiting line is full", extra="retry-after: 30\r\n"); return
            S.waiting += 1; S.max_waiting = max(S.max_waiting, S.waiting); tw = time.monotonic()
            acq = asyncio.ensure_future(S.sem.acquire())
            try:
                await asyncio.wait({acq, watch}, return_when=asyncio.FIRST_COMPLETED)
            finally:
                S.waiting -= 1
            if not acq.done():
                acq.cancel()
                try:
                    await acq
                    S.sem.release()                         # it was granted in the same moment
                except asyncio.CancelledError:
                    pass
                code = 499; note = "client left while waiting"; S.client_aborts += 1; return
            slot = True; S.active += 1; S.max_active = max(S.max_active, S.active)
            waited = time.monotonic() - tw; S.wait_sum += waited; S.wait_count += 1
            if watch.done():
                code = 499; note = "client left while waiting"; S.client_aborts += 1; return
        S.total += 1
        try:
            up_r, up_w = await upstream()
        except (OSError, asyncio.TimeoutError):
            code = 503; S.upstream_down += 1; note = "engine unreachable"
            reply(writer, 503, "the engine is not reachable (starting or stopped)", extra="retry-after: 30\r\n"); return
        out = [f"{method} {target} HTTP/1.1", f"Host: {UP_HOST}:{UP_PORT}", "Connection: close", f"X-Forwarded-For: {peer}"]
        out += [f"{k}: {v}" for k, v in headers if k.lower() not in HOP]
        if n or method == "POST":
            out.append(f"Content-Length: {n}")
        up_w.write(("\r\n".join(out) + "\r\n\r\n").encode("latin-1") + body)
        await up_w.drain()
        resp = Resp()
        pump = asyncio.ensure_future(relay(up_r, writer, resp))
        await asyncio.wait({pump, watch}, return_when=asyncio.FIRST_COMPLETED)
        nout = resp.n
        if pump.done():
            pump.result(); code = resp.code; nout = resp.n
            if nout == 0:
                code = 502; note = "engine closed without an answer"; reply(writer, 502, "the engine closed the connection")
        elif resp.done or resp.stream_done:
            pump.cancel(); code = resp.code                 # the answer was complete; the client only hung up first
        else:
            pump.cancel(); code = 499; note = "client left"; S.client_aborts += 1
    except (ConnectionError, asyncio.IncompleteReadError, asyncio.TimeoutError) as e:
        if not code:
            code = 499; S.client_aborts += 1
        note = note or type(e).__name__
    except Exception as e:                                   # never let one request take the server down
        code = code or 500; note = f"forwarder error: {e!r}"
    finally:
        if watch is not None:
            watch.cancel()
        if up_w is not None:
            up_w.close()
        if slot:
            S.active -= 1; S.sem.release()
        if code and code != 499 and path != "-" and (path in SLOT or code >= 400):
            if code < 400:
                S.ok += 1
            elif code < 500:
                S.client_errors += 1
            else:
                S.server_errors += 1
        try:
            await writer.drain()
        except Exception:
            pass
        writer.close()
        probe = method == "GET" and code == 200
        if LOG_PROBES or not probe:
            log(f"{peer} {method} {path} {code} in={nin} out={nout} wait={waited:.2f}s dur={time.monotonic() - t0:.2f}s "
                f"active={S.active} waiting={S.waiting}" + (f" rid={rid}" if rid else "") + (f" ({note})" if note else ""))


def listen_socket(host, port):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        s.setsockopt(socket.IPPROTO_IP, getattr(socket, "IP_FREEBIND", 15), 1)   # the address may come up later
    except OSError:
        pass
    s.bind((host, port)); s.listen(256); s.setblocking(False)
    return s


async def main():
    S.sem = asyncio.Semaphore(MAX_ACTIVE)
    servers = [await asyncio.start_server(handle, sock=listen_socket(h, p), limit=65536) for h, p in LISTEN]
    log(f"ds-forwarder: listening on {', '.join(f'{h}:{p}' for h, p in LISTEN)} -> {UP_HOST}:{UP_PORT}; slots {MAX_ACTIVE}, "
        f"waiting line {MAX_WAITING}, body limit {MAX_BODY >> 20} MiB; api from {[str(n) for n in ALLOW_API]}, "
        f"metrics only from {[str(n) for n in ALLOW_METRICS]}; keys: api {'on' if API_KEY else 'OFF'}, "
        f"metrics {'on' if METRICS_KEY else 'off'}, no key needed from {[str(n) for n in KEY_EXEMPT]}")
    stop = asyncio.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        asyncio.get_running_loop().add_signal_handler(sig, stop.set)
    await stop.wait()
    for s in servers:
        s.close()
    log(f"ds-forwarder: stopping (active {S.active}, waiting {S.waiting}; peaks: active {S.max_active}, waiting {S.max_waiting})")


if __name__ == "__main__":
    asyncio.run(main())
