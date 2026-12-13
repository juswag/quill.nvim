local M = {}

function M.percent(part, whole)
  return part / whole * 100
end

function M.mean(total, count)
  return total / count
end

return M
