#!/usr/bin/env bash
# Checks that run inside the notebook image, as the notebook user.
# Fed to the container on stdin by smoke.sh:  <engine> run --rm -i IMAGE bash -s < inside.sh
# Every check runs even when an earlier one fails; exit status 1 if any failed.
set -euo pipefail

failures=0

check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then
        echo "ok   $name"
    else
        echo "FAIL $name"
        failures=$((failures + 1))
    fi
}

work=$(mktemp -d)
cd "$work"

# --- user -------------------------------------------------------------------

check uid test "$(id -u)" = 1000

# --- hub version --------------------------------------------------------------
# The hub runs JupyterHub 5.5 (Zero to JupyterHub chart 4.x); the server must match.

check "jupyterhub 5.5" bash -c 'jupyterhub-singleuser --version | grep -Eq "^5\.5\."'

# --- system tools (apt) -----------------------------------------------------

for x in tesseract pdftoppm pdftotext gs unpaper pngquant psql sqlite3 dot magick \
    git-lfs jq htop tree rsync zip 7z file tmux ping nc dig; do
    check "cmd $x" command -v "$x"
done

# The apt tools must not be shadowed by conda copies earlier on PATH.
for x in tesseract pdftoppm pngquant; do
    check "system binary $x" test "$(command -v "$x")" = "/usr/bin/$x"
done

tesseract_langs() {
    local langs
    langs=$(tesseract --list-langs 2>&1)
    grep -qx deu <<<"$langs" && grep -qx eng <<<"$langs"
}
check "tesseract langs" tesseract_langs

check "locale de" bash -c 'locale -a | grep -qx de_DE.utf8'

timezone_berlin() {
    test "${TZ:-}" = Europe/Berlin || return 1
    case "$(date +%Z)" in CET | CEST) return 0 ;; *) return 1 ;; esac
}
check timezone timezone_berlin

check "opencv libs" python -c "import ctypes; ctypes.CDLL('libGL.so.1'); ctypes.CDLL('libgthread-2.0.so.0')"

# cv2 in the base environment comes without GUI or accelerator stacks
# (conda's OpenCV pulls Qt 6 and OpenVINO, about 900 MB).
no_opencv_gui_stack() {
    ! compgen -G "/opt/conda/conda-meta/qt6-main-*.json" && ! compgen -G "/opt/conda/conda-meta/libopenvino-*.json"
}
check "opencv headless" no_opencv_gui_stack

# --- Python packages and server extensions ----------------------------------

for m in psycopg pgvector duckdb polars openai langchain_openai dotenv neo4j \
    pytesseract pdf2image pypdf pdfplumber ocrmypdf img2pdf docx cv2 \
    jupyter_ai jupyter_ai_jupyternaut jupyter_resource_usage nb_conda_kernels \
    jupyter_lsp pylsp nbdime sql; do
    check "import $m" python -c "import $m"
done

server_extensions=$(jupyter server extension list 2>&1 || true)
for e in jupyter_ai_jupyternaut jupyter_resource_usage jupyter_lsp; do
    check "server ext $e" grep -Eq "^[[:space:]]*${e}[[:space:]].*enabled" <<<"$server_extensions"
done

# The chat panel needs its front-end parts, not only the server side.
lab_extensions=$(jupyter labextension list 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)
for e in @jupyter-ai/jupyternaut jupyterlab-chat-extension; do
    check "lab ext $e" grep -Eq "^[[:space:]]*${e}[[:space:]].*enabled[[:space:]]+OK" <<<"$lab_extensions"
done

# --- OCR and PDF chain on a rendered German page ----------------------------

ocr_chain() {
    magick -size 1400x220 xc:white -font DejaVu-Sans -pointsize 64 -fill black \
        -annotate +40+140 'Rechnung Größe 2026' page.png
    img2pdf page.png -o in.pdf
    pdftoppm -r 150 -png in.pdf p
    local text
    text=$(tesseract p-1.png - -l deu 2>/dev/null)
    grep -q Rechnung <<<"$text" && grep -q 'Größe' <<<"$text"
}
check "ocr chain" ocr_chain

ocrmypdf_chain() {
    ocrmypdf -l deu --output-type pdf in.pdf out.pdf
    grep -q Rechnung <<<"$(pdftotext out.pdf -)"
}
check ocrmypdf ocrmypdf_chain

magick_pdf() {
    magick -density 100 in.pdf im.png && test -f im.png
}
check "magick pdf" magick_pdf

# --- user environments land in the home folder and become kernels ------------

user_env() {
    test "$(conda config --show envs_dirs | sed -n '2s/^ *- *//p')" = /home/jovyan/.conda/envs || return 1
    mamba create -y -q -n smoke-env python=3.13 ipykernel || return 1
    test -d /home/jovyan/.conda/envs/smoke-env || return 1
    grep -q smoke-env <<<"$(python -m nb_conda_kernels list 2>&1)"
}
check "user env" user_env

# --- info -------------------------------------------------------------------

echo "info jupyterhub-singleuser $(jupyterhub-singleuser --version 2>&1 || echo missing)"
echo "info $(python --version 2>&1)"
echo "info jupyterlab $(jupyter lab --version 2>&1 || echo missing)"

if ((failures > 0)); then
    echo "inside.sh: $failures check(s) failed"
    exit 1
fi
echo "inside.sh: all checks passed"
