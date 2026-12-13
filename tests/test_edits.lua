local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
H.bootstrap()
local q = require("quill")

local seen
local function setup(response, config)
  seen = {}
  q.setup(vim.tbl_deep_extend("force", {
    provider = "mock",
    providers = {
      mock = {
        interval_ms = 1,
        chunk_size = 1024,
        response = function(req)
          seen[#seen + 1] = req
          return type(response) == "function" and response(req) or response
        end,
      },
    },
  }, config or {}))
end

local function review(lines, response)
  setup(response)
  local buf = H.buffer(lines)
  q.start(1, #lines, { instruction = "edit" })
  H.wait_phase("reviewing")
  return buf
end

local function capture_error(f)
  local old, messages = vim.notify, {}
  vim.notify = function(text) messages[#messages + 1] = text end
  local ok, err = pcall(f)
  vim.notify = old
  assert(ok, err)
  return table.concat(messages, "\n")
end

H.test("a changed selection invalidates the proposal instead of overwriting typing", function()
  local buf = review({ "before" }, "after")
  vim.api.nvim_buf_set_lines(buf, 0, -1, true, { "my edit" })
  local msg = capture_error(function() q.accept(true) end)
  H.eq({ "my edit" }, H.lines(buf))
  H.eq(nil, q.get_session())
  H.eq({}, H.preview_marks(buf))
  H.ok(#msg > 0, "explains the conflict")
end)

H.test("an edit above the tracked lines is kept", function()
  setup("copy")
  local buf = H.buffer({ "header", "original", "tail" })
  q.start(2, 2, { instruction = "edit" })
  H.wait_phase("reviewing")
  vim.api.nvim_buf_set_lines(buf, 0, 0, true, { "new" })
  q.accept(true)
  H.eq({ "new", "header", "copy", "tail" }, H.lines())
end)

H.test("temporary keys restore buffer-local mappings and leave later mappings alone", function()
  local calls = 0
  local function previous() calls = calls + 1 end
  vim.keymap.set("n", "a", previous, { buffer = true, desc = "original", silent = true })
  vim.keymap.set("n", "q", ":echo 'local'<CR>", { buffer = true, silent = true })
  local before = vim.fn.maparg("q", "n", false, true)
  setup("after")
  H.buffer({ "before" })
  q.start(1, 1, { instruction = "edit" })
  H.wait_phase("reviewing")
  vim.keymap.set("n", "r", previous, { buffer = true })
  q.cancel()
  H.eq(previous, vim.fn.maparg("a", "n", false, true).callback)
  H.eq("original", vim.fn.maparg("a", "n", false, true).desc)
  H.eq(before.rhs, vim.fn.maparg("q", "n", false, true).rhs)
  H.keys("ar")
  H.eq(2, calls)
  for _, key in ipairs({ "a", "q", "r" }) do
    vim.keymap.del("n", key, { buffer = true })
  end
end)

H.test("wiping a buffer stops a pending job and releases its UI", function()
  setup("not here", { providers = { mock = { interval_ms = 40 } } })
  local buf = H.buffer({ "before" })
  local s = q.start(1, 1, { instruction = "edit" })
  vim.api.nvim_buf_delete(buf, { force = true })
  H.eq(nil, q.get_session(buf))
  H.eq("closed", s.phase)
  H.ok(not s.hint_win or not vim.api.nvim_win_is_valid(s.hint_win))
  vim.wait(90, function() return false end, 10)
  H.eq({}, s.proposed)
end)

H.test("a provider failure does not turn an empty reply into a deletion", function()
  for _, response in ipairs({ "", "   ", "```lua\n```", "```lua\ntruncated" }) do
    setup(response)
    H.buffer({ "valuable" })
    local msg = capture_error(function()
      q.start(1, 1, { instruction = "edit" })
      H.wait_phase("closed", 300)
    end)
    H.ok(#msg > 0, "provider problem explained")
    H.eq({ "valuable" }, H.lines())
  end
end)

H.test("the explicit deletion reply still requires approval", function()
  review({ "obsolete", "remove me" }, "<quill-delete/>")
  H.eq({}, q.get_session().proposed)
  H.eq({ "obsolete", "remove me" }, H.lines())
  H.keys("A")
  H.eq({ "" }, H.lines())
  H.keys("u")
  H.eq({ "obsolete", "remove me" }, H.lines())
end)

H.test("an edit through the newline preserves a returned line break and undoes cleanly", function()
  local before = { "ab", "suffix" }
  setup("new\n")
  H.buffer(before)
  H.keys("gg0lv$ kreplace<CR>")
  H.wait_phase("reviewing")
  H.eq({ "b", "" }, seen[1].selection)
  H.eq(before, H.lines())
  H.keys("A")
  H.eq({ "anew", "suffix" }, H.lines())
  H.keys("u")
  H.eq(before, H.lines())
end)

H.test("character selection sends only selected bytes and keeps the rest of the line", function()
  setup("output")
  H.buffer({ "local result = input + 1" })
  H.keys("gg0f=2lve krename<CR>")
  H.wait_phase("reviewing")
  H.eq({ "input" }, seen[1].selection)
  H.ok(seen[1].messages[1].content:find("local result = ", 1, true))
  H.eq({ "local result = output + 1" }, q.get_session().proposed)
  H.keys("a")
  H.eq({ "local result = output + 1" }, H.lines())
  H.keys("u")
  H.eq({ "local result = input + 1" }, H.lines())
end)

H.test("generate inserts exactly at the cursor and preserves both sides", function()
  setup("name, age")
  H.buffer({ "return user()" })
  H.keys("gg$")
  vim.cmd("QuillGenerate add parameters")
  H.wait_phase("reviewing")
  H.eq({}, seen[1].selection)
  H.eq("generate", seen[1].mode)
  H.eq({ "return user()" }, H.lines())
  H.keys("a")
  H.eq({ "return user(name, age)" }, H.lines())
  H.keys("u")
  H.eq({ "return user()" }, H.lines())
end)

H.test("normal mode offers generation on a blank line and editing otherwise", function()
  setup("    return 3")
  H.buffer({ "def three():", "    " }, "python")
  H.keys("G kreturn 3<CR>")
  H.wait_phase("reviewing")
  H.eq("generate", seen[1].mode)
  H.keys("a")
  H.eq({ "def three():", "    return 3" }, H.lines())
  H.keys(" kreturn 4<CR>")
  H.wait_phase("reviewing")
  H.eq({ "    return 3" }, seen[2].selection)
  H.eq("edit", seen[2].mode)
end)

H.test("source remains untouched if a refinement fails, and focus and decisions survive", function()
  review({ "one", "same", "two" }, function()
    if #seen > 1 then error("offline") end
    return "ONE\nsame\nTWO"
  end)
  H.keys("a")
  local msg = capture_error(function() q.refine("try again") end)
  H.ok(msg:find("offline", 1, true))
  local s = q.get_session()
  H.eq("reviewing", s.phase)
  H.eq(2, s.current)
  H.eq("accepted", s.hunks[1].status)
  H.eq({ "one", "same", "two" }, H.lines())
  H.keys("r")
  H.eq({ "ONE", "same", "two" }, H.lines())
end)

H.finish()
