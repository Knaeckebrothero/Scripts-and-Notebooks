#!/usr/bin/env bash
# Creates a team's database in the student Postgres, or checks that it is there.
#
#   add-team-db.sh <db> <login>
#
# Creates, unless present:
#   - Secret team-<db> in namespace student-db (username=<login>, random password)
#   - the role <login> (LOGIN CREATEROLE, so the team creates its own agent roles)
#   - the database <db> owned by <login>, with the extensions vector and pg_trgm
# Running it again changes nothing. Kube context from KUBE_CONTEXT (default: current).
#
# Before the first run, create the superuser Secret once (the password is never shown):
#   openssl rand -hex 24 | tr -d '\n' |
#     kubectl create secret generic postgres-superuser -n student-db --from-file=password=/dev/stdin
#
# The team password, for handing over:
#   kubectl get secret team-<db> -n student-db -o jsonpath='{.data.password}' | base64 -d
set -euo pipefail

if [ $# -ne 2 ]; then
    echo "usage: $0 <db> <login>" >&2
    exit 2
fi
db=$1
login=$2
name_re='^[a-z_][a-z0-9_]{0,62}$'
if ! [[ $db =~ $name_re && $login =~ $name_re ]]; then
    echo "db and login must be lower-case identifiers (a-z, 0-9, _)" >&2
    exit 2
fi

ctx=()
[ -n "${KUBE_CONTEXT:-}" ] && ctx=(--context "$KUBE_CONTEXT")
kc() { kubectl "${ctx[@]}" -n student-db "$@"; }

secret=team-$db
new_secret=0
if kc get secret "$secret" >/dev/null 2>&1; then
    stored=$(kc get secret "$secret" -o jsonpath='{.data.username}' | base64 -d)
    if [ "$stored" != "$login" ]; then
        echo "Secret $secret belongs to login '$stored', not '$login'" >&2
        exit 1
    fi
else
    openssl rand -hex 24 | tr -d '\n' |
        kc create secret generic "$secret" --from-literal=username="$login" \
            --from-file=password=/dev/stdin >/dev/null
    new_secret=1
    echo "created Secret $secret"
fi

kc wait --for=condition=Ready pod/postgres-0 --timeout=180s >/dev/null

# psql reads the password from its own input (first line), so it never appears in
# arguments or output. Errors are terse and the session logs no statements.
{
    printf '\\set pw '
    kc get secret "$secret" -o jsonpath='{.data.password}' | base64 -d
    printf '\n'
    cat <<'SQL'
\set VERBOSITY terse
SET log_statement = 'none';
SET log_min_error_statement = 'panic';
SELECT format('CREATE ROLE %I LOGIN CREATEROLE PASSWORD %L', :'login', :'pw')
  WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'login') \gexec
\if :new_secret
SELECT format('ALTER ROLE %I PASSWORD %L', :'login', :'pw') \gexec
\endif
\unset pw
SELECT format('ALTER ROLE %I LOGIN CREATEROLE', :'login')
  WHERE NOT (SELECT rolcanlogin AND rolcreaterole FROM pg_roles WHERE rolname = :'login') \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'login')
  WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db') \gexec
\connect :"db"
SET client_min_messages = warning;
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
SQL
} | kc exec -i postgres-0 -- psql -U postgres -d postgres -q -X -v ON_ERROR_STOP=1 \
    -v login="$login" -v db="$db" -v new_secret="$new_secret"

echo "team database $db ready (login $login, password in Secret $secret)"
