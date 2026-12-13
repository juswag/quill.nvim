-- Streaming chat over curl + SSE. Each wire format is one entry in `formats`.
local stream = require("quill.providers.stream")
local M = { line_decoder = stream.line_decoder }

local formats = {
  openai = {
    terminator = "[DONE]",
    defaults = { base_url = "https://api.openai.com/v1", model = "gpt-4o-mini", api_key_env = "OPENAI_API_KEY" },
    request = function(req, opts, key)
      local messages = { { role = "system", content = req.system } }
      vim.list_extend(messages, req.messages)
      return opts.base_url .. "/chat/completions",
        key and { "Authorization: Bearer " .. key } or {},
        { model = opts.model, stream = true, temperature = opts.temperature, messages = messages }
    end,
    extract = function(event)
      local choice = event.choices and event.choices[1]
      if choice then
        stream.check_stop(choice.finish_reason)
        local delta = choice.delta
        if delta == nil or delta == vim.NIL then
          if choice.finish_reason == "stop" then return nil, true end
          error("missing delta in provider response", 0)
        end
        if type(delta) ~= "table" then error("invalid delta in provider response", 0) end
        if delta.refusal and delta.refusal ~= vim.NIL then error("provider declined the edit", 0) end
        return delta.content, choice.finish_reason == "stop"
      end
    end,
  },
  anthropic = {
    defaults = {
      base_url = "https://api.anthropic.com/v1",
      model = "claude-sonnet-4-5",
      api_key_env = "ANTHROPIC_API_KEY",
      max_tokens = 4096,
    },
    request = function(req, opts, key)
      local headers = { "anthropic-version: 2023-06-01" }
      if key then headers[#headers + 1] = "x-api-key: " .. key end
      return opts.base_url .. "/messages",
        headers,
        {
          model = opts.model,
          stream = true,
          max_tokens = opts.max_tokens,
          system = req.system,
          messages = req.messages,
        }
    end,
    extract = function(event)
      if event.type == "content_block_delta" then
        local delta = event.delta
        if type(delta) ~= "table" then error("invalid delta in provider response", 0) end
        if delta.type == "text_delta" and type(delta.text) ~= "string" then
          error("invalid text in provider response", 0)
        end
        return delta.text
      end
      if event.type == "message_delta" and event.delta then stream.check_stop(event.delta.stop_reason) end
      return nil, event.type == "message_stop"
    end,
  },
}

--- Splits an SSE byte stream into `data:` payloads.
function M.sse_decoder(on_data)
  return M.line_decoder(function(line)
    local data = line:match("^data:%s?(.*)$")
    if data and data ~= "" then on_data(data) end
  end)
end

-- curl reads both credentials and code from stdin. Disable .curlrc so a local
-- logging or redirect option cannot expose either.
function M.curl(req, on_exit)
  local function quote(value) return '"' .. value:gsub('(["\\])', "\\%1") .. '"' end
  local config = {}
  for _, h in ipairs(req.headers) do
    if h:find("[%z\r\n]") then
      on_exit({ code = -1, stderr = "invalid HTTP header" })
      return
    end
    config[#config + 1] = "header = " .. quote(h)
  end
  if req.body then
    config[#config + 1] = 'header = "Content-Type: application/json"'
    config[#config + 1] = "data-binary = " .. quote(vim.json.encode(req.body))
  end
  local cmd = { "curl", "-q", "-sS", "-N", "--fail", "--config", "-", "--url", req.url }
  local ok, job = pcall(
    vim.system,
    cmd,
    {
      stdin = table.concat(config, "\n") .. "\n",
      timeout = req.timeout_ms or 120000,
      stdout = req.stdout,
    },
    vim.schedule_wrap(function(res)
      if res.code == 124 then res.stderr = "request timed out" end
      on_exit(res)
    end)
  )
  if not ok then
    on_exit({ code = -1, stderr = "could not start curl. Check that curl is installed and on $PATH." })
    return
  end
  return job
end

--- POST JSON, then require a complete, nonempty response before offering an edit.
function M.stream(url, headers, body, format, cb, timeout_ms)
  local state = stream.new(cb)
  local decode = M.sse_decoder(function(data)
    if state.closed then return end
    if data == format.terminator then return state.emit(nil, true) end
    local ok, event = pcall(vim.json.decode, data)
    if not ok or type(event) ~= "table" then return state.finish("invalid response from provider") end
    if event.type == "error" or (event.error and event.error ~= vim.NIL) then
      return state.finish("provider reported an error while streaming")
    end
    local ok2, text, done = pcall(format.extract, event)
    if not ok2 then return state.finish(tostring(text)) end
    state.emit(text, done)
  end)

  state.job = M.curl({
    url = url,
    headers = headers,
    body = body,
    timeout_ms = timeout_ms,
    stdout = state.reader(decode),
  }, function(res)
    if state.closed then return end
    state.job = nil
    if res.code ~= 0 then
      local detail = vim.trim(res.stderr or "")
      return state.finish(detail ~= "" and detail or "curl exited with code " .. res.code)
    end
    decode("\n")
    state.finish()
  end)

  return { cancel = state.cancel }
end

-- Protocol compatibility does not imply shared credentials. A different
-- endpoint must explicitly name a key or declare that it needs none.
function M.credentials(name, opts)
  local defaults = formats[name].defaults
  local base = (opts.base_url or defaults.base_url):gsub("/+$", "")
  if base ~= defaults.base_url then
    if opts.api_key == false then return false end
    if not opts.api_key and not opts.api_key_env then
      return nil, "custom endpoint requires api_key_env or api_key = false for a keyless server"
    end
  end
  local env = opts.api_key_env or defaults.api_key_env
  local key = opts.api_key
  if key == nil then key = os.getenv(env) end
  if type(key) ~= "string" or key == "" then return nil, ("missing API key: set $%s"):format(env) end
  return key
end

function M.new(format_name)
  local format = assert(formats[format_name], "unknown format " .. format_name)
  return function(req, opts, cb)
    local key, err = M.credentials(format_name, opts or {})
    if err then
      cb.on_error(err)
      return { cancel = function() end }
    end
    opts = vim.tbl_extend("force", format.defaults, opts or {})
    opts.base_url = opts.base_url:gsub("/+$", "")
    local url, headers, body = format.request(req, opts, key)
    return M.stream(url, headers, body, format, cb, opts.timeout_ms)
  end
end

M.formats = formats

return M
