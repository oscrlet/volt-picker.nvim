-- iter C harness: orchestrator integration. picker.open returns handle with
-- ui + matcher + teardown; pattern injection routes via ui:on_pattern_change.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")

local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = true })
check("picker.open returns handle", handle ~= nil)
assert(handle)
local ui = handle.ui

check("ui.input_win valid",  api.nvim_win_is_valid(ui.input_win))
check("ui.input_buf valid",  api.nvim_buf_is_valid(ui.input_buf))
check("ui.list_win valid",   api.nvim_win_is_valid(ui.list_win))
check("ui.list_buf valid",   api.nvim_buf_is_valid(ui.list_buf))
check("ui.preview_win valid", api.nvim_win_is_valid(ui.preview_win))
check("ui.preview_buf valid", api.nvim_buf_is_valid(ui.preview_buf))

-- give async finder some breathing room
vim.wait(800, function() return #ui.matched > 0 end, 20)
local initial = #ui.matched
check("initial matched > 0", initial > 0, ("got %d"):format(initial))

-- inject pattern, expect matched count to differ
local lead = string.rep(" ", ui.lead)
api.nvim_buf_set_lines(ui.input_buf, 0, 1, false, { lead .. ui.prompt .. "init" })
api.nvim_exec_autocmds("TextChangedI", { buffer = ui.input_buf })
vim.wait(800, function() return #ui.matched ~= initial end, 20)
check("pattern injection changes matched count",
  #ui.matched ~= initial, ("initial=%d now=%d"):format(initial, #ui.matched))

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
