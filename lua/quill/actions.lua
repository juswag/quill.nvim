local M = {}

M.defaults = {
  doc = "Document the selected code in the style of this file. Keep its implementation unchanged.",
  fix = "Fix the bug or diagnostics in this code with the smallest correct change. Preserve the public API.",
  simplify = "Simplify this code for readability. Preserve its exact behavior and public API.",
  suggest = "Propose one useful local improvement to this code. Prefer a concrete bug or edge case. Avoid cosmetic churn.",
  types = "Add precise types or type annotations using the conventions of this language. Preserve behavior.",
}

local labels = {
  doc = "Document this code",
  fix = "Fix errors and warnings",
  simplify = "Simplify the logic",
  suggest = "Suggest one local edit",
  types = "Add type annotations",
}

function M.describe(prompts, name)
  if prompts[name] == M.defaults[name] then return labels[name] end
  return (prompts[name]:gsub("%s+", " "))
end

function M.matches(prompts, text)
  local prefix = text:match("^/([%w_-]*)$")
  if not prefix then return {} end
  local choices = {}
  for name, body in pairs(prompts) do
    if body and vim.startswith(name, prefix) then choices[#choices + 1] = name end
  end
  table.sort(choices)
  return choices
end

function M.expand(prompts, text)
  local name, rest = text:match("^/(%S+)%s*(.*)$")
  if not name or not prompts[name] then return text end
  return prompts[name] .. (rest == "" and "" or "\n" .. rest)
end

-- Choose the code around the cursor only when the user explicitly asks for
-- a suggestion. Keep the implicit range local, even in a very large file.
function M.scope()
  if not vim.api.nvim_get_current_line():match("%S") then return end
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local first = math.max(1, row - 40)
  local lines = vim.api.nvim_buf_get_lines(0, first - 1, row + 40, false)
  local i = row - first + 1
  local a, b = i, i
  while a > 1 and lines[a - 1]:match("%S") do
    a = a - 1
  end
  while b < #lines and lines[b + 1]:match("%S") do
    b = b + 1
  end
  return first + a - 1, first + b - 1
end

return M
