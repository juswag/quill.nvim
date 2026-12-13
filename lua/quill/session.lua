-- A session owns the source anchor, temporary keymaps, open windows and one
-- request at a time. Only resolve() writes code, after the last decision.
local api = vim.api
local actions = require("quill.actions")
local bindings = require("quill.bindings")
local hunks = require("quill.hunks")
local prompt = require("quill.prompt")
local proposal = require("quill.proposal")
local providers = require("quill.providers")
local render = require("quill.render")

local Session = {}
Session.__index = Session

local function notify(message) vim.notify("quill: " .. message, vim.log.levels.WARN) end

local function pending(s, from, step)
  local n = #s.hunks
  for k = 1, n do
    local i = (from - 1 + step * k) % n + 1
    if s.hunks[i].status == "pending" then return i end
  end
end

function Session:stop()
  if self.spinner then
    self.spinner:stop()
    self.spinner:close()
    self.spinner = nil
  end
  if self.job then
    local job = self.job
    self.job = nil
    job.cancel()
  end
end

function Session:close()
  if self.phase == "closed" then return end
  self.phase = "closed"
  api.nvim_del_augroup_by_id(self.group)
  self:stop()
  if self.dismiss then self.dismiss() end
  if self.unmap then self.unmap() end
  render.clear(self.bufnr)
  render.close_status(self)
  self.target:clear()
  self.on_close(self)
end

function Session:check()
  if self.phase == "closed" then return false end
  local first, last = self.target:range()
  if not first or not api.nvim_win_is_valid(self.win) or api.nvim_win_get_buf(self.win) ~= self.bufnr then
    self:close()
    if not first then notify(last) end
    return false
  end
  self.range = { first, last }
  return true
end

function Session:draw(focus)
  if not self:check() then return end
  local h = self.hunks[self.current]
  if h and focus then
    local row = math.min(self.range[1] + hunks.first_line(h), self.range[2] + 1)
    local col = row == self.range[1] + 1 and self.target.start_col or 0
    api.nvim_win_set_cursor(self.win, { row, col })
  end
  local info = vim.fn.getwininfo(self.win)[1]
  self.start_row, self.width, self.textoff = self.range[1], info.width, info.textoff
  local signed = self.signed or false
  render.draw(self, focus)
  -- Adding or removing signs can change the gutter with signcolumn=auto.
  if signed ~= self.signed and vim.wo[self.win].signcolumn:match("^auto") then
    vim.cmd.redraw()
    local textoff = vim.fn.getwininfo(self.win)[1].textoff
    if self.textoff ~= textoff then
      self.textoff = textoff
      render.draw(self, focus)
    end
  end
  if self.phase ~= "prompting" then render.status(self) end
end

function Session:move(step)
  if self.phase ~= "reviewing" then return end
  local next_index = pending(self, self.current, step)
  if next_index then
    self.current = next_index
    self:draw(true)
  end
end

function Session:resolve(status, all)
  if self.phase ~= "reviewing" or not self:check() then return end
  local index = self.current
  for i, h in ipairs(self.hunks) do
    if h.status == "pending" and (all or i == index) then
      self.order = self.order + 1
      h.status, h.order = status, self.order
    end
  end
  local next_index = pending(self, index, 1)
  if not next_index then
    local merged, changed = hunks.merge(self.original, self.proposed, self.hunks)
    local first, err = self.target:apply(merged)
    self:close()
    if not first then return notify(err) end
    render.flash_applied(
      self.bufnr,
      vim.tbl_map(function(c) return { first + c[1] - 1, first + c[2] - 1 } end, changed)
    )
    return
  end
  self.current = next_index
  if status == "accepted" then
    self.flash = index
    vim.defer_fn(function()
      if self.flash == index and self.phase == "reviewing" then
        self.flash = nil
        self:draw()
      end
    end, 260)
  end
  self:draw(true)
end

function Session:undo()
  if self.phase ~= "reviewing" then return end
  local last, order = nil, 0
  for i, h in ipairs(self.hunks) do
    if h.order and h.order > order then
      last, order = i, h.order
    end
  end
  if last then
    self.hunks[last].status, self.hunks[last].order = "pending", nil
    self.current, self.flash = last, nil
    self:draw(true)
  end
end

function Session:abort(err)
  if self.phase ~= "streaming" then return end
  local prior = self.prior
  self.phase = "reviewing"
  self:stop()
  self.proposed, self.hunks, self.current = prior.proposed, prior.hunks, prior.current
  self.prior = nil
  if err then self.failed = self.task end
  if #self.history == 0 then
    self:close()
  else
    self:draw(true)
  end
  if err then notify(err .. "  (:QuillRetry)") end
end

function Session:request(task)
  if not self:check() then return end
  task.tick = api.nvim_buf_get_changedtick(self.bufnr)
  self.prior = { proposed = self.proposed, hunks = self.hunks, current = self.current }
  self.phase, self.task, self.failed, self.flash, self.help = "streaming", task, nil, nil, false
  local opts = self.config.providers[self.provider] or {}
  local stream = providers[opts.format or self.provider]
  if not stream then return self:abort("unknown provider " .. self.provider) end
  local ok, req, parse = pcall(proposal.new, self, task.instruction, task.kind)
  if not ok then return self:abort(tostring(req)) end

  local parts, dirty, size = {}, false, 0
  local stats = { model = opts.model or self.provider, frame = 0, tokens = 0, started = vim.uv.hrtime() }
  self.stats = stats
  local function active() return self.stats == stats and self.phase == "streaming" end
  local function update(complete)
    if not self:check() then return end
    dirty = false
    local text = table.concat(parts)
    local proposed, changes = parse(text, complete)
    if not proposed then return self:abort(changes) end
    self.proposed, self.hunks = proposed, changes
    local start = task.kind == "refine" and self.prior.current or 1
    self.current = pending(self, start - 1, 1) or 1
    if complete then
      self.job, self.phase, self.prior = nil, "reviewing", nil
      self:stop()
      self.on_success(self)
    end
    self:draw(complete)
  end

  self:draw()
  -- Coalesce many deltas into one redraw per tick. CLI providers often send
  -- no deltas until the end, so the busy indicator runs independently.
  self.spinner = vim.uv.new_timer()
  self.spinner:start(
    70,
    70,
    vim.schedule_wrap(function()
      if not active() then return end
      stats.frame = stats.frame + 1
      if dirty then
        update(false)
      else
        render.status(self)
      end
    end)
  )
  local started, job = pcall(stream, req, opts, {
    on_chunk = function(text)
      if not active() then return end
      size = size + #text
      if size > self.config.max_output_bytes then
        return self:abort("edit exceeds max_output_bytes. Try a smaller selection.")
      end
      parts[#parts + 1] = text
      stats.tokens = stats.tokens + 1 -- backwards-compatible chunk count
      if text:find("\n", 1, true) then dirty = true end
    end,
    on_done = function()
      if active() then update(true) end
    end,
    on_error = function(err)
      if active() then self:abort(tostring(err)) end
    end,
  })
  if not started then
    if active() then self:abort(tostring(job)) end
  elseif active() then
    self.job = job
  end
end

function Session:prompt(kind, instruction)
  if not self:check() then return end
  if kind == "refine" then
    local h = self.hunks[self.current]
    if not h or h.status ~= "pending" then return end
  end
  local function submit(text)
    self.dismiss = nil
    if self.phase ~= "prompting" then return end
    self:request({
      kind = kind,
      index = self.current,
      text = text,
      instruction = actions.expand(self.config.prompts, text),
    })
  end
  self.phase, self.help = "prompting", false
  if instruction then return submit(instruction) end
  render.close_status(self)
  if #self.hunks > 0 then self:draw() end
  local first, last = unpack(self.range)
  if kind == "refine" then
    local h = self.hunks[self.current]
    first = math.min(last, first + hunks.first_line(h) - 1)
    last = math.min(last, first + math.max(1, h.a_count) - 1)
  end
  local ok, dismiss = pcall(prompt.open, {
    win = self.win,
    source = self.bufnr,
    row = first,
    end_row = last,
    target = self.target,
    added = self.hunks[self.current] and self.hunks[self.current].b_count or 0,
    kind = kind,
    provider = self.provider,
    prompts = self.config.prompts,
    history = self.recent,
    index = self.current,
    count = #self.hunks,
    on_submit = submit,
    on_cancel = function()
      self.dismiss = nil
      if self.phase ~= "prompting" then return end
      if #self.history == 0 then return self:close() end
      self.phase = "reviewing"
      self:draw()
    end,
  })
  if not ok then
    self:close()
    return notify(tostring(dismiss))
  end
  self.dismiss = dismiss
end

function Session:attach()
  local function review(kind)
    if self.phase == "reviewing" then self:prompt(kind) end
  end
  self.unmap = bindings.install(self.bufnr, self.config.keys, {
    accept = function() self:resolve("accepted", false) end,
    reject = function() self:resolve("rejected", false) end,
    accept_all = function() self:resolve("accepted", true) end,
    reject_all = function() self:resolve("rejected", true) end,
    next = function() self:move(1) end,
    prev = function() self:move(-1) end,
    followup = function() review("followup") end,
    refine = function() review("refine") end,
    undo = function() self:undo() end,
    help = function()
      if self.phase == "reviewing" and pending(self, self.current, 1) then
        self.help = not self.help
        render.status(self)
      end
    end,
    preview = function()
      if self.phase == "reviewing" then render.preview(self) end
    end,
    cancel = function()
      if self.help then
        self.help = false
        render.status(self)
      elseif self.phase == "streaming" then
        self:abort()
      else
        self:close()
      end
    end,
  })
  local function watch(events, opts)
    opts.group = self.group
    api.nvim_create_autocmd(events, opts)
  end
  watch({ "BufUnload", "BufWinLeave" }, { buffer = self.bufnr, callback = function() self:close() end })
  watch("WinClosed", { pattern = tostring(self.win), callback = function() self:close() end })
  watch({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    buffer = self.bufnr,
    callback = function() self:draw() end,
  })
  watch({ "VimResized", "WinResized" }, {
    callback = function()
      if self.phase ~= "prompting" then self:draw() end
    end,
  })
end

function Session.new(opts)
  local s = setmetatable(opts, Session)
  s.phase, s.current, s.order = "prompting", 1, 0
  s.original, s.proposed, s.hunks, s.history = s.target.original, {}, {}, {}
  s.group = api.nvim_create_augroup("quill_session_" .. s.bufnr, { clear = true })
  return s
end

return Session
