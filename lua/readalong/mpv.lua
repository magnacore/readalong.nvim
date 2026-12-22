-- A small client for mpv's JSON IPC (https://mpv.io/manual/master/#json-ipc).
local M = {}

local Client = {}
Client.__index = Client

--- Connect to the mpv socket at `path`, retrying while mpv starts up.
--- on_ready(client) or on_ready(nil, err); on_close() when the socket closes.
function M.connect(path, opts, on_ready)
  local self = setmetatable({
    path = path,
    pipe = nil,
    buf = "",
    next_id = 0,
    pending = {},
    observers = {},
    on_close = opts.on_close,
    closed = false,
  }, Client)

  local deadline = vim.uv.now() + (opts.timeout_ms or 3000)
  local function try()
    local pipe = vim.uv.new_pipe(false)
    pipe:connect(path, function(err)
      if err then
        pipe:close()
        if vim.uv.now() < deadline then
          vim.defer_fn(try, 50)
        else
          vim.schedule(function() on_ready(nil, err) end)
        end
        return
      end
      self.pipe = pipe
      pipe:read_start(function(rerr, chunk)
        if rerr or not chunk then
          vim.schedule(function() self:close() end)
          return
        end
        self.buf = self.buf .. chunk
        local lines = {}
        while true do
          local nl = self.buf:find("\n", 1, true)
          if not nl then break end
          lines[#lines + 1] = self.buf:sub(1, nl - 1)
          self.buf = self.buf:sub(nl + 1)
        end
        if #lines > 0 then
          vim.schedule(function()
            for _, line in ipairs(lines) do self:_handle(line) end
          end)
        end
      end)
      vim.schedule(function() on_ready(self) end)
    end)
  end
  try()
  return self
end

function Client:_handle(line)
  local ok, msg = pcall(vim.json.decode, line)
  if not ok or type(msg) ~= "table" then return end
  if msg.request_id and self.pending[msg.request_id] then
    local cb = self.pending[msg.request_id]
    self.pending[msg.request_id] = nil
    if msg.error == "success" then cb(msg.data) else cb(nil, msg.error) end
  elseif msg.event == "property-change" and self.observers[msg.id] then
    self.observers[msg.id](msg.data)
  end
end

--- Send a command, e.g. {"seek", 5, "relative"}. cb(data) or cb(nil, err).
function Client:command(cmd, cb)
  if self.closed or not self.pipe then
    if cb then cb(nil, "not connected") end
    return
  end
  self.next_id = self.next_id + 1
  if cb then self.pending[self.next_id] = cb end
  self.pipe:write(vim.json.encode({ command = cmd, request_id = self.next_id }) .. "\n")
end

function Client:get(prop, cb) self:command({ "get_property", prop }, cb) end

function Client:set(prop, value, cb) self:command({ "set_property", prop, value }, cb) end

--- Call cb(value) with property `prop` now and whenever it changes.
function Client:observe(prop, cb)
  self.next_id = self.next_id + 1
  self.observers[self.next_id] = cb
  self:command({ "observe_property", self.next_id, prop })
end

function Client:close()
  if self.closed then return end
  self.closed = true
  if self.pipe and not self.pipe:is_closing() then
    self.pipe:read_stop()
    self.pipe:close()
  end
  for _, cb in pairs(self.pending) do pcall(cb, nil, "closed") end
  self.pending = {}
  if self.on_close then self.on_close() end
end

return M
