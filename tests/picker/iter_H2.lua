-- iter H.2 harness: incremental matcher (add_items) parity with batch
-- filter_sync, and basic perf sanity. Adds RENDER-COUNTER assertion to
-- guard against silent fast-event-ctx regressions (Z.7.3 lesson).
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local matcher = require("volt-picker.matcher")

-- Build 10k synthetic items
math.randomseed(42)
local function rand_text()
  local letters = "abcdefghijklmnop"
  local n = math.random(6, 16)
  local t = {}
  for _ = 1, n do
    local i = math.random(1, #letters)
    t[#t + 1] = letters:sub(i, i)
  end
  return table.concat(t)
end
local items = {}
for i = 1, 10000 do
  local txt = rand_text()
  if i % 50 == 0 then txt = "foo_" .. txt end
  items[i] = { text = txt, file = "/tmp/x/" .. txt, idx = i }
end

-- Sync filter
local M_sync = matcher.new({})
local t0 = vim.loop.hrtime()
local ref = M_sync:filter_sync(items, "foo")
local sync_ms = (vim.loop.hrtime() - t0) / 1e6
check("sync filter_sync produces results", #ref > 0, ("got %d"):format(#ref))

-- Incremental add_items
local IM = matcher.new_incremental({})
IM:run("foo", {})
local t1 = vim.loop.hrtime()
-- batch in chunks of 100
for s = 1, #items, 100 do
  local batch = {}
  for j = s, math.min(s + 99, #items) do batch[#batch + 1] = items[j] end
  IM:add_items(batch)
end
local inc_ms = (vim.loop.hrtime() - t1) / 1e6
local got = IM:get_matched()

check("incremental matched count ≈ sync", math.abs(#got - #ref) <= math.max(2, math.floor(#ref * 0.02)),
  ("inc=%d sync=%d"):format(#got, #ref))
check("first matched item identical idx",
  got[1] and ref[1] and got[1].item.idx == ref[1].item.idx,
  ("got=%s ref=%s"):format(got[1] and got[1].item.idx or "nil", ref[1] and ref[1].item.idx or "nil"))

io.write(("  sync=%.2fms incr=%.2fms (informational)\n"):format(sync_ms, inc_ms))

-- abort / reset roundtrip
IM:reset()
check("reset clears _all_items", #IM._all_items == 0)
check("reset clears _matched",   #IM._matched == 0)

-- =======================================================================
-- Render-counter guard (Z.7.3): wrap ui.redraw_list, type pattern, assert
-- redraw_list invoked > 0 times. Catches fast-event-ctx silent E5560.
-- =======================================================================
local picker = require("volt-picker")
local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = false })
assert(handle)
local ui = handle.ui
local redraw_count = 0
local orig_redraw = ui.redraw_list
ui.redraw_list = function(self_)
  redraw_count = redraw_count + 1
  return orig_redraw(self_)
end
-- inject pattern + drive TextChangedI
vim.wait(400, function() return #ui.matched > 5 end, 20)
local lead = string.rep(" ", ui.lead)
local api = vim.api
api.nvim_buf_set_lines(ui.input_buf, 0, 1, false, { lead .. ui.prompt .. "lua" })
api.nvim_exec_autocmds("TextChangedI", { buffer = ui.input_buf })
vim.wait(600, function() return redraw_count > 0 end, 10)
check("render-counter: redraw_list invoked after pattern typing",
  redraw_count > 0, ("count=%d"):format(redraw_count))
handle.teardown()

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
