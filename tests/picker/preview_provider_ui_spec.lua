-- End-to-end preview acceptance at the item -> visible Preview seam.

vim.o.columns = 140
vim.o.lines = 40

local UI = require("volt-picker.ui")
local pass, fail = 0, 0

local function check(name, ok, detail)
  if ok then
    pass = pass + 1
  else
    fail = fail + 1
    io.write("FAIL " .. name .. ": " .. tostring(detail) .. "\n")
  end
end

local ui = UI.new({ preview = true, width = 100, height = 20 })
ui:open()

local patch = table.concat({
  "diff --git a/lua/a.lua b/lua/a.lua",
  "--- a/lua/a.lua",
  "+++ b/lua/a.lua",
  "@@ -1 +1 @@",
  "-old value",
  "+new value",
}, "\n")
ui:_render_preview({ file = "lua/a.lua", diff = patch, pos = { 1, 0 } })
local diff_lines = table.concat(
  vim.api.nvim_buf_get_lines(ui.preview_buf, 0, -1, false), "\n")
check("Git diff Preview shows the selected hunk",
  diff_lines:find("old value", 1, true) and diff_lines:find("new value", 1, true),
  diff_lines)
local newer_patch = patch:gsub("old value", "prior value")
  :gsub("new value", "latest value")
ui:_render_preview({ file = "lua/a.lua", diff = newer_patch, pos = { 1, 0 } })
local newer_lines = table.concat(
  vim.api.nvim_buf_get_lines(ui.preview_buf, 0, -1, false), "\n")
check("Git diff Preview refreshes when the hunk identity changes",
  newer_lines:find("latest value", 1, true)
    and not newer_lines:find("new value", 1, true), newer_lines)

local help_file = vim.fn.tempname() .. ".txt"
local help_lines = {
  "INTRODUCTION                                      *intro*",
}
for i = 2, 2204 do help_lines[i] = "filler " .. i end
help_lines[2205] = "NUMBER OPTION                                     *'number'*"
help_lines[2206] = "set number shows line numbers"
vim.fn.writefile(help_lines, help_file)
ui:_render_preview({
  file = help_file,
  tag = "'number'",
  search = "/\\V*'number'*",
})
local cursor = vim.api.nvim_win_get_cursor(ui.preview_win)
check("Help Preview jumps to the selected tag", cursor[1] == 2205,
  vim.inspect(cursor))
check("Help Preview uses help highlighting",
  vim.bo[ui.preview_buf].filetype == "help", vim.bo[ui.preview_buf].filetype)
ui:_render_preview({
  file = help_file,
  tag = "intro",
  search = "/\\V*intro*",
})
local intro_cursor = vim.api.nvim_win_get_cursor(ui.preview_win)
check("Help Preview refreshes between tags in the same file",
  intro_cursor[1] == 1, vim.inspect(intro_cursor))

local live_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(live_buf, 0, -1, false, { "before edit" })
ui:_render_preview({ buf = live_buf, pos = { 1, 0 } })
vim.api.nvim_buf_set_lines(live_buf, 0, -1, false, { "after edit" })
ui:_render_preview({ buf = live_buf, pos = { 1, 0 } })
local live_lines = vim.api.nvim_buf_get_lines(ui.preview_buf, 0, -1, false)
check("Lines Preview refreshes after an unsaved buffer edit",
  live_lines[1] == "after edit", vim.inspect(live_lines))
vim.api.nvim_buf_delete(live_buf, { force = true })

ui:set_preview({ file = "/tmp/a.lua", preview = { text = "same payload", ft = "lua" } })
check("Preview readiness stays false during the debounced first render",
  ui:is_render_ready() == false, tostring(ui:is_render_ready()))
vim.wait(80)
check("Preview readiness commits after the first render",
  ui:is_render_ready() == true, tostring(ui:is_render_ready()))
ui:set_preview({ file = "/tmp/b.lua", preview = { text = "same payload", ft = "lua" } })
vim.wait(80)
check("Preview chrome refreshes for a different item with the same payload",
  vim.wo[ui.preview_win].winbar:find("b.lua", 1, true) ~= nil,
  vim.wo[ui.preview_win].winbar)

ui:close()
vim.fn.delete(help_file)

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then error("preview provider UI acceptance failed") end
