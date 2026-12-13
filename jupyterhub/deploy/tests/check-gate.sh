#!/usr/bin/env bash
# Checks the hub gate's cookie filter against the fake upstream
# (tests/fixtures/fake-upstream.yaml), through a gate-test instance:
#
#   kubectl port-forward -n jupyterhub svc/hub-gate-test 18080:80 &
#   check-gate.sh http://127.0.0.1:18080
#
# Prints "ok <check>" or "FAIL <check>"; exit status 1 if any check failed.
set -uo pipefail

if [ $# -ne 1 ]; then
    echo "usage: $0 <base-url>" >&2
    exit 2
fi
base=${1%/}
failures=0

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

sorted() { tr ';' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^$' | LC_ALL=C sort; }

# cookies_arrive <path> <cookie header> <expected cookie>...: the upstream got exactly these
cookies_arrive() {
    local path=$1 sent=$2 got want
    shift 2
    got=$(curl -sS -m 10 -f -H "Cookie: $sent" "$base$path" | sorted) || return 1
    want=$(printf '%s\n' "$@" | LC_ALL=C sort)
    [ "$got" = "$want" ]
}

# cookies_set <path> <expected Set-Cookie value>...: the browser gets exactly these
cookies_set() {
    local path=$1 got want
    shift
    got=$(curl -sS -m 10 -f --path-as-is -D - -o /dev/null "$base$path" |
        tr -d '\r' | sed -n 's/^[Ss]et-[Cc]ookie: //p' | LC_ALL=C sort) || return 1
    want=$(printf '%s\n' "$@" | grep -v '^$' | LC_ALL=C sort)
    [ "$got" = "$want" ]
}

result "request filter /hub" cookies_arrive /hub/echo \
    "mo_admin=a; jupyterhub-hub-login=h; _xsrf=x; cockpit=c; jupyterhub-session-id=s; oauthenticator-state=o" \
    "jupyterhub-hub-login=h" "_xsrf=x" "jupyterhub-session-id=s" "oauthenticator-state=o"

result "request filter /user" cookies_arrive /user/alice/echo \
    "mo_admin=a; jupyterhub-user-alice=u; jupyterhub-user-alice-oauth-state=v; KEYCLOAK_IDENTITY=k" \
    "jupyterhub-user-alice=u" "jupyterhub-user-alice-oauth-state=v"

result "escaped username" cookies_arrive "/user/max.m%C3%BCller/echo" \
    "jupyterhub-user-max.m%C3%BCller=u; mo_admin=a" \
    "jupyterhub-user-max.m%C3%BCller=u"

result "response filter /user" cookies_set /user/alice/setcookies \
    "jupyterhub-user-alice=ok; Path=/user/alice/" \
    "_xsrf=ok; Path=/user/alice/" \
    "jupyterhub-user-alice-oauth-state=ok; Path=/user/alice/"

result "response filter /hub" cookies_set /hub/setcookies \
    "jupyterhub-session-id=ok; Path=/" \
    "jupyterhub-hub-login=ok; Path=/hub/" \
    "oauthenticator-state=ok; Path=/hub/" \
    "_xsrf=ok; Path=/hub/"

# A raw path that names alice but normalises to eve's server gets no cookies at all.
result "dot segments drop cookies" cookies_set /user/alice/../eve/setcookies ""

big_body() {
    local code
    code=$(head -c 104857600 /dev/zero |
        curl -sS -m 300 -o /dev/null -w '%{http_code}' -X PUT \
            -H "Content-Type: application/octet-stream" --data-binary @- "$base/user/alice/echo") || return 1
    [ "$code" = 200 ]
}
result "big body" big_body

[ "$failures" -eq 0 ]
