-- Single-line questions share a reader and grid across select and input.
local api = vim.api
local picker = require("volt-picker")
local heading = require("volt-picker.heading")
local function keys(s) api.nvim_feedkeys(vim.keycode(s), "mtx", false) end
local function resize(width, height)
  vim.o.columns, vim.o.lines = width, height
  api.nvim_exec_autocmds("VimResized", {})
end

local label = "恢复上次打开的对话吗？"
local question = ("Keep all edits? 选择后保留 é 和 100% 的原文。\n"):rep(8) .. "Question end"
local status = { heading = question, context = "alpha · 1/2", question = true }
local ns = api.nvim_create_namespace("volt_test_question")
local buf = api.nvim_create_buf(false, true)
api.nvim_buf_set_lines(buf, 0, -1, false, { "", "", "" })
local function title(width, opened)
  assert(heading.render(buf, ns, status, width, 3, "<C-g>", opened))
  local marks = api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
  assert(#marks == 1 and marks[1][2] == 1, "padding occupied")
  local chunks = marks[1][4].virt_text
  local line = table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks))
  assert(api.nvim_strwidth(line) <= width and vim.endswith(line, "1/2"))
  assert((line:find("Ctrl-G", 1, true) ~= nil) == not opened)
  return chunks[2][1]
end
for width = 40, 134 do assert(title(width, false) == title(width, true)) end
assert(heading.overflows({ heading = "First\nSecond" }, 134))
assert(not heading.overflows({ heading = "First\n" }, 134))
api.nvim_buf_delete(buf, { force = true })

local origin = api.nvim_get_current_win()
api.nvim_set_current_line("source")
resize(148, 36)
local chosen
picker.select({ "Only option" }, {
  volt = function(entries)
    entries[1].preview = { title = "Option 01", text = "Long description" }
    return {
      status = status, preview = "text", width = 134, height = 18,
      presentation = { preview_visible = false },
      presentation_keys = { toggle_preview = "<C-g>", toggle_focus = "<C-b>" },
    }
  end,
}, function(v) chosen = v end)
assert(vim.wait(1000, function() return picker._last_select and picker._last_select.ui.preview_win end))
local ui = picker._last_select.ui
local function inspect(win)
  local wo = vim.wo[win]
  assert(wo.winbar:find("Ctrl-G Hide", 1, true) and wo.winbar:find("Ctrl-B Read", 1, true))
  return api.nvim_win_get_config(win)
end
local side = inspect(ui.preview_win)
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
  question = true, mode = "buffer", heading = question, context = status.context,
  width = 134, height = 18, preview_visible = false, preview_key = "<C-g>", focus_key = "<C-b>",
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
local short = picker.input({ question = true, heading = label, mode = "buffer" }, function() end)
keys("<Esc><C-p><C-n>")
assert(vim.bo.filetype == "volt-input" and #api.nvim_list_wins() == 4)
short()
assert(#api.nvim_list_wins() == 1)
print("PASS: Volt questions")
