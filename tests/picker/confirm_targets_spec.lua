-- Default confirm targets (no custom on_confirm):
--   • item.file → :edit the file.
--   • item.buf  → jump within an already-loaded buffer (snacks "lines" and
--     other in-buffer sources emit buf + pos, NO file).
-- Regression: <leader>fz (source "lines") items carry buf+pos but no file; the
-- old default confirm only handled item.file → selecting a line tore the picker
-- down and never jumped (cursor stayed put). Also: top-level teardown must
-- stopinsert so confirm/abort return to NORMAL mode (not leak the prompt's
-- insert mode into the editor).
--
-- Run: nvim --headless -c "lua dofile('tests/picker/confirm_targets_spec.lua')" -c "qa!"
pcall(require, "nvchad"); pcall(require, "nvchad.au"); vim.wait(50)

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

-- ─── buf + pos confirm jumps within the live buffer ──────────────────────
local P = reload()
-- A real window showing a real buffer with known lines (the "origin").
-- enew gives a fresh modifiable scratch (the startup buffer may be NvChad's
-- nomodifiable dashboard after nvdash ran).
vim.cmd("enew")
local obuf = vim.api.nvim_get_current_buf()
vim.bo[obuf].modifiable = true
vim.api.nvim_buf_set_lines(obuf, 0, -1, false,
  { "line one", "line two", "line three TARGET", "line four", "line five" })
local owin = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_cursor(owin, { 1, 0 })

-- Open a custom picker whose item mimics a snacks "lines" entry: buf+pos, NO file.
P.open("custom", {
  items = { { text = "line three TARGET", buf = obuf, pos = { 3, 0 } } },
  _test_no_wait = true,
})
local h = P._session and P._session.handle
check("precondition: picker open with a buf+pos item", h ~= nil, "no handle")

-- Drive the default confirm path with the buf+pos item.
h.on_confirm({ text = "line three TARGET", buf = obuf, pos = { 3, 0 } })
vim.wait(150)   -- on_confirm schedules teardown + jump

check("buf+pos confirm tore the picker down", not P.is_alive(), "picker still alive")
check("buf+pos confirm landed in the origin buffer",
  vim.api.nvim_get_current_buf() == obuf,
  "current buf " .. vim.api.nvim_get_current_buf() .. " != " .. obuf)
local cur = vim.api.nvim_win_get_cursor(0)
check("buf+pos confirm JUMPED the cursor to the item line (3)", cur[1] == 3,
  "cursor at line " .. cur[1] .. " expected 3")
check("top-level teardown returned to NORMAL mode (no insert leak)",
  vim.fn.mode() == "n", "mode=" .. vim.fn.mode())

-- ─── new_menu dismisses on <Esc> (preserves retired overlay's ergonomic) ──
P = reload()
P.open("custom", { items = { { text = "p" } }, _test_no_wait = true })
local parent = P._session
local dismissed
local mid = P.new_menu(P.active_view_id(), {
  items = { { text = "A" }, { text = "B" } },
  format = function(it) return it.text end,
  on_dismiss = function(r) dismissed = r end,
})
-- The menu's input buffer should carry an <Esc> mapping (i + n) so a full
-- picker doesn't just exit insert and stay open.
local mh = P._menu_handle(mid)
local ibuf = mh and mh.ui and (mh.ui.input_buf or (mh.ui.input and mh.ui.input.buf))
local has_esc = false
if ibuf then
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(ibuf, "n")) do
    if m.lhs == "<Esc>" or m.lhs == "\27" then has_esc = true end
  end
end
check("menu input buffer has an <Esc> keymap", has_esc, "no <Esc> map on menu input")

-- Driving teardown (what <Esc> calls) fires on_dismiss("dismissed_overlay").
mh.teardown()
vim.wait(80)
check("menu teardown (<Esc> action) fires on_dismiss", dismissed == "dismissed_overlay",
  "got " .. tostring(dismissed))
check("parent survives menu dismiss", P.is_alive() and P._session == parent, "parent lost")
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
