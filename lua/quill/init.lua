local api = vim.api
local actions = require("quill.actions")
local context = require("quill.context")
local Session = require("quill.session")
local Target = require("quill.target")

local defaults = {
  provider = "openai",
  providers = { mock = {}, openai = {}, anthropic = {}, codex = {}, claude_code = {}, copilot = {} },
  prompts = actions.defaults,
  context_lines = 20,
  max_output_bytes = 1024 * 1024,
  mapping = "<leader>k",
  keys = {
    accept = "a",
    reject = "r",
    accept_all = "A",
    reject_all = "R",
    next = "]h",
    prev = "[h",
    followup = "f",
    refine = "F",
    undo = "u",
    preview = "p",
    help = "?",
    cancel = { "q", "<Esc>" },
  },
}
local M = { config = vim.deepcopy(defaults) }
local sessions, recent, mappings = {}, {}, {}
local setup_version = 0

local function warn(message) vim.notify("quill: " .. message, vim.log.levels.WARN) end

local function memory(buf)
  if not recent[buf] then
    recent[buf] = { prompts = {} }
    api.nvim_create_autocmd("BufWipeout", {
      buffer = buf,
      once = true,
      callback = function() recent[buf] = nil end,
    })
  end
  return recent[buf]
end

local function remember(buf, text)
  local prompts = memory(buf).prompts
  for i, previous in ipairs(prompts) do
    if previous == text then
      table.remove(prompts, i)
      break
    end
  end
  table.insert(prompts, 1, text)
  prompts[21] = nil
end

function M.get_session(buf)
  buf = (not buf or buf == 0) and api.nvim_get_current_buf() or buf
  return sessions[buf] or (api.nvim_buf_is_valid(buf) and sessions[vim.b[buf].quill_source] or nil)
end

--- Edit 1-based inclusive rows. Byte columns, when present, are [start_col, end_col).
function M.start(line1, line2, opts)
  opts = opts or {}
  local buf = api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" then return warn("open an editable file first") end
  if sessions[buf] then sessions[buf]:close() end
  local target, reason = Target.new(buf, line1, line2, opts)
  if not target then return warn(reason) end
  local mode = opts.mode or "edit"
  if mode == "generate" then
    target.selection = {}
    if not target.start_col then target.indent = target.original[1]:match("^%s*") end
  end
  local mem = memory(buf)
  mem.failed = nil
  local version = setup_version
  local s = Session.new({
    bufnr = buf,
    win = api.nvim_get_current_win(),
    target = target,
    config = M.config,
    provider = opts.provider or M.config.provider,
    mode = mode,
    recent = mem.prompts,
    on_success = function(session)
      local task = session.task
      remember(buf, task.text)
      if task.kind ~= "followup" and task.kind ~= "refine" then mem.last = { text = task.text, mode = session.mode } end
    end,
    on_close = function(session)
      sessions[buf] = nil
      if session.failed and #session.history == 0 and api.nvim_buf_is_loaded(buf) then
        remember(buf, session.failed.text)
        mem.failed = {
          first = session.range[1] + 1,
          last = session.range[2] + 1,
          tick = session.failed.tick,
          version = version,
          opts = {
            start_col = target.start_col,
            end_col = target.end_col,
            mode = mode,
            instruction = session.failed.text,
            provider = session.provider,
          },
        }
      end
    end,
  })
  sessions[buf] = s
  local ok, err = pcall(function()
    s:attach()
    s:prompt(mode, opts.instruction)
  end)
  if not ok then
    s:close()
    return warn(tostring(err))
  end
  return s
end

function M.visual()
  local bounds, err = Target.visual()
  if not bounds then return warn(err) end
  vim.cmd("normal! \27")
  return M.start(bounds.line1, bounds.line2, bounds)
end

function M.generate(instruction)
  local row, col = unpack(api.nvim_win_get_cursor(0))
  local opts = { instruction = instruction, mode = "generate" }
  if api.nvim_get_current_line():match("%S") then
    opts.start_col, opts.end_col = col, col
  end
  return M.start(row, row, opts)
end

function M.edit()
  local s = M.get_session()
  if s then return M.followup() end
  if not api.nvim_get_current_line():match("%S") then return M.generate() end
  local row = api.nvim_win_get_cursor(0)[1]
  return M.start(row, row)
end

function M.suggest(first, last)
  if not first then
    first, last = actions.scope()
  end
  if not first then return warn("place the cursor on code or select a range to suggest an edit") end
  return M.start(first, last, { instruction = M.config.prompts.suggest or actions.defaults.suggest })
end

function M.fix(first, last)
  if not first then
    first, last = context.diagnostic_range()
  end
  if not first then return warn("no diagnostic at the cursor. Select lines or use /fix in the prompt.") end
  return M.start(first, last, { instruction = M.config.prompts.fix or actions.defaults.fix })
end

function M.repeat_edit(first, last)
  local previous = memory(api.nvim_get_current_buf()).last
  if not previous then return warn("no previous instruction in this buffer") end
  if previous.mode == "generate" and not first then return M.generate(previous.text) end
  local row = api.nvim_win_get_cursor(0)[1]
  return M.start(first or row, last or first or row, { instruction = previous.text })
end

function M.retry()
  local s = M.get_session()
  if s then
    if s.phase == "reviewing" and s.failed then
      if s.failed.kind == "refine" and s.hunks[s.failed.index].status ~= "pending" then
        return warn("this change has already been reviewed")
      end
      s.current = s.failed.index
      return s:request(s.failed)
    end
    return warn("no failed request to retry")
  end
  local attempt = memory(api.nvim_get_current_buf()).failed
  if not attempt then return warn("no failed request to retry") end
  -- Re-running setup can point the same provider name at a different server.
  if attempt.version ~= setup_version then
    return warn("configuration changed. Select the code again and press Up to recall your instruction.")
  end
  if attempt.tick ~= api.nvim_buf_get_changedtick(0) then
    return warn("source changed. Select the code again and press Up to recall your instruction.")
  end
  return M.start(attempt.first, attempt.last, attempt.opts)
end

function M.provider(name)
  if not name or name == "" then
    vim.notify("quill: " .. M.config.provider)
    return M.config.provider
  end
  if not M.config.providers[name] then return warn("unknown provider " .. name) end
  M.config.provider = name
  return name
end

local function in_review(fn)
  local s = M.get_session()
  if s and s.phase == "reviewing" then return fn(s) end
end

function M.followup(text)
  in_review(function(s) s:prompt("followup", text) end)
end
function M.refine(text)
  in_review(function(s) s:prompt("refine", text) end)
end
function M.cancel()
  local s = M.get_session()
  if s then s:close() end
end
function M.accept(all)
  in_review(function(s) s:resolve("accepted", all) end)
end
function M.reject(all)
  in_review(function(s) s:resolve("rejected", all) end)
end
function M.next_hunk()
  in_review(function(s) s:move(1) end)
end
function M.prev_hunk()
  in_review(function(s) s:move(-1) end)
end
function M.undo_decision()
  in_review(function(s) s:undo() end)
end

function M.setup(user)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), user or {})
  setup_version = setup_version + 1
  require("quill.render").define_highlights()
  for mode, fn in pairs({ x = M.visual, n = M.edit }) do
    local previous = mappings[mode]
    if previous and vim.fn.maparg(previous, mode, false, true).callback == fn then vim.keymap.del(mode, previous) end
    local lhs = M.config.mapping
    if lhs and vim.fn.maparg(lhs, mode) == "" then
      vim.keymap.set(mode, lhs, fn, { silent = true, desc = "Quill: inline edit" })
      mappings[mode] = lhs
    else
      mappings[mode] = nil
    end
  end
end

return M
