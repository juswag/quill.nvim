-- One request owns a snapshot of the review it was made from. Streaming
-- partial results never become the base for the next chunk or for a retry.
local context = require("quill.context")
local hunks = require("quill.hunks")
local M = {}

local function decode(text, complete, markdown, keep_break)
  if text:find("%z") then return nil, "the provider returned binary data" end
  local lines = vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })
  local trailing = lines[#lines] == ""
  if not complete or trailing then table.remove(lines) end
  local fenced = not markdown and lines[1] and lines[1]:match("^%s*```[^%s`]*%s*$")
  if fenced then
    table.remove(lines, 1)
    if lines[#lines] and lines[#lines]:match("^%s*```%s*$") then
      table.remove(lines)
    elseif complete then
      return nil, "incomplete code block from the provider"
    end
  end
  if complete and not table.concat(lines, "\n"):match("%S") then return nil, "the provider returned an empty edit" end
  if #lines == 1 and vim.trim(lines[1]) == "<quill-delete/>" then return {} end
  -- For a character selection through a newline, that final break separates
  -- the replacement from the unselected text at the start of the next row.
  if complete and keep_break and trailing and not fenced then lines[#lines + 1] = "" end
  return lines
end

local function region(s, h)
  local first = hunks.first_line(h)
  local row = s.range[1] + first - 1
  local selection = hunks.added_lines(h, s.proposed)
  local prefix, suffix = "", ""
  if h.b_count == 0 then
    -- A deletion has no proposed text. Let the model revise the old lines.
    selection = vim.list_slice(s.original, first, first + h.a_count - 1)
  elseif s.target.start_col then
    prefix = h.b_start == 1 and s.target.prefix or ""
    suffix = h.b_start + h.b_count - 1 == #s.proposed and s.target.suffix or ""
    selection[1] = selection[1]:sub(#prefix + 1)
    selection[#selection] = selection[#selection]:sub(1, #selection[#selection] - #suffix)
  end
  return { row, row + h.a_count - 1 }, {
    selection = selection,
    prefix = prefix,
    suffix = suffix,
    start_col = (prefix ~= "" or suffix ~= "") and 0 or nil,
    wrap = s.target.wrap,
  }
end

function M.new(s, instruction, kind)
  local refine = kind == "refine"
  local range, target = s.range, s.target
  local history = refine and {} or vim.deepcopy(s.history)
  if refine then
    range, target = region(s, s.hunks[s.current])
  end
  history[#history + 1] = { instruction = instruction }
  local req = context.request({
    bufnr = s.bufnr,
    range = range,
    target = target,
    history = history,
    mode = refine and "refine" or s.mode,
  }, s.config)
  local prior, index = s.proposed, s.current
  local previous = s.hunks
  local markdown = vim.bo[s.bufnr].filetype == "markdown" and (target.selection[1] or ""):match("^%s*```")
  local keep_break = target.start_col and #target.selection > 1 and target.selection[#target.selection] == ""
  local function update(text, complete)
    local lines, err = decode(text, complete, markdown, keep_break)
    if not lines then return nil, err end
    local proposed, changes
    if refine then
      proposed, changes = hunks.refine(s.original, prior, previous, index, target:wrap(lines))
    else
      if target.indent and target.indent ~= "" and lines[1] and not lines[1]:match("^%s") then
        for i, line in ipairs(lines) do
          if line ~= "" then lines[i] = target.indent .. line end
        end
      end
      proposed = target:wrap(lines)
      changes = hunks.reconcile(s.original, prior, previous, proposed)
    end
    if complete then
      if refine then
        local replacement, reason = s.target:unwrap(proposed)
        if not replacement then return nil, reason end
        s.history[#s.history].output = #replacement == 0 and "<quill-delete/>" or table.concat(replacement, "\n")
      else
        history[#history].output = text
        s.history = history
      end
    end
    return proposed, changes
  end
  return req, update
end

return M
