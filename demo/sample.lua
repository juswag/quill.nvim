local M = {}

function M.port(raw)
  local n = tonumber(raw)
  if not n then
    return nil
  end
  return n
end

function M.address(host, port)
  return host .. ":" .. port
end

return M
