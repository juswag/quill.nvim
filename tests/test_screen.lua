-- Send separate input events so Neovim scrolls and redraws between keys.
local H = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/helpers.lua")
H.bootstrap()
local chan = vim.fn.jobstart(
  { vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE", "-n" },
  { rpc = true }
)
local function call(method, ...) return vim.rpcrequest(chan, method, ...) end
local function lua(code) return call("nvim_exec_lua", code, {}) end
local function input(text) call("nvim_input", text) end
local function screen()
  return lua([[
    vim.cmd("redraw!")
    local rows = {}
    for row = 1, vim.o.lines do
      local cells = {}
      for col = 1, vim.o.columns do cells[#cells + 1] = vim.fn.screenstring(row, col) end
      rows[#rows + 1] = table.concat(cells)
    end
    return table.concat(rows, "\n")
  ]])
end
local function shows(text)
  H.ok(vim.wait(2000, function() return screen():find(text, 1, true) end, 20), "missing " .. text .. "\n" .. screen())
end
lua("vim.o.columns=88; vim.o.lines=23")
lua([[
  vim.opt.rtp:prepend(vim.fn.getcwd())
  vim.g.mapleader = " "
  vim.o.showmode, vim.o.ruler, vim.o.showcmd = false, false, false
  vim.cmd("runtime plugin/quill.lua")
  require("quill").setup({ provider = "mock", providers = { mock = { response = "return result", interval_ms = 1 } } })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "return value", "another line" })
]])

H.test("a growing prompt keeps the first line in view", function()
  input("ggV<Space>k")
  shows("Describe the change")
  input("Validate the port")
  shows("Validate the port")
  input("<C-j>")
  input("Add a doc comment")
  shows("Add a doc comment")
  H.ok(screen():find("Validate the port", 1, true), screen())
  input("<Esc>")
  shows("another line")
end)

H.test("an existing diagnostic does not collide with Quill decision keys", function()
  lua([[
    require("quill").cancel()
    vim.diagnostic.config({ virtual_text = { prefix = "!" } })
    vim.diagnostic.set(vim.api.nvim_create_namespace("screen_test"), 0, {
      { lnum = 0, col = 2, message = "Check the returned expression and type annotation" },
    })
    require("quill").start(1, 1, { instruction = "fix" })
  ]])
  shows("Ready")
  local text = screen()
  H.ok(text:find("Check the returned expression and type annotation", 1, true), text)
  H.ok(text:match("Ready[^\n]*a keep  r skip"), text)
  input("q")
  shows("another line")
end)

H.test("the action menu can resize while open and closes with the prompt", function()
  lua("require('quill').cancel()")
  input("ggV<Space>k/")
  shows("/simplify")
  lua("vim.o.columns=38; vim.o.lines=18")
  shows("Simplify the logic")
  input("<Esc>")
  H.ok(vim.wait(1000, function() return lua("return #vim.api.nvim_list_wins()") == 1 end, 10), screen())
end)

H.test("virtual lines line up when a change opens the automatic sign column", function()
  lua([[
    vim.diagnostic.reset()
    vim.o.columns = 88
    vim.wo.signcolumn = "auto"
    vim.wo.number = true
    require("quill").start(1, 1, { instruction = "change" })
  ]])
  shows("Ready")
  local text = screen()
  local removed = text:match("([^\n]*)return value")
  local added = text:match("([^\n]*)return result")
  H.ok(removed and added, text)
  H.eq(vim.fn.strdisplaywidth(removed), vim.fn.strdisplaywidth(added), text)
  input("q")
  shows("another line")
end)

H.test("an editor without a gutter keeps the first code column aligned", function()
  lua([[
    require("quill").cancel()
    vim.wo.signcolumn, vim.wo.number = "no", false
    require("quill").start(1, 1, { instruction = "change" })
  ]])
  shows("Ready")
  local text = screen()
  H.ok(text:match("^return value[^\n]*\nreturn result"), text)
  input("q")
end)

for _, width in ipairs({ 38, 110 }) do
  H.test(("a change on the last visible row shows its replacement at %d columns"):format(width), function()
    lua([[
      require("quill").cancel()
      vim.wo.signcolumn, vim.wo.number, vim.o.scrolloff = "yes", true, 0
      local lines = {}
      for i = 1, 100 do lines[i] = "return val_" .. i end
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      require("quill").config.providers.mock = {
        interval_ms = 1, chunk_size = 512, response = function(req)
          local n = req.selection[1]:match("%d+")
          if n == "44" then return req.selection[1] .. "\nreturn extra_44" end
          return "local updated = get_value(" .. n .. ")\nreturn updated"
        end,
      }
    ]])
    lua(("vim.o.columns=%d; vim.o.lines=25"):format(width))
    input("G")
    shows("return val_100")
    input("<Space>kchange<CR>")
    shows("1/1")
    local text = screen()
    H.ok(text:find("return val_100", 1, true) and text:find("return updated", 1, true), text)
    input("q44Gzb")
    shows("return val_44")
    input(":Quill add<CR>")
    shows("1/1")
    H.ok(screen():find("return extra_44", 1, true), screen())
    input("q")
  end)
end

vim.fn.jobstop(chan)
H.finish()
