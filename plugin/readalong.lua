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
