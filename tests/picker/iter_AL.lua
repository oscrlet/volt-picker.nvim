-- iter AL harness — Phase 1 (node.source dispatch) + Phase 1.5 (stack
-- snapshot + <C-h> back). Validates the end-to-end navigation path:
-- adapter routes "files"-source node through picker.open("files", ...),
-- captures snapshot, fires on_back, restores on next open.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local adapter = require("volt-picker.router_adapter")

local function memory_clipboard()
  local registers = {
    ["+"] = { lines = {}, regtype = "v" },
    ["*"] = { lines = {}, regtype = "v" },
  }
  local function copy(register)
    return function(lines, regtype)
      registers[register] = {
        lines = vim.deepcopy(lines),
        regtype = regtype,
      }
    end
  end
  local function paste(register)
    return function()
      local value = registers[register]
      return { vim.deepcopy(value.lines), value.regtype }
    end
  end
  return {
    name = "volt-picker-test-memory",
    copy = { ["+"] = copy("+"), ["*"] = copy("*") },
    paste = { ["+"] = paste("+"), ["*"] = paste("*") },
    cache_enabled = 0,
  }
end

local function same_clipboard(left, right)
  if left == nil or right == nil then return left == right end
  return vim.deep_equal(left, right)
end

local function with_isolated_clipboard(body)
  local saved_clipboard = vim.g.clipboard
  local handles = {}
  local function track(handle)
    handles[#handles + 1] = handle
    return handle
  end

  vim.g.clipboard = memory_clipboard()
  local ok, result = xpcall(function() return body(track) end, debug.traceback)

  -- Finally: close every picker the body managed to open, then restore the
  -- process-global provider before propagating the original error.
  for i = #handles, 1, -1 do
    local handle = handles[i]
    if handle and not (handle._state and handle._state.torn_down) then
      pcall(handle.teardown)
    end
  end
  vim.g.clipboard = saved_clipboard

  if not ok then error(result, 0) end
  return result
end

-- Exercise exceptional cleanup without consuming one of the 11 contract
-- cards below.
do
  local saved_clipboard = vim.g.clipboard
  local marker = "iter_AL simulated failure"
  local fake = { _state = { torn_down = false } }
  fake.teardown = function() fake._state.torn_down = true end
  local ok, err = pcall(with_isolated_clipboard, function(track)
    track(fake)
    vim.g.clipboard = memory_clipboard()
    error(marker, 0)
  end)
  assert(not ok and tostring(err):find(marker, 1, true),
    "protected runner swallowed the simulated error")
  assert(fake._state.torn_down,
    "protected runner did not tear down a live handle")
  assert(same_clipboard(vim.g.clipboard, saved_clipboard),
    "protected runner did not restore vim.g.clipboard")
end

with_isolated_clipboard(function(track)
-- ── Phase 1: source = "files" routes through volt's files finder ──
local files_node = {
  title  = "Files",
  source = "files",
  actions = {
    {
      key  = "<C-y>", desc = "yank path",
      run  = function(item) if item and item.file then vim.fn.setreg("+", item.file) end end,
      after = "stay",
    },
  },
}

local h1 = track(adapter.open(files_node, {}, { breadcrumb = "Root → " }))
assert(h1, "adapter.open returned nil for source node")
vim.wait(800, function() return #h1.ui.matched >= 5 end, 20)

check("source node populates from files finder",
  #h1.ui.matched >= 5, ("matched=%d"):format(#h1.ui.matched))
check("breadcrumb prefixed to title",
  (h1.ui.title or ""):find("Root → ", 1, true) ~= nil,
  ("title=%q"):format(h1.ui.title or ""))

-- Action keymap still bound under source mode.
local function call_map(key)
  local m = vim.fn.maparg(key, "i", false, true)
  if not (m and m.callback) then m = vim.fn.maparg(key, "n", false, true) end
  if m and m.callback then pcall(m.callback) end
end
h1.ui:set_selected(2)
vim.fn.setreg("+", "")
call_map("<C-y>")
vim.wait(50)
check("source node action fires (after = stay)",
  vim.fn.getreg("+") ~= "" and not h1._state.torn_down,
  ("reg=%q torn=%s"):format(vim.fn.getreg("+"), tostring(h1._state.torn_down)))

-- ── Phase 1.5: snapshot capture before navigating away ──
h1.ui:set_pattern("lua")
vim.wait(200, function() return h1.ui.pattern == "lua" end, 10)
h1.ui:set_selected(2)
local snap1 = h1.snapshot()
check("snapshot captures pattern",     snap1.pattern == "lua")
check("snapshot captures cursor_idx",  snap1.cursor_idx == 2)
check("snapshot captures top",         type(snap1.top) == "number")

-- ── Phase 1.5: explicit back_key fires on_back with snapshot ──
-- iter AM: <C-h> reserved for insert-mode backspace; callers must pass
-- back_key explicitly. We use <C-o> here as a safe, unused key.
local back_received
local h2 = track(adapter.open(files_node, {}, {
  on_back  = function(s) back_received = s end,
  back_key = "<C-o>",
}))
vim.wait(500, function() return #h2.ui.matched >= 3 end, 20)
h2.ui:set_pattern("config")
vim.wait(100)
local exp_pat = h2.ui.pattern
call_map("<C-o>")
vim.wait(200, function() return back_received ~= nil end, 10)
check("on_back fired with snapshot",
  back_received ~= nil and back_received.pattern == exp_pat,
  ("pat=%q expected=%q"):format(back_received and back_received.pattern or "", exp_pat))
check("picker torn down after back",
  h2._state.torn_down)

-- Without back_key, on_back must NOT auto-bind to <C-h>.
local back2_fired
local h2b = track(adapter.open(files_node, {}, {
  on_back = function() back2_fired = true end,
}))
vim.wait(300, function() return #h2b.ui.matched >= 3 end, 20)
local m = vim.fn.maparg("<C-h>", "i", false, true)
check("no back_key supplied → <C-h> NOT hijacked [iter AM]",
  not (m and m.callback))
h2b.teardown()

-- Tear down h1 (which is still alive from Phase 1).
h1.teardown()

-- ── Phase 1.5: reopen restores snapshot ──
local h3 = track(adapter.open(files_node, {}, { snapshot = snap1 }))
vim.wait(800, function() return h3.ui.pattern == "lua" and #h3.ui.matched >= 1 end, 20)
check("reopen restores pattern from snapshot",
  h3.ui.pattern == "lua",
  ("pat=%q"):format(h3.ui.pattern))

local settled_signature, stable_polls
local settled = vim.wait(1000, function()
  if h3.ui.pattern ~= snap1.pattern or #h3.ui.matched < snap1.cursor_idx then
    settled_signature, stable_polls = nil, 0
    return false
  end
  local identities = {}
  for i, item in ipairs(h3.ui.matched) do
    identities[i] = tostring(item.file or item.text or item.idx or i)
  end
  local signature = table.concat(identities, "\n")
  if signature == settled_signature then
    stable_polls = stable_polls + 1
  else
    settled_signature, stable_polls = signature, 1
  end
  return stable_polls >= 3
end, 20)
check("reopen restores cursor_idx",
  settled and h3.ui.cursor == snap1.cursor_idx,
  ("actual=%d expected=%d count=%d"):format(
    h3.ui.cursor, snap1.cursor_idx, #h3.ui.matched))
h3.teardown()

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then error("iter AL assertions failed", 0) end
end)
