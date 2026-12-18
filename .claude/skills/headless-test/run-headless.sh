#!/usr/bin/env bash
# Run this repo's plugin in headless Neovim, isolated and silent.
#
#   run-headless.sh TEXT_FILE CHECK_LUA [SETUP_OVERRIDES_LUA]
#
# TEXT_FILE is opened as a file argument, so autoplay fires as it would for the
# user (its audio must sit beside it). CHECK_LUA runs afterwards; Neovim quits
# when it returns or fails. SETUP_OVERRIDES_LUA is a Lua table passed to
# setup(), e.g. '{ mode = "both" }'.
#
# Isolation: Neovim's config, state and data dirs, and the timing files, go to
# a temp dir that is removed afterwards. mpv always gets --ao=null, so nothing
# plays out loud. The user's config and the installed plugin are not touched.
#
# The aligner runs from this repo. Its Python environment is the repo's .venv
# if scripts/setup.sh was run here, otherwise the installed plugin's (read-only).
set -euo pipefail

if [[ $# -lt 2 ]]; then
  sed -n '3,9p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
fi

here="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
text="$(readlink -f "$1")"
check="$(readlink -f "$2")"
overrides="${3:-{\}}"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/readalong-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

aligner="$repo/bin/readalong-align"
if [[ ! -x $repo/.venv/bin/python ]]; then
  installed="$HOME/.local/share/nvim/plugged/readalong.nvim"
  if [[ ! -x $installed/.venv/bin/python ]]; then
    echo "run-headless: no Python environment; run $repo/scripts/setup.sh" >&2
    exit 1
  fi
  aligner="$tmp/align"
  cat >"$aligner" <<EOF
#!/usr/bin/env bash
export HF_HOME="$installed/.cache/huggingface" HF_HUB_DISABLE_TELEMETRY=1
exec "$installed/.venv/bin/python" -I "$repo/aligner/align.py" "\$@"
EOF
  chmod +x "$aligner"
fi

cat >"$tmp/init.lua" <<EOF
vim.opt.rtp:prepend([[$repo]])
-- Messages are collected here instead of shown; checks can print them.
LOG = {}
vim.notify = function(m) LOG[#LOG + 1] = m end
local overrides = $overrides
local mpv_args = vim.list_extend({ "--ao=null", "--no-config" }, overrides.mpv_args or {})
overrides.mpv_args = nil
require("readalong").setup(vim.tbl_extend("force", {
  sync_dir = [[$tmp/sync]],
  aligner = [[$aligner]],
}, overrides, { mpv_args = mpv_args }))
EOF

cd "$(dirname "$text")"
XDG_CONFIG_HOME="$tmp/config" XDG_STATE_HOME="$tmp/state" XDG_DATA_HOME="$tmp/data" \
  XDG_CACHE_HOME="$tmp/cache" TEST_TMP="$tmp" timeout "${TIMEOUT:-120}" \
  nvim -u "$tmp/init.lua" -i NONE --headless "$text" \
  -c "lua local ok, e = pcall(dofile, [[$check]]); if not ok then io.stderr:write('check failed: ' .. tostring(e) .. '\n') end; vim.cmd('qa!')"
