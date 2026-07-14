-- iter M harness: async matcher. main-thread blocking per :run() call < 10ms
-- across forward typing. on_done fires once per terminal pattern.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local matcher = require("volt-picker.matcher")
local IM = matcher.new_incremental({})

math.randomseed(11)
local function rand_text()
  local letters = "abcdefghij"
  local n = math.random(6, 16)
  local t = {}
  for _ = 1, n do
    local i = math.random(1, #letters); t[#t + 1] = letters:sub(i, i)
  end
  return table.concat(t)
end
local items = {}
for i = 1, 30000 do
  local txt = rand_text()
  if i % 7 == 0 then txt = "foo" .. txt end
  if i % 17 == 0 then txt = "foob" .. txt end
  items[i] = { text = txt, file = "/x/" .. txt, idx = i }
end
IM:add_items(items)

local function block_run(pat)
  local t0 = vim.loop.hrtime()
  IM:run(pat, {})
  return (vim.loop.hrtime() - t0) / 1e6
end

local ms = {}
ms.f    = block_run("f")
ms.fo   = block_run("fo")
ms.foo  = block_run("foo")
ms.foob = block_run("foob")
for _, k in ipairs({ "f", "fo", "foo", "foob" }) do
  check(("blocking time run(%q) < 10ms"):format(k), ms[k] < 10,
    ("%.3fms"):format(ms[k]))
end

-- final on_done count parity (let last task finish)
vim.wait(3000, function() return IM._task == nil or not IM._task:running() end, 5)
local n = #IM:get_matched()
check("'foob' matched count > 0", n > 0, ("%d"):format(n))

-- chained run() aborts prior task: on_done fires at most once for final pattern.
local on_done_count = 0
IM:run("f",    {})
IM:run("fo",   {})
IM:run("foo",  {})
IM:run("foob", { on_done = function() on_done_count = on_done_count + 1 end })
vim.wait(3000, function() return on_done_count >= 1 end, 5)
check("chained run() final on_done fired exactly once",
  on_done_count == 1, ("count=%d"):format(on_done_count))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
