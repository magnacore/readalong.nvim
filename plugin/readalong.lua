if vim.g.loaded_readalong then return end
vim.g.loaded_readalong = true

local function define_highlights()
  vim.api.nvim_set_hl(0, "ReadAlongSentence", { link = "Visual", default = true })
  vim.api.nvim_set_hl(0, "ReadAlongWord", { link = "IncSearch", default = true })
end
define_highlights()
local group = vim.api.nvim_create_augroup("readalong", { clear = true })
vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = define_highlights })
-- Opening a file whose audio sits beside it starts playback (option: autoplay).
vim.api.nvim_create_autocmd("BufReadPost", {
  group = group,
  callback = function(ev) require("readalong").autoplay(ev.buf) end,
})
-- The progress bar in vim-airline (option: progress.airline). Only airline's
-- section_x setting is changed, at runtime: airline's files are left alone,
-- and the bar is empty unless the window's file is being read.
local AIRLINE_PART = "%{airline#util#prepend(readalong#progress(),0)}"
local function add_to_airline()
  local cfg = require("readalong").config.progress
  local x = vim.g.airline_section_x
  if not (cfg and cfg.airline) or type(x) ~= "string" or x:find(AIRLINE_PART, 1, true) then return false end
  vim.g.airline_section_x = AIRLINE_PART .. x
  return true
end
vim.api.nvim_create_autocmd("User", { group = group, pattern = "AirlineAfterInit", callback = function() add_to_airline() end })
-- Loaded after airline had already started (lazy loading): add it now.
if vim.v.vim_did_enter == 1 and add_to_airline() then pcall(vim.cmd, "AirlineRefresh") end
-- Don't leave mpv playing after Neovim is gone.
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = group,
  callback = function()
    if package.loaded.readalong then require("readalong").stop() end
  end,
})

local subs = { "play", "pause", "stop", "here", "seek", "speed", "attach", "align", "reload", "mode", "follow", "autoplay", "status" }

vim.api.nvim_create_user_command("ReadAlong", function(o)
  require("readalong").command(o.fargs)
end, {
  nargs = "*",
  desc = "Highlight text as its audio plays",
  complete = function(lead, line)
    local args = vim.split(line, "%s+", { trimempty = true })
    local n = #args + (line:match("%s$") and 1 or 0)
    if n <= 2 then
      return vim.tbl_filter(function(s) return vim.startswith(s, lead) end, subs)
    end
    if args[2] == "mode" then
      return vim.tbl_filter(function(s) return vim.startswith(s, lead) end, { "sentence", "word", "both" })
    end
    if args[2] == "play" or args[2] == "attach" then return vim.fn.getcompletion(lead, "file") end
    return {}
  end,
})
