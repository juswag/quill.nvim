-- The model works on the selection. Review works on whole lines, including
-- any unselected bytes on the first and last line.
local api = vim.api
local ns = api.nvim_create_namespace("quill_anchor")
local Target = {}
Target.__index = Target

--- Capture the active visual selection before leaving visual mode.
function Target.visual()
  local mode = vim.fn.mode()
  if mode == "\22" then return nil, "block selection isn't supported. Select characters (v) or lines (V)." end
  if mode ~= "v" and mode ~= "V" then return nil, "select characters (v) or lines (V) first" end
  local a, b = vim.fn.getpos("v"), vim.fn.getpos(".")
  if a[2] > b[2] or (a[2] == b[2] and a[3] > b[3]) then
    a, b = b, a
  end
  if mode == "V" then return { line1 = a[2], line2 = b[2] } end
  if a[4] ~= 0 or b[4] ~= 0 then return nil, "select text within the line, outside virtual spaces" end
  -- getregion() omits a selected final line break. Keep the actual end
  -- position and use getregion only to measure the last complete character.
  local row, col = b[2], b[3] - 1
  local exclusive = vim.o.selection == "exclusive" and (a[2] ~= row or a[3] ~= b[3])
  if not exclusive then
    if col < #vim.fn.getline(row) then
      col = col + #vim.fn.getregion(b, b, { exclusive = false })[1]
    elseif vim.o.selection == "old" then
      if row > a[2] then
        row, col = row - 1, #vim.fn.getline(row - 1)
      end
    elseif row < api.nvim_buf_line_count(0) then
      row, col = row + 1, 0
    end
  end
  return { line1 = a[2], line2 = row, start_col = a[3] - 1, end_col = col }
end

local function writable(buf)
  if not api.nvim_buf_is_loaded(buf) then return nil, "source buffer is no longer loaded" end
  if not vim.bo[buf].modifiable or vim.bo[buf].readonly then return nil, "source buffer is read-only" end
  return true
end

local function valid_offset(n, limit) return type(n) == "number" and n >= 0 and n <= limit and n % 1 == 0 end

local function boundary(text, col)
  return valid_offset(col, #text) and not text:sub(col + 1, col + 1):match("[\128-\191]")
end

--- 1-based inclusive lines, optional 0-based byte columns [start_col, end_col).
function Target.new(buf, line1, line2, opts)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  local ok, err = writable(buf)
  if not ok then return nil, err end
  if not valid_offset(line2, api.nvim_buf_line_count(buf)) or not valid_offset(line1, line2) or line1 == 0 then
    return nil, "invalid line range"
  end
  local original = api.nvim_buf_get_lines(buf, line1 - 1, line2, true)
  local t = setmetatable({ buf = buf, original = original, prefix = "", suffix = "" }, Target)
  local first, last = opts and opts.start_col, opts and opts.end_col
  if first ~= nil or last ~= nil then
    if
      not boundary(original[1], first)
      or not boundary(original[#original], last)
      or (line1 == line2 and first > last)
    then
      return nil, "invalid selection columns"
    end
    t.start_col, t.end_col = first, last
    t.prefix, t.suffix = original[1]:sub(1, first), original[#original]:sub(last + 1)
  end
  t.selection = t:unwrap(original)
  -- Anchor the half-open line range. Lines inserted at either edge belong
  -- to the user, even when the last selected line is blank or at EOF.
  t.mark = api.nvim_buf_set_extmark(buf, ns, line1 - 1, 0, {
    end_row = line2,
    end_col = 0,
    right_gravity = true,
    end_right_gravity = false,
    invalidate = true,
  })
  return t
end

function Target:wrap(lines)
  if not self.start_col then return lines end
  local out = #lines == 0 and { "" } or vim.list_slice(lines)
  out[1] = self.prefix .. out[1]
  out[#out] = out[#out] .. self.suffix
  return out
end

--- Extract just the replacement, rejecting any merge that crossed a boundary.
function Target:unwrap(lines)
  if not self.start_col then return lines end
  if
    #lines == 0
    or not vim.startswith(lines[1], self.prefix)
    or not vim.endswith(lines[#lines], self.suffix)
    or (#lines == 1 and #lines[1] < #self.prefix + #self.suffix)
  then
    return nil, "the edit would change text outside the selection"
  end
  local text = vim.list_slice(lines)
  text[1] = text[1]:sub(#self.prefix + 1)
  text[#text] = text[#text]:sub(1, #text[#text] - #self.suffix)
  return #text == 1 and text[1] == "" and {} or text
end

--- Validate the anchored text and return 0-based inclusive rows.
function Target:range()
  local ok, err = writable(self.buf)
  if not ok then return nil, err end
  local mark = api.nvim_buf_get_extmark_by_id(self.buf, ns, self.mark, { details = true })
  local first, detail = mark[1], mark[3]
  if
    not detail
    or detail.invalid
    or detail.end_row - first ~= #self.original
    or not vim.deep_equal(self.original, api.nvim_buf_get_lines(self.buf, first, detail.end_row, false))
  then
    return nil, "source changed. Select the code again to retry."
  end
  return first, detail.end_row - 1
end

function Target:apply(merged)
  local row, last = self:range()
  if not row then return nil, last end
  if vim.deep_equal(self.original, merged) then return row end
  local text, reason = self:unwrap(merged)
  if not text then return nil, reason end
  local ok, err = pcall(api.nvim_buf_call, self.buf, function()
    -- A Lua caller may have just edited another line in this undo block.
    -- Close it without changing the user's option. See :help undo-close-block.
    vim.cmd("noautocmd let &l:undolevels = &l:undolevels")
    if self.start_col then
      -- Write only the selected bytes so extmarks in the surrounding code survive.
      api.nvim_buf_set_text(self.buf, row, self.start_col, last, self.end_col, text)
    else
      api.nvim_buf_set_lines(self.buf, row, last + 1, true, text)
    end
  end)
  if not ok then return nil, err end
  return row
end

function Target:clear()
  if api.nvim_buf_is_loaded(self.buf) then api.nvim_buf_del_extmark(self.buf, ns, self.mark) end
end

return Target
