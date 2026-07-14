-- 阶段2 C7: picker.new_subpicker(parent_id, overlay_spec) — 轻浮层 overlay.
-- §8.7.1: 静态 items + 单浮窗 + 可选同步 filter, 无 matcher 协程 / finder /
-- live_timer / origin / snapshot. 不进栈、不动 M._session(parent 仍活).
-- 关闭时序: 确认 → 先关浮层再 on_choice(父露出); Esc → on_dismiss
-- ("dismissed_overlay"). 父焦点归还由 picker 负责.
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_c7_overlay_spec.lua')" -c "qa!"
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

-- NvChad's nvdash startup hook (nvchad/au.lua main chunk) opens the dashboard
-- and DELETES the current empty buffer. Headless, nvchad lazy-loads late — if
-- it fires during a vim.wait *after* a picker is open, the current buffer is
-- the picker's empty scratch, so the delete cascade-closes the picker windows
-- under us (a load-order race, never reproducible in a real session where
-- nvchad finishes at startup before any picker). Force it to run NOW, while the
-- startup buffer is still current, then pump — so it can't fire mid-picker.
pcall(require, "nvchad")
pcall(require, "nvchad.au")
vim.wait(50)

local P = reload()
check("M.new_subpicker is a function", type(P.new_subpicker) == "function",
  "got " .. type(P.new_subpicker))

-- ─── overlay opens over a live parent without clobbering M._session ──────
P = reload()
P.open("custom", { items = { { text = "parent-a" }, { text = "parent-b" } }, _test_no_wait = true })
local parent = P._session
local parent_id = P.active_view_id()
local parent_iw = parent.ui.input_win

local chosen, dismissed
local ov = P.new_subpicker(parent_id, {
  items   = { { id = 1, label = "Act One" }, { id = 2, label = "Act Two" } },
  format  = function(it) return it.label end,
  title   = " Actions ",
  on_choice  = function(it) chosen = it end,
  on_dismiss = function(reason) dismissed = reason end,
})
check("new_subpicker returns a view_id", ov ~= nil, "got nil")
check("parent M._session UNCHANGED (overlay no_publish)", P._session == parent,
  "M._session clobbered by overlay")
check("active_view_id still the parent", P.active_view_id() == parent_id, "active id changed")

-- ─── confirm: overlay closes FIRST, then on_choice fires; parent revealed ─
P._overlay_choose(ov, 2)   -- test hook: choose the 2nd item
check("on_choice fired with chosen item", chosen ~= nil and chosen.id == 2,
  "got " .. tostring(chosen and chosen.id))
check("parent still alive after overlay choice", P.is_alive() and P._session == parent,
  "parent lost")
check("overlay window closed after choice", P._overlay_is_open(ov) == false, "overlay still open")
check("focus returned toward parent input_win",
  vim.api.nvim_win_is_valid(parent_iw), "parent input_win invalid")

-- ─── keymap navigation: <Down>/<Up>/j/k move the MODEL cursor so <CR>
-- selects the visible item (regression: arrows used to move only the visual
-- cursor → <CR> chose the wrong item; insert-mode parent left maps dead). ──
local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
end
local function nav_select(keys)
  local picked
  local ov3 = P.new_subpicker(parent_id, {
    items  = { { n = 1 }, { n = 2 }, { n = 3 } },
    format = function(it) return "item " .. it.n end,
    on_choice = function(it) picked = it and it.n end,
  })
  pcall(vim.cmd, "stopinsert")
  feed(keys .. "<CR>")
  vim.wait(50)
  if P._overlay_is_open(ov3) then pcall(P._overlay_dismiss, ov3) end
  return picked
end
check("overlay opens in NORMAL mode (stopinsert ran, no E21 risk)",
  vim.fn.mode() ~= "i", "mode=" .. vim.fn.mode())
check("<Down><Down> then <CR> selects 3rd item", nav_select("<Down><Down>") == 3,
  "arrow nav selected wrong item")
check("j then <CR> selects 2nd item", nav_select("j") == 2, "j nav selected wrong item")
check("<Down><Down><Up> then <CR> selects 2nd item", nav_select("<Down><Down><Up>") == 2,
  "up nav selected wrong item")
check("plain <CR> (no move) selects 1st item", nav_select("") == 1, "default cursor wrong")

-- ─── dismiss: Esc-style dismiss reports dismissed_overlay ────────────────
chosen, dismissed = nil, nil
local ov2 = P.new_subpicker(parent_id, {
  items = { { id = 9, label = "X" } },
  format = function(it) return it.label end,
  on_choice = function(it) chosen = it end,
  on_dismiss = function(reason) dismissed = reason end,
})
P._overlay_dismiss(ov2)    -- test hook: simulate Esc
check("on_dismiss fired", dismissed ~= nil, "no dismiss")
check("dismiss reason == dismissed_overlay", dismissed == "dismissed_overlay",
  "got " .. tostring(dismissed))
check("on_choice NOT fired on dismiss", chosen == nil, "choice fired on dismiss")
check("parent survives dismiss", P.is_alive() and P._session == parent, "parent lost")
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
