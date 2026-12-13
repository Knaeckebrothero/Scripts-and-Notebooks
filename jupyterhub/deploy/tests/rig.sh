#!/usr/bin/env bash
# Throwaway k3d cluster "jh-rig" for testing the JupyterHub deployment locally.
#
#   rig.sh up     create the cluster (k3s like the host: no Traefik, no ServiceLB),
#                 load the notebook image, create the namespaces the checks expect
#   rig.sh down   delete the cluster
#
# Touches only the cluster jh-rig and its kube context k3d-jh-rig; the current
# kube context is left as it is. The node shares the workstation's disk, so the
# kubelet's image clean-up and disk eviction thresholds are raised (a nearly full
# disk would otherwise delete the multi-GB notebook image), and the image is pinned.
#
# Environment:
#   K3S_IMAGE       k3s node image (default: the host's k3s version)
#   NOTEBOOK_IMAGE  notebook image to load (default: localhost/jupyter-notebook:pin55)
#   IMAGE_ENGINE    engine that holds NOTEBOOK_IMAGE: podman or docker (default: podman)
#   NODE_ENGINE     engine k3d runs on (default: docker)
set -euo pipefail

CLUSTER=jh-rig
CONTEXT=k3d-$CLUSTER
NODE=k3d-$CLUSTER-server-0
K3S_IMAGE=${K3S_IMAGE:-rancher/k3s:v1.36.7-k3s1}
NOTEBOOK_IMAGE=${NOTEBOOK_IMAGE:-localhost/jupyter-notebook:pin55}
IMAGE_ENGINE=${IMAGE_ENGINE:-podman}
NODE_ENGINE=${NODE_ENGINE:-docker}

kc() { kubectl --context "$CONTEXT" "$@"; }

cluster_exists() {
    k3d cluster list -o json | jq -e --arg n "$CLUSTER" 'any(.[]; .name == $n)' >/dev/null
}

# Load the notebook image into the node's containerd, unless the same image is there.
load_image() {
    local want have
    want=$("$IMAGE_ENGINE" image inspect --format '{{.Id}}' "$NOTEBOOK_IMAGE")
    want=sha256:${want#sha256:}
    have=$("$NODE_ENGINE" exec "$NODE" crictl inspecti -o json "$NOTEBOOK_IMAGE" 2>/dev/null |
        jq -r '.status.id' || true)
    if [ "$want" = "$have" ]; then
        echo "image $NOTEBOOK_IMAGE already loaded"
    else
        echo "loading $NOTEBOOK_IMAGE into $CLUSTER (several GB, takes a few minutes)"
        "$IMAGE_ENGINE" save "$NOTEBOOK_IMAGE" |
            "$NODE_ENGINE" exec -i "$NODE" ctr -n k8s.io images import -
    fi
    # Pinned images are never removed by the kubelet's image garbage collection.
    "$NODE_ENGINE" exec "$NODE" ctr -n k8s.io images label "$NOTEBOOK_IMAGE" \
        io.cri-containerd.pinned=pinned >/dev/null
}

up() {
    if cluster_exists; then
        echo "cluster $CLUSTER exists"
    else
        k3d cluster create "$CLUSTER" --servers 1 --agents 0 --no-lb \
            --image "$K3S_IMAGE" \
            --k3s-arg "--disable=traefik@server:0" \
            --k3s-arg "--disable=servicelb@server:0" \
            --k3s-arg "--kubelet-arg=image-gc-high-threshold=99@server:0" \
            --k3s-arg "--kubelet-arg=image-gc-low-threshold=98@server:0" \
            --k3s-arg "--kubelet-arg=eviction-hard=imagefs.available<1%,nodefs.available<1%@server:0" \
            --kubeconfig-update-default --kubeconfig-switch-context=false \
            --wait
    fi
    kc wait --for=condition=Ready node --all --timeout=180s
    load_image
    # srw stands in for SRW's namespace; jupyterhub gets its quota from hub/namespace later.
    for ns in srw jupyterhub; do
        kc create namespace "$ns" --dry-run=client -o yaml | kc apply -f - >/dev/null
    done
    kc get nodes
}

down() {
    if cluster_exists; then
        k3d cluster delete "$CLUSTER"
    else
        echo "cluster $CLUSTER does not exist"
    fi
}

case ${1:-} in
up) up ;;
down) down ;;
*)
    echo "usage: $0 up|down" >&2
    exit 2
    ;;
esac
