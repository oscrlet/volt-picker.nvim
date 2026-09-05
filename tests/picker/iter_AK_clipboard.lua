-- iter AK harness — REAL router clipboard node through router_adapter.
-- Verifies the adapter's translation against router.nvim's actual spec
-- shape (not a hand-crafted fake).
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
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
  local saved_buf_set_lines = api.nvim_buf_set_lines
  vim.g.clipboard = memory_clipboard()

  local ok, result = xpcall(body, debug.traceback)

  -- Finally: the body may itself replace either value before failing.
  api.nvim_buf_set_lines = saved_buf_set_lines
  vim.g.clipboard = saved_clipboard

  if not ok then error(result, 0) end
  return result
end

-- Exercise the exceptional cleanup path without consuming one of the 12
-- contract cards below.
do
  local saved_clipboard = vim.g.clipboard
  local saved_buf_set_lines = api.nvim_buf_set_lines
  local marker = "iter_AK_clipboard simulated failure"
  local ok, err = pcall(with_isolated_clipboard, function()
    vim.g.clipboard = memory_clipboard()
    api.nvim_buf_set_lines = function() end
    error(marker, 0)
  end)
  assert(not ok and tostring(err):find(marker, 1, true),
    "protected runner swallowed the simulated error")
  assert(api.nvim_buf_set_lines == saved_buf_set_lines,
    "protected runner did not restore api.nvim_buf_set_lines")
  assert(same_clipboard(vim.g.clipboard, saved_clipboard),
    "protected runner did not restore vim.g.clipboard")
end

with_isolated_clipboard(function()
-- Locate router source, accept either install location.
local router_path
for _, candidate in ipairs({
  "/Users/bytedance/code/neovim/plugins/router.nvim",
  vim.fn.expand("~/.local/share/nvim/lazy/router.nvim"),
}) do
  if vim.fn.isdirectory(candidate) == 1 then router_path = candidate; break end
end
assert(router_path, "router.nvim source not found")

-- Make router require()-able for any internal pcall chains.
vim.opt.rtp:prepend(router_path)
package.path = package.path .. ";" .. router_path .. "/lua/?.lua;" .. router_path .. "/lua/?/init.lua"

-- Use a fresh tmpfile so we don't trample real clipboard history.
vim.env.XDG_DATA_HOME = vim.fn.stdpath("data") .. "/test_router_clip"
vim.fn.mkdir(vim.env.XDG_DATA_HOME, "p")

-- Load the real subtree definition.
local subtree = dofile(router_path .. "/lua/router/tree/clipboard.lua")
assert(subtree and subtree.nodes and subtree.nodes.clipboard,
  "could not load router.tree.clipboard")
local node = subtree.nodes.clipboard
check("router clipboard node loaded",
  node.title and node.items and node.actions and node.picker_opts)

-- Seed the ring directly via TextYankPost so the node's items() returns
-- a deterministic set.
local function yank(text)
  vim.api.nvim_exec_autocmds("TextYankPost", {
    data = { regcontents = { text }, regtype = "v" },
  })
end
-- The autocmd reads vim.v.event; we can't set v.event from lua. Fall back
-- to driving the ring via a normal-mode yank.
vim.fn.setreg("+", "")
vim.cmd("new")
api.nvim_buf_set_lines(0, 0, -1, false, { "alpha", "bravo", "charlie" })
for i = 1, 3 do
  api.nvim_win_set_cursor(0, { i, 0 })
  vim.cmd("normal! yy")
end
vim.cmd("bdelete!")

-- Verify ring has at least our three entries.
local items_pre = node.items()
check(("ring populated: have %d entries (>=3)"):format(#items_pre),
  #items_pre >= 3)

-- Confirm path: capture the paste action.
local pasted
local orig_buf_set_lines = api.nvim_buf_set_lines
api.nvim_buf_set_lines = function(buf, s, e, strict, lines)
  if buf == 0 then pasted = lines end
  return orig_buf_set_lines(buf, s, e, strict, lines)
end

-- Open the picker through the adapter.
local h = adapter.open(node, {})
assert(h, "adapter.open returned nil")
vim.wait(300, function() return #h.ui.matched >= 3 end, 10)
check(("matched count reaches ring size (>=3): %d"):format(#h.ui.matched),
  #h.ui.matched >= 3)

-- iter AN: format wrap. Non-sel: lead pad + content; sel: rail + sel_variant.
local segs = h.ui:_build_item_row(h.ui.matched[1], false)
check("format wrap: non-sel = lead pad + content",
  type(segs) == "table" and #segs == 2
    and segs[1][2] == "PickerListBg"
    and segs[2][2] == "SnacksPickerLabel",
  ("segs=%s"):format(vim.inspect(segs)))

local sel_segs = h.ui:_build_item_row(h.ui.matched[1], true)
check("format wrap: sel = rail + sel_variant(content)",
  type(sel_segs) == "table" and #sel_segs == 2
    and sel_segs[1][2] == "PickerSelRail"
    and sel_segs[2][2] == "PickerSel_SnacksPickerLabel",
  ("sel_segs=%s"):format(vim.inspect(sel_segs)))

-- preview = "item" via picker_opts.preview = "preview".
h.ui:set_selected(1)
h.ui:_render_preview(h.ui:get_selected())
local preview_lines = api.nvim_buf_get_lines(h.ui.preview_buf, 0, -1, false)
local sel_item = h.ui:get_selected()
local first_line = preview_lines[1] or ""
local sel_first  = vim.split(sel_item.text or "", "\n", { plain = true })[1] or ""
check("preview matches selected item's text first line",
  first_line == sel_first,
  ("preview=%q sel=%q"):format(first_line, sel_first))

-- Action: <C-y> after = "stay" — copies to + register.
local function call_map(key)
  local m = vim.fn.maparg(key, "i", false, true)
  if (not m) or (not m.callback) then
    m = vim.fn.maparg(key, "n", false, true)
  end
  if m and m.callback then pcall(m.callback) end
end
vim.fn.setreg("+", "")
call_map("<C-y>")
vim.wait(50)
check("<C-y> stay: + register populated with item text",
  vim.fn.getreg("+") == sel_item.text,
  ("reg=%q text=%q"):format(vim.fn.getreg("+"), sel_item.text or ""))
check("<C-y> stay: picker still alive",
  not h._state.torn_down)

-- Action: <C-d> after = "refresh" — drop the selected entry, ring shrinks.
local before = #h.ui.matched
call_map("<C-d>")
vim.wait(300, function() return #h.ui.matched == before - 1 end, 10)
check("<C-d> refresh: ring shrinks by 1",
  #h.ui.matched == before - 1,
  ("before=%d after=%d"):format(before, #h.ui.matched))
check("<C-d> refresh: picker still alive",
  not h._state.torn_down)

-- Confirm via on_confirm (the adapter wraps it). Verify paste fires.
h.ui:set_selected(1)
local target = h.ui:get_selected()
h.on_confirm(target)
vim.wait(200, function() return pasted ~= nil end, 10)
api.nvim_buf_set_lines = orig_buf_set_lines  -- restore early
check("on_confirm fires paste_item",
  pasted ~= nil,
  ("pasted=%s"):format(vim.inspect(pasted)))
-- adapter.open is a THIN translator (wrap_on_confirm forwards node.on_confirm
-- and does NOT own leaf-close). The close-on-leaf is the ROUTER's job in
-- production: router.open → backend → renderer.actions.confirm calls
-- picker:close() when on_confirm returns nil. The real clipboard node's
-- on_confirm pastes + returns nil, so through the production path the picker
-- closes — but via adapter.open directly it legitimately stays alive. Assert
-- the translator's real contract, not a teardown it never promised. (If
-- adapter.open is ever taught to close-on-leaf, flip this assertion.)
check("adapter.open does NOT auto-close on leaf (close is router's job)",
  not h._state.torn_down,
  "adapter.open unexpectedly tore the session down")

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then error("iter AK clipboard assertions failed", 0) end
end)
