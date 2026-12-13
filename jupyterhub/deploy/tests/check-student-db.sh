#!/usr/bin/env bash
# Checks the student Postgres in namespace student-db.
#
#   check-student-db.sh <db> <login> --srw=create|exec-agent
#
#   --srw=create      start a probe pod in namespace srw (test clusters)
#   --srw=exec-agent  connect from inside a running SRW agent pod (production: SRW is
#                     only read from, nothing is created in its namespace)
#
# Kube context from KUBE_CONTEXT (default: the current one). Probe pods are deleted
# on exit. The team password is read from Secret team-<db> and passed on stdin only.
# Prints "ok <check>" or "FAIL <check>"; exit status 1 if any check failed.
set -uo pipefail

if [ $# -ne 3 ] || [[ $3 != --srw=create && $3 != --srw=exec-agent ]]; then
    echo "usage: $0 <db> <login> --srw=create|exec-agent" >&2
    exit 2
fi
db=$1
login=$2
srw_mode=${3#--srw=}

ctx=()
[ -n "${KUBE_CONTEXT:-}" ] && ctx=(--context "$KUBE_CONTEXT")
kc() { kubectl "${ctx[@]}" "$@"; }

PG_HOST=postgres.student-db.svc.cluster.local
suffix=$RANDOM
failures=0

# Probe pods carry the label jh-check-run=<suffix> (they are started in subshells,
# so the label, not a list, is what finds them again).
cleanup() {
    kc delete pod -A -l "jh-check-run=$suffix" --wait=false --ignore-not-found >/dev/null 2>&1
}
trap cleanup EXIT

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

# The probe image is the server's own image (it has psql and pg_isready).
image=$(kc -n student-db get statefulset postgres \
    -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)
image=${image:-docker.io/pgvector/pgvector:0.8.1-pg18}

probe() { # probe <namespace> <name> [labels]: start a pod that sleeps; echo its ns/name
    local ns=$1 name=$2-$suffix labels=jh-check-run=$suffix${3:+,$3}
    kc run "$name" -n "$ns" --image="$image" --restart=Never \
        --labels="$labels" --command -- sleep 600 >/dev/null 2>&1 || return 1
    kc wait --for=condition=Ready "pod/$name" -n "$ns" --timeout=180s >/dev/null 2>&1 || return 1
    echo "$ns/$name"
}

team_password() {
    kc -n student-db get secret "team-$db" -o jsonpath='{.data.password}' | base64 -d
}

team_sql() { # team_sql <sql>: run SQL as the team login from the student probe; prints rows
    [ -n "$student" ] || return 1
    team_password | kc exec -i -n "${student%%/*}" "${student#*/}" -- sh -c \
        'PGPASSWORD=$(cat) PGCONNECT_TIMEOUT=5 psql -h "$1" -U "$2" -d "$3" -v ON_ERROR_STOP=1 -Atc "$4"' \
        sh "$PG_HOST" "$login" "$db" "$1"
}

reachable_from() { # reachable_from <ns/pod>: the server answers within 5 s
    [ -n "$1" ] || return 1
    kc exec -n "${1%%/*}" "${1#*/}" -- pg_isready -h "$PG_HOST" -p 5432 -t 5
}

# --- checks -------------------------------------------------------------------

student=$(probe jupyterhub db-probe component=singleuser-server)

connects() { [ "$(team_sql 'SELECT current_user')" = "$login" ]; }
result "team login connects" connects

extensions() {
    local ext
    ext=$(team_sql 'SELECT extname FROM pg_extension') || return 1
    grep -qx vector <<<"$ext" && grep -qx pg_trgm <<<"$ext"
}
result "extensions" extensions

hnsw() { team_sql 'CREATE TEMP TABLE t (v vector(3)); CREATE INDEX ON t USING hnsw (v vector_l2_ops)'; }
result "hnsw index" hnsw

create_roles() { team_sql "CREATE ROLE probe_agent_$suffix NOLOGIN; DROP ROLE probe_agent_$suffix"; }
result "team can create roles" create_roles

srw_reaches() {
    if [ "$srw_mode" = create ]; then
        reachable_from "$(probe srw db-probe)"
    else
        local pod
        pod=$(kc -n srw get pods -l app.kubernetes.io/component=agent-stateless \
            --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}') || return 1
        [ -n "$pod" ] || return 1
        kc -n srw exec "$pod" -- python3 -c \
            "import socket; socket.create_connection(('$PG_HOST', 5432), 5)"
    fi
}
result "srw reaches it" srw_reaches

# Only meaningful when an allowed pod reaches the server.
others_refused() {
    reachable_from "$student" || return 1
    ! reachable_from "$(probe default db-probe)"
}
result "others refused" others_refused

[ "$failures" -eq 0 ]
