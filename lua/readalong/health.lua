local M = {}

function M.check()
  local h = vim.health
  local cfg = require("readalong").config
  h.start("readalong")

  if vim.fn.has("nvim-0.10") == 1 then h.ok("Neovim 0.10+") else h.error("Needs Neovim 0.10 or newer") end

  if vim.fn.executable(cfg.mpv_cmd) == 1 then
    h.ok(cfg.mpv_cmd .. " found")
  else
    h.error(cfg.mpv_cmd .. " not found; playback needs mpv")
  end

  if vim.fn.executable("ffmpeg") == 1 then
    h.ok("ffmpeg found")
  else
    h.warn("ffmpeg not found; the aligner needs it to read audio")
  end

  local venv = vim.fn.fnamemodify(cfg.aligner, ":h:h") .. "/.venv/bin/python"
  if vim.fn.executable(cfg.aligner) == 1 and vim.fn.executable(venv) == 1 then
    h.ok("aligner ready: " .. cfg.aligner)
  else
    h.warn("aligner not set up; run " .. vim.fn.fnamemodify(cfg.aligner, ":h:h") .. "/scripts/setup.sh")
  end

  local p = cfg.progress
  local x = vim.g.airline_section_x
  if not p then
    h.info("progress bar off")
  elseif type(x) == "string" and x:find("readalong#progress", 1, true) then
    h.ok("progress bar in vim-airline's section_x" .. (p.cmdline and " and the command-line row" or ""))
  elseif p.cmdline then
    h.ok("progress bar in the command-line row")
  else
    h.info("progress bar: add require('readalong').progress() to your status line (:help readalong-progress)")
  end
end

return M
