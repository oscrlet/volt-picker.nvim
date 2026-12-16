-- The list is a searchable index. The detail is inert, including on Enter.
local api, picker = vim.api, require("volt-picker")
local function keys(s) api.nvim_feedkeys(vim.keycode(s), "mtx", false) end
local function resize(width)
  vim.o.columns = width
  api.nvim_exec_autocmds("VimResized", {})
end

vim.o.columns, vim.o.lines = 148, 36
local second = { name = "Second", body = string.rep("wrapped ", 300) .. "\nEnd" }
local items = { { name = "First", body = "first" }, second }
local calls, choice, index = 0
local function focus_guards() return #api.nvim_get_autocmds({ event = "WinEnter" }) end
local guards = focus_guards()
picker.select(items, {
  format_item = function(item) return item.name end,
  volt = function(entries)
    for i, entry in ipairs(entries) do entry.preview = { text = items[i].body } end
    return {
      width = 132, height = 18, status = { heading = "Choose", context = "1/2" },
      preview = "text", presentation = { preview_visible = true },
      presentation_keys = { toggle_preview = "<C-p>", toggle_focus = "<C-n>" },
    }
  end,
}, function(value, i) calls, choice, index = calls + 1, value, i end)

assert(vim.wait(1000, function()
  return picker._last_select and #picker._last_select.ui.matched == 2
end))
local ui = picker._last_select.ui
local function check_preview()
  local buf, win = ui.preview_buf, ui.preview_win
  assert(vim.bo[buf].readonly and not vim.bo[buf].modifiable)
  assert(vim.wo[win].wrap and not vim.wo[win].number)
  assert(table.concat(api.nvim_buf_get_lines(buf, 1, -1, false), "\n") == second.body)
end
keys("<Down>")
check_preview()
keys("<C-n>")
assert(api.nvim_get_current_win() == ui.preview_win)
keys("<PageDown>")
assert(api.nvim_win_get_cursor(ui.preview_win)[2] > 0, "must scroll inside a wrapped paragraph")
keys("<Esc>")
resize(60)
assert(not ui.preview_win and ui:get_selected().idx == 2)
keys("<C-p>")
check_preview()
keys("<CR>")
assert(calls == 0 and api.nvim_get_current_win() == ui.preview_win)
keys("<Esc>")
resize(148)
check_preview()
keys("<CR>")
assert(vim.wait(500, function() return calls > 0 end))
assert(calls == 1 and index == 2 and choice == second)
assert(focus_guards() == guards, "closed picker retained a WinEnter callback")
print("PASS: text select")
