if vim.g.loaded_quill then return end
vim.g.loaded_quill = true

local command = vim.api.nvim_create_user_command
local function instruction(cmd) return cmd.args ~= "" and cmd.args or nil end

command(
  "Quill",
  function(cmd) require("quill").start(cmd.line1, cmd.line2, { instruction = instruction(cmd) }) end,
  { range = true, nargs = "*", desc = "Quill: edit the current line or range" }
)

command(
  "QuillGenerate",
  function(cmd) require("quill").generate(instruction(cmd)) end,
  { nargs = "*", desc = "Quill: insert code at the cursor" }
)

for name, action in pairs({ QuillFix = "fix", QuillSuggest = "suggest", QuillRepeat = "repeat_edit" }) do
  command(name, function(cmd)
    if cmd.range == 0 then return require("quill")[action]() end
    require("quill")[action](cmd.line1, cmd.line2)
  end, { range = true, desc = "Quill: " .. action:gsub("_", " ") })
end

command("QuillCancel", function() require("quill").cancel() end, { desc = "Quill: cancel this edit" })
command("QuillRetry", function() require("quill").retry() end, { desc = "Quill: retry the last failed edit" })
command("QuillProvider", function(cmd) require("quill").provider(cmd.args) end, {
  nargs = "?",
  desc = "Quill: show or switch provider",
  complete = function(arg)
    return vim.tbl_filter(
      function(name) return vim.startswith(name, arg) end,
      vim.fn.sort(vim.tbl_keys(require("quill").config.providers))
    )
  end,
})
require("quill.render").define_highlights()
