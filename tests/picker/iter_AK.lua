-- iter AK harness — Phase-0 router adapter. Fake clipboard node:
--   * opts.items (function)
--   * opts.format custom segs
--   * opts.actions with after = "stay" / "refresh"
--   * opts.on_confirm
--   * opts.preview = "item"  (item.preview.{text,ft})
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")

-- Fake clipboard ring backed by a local table.
local ring = {
  { id = 1, text = "alpha"  },
  { id = 2, text = "bravo"  },
  { id = 3, text = "charlie" },
}
local function build_items()
  local out = {}
  for i, e in ipairs(ring) do
    out[i] = {
      idx     = i,
      ring_id = e.id,
      text    = e.text,
      preview = { text = e.text, ft = "text" },
    }
  end
  return out
end

local confirmed
local function on_confirm(item, close_fn)
  -- iter BL: on_confirm cbs now receive a close_fn. Leaf cbs (this one
  -- being a leaf — no next-node navigation) call it to tear down the
  -- picker. Navigation cbs (router child-select) skip it for in-place.
  if close_fn then close_fn() end
  confirmed = item and item.text or nil
end

local stay_called, refresh_called = 0, 0

local h = picker.open("custom", {
  title  = " Clipboard ",
  items  = build_items,
  -- iter AN: format emits content segs only; picker wraps with lead pad
  -- (non-sel) or rail + sel_variant (sel) automatically.
  format = function(it, _is_sel)
    return { { it.text or "", "PickerFile" } }
  end,
  preview    = "item",
  on_confirm = on_confirm,
  actions = {
    {
      key = "<C-y>", desc = "stay",
      run = function() stay_called = stay_called + 1 end,
      after = "stay",
    },
    {
      key = "<C-d>", desc = "delete + refresh",
      run = function(item)
        refresh_called = refresh_called + 1
        if item and item.ring_id then
          for i, e in ipairs(ring) do
            if e.id == item.ring_id then table.remove(ring, i); break end
          end
        end
      end,
      after = "refresh",
    },
  },
})

assert(h, "picker.open returned nil")
vim.wait(300, function() return #h.ui.matched >= 1 end, 10)

check("custom items reach matcher (3)",
  #h.ui.matched == 3, ("matched=%d"):format(#h.ui.matched))

-- iter AN: picker wraps format output. Non-sel row → lead pad + segs.
local segs = h.ui:_build_item_row(h.ui.matched[1], false)
check("format wrap: lead pad seg 1 (non-sel)",
  segs[1] and segs[1][2] == "PickerListBg",
  ("seg1=%s"):format(vim.inspect(segs[1])))
check("format content reaches row builder",
  segs[2] and segs[2][1] == "alpha",
  ("seg2=%q"):format(segs[2] and segs[2][1] or "nil"))

-- Sel row: rail prepended + content hl routed through sel_variant.
local sel_segs = h.ui:_build_item_row(h.ui.matched[1], true)
check("format wrap: rail glyph on sel row",
  sel_segs[1] and sel_segs[1][2] == "PickerSelRail",
  ("seg1=%s"):format(vim.inspect(sel_segs[1])))
check("format wrap: content hl swapped to sel_variant",
  sel_segs[2] and sel_segs[2][2] == "PickerSel_PickerFile",
  ("seg2=%s"):format(vim.inspect(sel_segs[2])))

-- Verify action keymaps are registered on input_buf.
local function maparg(key, mode)
  local m = vim.fn.maparg(key, mode, false, true)
  return m and m.buffer == 1 and m.callback ~= nil
end
check("<C-y> bound on input_buf (i)",
  maparg("<C-y>", "i") or maparg("<C-y>", "n"))
check("<C-d> bound on input_buf (i)",
  maparg("<C-d>", "i") or maparg("<C-d>", "n"))

-- Invoke the bound callbacks directly (feedkeys is unreliable for
-- buf-local keymaps in headless mode).
local function call_map(key)
  local m = vim.fn.maparg(key, "i", false, true)
  if (not m) or (not m.callback) then
    m = vim.fn.maparg(key, "n", false, true)
  end
  if m and m.callback then pcall(m.callback) end
end

call_map("<C-y>")
vim.wait(50)
check("after = 'stay' did not close picker",
  not h._state.torn_down)
check("action.run fired once", stay_called == 1)

-- Trigger refresh action with cursor at item 1.
h.ui:set_selected(1)
call_map("<C-d>")
vim.wait(200, function() return #h.ui.matched == 2 end, 10)
check("after = 'refresh' shrinks matched to 2",
  #h.ui.matched == 2, ("matched=%d"):format(#h.ui.matched))
check("refresh did not tear down picker",
  not h._state.torn_down)

-- Preview body should reflect item.preview.text (not a file read).
h.ui:set_selected(1)
h.ui:_render_preview(h.ui:get_selected())
local preview_lines = api.nvim_buf_get_lines(h.ui.preview_buf, 0, -1, false)
check("preview = 'item' renders item.preview.text",
  preview_lines[1] == h.ui:get_selected().text,
  ("got=%q expected=%q"):format(preview_lines[1] or "", h.ui:get_selected().text or ""))

-- Direct invocation of on_select path (analog of pressing <CR>).
h.ui:set_selected(1)
local sel = h.ui:get_selected()
h.on_confirm(sel)
-- on_confirm tears down then schedules opts.on_confirm. Wait for schedule.
vim.wait(200, function() return confirmed ~= nil end, 10)
check("on_confirm fired", confirmed ~= nil,
  ("confirmed=%s"):format(tostring(confirmed)))
check("picker torn down after on_confirm", h._state.torn_down)

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
