-- Run from the checkout with: nvim -u demo/init.lua -i NONE demo/rates.lua
-- The default is offline. Set QUILL_PROVIDER=codex for real requests.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.g.mapleader = " "
vim.opt.termguicolors = true
vim.opt.background = "dark"
vim.opt.number = true
vim.opt.signcolumn = "yes:1"
vim.opt.cursorline = true
vim.opt.cursorlineopt = "number"
vim.opt.laststatus = 3
vim.opt.showmode = false
vim.opt.ruler = false
vim.opt.swapfile = false
vim.opt.fillchars = { eob = " " }
vim.opt.shortmess:append("IFc")
vim.opt.shiftwidth = 2
vim.opt.expandtab = true
local edge = vim.fn.stdpath("data") .. "/lazy/edge"
if vim.fn.isdirectory(edge) == 1 then vim.opt.rtp:append(edge) end
if not pcall(vim.cmd.colorscheme, "edge") then vim.cmd.colorscheme("habamax") end
vim.api.nvim_create_autocmd("FileType", { pattern = "lua", callback = function() pcall(vim.treesitter.start) end })

local rewrite = [[
--- Parse a TCP port.
function M.port(raw)
  local n = tonumber(raw)
  if not n or n % 1 ~= 0 then
    return nil
  end
  if n < 1 or n > 65535 then
    return nil, "out of range"
  end
  return n
end
]]

local function sample(req)
  local selection = table.concat(req.selection, "\n")
  if req.mode == "refine" then
    return (selection:gsub("if count == 0", "if count <= 0"):gsub("out of range", "use 1 to 65535"))
  end
  if selection:find(" / ", 1, true) then
    return (selection:gsub("  return (%w+) / (%w+)", "  if %2 == 0 then\n    return nil\n  end\n  return %1 / %2"))
  end
  if selection:find("function M.port", 1, true) then
    return (selection:gsub("function M.port.-\nend", function() return vim.trim(rewrite) end, 1))
  end
  return "-- demo edit\n" .. selection
end

local provider = vim.env.QUILL_PROVIDER or "mock"
require("quill").setup({
  provider = provider,
  providers = { mock = { response = sample, chunk_size = 6, interval_ms = 34 } },
})

vim.api.nvim_set_hl(0, "DemoMode", { fg = "#23252b", bg = "#acd1ef", bold = true })
vim.api.nvim_set_hl(0, "DemoInsert", { fg = "#23252b", bg = "#acd49a", bold = true })
vim.api.nvim_set_hl(0, "DemoVisual", { fg = "#23252b", bg = "#d69bed", bold = true })
vim.api.nvim_set_hl(0, "DemoBar", { fg = "#abb4c5", bg = "#202229" })

function _G.quill_demo_bar()
  local mode = vim.api.nvim_get_mode().mode
  local title, hl = "NORMAL", "DemoMode"
  if mode:match("^[vV\22]") then
    title, hl = "VISUAL", "DemoVisual"
  elseif mode:match("^i") then
    title, hl = "INSERT", "DemoInsert"
  end
  local q = require("quill")
  local s = q.get_session()
  local buf = s and s.bufnr or vim.api.nvim_get_current_buf()
  local file = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t"):gsub("%%", "%%%%")
  local label = file .. (vim.bo[buf].modified and " [+]" or "")
  local name = s and s.provider or q.config.provider
  return "%#" .. hl .. "# " .. title .. " %#DemoBar#  " .. label .. "%=" .. name .. "  %l:%c  "
end
vim.o.statusline = "%!v:lua.quill_demo_bar()"
