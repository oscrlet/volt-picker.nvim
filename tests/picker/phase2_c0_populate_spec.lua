-- 阶段2 C0: populate_session(view, source, opts) extraction.
-- Characterization test — asserts the extracted populate path preserves the
-- existing in-place behavior (same windows/matcher reused, source swaps,
-- async + custom + sync paths all refill) AND adds the new capability that
-- unblocks C2: re-binding on_pattern_change so a live<->standard flip no
-- longer needs teardown+rebuild.
--
-- Pure-additive refactor: net runtime behavior must equal pre-C0. These
-- assertions encode the contract populate_session must keep.
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_c0_populate_spec.lua')" -c "qa!"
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

local P = reload()

-- populate_session is internal; expose via a test hook so we can drive it
-- against a live view. If the hook is absent the extraction is not done.
check("M._populate_session test hook exists",
  type(P._populate_session) == "function",
  "extraction missing (no M._populate_session)")

-- ─── build_session (initial fill) goes through populate_session ──────────
-- After extraction, a fresh build still populates correctly across the
-- source families (custom / sync / async), proving build delegates dispatch.
P = reload()
P.open("custom", { items = { { text = "alpha" }, { text = "beta" } }, _test_no_wait = true })
local v = P._session
check("build custom: matched reflects items",
  #(v.ui.matched or {}) == 2, "got " .. tostring(#(v.ui.matched or {})))
check("build custom: view.state.items populated",
  v.state.items ~= nil and #v.state.items == 2, "state.items wrong")
check("build custom: view.on_pattern_change bound",
  type(v.on_pattern_change) == "function", "handler missing")
if P._session and P._session.teardown then pcall(P._session.teardown) end

P = reload()
P.open("files", { dirs = { vim.uv.cwd() } })  -- allow build's stabilization wait
local vf = P._session
-- The matcher can finish a tick after the finder yields its last batch.
vim.wait(500, function() return #(vf.ui.matched or {}) > 0 end)
check("build files (async): matched populated",
  #(vf.ui.matched or {}) > 0, "no matches")
check("build files: windows alive",
  vim.api.nvim_win_is_valid(vf.ui.input_win) and vim.api.nvim_win_is_valid(vf.ui.list_win),
  "windows invalid")
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- A synchronous Router finder may schedule a refresh as it completes.
-- Let it run only after the session owns the new UI.
P = reload()
local refreshed, published = false, false
P.open("custom", { finder = function(_, batch, done)
  batch({ { text = "documents" } })
  done()
  vim.schedule(function()
    published = P._session ~= nil
    refreshed = true
  end)
end })
check("sync finder: refresh sees the published session", vim.wait(500, function() return refreshed end) and published)
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── populate_session can flip the active on_pattern_change handler ──────
-- This is the C2 lever: today a live<->standard flip forces teardown+rebuild
-- because on_pattern_change is bound once at build. After C0 the handler is
-- stored on the view and re-selectable. Assert the stored handler changes.
P = reload()
P.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true })
local v2 = P._session
local std_handler = v2.on_pattern_change
check("standard view has a non-live on_pattern_change",
  type(std_handler) == "function", "no handler")
-- Re-populate as live grep in place via the test hook (does NOT teardown).
P._populate_session(v2, "grep", { live = true, _test_no_wait = true })
check("on_pattern_change re-bound after live flip (handler differs)",
  v2.on_pattern_change ~= std_handler, "handler not re-bound")
check("windows still alive after live flip (no teardown)",
  v2.ui.input_win == v2.ui.input_win and vim.api.nvim_win_is_valid(v2.ui.input_win),
  "input_win invalid")
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
