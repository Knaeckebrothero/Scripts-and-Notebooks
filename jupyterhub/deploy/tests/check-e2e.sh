#!/usr/bin/env bash
# Browser-path checks through the gate (and, on a site, the host's nginx):
#
#   TEST_USERS="alice max.müller" check-e2e.sh <base-url> <login-helper>
#
# <login-helper> <base-url> <user> logs the user in and prints a curl cookie jar path
# (rig: tests/rig/login-dummy.sh; a site: kc_login.py).
# ws_idle.py runs in the notebook image (PY_IMAGE, default localhost/jupyter-notebook:pin55)
# with podman. Certificates are not verified (self-signed site certificate).
# Prints "ok <check>" or "FAIL <check>"; exit status 1 if any check failed.
set -uo pipefail

if [ $# -ne 2 ]; then
    echo "usage: TEST_USERS=... $0 <base-url> <login-helper>" >&2
    exit 2
fi
: "${TEST_USERS:?set TEST_USERS}"
base=${1%/}
helper=$2
PY_IMAGE=${PY_IMAGE:-localhost/jupyter-notebook:pin55}
here=$(cd "$(dirname "$0")" && pwd)
failures=0
jars=()
trap 'rm -f "${jars[@]}"' EXIT

result() { # result <name> <command...>
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then
        echo "ok   $name"
    else
        echo "FAIL $name"
        failures=$((failures + 1))
    fi
}

enc() { python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"; }

c() { curl -sS -k -m 120 -b "$jar" -c "$jar" "$@"; }

xsrf_for() { # the _xsrf cookie the user's server set (curl's jar drops the trailing slash)
    awk -v p="/user/$1" '$6 == "_xsrf" && ($3 == p || $3 == p "/") { v = $7 } END { print v }' "$jar"
}

lab_opens() { # start the server the browser way if needed, then the lab answers 200
    local end=$((SECONDS + 600)) code
    c -o /dev/null -L "$base/hub/spawn" || true
    while :; do
        code=$(c -o /dev/null -L -w '%{http_code} %{url_effective}' "$base/user/$u/lab") || code=
        [[ $code == "200 "*"/user/$u/lab" ]] && return 0
        [ $SECONDS -lt $end ] || return 1
        sleep 5
    done
}

upload() {
    local xsrf code
    xsrf=$(xsrf_for "$u")
    [ -n "$xsrf" ] || return 1
    code=$(python3 -c '
import base64, json, os, sys
sys.stdout.write(json.dumps({"type": "file", "format": "base64",
                             "content": base64.b64encode(os.urandom(100 * 1024 * 1024)).decode()}))' |
        c -o /dev/null -w '%{http_code}' -X PUT -H "X-XSRFToken: $xsrf" \
            -H "Content-Type: application/json" --data-binary @- \
            "$base/user/$u/api/contents/big.bin") || return 1
    c -o /dev/null -X DELETE -H "X-XSRFToken: $xsrf" "$base/user/$u/api/contents/big.bin"
    [ "$code" = 201 ]
}

ws_idle() {
    local out
    out=$(podman run --rm -i --network host --security-opt label=disable --userns=keep-id \
        -v "$jar:/tmp/jar:ro" --entrypoint python "$PY_IMAGE" - "$base" /tmp/jar "$user" 75 \
        <"$here/ws_idle.py") && grep -qx 'result 2' <<<"$out"
}

foreign_cookie() {
    [ "$(c -o /dev/null -w '%{http_code}' -H 'Cookie: mo_admin=a' "$base/user/$u/api/status")" = 200 ]
}

for user in $TEST_USERS; do
    u=$(enc "$user")
    jar=$("$helper" "$base" "$user" 2>/dev/null) || jar=/nonexistent
    jars+=("$jar")
    result "login $user" grep -q 'jupyterhub-hub-login' "$jar"
    result "lab opens $user" lab_opens
    result "upload 100 MB $user" upload
    result "websocket idle $user" ws_idle
    result "no foreign cookie arrives $user" foreign_cookie
done

[ "$failures" -eq 0 ]
