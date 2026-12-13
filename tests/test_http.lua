local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
H.bootstrap()
local ai = require("quill")

local log = vim.fn.tempname()
local port
local server = vim.system({ "python3", "tests/sse_server.py", "0", log }, {
  stdout = function(_, data) port = tonumber(data) end,
})
assert(vim.wait(3000, function() return port ~= nil end, 10), "test server did not start")
vim.env.FAKE_KEY = "sk-test"

local function requests()
  local out = {}
  for _, line in ipairs(vim.fn.readfile(log)) do
    out[#out + 1] = vim.json.decode(line)
  end
  return out
end

for _, fmt in ipairs({ "openai", "anthropic" }) do
  H.test(fmt .. " provider streams SSE through curl into the preview", function()
    ai.setup({
      provider = "fake",
      providers = { fake = { format = fmt, base_url = ("http://127.0.0.1:%d/v1"):format(port), model = "m", api_key_env = "FAKE_KEY" } },
    })
    local buf = H.buffer({ "local x = 1", "return x" })
    local instruction = 'bump "x"\\path\nadd café'
    ai.start(1, 2, { instruction = instruction })
    H.wait_phase("reviewing", 5000)
    local s = ai.get_session()
    H.eq({ "local x = 2", "return x" }, s.proposed, "fences stripped and chunks reassembled")
    H.eq(1, #s.hunks, "one hunk")
    H.eq({ "local x = 1", "return x" }, H.lines(buf), "buffer unchanged")
    local req = requests()[#requests()]
    if fmt == "openai" then
      H.eq("/v1/chat/completions", req.path, "path")
      H.eq("Bearer sk-test", req.headers.Authorization, "auth header")
      H.eq("system", req.body.messages[1].role, "system message first")
    else
      H.eq("/v1/messages", req.path, "path")
      H.eq("sk-test", req.headers["x-api-key"], "api key header")
      H.ok(req.body.system:find("rewrite", 1, true), "system prompt")
    end
    H.eq(true, req.body.stream, "stream flag")
    H.ok(req.body.messages[#req.body.messages].content:find(instruction, 1, true), "exact prompt on stdin")
    H.keys("A")
    H.eq({ "local x = 2", "return x" }, H.lines(buf), "applied")
  end)
end

local function fail_request(fmt, instruction, timeout, key)
  local result = {}
  local req = { system = "rewrite", messages = { { role = "user", content = instruction } } }
  local job = require("quill.providers")[fmt](req, {
    base_url = ("http://127.0.0.1:%d/v1"):format(port),
    api_key = key or "sk-test",
    timeout_ms = timeout,
  }, {
    on_chunk = function() end,
    on_error = function(err) result[#result + 1] = err end,
    on_done = function() result[#result + 1] = "unexpected success" end,
  })
  local finished = vim.wait(2000, function() return #result > 0 end, 5)
  job.cancel()
  H.ok(finished, "provider failed to finish")
  H.eq(1, #result)
  H.ok(result[1] ~= "unexpected success", instruction .. " became a proposal")
  H.ok(not result[1]:find("sk-test", 1, true), "credential in error message")
  return result[1]
end

for _, fmt in ipairs({ "openai", "anthropic" }) do
  for _, kind in ipairs({ "TRUNCATED", "LIMIT", "EMPTY", "INVALID", "API_ERROR", "AFTER_END", "BAD_DELTA" }) do
    H.test(fmt .. " rejects " .. kind .. " streams", function()
      fail_request(fmt, kind)
    end)
  end
end

H.test("Anthropic requires its own message_stop marker", function()
  fail_request("anthropic", "WRONG_END")
end)

H.test("OpenAI allows final text with a stop reason followed by usage and DONE", function()
  local endpoint = ("http://127.0.0.1:%d/v1"):format(port)
  local finished, received = false, {}
  require("quill.providers").openai({
    system = "rewrite",
    messages = { { role = "user", content = "WITH_USAGE" } },
  }, { base_url = endpoint, api_key = false }, {
    on_chunk = function(text) received[#received + 1] = text end,
    on_done = function() finished = true end,
    on_error = function(err) finished = err end,
  })
  H.ok(vim.wait(2000, function() return finished ~= false end, 5))
  H.eq(true, finished)
  H.eq("```lua\nlocal x = 2\nreturn x\n```!", table.concat(received))
end)

H.test("HTTP errors omit reflected credentials", function()
  H.ok(fail_request("openai", "REJECT"):find("401", 1, true), "HTTP status included")
end)

H.test("refusal after text discards partial output", function()
  H.ok(fail_request("openai", "REFUSAL"):find("declined", 1, true))
end)

H.test("a multiline key cannot create another curl option", function()
  local before = #requests()
  H.ok(fail_request("openai", "HEADER", nil, "sk-test\nextra"):find("invalid HTTP header", 1, true))
  H.eq(before, #requests(), "request blocked before launch")
end)

H.test("HTTP requests time out when no data arrives", function()
  H.ok(fail_request("openai", "HANG", 250):find("timed out", 1, true))
end)

H.test("missing curl produces an actionable error", function()
  local path = vim.env.PATH
  vim.env.PATH = vim.fn.tempname()
  local ok, msg = pcall(fail_request, "openai", "MISSING_CURL")
  vim.env.PATH = path
  H.ok(ok and msg:find("curl", 1, true), msg)
end)

H.test("cancel kills the curl process", function()
  ai.setup({
    provider = "fake",
    providers = { fake = { format = "openai", base_url = ("http://127.0.0.1:%d/v1"):format(port), api_key_env = "FAKE_KEY" } },
  })
  H.buffer({ "local x = 1" })
  ai.start(1, 1, { instruction = "SLOW" })
  H.ok(vim.wait(3000, function() return #ai.get_session().proposed > 0 end, 20), "streaming started")
  local pid = vim.system({ "pgrep", "-f", "curl.*127.0.0.1:" .. port }):wait().stdout:match("%d+")
  H.ok(pid, "curl running mid-stream")
  local args = vim.system({ "ps", "-ww", "-p", pid, "-o", "command=" }):wait().stdout
  H.keys("q")
  H.ok(vim.wait(2000, function() return not vim.uv.kill(tonumber(pid), 0) end, 50), "curl killed")
  H.eq(nil, ai.get_session(), "session closed")
  H.ok(args:find("curl") and not args:find("sk-test", 1, true), "API key visible in curl arguments")
end)

for _, format in ipairs({ "openai", "anthropic" }) do
  H.test(format .. " custom endpoints never inherit credentials for the official API", function()
    local env = require("quill.providers.http").formats[format].defaults.api_key_env
    vim.env[env] = "wrong-test-credential"
    local endpoint = ("http://127.0.0.1:%d/v1/"):format(port)
    ai.setup({ provider = format, providers = { [format] = { base_url = endpoint } } })
    H.buffer({ "x" })
    local count = #requests()
    local s = ai.start(1, 1, { instruction = "edit" })
    H.eq("closed", s.phase)
    H.eq(count, #requests())
  end)

  H.test(format .. " local endpoints allow explicitly keyless requests", function()
    local endpoint = ("http://127.0.0.1:%d/v1/"):format(port)
    ai.setup({ provider = format, providers = { [format] = { base_url = endpoint, api_key = false } } })
    H.buffer({ "x" })
    ai.start(1, 1, { instruction = "edit" })
    H.wait_phase("reviewing")
    local request = requests()[#requests()]
    H.eq(nil, request.headers.Authorization)
    H.eq(nil, request.headers["x-api-key"])
    H.eq(format == "openai" and "/v1/chat/completions" or "/v1/messages", request.path)
    H.eq({ "local x = 2", "return x" }, ai.get_session().proposed)
  end)
end

H.test("missing API key reports an error and closes the session", function()
  ai.setup({ provider = "openai", providers = { openai = { api_key_env = "DEFINITELY_UNSET_KEY" } } })
  local msgs = {}
  local orig = vim.notify
  vim.notify = function(m) msgs[#msgs + 1] = m end
  H.buffer({ "x" })
  ai.start(1, 1, { instruction = "y" })
  vim.notify = orig
  H.eq(nil, ai.get_session(), "closed")
  H.ok(msgs[1] and msgs[1]:find("DEFINITELY_UNSET_KEY", 1, true), "error names the env var")
end)

server:kill("sigterm")
H.finish()
