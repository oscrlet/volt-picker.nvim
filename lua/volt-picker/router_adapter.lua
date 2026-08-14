-- picker/router_adapter.lua — translate a router.nvim node spec into a
-- picker.open() call. Phase-0 scope (iter AK adapter):
--
--   node.title             → opts.title
--   node.items   (fn|tbl)  → opts.items
--   node.on_confirm (fn)   → opts.on_confirm
--   node.actions (array)   → opts.actions  (passthrough, same shape)
--   node.picker_opts.format         → opts.format
--   node.picker_opts.preview="preview" → opts.preview="item"
--   node.picker_opts.layout.preview  → opts.preview enable flag
--
-- Out of scope (Phase 1+ — needs stack + breadcrumb + chip strip):
--   node.footer / chip strip
--   node.actions[*].after = "back" / stack-based navigation
--   node.source (snacks source string — we use volt's own sources)
--   node.preview function (custom previewer)
--
-- Usage:
--   local adapter = require("volt-picker.router_adapter")
--   adapter.open(node_spec, ctx_table)
--
-- ctx_table is forwarded as a 2nd arg to node.items / node.on_confirm /
-- action.run when those expect it. We sniff function arity is router-style:
-- (item, ctx) for actions/on_confirm, (ctx) for items.

local M = {}

local function call_items(items_field, ctx)
  if type(items_field) == "function" then
    local ok, r = pcall(items_field, ctx)
    if ok and type(r) == "table" then return r end
    return {}
  end
  return items_field or {}
end

local function wrap_run(run, ctx)
  return function(item) pcall(run, item, ctx) end
end

local function wrap_on_confirm(on_confirm, ctx)
  return function(item)
    pcall(on_confirm, item, ctx)
  end
end

--- Translate a router node spec into picker.open args.
---@param node table   router node spec
---@param ctx  table?  shared router ctx
---@param hooks table?
---       on_back  : fn(snapshot) — called when user presses <C-h>;
---                  caller (router) handles stack pop / parent reopen.
---       snapshot : table — initial pattern / cursor_idx to restore.
---       back_key : string — defaults to "<C-h>".
---       breadcrumb : string — prefixed to node.title.
---@return table?      picker handle from picker.open
function M.open(node, ctx, hooks)
  ctx   = ctx or {}
  hooks = hooks or {}
  if type(node) ~= "table" then return nil end

  local picker_opts = node.picker_opts or {}

  local title = node.title
  if hooks.breadcrumb and hooks.breadcrumb ~= "" then
    title = (hooks.breadcrumb .. (title or ""))
  end

  local opts = { title = title, snapshot = hooks.snapshot }
  opts.hints = node.hints

  if node.on_confirm then
    opts.on_confirm = wrap_on_confirm(node.on_confirm, ctx)
  end

  if node.actions then
    local mapped = {}
    for _, a in ipairs(node.actions) do
      if a.key and a.run then
        mapped[#mapped + 1] = {
          key   = a.key,
          desc  = a.desc,
          run   = wrap_run(a.run, ctx),
          after = a.after,
        }
      end
    end
    opts.actions = mapped
  end

  if picker_opts.format then opts.format = picker_opts.format end

  if picker_opts.preview == "preview" then
    opts.preview = "item"
  elseif picker_opts.layout and picker_opts.layout.preview == false then
    opts.preview = false
  end

  -- iter AP/AR: status bar. Left = layer breadcrumb (each segment a
  -- separate pill); right = cwd ($HOME → ~). Hooks override:
  --   hooks.status_left  : string | array | chip dict  (raw override)
  --   hooks.status_right : string | array | chip dict
  --   hooks.status_position : "top" | "bottom"
  do
    local left
    if hooks.status_left ~= nil then
      left = hooks.status_left
    else
      -- Build a list of breadcrumb segments. Prefer explicit
      -- hooks.breadcrumb_segments (array); else split hooks.breadcrumb
      -- string by common separators "→" / "/" / ">"; finally append
      -- the current node.title as the last segment.
      local crumbs = {}
      if type(hooks.breadcrumb_segments) == "table" then
        for _, s in ipairs(hooks.breadcrumb_segments) do
          if type(s) == "string" and s ~= "" then crumbs[#crumbs + 1] = s end
        end
      elseif type(hooks.breadcrumb) == "string" and hooks.breadcrumb ~= "" then
        for s in hooks.breadcrumb:gmatch("[^→/>]+") do
          local trimmed = (s:gsub("^%s+", ""):gsub("%s+$", ""))
          if trimmed ~= "" then crumbs[#crumbs + 1] = trimmed end
        end
      end
      if node.title and node.title ~= "" then
        crumbs[#crumbs + 1] = node.title
      end
      left = crumbs
    end
    local right
    if hooks.status_right ~= nil then
      right = hooks.status_right
    else
      right = vim.fn.fnamemodify(vim.fn.getcwd(), ":~")
    end
    opts.status = { left = left, right = right }
    if hooks.status_position then opts.status_position = hooks.status_position end
  end

  -- iter AT: action menu binding. No default — i_CTRL-A is reserved
  -- for inserting previously-inserted text, so router must pick a
  -- non-edit key (e.g. '<C-]>') if it wants this surface.
  if hooks.action_menu_key and hooks.action_menu_key ~= "" then
    opts.action_menu_key = hooks.action_menu_key
  end

  -- iter AL+AM: Phase 1.5 — back navigation. The hook owns whatever
  -- happens after teardown (router would snapshot + reopen parent here).
  --
  -- back_key MUST be supplied explicitly. <C-h> is the conventional
  -- snacks/router default, but in our input box it's the standard
  -- insert-mode backspace / cursor-left motion — defaulting to it
  -- silently hijacks a useful keystroke. Callers must pick a key
  -- that doesn't collide with text editing (`<C-o>`, `<M-h>`, etc.).
  if hooks.on_back then
    local back_key = hooks.back_key
    if back_key and back_key ~= "" then
      opts.keys = opts.keys or {}
      opts.keys[back_key] = function(handle)
        local snap = handle.snapshot()
        handle.teardown()
        vim.schedule(function() pcall(hooks.on_back, snap) end)
      end
    end
  end

  -- iter AL: Phase 1 — source dispatch.
  if node.source then
    -- Snacks-source string ("files" / "recent" / "buffers" / "git_files" /
    -- "grep"). Volt picker's source names align 1:1.
    return require("volt-picker").open(node.source, opts)
  end

  if node.items ~= nil then
    if type(node.items) == "function" then
      opts.items = function() return call_items(node.items, ctx) end
    else
      opts.items = node.items
    end
    return require("volt-picker").open("custom", opts)
  end

  -- No source, no items → nothing to render. Caller is expected to handle.
  return nil
end

-- Called by router.backend (iter-volt-1) when cfg.backend = "volt". The
-- caller already translated snacks-shape opts into a partial adapter
-- shape (the `tr` arg). We add any final defaults (status bar from cwd,
-- preview = item.preview fallback) and dispatch:
--   tr._source      → source-string node (picker.open(source, ...))
--   tr.items        → custom-items node
--   tr.finder       → opts.finder Phase-2c node
--   otherwise       → nothing to render; return nil to let backend warn.
function M._open_from_snacks_opts(_snacks_opts, tr)
  if type(tr) ~= "table" then return nil end
  -- Strip the marker before forwarding.
  local source = tr._source
  tr._source = nil

  if tr.finder then
    return require("volt-picker").open(source or "custom", tr)
  end
  if source then
    return require("volt-picker").open(source, tr)
  end
  if tr.items ~= nil then
    return require("volt-picker").open("custom", tr)
  end
  return nil
end

return M
