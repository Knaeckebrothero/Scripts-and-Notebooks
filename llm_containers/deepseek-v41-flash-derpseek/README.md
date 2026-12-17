# deepseek-v41-flash-derpseek

DeepSeek-V4.1-Flash-1017 on one NVIDIA DGX Station GB300 (arm64), served by the
[derpseek](https://github.com/chronarion/derpseek) engine as a container image with two systemd units.

This image is **not built by this repository's CI**: it is arm64, and its CUDA kernels are compiled on the
target machine. Build it there with the steps below.

## What is in the image

- the stock `vllm/vllm-openai:v0.32.0-aarch64` image, pinned by digest
- [derpseek](https://github.com/chronarion/derpseek) at commit `8afa271` and
  [dsv41](https://github.com/chronarion/dsv41) at commit `c542c5b`, copied to the paths that derpseek's own
  launcher bind-mounts (so the image runs what `derpseek.sh up exact` runs)
- one addition: dsv41's tool-parser overlay for tool arguments that contain DSML closers
  (`VLLM_DSV41_STRUCTURAL_DSML=0` switches it off)

No weights and no settings are in the image. dsv41's two prebuilt sidecar binaries are left out; everything
binary in the image is either from the vLLM base or compiled in step 2.

Licences: derpseek and dsv41 are MIT, the kernels they vendor are MIT and Apache-2.0, the parser overlay and
vLLM are Apache-2.0. Their licence and notice files are in the image under `/engine` and `/derpseek`.

## Build

```bash
# 1. sources at the pinned commits
git clone https://github.com/chronarion/derpseek /srv/src/derpseek
git -C /srv/src/derpseek checkout 8afa27103bc421deca41566830ca10bf43d3574a
git clone https://github.com/chronarion/dsv41 /srv/src/dsv41
git -C /srv/src/dsv41 checkout c542c5b3ef3d1f8a7a48b00d3ec3c856c7811e18

# 2. base image and kernels (nvcc inside the base image; needs no GPU and no network)
docker pull vllm/vllm-openai:v0.32.0-aarch64   # sha256:6ff5ff0ddf3658d2c2d677dac5ca2d4726ce0156b4371166d918181b210bd4bc
(cd /srv/src/dsv41 && ./build.sh)

# 3. the image (docker build with --network none; context and log in /srv/build/ds-image)
sudo ./build-image.sh          # -> deepseek-v41-flash-derpseek:1.9-2 (1.9-2 = 1.9-1 + PROMPT_TOKENS_DETAILS in entrypoint.sh)
```

`build-image.sh` refuses to build if a checkout is not at its pinned commit or has changed files.
`verify-image.py <tag> <docker-inspect.json> [engine.env]` compares the image file by file with the sources
and its start command with a container started by derpseek's own launcher (`docker inspect derpseek`).

## Run

Host requirements are derpseek's (see its README): the `-1017` weights
([deepseek-ai/DeepSeek-V4.1-Flash-1017](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1017)) and about
350 GB of free host memory.

| File | Install as |
|---|---|
| `entrypoint.sh` | in the image (done by the build) |
| `ds-net.sh`, `ds-ready.sh`, `ds-memguard.sh`, `ds-wait-gpu.sh`, `ds-stack.sh`, `forwarder.py`, `ds_check.py`, `quality_probe.py`, `keytest.py` | `/opt/deepseek-vllm/derpseek/` |
| `unit.env`, `engine.env`, `forwarder.env` | `/etc/deepseek-derpseek/` (set `GPU` in `unit.env`; fill in the addresses in `forwarder.env`) |
| `deepseek-derpseek.service`, `deepseek-derpseek-memguard.service`, `deepseek-forwarder.service` | `/etc/systemd/system/` |

```bash
# the two keys (API, metrics only): root-only files, never in git
sudo install -d -m 0700 /etc/deepseek-derpseek/keys
for k in api metrics; do sudo sh -c "umask 077; python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > /etc/deepseek-derpseek/keys/$k.key"; done
sudo systemctl daemon-reload
sudo systemctl enable --now deepseek-derpseek deepseek-forwarder   # about 10 minutes the first time, about 5.5 later
python3 ds_check.py --base http://127.0.0.1:8000 --window 400000   # API checks through the forwarder
python3 quality_probe.py --base http://127.0.0.1:8000 --label ours --runs 2 --out ours.json   # 66 questions with known answers
```

Boot: the engine unit has `DefaultDependencies=no`, so `multi-user.target` does not wait for the engine's
5.5-minute start. With the default dependencies the boot deadlocks on this machine: the GPU's CDI entry is written by
`nvidia-cdi-refresh.service`, which runs only after `multi-user.target`, and `ds-wait-gpu.sh` waits for that entry.
After a power-on the API answers about 9 minutes after the host comes up.

Firewall: the forwarder binds the host's address, so a host firewall covers it (we use ufw: deny incoming; SSH;
port 8000 only from the router and from the metrics reader). The engine container publishes no ports.

How it is laid out:

- **Engine container** (`deepseek-derpseek.service`): on an internal Docker network with no route out, at
  `172.31.250.2:8112`. It cannot open connections to the host or to other machines.
- **Forwarder** (`deepseek-forwarder.service`, `forwarder.py`, Python standard library, runs without root): the
  only door to the engine. It passes only the OpenAI-compatible paths, `/health` and `/metrics`, checks the
  source address, lets `DSF_MAX_ACTIVE` generation requests through at once (further ones wait in line), and
  closes the engine's request when a client leaves. It logs one line per request and never the content.
- **Keys:** every request except `GET /health` needs `Authorization: Bearer <key>` (constant-time check, 401 with
  `WWW-Authenticate: Bearer` otherwise). The API key opens everything, the metrics key only `GET /metrics`. The key
  files reach the forwarder's throwaway user through systemd credentials; without them the forwarder does not start.
  The header is never passed on to the engine or logged. `DSF_KEY_EXEMPT` lists addresses that need no key (here:
  this host and the isolated network, for the checks). `keytest.py` tests all of this against a fake engine.
- **Stack record:** `ds-stack.sh` (run by `ds-ready.sh`) writes the running image, the engine's exact start command
  (hash), the settings files and the weights' revision to `/run/deepseek-derpseek/stack.json`. The forwarder adds its
  own hashes and serves the record as `GET /stack` and as the metric `dsfwd_stack_info{stack_id=…}`. The `stack_id`
  stays the same over restarts as long as nothing in the stack changes.

Settings worth knowing (`engine.env`, `forwarder.env`):

| Setting | Meaning |
|---|---|
| `ROWMAP`, `DERPSEEK_STAGE` | derpseek's split of GPU memory between experts, prompt staging and the KV cache |
| `KV_CACHE_BYTES` | fixed size of the KV cache; without it vLLM takes whatever its start-up trial leaves |
| `MAXLEN` | `--max-model-len` (the context limit, prompt and answer together). A prompt above it, or a `max_tokens` above it, gets HTTP 400; a `max_tokens` that is merely larger than the room left is accepted, and the answer ends at the limit |
| `DSF_LISTEN`, `DSF_ALLOW_API`, `DSF_ALLOW_METRICS` | where the forwarder listens and who may use it |
| `DSF_MAX_ACTIVE`, `DSF_MAX_WAITING` | requests at the engine at once, and the length of the waiting line |

`acceptance/` holds the scripts of our acceptance run (API checks, agent benchmark cells, a 12-hour stress
test). They use the benchmark scripts of `../deepseek-v41-flash-vllm`.

## Status (November 2026)

In production on one DGX Station GB300 since 22 November 2026, with `MAXLEN=400000` and eight requests at once.
The image passed its acceptance run: eight agents with 385k-token contexts get 933–947 tokens/s in total, about
140 each (the stock vLLM recipe: about 220 in total, 29 each), a new 385k context is read in 5.7 s, and a
12-hour stress test with eight tool-calling agents ran without preemptions, errors or allocation warnings. On a
66-question check at temperature 0 it gave the same answers as the stock server.
