-- 阶段2 bug-fix: custom/sync in-place update left matched=0.
-- Root cause: update_session's custom/sync branch did matcher:add_items()
-- (which synchronously scores into _matched against the current pattern),
-- then step-7 matcher:run(pat) RESET _matched={} and deferred to an async
-- task that never completes synchronously (and under _test_no_wait the event
-- loop is not pumped) — wiping the just-scored matches. Net: matched=0.
--
-- Fix: initialize the matcher pattern over the EMPTY all-items set first
-- (run(pat) fast-path, total==0 → synchronous), THEN add_items so scoring
-- lands against the preserved prompt without the async wipe. Mirrors the
-- build path (which never re-runs after add_items).
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_bugfix_inplace_custom_spec.lua')" -c "qa!"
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

-- ─── custom → custom in-place: matched reflects NEW items ────────────────
local P = reload()
P.open("custom", { items = { { text = "a" }, { text = "b" }, { text = "c" } }, _test_no_wait = true })
local s = P._session
check("precondition: 3 matched after build", #(s.matcher:get_matched() or {}) == 3,
  "got " .. tostring(#(s.matcher:get_matched() or {})))
P.update_session("custom", { items = { { text = "x" }, { text = "y" } }, _test_no_wait = true })
check("matcher matched == 2 after custom in-place update",
  #(P._session.matcher:get_matched() or {}) == 2,
  "got " .. tostring(#(P._session.matcher:get_matched() or {})))
check("ui.matched == 2 after custom in-place update",
  #(P._session.ui.matched or {}) == 2,
  "got " .. tostring(#(P._session.ui.matched or {})))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── preserved prompt still filters the new items ────────────────────────
-- NB: avoid vim.wait between set_pattern and update_session — under headless
-- a spurious WinClosed during the wait tears the float down and the next
-- update rebuilds fresh (prompt lost), masking the assertion. set_pattern is
-- synchronous on the input buffer; read get_pattern right before update.
P = reload()
P.open("custom", { items = { { text = "alpha" }, { text = "beta" } }, _test_no_wait = true })
local s2 = P._session
s2.ui:set_pattern("be")
check("precondition: prompt set to 'be'", s2.ui:get_pattern() == "be",
  "got " .. tostring(s2.ui:get_pattern()))
-- In-place swap to items where exactly one matches 'be'. The preserved prompt
-- must filter the NEW items down to "bee" only.
P.update_session("custom", { items = { { text = "bee" }, { text = "cat" }, { text = "dog" } },
                             _test_no_wait = true })
check("preserved prompt 'be' applied to new items (1 match: bee)",
  #(P._session.matcher:get_matched() or {}) == 1,
  "got " .. tostring(#(P._session.matcher:get_matched() or {})))
check("the single match is 'bee'",
  (P._session.matcher:get_matched()[1] or {}).item
    and P._session.matcher:get_matched()[1].item.text == "bee",
  "wrong match")
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── sync source (recent) in-place keeps matched populated ───────────────
P = reload()
P.open("custom", { items = { { text = "seed" } }, _test_no_wait = true })
P.update_session("custom", { items = { { text = "one" }, { text = "two" }, { text = "three" } },
                             _test_no_wait = true })
check("custom in-place repeated swap keeps matched",
  #(P._session.matcher:get_matched() or {}) == 3,
  "got " .. tostring(#(P._session.matcher:get_matched() or {})))
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
