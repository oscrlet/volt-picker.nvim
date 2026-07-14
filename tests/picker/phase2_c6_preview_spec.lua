-- 阶段2 C6: preview 三铁律 + 双 nil 孪生坑 (RB-03).
-- 三铁律: 只读 / 不碰 origin_win / 随 view 生灭. 孪生坑: opts.preview 与
-- opts.preview_fn 双 nil 时,preview_fn 必清空 AND preview_src 也必归 nil
-- (二者解耦,不靠读刚赋值的 s.ui.preview_fn 的顺序耦合).
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_c6_preview_spec.lua')" -c "qa!"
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

-- ─── set a preview_fn, then swap to a source with NO preview override ────
-- This is the twin pit: the stale fn AND the stale src must both clear.
local P = reload()
P.open("custom",
  { items = { { text = "a" } }, preview = function() return { "peek" } end, _test_no_wait = true })
local s = P._session
check("precondition: preview_fn set", s.ui.preview_fn ~= nil, "preview_fn nil")
check("precondition: preview_src == fn", s.ui.preview_src == "fn",
  "got " .. tostring(s.ui.preview_src))

-- Swap to a source-mode update with neither opts.preview nor opts.preview_fn.
P.update_session("files", { dirs = { vim.uv.cwd() } })
check("RB-03: stale preview_fn cleared (double-nil)",
  P._session.ui.preview_fn == nil, "preview_fn still set")
check("RB-03 twin-pit: preview_src ALSO cleared (double-nil)",
  P._session.ui.preview_src == nil, "got " .. tostring(P._session.ui.preview_src))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── item-mode preview survives correctly ────────────────────────────────
P = reload()
P.open("custom", { items = { { text = "a" } }, _test_no_wait = true })
P.update_session("custom", { items = { { text = "b" } }, preview = "item", _test_no_wait = true })
check("preview='item' → preview_src == item",
  P._session.ui.preview_src == "item", "got " .. tostring(P._session.ui.preview_src))
check("preview='item' → preview_fn nil", P._session.ui.preview_fn == nil, "fn set")
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── fn-mode set via preview_fn (not opts.preview) ───────────────────────
P = reload()
P.open("custom", { items = { { text = "a" } }, _test_no_wait = true })
P.update_session("custom",
  { items = { { text = "b" } }, preview = "fn", preview_fn = function() return { "x" } end,
    _test_no_wait = true })
check("preview='fn'+preview_fn → src fn", P._session.ui.preview_src == "fn",
  "got " .. tostring(P._session.ui.preview_src))
check("preview='fn'+preview_fn → fn set", P._session.ui.preview_fn ~= nil, "fn nil")
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── 铁律: preview never adopts origin_win ───────────────────────────────
P = reload()
local origin = vim.api.nvim_get_current_win()
P.open("files", { dirs = { vim.uv.cwd() } })
local pw = P._session.ui.preview_win
check("preview_win is its own float, not origin_win",
  pw == nil or pw ~= origin, ("pw=%s origin=%s"):format(tostring(pw), tostring(origin)))
local had_preview_win = P._session.ui.preview_win ~= nil
if P._session and P._session.teardown then pcall(P._session.teardown) end
vim.wait(30, function() return false end)
-- 随 view 生灭: after teardown the preview win is gone.
check("preview_win released on teardown",
  not had_preview_win or not (pw and vim.api.nvim_win_is_valid(pw)),
  "preview_win leaked")

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
