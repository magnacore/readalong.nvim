# readalong.nvim

A Neovim plugin that highlights the sentence or word being spoken while a text
file's audio recording plays in mpv. The repo is published at
https://github.com/magnacore/readalong.nvim and installed with vim-plug from
`main`, so whatever is on `main` reaches users on their next `:PlugUpdate`.

## Rules

- Don't modify files outside this repo without the user's permission. That
  includes their Neovim config (`~/.config/nvim`) and the installed copy of
  the plugin (`~/.local/share/nvim/plugged/readalong.nvim`). Throwaway test
  files in a temp directory are fine.
- If you come across a usable skill, for example a procedure worth repeating,
  save it in the repo as `.claude/skills/<skill-name>/SKILL.md` for later use.
- Don't merge or commit to `develop` until the user has tested the feature
  branch. When a feature is ready, tell the user how to try it and wait for
  them to say it works.

## Layout

- `plugin/readalong.lua`: the `:ReadAlong` command, highlight groups, and the
  autocmds (autoplay on `BufReadPost`, stop mpv on `VimLeavePre`).
- `lua/readalong/init.lua`: config, sessions, highlighting, alignment jobs.
- `lua/readalong/mpv.lua`: mpv JSON-IPC client. `timings.lua`: timing files and
  extmark anchors. `progress.lua`: the progress bar and the command-line row.
  `health.lua`: `:checkhealth readalong`.
- `autoload/readalong.vim`: `readalong#progress()` for Vimscript status lines.
  The airline hook in `plugin/readalong.lua` only prepends it to
  `g:airline_section_x` at runtime; never change airline's files.
- `aligner/align.py` (run through `bin/readalong-align`): faster-whisper
  transcription matched against the text, with `--stream` JSON-lines output.
- `scripts/setup.sh`: creates `.venv/` and downloads the model into `.cache/`
  inside the plugin folder. It's the vim-plug `do` hook.
- `doc/readalong.txt`: `:help readalong`. `README.md`: the same ground for
  GitHub readers. `CHANGELOG.md`: one section per release.
- `.claude/skills/headless-test/`: the testing skill (see Testing).
- `assets/`: images for the README. vim-plug clones them for every user,
  so keep them small (the screenshot is WebP).

## Git workflow: gitflow

Use gitflow branch naming with plain git (the git-flow CLI isn't needed):

- `main`: released code only. Every merge into it is tagged `vX.Y.Z` (semver).
- `develop`: where finished work is integrated.
- `feature/<short-name>`: new work and non-urgent fixes. Branch from `develop`.
  Once the user has tested it, merge back into `develop` with `--no-ff`. To
  test, the user can check out the branch here and temporarily point vim-plug
  at this folder (`Plug '~/Projects/ReadalongNvim'`) after running
  `scripts/setup.sh`.
- `release/X.Y.0`: branch from `develop` when releasing. On it, add the
  release to `CHANGELOG.md` and check the README and `doc/readalong.txt` match
  the code. Then merge into `main` (`--no-ff`), tag `vX.Y.0`, and merge into
  `develop`.
- `hotfix/X.Y.Z`: urgent fixes to released code. Branch from `main`, add a
  `CHANGELOG.md` entry, merge into `main` (`--no-ff`), tag `vX.Y.Z`, then
  merge into `develop`.
- Never commit directly to `main` or `develop`. Delete merged branches.
- Push `main`, `develop` and tags. Ask before pushing anything else.

## Keep the repo small

Don't commit anything that can be regenerated or that belongs to the user:
`.venv/`, `.cache/` (models), `*.sync.json` timing files, audio, or sample
text. `.gitignore` covers the venv, models, timing files and generated
`doc/tags`. To run the aligner from this folder,
run `scripts/setup.sh` first (≈510 MB, gitignored).

## Testing

There are no automated tests. Use the `headless-test` skill
(`.claude/skills/headless-test/`): `run-headless.sh TEXT_FILE CHECK_LUA` runs
this checkout in headless Neovim, isolated and with mpv muted. What it does,
for doing it by hand:

- Isolate it: `nvim -u <test init> -i NONE --headless` with `XDG_CONFIG_HOME`,
  `XDG_STATE_HOME` and `XDG_DATA_HOME` pointed at a temp dir, and the repo
  prepended to `runtimepath`.
- Never play audio out loud. Pass `mpv_args = { "--ao=null", "--no-config" }`
  and a temp `sync_dir` to `setup()`.
- Wait with `vim.wait()`, then inspect the `readalong_hl` namespace's extmarks
  and `require("readalong").position()`.
- Quick checks: `loadfile()` each Lua file, `python3 -m py_compile
  aligner/align.py`, `bash -n` on the shell scripts, and `:checkhealth readalong`.

## Things to keep in mind

- Messages: one short line per action, prefixed `ReadAlong:`. Several at once,
  or one wider than the screen, cause Neovim's "Press ENTER" prompt.
- Keep the README and `doc/readalong.txt` in step when commands, options or
  behaviour change. Check the help with `:helptags` on a temp copy of `doc/`
  (running it in the repo leaves a `doc/tags` file).
- Timing file format is version 1, documented in the README and the help. Files from other
  tools (for example TTS timepoints) must keep working, so new fields are
  optional.
- Neovim's `sha256()` refuses binary data, which is why the audio is
  fingerprinted over its base64 (`audio_fingerprint`).
- The aligner decodes audio with the system ffmpeg, not PyAV, because PyAV's API
  changes broke faster-whisper's own decoder.
- Requires Neovim 0.10+ (`vim.system`, `vim.uv`, `vim.base64`).
