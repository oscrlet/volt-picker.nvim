-- Regression: narrowing a LIVE source (live grep) must rebind the
-- pattern-change handler to the STANDARD matcher-filter path. The narrowed
-- subset is a materialized static list, so typing has to fuzzy-filter that
-- list — not re-run the parent's live finder. Before the fix, update_session's
-- narrow branch left the live handler bound, so the next keystroke re-grepped
-- the cwd and discarded the picked subset (user-reported: "<leader>fw → pick
-- from current → next layer still greps the current dir string").
--
-- Run: nvim --headless -c "lua dofile('tests/picker/narrow_live_rebind_spec.lua')" -c "qa!"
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

-- Stub the grep finder so a live-grep build/typing never shells out to rg and
-- we can count would-be invocations.
local Finders = require("volt-picker.finders")
local orig_grep = Finders.grep_async
local grep_calls = 0
Finders.grep_async = function(_opts, _on_batch, on_done)
  grep_calls = grep_calls + 1
  if on_done then on_done() end
  return function() end   -- cancel fn
end

local P = reload()
-- A live-grep parent frame (source = grep, live). Empty pattern → no grep yet.
P.open("grep", { live = true, cwd = "/tmp", _test_no_wait = true })
check("precondition: live-grep session is alive", P.is_alive(), "no live view")
grep_calls = 0   -- reset any build-time activity

-- Router pins the post-fuzzy subset (pick-from-current).
local subset = { { text = "alpha_match" }, { text = "beta_other" } }
P.apply(P.active_view_id(), nil,
  { subset = subset, from_id = "search_grep" },
  { prompt = "" }, { container = "reuse" })

check("narrow shows the subset (2 matched)",
  #(P._session.matcher:get_matched() or {}) == 2,
  "got " .. tostring(#(P._session.matcher:get_matched() or {})))
check("narrow cancelled any pending live timer",
  P._session.state.live_timer == nil, "live_timer survived narrow")

-- Simulate typing in the narrowed layer.
grep_calls = 0
P._session.on_pattern_change("alpha")

check("typing after narrow does NOT schedule the live grep timer",
  P._session.state.live_timer == nil,
  "live handler still bound (live_timer was set) → would re-grep cwd")
vim.wait(150, function() return false end)   -- let any debounce escape
check("typing after narrow never calls grep_async",
  grep_calls == 0, "grep_async called " .. grep_calls .. " time(s)")
check("typing fuzzy-filters the subset (alpha_match survives, beta_other drops)",
  (function()
    local got = {}
    for _, e in ipairs(P._session.matcher:get_matched() or {}) do
      got[(e.item or e).text] = true
    end
    return got["alpha_match"] and not got["beta_other"]
  end)(), "subset not filtered as a static list")

if P._session and P._session.teardown then pcall(P._session.teardown) end
Finders.grep_async = orig_grep

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
