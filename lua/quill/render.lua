-- Draws a session's preview with extmarks only; never touches buffer text.
local hunks = require("quill.hunks")

local status = require("quill.status")
local ui = require("quill.ui")
local api = vim.api
local M = {}
M.ns = vim.api.nvim_create_namespace("quill_preview")
local flash_ns = vim.api.nvim_create_namespace("quill_flash")

-- Neovim truncates virtual lines. Split at character boundaries while
-- keeping changed-word highlights and tab stops on the correct cells.
local function add_rows(virt, gutter, line, ranges, style, width, tabstop)
  local row, used, column = vim.list_slice(gutter), 0, 0
  local function finish()
    if used < width then row[#row + 1] = { string.rep(" ", width - used), style.add } end
    virt[#virt + 1] = row
    row, used = vim.list_slice(gutter), 0
    if #gutter > 0 then row[1] = { "│", style.sign_add } end
  end
  local function write(text, hl)
    if text == "" then return end
    local cells = vim.fn.strdisplaywidth(text)
    if used + cells <= width then
      row[#row + 1] = { text, hl }
      used, column = used + cells, column + cells
      return
    end
    local from = 1
    for pos, char in text:gmatch("()([%z\1-\127\194-\244][\128-\191]*)") do
      local n = char:byte() < 128 and 1 or vim.fn.strdisplaywidth(char)
      if used > 0 and used + n > width then
        if from < pos then row[#row + 1] = { text:sub(from, pos - 1), hl } end
        from = pos
        finish()
      end
      used, column = used + n, column + n
    end
    row[#row + 1] = { text:sub(from), hl }
  end
  local function push(text, hl)
    local pos = 1
    for tab in text:gmatch("()\t") do
      write(text:sub(pos, tab - 1), hl)
      write(string.rep(" ", tabstop - column % tabstop), hl)
      pos = tab + 1
    end
    write(text:sub(pos), hl)
  end
  local pos = 1
  for _, r in ipairs(ranges or {}) do
    push(line:sub(pos, r[1]), style.add)
    push(line:sub(r[1] + 1, r[2]), style.add_text)
    pos = r[2] + 1
  end
  push(line:sub(pos), style.add)
  finish()
end

--- The visual role of a hunk decides every highlight it uses.
local styles = {
  current = {
    del = "QuillDelete",
    del_text = "QuillDeleteText",
    add = "QuillAdd",
    add_text = "QuillAddText",
    sign_del = "QuillSignDelete",
    sign_add = "QuillSignAdd",
  },
  other = {
    del = "QuillDeleteDim",
    del_text = "QuillDeleteDim",
    add = "QuillAddDim",
    add_text = "QuillAddDim",
    sign_del = "QuillSignDim",
    sign_add = "QuillSignDim",
  },
  accepted = {
    del = "QuillDeleteAccepted",
    del_text = "QuillDeleteAccepted",
    add = "QuillAdd",
    add_text = "QuillAdd",
    sign_del = "QuillSignAccepted",
    sign_add = "QuillSignAccepted",
  },
  flash = {
    del = "QuillDeleteAccepted",
    del_text = "QuillDeleteAccepted",
    add = "QuillFlash",
    add_text = "QuillFlash",
    sign_del = "QuillSignAccepted",
    sign_add = "QuillSignAccepted",
  },
  streaming = {
    del = "QuillDelete",
    del_text = "QuillDeleteText",
    add = "QuillAdd",
    add_text = "QuillAddText",
    sign_del = "QuillSignDelete",
    sign_add = "QuillSignAdd",
  },
}

local function role(i, h, view)
  if h.status == "accepted" then return view.flash == i and "flash" or "accepted" end
  if view.phase == "streaming" then return "streaming" end
  return i == view.current and "current" or "other"
end

local function draw_hunk(s, i, h, view)
  if h.status == "rejected" then return end
  local buf, first = view.bufnr, hunks.first_line(h)
  local style = styles[role(i, h, view)]
  local tail = view.phase == "streaming" and first + h.a_count - 1 == #view.original
  if not tail and h.a_count > 0 then view.signed = true end
  local added = hunks.added_lines(h, view.proposed)
  local hint
  if view.phase == "reviewing" and i == view.current and h.status == "pending" then
    local at = h.a_count == 0 and math.max(1, h.a_start) or first
    local row = s + at - 1
    local existing = api.nvim_buf_get_extmarks(buf, -1, { row, 0 }, { row, -1 }, { type = "virt_text", limit = 1 })
    if #existing == 0 then hint = status.inline(view, view.original[at] or "") end
  end

  for k = 0, h.a_count - 1 do
    local row = s + first - 1 + k
    -- A full-row hl_group (not line_hl_group) so the word highlights below can paint over it.
    local text = view.original[first + k] or ""
    vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, {
      end_row = row,
      end_col = #text,
      hl_eol = true,
      hl_group = tail and "QuillPending" or style.del,
      line_hl_group = not tail and style.del or nil,
      sign_text = not tail and (h.status == "accepted" and "✓" or "−") or nil,
      sign_hl_group = style.sign_del,
      virt_text = k == 0 and hint or nil,
      virt_text_pos = "right_align",
      priority = 200,
    })
    local pair = not tail and added[k + 1] and hunks.inline(view.original[first + k], added[k + 1])
    for _, r in ipairs(pair and pair.old or {}) do
      vim.api.nvim_buf_set_extmark(buf, M.ns, row, r[1], { end_col = r[2], hl_group = style.del_text, priority = 210 })
    end
  end
  if #added == 0 then return end

  local gutter = {}
  if view.textoff > 0 then
    gutter = {
      { h.status == "accepted" and "✓" or "+", style.sign_add },
      { string.rep(" ", view.textoff - 1), "QuillGutter" },
    }
  end
  local virt = {}
  for k, line in ipairs(added) do
    local pair = k <= h.a_count and hunks.inline(view.original[first + k - 1], line)
    add_rows(virt, gutter, line, pair and pair.new, style, math.max(1, view.width - view.textoff), vim.bo[buf].tabstop)
  end
  local row, above
  if h.a_count > 0 then
    row = s + first - 1 + h.a_count - 1
  elseif h.a_start > 0 then
    row = s + h.a_start - 1
  else
    row, above = s, true
  end
  vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, {
    virt_lines = virt,
    virt_lines_above = above,
    virt_lines_leftcol = true,
    virt_text = h.a_count == 0 and hint or nil,
    virt_text_pos = "right_align",
  })
  return above and row + 1 or row + 2, #virt
end

-- Neovim scrolls the cursor into view, but virtual lines below it can still
-- be offscreen. Make space for the focused hunk and the one-row status.
local function reveal(view, h, added)
  api.nvim_win_call(view.win, function()
    local line = api.nvim_win_get_cursor(view.win)[1]
    local height = api.nvim_win_text_height(view.win, {
      start_row = line - 1,
      start_vcol = 0,
      end_row = line - 1 + math.max(0, h.a_count - 1),
    }).all
    local overflow = vim.fn.winline() + height + added - api.nvim_win_get_height(view.win)
    if overflow > 0 then vim.fn.winrestview({ topline = math.min(line, vim.fn.line("w0") + overflow), topfill = 0 }) end
  end)
end

function M.draw(view, focus)
  view.inline_keys, view.signed = false, false
  vim.api.nvim_buf_clear_namespace(view.bufnr, M.ns, 0, -1)
  local top = vim.fn.getwininfo(view.win)[1].topline
  for i, h in ipairs(view.hunks) do
    local below, count = draw_hunk(view.start_row, i, h, view)
    if below == top and h.a_count == 0 and i == view.current then
      -- An insertion above the first visible row otherwise stays offscreen.
      api.nvim_win_call(
        view.win,
        function() vim.fn.winrestview({ topfill = math.min(count, math.max(1, api.nvim_win_get_height(view.win) - 2)) }) end
      )
    elseif focus and i == view.current and (h.a_count > 0 or h.a_start == #view.original) then
      reveal(view, h, count or 0)
    end
  end
end

function M.clear(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1) end
end

--- Briefly highlights rows that were just written, so the applied change is visible.
--- spans: 0-based inclusive {first, last} rows.
function M.flash_applied(bufnr, spans)
  for _, span in ipairs(spans) do
    for row = span[1], span[2] do
      vim.api.nvim_buf_set_extmark(bufnr, flash_ns, row, 0, { line_hl_group = "QuillFlash", priority = 220 })
    end
  end
  vim.defer_fn(function()
    if vim.api.nvim_buf_is_valid(bufnr) then vim.api.nvim_buf_clear_namespace(bufnr, flash_ns, 0, -1) end
  end, 450)
end

local function color(name, attr)
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return ok and hl[attr] or nil
end

local function blend(fg, bg, alpha)
  local function ch(c, shift) return bit.band(bit.rshift(c, shift), 0xff) end
  local out = 0
  for _, shift in ipairs({ 16, 8, 0 }) do
    local v = math.floor(ch(fg, shift) * alpha + ch(bg, shift) * (1 - alpha) + 0.5)
    out = out + bit.lshift(v, shift)
  end
  return out
end

--- Diff backgrounds are mixed from the colorscheme's own error/ok colors over its
--- Normal background, so they match any theme. Everything else links to standard groups.
function M.define_highlights()
  local dark = vim.o.background == "dark"
  local bg = color("Normal", "bg") or (dark and 0x1a1b26 or 0xffffff)
  local fg = color("Normal", "fg") or (dark and 0xc0caf5 or 0x1a1b26)
  local red = color("DiagnosticError", "fg") or color("DiffDelete", "fg") or 0xf7768e
  local green = color("DiagnosticOk", "fg") or color("String", "fg") or 0x9ece6a
  local accent = dark and 0xd69bed or 0x7a3e99
  local muted = blend(fg, bg, 0.74)
  local float_bg = blend(fg, bg, dark and 0.095 or 0.065)
  local groups = {
    QuillDelete = { bg = blend(red, bg, 0.16) },
    QuillDeleteText = { bg = blend(red, bg, 0.38) },
    QuillDeleteDim = { bg = blend(red, bg, 0.07) },
    QuillDeleteAccepted = { fg = muted, bg = blend(red, bg, 0.05), strikethrough = true },
    QuillAdd = { bg = blend(green, bg, 0.14) },
    QuillAddText = { bg = blend(green, bg, 0.34) },
    QuillAddDim = { bg = blend(green, bg, 0.06) },
    QuillFlash = { bg = blend(green, bg, 0.42) },
    QuillPending = { fg = muted, italic = true },
    QuillGutter = { link = "LineNr" },
    QuillSignDelete = { fg = red },
    QuillSignAdd = { fg = green },
    QuillSignDim = { fg = blend(muted, bg, 0.7) },
    QuillSignAccepted = { fg = green, bold = true },
    QuillKey = { fg = fg, bg = float_bg, bold = true },
    QuillKeyLabel = { fg = muted, bg = float_bg },
    QuillInlineKey = { fg = accent, bg = blend(accent, bg, 0.16), bold = true },
    QuillInlineLabel = { fg = fg, bg = blend(accent, bg, 0.16) },
    QuillCounter = { fg = accent, bg = blend(accent, bg, 0.16), bold = true },
    QuillStatus = { fg = fg, bg = float_bg, bold = true },
    QuillMuted = { fg = muted, bg = float_bg },
    QuillSpinner = { fg = accent, bg = float_bg, bold = true },
    QuillDone = { fg = green, bg = float_bg, bold = true },
    QuillPlus = { fg = green, bg = float_bg },
    QuillMinus = { fg = red, bg = float_bg },
    QuillPlaceholder = { fg = muted, bg = float_bg },
    QuillPromptIcon = { fg = accent, bold = true },
    QuillFloat = { fg = fg, bg = float_bg },
    QuillSelect = { bg = blend(accent, bg, 0.13) },
    QuillMenuActive = { fg = fg, bg = blend(accent, bg, 0.25) },
    QuillMenuKey = { fg = accent, bg = blend(accent, bg, 0.25), bold = true },
    QuillRail = { fg = accent, bg = float_bg, bold = true },
    QuillBorder = { fg = float_bg, bg = float_bg },
    QuillTitle = { fg = accent, bg = float_bg, bold = true },
  }
  if not vim.o.termguicolors then
    for name, target in pairs({
      QuillDelete = "DiffDelete",
      QuillDeleteText = "DiffText",
      QuillDeleteDim = "DiffDelete",
      QuillAdd = "DiffAdd",
      QuillAddText = "DiffText",
      QuillAddDim = "DiffAdd",
      QuillFlash = "DiffText",
    }) do
      groups[name] = { link = target }
    end
  end
  for name, spec in pairs(groups) do
    spec.default = true
    vim.api.nvim_set_hl(0, name, spec)
  end
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("quill_highlights", { clear = true }),
  callback = function() M.define_highlights() end,
})

M.status = status.draw

function M.close_status(s)
  ui.close(s.hint_win)
  ui.close(s.preview_win)
  s.hint_win, s.preview_win = nil, nil
end

-- Virtual lines cannot scroll independently. For large edits, offer a
-- read-only view of the exact result of accepting the remaining changes.
function M.preview(s)
  if s.preview_win and api.nvim_win_is_valid(s.preview_win) then return end
  local choices = vim.deepcopy(s.hunks)
  for _, h in ipairs(choices) do
    if h.status == "pending" then h.status = "accepted" end
  end
  local lines = hunks.merge(s.original, s.proposed, choices)
  local buf = ui.buffer(s.bufnr)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].syntax = vim.bo[s.bufnr].filetype
  local width = math.max(1, math.min(94, api.nvim_win_get_width(s.win) - 4))
  local rows = 0
  for _, line in ipairs(lines) do
    rows = rows + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / math.max(1, width - 4)))
  end
  local height = math.max(1, math.min(rows, api.nvim_win_get_height(s.win) - 4))
  local rail, bg = { "┃", "QuillRail" }, { " ", "QuillFloat" }
  local title = #lines == 0 and " Empty result " or " Result "
  local win = api.nvim_open_win(buf, true, {
    relative = "win",
    win = s.win,
    row = math.max(0, math.floor((api.nvim_win_get_height(s.win) - height - 2) / 2)),
    col = math.max(0, math.floor((api.nvim_win_get_width(s.win) - width - 2) / 2)),
    width = width,
    height = height,
    style = "minimal",
    border = { rail, bg, bg, bg, bg, bg, rail, rail },
    title = { { title, "QuillTitle" } },
    title_pos = "left",
    footer = { { " q ", "QuillKey" }, { "back to review  ", "QuillKeyLabel" } },
    footer_pos = "right",
    zindex = 75,
  })
  s.preview_win = win
  ui.style(win)
  vim.wo[win].wrap = true
  vim.wo[win].number = true
  local function close() ui.close(win) end
  for _, k in ipairs({ "p", "q", "<Esc>" }) do
    vim.keymap.set("n", k, close, { buffer = buf })
  end
  api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = function() vim.schedule(close) end })
end

return M
