-- 阶段2 C1: picker.apply(view_id, source, opts, snap, frame_ctx) 单一入口.
-- apply collapses build_session / update_session into one dispatch; build/
-- update become internal branches. Signature takes a view_id (router holds
-- id, not the table). frame_ctx.container ∈ {fresh,reuse,subpicker} (charter
-- §8.6 + frozen contract #1/#2).
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase2_c1_apply_spec.lua')" -c "qa!"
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
check("M.apply is a function", type(P.apply) == "function", "got " .. type(P.apply))

-- ─── apply with container=fresh builds a new view ────────────────────────
P = reload()
local vid = P.apply(nil, "custom",
  { items = { { text = "a" }, { text = "b" }, { text = "c" } }, _test_no_wait = true },
  nil, { container = "fresh" })
check("apply(fresh) returns a view_id", vid ~= nil, "got nil")
check("apply(fresh) view is active", P.active_view_id() == vid, "id mismatch")
check("apply(fresh) populated 3 items",
  #(P._session.ui.matched or {}) == 3, "got " .. tostring(#(P._session.ui.matched or {})))

if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── apply with container=reuse routes to in-place update (same windows) ──
-- Use a source swap (files→buffers) — the existing T6 path proves in-place
-- source swaps preserve windows; this asserts apply ROUTES there, not that
-- it changes content semantics (that's C2+). view_id stays stable.
P = reload()
local fvid = P.apply(nil, "files", { dirs = { vim.uv.cwd() } }, nil, { container = "fresh" })
local fiw = P._session.ui.input_win
local fvid2 = P.apply(fvid, "buffers", { dirs = { vim.uv.cwd() } }, nil, { container = "reuse" })
local sess_after = P._session
check("apply(reuse) keeps same view_id", fvid2 == fvid,
  ("got %s want %s"):format(tostring(fvid2), tostring(fvid)))
check("apply(reuse) session still published", sess_after ~= nil, "M._session nil after reuse")
check("apply(reuse) reuses input_win", sess_after and sess_after.ui.input_win == fiw, "window changed")
check("apply(reuse) source swapped to buffers",
  sess_after and sess_after.source == "buffers", "got " .. tostring(sess_after and sess_after.source))
if P._session and P._session.teardown then pcall(P._session.teardown) end

-- ─── apply default (no frame_ctx) mirrors M.open: build then in-place ────
P = reload()
local v3 = P.apply(nil, "files", { dirs = { vim.uv.cwd() } })
check("apply(no ctx) builds when no live view", v3 ~= nil, "got nil")
local iw3 = P._session.ui.input_win
P.apply(P.active_view_id(), "buffers", { dirs = { vim.uv.cwd() } })
local sess3 = P._session
check("apply(no ctx) updates in place when alive", sess3 and sess3.ui.input_win == iw3, "window changed")
check("apply(no ctx) view_id stable across in-place", P.active_view_id() == v3, "id changed")
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
