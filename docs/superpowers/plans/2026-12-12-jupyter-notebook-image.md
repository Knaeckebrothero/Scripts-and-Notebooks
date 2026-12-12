# Shared Jupyter Notebook Image Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A notebook image for JupyterHub (OCR/PDF tools, database clients, Jupyter AI and other extras) and a GitHub Actions workflow that tests it and publishes it to GHCR.

**Architecture:** One Dockerfile on top of a pinned Jupyter Docker Stacks `datascience-notebook` tag. A two-part smoke test (checks run inside the container, plus a host-side runner that also starts the server) gates every publish; the same script runs locally with podman and in CI with docker. The workflow follows the model router's rules: pull requests build and test only, `main` publishes `sha-<short>`, a release tag adds `vX.Y.Z` and `latest`.

**Tech Stack:** Docker/Podman, Ubuntu 26.04 apt, conda-forge via mamba, pip, Bash, GitHub Actions (`docker/build-push-action`, `docker/metadata-action`).

**Spec:** `docs/superpowers/specs/2026-12-12-jupyter-notebook-image-design.md`

## Global Constraints

- Location: `jupyterhub/notebook-image/`. Image: `ghcr.io/knaeckebrothero/jupyter-notebook`. Workflow: `.github/workflows/jupyter-notebook.yml`.
- Base: `quay.io/jupyter/datascience-notebook`, pinned to the dated tag `2026-12-07` (Ubuntu 26.04, Python 3.14). Never `latest`.
- The image ends as `jovyan` (UID 1000), without root and without `sudo` for users.
- amd64 only.
- No site data anywhere (addresses, keys, certificates, account names): the repository is public. Model endpoint, router key and CA are set by each site's deployment, not the image.
- Tags: `sha-<short>` on `main` and release; `vX.Y.Z` and `latest` **only** on a release tag `jupyter-notebook-vX.Y.Z`. Pull requests never push.
- Nothing is published unless the smoke test of that exact build passes.
- Work on branch `jupyter-notebook-image`. Pushing and opening the pull request needs the user's go.

## Review Focus

1. A student runs `mamba create -n myenv python ipykernel`: the environment must land in `/home/jovyan/.conda/envs` (survives restarts) and appear as a kernel. Pinned by `inside.sh` check "user env" (Task 1).
2. A student runs `pip install opencv-python` (not headless) and imports `cv2`: needs `libGL.so.1` and `libgthread-2.0.so.0` on the system. Pinned by `inside.sh` check "opencv libs" (Task 1).
3. `magick scan.pdf page.png`: Ubuntu's ImageMagick policy may block PDF. Pinned by `inside.sh` check "magick pdf" (Task 1).
4. German receipts with umlauts: OCR must use the German model, not only list it. Pinned by `inside.sh` check "ocr chain" asserting `Größe` (Task 1).
5. The server starts with Jupyter AI installed but no model configured (the state every site starts in): the server must come up without a traceback in the log. Pinned by `smoke.sh` server check (Task 1).

---

### Task 1: Notebook image with its smoke test

**Files:**
- Create: `jupyterhub/notebook-image/tests/inside.sh`
- Create: `jupyterhub/notebook-image/tests/smoke.sh`
- Create: `jupyterhub/notebook-image/Dockerfile`
- Create: `jupyterhub/notebook-image/.dockerignore` (excludes `tests/` and `*.md` from the build context)
- Create: `jupyterhub/notebook-image/README.md`

**Interfaces:**
- Produces: `jupyterhub/notebook-image/tests/smoke.sh <image>`. Exit code 0 means pass. Container engine from `$CONTAINER_ENGINE`, default `docker`. Task 2 calls it exactly like this.
- Produces: `jupyterhub/notebook-image/Dockerfile` with `ARG BASE_IMAGE=quay.io/jupyter/datascience-notebook:2026-12-07`, build context `jupyterhub/notebook-image`.

- [ ] **Step 1: Create the branch**

```bash
git switch -c jupyter-notebook-image
```

Leave the unrelated modified `model-orchestrator/deployment/nginx/keycloak.conf.template` alone. Don't stage it.

- [ ] **Step 2: Write `tests/inside.sh`**

A Bash script fed to `bash -s` inside the container as `jovyan`. Use `set -euo pipefail`, plus a `check <name> <command…>` helper that prints `ok   <name>` or `FAIL <name>` and counts failures. Every check runs even when one fails, and the script exits 1 if any failed. Work in `mktemp -d`. Checks, with these exact names:

| Name | Assertion |
|---|---|
| `uid` | `id -u` is `1000` |
| `cmd <x>` | `command -v <x>` succeeds, for each of: `tesseract pdftoppm pdftotext gs unpaper pngquant psql sqlite3 dot magick git-lfs jq htop tree rsync zip 7z file tmux ping nc dig` |
| `tesseract langs` | `tesseract --list-langs` output contains the lines `deu` and `eng` |
| `locale de` | `locale -a` contains `de_DE.utf8` |
| `timezone` | `$TZ` is `Europe/Berlin` and `date +%Z` prints `CET` or `CEST` |
| `opencv libs` | `python -c "import ctypes; ctypes.CDLL('libGL.so.1'); ctypes.CDLL('libgthread-2.0.so.0')"` |
| `import <m>` | `python -c "import <m>"`, for each of: `psycopg pgvector duckdb polars openai langchain_openai dotenv neo4j pytesseract pdf2image pypdf pdfplumber ocrmypdf img2pdf docx cv2 jupyter_ai jupyter_ai_jupyternaut jupyter_resource_usage nb_conda_kernels jupyter_lsp pylsp nbdime sql` |
| `server ext <e>` | `jupyter server extension list 2>&1` has a line with `<e>` and `enabled`, for each of: `jupyter_ai_jupyternaut jupyter_resource_usage jupyter_lsp`. If the installed Jupyter AI registers Jupyternaut under another module name, use the name the list prints and record it in the README. |
| `ocr chain` | `magick -size 1400x220 xc:white -font DejaVu-Sans -pointsize 64 -fill black -annotate +40+140 'Rechnung Größe 2026' page.png`, then `img2pdf page.png -o in.pdf`, then `pdftoppm -r 150 -png in.pdf p`, then `tesseract p-1.png - -l deu`. The output contains `Rechnung` and `Größe`. |
| `ocrmypdf` | `ocrmypdf -l deu --output-type pdf in.pdf out.pdf`, then `pdftotext out.pdf -` contains `Rechnung` |
| `magick pdf` | `magick -density 100 in.pdf im.png` exits 0 and `im.png` exists |
| `user env` | the first entry of `conda config --show envs_dirs` is `/home/jovyan/.conda/envs`; `mamba create -y -q -n smoke-env python=3.13 ipykernel` succeeds; `/home/jovyan/.conda/envs/smoke-env` exists; `python -m nb_conda_kernels list` output contains `smoke-env` |
| (info, not a check) | print `jupyterhub-singleuser --version`, `python --version`, `jupyter lab --version` |

- [ ] **Step 3: Write `tests/smoke.sh <image>`**

The host-side runner: `set -euo pipefail`, with `ENGINE="${CONTAINER_ENGINE:-docker}"`.

1. `"$ENGINE" run --rm -i "$IMAGE" bash -s < "$(dirname "$0")/inside.sh"`. Fail if it fails.
2. Start the server with `"$ENGINE" run -d --name jn-smoke-$$ -p 127.0.0.1:18888:8888 "$IMAGE" start-notebook.py --IdentityProvider.token=smoke`. Remove the container on exit with `trap`.
3. Poll `curl -fsS http://127.0.0.1:18888/api` for up to 90 s. The response JSON must contain `"version"`.
4. `curl -fsS "http://127.0.0.1:18888/api/kernelspecs?token=smoke"` must contain `python3`.
5. `"$ENGINE" logs` of the container must not contain `Traceback`. On any failure, print the last 60 log lines.
6. Print `SMOKE PASSED` at the end.

- [ ] **Step 4: Run the smoke test against the bare base image and see it fail**

Run: `CONTAINER_ENGINE=podman jupyterhub/notebook-image/tests/smoke.sh quay.io/jupyter/datascience-notebook:2026-12-07`
Expected: exit 1, with `FAIL cmd tesseract`, `FAIL tesseract langs`, `FAIL import pytesseract`, `FAIL user env` and others. `uid` should print `ok`.

- [ ] **Step 5: Write the `Dockerfile`**

Layer order, cheapest to change last:

1. `ARG BASE_IMAGE=quay.io/jupyter/datascience-notebook:2026-12-07` / `FROM ${BASE_IMAGE}`, plus an OCI `org.opencontainers.image.description` label.
2. `USER root`. One `apt-get update && apt-get install --yes --no-install-recommends …` with exactly the packages in spec §5 (system packages table), then `apt-get clean && rm -rf /var/lib/apt/lists/*`.
3. Still as root:
   - Append `de_DE.UTF-8 UTF-8` to `/etc/locale.gen` and run `locale-gen`. The default `LANG`/`LC_ALL` stay `C.UTF-8`.
   - Set `/etc/localtime` and `/etc/timezone` to `Europe/Berlin`, plus `ENV TZ=Europe/Berlin`.
   - If `/etc/ImageMagick-7/policy.xml` has a `pattern="PDF"` rule with `rights="none"`, change it to `rights="read|write"`. Do it with a `sed` that is a no-op when the rule is absent.
4. Write `envs_dirs` to `${CONDA_DIR}/.condarc` with `conda config --system --prepend envs_dirs /home/jovyan/.conda/envs`. That writes `/opt/conda/.condarc`, which the base image already uses.
5. `USER ${NB_UID}`. One `mamba install --yes` with exactly the conda-forge packages in spec §5 (Python / Jupyter list), then `mamba clean --all -f -y`, then `fix-permissions "${CONDA_DIR}"` and `fix-permissions "/home/${NB_USER}"`.
6. `pip install --no-cache-dir 'jupyter-ai[jupyternaut]==3.3.*'`, then the same two `fix-permissions`.
7. End with `USER ${NB_UID}` and `WORKDIR "${HOME}"`. Keep the base image's `CMD` and `ENTRYPOINT`.

- [ ] **Step 6: Build locally**

Run: `podman build -t localhost/jupyter-notebook:dev jupyterhub/notebook-image`
Expected: build succeeds. The first build pulls about 2.5 GB and takes 10–20 minutes.

- [ ] **Step 7: Run the smoke test against the build and see it pass**

Run: `CONTAINER_ENGINE=podman jupyterhub/notebook-image/tests/smoke.sh localhost/jupyter-notebook:dev`
Expected: every check prints `ok`, and the last line is `SMOKE PASSED`. If `server ext jupyter_ai_jupyternaut` fails only because of the module name, fix the name per Step 2. If `pip install` upgraded JupyterLab or Jupyter Server so far that the server or `jupyter_lsp` breaks, pin the offending package in the `pip install` line to the version the base image has, and say so in the README.

- [ ] **Step 8: Write `README.md`**

Sections, short:
- **What it is:** one paragraph.
- **What's inside:** the spec §5 lists.
- **Tags and releases:** the tag rules from Global Constraints, and how to cut a release (`git tag jupyter-notebook-vX.Y.Z && git push origin jupyter-notebook-vX.Y.Z`).
- **Bumping the base:** change the `BASE_IMAGE` default and open a pull request; CI runs the smoke test.
- **For users:**
  - `mamba create -n <name> python ipykernel` lands in your home folder and appears as a kernel.
  - Plain `pip install` and `mamba install` into the base environment are gone after a server restart. Use your own environment, or `pip install --user`.
- **For deployments:**
  - The image carries no model settings. Jupyter AI reads its key from an environment variable, and its model and endpoint from server config (`JupyternautExtension.initial_language_model`, `model_parameters` with `api_base`).
  - The JupyterHub major version must match. Put the `jupyterhub-singleuser --version` printed by the smoke test here, plus the homelab note from spec §3.
- **Testing locally:** the Step 6 and Step 7 commands.

- [ ] **Step 9: Lint the scripts**

Run: `podman run --rm -v "$PWD/jupyterhub/notebook-image/tests:/t:Z" docker.io/koalaman/shellcheck:stable /t/inside.sh /t/smoke.sh`
Expected: no output, exit 0.

- [ ] **Step 10: Commit**

```bash
git add jupyterhub/notebook-image docs/superpowers/specs/2026-12-12-jupyter-notebook-image-design.md docs/superpowers/plans/2026-12-12-jupyter-notebook-image.md
git commit -m "feat(jupyterhub): shared notebook image with OCR, database and Jupyter AI tools"
```

---

### Task 2: GitHub Actions workflow

**Files:**
- Create: `.github/workflows/jupyter-notebook.yml`
- Modify: `CLAUDE.md` (Project Structure table: add a `jupyterhub/` row: "JupyterHub notebook image (`notebook-image/`, published as `ghcr.io/knaeckebrothero/jupyter-notebook`); see its README")

**Interfaces:**
- Consumes: `jupyterhub/notebook-image/tests/smoke.sh <image>` and the Dockerfile context from Task 1.

- [ ] **Step 1: Write the workflow**

- **Header comment:** what it builds, the triggers, the tag rules, and the "WHY `latest` IS RELEASE-ONLY" paragraph, adapted from `model-orchestrator.yml`.
- **Triggers:**
  - `pull_request` and `push` to `main`, both with `paths` `jupyterhub/notebook-image/**`, `!jupyterhub/notebook-image/**/*.md` and `.github/workflows/jupyter-notebook.yml`;
  - `push` of tags `jupyter-notebook-v*`;
  - `workflow_dispatch`.
- **Settings:** `concurrency` as in `model-orchestrator.yml`, top-level `permissions: contents: read`, `env: REGISTRY: ghcr.io, IMAGE: knaeckebrothero/jupyter-notebook`.
- **One job, `image`:** `runs-on: ubuntu-latest`, `timeout-minutes: 60`, `permissions: contents: read, packages: write`. Steps:
  1. `actions/checkout@v4`.
  2. A `release` step: if `github.ref_type == 'tag'`, output `version=${GITHUB_REF_NAME#jupyter-notebook-v}` and `release=true`; otherwise `release=false`.
  3. Free disk with `jlumbroso/free-disk-space@main`, same inputs as `llm-containers.yml`.
  4. `docker/setup-buildx-action@v3`, with the same `mirror.gcr.io` buildkitd config as the other workflows.
  5. `docker/login-action@v3` to GHCR, skipped when `github.event_name == 'pull_request'`.
  6. `docker/metadata-action@v5`. Tags: `type=sha,format=short,prefix=sha-`; `type=raw,value=v<version>,enable=<release>`; `type=raw,value=latest,enable=<release>`.
  7. **Build:** `docker/build-push-action@v5` with `context: ./jupyterhub/notebook-image`, `load: true`, `tags: smoke/jupyter-notebook:test`, `provenance: false`, `cache-from`/`cache-to` `type=gha,scope=jupyter-notebook,ignore-error=true` (`mode=min` on cache-to).
  8. **Smoke test:** `jupyterhub/notebook-image/tests/smoke.sh smoke/jupyter-notebook:test`.
  9. **Publish:** `docker/build-push-action@v5`, same context and cache, `push: true`, the metadata tags and labels. Skipped on `pull_request`.

- [ ] **Step 2: Lint the workflow**

Run: `podman run --rm -v "$PWD:/repo:Z" -w /repo docker.io/rhysd/actionlint:latest .github/workflows/jupyter-notebook.yml`
Expected: no output, exit 0.

- [ ] **Step 3: Check the tag logic by reading the metadata step**

Expected, by inspection:
- On a PR, nothing is pushed (login and publish are skipped).
- On `main`, only `sha-<short>` is pushed.
- On tag `jupyter-notebook-v1.0.0`, `sha-<short>`, `v1.0.0` and `latest` are pushed.
- No path publishes `latest` without a tag.

- [ ] **Step 4: Update `CLAUDE.md` and commit**

```bash
git add .github/workflows/jupyter-notebook.yml CLAUDE.md
git commit -m "ci(jupyterhub): build, smoke-test and publish the notebook image"
```

- [ ] **Step 5: Ask the user, then push and open the pull request**

Stop and ask for the go. Then run `git push -u origin jupyter-notebook-image` and `gh pr create`, with a body summarising the image and the tag rules and ending with the attribution line. The pull request run must show the build and `SMOKE PASSED`, with no push to GHCR. Merging, and cutting `jupyter-notebook-v1.0.0` afterwards, are the user's decisions.
