-- iter Q harness — 3-window split with tiered surfaces.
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

local api = vim.api
local picker = require("volt-picker")

local fixtures = {
  { id = "init-alpha", text = "init alpha", expected_init = true },
  { id = "init-beta",  text = "init beta",  expected_init = true },
  { id = "decoy-gamma", text = "gamma only" },
  { id = "decoy-delta", text = "delta only" },
}

local handle = picker.open("custom", {
  items = fixtures,
  preview = true,
})
check("picker.open returns handle", handle ~= nil)
assert(handle, "no handle; aborting")

local ui = handle.ui

check("ui.input_win valid",   ui.input_win   and api.nvim_win_is_valid(ui.input_win))
check("ui.list_win valid",    ui.list_win    and api.nvim_win_is_valid(ui.list_win))
check("ui.preview_win valid", ui.preview_win and api.nvim_win_is_valid(ui.preview_win))
check("input_win ≠ list_win", ui.input_win ~= ui.list_win)
check("list_win ≠ preview_win", ui.list_win ~= ui.preview_win)

local input_wh   = vim.wo[ui.input_win].winhl   or ""
local list_wh    = vim.wo[ui.list_win].winhl    or ""
local preview_wh = vim.wo[ui.preview_win].winhl or ""
check("input win Normal:PickerInputBg",
  input_wh:match("Normal:PickerInputBg") ~= nil)
check("list win Normal:PickerListBg",
  list_wh:match("Normal:PickerListBg") ~= nil)
check("preview win Normal:PickerPreviewBg",
  preview_wh:match("Normal:PickerPreviewBg") ~= nil)

for _, g in ipairs({ "PickerInputBg", "PickerListBg", "PickerPreviewBg" }) do
  check("HL group defined: " .. g, vim.fn.hlexists(g) == 1)
end

local function identity_set()
  local set, ids = {}, {}
  for _, entry in ipairs(ui.matched) do
    local item = entry.item or entry
    set[item.id] = true
    ids[#ids + 1] = item.id
  end
  table.sort(ids)
  return set, table.concat(ids, "\0"), #ids
end

local function same_set(actual, expected)
  for id in pairs(actual) do if not expected[id] then return false end end
  for id in pairs(expected) do if not actual[id] then return false end end
  return true
end

-- Settle the public result identities before deriving the expected subset.
local stable_key, stable_polls = nil, 0
local initial_ready = vim.wait(1000, function()
  local _, key, count = identity_set()
  if count == 0 then stable_key, stable_polls = nil, 0; return false end
  if key == stable_key then stable_polls = stable_polls + 1
  else stable_key, stable_polls = key, 1 end
  return stable_polls >= 2
end, 20)
assert(initial_ready, "initial matched identities did not settle")
local initial_ids = identity_set()
local expected_ids = {}
for _, entry in ipairs(ui.matched) do
  local item = entry.item or entry
  if item.expected_init then expected_ids[item.id] = true end
end

-- Matcher integration through the public pattern seam.
local pattern_callback_count = 0
local callback_pattern
local original = ui._on_pattern_change
ui:on_pattern_change(function(pat)
  pattern_callback_count = pattern_callback_count + 1
  callback_pattern = pat
  if original then pcall(original, pat) end
end)

ui:set_pattern("init")
handle._trigger_pattern_change()
local filtered_ready = vim.wait(1000, function()
  local actual, _, count = identity_set()
  return count > 0 and same_set(actual, expected_ids)
end, 20)
local filtered_ids, _, filtered_count = identity_set()
check("public pattern callback fires exactly once with 'init'",
  pattern_callback_count == 1 and callback_pattern == "init",
  ("count=%d pattern=%s"):format(pattern_callback_count, tostring(callback_pattern)))
check("ui.pattern == 'init'", ui.pattern == "init", tostring(ui.pattern))
check("filtered identities equal expected strict subset",
  filtered_ready
    and filtered_count > 0
    and filtered_count < vim.tbl_count(initial_ids)
    and same_set(filtered_ids, expected_ids),
  ("initial=%d filtered=%d expected=%d"):format(
    vim.tbl_count(initial_ids), filtered_count, vim.tbl_count(expected_ids)))

if #ui.matched >= 2 then
  local function sel_row()
    for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })) do
      if m[4] and m[4].line_hl_group == "PickerSelBg" then return m[2] end
    end
    return nil
  end
  local r1 = sel_row()
  ui:move(1)
  local r2 = sel_row()
  check("ui:move(+1) shifts sel bg",
    r1 and r2 and (r2 == r1 + 3 or r2 ~= r1))
end

local iw, lw, pw, ib, lb, pb = ui.input_win, ui.list_win, ui.preview_win,
                                ui.input_buf, ui.list_buf, ui.preview_buf
handle.teardown()
check("teardown closes input_win",  not api.nvim_win_is_valid(iw))
check("teardown closes list_win",   not api.nvim_win_is_valid(lw))
check("teardown closes preview_win", not api.nvim_win_is_valid(pw))
check("teardown deletes input_buf",  not api.nvim_buf_is_valid(ib))
check("teardown deletes list_buf",   not api.nvim_buf_is_valid(lb))
check("teardown deletes preview_buf", not api.nvim_buf_is_valid(pb))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
