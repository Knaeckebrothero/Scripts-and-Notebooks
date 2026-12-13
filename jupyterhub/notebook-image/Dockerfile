# Shared single-user notebook image for JupyterHub: Jupyter Docker Stacks
# datascience-notebook plus OCR/PDF tools, database clients and Jupyter AI.
# See README.md. The image carries no site settings (endpoints, keys, certificates).
ARG BASE_IMAGE=quay.io/jupyter/datascience-notebook:2026-12-07
FROM ${BASE_IMAGE}

LABEL org.opencontainers.image.description="JupyterHub notebook image: datascience-notebook with OCR/PDF tools (tesseract with German, poppler), database clients and Jupyter AI"

USER root

# System tools: users have no root, so everything apt-level lives here.
RUN apt-get update --yes && \
    apt-get install --yes --no-install-recommends \
        tesseract-ocr tesseract-ocr-deu poppler-utils ghostscript unpaper pngquant \
        postgresql-client sqlite3 \
        graphviz imagemagick \
        git-lfs jq htop tree rsync zip 7zip file tmux \
        iputils-ping netcat-openbsd bind9-dnsutils \
        libgl1 libglib2.0-0t64 && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# German locale available (default stays C.UTF-8), Berlin time, and PDF allowed
# in ImageMagick (each user only processes their own files in their own container).
ENV TZ=Europe/Berlin
RUN echo "de_DE.UTF-8 UTF-8" >> /etc/locale.gen && locale-gen && \
    ln -sf /usr/share/zoneinfo/Europe/Berlin /etc/localtime && \
    echo Europe/Berlin > /etc/timezone && \
    for policy in /etc/ImageMagick-*/policy.xml; do \
        [ -f "$policy" ] && sed -Ei '/pattern="PDF"/ s/rights="none"/rights="read|write"/' "$policy"; \
    done; true

# `mamba create -n NAME` puts environments in the home folder, which survives
# server restarts; nb_conda_kernels then lists them as kernels. It leaves the
# base environment alone, so the stock kernels keep their standard names
# (python3, ir, julia-*) and notebooks stay runnable by nbconvert or papermill.
RUN conda config --system --prepend envs_dirs /home/jovyan/.conda/envs && \
    mkdir -p "${CONDA_DIR}/etc/jupyter" && \
    printf '{"CondaKernelSpecManager": {"env_filter": "^%s$"}}\n' "${CONDA_DIR}" \
        > "${CONDA_DIR}/etc/jupyter/jupyter_server_config.json" && \
    fix-permissions "${CONDA_DIR}"

USER ${NB_UID}

# jupyterhub-singleuser must match the hub: JupyterHub 5.5 (Zero to JupyterHub
# chart 4.x) until the chart with JupyterHub 6 is final. See README.md.
RUN mamba install --yes \
        'jupyterhub-singleuser=5.5' \
        jupyter-resource-usage nb_conda_kernels jupyterlab-lsp python-lsp-server nbdime jupysql \
        psycopg pgvector-python duckdb polars openai python-dotenv neo4j-python-driver \
        pytesseract pypdf pdfplumber img2pdf python-docx && \
    mamba clean --all -f -y && \
    fix-permissions "${CONDA_DIR}" && \
    fix-permissions "/home/${NB_USER}"

# From PyPI: Jupyternaut is not on conda-forge. The others come from PyPI
# because their conda-forge builds pull too much: langchain-openai a zstd pin
# that downgrades Python; ocrmypdf and pdf2image conda copies of tesseract and
# poppler that would shadow the apt tools above; OpenCV Qt 6 and OpenVINO.
RUN pip install --no-cache-dir \
        'jupyter-ai[jupyternaut]==3.3.*' langchain-openai ocrmypdf pdf2image \
        opencv-python-headless && \
    fix-permissions "${CONDA_DIR}" && \
    fix-permissions "/home/${NB_USER}"

USER ${NB_UID}
WORKDIR "${HOME}"
