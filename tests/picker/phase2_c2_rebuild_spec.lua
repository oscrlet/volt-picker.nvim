-- 阶段2 C2: rebuild reuses windows (RB-02 lever).
-- The live<->standard grep flip previously took teardown+build_session,
-- destroying + recreating the 5 floats. C2 makes it an in-place rebuild on
-- the SAME windows via populate_session (which re-binds on_pattern_change).
-- Forcing function: when a rebuild happens, reused_windows MUST be true.
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_c2_rebuild_spec.lua')" -c "qa!"
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end
local function reload()
  for k in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  return require("volt-picker")
end

-- ─── live grep flip reuses windows (no teardown) ─────────────────────────
local P = reload()
-- Start in non-live grep (explicit pattern) so the first build is standard.
P.open("grep", { dirs = { vim.uv.cwd() }, pattern = "function", _test_no_wait = true })
local v = P._session
check("initial grep view built", v ~= nil, "no session")
local iw, lw, pw = v.ui.input_win, v.ui.list_win, v.ui.preview_win
local mt = v.matcher

-- Flip to live grep (no pattern → auto-live). Pre-C2 this teardown+rebuilt.
P.update_session("grep", { dirs = { vim.uv.cwd() }, live = true, _test_no_wait = true })
local s2 = P._session
check("session still published after live flip", s2 ~= nil, "M._session nil")
check("input_win REUSED across live flip (no teardown)",
  s2 and s2.ui.input_win == iw, ("before=%s after=%s"):format(tostring(iw), tostring(s2 and s2.ui.input_win)))
check("list_win reused across live flip", s2 and s2.ui.list_win == lw, "list_win changed")
check("matcher reused across live flip", s2 and s2.matcher == mt, "matcher changed")
check("windows still valid after live flip",
  s2 and vim.api.nvim_win_is_valid(s2.ui.input_win), "input_win invalid")

-- ─── forcing function: _last_dispatch on a rebuild ───────────────────────
check("_last_dispatch recorded after live flip",
  s2 and type(s2._last_dispatch) == "table", "no _last_dispatch")
check("live flip dispatch mode == rebuild",
  s2 and s2._last_dispatch and s2._last_dispatch.mode == "rebuild",
  "got " .. tostring(s2 and s2._last_dispatch and s2._last_dispatch.mode))
-- RB-02 forcing function: mode=="rebuild" implies reused_windows==true.
check("RB-02: rebuild => reused_windows==true",
  s2 and s2._last_dispatch and s2._last_dispatch.mode == "rebuild"
    and s2._last_dispatch.reused_windows == true,
  "reused_windows=" .. tostring(s2 and s2._last_dispatch and s2._last_dispatch.reused_windows))
check("live flip on_pattern_change re-bound (live handler now active)",
  s2 and type(s2.on_pattern_change) == "function", "no handler")
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── flipping back live->standard also reuses windows ────────────────────
P = reload()
P.open("grep", { dirs = { vim.uv.cwd() }, live = true, _test_no_wait = true })
local lv = P._session
local liw = lv.ui.input_win
P.update_session("grep", { dirs = { vim.uv.cwd() }, pattern = "function", live = false, _test_no_wait = true })
local back = P._session
check("standard<-live flip reuses input_win", back and back.ui.input_win == liw, "window changed")
check("standard<-live flip mode == rebuild",
  back and back._last_dispatch and back._last_dispatch.mode == "rebuild",
  "got " .. tostring(back and back._last_dispatch and back._last_dispatch.mode))
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
