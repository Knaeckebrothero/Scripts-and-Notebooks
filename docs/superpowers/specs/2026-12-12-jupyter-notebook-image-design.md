# Shared Jupyter notebook image: design

**Date:** 2026-12-12
**Status:** agreed in conversation on 2026-12-12; built and merged to main on 2026-12-13, published as `ghcr.io/knaeckebrothero/jupyter-notebook` (see `jupyterhub/notebook-image/README.md`). Short design (a small, self-contained piece).
**Scope:** the single-user notebook image that JupyterHub starts for each user, and the GitHub Actions workflow that builds and publishes it. The hub deployment at the university site, the model proxy in front of the router and the student Postgres are separate pieces, designed later.

---

## 1. Why

Students asked for a Python environment with OCR tools (tesseract with German, poppler), access to a Postgres database and to the model router. The plan is a JupyterHub with Keycloak login, first at the university site, later open to others on campus, and the same image in the homelab hub.

In JupyterHub every user's server is a container running as `jovyan` without root, so `apt-get` is not available to users, and tools installed on the host are not visible inside the containers. Common system tools therefore have to be in the image. Python packages could be installed by users, but installs into the image's environment are lost when the server restarts; baking the common ones in avoids that. The homelab hub today pip-installs `jupyter-ai` on every start; the image removes that step.

## 2. Goals, non-goals, anti-goals

**Goals**

1. One image that both hubs (homelab and university) pin by tag.
2. The system tools and Python/Jupyter extras listed in section 5, ready to use without root.
3. Built and published to GHCR by GitHub Actions; a pull request builds and tests without publishing.
4. Nothing is published unless a smoke test of the built image passes.

**Non-goals**

- Hub configuration (authenticator, spawner, limits, culling, volumes): part of each site's deployment.
- Model endpoint, router key, CA certificates: site settings, set by the deployment.
- PyTorch, EasyOCR, transformers and other multi-GB stacks: users install them per project in their home folder.
- LibreOffice, VS Code in the browser: can be added later if asked for.
- `sudo` for users.

**Anti-goals**

- Site data (addresses, keys, certificates, account names) in the image or the repository. The repository is public.
- `latest` moving on every merge to `main`.
- An image reaching the registry that fails the smoke test.

## 3. Constraints

- Base: the Jupyter Docker Stacks images (`quay.io/jupyter/*`). Current tags are Ubuntu 26.04 and Python 3.14 (the students need 3.11 or newer).
- Users run as `jovyan` (UID 1000) without root; the image must end on that user.
- Images are amd64 only, like every other image in this repository.
- The base image is about 2.5 GB compressed; the build runner needs disk freed first.
- The single-user server and the hub should have the same JupyterHub major version. conda-forge is at `jupyterhub-singleuser` 6.2 (2026-12-12), while the homelab hub runs JupyterHub 5.5.4 (chart 4.4.4). The new university hub is installed at the image's major version; the homelab moves its chart to a JupyterHub 6 release when it switches to this image.
  - **Changed 2026-12-13:** the only Zero to JupyterHub chart with JupyterHub 6 is a beta (5.0.0-beta.1), so the image pins `jupyterhub-singleuser=5.5` and both hubs run JupyterHub 5.5 (chart 4.4.x/4.5.x). The pin goes when the chart with JupyterHub 6 is final.

## 4. Approaches considered

| Approach | Trade-off | Outcome |
|---|---|---|
| JupyterHub with our own image | Per-user accounts and homes; one small Dockerfile to maintain | **Chosen** |
| One shared JupyterLab container with a custom image | Needs the same image; no per-user accounts or separation | Dropped: the image work is the same, the hub gives accounts |
| No custom image: users install tesseract/poppler from conda-forge into an environment in their home | Works without root (conda-forge `tesseract` ships all languages, `poppler` exists); every user repeats it, and installs into the base environment vanish on restart | Dropped: the tools are common, bake them in once |
| Install the tools on the host | Containers cannot see host binaries | Rejected |

**Base image:** `datascience-notebook` (Python, R, Julia; same as the homelab today; ~2.5 GB compressed) over `scipy-notebook` (~1.3 GB). R matters for campus users, and the image is pulled once per host.

## 5. Contents (decided)

**System packages (apt):**

| Group | Packages |
|---|---|
| OCR / PDF | `tesseract-ocr`, `tesseract-ocr-deu` (English comes with `tesseract-ocr`), `poppler-utils`, `ghostscript`, `unpaper`, `pngquant` |
| Database clients | `postgresql-client`, `sqlite3` |
| Diagrams / images | `graphviz`, `imagemagick` |
| Shell | `git-lfs`, `jq`, `htop`, `tree`, `rsync`, `zip`, `7zip`, `file`, `tmux` |
| Network checks | `iputils-ping`, `netcat-openbsd`, `bind9-dnsutils` |
| OpenCV runtime | `libgl1`, `libglib2.0-0t64` (so the regular `opencv-python` wheel works, not only `-headless`) |

Already in the base and not repeated: pandoc, TeX Live, git, curl, unzip, ffmpeg, build-essential.

**Locale and time:** generate `de_DE.UTF-8` (the default stays `C.UTF-8`); `TZ=Europe/Berlin`.

**Python / Jupyter (conda-forge, into the base environment):**

- Jupyter: `jupyter-resource-usage`, `nb_conda_kernels`, `jupyterlab-lsp` + `python-lsp-server`, `nbdime`, `jupysql`.
- Data and LLM clients: `psycopg` 3, `pgvector-python`, `duckdb`, `polars`, `openai`, `langchain-openai`, `python-dotenv`, `neo4j-python-driver`.
- Documents: `pytesseract`, `pdf2image`, `pypdf`, `pdfplumber`, `ocrmypdf`, `img2pdf`, `python-docx`, `py-opencv`.

**From PyPI:** `jupyter-ai[jupyternaut]` (Jupyter AI 3.x with its chat assistant Jupyternaut and LiteLLM). Jupyternaut is not on conda-forge (checked 2026-12-12), so this one comes from PyPI after the conda installs.

**User environments** *(my call)*: conda's `envs_dirs` lists `/home/jovyan/.conda/envs` first, so `mamba create -n <name> …` puts the environment in the user's home folder, where it survives server restarts (the base image's default, `/opt/conda/envs`, does not). `nb_conda_kernels` then shows each environment that has `ipykernel` as a kernel.

**Changed during the build** *(builder's calls, 2026-12-12)*: `langchain-openai`, `ocrmypdf`, `pdf2image` and OpenCV (as `opencv-python-headless`) install from PyPI instead of conda-forge. On conda-forge, `langchain-openai` pulls a zstd pin that downgrades Python; `ocrmypdf` and `pdf2image` pull conda copies of tesseract and poppler that would shadow the apt tools on the `PATH`; `py-opencv` resolved to the Qt 6 build with OpenVINO, about 900 MB. Details in the image's README.

**ImageMagick and PDF** *(my call)*: if Ubuntu's ImageMagick policy blocks reading or writing PDF, the image allows it. Each user's server is their own container and they process their own files, so the policy protects nothing here and only breaks `magick file.pdf page.png`.

## 6. Build and publish

Calls marked *(my call)* were made by the builder and not discussed; the rest was agreed.

- **Location** *(my call)*: `jupyterhub/notebook-image/` (Dockerfile, README). The public, site-neutral parts of the hub deployment can later sit next to it under `jupyterhub/`.
- **Image name** *(my call)*: `ghcr.io/knaeckebrothero/jupyter-notebook`.
- **Workflow** *(my call)*: `.github/workflows/jupyter-notebook.yml`, following the model router's workflow:
  - pull request touching the image: build and smoke test, no push;
  - push to `main`: build, smoke test, publish `sha-<short>`;
  - release tag `jupyter-notebook-vX.Y.Z`: also `vX.Y.Z` and `latest`. `latest` moves only on a release, same rule as the router.
- **Smoke test** *(my call)*, run against the built image before publishing: `tesseract --list-langs` lists `deu` and `eng`; `pdftoppm`, `gs`, `psql`, `dot`, `magick` run; the Python packages import (including `cv2`, which needs `libgl1`); the Jupyter AI and resource-usage server extensions are enabled; a German test page goes through the OCR chain; a new environment lands in the home folder and shows up as a kernel; the notebook server starts and answers on `/api`.
- **Base tag:** pinned to a dated Docker Stacks tag; bumped by pull request.

## 7. Left to the builder

Exact version pins, layer order, build cache settings, and how much disk to free on the runner.
