-- iter Q harness — 3-window split with tiered surfaces.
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

check("ui.input_win valid",   ui.input_win   and api.nvim_win_is_valid(ui.input_win))
check("ui.list_win valid",    ui.list_win    and api.nvim_win_is_valid(ui.list_win))
check("ui.preview_win valid", ui.preview_win and api.nvim_win_is_valid(ui.preview_win))
check("input_win ≠ list_win", ui.input_win ~= ui.list_win)
check("list_win ≠ preview_win", ui.list_win ~= ui.preview_win)

local input_wh   = vim.wo[ui.input_win].winhl   or ""
local list_wh    = vim.wo[ui.list_win].winhl    or ""
local preview_wh = vim.wo[ui.preview_win].winhl or ""
check("input win Normal:PickerInputBg",
  input_wh:match("Normal:PickerInputBg") ~= nil)
check("list win Normal:PickerListBg",
  list_wh:match("Normal:PickerListBg") ~= nil)
check("preview win Normal:PickerPreviewBg",
  preview_wh:match("Normal:PickerPreviewBg") ~= nil)

for _, g in ipairs({ "PickerInputBg", "PickerListBg", "PickerPreviewBg" }) do
  check("HL group defined: " .. g, vim.fn.hlexists(g) == 1)
end

-- matcher integration: TextChangedI fires pattern handler → matched changes
local pattern_callback_count = 0
local original = ui._on_pattern_change
ui:on_pattern_change(function(pat)
  pattern_callback_count = pattern_callback_count + 1
  if original then pcall(original, pat) end
end)

local initial_count = #ui.matched
local lead_str = string.rep(" ", ui.lead)
api.nvim_buf_set_lines(ui.input_buf, 0, 1, false, { lead_str .. ui.prompt .. "init" })
api.nvim_exec_autocmds("TextChangedI", { buffer = ui.input_buf })
vim.wait(500, function() return pattern_callback_count > 0 end, 10)
check("TextChangedI fires pattern handler", pattern_callback_count > 0)
vim.wait(800, function() return #ui.matched ~= initial_count end, 20)
check("matched count changes after pattern injection",
  #ui.matched ~= initial_count,
  ("initial=%d after=%d"):format(initial_count, #ui.matched))

if #ui.matched >= 2 then
  local function sel_row()
    for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })) do
      if m[4] and m[4].line_hl_group == "PickerSelBg" then return m[2] end
    end
    return nil
  end
  local r1 = sel_row()
  ui:move(1)
  local r2 = sel_row()
  check("ui:move(+1) shifts sel bg",
    r1 and r2 and (r2 == r1 + 3 or r2 ~= r1))
end

local iw, lw, pw, ib, lb, pb = ui.input_win, ui.list_win, ui.preview_win,
                                ui.input_buf, ui.list_buf, ui.preview_buf
handle.teardown()
check("teardown closes input_win",  not api.nvim_win_is_valid(iw))
check("teardown closes list_win",   not api.nvim_win_is_valid(lw))
check("teardown closes preview_win", not api.nvim_win_is_valid(pw))
check("teardown deletes input_buf",  not api.nvim_buf_is_valid(ib))
check("teardown deletes list_buf",   not api.nvim_buf_is_valid(lb))
check("teardown deletes preview_buf", not api.nvim_buf_is_valid(pb))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
