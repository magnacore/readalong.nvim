#!/usr/bin/env python3
"""Align a text file with a recording of it being read aloud.

Writes <text>.sync.json next to the text file: one entry per sentence and per
word, each with the time it is spoken and where it sits in the text file
(0-based line, byte column; end exclusive -- the units Neovim's extmarks use).

How: faster-whisper transcribes the audio with word timestamps, then the
transcript's words are matched against the file's words with a sequence
diff. Words the recogniser heard differently (paths, code, numbers read out)
take their time from the transcript words they were matched against, or are
spread evenly between their matched neighbours. The text decides what is
highlighted; the recogniser only decides when.
"""

from __future__ import annotations

import argparse
import base64
import bisect
import difflib
import hashlib
import json
import os
import re
import subprocess
import sys
import unicodedata
from dataclasses import dataclass
from pathlib import Path

AUDIO_EXTS = (".mka", ".ogg", ".opus", ".mp3", ".m4a", ".wav", ".flac", ".webm")

# A matching unit is a run of letters/digits. Splitting both sides the same way
# lets "collection.anki2" in the text meet "collection.anki 2" in a transcript.
UNIT_RE = re.compile(r"[^\W_]+")
WORD_RE = re.compile(r"\S+")

# A line that starts a new block in Markdown: list item, heading, quote, table.
BLOCK_START_RE = re.compile(r"\s*(?:[-*+>|]|\d+[.)]|#{1,6})(?:\s|$)")
HEADING_RE = re.compile(r"\s*#{1,6}\s")
SENTENCE_END_RE = re.compile(r"[.!?][\"'’”)\]*_`]*$")
ABBREVIATIONS = {"e.g.", "i.e.", "etc.", "vs.", "mr.", "mrs.", "ms.", "dr.", "st.", "no.", "fig."}


def norm(s: str) -> str:
    return unicodedata.normalize("NFKC", s).casefold()


@dataclass
class Word:
    start: int  # char offsets into the text, end exclusive (trimmed of markup)
    end: int
    raw_end: int  # end of the whole whitespace-delimited token
    raw: str
    first_unit: int = 0
    last_unit: int = 0  # exclusive
    t0: float = 0.0
    t1: float = 0.0


@dataclass
class Unit:
    text: str
    word: int
    t0: float = -1.0
    t1: float = -1.0


def tokenize(text: str) -> tuple[list[Word], list[Unit]]:
    words: list[Word] = []
    units: list[Unit] = []
    for m in WORD_RE.finditer(text):
        found = list(UNIT_RE.finditer(m.group()))
        if not found:
            continue  # pure markup or symbols: "-", "**", "→"
        w = Word(
            start=m.start() + found[0].start(),
            end=m.start() + found[-1].end(),
            raw_end=m.end(),
            raw=m.group(),
            first_unit=len(units),
        )
        for f in found:
            units.append(Unit(norm(f.group()), len(words)))
        w.last_unit = len(units)
        words.append(w)
    return words, units


def line_of(text: str, line_starts: list[int], off: int) -> str:
    i = bisect.bisect_right(line_starts, off) - 1
    end = text.find("\n", line_starts[i])
    return text[line_starts[i] : end if end != -1 else len(text)]


def split_sentences(text: str, words: list[Word]) -> list[tuple[int, int]]:
    """Group words into sentences; returns [first_word, last_word) pairs."""
    line_starts = [0] + [i + 1 for i, c in enumerate(text) if c == "\n"]
    bounds = [0]
    for i in range(1, len(words)):
        prev, cur = words[i - 1], words[i]
        gap = text[prev.raw_end : cur.start]
        boundary = False
        if SENTENCE_END_RE.search(prev.raw) and norm(prev.raw).strip("*_`") not in ABBREVIATIONS:
            boundary = True
        elif "\n" in gap:
            line_start = text.rfind("\n", 0, cur.start) + 1
            if (
                re.search(r"\n[ \t]*\n", gap)
                or BLOCK_START_RE.match(text[line_start : cur.start])
                or HEADING_RE.match(line_of(text, line_starts, prev.start))
            ):
                boundary = True
        if boundary:
            bounds.append(i)
    bounds.append(len(words))
    return [(bounds[k], bounds[k + 1]) for k in range(len(bounds) - 1) if bounds[k] < bounds[k + 1]]


def transcribe(samples, model_name: str, language: str | None, threads: int, beam_size: int):
    """Yield (units, end_time) for each stretch of speech, in order, as it is recognised."""
    from faster_whisper import WhisperModel

    log(f"loading model {model_name} ...")
    model = WhisperModel(model_name, device="cpu", compute_type="int8", cpu_threads=threads)
    log("transcribing ...")
    # Not faster-whisper's batched mode: on a 7-minute test it dropped stretches of
    # audio and matched barely three words in four.
    segments, _ = model.transcribe(samples, language=language, word_timestamps=True, beam_size=beam_size)
    for seg in segments:
        units: list[Unit] = []
        for w in seg.words or []:
            parts = UNIT_RE.findall(norm(w.word))
            total = sum(len(p) for p in parts) or 1
            t = w.start
            for p in parts:
                dt = (w.end - w.start) * len(p) / total
                units.append(Unit(p, -1, t, t + dt))
                t += dt
        yield units, float(seg.end)


def decode(audio: Path):
    """16 kHz mono float samples, via the system ffmpeg.

    faster-whisper's own decoder (PyAV) breaks whenever PyAV changes its API,
    and ffmpeg is already needed by most people who have audio files at all.
    """
    import numpy as np

    cmd = ["ffmpeg", "-nostdin", "-v", "error", "-i", str(audio), "-f", "f32le", "-ac", "1", "-ar", "16000", "-"]
    try:
        pcm = subprocess.run(cmd, capture_output=True, check=True).stdout
    except FileNotFoundError:
        raise SystemExit("readalong-align: ffmpeg is not installed")
    except subprocess.CalledProcessError as e:
        raise SystemExit(f"readalong-align: ffmpeg could not read {audio.name}: {e.stderr.decode().strip()}")
    return np.frombuffer(pcm, dtype=np.float32)


def silences(samples, rate: int = 16000, threshold_db: float = -35.0, min_len: float = 0.2) -> list[tuple[float, float]]:
    """Quiet stretches of the recording, as (start, end) seconds."""
    import numpy as np

    hop = rate // 100  # 10 ms frames
    n = len(samples) // hop
    if n == 0:
        return []
    frames = samples[: n * hop].reshape(n, hop)
    db = 20 * np.log10(np.sqrt((frames**2).mean(axis=1)) + 1e-10)
    quiet = db < threshold_db
    runs, start = [], None
    for i, q in enumerate(quiet):
        if q and start is None:
            start = i
        elif not q and start is not None:
            if (i - start) / 100 >= min_len:
                runs.append((start / 100, i / 100))
            start = None
    return runs


def snap_out_of_silence(units: list[Unit], quiet: list[tuple[float, float]]) -> None:
    """Whisper tends to start a word inside the pause before it; start it when the pause ends."""
    if not quiet:
        return
    starts = [a for a, _ in quiet]
    for u in units:
        i = bisect.bisect_right(starts, u.t0) - 1
        if i >= 0 and quiet[i][0] <= u.t0 < quiet[i][1]:
            u.t0 = quiet[i][1]
            u.t1 = max(u.t1, u.t0)


def assign_times(text_units: list[Unit], asr: list[Unit], duration: float) -> tuple[float, list[tuple[int, int]]]:
    """Give every text unit a time.

    Returns the fraction matched exactly, and the [i1, i2) ranges of text units
    that were.
    """
    for u in text_units:
        u.t0 = u.t1 = -1.0
    sm = difflib.SequenceMatcher(None, [u.text for u in text_units], [u.text for u in asr], autojunk=False)
    matched = 0
    blocks: list[tuple[int, int]] = []
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == "equal":
            for k in range(i2 - i1):
                text_units[i1 + k].t0, text_units[i1 + k].t1 = asr[j1 + k].t0, asr[j1 + k].t1
            matched += i2 - i1
            blocks.append((i1, i2))
        elif tag == "replace":
            # Heard differently: spread the transcript span's time across the text span.
            spread(text_units[i1:i2], asr[j1].t0, asr[j2 - 1].t1)
    # Units the transcript has nothing for: spread between their timed neighbours.
    i = 0
    n = len(text_units)
    while i < n:
        if text_units[i].t0 >= 0:
            i += 1
            continue
        j = i
        while j < n and text_units[j].t0 < 0:
            j += 1
        lo = text_units[i - 1].t1 if i > 0 else 0.0
        hi = text_units[j].t0 if j < n else duration
        spread(text_units[i:j], lo, max(lo, hi))
        i = j
    # Keep time moving forward even where the matcher crossed wires.
    last = 0.0
    for u in text_units:
        u.t0 = max(u.t0, last)
        u.t1 = max(u.t1, u.t0)
        last = u.t0
    return (matched / n if n else 0.0), blocks


def spread(units: list[Unit], t0: float, t1: float) -> None:
    total = sum(len(u.text) for u in units) or 1
    t = t0
    for u in units:
        dt = (t1 - t0) * len(u.text) / total
        u.t0, u.t1 = t, t + dt
        t += dt


class Positions:
    """Char offset -> (0-based line, byte column)."""

    def __init__(self, text: str):
        self.text = text
        self.starts = [0] + [i + 1 for i, c in enumerate(text) if c == "\n"]

    def __call__(self, off: int) -> tuple[int, int]:
        line = bisect.bisect_right(self.starts, off) - 1
        return line, len(self.text[self.starts[line] : off].encode("utf-8"))


def find_audio(text_path: Path) -> Path | None:
    for ext in AUDIO_EXTS:
        p = text_path.with_suffix(ext)
        if p.exists():
            return p
    return None


def log(msg: str) -> None:
    print(f"readalong-align: {msg}", file=sys.stderr, flush=True)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("text", type=Path, help="the text file that was read aloud")
    ap.add_argument("--audio", type=Path, help="the recording (default: same name, audio extension)")
    ap.add_argument("--output", type=Path, help="where to write (default: <text>.sync.json)")
    ap.add_argument("--model", default="base.en", help="faster-whisper model (default: base.en)")
    ap.add_argument("--language", default="en", help="spoken language, or 'auto' (default: en)")
    ap.add_argument("--threads", type=int, default=0, help="CPU threads (default: all)")
    ap.add_argument("--beam-size", type=int, default=1,
                    help="search width; 5 is slightly more accurate and twice as slow (default: 1)")
    ap.add_argument("--stream", action="store_true",
                    help="also print timings as JSON lines on stdout while working")
    args = ap.parse_args()

    text_path: Path = args.text.resolve()
    audio = (args.audio or find_audio(text_path) or Path()).resolve()
    if not audio.is_file():
        log(f"no audio found for {text_path.name}; pass --audio")
        return 2
    output = args.output or text_path.with_name(text_path.stem + ".sync.json")

    raw = text_path.read_bytes()
    text = raw.decode("utf-8", errors="replace")
    words, text_units = tokenize(text)
    if not words:
        log("the text has no words in it")
        return 2

    samples = decode(audio)
    duration = len(samples) / 16000
    quiet = silences(samples)
    groups = split_sentences(text, words)
    pos = Positions(text)

    def rng(a: int, b: int) -> list[int]:
        return [*pos(a), *pos(b)]

    def compute(asr: list[Unit]) -> tuple[float, list[tuple[int, int]]]:
        """Time every unit, word and sentence from the transcript so far."""
        ratio, blocks = assign_times(text_units, asr, duration)
        for w in words:
            w.t0 = text_units[w.first_unit].t0
            w.t1 = text_units[w.last_unit - 1].t1
        for a, _ in groups:
            # A sentence does not begin with a pause: if one follows its start
            # almost at once, the recogniser started it early.
            w = words[a]
            for q0, q1 in quiet:
                if w.t0 <= q0 <= w.t0 + 0.4 and q1 - q0 >= 0.3 and q1 < w.t1 + 1.0:
                    w.t0 = q1
                    w.t1 = max(w.t1, q1)
                    break
        return ratio, blocks

    def sentence_item(a: int, b: int) -> dict:
        return {"start": round(words[a].t0, 3), "end": round(words[b - 1].t1, 3),
                "range": rng(words[a].start, words[b - 1].end)}

    def word_item(w: Word) -> dict:
        return {"start": round(w.t0, 3), "end": round(w.t1, 3), "range": rng(w.start, w.end)}

    stream = Stream(args.stream)
    # Both fingerprints go in the timing file, so a reader can tell when the text
    # or the audio has been replaced since (same names, new content).
    # The audio's is taken over its base64 text, because that is what Neovim's
    # sha256() can hash (it refuses binary data).
    text_sha = hashlib.sha256(raw).hexdigest()
    audio_fp = hashlib.sha256(base64.b64encode(audio.read_bytes())).hexdigest()
    stream.send({"type": "meta", "duration": round(duration, 3), "text_sha256": text_sha, "audio_fingerprint": audio_fp})
    sent = {"sentences": 0, "words": 0}
    last_start = {"sentences": 0.0, "words": 0.0}
    last_update = -1e9

    def send_new(kind: str, items: list[dict]) -> None:
        new = items[sent[kind]:]
        for it in new:  # never let a later item start before one already sent
            it["start"] = max(it["start"], last_start[kind])
            it["end"] = max(it["end"], it["start"])
            last_start[kind] = it["start"]
        if new:
            stream.send({"type": kind, "items": new})
            sent[kind] += len(new)

    asr: list[Unit] = []
    for units, covered in transcribe(samples, args.model, None if args.language == "auto" else args.language,
                                     args.threads, args.beam_size):
        snap_out_of_silence(units, quiet)
        asr.extend(units)
        if not args.stream or covered - last_update < 5.0 or not asr:
            continue
        last_update = covered
        # Hand over only what later audio can no longer change: text up to the
        # end of the last solid run of matched words, heard at least a second
        # before the end of what has been recognised so far.
        _, blocks = compute(asr)
        done = 0
        for i1, i2 in reversed(blocks):
            if i2 - i1 >= 3 and text_units[i2 - 1].t1 <= covered - 1.0:
                done = i2
                break
        send_new("words", [word_item(w) for w in words if w.last_unit <= done])
        send_new("sentences", [sentence_item(a, b) for a, b in groups if words[b - 1].last_unit <= done])

    if not asr:
        log("the recogniser heard nothing")
        return 1
    ratio, _ = compute(asr)
    sentences = [sentence_item(a, b) for a, b in groups]
    out = {
        "version": 1,
        "generator": f"readalong-align (faster-whisper {args.model})",
        "text_file": text_path.name,
        "audio_file": audio.name,
        "text_sha256": text_sha,
        "audio_fingerprint": audio_fp,
        "duration": round(duration, 3),
        "match_ratio": round(ratio, 3),
        "sentences": sentences,
        "words": [word_item(w) for w in words],
    }
    # Written whole and then renamed, so a reader never sees half a file.
    tmp = output.with_name(output.name + ".part")
    tmp.write_text(json.dumps(out, indent=1) + "\n", encoding="utf-8")
    tmp.replace(output)
    stream.send({"type": "done", "output": str(output)})
    log(f"{len(sentences)} sentences, {len(words)} words, {ratio:.0%} matched exactly -> {output.name}")
    if ratio < 0.6:
        log("warning: under 60% matched; is this the right audio for this text?")
    return 0


class Stream:
    """JSON lines on stdout for --stream. If the reader goes away (Neovim quit),
    stop talking but carry on: the timing file is still worth finishing."""

    def __init__(self, on: bool):
        self.on = on

    def send(self, msg: dict) -> None:
        if not self.on:
            return
        try:
            sys.stdout.write(json.dumps(msg, separators=(",", ":")) + "\n")
            sys.stdout.flush()
        except (BrokenPipeError, OSError):
            self.on = False
            try:
                sys.stdout = open(os.devnull, "w")
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())
