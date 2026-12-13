-- Shared handling for streaming CLI and curl jobs. A cancelled job can still have
-- stdout queued on Neovim's main loop, so guard both decoding and finalization.
local M = {}

--- Splits a byte stream into lines, carrying a partial line across chunks.
function M.line_decoder(on_line)
  local pending = ""
  return function(chunk)
    pending = pending .. chunk
    while true do
      local nl = pending:find("\n", 1, true)
      if not nl then return end
      local line = pending:sub(1, nl - 1):gsub("\r$", "")
      pending = pending:sub(nl + 1)
      on_line(line)
    end
  end
end

function M.check_stop(reason)
  if not reason or reason == vim.NIL or reason == "stop" or reason == "end_turn" or reason == "stop_sequence" then
    return
  end
  if reason == "max_tokens" or reason == "length" then
    error("output limit reached (" .. reason .. "). Try selecting less code.", 0)
  end
  error("provider stopped before the edit was complete", 0)
end

function M.new(cb)
  local s = {}

  function s.cancel()
    s.closed = true
    if s.job then
      pcall(s.job.kill, s.job, "sigterm")
      s.job = nil
    end
  end

  function s.finish(err)
    if s.closed then return end
    s.cancel()
    if err then
      cb.on_error(err)
    elseif not s.complete then
      cb.on_error("provider stream ended before completion")
    elseif not s.has_text then
      cb.on_error("provider returned no text")
    else
      cb.on_done()
    end
  end

  function s.emit(text, done)
    -- A final event can carry text. Later events may report usage, never more code.
    if text ~= nil and text ~= vim.NIL and text ~= "" then
      if s.complete then return s.finish("provider sent text after completion") end
      if type(text) ~= "string" then return s.finish("invalid text in provider response") end
      s.has_text = s.has_text or text:find("%S") ~= nil
      cb.on_chunk(text)
    end
    if done then s.complete = true end
  end

  function s.reader(decode)
    return vim.schedule_wrap(function(err, chunk)
      if s.closed then return end
      if err then return s.finish("failed to read provider output") end
      if chunk then decode(chunk) end
    end)
  end

  return s
end

return M
