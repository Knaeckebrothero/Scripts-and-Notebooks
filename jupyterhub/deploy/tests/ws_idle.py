"""Open a kernel WebSocket through the hub, stay idle, then run code.

    python ws_idle.py <base-url> <cookie-jar> <user> <seconds>

Starts a python3 kernel on the user's running server, opens its channels WebSocket,
sends nothing for <seconds>, then executes 1+1 and expects 2. The kernel is deleted
afterwards. The cookie jar is curl's (Netscape) format from a browser-style login.
Runs with the notebook image's Python (tornado). Certificates are not verified (the
site's certificate is self-signed). Exit status 0 on success.
"""

import asyncio
import json
import sys
import urllib.parse
import uuid

from tornado.httpclient import AsyncHTTPClient, HTTPRequest
from tornado.websocket import websocket_connect


def read_jar(path, user_path):
    """Cookie header and _xsrf value for requests under user_path."""
    cookies, xsrf = {}, None
    with open(path) as jar:
        for line in jar:
            if line.startswith("#HttpOnly_"):
                line = line[len("#HttpOnly_"):]
            elif line.startswith("#") or not line.strip():
                continue
            fields = line.rstrip("\n").split("\t")
            if len(fields) != 7:
                continue
            _domain, _sub, path, _secure, _expires, name, value = fields
            if user_path.startswith(path):
                cookies[name] = value
                if name == "_xsrf" and path.startswith(user_path.rstrip("/")):
                    xsrf = value
    return "; ".join(f"{k}={v}" for k, v in cookies.items()), xsrf or cookies.get("_xsrf")


async def main(base, jar, user, seconds):
    user_path = f"/user/{urllib.parse.quote(user, safe='')}/"
    cookie, xsrf = read_jar(jar, user_path)
    headers = {"Cookie": cookie, "X-XSRFToken": xsrf or ""}
    http = AsyncHTTPClient()
    api = base.rstrip("/") + user_path + "api/kernels"

    resp = await http.fetch(HTTPRequest(api, method="POST", body=json.dumps({"name": "python3"}),
                                        headers=headers, validate_cert=False))
    kernel = json.loads(resp.body)["id"]
    try:
        ws_url = api.replace("http", "ws", 1) + f"/{kernel}/channels"
        ws = await websocket_connect(HTTPRequest(ws_url, headers=headers, validate_cert=False))
        await asyncio.sleep(seconds)

        msg_id = uuid.uuid4().hex
        ws.write_message(json.dumps({
            "channel": "shell",
            "header": {"msg_id": msg_id, "msg_type": "execute_request", "username": user,
                       "session": uuid.uuid4().hex, "version": "5.3"},
            "parent_header": {}, "metadata": {},
            "content": {"code": "1+1", "silent": False, "store_history": False,
                        "user_expressions": {}, "allow_stdin": False},
        }))
        while True:
            raw = await asyncio.wait_for(ws.read_message(), 60)
            if raw is None:
                print("websocket closed", file=sys.stderr)
                return 1
            msg = json.loads(raw)
            if msg.get("parent_header", {}).get("msg_id") != msg_id:
                continue
            if msg["header"]["msg_type"] == "execute_result":
                result = msg["content"]["data"].get("text/plain")
                print(f"result {result}")
                return 0 if result == "2" else 1
            if msg["header"]["msg_type"] == "error":
                print("kernel error", file=sys.stderr)
                return 1
    finally:
        await http.fetch(HTTPRequest(f"{api}/{kernel}", method="DELETE", headers=headers,
                                     validate_cert=False), raise_error=False)


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    sys.exit(asyncio.run(main(sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]))))
