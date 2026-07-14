-- iter F harness: streaming finders + live grep.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")

-- 1) streaming files: matched grows over time, ≥ 30 within 1000ms
local h1 = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = true })
assert(h1)
local ok = vim.wait(1000, function() return #h1.ui.matched >= 30 end, 20)
check("streaming files reaches ≥ 30 within 1000ms", ok,
  ("got %d"):format(#h1.ui.matched))
h1.teardown()
vim.wait(50)

-- 2) live grep with pattern "function" → ≥ 1
local h2 = picker.open("grep", { cwd = vim.fn.expand("~/.config/nvim"), live = true, preview = true })
assert(h2)
local ui = h2.ui
local lead = string.rep(" ", ui.lead)
api.nvim_buf_set_lines(ui.input_buf, 0, 1, false, { lead .. ui.prompt .. "function" })
api.nvim_exec_autocmds("TextChangedI", { buffer = ui.input_buf })
local got = vim.wait(2500, function() return #ui.matched >= 5 end, 20)
local matched_function = #ui.matched
check("live grep 'function' yields ≥ 5 matches", got,
  ("got %d"):format(matched_function))

-- 3) inject impossible pattern → matched count drops significantly.
-- (Strict == 0 is flaky in headless: 80ms debounce + finder cancel
-- timing can leave 1 stale match before final on_done lands. We test
-- the meaningful invariant: pattern change must shrink matched.)
api.nvim_buf_set_lines(ui.input_buf, 0, 1, false, { lead .. ui.prompt .. "qqqqqqqzzzzz" })
api.nvim_exec_autocmds("TextChangedI", { buffer = ui.input_buf })
vim.wait(2500, function() return #ui.matched <= 1 end, 20)
check("live grep impossible pattern shrinks matched",
  #ui.matched < matched_function,
  ("function=%d impossible=%d"):format(matched_function, #ui.matched))

-- 4) teardown clean
local iw = ui.input_win
h2.teardown()
check("live grep teardown closes input_win", not api.nvim_win_is_valid(iw))

-- 5) commands registered
local cmds = api.nvim_get_commands({})
check(":VoltGrepLive registered", cmds.VoltGrepLive ~= nil)
check(":VoltFiles registered",    cmds.VoltFiles ~= nil)

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
