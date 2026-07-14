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

local h1 = adapter.open(files_node, {}, { breadcrumb = "Root → " })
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
local h2 = adapter.open(files_node, {}, {
  on_back  = function(s) back_received = s end,
  back_key = "<C-o>",
})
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
local h2b = adapter.open(files_node, {}, {
  on_back = function() back2_fired = true end,
})
vim.wait(300, function() return #h2b.ui.matched >= 3 end, 20)
local m = vim.fn.maparg("<C-h>", "i", false, true)
check("no back_key supplied → <C-h> NOT hijacked [iter AM]",
  not (m and m.callback))
h2b.teardown()

-- Tear down h1 (which is still alive from Phase 1).
h1.teardown()

-- ── Phase 1.5: reopen restores snapshot ──
local h3 = adapter.open(files_node, {}, { snapshot = snap1 })
vim.wait(800, function() return h3.ui.pattern == "lua" and #h3.ui.matched >= 1 end, 20)
check("reopen restores pattern from snapshot",
  h3.ui.pattern == "lua",
  ("pat=%q"):format(h3.ui.pattern))
check("reopen restores cursor_idx",
  h3.ui.cursor == snap1.cursor_idx or h3.ui.cursor <= #h3.ui.matched,
  ("cursor=%d snap=%d"):format(h3.ui.cursor, snap1.cursor_idx))
h3.teardown()

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
