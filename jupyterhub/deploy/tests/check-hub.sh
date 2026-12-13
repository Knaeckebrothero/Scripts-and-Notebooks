#!/usr/bin/env bash
# Checks the hub through its API and inside the user pods.
#
#   KUBE_CONTEXT=...  HUB_SERVICE=<service>  TEST_USERS="alice max.müller"  check-hub.sh
#
# HUB_SERVICE   a hub.services entry without a token (the chart generates one into
#               Secret hub) and a role with the scopes admin:servers, admin:users,
#               admin:server_state, access:servers, read:users
# TEST_USERS    users to start servers for (created through the API if missing)
# DOOR_EXPECT   optional: the exact body the door answers to /v1/x (test clusters)
# SRW_MODE      create: start a listening probe pod in namespace srw (test clusters);
#               existing (default): use a running SRW pod and its first port, read-only
#
# The API token is read from the Secret into a variable and handed to curl through a
# file descriptor; it never appears in arguments or output. Prints "ok <check>" or
# "FAIL <check>" (and "info" lines); exit status 1 if any check failed.
set -uo pipefail

: "${HUB_SERVICE:?set HUB_SERVICE}" "${TEST_USERS:?set TEST_USERS}"
SRW_MODE=${SRW_MODE:-existing}

ctx=()
[ -n "${KUBE_CONTEXT:-}" ] && ctx=(--context "$KUBE_CONTEXT")
kc() { kubectl "${ctx[@]}" -n jupyterhub "$@"; }

suffix=$RANDOM
failures=0
port=$((18100 + RANDOM % 800))
hub=http://127.0.0.1:$port
pf_pid=

cleanup() {
    [ -n "$pf_pid" ] && kill "$pf_pid" 2>/dev/null
    kubectl "${ctx[@]}" delete pod -A -l "jh-check-run=$suffix" --wait=false --ignore-not-found >/dev/null 2>&1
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

token=$(kc get secret hub -o "jsonpath={.data.hub\.services\.$HUB_SERVICE\.apiToken}" 2>/dev/null | base64 -d)

api() { # api <method> <path> [curl args...]: prints the body, fails on HTTP errors
    [ -n "$token" ] || return 1
    curl -sS -f -m 30 -X "$1" -H @<(printf 'Authorization: token %s\n' "$token") "$hub$2" "${@:3}"
}

port_forward() {
    [ -n "$pf_pid" ] && kill "$pf_pid" 2>/dev/null
    kc port-forward svc/proxy-public "$port:80" >/dev/null 2>&1 &
    pf_pid=$!
    timeout 30 bash -c "until curl -s -o /dev/null $hub/hub/health; do sleep 1; done"
}

enc() { python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"; }

user_json() { api GET "/hub/api/users/$(enc "$1")"; }

ensure_user() { user_json "$1" >/dev/null 2>&1 || api POST "/hub/api/users/$(enc "$1")" >/dev/null; }

server_field() { # server_field <user> <jq path below the default server>
    user_json "$1" | jq -er ".servers[\"\"]$2 // empty"
}

wait_ready() { # wait_ready <user> <seconds>
    local end=$((SECONDS + $2))
    until [ "$(server_field "$1" .ready 2>/dev/null)" = true ]; do
        [ $SECONDS -lt $end ] || return 1
        sleep 3
    done
}

wait_stopped() { # wait_stopped <user> <seconds>
    local end=$((SECONDS + $2))
    while user_json "$1" | jq -e '.servers[""]' >/dev/null 2>&1; do
        [ $SECONDS -lt $end ] || return 1
        sleep 3
    done
}

start_server() { # start_server <user>: 201/202 start it, 400 means it is already running
    local code
    code=$(api POST "/hub/api/users/$(enc "$1")/server" -o /dev/null -w '%{http_code}' 2>/dev/null)
    case $code in 201 | 202 | 400) wait_ready "$1" 600 ;; *) return 1 ;; esac
}

stop_server() {
    api DELETE "/hub/api/users/$(enc "$1")/server" >/dev/null 2>&1
    wait_stopped "$1" 300
}

pod_of() { server_field "$1" .state.pod_name; }

in_pod() { # in_pod <user> <command...>
    local pod
    pod=$(pod_of "$1") || return 1
    shift
    kc exec "$pod" -c notebook -- "$@"
}

tcp() { # tcp <user> <host> <port>: connect from the user's pod within 5 s
    in_pod "$1" python3 -c 'import socket, sys; socket.create_connection((sys.argv[1], int(sys.argv[2])), 5)' "$2" "$3"
}

srw_target() { # an address in namespace srw that listens: "ip port"
    if [ "$SRW_MODE" = create ]; then
        local name=srw-probe-$suffix
        kubectl "${ctx[@]}" -n srw run "$name" --image=docker.io/library/nginx:1.27-alpine \
            --restart=Never --labels="jh-check-run=$suffix" >/dev/null 2>&1 || return 1
        kubectl "${ctx[@]}" -n srw wait --for=condition=Ready "pod/$name" --timeout=120s >/dev/null 2>&1 || return 1
        echo "$(kubectl "${ctx[@]}" -n srw get pod "$name" -o jsonpath='{.status.podIP}') 80"
    else
        kubectl "${ctx[@]}" -n srw get pods --field-selector=status.phase=Running -o json |
            jq -r 'first(.items[] | select(.spec.containers[0].ports[0].containerPort != null)
                   | "\(.status.podIP) \(.spec.containers[0].ports[0].containerPort)") // empty'
    fi
}

# --- per user -----------------------------------------------------------------

port_forward || echo "info proxy-public not reachable"
read -r srw_ip srw_port <<<"$(srw_target)"

for user in $TEST_USERS; do
    ensure_user "$user" >/dev/null 2>&1
    t0=$SECONDS
    if start_server "$user"; then
        echo "ok   spawn $user ($((SECONDS - t0)) s)"
    else
        echo "FAIL spawn $user"
        failures=$((failures + 1))
    fi

    version() {
        local v
        v=$(in_pod "$user" jupyterhub-singleuser --version) && grep -Eq '^5\.5\.' <<<"$v"
    }
    result "version $user" version

    result "no gpu $user" in_pod "$user" test ! -e /dev/nvidia0

    env_ok() {
        [ "$(in_pod "$user" printenv OPENAI_BASE_URL)" = http://llm/v1 ] &&
            [ "$(in_pod "$user" printenv OPENAI_API_BASE)" = http://llm/v1 ] &&
            [ "$(in_pod "$user" printenv OPENAI_API_KEY)" = jupyterhub-door ]
    }
    result "env $user" env_ok

    idle_config() {
        in_pod "$user" python3 -c '
import json
c = json.load(open("/usr/local/etc/jupyter/jupyter_server_config.json"))
k = c["MappingKernelManager"]
assert k["cull_idle_timeout"] == 43200 and k["cull_interval"] == 300
assert c["JupyternautExtension"]["initial_language_model"]'
    }
    result "idle config $user" idle_config

    kernels() {
        local list
        list=$(in_pod "$user" jupyter kernelspec list) || return 1
        grep -Eq '^ *python3 ' <<<"$list" && grep -Eq '^ *ir ' <<<"$list"
    }
    result "kernels $user" kernels

    door() {
        local body
        body=$(in_pod "$user" curl -sS -m 10 http://llm/v1/x) || return 1
        [ -z "${DOOR_EXPECT:-}" ] || [ "$body" = "$DOOR_EXPECT" ]
    }
    result "door reachable $user" door

    result "db reachable $user" tcp "$user" postgres.student-db.svc.cluster.local 5432

    blocked() {
        [ -n "${srw_ip:-}" ] && in_pod "$user" true || return 1
        ! tcp "$user" kubernetes.default.svc 443 && ! tcp "$user" "$srw_ip" "$srw_port"
    }
    result "blocked $user" blocked

    persists() {
        in_pod "$user" sh -c 'echo kept > ~/persist.txt' || return 1
        stop_server "$user" && start_server "$user" || return 1
        [ "$(in_pod "$user" cat /home/jovyan/persist.txt)" = kept ]
    }
    result "home persists $user" persists
done

# --- namespace ----------------------------------------------------------------

quota() { # kubectl exits non-zero on the refusal, so look at its output only
    local out
    out=$(kc apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: quota-probe-$suffix
spec:
  containers:
    - name: c
      image: docker.io/library/nginx:1.27-alpine
      resources:
        requests: {cpu: 100m, memory: 64Mi}
        limits: {cpu: "25", memory: 64Mi}
EOF
    )
    grep -q 'exceeded quota' <<<"$out"
}
result "quota" quota

upgrade_keeps_servers() {
    local first uid_before uid_after chart version
    first=${TEST_USERS%% *}
    uid_before=$(kc get pod "$(pod_of "$first")" -o jsonpath='{.metadata.uid}') || return 1
    chart=$(helm "${ctx[@]/--context/--kube-context}" -n jupyterhub list -o json |
        jq -r '.[] | select(.name == "jupyterhub") | .chart') || return 1
    version=${chart#jupyterhub-}
    helm "${ctx[@]/--context/--kube-context}" -n jupyterhub upgrade jupyterhub jupyterhub \
        --repo https://hub.jupyter.org/helm-chart/ --version "$version" --reuse-values \
        --set-string "hub.annotations.jh-check-restart=$(date +%s)" --wait --timeout 10m || return 1
    kc rollout status deploy/hub --timeout=300s || return 1
    port_forward || return 1
    uid_after=$(kc get pod "$(pod_of "$first")" -o jsonpath='{.metadata.uid}') || return 1
    [ "$uid_before" = "$uid_after" ] &&
        api GET "/user/$(enc "$first")/api/status" >/dev/null
}
result "upgrade keeps servers" upgrade_keeps_servers

[ "$failures" -eq 0 ]
