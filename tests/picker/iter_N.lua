-- iter N harness: tick-skip + render prioritization. After run(pat):
--   - all items have item.match_tick == matcher.tick
--   - items with score > 0 are tagged item.match_topk == matcher.tick (top-k)
-- Also adds RENDER-COUNTER guard (Z.7.3) for fast-event-ctx safety.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local matcher = require("volt-picker.matcher")
local IM = matcher.new_incremental({})

math.randomseed(23)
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
for i = 1, 5000 do
  local txt = rand_text()
  if i % 5 == 0 then txt = "foo" .. txt end
  items[i] = { text = txt, file = "/x/" .. txt, idx = i }
end
IM:add_items(items)

-- Run and wait for completion
IM:run("foo", {})
vim.wait(3000, function() return IM._task == nil or not IM._task:running() end, 5)
local tick = IM.tick

-- Pass-coverage: vast majority of items tagged at current tick
local tagged, untagged = 0, 0
for _, it in ipairs(items) do
  if it.match_tick == tick then tagged = tagged + 1 else untagged = untagged + 1 end
end
check("≥ 99% of items have match_tick == current tick",
  tagged / #items >= 0.99,
  ("tagged=%d/%d"):format(tagged, #items))

-- Items with positive score are in top-k (match_topk == tick)
local matched = IM:get_matched()
check("matched count > 0", #matched > 0, ("%d"):format(#matched))
local topk_ok = 0
for _, e in ipairs(matched) do
  if e.item.match_topk == tick then topk_ok = topk_ok + 1 end
end
check("all matched entries have match_topk == tick",
  topk_ok == #matched, ("%d/%d"):format(topk_ok, #matched))

-- Score > 0 implies match_tick == tick
local score_consistent = true
for _, e in ipairs(matched) do
  if e.item.score == 0 or e.item.match_tick ~= tick then
    score_consistent = false; break
  end
end
check("matched items have score > 0 + match_tick == tick", score_consistent)

-- Subset path: after run("foob"), prior non-matchers skip rescore
local prev_tick = IM.tick
IM:run("foob", {})
vim.wait(3000, function() return IM._task == nil or not IM._task:running() end, 5)
check("tick incremented after second run", IM.tick > prev_tick)

-- =======================================================================
-- Render-counter guard (Z.7.3): real picker, type pattern, count
-- ui.redraw_list invocations. > 0 confirms no fast-event-ctx silent fail.
-- =======================================================================
local picker = require("volt-picker")
local api = vim.api
local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = false })
assert(handle)
local ui = handle.ui
local redraw_count = 0
local orig = ui.redraw_list
ui.redraw_list = function(self_)
  redraw_count = redraw_count + 1
  return orig(self_)
end
vim.wait(600, function() return #ui.matched > 5 end, 20)
local lead = string.rep(" ", ui.lead)
api.nvim_buf_set_lines(ui.input_buf, 0, 1, false, { lead .. ui.prompt .. "lua" })
api.nvim_exec_autocmds("TextChangedI", { buffer = ui.input_buf })
vim.wait(600, function() return redraw_count > 0 end, 10)
check("render-counter: redraw_list invoked after pattern", redraw_count > 0,
  ("count=%d"):format(redraw_count))
handle.teardown()

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
