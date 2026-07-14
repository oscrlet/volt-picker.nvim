-- Regression: in-place layer transitions must honor the router snapshot's
-- query half. Forward/back nav sends snapshot.prompt = "" to clear the search
-- box; before the fix, update_session ignored it (only build_session applied
-- the snapshot), so the new layer kept the previous layer's typed text and
-- filtered the new content by a stale query.
--
-- Run: nvim --headless -c "lua dofile('tests/picker/clear_prompt_inplace_spec.lua')" -c "qa!"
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

local function reuse(P, opts)
  opts._test_no_wait = true
  P.apply(P.active_view_id(), "custom", opts, nil, { container = "reuse" })
end

local P = reload()
P.open("custom", { items = { { text = "aa" }, { text = "ab" }, { text = "bb" } },
  _test_no_wait = true })
P._session.ui:set_pattern("aa")
check("precondition: input holds the typed query", P._session.ui:get_pattern() == "aa",
  "got '" .. tostring(P._session.ui:get_pattern()) .. "'")

-- forward/back nav: snapshot.prompt = "" must clear the box.
reuse(P, { items = { { text = "x" }, { text = "y" } }, snapshot = { prompt = "" } })
check("in-place nav with cleared snapshot clears the input",
  P._session.ui:get_pattern() == "",
  "got '" .. tostring(P._session.ui:get_pattern()) .. "'")

-- a non-empty snapshot seeds the box (e.g. a deliberate pre-fill).
P._session.ui:set_pattern("zzz")
reuse(P, { items = { { text = "bar" }, { text = "baz" } }, snapshot = { prompt = "bar" } })
check("snapshot with a non-empty prompt seeds the input",
  P._session.ui:get_pattern() == "bar",
  "got '" .. tostring(P._session.ui:get_pattern()) .. "'")

-- nil snapshot = pure in-place re-dispatch → preserve the current query.
P._session.ui:set_pattern("keep")
reuse(P, { items = { { text = "m" }, { text = "n" } } })
check("nil snapshot preserves the current input (pure re-dispatch)",
  P._session.ui:get_pattern() == "keep",
  "got '" .. tostring(P._session.ui:get_pattern()) .. "'")

if P._session and P._session.teardown then pcall(P._session.teardown) end
io.write(("%d/%d PASS\n"):format(pass, pass + fail))
