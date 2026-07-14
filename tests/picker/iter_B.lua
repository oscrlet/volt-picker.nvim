-- iter B harness (adapted post-Z): UI module visible_count, move, cycle,
-- set_matched, sel-bg extmark migration, teardown. 20 synthetic items.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")
local matcher = require("volt-picker.matcher")

-- Build synthetic items via picker.open + custom finder substitution is fiddly.
-- Use a direct UI handle: open files picker but immediately override matched.
-- Preview enabled so teardown has ≥ 1 non-input window to land on in headless.
local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = true })
assert(handle, "no handle")
local ui = handle.ui

-- Inject 20 synthetic items as matched entries.
local synthetic = {}
for i = 1, 20 do
  synthetic[i] = {
    item = { text = ("file_%02d.lua"):format(i), file = ("/tmp/x/file_%02d.lua"):format(i), idx = i },
    score = 1000 - i,
    positions = {},
  }
end
ui:set_matched(synthetic)
vim.wait(50, function() return false end)

local vc = ui.visible_count
check("visible_count > 0", vc > 0, ("vc=%d"):format(vc))
check("visible_count = floor(list_content_h / 3)",
  vc == math.max(1, math.floor(ui.list_content_h / 3)))

ui:set_selected(1)
local c0 = ui.cursor
ui:move(1)
check("move(+1) advances cursor", ui.cursor == c0 + 1)
ui:move(-1)
check("move(-1) reverses",        ui.cursor == c0)

-- iter AE+AF: wrap ONLY at absolute boundaries.
-- ↑ at cursor==1 → wraps to last; top snaps to show cursor at bottom.
ui:set_selected(1)
ui:move(-1)
check("move(-1) from 1 wraps to last [iter AF]",
  ui.cursor == #ui.matched, ("cursor=%d"):format(ui.cursor))
local expected_top_wrap = math.max(1, #ui.matched - vc + 1)
check("top snaps to show last at viewport bottom [iter AF]",
  ui.top == expected_top_wrap,
  ("top=%d expected=%d"):format(ui.top, expected_top_wrap))

-- ↓ at cursor==n → wraps to 1; top = 1.
ui:set_selected(#ui.matched)
ui:move(1)
check("move(+1) from last wraps to 1 [iter AF]", ui.cursor == 1)
check("top = 1 after wrap-to-head [iter AF]", ui.top == 1)

ui:set_selected(1)
local short = { synthetic[1], synthetic[2], synthetic[3] }
ui:set_matched(short)
vim.wait(50)
-- iter AA: full-block sel — exactly 3 line_hl_group=PickerSelBg extmarks.
local sel_marks = api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })
local n_sel = 0
for _, m in ipairs(sel_marks) do
  if m[4] and m[4].line_hl_group == "PickerSelBg" then n_sel = n_sel + 1 end
end
check("sel ns has 3 PickerSelBg extmarks (full-block)", n_sel == 3,
  ("got %d"):format(n_sel))

-- volt extmark count (after redraw): depends on volt internals; just assert > 0.
local volt_marks = api.nvim_buf_get_extmarks(ui.list_buf, ui.volt_ns, 0, -1, {})
check("volt emits extmarks on list buf", #volt_marks > 0, ("got %d"):format(#volt_marks))

-- rail migrates after move(+1): sel extmark row changes.
ui:set_matched(synthetic)
vim.wait(50)
ui:set_selected(1)
local function sel_row()
  for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })) do
    if m[4] and m[4].line_hl_group == "PickerSelBg" then return m[2] end
  end
end
local r1 = sel_row()
ui:move(1)
local r2 = sel_row()
check("sel bg migrates after move(+1)", r1 ~= nil and r2 ~= nil and r2 ~= r1,
  ("r1=%s r2=%s"):format(tostring(r1), tostring(r2)))

-- Teardown cleanup.
local iw, lw, ib, lb = ui.input_win, ui.list_win, ui.input_buf, ui.list_buf
handle.teardown()
check("teardown closes input_win", not api.nvim_win_is_valid(iw))
check("teardown closes list_win",  not api.nvim_win_is_valid(lw))
check("teardown deletes input_buf", not api.nvim_buf_is_valid(ib))
check("teardown deletes list_buf",  not api.nvim_buf_is_valid(lb))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
