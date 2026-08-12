-- The sole compatibility boundary for Snacks picker implementation APIs.
-- Callers depend on these small accessors instead of Snacks's directory layout.
local M = {}

function M.matcher()
  return require("snacks.picker.core.matcher")
end

function M.async()
  return require("snacks.picker.util.async")
end

function M.default_score()
  return M.matcher().DEFAULT_SCORE
end

function M.source(name)
  return require("snacks.picker.source." .. name)
end

function M.sources()
  local ok, value = pcall(require, "snacks.picker.config.sources")
  return ok and value or nil
end

function M.layouts()
  local ok, value = pcall(require, "snacks.picker.config.layouts")
  return ok and value or nil
end

function M.diff()
  local ok, value = pcall(require, "snacks.picker.util.diff")
  return ok and value or nil
end

function M.file_icon(file)
  local ok, snacks = pcall(require, "snacks")
  if not ok or not snacks or not snacks.util or not snacks.util.icon then return nil end
  local called, icon, hl = pcall(snacks.util.icon, file or "", "file")
  if not called or not icon or icon == "" then return nil end
  return icon, hl
end

function M.format()
  return require("volt-picker.adapters.snacks.format")
end

return M
