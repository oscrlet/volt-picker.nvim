-- Run with tests/minimal_init.lua. A full-width heading has one owner even
-- when the preview is toggled, resized or displayed in the list's place.
local api = vim.api
local UI = require("volt-picker.ui")
local layout = require("volt-picker.heading").layout

local function text(chunks)
  return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks))
end

local function status(ui)
  local win = ui.status_left_win
  assert(not ui.status_right_win and not ui.status_right_buf)
  assert(api.nvim_win_get_width(win) == ui.total_width)
  assert(api.nvim_win_get_height(win) == 3)
  assert(api.nvim_buf_line_count(ui.status_left_buf) == 3)
  assert(vim.wo[win].winhl:find("Normal:PickerChromeSurface", 1, true))
  local pos = api.nvim_win_get_position(win)
  local input = api.nvim_win_get_position(ui.input_win)
  assert(pos[2] == input[2] and input[1] - pos[1] == 4)
  local bottom = api.nvim_win_get_position(ui.list_win)[1] + api.nvim_win_get_height(ui.list_win) + 2
  assert(bottom <= vim.o.lines - 2, "picker covers editor statusline")
  local lines = { "", "", "" }
  for _, mark in ipairs(api.nvim_buf_get_extmarks(ui.status_left_buf, ui.status_left_ns, 0, -1, { details = true })) do
    lines[mark[2] + 1] = text(mark[4].virt_text)
    assert(api.nvim_strwidth(lines[mark[2] + 1]) <= ui.total_width - 2)
  end
  if ui.preview_win then assert(vim.wo[ui.preview_win].winbar == "") end
  return lines
end

-- Width calculations are in terminal cells. A preview may contain the full
-- question exactly when the renderer cannot display it in the current grid.
local heading = "Which 100% complete option should be restored?"
local context = "project · 12345678 · 1/2"
local long = string.rep("测试", 40)
local chunks, overflow = layout(heading, context, 120, 3)
assert(not overflow and #chunks[1] == 0 and #chunks[3] == 0)
assert(chunks[2][2][2] == "PickerStatusLeft" and chunks[2][4][2] == "PickerStatusDim")
assert(text(chunks[2]):find(heading, 1, true))
assert(vim.fn.strdisplaywidth(text(chunks[2])) == 118)
local question = "重开 Workspace 后，隐藏对话和未发送草稿应该怎样恢复？"
chunks, overflow = layout(question, context, 56, 3)
assert(not overflow and vim.trim(text(chunks[1])) == "重开 Workspace 后，")
assert(vim.trim(text(chunks[2])) == "隐藏对话和未发送草稿应该怎样恢复？")
chunks, overflow = layout(long, context, 56, 3)
assert(overflow and text(chunks[3]):find("…", 1, true))
assert(vim.endswith(text(chunks[3]), context))
for width = 14, 135 do
  chunks = layout("A question with combining marks é and 中文\n" .. long, context, width, 3)
  for _, line in ipairs(chunks) do
    assert(vim.fn.strdisplaywidth(text(line)) <= width and not text(line):find("%c"))
  end
  assert(vim.endswith(text(chunks[3]), "1/2") or vim.endswith(text(chunks[2]), "1/2"))
end

vim.o.columns, vim.o.lines, vim.o.cmdheight, vim.o.laststatus = 148, 36, 0, 3
local ui = UI.new({
  width = 134, height = 21, preview = "item",
  status = { rows = 3, heading = heading, context = context },
  presentation = { preview_visible = true, preview_available = true },
})
ui:open()
assert(ui.preview_win and not ui._heading_overflow)
assert(status(ui)[2]:find(heading, 1, true))
ui:set_status({ rows = 3, heading = long, context = context })
assert(not ui._heading_overflow and status(ui)[1]:find("测试"))
assert(ui:toggle_preview() and not ui.preview_win)
assert(status(ui)[1]:find("测试"))
assert(ui:toggle_preview() and ui.preview_win)
assert(status(ui)[1]:find("测试"))

local function resize(cols, lines)
  vim.o.columns, vim.o.lines = cols, lines
  api.nvim_exec_autocmds("VimResized", {})
  return status(ui)
end
local narrow = resize(60, 18)
assert(ui._heading_overflow and vim.endswith(narrow[3], context))
assert(not ui.preview_win and ui:focus_preview())
assert(ui.preview_win and vim.deep_equal(narrow, status(ui)))
assert(ui:focus_list() and vim.deep_equal(narrow, status(ui)))
resize(148, 36)
assert(ui.preview_win and not ui._heading_overflow and ui.height == 21)

-- A plain status does not need a shortcut rail to choose a three-row height.
ui:set_status({ left = "Picker", right = "Scope", rows = 3 })
assert(ui.status_right_win and api.nvim_win_get_height(ui.status_right_win) == 3)
assert(ui._heading_overflow == nil)
ui:set_status({ left = "Picker" })
assert(api.nvim_win_get_height(ui.status_left_win) == 1)
ui:set_status({ heading = heading, context = context })
assert(status(ui)[2]:find(heading, 1, true))
ui:close()
assert(ui._heading_overflow == nil and not ui.status_left_win)
io.write("Volt full-width heading: ok\n")
