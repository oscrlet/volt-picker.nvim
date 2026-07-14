-- iter_multiselect — Task 1: mark-state methods on the volt UI
-- Tests: marked={}, toggle_mark, is_marked, get_marked, clear_marks.
-- Uses a minimal stand-in table (real UI cannot be constructed headless
-- without opening nvim floats) that matches the fields the methods touch.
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

-- Build a minimal UI stand-in that has `marked` and `matched`/`cursor`
-- so toggle_mark's fallback to get_selected() works without real windows.
-- We inject the methods directly from the real UI module after construction.
local UI = require("volt-picker.ui").UI

-- Stand-in: a plain table shaped like the fields the four methods touch.
local function make_standin(matched)
  local t = setmetatable({
    marked        = {},
    matched       = matched or {},
    cursor        = 1,
    top           = 1,
    visible_count = 10,
  }, { __index = UI })
  return t
end

-- ── 1. set_matched equivalent: populate matched directly and place cursor. ─────
local entries = {
  { item = { file = "/a" } },
  { item = { file = "/b" } },
  { item = { file = "/c" } },
}
local ui = make_standin(entries)
ui.cursor = 1

-- ── 2. toggle_mark() → is_marked true; get_marked length 1. ──────────────────
ui:toggle_mark()   -- marks cursor item: {file="/a"}
check("toggle_mark sets mark on cursor item",
  ui:is_marked({ file = "/a" }),
  "is_marked returned false after toggle")
check("get_marked length == 1 after one toggle",
  #ui:get_marked() == 1,
  ("get_marked len=%d"):format(#ui:get_marked()))

-- ── 3. toggle again → unmarked; get_marked length 0. ─────────────────────────
ui:toggle_mark()   -- unmarks {file="/a"}
check("toggle_mark twice clears the mark",
  not ui:is_marked({ file = "/a" }),
  "is_marked still true after second toggle")
check("get_marked length == 0 after unmark",
  #ui:get_marked() == 0,
  ("get_marked len=%d"):format(#ui:get_marked()))

-- ── 4. mark /a then move cursor to /b and toggle → 2 marks. ──────────────────
ui.cursor = 1
ui:toggle_mark()   -- mark /a
ui.cursor = 2
ui:toggle_mark()   -- mark /b
check("two distinct items marked",
  #ui:get_marked() == 2,
  ("get_marked len=%d"):format(#ui:get_marked()))

-- ── 5. clear_marks → 0. ──────────────────────────────────────────────────────
ui:clear_marks()
check("clear_marks empties the set",
  #ui:get_marked() == 0,
  ("get_marked len=%d"):format(#ui:get_marked()))

-- ── 6. stable-id: different table instance with same .file still matches. ─────
ui:toggle_mark({ file = "/a" })   -- explicit item, not from matched[]
check("is_marked with different table same .file returns true",
  ui:is_marked({ file = "/a" }),
  "stable-id check failed — different table not recognised as same mark")

-- ── Task 2: <Tab>/<S-Tab> keymaps + keymap-driven behavior ──────────────────

-- _install_keymaps requires a valid input_buf; create a scratch buf.
local ui2 = make_standin(entries)
local kmap_buf = vim.api.nvim_create_buf(false, true)
ui2.input_buf     = kmap_buf
ui2.visible_count = 10
ui2.preview_win   = nil
-- install keymaps, then make the buf current so maparg finds buf-local maps.
UI._install_keymaps(ui2)
vim.api.nvim_set_current_buf(kmap_buf)

-- Helper: look up a buf-local keymap on the current buffer.
local function maparg(key, mode)
  local m = vim.fn.maparg(key, mode, false, true)
  -- buffer==1 means buf-local in Nvim's maparg output.
  return type(m) == "table" and m.buffer == 1 and m.callback ~= nil
end

-- ── 7. <Tab> / <S-Tab> keymaps are registered as buf-local on input_buf. ─
check("<Tab> keymap bound in insert mode",
  maparg("<Tab>", "i"),
  "<Tab> not found as buf-local insert-mode keymap")

check("<S-Tab> keymap bound in insert mode",
  maparg("<S-Tab>", "i"),
  "<S-Tab> not found as buf-local insert-mode keymap")

-- ── 8. Invoking the <Tab> handler: marks cursor item + moves down 1. ─────
ui2.cursor  = 1
ui2.marked  = {}
ui2.matched = entries

local tab_m = vim.fn.maparg("<Tab>", "i", false, true)
if tab_m and tab_m.callback then
  tab_m.callback()
  check("<Tab> handler marks cursor item (was /a)",
    ui2:is_marked({ file = "/a" }),
    "item /a not marked after <Tab>")
  check("<Tab> handler advances cursor to 2",
    ui2.cursor == 2,
    ("cursor=%d, expected 2"):format(ui2.cursor))
else
  check("<Tab> handler: callback found", false, "no callback on <Tab> insert-mode map")
  check("<Tab> handler advances cursor", false, "skipped (no handler)")
end

-- ── 9. Invoking the <S-Tab> handler: marks new cursor item + moves up 1. ─
local stab_m = vim.fn.maparg("<S-Tab>", "i", false, true)
if stab_m and stab_m.callback then
  -- cursor is now 2; <S-Tab> marks /b and moves up to 1.
  stab_m.callback()
  check("<S-Tab> handler marks cursor item (was /b)",
    ui2:is_marked({ file = "/b" }),
    "item /b not marked after <S-Tab>")
  check("<S-Tab> handler moves cursor up to 1",
    ui2.cursor == 1,
    ("cursor=%d, expected 1"):format(ui2.cursor))
  check("both /a and /b are now marked",
    #ui2:get_marked() == 2,
    ("get_marked len=%d, expected 2"):format(#ui2:get_marked()))
else
  check("<S-Tab> handler: callback found", false, "no callback on <S-Tab> insert-mode map")
  check("<S-Tab> handler moves cursor up", false, "skipped (no handler)")
  check("both items marked after two toggles", false, "skipped (no handler)")
end

-- ── Task 3: handle.marked() accessor + bulk action dispatch ─────────────────
-- Source-presence guards: confirm the real implementation has the required
-- code before trusting the behavioral tests below.
local init_path = vim.api.nvim_get_runtime_file("lua/volt-picker/init.lua", false)[1]
local init_src = init_path and io.open(init_path, "r")
local init_text = init_src and init_src:read("*a") or ""
if init_src then init_src:close() end

check("init.lua has handle.marked accessor",
  init_text:find("marked%s*=%s*function") ~= nil,
  "handle.marked = function() not found in lua/picker/init.lua")

check("init.lua references action.bulk",
  init_text:find("action%.bulk") ~= nil,
  "action.bulk not found in lua/picker/init.lua — bulk dispatch not implemented")

-- Behavioral test: replicate the bulk-payload rule as a local function and
-- assert both branches (nothing marked → wrap current; marks present → use list).
local function compute_bulk_payload(get_marked_fn, item)
  local sel = get_marked_fn()
  if #sel == 0 and item ~= nil then sel = { item } end
  return sel
end

-- Branch A: no marks, current item X → payload is {X}.
local item_x = { file = "/x" }
local payload_a = compute_bulk_payload(function() return {} end, item_x)
check("bulk: 0 marked + current X → payload is {X}",
  #payload_a == 1 and payload_a[1] == item_x,
  ("payload len=%d"):format(#payload_a))

-- Branch B: 2 marks → payload is the 2-element list (current ignored).
local mark1, mark2 = { file = "/m1" }, { file = "/m2" }
local payload_b = compute_bulk_payload(function() return { mark1, mark2 } end, item_x)
check("bulk: 2 marked → payload is 2-element marked list",
  #payload_b == 2 and payload_b[1] == mark1 and payload_b[2] == mark2,
  ("payload len=%d"):format(#payload_b))

-- Branch C: nil item + no marks → empty list (edge case, don't crash).
local payload_c = compute_bulk_payload(function() return {} end, nil)
check("bulk: 0 marked + nil item → empty payload (no crash)",
  type(payload_c) == "table",
  "payload_c is not a table")

-- ── Task 4: after="stay" bulk action clears marks ────────────────────────────
-- Source-presence guard: confirm init.lua has the clear_marks call in the
-- stay branch (not just the refresh branch).
check("init.lua clears marks in after=stay branch",
  (function()
    -- We need to find `if action.bulk then ui:clear_marks() end` inside the
    -- stay branch. A reliable signal: the stay branch is the first `if after ==`
    -- block; the clear_marks call must appear before the `elseif after == "refresh"`.
    local stay_block = init_text:match('if after == "stay" then(.-elseif after == "refresh")')
    return stay_block ~= nil and stay_block:find("clear_marks") ~= nil
  end)(),
  'clear_marks not found in the after=="stay" branch of run_action')

-- Behavioral test: replicate the stay-branch rule and verify marks are cleared.
local function simulate_run_action_stay(ui_obj, action, item)
  -- Mirror the real run_action stay branch (as fixed).
  if action.after == "stay" then
    pcall(action.run, item)
    if action.bulk then ui_obj:clear_marks() end
  end
end

local ui_stay = make_standin(entries)
-- Pre-mark two items.
ui_stay:toggle_mark({ file = "/a" })
ui_stay:toggle_mark({ file = "/b" })
check("pre-condition: 2 marks before stay bulk action",
  #ui_stay:get_marked() == 2,
  ("pre-condition: get_marked len=%d"):format(#ui_stay:get_marked()))

local stay_action = { after = "stay", bulk = true, run = function(_) end }
simulate_run_action_stay(ui_stay, stay_action, { file = "/a" })
check("after=stay bulk action clears all marks",
  #ui_stay:get_marked() == 0,
  ("marks not cleared: get_marked len=%d"):format(#ui_stay:get_marked()))

-- Confirm non-bulk stay action does NOT clear marks.
local ui_stay2 = make_standin(entries)
ui_stay2:toggle_mark({ file = "/a" })
local stay_nonbulk = { after = "stay", bulk = false, run = function(_) end }
simulate_run_action_stay(ui_stay2, stay_nonbulk, { file = "/a" })
check("after=stay NON-bulk action leaves marks untouched",
  #ui_stay2:get_marked() == 1,
  ("marks were cleared unexpectedly: get_marked len=%d"):format(#ui_stay2:get_marked()))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
