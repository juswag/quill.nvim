-- Local checks only. Never start a model, read a token file, or print a key.
local M = {}
local health = vim.health

local function executable(name)
  if vim.fn.executable(name) == 1 then
    health.ok(name .. " found")
  else
    health.error(name .. " is missing from Neovim's PATH")
  end
end

function M.check()
  local config = require("quill").config
  health.start("Quill")
  if vim.fn.has("nvim-0.10") == 1 then
    health.ok("Neovim supports inline editing")
  else
    health.error("Quill requires Neovim 0.10 or newer")
  end
  if config.mapping then
    for mode, label in pairs({ n = "Normal", x = "Visual" }) do
      local map = vim.fn.maparg(config.mapping, mode, false, true)
      if map.callback == (mode == "n" and require("quill").edit or require("quill").visual) then
        health.ok(label .. " mapping " .. config.mapping)
      else
        health.warn(label .. " mapping " .. config.mapping .. " unavailable. Set mapping or use :Quill.")
      end
    end
  else
    health.info("Launch mapping disabled. Use :Quill or :QuillGenerate.")
  end
  local name = config.provider
  local opts = config.providers[name] or {}
  local format = opts.format or name
  health.start("Provider · " .. name)
  if format == "codex" or format == "claude_code" then
    executable(opts.cmd or (format == "codex" and "codex" or "claude"))
    health.info("Sign-in is checked when you request an edit.")
  elseif format == "mock" then
    health.info("Offline mock responses enabled. Use :QuillProvider to switch.")
  elseif format == "copilot" then
    executable("curl")
    health.info("Requires a local copilot.vim or copilot.lua sign-in.")
  elseif format == "openai" or format == "anthropic" then
    executable("curl")
    local http = require("quill.providers.http")
    local defaults = http.formats[format].defaults
    local key, err = http.credentials(format, opts)
    if err then
      health.error(err)
    elseif key == false then
      health.info("Keyless endpoint configured")
    else
      health.ok("API key configured")
    end
    health.info("Model · " .. (opts.model or defaults.model))
  else
    health.error("Unknown provider format " .. format .. ". See :help quill-providers.")
  end
end

return M
