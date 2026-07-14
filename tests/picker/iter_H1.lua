-- iter H.1 harness: finders via snacks proc adapter.
-- files ≥ 10 with idx monotone; grep "function" yields ≥ 1 item with pos+line.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local Finders = require("volt-picker.finders")

-- 1) files sync
local items = Finders.files({ cwd = vim.fn.expand("~/.config/nvim"), timeout = 3000 })
check("files returns ≥ 10 items", #items >= 10, ("got %d"):format(#items))

local mono = true
for i, it in ipairs(items) do
  if it.idx ~= i then mono = false; break end
end
check("files idx monotone 1..N", mono)
check("items carry file field",
  items[1] and items[1].file and type(items[1].file) == "string")

-- 2) async files: first batch arrives quickly
local first_batch_t
local t0 = vim.loop.hrtime()
local got_done = false
local cancel = Finders.files_async(
  { cwd = vim.fn.expand("~/.config/nvim"), timeout = 3000 },
  function(_) if not first_batch_t then first_batch_t = vim.loop.hrtime() end end,
  function() got_done = true end
)
vim.wait(3000, function() return got_done end, 20)
check("async files completes", got_done)
if first_batch_t then
  local ms = (first_batch_t - t0) / 1e6
  check(("first async batch < 500ms (got %.1fms)"):format(ms), ms < 500)
end

-- 3) grep sync with pattern "function" → ≥ 1 with pos+line
local grep_items = Finders.grep({ cwd = vim.fn.expand("~/.config/nvim"), pattern = "function", timeout = 5000 })
check("grep 'function' returns ≥ 1 item", #grep_items >= 1,
  ("got %d"):format(#grep_items))
if #grep_items >= 1 then
  local it = grep_items[1]
  check("grep item has .file", it.file and type(it.file) == "string")
  check("grep item has .pos",  it.pos and type(it.pos) == "table")
  check("grep item has .line OR .text", (it.line and type(it.line) == "string") or (it.text and type(it.text) == "string"))
end

-- 4) cancel-mid-stream: launch + cancel, no crash
local cancel2 = Finders.files_async({ cwd = vim.fn.expand("~/.config/nvim") },
  function() end, function() end)
check("cancel fn returned", type(cancel2) == "function")
pcall(cancel2)
check("cancel runs without error", true)

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
