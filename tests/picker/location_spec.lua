local location = require("volt-picker.location")
local UI = require("volt-picker.ui")
vim.o.columns = 140
vim.o.lines = 40

local file = vim.fn.tempname() .. ".mlir"
local buffer = vim.fn.bufadd(file)
vim.fn.bufload(buffer)
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
  "module {", "  %value = arith.constant 42 : i32", "}",
})
vim.b[buffer].large_file = true
vim.api.nvim_set_current_buf(buffer)
local item = { file = file, buf = buffer, pos = { 2, 3 }, end_pos = { 2, 8 } }
local reads = 0
local original_readfile = vim.fn.readfile
vim.fn.readfile = function(...) reads = reads + 1; return original_readfile(...) end
local ui = UI.new({ preview = true, width = 100, height = 20 })
ui:open()
ui:_render_preview(item)
assert(reads == 0, "loaded buffer preview must not read the file")
assert(vim.api.nvim_buf_get_lines(ui.preview_buf, 1, 2, false)[1]:find("%%value"),
  "preview must show unsaved live contents")
assert(vim.api.nvim_win_get_cursor(ui.preview_win)[1] == 2, "preview cursor missed target")
local marks = vim.api.nvim_buf_get_extmarks(ui.preview_buf, ui._preview_hl_ns, 0, -1, { details = true })
assert(#marks == 2, "preview needs both target line and range highlights")
assert(marks[1][4].line_hl_group == "PickerPreviewTarget", "target line highlight missing")
ui:close()
vim.fn.readfile = original_readfile

local rereads = 0
local group = vim.api.nvim_create_augroup("VoltLocationTest", { clear = true })
vim.api.nvim_create_autocmd("BufReadPost", { group = group, callback = function() rereads = rereads + 1 end })
local window = vim.api.nvim_get_current_win()
local start = vim.uv.hrtime()
location.jump(item, window)
assert(vim.api.nvim_get_current_buf() == buffer, "jump replaced the loaded buffer")
assert(rereads == 0, "jump must not reread the loaded file")
assert(vim.deep_equal(vim.api.nvim_win_get_cursor(window), { 2, 3 }), "jump missed target")
assert((vim.uv.hrtime() - start) / 1e6 < 100, "loaded-buffer jump should be immediate")
local namespace = vim.api.nvim_get_namespaces().volt_picker_jump
assert(#vim.api.nvim_buf_get_extmarks(buffer, namespace, 0, -1, {}) == 2,
  "jump needs line and range highlights")
vim.api.nvim_del_augroup_by_id(group)
vim.api.nvim_buf_delete(buffer, { force = true })
io.stdout:write("PASS: live-buffer preview, target highlights and immediate no-reload jump\n")
