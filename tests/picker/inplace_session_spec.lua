-- iter BL (in-place refresh): session singleton + is_alive() probe.
-- Verifies that picker module exposes a nil _session by default and
-- that M.is_alive() returns false when no session is live.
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

-- Force a clean reload so module-level state starts from defaults.
for k, _ in pairs(package.loaded) do
  if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then
    package.loaded[k] = nil
  end
end
local P = require("volt-picker")

check("M._session starts nil",
  P._session == nil,
  "got " .. tostring(P._session))

check("M.is_alive is a function",
  type(P.is_alive) == "function",
  "got " .. type(P.is_alive))

check("M.is_alive() returns false with no session",
  P.is_alive() == false,
  "got " .. tostring(P.is_alive()))

-- Sanity: stub a session with no ui — still not alive.
P._session = {}
check("M.is_alive() false when _session has no .ui",
  P.is_alive() == false,
  "got " .. tostring(P.is_alive()))

-- Stub a session with ui but invalid buf/win — still not alive.
P._session = { ui = { input_buf = 999999, input_win = 999999 } }
check("M.is_alive() false when buf/win invalid",
  P.is_alive() == false,
  "got " .. tostring(P.is_alive()))

-- Positive case: stub session with a real buf + real win → is_alive() = true.
-- Without this, a regression to `return false` would still pass everything above.
local buf = vim.api.nvim_create_buf(false, true)
local win = vim.api.nvim_open_win(buf, false, {
  relative = "editor", row = 0, col = 0, width = 1, height = 1,
  style = "minimal", focusable = false,
})
P._session = { ui = { input_buf = buf, input_win = win } }
check("M.is_alive() true when buf+win both valid",
  P.is_alive() == true,
  "got " .. tostring(P.is_alive()))

vim.api.nvim_win_close(win, true)
vim.api.nvim_buf_delete(buf, { force = true })
check("M.is_alive() false after win+buf destroyed",
  P.is_alive() == false,
  "got " .. tostring(P.is_alive()))

-- Reset for cleanliness.
P._session = nil

-- ─── T5: M.open populates _session; teardown clears it ───────────────────
-- Reset module state so M.open builds fresh from a known state.
for k, _ in pairs(package.loaded) do
  if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then
    package.loaded[k] = nil
  end
end
P = require("volt-picker")
-- M.open with a simple source; _test_no_wait skips the vim.wait blocks.
P.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true })
check("M._session populated after M.open",
  P._session ~= nil,
  "got nil")
check("M.is_alive() true after M.open",
  P.is_alive() == true,
  "got " .. tostring(P.is_alive()))
check("published handle carries the stable View id",
  P._session.handle and P._session.handle.id == P._session.id,
  "handle=" .. tostring(P._session.handle and P._session.handle.id)
    .. " view=" .. tostring(P._session.id))
check("M.is_alive(handle) targets the published View",
  P.is_alive(P._session.handle) == true,
  "got " .. tostring(P.is_alive(P._session.handle)))
check("M.is_alive(stale handle) cannot target the current View",
  P.is_alive({ id = P._session.id + 1 }) == false,
  "stale handle reported alive")
-- Tear down for next test
if P._session and P._session.teardown then pcall(P._session.teardown) end
check("teardown clears M._session",
  P._session == nil,
  "got " .. tostring(P._session))
check("M.is_alive() false after teardown",
  P.is_alive() == false,
  "got " .. tostring(P.is_alive()))

-- A stale Router-owned handle must never destroy a newer standalone View.
P.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true })
local stale = P._session.handle
P.destroy(stale, "abort")
P.open("buffers", { _test_no_wait = true })
local current = P._session.handle
P.destroy(stale, "abort")
check("destroy(stale handle) cannot close the current View",
  P.is_alive(current) == true,
  "current View was destroyed")
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))

-- ─── T6: M.update_session — in-place update preserves UI + prompt ────────
local function report(label)
  io.write(("[%s] %d/%d PASS\n"):format(label, pass, pass + fail))
end

do
  pass, fail = 0, 0
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  local Pm = require("volt-picker")
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true })
  local s = Pm._session
  local iw, lw = s.ui.input_win, s.ui.list_win
  s.ui:set_pattern("hello")
  check("prompt set to hello pre-update",
    s.ui:get_pattern() == "hello",
    "got " .. tostring(s.ui:get_pattern()))
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true,
                     title = "Different Title" })
  check("same UI object across update",
    s.ui == Pm._session.ui,
    "differ")
  check("input_win unchanged",
    iw == Pm._session.ui.input_win,
    "got " .. tostring(Pm._session.ui.input_win) .. " want " .. tostring(iw))
  check("list_win unchanged",
    lw == Pm._session.ui.list_win,
    "got " .. tostring(Pm._session.ui.list_win) .. " want " .. tostring(lw))
  check("prompt preserved across update",
    Pm._session.ui:get_pattern() == "hello",
    "got " .. tostring(Pm._session.ui:get_pattern()))
  check("title swapped",
    Pm._session.ui.title == "Different Title",
    "got " .. tostring(Pm._session.ui.title))
  if Pm._session and Pm._session.teardown then pcall(Pm._session.teardown) end
  report("T6 same UI, prompt preserved, title swapped")
end

do
  pass, fail = 0, 0
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  local Pm = require("volt-picker")
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true })
  local iw = Pm._session.ui.input_win
  Pm.open("buffers", { _test_no_wait = true })
  check("input_win unchanged across source swap",
    iw == Pm._session.ui.input_win,
    "got " .. tostring(Pm._session.ui.input_win) .. " want " .. tostring(iw))
  check("source updated to buffers",
    Pm._session.source == "buffers",
    "got " .. tostring(Pm._session.source))
  if Pm._session and Pm._session.teardown then pcall(Pm._session.teardown) end
  report("T6 source swap stays in-place")
end

-- ─── T7 (closure-staleness): on_confirm closure follows update_session ─────
-- Code-review regression: build_session's on_confirm captured opts.on_confirm
-- directly, so update_session would swap source/opts but the next confirm
-- would still call the ORIGINAL caller's on_confirm. Fix routes through
-- opts_ref.current.on_confirm; this asserts the NEW callback is invoked.
do
  pass, fail = 0, 0
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  local Pm = require("volt-picker")
  local old_called, new_called = 0, 0
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true,
                     on_confirm = function() old_called = old_called + 1 end })
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true,
                     on_confirm = function() new_called = new_called + 1 end })
  check("opts_ref published on _session",
    Pm._session and Pm._session.opts_ref ~= nil,
    "got " .. tostring(Pm._session and Pm._session.opts_ref))
  check("opts_ref.current points at NEW opts",
    Pm._session and Pm._session.opts_ref
      and Pm._session.opts_ref.current == Pm._session.opts,
    "differ")
  -- Fire confirm via the handle's on_confirm (this is the same function
  -- that ui:on_select wired during build).
  if Pm._session and Pm._session.handle and Pm._session.handle.on_confirm then
    Pm._session.handle.on_confirm({ file = "/tmp/x" })
    vim.wait(50, function() return new_called > 0 or old_called > 0 end)
  end
  check("OLD on_confirm not called after update",
    old_called == 0, "old_called=" .. tostring(old_called))
  check("NEW on_confirm called after update",
    new_called == 1, "new_called=" .. tostring(new_called))
  if Pm._session and Pm._session.teardown then pcall(Pm._session.teardown) end
  report("T7 update_session swaps on_confirm closure")
end

-- ─── T7b: on_close closure follows update_session ─────────────────────────
do
  pass, fail = 0, 0
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  local Pm = require("volt-picker")
  local old_close, new_close = 0, 0
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true,
                     on_close = function() old_close = old_close + 1 end })
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true,
                     on_close = function() new_close = new_close + 1 end })
  if Pm._session and Pm._session.teardown then pcall(Pm._session.teardown) end
  -- on_close is scheduled, give it a tick.
  vim.wait(50, function() return new_close > 0 or old_close > 0 end)
  check("OLD on_close not called after update",
    old_close == 0, "old_close=" .. tostring(old_close))
  check("NEW on_close called once",
    new_close == 1, "new_close=" .. tostring(new_close))
  report("T7b update_session swaps on_close closure")
end

-- ─── T8: update_session async path keeps OLD items visible ───────────────
-- The dive flicker was caused by matcher:reset() + set_matched(empty)
-- firing before the first async batch landed. Verify the list stays
-- populated immediately after update_session returns.
do
  pass, fail = 0, 0
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  local P = require("volt-picker")
  P.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true })
  local sess0 = P._session
  -- Wait until first batch lands (matcher has matches AND ui.matched is set)
  vim.wait(500, function()
    return sess0.matcher and #(sess0.matcher:get_matched() or {}) > 0
      and sess0.ui and sess0.ui.matched and #sess0.ui.matched > 0
  end)
  local before_count = #(sess0.ui.matched or {})
  check("precondition: first open has items after wait",
    before_count > 0, "got " .. tostring(before_count))

  -- Trigger update_session (same source, force re-dispatch by passing different title)
  P.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true, title = "Updated" })
  -- IMMEDIATELY after update_session returns (BEFORE async batches),
  -- ui.matched should NOT be empty — should still show OLD items.
  local right_after = sess0.ui.matched
  check("ui.matched NOT empty immediately after update_session (no async flash)",
    right_after and #right_after > 0,
    "got " .. tostring(right_after and #right_after))
  -- Also: matcher state should still be the OLD matches (reset deferred).
  local matcher_right_after = sess0.matcher:get_matched()
  check("matcher still holds OLD matches (reset deferred to first batch)",
    matcher_right_after and #matcher_right_after > 0,
    "got " .. tostring(matcher_right_after and #matcher_right_after))

  -- Wait for new batch and verify list still has items
  vim.wait(500, function() return sess0.state and sess0.state.finder_done end)
  -- Drain scheduled callbacks (set_matched is vim.schedule'd from append_batch)
  vim.wait(50, function() return false end)
  local after_count = #(sess0.ui.matched or {})
  check("list has items after async finder completes",
    after_count > 0, "got " .. tostring(after_count))

  if P._session and P._session.teardown then pcall(P._session.teardown) end
  report("T8 update_session async path: no empty-list flash")
end

-- ─── T9: update_session re-fires opts.on_show ─────────────────────────────
do
  pass, fail = 0, 0
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  local Pm = require("volt-picker")
  local show_calls = 0
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true,
                     on_show = function() show_calls = show_calls + 1 end })
  vim.wait(50, function() return show_calls > 0 end)
  local first_show = show_calls
  Pm.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true,
                     on_show = function() show_calls = show_calls + 1 end })
  vim.wait(50, function() return show_calls > first_show end)
  check("on_show fired again on update_session",
    show_calls > first_show,
    "show_calls=" .. tostring(show_calls) .. " first=" .. tostring(first_show))
  if Pm._session and Pm._session.teardown then pcall(Pm._session.teardown) end
  report("T9 update_session re-fires opts.on_show")
end

-- ─── T7c: handle.refresh re-dispatches against current source/opts ────────
do
  pass, fail = 0, 0
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  local Pm = require("volt-picker")
  -- Open with custom items A.
  local items_a = { { idx = 1, text = "alpha_item" } }
  Pm.open("custom", { items = items_a, _test_no_wait = true,
                      format = function(it) return { { it.text or "", "PickerFile" } } end })
  -- Swap to custom items B via update_session.
  local fetch_count = 0
  local items_b_fn = function()
    fetch_count = fetch_count + 1
    return { { idx = 1, text = "beta_item_" .. fetch_count } }
  end
  Pm.open("custom", { items = items_b_fn, _test_no_wait = true,
                      format = function(it) return { { it.text or "", "PickerFile" } } end })
  local before_refresh = fetch_count
  -- handle.refresh should now re-dispatch against the CURRENT source (custom B),
  -- not the build-time source (custom A). Verify by checking fetch_count grows.
  if Pm._session and Pm._session.handle and Pm._session.handle.refresh then
    pcall(Pm._session.handle.refresh)
  end
  check("handle.refresh re-fetches CURRENT items fn",
    fetch_count > before_refresh,
    "fetch_count=" .. tostring(fetch_count) .. " before=" .. tostring(before_refresh))
  if Pm._session and Pm._session.teardown then pcall(Pm._session.teardown) end
  report("T7c handle.refresh late-binds to current source/opts")
end

-- ─── T10: update_session preview="fn" swap reuses win + sets fn/src ──────
-- Root-cause fix for dive flicker: router.backend.translate converts
-- opts.preview = function → opts.preview = "fn" + opts.preview_fn = function.
-- Pre-fix, UI:reconcile compared "fn" against self.preview_enabled (true) →
-- not equal → off→on branch fires → leaks a new preview_win.
do
  pass, fail = 0, 0
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  local P = require("volt-picker")
  P.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true, preview = true })
  local pw_before = P._session.ui.preview_win
  check("precondition: preview_win exists after initial open",
    pw_before ~= nil and vim.api.nvim_win_is_valid(pw_before),
    "pw_before=" .. tostring(pw_before))

  -- Update with preview="fn" (custom preview fn shape from backend.translate).
  P.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true,
                     preview = "fn", preview_fn = function() end })
  check("update_session with preview='fn' → reuses preview win (no leak)",
    P._session.ui.preview_win == pw_before,
    ("before=%s after=%s"):format(tostring(pw_before), tostring(P._session.ui.preview_win)))
  check("update_session sets preview_fn from opts.preview_fn",
    P._session.ui.preview_fn ~= nil,
    "preview_fn is nil")
  check("update_session sets preview_src to 'fn'",
    P._session.ui.preview_src == "fn",
    "got " .. tostring(P._session.ui.preview_src))

  if P._session and P._session.teardown then pcall(P._session.teardown) end
  report("T10 update_session: preview='fn' swap doesn't leak win + sets fn/src")
end
