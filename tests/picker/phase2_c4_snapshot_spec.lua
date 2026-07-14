-- 阶段2 C4: snapshot 拆两半 {state={cursor,top,selected,marks}, query={pattern}}
-- + restore 两半独立策略. RB-12: go_back clears the prompt (query half empty)
-- while the state half (cursor/top) is restorable independently.
--
-- Cross-repo back-compat: router currently sends flat snapshots
-- ({pattern=...} on dive, {prompt=""} on go_back, {cursor_idx=...}); restore
-- must keep honoring those AND the new two-half shape.
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_c4_snapshot_spec.lua')" -c "qa!"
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

-- ─── snapshot() returns the two-half structure ───────────────────────────
local P = reload()
P.open("custom", { items = { { text = "a" }, { text = "b" }, { text = "c" } }, _test_no_wait = true })
local s = P._session
s.ui:set_pattern("b")
s.ui:set_selected(2)
local snap = s.handle.snapshot()
check("snapshot has query half", type(snap.query) == "table", "no query")
check("snapshot has state half", type(snap.state) == "table", "no state")
check("snapshot.query.pattern == 'b'", snap.query and snap.query.pattern == "b",
  "got " .. tostring(snap.query and snap.query.pattern))
check("snapshot.state.cursor present", snap.state and snap.state.cursor ~= nil, "no cursor")
check("snapshot.state.top present", snap.state and snap.state.top ~= nil, "no top")
check("snapshot.state.marks present (table)", snap.state and type(snap.state.marks) == "table",
  "no marks")
-- legacy flat aliases still present (router reads snap.pattern / cursor_idx).
check("snapshot legacy alias pattern", snap.pattern == "b", "got " .. tostring(snap.pattern))
check("snapshot legacy alias cursor_idx", snap.cursor_idx ~= nil, "no cursor_idx")
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── restore: new two-half snapshot applies query + state independently ──
P = reload()
P.open("custom",
  { items = { { text = "alpha" }, { text = "beta" }, { text = "gamma" } },
    snapshot = { query = { pattern = "a" }, state = { cursor = 1, top = 1 } },
    _test_no_wait = true })
check("restore(new) query applied: pattern == 'a'",
  P._session.ui:get_pattern() == "a", "got " .. tostring(P._session.ui:get_pattern()))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── RB-12: go_back clears prompt (empty query half) — legacy {prompt=""} ─
P = reload()
P.open("custom",
  { items = { { text = "alpha" }, { text = "beta" } },
    snapshot = { prompt = "" },   -- router's go_back shape
    _test_no_wait = true })
check("RB-12 legacy {prompt=''} → prompt cleared",
  P._session.ui:get_pattern() == "", "got " .. tostring(P._session.ui:get_pattern()))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── RB-12: new shape with empty query also clears ───────────────────────
P = reload()
P.open("custom",
  { items = { { text = "alpha" } },
    snapshot = { query = { pattern = "" }, state = { cursor = 1 } },
    _test_no_wait = true })
check("RB-12 new {query={pattern=''}} → prompt cleared",
  P._session.ui:get_pattern() == "", "got " .. tostring(P._session.ui:get_pattern()))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── legacy flat {pattern=..} (dive) still restores ──────────────────────
P = reload()
P.open("custom",
  { items = { { text = "needle" }, { text = "hay" } },
    snapshot = { pattern = "need", cursor_idx = 1 },
    _test_no_wait = true })
check("legacy flat {pattern} restores", P._session.ui:get_pattern() == "need",
  "got " .. tostring(P._session.ui:get_pattern()))
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
