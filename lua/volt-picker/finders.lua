-- picker/finders.lua — delegates subprocess sources to snacks.picker.source.
-- buffers/recent stay pure Lua.
--
-- Sync APIs : function(opts) → item[]
-- Async APIs: function(opts, on_batch, on_done) → cancel_fn
local DEFAULT_SCORE = require("snacks.picker.core.matcher").DEFAULT_SCORE

local M = {}

-- snacks.picker.source.{files,grep} touch only `ctx.filter.{search,cwd}`,
-- `ctx.picker.opts.debug.<source>`, and `ctx:opts(t)` (overlays t onto
-- picker.opts and returns it). A 6-line inline literal at each call site
-- below satisfies the contract — no shared shim needed.

-- Drive a snacks-style async finder (function(cb)) inside an Async coroutine,
-- batching emitted items into on_batch every ~50ms, then on_done.
-- 50ms (≈20Hz) is the perceptual limit for "instant first frame", so
-- user-facing latency is unchanged, but redraw pressure during streaming
-- drops 5× — leaves budget for keystroke handling. See §L.3.
-- iter BB: `no_file_fallback` — when true, don't fabricate item.file
-- from item.text. Non-file snacks sources (git_log, lsp_symbols,
-- meta_pickers, etc.) emit items whose text is NOT a path; faking a
-- file makes the preview try readfile() on a commit message and fail.
local function drive(finder_fn, on_batch, on_done, drive_opts)
  drive_opts = drive_opts or {}
  local no_file_fallback = drive_opts.no_file_fallback == true
  local Async = require("snacks.picker.util.async")
  local cancelled = false
  local buffer = {}
  local flush_scheduled = false
  local idx = 0

  local function emit_batch()
    flush_scheduled = false
    if cancelled or #buffer == 0 then return end
    local out = buffer
    buffer = {}
    pcall(on_batch, out)
  end

  local function schedule_flush()
    if flush_scheduled or cancelled then return end
    flush_scheduled = true
    vim.defer_fn(emit_batch, 50)
  end

  local async = Async.new(function()
    finder_fn(function(item)
      if cancelled then return end
      if item.resolve then pcall(item.resolve, item) end
      idx = idx + 1
      item.idx = idx
      item.score = item.score or DEFAULT_SCORE
      if not no_file_fallback then
        item.file = item.file or item.text
      end
      -- Snacks file/grep sources emit `item.file` relative to `item.cwd`
      -- (rg/fd are spawned with cwd set, so their paths are relative to
      -- it). Volt's preview readfile + on_confirm :edit both run from
      -- vim's cwd — when picker cwd ≠ vim cwd (e.g. `<leader>cs` grep
      -- scoped to buf_dir), the relative path doesn't resolve. Promote
      -- to absolute here at the adapter boundary so every downstream
      -- consumer sees a path it can open directly.
      if item.file and item.cwd and not vim.startswith(item.file, "/") then
        item.file = item.cwd .. "/" .. item.file
      end
      buffer[#buffer + 1] = item
      schedule_flush()
    end)
  end):on("done", function()
    -- Final synchronous flush + done callback.
    vim.schedule(function()
      if cancelled then return end
      emit_batch()
      pcall(on_done)
    end)
  end)

  return function()
    if cancelled then return end
    cancelled = true
    pcall(function() async:abort() end)
  end
end

-- Build a minimal ctx literal that snacks source modules accept. Inlined
-- at each call site (3 sites) to keep this file shim-free.
local function ctx_for(opts)
  local picker_opts = {
    debug = { proc = false, files = false, extmarks = false, grep = false },
    limit = opts.limit or math.huge,
    cwd = opts.cwd,
  }
  -- Prefer the originating window when the caller threads it through (set
  -- by picker/init.lua state.origin_win at build_session time). On an
  -- update_session dispatch the picker is already focused, so falling back
  -- to nvim_get_current_win() would resolve cword against the empty
  -- prompt buffer — sources like grep_word would silently return zero
  -- results and the matcher would keep the previous frame's content.
  local cur_win = (opts.origin_win and vim.api.nvim_win_is_valid(opts.origin_win))
                  and opts.origin_win
                  or vim.api.nvim_get_current_win()
  local cur_buf = vim.api.nvim_win_get_buf(cur_win)

  -- iter BG: capture the word under cursor in the window the picker was
  -- invoked from. Sources like grep_word resolve their search term via
  -- `opts.search(picker)` → `picker:word()`.
  local cword = ""
  pcall(function()
    cword = vim.api.nvim_win_call(cur_win, function()
      return vim.fn.expand("<cword>")
    end) or ""
  end)

  -- iter AY: a picker stub that snacks sources poke at (e.g.
  -- ctx.picker:set_cwd() in git.files, ctx.picker.matcher.pattern in
  -- live sources). All ops are no-ops or trivial.
  local picker_stub = {
    opts = picker_opts,
    set_cwd = function(self, cwd) self.opts.cwd = cwd end,
    matcher = { pattern = opts.pattern or "" },
    word = function() return cword end,
    -- main: the window some sources read via nvim_win_get_buf(ctx.picker.main)
    -- (e.g. lsp_config). Additive — sources that don't use it are unaffected.
    main = cur_win,
  }

  -- iter BG: some snacks sources (diagnostics, lines, lsp, ...) call
  -- `ctx.filter:filter(items)` / `ctx.filter:match(item)` to apply a
  -- source-level filter. Volt does its own matching downstream via
  -- picker.matcher, so the source filter is redundant — provide a
  -- pass-through that mirrors snacks's `filter.all` branch (returns items
  -- untouched). Also callable as `ctx.filter(items)` like the real Filter.
  local filter = {
    cwd = opts.cwd or vim.fn.getcwd(),
    search = opts.pattern or "",
    pattern = opts.pattern or "",
    source_id = 1,
    current_win = cur_win,
    current_buf = cur_buf,
    -- buf: diagnostics reads `ctx.filter.buf` as the bufnr to scope to;
    -- nil = all buffers (matches snacks's unscoped `diagnostics` source).
    buf = nil,
    all = true,
    match = function() return true end,
  }
  filter.filter = function(_, items) return items end
  setmetatable(filter, { __call = function(_, items) return items end })

  local ctx
  ctx = setmetatable({
    picker = picker_stub,
    filter = filter,
  }, {
    __index = {
      opts = function(self, t)
        return setmetatable(t or {}, { __index = self.picker.opts })
      end,
      -- snacks's git.files uses ctx:git_root() when opts.cwd is nil.
      git_root = function(self)
        local cwd = self.filter.cwd or vim.fn.getcwd()
        local out = vim.fn.systemlist({ "git", "-C", cwd, "rev-parse", "--show-toplevel" })
        if vim.v.shell_error ~= 0 then return cwd end
        return (out[1] or cwd)
      end,
    },
  })
  return ctx
end

function M.files_async(opts, on_batch, on_done)
  opts = opts or {}
  local ctx = ctx_for(opts)
  local source_opts = setmetatable({
    cwd = opts.cwd, hidden = opts.hidden, ignored = opts.ignored,
    follow = opts.follow, live = false, dirs = opts.dirs,
  }, { __index = ctx.picker.opts })
  local finder_fn = require("snacks.picker.source.files").files(source_opts, ctx)
  return drive(finder_fn, on_batch, on_done)
end

function M.git_files_async(opts, on_batch, on_done)
  opts = opts or {}
  local cwd = opts.cwd or vim.fn.getcwd()
  local ctx = ctx_for(vim.tbl_extend("force", opts, { cwd = cwd }))
  local source_opts = setmetatable({ cwd = cwd }, { __index = ctx.picker.opts })
  -- snacks moved git_files: source.files.git_files → source.git.files
  local git = require("snacks.picker.source.git")
  local files_mod = require("snacks.picker.source.files")
  local finder_fn = (git.files or files_mod.git_files)(source_opts, ctx)
  return drive(finder_fn, on_batch, on_done)
end

function M.grep_async(opts, on_batch, on_done)
  opts = opts or {}
  if not opts.pattern or opts.pattern == "" then
    vim.schedule(function() pcall(on_done) end)
    return function() end
  end
  local ctx = ctx_for(opts)
  local source_opts = setmetatable({
    cwd = opts.cwd, hidden = opts.hidden, ignored = opts.ignored,
    follow = opts.follow, need_search = true, dirs = opts.dirs,
  }, { __index = ctx.picker.opts })
  local finder_fn = require("snacks.picker.source.grep").grep(source_opts, ctx)
  return drive(finder_fn, on_batch, on_done)
end

-- Sync wrappers: drive the async path, collect into an array.
local function sync(async_fn, opts)
  local items, done = {}, false
  async_fn(opts, function(batch)
    for _, it in ipairs(batch) do items[#items + 1] = it end
  end, function() done = true end)
  vim.wait(opts and opts.timeout or 2000, function() return done end)
  return items
end

function M.files(opts) return sync(M.files_async, opts or {}) end
function M.git_files(opts) return sync(M.git_files_async, opts or {}) end
function M.grep(opts)
  opts = opts or {}
  if not opts.pattern or opts.pattern == "" then
    vim.notify("grep: missing opts.pattern", vim.log.levels.WARN)
    return {}
  end
  return sync(M.grep_async, opts)
end

-- In-memory sources unchanged.
function M.buffers(_)
  local cur = vim.api.nvim_get_current_buf()
  local items = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if buf ~= cur and vim.fn.buflisted(buf) == 1 and vim.api.nvim_buf_is_loaded(buf) then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" then
        items[#items + 1] = { idx = #items + 1, score = DEFAULT_SCORE, text = name, file = name }
      end
    end
  end
  return items
end

function M.recent(_)
  local items = {}
  for _, path in ipairs(vim.v.oldfiles or {}) do
    if vim.fn.filereadable(path) == 1 then
      items[#items + 1] = { idx = #items + 1, score = DEFAULT_SCORE, text = path, file = path }
    end
  end
  return items
end

-- iter AY: dynamic snacks source dispatch. Many snacks sources
-- (git_log, git_status, lsp_*, diagnostics, lines, marks, notifications,
-- meta_*, vim_*, ...) are not first-class here. Rather than hand-wrap
-- each one, look them up by name. The lookup mirrors snacks's own
-- `Config.field` resolver:
--   1. Resolve source-name → finder-string via sources config
--      (e.g. "marks" → "vim_marks", "notifications" → "snacks_notifier").
--   2. Split finder-string on the last "_"/"#" → module + field.
--      `git_log` → `source.git.log`. `lsp_workspace_symbols` →
--      `source.lsp.workspace_symbols` (which doesn't exist) → falls
--      back to splitting earlier: see below.
--   3. Build a snacks-shape ctx, call finder(opts, ctx), drive the
--      result.
local function resolve_snacks_finder(source)
  -- 1. Resolve through sources config to a finder string.
  local ok, sources = pcall(require, "snacks.picker.config.sources")
  local finder_name = source
  if ok and type(sources) == "table" then
    local entry = sources[source]
    if type(entry) == "table" and type(entry.finder) == "string" then
      finder_name = entry.finder
    end
  end

  -- 2. Resolve finder_name → function. Mirrors snacks.picker.config.field.
  --    "git_log"            → source.git.log
  --    "lsp_symbols"        → source.lsp.symbols
  --    "vim_marks"          → source.vim.marks
  --    "snacks_notifier"    → source.snacks_notifier (no field)
  --    "lsp.config#find"    → source.lsp.config.find
  --    "lsp_workspace_symbols" needs special care: snacks's lsp.symbols
  --    handles workspace via opts. The finder name in snacks sources
  --    config for workspace_symbols is "lsp_symbols" with opts.workspace
  --    = true; so we only hit the lsp.symbols path via step 1.
  local function try(modpath, field)
    local mok, mod = pcall(require, "snacks.picker.source." .. modpath)
    if not mok or type(mod) ~= "table" then return nil end
    if field then
      return type(mod[field]) == "function" and mod[field] or nil
    end
    -- No field: module itself must be callable (rare) or expose a
    -- default — most snacks finder modules don't, so we return nil.
    return nil
  end

  -- 2a. Direct "module.field" via "#": "lsp.config#find" → lsp.config.find
  do
    local mod, field = finder_name:match("^(.-)#(.+)$")
    if mod and field then
      local fn = try(mod:gsub("%.", "."), field)
      if fn then return fn end
    end
  end

  -- 2b. Split on last "_": "git_log" → mod="git", field="log"
  do
    local mod, field = finder_name:match("^(.-)_(.+)$")
    while mod and field do
      local fn = try(mod, field)
      if fn then return fn end
      -- Try splitting at the next earlier "_" — e.g.
      --   "lsp_incoming_calls" first tries lsp.incoming_calls,
      --   which exists (incoming_calls is a function on lsp).
      -- This loop handles cases where the first split picked wrong.
      local prev_mod, prev_field = field:match("^(.-)_(.+)$")
      if not prev_mod then break end
      mod   = mod .. "_" .. prev_mod
      field = prev_field
    end
  end

  -- 2c. Whole name as module + identical field name? "snacks_notifier"
  --     etc. Try `source.<name>.<name>` then `source.<name>` callable.
  do
    local fn = try(finder_name, finder_name) or try(finder_name, "find")
    if fn then return fn end
  end

  return nil
end

-- Drive any resolved snacks finder. Returns cancel_fn.
function M.snacks_async(source, opts, on_batch, on_done)
  opts = opts or {}
  local finder = resolve_snacks_finder(source)
  if not finder then
    vim.schedule(function() pcall(on_done) end)
    return function() end, ("unknown snacks source '%s'"):format(source)
  end

  local ctx = ctx_for(opts)

  -- Inherit per-source defaults from snacks config (e.g. git_log sets
  -- args + format implicitly; lsp_symbols sets filter etc.). Caller's
  -- opts overlay on top.
  local sok, sources = pcall(require, "snacks.picker.config.sources")
  local source_defaults = (sok and type(sources) == "table" and type(sources[source]) == "table")
      and sources[source] or {}

  local source_opts = setmetatable({}, { __index = ctx.picker.opts })
  for k, v in pairs(source_defaults) do source_opts[k] = v end
  for k, v in pairs(opts) do source_opts[k] = v end
  -- Standardize a few derived fields.
  source_opts.cwd = opts.cwd or vim.fn.getcwd()
  source_opts.live = opts.live

  -- iter BG: resolve the source's `search` term. snacks's grep_word (and
  -- friends) ship `search = function(picker) return picker:word() end`;
  -- snacks's real pipeline calls it through the Filter, but we build the
  -- filter by hand, so resolve it here and seed ctx.filter.search. Without
  -- this the grep source sees an empty search and returns nothing.
  local search = source_opts.search
  if type(search) == "function" then
    local ok_s, s = pcall(search, ctx.picker)
    search = ok_s and s or nil
  end
  if type(search) == "string" and search ~= "" then
    source_opts.search = search
    ctx.filter.search = search
  end

  -- iter BA: meta sources (snacks.picker.source.meta.{pickers,layouts,
  -- actions,preview,format}) inspect `opts.sources` / `opts.layouts` /
  -- `opts.actions` to enumerate the catalog. snacks.picker.config.init
  -- does this injection during its normalize pass; we bypass that
  -- pipeline, so inject manually.
  if sok and type(sources) == "table" then
    source_opts.sources = source_opts.sources or sources
  end
  local lok, layouts = pcall(require, "snacks.picker.config.layouts")
  if lok and type(layouts) == "table" then
    source_opts.layouts = source_opts.layouts or layouts
  end

  local ok_call, result_or_err = pcall(finder, source_opts, ctx)
  if not ok_call then
    vim.schedule(function() pcall(on_done) end)
    return function() end, ("snacks finder '%s' error: %s"):format(source, tostring(result_or_err))
  end

  local result = result_or_err

  -- finder may return: items[] (sync), or function(cb) (async).
  -- iter BB: don't fabricate item.file for snacks dynamic sources —
  -- preview dispatch keys off real .file / .commit / .preview instead.
  if type(result) == "table" then
    vim.schedule(function()
      local norm = {}
      for i, item in ipairs(result) do
        if item.resolve then pcall(item.resolve, item) end
        item.idx = i
        item.score = item.score or DEFAULT_SCORE
        norm[#norm + 1] = item
      end
      if #norm > 0 then pcall(on_batch, norm) end
      pcall(on_done)
    end)
    return function() end
  end

  if type(result) == "function" then
    return drive(result, on_batch, on_done, { no_file_fallback = true })
  end

  vim.schedule(function() pcall(on_done) end)
  return function() end
end

return M
