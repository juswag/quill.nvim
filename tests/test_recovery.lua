local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
H.bootstrap()
local api = vim.api
local q = require("quill")

local messages, original_notify = {}, vim.notify
vim.notify = function(m) messages[#messages + 1] = m end
local function setup(lines, reply)
  q.setup({ provider = "mock", providers = { mock = { response = reply, chunk_size = 1024, interval_ms = 2 } } })
  return H.buffer(lines)
end

H.test("retry sticks to a per-edit provider override", function()
  local attempts, unexpected = 0, 0
  q.setup({
    provider = "mock",
    providers = {
      mock = {
        response = function()
          unexpected = unexpected + 1
          return "wrong provider"
        end,
      },
      private = {
        format = "mock",
        response = function()
          attempts = attempts + 1
          if attempts == 1 then error("temporary failure") end
          return "y"
        end,
      },
    },
  })
  H.buffer({ "x" })
  q.start(1, 1, { instruction = "edit", provider = "private" })
  q.retry()
  H.eq(0, unexpected)
  H.wait_phase("reviewing")
  H.eq(2, attempts)
end)

for _, when in ipairs({ "before", "after" }) do
  H.test("reloading setup " .. when .. " a failure cannot redirect a retry", function()
    local calls, previous = {}, require("quill.providers").openai
    require("quill.providers").openai = function(req, opts, cb)
      calls[#calls + 1] = { opts = opts, cb = cb }
      return { cancel = function() end }
    end
    local ok, err = pcall(function()
      local endpoint = "http://localhost:11434/v1"
      q.setup({ provider = "openai", providers = { openai = { base_url = endpoint, api_key = false } } })
      H.buffer({ "private" })
      q.start(1, 1, { instruction = "rewrite" })
      H.eq(endpoint, calls[1].opts.base_url)
      if when == "before" then q.setup({ provider = "mock" }) end
      calls[1].cb.on_error("timeout")
      if when == "after" then q.setup({ provider = "mock" }) end
      q.retry()
      H.eq(1, #calls, "retry must not send the local selection to the default endpoint")
      H.ok(messages[#messages]:find("configuration changed"))
      H.eq({ "private" }, H.lines())
    end)
    require("quill.providers").openai = previous
    assert(ok, err)
  end)
end

H.test("a late failure cannot make retry send a different selection", function()
  local calls = 0
  require("quill.providers").delayed = function(_, _, cb)
    calls = calls + 1
    vim.defer_fn(function() cb.on_error("offline") end, 20)
    return { cancel = function() end }
  end
  q.setup({ provider = "delayed" })
  H.buffer({ "selected" })
  q.start(1, 1, { instruction = "edit" })
  api.nvim_buf_set_lines(0, 0, 0, false, { "unrelated" })
  H.wait_phase("closed")
  q.retry()
  H.eq(1, calls)
  H.ok(messages[#messages]:find("source changed"))
  require("quill.providers").delayed = nil
end)

H.test("a retry cannot replace a hunk that was kept after a failed refinement", function()
  local count = 0
  setup({ "one", "same", "two" }, function()
    count = count + 1
    if count == 2 then error("temporary failure") end
    return "ONE\nsame\nTWO"
  end)
  q.start(1, 3, { instruction = "edit" })
  H.wait_phase("reviewing")
  q.refine("unavailable")
  q.accept()
  q.retry()
  H.eq(2, count)
  H.eq("accepted", q.get_session().hunks[1].status)
  H.keys("r")
  H.eq({ "ONE", "same", "two" }, H.lines())
end)

H.test("the palette never traps recalled instructions", function()
  local sent = {}
  setup({ "one" }, function(req)
    sent[#sent + 1] = req.instruction
    return "two"
  end)
  for _, text in ipairs({ "first", "/fix", "<Up><Up>" }) do
    H.keys(" k" .. text .. "<CR>")
    H.wait_phase("reviewing")
    H.keys("q")
  end
  H.eq("first", sent[3])
end)

H.test("a no-change result cannot trap q behind invisible help", function()
  setup({ "one" }, "one")
  vim.cmd("Quill update")
  H.wait_phase("reviewing")
  H.keys("?q")
  H.eq(nil, q.get_session())
end)

H.test("a blank separator does not implicitly select unrelated blocks", function()
  setup({ "x", "", "y" }, function() error("should not be called") end)
  H.keys("2G")
  vim.cmd("QuillSuggest")
  H.ok(messages[#messages]:find("cursor"))
  H.eq(nil, q.get_session())
end)

H.test("generation respects existing indentation without doubling it", function()
  for _, response in ipairs({ "do_work()\n  nested()", "    do_work()\n      nested()" }) do
    setup({ "    " }, response)
    q.generate("work")
    H.wait_phase("reviewing")
    H.keys("a")
    H.eq({ "    do_work()", "      nested()" }, H.lines())
  end
end)

H.test("cancelling a second request restores staged decisions and ignores late completions", function()
  local calls = {}
  require("quill.providers").manual = function(_, _, cb)
    calls[#calls + 1] = cb
    return { cancel = function() end }
  end
  q.setup({ provider = "manual" })
  H.buffer({ "a", "same", "b" })
  q.start(1, 3, { instruction = "first" })
  calls[1].on_chunk("A\nsame\nB")
  calls[1].on_done()
  H.keys("a")
  q.refine("second")
  calls[2].on_chunk("unexpected\n")
  H.keys("<Esc>")
  H.eq("reviewing", q.get_session().phase)
  H.eq("accepted", q.get_session().hunks[1].status)
  q.refine("third")
  calls[2].on_done()
  calls[2].on_error("late error")
  calls[3].on_chunk("C")
  calls[3].on_done()
  H.keys("a")
  H.eq({ "A", "same", "C" }, H.lines())
  require("quill.providers").manual = nil
end)

vim.notify = original_notify
H.finish()
