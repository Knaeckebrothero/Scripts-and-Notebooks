#!/usr/bin/env bash
# Checks the model door (Service llm in namespace jupyterhub).
#
#   check-door.sh --mode=rig    door in front of tests/fixtures/fake-upstream.yaml,
#                               hub key "rig-hub-key" (tests/rig/door)
#   check-door.sh --mode=host   door in front of the real router; needs
#                               DOOR_CHAT_MODEL  a chat model the hub key allows
#                               DOOR_EMBED_MODEL an embedding model it does not allow
#
# Requests are sent with curl from probe pods in namespace jupyterhub, one labelled
# like a student server and one without labels. Kube context from KUBE_CONTEXT
# (default: the current one). Probe pods are deleted on exit.
# Prints "ok <check>" or "FAIL <check>"; exit status 1 if any check failed.
set -uo pipefail

case ${1:-} in
--mode=rig) mode=rig ;;
--mode=host)
    mode=host
    : "${DOOR_CHAT_MODEL:?set DOOR_CHAT_MODEL}" "${DOOR_EMBED_MODEL:?set DOOR_EMBED_MODEL}"
    ;;
*)
    echo "usage: $0 --mode=rig|host" >&2
    exit 2
    ;;
esac

ctx=()
[ -n "${KUBE_CONTEXT:-}" ] && ctx=(--context "$KUBE_CONTEXT")
kc() { kubectl "${ctx[@]}" -n jupyterhub "$@"; }

DOOR=http://llm.jupyterhub.svc.cluster.local
suffix=$RANDOM
failures=0

cleanup() { kc delete pod -l "jh-check-run=$suffix" --wait=false --ignore-not-found >/dev/null 2>&1; }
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

# Probe image: the door's own nginx image (it has curl).
image=$(kc get deployment llm -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)
image=${image:-docker.io/library/nginx:1.27-alpine}

probe() { # probe <name> [labels]: start a pod that sleeps; echo its name
    local name=$1-$suffix labels=jh-check-run=$suffix${2:+,$2}
    kc run "$name" --image="$image" --restart=Never --labels="$labels" \
        --command -- sleep 600 >/dev/null 2>&1 || return 1
    kc wait --for=condition=Ready "pod/$name" --timeout=120s >/dev/null 2>&1 || return 1
    echo "$name"
}

student=$(probe door-probe component=singleuser-server)
other=$(probe door-probe-other)

door() { # door <curl args...>: curl from the student probe
    [ -n "$student" ] || return 1
    kc exec "$student" -- curl -sS -m 60 "$@"
}

body_is() { # body_is <expected> <curl args...>
    local want=$1
    shift
    [ "$(door "$@")" = "$want" ]
}

status_is() { # status_is <code> <curl args...>
    local want=$1
    shift
    [ "$(door -o /dev/null -w '%{http_code}' "$@")" = "$want" ]
}

others_refused() {
    door -f "$DOOR/healthz" || return 1
    [ -n "$other" ] || return 1
    ! kc exec "$other" -- curl -sS -m 5 "$DOOR/healthz"
}

if [ "$mode" = rig ]; then
    result "no key → hub key" body_is "Bearer rig-hub-key" "$DOOR/v1/x"
    result "placeholder → hub key" body_is "Bearer rig-hub-key" \
        -H "Authorization: Bearer jupyterhub-door" "$DOOR/v1/x"
    result "empty key → hub key" body_is "Bearer rig-hub-key" \
        -H "Authorization: Bearer " "$DOOR/v1/x"
    result "placeholder in any case → hub key" body_is "Bearer rig-hub-key" \
        -H "Authorization: bearer JupyterHub-Door" "$DOOR/v1/x"
    result "own key passes" body_is "Bearer sk-student-1" \
        -H "Authorization: Bearer sk-student-1" "$DOOR/v1/x"
    result "others refused" others_refused
else
    chat='{"model":"'$DOOR_CHAT_MODEL'","messages":[{"role":"user","content":"Reply with ok."}],"max_tokens":16'
    json=(-H "Content-Type: application/json")
    result "others refused" others_refused
    result "chat without key" status_is 200 "${json[@]}" -d "$chat}" "$DOOR/v1/chat/completions"
    result "embeddings refused" status_is 403 "${json[@]}" \
        -d '{"model":"'"$DOOR_EMBED_MODEL"'","input":"x"}' "$DOOR/v1/embeddings"
    result "invalid own key" status_is 401 "${json[@]}" -H "Authorization: Bearer sk-invalid" \
        -d "$chat}" "$DOOR/v1/chat/completions"
    streams() { grep -q '^data:' < <(door -N "${json[@]}" -d "$chat,\"stream\":true}" "$DOOR/v1/chat/completions"); }
    result "streaming" streams
fi

[ "$failures" -eq 0 ]
