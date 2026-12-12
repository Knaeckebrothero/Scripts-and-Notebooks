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

# The server container first creates a user environment, then starts the
# server, which must list that environment as a kernel. (Created before the
# server starts because nb_conda_kernels refreshes its list only every few
# minutes.)
"$ENGINE" run -d --name "$NAME" -p "127.0.0.1:$PORT:8888" "$IMAGE" bash -c \
    'mamba create -y -q -n smoke-env python=3.13 ipykernel >/dev/null &&
     exec start-notebook.py --IdentityProvider.token=smoke' >/dev/null

api=""
for _ in $(seq 1 180); do
    if api=$(curl -fsS "$BASE_URL/api" 2>/dev/null); then
        break
    fi
    sleep 1
done
grep -q '"version"' <<<"$api" || fail "server /api did not answer within 180 s"
echo "ok   server api $api"

# Kernel names as the server reports them: "<default> <name> <name> ...".
kernel_names() {
    curl -fsS "$BASE_URL/api/kernelspecs?token=smoke" |
        python3 -c 'import json, sys; d = json.load(sys.stdin); print(d["default"], *d["kernelspecs"])'
}

names=$(kernel_names) || fail "server /api/kernelspecs"
# Notebooks must record the standard kernel names, so that nbconvert,
# papermill and other hubs can run them.
read -r default_kernel specs <<<"$names"
[[ $default_kernel == python3 ]] || fail "default kernel is '$default_kernel', not python3 ($names)"
for k in python3 ir; do
    [[ " $specs " == *" $k "* ]] || fail "kernelspecs list has no '$k' ($names)"
done
echo "ok   server kernelspecs ($names)"

[[ $names == *smoke-env* ]] || fail "user environment smoke-env is not a kernel ($names)"
echo "ok   server user env kernel"

if grep -q Traceback <<<"$("$ENGINE" logs "$NAME" 2>&1)"; then
    fail "server log contains a Traceback"
fi
echo "ok   server log has no Traceback"

echo "SMOKE PASSED"
