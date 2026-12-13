local ui = require("quill.ui")
local api = vim.api
local M = {}

local SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

local function key(s, name) return ui.key(s.config.keys, name) end

function M.inline(s, line)
  local left = s.width - s.textoff - vim.fn.strdisplaywidth(line) - 3
  if s.phase ~= "reviewing" or left < 8 then return end
  local chunks = { { (" %d/%d "):format(s.current, #s.hunks), "QuillCounter" } }
  local accept, reject = key(s, "accept"), key(s, "reject")
  if accept and reject then
    s.inline_keys = ui.append(chunks, {
      { " " .. accept, "QuillInlineKey" },
      { " keep ", "QuillInlineLabel" },
      { " " .. reject, "QuillInlineKey" },
      { " skip ", "QuillInlineLabel" },
    }, left)
  end
  if ui.width(chunks) <= left then return chunks end
end

local function tally(s)
  local plus, minus, pending, accepted = 0, 0, 0, 0
  for _, h in ipairs(s.hunks) do
    if h.status ~= "rejected" then
      plus, minus = plus + h.b_count, minus + h.a_count
    end
    if h.status == "pending" then pending = pending + 1 end
    if h.status == "accepted" then accepted = accepted + 1 end
  end
  return plus, minus, pending, accepted
end

local function status(s, width)
  local chunks = { { "┃ ", "QuillTitle" } }
  local function append(values) return ui.append(chunks, values, width) end
  local function hint(name, label) return append(ui.hint(key(s, name), label)) end
  if s.phase == "streaming" then
    local stats = s.stats
    local frame = SPINNER[stats.frame % #SPINNER + 1]
    local verb = s.task.kind == "refine" and "Refining" or "Generating"
    append({ { frame .. " ", "QuillSpinner" }, { verb .. "  ", "QuillStatus" } })
    local room = width - ui.width(chunks) - 10
    if room >= 6 then append({ { ui.fit(stats.model, math.min(30, room - 2)) .. "  ", "QuillMuted" } }) end
    if width >= 54 then
      local seconds = (vim.uv.hrtime() - stats.started) / 1e9
      append({ { ("%.1fs  "):format(seconds), "QuillMuted" } })
    end
    hint("cancel", "stop")
    return { chunks }
  end
  local plus, minus, pending, accepted = tally(s)
  if pending == 0 then
    append({ { accepted > 0 and "Review complete  " or "No changes  ", "QuillStatus" } })
    if accepted > 0 then hint("accept_all", "apply") end
    hint("followup", "revise")
    hint("cancel", "close")
    return { chunks }
  end
  if width >= 50 then
    append({ { "Ready ", "QuillStatus" }, { "+" .. plus, "QuillPlus" }, { " −" .. minus .. "  ", "QuillMinus" } })
  end
  if not s.inline_keys or width < 56 then
    append({ { ("%d/%d  "):format(s.current, #s.hunks), "QuillTitle" } })
    hint("accept", "keep")
    hint("reject", "skip")
  end
  if width >= 52 then hint("refine", "refine") end
  hint("help", "keys")
  if accepted > 0 then append({ { ("✓ %d kept  "):format(accepted), "QuillDone" } }) end
  if #s.hunks > 1 then hint("next", "next") end
  hint("followup", "revise all")
  hint("preview", "preview")
  hint("cancel", "cancel")
  if not s.help then return { chunks } end

  local rows = { { { "┃ Review    ", "QuillTitle" } } }
  ui.append(rows[1], ui.hint(key(s, "help"), "hide keys"), width)
  local line = { { "  " } }
  for _, pair in ipairs({
    { "accept", "keep" },
    { "reject", "skip" },
    { "accept_all", "keep rest" },
    { "reject_all", "skip rest" },
    { "next", "next" },
    { "prev", "previous" },
    { "undo", "undo choice" },
    { "preview", "preview" },
    { "refine", "refine one" },
    { "followup", "revise all" },
    { "cancel", "discard" },
  }) do
    local item = ui.hint(key(s, pair[1]), pair[2])
    if not ui.append(line, item, width) then
      rows[#rows + 1] = line
      line = vim.list_extend({ { "  " } }, item)
    end
  end
  rows[#rows + 1] = line
  return rows
end

function M.draw(s)
  if not api.nvim_win_is_valid(s.win) or api.nvim_win_get_buf(s.win) ~= s.bufnr then return end
  local height, width = api.nvim_win_get_height(s.win), api.nvim_win_get_width(s.win)
  local rows = status(s, width)
  local count = math.min(#rows, math.max(1, height - 1))
  local cursor = api.nvim_win_call(s.win, vim.fn.winline)
  local row = cursor > height - count - 1 and 0 or height - count
  local cfg = {
    relative = "win",
    win = s.win,
    row = row,
    col = 0,
    height = count,
    width = width,
    style = "minimal",
    border = "none",
    focusable = false,
    zindex = 54,
  }
  if not (s.hint_win and api.nvim_win_is_valid(s.hint_win)) then
    s.hint_buf = ui.buffer(s.bufnr)
    s.hint_win = api.nvim_open_win(s.hint_buf, false, cfg)
    ui.style(s.hint_win)
  elseif s.hint_row ~= row or s.hint_height ~= count or s.hint_width ~= width then
    api.nvim_win_set_config(s.hint_win, cfg)
  end
  s.hint_row, s.hint_height, s.hint_width = row, count, width
  ui.write(s.hint_buf, rows)
end

return M
