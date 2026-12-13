local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
H.bootstrap()
local api = vim.api
local q = require("quill")

local seen
local function init(lines, config, response)
  seen = {}
  local mock = {
    chunk_size = 100,
    interval_ms = 2,
    response = function(req)
      seen[#seen + 1] = req
      if response then return response(req) end
      return "result"
    end,
  }
  q.setup(vim.tbl_deep_extend("force", { provider = "mock", providers = { mock = mock } }, config or {}))
  return H.buffer(lines)
end

local function quiet(fn)
  local notify, messages = vim.notify, {}
  vim.notify = function(m) messages[#messages + 1] = m end
  local ok, err = pcall(fn)
  vim.notify = notify
  assert(ok, err)
  return table.concat(messages, "\n")
end

H.test("saved actions expand in commands and the palette, with added instructions", function()
  local buf = init({ "x" }, { prompts = { audit = "Guard invalid inputs.", doc = false } })
  H.keys(" k/aud<CR>")
  H.wait_phase("reviewing")
  H.eq("Guard invalid inputs.", seen[1].instruction)
  H.keys("q")
  H.eq(buf, api.nvim_get_current_buf())
  vim.cmd("Quill /audit Keep the signature")
  H.wait_phase("reviewing")
  H.eq("Guard invalid inputs.\nKeep the signature", seen[2].instruction)
  H.keys("q")
  H.keys(" k/<Tab><S-Tab><CR>")
  H.wait_phase("reviewing")
  H.eq("Guard invalid inputs.", seen[3].instruction)
  H.keys("q")
  H.keys(" k/<Tab><CR>")
  H.wait_phase("reviewing")
  H.eq(q.config.prompts.fix, seen[4].instruction)
end)

H.test("an absolute path that starts with an action name stays literal", function()
  init({ "path" })
  local instruction = "/doc/api.md is the correct link target"
  H.keys(" k" .. instruction .. "<CR>")
  H.wait_phase("reviewing")
  H.eq(instruction, seen[1].instruction)
end)

H.test("review keeps the cursor at the edited expression or insertion point", function()
  init({ "local result = input + 1" })
  H.keys("gg0f=2lviw krename<CR>")
  H.wait_phase("reviewing")
  local pos = { 1, #"local result = " }
  H.eq(pos, api.nvim_win_get_cursor(0))
  H.keys("a")
  H.eq(pos, api.nvim_win_get_cursor(0))
  H.keys("$")
  local insertion = api.nvim_win_get_cursor(0)
  q.generate("insert")
  H.wait_phase("reviewing")
  H.eq(insertion, api.nvim_win_get_cursor(0))
  H.keys("q")
  H.eq(insertion, api.nvim_win_get_cursor(0))
end)

H.test("history recalls multiline instructions, preserves a draft and stays in this buffer", function()
  init({ "old", "next" })
  H.keys(" kfirst<C-j>second<CR>")
  H.wait_phase("reviewing")
  H.eq("first\nsecond", seen[1].instruction)
  H.keys("qj kdraft<Up><Down><CR>")
  H.wait_phase("reviewing")
  H.eq("draft", seen[2].instruction)
  H.keys("q k<Up><Up><CR>")
  H.wait_phase("reviewing")
  H.eq("first\nsecond", seen[3].instruction)
  H.eq({ "next" }, seen[3].selection)
  H.keys("q")
  vim.cmd("enew!")
  H.buffer({ "other" })
  H.keys(" k<Up>safe<CR>")
  H.wait_phase("reviewing")
  H.eq("safe", seen[4].instruction)
end)

H.test("QuillRepeat reuses the initial edit on a new line after refinement", function()
  init({ "old", "another" })
  vim.cmd("1Quill replace this")
  H.wait_phase("reviewing")
  q.refine("more precise")
  H.wait_phase("reviewing")
  H.keys("a")
  vim.cmd("2QuillRepeat")
  H.wait_phase("reviewing")
  H.eq({ "another" }, seen[3].selection)
  H.eq("replace this", seen[3].instruction)
  H.eq(1, #seen[3].messages)
end)

H.test("Fix requires a diagnostic or an explicit range and includes the message", function()
  local b = init({ "alpha", "bad()", "omega" })
  H.ok(quiet(function() vim.cmd("QuillFix") end):find("no diagnostic"))
  H.eq(0, #seen)
  vim.diagnostic.set(api.nvim_create_namespace("qfix"), b, { { lnum = 1, col = 0, message = "bad argument" } })
  H.keys("2G")
  vim.cmd("QuillFix")
  H.wait_phase("reviewing")
  H.eq({ "bad()" }, seen[1].selection)
  H.ok(seen[1].messages[1].content:find("bad argument", 1, true))
  H.keys("q")
  vim.cmd("1,2QuillFix")
  H.wait_phase("reviewing")
  H.eq({ "alpha", "bad()" }, seen[2].selection)
end)

H.test("a diagnostic ending at column zero excludes that line from fixes and context", function()
  local b = init({ "alpha", "bad()", "unrelated" })
  vim.diagnostic.set(api.nvim_create_namespace("qfix-boundary"), b, {
    { lnum = 0, col = 1, end_lnum = 2, end_col = 0, message = "broken expression" },
  })
  H.keys("2G")
  vim.cmd("QuillFix")
  H.wait_phase("reviewing")
  H.eq({ "alpha", "bad()" }, seen[1].selection)
  H.keys("q3G")
  H.ok(quiet(function() vim.cmd("QuillFix") end):find("no diagnostic"))
  H.eq(1, #seen)
  vim.cmd("Quill edit this")
  H.wait_phase("reviewing")
  H.ok(not seen[2].messages[1].content:find("broken expression", 1, true))
end)

H.test("Suggest uses the current paragraph only on request, or an explicit range", function()
  init({ "unrelated", "", "first", "second", "", "footer" })
  H.keys("4G")
  H.eq(0, #seen)
  vim.cmd("QuillSuggest")
  H.wait_phase("reviewing")
  H.eq({ "first", "second" }, seen[1].selection)
  H.keys("q")
  vim.cmd("6QuillSuggest")
  H.wait_phase("reviewing")
  H.eq({ "footer" }, seen[2].selection)
end)

H.test("a failed initial instruction can be retried only against the same buffer revision", function()
  init({ "data" }, nil, function()
    if #seen % 2 ~= 0 then error("try again") end
    return "fixed"
  end)
  H.ok(quiet(function() vim.cmd("Quill update") end):find("QuillRetry"))
  vim.cmd("QuillRetry")
  H.wait_phase("reviewing")
  H.eq(seen[1].messages, seen[2].messages)
  H.keys("q")
  quiet(function() vim.cmd("Quill update") end)
  api.nvim_buf_set_lines(0, 0, 1, false, { "changed" })
  H.ok(quiet(function() vim.cmd("QuillRetry") end):find("source changed"))
  H.eq(3, #seen)
  H.eq({ "changed" }, H.lines())
end)

H.test("the result preview excludes skipped edits, supports scrolling and returns to review", function()
  local b = init({ "x", "y", "z" }, nil, function() return "X\ny\nZ" end)
  vim.cmd("1,3Quill update")
  H.wait_phase("reviewing")
  H.keys("rp")
  H.eq({ "x", "y", "Z" }, H.lines())
  H.eq(false, vim.bo.modifiable)
  H.eq("reviewing", q.get_session().phase)
  H.keys("Gq")
  H.eq(b, api.nvim_get_current_buf())
  H.eq({ "x", "y", "z" }, H.lines())
  H.keys("a")
  H.eq({ "x", "y", "Z" }, H.lines())
end)

H.test("an in-flight request and its follow-ups stay with the original provider", function()
  init({ "x" }, { providers = { other = { format = "mock", response = "other", interval_ms = 2 } } })
  vim.cmd("Quill something")
  vim.cmd("QuillProvider other")
  H.wait_phase("reviewing")
  q.followup("another")
  H.wait_phase("reviewing")
  H.eq({ "result" }, q.get_session().proposed)
  H.keys("q")
  vim.cmd("Quill next")
  H.wait_phase("reviewing")
  H.eq({ "other" }, q.get_session().proposed)
  H.eq({ "other" }, vim.fn.getcompletion("QuillProvider oth", "cmdline"))
end)

H.test("prompt, help and status fit a narrow split without obscuring a long line", function()
  vim.cmd("vsplit")
  api.nvim_win_set_width(0, 35)
  local text = "  return very_long_function_name(value, other)"
  local b = init({ text })
  local source = api.nvim_get_current_win()
  H.keys(" k")
  local win = api.nvim_get_current_win()
  H.ok(api.nvim_win_get_width(win) + 2 <= api.nvim_win_get_width(source))
  api.nvim_buf_set_lines(0, 0, -1, false, { string.rep("word ", 22) })
  api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
  H.ok(api.nvim_win_get_height(win) > 1 and api.nvim_win_get_height(win) <= 4)
  H.eq("yes:1", vim.wo[win].signcolumn)
  H.keys("<CR>")
  H.wait_phase("reviewing")
  for _, m in ipairs(H.preview_marks(b)) do
    H.ok(not m[4].virt_text, "no overlapping text")
  end
  H.keys("?")
  local s = q.get_session()
  for _, line in ipairs(H.lines(s.hint_buf)) do
    H.ok(vim.fn.strdisplaywidth(line) <= api.nvim_win_get_width(source))
  end
  H.keys("<Esc>")
  H.eq("reviewing", q.get_session().phase)
  H.keys("q")
  vim.cmd("close")
end)

H.test("reconfiguring removes only Quill's own launch mappings", function()
  q.setup({ mapping = "gK" })
  H.eq("", vim.fn.maparg(" k", "x"))
  H.eq(q.visual, vim.fn.maparg("gK", "x", false, true).callback)
  local user = function() end
  vim.keymap.set("n", "gK", user)
  q.setup({ mapping = false })
  H.eq("", vim.fn.maparg("gK", "x"))
  H.eq(user, vim.fn.maparg("gK", "n", false, true).callback)
  vim.keymap.del("n", "gK")
end)

H.test("a proposal prepended to the first line is visible at the top of the viewport", function()
  init({ "alpha", "beta" }, nil, function() return "before\nsecond\nalpha\nbeta" end)
  vim.cmd("1,2Quill add header")
  H.wait_phase("reviewing")
  H.eq(2, vim.fn.winsaveview().topfill)
  H.keys("F")
  H.eq("prompting", q.get_session().phase)
  H.keys("<Esc>q")
end)

H.test("virtual additions wrap without dropping text in a narrow window", function()
  vim.cmd("vsplit")
  api.nvim_win_set_width(0, 36)
  local long = "local file = read_config(filename, default_path, fallback)"
  local b = init({ "old" }, nil, function() return long end)
  vim.cmd("Quill read config")
  H.wait_phase("reviewing")
  local added = {}
  for _, m in ipairs(H.preview_marks(b)) do
    for _, row in ipairs(m[4].virt_lines or {}) do
      local text = ""
      for _, chunk in ipairs(row) do
        if chunk[2]:match("^QuillAdd") then text = text .. chunk[1] end
      end
      H.ok(vim.fn.strdisplaywidth(text) <= api.nvim_win_get_width(0))
      added[#added + 1] = text
    end
  end
  H.ok(#added > 1)
  H.eq(long, vim.trim(table.concat(added)))
  H.keys("q")
  vim.cmd("close")
end)

H.test("word highlighting preserves the exact added line including UTF-8 and tabs", function()
  local b = init({ "local x = 'café #1'" }, nil, function() return "local y = 'café #2'\t-- ok" end)
  vim.bo[b].tabstop = 4
  vim.cmd("Quill rename")
  H.wait_phase("reviewing")
  local parts = {}
  for _, m in ipairs(H.preview_marks(b)) do
    for _, row in ipairs(m[4].virt_lines or {}) do
      for _, chunk in ipairs(row) do
        if chunk[2]:match("^QuillAdd") then parts[#parts + 1] = chunk[1] end
      end
    end
  end
  H.eq("local y = 'café #2' -- ok", vim.trim(table.concat(parts)))
end)

H.finish()
