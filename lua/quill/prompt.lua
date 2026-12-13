-- An expanding instruction field beside the selected code.
local api = vim.api
local actions = require("quill.actions")
local ui = require("quill.ui")
local M = {}
local ns = api.nvim_create_namespace("quill_prompt")
local labels = { edit = "Edit", generate = "Insert", followup = "Revise", refine = "Refine" }
local placeholders = {
  edit = "Describe the change…",
  generate = "What should go here?",
  followup = "Revise the whole proposal…",
  refine = "Change just this hunk…",
}

-- The prompt is a scratch buffer, so completion plugins attach to it and their popup steals
-- <CR>. Opt out through each plugin's documented per-buffer switch, plus a filetype users
-- can match in their own config.
local function disable_completion(buf)
  vim.bo[buf].filetype = "quill_prompt"
  vim.bo[buf].complete = ""
  if vim.fn.exists("+autocomplete") == 1 then -- Neovim 0.12 built-in autocompletion
    vim.bo[buf].autocomplete = false
  end
  vim.b[buf].completion = false -- blink.cmp
  vim.b[buf].minicompletion_disable = true -- mini.completion
  local cmp = package.loaded.cmp -- nvim-cmp; don't force-load it
  if cmp and cmp.setup and cmp.setup.buffer then
    vim.api.nvim_buf_call(buf, function() cmp.setup.buffer({ enabled = false }) end)
  end
end

local function footer(opts, width, menu, empty)
  local scope = opts.row == opts.end_row and ("L%d"):format(opts.row + 1)
    or ("L%d–%d"):format(opts.row + 1, opts.end_row + 1)
  if opts.kind == "refine" then scope = ("%d/%d"):format(opts.index, opts.count) end
  local left = { { "  " .. labels[opts.kind], "QuillTitle" } }
  ui.append(left, { { "  " .. scope, "QuillMuted" } }, width - 11)
  ui.append(left, { { " · " .. opts.provider, "QuillStatus" } }, width - 18)
  local right = {}
  local available = width - ui.width(left) - 1
  if menu then
    ui.append(right, ui.hint("tab", "select"), available - 10)
  else
    ui.append(right, ui.hint("/", "actions"), available - 15)
  end
  if empty then
    ui.append(right, { { "enter run  ", "QuillMuted" } }, available - 5)
  else
    ui.append(right, ui.hint("enter", "run"), available)
  end
  if not ui.append(right, ui.hint("esc", "cancel"), available) then
    ui.append(right, { { "esc  ", "QuillKey" } }, available)
  end
  left[#left + 1] = { string.rep(" ", math.max(0, width - ui.width(left) - ui.width(right))), "QuillFloat" }
  return vim.list_extend(left, right)
end

-- Anchor to screen rows, including wrapped code, folds and virtual lines.
-- Avoid a width or height larger than the split, even after a resize.
local function geometry(opts, lines, matches)
  local win = opts.win
  local info = vim.fn.getwininfo(win)[1]
  local height = info.height
  local col = math.min(info.textoff, math.max(0, info.width - 56))
  local width = math.max(1, math.min(74, info.width - col - 2))
  local input_rows = 0
  for _, line in ipairs(lines) do
    input_rows = input_rows + math.max(1, math.ceil((vim.fn.strdisplaywidth(line) + 1) / math.max(1, width - 2)))
  end
  input_rows = math.min(input_rows, 4, math.max(1, height - 2))
  local total = input_rows + 2
  local menu_rows = math.min(5, matches, math.max(0, height - total))
  local top = vim.fn.win_screenpos(win)[1]
  local a = vim.fn.screenpos(win, opts.row + 1, 1).row
  local last = api.nvim_buf_get_lines(opts.source, opts.end_row, opts.end_row + 1, false)[1] or ""
  local b = vim.fn.screenpos(win, opts.end_row + 1, math.max(1, #last)).row
  if opts.kind == "refine" or opts.kind == "followup" then
    local next_row = opts.end_row + 2 <= api.nvim_buf_line_count(opts.source)
        and vim.fn.screenpos(win, opts.end_row + 2, 1).row
      or 0
    if next_row > b then
      b = next_row - 1
    elseif b > 0 then
      b = b + opts.added
    end
  end
  local before, after = math.max(0, a - top), b == 0 and height or b - top + 1
  local above = height - after < total + menu_rows and before > height - after
  local row = above and math.max(menu_rows, before - total) or math.min(after, height - total - menu_rows)
  row = math.max(0, row)
  return {
    row = row,
    col = col,
    width = width,
    height = input_rows,
    menu_row = above and row - menu_rows or row + total,
    menu_rows = menu_rows,
  }
end

local function menu_rows(opts, matches, active, layout)
  local rows = {}
  local start = math.max(1, active - layout.menu_rows + 1)
  local width = layout.width + 2
  for i = start, math.min(#matches, start + layout.menu_rows - 1) do
    local name = matches[i]
    local key = ui.fit("  /" .. name, width)
    local left = math.min(width, math.max(14, vim.fn.strdisplaywidth(key) + 2))
    key = key .. string.rep(" ", left - vim.fn.strdisplaywidth(key))
    local text = ui.fit(actions.describe(opts.prompts, name), width - left - 1)
    local tail = text .. string.rep(" ", width - left - vim.fn.strdisplaywidth(text))
    rows[#rows + 1] = {
      { key, i == active and "QuillMenuKey" or "QuillTitle" },
      { tail, i == active and "QuillMenuActive" or "QuillMuted" },
    }
  end
  return rows
end

local function highlight(opts)
  if opts.kind == "refine" or opts.kind == "followup" then return end
  local t = opts.target
  api.nvim_buf_set_extmark(opts.source, ns, opts.row, t.start_col or 0, {
    end_row = t.end_col and opts.end_row or opts.end_row + 1,
    end_col = t.end_col or 0,
    hl_group = "QuillSelect",
    hl_eol = not t.end_col,
    priority = 150,
  })
end

function M.open(opts)
  local buf = ui.buffer(opts.source)
  local win, menu, menu_buf, closed
  local active, previous, history_index, draft = 1, nil, 0, ""
  local group = api.nvim_create_augroup("quill_prompt_" .. buf, { clear = true })
  disable_completion(buf)
  vim.bo[buf].autoindent = false
  vim.bo[buf].textwidth = 0
  highlight(opts)

  local function content() return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") end
  local function set_text(text)
    local lines = vim.split(text, "\n", { plain = true })
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    api.nvim_win_set_cursor(win, { #lines, #lines[#lines] })
  end

  local function draw()
    if closed or not api.nvim_win_is_valid(opts.win) then return end
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    local text = table.concat(lines, "\n")
    if text ~= previous then
      active, previous = 1, text
    end
    local matches = history_index == 0 and actions.matches(opts.prompts, text) or {}
    local layout = geometry(opts, lines, #matches)
    local rail, bg = { "┃", "QuillRail" }, { " ", "QuillFloat" }
    local cfg = {
      relative = "win",
      win = opts.win,
      row = layout.row,
      col = layout.col,
      height = layout.height,
      width = layout.width,
      style = "minimal",
      border = { rail, bg, bg, bg, bg, bg, rail, rail },
      title = { bg },
      footer = footer(opts, layout.width, #matches > 0, vim.trim(text) == ""),
      footer_pos = "left",
      zindex = 72,
    }
    if not win then
      win = api.nvim_open_win(buf, true, cfg)
      ui.style(win)
      vim.wo[win].signcolumn = "yes:1"
      vim.wo[win].wrap = true
      vim.wo[win].linebreak = false
      vim.wo[win].showbreak = "NONE"
    else
      cfg.style = nil -- reapplying "minimal" resets the left padding
      api.nvim_win_set_config(win, cfg)
      -- A newline can scroll the old one-row input before TextChangedI
      -- expands it. Reveal the earlier lines again when they fit.
      if #lines <= layout.height then
        api.nvim_win_call(win, function() vim.fn.winrestview({ topline = 1, skipcol = 0 }) end)
      end
    end
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    if text == "" then
      local hint = ui.fit(placeholders[opts.kind], layout.width - 4)
      api.nvim_buf_set_extmark(
        buf,
        ns,
        0,
        0,
        { virt_text = { { " " .. hint, "QuillPlaceholder" } }, virt_text_pos = "overlay" }
      )
    end
    if layout.menu_rows == 0 then
      ui.close(menu)
      menu = nil
      return
    end
    local menu_cfg = {
      relative = "win",
      win = opts.win,
      row = layout.menu_row,
      col = layout.col,
      width = layout.width + 2,
      height = layout.menu_rows,
      style = "minimal",
      border = "none",
      zindex = 71,
      focusable = false,
    }
    if menu and api.nvim_win_is_valid(menu) then
      api.nvim_win_set_config(menu, menu_cfg)
    else
      menu_buf = ui.buffer(opts.source)
      menu = api.nvim_open_win(menu_buf, false, menu_cfg)
      ui.style(menu)
    end
    ui.write(menu_buf, menu_rows(opts, matches, active, layout))
  end
  draw()

  local function close(text, external)
    if closed then return end
    closed = true
    api.nvim_del_augroup_by_id(group)
    if api.nvim_get_current_win() == win then vim.cmd.stopinsert() end
    if api.nvim_buf_is_loaded(opts.source) then api.nvim_buf_clear_namespace(opts.source, ns, 0, -1) end
    ui.close(menu)
    if not external then ui.close(win) end
    if text then
      opts.on_submit(text)
    else
      opts.on_cancel()
    end
  end
  local function cancel() close(nil) end
  local function submit()
    local text = vim.trim(content())
    if text == "" then return end
    local matches = actions.matches(opts.prompts, text)
    if #matches > 0 then text = "/" .. (matches[active] or matches[1]) end
    close(text)
  end

  local function navigate(step, history)
    local text = content()
    local matches = actions.matches(opts.prompts, text)
    if #matches > 0 and (history_index == 0 or not history) then
      history_index = 0
      if previous ~= text then
        previous, active = text, 1
      end
      active = (active - 1 + step) % #matches + 1
    elseif history then
      if history_index == 0 then draft = text end
      history_index = math.max(0, math.min(#opts.history, history_index - step))
      set_text(opts.history[history_index] or draft)
    elseif text == "" then
      set_text("/")
    end
    draw()
  end
  local function map(lhs, fn) vim.keymap.set({ "i", "n" }, lhs, fn, { buffer = buf, nowait = true, silent = true }) end
  map("<CR>", submit)
  map("<Esc>", cancel)
  map("<C-c>", cancel)
  map("<Tab>", function() navigate(1, false) end)
  map("<S-Tab>", function() navigate(-1, false) end)
  for _, lhs in ipairs({ "<Up>", "<C-p>" }) do
    map(lhs, function() navigate(-1, true) end)
  end
  for _, lhs in ipairs({ "<Down>", "<C-n>" }) do
    map(lhs, function() navigate(1, true) end)
  end
  vim.keymap.set("i", "<C-j>", "<CR>", { buffer = buf })
  vim.keymap.set("i", "<S-CR>", "<CR>", { buffer = buf })
  vim.keymap.set("n", "q", cancel, { buffer = buf })
  api.nvim_create_autocmd(
    { "TextChanged", "TextChangedI", "TextChangedP" },
    { group = group, buffer = buf, callback = draw }
  )
  api.nvim_create_autocmd({ "VimResized", "WinResized" }, { group = group, callback = draw })
  api.nvim_create_autocmd(
    "WinClosed",
    { group = group, pattern = tostring(win), callback = function() close(nil, true) end }
  )
  api.nvim_create_autocmd("WinLeave", { group = group, buffer = buf, callback = function() vim.schedule(cancel) end })
  vim.cmd.startinsert()
  return cancel
end

return M
