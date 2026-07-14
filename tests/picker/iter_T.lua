-- iter T harness (adapted for iter W: labels removed; iter V: trailing pad row dropped).
-- Asserts 3 floats, preview number=true, list buf has visible_count*3 lines, sel offset.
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

-- 3 main floats valid (labels were removed in iter W)
check("input_win valid",   api.nvim_win_is_valid(ui.input_win))
check("list_win valid",    api.nvim_win_is_valid(ui.list_win))
check("preview_win valid", api.nvim_win_is_valid(ui.preview_win))

-- preview line numbers (iter T)
check("preview number=true",     vim.wo[ui.preview_win].number == true)
check("preview numberwidth=4",   vim.wo[ui.preview_win].numberwidth == 4)

-- Buf shapes after iter V (trailing pad dropped):
--   input_buf : 1 line
--   list_buf  : visible_count * 3 lines (no top/bot pad)
check("input_buf has 1 line",
  api.nvim_buf_line_count(ui.input_buf) == 1,
  ("got %d"):format(api.nvim_buf_line_count(ui.input_buf)))
check("list_buf has visible_count*3 lines",
  api.nvim_buf_line_count(ui.list_buf) == ui.visible_count * 3,
  ("got=%d expected=%d"):format(api.nvim_buf_line_count(ui.list_buf), ui.visible_count * 3))

-- Selection at row (cursor - top) * 3 + 1 (middle of 3-row block, iter V).
vim.wait(800, function() return #ui.matched > 3 end, 20)
ui:set_selected(2)
vim.wait(100)
-- iter AA: full-block sel — 3 line_hl_group extmarks at rel*3 .. rel*3+2.
local base = (ui.cursor - ui.top) * 3
local rows = {}
for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.sel_ns, 0, -1, { details = true })) do
  if m[4] and m[4].line_hl_group == "PickerSelBg" then rows[#rows + 1] = m[2] end
end
table.sort(rows)
check("sel block at rel*3 .. rel*3+2",
  #rows == 3 and rows[1] == base and rows[3] == base + 2,
  ("rows=%s base=%d"):format(table.concat(rows, ","), base))

-- Horizontal gap: preview origin at left + 4 cells (iter S geometry)
-- Just sanity-check 3 wins have non-overlapping columns.
local lc = api.nvim_win_get_config(ui.list_win)
local pc = api.nvim_win_get_config(ui.preview_win)
check("preview right of list", pc.col > lc.col + lc.width)

handle.teardown()
io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
