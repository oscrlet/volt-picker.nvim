-- E2E: nav transition (dive) reuses the picker session windows.
-- Verifies T1-T8 wired correctly across the router→picker boundary.

local pass, fail = 0, 0
local function check(cond, msg)
  if cond then pass = pass + 1; io.write("  PASS  ", msg, "\n")
  else fail = fail + 1; io.write("  FAIL  ", msg, "\n") end
end
local function report(name)
  io.write(("[%s] %d pass / %d fail\n"):format(name, pass, fail))
end
local function safe_close(P)
  if P and P._session and P._session.teardown then pcall(P._session.teardown) end
end

do
  -- Reset both module trees
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker."
       or k == "router" or k:sub(1, 7) == "router." then
      package.loaded[k] = nil
    end
  end
  local R = require("router")
  -- Configure with volt backend (volt is the in-place target; snacks is unchanged)
  R.setup({
    entry_command   = "RouterE2E",
    entry_keymap    = nil,
    explore_command = "NavE2E",
    backend         = "volt",
  })
  require("router.subtrees").register_all()
  local P = require("volt-picker")

  -- Open the files_explore navigator
  R.explore({ target = "file", mode = "recursive", scope = { vim.uv.cwd() } })

  -- Some allowance for async finder population (files source streams in)
  vim.wait(200, function() return P.is_alive() end)
  check(P.is_alive(), "session alive after R.explore()")

  if not P.is_alive() then
    report("dive transition reuses session")
    return
  end

  local iw_before = P._session.ui.input_win
  local lw_before = P._session.ui.list_win
  local ui_before = P._session.ui

  check(iw_before ~= nil and vim.api.nvim_win_is_valid(iw_before),
    "precondition: input_win valid before dive")
  check(lw_before ~= nil and vim.api.nvim_win_is_valid(lw_before),
    "precondition: list_win valid before dive")

  -- Simulate dive by calling renderer._dive directly. nav.scope is the
  -- current scope; _dive computes the new scope from the item's dir.
  R.ctx.nav = R.ctx.nav or { scope = { vim.uv.cwd() }, mode = "recursive", target = "file" }
  R.ctx.nav.scope  = R.ctx.nav.scope  or { vim.uv.cwd() }
  R.ctx.nav.mode   = R.ctx.nav.mode   or "recursive"
  R.ctx.nav.target = R.ctx.nav.target or "file"
  -- Use a real file path that exists under cwd; pick init.lua itself.
  local item = { file = vim.uv.cwd() .. "/lua/picker/init.lua" }
  require("router.renderer")._dive(item, R)

  vim.wait(200, function() return P.is_alive() end)
  check(P.is_alive(), "session still alive after dive")

  check(P._session.ui == ui_before, "UI object unchanged across dive")
  check(P._session.ui.input_win == iw_before, "input_win unchanged across dive")
  check(P._session.ui.list_win == lw_before, "list_win unchanged across dive")

  safe_close(P)
  report("e2e: dive reuses session windows")
end

if fail > 0 then
  io.stderr:write(("E2E FAILED: %d failures\n"):format(fail))
  os.exit(1)
end
