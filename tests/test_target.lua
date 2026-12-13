local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
H.bootstrap()
local target = require("quill.target")
local api = vim.api

local function visual(keys, selection)
  local previous = vim.o.selection
  vim.o.selection = selection or "inclusive"
  H.keys(keys)
  local result, err = target.visual()
  H.keys("<Esc>")
  vim.o.selection = previous
  return result, err
end

H.test("visual ranges follow native selection, in either direction", function()
  H.buffer({ "aé日z", "more" })
  local both = { line1 = 1, line2 = 1, start_col = 1, end_col = 6 }
  H.eq(both, visual("gg0lvl"))
  H.eq(both, visual("gg02lvh"))
  H.eq(both, visual("gg0lv2l", "exclusive"))
  H.eq(both, visual("gg03lv2h", "exclusive"))
  H.eq({ line1 = 1, line2 = 1, start_col = 1, end_col = 3 }, visual("gg0lv", "exclusive"))
  H.eq({ line1 = 1, line2 = 2, start_col = 1, end_col = 0 }, visual("gg0lvj0", "exclusive"))
  H.eq({ line1 = 1, line2 = 2 }, visual("GVk"))
  local spec, err = visual("gg0<C-v>j")
  H.eq(nil, spec)
  H.ok(err:find("line") and err:find("block"))
end)

H.test("visual line breaks match a native characterwise change", function()
  local original = { "aé日z", "more", "", "last" }
  local previous = vim.o.selection
  for _, selection in ipairs({ "inclusive", "exclusive", "old" }) do
    vim.o.selection = selection
    for _, keys in ipairs({ "gg0lv$", "gg0lvj0", "2G0vk0l", "gg0lv2j0", "3Gv", "3Gvk", "G0v$" }) do
      H.buffer(original)
      H.keys(keys .. "cX<Esc>")
      local expected = H.lines()
      local buf = H.buffer(original)
      local bounds = visual(keys, selection)
      local t = assert(target.new(buf, bounds.line1, bounds.line2, bounds))
      assert(t:apply(t:wrap({ "X" })))
      t:clear()
      H.eq(expected, H.lines(), selection .. " " .. keys)
    end
  end
  vim.o.selection = previous
end)

H.test("character targets preserve surrounding bytes on replacement and deletion", function()
  local buf = H.buffer({ "before", "aé日z", "more", "after" })
  local bounds = visual("3G0lvk0l")
  local t = assert(target.new(buf, bounds.line1, bounds.line2, bounds))
  H.eq({ "aé日z", "more" }, t.original)
  H.eq({ "é日z", "mo" }, t.selection)
  H.eq({ "a", "re" }, { t.prefix, t.suffix })
  H.eq({ "are" }, t:wrap({}))
  H.eq({ "a中re" }, t:wrap({ "中" }))
  H.eq({ "aé日z", "more" }, t:wrap(t.selection))
  local response = { "one", "", "two" }
  H.eq(response, t:unwrap(t:wrap(response)))
  H.eq({}, t:unwrap(t:wrap({})))
  H.eq(nil, t:unwrap({ "an unexpected suffix" }))
  H.eq(1, t:apply(t:wrap(response)))
  H.eq({ "one", "", "two" }, response)
  H.eq({ "before", "aone", "", "twore", "after" }, H.lines(buf))
  vim.cmd("silent undo")
  H.eq({ "before", "aé日z", "more", "after" }, H.lines(buf))
  t:clear()
end)

H.test("zero-width generation inserts at a byte boundary, including EOF and empty files", function()
  local buf = H.buffer({ "fn(é)" })
  local t = assert(target.new(buf, 1, 1, { start_col = 5, end_col = 5 }))
  H.eq({}, t.selection)
  H.eq({}, t:unwrap(t.original))
  H.eq({ "fn(é)" }, t:wrap({}))
  H.eq(0, t:apply(t:wrap({ ", x" })))
  H.eq({ "fn(é, x)" }, H.lines())
  t:clear()
  local tail = assert(target.new(buf, 1, 1, { start_col = 9, end_col = 9 }))
  H.eq(0, tail:apply(tail:wrap({ "!", "next" })))
  H.eq({ "fn(é, x)!", "next" }, H.lines())
  tail:clear()
  H.buffer({ "" })
  local empty = assert(target.new(buf, 1, 1, { start_col = 0, end_col = 0 }))
  H.eq({}, empty.selection)
  H.eq(0, empty:apply(empty:wrap({ "ok" })))
  H.eq({ "ok" }, H.lines())
  empty:clear()
end)

H.test("deleting selected bytes keeps the neighboring extmarks and buffer options", function()
  local buf = H.buffer({ "foo(emoji🚀) -- tail" })
  local ns = api.nvim_create_namespace("quill_test_neighbors")
  local mark = api.nvim_buf_set_extmark(buf, ns, 0, 18, {})
  local t = assert(target.new(0, 1, 1, { start_col = 4, end_col = 13 }))
  local levels = vim.bo[buf].undolevels
  H.eq(0, t:apply(t:wrap({})))
  H.eq({ "foo() -- tail" }, H.lines())
  H.eq({ 0, 9 }, api.nvim_buf_get_extmark_by_id(buf, ns, mark, {}))
  H.eq(levels, vim.bo[buf].undolevels)
  t:clear()
end)

H.test("insertions at either boundary follow the original rows, including a blank last row", function()
  local buf = H.buffer({ "a", "b", "" })
  local t = assert(target.new(buf, 2, 3))
  H.eq({ "b", "" }, t.selection)
  H.eq({ "c", "" }, t:unwrap({ "c", "" }))
  H.eq({}, t:wrap({}))
  api.nvim_buf_set_lines(buf, 1, 1, true, { "above" })
  api.nvim_buf_set_lines(buf, 4, 4, true, { "below" })
  H.eq({ 2, 3 }, { t:range() })
  H.eq(2, t:apply({}))
  H.eq({ "a", "above", "below" }, H.lines())
  t:clear()
  t:clear()
  H.eq(nil, t:range())
  vim.cmd("silent undo")
  H.eq({ "a", "above", "b", "", "below" }, H.lines(), "undo keeps both outside edits")
end)

H.test("a changed target never overwrites user edits or a later duplicate line", function()
  for _, replacement in ipairs({ { "x = 2" }, {}, { "x = 1", "new" } }) do
    local buf = H.buffer({ "x = 1", "x = 1" })
    local t = assert(target.new(buf, 1, 1, { start_col = 0, end_col = 1 }))
    api.nvim_buf_set_lines(buf, 0, 1, true, replacement)
    local before = H.lines()
    local applied, err = t:apply(t:wrap({ "y" }))
    H.eq(nil, applied)
    H.ok(err:find("changed"))
    H.eq(before, H.lines())
    t:clear()
  end
end)

H.test("invalid offsets, unavailable buffers and unsafe writes fail without mutation", function()
  local buf = H.buffer({ "aéz" })
  for _, cols in ipairs({ { -1, 1 }, { 1, 5 }, { 1, 2 }, { 3, 1 }, { 1 } }) do
    H.eq(nil, target.new(buf, 1, 1, { start_col = cols[1], end_col = cols[2] }))
  end
  H.eq(nil, target.new(buf, 0, 1))
  H.eq(nil, target.new(buf, 1, 2))
  local t = assert(target.new(buf, 1, 1, { start_col = 1, end_col = 3 }))
  local tick = vim.b[buf].changedtick
  H.eq(nil, t:apply({ "escaped" }))
  H.eq(0, t:apply(t.original))
  vim.bo[buf].modifiable = false
  H.eq(nil, t:apply(t:wrap({ "foo" })))
  vim.bo[buf].modifiable = true
  vim.bo[buf].readonly = true
  H.eq(nil, t:apply(t:wrap({ "foo" })))
  vim.bo[buf].readonly = false
  H.eq(tick, vim.b[buf].changedtick)
  api.nvim_buf_delete(buf, { force = true })
  H.eq(nil, t:range())
  t:clear()
end)

H.finish()
