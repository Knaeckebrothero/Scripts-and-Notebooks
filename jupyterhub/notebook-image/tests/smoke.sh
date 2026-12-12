#!/usr/bin/env bash
# Smoke test for the notebook image. Exit 0 means pass.
#   usage: smoke.sh IMAGE
#   CONTAINER_ENGINE=podman smoke.sh localhost/jupyter-notebook:dev   (default engine: docker)
# 1. runs inside.sh in the image (tools, packages, OCR chain, user environments);
# 2. starts the notebook server and checks that it answers and logs no traceback.
set -euo pipefail

if [[ $# -ne 1 ]]; then
    echo "usage: $0 IMAGE" >&2
    exit 2
fi
IMAGE=$1
ENGINE="${CONTAINER_ENGINE:-docker}"
HERE=$(cd "$(dirname "$0")" && pwd)
NAME="jn-smoke-$$"
PORT=18888
BASE_URL="http://127.0.0.1:$PORT"

echo "== checks inside $IMAGE"
"$ENGINE" run --rm -i "$IMAGE" bash -s <"$HERE/inside.sh"

echo "== notebook server"
cleanup() { "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

fail() {
    echo "FAIL $1"
    echo "-- last 60 lines of the server log:"
    "$ENGINE" logs "$NAME" 2>&1 | tail -n 60
    exit 1
}

"$ENGINE" run -d --name "$NAME" -p "127.0.0.1:$PORT:8888" "$IMAGE" \
    start-notebook.py --IdentityProvider.token=smoke >/dev/null

api=""
for _ in $(seq 1 90); do
    if api=$(curl -fsS "$BASE_URL/api" 2>/dev/null); then
        break
    fi
    sleep 1
done
grep -q '"version"' <<<"$api" || fail "server /api did not answer within 90 s"
echo "ok   server api $api"

kernelspecs=$(curl -fsS "$BASE_URL/api/kernelspecs?token=smoke") || fail "server /api/kernelspecs"
grep -q python3 <<<"$kernelspecs" || fail "kernelspecs list has no python3"
echo "ok   server kernelspecs"

if grep -q Traceback <<<"$("$ENGINE" logs "$NAME" 2>&1)"; then
    fail "server log contains a Traceback"
fi
echo "ok   server log has no Traceback"

echo "SMOKE PASSED"
