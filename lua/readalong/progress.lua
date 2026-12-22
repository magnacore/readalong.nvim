-- The progress bar: "━━━━━━────── 2:13/7:04", shown in the status line (via
-- require("readalong").progress(), which vim-airline gets automatically) and,
-- if asked for, in the command-line row.
--
-- The command-line row is shared with messages and typed commands, so the bar
-- is drawn there only in Normal mode, and gives way for `hold_ms` whenever
-- something else appears in that row.
local M = {}

local function fmt_time(t)
  t = math.max(0, math.floor(t or 0))
  return string.format("%d:%02d", math.floor(t / 60), t % 60)
end

--- The bar for position `pos` of `dur` seconds, followed by `text` (from mpv)
--- or else the position and length. At most `maxw` cells wide: the bar
--- shrinks first, then is dropped. nil if there is nothing to show.
function M.render(pos, dur, paused, cfg, maxw, text)
  if not pos or not dur or dur <= 0 then return nil end
  local sym = cfg.symbols or {}
  -- mpv's text can say "paused" itself, so the symbols only go with our own.
  local icon = text and "" or (paused and sym.paused or sym.playing) or ""
  local time = text or (fmt_time(pos) .. "/" .. fmt_time(dur))
  local head = icon ~= "" and icon .. " " or ""
  local width = cfg.width or 20
  if maxw then
    width = math.min(width, maxw - vim.fn.strdisplaywidth(head .. time) - 1)
  end
  if width < 5 then
    local short = head .. time
    if maxw and vim.fn.strdisplaywidth(short) > maxw then return nil end
    return short
  end
  local done = math.floor(math.min(pos / dur, 1) * width + 0.5)
  return head .. string.rep(sym.done or "━", done) .. string.rep(sym.todo or "─", width - done) .. " " .. time
end

---------------------------------------------------------------------------
-- Command-line row
---------------------------------------------------------------------------

local function row()
  return vim.o.lines - vim.o.cmdheight + 1
end

--- What the first `n` cells of the command-line row show, trailing blanks
--- trimmed.
local function on_screen(n)
  local r, cells = row(), {}
  for c = 1, math.min(n, vim.o.columns) do cells[c] = vim.fn.screenstring(r, c) end
  return (table.concat(cells):gsub("%s+$", ""))
end

-- The bar is checked against what's on screen over this many cells: enough to
-- tell it from a message, few enough to stay cheap.
local PEEK = 24

local function prefix(s)
  return (vim.fn.strcharpart(s, 0, PEEK):gsub("%s+$", ""))
end

--- Space for the bar: the row minus the 'showcmd' area, so drawing it never
--- wraps (which would bring up "Press ENTER").
function M.cmdline_width()
  return vim.o.columns - (vim.o.showcmd and 12 or 1)
end

--- Draw `text` in the command-line row if that row is free for it. `st` keeps
--- what was drawn and what else was seen there between calls.
function M.cmdline_show(st, text, hold_ms)
  if vim.o.cmdheight < 1 then return end
  local mode = vim.api.nvim_get_mode()
  if mode.blocking or mode.mode ~= "n" then return end

  local seen = on_screen(PEEK)
  if seen ~= "" and seen ~= st.drawn then
    -- A message (or anything else) is showing: leave it for hold_ms after it
    -- first appeared, then draw over it.
    if seen ~= st.foreign then
      st.foreign, st.since = seen, vim.uv.now()
    end
    if vim.uv.now() - st.since < hold_ms then return end
  end
  st.foreign = nil
  vim.api.nvim_echo({ { text } }, false, {})
  st.drawn = prefix(text)
end

--- Remove the bar from the command-line row, if it is still the one showing.
function M.cmdline_clear(st)
  if st.drawn and vim.o.cmdheight >= 1 and on_screen(PEEK) == st.drawn then
    vim.api.nvim_echo({ { "" } }, false, {})
  end
  st.drawn, st.foreign = nil, nil
end

return M
