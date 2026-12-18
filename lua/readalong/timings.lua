-- Loading a .sync.json file and pinning its ranges to a buffer.
--
-- Every sentence and word gets an invisible extmark when the file is loaded.
-- Extmarks move with edits, so the highlight keeps landing on the right text
-- even after small changes to the buffer. Times never change, so lookups by
-- time are a binary search over the start times.
local M = {}

M.anchor_ns = vim.api.nvim_create_namespace("readalong_anchor")

local function read(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

--- The text as it was read from disk, for comparing with the hash. Only 'eol'
--- says whether the file ends in a newline: 'fixeol' (on by default) adds one
--- on the next write, but the file on disk doesn't have it yet.
local function buffer_bytes(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local nl = vim.bo[buf].fileformat == "dos" and "\r\n" or "\n"
  local s = table.concat(lines, nl)
  if vim.bo[buf].eol then s = s .. nl end
  if vim.bo[buf].bomb then s = "\239\187\191" .. s end
  return s
end

--- The decoded contents of timing file `path`, or nil.
function M.peek(path)
  local raw = read(path)
  if not raw then return nil end
  local ok, data = pcall(vim.json.decode, raw)
  return ok and type(data) == "table" and data or nil
end

--- sha256 of a file's bytes, or nil if it can't be read (or holds NUL bytes,
--- which sha256() refuses).
function M.file_sha256(path)
  local raw = read(path)
  local ok, sum = pcall(vim.fn.sha256, raw or "")
  return raw and ok and sum or nil
end

--- sha256 over a file's base64 text: how an audio file is fingerprinted, since
--- sha256() refuses binary data. Matches "audio_fingerprint" in timing files.
function M.file_fingerprint(path)
  local raw = read(path)
  return raw and vim.fn.sha256(vim.base64.encode(raw)) or nil
end

--- Load `path` and anchor it to `buf`. Returns a timings object, or nil, err.
--- `stale` is true when the text no longer matches what was aligned. Without
--- a "text_sha256" (it's optional for other tools' files) there's no telling.
function M.load(buf, path)
  local raw = read(path)
  if not raw then return nil, "no timing file: " .. path end
  local ok, data = pcall(vim.json.decode, raw)
  if not ok or type(data) ~= "table" or data.version ~= 1 then
    return nil, "not a timing file this plugin understands: " .. path
  end

  local t = M.new(buf, data.duration)
  t.path = path
  t.data = data
  if data.text_sha256 then
    local ok, sum = pcall(vim.fn.sha256, buffer_bytes(buf))
    t.stale = not ok or data.text_sha256 ~= sum
  end
  t.complete = true
  M.append(buf, t, "sentences", data.sentences or {})
  M.append(buf, t, "words", data.words or {})
  return t
end

--- An empty timings object for `buf`, to be filled with append() while the
--- aligner streams. Not `complete` until the final file replaces it.
function M.new(buf, duration)
  vim.api.nvim_buf_clear_namespace(buf, M.anchor_ns, 0, -1)
  return { data = { duration = duration }, stale = false, complete = false, sentences = {}, words = {} }
end

--- Anchor more sentences or words (`kind`) to the buffer, after those already there.
function M.append(buf, t, kind, items)
  local list = t[kind]
  for _, seg in ipairs(items) do
    local r = seg.range
    local id = vim.api.nvim_buf_set_extmark(buf, M.anchor_ns, r[1], r[2], {
      end_row = r[3],
      end_col = r[4],
      strict = false, -- clamp instead of failing if the text got shorter
    })
    list[#list + 1] = { start = seg.start, stop = seg["end"], id = id }
  end
end

--- Index of the last segment that has started by time `pos`, or nil.
function M.at_time(segs, pos)
  local lo, hi, found = 1, #segs, nil
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if segs[mid].start <= pos then
      found, lo = mid, mid + 1
    else
      hi = mid - 1
    end
  end
  return found
end

--- Current {row, col, end_row, end_col} of a segment's anchor.
function M.range(buf, seg)
  local m = vim.api.nvim_buf_get_extmark_by_id(buf, M.anchor_ns, seg.id, { details = true })
  if not m or not m[1] then return nil end
  return m[1], m[2], m[3].end_row or m[1], m[3].end_col or m[2]
end

--- Index of the segment under (row, col): the last one starting at or before it.
function M.at_position(buf, segs, row, col)
  local found
  for i, seg in ipairs(segs) do
    local r, c = M.range(buf, seg)
    if r and (r < row or (r == row and c <= col)) then
      found = i
    elseif r then
      break
    end
  end
  return found or (#segs > 0 and 1 or nil)
end

return M
