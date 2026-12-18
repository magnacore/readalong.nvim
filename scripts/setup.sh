#!/usr/bin/env bash
# Set up the aligner: a Python environment inside the plugin folder with
# faster-whisper, and the speech model. Everything lands in the plugin folder
# (.venv/, .cache/); pip's cache is not used. Safe to run again: it updates.
#
# vim-plug runs this after install/update when given { 'do': './scripts/setup.sh' }.
set -euo pipefail
root="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
python="${PYTHON:-python3}"
model="${READALONG_MODEL:-base.en}"

if [[ ! -x $root/.venv/bin/python ]]; then
  echo "readalong: creating $root/.venv"
  "$python" -m venv "$root/.venv"
fi
echo "readalong: installing faster-whisper"
"$root/.venv/bin/pip" install --no-cache-dir -q --disable-pip-version-check --upgrade faster-whisper

echo "readalong: fetching the $model speech model (~150 MB, once)"
HF_HOME="$root/.cache/huggingface" HF_HUB_DISABLE_TELEMETRY=1 \
  "$root/.venv/bin/python" -I -c "import sys; from faster_whisper import WhisperModel; WhisperModel(sys.argv[1], device='cpu', compute_type='int8')" "$model"
echo "readalong: ready"
