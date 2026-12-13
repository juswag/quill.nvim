-- Temporary mappings must restore buffer-local callbacks, expressions and flags.
-- Global mappings need no restoration: the buffer map only shadows them.
local M = {}

function M.install(buf, keys, actions)
  local saved = {}
  for name, callback in pairs(actions) do
    local value = keys[name]
    for _, lhs in ipairs(type(value) == "table" and value or { value }) do
      if lhs and lhs ~= "" then
        local old = vim.fn.maparg(lhs, "n", false, true)
        vim.keymap.set("n", lhs, callback, { buffer = buf, nowait = true, desc = "Quill: " .. name })
        saved[#saved + 1] = { lhs = lhs, callback = callback, prior = old.buffer == 1 and old or nil }
      end
    end
  end
  return function()
    if not vim.api.nvim_buf_is_loaded(buf) then return end
    vim.api.nvim_buf_call(buf, function()
      for i = #saved, 1, -1 do
        local item = saved[i]
        if vim.fn.maparg(item.lhs, "n", false, true).callback == item.callback then
          vim.keymap.del("n", item.lhs, { buffer = buf })
          if item.prior then vim.fn.mapset("n", false, item.prior) end
        end
      end
    end)
  end
end

return M
