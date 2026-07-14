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

-- ─── it is a REAL matcher-backed picker (not a static overlay) ───────────
local h = P._menu_handle(mid)
check("menu exposes a matcher (fuzzy-capable)", h ~= nil and h.matcher ~= nil, "no matcher")
check("menu has an input prompt UI", h ~= nil and h.ui ~= nil, "no ui")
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
check("parent still alive after confirm", P.is_alive() and P._session == parent, "parent lost")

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

if P._session and P._session.teardown then pcall(P._session.teardown) end
io.write(("%d/%d PASS\n"):format(pass, pass + fail))
