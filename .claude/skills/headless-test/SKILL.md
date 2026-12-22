---
name: headless-test
description: Test readalong.nvim changes in headless Neovim without playing audio or touching the user's Neovim config or installed plugin. Uses an isolated config, muted mpv and temp timing files. Use after changing the plugin or the aligner, and before asking the user to test a feature branch.
---

# Headless testing for readalong.nvim

Use the scripts in this folder. They run the plugin from this repo in a
headless Neovim that:

- uses its own config, state and data folders in a temp dir, removed afterwards;
- passes `--ao=null` to mpv, so nothing plays out loud;
- keeps timing files in the temp dir;
- collects messages in a global `LOG` table instead of showing them.

## Run a check

```sh
.claude/skills/headless-test/run-headless.sh TEXT_FILE CHECK_LUA ['{ mode = "both" }']
```

- `TEXT_FILE` is opened the way the user opens it, so autoplay fires. Its audio
  must sit beside it with the same name (`notes.md` + `notes.mka`).
- `CHECK_LUA` runs after startup. Start from `check-example.lua`: it waits for
  the first highlight, seeks, and prints what is lit and which messages
  appeared. Neovim quits when the check returns or fails.
- The optional third argument is a Lua table of `setup()` options. Extra
  `mpv_args` are added after `--ao=null`, never instead of it.
- `TIMEOUT=300` gives slow checks more time (default 120 s).

When the repo has no `.cache/` of its own, `LOG` starts with "aligning… (first
downloading the base.en speech model, once)" even though nothing is
downloaded. The plugin looks for the model in the repo, while the script
borrows the installed copy's environment. It's expected.

Seeking past the part already aligned lights nothing until the timings catch
up. That's intended, so wait for the timing file before testing seeks, as the
example does.

Read stderr as well as stdout. Errors from scheduled callbacks ("Error executing
vim.schedule lua callback") only show up there.

## Test material

Never commit test files. Keep them in a temp dir.

- Any text file plus a recording of it works. A TTS output pair is ideal.
- **Long file:** repeat a pair with ffmpeg's concat demuxer
  (`printf "file '%s'\n" a.mka a.mka a.mka > list.txt; ffmpeg -f concat -safe 0
  -i list.txt -c copy long.mka`) and the text with `cat`.
- **Replaced content under the same name:** cut the audio
  (`ffmpeg -ss 76 -i a.mka -c:a libopus -b:a 32k notes.mka`) and keep only the
  matching text, or slow the audio down (`-af atempo=0.8`) to change it alone.
- **Playback outrunning alignment:** pass `'{ mpv_args = { "--speed=15" } }'`.

## Skipping the aligner

- **Reuse a timing file:** copy an existing `*.sync.json` into a temp folder
  and pass `'{ sync_dir = [[/that/folder]] }'`. If the text and audio still
  match its fingerprints, playback starts at once without aligning.
- **Test `timings.load()` alone:** no audio needed. Write a timing file with
  `{"version":1,"duration":1,"text_sha256":"<sha256sum of the text>",
  "sentences":[],"words":[]}`, then in `nvim --clean --headless --cmd "set
  rtp^=$PWD"`, `:edit` the text and check
  `require("readalong.timings").load(0, path).stale`. Good for line endings,
  a final newline (`'eol'`) or a BOM. Run the same check against
  `git archive main lua` to see that it catches the old bug.

## Testing what's on screen (status line, command-line row)

`--headless` has no display: messages go to stderr and often never reach the
screen grid, so `screenstring()` misleads. For anything about what the user
sees, run the real terminal UI under a pseudo-terminal:

```sh
TERM=xterm-256color script -qec "stty rows 40 cols 160; nvim -u INIT -i NONE FILE \
  -c \"autocmd VimEnter * ++once lua dofile([[CHECK]])\"" /dev/null >/dev/null 2>&1
```

- Run the check **after VimEnter**. `-c` commands run during startup, where
  messages and redraws behave differently (`:redrawstatus` wiped echoes there
  but not after startup).
- Write results to a file (`vim.fn.writefile`); the terminal output is noise.
- Read rows with `vim.fn.screenstring(row, col)`: the status line is
  `vim.o.lines - vim.o.cmdheight`, the command line `vim.o.lines`. Don't call
  `:redraw` before reading: it changes what is being tested.
- Keys sent with `nvim_feedkeys()` are only handled once the running code
  returns, so not during `vim.wait()`. Chain steps with `vim.defer_fn()`.
- Don't set `columns` in the test init: it overrides `stty cols`.
- To test vim-airline, append the installed copy to the runtimepath
  (`~/.local/share/nvim/plugged/vim-airline`), read only.
- The test mpv runs with `--no-config`; pass any `mpv.conf` setting under test
  (e.g. `--term-status-msg=...`) in `mpv_args`.

## Useful things to check in a CHECK_LUA

- What is lit: extmarks in the `readalong_hl` namespace (`hl_group` is
  `ReadAlongSentence` or `ReadAlongWord`).
- Where playback is: `require("readalong").position()`.
- Messages: `LOG`. Each action should add at most one short line.
- Timing files: `os.getenv("TEST_TMP") .. "/sync"`.
- Scrolling: set `vim.o.lines = 6` first, then compare `vim.fn.line("w0")`
  and `vim.fn.line(".")` before and after a seek.
- Correctness: compare the lit range at a position with the final timing file
  in `TEST_TMP/sync`, allowing ±0.25 s for the polling interval.

## Checking what the screen shows

Headless Neovim has no screen, so problems like a message that never clears or
a "Press ENTER" prompt need a terminal. Run `nvim` under a pseudo-terminal from
Python (`pty.fork()`) and feed the output to `pyte`. Install it into a temp
dir with `pip install --target "$TMPDIR/pylib" pyte`, not into the repo or the
user's Python. Read `screen.display[-1]` for the message line.

## Before handing over

Also run the quick checks: `loadfile()` on each `lua/readalong/*.lua`,
`python3 -m py_compile aligner/align.py`, and `bash -n` on the shell scripts.
Make sure no mpv you started is still running: `pgrep -af ao=null`.
