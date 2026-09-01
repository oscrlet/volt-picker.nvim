-- iter BK: FALLBACK_SOURCES — M.open delegates to Snacks.picker for
-- window/state-bound sources rather than building the volt finder path.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then
    pass = pass + 1
    io.write(("PASS  %s\n"):format(name))
  else
    fail = fail + 1
    io.write(("FAIL  %s  -- %s\n"):format(name, detail or ""))
  end
end

local Picker = require("volt-picker")

-- 1. FALLBACK_SOURCES table is exported and contains expected entries.
check("FALLBACK_SOURCES exported",
  type(Picker.FALLBACK_SOURCES) == "table",
  "expected table, got " .. type(Picker.FALLBACK_SOURCES))
check("explorer in FALLBACK_SOURCES",
  Picker.FALLBACK_SOURCES["explorer"] == true, "missing")
check("lsp_config NOT in FALLBACK_SOURCES (works via volt + ctx.picker.main)",
  Picker.FALLBACK_SOURCES["lsp_config"] == nil, "should be off fallback")
check("workspace_explorer NOT in FALLBACK_SOURCES (works via nav)",
  Picker.FALLBACK_SOURCES["workspace_explorer"] == nil, "should be off fallback")

-- 2. M.open("explorer") calls Snacks.picker instead of the volt finder.
--    Stub _G.Snacks.picker to record calls, then verify it was invoked.
local snacks_calls = {}
local orig_snacks = _G.Snacks

_G.Snacks = {
  picker = function(source, sp_opts)
    snacks_calls[#snacks_calls + 1] = { source = source, opts = sp_opts }
    return { source = source, closed = false }
  end,
}

local handle = Picker.open("explorer", { cwd = "/tmp" })

-- Restore global.
_G.Snacks = orig_snacks

check("M.open('explorer') returns the concrete Snacks session",
  type(handle) == "table" and handle.source == "explorer",
  "expected Snacks handle, got " .. type(handle))
check("Snacks.picker was called once",
  #snacks_calls == 1,
  "call count = " .. tostring(#snacks_calls))
if #snacks_calls >= 1 then
  check("Snacks.picker called with source='explorer'",
    snacks_calls[1].source == "explorer",
    "source = " .. tostring(snacks_calls[1].source))
  check("cwd forwarded to Snacks.picker",
    snacks_calls[1].opts and snacks_calls[1].opts.cwd == "/tmp",
    "cwd = " .. tostring(snacks_calls[1].opts and snacks_calls[1].opts.cwd))
else
  -- placeholder failures so counts are predictable
  check("Snacks.picker called with source='explorer'", false, "no calls recorded")
  check("cwd forwarded to Snacks.picker", false, "no calls recorded")
end

-- 3. M.open for a non-fallback source still goes through the volt path
--    (returns a handle). "files" uses the real snacks files source internally
--    so we keep _G.Snacks intact for this call; just verify the handle is
--    non-nil (volt path) rather than nil (fallback path).
do
  local ok_h, files_handle = pcall(Picker.open, "files", {
    cwd = vim.fn.expand("~/.config/nvim"),
    preview = false,
  })
  check("M.open('files') returns a volt handle (not nil)",
    ok_h and files_handle ~= nil,
    ok_h and "got nil" or tostring(files_handle))
  if ok_h and files_handle then
    pcall(function() files_handle.teardown() end)
  end
end

-- 4. Transitioning from a live Volt view is an explicit container handoff:
--    the old view closes as `replaced` and the Snacks session is returned.
do
  local close_reason
  local volt = Picker.open("files", {
    cwd = vim.fn.expand("~/.config/nvim"),
    preview = false,
    on_close = function(reason) close_reason = reason end,
  })
  local saved = _G.Snacks
  local snack = { source = "explorer", closed = false }
  _G.Snacks = {
    picker = function() return snack end,
  }
  local fallback = Picker.open("explorer", { cwd = "/tmp" })
  vim.wait(100, function() return close_reason ~= nil end)
  _G.Snacks = saved

  check("fallback handoff returns the Snacks session",
    fallback == snack, "wrong session")
  check("fallback handoff closes the Volt view as replaced",
    close_reason == "replaced", "reason=" .. tostring(close_reason))
  check("fallback handoff clears Volt's internal active View",
    not Picker.is_alive() and Picker.active_view() == nil,
    "Volt View still alive")
  if volt and volt.teardown then pcall(volt.teardown) end
end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
