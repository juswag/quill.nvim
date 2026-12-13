-- Floats are measured in display cells. Only extmark columns use byte offsets.
local api = vim.api
local M = {}
local ns = api.nvim_create_namespace("quill_float")

function M.width(chunks)
  local n = 0
  for _, c in ipairs(chunks) do
    n = n + vim.fn.strdisplaywidth(c[1])
  end
  return n
end

function M.fit(text, width)
  if width < 1 then return "" end
  if vim.fn.strdisplaywidth(text) <= width then return text end
  local prefix = vim.fn.strcharpart(text, 0, width - 1)
  while vim.fn.strdisplaywidth(prefix) > width - 1 do
    prefix = vim.fn.strcharpart(prefix, 0, vim.fn.strchars(prefix) - 1)
  end
  return prefix .. "…"
end

function M.key(keys, name)
  local k = keys[name]
  return type(k) == "table" and k[1] or k
end

function M.hint(key, label)
  if not key then return {} end
  return { { key, "QuillKey" }, { " " .. label .. "  ", "QuillKeyLabel" } }
end

function M.append(chunks, other, width)
  if M.width(chunks) + M.width(other) <= width then
    vim.list_extend(chunks, other)
    return true
  end
  return false
end

function M.buffer(source)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.b[buf].quill_source = source
  return buf
end

function M.style(win)
  vim.wo[win].winhighlight = table.concat({
    "Normal:QuillFloat",
    "NormalNC:QuillFloat",
    "NormalFloat:QuillFloat",
    "SignColumn:QuillFloat",
    "EndOfBuffer:QuillFloat",
    "FloatBorder:QuillBorder",
    "FloatTitle:QuillTitle",
    "FloatFooter:QuillMuted",
  }, ",")
  vim.wo[win].wrap = false
  vim.wo[win].winblend = 0
end

function M.write(buf, rows)
  local lines = {}
  for row, chunks in ipairs(rows) do
    local parts = {}
    for i, c in ipairs(chunks) do
      parts[i] = c[1]
    end
    lines[row] = table.concat(parts)
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for row, chunks in ipairs(rows) do
    local offset = 0
    for _, c in ipairs(chunks) do
      if c[2] and #c[1] > 0 then
        api.nvim_buf_set_extmark(buf, ns, row - 1, offset, { end_col = offset + #c[1], hl_group = c[2] })
      end
      offset = offset + #c[1]
    end
  end
end

function M.close(win)
  if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
end

return M
