#!/usr/bin/env bash
# Login helper for check-e2e.sh on the rig (dummy authenticator):
#
#   login-dummy.sh <base-url> <user>
#
# Logs in through the hub's login form and prints the path of a curl cookie jar.
# Password from RIG_PASSWORD (default: the rig's made-up password). Certificates are
# not verified (a local TLS test uses a self-signed one).
set -euo pipefail

base=${1%/}
user=$2
jar=$(mktemp "${TMPDIR:-/tmp}/jh-jar.XXXXXX")

curl -sS -k -f -m 30 -c "$jar" -b "$jar" -o /dev/null "$base/hub/login"
xsrf=$(awk '$6 == "_xsrf" { v = $7 } END { print v }' "$jar")
curl -sS -k -f -m 30 -c "$jar" -b "$jar" -o /dev/null -L \
    --data-urlencode "username=$user" \
    --data-urlencode "password=${RIG_PASSWORD:-rig-password}" \
    --data-urlencode "_xsrf=$xsrf" \
    "$base/hub/login"
echo "$jar"
