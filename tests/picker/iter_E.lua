-- iter E harness: preview pane + cursorline. Assert preview win/buf exist,
-- preview gets content after selection, content changes when cursor moves.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")

local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = true })
assert(handle, "no handle")
local ui = handle.ui

check("preview_enabled", ui.preview_enabled == true)
check("preview_win valid", api.nvim_win_is_valid(ui.preview_win))
check("preview_buf valid", api.nvim_buf_is_valid(ui.preview_buf))

vim.wait(800, function() return #ui.matched > 5 end, 20)
check("matched > 5 for preview navigation", #ui.matched > 5,
  ("got %d"):format(#ui.matched))

-- preview content for first selection
ui:set_selected(1)
vim.wait(200)
local lines1 = api.nvim_buf_get_lines(ui.preview_buf, 0, -1, false)
check("preview buf has content after set_selected(1)",
  #lines1 > 0 and not (lines1[1] == "" and #lines1 == 1),
  ("preview lines=%d"):format(#lines1))

-- move +5, preview should change
local first_join = table.concat(lines1, "\n")
ui:move(5)
vim.wait(200)
local lines2 = api.nvim_buf_get_lines(ui.preview_buf, 0, -1, false)
local second_join = table.concat(lines2, "\n")
check("preview content changes after move(+5)",
  first_join ~= second_join)

local pw, pb = ui.preview_win, ui.preview_buf
handle.teardown()
check("teardown closes preview_win", not api.nvim_win_is_valid(pw))
check("teardown deletes preview_buf", not api.nvim_buf_is_valid(pb))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
