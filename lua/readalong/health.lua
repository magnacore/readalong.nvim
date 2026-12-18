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
end

return M
