-- iter C harness: orchestrator integration. picker.open returns handle with
-- ui + matcher + teardown; pattern injection routes via ui:on_pattern_change.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")

local fixtures = {
  { id = "target",      text = "qqqtarget unique result" },
  { id = "decoy-alpha", text = "alpha result" },
  { id = "decoy-beta",  text = "beta result" },
}
local expected_initial = { "decoy-alpha", "decoy-beta", "target" }

local handle = picker.open("custom", { items = fixtures, preview = true })
check("picker.open returns handle", handle ~= nil)
assert(handle)
local ui = handle.ui

local function matched_ids()
  local ids = {}
  for _, entry in ipairs(ui.matched) do
    local item = entry.item or entry
    ids[#ids + 1] = item.id
  end
  table.sort(ids)
  return ids
end

local function same_ids(actual, expected)
  if #actual ~= #expected then return false end
  for i, id in ipairs(expected) do
    if actual[i] ~= id then return false end
  end
  return true
end

check("ui.input_win valid",  api.nvim_win_is_valid(ui.input_win))
check("ui.input_buf valid",  api.nvim_buf_is_valid(ui.input_buf))
check("ui.list_win valid",   api.nvim_win_is_valid(ui.list_win))
check("ui.list_buf valid",   api.nvim_buf_is_valid(ui.list_buf))
check("ui.preview_win valid", api.nvim_win_is_valid(ui.preview_win))
check("ui.preview_buf valid", api.nvim_buf_is_valid(ui.preview_buf))

-- The fixed fixture makes the initial identity set deterministic and complete.
vim.wait(800, function() return #ui.matched == #fixtures end, 20)
local initial_ids = matched_ids()
check("initial matched identities complete",
  same_ids(initial_ids, expected_initial), table.concat(initial_ids, ","))

-- Inject through the public handle seam and assert exact identity, rather than
-- treating a cardinality change against an external files fixture as proof.
assert(type(handle._trigger_pattern_change) == "function")
ui:set_pattern("qqqtarget")
handle._trigger_pattern_change()
vim.wait(800, function()
  local ids = matched_ids()
  return #ids == 1 and ids[1] == "target"
end, 20)
local filtered_ids = matched_ids()
check("public pattern injection returns only target identity",
  #filtered_ids == 1 and filtered_ids[1] == "target",
  table.concat(filtered_ids, ","))

-- ui:move changes selection
local sel_before = ui:get_selected()
ui:move(1)
local sel_after = ui:get_selected()
check("ui:move(+1) changes selection",
  sel_before ~= sel_after or #ui.matched <= 1)

-- on_select wired (smoke: callback survives teardown signal)
local on_sel_fired = false
ui:on_select(function() on_sel_fired = true end)
local sel = ui:get_selected()
if sel and ui._on_select then pcall(ui._on_select, sel) end
check("on_select callback invokable", on_sel_fired)

local iw, lw, pw, ib, lb, pb = ui.input_win, ui.list_win, ui.preview_win, ui.input_buf, ui.list_buf, ui.preview_buf
handle.teardown()
check("teardown closes input_win",  not api.nvim_win_is_valid(iw))
check("teardown closes list_win",   not api.nvim_win_is_valid(lw))
check("teardown closes preview_win", not api.nvim_win_is_valid(pw))
check("teardown deletes input_buf",  not api.nvim_buf_is_valid(ib))
check("teardown deletes list_buf",   not api.nvim_buf_is_valid(lb))
check("teardown deletes preview_buf", not api.nvim_buf_is_valid(pb))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
