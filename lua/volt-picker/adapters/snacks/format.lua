-- picker/snacks_format.lua — drive snacks's own row formatters as a pure
-- formatting backend, so volt doesn't have to re-implement tree / lsp_symbol
-- / git_status / diagnostic / buffer / keymap / ... row rendering.
--
-- Snacks formats a list row through `format(item, picker)` → a list of
-- `{text, hl}` / extmark segments, then `highlight.to_text` flattens that
-- into `(text, extmarks)`. The only thing tying that pipeline to a live
-- picker is a small instance surface: `opts`, `matcher`, `cwd()`, `count()`,
-- `list`, `formatters`. We build a STUB picker carrying just those, so the
-- formatters run with no snacks window / finder / list attached.
--
-- Verified by tests/picker/spike_snacks_format.lua (10/0): util.resolve is
-- instance-free, matcher:positions works detached, and formatters that poke
-- picker.list / picker:count() survive the stub.
--
-- Output is a `{ text = string, extmarks = Extmark[] }` table. Each extmark
-- is snacks-shaped: a positioned highlight `{col, end_col, hl_group}` or a
-- virt_text extmark `{col, virt_text, virt_text_pos, hl_mode}`. The caller
-- (ui.lua `_build_item_row`) renders `text` as a real buffer line and
-- applies the extmarks; volt's 3-row block / rail / sel-bg wrapping is
-- orthogonal (it operates at line level).

local M = {}

-- ── snacks module access ───────────────────────────────────────────────────
-- highlight/util/format/config are lazy fields on `Snacks.picker`, NOT
-- standalone `require`-able modules. Pull them through the namespace after
-- ensuring snacks is loaded + its picker config registered.
local _snacks
local function snacks()
  if _snacks then return _snacks end
  local ok, s = pcall(require, "snacks")
  if not ok or not s or not s.picker then return nil end
  -- force lazy field registration (config/highlight/util/format getters)
  pcall(function() s.picker.config.setup() end)
  _snacks = s
  return s
end

--- Is the snacks formatting pipeline available?
---@return boolean
function M.available()
  local s = snacks()
  return s ~= nil
    and s.picker ~= nil
    and s.picker.highlight ~= nil
    and s.picker.config ~= nil
end

-- ── stub picker cache ───────────────────────────────────────────────────────
-- Keyed by source name. The stub is cheap but config.get does a deep merge,
-- so cache per source. Pattern is set on the matcher per-format call (cheap)
-- rather than baked into the stub, so one stub serves all patterns.
local _stubs = {}

--- Build (or fetch cached) a stub picker for a source.
---@param source_name string|nil  snacks source name (nil → "files" defaults)
---@return table|nil stub
function M.stub_for(source_name)
  local s = snacks()
  if not s then return nil end
  local key = source_name or "_default"
  local cached = _stubs[key]
  if cached then return cached end

  local ok, stub = pcall(function()
    local config = s.picker.config
    local opts = config.get({ source = source_name })
    local format_fn = config.format(opts)
    local Matcher = require("volt-picker.adapters.snacks").matcher()
    local matcher = Matcher.new(opts.matcher or {})

    return {
      opts       = opts,
      matcher    = matcher,
      formatters = opts.formatters,
      format     = format_fn,
      -- instance methods a handful of formatters poke
      cwd        = function() return vim.fn.getcwd() end,
      count      = function() return 1 end,
      is_focused = function() return false end,
      list       = { selected = {}, _stub = true },
    }
  end)
  if not ok then return nil end
  _stubs[key] = stub
  return stub
end

--- Drop cached stubs (e.g. after a snacks config change in :Lazy reload).
function M.reset()
  _stubs = {}
  _snacks = nil
end

-- ── format one item ─────────────────────────────────────────────────────────
-- Mirrors snacks core/list.lua M:format(item), minus the selected-prefix and
-- field-pattern bookkeeping that volt renders itself. Keeps the text-match
-- highlighting (the highlighted query characters) since that's a core visual.
--
---@param stub table        from M.stub_for
---@param item table        snacks-shaped item
---@param width number      target render width (inner list width)
---@param pattern? string   current query, for match-position highlighting
---@return { text: string, extmarks: table[] } | nil
function M.format(stub, item, width, pattern)
  if not stub or not item then return nil end
  local s = snacks()
  if not s then return nil end
  local hl = s.picker.highlight
  local util = s.picker.util

  local ok, res = pcall(function()
    util.resolve(item)
    local line = stub.format(item, stub)
    line = hl.resolve(line, width or 80)

    -- drop trailing whitespace-only segments (snacks does this so the row
    -- doesn't carry padding hls past content)
    while #line > 0 and type(line[#line][1]) == "string" and line[#line][1]:find("^%s*$") do
      table.remove(line)
    end

    local text, extmarks = hl.to_text(line)

    -- text-match highlighting: light up the query characters in the row.
    if pattern and pattern ~= "" then
      if stub.matcher.pattern ~= pattern then
        pcall(function() stub.matcher:init(pattern) end)
      end
      local probe = { text = text:gsub("%s*$", ""), idx = 1, score = 0, file = item.file }
      local positions = stub.matcher:positions(probe)
      hl.matches(extmarks, positions.text or {})
    end

    return { text = text, extmarks = extmarks }
  end)
  if not ok then return nil end
  return res
end

return M
