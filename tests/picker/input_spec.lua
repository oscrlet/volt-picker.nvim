-- Only the editor buffer contains the response. Test real key mappings,
-- user-initiated writes and cancellation without a Codex dependency.
local api, picker = vim.api, require("volt-picker")
local origin, native = api.nvim_get_current_win(), vim.ui.input
local function keys(s) api.nvim_feedkeys(vim.keycode(s), "mtx", false) end
local function resize(width)
  vim.o.columns = width
  api.nvim_exec_autocmds("VimResized", {})
end
local function open(opts)
  local received = {}
  local cancel = picker.input(opts, function(value)
    received[#received + 1] = value == nil and vim.NIL or value
  end)
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  assert(win ~= origin and vim.bo[buf].filetype == "volt-input" and not vim.bo[buf].buflisted)
  assert(not vim.bo[buf].swapfile and vim.bo[buf].buftype == "acwrite")
  return function(expected)
    assert(vim.wait(300, function() return #received > 0 end))
    cancel()
    assert(#received == 1 and received[1] == expected, vim.inspect(received))
    assert(api.nvim_get_current_win() == origin and not api.nvim_buf_is_valid(buf))
    assert(#api.nvim_list_wins() == 1 and native == vim.ui.input)
  end, cancel, win
end

vim.o.columns, vim.o.lines = 148, 36
local check = open({ prompt = "Name", default = "alpha" })
keys("-two<CR>")
check("alpha-two")
check = open({ prompt = "Name" })
keys("ignored<Esc>")
check(vim.NIL)

local opts = {
  mode = "buffer", heading = string.rep("Which workspace? ", 13),
  context = "alpha · 1/2", preview_key = "<C-p>", required = true, width = 120,
}
local cancel, win
check, cancel, win = open(opts)
keys("<Esc>")
keys(":w<CR>")
vim.wait(10)
assert(api.nvim_get_current_win() == win, "empty input must remain editable")
keys("iFirst<CR>中文<Esc>")
api.nvim_exec_autocmds("TextChanged", { buffer = api.nvim_get_current_buf() })
assert(api.nvim_win_get_height(win) == 2)
local cursor = api.nvim_win_get_cursor(win)
resize(60)
keys("<C-p>")
assert(vim.bo.readonly and not vim.bo.modifiable and api.nvim_get_current_line() == opts.heading)
keys("<Esc>")
assert(win == api.nvim_get_current_win() and vim.deep_equal(cursor, api.nvim_win_get_cursor(win)))
resize(148)
keys(":update<CR>:wall<CR>")
vim.wait(10)
assert(api.nvim_get_current_win() == win)
keys(":write<CR>")
check("First\n中文")

check, cancel, win = open(opts)
keys("draft<Esc>")
api.nvim_win_close(win, true)
check(vim.NIL)
check, cancel = open(opts)
keys("draft<Esc><C-p>")
cancel()
check(vim.NIL)
-- Revoke before the queued insert-mode transition has run. The next
-- normal-mode command must still be a motion in the source window.
api.nvim_set_current_line("source")
check, cancel = open(opts)
cancel()
keys("l")
check(vim.NIL)
assert(api.nvim_get_current_line() == "source")
print("PASS: Volt input")
