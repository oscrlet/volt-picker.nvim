-- iter J harness: 3-row item shape (pad/content/pad), sel extmark on middle row.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")
local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = false })
assert(handle)
local ui = handle.ui

-- visible_count math (iter W: list_content_h / 3)
local expected_vc = math.max(1, math.floor(ui.list_content_h / 3))
check("visible_count = floor(list_content_h / 3)",
  ui.visible_count == expected_vc,
  ("got=%d expected=%d"):format(ui.visible_count, expected_vc))

-- list buf has vc*3 lines (iter V: no leading pad row)
check("list buf has visible_count*3 lines",
  api.nvim_buf_line_count(ui.list_buf) == ui.visible_count * 3,
  ("got=%d expected=%d"):format(api.nvim_buf_line_count(ui.list_buf), ui.visible_count * 3))

vim.wait(800, function() return #ui.matched > 3 end, 20)
ui:set_selected(2)
vim.wait(100)

-- iter AA: full-block sel — 3 line_hl_group=PickerSelBg extmarks on
-- rows rel*3, rel*3+1, rel*3+2.
local rel = ui.cursor - ui.top
local rows = {}
for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })) do
  if m[4] and m[4].line_hl_group == "PickerSelBg" then rows[#rows + 1] = m[2] end
end
table.sort(rows)
check("3 sel-bg extmarks (full-block pad/content/pad)",
  #rows == 3, ("count=%d"):format(#rows))
check("sel extmarks span rel*3 .. rel*3+2",
  rows[1] == rel * 3 and rows[2] == rel * 3 + 1 and rows[3] == rel * 3 + 2,
  ("rows=%s expected_base=%d"):format(table.concat(rows, ","), rel * 3))

-- After move(+1): block advances 3 buf rows.
local base_before = rows[1]
ui:move(1)
vim.wait(100)
local rows2 = {}
for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })) do
  if m[4] and m[4].line_hl_group == "PickerSelBg" then rows2[#rows2 + 1] = m[2] end
end
table.sort(rows2)
check("sel block migrates by 3 after move(+1) (or boundary case)",
  rows2[1] ~= nil and (rows2[1] == base_before + 3 or rows2[1] == base_before),
  ("from=%s to=%s"):format(tostring(base_before), tostring(rows2[1])))

handle.teardown()
io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
