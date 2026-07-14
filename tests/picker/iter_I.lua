-- iter I harness (adapted for iter Q+ 3-float split): winhl tints, sel-bg
-- extmark on selected row, pattern→TextChangedI→matcher pipeline.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")
local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = true })
assert(handle)
local ui = handle.ui

-- winhl: each pane has tinted Normal.
local function winhl(w) return vim.wo[w].winhl or "" end
check("input winhl carries PickerInputBg",
  winhl(ui.input_win):match("Normal:PickerInputBg") ~= nil)
check("list winhl carries PickerListBg",
  winhl(ui.list_win):match("Normal:PickerListBg") ~= nil)
check("preview winhl carries PickerPreviewBg",
  winhl(ui.preview_win):match("Normal:PickerPreviewBg") ~= nil)

-- HL groups defined
for _, g in ipairs({ "PickerInputBg", "PickerListBg", "PickerPreviewBg",
                    "PickerPrompt", "PickerFile", "PickerDir", "PickerMatch",
                    "PickerSelBg", "PickerSelRail" }) do
  check("HL group defined: " .. g, vim.fn.hlexists(g) == 1)
end

-- TextChangedI updates pattern + triggers callback
vim.wait(600, function() return #ui.matched > 0 end, 20)
local initial = #ui.matched
local lead = string.rep(" ", ui.lead)
api.nvim_buf_set_lines(ui.input_buf, 0, 1, false, { lead .. ui.prompt .. "init" })
api.nvim_exec_autocmds("TextChangedI", { buffer = ui.input_buf })
vim.wait(800, function() return #ui.matched ~= initial end, 20)
check("TextChangedI → matcher fires → matched changes",
  #ui.matched ~= initial, ("init=%d now=%d"):format(initial, #ui.matched))

-- selected row has line_hl_group=PickerSelBg in sel_ns
ui:set_selected(1)
vim.wait(100)
local found = false
for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })) do
  if m[4] and m[4].line_hl_group == "PickerSelBg" then found = true end
end
check("selected row has PickerSelBg extmark", found)

-- move() updates sel row position
local function sel_row()
  for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })) do
    if m[4] and m[4].line_hl_group == "PickerSelBg" then return m[2] end
  end
end
local r1 = sel_row()
ui:move(1)
local r2 = sel_row()
check("sel row shifts after move(+1)", r1 ~= r2,
  ("r1=%s r2=%s"):format(tostring(r1), tostring(r2)))

handle.teardown()
io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
