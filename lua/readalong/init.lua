-- ReadAlong: highlight the sentence (or word) being spoken while mpv plays
-- the recording of a text file.
--
-- Timing comes from <file>.sync.json, written by bin/readalong-align. Playback
-- position comes from mpv over its IPC socket, polled a few times a second.
local mpv = require("readalong.mpv")
local progress = require("readalong.progress")
local timings = require("readalong.timings")

local M = {}

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

M.config = {
  autoplay = true, -- play when a file with same-named audio beside it is opened
  mode = "sentence", -- "sentence" | "word" | "both"
  offset = 0.0, -- seconds added to the playback time; positive highlights earlier
  poll_ms = 50, -- how often to ask mpv where it is
  follow = true, -- move the cursor along when the highlight leaves the window
  mpv_cmd = "mpv",
  mpv_args = {}, -- extra arguments, e.g. { "--speed=1.5" }
  socket = "/tmp/mpvsocket", -- default socket for :ReadAlong attach
  -- Where timing files are written. The temp dir is tmpfs on most systems, so
  -- they vanish at reboot and the file is re-aligned on its next play.
  sync_dir = vim.uv.os_tmpdir() .. "/readalong-" .. vim.uv.getuid(),
  audio_exts = { "mka", "ogg", "opus", "mp3", "m4a", "wav", "flac", "webm" },
  aligner = root .. "/bin/readalong-align",
  align_args = {}, -- e.g. { "--model", "small.en" }
  -- The progress bar while audio plays: "━━━━━━────── 2:13/7:04".
  progress = {
    airline = true, -- add it to vim-airline's section_x, when airline is installed
    cmdline = false, -- also draw it in the command-line row
    width = 20, -- cells in the bar
    -- Text after the bar, in mpv's property-expansion syntax, e.g.
    -- "${playtime-remaining}". nil: your mpv's term-status-msg if it sets one,
    -- otherwise the position and length ("2:13/7:04").
    format = nil,
    hold_ms = 3000, -- in the command-line row, how long a message is left before the bar returns
    symbols = { done = "━", todo = "─", playing = "", paused = "||" },
  },
}

local hl_ns = vim.api.nvim_create_namespace("readalong_hl")
local SENTENCE_HL, WORD_HL = 1, 2

-- The one playback session: { buf, timings, client, proc, owned, timer, pos, si, wi,
-- paused, duration, format, status, bar, cmdline }
local S = nil

-- One short line per action: several messages at once, or one wider than the
-- screen, make Neovim stop at "Press ENTER".
local function notify(msg, level)
  vim.notify("ReadAlong: " .. msg, level or vim.log.levels.INFO, { title = "ReadAlong" })
end

local function err(msg) notify(msg, vim.log.levels.ERROR) end

--- Where the aligner writes the timing file for `text`. The name carries a hash
--- of the full path, so notes.md in two folders don't share one.
local function sync_target(text)
  local full = vim.fn.fnamemodify(text, ":p")
  return string.format("%s/%s-%s.sync.json", M.config.sync_dir, vim.fn.fnamemodify(full, ":t:r"),
    vim.fn.sha256(full):sub(1, 12))
end

--- The timing file to read: one beside the text (made by another tool, or by
--- hand) wins over the generated one.
local function sync_path(text)
  local beside = vim.fn.fnamemodify(text, ":r") .. ".sync.json"
  if vim.fn.filereadable(beside) == 1 then return beside end
  return sync_target(text)
end

local function find_audio(text)
  local base = vim.fn.fnamemodify(text, ":r")
  for _, ext in ipairs(M.config.audio_exts) do
    if vim.fn.filereadable(base .. "." .. ext) == 1 then return base .. "." .. ext end
  end
end

local function fmt_time(t)
  t = math.max(0, math.floor(t or 0))
  return string.format("%d:%02d", math.floor(t / 60), t % 60)
end

local function load_timings(buf)
  local text = vim.api.nvim_buf_get_name(buf)
  local t, e = timings.load(buf, sync_path(text))
  if t and t.stale then
    notify("text changed since alignment; :ReadAlong align to refresh",
      vim.log.levels.WARN)
  end
  return t, e
end

---------------------------------------------------------------------------
-- Highlighting
---------------------------------------------------------------------------

local function follow(row)
  if not M.config.follow or vim.api.nvim_get_mode().mode:sub(1, 1) ~= "n" then return end
  local win = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(win) ~= S.buf then
    win = vim.fn.bufwinid(S.buf)
    if win == -1 then return end
  end
  -- Timings made for other text can point past the end; never chase them there.
  row = math.min(row, vim.api.nvim_buf_line_count(S.buf) - 1)
  local top, bot = vim.fn.line("w0", win), vim.fn.line("w$", win)
  if row + 1 < top or row + 1 > bot - 1 then
    pcall(vim.api.nvim_win_call, win, function()
      vim.api.nvim_win_set_cursor(win, { row + 1, 0 })
      vim.cmd("normal! zz")
    end)
  end
end

local function set_hl(id, seg, group, priority)
  if not seg then
    pcall(vim.api.nvim_buf_del_extmark, S.buf, hl_ns, id)
    return
  end
  local r, c, er, ec = timings.range(S.buf, seg)
  if not r then return end
  vim.api.nvim_buf_set_extmark(S.buf, hl_ns, r, c, {
    id = id,
    end_row = er,
    end_col = ec,
    hl_group = group,
    priority = priority,
    strict = false,
  })
  return r
end

local function clear_hl()
  if S and vim.api.nvim_buf_is_valid(S.buf) then
    vim.api.nvim_buf_clear_namespace(S.buf, hl_ns, 0, -1)
    S.si, S.wi = nil, nil
  end
end

local function update(pos)
  local t = S.timings
  if not t then return end
  pos = pos + M.config.offset
  local mode = M.config.mode

  local si, wi
  if mode ~= "word" then
    si = timings.at_time(t.sentences, pos)
    -- Past the last sentence: either it is over, or (while still aligning)
    -- playback has got ahead of the timings. Either way, nothing to light.
    if si == #t.sentences and pos > t.sentences[si].stop + (t.complete and 1.5 or 0.3) then si = nil end
  end
  if mode ~= "sentence" then
    wi = timings.at_time(t.words, pos)
    -- In a long pause, no word is being spoken.
    if wi and pos > t.words[wi].stop + 0.6 then wi = nil end
  end

  if si ~= S.si then
    S.si = si
    local row = set_hl(SENTENCE_HL, si and t.sentences[si], "ReadAlongSentence", 4200)
    if row and mode ~= "word" then follow(row) end
  end
  if wi ~= S.wi then
    S.wi = wi
    local row = set_hl(WORD_HL, wi and t.words[wi], "ReadAlongWord", 4300)
    if row and mode == "word" then follow(row) end
  end
end

---------------------------------------------------------------------------
-- Alignment jobs
---------------------------------------------------------------------------

-- One aligner per text file at a time, keyed by path. It streams timings as it
-- works (--stream); everyone listening gets them, and a listener that joins
-- late starts from job.sentences / job.words, everything streamed so far.
local jobs = {}

local function model_info()
  local model = "base.en"
  for i, a in ipairs(M.config.align_args) do
    if a == "--model" and M.config.align_args[i + 1] then model = M.config.align_args[i + 1] end
  end
  return model, vim.fn.isdirectory(root .. "/.cache/huggingface/hub/models--Systran--faster-whisper-" .. model) == 1
end

local function aligning_message()
  local model, cached = model_info()
  notify("aligning…" .. (cached and "" or " (first downloading the " .. model .. " speech model, once)"))
end

--- Align `text`, or join the run already going for it. listener(ev) gets
--- { type = "meta" | "sentences" | "words", ... } as they stream, then
--- { type = "done", ok, summary | error }. Returns the job, or nil on failure.
local function align_job(text, listener)
  local job = jobs[text]
  if job then
    job.listeners[#job.listeners + 1] = listener
    return job
  end
  if vim.fn.executable(M.config.aligner) == 0 then
    listener({ type = "done", ok = false, error = "aligner missing; run " .. root .. "/scripts/setup.sh" })
    return nil
  end

  job = { out = sync_target(text), sentences = {}, words = {}, listeners = { listener }, partial = "", stderr = "" }
  jobs[text] = job
  vim.fn.mkdir(M.config.sync_dir, "p", tonumber("700", 8))
  local cmd = { M.config.aligner, text, "--output", job.out, "--stream" }
  vim.list_extend(cmd, M.config.align_args)

  local function emit(ev)
    for _, l in ipairs(job.listeners) do l(ev) end
  end
  local function feed(data)
    job.partial = job.partial .. data
    while true do
      local nl = job.partial:find("\n", 1, true)
      if not nl then break end
      local ok, msg = pcall(vim.json.decode, job.partial:sub(1, nl - 1))
      job.partial = job.partial:sub(nl + 1)
      if ok and type(msg) == "table" then
        if msg.type == "meta" then
          job.meta = msg
          emit(msg)
        elseif msg.type == "sentences" or msg.type == "words" then
          vim.list_extend(job[msg.type], msg.items)
          emit(msg)
        end
      end
    end
  end

  local ok, e = pcall(vim.system, cmd, {
    text = true,
    stdout = function(_, data) if data then vim.schedule(function() feed(data) end) end end,
    stderr = function(_, data) if data then job.stderr = job.stderr .. data end end,
  }, function(res)
    vim.schedule(function()
      jobs[text] = nil
      local lines = vim.split(vim.trim(job.stderr), "\n")
      if res.code == 0 then
        local n, pct = (lines[#lines] or ""):match("(%d+) sentences.-(%d+%%) matched")
        emit({ type = "done", ok = true, summary = n and string.format("aligned: %s sentences, %s matched", n, pct) or "aligned" })
      else
        emit({ type = "done", ok = false, error = table.concat(vim.list_slice(lines, math.max(1, #lines - 4)), "\n") })
      end
    end)
  end)
  if not ok then
    jobs[text] = nil
    listener({ type = "done", ok = false, error = tostring(e) })
    return nil
  end
  return job
end

---------------------------------------------------------------------------
-- Session
---------------------------------------------------------------------------

local function redraw_status()
  pcall(vim.cmd.redrawstatus, { bang = true })
end

function M.stop()
  local s = S
  if not s then return end
  clear_hl()
  S = nil
  if s.bar then
    redraw_status()
    if s.cmdline then pcall(progress.cmdline_clear, s.cmdline) end
  end
  if s.timer then
    s.timer:stop()
    s.timer:close()
  end
  if s.client then s.client:close() end
  if s.owned and s.proc then pcall(s.proc.kill, s.proc, 15) end
  pcall(vim.api.nvim_del_augroup_by_id, s.augroup)
end

--- Redraw the progress bar where it is shown, when its text has changed
--- (about once a second while playing).
local function refresh_progress(s)
  local cfg = M.config.progress
  -- Wait for mpv's text rather than flash our own first.
  if not cfg or s.format_pending or (s.format and not s.status) then return end
  local dur = s.duration or (s.timings and s.timings.data.duration)
  local bar = progress.render(s.pos, dur, s.paused, cfg, nil, s.status)
  if bar == s.bar then return end
  s.bar = bar
  if vim.api.nvim_get_mode().blocking then return end
  redraw_status()
  if cfg.cmdline then
    s.cmdline = s.cmdline or {}
    local line = progress.render(s.pos, dur, s.paused, cfg, progress.cmdline_width(), s.status)
    if line then progress.cmdline_show(s.cmdline, line, cfg.hold_ms or 3000) end
  end
end

local function poll()
  local s = S
  if not s or not s.client or s.waiting then return end
  s.waiting = true
  s.client:get("time-pos", function(pos)
    s.waiting = false
    if S ~= s then return end
    if type(pos) == "number" then
      s.pos = pos
      update(pos)
      refresh_progress(s)
    end
  end)
  -- mpv fills in the progress text; a few times a second is plenty for it.
  if s.format and vim.uv.now() - (s.expanded_at or 0) >= 250 then
    s.expanded_at = vim.uv.now()
    s.client:command({ "expand-text", s.format }, function(text)
      if S ~= s or type(text) ~= "string" then return end
      s.status = vim.trim(text)
      refresh_progress(s)
    end)
  end
end

local function new_session(buf, t, owned)
  M.stop()
  S = { buf = buf, timings = t, owned = owned }
  S.augroup = vim.api.nvim_create_augroup("readalong_session", { clear = true })
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = S.augroup,
    buffer = buf,
    callback = function() M.stop() end,
  })
  return S
end

local function connect(s, sock, timeout_ms)
  mpv.connect(sock, {
    timeout_ms = timeout_ms,
    on_close = function()
      if S == s then
        M.stop()
        notify(s.owned and "finished" or "mpv closed; detached")
      end
    end,
  }, function(client, e)
    if S ~= s then
      if client then client:close() end
      return
    end
    if not client then
      err("Could not connect to mpv at " .. sock .. ": " .. tostring(e))
      M.stop()
      return
    end
    s.client = client
    client:observe("pause", function(v) s.paused = v == true end)
    client:observe("duration", function(v) if type(v) == "number" then s.duration = v end end)
    local cfg = M.config.progress
    if cfg and cfg.format then
      s.format = cfg.format
    elseif cfg then
      -- Show what mpv's own status line shows, if it has been set up.
      s.format_pending = true
      client:get("term-status-msg", function(v)
        if S ~= s then return end
        s.format_pending = false
        if type(v) == "string" and v ~= "" then s.format = v end
      end)
    end
    s.timer = vim.uv.new_timer()
    s.timer:start(0, M.config.poll_ms, vim.schedule_wrap(poll))
  end)
end

--- Give session `s` timings as the aligner streams them: highlighting starts a
--- few seconds into playback and keeps ahead of it, and the final file takes
--- over when the aligner finishes.
local cache_fresh

local function stream_into(s, text)
  local t = timings.new(s.buf)
  s.timings = t
  local waiting = true
  local job = align_job(text, function(ev)
    if S ~= s then return end
    if ev.type == "meta" then
      t.data.duration = ev.duration
    elseif ev.type == "sentences" or ev.type == "words" then
      timings.append(s.buf, t, ev.type, ev.items)
      if waiting then
        waiting = false
        vim.api.nvim_echo({ { "" } }, false, {}) -- highlights speak for themselves now
      end
    elseif ev.type == "done" then
      if ev.ok then M.reload() else err("alignment failed: " .. ev.error) end
    end
  end)
  if job then
    if job.meta then t.data.duration = job.meta.duration end
    timings.append(s.buf, t, "sentences", job.sentences)
    timings.append(s.buf, t, "words", job.words)
  end
end

--- Whether the generated timing file still belongs to this text and recording:
--- the names may be the same while the contents have been replaced.
cache_fresh = function(path, text, audio)
  local data = timings.peek(path)
  local text_sum = timings.file_sha256(text)
  if not data or not text_sum or data.text_sha256 ~= text_sum then return false end
  return not audio or data.audio_fingerprint == timings.file_fingerprint(audio)
end

--- Timings for session `s`: from the file if there is one, otherwise streamed
--- from a new (or running) alignment. False if neither is possible.
local function provide_timings(s, text, audio)
  local path = sync_path(text)
  if path == sync_target(text) and vim.fn.filereadable(path) == 1 and not cache_fresh(path, text, audio) then
    os.remove(path) -- made for an earlier text or recording with the same name
  end
  if vim.fn.filereadable(path) == 1 then
    local t, e = load_timings(s.buf)
    if not t then return err(e) end
    s.timings = t
  elseif vim.bo[s.buf].modified then
    notify("save the file to get highlights", vim.log.levels.WARN)
  else
    if not jobs[text] then aligning_message() end
    stream_into(s, text)
  end
end

--- Play the audio for the current buffer, or resume if it is already playing.
function M.play(audio, start_at)
  local buf = vim.api.nvim_get_current_buf()
  if S and S.client and S.buf == buf and not audio and not start_at then
    S.client:set("pause", false)
    return
  end
  local text = vim.api.nvim_buf_get_name(buf)
  if text == "" then return err("This buffer has no file name.") end
  audio = audio and vim.fn.fnamemodify(audio, ":p") or find_audio(text)
  if not audio or vim.fn.filereadable(audio) == 0 then
    return err("No audio found next to " .. vim.fn.fnamemodify(text, ":t") .. "; try :ReadAlong play {file}")
  end
  if vim.fn.executable(M.config.mpv_cmd) == 0 then return err(M.config.mpv_cmd .. " is not installed.") end

  local s = new_session(buf, nil, true)
  provide_timings(s, text, audio)
  local sock = vim.fn.tempname() .. ".mpv"
  local cmd = { M.config.mpv_cmd, "--no-video", "--no-terminal", "--force-window=no", "--input-ipc-server=" .. sock }
  vim.list_extend(cmd, M.config.mpv_args)
  if start_at then cmd[#cmd + 1] = string.format("--start=%.3f", start_at) end
  vim.list_extend(cmd, { "--", audio })

  local ok, proc = pcall(vim.system, cmd, {}, function()
    vim.schedule(function()
      if S == s then
        M.stop()
        notify("finished")
      end
    end)
  end)
  if not ok then
    M.stop()
    return err("Could not start mpv: " .. tostring(proc))
  end
  s.proc = proc
  connect(s, sock, 5000)
end

--- Follow an mpv you started yourself with --input-ipc-server=SOCKET.
function M.attach(sock)
  sock = sock and vim.fn.expand(sock) or M.config.socket
  local buf = vim.api.nvim_get_current_buf()
  local text = vim.api.nvim_buf_get_name(buf)
  if text == "" then return err("This buffer has no file name.") end
  local s = new_session(buf, nil, false)
  provide_timings(s, text, find_audio(text))
  connect(s, sock, 1000)
end

local function need_client()
  if S and S.client then return S.client end
  err("Nothing is playing. Start with :ReadAlong play")
end

function M.pause()
  local c = need_client()
  if c then c:command({ "cycle", "pause" }) end
end

function M.seek(arg)
  local c = need_client()
  local n = tonumber(arg)
  if not c then return end
  if not n then return err("Usage: :ReadAlong seek {+secs|-secs|secs}") end
  c:command({ "seek", n, arg:match("^[+-]") and "relative" or "absolute" })
end

function M.speed(arg)
  local c = need_client()
  if not c then return end
  local n = tonumber(arg or "")
  local function show() c:get("speed", function(v) if v then notify(string.format("speed %.2f×", v)) end end) end
  if not n then return show() end
  if arg:match("^[+-]") then c:command({ "add", "speed", n }, show) else c:set("speed", n, show) end
end

--- Jump the audio to the sentence (or word) under the cursor.
function M.here()
  local buf = vim.api.nvim_get_current_buf()
  local t
  if S and S.buf == buf then
    t = S.timings
  else
    local text = vim.api.nvim_buf_get_name(buf)
    local path = sync_path(text)
    if path ~= sync_target(text) or cache_fresh(path, text, find_audio(text)) then t = load_timings(buf) end
  end
  if not t then return M.play() end -- not aligned (or out of date): play from the top while it aligns
  local segs = M.config.mode == "word" and t.words or t.sentences
  local cur = vim.api.nvim_win_get_cursor(0)
  local i = timings.at_position(buf, segs, cur[1] - 1, cur[2])
  if not i then return end
  local start = math.max(0, segs[i].start - 0.05)
  if S and S.client and S.buf == buf then
    S.client:command({ "seek", start, "absolute" })
    S.client:set("pause", false)
  else
    M.play(nil, start)
  end
end

--- Run the aligner on the buffer's file again, then load the result.
function M.align(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local text = vim.api.nvim_buf_get_name(buf)
  if text == "" then return err("This buffer has no file name.") end
  if vim.bo[buf].modified then return err("Save the file first; the aligner reads it from disk.") end
  aligning_message()
  align_job(text, function(ev)
    if ev.type ~= "done" then return end
    if not ev.ok then return err("alignment failed: " .. ev.error) end
    if sync_path(text) ~= sync_target(text) then
      notify("a .sync.json beside the text is used instead of this alignment", vim.log.levels.WARN)
    else
      notify(ev.summary)
    end
    if S and S.buf == buf then M.reload() end
  end)
end

function M.reload()
  if not S then return err("Nothing is playing.") end
  local t, e = load_timings(S.buf)
  if not t then return err(e) end
  clear_hl()
  S.timings = t
end

function M.set_mode(mode)
  if mode ~= "sentence" and mode ~= "word" and mode ~= "both" then
    return err("Usage: :ReadAlong mode sentence|word|both")
  end
  M.config.mode = mode
  clear_hl()
end

--- Called when a file is read: play it if its audio is beside it.
function M.autoplay(buf)
  if not M.config.autoplay or vim.b[buf].readalong_autoplayed or vim.bo[buf].buftype ~= "" then return end
  local text = vim.api.nvim_buf_get_name(buf)
  if text == "" or vim.tbl_contains(M.config.audio_exts, vim.fn.fnamemodify(text, ":e"):lower()) then return end
  if not find_audio(text) then return end
  vim.b[buf].readalong_autoplayed = true
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_get_current_buf() ~= buf then return end
    -- Don't cut off another file that is playing and still on screen.
    if S and S.buf ~= buf and vim.fn.bufwinid(S.buf) ~= -1 then return end
    M.play()
  end)
end

function M.toggle_autoplay()
  M.config.autoplay = not M.config.autoplay
  notify("autoplay " .. (M.config.autoplay and "on" or "off"))
end

function M.toggle_follow()
  M.config.follow = not M.config.follow
  notify("follow " .. (M.config.follow and "on" or "off"))
end

--- Playback position in seconds, or nil when nothing is playing (for statuslines).
function M.position() return S and S.pos end

--- The progress bar, for a status line: "" unless the window it is drawn for
--- shows the file being read.
function M.progress()
  if not S or not S.bar then return "" end
  local win = vim.g.statusline_winid
  if type(win) ~= "number" or not vim.api.nvim_win_is_valid(win) then win = vim.api.nvim_get_current_win() end
  return vim.api.nvim_win_get_buf(win) == S.buf and S.bar or ""
end

function M.status()
  if not S then return notify("not playing") end
  local dur = S.duration or (S.timings and S.timings.data.duration)
  local where = S.si and string.format(", sentence %d/%d", S.si, #S.timings.sentences) or ""
  notify(string.format("%s / %s%s (mode %s)", fmt_time(S.pos), fmt_time(dur), where, M.config.mode))
end

---------------------------------------------------------------------------
-- Setup and the :ReadAlong command
---------------------------------------------------------------------------

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
end

M.subcommands = {
  play = function(a) M.play(a[1]) end,
  pause = function() M.pause() end,
  stop = function() M.stop() end,
  here = function() M.here() end,
  seek = function(a) M.seek(a[1]) end,
  speed = function(a) M.speed(a[1]) end,
  attach = function(a) M.attach(a[1]) end,
  align = function() M.align() end,
  reload = function() M.reload() end,
  mode = function(a) M.set_mode(a[1]) end,
  follow = function() M.toggle_follow() end,
  autoplay = function() M.toggle_autoplay() end,
  status = function() M.status() end,
}

function M.command(fargs)
  local name = fargs[1] or "play"
  local fn = M.subcommands[name]
  if not fn then return err("Unknown subcommand: " .. name) end
  fn(vim.list_slice(fargs, 2))
end

return M
