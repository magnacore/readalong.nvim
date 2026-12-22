# readalong.nvim

Read along with audio in Neovim: while the recording of a file plays, the
sentence (or word) being spoken is highlighted.

It was made for text read aloud by a text-to-speech program, where `notes.md`
sits next to `notes.mka`, but it works with any recording of the text.

Open the file and playback starts by itself. Highlighting follows seeking,
pausing and speed changes, and the view scrolls along in long files. A
[progress bar](#progress-bar) in the status line shows how far along the audio
is.

![Neovim with the sentence being read shaded, the word being spoken highlighted in yellow, and a progress bar with the time left in the status line](assets/screenshot.webp)

## How it works

1. **Alignment.** `bin/readalong-align` transcribes the audio with
   [faster-whisper](https://github.com/SYSTRAN/faster-whisper) (word
   timestamps, CPU, about 20× faster than real time) and matches the transcript
   against the file's words. The text decides *what* gets highlighted; the
   recogniser only decides *when*, so misheard words (paths, code, numbers)
   still highlight the right text. Sentence starts are also snapped to the
   pauses in the audio.
2. **Streaming.** The aligner hands over timings as it works through the file,
   so the first time a file plays, highlighting joins about three seconds in
   and then stays ahead of playback. The finished timings are kept in the temp
   folder (`$TMPDIR/readalong-<uid>/`; tmpfs on most systems, so there is
   nothing to clean up). After a reboot a file is simply aligned again.
3. **Playback.** mpv plays the audio with an IPC socket; the plugin asks it for
   the position 20 times a second and highlights the matching text. Ranges are
   pinned to the buffer with extmarks, so small edits don't throw the highlight
   off.

## Requirements

- Neovim 0.10+
- [mpv](https://mpv.io) and ffmpeg
- Python 3.9+

Tested on Linux. macOS should work but hasn't been tried; Windows isn't
supported (mpv is controlled over a Unix socket, and the setup is a shell
script). Alignment runs on the CPU; no GPU is needed.

## Install

The `scripts/setup.sh` step creates a Python environment inside the plugin
folder (~360 MB) and downloads the speech model (~150 MB). Nothing is installed
outside the plugin folder.

**vim-plug**

```vim
Plug 'magnacore/readalong.nvim', { 'do': './scripts/setup.sh' }
```

**lazy.nvim**

```lua
{ "magnacore/readalong.nvim", build = "./scripts/setup.sh", opts = {} }
```

With vim-plug, or to change options, call `setup()` after the plugin is
loaded:

```lua
require("readalong").setup({
  -- mode = "both",                 -- "sentence" (default), "word" or "both"
  -- mpv_args = { "--speed=1.5" },  -- start every playback at 1.5x
})
```

Check the install with `:checkhealth readalong`. Full documentation is in
`:help readalong`.

Suggested key mappings:

```lua
vim.keymap.set("n", "<Leader>a<Space>", "<Cmd>ReadAlong pause<CR>", { desc = "ReadAlong pause/resume" })
vim.keymap.set("n", "<Leader>as", "<Cmd>ReadAlong stop<CR>", { desc = "ReadAlong stop" })
vim.keymap.set("n", "<Leader>ah", "<Cmd>ReadAlong here<CR>", { desc = "ReadAlong play from cursor" })
```

**Updating:** `:PlugUpdate` (or `:Lazy update`) pulls the new version and runs
`setup.sh` again, which updates faster-whisper. **Uninstalling:** remove the
plugin as usual; its environment and model live in the plugin folder and go
with it, and timing files are in the temp folder.

## Use

Open `notes.md`. If `notes.mka` (or `notes.ogg`, `.opus`, `.mp3`, `.m4a`,
`.wav`, `.flac`, `.webm`) is beside it, playback starts straight away. Opening
a file again later, or opening another file in a split while one is playing,
doesn't restart or interrupt anything. Turn this off with `autoplay = false`,
or for the session with `:ReadAlong autoplay`.

| Command | What it does |
|---|---|
| `:ReadAlong play [file]` | Play the audio next to this file (or `file`); resumes if paused |
| `:ReadAlong pause` | Toggle pause |
| `:ReadAlong here` | Play from the sentence under the cursor (also restarts after stop) |
| `:ReadAlong seek +5` / `-5` / `90` | Seek relative or to an absolute second |
| `:ReadAlong speed 1.5` / `+0.1` | Set or change playback speed |
| `:ReadAlong stop` | Stop playback and clear the highlight |
| `:ReadAlong mode sentence\|word\|both` | Choose what is highlighted |
| `:ReadAlong autoplay` | Toggle playing automatically when a file is opened |
| `:ReadAlong follow` | Toggle moving the cursor when the highlight leaves the window |
| `:ReadAlong align` | Align this file again (after editing it) |
| `:ReadAlong reload` | Load this file's timings again |
| `:ReadAlong attach [socket]` | Follow an mpv you started yourself (see below) |
| `:ReadAlong status` | Show position and progress |

mpv runs without a window or terminal; control it with the commands above.
Quitting Neovim stops it. The view only follows the highlight in Normal mode,
so it never moves the cursor while you type.

### Playing in your own mpv instead

```sh
mpv --input-ipc-server=/tmp/mpvsocket notes.mka
```

then `:ReadAlong attach` in Neovim (the socket path is the `socket` option).
mpv's own keys then work as usual.

### Aligning from the shell

```sh
<plugin dir>/bin/readalong-align notes.md       # finds notes.mka, writes notes.sync.json
<plugin dir>/bin/readalong-align notes.md --audio other.ogg --model small.en
```

- `--beam-size 5`: a slightly more thorough search, twice as slow. The default,
  1, was within 0.3 s of it on 62 of 65 sentence starts in testing.
- `--model small.en`: more accurate on technical vocabulary, about three times
  slower. (`tiny.en` is faster but lost whole stretches of a 7-minute test
  recording, so it isn't recommended.)
- `--stream`: also print timings as JSON lines while working (what the plugin
  uses).

Pass these from the plugin with `align_args`, e.g.
`align_args = { "--model", "small.en" }`.

## Options

```lua
require("readalong").setup({
  autoplay = true,          -- play when a file with same-named audio beside it is opened
  mode = "sentence",        -- "sentence" | "word" | "both"
  offset = 0.0,             -- seconds; positive highlights earlier
  poll_ms = 50,             -- how often to ask mpv for the position
  follow = true,            -- move the cursor when the highlight leaves the window
  mpv_cmd = "mpv",
  mpv_args = {},            -- e.g. { "--speed=1.5" }
  socket = "/tmp/mpvsocket",-- default for :ReadAlong attach
  sync_dir = vim.uv.os_tmpdir() .. "/readalong-" .. vim.uv.getuid(), -- where timings are kept
  audio_exts = { "mka", "ogg", "opus", "mp3", "m4a", "wav", "flac", "webm" },
  align_args = {},          -- e.g. { "--model", "small.en" }
  aligner = "<plugin dir>/bin/readalong-align", -- the alignment command
  progress = {               -- the progress bar, see below
    airline = true,          -- add it to vim-airline's section_x
    cmdline = false,         -- also draw it in the command-line row
    width = 20,              -- cells in the bar
    format = nil,            -- text after the bar; nil: mpv's term-status-msg, or "2:13/7:04"
    hold_ms = 3000,          -- command-line row: how long a message stays before the bar returns
    symbols = { done = "━", todo = "─", playing = "", paused = "||" },
  },
})
```

The highlight groups are `ReadAlongSentence` (linked to `Visual`) and
`ReadAlongWord` (linked to `IncSearch`); override them with `:highlight`.

`require("readalong").position()` returns the playback position in seconds, or
nil, for use in a statusline.

## Progress bar

While a file plays, a progress bar shows how far along the audio is:

```
━━━━━━━━────────────── 2:13/7:04
```

- **vim-airline:** the bar appears in `section_x`, left of the file type, with
  nothing to set up. The plugin adds it to airline's `g:airline_section_x`
  setting when Neovim starts; airline's own files aren't touched. Turn this
  off with `progress = { airline = false }`.
- **Other status lines:** `require("readalong").progress()` returns the bar
  for the window being drawn, or `""`. For Vimscript status lines there is
  `readalong#progress()`, for example
  `set statusline+=%{readalong#progress()}`.
- **Command-line row:** with `progress = { cmdline = true }` the bar is also
  drawn in the row under the status line. That row is shared, so the bar is
  only drawn in Normal mode, and when a message appears it is left alone for
  `hold_ms` before the bar returns. Nothing is drawn with `cmdheight=0`.

**The text after the bar** follows mpv's status line: if your `mpv.conf` sets
`term-status-msg`, mpv fills in the same text, so a countdown like
`${playtime-remaining}` (the time left at the current speed) appears just as
it does in mpv. Set `format` to use other text, in mpv's
[property expansion](https://mpv.io/manual/master/#property-expansion) syntax,
for example `format = "${time-remaining} left"`. Without either, the text is
the position and length (`2:13/7:04`), with `||` in front while paused.

The default characters are in most monospace fonts. With a
[Nerd Font](https://www.nerdfonts.com) you can use its play and pause icons:
`symbols = { playing = "\u{f04b}", paused = "\u{f04c}" }`.

## Timing file format

The plugin reads `notes.sync.json` beside the text if there is one (written by
another tool, or by running `bin/readalong-align` yourself), and otherwise the
one it generated in `sync_dir`, named `notes-<hash of the full path>.sync.json`
so files with the same name in different folders don't collide. A generated
file records fingerprints of the text and the audio; if either has been
replaced since (same names, new content), it is discarded and the file is
aligned again.

Version 1. Times are in seconds. Ranges are
`[start_line, start_col, end_line, end_col]`: 0-based, byte columns, end
exclusive.

```json
{
  "version": 1,
  "text_file": "notes.md",
  "audio_file": "notes.mka",
  "text_sha256": "…",
  "audio_fingerprint": "…",
  "duration": 88.442,
  "match_ratio": 0.937,
  "sentences": [{ "start": 0.0, "end": 3.22, "range": [0, 0, 0, 34] }],
  "words":     [{ "start": 0.0, "end": 0.4,  "range": [0, 0, 0, 4] }]
}
```

`text_sha256` is the sha256 of the text file's bytes; `audio_fingerprint` is
the sha256 of the audio file's bytes in base64 (Neovim's `sha256()` can't hash
binary data). Both are optional for files written by other tools; without
`text_sha256` the plugin can't warn when the text no longer matches.

Any tool that writes this format works with the plugin, for example a TTS
program that records Google Cloud's SSML `<mark>` timepoints.

## Limits

- Word timing comes from speech recognition: within about 0.1–0.2 s, and
  rougher on spelled-out paths and code.
- One playback session at a time.
- Timings are for the saved file. If you change and save it, the next play
  re-aligns it automatically (or run `:ReadAlong align`). Unsaved edits made
  during playback can shift the highlight; the plugin warns when the text no
  longer matches.

## Development

Changes follow gitflow: work happens on `feature/*` branches off `develop`,
releases are merged into `main` and tagged `vX.Y.Z`, and urgent fixes use
`hotfix/*` branches off `main`. See [CHANGELOG.md](CHANGELOG.md) for what
changed in each release.

There are no automated tests. `.claude/skills/headless-test/run-headless.sh`
runs the plugin from a checkout in headless Neovim with its own config dirs,
temp timing files and muted mpv, so changes can be checked without touching
your setup or playing audio. [CLAUDE.md](CLAUDE.md) has notes for working on
the code.

## License

Apache-2.0, like Neovim. See [LICENSE](LICENSE).
