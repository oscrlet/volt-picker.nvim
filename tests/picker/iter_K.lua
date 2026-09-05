-- iter K harness (post iter Q refresh): input as flat card, inner padding,
-- cursor + size — adapted to 3-float split architecture.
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

local handle = picker.open("files", {
  cwd = vim.fn.expand("~/.config/nvim"),
  preview = true,
})
check("picker.open returns handle", handle ~= nil)
assert(handle, "no handle; aborting")

local ui = handle.ui

-- iter AB: height is computed against usable_lines (= o.lines - cmdheight
-- - statusline_rows) and snapped so (height - 6) % 3 == 0 to avoid empty
-- rows below the last item. Width unchanged.
local raw_w = math.max(120, math.floor(vim.o.columns * 0.8))
local cap_w = math.max(40, vim.o.columns - 4)
local expected_w = math.min(raw_w, cap_w)
local statusline_rows = (vim.o.laststatus > 0) and 1 or 0
local cmd_rows        = math.max(1, vim.o.cmdheight or 1)
local usable_lines    = math.max(12, vim.o.lines - cmd_rows - statusline_rows)
local raw_h = math.max(20, math.floor(usable_lines * 0.8))
local cap_h = math.max(12, usable_lines - 4)
local h_pre_snap = math.min(raw_h, cap_h)
local content_h  = math.max(3, h_pre_snap - 6)
local expected_h = (content_h - (content_h % 3)) + 6
check("total_width matches snacks-default sizing",
  ui.total_width == expected_w,
  ("got=%d expected=%d"):format(ui.total_width, expected_w))
check("height snapped so (H-6) %% 3 == 0 [iter AB]",
  ui.height == expected_h and (ui.height - 6) % 3 == 0,
  ("got=%d expected=%d"):format(ui.height, expected_h))

check("inner_pad = 2", ui.inner_pad == 2)
check("lead = 3", ui.lead == 3)

local expected_vc = math.max(1, math.floor((ui.height - 6) / 3))
check("visible_count = floor((height - 6) / 3)",
  ui.visible_count == expected_vc)

local input_cfg = api.nvim_win_get_config(ui.input_win)
check("input float height = 1", input_cfg.height == 1)
local list_cfg = api.nvim_win_get_config(ui.list_win)
check("list float height = (H - 6)",
  list_cfg.height == math.max(1, ui.height - 6))

check("input buf is 1 line",
  api.nvim_buf_line_count(ui.input_buf) == 1)
check("list buf has visible_count*3 lines",
  api.nvim_buf_line_count(ui.list_buf) == ui.visible_count * 3)

local input_lead_str = string.rep(" ", ui.input_lead)
local row1 = api.nvim_buf_get_lines(ui.input_buf, 0, 1, false)[1] or ""
check("input buf row 0 = `<lead><prompt>`",
  row1 == input_lead_str .. ui.prompt)

ui:set_pattern("foo")
local row1_after = api.nvim_buf_get_lines(ui.input_buf, 0, 1, false)[1] or ""
check("input buf row 0 ends with 'foo' after set_pattern",
  row1_after == input_lead_str .. ui.prompt .. "foo")
check("ui.pattern == 'foo'", ui.pattern == "foo")

local cur = api.nvim_win_get_cursor(ui.input_win)
check("cursor at lnum 1", cur[1] == 1)
check("cursor col >= lead + #prompt",
  cur[2] >= ui.lead + #ui.prompt)

local total_marks = #api.nvim_buf_get_extmarks(ui.list_buf, ui.volt_ns, 0, -1, { details = true })
check("volt emits visible_count*3 marks on list buf",
  total_marks == ui.visible_count * 3,
  ("got=%d expected=%d"):format(total_marks, ui.visible_count * 3))

-- iter AA: full-block sel — 3 line_hl_group=PickerSelBg extmarks across
-- the 3-row item (pad/content/pad), base row = (cursor - top) * 3.
local function selected_rows()
  local rows = {}
  local marks = api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })
  for _, m in ipairs(marks) do
    if m[4] and m[4].line_hl_group == "PickerSelBg" then rows[#rows + 1] = m[2] end
  end
  table.sort(rows)
  return rows
end

vim.wait(1000, function()
  return #ui.matched > 0 and #selected_rows() > 0
end, 20)
local sel_rows = selected_rows()
local base = (ui.cursor - ui.top) * 3
check("sel block at rel*3 .. rel*3+2 (full-block)",
  #sel_rows == 3 and sel_rows[1] == base and sel_rows[3] == base + 2,
  ("rows=%s expected_base=%d"):format(table.concat(sel_rows, ","), base))

ui:move(1)
vim.wait(1000, function()
  local rows = selected_rows()
  local moved_base = (ui.cursor - ui.top) * 3
  return moved_base ~= base
    and #rows == 3 and rows[1] == moved_base and rows[3] == moved_base + 2
end, 20)
local moved_rows = selected_rows()
local moved_base = (ui.cursor - ui.top) * 3
check("sel block moves by one full 3-row item",
  moved_base ~= base
    and #moved_rows == 3
    and moved_rows[1] == moved_base
    and moved_rows[3] == moved_base + 2,
  ("rows=%s base=%d moved_base=%d"):format(
    table.concat(moved_rows, ","), base, moved_base))

local input_marks = api.nvim_buf_get_extmarks(ui.input_buf, ui.input_ns, { 0, 0 }, { 0, -1 }, { details = true })
local got_prompt_hl = false
for _, m in ipairs(input_marks) do
  if m[4] and m[4].hl_group == "PickerPrompt" then got_prompt_hl = true end
end
check("input_ns prompt extmark with PickerPrompt hl", got_prompt_hl)

local iw, lw, lb, ib = ui.input_win, ui.list_win, ui.list_buf, ui.input_buf
handle.teardown()
check("teardown closes input win", not api.nvim_win_is_valid(iw))
check("teardown closes list win",  not api.nvim_win_is_valid(lw))
check("teardown closes list buf",  not api.nvim_buf_is_valid(lb))
check("teardown closes input buf", not api.nvim_buf_is_valid(ib))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
