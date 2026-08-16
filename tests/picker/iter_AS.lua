-- iter AS harness — <C-]> action menu.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")

local stay_fired, refresh_fired, close_fired = 0, 0, 0
local last_item

local h = picker.open("custom", {
  title           = " Parent ",
  items           = { { id = 1, text = "alpha" }, { id = 2, text = "bravo" } },
  format          = function(it) return { { it.text, "PickerFile" } } end,
  action_menu_key = "<C-]>",  -- explicit opt-in (iter AT)
  actions = {
    {
      key = "<C-y>", desc = "stay",
      run = function(item) stay_fired = stay_fired + 1; last_item = item end,
      after = "stay",
    },
    {
      key = "<C-d>", desc = "refresh",
      run = function(item) refresh_fired = refresh_fired + 1; last_item = item end,
      after = "refresh",
    },
    {
      key = "<C-x>", desc = "close",
      run = function(item) close_fired = close_fired + 1; last_item = item end,
      after = "close",
    },
  },
})
assert(h)
vim.wait(300, function() return #h.ui.matched >= 2 end, 10)

-- <C-]> bound on parent's input_buf.
local function maparg(key)
  local m = vim.fn.maparg(key, "i", false, true)
  if not (m and m.callback) then m = vim.fn.maparg(key, "n", false, true) end
  return m
end
local mp = maparg("<C-]>")
check("<C-]> bound on parent input_buf",
  mp and mp.callback and mp.buffer == 1, ("buf=%s"):format(tostring(mp and mp.buffer or "?")))

-- Invoke <C-]> to open action menu.
h.ui:set_selected(2)        -- parent_item = bravo
local parent_input_win = h.ui.input_win
pcall(mp.callback)
vim.wait(200)

-- Locate the action-menu picker via global maparg on its keys. The action
-- menu opens with its own input_buf, and <CR> is bound there. We can't
-- find its handle directly, so feel for the action menu's <CR> map.
local cr = vim.fn.maparg("<CR>", "i", false, true)
check("action menu opens (own input buf with <CR>)",
  cr and cr.callback and cr.buffer == 1 and cr.buffer ~= 0
    and cr.lhs == "<CR>",
  ("cr=%s"):format(vim.inspect(cr or {})))

-- The action menu picker's selected item should be the first action by
-- default. Confirm it → stay action runs against PARENT'S selected item
-- ("bravo"); parent stays alive.
pcall(cr.callback)
vim.wait(300, function() return stay_fired == 1 end, 10)
check("after=stay action fired", stay_fired == 1)
check("action received parent's item, not action item",
  last_item and last_item.text == "bravo",
  ("last=%s"):format(vim.inspect(last_item or {})))
check("parent picker still alive after stay action",
  not h._state.torn_down)
check("parent input_win still valid after stay action",
  api.nvim_win_is_valid(parent_input_win))

-- A standalone picker may move focus into Preview before invoking its native
-- Action Menu (for example through a remapped/public launcher). Closing the
-- transient menu must restore both that physical owner and normal mode.
check("standalone parent can focus Preview before Action Menu", h.focus_preview()
  and api.nvim_get_current_win() == h.ui.preview_win)
local parent_preview_win = h.ui.preview_win
pcall(mp.callback)
vim.wait(200)
local preview_owner_cr = vim.fn.maparg("<CR>", "i", false, true)
pcall(preview_owner_cr.callback)
vim.wait(300, function() return stay_fired == 2 end, 10)
check("native Action Menu restores previous Preview owner",
  h.ui.presentation.focus == "preview"
    and api.nvim_get_current_win() == parent_preview_win,
  vim.inspect({
    current = api.nvim_get_current_win(), input = h.ui.input_win,
    preview = parent_preview_win, semantic = h.ui.presentation.focus,
  }))
check("native Action Menu restores Preview normal mode",
  vim.fn.mode():sub(1, 1) ~= "i", "mode=" .. vim.fn.mode())
h.focus_list()

-- Trigger <C-]> again, this time pick the refresh action by moving down.
pcall(maparg("<C-]>").callback)
vim.wait(200)
-- Action menu is fresh; cursor at row 1 (stay). Move to row 2 (refresh).
local down = vim.fn.maparg("<C-j>", "i", false, true)
check("action menu has list-down map", down and down.callback ~= nil)
pcall(down.callback)
vim.wait(50)
pcall(vim.fn.maparg("<CR>", "i", false, true).callback)
vim.wait(300, function() return refresh_fired == 1 end, 10)
check("after=refresh action fired", refresh_fired == 1)
check("parent still alive after refresh action", not h._state.torn_down)

-- Trigger <C-]> for the third action (close).
pcall(maparg("<C-]>").callback)
vim.wait(200)
local d2 = vim.fn.maparg("<C-j>", "i", false, true)
pcall(d2.callback); vim.wait(20); pcall(d2.callback); vim.wait(50)
pcall(vim.fn.maparg("<CR>", "i", false, true).callback)
vim.wait(300, function() return close_fired == 1 end, 10)
check("after=close action fired", close_fired == 1)
check("parent torn down after close action", h._state.torn_down)

-- iter AU: chip-style hls (own bg ≠ PickerListBg) must be PRESERVED on
-- sel rows so paired fg+bg keeps its contrast. Segmented Chrome status
-- text is now fg-only, so use a dedicated chip fixture with a real bg.
do
  api.nvim_set_hl(0, "PickerTestChip", { fg = "#202020", bg = "#80a0c0" })
  local pj = picker.open("custom", {
    title  = "chip preserve",
    items  = { { text = "x" } },
    format = function(it)
      return {
        { "<C-y>", "PickerTestChip"   },  -- chip with own bg
        { "  ",    "PickerListBg"     },  -- picker fill (swaps to sel)
        { it.text, "PickerFile"       },  -- fg-only (sel_variant)
      }
    end,
  })
  vim.wait(150)
  local segs = pj.ui:_build_item_row(pj.ui.matched[1], true)
  -- seg[1] = rail, seg[2] = chip preserved, seg[3] = fill→PickerSelBg, seg[4] = sel_variant
  check("chip-style hl preserved on sel row (own bg kept) [iter AU]",
    segs[2] and segs[2][2] == "PickerTestChip",
    ("seg2=%s"):format(vim.inspect(segs[2])))
  check("picker-fill hl swapped to PickerSelBg on sel row [iter AU]",
    segs[3] and segs[3][2] == "PickerSelBg",
    ("seg3=%s"):format(vim.inspect(segs[3])))
  check("fg-only hl routed through sel_variant on sel row [iter AU]",
    segs[4] and segs[4][2] == "PickerSel_PickerFile",
    ("seg4=%s"):format(vim.inspect(segs[4])))
  pj.teardown()
end

-- iter AT: omitting action_menu_key must NOT bind <C-a>.
local h2 = picker.open("custom", {
  title = "no menu key",
  items = { { text = "x" } },
  format  = function(it) return { { it.text, "PickerFile" } } end,
  actions = {
    { key = "<C-y>", desc = "stay", run = function() end, after = "stay" },
  },
})
vim.wait(200)
local m_ca = vim.fn.maparg("<C-a>", "i", false, true)
check("no menu key supplied → <C-a> NOT hijacked [iter AT]",
  not (m_ca and m_ca.callback and m_ca.buffer == 1))
h2.teardown()

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
