# Jupyter notebook image

The single-user image that JupyterHub starts for each user: the Jupyter Docker Stacks
`datascience-notebook` (Python, R, Julia) plus OCR and PDF tools with German, database
clients, network checks and Jupyter AI. Users run as `jovyan` without root, so everything
that needs `apt` is baked in here. Published as `ghcr.io/knaeckebrothero/jupyter-notebook`.

Design record: [`docs/superpowers/specs/2026-12-12-jupyter-notebook-image-design.md`](../../docs/superpowers/specs/2026-12-12-jupyter-notebook-image-design.md).

## What's inside

On top of `quay.io/jupyter/datascience-notebook:2026-12-07` (Ubuntu 26.04, Python 3.14):

| Group | Packages |
|---|---|
| OCR / PDF (apt) | `tesseract-ocr`, `tesseract-ocr-deu`, `poppler-utils`, `ghostscript`, `unpaper`, `pngquant` |
| Database clients (apt) | `postgresql-client`, `sqlite3` |
| Diagrams / images (apt) | `graphviz`, `imagemagick` (PDF read/write allowed) |
| Shell (apt) | `git-lfs`, `jq`, `htop`, `tree`, `rsync`, `zip`, `7zip`, `file`, `tmux` |
| Network checks (apt) | `iputils-ping`, `netcat-openbsd`, `bind9-dnsutils` |
| OpenCV runtime (apt) | `libgl1`, `libglib2.0-0t64`, so a user's own `pip install opencv-python` works too |
| Jupyter (conda-forge) | `jupyter-resource-usage`, `nb_conda_kernels`, `jupyterlab-lsp`, `python-lsp-server`, `nbdime`, `jupysql` |
| Data and LLM clients (conda-forge) | `psycopg` 3, `pgvector-python`, `duckdb`, `polars`, `openai`, `python-dotenv`, `neo4j-python-driver` |
| Documents (conda-forge) | `pytesseract`, `pypdf`, `pdfplumber`, `img2pdf`, `python-docx` |
| PyPI | `jupyter-ai[jupyternaut]` 3.3, `langchain-openai`, `ocrmypdf`, `pdf2image`, `opencv-python-headless` |

Also: the `de_DE.UTF-8` locale is generated (the default stays `C.UTF-8`), and `TZ=Europe/Berlin`.

Jupyternaut is not on conda-forge. The other PyPI packages come from PyPI on purpose,
because their conda-forge builds pull too much:

- `langchain-openai` pulls a zstd pin that downgrades Python and reinstalls about 190 packages.
- `ocrmypdf` and `pdf2image` pull conda copies of tesseract and poppler, which come first on
  the `PATH` and would shadow the apt tools. The smoke test checks that `tesseract`,
  `pdftoppm` and `pngquant` resolve to `/usr/bin`.
- OpenCV pulls Qt 6 and OpenVINO, about 900 MB. The headless wheel is enough in a notebook.

Jupyter AI's PyPI pins move a few conda packages to older versions (for example `httpx`
0.28, `python-dateutil` 2.9); `pip check` is clean.

Known upstream warts, harmless: `jupysql-plugin` 0.4.5 (the newest) is flagged as not
compatible with JupyterLab 4.6, so its editor add-on may not load; the `%sql` magic works.
`jupyter_ai_litellm` 0.1.0 logs "Importing 'jupyter_ai_litellm' outside a proper
installation" at startup.

## Tags and releases

- A pull request that touches the image builds it and runs the smoke test. Nothing is pushed.
- Every merge to `main` publishes `sha-<short>`.
- A release tag `jupyter-notebook-vX.Y.Z` points `vX.Y.Z` and `latest` at the
  `sha-<short>` image of the tagged commit, the exact image that was built, smoke-tested and
  piloted. It doesn't rebuild, since package versions aren't locked. Only if the tagged
  commit has no `sha-` image (it didn't touch the image) does the release build and test.
  `latest` moves on releases only, never on a merge.

Cut a release from `main`, on the commit whose `sha-` image you piloted:

```bash
git tag jupyter-notebook-vX.Y.Z && git push origin jupyter-notebook-vX.Y.Z
```

Nothing is published unless the smoke test of that exact build passes.

## Bumping the base

Change the `BASE_IMAGE` default in the `Dockerfile` to a newer dated tag of
`quay.io/jupyter/datascience-notebook` (never `latest`) and open a pull request. CI runs the
smoke test. Check the JupyterHub version it prints (see below).

## For users

- Install your own packages into your own environment:
  `mamba create -n <name> python ipykernel`, then `mamba install -n <name> ...`, or
  `%pip install ...` in a notebook running on that kernel. The environment lives in `/home/jovyan/.conda/envs`, which
  survives server restarts. It appears in the launcher as "Python [conda env:.conda-<name>]"
  within about three minutes (the kernel list refreshes in the background); reload the page.
- Plain `pip install` and `mamba install` into the base environment are gone after a server
  restart, because the base environment lives in the image.
- Avoid `pip install --user`. Those packages survive restarts but also load into the
  notebook server itself, and an incompatible version can stop your server from starting.
  If that happens, an admin has to remove `~/.local/lib/python3.*` from your home folder.
- The stock kernels keep their standard names (`python3`, `ir`, `julia-*`), so notebooks
  made here run elsewhere too, including with `jupyter nbconvert --execute`.

## For deployments

- The image carries no model settings, keys or certificates. Jupyter AI (Jupyternaut) reads
  its API key from an environment variable (for an OpenAI-compatible endpoint:
  `OPENAI_API_KEY`), and its model and endpoint from the server config:

  ```python
  # jupyter_server_config.py
  c.JupyternautExtension.initial_language_model = "openai/<model>"
  c.JupyternautExtension.model_parameters = {"openai/<model>": {"api_base": "<endpoint>/v1"}}
  ```

- The hub and the user servers must run the same JupyterHub version. This image pins
  `jupyterhub-singleuser` to 5.5 (5.5.5, with JupyterLab 4.6.7, Jupyter Server 2.21.1,
  Python 3.14.10), so the hub must run JupyterHub 5.5: Zero to JupyterHub chart 4.4.x or
  4.5.x. The smoke test checks the pin. When the chart with JupyterHub 6 is final, drop the
  pin in the `Dockerfile`, change the check in `tests/inside.sh`, and move every hub that
  uses this image to that chart at the same time.
- The university deployment (hub, model door, cookie filter, student Postgres) is described
  in [`../deploy/README.md`](../deploy/README.md).

## Testing locally

```bash
podman build -t localhost/jupyter-notebook:dev jupyterhub/notebook-image
CONTAINER_ENGINE=podman jupyterhub/notebook-image/tests/smoke.sh localhost/jupyter-notebook:dev
```

`tests/inside.sh` runs the checks inside the container (tools, imports, server extensions,
front-end extensions, a German page through the OCR chain, a user environment); `tests/smoke.sh` feeds it in and
then starts the server and checks `/api`, the kernel list and the log. The last line is
`SMOKE PASSED`.
