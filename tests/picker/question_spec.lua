-- Static preview text shares the normal segmented header and hint rail.
local api = vim.api
local picker = require("volt-picker")
local function keys(s) api.nvim_feedkeys(vim.keycode(s), "mtx", false) end
local function resize(width, height)
  vim.o.columns, vim.o.lines = width, height
  api.nvim_exec_autocmds("VimResized", {})
end

local label = "恢复上次打开的对话吗？"
local question = ("Keep all edits? 选择后保留 é 和 100% 的原文。\n"):rep(8) .. "Question end"
local status = { left = { "Form", "1/2" }, right = "alpha", preview_label = "Details", rows = 3 }
local hints = { placement = "left", toggle_key = "<C-h>", initial_state = "compact",
  reserve = true, items = { { key = "<C-g>", label = "Show" } } }

local origin = api.nvim_get_current_win()
api.nvim_set_current_line("source")
resize(148, 36)
local chosen
picker.select({ "Only option" }, {
  volt = function(entries)
    entries[1].preview = { title = "Option 01", text = "Long description" }
    return {
      status = status, preview = "text", preview_text = question, hints = hints, width = 116, height = 18,
      presentation = { preview_visible = true },
      presentation_keys = { toggle_preview = "<C-g>", toggle_focus = "<C-b>" },
    }
  end,
}, function(v) chosen = v end)
assert(vim.wait(1000, function() return picker._last_select and picker._last_select.ui.preview_win end))
local ui = picker._last_select.ui
local function inspect(win)
  local wo = vim.wo[win]
  assert(wo.winbar == "" and wo.wrap)
  return api.nvim_win_get_config(win)
end
local side = inspect(ui.preview_win)
assert(ui.status_left_win and ui.status_right_win and ui.hint_state == "compact")
keys("<C-h>")
assert(ui.hint_state == "expanded")
keys("<C-h>")
assert(ui.hint_state == "hidden")
keys("<C-h>")
assert(ui.hint_state == "compact")
keys("<C-b><CR>")
assert(api.nvim_get_current_win() == ui.preview_win and not chosen)
assert(table.concat(api.nvim_buf_get_lines(ui.preview_buf, 0, -1, false), "\n"):find(question, 1, true))
keys("<Esc><C-g>")
assert(not ui.preview_win)
resize(60, 18)
keys("<C-g>")
assert(api.nvim_win_get_config(ui.preview_win).height == 10)
keys("<Esc>")
resize(148, 36)
assert(not ui.preview_win, "temporary reading changed wide preference")
keys("<CR>")
assert(vim.wait(500, function() return chosen == "Only option" end))

local received
local cancel = picker.input({
  preview_text = question, mode = "buffer", status = status, hints = hints,
  width = 116, height = 18, preview_visible = false, preview_key = "<C-g>", focus_key = "<C-b>",
}, function(text) received = text end)
keys("草稿<Esc><C-g>")
local editor = api.nvim_get_current_win()
keys("<C-b>")
local reader = api.nvim_get_current_win()
assert(reader ~= editor and vim.bo.readonly)
keys("<CR><Esc>")
assert(not received and api.nvim_get_current_win() == editor)
local answer_side = inspect(reader)
for _, field in ipairs({ "row", "col", "width", "height" }) do
  assert(side[field] == answer_side[field], field)
end
keys("<C-g>")
assert(not api.nvim_win_is_valid(reader) and api.nvim_get_current_line() == "草稿")
keys("<C-s>")
assert(received == "草稿" and api.nvim_get_current_win() == origin)
cancel()
resize(60, 18)
local short = picker.input({
  preview_text = label, status = status, hints = hints,
  mode = "buffer", narrow_focus = "preview", height = 18,
}, function() end)
assert(vim.bo.readonly and api.nvim_buf_get_lines(0, 1, 2, false)[1] == label)
keys("<CR><Esc>")
assert(vim.bo.filetype == "volt-input" and api.nvim_get_current_line() == "")
short()
assert(#api.nvim_list_wins() == 1)
-- Without fixed dimensions or a reserved rail, follow the picker defaults.
-- Resizing an expanded rail must never cover the field.
resize(180, 36)
local standard = require("volt-picker.ui").new({ status = status })
local close = picker.input({
  preview_text = label, status = status, mode = "buffer",
  hints = { placement = "left", toggle_key = "<C-h>", items = { { key = "<C-g>", label = "Preview" } } },
}, function() end)
local function window(group)
  for _, win in ipairs(api.nvim_list_wins()) do
    if vim.wo[win].winhl:find("Normal:Picker" .. group, 1, true) then return win end
  end
end
local pane = inspect(assert(window("PreviewBg")))
assert(pane.height + 2 == standard.height and pane.width == standard.right_w)
local initial = #api.nvim_list_wins()
keys("<Esc><C-h><C-h>")
assert(#api.nvim_list_wins() == initial + 2, "missing rail header or body")
resize(60, 18)
resize(180, 36)
assert(#api.nvim_list_wins() == initial, "rail must collapse when it no longer fits")
close()
assert(api.nvim_get_current_win() == origin)
print("PASS: Volt segmented previews")
