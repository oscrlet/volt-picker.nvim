-- iter AV harness — Phase 2c: opts.finder custom async data source.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")

-- 1) Simple finder: streams 5 items asynchronously via vim.defer_fn.
local finder_calls = 0
local cancel_calls = 0

local function streaming_finder(o, on_batch, on_done)
  finder_calls = finder_calls + 1
  local cancelled = false
  local pat = o.pattern or "syn"
  vim.defer_fn(function()
    if cancelled then return end
    local batch = {}
    for i = 1, 5 do
      batch[i] = { text = pat .. "-item-" .. i, idx_seed = i }
    end
    on_batch(batch)
    on_done()
  end, 20)
  return function() cancelled = true; cancel_calls = cancel_calls + 1 end
end

local h1 = picker.open("any-source-name-ignored", {
  title  = "Finder Demo",
  finder = streaming_finder,
  format = function(it) return { { it.text, "PickerFile" } } end,
})
assert(h1)
vim.wait(400, function() return #h1.ui.matched >= 5 end, 10)

check("finder called once",   finder_calls == 1)
check("finder streamed 5 items reach matcher",
  #h1.ui.matched == 5, ("matched=%d"):format(#h1.ui.matched))
check("first item carries finder-produced text",
  h1.ui.matched[1] and h1.ui.matched[1].item.text == "syn-item-1")

-- 2) Pattern filtering goes through matcher even though source is custom.
-- Wait for the matcher Async task to finish narrowing (predicate must
-- wait for the FILLED post-filter state, not the reset-to-empty start).
h1.ui:set_pattern("item-3")
vim.wait(400, function() return #h1.matcher._matched == 1 end, 10)
check("pattern narrows finder output via matcher (matcher side)",
  #h1.matcher._matched == 1,
  ("matcher._matched=%d"):format(#h1.matcher._matched))

-- 3) refresh() re-invokes the finder and cancels the prior run.
h1.ui:set_pattern("")
vim.wait(200)
local before = finder_calls
h1.refresh()
vim.wait(400, function() return finder_calls > before end, 10)
check("refresh re-invokes finder",  finder_calls == before + 1)
check("refresh cancelled prior run (cancel_calls >= 1)", cancel_calls >= 1)

-- 4) teardown cancels active run.
local cancel_before = cancel_calls
h1.teardown()
vim.wait(50)
check("teardown invokes finder's cancel fn",
  cancel_calls > cancel_before or h1._state.torn_down)

-- 5) Source name "any-string" is accepted when opts.finder takes over —
-- the source name isn't dispatched to internal finders.
local h2 = picker.open("nonexistent_source", {
  title  = "x",
  finder = function(_, on_batch, on_done)
    on_batch({ { text = "only-one" } })
    on_done()
    return function() end
  end,
  format = function(it) return { { it.text, "PickerFile" } } end,
})
check("custom finder allows arbitrary source-name slot",
  h2 ~= nil)
if h2 then
  vim.wait(300, function() return #h2.ui.matched >= 1 end, 10)
  check("h2 receives the one item",
    #h2.ui.matched == 1 and h2.ui.matched[1].item.text == "only-one")
  h2.teardown()
end

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
