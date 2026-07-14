-- iter BI — vim.ui.select replacement backed by the volt picker.
--
-- picker.select(items, opts, on_choice) follows the Neovim contract:
-- on_choice(item, idx) on confirm, on_choice(nil) on cancel, format_item
-- controls the display string. The picker open is DEFERRED (vim.schedule)
-- so a nested select (e.g. session-load confirm fired from another picker's
-- callback) doesn't stack floats on the tearing-down parent. The opened
-- handle is published on M._last_select for tests.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, tostring(detail))) end
end

package.path = package.path
  .. ";" .. vim.fn.expand("~/.config/nvim/lua/?.lua")
  .. ";" .. vim.fn.expand("~/.config/nvim/lua/?/init.lua")

local picker = require("volt-picker")
check("select is a function", type(picker.select) == "function")

-- open a select and wait for the deferred handle
local function open_select(items, opts, cb)
  picker._last_select = nil
  picker.select(items, opts, cb)
  vim.wait(400, function()
    return picker._last_select and picker._last_select.ui
      and #picker._last_select.ui.matched >= 1
  end, 10)
  return picker._last_select
end

-- ── selection: on_choice(item, idx) ──
do
  local chosen
  local h = open_select({ "alpha", "bravo", "charlie" }, { prompt = "Pick" },
    function(item, idx) chosen = { item = item, idx = idx } end)
  local entry = h and h.ui and h.ui.matched[2] and h.ui.matched[2].item
  check("select: wrapped entries carry text", entry ~= nil and entry.text == "bravo",
    entry and entry.text)
  if h and entry then h.on_confirm(entry) end
  vim.wait(200, function() return chosen ~= nil end, 10)
  check("select: on_choice(item, idx) on confirm",
    chosen ~= nil and chosen.item == "bravo" and chosen.idx == 2, vim.inspect(chosen))
end

-- ── format_item controls display ──
do
  local h = open_select({ { name = "X" }, { name = "Y" } },
    { format_item = function(it) return "item:" .. it.name end }, function() end)
  local e1 = h and h.ui and h.ui.matched[1] and h.ui.matched[1].item
  check("select: format_item applied", e1 ~= nil and e1.text == "item:X", e1 and e1.text)
  if h then h.teardown() end
  vim.wait(50)
end

-- ── cancel: on_choice(nil) ──
do
  local cancelled = "UNSET"
  local h = open_select({ "a", "b" }, {}, function(item)
    cancelled = (item == nil) and "CANCELLED" or "got"
  end)
  if h and h.teardown then h.teardown() end  -- simulates <Esc> close
  vim.wait(150, function() return cancelled ~= "UNSET" end, 10)
  check("select: on_choice(nil) on cancel", cancelled == "CANCELLED", cancelled)
end

-- ── empty items → on_choice(nil), no picker ──
do
  local got = "UNSET"
  picker.select({}, {}, function(item) got = item == nil and "NIL" or "got" end)
  vim.wait(80, function() return got ~= "UNSET" end, 10)
  check("select: empty items → on_choice(nil)", got == "NIL", got)
end

-- ── on_choice fires exactly once (confirm doesn't also trigger cancel) ──
do
  local count = 0
  local h = open_select({ "one", "two" }, {}, function() count = count + 1 end)
  local entry = h and h.ui and h.ui.matched[1] and h.ui.matched[1].item
  if h and entry then h.on_confirm(entry) end
  vim.wait(150)
  check("select: on_choice fires exactly once", count == 1, ("count=%d"):format(count))
end

-- ── nested select (parent confirm → child select) doesn't stack floats ──
do
  local wins_before = #vim.api.nvim_list_wins()
  local child_done = false
  local parent = open_select({ "sessA" }, { prompt = "parent" }, function()
    -- fired from the parent's confirm — open a nested select like
    -- session.load's Load/Cancel confirm
    open_select({ "Load", "Cancel" }, { prompt = "confirm" }, function(c)
      child_done = (c ~= nil)
    end)
  end)
  local e = parent and parent.ui and parent.ui.matched[1] and parent.ui.matched[1].item
  if parent and e then parent.on_confirm(e) end
  -- let parent tear down + the deferred child open run
  vim.wait(400, function() return picker._last_select and picker._last_select ~= parent end, 10)
  local child = picker._last_select
  check("nested: child select opened after parent",
    child ~= nil and child ~= parent and child.ui ~= nil, "no child handle")
  -- confirm the child
  local ce = child and child.ui and child.ui.matched[1] and child.ui.matched[1].item
  if child and ce then child.on_confirm(ce) end
  vim.wait(200, function() return child_done end, 10)
  check("nested: child choice fires", child_done == true, "child not chosen")
  vim.wait(100)
  -- floats should not have run away (parent closed before child opened)
  check("nested: no float runaway", #vim.api.nvim_list_wins() <= wins_before + 4,
    ("wins=%d before=%d"):format(#vim.api.nvim_list_wins(), wins_before))
end

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
