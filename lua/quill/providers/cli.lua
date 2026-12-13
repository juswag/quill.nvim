-- Subscription CLIs (Codex, Claude Code) run as one-shot subprocesses that print JSONL
-- events. Each CLI is one entry in `clis`; `parse` maps an event to text, records a
-- soft error in `state.error`, or raises on a fatal one.
local stream = require("quill.providers.stream")

local M = {}

--- Flattens the chat into one prompt, since both CLIs take a single user message.
local function transcript(messages)
  local parts = {}
  for _, m in ipairs(messages) do
    parts[#parts + 1] = m.role == "assistant" and ("Your previous reply:\n" .. m.content) or m.content
  end
  return table.concat(parts, "\n\n")
end

local clis = {
  codex = {
    install = "npm i -g @openai/codex",
    login = "`codex login`",
    args = { "exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral", "--color", "never" },
    model_flag = "-m",
    -- `-` makes codex read the whole prompt from stdin. It has no system prompt flag.
    argv = function(args) return vim.list_extend(args, { "-" }) end,
    stdin = function(req) return req.system .. "\n\n" .. transcript(req.messages) end,
    -- Codex reports agent messages whole (no deltas) and may send several per turn,
    -- so only the last one is the answer. `error` events are retry notices.
    parse = function(event, state)
      local item = event.item
      if event.type == "item.completed" and item and item.type == "agent_message" then
        state.answer = item.text
      elseif event.type == "turn.completed" then
        state.complete = true
        return state.answer
      elseif event.type == "turn.failed" then
        error(event.error and event.error.message or "turn failed", 0)
      elseif event.type == "error" then
        state.error = type(event.message) == "string" and event.message or "provider error"
      end
    end,
  },
  claude_code = {
    install = "npm i -g @anthropic-ai/claude-code",
    login = "`claude` then `/login`",
    cmd = "claude",
    args = {
      "-p",
      "--output-format",
      "stream-json",
      "--verbose",
      "--include-partial-messages",
      "--tools",
      "",
      "--strict-mcp-config",
      "--no-session-persistence",
    },
    model_flag = "--model",
    argv = function(args, req) return vim.list_extend(args, { "--system-prompt", req.system }) end,
    stdin = function(req) return transcript(req.messages) end,
    parse = function(event, state)
      if event.type == "stream_event" then
        local e = event.event or {}
        if e.type == "error" then error("claude reported an error while streaming", 0) end
        if e.type == "message_delta" and e.delta then stream.check_stop(e.delta.stop_reason) end
        if e.type == "content_block_delta" and e.delta and e.delta.type == "text_delta" then
          state.streamed = true
          return e.delta.text
        end
      elseif event.type == "assistant" and event.message then
        stream.check_stop(event.message.stop_reason)
        local text = {}
        for _, block in ipairs(event.message.content or {}) do
          if block.type == "text" then text[#text + 1] = block.text end
        end
        -- Auth and API failures arrive as a synthetic assistant message plus `error`.
        if event.error and event.error ~= vim.NIL then
          error(table.concat(text), 0)
        elseif not state.streamed then
          return table.concat(text)
        end
      elseif event.type == "result" then
        if event.is_error or (event.subtype and event.subtype ~= "success") then
          error(event.result or event.subtype or "claude failed", 0)
        end
        stream.check_stop(event.stop_reason)
        state.complete = true
      end
    end,
  },
}

local auth_pattern = { "401", "[Uu]nauthori[sz]ed", "[Ll]ogin", "[Ll]ogged in", "[Aa]uthenticat" }

local function explain(cli, name, msg)
  for _, pat in ipairs(auth_pattern) do
    if msg:find(pat) then return ("%s: %s (sign in by running %s)"):format(name, msg, cli.login) end
  end
  return ("%s: %s"):format(name, msg)
end

function M.new(name)
  local cli = assert(clis[name], "unknown cli " .. name)
  return function(req, opts, cb)
    opts = opts or {}
    local exe = opts.cmd or cli.cmd or name
    if vim.fn.executable(exe) == 0 then
      cb.on_error(
        ("`%s` not found on $PATH. Install it with `%s`, then sign in by running %s."):format(
          exe,
          cli.install,
          cli.login
        )
      )
      return { cancel = function() end }
    end
    local args = vim.list_extend({ exe }, opts.args or cli.args)
    if opts.model then vim.list_extend(args, { cli.model_flag, opts.model }) end
    args = cli.argv(args, req)

    local timeout = opts.timeout_ms or 120000
    local cwd = opts.cwd or vim.fn.stdpath("cache")
    vim.fn.mkdir(cwd, "p")

    local state, stderr = stream.new(cb), ""
    local decode = stream.line_decoder(function(line)
      if state.closed or line == "" then return end
      local ok, event = pcall(vim.json.decode, line)
      if not ok or type(event) ~= "table" then return state.finish(name .. ": invalid JSON event") end
      local ok2, text = pcall(cli.parse, event, state)
      if not ok2 then return state.finish(explain(cli, name, tostring(text))) end
      state.emit(text)
    end)

    local ok, spawned = pcall(
      vim.system,
      args,
      {
        cwd = cwd,
        stdin = cli.stdin(req),
        timeout = timeout,
        stdout = state.reader(decode),
        stderr = function(_, chunk)
          if chunk then stderr = (stderr .. chunk):sub(-4096) end
        end,
      },
      vim.schedule_wrap(function(res)
        if state.closed then return end
        state.job = nil
        if res.code == 124 then return state.finish(("%s: timed out after %gs"):format(name, timeout / 1000)) end
        decode("\n")
        if res.code ~= 0 or not state.complete or not state.has_text then
          local msg = state.error or vim.trim(stderr):match("[^\n]*$")
          if msg and msg ~= "" then return state.finish(explain(cli, name, msg)) end
          if res.code ~= 0 then return state.finish(name .. ": exited with code " .. res.code) end
        end
        state.finish()
      end)
    )
    if ok then
      state.job = spawned
    else
      state.finish(("%s: failed to start: %s"):format(name, spawned))
    end
    return { cancel = state.cancel }
  end
end

return M
