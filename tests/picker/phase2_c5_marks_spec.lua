-- 阶段2 C5: marks 属 state — 跨 query 保留、跨 source/nav 清空 (RB-13, C-P10).
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_c5_marks_spec.lua')" -c "qa!"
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
local function nmarks(s) return #(s.ui:get_marked() or {}) end

-- ─── marks SURVIVE a query change (same source, in-place) ────────────────
local P = reload()
P.open("custom",
  { items = { { text = "alpha" }, { text = "beta" }, { text = "gamma" } }, _test_no_wait = true })
local s = P._session
s.ui:set_selected(1); s.ui:toggle_mark()       -- mark alpha
s.ui:set_selected(2); s.ui:toggle_mark()       -- mark beta
check("precondition: 2 marks", nmarks(s) == 2, "got " .. tostring(nmarks(s)))
-- A pure query change (re-dispatch same source via update_session keeps marks).
s.ui:set_pattern("a")
check("RB-13: marks SURVIVE query change", nmarks(P._session) == 2,
  "got " .. tostring(nmarks(P._session)))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── marks CLEAR across a source swap (in-place reuse, different source) ──
P = reload()
P.open("files", { dirs = { vim.uv.cwd() } })
local sf = P._session
sf.ui:set_selected(1); sf.ui:toggle_mark()
check("precondition: 1 mark on files", nmarks(sf) >= 1, "got " .. tostring(nmarks(sf)))
P.update_session("buffers", { dirs = { vim.uv.cwd() } })   -- source swap
check("RB-13: marks CLEARED across source swap", nmarks(P._session) == 0,
  "got " .. tostring(nmarks(P._session)))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── marks CLEAR across a live-flip rebuild (cross-nav) ──────────────────
P = reload()
P.open("grep", { dirs = { vim.uv.cwd() }, pattern = "function", _test_no_wait = true })
local sg = P._session
if #(sg.ui.matched or {}) > 0 then
  sg.ui:set_selected(1); sg.ui:toggle_mark()
end
P.update_session("grep", { dirs = { vim.uv.cwd() }, live = true, _test_no_wait = true })
check("RB-13: marks CLEARED across live-flip rebuild", nmarks(P._session) == 0,
  "got " .. tostring(nmarks(P._session)))
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
