-- 阶段2 PC-1.1 (BLOCKER): narrow is a first-class in-place dispatch on the
-- picker side. router._apply_narrow calls
--   picker.apply(view_id, nil, { subset = <items>, from_id = ... }, {prompt=""}, fc)
-- The picker must feed `subset` as the materialized item set (NOT route to an
-- unknown 'nil' source no-op). Two-state lives in the picker; subset is fed
-- like custom inline items. _last_dispatch.reason == "narrow"; marks NOT
-- cleared (narrow is not a source_swap).
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_pc11_narrow_spec.lua')" -c "qa!"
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

-- ─── narrow via apply: subset becomes the matched set ────────────────────
local P = reload()
P.open("custom",
  { items = { { text = "one" }, { text = "two" }, { text = "three" }, { text = "four" } },
    _test_no_wait = true })
local v = P._session
local iw = v.ui.input_win
check("precondition: 4 items", #(v.ui.matched or {}) == 4,
  "got " .. tostring(#(v.ui.matched or {})))

-- The post-fuzzy subset router pins (e.g. pick-from-current on 2 rows).
local subset = { { text = "two" }, { text = "three" } }
local rid = P.apply(P.active_view_id(), nil,
  { subset = subset, from_id = "parent_node" },
  { prompt = "" }, { container = "reuse" })

check("narrow keeps same view_id (in-place)", rid == P.active_view_id(), "view id changed")
check("narrow reuses input_win", P._session.ui.input_win == iw, "window changed")
check("narrow is NOT a no-op: matched reflects subset (2)",
  #(P._session.matcher:get_matched() or {}) == 2,
  "got " .. tostring(#(P._session.matcher:get_matched() or {})))
check("narrow matched are the subset items",
  (function()
    local got = {}
    for _, e in ipairs(P._session.matcher:get_matched() or {}) do
      got[(e.item or e).text] = true
    end
    return got["two"] and got["three"] and not got["one"] and not got["four"]
  end)(), "subset items wrong")
check("narrow _last_dispatch.reason == narrow",
  P._session._last_dispatch and P._session._last_dispatch.reason == "narrow",
  "got " .. tostring(P._session._last_dispatch and P._session._last_dispatch.reason))
check("narrow _last_dispatch.mode == in_place",
  P._session._last_dispatch and P._session._last_dispatch.mode == "in_place",
  "got " .. tostring(P._session._last_dispatch and P._session._last_dispatch.mode))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── narrow preserves marks (not a source swap) ──────────────────────────
P = reload()
P.open("custom", { items = { { text = "a" }, { text = "b" }, { text = "c" } }, _test_no_wait = true })
local s = P._session
s.ui:set_selected(1); s.ui:toggle_mark()      -- mark "a"
check("precondition: 1 mark", #(s.ui:get_marked() or {}) == 1,
  "got " .. tostring(#(s.ui:get_marked() or {})))
P.apply(P.active_view_id(), nil,
  { subset = { { text = "a" }, { text = "b" } }, from_id = "p" },
  { prompt = "" }, { container = "reuse" })
check("narrow PRESERVES marks (not source_swap)", #(P._session.ui:get_marked() or {}) == 1,
  "got " .. tostring(#(P._session.ui:get_marked() or {})))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── narrow preserves prompt filter over the subset ──────────────────────
P = reload()
P.open("custom", { items = { { text = "alpha" }, { text = "beta" } }, _test_no_wait = true })
local s3 = P._session
s3.ui:set_pattern("a")    -- preserved prompt
P.apply(P.active_view_id(), nil,
  { subset = { { text = "apple" }, { text = "kiwi" } }, from_id = "p" },
  { query = { pattern = "a" } }, { container = "reuse" })
check("narrow applies preserved prompt to subset (apple matches 'a')",
  #(P._session.matcher:get_matched() or {}) == 1,
  "got " .. tostring(#(P._session.matcher:get_matched() or {})))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── narrow PRESERVES the parent's interactive surface ───────────────────
-- Regression: the narrow branch replaced opts_ref.current wholesale with the
-- router's minimal {subset,from_id} opts, dropping on_action_menu / actions /
-- on_confirm. The action-menu keymap then read a nil on_action_menu and
-- silently no-oped → re-invoking <C-]> after pick-from-current failed.
P = reload()
local menu_calls = 0
P.open("custom", {
  items = { { text = "x" }, { text = "y" }, { text = "z" } },
  _test_no_wait = true,
  on_action_menu_key = "<C-]>",
  on_action_menu = function() menu_calls = menu_calls + 1 end,
  actions = { { key = "<C-x>", desc = "Split", run = function() end } },
})
local s4 = P._session
check("precondition: parent has on_action_menu", type(s4.opts_ref.current.on_action_menu) == "function",
  "no on_action_menu at build")
P.apply(P.active_view_id(), nil,
  { subset = { { text = "x" }, { text = "y" } }, from_id = "p" },
  { prompt = "" }, { container = "reuse" })
check("narrow PRESERVES on_action_menu (re-invoke works)",
  type(P._session.opts_ref.current.on_action_menu) == "function",
  "on_action_menu lost after narrow")
check("narrow PRESERVES on_action_menu_key",
  P._session.opts_ref.current.on_action_menu_key == "<C-]>",
  "on_action_menu_key lost")
check("narrow PRESERVES actions",
  type(P._session.opts_ref.current.actions) == "table" and #P._session.opts_ref.current.actions == 1,
  "actions lost")
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── narrow APPLIES opts.status (breadcrumb pill refresh) ────────────────
-- Regression: the narrow branch never applied opts.status, so the breadcrumb
-- pill stayed on the parent layer (the router-pushed narrow query was
-- invisible in the chrome). Router now passes status; picker applies it.
P = reload()
P.open("custom", { items = { { text = "a" }, { text = "b" } }, _test_no_wait = true })
local s5 = P._session
local applied_status
s5.ui.set_status = function(_, segs) applied_status = segs end   -- spy
P.apply(P.active_view_id(), nil,
  { subset = { { text = "a" } }, from_id = "p",
    status = { left = { "Find Files", "init" }, right = "~/proj" } },
  { prompt = "" }, { container = "reuse" })
check("narrow applies opts.status to the UI", applied_status ~= nil, "set_status not called")
check("narrow status carries the breadcrumb segments incl. query",
  applied_status and applied_status.left and applied_status.left[2] == "init",
  "got " .. vim.inspect(applied_status and applied_status.left))
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
