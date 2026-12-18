-- picker/init.lua — orchestrator: finder → matcher → UI.
--
-- Iter I: the UI module now owns the input row.
-- Iter Q: the UI is now a 3-float split (input / list / preview). We continue
-- to wire pattern callbacks via `ui:on_pattern_change(cb)`. The WinClosed
-- pattern below uses `ui.win` (aliased to `ui.input_win`) — when the user
-- closes the focused input float, teardown runs.
--
-- Public surface:
--   require("volt-picker").open(source, opts)
--     source ∈ "files" | "grep" | "buffers" | "recent" | "git_files"
--     opts: cwd, source_root, pattern (grep), title, width, height, live (grep), preview,
--           preview_pct, timeout,
--           presentation = { preview_available, preview_visible,
--                            allocation, list_render, list_density, focus },
--           presentation_keys = { toggle_preview=lhs, cycle_allocation=lhs,
--                                 toggle_focus=lhs, focus_preview=lhs, focus_list=lhs }
--           on_presentation_change = function(flat_presentation_state)

local api = vim.api

local Finders = require("volt-picker.finders")
local Matcher = require("volt-picker.matcher")
local Snacks = require("volt-picker.adapters.snacks")

local M = {}

local function absolute_path(path, base)
  path = vim.fs.normalize(vim.fn.expand(tostring(path)))
  local absolute = path:sub(1, 1) == "/"
    or path:match("^%a:[/\\]") ~= nil
    or path:match("^[/\\][/\\]") ~= nil
  if absolute then return path end
  base = vim.fs.normalize(vim.fn.expand(tostring(base or vim.fn.getcwd())))
  local base_absolute = base:sub(1, 1) == "/"
    or base:match("^%a:[/\\]") ~= nil
    or base:match("^[/\\][/\\]") ~= nil
  if not base_absolute then
    base = vim.fs.normalize(vim.fn.getcwd() .. "/" .. base)
  end
  return vim.fs.normalize(base .. "/" .. path)
end

--- Resolve the semantic root that both the scope chip and Preview identity use.
function M.source_root(source, opts)
  opts = opts or {}
  local root, anchor = opts.source_root, opts.cwd
  if root == nil and type(opts.dirs) == "table" and #opts.dirs == 1 then
    root, anchor = opts.dirs[1], opts.cwd
  end
  if root == nil then
    root, anchor = opts.cwd or vim.fn.getcwd(), vim.fn.getcwd()
  end
  root = absolute_path(root, anchor)
  if source == "git_files" then
    local marker = vim.fs.find(".git", { upward = true, path = root })[1]
    if marker then root = vim.fs.dirname(marker) end
  end
  return root
end

-- iter BL: module-level singleton holding the live picker session so a
-- follow-up M.open() can update in place instead of close+open. Cleared
-- by teardown on genuine exit. See
-- docs/superpowers/plans/2026-05-26-picker-inplace-refresh.md.
--
-- 阶段0 (View/state 拆分): this singleton IS the active View container. Its
-- shape is now documented as the View:
--   View = { id, ui, matcher, origin, source, opts, preview_fn, preview_src,
--            _last_dispatch, state, -- charter container fields
--            opts_ref, handle, teardown, on_pattern_change, on_confirm }
--                                  -- impl fields preserved across the refactor
-- View.origin = { win, buf, cwd, cword, roots } is sampled before UI steals
-- focus and frozen for the view's lifetime. `M._session` is Volt's internal
-- current-View registry and the standalone M.open() compatibility seam.
-- Router owns the opaque handle returned by M.open() and passes that exact
-- handle back for lifecycle operations; it no longer reads this singleton.
-- See docs/picker-impl-plan.md 阶段0 + docs/picker-team-charter.md §8.7.
M._session = nil

-- 阶段0 seam: read-only alias to the active View (the charter's M.active_view).
-- A function (not a field) so it always reflects the live M._session even
-- after a direct reassignment (tests stub M._session = {...}).
function M.active_view()
  return M._session
end

-- 阶段0 seam: id of the active View, or nil. Charter picker.active_view_id().
function M.active_view_id()
  return M._session and M._session.id or nil
end

local function surface_view(handle)
  if handle==nil then return M._session end
  if type(handle)=='table' and type(handle.ui)=='table' then return handle end
  if type(handle)=='table' and M._session and handle.id==M._session.id then return M._session end
end

function M.surface_info(handle)
  return require('volt-picker.surface').info(surface_view(handle))
end

function M.raise_surface(handle,floor)
  return require('volt-picker.surface').raise(surface_view(handle),floor)
end

-- A renderer-facing lifecycle seam: windows may already exist while the
-- debounced Preview is still empty. Backend handoffs use this signal to keep
-- the outgoing generation or a transition shield visible until every region
-- of the incoming View has committed its first render.
function M.is_render_ready(session)
  local view = type(session) == "table" and type(session.ui) == "table"
      and session or M._session
  if not view or type(view.ui) ~= "table" then return false end
  local ui = view.ui
  if type(ui.is_render_ready) == "function" then
    return ui:is_render_ready()
  end
  return ui._preview_render_pending ~= true
end

--- True iff a picker session exists AND both its input buffer and input
--- window are still valid (so the next M.open() can safely update in
--- place instead of building a new session).
function M.is_alive(session)
  local s = M._session
  if session ~= nil then
    local id = type(session) == "table" and session.id or session
    if id == nil or not s or s.id ~= id then return false end
  end
  if not s or not s.ui then return false end
  local b, w = s.ui.input_buf, s.ui.input_win
  return b ~= nil and w ~= nil
      and api.nvim_buf_is_valid(b)
      and api.nvim_win_is_valid(w)
end

-- Sources that require a stateful, window-bound snacks picker and cannot
-- function through volt's headless finder model (they call picker:ref(),
-- picker:close(), open real windows, or depend on session-level state
-- that the ctx stub in finders.lua does not provide).  When M.open() sees
-- one of these it delegates directly to Snacks.picker and returns nil.
M.FALLBACK_SOURCES = {
  explorer           = true,   -- calls picker:ref() for live tree refresh
  -- lsp_config now works through volt: it only needed ctx.picker.main, which
  -- finders.lua's stub now provides (a valid window number).
  -- workspace_explorer removed (P5): replaced by <leader>fE nav entry that
  -- opens files_explore scoped to the ws_session roots via router.scope.
}

local TITLES = {
  files     = " Files ",
  grep      = " Grep ",
  buffers   = " Buffers ",
  recent    = " Recent ",
  git_files = " Git Files ",
}

local STREAMING = {
  files     = "files_async",
  grep      = "grep_async",
  git_files = "git_files_async",
}

-- 阶段2 C3: write a view's _last_dispatch 五元组 {mode,reused_windows,reason}
-- with the RB-02 hard invariant enforced in ONE place: a rebuild MUST reuse
-- windows. A violation is a real logic bug (a rebuild that destroyed windows),
-- surfaced loudly rather than silently passing a flaky RB-02 gate.
-- mode ∈ fresh|in_place|rebuild|subpicker (container/content split per §8.6);
-- reason ∈ query_change|source_swap|live_flip|narrow|nav_open (content-level,
-- NEVER a close reason — those live on router._last_close_reason, §8.8).
local DISPATCH_MODES = { fresh = true, in_place = true, rebuild = true, subpicker = true }
local function set_dispatch(view, mode, reused_windows, reason)
  assert(DISPATCH_MODES[mode], "picker: invalid dispatch mode " .. tostring(mode))
  assert(not (mode == "rebuild") or reused_windows == true,
    "picker RB-02 invariant: rebuild must reuse windows")
  view._last_dispatch = { mode = mode, reused_windows = reused_windows, reason = reason }
end
M._set_dispatch = set_dispatch  -- test/observability hook

-- 阶段2 C6 (RB-03 twin-pit): derive (preview_fn, preview_src) from opts in ONE
-- place, decoupled from each other and from assignment order. Both build and
-- in-place dispatch use this so a function in opts.preview, an explicit
-- "item"/"fn" string, or a double-nil all resolve identically.
--   - opts.preview is a function  → fn = it,            src = "fn"
--   - opts.preview_fn is set      → fn = opts.preview_fn, src = "fn"
--   - opts.preview "item"|"preview" → fn = nil,          src = "item"
--   - else (incl. BOTH nil, bool)  → fn = nil,           src = nil  (twin-pit)
-- Returns fn, src — the caller assigns both atomically; src never reads the
-- just-assigned fn (the old fragile coupling).
local function resolve_preview(opts)
  if type(opts.preview) == "function" then
    return opts.preview, "fn"
  elseif type(opts.preview_fn) == "function" then
    return opts.preview_fn, "fn"
  elseif opts.preview == "text" then
    return nil, "text"
  elseif opts.preview == "item" or opts.preview == "preview" then
    return nil, "item"
  else
    return nil, nil
  end
end

-- A styled child menu replaces only the parent's List region. Reusing the
-- normal Picker renderer is fine, but centering another default-width Picker
-- would allocate a second Preview and cover the live parent Preview.
local function child_menu_layout(parent_ui)
  local layout = { preview = false }
  if not (parent_ui and parent_ui.input_win
      and api.nvim_win_is_valid(parent_ui.input_win)) then
    return layout
  end
  local pos = api.nvim_win_get_position(parent_ui.input_win)
  layout.width = math.max(3, (parent_ui.left_w or parent_ui.width or 1) + 2)
  layout.height = parent_ui.height
  layout.origin = {
    row = math.max(0, pos[1] - 1),
    col = math.max(0, pos[2]),
  }
  return layout
end

-- Explicit compatibility handoff for window-bound Snacks sources. This is a
-- container replacement, not a Volt content rebuild: Router normally handles
-- it in router.backends.volt before reaching M.open(), while standalone Volt
-- callers use this seam directly.
local function open_fallback(source, opts)
  local provider = type(_G.Snacks) == "table" and _G.Snacks.picker or nil
  if provider then
    local sp_opts = {}
    if opts.cwd     then sp_opts.cwd     = opts.cwd     end
    if opts.dirs    then sp_opts.dirs    = opts.dirs    end
    if opts.pattern then sp_opts.pattern = opts.pattern end
    if type(provider) == "function" then
      return provider(source, sp_opts)
    elseif type(provider.pick) == "function" then
      return provider.pick(source, sp_opts)
    end
  end
  vim.notify("picker: fallback source '" .. source
    .. "' requires Snacks.picker (not loaded)", vim.log.levels.WARN)
  return nil
end
M._resolve_preview = resolve_preview  -- test/observability hook

--- 阶段2 C0: source resolution + dispatch + on_pattern_change (re)binding,
--- extracted so BOTH build_session (initial fill) and the in-place update
--- path can drive a view's content pipeline against an ALREADY-CONSTRUCTED
--- view (ui/matcher/state/opts_ref present). This is the lever for C2:
--- because on_pattern_change is now stored on the view and re-selectable
--- here, a live<->standard grep flip no longer needs teardown+rebuild.
---
--- Pure refactor — the resolution/dispatch/handler logic is byte-for-byte
--- the same that build_session ran inline pre-C0; it only reads/writes the
--- view's mutable dispatch state (state.items / state.live_timer /
--- state.cancel_finder) instead of build-local upvalues.
---
-- Apply the QUERY half of a router snapshot to the input box. Forward/back
-- navigation (and the initial open) send snapshot.prompt / pattern = "" to
-- CLEAR the search box — crossing a layer means the previous list's filter no
-- longer applies. An explicit non-empty value seeds it; nil/absent leaves the
-- current input untouched (a pure in-place re-dispatch preserves the prompt).
-- set_pattern also updates UI.pattern, so the matcher run that follows scores
-- against the new (often empty) query instead of the stale text. Used by both
-- build_session (first open) and update_session (every in-place transition).
local function apply_snapshot_query(ui, snap)
  if type(snap) ~= "table" then return end
  local q, present
  if type(snap.query) == "table" then
    q, present = snap.query.pattern, true
  elseif snap.prompt ~= nil then
    q, present = snap.prompt, true
  elseif snap.pattern ~= nil then
    q, present = snap.pattern, true
  end
  if present then pcall(ui.set_pattern, ui, q or "") end
end

--- @param view table   { ui, matcher, state, opts_ref }
--- @param source string|nil
--- @param opts table
--- @return table|nil    descriptor { custom, custom_finder, live } or nil on
---                      a hard resolution failure (unknown source / bad grep)
local function populate_session(view, source, opts)
  local ui, matcher, state = view.ui, view.matcher, view.state
  if opts.live_finder then
    return require("volt-picker.live").bind(view, opts)
  end
  local Finders = require("volt-picker.finders")

  -- ── Source resolution (was build_session 128-205) ─────────────────────
  local custom         = opts.items ~= nil
  local custom_finder  = type(opts.finder) == "function"

  -- iter AY: grep auto-live.
  if not custom and not custom_finder
      and source == "grep" and opts.live == nil
      and (not opts.pattern or opts.pattern == "") then
    opts.live = true
  end

  local sync_finder, async_finder, async_name, live
  if custom_finder then
    async_finder = opts.finder
    live = opts.live == true
    if type(source) == "string" and source ~= "custom"
        and not Finders[source] and not STREAMING[source]
        and opts.format == nil and opts.snacks_format == nil then
      opts.snacks_format = source
    end
  elseif not custom then
    sync_finder  = Finders[source]
    async_name   = STREAMING[source]
    async_finder = async_name and Finders[async_name]
    live = opts.live == true and source == "grep"

    if not sync_finder and not async_finder and Finders.snacks_async then
      async_name = "snacks:" .. source
      async_finder = function(_opts, on_batch, on_done)
        local cancel, err = Finders.snacks_async(source, _opts, on_batch, on_done)
        if err then vim.notify("picker: " .. err, vim.log.levels.WARN) end
        return cancel
      end
      if opts.format == nil and opts.snacks_format == nil then
        opts.snacks_format = source
      end
      local srcs = Snacks.sources()
      if type(srcs) == "table" and type(srcs[source]) == "table"
          and type(srcs[source].confirm) == "function" then
        opts._snacks_confirm = srcs[source].confirm
      end
    end

    if not sync_finder and not async_finder then
      vim.notify("picker: unknown source '" .. tostring(source) .. "'", vim.log.levels.WARN)
      return nil
    end
  end

  -- Non-live grep still requires a pattern (legacy contract).
  if not custom and not custom_finder
      and source == "grep" and not live
      and (not opts.pattern or opts.pattern == "") then
    vim.notify("picker: grep requires opts.pattern (use live = true for interactive grep)",
      vim.log.levels.WARN)
    return nil
  end

  -- ── append_batch + custom helpers (read/write view.state.items) ───────
  local function append_batch(batch)
    if state.torn_down then return end
    local items = state.items
    for _, it in ipairs(batch) do
      it.idx = #items + 1
      items[#items + 1] = it
    end
    matcher:add_items(batch)
    vim.schedule(function()
      if state.torn_down then return end
      ui:set_matched(matcher:get_matched())
    end)
  end

  local function resolve_custom_items()
    local src = opts.items
    if type(src) == "function" then
      local ok, r = pcall(src)
      return (ok and type(r) == "table") and r or {}
    end
    return src or {}
  end

  local function populate_custom()
    matcher:abort()
    matcher:reset()
    local items = resolve_custom_items()
    for i, it in ipairs(items) do it.idx = i end
    matcher:add_items(items)
    state.items = items
  end

  -- ── Pattern-change handlers (was build_session 428-498) ───────────────
  -- live grep: pattern → finder (cancel previous, re-run rg). 80ms debounce.
  local function on_pattern_change_live(pattern)
    if state.torn_down then return end
    if state.live_timer then
      pcall(function() state.live_timer:stop(); state.live_timer:close() end)
      state.live_timer = nil
    end
    state.live_timer = vim.defer_fn(function()
      state.live_timer = nil
      if state.torn_down then return end
      pattern = pattern or ui:get_pattern()
      if state.cancel_finder then
        pcall(state.cancel_finder); state.cancel_finder = nil
      end
      state.items = {}
      matcher:abort()
      matcher:reset()
      matcher:run("")
      if pattern == "" then
        ui:set_matched(matcher:get_matched())
        return
      end
      state.cancel_finder = Finders.grep_async(
        { cwd = opts.cwd, dirs = opts.dirs, pattern = pattern, timeout = opts.timeout },
        function(batch)
          if state.torn_down then return end
          local items = state.items
          for _, it in ipairs(batch) do
            it.idx = #items + 1
            items[#items + 1] = it
          end
          matcher:add_items(batch)
          ui:set_matched(matcher:get_matched())
        end,
        function()
          if state.torn_down then return end
          ui:set_matched(matcher:get_matched())
        end
      )
    end, 80)
  end

  local function on_pattern_change_standard(pattern)
    if state.torn_down then return end
    pattern = pattern or ui:get_pattern()
    matcher:run(pattern, {
      on_partial = function(matched)
        if state.torn_down then return end
        ui:set_matched(matched)
      end,
      on_done = function(matched)
        if state.torn_down then return end
        ui:set_matched(matched)
      end,
    })
  end

  local on_pattern_change = live and on_pattern_change_live or on_pattern_change_standard
  view.on_pattern_change = on_pattern_change
  ui:on_pattern_change(on_pattern_change)

  -- ── Initial population (was build_session 342-374) ────────────────────
  if custom then
    populate_custom()
    if not opts._test_no_wait then vim.wait(50) end
  elseif live then
    state.items = {}
    -- no initial finder call; items stays empty
  elseif async_finder then
    state.items = {}
    state.cancel_finder = async_finder(
      { cwd = opts.cwd, dirs = opts.dirs, pattern = opts.pattern, timeout = opts.timeout,
        search = opts.search, origin_win = state.origin_win },
      append_batch,
      function()
        state.finder_done = true
        if view.on_pattern_change then view.on_pattern_change(ui:get_pattern()) end
      end
    )
    -- Router also wraps synchronous results in a finder. Do not yield after
    -- on_done: refresh callbacks could open a second, unowned picker before
    -- build_session has published this one.
    if not state.finder_done and not opts._test_no_wait then
      vim.wait(300, function() return #(state.items or {}) > 0 or state.finder_done end)
      if custom_finder and not state.finder_done then vim.wait(50) end
    end
  else
    local items = sync_finder({ cwd = opts.cwd, pattern = opts.pattern, timeout = opts.timeout })
    state.items = items or {}
    matcher:add_items(state.items)
  end

  -- 阶段2 PC-1.6: refresh_dispatch is the IN-VIEW re-fetch path used by
  -- run_action(after="refresh") — it re-runs the SAME source pipeline against
  -- the live view (custom re-resolve / custom_finder re-invoke) without a
  -- source swap. This is distinct from handle.refresh, which the publish step
  -- late-binds to route through update_session(s.source, s.opts) so router
  -- actions re-dispatch the CURRENT (possibly swapped) source. Two entry
  -- points, two semantics: run_action wants "re-pull my items"; router wants
  -- "re-apply the current node". Both are live; neither is dead code.
  view.refresh_dispatch = {
    custom = custom, custom_finder = custom_finder, live = live,
    async_finder = async_finder, append_batch = append_batch,
    populate_custom = populate_custom,
  }
  return { custom = custom, custom_finder = custom_finder, live = live }
end

-- 阶段2 C0: test hook — drive populate_session against a live view without
-- going through build/update. Used by phase2_c0_populate_spec.
function M._populate_session(view, source, opts)
  return populate_session(view, source, opts or {})
end

---@param source string
---@param opts table?
--- iter BL: extracted from M.open. Builds a fresh picker session end-to-end
--- and publishes it as M._session for later in-place update by M.open's reuse
--- dispatch. Returns the concrete Volt or compatibility-backend handle (nil
--- only on resolution/provider errors).
local function build_session(source, opts)
  opts = opts or {}
  opts.source_root = M.source_root(source, opts)

  -- iter BK: fallback — window/state-bound snacks sources that cannot work
  -- through volt's headless finder model.  Delegate to the real interactive
  -- Snacks.picker so the source gets its full picker object (ref, close, …).
  -- Forward only safe, position-independent opts (cwd / dirs / pattern) so
  -- volt-specific keys (on_confirm, finder, items, …) don't bleed in.
  if type(source) == "string" and M.FALLBACK_SOURCES[source] then
    return open_fallback(source, opts)
  end

  -- iter AK (Phase-0): custom-items mode. opts.items (table | fn).
  -- iter AV (Phase 2c): caller-supplied async finder.
  -- 阶段2 C0: source resolution + finder dispatch + on_pattern_change binding
  -- now live in populate_session (called below, after the UI/state skeleton
  -- is built). build_session keeps only the build-once construction. These
  -- two flags are still needed early for build-only branches (FILE_SOURCES
  -- default actions); they are side-effect-free.
  local custom         = opts.items ~= nil
  local custom_finder  = type(opts.finder) == "function"

  -- iter BL (closure-staleness fix): all closures that need to read
  -- caller-supplied callbacks (on_confirm, on_close, on_action_menu, actions,
  -- _snacks_confirm, …) read through `opts_ref.current.<field>` instead of
  -- the `opts` upvalue. update_session swaps `opts_ref.current = opts`
  -- before re-dispatching so action-menu / confirm / on_close all see the
  -- new caller's intent (T7 router renderer wiring). Direct `opts.<field>`
  -- reads remain for fields consumed only at build time (titles, formats,
  -- preview wiring, snapshot, etc.) — those don't survive into closures.
  local opts_ref = { current = opts }

  local matcher = Matcher.new_incremental({})
  local preview_enabled = opts.preview
  if preview_enabled == nil then preview_enabled = true end

  -- 阶段2 C6 (RB-03 twin-pit): derive preview_fn + preview_src together so a
  -- function in opts.preview wires fn (not src) correctly at build time too.
  -- Pre-C6 build passed preview_src = opts.preview, so a function landed in
  -- preview_src and preview_fn stayed nil — the build-time twin-pit.
  local build_preview_fn, build_preview_src = resolve_preview(opts)

  -- Configuration can run before the host theme. Load the renderer only when
  -- presenting a view, so derived border colors see the settled palette.
  local ui = require("volt-picker.ui").new({
    width       = opts.width,
    height      = opts.height,
    zindex      = opts.zindex,
    title       = opts.title or TITLES[source] or " Picker ",
    preview     = preview_enabled,
    preview_pct = opts.preview_pct,
    origin      = opts.origin,
    format      = opts.format,         -- iter AK: custom row renderer
    snacks_format = opts.snacks_format, -- iter BG: drive snacks formatter for this source
    preview_src = build_preview_src,   -- "item" | "fn" | "text" | nil
    preview_fn  = build_preview_fn,    -- iter BG / C6: dir_peek/node_peek fn | nil
    source_root = opts.source_root,
    presentation = opts.presentation
      or (type(opts.snapshot) == "table" and opts.snapshot.presentation or nil),
    preview_text = opts.preview_text,
    presentation_keys = opts.presentation_keys,
    on_presentation_change = opts.on_presentation_change,
    on_presentation_action = opts.on_presentation_action,
    on_presentation_context = opts.on_presentation_context,
    on_dismiss = opts.on_dismiss,
    -- iter AP: status = { left, right }. A function is resolved at open.
    status          = type(opts.status) == "function" and opts.status() or opts.status,
    status_position = opts.status_position,
    hints           = opts.hints,
  })

  local state = {
    torn_down     = false,
    cancel_finder = nil,
    finder_done   = false,
    -- 阶段2 C0: dispatch-mutable item buffer lives on state so populate_session
    -- (build + future rebuild) and the build-only closures (refresh/on_confirm)
    -- all read the same live array instead of a build-local upvalue.
    items         = {},
    -- iter BL: nested sub-pickers (action menu / vim.ui.select) set this
    -- via opts._internal_nested so their teardown doesn't clobber the
    -- parent's M._session pointer. Set early (before any autocmd could
    -- trigger teardown) to close the window where the flag is still nil.
    no_publish    = opts._internal_nested == true,
    -- Capture the originating window BEFORE UI.new steals focus. Snacks
    -- sources like grep_word resolve their search term via ctx.picker:word(),
    -- which finders.lua/ctx_for derives from `nvim_get_current_win()`. On a
    -- subsequent update_session (e.g. go_back from a narrowed pick_from_current
    -- frame), the picker is already focused — cword reads empty, the source
    -- returns no batches, and the matcher keeps the prior frame's items.
    -- Threading this origin into the async dispatch lets ctx_for resolve
    -- cword against the user's real buffer at any later point in the
    -- session's lifetime.
    origin_win    = vim.api.nvim_get_current_win(),
  }

  -- 阶段0: structured origin sampled BEFORE UI.new steals focus, frozen for
  -- the view's lifetime. Mirrors state.origin_win (kept for the existing async
  -- dispatch wiring); origin.win is the same handle. cword/roots are sampled
  -- here too so later in-place updates never read them against the focused
  -- picker window. Pure data capture — no behavior change in 阶段0.
  -- See docs/picker-team-charter.md §8.7 (View.origin = {win,buf,cwd,cword,roots}).
  local origin = {
    win   = state.origin_win,
    buf   = vim.api.nvim_get_current_buf(),
    cwd   = vim.fn.getcwd(),
    cword = Finders.origin_word(state.origin_win),
    roots = opts.dirs or opts.roots or nil,
  }

  -- 阶段0: stable view identity. Used by active_view_id() and (阶段2+) by
  -- router to hold a view handle instead of the table itself.
  M._view_seq = (M._view_seq or 0) + 1
  local view_id = M._view_seq

  local function cancel_active_finder()
    if state.cancel_finder then
      pcall(state.cancel_finder)
      state.cancel_finder = nil
    end
  end

  local function teardown()
    if state.torn_down then return end
    state.torn_down = true
    cancel_active_finder()
    pcall(function() matcher:abort() end)
    pcall(function() ui:close() end)
    -- The input window was in insert mode (prompt focus). Closing it returns
    -- focus to the origin editor window, but the editor would inherit insert
    -- mode → after a confirm (file/line jump) or abort you'd land in insert and
    -- typed keys would mutate the buffer. Return to normal mode. Guarded to the
    -- TOP-LEVEL picker only: a nested no_publish menu closing must leave the
    -- parent picker's prompt in insert so it stays filterable.
    if not state.no_publish then pcall(vim.cmd, "stopinsert") end
    -- iter BE / 阶段2 PC-1.2: notify caller the picker closed, passing the
    -- close reason (§8.3: "picker 通知关闭、reason 它传来"). picker.destroy
    -- stashes the router-supplied reason on the published view as
    -- _destroy_reason; forward it so backend's on_close no longer has to
    -- consume/back-fill a nil. Genuine user-close (WinClosed) carries nil →
    -- router treats absent reason as a real exit.
    local on_close_cb = opts_ref.current.on_close
    if on_close_cb then
      local reason = M._session and M._session._destroy_reason or nil
      vim.schedule(function() pcall(on_close_cb, reason, view_id) end)
    end
    -- iter BL: drop the singleton so the next M.open() builds fresh.
    -- Nested sub-pickers (action menu / vim.ui.select) never published
    -- themselves; their teardown must not nil out the parent's pointer.
    -- Clear only Volt's internal registry. Router owns the returned handle and
    -- clears its own active-session slot before invoking destroy().
    if not state.no_publish then
      M._session = nil
    end
  end

  -- 阶段2 C0: the view skeleton. populate_session drives source resolution +
  -- dispatch + on_pattern_change binding against it; build-only closures
  -- below read view.on_pattern_change / view.refresh_dispatch / state.items.
  local view = { ui = ui, matcher = matcher, state = state, opts_ref = opts_ref }

  -- ─── Initial population (阶段2 C0: delegated to populate_session) ─────────
  -- Source resolution + finder dispatch + on_pattern_change selection/bind
  -- all happen here, against the view skeleton built above. Returns the
  -- resolution descriptor (custom/custom_finder/live) for build-only branches.
  local desc = populate_session(view, source, opts)
  if not desc then
    -- Hard resolution failure (unknown source / non-live grep w/o pattern):
    -- populate_session already notified. Tear down the half-built UI so we
    -- don't leak an empty picker, and return nil (pre-C0 returned early
    -- before UI.new; now UI exists, so close it).
    pcall(function() ui:close() end)
    return nil
  end
  custom        = desc.custom
  custom_finder = desc.custom_finder
  local live    = desc.live

  -- iter BG: snacks_format may have been derived during resolution; it is
  -- read live by UI:_build_item_row, so assigning post-populate (before
  -- open) is equivalent to passing it at UI.new.
  ui.snacks_format = opts.snacks_format

  ui:set_matched(matcher:get_matched())
  ui:open()
  pcall(function() ui:set_preview(ui:get_selected()) end)

  ui:on_change(function(item)
    pcall(function() ui:set_preview(item) end)
  end)

  -- iter AK: opts.on_confirm replaces the default file-edit behavior.
  -- Used by router custom-item nodes (clipboard paste, action runner, …).
  --
  -- iter BL: do NOT auto-teardown before invoking cb. Pass `teardown` as
  -- the 2nd arg; cb chooses whether to call it. Navigation cbs (router
  -- child-select, root → sub-node, change-scope from action menu, …) skip
  -- close so the singleton survives and the next router.open routes
  -- through update_session in place. Leaf cbs (file edit, clipboard
  -- paste, …) call the close fn to genuinely close the picker.
  local function on_confirm(item)
    local cur = opts_ref.current
    if cur.on_confirm then
      local cb = cur.on_confirm
      -- A text editor must receive keys already queued after Enter. Ordinary
      -- navigation and selection still run outside the key mapping.
      if cur.confirm_inline then return cb(item, teardown) end
      vim.schedule(function() pcall(cb, item, teardown) end)
      return
    end
    -- iter BB: snacks source confirm fallback (meta.pickers opens the
    -- chosen picker, etc.). snacks signature is (picker, item); pass a
    -- close-stub since we tear down ourselves.
    if cur._snacks_confirm then
      local sc = cur._snacks_confirm
      teardown()
      vim.schedule(function()
        pcall(sc, { close = function() end }, item)
      end)
      return
    end
    -- Two confirm targets for the default (no custom cb) path:
    --   • item.file → :edit the file (files/grep/…).
    --   • item.buf  → jump within an already-loaded buffer (snacks "lines" and
    --     other in-buffer sources emit buf + pos, NO file). Without this branch
    --     a lines pick just tore the picker down and never jumped (bug: select
    --     a line → cursor stays put). teardown returns focus to the origin
    --     window (which shows the source buffer), so we only switch buffers if
    --     it somehow differs, then set the cursor.
    if not item or (not item.file and not item.buf) then
      teardown()
      return
    end
    teardown()
    require("volt-picker.location").jump(item, state.origin_win)
  end

  ui:on_select(on_confirm)

  -- 阶段2 C0: on_pattern_change_live / on_pattern_change_standard are now
  -- defined and selected inside populate_session (called above), which stored
  -- the chosen handler on view.on_pattern_change and bound it to the UI.
  -- The live-grep debounce timer lives on state.live_timer; the live finder
  -- closure appends into state.items. Build-only closures read these via
  -- `view.on_pattern_change` / `view.refresh_dispatch` / `state.items`.

  -- WinClosed on the picker float → teardown.
  if ui.win then
    api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(ui.win),
      callback = function() teardown() end,
    })
  end

  local handle
  -- iter AK/AV: refresh re-populates items.
  --   custom mode        → re-call opts.items() and re-feed matcher.
  --   custom_finder mode → cancel + re-invoke opts.finder.
  -- Other sources don't refresh (their items came from a one-shot call).
  local function refresh()
    if state.torn_down then return end
    -- 阶段2 C0: re-dispatch through the descriptor populate_session stored on
    -- the view (populate_custom / append_batch / async_finder), so refresh
    -- and the build/rebuild dispatch share one source of truth.
    local rd = view.refresh_dispatch
    if not rd then return end
    if rd.live_finder then
      view.on_pattern_change(ui:get_pattern())
    elseif rd.custom then
      rd.populate_custom()
      view.on_pattern_change(ui:get_pattern())
    elseif rd.custom_finder then
      cancel_active_finder()
      pcall(function() matcher:abort() end)
      state.items = {}
      matcher:reset()
      state.cancel_finder = rd.async_finder(
        { cwd = opts.cwd, pattern = opts.pattern, timeout = opts.timeout },
        rd.append_batch,
        function()
          state.finder_done = true
          view.on_pattern_change(ui:get_pattern())
        end
      )
    end
  end

  -- iter AK: shared action runner. Each action:
  --   { key = "<C-d>", desc = "...", run = fn(item), after = "stay" | "refresh" | "close" | nil }
  -- iter BL: after-mode semantics for in-place picker refresh —
  --   stay     : run inline, no teardown
  --   refresh  : run inline, no teardown, re-resolve items
  --   close    : teardown + schedule run AFTER (action sees a clean
  --              editor; e.g. clipboard paste into previously active buf)
  --   back     : run inline, no teardown — action's run is typically a
  --              no-op and the renderer-side handle_after fires
  --              M.go_back() → router.open(prev) → update_session in place
  --   string   : run inline, no teardown — handle_after's string branch
  --              fires router.open(target) → update_session in place
  --   function : run inline, no teardown — the after-fn decides (can call
  --              router.open/etc on its own); teardown is its choice
  --
  --   default  : same as "close" for backward compat with the legacy
  --              auto-teardown contract
  local function run_action(action, item)
    if state.torn_down then return end
    if action.bulk then
      local sel = ui:get_marked()
      if #sel == 0 and item ~= nil then sel = { item } end
      item = sel
    end
    local after = action.after
    if after == "stay" then
      pcall(action.run, item)
      if action.bulk then ui:clear_marks() end
    elseif after == "refresh" then
      pcall(action.run, item)
      if action.bulk then ui:clear_marks() end
      refresh()
    elseif after == "back"
        or (type(after) == "string" and after ~= "close")
        or type(after) == "function" then
      -- In-place transition: action.run + downstream router.open route
      -- through update_session on the same session, so no teardown.
      -- "close" is the one string after-mode that genuinely closes; it
      -- falls through to the else branch below.
      pcall(action.run, item)
      if action.bulk then ui:clear_marks() end
    else
      -- "close" or nil: schedule run AFTER teardown so the action sees a
      -- clean editor (e.g. paste into the previously active buffer).
      teardown()
      vim.schedule(function() pcall(action.run, item) end)
    end
  end

  -- Default open/yank actions for file-bearing sources. Standalone picker
  -- calls (VoltFiles / :TabFind / :TabGrep / :TabSymbols / …) don't pass
  -- through router's node actions, so without this their action menu is
  -- empty. Router nodes set their own opts.actions and are unaffected;
  -- vim.ui.select uses custom items (source "custom") and is excluded.
  local FILE_SOURCES = {
    files = true, recent = true, oldfiles = true, buffers = true,
    git_files = true, grep = true, grep_word = true, live_grep = true,
    lsp_symbols = true, lsp_workspace_symbols = true,
  }
  if not custom and not custom_finder and FILE_SOURCES[source]
      and opts.actions == nil then
    opts.actions = {
      { key = "<C-v>", desc = "Open in vsplit", after = "close",
        run = function(it) if it and it.file then vim.cmd.vsplit(it.file) end end },
      { key = "<C-x>", desc = "Open in split", after = "close",
        run = function(it) if it and it.file then vim.cmd.split(it.file) end end },
      { key = "<C-t>", desc = "Open in new tab", after = "close",
        run = function(it) if it and it.file then vim.cmd.tabedit(it.file) end end },
      { key = "<C-y>", desc = "Yank file path", after = "stay",
        run = function(it)
          if it and it.file then
            vim.fn.setreg("+", it.file)
            vim.notify("yanked: " .. it.file)
          end
        end },
    }
  end
  -- Default action-menu key for any picker that has actions but no explicit
  -- key (router sets its own; vim.ui.select / the menu itself pass "").
  if opts.action_menu_key == nil and opts.actions and #opts.actions > 0 then
    opts.action_menu_key = "<C-]>"
  end

  -- iter AK: bind opts.actions as keymaps on input_buf.
  if opts.actions then
    for _, action in ipairs(opts.actions) do
      if action.key and action.run then
        pcall(vim.keymap.set, { "i", "n" }, action.key,
          function() run_action(action, ui:get_selected()) end,
          { buffer = ui.input_buf, nowait = true, silent = true, desc = action.desc })
      end
    end
  end

  -- iter AS+AT (Phase 2b): action menu (action_menu_key) opens an inner
  -- picker listing every bound action. Selecting an entry executes its
  -- `run` against the parent's currently selected item and dispatches
  -- the parent's `after` mode.
  --
  -- No default key. <C-a> is the conventional snacks/router binding
  -- but it's i_CTRL-A (insert previously-inserted text) in our input
  -- buffer — defaulting to it silently hijacks an editing keystroke.
  -- Caller must opt in via opts.action_menu_key (e.g. '<C-]>', '<M-a>').
  -- Router-driven action menu: the router backend supplies on_action_menu
  -- + on_action_menu_key. We hand the renderer a "bridge picker" built from
  -- this picker's live state so its own router_action_menu runs (single
  -- source for menu content + pick-from-current narrowing). Takes
  -- precedence over the native menu below.
  local action_menu_key = opts.action_menu_key
  if type(opts.on_action_menu) == "function"
      and opts.on_action_menu_key and opts.on_action_menu_key ~= "" then
    local function open_router_menu()
      if state.torn_down then return end
      local cur = opts_ref.current
      if type(cur.on_action_menu) ~= "function" then return end
      local bridge = {
        current      = function() return ui:get_selected() end,
        -- matcher:get_matched() returns { item, score, positions } entries;
        -- unwrap to the raw items so the narrowed picker's finder feeds
        -- renderable rows (entries have no .text/.file → empty rows).
        items        = function()
          local out = {}
          for _, e in ipairs(matcher:get_matched()) do
            out[#out + 1] = e.item or e
          end
          return out
        end,
        close        = function() teardown() end,
        node_actions = cur.actions,
        input        = { get = function() return ui:get_pattern() end },
      }
      pcall(cur.on_action_menu, bridge)
    end
    pcall(vim.keymap.set, { "i", "n" }, opts.on_action_menu_key, open_router_menu,
      { buffer = ui.input_buf, nowait = true, silent = true, desc = "Action menu" })
  elseif action_menu_key and action_menu_key ~= "" and opts.actions and #opts.actions > 0 then
    local parent_input_win = nil  -- captured at open time
    local function open_action_menu()
      if state.torn_down then return end
      parent_input_win = ui.input_win
      local parent_focus = ui.presentation and ui.presentation.focus or "list"
      local menu_chosen = false
      local function restore_parent_focus()
        local target
        if parent_focus == "preview"
            and ui.presentation and ui.presentation.focus == "preview"
            and ui.preview_win and api.nvim_win_is_valid(ui.preview_win) then
          target = ui.preview_win
        elseif parent_input_win and api.nvim_win_is_valid(parent_input_win) then
          target = parent_input_win
        end
        if not target then return end
        pcall(api.nvim_set_current_win, target)
        if target == parent_input_win then
          pcall(vim.cmd, "startinsert")
        else
          pcall(vim.cmd, "stopinsert")
        end
      end
      local parent_item = ui:get_selected()
      local cur_actions = opts_ref.current.actions
      if type(cur_actions) ~= "table" then return end
      local action_items = {}
      for i, a in ipairs(cur_actions) do
        if a.key and a.run then
          action_items[#action_items + 1] = {
            idx     = i,
            key     = a.key,
            desc    = a.desc or "",
            text    = (a.key or "") .. "  " .. (a.desc or ""),
            _action = a,
          }
        end
      end
      if #action_items == 0 then return end
      local menu_layout = child_menu_layout(ui)
      -- iter BL: nested sub-picker (action menu) opens ON TOP of the parent;
      -- it must NOT route through M.open's singleton check (which would
      -- replace the parent in place) and must NOT clobber the parent's
      -- M._session pointer. Call build_session directly with _internal_nested.
      build_session("custom", {
        _internal_nested = true,
        title  = " Actions ",
        items  = action_items,
        format = function(it)
          return {
            { it.key or "",  "PickerStatusLeft"  },
            { "  ",          "PickerListBg"      },
            { it.desc or "", "PickerFile"        },
          }
        end,
        on_confirm = function(action_item, close_fn)
          menu_chosen = true
          -- iter BL: explicitly close the nested action-menu picker after
          -- the action runs. (on_confirm no longer auto-tears down; cbs
          -- decide. For this nested menu, we always want it gone.)
          if close_fn then close_fn() end
          if not (action_item and action_item._action) then return end
          run_action(action_item._action, parent_item)
          -- Restore the owner that launched the menu when the parent remains.
          vim.schedule(restore_parent_focus)
        end,
        on_close = function()
          if not menu_chosen then restore_parent_focus() end
        end,
        -- The action menu picker itself has no actions / no menu key.
        action_menu_key = "",
        preview = false,
        width = menu_layout.width,
        height = menu_layout.height,
        origin = menu_layout.origin,
      })
    end
    pcall(vim.keymap.set, { "i", "n" }, action_menu_key, open_action_menu,
      { buffer = ui.input_buf, nowait = true, silent = true, desc = "Action menu" })
  end

  -- iter AL (Phase 1.5): generic keys table. opts.keys = { ["<C-h>"] = fn(handle) }.
  -- Unlike opts.actions, the callback receives the picker handle (not the
  -- selected item) — used by router for stack-back where the action must
  -- snapshot + teardown + open the previous frame. The callback is
  -- responsible for any teardown it wants; we don't tear down for it.
  local handle_ref
  if opts.keys then
    for key, fn in pairs(opts.keys) do
      if type(fn) == "function" then
        pcall(vim.keymap.set, { "i", "n" }, key,
          function() pcall(fn, handle_ref) end,
          { buffer = ui.input_buf, nowait = true, silent = true })
      end
    end
  end

  -- iter AL / 阶段2 C4: snapshot a frozen view of the picker state. Used by
  -- router to remember what the user was looking at before navigating away;
  -- restored via opts.snapshot on the next open of the same node.
  --
  -- 阶段2 C4: the canonical shape is two halves (§8.7):
  --   { state = { cursor, top, selected, marks }, query = { pattern } }
  -- restore applies the halves with independent strategies (RB-12: go_back
  -- clears the query half but may keep the state half). Legacy flat keys
  -- (pattern / cursor_idx / top) are kept as ALIASES so router's current
  -- consumers (backend.lua reads snap.pattern; init.lua passes {prompt=...}
  -- and {cursor_idx=...}) keep working across the cross-repo refactor window.
  local function snapshot()
    local pat = ui:get_pattern()
    local marks = {}
    for _, it in pairs(ui.marked or {}) do marks[#marks + 1] = it end
    return {
      state = {
        cursor   = ui.cursor,
        top      = ui.top,
        selected = ui.cursor,   -- focused row index (mirrors cursor)
        marks    = marks,
      },
      query = { pattern = pat },
      -- legacy flat aliases (do not remove until router stops reading them)
      pattern    = pat,
      cursor_idx = ui.cursor,
      top        = ui.top,
      presentation = ui.get_presentation and ui:get_presentation() or nil,
    }
  end

  -- iter AP: refresh the status bar (e.g. cwd/branch change mid-session).
  local function set_status(segments)
    if type(segments) == "function" then segments = segments() end
    if ui and ui.set_status then pcall(ui.set_status, ui, segments) end
  end

  handle = {
    id                       = view_id,
    ui                       = ui,
    matcher                  = matcher,
    teardown                 = teardown,
    on_confirm               = on_confirm,
    items                    = state.items,
    refresh                  = refresh,
    snapshot                 = snapshot,
    set_status               = set_status,
    update_hints             = function(hints) return ui:update_hints(hints) end,
    set_presentation         = function(patch) return ui:set_presentation(patch) end,
    toggle_preview           = function()
      return ui:_dispatch_presentation_action("toggle_preview")
    end,
    cycle_preview_allocation = function()
      return ui:_dispatch_presentation_action("cycle_allocation")
    end,
    focus_preview            = function() return ui:focus_preview() end,
    focus_list               = function() return ui:focus_list() end,
    toggle_preview_focus     = function()
      return ui:_dispatch_presentation_action("toggle_focus")
    end,
    scroll_preview           = function(delta) return ui:scroll_preview(delta) end,
    -- Returns the currently focused item (mirrors snacks picker:current()).
    -- Used by router.backend's handle-based nav keys (e.g. router_dive)
    -- that need the focused row without going through the item-action path.
    current                  = function() return ui:get_selected() end,
    -- Returns the list of currently marked items (may be empty).
    marked                   = function() return ui:get_marked() end,
    _trigger_pattern_change  = function() view.on_pattern_change(ui:get_pattern()) end,
    _state                   = state,
  }
  handle_ref = handle

  -- iter AL / 阶段2 C4: restore snapshot + fire on_show. The two halves are
  -- restored with INDEPENDENT strategies (RB-12): the query half (prompt) can
  -- be cleared on go_back while the state half (cursor/top/marks) is kept.
  -- Accepts the new two-half shape and the legacy flat shapes router still
  -- sends today ({pattern}/{prompt}/{cursor_idx}).
  if opts.snapshot then
    local snap = opts.snapshot

    -- Query half (shared with update_session): empty → clear, non-empty → seed.
    apply_snapshot_query(ui, snap)

    -- State half. cursor from new state.cursor → legacy cursor_idx.
    local st = type(snap.state) == "table" and snap.state or nil
    local cursor = (st and st.cursor) or snap.cursor_idx
    if cursor then
      pcall(ui.set_selected, ui, cursor)
    end
    -- marks half: restore marked items if the snapshot carried them. Keyed by
    -- the same mark_key the UI uses; re-toggle each so highlights re-render.
    if st and type(st.marks) == "table" and #st.marks > 0 then
      for _, it in ipairs(st.marks) do pcall(ui.toggle_mark, ui, it) end
    end
  end
  if opts.on_show then
    vim.schedule(function() pcall(opts.on_show, handle) end)
  end

  -- iter BL: publish the session so subsequent M.open() calls can decide
  -- to update in place instead of building anew. teardown clears it.
  -- Nested sub-pickers (action menu, vim.ui.select from confirm) skip
  -- publish so they don't clobber the parent's pointer (state.no_publish
  -- was already set from opts._internal_nested at state init).
  if not state.no_publish then
    -- 阶段0: this published table IS the View container (see M._session doc).
    -- Charter container fields (id/origin/preview_fn/preview_src/_last_dispatch)
    -- added alongside the existing impl fields. preview_fn/preview_src are read
    -- back off the UI object (their canonical home today); _last_dispatch is the
    -- five-tuple slot populated by the dispatch layer in 阶段2 (seeded here so
    -- the field exists). No behavior change — pure data regrouping.
    M._session = {
      -- charter View container fields
      id                 = view_id,
      origin             = origin,
      preview_fn         = ui.preview_fn,
      preview_src        = ui.preview_src,
      -- 阶段2 C3: seeded below via set_dispatch (fresh build → new windows).
      _last_dispatch     = nil,
      -- existing impl fields (specs + router depend on these)
      ui                 = ui,
      matcher            = matcher,
      state              = state,
      teardown           = teardown,
      opts               = opts,
      opts_ref           = opts_ref,
      on_pattern_change  = view.on_pattern_change,
      on_confirm         = on_confirm,
      source             = source,
      handle             = handle,
    }
    -- Closure-staleness fix: late-bind handle.refresh to route through
    -- update_session against the CURRENT source/opts. The build-time
    -- refresh closure captured opts.items / opts.finder / async_finder
    -- at the original call, so router actions invoking handle.refresh
    -- after a source swap would re-populate the OLD source.
    handle.refresh = function()
      if state.torn_down then return end
      local sess = M._session
      if not sess then return end
      M.update_session(sess.source, sess.opts)
    end
    -- 阶段2 C3: fresh build → new windows, not reused.
    set_dispatch(M._session, "fresh", false, "nav_open")
  end

  return handle
end

---@param source string
---@param opts table?
--- iter BL: router. If a picker session is alive, update it in place;
--- otherwise build a fresh session. See docs/superpowers/plans/
--- 2026-05-26-picker-inplace-refresh.md.
function M.open(source, opts)
  opts = opts or {}
  -- Nested sub-pickers (router action menu, scope chooser, internal
  -- action menu) must NOT route through update_session — that would
  -- overwrite the parent session in place and the menu's confirm path
  -- would then drive the wrong M._session. Build a fresh nested
  -- session whose `no_publish` keeps the parent's M._session intact;
  -- when the menu tears down, the parent stays alive underneath.
  if opts._internal_nested == true then
    return build_session(source, opts)
  end
  if M.is_alive() then
    return M.update_session(source, opts)
  end
  return build_session(source, opts)
end

-- 阶段2 C1: resolve a view_id → the live View table (or nil). Today the only
-- published view is M._session; id matching guards against a stale id from a
-- torn-down view. nil view_id means "no specific view" (fresh build).
local function resolve_view(view_id)
  if view_id == nil then return nil end
  local s = M._session
  if s and s.id == view_id then return s end
  return nil
end

--- 阶段2 C1: single dispatch entry (charter picker.apply / §8.6).
--- Collapses build_session / update_session into one call. Router holds a
--- view_id (not the table) and a frame_ctx whose `container` field decides
--- the container-level strategy; the content-level decision (in_place vs
--- rebuild) stays inside picker.
---
---   frame_ctx.container == "fresh"     → build a new view (new windows)
---   frame_ctx.container == "reuse"     → in-place update of the live view
---                                        (picker self-judges in_place/rebuild)
---   frame_ctx.container == "subpicker" → overlay (C7 new_subpicker)
---   (absent)                           → legacy M.open semantics: in-place
---                                        if a view is alive, else fresh build
---
--- @param view_id any|nil   id of the view to act on (nil = no specific view)
--- @param source string|nil
--- @param opts table?
--- @param snap table?       snapshot to restore (two-half {state,query} in C4)
--- @param frame_ctx table?  { container = "fresh"|"reuse"|"subpicker" }
--- @return any              new/!current view_id (or whatever build returns)
function M.apply(view_id, source, opts, snap, frame_ctx)
  opts = opts or {}
  if snap ~= nil and opts.snapshot == nil then opts.snapshot = snap end
  local container = frame_ctx and frame_ctx.container or nil

  -- 阶段2 C7: container=="subpicker" → the lightweight overlay path. opts is
  -- mapped to an overlay_spec (§8.7.1). Router drives menus directly through
  -- picker.new_subpicker (router._open_menu), so this apply branch is the
  -- generic seam for any future overlay caller; it does NOT publish/clobber
  -- M._session.
  if container == "subpicker" then
    return M.new_subpicker(view_id, {
      items     = opts.items or {},
      format    = opts.format,
      title     = opts.title,
      keys      = opts.keys,
      on_choice = opts.on_choice or opts.on_confirm,
      on_dismiss = opts.on_dismiss or opts.on_close,
    })
  end

  -- Nested sub-pickers route to a fresh no_publish build. `_internal_nested`
  -- is NOT a cross-layer side channel (those — _skip_next_abort/_nav_seq — were
  -- retired in 阶段2, grep==0); it is the picker's own no_publish API, used by:
  --   • the native standalone action menu (open_action_menu, non-router callers
  --     such as VoltFiles/:TabFind),
  --   • M.new_menu (the styled action/scope menu, 2026-06-01),
  --   • this apply seam.
  -- The router menu is driven via picker.new_menu / new_subpicker (which set
  -- _internal_nested internally), not through this seam directly.
  if opts._internal_nested == true then
    build_session(source, opts)
    return M.active_view_id()
  end

  local view = resolve_view(view_id)

  -- 阶段2 PC-1.1: a narrow (opts.subset, source=nil) operates on the live
  -- parent view in place. Route to update_session whenever a view is alive,
  -- regardless of container hint; source=nil must never reach build_session
  -- (it would hit the unknown-source path).
  if opts.subset ~= nil then
    if M.is_alive() then
      M.update_session(source, opts)
    else
      vim.notify("picker: narrow with no live view (ignored)", vim.log.levels.WARN)
    end
    return M.active_view_id()
  end

  if container == "fresh" then
    build_session(source, opts)
    return M.active_view_id()
  elseif container == "reuse" then
    if view and M.is_alive() then
      M.update_session(source, opts)
    else
      build_session(source, opts)
    end
    return M.active_view_id()
  end

  -- No explicit container → legacy M.open semantics.
  if M.is_alive() then
    M.update_session(source, opts)
  else
    build_session(source, opts)
  end
  return M.active_view_id()
end

-- 阶段0 seam: construct a View container (charter picker.View_new(geometry)).
-- Thin wrapper over the existing build path — it builds an empty "custom"
-- container view from the supplied geometry/opts and returns its view id.
-- 阶段2 will split build/update into Session:apply; until then View_new
-- simply seeds an empty container so router can hold a view id. Returns the
-- new view id (nil on fallback/error paths that don't publish a session).
function M.View_new(geometry)
  geometry = geometry or {}
  -- Default to an empty custom-items view so the container has a valid,
  -- behavior-neutral source. Callers (阶段2) will apply real content via
  -- the dispatch layer.
  if geometry.items == nil and geometry.finder == nil then
    geometry.items = {}
  end
  build_session("custom", geometry)
  return M.active_view_id()
end

-- 阶段0 seam: tear down a View (charter picker.destroy(view, reason)).
-- Wraps the view's own teardown (which clears M._session). `reason` is
-- accepted now and stashed for later observability; 阶段2 routes it back
-- through on_close so router decides abort vs replaced vs dismissed_overlay.
-- Behavior in 阶段0 is identical to calling view.teardown() directly.
function M.destroy(view, reason)
  view = view or M._session
  if not view then return end
  -- Router owns the opaque handle returned by open(); resolve it back to the
  -- internal View so the destroy reason reaches the canonical close callback.
  -- A stale handle deliberately resolves to nil and cannot close a newer View.
  if type(view) == "number" or (type(view) == "table" and view.id ~= nil) then
    local id = type(view) == "table" and view.id or view
    view = resolve_view(id)
    if not view then return end
  end
  view._destroy_reason = reason
  if type(view.teardown) == "function" then
    pcall(view.teardown)
  end
end

-- ─── 阶段2 C7: new_subpicker — lightweight overlay (charter §8.7.1) ────────
-- A static-items floating menu: ONE window, optional synchronous substring
-- filter, NO matcher coroutine / finder pipeline / live_timer / origin /
-- snapshot. It does NOT enter the router stack and NEVER touches M._session
-- (the parent view stays the active view). This is what makes it droppable
-- without abort decisions — see §8.7.1.
--
-- overlay_spec (router fills): { items, format(item)->str, title?, keys?,
--   on_choice(item), on_dismiss(reason)?, filter? }
-- Close timing: confirm → close window FIRST, then on_choice (parent
-- revealed → RB-06/07/10). Esc/dismiss → close, then on_dismiss("dismissed_overlay").
-- Focus is returned to the parent view's input_win after close.
local _overlays = {}   -- view_id → overlay record

local function overlay_close(ov, reason, chosen)
  if ov._closed then return end
  ov._closed = true
  _overlays[ov.id] = nil
  -- Close window + delete buffer FIRST so the parent is visually revealed
  -- before any callback runs.
  if ov.win and api.nvim_win_is_valid(ov.win) then pcall(api.nvim_win_close, ov.win, true) end
  if ov.buf and api.nvim_buf_is_valid(ov.buf) then pcall(api.nvim_buf_delete, ov.buf, { force = true }) end
  -- Return focus to the parent view's input window if it is still alive.
  -- The overlay always sits over the active view (M._session); parent_id is
  -- informational (router passes a node id, not the numeric view id), so we
  -- refocus the live active view rather than matching ids.
  local parent = M._session
  if parent and parent.ui then
    local piw = parent.ui.input_win
    if piw and api.nvim_win_is_valid(piw) then
      pcall(api.nvim_set_current_win, piw)
      pcall(vim.cmd, "startinsert")
    end
  end
  -- 阶段2 PC-1.5: this parent-refocus is SYNCHRONOUS and runs BEFORE on_choice.
  -- on_choice MUST be synchronous too: a router on_choice that navigates
  -- (build_session → UI.new) synchronously re-steals focus, so the ordering is
  -- harmless. If on_choice ever deferred its focus grab (vim.schedule), this
  -- refocus would win the race and the new view would open unfocused — keep
  -- on_choice's focus side effects synchronous.
  if reason == "chosen" then
    if ov.on_choice then pcall(ov.on_choice, chosen) end
  else
    if ov.on_dismiss then pcall(ov.on_dismiss, reason) end
  end
end

--- @param parent_id any         id of the parent view the overlay sits over
--- @param overlay_spec table    see §8.7.1
--- @return any                  the overlay's view_id (distinct from parent)
function M.new_subpicker(parent_id, overlay_spec)
  overlay_spec = overlay_spec or {}
  local items  = overlay_spec.items or {}
  local fmt    = overlay_spec.format or function(it) return tostring(it) end

  M._view_seq = (M._view_seq or 0) + 1
  local ov = {
    id         = "overlay:" .. M._view_seq,
    parent_id  = parent_id,
    items      = items,
    format     = fmt,
    on_choice  = overlay_spec.on_choice,
    on_dismiss = overlay_spec.on_dismiss,
    cursor     = 1,
    _closed    = false,
  }

  -- Render rows. format may return a plain string OR a chunk list
  -- ({ {text, hl}, ... } — the snacks/volt row shape routers pass); flatten
  -- chunks to their display text (highlights are cosmetic for the overlay).
  local function row_text(it)
    local ok, row = pcall(fmt, it)
    if not ok then return tostring(it) end
    if type(row) == "string" then return row end
    if type(row) == "table" then
      local parts = {}
      for _, chunk in ipairs(row) do
        if type(chunk) == "table" then parts[#parts + 1] = chunk[1] or ""
        elseif type(chunk) == "string" then parts[#parts + 1] = chunk end
      end
      return table.concat(parts)
    end
    return tostring(row)
  end
  local lines = {}
  for i, it in ipairs(items) do lines[i] = row_text(it) end
  local buf = api.nvim_create_buf(false, true)
  pcall(api.nvim_buf_set_lines, buf, 0, -1, false, lines)
  pcall(function() vim.bo[buf].modifiable = false end)
  ov.buf = buf

  local width  = math.max(20, (overlay_spec.width or 40))
  local height = math.max(1, math.min(#items, overlay_spec.height or 12))
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - height) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    width = width, height = height,
    style = "minimal", border = "rounded",
    title = overlay_spec.title or " Menu ",
  })
  ov.win = win
  -- The parent picker's input window is in INSERT mode (prompt focus). Opening
  -- this float with enter=true keeps the editor in insert mode, but the overlay
  -- is a normal-mode menu: its <CR>/j/k/<Esc> maps are normal-mode only, and an
  -- insert keystroke against this modifiable=false buffer throws E21. Force
  -- normal mode so the menu maps fire and no E21 is raised (Bug B root cause).
  pcall(vim.cmd, "stopinsert")
  pcall(api.nvim_win_set_cursor, win, { ov.cursor, 0 })

  local function current() return ov.items[ov.cursor] end
  local function choose() overlay_close(ov, "chosen", current()) end
  local function dismiss() overlay_close(ov, "dismissed_overlay") end

  -- Default keys: <CR> choose, <Esc> dismiss, j/k move. Spec keys override.
  local function setmap(lhs, fn)
    pcall(vim.keymap.set, "n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  -- Cursor moves update the overlay MODEL cursor (ov.cursor) — the visual
  -- cursor follows it. Map both vi keys (j/k) AND arrows / <C-n>/<C-p>: arrows
  -- move the visual cursor by default but DON'T touch ov.cursor, so without
  -- these maps a user navigating by arrow then <CR> selects the wrong item
  -- (current() reads ov.cursor, not the visible line). All movement keys must
  -- go through here to keep model and visual cursor in sync.
  local function move(delta)
    ov.cursor = math.max(1, math.min(#ov.items, ov.cursor + delta))
    pcall(api.nvim_win_set_cursor, win, { ov.cursor, 0 })
  end
  setmap("<CR>", choose)
  setmap("<Esc>", dismiss)
  setmap("q", dismiss)
  local nav = require('volt-picker.config').get().navigation
  setmap(nav.down, function() move(1) end)
  setmap(nav.up, function() move(-1) end)
  setmap("<Down>", function() move(1) end)
  setmap("<Up>", function() move(-1) end)
  setmap("<C-n>", function() move(1) end)
  setmap("<C-p>", function() move(-1) end)
  if type(overlay_spec.keys) == "table" then
    local handle = {
      current = current,
      items   = ov.items,
      dismiss = function(reason) overlay_close(ov, reason or "dismissed_overlay") end,
    }
    for lhs, fn in pairs(overlay_spec.keys) do
      if type(fn) == "function" then setmap(lhs, function() pcall(fn, handle) end) end
    end
  end

  -- Esc-via-WinClosed safety: if the float is closed by other means, treat as
  -- dismiss (idempotent — overlay_close guards _closed).
  if win then
    api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(win),
      once = true,
      callback = function() overlay_close(ov, "dismissed_overlay") end,
    })
  end

  ov.choose, ov.dismiss = choose, dismiss
  _overlays[ov.id] = ov
  return ov.id
end

-- 阶段2 C7 test/observability hooks for overlays.
function M._overlay_is_open(id)
  local ov = _overlays[id]
  return ov ~= nil and ov._closed ~= true
end
function M._overlay_choose(id, index)
  local ov = _overlays[id]
  if not ov then return end
  if index then ov.cursor = index end
  overlay_close(ov, "chosen", ov.items[ov.cursor])
end
function M._overlay_dismiss(id)
  local ov = _overlays[id]
  if ov then overlay_close(ov, "dismissed_overlay") end
end

-- ─── new_menu — full styled volt-picker menu (matcher fuzzy + main chrome) ──
-- Drop-in for new_subpicker's contract (items/format/title/keys/on_choice/
-- on_dismiss) but renders as a REAL picker session: it has an input prompt,
-- fuzzy-filters its items through the matcher, and wears the main picker's
-- chrome/highlights. Built no_publish (opts._internal_nested) so it does NOT
-- clobber the parent's M._session and does NOT enter the router stack — only
-- the *render form* of the action/scope menus reverts charter §8.2 (user
-- decision 2026-06-01); the menu is still used-and-discarded over a live parent.
--
-- The menu's own teardown (passed to on_confirm as close_fn, and run on abort)
-- fires the parent-survival ordering: close menu FIRST → reveal parent → then
-- on_choice (RB-06/07/10). on_close distinguishes a genuine abort (→ on_dismiss
-- "dismissed_overlay") from a confirm (chosen=true → no dismiss).
--
local _menus = {}   -- menu_id → { handle = <build_session handle> }

local function next_child_zindex(parent)
  local highest = 50
  local ui = parent and parent.ui
  if type(ui) ~= "table" then return highest + 1 end
  for key, win in pairs(ui) do
    if type(key) == "string" and key:match("_win$")
        and type(win) == "number" and api.nvim_win_is_valid(win) then
      local cfg = api.nvim_win_get_config(win)
      if cfg.relative ~= "" then
        highest = math.max(highest, tonumber(cfg.zindex) or 50)
      end
    end
  end
  return highest + 1
end

--- @param parent_id any      id of the parent view the menu sits over
--- @param spec table         { items, format, title?, keys?, on_choice, on_dismiss? }
--- @return any               a synthetic menu view_id (parent stays active)
function M.new_menu(parent_id, spec)
  spec = spec or {}
  local parent = M._session
  -- The parent remains displayed under this overlay. A presentation shield
  -- would flush an opaque blank rectangle over it while the child is built.
  local parent_iw = parent and parent.ui and parent.ui.input_win
  local parent_focus = parent and parent.ui and parent.ui.presentation
      and parent.ui.presentation.focus or "list"
  local function restore_parent_focus()
    if not (parent and parent.ui) then return end
    local target
    if parent_focus == "preview"
        and parent.ui.presentation and parent.ui.presentation.focus == "preview"
        and parent.ui.preview_win and api.nvim_win_is_valid(parent.ui.preview_win) then
      target = parent.ui.preview_win
    elseif parent_iw and api.nvim_win_is_valid(parent_iw) then
      target = parent_iw
    end
    if not target then return end
    pcall(api.nvim_set_current_win, target)
    if target == parent_iw then
      pcall(vim.cmd, "startinsert")
    else
      pcall(vim.cmd, "stopinsert")
    end
  end
  M._view_seq = (M._view_seq or 0) + 1
  local menu_id = "menu:" .. M._view_seq
  local chosen = false
  local layout = child_menu_layout(parent and parent.ui)
  local handle = build_session("custom", {
    _internal_nested = true,            -- no_publish: parent M._session untouched
    title   = spec.title or " Actions ",
    items   = spec.items or {},
    format  = spec.format,
    prompt  = "",
    preview = false,
    width   = layout.width,
    height  = layout.height,
    origin  = layout.origin,
    zindex  = next_child_zindex(parent),
    -- router's custom keys pass through, plus <Esc> dismisses the menu (a full
    -- picker would otherwise treat <Esc> as just "exit insert" and stay open;
    -- the retired overlay closed on <Esc>, so preserve that menu ergonomic).
    -- <C-c> (the picker abort key) also dismisses — both route on_close.
    keys = vim.tbl_extend("keep", spec.keys or {}, {
      ["<Esc>"] = function(h)
        if h and h.teardown then pcall(h.teardown) end
      end,
    }),
    -- on_confirm receives (item, close_fn=this menu's teardown) via build_session.
    on_confirm = function(item, close_fn)
      chosen = true
      if close_fn then pcall(close_fn) end   -- tear down menu → reveal parent first
      restore_parent_focus()
      if spec.on_choice then pcall(spec.on_choice, item) end
    end,
    -- Fires on every teardown (confirm OR abort). Only a genuine abort
    -- (no confirm ran) routes the dismissed_overlay close the router expects.
    on_close = function()
      _menus[menu_id] = nil
      if not chosen then
        restore_parent_focus()
        if spec.on_dismiss then
          pcall(spec.on_dismiss, "dismissed_overlay")
        end
      end
    end,
  })
  _menus[menu_id] = { handle = handle }
  return menu_id
end

-- new_menu test/observability hooks (mirror the _overlay_* hooks). The menu is
-- a full picker session; these drive its confirm/teardown without depending on
-- headless keystroke delivery (insert-mode <CR> through the matcher is flaky
-- under --headless). `_menu_handle` exposes the live handle for fuzzy/UI probes.
function M._menu_handle(id)
  local rec = _menus[id]
  return rec and rec.handle or nil
end
function M._menu_is_open(id)
  local rec = _menus[id]
  return rec ~= nil and rec.handle ~= nil
    and rec.handle._state ~= nil and rec.handle._state.torn_down ~= true
end
function M._menu_confirm(id, item)
  local rec = _menus[id]
  if not (rec and rec.handle and rec.handle.on_confirm) then return end
  rec.handle.on_confirm(item or rec.handle.current())
end
function M._menu_dismiss(id)
  local rec = _menus[id]
  if rec and rec.handle and rec.handle.teardown then
    pcall(rec.handle.teardown)
  end
end

--- iter BL (T6): real in-place update. Reuses the existing UI windows,
--- matcher, and bookkeeping; only swaps content surfaces (title/format/
--- status), keymaps, and the source pipeline (items/finder). The prompt
--- is preserved — the new item set is re-matched against ui:get_pattern().
---
--- Coverage:
---   - opts.items (table | fn) ........... in-place
---   - opts.finder (async fn) ............ in-place
---   - sync Finders[source] .............. in-place
---   - STREAMING[source] async ........... in-place
---   - dynamic snacks_async fallback ..... in-place
---
--- Container compatibility handoff (not a content rebuild):
---   - FALLBACK_SOURCES (explorer) replaces the Volt container with the
---     window-bound Snacks picker. Router normally performs this at its
---     backend boundary. Live/standard grep transitions are in-place rebuilds
---     on the same windows via populate_session below.
function M.update_session(source, opts)
  opts = opts or {}
  opts.source_root = M.source_root(source, opts)
  local s = M._session
  if not s then return build_session(source, opts) end

  -- Every in-place transition honors the snapshot's query half up front, so the
  -- input box clears (or re-seeds) BEFORE the dispatch below reads get_pattern().
  -- Without this, forward/back nav kept the previous layer's typed text and
  -- filtered the new content by a stale query. build_session does the same at
  -- first open; nil snapshot (pure re-dispatch) leaves the prompt untouched.
  apply_snapshot_query(s.ui, opts.snapshot)

  -- 阶段2 PC-1.1 (narrow, 契约4): router._apply_narrow passes a materialized
  -- `subset` (item list) with source=nil — the subset IS the content, the
  -- picker owns the content-level two-state. Feed the subset like custom
  -- inline items: compile the preserved prompt over the empty set first, then
  -- add_items so scoring lands against the prompt (mirrors the custom in-place
  -- path / the matched=0 fix). narrow is NOT a source swap: pattern preserved,
  -- marks preserved, _last_dispatch.reason = "narrow".
  if opts.subset ~= nil then
    -- narrow keeps the parent frame's interactive + chrome surface — ONLY the
    -- item set + query change. The router sends narrow opts carrying just
    -- {subset, from_id}; replacing opts_ref.current wholesale would drop the
    -- parent's on_action_menu/actions/format/on_confirm (so <C-]> silently
    -- no-ops and re-invoking the action menu fails) and on_show (so the router
    -- breadcrumb chip never redraws). Carry those forward from the live opts.
    local base = (s.opts_ref and s.opts_ref.current) or s.opts or {}
    for _, k in ipairs({
      "on_action_menu", "on_action_menu_key", "actions", "keys",
      "format", "on_confirm", "on_show", "title",
    }) do
      if opts[k] == nil then opts[k] = base[k] end
    end
    if s.opts_ref then s.opts_ref.current = opts end
    if s.state and s.state.cancel_finder then
      pcall(s.state.cancel_finder); s.state.cancel_finder = nil
    end
    -- A pending live-grep debounce timer would otherwise fire AFTER the
    -- narrow and re-grep the cwd, discarding the picked subset. Kill it.
    if s.state and s.state.live_timer then
      pcall(function() s.state.live_timer:stop(); s.state.live_timer:close() end)
      s.state.live_timer = nil
    end
    s.state.finder_done = false
    pcall(function() s.matcher:abort() end)
    pcall(function() s.matcher:reset() end)
    pcall(function() s.matcher:run(s.ui:get_pattern() or "") end)  -- compile prompt over empty set
    local items = opts.subset or {}
    for i, it in ipairs(items) do it.idx = i end
    pcall(function() s.matcher:add_items(items) end)
    s.state.items = items
    pcall(function() s.ui:set_matched(s.matcher:get_matched()) end)
    s.opts = opts
    -- source unchanged (narrow stays within the parent frame's content); keep
    -- s.source as-is so a later genuine source swap is still detected.
    --
    -- BUT the narrowed subset is a MATERIALIZED static list, so typing must
    -- fuzzy-filter that list — not re-run the parent's finder. When the parent
    -- is a live source (live grep), its on_pattern_change is the live handler,
    -- which would re-grep the cwd on the next keystroke and blow away the pick.
    -- Rebind to a standard matcher-filter handler for the narrowed frame.
    -- (go_back re-opens through the adapter and rebinds the live handler, so
    -- this only affects the narrowed layer.)
    local function on_narrow_pattern_change(pattern)
      if s.state.torn_down then return end
      pattern = pattern or s.ui:get_pattern()
      s.matcher:run(pattern, {
        on_partial = function(matched)
          if not s.state.torn_down then s.ui:set_matched(matched) end
        end,
        on_done = function(matched)
          if not s.state.torn_down then s.ui:set_matched(matched) end
        end,
      })
    end
    s.on_pattern_change = on_narrow_pattern_change
    pcall(function() s.ui:on_pattern_change(on_narrow_pattern_change) end)
    set_dispatch(s, "in_place", true, "narrow")
    -- marks intentionally NOT cleared (narrow ≠ source_swap).
    pcall(function() s.ui:set_preview(s.ui:get_selected()) end)
    -- Refresh the breadcrumb status pill. The router pushed the narrowed frame
    -- before this apply and passes the recomposed status (left = breadcrumb
    -- segments incl. the narrow query, right = cwd). Mirror the full in-place
    -- path's status swap (step 3). Without this the pill stays on the parent's
    -- breadcrumb and the narrowed layer is invisible in the chrome.
    if opts.status then
      local segs = type(opts.status) == "function" and opts.status() or opts.status
      pcall(function() s.ui:set_status(segs) end)
    end
    return s.handle
  end

  -- Mirror build_session's grep auto-live: when go_back re-opens a grep
  -- node, opts comes from renderer-built spec with no explicit live/
  -- pattern. Without this, wants_live stays false, the rebuild branch
  -- below is skipped, the in-place path runs grep_async with an empty
  -- pattern, and the matcher silently keeps the narrowed pick_from_current
  -- frame's items (looks like "back didn't refresh").
  local custom_in        = opts.items ~= nil
  local custom_finder_in = type(opts.finder) == "function"
  if not custom_in and not custom_finder_in
      and source == "grep" and opts.live == nil
      and (not opts.pattern or opts.pattern == "") then
    opts.live = true
  end

  -- A direct standalone Volt transition to a window-bound Snacks source is
  -- an explicit container handoff, not an in-place/rebuild dispatch. Router
  -- normally intercepts this at router.backends.volt; keep the standalone
  -- seam deterministic and report replacement rather than a false abort.
  if type(source) == "string" and M.FALLBACK_SOURCES[source] then
    M.destroy(s, "replaced")
    return open_fallback(source, opts)
  end

  -- 阶段2 C2: live<->standard grep flip is now an IN-PLACE rebuild on the
  -- SAME windows (was teardown+build — destroyed + recreated 5 floats,
  -- visible flicker, violated 分叉A). The build-time on_pattern_change
  -- binding is the reason it couldn't be done in place before; C0's
  -- populate_session re-selects + re-binds the live/standard handler, so we
  -- reuse the windows + matcher and only re-run the source pipeline.
  -- RB-02 forcing function: this path sets _last_dispatch.mode="rebuild"
  -- with reused_windows==true (asserted in phase2_c2_rebuild_spec).
  local wants_live = opts.live == true and source == "grep"
  local was_live = s.opts and s.opts.live == true and s.source == "grep"
  local is_rebuild = wants_live or was_live or opts.live_finder or (s.opts and s.opts.live_finder)
  if is_rebuild and s.state.live_timer then
    pcall(function() s.state.live_timer:stop(); s.state.live_timer:close() end)
    s.state.live_timer = nil
  end

  -- 0. Swap opts indirection FIRST so any synchronous closure invoked
  -- during the rest of this function (e.g. an action keymap firing during
  -- a re-dispatch) reads the new caller's callbacks, not the previous
  -- session's. build_session's closures (on_confirm, on_close, action-menu
  -- bridge, action-menu native iterator) all read through opts_ref.current.
  if s.opts_ref then s.opts_ref.current = opts end

  -- 1. Cancel previous finder + abort matcher.
  if s.state and s.state.cancel_finder then
    pcall(s.state.cancel_finder)
    s.state.cancel_finder = nil
  end
  s.state.finder_done = false
  pcall(function() s.matcher:abort() end)

  -- 2. Presentation-aware layout reconcile. Router-owned semantic state wins
  -- when supplied; a snapshot is only a fallback for standalone restoration.
  -- Legacy callers without presentation continue through the boolean seam.
  local requested_presentation = opts.presentation
    or (type(opts.snapshot) == "table" and opts.snapshot.presentation or nil)
  s.ui._on_presentation_change = opts.on_presentation_change
  s.ui._on_presentation_action = opts.on_presentation_action
  s.ui._on_presentation_context = opts.on_presentation_context
  s.ui._on_dismiss = opts.on_dismiss
  if requested_presentation and s.ui.set_presentation then
    -- Reflow may mount a Preview window, but content ownership is swapped in
    -- step 2b below. Suppress the old node's expensive renderer; step 10
    -- renders once with the new preview_fn/preview_src.
    s.ui._suspend_preview_render = true
    pcall(function() s.ui:set_presentation(requested_presentation, { silent = true }) end)
    s.ui._suspend_preview_render = false
  else
    pcall(function() s.ui:reconcile({ preview = opts.preview }) end)
  end
  if opts.presentation_keys ~= nil or opts.presentation ~= nil then
    pcall(function() s.ui:update_presentation_keymaps(opts.presentation_keys or {}) end)
  end

  -- 2b. Sync preview function + source pointer onto the UI. UI:_render_preview
  -- branches on self.preview_fn / self.preview_src; without explicit
  -- assignment, the new node's custom preview (dir_peek, node_peek, item-mode)
  -- never takes effect after a nav transition.
  --
  -- Always sync — even when opts.preview / opts.preview_fn are nil — so a
  -- transition from an items-mode node (e.g. router root with node_peek as
  -- preview_fn) into a source-mode node (e.g. files_find_files with no
  -- explicit preview override) clears the stale fn. Without this clear,
  -- UI:_render_preview would keep calling node_peek against file items
  -- and the preview pane would stay blank.
  -- 阶段2 C6 (RB-03 twin-pit): derive fn + src together from opts, decoupled.
  -- The double-nil case (no opts.preview, no opts.preview_fn) clears BOTH —
  -- src no longer reads the just-assigned s.ui.preview_fn (the old fragile
  -- order coupling). Honors "fn" string (backend.translate passes it when the
  -- caller gave a function) by mapping it to the fn that opts.preview_fn holds.
  local new_preview_fn, new_preview_src = resolve_preview(opts)
  if opts.preview == "fn" and new_preview_fn == nil then
    -- backend.translate may pass preview="fn" with the fn in opts.preview_fn;
    -- resolve_preview already covers that. A bare "fn" with no fn is a no-op
    -- src marker (kept for parity with the legacy branch).
    new_preview_src = "fn"
  end
  s.ui.preview_fn  = new_preview_fn
  s.ui.preview_src = new_preview_src
  s.ui.source_root = opts.source_root

  -- 3. Title / format / status swap.
  if opts.title  then s.ui:set_title(opts.title) end
  if opts.format then s.ui:set_format(opts.format) end
  if opts.status then
    local segs = type(opts.status) == "function" and opts.status() or opts.status
    pcall(function() s.ui:set_status(segs) end)
  end
  if opts.hints and s.ui.update_hints then
    pcall(function() s.ui:update_hints(opts.hints) end)
  end
  pcall(function() s.ui:_sync_presentation_context() end)

  -- 4. Keymaps swap. opts.actions is the picker's flat action list (router
  -- shape) which gets bound directly per-action by build_session — for
  -- in-place we route it through update_keymaps using the same key→fn
  -- pairs the action loop would build.
  if opts.keys or opts.actions then
    local keys = {}
    if opts.keys then
      for k, fn in pairs(opts.keys) do
        if type(fn) == "function" then
          keys[k] = function() pcall(fn, s.handle) end
        end
      end
    end
    if opts.actions then
      for _, action in ipairs(opts.actions) do
        if action.key and action.run then
          local a = action
          keys[a.key] = function()
            local item = s.ui:get_selected()
            local after = a.after
            local target = item
            if a.bulk then
              local sel = s.ui:get_marked()
              if #sel == 0 and item ~= nil then sel = { item } end
              target = sel
            end
            -- iter BL: mirror build_session's run_action semantics — only
            -- "close" (and nil) genuinely tear down. "back" / target string
            -- / fn route through router.handle_after → router.open which
            -- update_sessions in place (no flicker).
            if after == "stay" then
              pcall(a.run, target)
              if a.bulk then s.ui:clear_marks() end
            elseif after == "refresh" then
              pcall(a.run, target)
              if a.bulk then s.ui:clear_marks() end
              if s.handle and s.handle.refresh then pcall(s.handle.refresh) end
            elseif after == "back"
                or (type(after) == "string" and after ~= "close")
                or type(after) == "function" then
              -- In-place: action.run dispatches handle_after which navigates
              -- without tearing the singleton down.
              pcall(a.run, target)
              if a.bulk then s.ui:clear_marks() end
            else
              -- "close" or nil: genuine teardown + scheduled run.
              pcall(s.teardown)
              vim.schedule(function() pcall(a.run, target) end)
            end
          end
        end
      end
    end
    pcall(function() s.ui:update_keymaps(keys) end)
  end

  -- 5. Don't reset matcher upfront — defer to first batch for async paths
  -- so the UI keeps showing OLD items during the brief async wait. Sync
  -- paths reset inline below right before adding the new items. This is
  -- the dive-flicker fix: the list never goes empty between OLD and NEW.

  -- 阶段2 C2: live<->standard rebuild path. Re-run the source pipeline +
  -- re-bind on_pattern_change on the SAME windows via populate_session (the
  -- C0 lever). No teardown, no new floats. Skip the anti-flash inline
  -- dispatch below — a live flip intentionally clears to an empty list while
  -- the new rg streams in (there is no "old matching set" to preserve).
  if is_rebuild then
    s.ui.format, s.ui.snacks_format = opts.format, opts.snacks_format
    populate_session(s, source, opts)
    s.source = source
    s.opts   = opts
    -- RB-02 forcing function: a rebuild MUST reuse windows (enforced in
    -- set_dispatch).
    set_dispatch(s, "rebuild", true, "live_flip")
    -- 阶段2 C5 (RB-13): marks are state scoped to a source. A live-flip is a
    -- cross-nav rebuild → the old marks don't address the new result set;
    -- clear them.
    pcall(function() s.ui:clear_marks() end)
    if opts.on_show then
      vim.schedule(function()
        if s.state.torn_down then return end
        pcall(opts.on_show, s.handle)
      end)
    end
    pcall(function() s.ui:set_preview(s.ui:get_selected()) end)
    return s.handle
  end

  -- 6. Source dispatch (mirrors build_session's branches).
  local Finders = require("volt-picker.finders")
  local custom         = opts.items ~= nil
  local custom_finder  = type(opts.finder) == "function"
  local sync_finder, async_finder, async_name
  if not custom and not custom_finder then
    sync_finder  = Finders[source]
    async_name   = STREAMING[source]
    async_finder = async_name and Finders[async_name]
    if not sync_finder and not async_finder and Finders.snacks_async then
      async_finder = function(_opts, on_batch, on_done)
        local cancel, err = Finders.snacks_async(source, _opts, on_batch, on_done)
        if err then
          vim.notify("picker: " .. err, vim.log.levels.WARN)
        end
        return cancel
      end
      -- Mirror build/populate_session: a snacks source with no explicit
      -- format renders through that source's own row formatter. Without this
      -- the in-place path left snacks_format unset, so an in-place swap from a
      -- custom-item parent (a menu / the Everything catalog) into a snacks
      -- source kept the parent's plain format_item — the same source then
      -- LOOKED different depending on which layer you reached it from.
      if opts.format == nil and opts.snacks_format == nil then
        opts.snacks_format = source
      end
    end
  end

  -- Sync the row renderer to the NEW content. _build_item_row prefers
  -- self.format over self.snacks_format, so clearing a stale format_item from
  -- the previous (custom-item) layer is what lets the source's snacks_format
  -- take effect. Custom / custom_finder layers carry their own format here.
  s.ui.snacks_format = opts.snacks_format
  pcall(function() s.ui:set_format(opts.format) end)

  local local_items = {}
  local first_batch = true
  local function append_batch(batch)
    if s.state.torn_down then return end
    if first_batch then
      first_batch = false
      -- Atomically swap from OLD items to NEW: reset matcher right before
      -- adding the first batch so the UI never sees an empty intermediate
      -- state (which causes the dive flicker).
      pcall(function() s.matcher:reset() end)
      local_items = {}
    end
    for _, it in ipairs(batch) do
      it.idx = #local_items + 1
      local_items[#local_items + 1] = it
    end
    s.matcher:add_items(batch)
    vim.schedule(function()
      if s.state.torn_down then return end
      s.ui:set_matched(s.matcher:get_matched())
    end)
  end

  -- 阶段2 bug-fix: custom/sync paths score synchronously via add_items's
  -- _score_and_insert against the matcher's CURRENT compiled pattern. So we
  -- compile the preserved prompt FIRST (run(pat) over the empty all-items set
  -- → total==0 fast-path, synchronous on_done, no async task), THEN add_items
  -- so matches land directly into _matched. The previous order (add_items
  -- then run) reset _matched and deferred to an async task that never
  -- completed under _test_no_wait → matched=0 + prompt not applied.
  local scored_inline = false
  if custom then
    pcall(function() s.matcher:reset() end)
    pcall(function() s.matcher:run(s.ui:get_pattern() or "") end)  -- compile prompt over empty set
    local src = opts.items
    local items
    if type(src) == "function" then
      local ok, r = pcall(src)
      items = (ok and type(r) == "table") and r or {}
    else
      items = src or {}
    end
    for i, it in ipairs(items) do it.idx = i end
    s.matcher:add_items(items)
    local_items = items
    first_batch = false  -- nothing async coming
    scored_inline = true
  elseif custom_finder then
    s.state.cancel_finder = opts.finder(
      { cwd = opts.cwd, dirs = opts.dirs, pattern = opts.pattern, timeout = opts.timeout,
        search = opts.search, origin_win = s.state.origin_win },
      append_batch,
      function() s.state.finder_done = true end)
  elseif async_finder then
    s.state.cancel_finder = async_finder(
      { cwd = opts.cwd, dirs = opts.dirs, pattern = opts.pattern, timeout = opts.timeout,
        search = opts.search, origin_win = s.state.origin_win },
      append_batch,
      function() s.state.finder_done = true end)
  elseif sync_finder then
    pcall(function() s.matcher:reset() end)
    pcall(function() s.matcher:run(s.ui:get_pattern() or "") end)  -- compile prompt over empty set
    local items = sync_finder({ cwd = opts.cwd, pattern = opts.pattern, timeout = opts.timeout })
    if items then
      for i, it in ipairs(items) do it.idx = i end
      s.matcher:add_items(items)
      local_items = items
    end
    first_batch = false
    scored_inline = true
  else
    vim.notify("picker: update_session unknown source '" .. tostring(source) .. "'",
      vim.log.levels.WARN)
    first_batch = false
  end

  -- 7. Publish the matched set for the sync paths. custom/sync already
  -- scored inline against the preserved prompt (run(pat) over the empty set
  -- BEFORE add_items), so just push matched to the UI — do NOT re-run, which
  -- would reset _matched and defer to an async task (the matched=0 bug).
  -- async/custom_finder paths set_matched from append_batch when batches land.
  if scored_inline then
    pcall(function() s.ui:set_matched(s.matcher:get_matched()) end)
  end

  -- 8. Bookkeeping.
  local prev_source = s.source
  s.source = source
  s.opts   = opts
  -- 阶段2 C2/C3: content-level dispatch descriptor (五元组). This path is the
  -- in-place reuse (windows kept, pipeline swapped). A source change vs a
  -- pure re-dispatch both reuse windows here.
  local in_place_reason = (prev_source ~= source) and "source_swap" or "query_change"
  set_dispatch(s, "in_place", true, in_place_reason)
  -- 阶段2 C5 (RB-13): marks are state scoped to a source/result-set. They
  -- SURVIVE a pure query change (the matched set re-filters but addresses the
  -- same items) and CLEAR on a source swap (the old marks no longer address
  -- anything in the new result set). Note: a query-change re-dispatch keeps
  -- prev_source == source, so this leaves marks intact for RB-13's "跨 query
  -- 保留" while honoring "跨 source 清空".
  if in_place_reason == "source_swap" then
    pcall(function() s.ui:clear_marks() end)
  end

  -- 9. Re-fire opts.on_show so router-side chrome (chips_win, etc.) can
  -- refresh its content for the new node. The chips_win.open is now
  -- idempotent (re-renders in-place when state exists), so this no longer
  -- closes+recreates the bar.
  if opts.on_show then
    vim.schedule(function()
      if s.state.torn_down then return end
      pcall(opts.on_show, s.handle)
    end)
  end

  -- 10. Force-render preview for the currently-selected item with the
  -- (possibly swapped) preview_fn / preview_src. The matcher:set_matched
  -- callback fires on_change with the new selection, but its scheduled
  -- set_preview is debounced 30ms and uses the OLD preview key — clear
  -- the cache so the new preview is guaranteed to render.
  s.ui._preview_last_key = nil
  pcall(function() s.ui:set_preview(s.ui:get_selected()) end)

  return s.handle
end

-- vim.ui.select replacement backed by the volt picker. Drop-in for the
-- Neovim contract: select(items, opts, on_choice) where
--   opts.prompt       — title
--   opts.format_item  — item → display string (default tostring)
--   opts.kind         — hint (unused; accepted for compatibility)
--   opts.volt         — layout or function(entries) returning it. May prepare
--                       search text, item.preview.text and a separate formatter.
--   on_choice(item, idx) — chosen item + 1-based index, or (nil) on cancel.
--
-- Install with:  vim.ui.select = require("volt-picker").select
function M.select(items, opts, on_choice)
  items = items or {}
  opts = opts or {}
  on_choice = on_choice or function() end
  local format_item = opts.format_item or tostring

  -- Wrap raw items so volt has a .text to render/match while we keep the
  -- original value + its 1-based index for the callback.
  local entries = {}
  for i, raw in ipairs(items) do
    local label = format_item(raw)
    entries[i] = {
      idx    = i,
      text   = type(label) == "string" and label or tostring(label),
      _raw   = raw,
      _index = i,
    }
  end

  if #entries == 0 then
    vim.schedule(function() on_choice(nil) end)
    return
  end

  -- on_choice must fire exactly once. volt's confirm path tears down (which
  -- schedules on_close) BEFORE scheduling on_confirm, so on_close runs first
  -- and can't yet know a selection is coming. Defer the cancel decision a
  -- beat; on_confirm sets `confirmed` in time to suppress it.
  local confirmed, done = false, false
  local function choose(raw, index)
    if done then return end
    done = true
    on_choice(raw, index)
  end

  -- Defer the open to a clean tick. vim.ui.select is frequently invoked
  -- from inside another picker's confirm callback (e.g. workspace session
  -- actions). Opening synchronously there stacks this picker's floats on
  -- top of the still-tearing-down parent — the choice then runs in the
  -- leftover picker window (so a session load lands in the search-box
  -- window). Scheduling lets the parent finish teardown + restore a normal
  -- current window first. The handle is published on M._last_select.
  local layout = opts.volt
  if type(layout) == "function" then layout = layout(entries) end
  layout = layout or {}
  local function launch()
    local handle = M.open("custom", {
      title      = opts.prompt and (" " .. vim.trim(opts.prompt) .. " ") or " Select ",
      width      = layout.width,
      height     = layout.height or (layout.max_items and 6 + 3 * math.min(#entries, layout.max_items)),
      status     = layout.status,
      hints      = layout.hints,
      preview_text = layout.preview_text,
      items      = entries,
      preview    = layout.preview or false,
      presentation = layout.presentation,
      presentation_keys = layout.presentation_keys,
      on_presentation_change = layout.on_presentation_change,
      confirm_inline = layout.confirm_inline,
      format     = layout.format or function(e) return { { e.text or "", "PickerFile" } } end,
      on_confirm = function(e, close_fn)
        -- iter BL: explicit close (on_confirm no longer auto-tears down).
        if close_fn then close_fn() end
        confirmed = true
        choose(e and e._raw, e and e._index)
      end,
      on_close = function()
        vim.defer_fn(function()
          if not confirmed then choose(nil) end
        end, 20)
      end,
    })
    M._last_select = handle
    if layout.continuation and handle.ui.presentation.focus ~= "preview" then
      require("volt-picker.surface").enter_input(handle.ui.input_win, true)
    end
  end
  -- A sequence of fields closes its previous surface before advancing.
  -- Reserve focus for the next query before more input can hit the source.
  if layout.continuation then launch() else vim.schedule(launch) end
end

-- Opt-in editor for a single field or a multi-line answer. Never takes
-- ownership of vim.ui.input. Returns a function to cancel this input only.
function M.input(opts, on_confirm)
  return require("volt-picker.input").open(opts, on_confirm)
end

-- iter AH: user-facing config entry. Deep-merges into defaults; reapplies
-- highlights immediately. See `lua/picker/config.lua` for shape.
function M.setup(opts)
  require("volt-picker.config").setup(opts)
end

M.config = function() return require("volt-picker.config").get() end

return M
