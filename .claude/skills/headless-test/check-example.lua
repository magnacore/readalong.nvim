-- Example check for run-headless.sh: wait for autoplay to light something,
-- seek around, and report what is highlighted and which messages were shown.
-- Copy it and change the steps for the behaviour under test.
local ra = require("readalong")
local ns = vim.api.nvim_create_namespace("readalong_hl")

local function out(s) io.stdout:write(s .. "\n") end

local function lit()
  local parts = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    local d = m[4]
    local text = table.concat(vim.api.nvim_buf_get_text(0, m[2], m[3], d.end_row, d.end_col, {}), " ")
    parts[#parts + 1] = string.format("%s[%s]", d.hl_group:gsub("^ReadAlong", ""), text:sub(1, 50))
  end
  return #parts > 0 and table.concat(parts, " ") or "(nothing)"
end

-- vim.wait keeps the event loop running, so mpv replies and aligner output arrive.
local start = vim.uv.hrtime()
local got = vim.wait(30000, function() return #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}) > 0 end, 50)
out(string.format("first highlight: %s after %.1fs", got and "yes" or "NO", (vim.uv.hrtime() - start) / 1e9))
out("at " .. string.format("%.1f", ra.position() or -1) .. "s: " .. lit())

-- Timings stream in ahead of playback, but a seek can jump past them: wait for
-- the aligner to finish (its file appears in TEST_TMP/sync) before seeking.
local sync = os.getenv("TEST_TMP") .. "/sync/*.sync.json"
local done = vim.wait(60000, function() return vim.fn.glob(sync) ~= "" end, 100)
out(string.format("alignment finished: %s after %.1fs", done and "yes" or "NO", (vim.uv.hrtime() - start) / 1e9))

for _, t in ipairs({ 30, 60 }) do
  vim.cmd("ReadAlong seek " .. t)
  vim.wait(700, function() return false end)
  out("at " .. string.format("%.1f", ra.position() or -1) .. "s: " .. lit())
end

out("messages: " .. vim.inspect(LOG))
