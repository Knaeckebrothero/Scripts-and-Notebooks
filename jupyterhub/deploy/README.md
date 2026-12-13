# JupyterHub on a single-node k3s site

Generic files for running JupyterHub with the [notebook image](../notebook-image/README.md)
in a k3s cluster that also runs other things, behind a host nginx that serves other
services on the same address. Site details (addresses, Keycloak realm, image tag, storage
class, models, keys) live in a site overlay kept outside this repository.

```
browser ──TLS──▶ host nginx ──▶ hub-gate ──▶ proxy-public ──▶ hub / user servers
                 (nginx/)       (gate/)       (chart)            │
                                                                 ├──▶ llm (door/) ──▶ model router
                                                                 └──▶ postgres (student-db/)
```

| Piece | What it does |
|---|---|
| `hub/namespace/` | Namespace `jupyterhub` with a quota and default limits |
| `hub/values.yaml` | Zero to JupyterHub 4.5.0 values (JupyterHub 5.5): Keycloak login, the image, limits, idle culling, network rules |
| `hub/site.example.yaml` | Every key a site file must set |
| `door/` | Model door: student servers use `http://llm/v1`; keyless requests get the hub's router key, a student's own key passes |
| `gate/` | Hub gate: passes only JupyterHub's own cookies, because browsers share cookies across ports of one address |
| `student-db/` | One Postgres 18 with pgvector for all student teams; `add-team-db.sh` adds a team |
| `nginx/jupyterhub.conf.template` | TLS server block for the host's nginx, forwarding to the gate |
| `tests/` | Check scripts and a throwaway k3d cluster to run them on |

The image pins JupyterHub 5.5, so the chart stays on 4.4.x/4.5.x until the chart with
JupyterHub 6 is final; then image and chart move together.

## Site overlay

A site keeps, outside this repository, next to a copy of this directory:

- `hub-site.yaml`: the keys of `hub/site.example.yaml` (OAuth URLs, image tag, storage
  class, Jupyternaut model, the check service).
- `door/kustomization.yaml`: `resources: [../../deploy/door]`, ConfigMap `llm-door-site`
  with `ROUTER_UPSTREAM`, and an egress patch to the router's address and port.
- `gate/kustomization.yaml`: `resources: [../../deploy/gate]`, ConfigMap `hub-gate-site`
  with `GATE_UPSTREAM=http://proxy-public.jupyterhub.svc.cluster.local`, a fixed
  `spec.clusterIP` for the Service, and an ingress rule for the addresses the host's nginx
  connects from.
- Optionally a NetworkPolicy with the networks students may reach beyond the internet
  (see the end of `hub/site.example.yaml`).

Secrets are created on the cluster and never written to files in the overlay.

## Deploying

In this order (each step needs the previous one):

1. **Namespace:** `kubectl apply -k hub/namespace`
2. **Secrets** in `jupyterhub`, values piped in, never on a command line:
   - `jupyterhub-oidc`, key `OAUTH_CLIENT_SECRET`: the Keycloak client's secret;
   - `llm-door-key`, key `ROUTER_KEY`: the hub's router key, for example
     `kubectl create secret generic llm-door-key -n jupyterhub --from-file=ROUTER_KEY=<key file>`
     (the file holds the key without a trailing newline).
3. **Door:** `kubectl apply -k <site>/door`
4. **Gate:** `kubectl apply -k <site>/gate` (it starts before the hub exists and finds the
   proxy once it is there)
5. **Chart:**
   ```bash
   helm upgrade --install jupyterhub jupyterhub/jupyterhub --version 4.5.0 -n jupyterhub \
     -f hub/values.yaml -f <site>/hub-site.yaml --wait --timeout 15m
   ```
   Pull the notebook image on the node first (`k3s crictl pull <image>:<tag>`): it is
   several GB, and a first start that has to pull it can run into the start timeout.
6. **Host nginx:** mount `nginx/jupyterhub.conf.template` into `/etc/nginx/templates/` and
   set `JUPYTERHUB_LISTEN` and `JUPYTERHUB_UPSTREAM=http://<gate cluster IP>:80`. The block
   expects the `map $http_upgrade $connection_upgrade` and the certificate paths of the
   router's server block.

## Student Postgres

```bash
kubectl apply -k student-db          # after creating Secret postgres-superuser, see add-team-db.sh
student-db/add-team-db.sh <db> <login>
kubectl get secret team-<db> -n student-db -o jsonpath='{.data.password}' | base64 -d
```

The server is `postgres.student-db.svc.cluster.local:5432`, reachable from student servers
and from the namespace `srw` only. The team login owns its database and may create roles,
so a team creates its own restricted role for an agent. Running `add-team-db.sh` again
changes nothing.

## Testing

On a throwaway k3d cluster (Docker), with the image built locally as
`localhost/jupyter-notebook:pin55`:

```bash
tests/rig.sh up
export KUBE_CONTEXT=k3d-jh-rig
K="kubectl --context $KUBE_CONTEXT"

# Student Postgres
$K apply -f student-db/namespace.yaml
openssl rand -hex 24 | tr -d '\n' |
  $K create secret generic postgres-superuser -n student-db --from-file=password=/dev/stdin
$K apply -k student-db && $K -n student-db rollout status statefulset/postgres
student-db/add-team-db.sh <db> <login>
tests/check-student-db.sh <db> <login> --srw=create

# Door and gate in front of the fake upstream
$K apply -f tests/fixtures/fake-upstream.yaml
$K apply -k tests/rig/door && tests/check-door.sh --mode=rig
$K apply -k tests/rig/gate-test
$K -n jupyterhub port-forward svc/hub-gate-test 18080:80 &
tests/check-gate.sh http://127.0.0.1:18080

# The hub behind the gate
$K apply -k hub/namespace && $K apply -k tests/rig/gate
$K -n jupyterhub create secret generic jupyterhub-oidc --from-literal=OAUTH_CLIENT_SECRET=unused
helm --kube-context $KUBE_CONTEXT upgrade --install jupyterhub jupyterhub/jupyterhub \
  --version 4.5.0 -n jupyterhub -f hub/values.yaml -f tests/rig/hub-rig.yaml --wait --timeout 15m
HUB_SERVICE=rig-check TEST_USERS="alice max.müller" DOOR_EXPECT="Bearer rig-hub-key" \
  SRW_MODE=create tests/check-hub.sh
$K -n jupyterhub port-forward svc/hub-gate 18081:80 &
TEST_USERS="alice max.müller" tests/check-e2e.sh http://127.0.0.1:18081 tests/rig/login-dummy.sh

tests/rig.sh down
```

On a site, the same checks run against the real pieces: `check-student-db.sh … --srw=exec-agent`
(reads from a running SRW pod, creates nothing there), `check-door.sh --mode=host`,
`check-hub.sh` with the site's check service, `check-gate.sh` through a `-test` gate in front of
the fake upstream, and `check-e2e.sh https://<hub address> kc_login.py`.
