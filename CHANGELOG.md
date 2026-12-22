# Changelog

All notable changes to readalong.nvim. Versions follow
[semantic versioning](https://semver.org).

## 0.3.0 (2026-12-22)

### Added

- A progress bar while audio plays. With vim-airline it appears in
  `section_x` with nothing to set up; airline's files are left alone. Other
  status lines can use `require("readalong").progress()` or
  `readalong#progress()`, and `progress = { cmdline = true }` also draws it in
  the command-line row, where it gives way to messages.
- The text after the bar follows mpv's `term-status-msg`, so a countdown of
  the time left at the current speed shows just as it does in mpv.
  `progress.format` sets other text.
- `:checkhealth readalong` says where the progress bar is shown.

### Changed

- `:ReadAlong status` takes the length from mpv when the timing file has none.
- The README screenshot shows the progress bar, and the README lists
  `:ReadAlong reload`.

## 0.2.2 (2026-12-18)

### Changed

- The README shows a screenshot of the plugin highlighting along with the
  audio.

## 0.2.1 (2026-12-18)

### Fixed

- "Text changed since alignment" was shown for files that don't end in a
  newline, even though they hadn't changed.
- The same warning was shown for every timing file without a `text_sha256`,
  which the format allows (for example from a TTS tool). Such files are now
  used without the check.

### Changed

- The help now mentions the warning, like the README, and both say it needs
  `text_sha256` in the timing file.

## 0.2.0 (2026-12-18)

### Added

- `:help readalong`, the full documentation inside Neovim.
- Development notes (`CLAUDE.md`) and a script for testing the plugin in
  headless Neovim without playing audio or touching your config
  (`.claude/skills/headless-test/`).

### Changed

- The README covers updating, uninstalling, the `aligner` option and
  development. It now says the plugin is tested on Linux only.
- Timing files (`*.sync.json`) are ignored by git.

## 0.1.1 (2026-12-18)

### Fixed

- Replacing a text file and its audio with new ones of the same name reused
  the old timings. Timing files now record fingerprints of both files, and
  the file is aligned again when either has changed.
- "Cursor position outside buffer" error when timings pointed past the end of
  the file.

## 0.1.0 (2026-12-18)

First release.

- Highlights the sentence or word being spoken while a file's audio plays
  in mpv.
- Playback starts automatically when a file with same-named audio beside it
  is opened.
- Alignment with faster-whisper, streamed, so highlighting starts about three
  seconds into the first play.
- Follows seeking, pausing and speed changes; scrolls along in long files.
- `:ReadAlong` command, `:checkhealth readalong`, and a JSON timing format
  other tools can write.
