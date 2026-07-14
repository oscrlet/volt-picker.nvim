-- 阶段2 C3: _last_dispatch 五元组 {mode, reused_windows, reason}.
-- mode ∈ fresh|in_place|rebuild|subpicker; reason ∈ query_change|source_swap|
-- live_flip|narrow|nav_open. Content-level (in_place vs rebuild) is decided
-- by picker; container-level (fresh/reuse/subpicker) by router's frame_ctx.
-- Hard invariant (RB-02): mode=="rebuild" => reused_windows==true.
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_c3_dispatch_spec.lua')" -c "qa!"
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

-- ─── fresh build records mode="fresh" ────────────────────────────────────
local P = reload()
P.open("custom", { items = { { text = "a" } }, _test_no_wait = true })
local v = P._session
check("fresh build sets _last_dispatch", type(v._last_dispatch) == "table", "no _last_dispatch")
check("fresh build mode == fresh",
  v._last_dispatch and v._last_dispatch.mode == "fresh",
  "got " .. tostring(v._last_dispatch and v._last_dispatch.mode))
check("fresh build reused_windows == false",
  v._last_dispatch and v._last_dispatch.reused_windows == false,
  "got " .. tostring(v._last_dispatch and v._last_dispatch.reused_windows))
check("fresh build reason == nav_open",
  v._last_dispatch and v._last_dispatch.reason == "nav_open",
  "got " .. tostring(v._last_dispatch and v._last_dispatch.reason))

-- ─── in-place source swap records mode="in_place" + source_swap ──────────
P.update_session("buffers", { dirs = { vim.uv.cwd() } })
local s2 = P._session
check("in-place mode == in_place",
  s2._last_dispatch and s2._last_dispatch.mode == "in_place",
  "got " .. tostring(s2._last_dispatch and s2._last_dispatch.mode))
check("in-place reused_windows == true",
  s2._last_dispatch and s2._last_dispatch.reused_windows == true, "not reused")
check("in-place source swap reason == source_swap",
  s2._last_dispatch and s2._last_dispatch.reason == "source_swap",
  "got " .. tostring(s2._last_dispatch and s2._last_dispatch.reason))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── enum validity: mode + reason always in the allowed sets ─────────────
local MODES = { fresh = true, in_place = true, rebuild = true, subpicker = true }
local REASONS = { query_change = true, source_swap = true, live_flip = true,
                  narrow = true, nav_open = true }
P = reload()
P.open("grep", { dirs = { vim.uv.cwd() }, pattern = "function", _test_no_wait = true })
P.update_session("grep", { dirs = { vim.uv.cwd() }, live = true, _test_no_wait = true })
local d = P._session._last_dispatch
check("mode in enum", d and MODES[d.mode] == true, "got " .. tostring(d and d.mode))
check("reason in enum", d and REASONS[d.reason] == true, "got " .. tostring(d and d.reason))
-- RB-02 hard invariant.
check("RB-02 invariant: rebuild => reused_windows",
  not (d and d.mode == "rebuild") or d.reused_windows == true,
  "violated")
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
