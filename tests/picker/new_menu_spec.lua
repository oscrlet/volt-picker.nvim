-- new_menu: 完整 styled volt-picker 菜单(matcher 模糊 + 主 chrome),no_publish
-- 不 clobber 父。用户决策 2026-06-01:action/scope 菜单渲染回退为完整 session
-- (反转章程 §8.2 的渲染形态,菜单仍不进栈/不 clobber 父)。
--
-- 契约同 new_subpicker:{ items, format, title?, keys?, on_choice, on_dismiss? }。
-- 关闭时序:confirm → 先拆菜单露出父 → on_choice;abort → on_dismiss
-- ("dismissed_overlay")。confirm 不触发 on_dismiss(chosen 守卫)。
--
-- Run: nvim --headless -c "lua dofile('tests/picker/new_menu_spec.lua')" -c "qa!"

-- NvChad nvdash 启动钩子(au.lua main chunk)会在空 buffer 时删它 → 若在 picker
-- 开启后的 vim.wait 期间懒加载触发,会级联关掉 picker 窗(纯 headless 加载竞争,
-- 真 session 里 nvchad 启动即跑完)。先强制跑掉,避免 mid-picker 触发。
pcall(require, "nvchad")
pcall(require, "nvchad.au")
vim.wait(50)

local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end
local function reload()
  for k in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  return require("volt-picker")
end

local P = reload()
check("M.new_menu is a function", type(P.new_menu) == "function", "got " .. type(P.new_menu))

-- ─── menu opens over a live parent without clobbering M._session ─────────
P = reload()
P.open("custom", { items = { { text = "parent-a" }, { text = "parent-b" } }, _test_no_wait = true })
local parent = P._session
local parent_id = P.active_view_id()
local parent_cursor = vim.o.guicursor
local transition_begins, transition_finishes = 0, 0
local original_begin = parent.ui._begin_presentation_transition
local original_finish = parent.ui._finish_presentation_transition
parent.ui._begin_presentation_transition = function(self, ...)
  transition_begins = transition_begins + 1
  return original_begin(self, ...)
end
parent.ui._finish_presentation_transition = function(self, ...)
  transition_finishes = transition_finishes + 1
  return original_finish(self, ...)
end

-- Hosts may elevate the published parent after construction (Workbench puts
-- Router on plane 200). A nested menu must sample that LIVE plane instead of
-- falling back to Neovim's default 50, otherwise only whichever child window
-- has focus peeks through while the parent's List hides the menu contents.
for key, win in pairs(parent.ui) do
  if type(key) == "string" and key:match("_win$")
      and type(win) == "number" and vim.api.nvim_win_is_valid(win) then
    local cfg = vim.api.nvim_win_get_config(win)
    if cfg.relative ~= "" then vim.api.nvim_win_set_config(win, { zindex = 200 }) end
  end
end

local chosen, dismissed
local items = {
  { text = "Open in split",  k = "x" },
  { text = "Open in vsplit", k = "v" },
  { text = "Yank file path", k = "y" },
}
local mid = P.new_menu(parent_id, {
  title      = " Actions ",
  items      = items,
  format     = function(it) return it.text end,
  on_choice  = function(it) chosen = it end,
  on_dismiss = function(reason) dismissed = reason end,
})

check("new_menu returns a synthetic menu id", type(mid) == "string" and mid:match("^menu:"),
  "got " .. tostring(mid))
check("parent M._session UNCHANGED (no_publish)", P._session == parent, "M._session clobbered")
check("active_view_id still the parent", P.active_view_id() == parent_id, "active id changed")
check("menu reports open", P._menu_is_open(mid) == true, "menu not open")
check("menu construction preserves the displayed parent without a blank shield",
  transition_begins == 0 and transition_finishes == 0
    and parent.ui._presentation_transition_shield == nil,
  vim.inspect({ begins = transition_begins, finishes = transition_finishes }))
check("complete menu restores the child input cursor policy",
  vim.o.guicursor == parent_cursor, vim.o.guicursor)

-- ─── it is a REAL matcher-backed picker (not a static overlay) ───────────
local h = P._menu_handle(mid)
check("menu exposes a matcher (fuzzy-capable)", h ~= nil and h.matcher ~= nil, "no matcher")
check("menu has an input prompt UI", h ~= nil and h.ui ~= nil, "no ui")
local menu_input_win = h and h.ui.input_win
local menu_list_win = h and h.ui.list_win
local menu_input_buf = h and h.ui.input_buf
local menu_list_buf = h and h.ui.list_buf
local menu_input_z = menu_input_win
    and vim.api.nvim_win_get_config(menu_input_win).zindex or 0
local menu_list_z = menu_list_win
    and vim.api.nvim_win_get_config(menu_list_win).zindex or 0
check("nested menu Input/List stay above an elevated parent",
  menu_input_z > 200 and menu_list_z > 200,
  vim.inspect({ input = menu_input_z, list = menu_list_z, parent = 200 }))
local matched = 0
pcall(function() matched = #h.matcher:get_matched() end)
check("matcher populated all items (volt session, not static list)", matched == #items,
  "matched=" .. matched .. " expected " .. #items)

-- ─── confirm: menu closes FIRST, then on_choice fires; parent survives ───
P._menu_confirm(mid, items[3])    -- choose "Yank file path"
vim.wait(120)                     -- on_confirm runs through vim.schedule
check("on_choice fired with chosen item", chosen ~= nil and chosen.text == "Yank file path",
  "got " .. tostring(chosen and chosen.text))
check("on_dismiss NOT fired on confirm (chosen guard)", dismissed == nil,
  "got " .. tostring(dismissed))
check("menu closed after confirm", P._menu_is_open(mid) == false, "menu still open")
check("confirm destroys every child-menu window",
  menu_input_win and menu_list_win
    and not vim.api.nvim_win_is_valid(menu_input_win)
    and not vim.api.nvim_win_is_valid(menu_list_win),
  vim.inspect({ input = menu_input_win, list = menu_list_win }))
check("confirm wipes every child-menu buffer",
  menu_input_buf and menu_list_buf
    and not vim.api.nvim_buf_is_valid(menu_input_buf)
    and not vim.api.nvim_buf_is_valid(menu_list_buf),
  vim.inspect({ input = menu_input_buf, list = menu_list_buf }))
check("parent still alive after confirm", P.is_alive() and P._session == parent, "parent lost")
check("menu confirm restores parent focus before revealing it",
  transition_begins == 0 and transition_finishes == 0
    and vim.api.nvim_get_current_win() == parent.ui.input_win,
  vim.inspect({ begins = transition_begins, finishes = transition_finishes,
    current = vim.api.nvim_get_current_win(), input = parent.ui.input_win }))
check("menu confirm does not leak the transition cursor",
  vim.o.guicursor == parent_cursor, vim.o.guicursor)

-- ─── dismiss (abort): on_dismiss("dismissed_overlay"), no choice ─────────
chosen, dismissed = nil, nil
local mid2 = P.new_menu(parent_id, {
  items = { { text = "X" } },
  format = function(it) return it.text end,
  on_choice = function(it) chosen = it end,
  on_dismiss = function(reason) dismissed = reason end,
})
P._menu_dismiss(mid2)
vim.wait(120)
check("on_dismiss fired on abort", dismissed ~= nil, "no dismiss")
check("dismiss reason == dismissed_overlay", dismissed == "dismissed_overlay",
  "got " .. tostring(dismissed))
check("on_choice NOT fired on dismiss", chosen == nil, "choice fired on dismiss")
check("parent survives dismiss", P.is_alive() and P._session == parent, "parent lost")
check("menu dismiss reveals the parent without a blank shield",
  transition_begins == 0 and transition_finishes == 0
    and vim.api.nvim_get_current_win() == parent.ui.input_win,
  vim.inspect({ begins = transition_begins, finishes = transition_finishes,
    current = vim.api.nvim_get_current_win(), input = parent.ui.input_win }))

if P._session and P._session.teardown then pcall(P._session.teardown) end

-- Closing a menu must restore the focus owner that opened it. In particular,
-- a Preview-owned parent must not be left with semantic focus=preview while
-- the physical current window has silently moved back to the query input.
local old_columns = vim.o.columns
vim.o.columns = 140
P = reload()
local parent_origin_win = vim.api.nvim_get_current_win()
local parent_dismiss_calls = 0
local ph = P.open("custom", {
  items = { { text = "parent-preview", preview = { text = "preview body" } } },
  preview = "item",
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "preview",
  },
  on_dismiss = function() parent_dismiss_calls = parent_dismiss_calls + 1 end,
  _test_no_wait = true,
})
vim.wait(80)
local preview_parent = P._session
check("Preview owns focus before Action Menu",
  preview_parent and vim.api.nvim_get_current_win() == preview_parent.ui.preview_win)
local mid3 = P.new_menu(P.active_view_id(), {
  items = { { text = "Stay" } },
  on_choice = function() end,
})
P._menu_confirm(mid3)
vim.wait(120)
check("Action Menu restores previous Preview focus owner",
  preview_parent
    and preview_parent.ui.presentation.focus == "preview"
    and vim.api.nvim_get_current_win() == preview_parent.ui.preview_win,
  preview_parent and vim.inspect({
    current = vim.api.nvim_get_current_win(),
    input = preview_parent.ui.input_win,
    preview = preview_parent.ui.preview_win,
    semantic = preview_parent.ui.presentation.focus,
  }) or "parent missing")

-- Dismissal must restore the parent even when the caller has no dismiss
-- callback; focus/mode cleanup is menu lifecycle, not callback side effect.
local mid4 = P.new_menu(P.active_view_id(), {
  items = { { text = "Dismiss without callback" } },
})
vim.api.nvim_set_current_win(parent_origin_win)
P._menu_dismiss(mid4)
vim.wait(120)
check("callback-free dismiss restores Preview owner and normal mode",
  preview_parent
    and preview_parent.ui.presentation.focus == "preview"
    and vim.api.nvim_get_current_win() == preview_parent.ui.preview_win
    and vim.fn.mode():sub(1, 1) ~= "i",
  preview_parent and vim.inspect({
    current = vim.api.nvim_get_current_win(),
    input = preview_parent.ui.input_win,
    preview = preview_parent.ui.preview_win,
    semantic = preview_parent.ui.presentation.focus,
    mode = vim.fn.mode(),
  }) or "parent missing")

-- A nested Action Menu owns Esc before the parent unified Dismiss callback.
-- Exercise the actual child-buffer mapping, not the private teardown hook.
local local_dismiss_reason
local mid5 = P.new_menu(P.active_view_id(), {
  items = { { text = "Local layer" } },
  on_dismiss = function(reason) local_dismiss_reason = reason end,
})
local menu5 = P._menu_handle(mid5)
local menu_esc = vim.fn.maparg("<Esc>", "i", false, true)
assert(type(menu_esc) == "table" and type(menu_esc.callback) == "function")
menu_esc.callback()
vim.wait(120)
check("nested Action Menu consumes Esc before parent Dismiss",
  local_dismiss_reason == "dismissed_overlay"
    and parent_dismiss_calls == 0
    and not P._menu_is_open(mid5)
    and P._session == preview_parent,
  vim.inspect({ local_reason = local_dismiss_reason, parent_calls = parent_dismiss_calls }))
check("nested Action Menu Esc restores Preview focus owner",
  vim.api.nvim_get_current_win() == preview_parent.ui.preview_win
    and preview_parent.ui.presentation.focus == "preview")
if ph and ph.teardown then pcall(ph.teardown) end
vim.o.columns = old_columns

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then vim.cmd("cquit") end
