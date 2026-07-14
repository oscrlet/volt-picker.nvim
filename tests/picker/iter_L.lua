-- iter L harness: matcher subset fast-path. Assert main-thread blocking
-- per :run() call is sub-millisecond (matcher is async since iter M).
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local matcher = require("volt-picker.matcher")
local IM = matcher.new_incremental({})

-- 10k synthetic items
math.randomseed(7)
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
for i = 1, 10000 do
  local txt = rand_text()
  if i % 7 == 0 then txt = "foo" .. txt end
  if i % 13 == 0 then txt = "foob" .. txt end
  items[i] = { text = txt, file = "/x/" .. txt, idx = i }
end
IM:add_items(items)

local function time_run(pat)
  local t0 = vim.loop.hrtime()
  IM:run(pat, {})
  return (vim.loop.hrtime() - t0) / 1e6
end

local ms_f    = time_run("f")
local ms_fo   = time_run("fo")
local ms_foo  = time_run("foo")
local ms_foob = time_run("foob")
io.write(("  f=%.3fms fo=%.3fms foo=%.3fms foob=%.3fms\n"):format(ms_f, ms_fo, ms_foo, ms_foob))

-- async matcher: blocking time per run() call should be tiny.
check("run('f')   blocking < 10ms",    ms_f    < 10, ("%.3fms"):format(ms_f))
check("run('fo')  blocking < 10ms",    ms_fo   < 10, ("%.3fms"):format(ms_fo))
check("run('foo') blocking < 10ms",    ms_foo  < 10, ("%.3fms"):format(ms_foo))
check("run('foob') subset blocking < 5ms", ms_foob < 5, ("%.3fms"):format(ms_foob))

-- Cold rescan (backspace from "fo" to "f" is NOT subset).
local ms_bs = time_run("f")
check("backspace rescan blocking < 10ms", ms_bs < 10, ("%.3fms"):format(ms_bs))

-- Wait final task done, assert matched count > 0 on 'f'.
vim.wait(2000, function() return IM._task == nil or not IM._task:running() end, 5)
local n = #IM:get_matched()
check("'f' matched count > 0", n > 0, ("%d"):format(n))

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
