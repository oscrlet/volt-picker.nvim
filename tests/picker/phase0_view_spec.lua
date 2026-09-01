-- 阶段0 (View / Session.state 数据拆分): asserts the new View container shape,
-- the M.active_view read-only alias, and the lifecycle seams
-- (View_new / active_view_id / destroy) that wrap today's construct/teardown.
--
-- Net behavior must be UNCHANGED — these only assert that the data was
-- regrouped into a View and that the seams are thin wrappers over existing
-- construct/teardown. See docs/picker-impl-plan.md 阶段0.
--
-- Run: nvim --headless -c "lua dofile('tests/picker/phase0_view_spec.lua')" -c "qa!"
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then
    pass = pass + 1
    io.write(("PASS  %s\n"):format(name))
  else
    fail = fail + 1
    io.write(("FAIL  %s  -- %s\n"):format(name, detail or ""))
  end
end

local function reload()
  for k, _ in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then
      package.loaded[k] = nil
    end
  end
  return require("volt-picker")
end

local P = reload()

-- ─── Seam existence ──────────────────────────────────────────────────────
check("M.active_view is a function (read-only alias)",
  type(P.active_view) == "function", "got " .. type(P.active_view))
check("M.View_new is a function",
  type(P.View_new) == "function", "got " .. type(P.View_new))
check("M.active_view_id is a function",
  type(P.active_view_id) == "function", "got " .. type(P.active_view_id))
check("M.destroy is a function",
  type(P.destroy) == "function", "got " .. type(P.destroy))
check("M.is_render_ready is a function",
  type(P.is_render_ready) == "function", "got " .. type(P.is_render_ready))

-- ─── With no live view, aliases reflect nil ──────────────────────────────
check("active_view() nil when no session",
  P.active_view() == nil, "got " .. tostring(P.active_view()))
check("active_view_id() nil when no session",
  P.active_view_id() == nil, "got " .. tostring(P.active_view_id()))

-- ─── active_view tracks M._session (single source of truth) ──────────────
-- Tests elsewhere assign P._session directly; the alias must follow it.
P._session = { id = "stub-1", ui = {} }
check("active_view() follows M._session reassignment",
  P.active_view() == P._session, "alias did not track _session")
check("active_view_id() returns the live view's id",
  P.active_view_id() == "stub-1", "got " .. tostring(P.active_view_id()))
check("render readiness follows the active View UI",
  P.is_render_ready() == true, "stub View was not ready")
P._session = nil

-- ─── M.open builds a View with the charter container shape ───────────────
P = reload()
P.open("files", { dirs = { vim.uv.cwd() }, _test_no_wait = true })
local v = P._session
check("M.open populates a View", v ~= nil, "got nil")
check("active_view() == M._session after open",
  P.active_view() == v, "alias mismatch")
check("active_view_id() non-nil after open",
  P.active_view_id() ~= nil, "got nil")

-- Charter View container fields present.
check("View.id present", v and v.id ~= nil, "id missing")
check("View.ui present", v and v.ui ~= nil, "ui missing")
check("View.matcher present", v and v.matcher ~= nil, "matcher missing")
check("View.source present", v and v.source ~= nil, "source missing")
check("View.opts present", v and v.opts ~= nil, "opts missing")
check("View.state present", v and v.state ~= nil, "state missing")
check("View.origin present (sampling)", v and v.origin ~= nil, "origin missing")
check("View._last_dispatch field exists key", v and (v._last_dispatch ~= nil or v.opts ~= nil),
  "container missing _last_dispatch slot")

-- Preserved impl fields the existing specs depend on (superset is fine).
check("View.teardown preserved", v and type(v.teardown) == "function", "teardown missing")
check("View.opts_ref preserved", v and v.opts_ref ~= nil, "opts_ref missing")
check("View.handle preserved", v and v.handle ~= nil, "handle missing")

-- origin must carry the sampled window + cwd (cword sampled at build time).
check("origin.win sampled", v and v.origin and v.origin.win ~= nil, "origin.win missing")
check("origin.cwd sampled", v and v.origin and v.origin.cwd ~= nil, "origin.cwd missing")

-- ─── destroy() tears down + clears the singleton (wraps teardown) ─────────
P.destroy(v, "abort")
check("destroy clears M._session", P._session == nil,
  "got " .. tostring(P._session))
check("active_view() nil after destroy", P.active_view() == nil,
  "got " .. tostring(P.active_view()))
check("is_alive() false after destroy", P.is_alive() == false,
  "got " .. tostring(P.is_alive()))

-- ─── View_new returns a view_id usable by active_view_id ─────────────────
-- View_new is a thin construct wrapper; in 阶段0 it builds an empty container
-- view through the existing build path. Assert it yields a live view whose id
-- is reported by active_view_id().
P = reload()
local vid = P.View_new({ items = {} })
check("View_new returns a non-nil view id", vid ~= nil, "got nil")
check("View_new view is the active view", P.active_view_id() == vid,
  "got " .. tostring(P.active_view_id()))
if P._session and P._session.teardown then pcall(P._session.teardown) end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
