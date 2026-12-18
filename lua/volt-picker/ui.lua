-- picker/ui.lua — iter W: 3-window split with tiered surfaces + inner pad +
-- preview line numbers. No pane labels (content is self-explanatory).
--
-- Owns:
--   * input float  — own buf, own border, winhl=PickerInputBg
--       1-line buf `<lead><prompt><pat>`; cursor lives on lnum 1.
--   * list float   — own buf, own border, winhl=PickerListBg
--       volt-rendered list (one or three rows per target, no inner pad).
--   * preview float — own buf, own border, winhl=PickerPreviewBg
--       ts-highlighted scratch buf, number=on.
--   * selection state, scroll top, match-position highlight, preview pane.
--
-- Public surface (see docs/picker-volt-build.md §Q):
--   UI.new(opts) → ui
--   ui:set_pattern(text)      ui:get_pattern()       ui:on_pattern_change(cb)
--   ui:set_matched(list)      ui:get_selected()      ui:set_selected(i)
--   ui:move(±N)               ui:scroll(±N)
--   ui:on_select(cb)          ui:on_change(cb)
--   ui:set_preview(item)      ui:open()              ui:close()
--   ui:redraw()
--
-- New fields exposed (iter Q):
--   ui.input_win, ui.input_buf
--   ui.list_win,  ui.list_buf
--   ui.preview_win, ui.preview_buf
--   ui.win  → alias of input_win  (back-compat for harnesses + WinClosed)
--   ui.buf  → alias of list_buf   (back-compat for harnesses inspecting volt)
--
-- Notes (iter T):
--   * The visual divider between input / list / preview is the 3-tier bg
--     delta from picker-visual-layering.md §2.1 (mid / sink / raised).
--   * Cursor always lives in `input_win` on lnum 2 (insert mode). The list and
--     preview wins are unfocused.
--   * `_apply_sel_bg` paints the complete density-selected target block.
--   * Vertical row gap between input and list = 1 row (iter T.2).
--   * Inner padding: 1 leading + 1 trailing pad row in each pane; horizontal
--     right pad of 2 cells trimmed off _inner_w. Left pad already lead=3.

local api = vim.api
local volt = require("volt")
local heading = require("volt-picker.heading")
local strw = vim.fn.strdisplaywidth
local cfg  = require("volt-picker.config")

local M = {}

local function opt(path, fallback)
  local o = cfg.get()
  for seg in path:gmatch("[^.]+") do
    if type(o) ~= "table" then return fallback end
    o = o[seg]
  end
  if o == nil then return fallback end
  return o
end

-- ─── Highlight groups ─────────────────────────────────────────────────────────

local function hl_exists(name)
  return vim.fn.hlexists(name) == 1
end

--- Resolve a hl group's `bg` by walking the link chain to a concrete
--- value. Returns nil if no bg ever resolves.
local function resolve_bg(name)
  local seen = {}
  local cur = name
  while cur and not seen[cur] do
    seen[cur] = true
    local ok, hl = pcall(api.nvim_get_hl, 0, { name = cur, link = false })
    if not ok then return nil end
    if hl.bg then return hl.bg end
    if hl.link then
      cur = hl.link
    else
      return nil
    end
  end
  return nil
end

local function resolve_fg(name)
  local seen = {}
  local cur = name
  while cur and not seen[cur] do
    seen[cur] = true
    local ok, hl = pcall(api.nvim_get_hl, 0, { name = cur, link = false })
    if not ok then return nil end
    if hl.fg then return hl.fg end
    if hl.link then
      cur = hl.link
    else
      return nil
    end
  end
  return nil
end

-- iter AA refinement: lazy cache of `PickerSel_<hl>` variants. Each
-- variant keeps the original group's fg (icon color, syntax color)
-- but pins bg to PickerSelBg so the selected row reads as one block
-- without holes where a base hl had its own bg (devicons / Function /
-- Comment / SnacksPicker* all set bg in some themes).
local sel_variant_cache = {}
local function sel_variant(orig_hl)
  if not orig_hl or orig_hl == "" then return orig_hl end
  local hit = sel_variant_cache[orig_hl]
  if hit then return hit end
  local fg = resolve_fg(orig_hl)
  local sel_bg = resolve_bg("PickerSelBg")
  local name = "PickerSel_" .. orig_hl
  if fg and sel_bg then
    api.nvim_set_hl(0, name, { fg = fg, bg = sel_bg })
  elseif fg then
    api.nvim_set_hl(0, name, { fg = fg })
  else
    -- Can't resolve fg: link to PickerSelBg so at least bg matches.
    api.nvim_set_hl(0, name, { link = "PickerSelBg" })
  end
  sel_variant_cache[orig_hl] = name
  return name
end


--- Derive a "blended border" hl group whose fg + bg both equal the
--- given pane's bg. Per iter R: borders read as invisible padding so
--- each pane becomes a pure color block (§2.1 big-block aesthetic).
local function set_blended_border(name, pane_bg_group)
  local bg = resolve_bg(pane_bg_group)
  if bg then
    api.nvim_set_hl(0, name, { fg = bg, bg = bg })
  else
    api.nvim_set_hl(0, name, { link = pane_bg_group })
  end
end

local function setup_highlights()
  -- Legacy PickerNormal kept for back-compat with downstream HL link chains.
  api.nvim_set_hl(0, "PickerNormal", { link = "NormalFloat", default = true })

  -- Legacy generic border. Kept for any caller still using PickerBorder.
  api.nvim_set_hl(0, "PickerBorder", { link = "FloatBorder", default = true })

  -- Divider line (─ chars). Unused in iter Q (no in-buf divider) but kept.
  api.nvim_set_hl(0, "PickerSeparator", { link = "LineNr", default = true })

  -- ── 3-tier surface palette (iter Q/S) ──
  -- input  : mid raised (base46 one_bg)
  -- list   : sink, deepest (base46 darker_black)
  -- preview: subordinate read-only well (WorkbenchSurfaceSunken when the
  -- host visual language provides it; legacy themes keep one_bg2 fallback)
  --
  -- Lookup chain per pane: SnacksPicker* → base46 token → Normal/NormalFloat.
  -- Iter S adds the base46 middle fallback so NvChad users get 3-tier
  -- differentiation automatically even without explicit SnacksPicker* setup.
  -- Compatibility with an already-active theme must not load a distribution.
  local base46 = package.loaded.base46
  local pal, base16
  if type(base46) == 'table' and base46.get_theme_tb then
    local pal_ok, p = pcall(base46.get_theme_tb, "base_30")
    if pal_ok then pal = p end
    local base16_ok, p16 = pcall(base46.get_theme_tb, "base_16")
    if base16_ok then base16 = p16 end
  end
  local focus_fg = (base16 and base16.base0D)
    or resolve_fg("WorkbenchAccentFocus")
    or (pal and pal.green)
    or "#a7c080"

  -- NOTE: theme-derived groups below are set WITHOUT `default = true`. They
  -- depend on theme state (SnacksPicker*/base46) that may not exist at first
  -- load; setup_highlights re-runs on ColorScheme, so the latest run must
  -- WIN — `default = true` would pin a wrong early-load value forever (the
  -- two-tone gray-column regression). See project-volt-picker-highlight-timing.
  local function tier_hl(name, snacks_group, base46_field, fallback_link)
    if hl_exists(snacks_group) then
      api.nvim_set_hl(0, name, { link = snacks_group })
    elseif pal and pal[base46_field] then
      api.nvim_set_hl(0, name, { bg = pal[base46_field] })
    else
      api.nvim_set_hl(0, name, { link = fallback_link })
    end
  end

  tier_hl("PickerInputBg",   "SnacksPickerInput",   "one_bg",       "NormalFloat")
  tier_hl("PickerListBg",    "SnacksPickerList",    "darker_black", "Normal")
  if hl_exists("WorkbenchSurfaceSunken") then
    api.nvim_set_hl(0, "PickerPreviewBg", { link = "WorkbenchSurfaceSunken" })
  else
    tier_hl("PickerPreviewBg", "SnacksPickerPreview", "one_bg2", "NormalFloat")
  end

  -- The "> " prompt glyph.
  api.nvim_set_hl(0, "PickerPrompt", { link = "String", default = true })

  -- Filename.
  if hl_exists("SnacksPickerFile") then
    api.nvim_set_hl(0, "PickerFile", { link = "SnacksPickerFile" })
  else
    api.nvim_set_hl(0, "PickerFile", { link = "Function" })
  end

  -- Dir text (right side).
  if hl_exists("SnacksPickerDir") then
    api.nvim_set_hl(0, "PickerDir", { link = "SnacksPickerDir" })
  else
    api.nvim_set_hl(0, "PickerDir", { link = "Comment" })
  end

  -- Match-position highlight.
  if hl_exists("SnacksPickerMatch") then
    api.nvim_set_hl(0, "PickerMatch", { link = "SnacksPickerMatch" })
  else
    api.nvim_set_hl(0, "PickerMatch", { link = "Search" })
  end

  -- Segmented Chrome: Breadcrumb and Hint share one tonal surface and one
  -- direction-aware divider token. Content highlights remain fg-only.
  api.nvim_set_hl(0, "PickerStatusBar", { link = "PickerChromeSurface", default = true })
  api.nvim_set_hl(0, "PickerChromeSurface", { link = "PickerInputBg", default = true })
  api.nvim_set_hl(0, "PickerChromeDivider", { link = "WinSeparator", default = true })
  api.nvim_set_hl(0, "PickerHintBar", { link = "PickerChromeSurface", default = true })
  api.nvim_set_hl(0, "PickerHintCanvas", { link = "PickerChromeSurface", default = true })
  api.nvim_set_hl(0, "PickerHintKey", { link = "PickerStatusDim", default = true })
  api.nvim_set_hl(0, "PickerHintFocus", { link = "PickerStatusLeft", default = true })
  api.nvim_set_hl(0, "PickerHintModifier", { link = "Function", default = true })
  api.nvim_set_hl(0, "PickerHintLabel", { link = "Comment", default = true })

  -- iter BC: preview target-line band (lsp symbol / grep / diagnostic
  -- match row). Visible cursorline-ish band so the match is locatable.
  if hl_exists("Visual") then
    api.nvim_set_hl(0, "PickerPreviewTarget", { link = "Visual" })
  elseif hl_exists("SnacksPickerPreviewCursorLine") then
    api.nvim_set_hl(0, "PickerPreviewTarget",
      { link = "SnacksPickerPreviewCursorLine" })
  elseif hl_exists("CursorLine") then
    api.nvim_set_hl(0, "PickerPreviewTarget", { link = "CursorLine" })
  else
    api.nvim_set_hl(0, "PickerPreviewTarget", { link = "Visual" })
  end

  -- Segmented Chrome owns the shelf background once. Breadcrumb/cwd content
  -- groups are fg-only; embedded Workbench themes own the semantic aliases,
  -- while standalone Volt sessions receive palette-derived fallbacks.
  do
    local left_bg = (pal and (pal.one_bg3 or pal.one_bg2 or pal.one_bg)) or "#3a4248"
    local left_fg = (pal and (pal.white or pal.light_grey)) or "#d3c6aa"
    local right_fg = (pal and (pal.light_grey or pal.grey_fg2)) or "#d3c6aa"
    if hl_exists("WorkbenchChrome") then
      api.nvim_set_hl(0, "PickerChromeSurface", { link = "WorkbenchChrome" })
      api.nvim_set_hl(0, "PickerChromeDivider", {
        link = hl_exists("WorkbenchChromeDivider")
          and "WorkbenchChromeDivider" or "WinSeparator",
      })
      api.nvim_set_hl(0, "PickerHintBar", { link = "WorkbenchChrome" })
      api.nvim_set_hl(0, "PickerHintCanvas", { link = "WorkbenchChrome" })
      api.nvim_set_hl(0, "PickerHintKey", {
        link = hl_exists("WorkbenchHintKey") and "WorkbenchHintKey" or "PickerStatusDim",
      })
      api.nvim_set_hl(0, "PickerHintFocus", {
        link = hl_exists("WorkbenchHintFocus") and "WorkbenchHintFocus" or "PickerStatusLeft",
      })
      api.nvim_set_hl(0, "PickerHintModifier", {
        link = hl_exists("WorkbenchHintModifier") and "WorkbenchHintModifier" or "Function",
      })
      api.nvim_set_hl(0, "PickerHintLabel", {
        link = hl_exists("WorkbenchHintLabel") and "WorkbenchHintLabel" or "Comment",
      })
    else
      api.nvim_set_hl(0, "PickerChromeSurface", { fg = left_fg, bg = left_bg })
    end
    api.nvim_set_hl(0, "PickerStatusBar", { link = "PickerChromeSurface" })
    api.nvim_set_hl(0, "PickerStatusLeft",  { fg = left_fg })
    api.nvim_set_hl(0, "PickerStatusRight", { fg = right_fg })

    -- iter BR (chip B+D): breadcrumb identity by COLOUR on the icon glyph
    -- only — a muted semantic hue per source family. These are fg-only groups
    -- (no bg), layered UNDER the pill bg group in the virt_text chunk so the
    -- icon keeps the active pill's surface (or stays transparent when dim).
    -- The label stays neutral; colour rides the glyph, shape rides the family.
    local function chip_fg(key, fallback)
      return (pal and pal[key]) or fallback
    end
    api.nvim_set_hl(0, "PickerChipSearch", { fg = chip_fg("yellow", "#dbbc7f") })
    api.nvim_set_hl(0, "PickerChipGit",    { fg = chip_fg("green",  "#83c092") })
    api.nvim_set_hl(0, "PickerChipLsp",    { fg = chip_fg("blue",   "#7393b3") })
    api.nvim_set_hl(0, "PickerChipDiag",   { fg = chip_fg("orange", "#e69875") })
    if hl_exists("WorkbenchAccentFocus") then
      api.nvim_set_hl(0, "PickerChipNav", { link = "WorkbenchAccentFocus" })
    else
      api.nvim_set_hl(0, "PickerChipNav", { fg = focus_fg })
    end
    api.nvim_set_hl(0, "PickerChipAlt",    { fg = chip_fg("purple", "#d699b6") })

    -- iter BR (chip D): inactive (non-current) breadcrumb pill — a faintly
    -- raised surface (black2: one tier above the bar canvas / Normal) so the
    -- crumb still reads as a distinct chip, with a dim grey label. It sits
    -- clearly BELOW the current crumb (one_bg3 raised + primary fg), giving
    -- canvas < dim < active surface tiers.
    local dim_fg = (pal and (pal.grey_fg2 or pal.light_grey or pal.grey_fg)) or "#7a8478"
    api.nvim_set_hl(0, "PickerStatusDim", { fg = dim_fg })
  end

  -- Selected row bg. Override via config.highlight.sel_bg (hex string).
  -- When user supplies an override, drop `default` so it wins on reapply.
  local sel_bg_override = opt("highlight.sel_bg", nil)
  if sel_bg_override then
    api.nvim_set_hl(0, "PickerSelBg", { bg = sel_bg_override })
  elseif hl_exists("SnacksPickerListCursorLine") then
    api.nvim_set_hl(0, "PickerSelBg", { link = "SnacksPickerListCursorLine" })
  else
    api.nvim_set_hl(0, "PickerSelBg", { link = "Visual" })
  end

  -- iter AA: match positions on the SELECTED row need a variant whose
  -- bg matches PickerSelBg (otherwise PickerMatch's own bg punches a
  -- hole in the full-block sel highlight). Resolve PickerSelBg's bg and
  -- pair it with a high-contrast accent fg (base46 yellow / fallback).
  local function resolve_bg(group)
    local r = api.nvim_get_hl(0, { name = group, link = false })
    if r and r.bg then return r.bg end
    -- one level of link traversal.
    local linked = api.nvim_get_hl(0, { name = group })
    if linked and linked.link then
      local r2 = api.nvim_get_hl(0, { name = linked.link, link = false })
      if r2 and r2.bg then return r2.bg end
    end
    return nil
  end
  local sel_bg = resolve_bg("PickerSelBg")
  local accent_override = opt("highlight.match_accent", nil)
  local accent = accent_override
    or (pal and pal.yellow) or (pal and pal.red) or "#e6c384"
  local match_default = (accent_override == nil) or nil
  if sel_bg then
    api.nvim_set_hl(0, "PickerMatchSel",
      { fg = accent, bg = sel_bg, bold = true, default = match_default })
  else
    api.nvim_set_hl(0, "PickerMatchSel",
      { fg = accent, bold = true, reverse = true, default = match_default })
  end

  -- Selection rail glyph. bg MUST be sel_bg — virt_text fg-only hl groups
  -- fall through to the underlying buffer line bg (PickerListBg), NOT to
  -- line_hl_group. Without an explicit bg the rail + its trailing space
  -- would render as a darker_black stripe on the sel row.
  local rail_fg_override = opt("highlight.rail_fg", nil)
  local rail_fg          = rail_fg_override or focus_fg
  if sel_bg then
    api.nvim_set_hl(0, "PickerSelRail", { fg = rail_fg, bg = sel_bg })
  else
    api.nvim_set_hl(0, "PickerSelRail", { fg = rail_fg })
  end

  -- Multi-select marker glyph. Marked rows REUSE the selection block (same
  -- PickerSelBg full-row highlight as the cursor row); they're told apart by
  -- the glyphs only — cursor = left rail ▌ (focus accent), marked = right ▐
  -- (success green). The marker remains distinct from the current-row cue.
  local mark_fg_override = opt("highlight.mark_fg", nil)
  local mark_fg          = mark_fg_override or (pal and pal.green) or "#6cc58c"
  local mark_default     = (mark_fg_override == nil) or nil
  if sel_bg then
    api.nvim_set_hl(0, "PickerMarkSel", { fg = mark_fg, bg = sel_bg, default = mark_default })
  else
    api.nvim_set_hl(0, "PickerMarkSel", { fg = mark_fg, default = mark_default })
  end

  -- iter X: modified-dot chip (●) for files with an unsaved loaded buffer.
  if hl_exists("DiagnosticWarn") then
    api.nvim_set_hl(0, "PickerModified", { link = "DiagnosticWarn" })
  else
    api.nvim_set_hl(0, "PickerModified", { link = "WarningMsg" })
  end

  -- iter R: per-pane blended borders. Each border group's fg + bg both
  -- equal the corresponding pane's resolved bg → border chars are
  -- invisible → each pane reads as one solid color block.
  set_blended_border("PickerInputBorder",   "PickerInputBg")
  set_blended_border("PickerListBorder",    "PickerListBg")
  set_blended_border("PickerPreviewBorder", "PickerPreviewBg")
  do
    local preview_bg = resolve_bg("PickerPreviewBg")
    api.nvim_set_hl(0, "PickerPreviewBorderFocus", { fg = focus_fg, bg = preview_bg })
    api.nvim_set_hl(0, "PickerPreviewHeader", { link = "PickerStatusLeft" })
  end
end
setup_highlights()

-- Re-derive blended borders on ColorScheme so theme switches keep the
-- big-block aesthetic intact (NvChad :Themes, base46 reload, etc.).
-- Clear sel-variant cache on theme switch so PickerSel_* re-derive
-- fgs from the new theme. Done before setup_highlights re-runs.
api.nvim_create_autocmd("ColorScheme", {
  group = api.nvim_create_augroup("PickerSelVariantInvalidate", { clear = true }),
  callback = function() sel_variant_cache = {} end,
})
api.nvim_create_autocmd("ColorScheme", {
  group = api.nvim_create_augroup("PickerUiBlendBorders", { clear = true }),
  callback = function() pcall(setup_highlights) end,
})

-- ─── Helpers ──────────────────────────────────────────────────────────────────

local function split_by_positions(text, positions, offset, base_hl, match_hl)
  local out = {}
  if not text or #text == 0 then return out end
  positions = positions or {}
  offset = offset or 1

  local set = {}
  for _, p in ipairs(positions) do
    local local_p = p - offset + 1
    if local_p >= 1 and local_p <= #text then
      set[local_p] = true
    end
  end

  local i = 1
  while i <= #text do
    local is_match = set[i] == true
    local hl = is_match and match_hl or base_hl
    local j = i
    while j <= #text and (set[j] == true) == is_match do
      j = j + 1
    end
    out[#out + 1] = { text:sub(i, j - 1), hl }
    i = j
  end
  return out
end

local function basename(path)
  local s = path or ""
  local slash = s:match("^.*()/")
  if not slash then return s, "" end
  return s:sub(slash + 1), s:sub(1, slash - 1)
end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- iter X: truncate `s` middle-out to fit `max_w` display cells, inserting `…`.
-- iter X-fix: slicing is display-width aware AND codepoint-safe — measure
-- with strdisplaywidth, walk chars via vim.fn.strcharpart so multi-byte /
-- wide (CJK) dir paths are never cut mid-codepoint and never overflow.
local function truncate_middle(s, max_w)
  if max_w < 1 then return "" end
  if strw(s) <= max_w then return s end

  local nchars = vim.fn.strchars(s)
  -- Width-budgeted prefix: append chars while they fit `budget` cells.
  local function prefix(budget)
    local acc, w = {}, 0
    for i = 0, nchars - 1 do
      local ch = vim.fn.strcharpart(s, i, 1)
      local cw = strw(ch)
      if w + cw > budget then break end
      acc[#acc + 1] = ch
      w = w + cw
    end
    return table.concat(acc), w
  end
  -- Width-budgeted suffix: append chars from the end while they fit.
  local function suffix(budget)
    local acc, w = {}, 0
    for i = nchars - 1, 0, -1 do
      local ch = vim.fn.strcharpart(s, i, 1)
      local cw = strw(ch)
      if w + cw > budget then break end
      table.insert(acc, 1, ch)
      w = w + cw
    end
    return table.concat(acc), w
  end

  if max_w < 3 then
    -- No room for the … glyph: hard width-clip to a prefix.
    return (prefix(max_w))
  end

  local keep = max_w - 1            -- room for the … glyph
  local head_budget = math.floor(keep / 2)
  local tail_budget = keep - head_budget
  return prefix(head_budget) .. "…" .. suffix(tail_budget)
end

-- iter AH: width-aware truncate dispatcher. Mode = "middle" | "head" | "tail".
local function truncate_path(s, max_w, mode)
  if max_w < 1 then return "" end
  if strw(s) <= max_w then return s end
  mode = mode or "middle"
  if mode == "middle" then
    return truncate_middle(s, max_w)
  end
  local nchars = vim.fn.strchars(s)
  if mode == "head" then
    -- Keep tail: "…suffix"
    if max_w < 2 then return "…" end
    local acc, w = {}, 0
    for i = nchars - 1, 0, -1 do
      local ch = vim.fn.strcharpart(s, i, 1)
      local cw = strw(ch)
      if w + cw > max_w - 1 then break end
      table.insert(acc, 1, ch)
      w = w + cw
    end
    return "…" .. table.concat(acc)
  end
  -- tail: keep head, "prefix…"
  if max_w < 2 then return "…" end
  local acc, w = {}, 0
  for i = 0, nchars - 1 do
    local ch = vim.fn.strcharpart(s, i, 1)
    local cw = strw(ch)
    if w + cw > max_w - 1 then break end
    acc[#acc + 1] = ch
    w = w + cw
  end
  return table.concat(acc) .. "…"
end

-- ─── UI class ─────────────────────────────────────────────────────────────────

local UI = {}
UI.__index = UI

local PRESENTATION_ALLOCATIONS = { list = true, balanced = true, preview = true }
local PRESENTATION_LIST_RENDERS = { full = true, compact = true }
local PRESENTATION_LIST_DENSITIES = { comfortable = true, compact = true }
local PRESENTATION_FOCUS = { list = true, preview = true }
local PRESENTATION_FORMS = { overlay = true, drawer = true }

local function normalize_presentation(opts, preview_default)
  local requested = type(opts.presentation) == "table" and opts.presentation or {}
  local available = requested.preview_available ~= false
  local visible = requested.preview_visible
  if visible == nil then visible = preview_default ~= false end
  local allocation = PRESENTATION_ALLOCATIONS[requested.allocation]
      and requested.allocation or "balanced"
  local list_render = PRESENTATION_LIST_RENDERS[requested.list_render]
      and requested.list_render or (allocation == "preview" and "compact" or "full")
  local list_density = PRESENTATION_LIST_DENSITIES[requested.list_density]
      and requested.list_density or "comfortable"
  visible = available and visible == true
  local focus = PRESENTATION_FOCUS[requested.focus] and requested.focus or "list"
  if not available or not visible then focus = "list" end
  return {
    form = PRESENTATION_FORMS[requested.form] and requested.form or "overlay",
    preview_available = available,
    preview_visible = visible,
    allocation = allocation,
    list_render = list_render,
    list_density = list_density,
    focus = focus,
  }
end

local function allocation_pct(allocation)
  return ({ list = 0.28, balanced = 0.50, preview = 0.77 })[allocation] or 0.50
end

local function responsive_mode(columns)
  if columns < 60 then return "fullscreen" end
  if columns < 90 then return "single" end
  return "dual"
end

local function screen_width_cap(columns)
  columns = math.max(1, tonumber(columns) or 1)
  -- Keep the four-column breathing room whenever the grid can afford it,
  -- but never manufacture a 40-column minimum wider than the actual screen.
  return math.max(1, columns - math.min(4, columns - 1))
end

-- A left Hint Rail is part of the picker envelope, not an overlay on top of
-- an already-centred picker. Reserve its compact width before centring when
-- the screen can afford the complete composition. This keeps tall GUI/TUI
-- cells physically square without covering Query/List or silently hiding the
-- Rail at otherwise-wide breakpoints.
local DEFAULT_HINT_PICKER_GAP = 2

local function hint_picker_gap(hints)
  return math.max(0,
    math.floor(tonumber(type(hints) == "table" and hints.gap)
      or DEFAULT_HINT_PICKER_GAP))
end

local function hint_segment_geometry(hints)
  hints = hints or {}
  local rows = math.max(1, tonumber(hints.icon_rows) or 3)
  local outer_cols = math.max(6,
    math.floor(rows * (tonumber(hints.cell_aspect) or 2) + 0.5))
  if (outer_cols - strw("CTRL")) % 2 ~= 0 then outer_cols = outer_cols + 1 end
  return rows, outer_cols
end

local function left_hint_reserve(hints, columns, picker_width)
  if type(hints) ~= "table" or hints.placement ~= "left" then return 0 end
  local _, width = hint_segment_geometry(hints)
  local reserve = width + hint_picker_gap(hints)
  return picker_width + reserve <= columns and reserve or 0
end

local function picker_origin_col(self)
  if self.origin and self.origin.col then
    return math.max(0, math.min(self.origin.col, vim.o.columns - self.total_width))
  end
  if self.presentation and self.presentation.form == "drawer" then
    return math.max(0, vim.o.columns - self.total_width)
  end
  local reserve = left_hint_reserve(
    self._hints_initial, vim.o.columns, self.total_width)
  local envelope = self.total_width + reserve
  return math.max(0, math.floor((vim.o.columns - envelope) / 2) + reserve)
end

local function usable_height()
  local status = vim.o.laststatus > 0 and 1 or 0
  return vim.o.lines - math.max(1, vim.o.cmdheight) - status
end

-- Opt-in space for a compact rail. Very small grids prioritize the body.
local function width_cap(hints)
  local cap = screen_width_cap(vim.o.columns)
  if hints and hints.reserve then cap = cap - left_hint_reserve(hints, cap, 40) end
  return cap
end

local function picker_width(preferred, hints)
  return math.min(preferred or math.max(120, math.floor(vim.o.columns * 0.8)), width_cap(hints))
end

local function has_heading(self)
  local status = self._status_current or self._status_initial
  return type(status) == "table" and type(status.heading) == "string"
end

-- An explicit height belongs to the status shelf. Keep the Router rail's
-- original height as the default for existing breadcrumb layouts.
local function status_rows(status, hints)
  if type(status) ~= "table" then return 0 end
  local rows = tonumber(status.rows)
    or (type(status.heading) == "string" and 3)
    or (hints and hints.placement == "left" and (tonumber(hints.icon_rows) or 3))
    or 1
  -- Leave space for one comfortable item, input, borders and gap.
  return math.max(1, math.min(math.floor(rows), usable_height() - 10))
end

local function picker_height(requested, form, row_height, rows)
  local usable = usable_height()
  local cap = math.min(math.max(12, usable - 4), usable - rows - 1)
  local height = math.min(requested or math.max(20, math.floor(usable * 0.8)), cap)
  local chrome = form == "drawer" and 5 or 6
  local content = math.max(row_height, height - chrome)
  content = content - content % row_height
  return content + chrome, content
end

local function body_row(height, rows, origin)
  local usable = usable_height()
  local centered = math.floor((usable - height - rows) / 2) + rows
  return math.max(0, math.min(origin or centered, usable - height - 1))
end

local function picker_origin_row(self)
  local rows = self.status_position == "top" and self.status_rows or 0
  return body_row(self.height, rows, self.origin and self.origin.row)
end

-- A follow-up editor keeps the source overlay's title in place, even when
-- the number of rows of text in the answer changes.
function M.input_geometry(opts, chrome)
  local rows = status_rows(opts.status or opts, opts.hints)
  -- Editors sharing a picker header follow its responsive dimensions.
  -- Standalone prompts retain their compact defaults.
  local width, requested
  if chrome then
    width, requested = picker_width(chrome.preferred_width, opts.hints), chrome.preferred_height
  else
    width, requested = math.min(opts.width or 76, width_cap(opts.hints)), opts.height or 12
  end
  local height = picker_height(requested, "overlay", 3, rows)
  local row = math.max(0, body_row(height, rows) - rows)
  return {
    row = row, col = picker_origin_col({ total_width = width, _hints_initial = opts.hints }), width = width, rows = rows,
    available = math.max(1, usable_height() - row - rows - 1),
    height = height, dual = responsive_mode(vim.o.columns) == "dual",
  }
end

function M.new(opts)
  opts = opts or {}
  local origin_row = type(opts.origin) == "table" and tonumber(opts.origin.row) or nil
  local origin_col = type(opts.origin) == "table" and tonumber(opts.origin.col) or nil
  -- Layout sources: opts (per-call) > config.layout (setup) > computed default.
  local cfg_w = opt("layout.width",  nil)
  local cfg_h = opt("layout.height", nil)
  local total_width = picker_width(opts.width or cfg_w, opts.hints)
  local presentation = normalize_presentation(opts,
    (opts.preview ~= false) and (opt("layout.preview", true) ~= false))
  local row_height = presentation.list_density == "compact" and 1 or 3
  local rows = status_rows(opts.status, opts.hints)
  local height, list_content_h = picker_height(opts.height or cfg_h, presentation.form, row_height, rows)

  -- iter Q geometry. The bounding box is `total_width × height`. Split:
  --   input  : top-left, 1 content row + 2 border rows = 3 visual rows.
  --   list   : below input with 1-row gap, content_h = (height - 4) - 2.
  --   preview: right column, full bounding-box height.
  local cfg_preview_pct = opt("layout.preview_pct", 0.5)
  -- Explicit presentation opts opt into the responsive projection. Legacy
  -- callers retain the historical dual-pane behavior until they adopt the
  -- semantic state API.
  local mode = presentation.form == "drawer" and "single"
      or (type(opts.presentation) == "table" and responsive_mode(vim.o.columns) or "dual")
  if mode ~= "dual" and presentation.preview_visible and type(opts.presentation) == "table"
      and opts.presentation.narrow_focus == "preview" then
    presentation.focus = "preview"
  end
  local preview_enabled = presentation.preview_visible and mode == "dual"
  if type(opts.presentation) ~= "table" and opts.preview == false then preview_enabled = false end
  local preview_pct = opts.preview_pct
    or (type(opts.presentation) == "table" and allocation_pct(presentation.allocation))
    or cfg_preview_pct or 0.5
  -- iter S geometry fix: borders consume 2 cells per pane visually; the
  -- "gap" between adjacent panes is the cells BETWEEN borders. Solve
  -- for left_w / right_w given a 2-cell visible horizontal gap:
  --   total_width = (left_w + 2) + 2 (gap) + (right_w + 2)
  --              = left_w + right_w + 6
  -- preview_col_offset = left_w + 4  (input right border + 2 gap + preview left border)
  local right_w, left_w
  if preview_enabled then
    local budget = math.max(8, total_width - 6)
    right_w = math.max(8, math.floor(budget * preview_pct))
    left_w  = math.max(8, budget - right_w)
  else
    right_w = 0
    left_w  = math.max(1, total_width - 2)  -- subtract input/list own border budget
  end

  -- iter W: no pane labels (content self-explanatory). Layout:
  --   input visual:     3 rows (border + content + border)
  --   vertical gap:     1 row in Overlay, none in Drawer
  --   list visual:      list_content + 2 borders
  --   total          =  H
  -- ⇒ list_content = H - 6 (Overlay) or H - 5 (Drawer).
  local visible_count = math.max(1, math.floor(list_content_h / row_height))

  local self = setmetatable({
    -- geometry
    total_width    = total_width,
    preferred_width = opts.width or cfg_w,
    preferred_height = opts.height or cfg_h,
    status_rows    = rows,
    height         = height,
    width          = left_w,           -- left column content width (input + list)
    left_w         = left_w,
    right_w        = right_w,
    list_content_h = list_content_h,
    preview_enabled = preview_enabled,
    preview_pct    = preview_pct,
    preview_width  = right_w,
    origin         = origin_row and origin_col
      and { row = origin_row, col = origin_col } or nil,
    presentation   = presentation,
    preview_text = opts.preview_text,
    _wide_visible = presentation.preview_visible,
    responsive_mode = mode,
    responsive_enabled = type(opts.presentation) == "table",
    presentation_keys = opts.presentation_keys,
    _on_presentation_change = opts.on_presentation_change,
    _on_presentation_action = opts.on_presentation_action,
    _on_presentation_context = opts.on_presentation_context,
    _on_dismiss = opts.on_dismiss,
    visible_count  = visible_count,
    row_height     = row_height,
    xpad           = 1,                -- volt's left padding (extmark offset)
    inner_pad      = 2,
    lead           = 1 + 2,            -- xpad + inner_pad
    input_lead     = 1,                -- align query/status icons with selection rail
    right_pad      = 2,                -- iter T: trim _inner_w by 2 cells
    border         = opts.border or opt("layout.border", "rounded"),
    -- Base stacking plane for this picker container. Nested pickers compute
    -- this from their live parent so every child surface stays above every
    -- parent surface, even when a host integration elevated the parent after
    -- it was opened (for example Workbench's Router plane at zindex 200).
    zindex         = tonumber(opts.zindex) or 50,
    title          = opts.title or " Files ",
    prompt         = opts.prompt or opt("input.prompt", " "),
    dir_style      = opts.dir_style or opt("display.dir_style", "right"),
    truncate_mode  = opts.truncate  or opt("display.truncate",  "middle"),
    -- iter AK (router adapter):
    format         = opts.format,        -- function(item, is_sel) → segs (overrides built-in row builders)
    -- iter BG: snacks formatter reuse. When set to a source name string,
    -- rows are rendered by snacks's own formatter (tree / lsp_symbol /
    -- git_status / diagnostic / ...) via picker.snacks_format, instead of
    -- volt's flat basename row. The hand-tuned file/grep rows stay as-is;
    -- this only activates when explicitly enabled per source.
    snacks_format  = opts.snacks_format, -- string source name | nil
    -- iter BG: a router preview function (dir_peek / node_peek). When set,
    -- _render_preview invokes it through a ctx bridge so directory items
    -- (zoxide) + router-layer menu items get the same preview as snacks.
    preview_fn     = opts.preview_fn,
    preview_src    = opts.preview_src,   -- "item" → read item.preview.{text,ft}; else file path
    source_root    = opts.source_root and vim.fs.normalize(opts.source_root) or nil,
    -- iter AP: status bar (statusline-style, top or bottom of picker).
    -- nil = disabled. Supply left/right segments or one full-width heading.
    _status_initial = opts.status,
    status_position = opts.status_position or opt("status.position", "top"),
    _hints_initial  = opts.hints,

    -- state
    pattern  = "",
    matched  = {},
    cursor   = 1,
    top      = 1,
    marked   = {},  -- multi-select: keyed by stable item id (mark_key)

    -- handles (3-float split — iter Q)
    input_win   = nil, input_buf  = nil,
    list_win    = nil, list_buf   = nil,
    preview_win = nil, preview_buf = nil,
    hint_win = nil, hint_buf = nil, hint_ns = nil,
    hint_header_win = nil, hint_header_buf = nil, hint_header_ns = nil,
    hint_state = "hidden",
    volt_ns     = nil,
    sel_ns      = nil,
    input_ns    = nil,
    mark_ns     = nil,  -- iter P3/Task 2: mark-glyph extmarks

    -- back-compat aliases (filled in :open())
    win = nil,
    buf = nil,

    -- callbacks
    _on_select         = nil,
    _on_change         = nil,
    _on_pattern_change = nil,

    -- preview debounce
    _preview_pending_item = nil,
    _preview_last_key     = nil,
    _preview_render_pending = false,

    -- Presentation changes are multi-grid transactions. Neovide can paint
    -- every window mutation, so keep one neutral envelope above the component
    -- grids until geometry, content and focus describe the same generation.
    _presentation_transition_generation = 0,
    _presentation_transition_cursor = nil,
    _preview_transition_generation = nil,

    -- pattern-change coalesce (fast-typing perf)
    _pending_pattern        = nil,
    _pattern_flush_pending  = false,
  }, UI)

  return self
end

function UI:get_presentation()
  return vim.deepcopy(self.presentation)
end

local function flush_redraw()
  if type(api.nvim__redraw) == "function" then
    pcall(api.nvim__redraw, { flush = true })
  else
    pcall(vim.cmd, "redraw")
  end
end

function UI:_begin_presentation_transition()
  self._presentation_transition_generation =
    (self._presentation_transition_generation or 0) + 1
  -- In-place reflow retains the live regions. A blank full-envelope shield
  -- becomes a visible flash at every explicit redraw / preview debounce.
  -- Only lease the independently composited cursor while geometry changes.
  if self._presentation_transition_cursor == nil then
    self._presentation_transition_cursor = vim.o.guicursor
  end
  local bg = resolve_bg("PickerListBg") or resolve_bg("Normal")
  api.nvim_set_hl(0, "VoltPickerTransitionCursor", {
    fg = bg, bg = bg, blend = 100,
  })
  vim.o.guicursor = "a:VoltPickerTransitionCursor"
  return self._presentation_transition_generation
end

function UI:_finish_presentation_transition(generation)
  if generation ~= nil
      and generation ~= self._presentation_transition_generation then return end
  local cursor = self._presentation_transition_cursor
  self._presentation_transition_cursor = nil
  if cursor ~= nil then vim.o.guicursor = cursor end
end

-- Inner widths exclude each pane's borders and the two-cell gutter.
function M.pane_widths(width, dual, allocation)
  if not dual then return math.max(1, width - 2), 0 end
  local budget = math.max(16, width - 6)
  local right = math.max(8, math.min(budget - 8, math.floor(budget * allocation_pct(allocation))))
  return budget - right, right
end

function UI:_presentation_widths()
  return M.pane_widths(self.total_width, self.responsive_mode == "dual" and self.presentation.preview_visible,
    self.presentation.allocation)
end

function UI:_unmount_preview()
  self._preview_pending_item = nil
  self._preview_render_pending = false
  self._preview_last_key = nil
  if self.preview_win and api.nvim_win_is_valid(self.preview_win) then
    pcall(api.nvim_win_close, self.preview_win, true)
  end
  if self.preview_buf and api.nvim_buf_is_valid(self.preview_buf) then
    pcall(api.nvim_buf_delete, self.preview_buf, { force = true })
  end
  self.preview_win, self.preview_buf = nil, nil
  self.preview_enabled = false
end

function UI:scroll_preview(delta)
  if not (self.preview_win and api.nvim_win_is_valid(self.preview_win)) then return false end
  delta = tonumber(delta) or 0
  if delta == 0 then return true end
  -- Prose can be a single wrapped paragraph spanning multiple screens.
  local motion = tostring(math.abs(delta)) .. (self.preview_src == "text" and "g" or "")
      .. (delta > 0 and "j" or "k")
  pcall(api.nvim_win_call, self.preview_win, function() vim.cmd("normal! " .. motion) end)
  return true
end

function UI:toggle_preview_focus()
  if self.presentation.focus == "preview" then return self:focus_list() end
  return self:focus_preview()
end

function UI:scroll_preview_viewport(delta)
  if not (self.preview_win and api.nvim_win_is_valid(self.preview_win)) then return false end
  api.nvim_win_call(self.preview_win, function()
    vim.cmd('normal! ' .. tostring(math.abs(delta)) .. vim.keycode(delta > 0 and '<C-e>' or '<C-y>'))
  end)
  return true
end

function UI:_install_preview_buffer_keymaps()
  if not (self.preview_buf and api.nvim_buf_is_valid(self.preview_buf)) then return end
  local opts = { buffer = self.preview_buf, nowait = true, silent = true }
  local nav = require('volt-picker.config').get().navigation
  if self.preview_text then
    local key = self._hints_initial and self._hints_initial.toggle_key
    if key then vim.keymap.set("n", key, function() self:cycle_hint_state() end, opts) end
    vim.keymap.set("n", "<CR>", "<Nop>", opts)
    vim.keymap.set("n", "q", function() self:focus_list() end, opts)
  end
  if self.preview_src == "text" then
    vim.keymap.set("n", "<Down>", "gj", opts)
    vim.keymap.set("n", "<Up>", "gk", opts)
  end
  vim.keymap.set("n", nav.down, function() self:scroll_preview(1) end, opts)
  vim.keymap.set("n", nav.up, function() self:scroll_preview(-1) end, opts)
  vim.keymap.set("n", nav.left, '<Left>', opts)
  vim.keymap.set("n", nav.right, '<Right>', opts)
  if nav.scroll_up then
    vim.keymap.set('n', nav.scroll_up, function() self:scroll_preview_viewport(-1) end, opts)
    vim.keymap.set('n', nav.scroll_down, function() self:scroll_preview_viewport(1) end, opts)
  end
  vim.keymap.set("n", "<PageDown>", function() self:scroll_preview(
    math.max(1, api.nvim_win_get_height(self.preview_win) - 2)) end, opts)
  vim.keymap.set("n", "<PageUp>", function() self:scroll_preview(
    -math.max(1, api.nvim_win_get_height(self.preview_win) - 2)) end, opts)
  vim.keymap.set("n", "<Esc>", function()
    if self._on_dismiss then
      self:_dispatch_dismiss()
    else
      self:focus_list()
    end
  end,
    vim.tbl_extend("force", opts, { desc = "Picker return to List" }))
  self:_install_presentation_keymaps_for(self.preview_buf)
end

local PRESENTATION_ACTIONS = {
  toggle_preview = "toggle_preview",
  cycle_allocation = "cycle_preview_allocation",
  toggle_focus = "toggle_preview_focus",
  focus_preview = "focus_preview",
  focus_list = "focus_list",
}

local ROUTER_OWNED_ACTIONS = {
  toggle_preview = true,
  cycle_allocation = true,
  toggle_focus = true,
}

function UI:_presentation_context()
  return {
    presentation = self:get_presentation(),
    mode = self.responsive_mode,
    dual = self.responsive_mode == "dual",
    focusable = self.presentation.preview_available == true,
    item = self:get_selected(),
  }
end

function UI:_dismiss_context()
  local pattern = self:get_pattern()
  return {
    query = pattern,
    snapshot = {
      prompt = pattern,
      pattern = pattern,
      query = { pattern = pattern },
      cursor_idx = self.cursor,
      top = self.top,
      state = {
        cursor = self.cursor,
        top = self.top,
        selected = self.cursor,
        marks = self:get_marked(),
      },
    },
    presentation = self:get_presentation(),
    mode = self.responsive_mode,
    dual = self.responsive_mode == "dual",
    focusable = self.presentation.preview_available == true,
    item = self:get_selected(),
  }
end

function UI:_apply_dismiss_effect(effect)
  if type(effect) ~= "table" then return false end
  if effect.kind == "presentation" and type(effect.presentation) == "table" then
    return self:set_presentation(effect.presentation, { silent = true })
  end
  if effect.kind == "clear_query" then
    -- Matcher updates are asynchronous. Keep a semantic item key, rather than
    -- its current row, so expanding the result set can restore the identity.
    self._dismiss_selection_key = self:_selection_key(self:get_selected())
    self:set_pattern(effect.query or "")
    return true
  end
  -- Back/close are semantic transitions already executed by Router while
  -- producing the effect. Volt deliberately performs no local navigation.
  return effect.kind == "back" or effect.kind == "close" or effect.kind == "close_layer"
end

function UI:_dispatch_dismiss()
  if type(self._on_dismiss) ~= "function" then return false end
  local ok, effect = pcall(self._on_dismiss, self:_dismiss_context())
  if not ok then return false end
  return self:_apply_dismiss_effect(effect)
end

function UI:_apply_presentation_response(response)
  if type(response) ~= "table" then return false end
  local projection = type(response.presentation) == "table"
      and response.presentation or response
  local applied = self:set_presentation(projection, { silent = true })
  if applied and response.hints ~= nil then self:update_hints(response.hints) end
  return applied
end

function UI:_sync_presentation_context()
  if not self._on_presentation_context then return true end
  local ok, response = pcall(self._on_presentation_context, self:_presentation_context())
  if not ok then return false end
  return self:_apply_presentation_response(response)
end

function UI:_dispatch_presentation_action(action)
  if self.preview_text and (action == "toggle_focus" or action == "cycle_allocation")
      and (self.responsive_mode ~= "dual" or not self.preview_enabled) then
    return false
  end
  if self._on_presentation_action and ROUTER_OWNED_ACTIONS[action] then
    local ok, response = pcall(
      self._on_presentation_action, action, self:_presentation_context())
    if not ok then return false end
    return self:_apply_presentation_response(response)
  end
  local method = PRESENTATION_ACTIONS[action]
  return method and self[method](self) or false
end

function UI:_install_presentation_keymaps_for(buf)
  if not (buf and api.nvim_buf_is_valid(buf)) then return end
  for action, key in pairs(self.presentation_keys or {}) do
    if PRESENTATION_ACTIONS[action] and type(key) == "string" and key ~= "" then
      vim.keymap.set({ "i", "n" }, key, function()
        self:_dispatch_presentation_action(action)
      end,
        { buffer = buf, nowait = true, silent = true, desc = "Picker " .. action })
      self._installed_presentation_keys = self._installed_presentation_keys or {}
      self._installed_presentation_keys[key] = true
    end
  end
end

function UI:update_presentation_keymaps(keys)
  for key in pairs(self._installed_presentation_keys or {}) do
    for _, buf in ipairs({ self.input_buf, self.preview_buf }) do
      if buf and api.nvim_buf_is_valid(buf) then
        for _, mode in ipairs({ "i", "n" }) do
          pcall(vim.keymap.del, mode, key, { buffer = buf })
        end
      end
    end
  end
  self._installed_presentation_keys = {}
  self.presentation_keys = keys or {}
  self:_install_presentation_keymaps_for(self.input_buf)
  self:_install_presentation_keymaps_for(self.preview_buf)
end

local function identity_target(item)
  if not item then return "Preview" end
  local target = tostring(item.file or item.path or item.text or "Preview")
  target = target:gsub("\\", "/"):gsub("/+$", "")
  target = target ~= "" and target or tostring(item.text or "Preview")
  if type(item.pos) == "table" then
    target = target .. ":" .. tostring(item.pos[1] or 0)
      .. ":" .. tostring(item.pos[2] or 0)
  end
  return target
end

function UI:_shortest_unique_identity(item)
  local target = identity_target(item)
  local parts = vim.split(target, "/", { plain = true, trimempty = true })
  if #parts <= 1 then return target end
  for depth = 1, #parts do
    local suffix = table.concat(parts, "/", #parts - depth + 1, #parts)
    local collisions = 0
    for _, entry in ipairs(self.matched or {}) do
      local other = identity_target(entry.item)
      if other == suffix or other:sub(-#suffix - 1) == "/" .. suffix then
        collisions = collisions + 1
      end
    end
    if collisions <= 1 then return suffix end
  end
  return target
end

function UI:_preview_identity(item)
  if item and item.preview_title then return item.preview_title end
  local path = item and (item.file or item.path)
  if self.source_root and path then
    local root = self.source_root:gsub("/+$", "")
    local target = vim.fs.normalize(tostring(path)):gsub("/+$", "")
    local relative
    if target == root then
      relative = vim.fs.basename(target)
    elseif target:sub(1, #root + 1) == root .. "/" then
      relative = target:sub(#root + 2)
    end
    if relative then
      if type(item.pos) == "table" then
        relative = relative .. ":" .. tostring(item.pos[1] or 0)
          .. ":" .. tostring(item.pos[2] or 0)
      end
      return relative
    end
  end
  return self:_shortest_unique_identity(item)
end

function UI:_update_preview_chrome(item)
  if self.preview_text then return end -- section renderer owns the border
  if not (self.preview_win and api.nvim_win_is_valid(self.preview_win)) then return end
  local focused = self.presentation.focus == "preview"
  vim.wo[self.preview_win].winhl = table.concat({
    "Normal:PickerPreviewBg",
    "FloatBorder:" .. (focused and "PickerPreviewBorderFocus" or "PickerPreviewBorder"),
    "SignColumn:PickerPreviewBg",
  }, ",")
  if has_heading(self) then
    vim.wo[self.preview_win].winbar = ""
    return
  end
  local identity = self:_preview_identity(item):gsub("%%", "%%%%")
  local externalized = self.status_right_win
    and api.nvim_win_is_valid(self.status_right_win)
  if externalized then
    vim.wo[self.preview_win].winbar = ""
  else
    vim.wo[self.preview_win].winbar = "%#PickerPreviewHeader#  " .. identity .. "  %*"
  end
  if self._status_current then self:set_status(self._status_current) end
end

function UI:_reflow_presentation()
  if not (self.input_win and api.nvim_win_is_valid(self.input_win)
      and self.list_win and api.nvim_win_is_valid(self.list_win)) then return false end
  local input_row = picker_origin_row(self) + 1
  local list_row = input_row + (self.presentation.form == "drawer" and 3 or 4)
  local origin_col = picker_origin_col(self)
  local left_w, right_w = self:_presentation_widths()
  api.nvim_win_set_config(self.input_win, {
    relative = "editor", row = input_row, col = origin_col, width = left_w,
    height = 1, style = "minimal", border = self.border,
  })
  api.nvim_win_set_config(self.list_win, {
    relative = "editor", row = list_row, col = origin_col, width = left_w,
    height = self.list_content_h, style = "minimal", border = self.border,
  })
  self.left_w, self.width = left_w, left_w
  self.right_w, self.preview_width = right_w, right_w
  local single_preview = self.responsive_mode ~= "dual"
    and self.presentation.preview_visible and self.presentation.focus == "preview"
  if right_w == 0 and not single_preview then
    self:_unmount_preview()
  else
    local preview_width = single_preview and left_w or right_w
    local preview_col = single_preview and origin_col or (origin_col + left_w + 4)
    local list_only = single_preview and not self.preview_text
    local preview_row = list_only and list_row or input_row
    local preview_height = list_only and self.list_content_h or math.max(1, self.height - 2)
    if not (self.preview_win and api.nvim_win_is_valid(self.preview_win)) then
      self.preview_buf, self.preview_win = self:_create_preview_win(
        preview_width, preview_row, preview_col, preview_height)
      self:_install_preview_buffer_keymaps()
    else
      api.nvim_win_set_config(self.preview_win, {
        relative = "editor", row = preview_row, col = preview_col, width = preview_width,
        height = preview_height, style = "minimal", border = self.border,
      })
    end
    self.preview_enabled = true
    self._preview_last_key = nil
    self:_update_preview_chrome(self:get_selected())
  end
  self:redraw()
  if self._reflow_chrome then self:_reflow_chrome() end
  if self.presentation.preview_visible and not self._suspend_preview_render then
    self:set_preview(self:get_selected())
  end
  return true
end

function UI:set_presentation(patch, control)
  if type(patch) ~= "table" then return false end
  control = control or {}
  local previous = self.presentation
  local next_state = vim.tbl_extend("force", self.presentation, patch)
  if patch.allocation ~= nil and not PRESENTATION_ALLOCATIONS[patch.allocation] then return false end
  if patch.list_render ~= nil and not PRESENTATION_LIST_RENDERS[patch.list_render] then return false end
  if patch.list_density ~= nil
      and not PRESENTATION_LIST_DENSITIES[patch.list_density] then return false end
  if patch.focus ~= nil and not PRESENTATION_FOCUS[patch.focus] then return false end
  if patch.form ~= nil and not PRESENTATION_FORMS[patch.form] then return false end
  if patch.preview_available ~= nil then
    next_state.preview_available = patch.preview_available == true
  end
  if patch.preview_visible ~= nil then next_state.preview_visible = patch.preview_visible == true end
  if not next_state.preview_available then next_state.preview_visible = false end
  if not next_state.preview_visible and next_state.focus == "preview" then
    next_state.focus = "list"
  end
  if patch.allocation ~= nil and patch.list_render == nil then
    next_state.list_render = patch.allocation == "preview" and "compact" or "full"
  end
  local changed = false
  for _, field in ipairs({
    "form", "preview_available", "preview_visible", "allocation", "list_render",
    "list_density", "focus",
  }) do
    if previous[field] ~= next_state[field] then changed = true; break end
  end
  if not changed then return true end
  local transition = self:_begin_presentation_transition()

  -- Return cursor ownership before a focused Preview can be resized or
  -- destroyed. Otherwise Neovim briefly selects the caller and Neovide
  -- rasterizes that physical cursor before Input receives focus.
  if previous.focus == "preview" and next_state.focus ~= "preview"
      and self.input_win and api.nvim_win_is_valid(self.input_win) then
    pcall(api.nvim_set_current_win, self.input_win)
    pcall(vim.cmd, "startinsert")
  end
  self.presentation = next_state
  self.row_height = next_state.list_density == "compact" and 1 or 3
  self.visible_count = math.max(1,
    math.floor(self.list_content_h / self.row_height))
  self:_recompute_top()
  self.responsive_mode = next_state.form == "drawer" and "single"
      or (self.responsive_enabled and responsive_mode(vim.o.columns) or "dual")
  local ok = self:_reflow_presentation()
  local applied = ok and self:_apply_presentation_focus()
  if self._preview_render_pending then
    self._preview_transition_generation = transition
  else
    self:_finish_presentation_transition(transition)
  end
  if applied and not control.silent and self._on_presentation_change then
    pcall(self._on_presentation_change, self:get_presentation(), self.responsive_mode)
  end
  return applied
end

function UI:toggle_preview()
  if not self.presentation.preview_available then return false end
  if self.responsive_mode ~= "dual" then
    if self.presentation.focus == "preview" then
      return self:set_presentation({ preview_visible = false, focus = "list" })
    end
    return self:set_presentation({ preview_visible = true, focus = "preview" })
  end
  if self.preview_text then self._wide_visible = not self.presentation.preview_visible end
  return self:set_presentation({ preview_visible = not self.presentation.preview_visible })
end

function UI:cycle_preview_allocation()
  local next_value = ({ list = "balanced", balanced = "preview", preview = "list" })
    [self.presentation.allocation] or "balanced"
  return self:set_presentation({ allocation = next_value })
end

function UI:focus_preview()
  if not self.presentation.preview_available or not self.presentation.preview_visible then return false end
  return self:set_presentation({ focus = "preview" })
end

function UI:focus_list()
  return self:set_presentation({ focus = "list" })
end

function UI:_apply_presentation_focus()
  self:_update_preview_chrome(self:get_selected())
  if self.presentation.focus == "preview" then
    if not (self.preview_win and api.nvim_win_is_valid(self.preview_win)) then return false end
    pcall(vim.cmd, "stopinsert")
    pcall(api.nvim_set_current_win, self.preview_win)
    return api.nvim_get_current_win() == self.preview_win
  end
  if self.input_win and api.nvim_win_is_valid(self.input_win) then
    pcall(api.nvim_set_current_win, self.input_win)
    pcall(vim.cmd, "startinsert")
    return true
  end
  return false
end

-- ─── Section builders ─────────────────────────────────────────────────────────

function UI:_inner_w()
  -- Content width inside the list float, after the `lead` leading-pad,
  -- the trailing xpad reserved by volt's symmetric padding, and the iter T
  -- right_pad (extra 2 cells so content stops 2 cells before the right border).
  return math.max(1, self.width - self.lead - self.xpad - self.right_pad)
end

local function file_icon(file)
  local icon, hl = require("volt-picker.adapters.snacks").file_icon(file)
  if icon then return icon, hl or "PickerFile" end
  return "󰈔", "PickerFile"
end

function UI:_build_item_content_row(entry, is_sel)
  local item = entry.item
  local positions = entry.positions or {}
  local text = item.text or ""
  local name, dir = basename(text)
  if item._volt_identity_label then
    name, dir = item._volt_identity_label, ""
  end
  local name_offset = (dir ~= "" and (#dir + 2)) or 1

  -- iter AA: full-block selection. On sel row, fillers + match hl swap
  -- to PickerSelBg/PickerMatchSel variants so segment bg matches the
  -- line_hl_group sel bg (otherwise PickerListBg/PickerMatch punch
  -- darker_black/Search bg holes through the highlight).
  -- Marked rows REUSE the selection block: same PickerSelBg full-row
  -- highlight + sel_variant fgs as the cursor row (told apart only by the
  -- glyphs — cursor = left rail ▌, marked = right ▐). So fills/variants key
  -- off `block_sel` (cursor OR marked); the left rail itself stays is_sel-only.
  local block_sel   = is_sel or self:is_marked(item)
  local fill_hl     = block_sel and "PickerSelBg"    or "PickerListBg"
  local match_hl    = block_sel and "PickerMatchSel" or "PickerMatch"
  local function rv(g) return block_sel and sel_variant(g) or g end
  local file_hl     = rv("PickerFile")
  local dir_hl      = rv("PickerDir")
  local modified_hl = rv("PickerModified")

  local rail_glyph = opt("highlight.rail_glyph", "▌ ")
  local rail_w     = strw(rail_glyph)
  local segs = {}

  if is_sel then
    segs[#segs + 1] = { rail_glyph, "PickerSelRail" }
  else
    segs[#segs + 1] = { string.rep(" ", rail_w), fill_hl }
  end

  local icon, icon_hl = file_icon(item.file)
  icon_hl = rv(icon_hl)
  segs[#segs + 1] = { icon, icon_hl }
  segs[#segs + 1] = { " ", fill_hl }

  local name_segs = split_by_positions(name, positions, name_offset, file_hl, match_hl)
  if #name_segs == 0 then
    segs[#segs + 1] = { name == "" and " " or name, file_hl }
  else
    for _, s in ipairs(name_segs) do segs[#segs + 1] = s end
  end

  local inner_w = self:_inner_w()
  local lead_w  = 2
  local content_w = lead_w + strw(icon) + 1 + strw(name)

  -- iter X: modified-dot chip for files with an unsaved loaded buffer.
  local chip = ""
  do
    local f = item.file
    if f and f ~= "" then
      local b = vim.fn.bufnr(f)
      if b and b > 0 and api.nvim_buf_is_loaded(b) and vim.bo[b].modified then
        chip = " ●"
      end
    end
  end
  local chip_w = strw(chip)

  -- iter AH: dir_style — "right" full path, "hide" no dir, "parent"
  -- last path component only.
  local dir_style = self.dir_style or "right"
  if dir_style == "hide" then
    dir = ""
  elseif dir_style == "parent" and dir ~= "" then
    dir = dir:match("([^/\\]+)$") or dir
  end

  -- iter X / AH: truncate dir if it would overflow the pane.
  local dir_budget = inner_w - content_w - 1  -- 1 for the chip/space margin
  if dir ~= "" and strw(dir) > dir_budget and dir_budget >= 3 then
    dir = truncate_path(dir, dir_budget, self.truncate_mode)
  end
  local dir_w = strw(dir)

  local gap = math.max(1, inner_w - content_w - dir_w - chip_w)
  segs[#segs + 1] = { string.rep(" ", gap), fill_hl }

  -- iter X: chip sits at the right edge, between name gap-fill and dir.
  if chip ~= "" then
    segs[#segs + 1] = { chip, modified_hl }
  end

  if dir ~= "" then
    local dir_segs = split_by_positions(dir, positions, 1, dir_hl, match_hl)
    if #dir_segs == 0 then
      segs[#segs + 1] = { dir, dir_hl }
    else
      for _, s in ipairs(dir_segs) do segs[#segs + 1] = s end
    end
  end

  return segs
end

-- iter AD: grep items carry `item.line` (matched line content) + `item.pos`
-- (line number) + `item.positions` (byte offsets WITHIN item.line, populated
-- by snacks grep transform from rg's MATCH_SEP markers). Render them with
-- filename:line + content so the match positions land on the actual matched
-- chars instead of being applied (incorrectly) to a basename-split path.
function UI:_build_grep_content_row(entry, is_sel)
  local item = entry.item
  local file = item.file or ""
  local name = vim.fn.fnamemodify(file, ":t")
  if name == "" then name = file end
  local line_content = item.line or ""
  local line_num = item.pos and item.pos[1] or nil
  local positions = item.positions or {}

  -- Marked rows reuse the selection block (see _build_item_content_row).
  local block_sel  = is_sel or self:is_marked(item)
  local fill_hl    = block_sel and "PickerSelBg"    or "PickerListBg"
  local match_hl   = block_sel and "PickerMatchSel" or "PickerMatch"
  local function rv(g) return block_sel and sel_variant(g) or g end
  local file_hl    = rv("PickerFile")
  local dir_hl     = rv("PickerDir")
  local content_hl = file_hl

  local rail_glyph = opt("highlight.rail_glyph", "▌ ")
  local rail_w     = strw(rail_glyph)
  local segs = {}
  if is_sel then
    segs[#segs + 1] = { rail_glyph, "PickerSelRail" }
  else
    segs[#segs + 1] = { string.rep(" ", rail_w), fill_hl }
  end

  local icon, icon_hl = file_icon(file)
  icon_hl = rv(icon_hl)
  segs[#segs + 1] = { icon, icon_hl }
  segs[#segs + 1] = { " ", fill_hl }

  segs[#segs + 1] = { name, file_hl }
  if line_num then
    segs[#segs + 1] = { ":" .. tostring(line_num), dir_hl }
  end
  segs[#segs + 1] = { "  ", fill_hl }

  -- Width budget for the content: pane inner width minus what we've drawn.
  local inner_w  = self:_inner_w()
  local drawn_w  = 2 + strw(icon) + 1 + strw(name)
    + (line_num and (1 + #tostring(line_num)) or 0) + 2
  local content_budget = math.max(1, inner_w - drawn_w)
  if strw(line_content) > content_budget then
    -- Naive char-budget truncate; positions outside the visible window
    -- get dropped by split_by_positions.
    line_content = vim.fn.strcharpart(line_content, 0, content_budget - 1) .. "…"
  end

  if line_content ~= "" then
    local content_segs = split_by_positions(line_content, positions, 1, content_hl, match_hl)
    if #content_segs == 0 then
      segs[#segs + 1] = { line_content, content_hl }
    else
      for _, s in ipairs(content_segs) do segs[#segs + 1] = s end
    end
  end

  -- Right-edge fill so line_hl_group + hl_eol don't show a discontinuity.
  local trailing = inner_w - drawn_w - strw(line_content)
  if trailing > 0 then
    segs[#segs + 1] = { string.rep(" ", trailing), fill_hl }
  end

  return segs
end

-- iter AN/AU: wrap a raw `{text, hl}` segment list (from a caller-supplied
-- self.format, OR from the snacks_format converter) to preserve volt's sel
-- rendering. Per-seg routing on a sel row:
--   1. hl bg ≈ PickerListBg.bg (fill role)  → swap to PickerSelBg.
--   2. hl bg distinct (badge / chip / shortcut, e.g. PickerStatusLeft whose
--      fg+bg are designed as a contrasting PAIR) → keep original hl so the
--      block's identity survives.
--   3. hl has no resolvable bg (fg-only)    → sel_variant(orig fg + sel bg).
--   4. no hl                                → PickerSelBg.
-- `marked` rows reuse the SAME sel block (so the row tints edge-to-edge with no
-- holes where a fg-only snacks hl would fall through to listbg), but show no
-- left rail — only the cursor row gets ▌. (Without this, marked rows rendered
-- via the snacks_format path kept their raw fg-only hls → a sel-bg hole exactly
-- over the icon+text.)
-- Truncate a raw `{text, hl}` segment list to a display-width budget, adding an
-- ellipsis on the segment that crosses the edge (mirrors _build_grep_content_row's
-- char-budget truncate). Keeps long format/snacks_format rows from overflowing.
local function clamp_segs(raw, budget, truncate)
  local used, out = 0, {}
  for _, s in ipairs(raw) do
    local text, hl = s[1], s[2]
    local w = strw(text)
    if used + w <= budget then
      out[#out + 1] = s
      used = used + w
    else
      local room = budget - used
      if room > 0 then out[#out + 1] = { truncate_path(text, room, truncate), hl } end
      break
    end
  end
  return out
end

function UI:_wrap_segs_for_sel(raw, sel, marked)
  local block = sel or marked
  local list_bg = resolve_bg("PickerListBg")
  local rail_glyph = opt("highlight.rail_glyph", "▌ ")
  local rail_w     = strw(rail_glyph)
  -- Clamp content to inner_w minus the rail so wide rows (e.g. a long
  -- grep/snacks-format line) stop at the right padding instead of bleeding to
  -- the window edge. Previously only sel/marked rows looked right because
  -- _paint_sel_block's right mask hid the overflow; plain rows overflowed.
  -- Choice labels often differ only at the end of a shared prefix.
  raw = clamp_segs(raw, math.max(1, self:_inner_w() - rail_w),
    self.preview_src == "text" and "middle" or "tail")
  local out = {}
  if block then
    if sel then
      out[#out + 1] = { rail_glyph, "PickerSelRail" }
    else
      out[#out + 1] = { string.rep(" ", rail_w), "PickerSelBg" }
    end
    for _, s in ipairs(raw) do
      local text, hl = s[1], s[2]
      if not hl or hl == "" then
        out[#out + 1] = { text, "PickerSelBg" }
      else
        local seg_bg = resolve_bg(hl)
        if seg_bg and list_bg and seg_bg == list_bg then
          out[#out + 1] = { text, "PickerSelBg" }
        elseif seg_bg then
          out[#out + 1] = { text, hl }
        else
          out[#out + 1] = { text, sel_variant(hl) }
        end
      end
    end
  else
    out[#out + 1] = { string.rep(" ", rail_w), "PickerListBg" }
    for _, s in ipairs(raw) do out[#out + 1] = s end
  end
  return out
end

-- iter BG: convert snacks's `(text, extmarks)` output into volt's
-- `{text, hl}` segment list. snacks positions highlights as byte-offset
-- extmarks ({col, end_col, hl_group}); we paint a per-byte hl map (later
-- extmarks — e.g. match highlights — override earlier base hls) and coalesce
-- contiguous runs. col/end_col are byte offsets and a multibyte char's bytes
-- all share one hl, so text:sub on byte boundaries never splits a codepoint.
-- virt_text extmarks (right_align icons in a couple sources) are skipped in
-- this pass — the formatters we target (tree/lsp_symbol/git_status) emit
-- their icons as real text with positioned hls.
local function segs_from_snacks(text, extmarks)
  local n = #text
  if n == 0 then return { { " ", nil } } end
  local hlmap = {}
  for _, e in ipairs(extmarks or {}) do
    if e.hl_group and e.col and e.end_col then
      for b = e.col + 1, math.min(e.end_col, n) do
        hlmap[b] = e.hl_group
      end
    end
  end
  local segs, i = {}, 1
  while i <= n do
    local hl = hlmap[i]
    local j = i
    while j + 1 <= n and hlmap[j + 1] == hl do j = j + 1 end
    segs[#segs + 1] = { text:sub(i, j), hl }
    i = j + 1
  end
  return segs
end

function UI:_build_item_row(entry, sel)
  local item = entry.item
  local marked = self:is_marked(item)
  -- Preview-heavy allocation keeps the list as a spatial index: icon plus
  -- the shortest stable identity. Deliberately bypass rich/custom formatters
  -- so paths, line excerpts and badges cannot consume the narrow column.
  if self.presentation and self.presentation.list_render == "compact" then
    local compact_item = vim.tbl_extend("force", {}, item)
    compact_item._volt_identity_label = self:_shortest_unique_identity(item)
    return self:_build_item_content_row({ item = compact_item, positions = {} }, sel)
  end
  if self.format then
    local ok, raw = pcall(self.format, item, sel)
    if ok and type(raw) == "table" then
      return self:_wrap_segs_for_sel(raw, sel, marked)
    end
  end
  -- iter BG: snacks formatter reuse (tree / lsp_symbol / git_status / ...).
  if self.snacks_format then
    local ok_sf, SF = pcall(function()
      return require("volt-picker.adapters.snacks").format()
    end)
    if ok_sf and SF.available() then
      local stub = SF.stub_for(self.snacks_format)
      if stub then
        local rail_w = strw(opt("highlight.rail_glyph", "▌ "))
        local width  = math.max(1, self:_inner_w() - rail_w)
        local r = SF.format(stub, item, width, self.pattern)
        if r and r.text then
          return self:_wrap_segs_for_sel(segs_from_snacks(r.text, r.extmarks), sel, marked)
        end
      end
    end
  end
  if item.line and item.pos then
    return self:_build_grep_content_row(entry, sel)
  end
  return self:_build_item_content_row(entry, sel)
end

function UI:_build_list(_buf)
  local lines = {}
  local count = self.visible_count
  local inner_w = self:_inner_w()
  local pad = { { string.rep(" ", inner_w) } }
  -- iter AA: selected item's pad rows render with rail + sel-bg fill so
  -- the highlight reads as one continuous 3-row block. line_hl_group is
  -- still applied by _apply_sel_bg for hl_eol coverage past the last seg.
  local rail_glyph = opt("highlight.rail_glyph", "▌ ")
  local rail_w     = strw(rail_glyph)
  local sel_pad = {
    { rail_glyph, "PickerSelRail" },
    { string.rep(" ", math.max(0, inner_w - rail_w)), "PickerSelBg" },
  }
  -- Marked (non-cursor) rows reuse the sel block but have no left rail; their
  -- pad rows need a sel_bg fill too (a plain `pad` is hl-less and would fall
  -- through to listbg, hiding the line_hl → only the hl_eol tail would tint).
  local mark_pad = { { string.rep(" ", inner_w), "PickerSelBg" } }
  local comfortable = (self.row_height or 3) == 3
  -- Comfortable targets are pad/content/pad. Compact targets retain the same
  -- formatter and selection semantics but occupy one physical grid row.
  for i = self.top, self.top + count - 1 do
    local entry = self.matched[i]
    if entry then
      local is_sel = (i == self.cursor)
      local p
      if is_sel then p = sel_pad
      elseif self:is_marked(entry.item) then p = mark_pad
      else p = pad end
      if comfortable then lines[#lines + 1] = p end
      lines[#lines + 1] = self:_build_item_row(entry, is_sel)
      if comfortable then lines[#lines + 1] = p end
    else
      for _ = 1, self.row_height or 3 do lines[#lines + 1] = pad end
    end
  end
  return lines
end

-- ─── Selection bg ─────────────────────────────────────────────────────────────

-- Paint the complete density-selected target block at visible slot `rel`.
-- Comfortable covers top pad/content/bottom pad; compact covers only content.
-- The rail (left ▌) and mark (right ▐) sit on that same block.
function UI:_paint_sel_block(rel)
  local row_height = self.row_height or 3
  local base = rel * row_height
  local xpad = self.xpad or 1
  local pad  = string.rep(" ", xpad)
  -- Right edge: trim the same `xpad` columns the left side reserves, so the
  -- block has symmetric bg padding on BOTH edges. Without this the cursor
  -- row's hl_eol bleeds to the window edge and its tail sticks out one column
  -- past a marked row above/below (whose ▐ already reserves the right pad).
  local win_w = (self.list_win and api.nvim_win_is_valid(self.list_win))
    and api.nvim_win_get_width(self.list_win) or nil
  for r = base, base + row_height - 1 do
    pcall(api.nvim_buf_set_extmark, self.list_buf, self.sel_ns, r, 0, {
      line_hl_group = "PickerSelBg",
      hl_eol = true,
    })
    pcall(api.nvim_buf_set_extmark, self.list_buf, self.sel_ns, r, 0, {
      virt_text = { { pad, "PickerListBg" } },
      virt_text_pos = "overlay",
      virt_text_win_col = 0,
      priority = 1000,
    })
    if win_w then
      pcall(api.nvim_buf_set_extmark, self.list_buf, self.sel_ns, r, 0, {
        virt_text = { { pad, "PickerListBg" } },
        virt_text_pos = "overlay",
        virt_text_win_col = win_w - xpad,
        priority = 1000,
      })
    end
  end
end

function UI:_apply_sel_bg()
  if not (self.list_buf and api.nvim_buf_is_valid(self.list_buf)) then return end
  if not self.sel_ns then return end
  pcall(api.nvim_buf_clear_namespace, self.list_buf, self.sel_ns, 0, -1)
  local n = #self.matched
  if n == 0 then return end
  local vc = self.visible_count
  local crel = self.cursor - self.top
  -- Cursor block.
  if crel >= 0 and crel < vc then self:_paint_sel_block(crel) end
  -- Marked rows REUSE the exact same selection block (full-row highlight).
  -- They're distinguished only by the right ▐ marker (see _apply_mark_glyphs).
  if next(self.marked) ~= nil then
    for i = self.top, self.top + vc - 1 do
      local e = self.matched[i]
      if e and (i - self.top) ~= crel and self:is_marked(e.item) then
        self:_paint_sel_block(i - self.top)
      end
    end
  end
end

-- ─── Mark marker (multi-select) ──────────────────────────────────────────────
-- Separate pass after _apply_sel_bg. For every visible marked item, paint a
-- green ▐ on the content row, right_align (pinned to the inner right margin).
-- It mirrors the left cursor rail ▌ — same glyph size (half-block), same sel
-- bg (PickerMarkSel ↔ PickerSelRail), opposite edge — so cursor (left) and
-- marked (right) never crowd. The full-row highlight on marked rows is the
-- selection block itself, reused in _apply_sel_bg. Own namespace, so it never
-- disturbs sel-bg extmarks.
function UI:_apply_mark_glyphs()
  if not (self.list_buf and api.nvim_buf_is_valid(self.list_buf)) then return end
  if not self.mark_ns then return end
  pcall(api.nvim_buf_clear_namespace, self.list_buf, self.mark_ns, 0, -1)
  if next(self.marked) == nil then return end  -- fast path: nothing marked
  local glyph = opt("highlight.mark_glyph", "▐")
  -- Trailing bg pad so the ▐ sits `xpad` columns in from the right edge,
  -- mirroring the rail's `xpad`-wide left padding (the rail is the highlight's
  -- visual start; the ▐ is its visual end).
  local rpad  = string.rep(" ", self.xpad or 1)
  local count = self.visible_count
  for i = self.top, self.top + count - 1 do
    local entry = self.matched[i]
    if entry and self:is_marked(entry.item) then
      local row_height = self.row_height or 3
      local base = (i - self.top) * row_height
      for r = base, base + row_height - 1 do
        pcall(api.nvim_buf_set_extmark, self.list_buf, self.mark_ns, r, 0, {
          virt_text     = { { glyph, "PickerMarkSel" }, { rpad, "PickerListBg" } },
          virt_text_pos = "right_align",
          priority      = 4097,  -- above the sel bg so it stays visible
        })
      end
    end
  end
end

-- ─── Scroll bookkeeping ───────────────────────────────────────────────────────

function UI:_recompute_top()
  local n = #self.matched
  local vc = self.visible_count
  if n == 0 then
    self.top = 1
    return
  end
  local desired = math.max(1, self.cursor - vc + 1)
  local max_top = math.max(1, n - vc + 1)
  self.top = clamp(desired, 1, max_top)
  self.top = math.min(self.top, self.cursor)
end

-- ─── Redraw ───────────────────────────────────────────────────────────────────

local function preview_hint(self)
  if self.preview_text or self.preview_src ~= "text" or not self.presentation.preview_available or not self.presentation_keys then return end
  if self.responsive_mode == "dual" then return end
  if not self.presentation.preview_visible and self.total_width >= (self.preferred_width or 0) then return end
  local key = self.presentation_keys.toggle_preview
  if type(key) ~= "string" or key == "" then return end
  local hint = self.presentation.focus == "preview" and "Esc  Back" or
      heading.key_label(key) .. "  Preview"
  local used = self.input_lead + strw(self.prompt or "") + strw(self.pattern or "")
  if used + strw(hint) + 4 > self.width then return end
  api.nvim_buf_set_extmark(self.input_buf, self.input_ns, 0, 0, {
    virt_text = { { hint .. " ", "PickerStatusDim" } }, virt_text_pos = "right_align",
  })
end

function UI:redraw_input()
  -- iter T: 3-line buf. Rows = `<pad>/<lead><prompt><pattern>/<pad>`. Content
  -- on lnum 2 (buf row 1).
  if not (self.input_buf and api.nvim_buf_is_valid(self.input_buf)) then return end
  local lead_str = string.rep(" ", self.input_lead)
  local content = lead_str .. (self.prompt or "") .. (self.pattern or "")
  local was_modifiable = vim.bo[self.input_buf].modifiable
  pcall(function() vim.bo[self.input_buf].modifiable = true end)
  -- iter V: single-row buf, content flush with top border.
  pcall(api.nvim_buf_set_lines, self.input_buf, 0, -1, false, { content })
  pcall(function() vim.bo[self.input_buf].modifiable = was_modifiable end)
  if self.input_ns then
    pcall(api.nvim_buf_clear_namespace, self.input_buf, self.input_ns, 0, -1)
    if (self.prompt or "") ~= "" then
      -- iter V: prompt extmark on buf row 0 (single-row content).
      pcall(api.nvim_buf_set_extmark, self.input_buf, self.input_ns, 0, self.input_lead, {
        end_col = self.input_lead + #self.prompt,
        hl_group = "PickerPrompt",
      })
    end
    preview_hint(self)
  end
end

function UI:redraw_list()
  if not (self.list_buf and api.nvim_buf_is_valid(self.list_buf)) then return end
  pcall(volt.redraw, self.list_buf, "list")
  self:_apply_sel_bg()
  self:_apply_mark_glyphs()
end

function UI:redraw()
  self:redraw_input()
  self:redraw_list()
end

-- ─── Public API ───────────────────────────────────────────────────────────────

function UI:_selection_key(item)
  if type(item) ~= "table" then return tostring(item) end
  local key = item.id or item.idx or item.ring_id or item.target_node
    or item.file or item.dir or item.path
    or (item.buf and ("buf:" .. tostring(item.buf)))
    or item.text or tostring(item)
  if type(item.pos) == "table" then
    key = key .. "\0" .. tostring(item.pos[1]) .. ":" .. tostring(item.pos[2])
  end
  return key
end

function UI:set_pattern(text)
  text = text or ""
  if text == self.pattern then return end
  if text ~= "" then self._dismiss_selection_key = nil end
  self.pattern = text
  self:redraw_input()
  if self.input_win and api.nvim_win_is_valid(self.input_win) then
    local end_col = self.input_lead + #(self.prompt or "") + #text
    -- iter V: content row is lnum 1 (single-row input buf).
    pcall(api.nvim_win_set_cursor, self.input_win, { 1, end_col })
  end
  if self._on_pattern_change then
    pcall(self._on_pattern_change, text)
  end
end

function UI:get_pattern()
  return self.pattern or ""
end

function UI:on_pattern_change(cb) self._on_pattern_change = cb end

function UI:set_matched(matched_list)
  self.matched = matched_list or {}
  if self._dismiss_selection_key ~= nil then
    for idx, entry in ipairs(self.matched) do
      if self:_selection_key(entry.item) == self._dismiss_selection_key then
        self.cursor = idx
        break
      end
    end
  end
  if #self.matched == 0 then
    self.cursor = 1
    self.top = 1
  else
    self.cursor = clamp(self.cursor, 1, #self.matched)
    self:_recompute_top()
  end
  -- set_matched runs from on_partial (Async coroutine, fast event context).
  -- nvim_buf_is_valid + most buf APIs error in fast context, so defer ALL
  -- validity checks + redraw + on_change into a main-loop schedule.
  if self.list_buf and not self._redraw_pending then
    self._redraw_pending = true
    local cb = self._on_change
    vim.schedule(function()
      self._redraw_pending = false
      if self.list_buf and api.nvim_buf_is_valid(self.list_buf) then
        self:redraw_list()
      end
      if cb then pcall(cb, self:get_selected()) end
    end)
  end
end

function UI:set_selected(idx)
  if #self.matched == 0 then return end
  self._dismiss_selection_key = nil
  self.cursor = clamp(idx or 1, 1, #self.matched)
  self:_recompute_top()
  if self.list_buf and api.nvim_buf_is_valid(self.list_buf) then
    self:redraw_list()
  end
  if self._on_change then pcall(self._on_change, self:get_selected()) end
end

function UI:get_selected()
  local entry = self.matched[self.cursor]
  return entry and entry.item or nil
end

--- iter BL (Task 4): replace the picker title. In this UI the title is
--- only stored as self.title — it is NOT rendered to any window/buffer
--- surface inside ui.lua (no nvim_win_set_config({title=...}), no
--- chrome row carrying self.title). The visible "title" lives in the
--- status_left pill, which router_adapter composes from breadcrumb +
--- node.title BEFORE opening the picker. At runtime, the status pills
--- are updated via UI:set_status({left=...,right=...}).
---
--- So set_title here is the state-only half of the contract used by
--- M.update_session (next iter): the session updater calls set_title to
--- keep self.title coherent, then calls set_status separately to push
--- the new breadcrumb/title into the visible left pill.
---
--- If a future change adds a self.title-bearing surface (float border
--- title, dedicated chrome line, etc.), trigger its redraw here.
function UI:set_title(title)
  self.title = title
end

--- iter BL (Task 4): swap the row formatter. Stores the new fn on
--- self.format so subsequent _build_item_row calls pick it up, and
--- attempts an immediate list redraw so existing rows re-render with
--- the new formatter without waiting for a set_matched. The follow-up
--- set_matched call in M.update_session also triggers redraw_list via
--- its scheduled callback, so this is belt-and-suspenders for callers
--- that swap format without re-feeding matched.
function UI:set_format(fmt)
  self.format = fmt
  pcall(function() if self.redraw_list then self:redraw_list() end end)
end

-- ─── Multi-select mark state (Task 1 / P3) ────────────────────────────────────

-- NOTE: collision-safe only when item.file or item.dir is present (navigator case);
-- pure-text items from other sources may collide if two items share the same .text.
local function mark_key(item)
  if type(item) ~= "table" then return tostring(item) end
  local base = item.file or item.dir or item.text or tostring(item)
  -- Position-bearing items (grep matches, buffer lines) repeat the same file
  -- across many rows; fold line:col into the key so each match marks
  -- independently. Without this a <Tab> on one grep hit keyed by file alone,
  -- so is_marked() returned true for every row of that file.
  if type(item.pos) == "table" then
    return base .. "\0" .. tostring(item.pos[1]) .. ":" .. tostring(item.pos[2])
  end
  return base
end

function UI:is_marked(item)
  return item ~= nil and self.marked[mark_key(item)] ~= nil
end

function UI:toggle_mark(item)
  item = item or self:get_selected()
  if item == nil then return end
  local k = mark_key(item)
  if self.marked[k] then self.marked[k] = nil else self.marked[k] = item end
end

--- Returns the stored item tables for all marked entries (order not guaranteed).
function UI:get_marked()
  local out = {}
  for _, it in pairs(self.marked) do out[#out + 1] = it end
  return out
end

function UI:clear_marks()
  self.marked = {}
end

function UI:move(delta)
  local n = #self.matched
  if n == 0 then return end
  self._dismiss_selection_key = nil
  -- iter AE+AF: cursor walks freely inside the viewport; top advances
  -- only when cursor leaves the visible window. Wrap ONLY at the
  -- absolute boundaries: ↑ at cursor==1 → wrap to n (top snaps so
  -- cursor sits at viewport bottom); ↓ at cursor==n → wrap to 1
  -- (top = 1). Mid-list moves never wrap.
  local vc = self.visible_count
  local max_top = math.max(1, n - vc + 1)
  local new_cursor

  if self.cursor == 1 and delta < 0 then
    new_cursor = n
    self.top = max_top
  elseif self.cursor == n and delta > 0 then
    new_cursor = 1
    self.top = 1
  else
    new_cursor = clamp(self.cursor + delta, 1, n)
    if new_cursor == self.cursor then return end
    if new_cursor < self.top then
      self.top = new_cursor
    elseif new_cursor > self.top + vc - 1 then
      self.top = new_cursor - vc + 1
    end
  end

  self.top    = clamp(self.top, 1, max_top)
  self.cursor = new_cursor

  if self.list_buf and api.nvim_buf_is_valid(self.list_buf) then
    self:redraw_list()
  end
  if self._on_change then pcall(self._on_change, self:get_selected()) end
end

function UI:scroll(delta)
  local n = #self.matched
  if n == 0 then return end
  self.cursor = clamp(self.cursor + delta, 1, n)
  self:_recompute_top()
  if self.list_buf and api.nvim_buf_is_valid(self.list_buf) then
    self:redraw_list()
  end
  if self._on_change then pcall(self._on_change, self:get_selected()) end
end

function UI:on_select(cb) self._on_select = cb end
function UI:on_change(cb) self._on_change = cb end

-- ─── Preview ─────────────────────────────────────────────────────────────────

local function preview_digest(text)
  local ok, digest = pcall(vim.fn.sha256, text or "")
  return ok and digest or tostring(#(text or "")) .. ":" .. tostring(text)
end

local function _preview_key(item, descriptor)
  if not item then return "" end
  local p = item.pos
  local pk = p and (tostring(p[1] or "") .. ":" .. tostring(p[2] or "")) or ""
  -- iter AK: custom items (no .file, no .pos) get a key from item.idx
  -- or the preview text hash so successive items don't dedup-into the
  -- previous one.
  local id
  if descriptor then
    local item_identity = item.file
    if item_identity == nil or item_identity == "" then
      item_identity = item.path or item.dir or item.id or item.idx
        or item.target_node or item.ring_id or item.text or item
    end
    if descriptor.kind == "diff" or descriptor.kind == "text" then
      id = "item:" .. tostring(item_identity) .. ":" .. descriptor.kind
        .. ":" .. preview_digest(descriptor.text)
        .. ":ft:" .. tostring(descriptor.ft or "")
    elseif descriptor.kind == "command" then
      id = "command:" .. table.concat(descriptor.argv or {}, "\31")
    elseif descriptor.kind == "file" then
      id = "file:" .. tostring(descriptor.file)
        .. "#search:" .. tostring(descriptor.search or "")
      local buffer = require("volt-picker.location").buffer(item)
      if buffer then id = id .. ":tick:" .. vim.api.nvim_buf_get_changedtick(buffer) end
    elseif descriptor.kind == "buffer" then
      local ok, tick = pcall(api.nvim_buf_get_changedtick, descriptor.buf)
      id = "buffer:" .. tostring(descriptor.buf)
        .. ":tick:" .. tostring(ok and tick or "invalid")
    elseif descriptor.kind == "callback" then
      id = "callback:" .. tostring(descriptor.fn) .. ":"
        .. tostring(item.preview_key or item.idx or item.target_node or item)
    end
  end
  id = id or item.file
  if not id and item.commit then
    id = "commit:" .. tostring(item.commit)   -- iter BB: git_log items
  end
  if not id then
    id = "custom:" .. tostring(item.idx or item.ring_id or item)
    if item.preview and item.preview.text then
      id = id .. "#" .. tostring(#item.preview.text) .. ":" .. (item.preview.text:sub(1, 32))
    end
  end
  return tostring(id) .. "#" .. pk
end

function UI:_render_preview(item)
  if not self.preview_enabled then return end
  if not (self.preview_buf and api.nvim_buf_is_valid(self.preview_buf)) then return end
  if not (self.preview_win and api.nvim_win_is_valid(self.preview_win)) then return end
  self:_update_preview_chrome(item)

  -- iter AI: preview is read-only. Lift `modifiable` only briefly to swap
  -- content, then lock + flag readonly + nomodified so any input attempt
  -- gets the standard E21 error. `nofile` already keeps it out of save
  -- prompts but doesn't prevent edits.
  local function with_writable(fn)
    pcall(function() vim.bo[self.preview_buf].modifiable = true end)
    pcall(function() vim.bo[self.preview_buf].readonly   = false end)
    pcall(fn)
    pcall(function() vim.bo[self.preview_buf].modifiable = false end)
    pcall(function() vim.bo[self.preview_buf].readonly   = true end)
    pcall(function() vim.bo[self.preview_buf].modified   = false end)
  end

  local descriptor = require("volt-picker.preview_provider").resolve(item, {
    preview_fn = self.preview_fn,
  })

  -- iter AK/AZ: item-driven preview. When ui.preview_src == "item" OR
  -- the item itself carries a snacks-style preview table (e.g. git_log,
  -- diff, commit, lsp_symbols pre-rendered preview), use item.preview =
  -- { text, ft } instead of treating item.file as a path. Without
  -- this fallback, snacks sources that ship their own preview text
  -- (git/diff/lsp/diagnostics/notifications/etc.) show nothing under
  -- volt because most don't carry a .file field.
  local function as_item_preview(it)
    if not it then return nil end
    local p = it.preview
    if type(p) ~= "table" then return nil end
    if type(p.text) ~= "string" then return nil end
    return p
  end
  local item_preview = descriptor and descriptor.kind == "text" and {
    text = descriptor.text,
    ft = descriptor.ft,
  } or ((self.preview_src == "item" and item and item.preview)
                       or as_item_preview(item))
  -- iter BB: git commit items (git_log / git_log_file / bcommits) carry
  -- item.commit + item.cwd but no readable .file. Render `git show
  -- <commit>` lazily (diff ft) instead of trying to readfile the commit
  -- subject line.
  local is_commit = descriptor and descriptor.kind == "command"
  local is_diff = descriptor and descriptor.kind == "diff"
  -- iter BG: buffer-backed items (lines source, and any item carrying a
  -- live bufnr but no on-disk file) preview by reading the buffer directly.
  local src_buf = item and require("volt-picker.location").buffer(item)
  local has_buf = type(src_buf) == "number" and api.nvim_buf_is_valid(src_buf)
                  and api.nvim_buf_is_loaded(src_buf)
  -- iter BG: router preview fn (dir_peek / node_peek) — directory items
  -- (item.dir/path) + router-layer menu items (item.target_node).
  local has_fn = descriptor and descriptor.kind == "callback"
  if not item or (not item.file and not item_preview and not is_commit
                  and not is_diff and not has_buf and not has_fn) then
    with_writable(function()
      api.nvim_buf_set_lines(self.preview_buf, 0, -1, false, {})
    end)
    self._preview_last_key = nil
    return
  end

  local key = _preview_key(item, descriptor)
  if key == self._preview_last_key then return end
  self._preview_last_key = key

  -- iter BG: delegate to the router preview fn through a ctx bridge. It
  -- writes via ctx.preview:{reset,set_lines,highlight} (sync or async, e.g.
  -- dir_peek's vim.system). Reuses router's caching + eza/tree rendering.
  if has_fn then
    self._fancy_rendered = nil
    if self._diff_ns then
      pcall(api.nvim_buf_clear_namespace, self.preview_buf, self._diff_ns, 0, -1)
    end
    local pv = {
      reset = function()
        with_writable(function()
          if self.preview_buf and api.nvim_buf_is_valid(self.preview_buf) then
            api.nvim_buf_set_lines(self.preview_buf, 0, -1, false, {})
          end
        end)
      end,
      set_lines = function(_, lines)
        with_writable(function()
          if self.preview_buf and api.nvim_buf_is_valid(self.preview_buf) then
            api.nvim_buf_set_lines(self.preview_buf, 0, -1, false, lines or {})
          end
        end)
      end,
      highlight = function(_, o)
        if o and o.ft and self.preview_buf and api.nvim_buf_is_valid(self.preview_buf) then
          pcall(function() vim.bo[self.preview_buf].filetype = o.ft end)
          -- iter AG: poke render-markdown (and other attach-on-event overlay
          -- plugins) to re-render. set_lines on an unfocused buffer doesn't
          -- fire TextChanged, and the FileType attach is one-shot — so
          -- moving between items (e.g. node_peek markdown summaries) would
          -- otherwise leave only the FIRST item rendered. BufWinEnter is in
          -- render-markdown's update list; firing it forces a fresh render.
          pcall(api.nvim_exec_autocmds, "BufWinEnter", { buffer = self.preview_buf })
        end
      end,
    }
    -- buf: lets a router preview fn (dir_peek) paint devicon virt_text
    -- extmarks directly, matching snacks's directory previewer.
    pcall(descriptor.fn, { item = item, preview = pv, buf = self.preview_buf })
    return
  end

  local lines, ft
  if item_preview then
    local txt = item_preview.text or ""
    lines = vim.split(txt, "\n", { plain = true })
    ft    = item_preview.ft
  elseif is_diff then
    lines = vim.split(descriptor.text, "\n", { plain = true })
    ft = descriptor.ft
  elseif is_commit then
    -- iter BC: mirror snacks's git_show previewer — `git --no-pager show
    -- <commit> [-- pathspec]`, no extra --stat (git show's default is
    -- the full patch). pathspec scopes to item.files / item.file for
    -- bcommits / git_log_file. ft=git matches snacks's "syntax" style.
    local out = vim.fn.systemlist(descriptor.argv)
    if vim.v.shell_error ~= 0 or type(out) ~= "table" or #out == 0 then
      lines = { "[git show failed for " .. tostring(item.commit) .. "]" }
    else
      lines = out
    end
    ft = "git"

    -- iter BD: render via snacks's fancy-diff module (the exact renderer
    -- snacks's "fancy" diff.style uses — syntax-highlighted hunks +
    -- line-number gutters), so volt's git preview matches snacks.
    -- Falls back to plain ft=git text when the module is unavailable.
    if #out > 0 and not out[1]:match("^%[git show failed") then
      local diff = require("volt-picker.adapters.snacks").diff()
      if type(diff) == "table" and type(diff.render) == "function" then
        if not self._diff_ns then
          self._diff_ns = api.nvim_create_namespace("picker_ui_diff")
        end
        local rok = false
        with_writable(function()
          pcall(api.nvim_buf_clear_namespace, self.preview_buf, self._diff_ns, 0, -1)
          rok = pcall(diff.render, self.preview_buf, self._diff_ns, out, {})
        end)
        if rok then
          -- diff.render wrote lines + extmarks itself; skip the generic
          -- set_lines + ft/treesitter path below.
          self._fancy_rendered = true
        end
      end
    end
  elseif has_buf then
    -- iter BG: buffer-backed item (lines source). Read straight from the
    -- live buffer and inherit its filetype for syntax highlighting.
    local large = vim.b[src_buf].large_file == true
      or (item.file and vim.fn.getfsize(item.file) > 1.5 * 1024 * 1024)
    local target = item.pos and item.pos[1] or 1
    local first = large and math.max(0, target - 101) or 0
    local last = large and math.min(vim.api.nvim_buf_line_count(src_buf), target + 100) or -1
    local ok, buf_lines = pcall(api.nvim_buf_get_lines, src_buf, first, last, false)
    if ok and large then
      local excerpt = {}
      local preserve = vim.bo[src_buf].filetype == "mlir" and type(opt("preview.transform")) == "function"
      for line_index = 1, first do excerpt[line_index] = "" end
      for line_index, line in ipairs(buf_lines) do
        excerpt[first + line_index] = preserve and line or line:sub(1, 4096)
      end
      buf_lines = excerpt
    end
    lines = (ok and type(buf_lines) == "table") and buf_lines or { "[unreadable buffer]" }
    local bft = vim.bo[src_buf] and vim.bo[src_buf].filetype
    if bft and bft ~= "" then ft = bft end
  else
    -- iter BD: read enough lines to cover the target position. The old
    -- hard cap of 200 hid symbols / matches past line 200. Cap to
    -- max(2000, target+200) so deep symbols are visible without slurping
    -- arbitrarily huge files.
    local cap = 2000
    if item.pos and type(item.pos[1]) == "number" then
      cap = math.max(cap, item.pos[1] + 200)
    end
    local file = descriptor and descriptor.file or item.file
    ft = descriptor and descriptor.ft or ft
    local ok, file_lines
    if descriptor and descriptor.search then
      ok, file_lines = pcall(vim.fn.readfile, file)
    else
      ok, file_lines = pcall(vim.fn.readfile, file, "", cap)
    end
    if not ok or type(file_lines) ~= "table" then
      lines = { "[unreadable: " .. tostring(item.file) .. "]" }
    else
      lines = file_lines
    end
  end

  -- Snacks help items carry a Vim search expression rather than `pos`.
  -- Resolve it against the rendered file so the tag, not the file header,
  -- lands in the visible target band.
  local target_pos = descriptor and descriptor.pos or item.pos
  local target_end_pos = item.end_pos
  local transform = opt("preview.transform")
  if type(transform) == "function" and type(lines) == "table" and not is_diff and not is_commit then
    local preview_ft = ft
    if not preview_ft and item.file then preview_ft = vim.filetype.match({ filename = item.file }) end
    local transformed = transform({ lines = lines, ft = preview_ft, buf = has_buf and src_buf or nil,
      pos = target_pos, end_pos = target_end_pos })
    if transformed then
      lines = transformed.lines or lines
      target_pos = transformed.pos or target_pos
      target_end_pos = transformed.end_pos or target_end_pos
    end
  end
  if descriptor and descriptor.search and type(lines) == "table" then
    local pattern = descriptor.search:gsub("^/", "")
    for i, line in ipairs(lines) do
      local ok, col = pcall(vim.fn.match, line, pattern)
      if ok and type(col) == "number" and col >= 0 then
        target_pos = { i, col }
        break
      end
    end
  end

  -- Git diff items already carry the exact patch Snacks found. Paint that
  -- payload through Snacks' own fancy diff renderer when available.
  if is_diff and type(lines) == "table" and #lines > 0 then
    local diff = require("volt-picker.adapters.snacks").diff()
    if type(diff) == "table" and type(diff.render) == "function" then
      self._diff_ns = self._diff_ns
        or api.nvim_create_namespace("picker_ui_diff")
      local rok = false
      with_writable(function()
        pcall(api.nvim_buf_clear_namespace, self.preview_buf, self._diff_ns, 0, -1)
        rok = pcall(diff.render, self.preview_buf, self._diff_ns, lines, {})
      end)
      if rok then self._fancy_rendered = true end
    end
  end

  -- iter BD: clear any stale fancy-diff extmarks from a previous commit
  -- preview when this render isn't itself a fancy diff.
  if self._diff_ns and not self._fancy_rendered then
    pcall(api.nvim_buf_clear_namespace, self.preview_buf, self._diff_ns, 0, -1)
  end

  -- skip generic text rendering when the fancy-diff module already
  -- painted the buffer (lines + highlight extmarks).
  if not self._fancy_rendered then
    pcall(vim.treesitter.stop, self.preview_buf)
    with_writable(function()
      -- Binary / non-text files: readfile yields bytes with embedded NUL or
      -- newlines that nvim_buf_set_lines REJECTS ("item contains newlines").
      -- Previously that error was swallowed (with_writable's pcall) and the
      -- preview kept the PREVIOUS file's content — a stale preview when
      -- navigating onto a PNG/binary. Fall back to a placeholder so the
      -- preview always reflects the current item.
      local set_ok = pcall(api.nvim_buf_set_lines, self.preview_buf, 0, -1, false, lines)
      if not set_ok then
        ft = nil
        pcall(api.nvim_buf_set_lines, self.preview_buf, 0, -1, false,
          { "[binary or non-text file — no preview]", tostring(item.file) })
      end
    end)

    if not ft and item.file then
      local ft_ok, m = pcall(vim.filetype.match, { filename = item.file })
      if ft_ok then ft = m end
    end
    if ft and ft ~= "" then
      pcall(function() vim.bo[self.preview_buf].filetype = ft end)
      local lang = ft
      if vim.treesitter and vim.treesitter.language and vim.treesitter.language.get_lang then
        local lang_ok, l = pcall(vim.treesitter.language.get_lang, ft)
        if lang_ok and l then lang = l end
      end
      local ts_ok = not vim.b[self.preview_buf].mlir_highlight
        and lang and pcall(vim.treesitter.start, self.preview_buf, lang) or false
      if not ts_ok then
        if not vim.b[self.preview_buf].mlir_highlight then
          pcall(function() vim.bo[self.preview_buf].syntax = ft end)
        end
      end
    end
  end
  self._fancy_rendered = nil

  -- iter AG: poke render-markdown (and any other attached overlay plugin)
  -- to re-render. Content swap via nvim_buf_set_lines on an UNFOCUSED
  -- buffer doesn't fire TextChanged, and FileType attach is one-shot —
  -- subsequent switches between markdown files leave the prior file's
  -- extmarks stranded. BufWinEnter is in render-markdown's update event
  -- list, so firing it forces a fresh render against current content.
  pcall(api.nvim_exec_autocmds, "BufWinEnter", { buffer = self.preview_buf })

  -- iter BC: target-line highlight. For file+pos items (lsp_symbols,
  -- grep, diagnostics, definitions, …) draw a CursorLine-style band on
  -- the target row so the user can locate the match in the preview,
  -- not just rely on the unfocused cursor. Cleared + repainted each
  -- render via a dedicated namespace.
  if not self._preview_hl_ns then
    self._preview_hl_ns = api.nvim_create_namespace("picker_ui_preview_hl")
  end
  pcall(api.nvim_buf_clear_namespace, self.preview_buf, self._preview_hl_ns, 0, -1)

  if target_pos and self.preview_win and api.nvim_win_is_valid(self.preview_win) then
    local lnum = target_pos[1] or 1
    local cnum = math.max(0, target_pos[2] or 0)
    pcall(api.nvim_win_set_cursor, self.preview_win, { lnum, cnum })
    pcall(api.nvim_win_call, self.preview_win, function() vim.cmd("normal! zz") end)
    -- Band on the target line (0-indexed row = lnum - 1).
    require("volt-picker.location").highlight(
      self.preview_buf, target_pos, target_end_pos, self._preview_hl_ns)
  end
end

-- A choice is already in memory. Render it alongside its highlight so even
-- a quick confirmation sees the right detail. Never interpret text as a path.
local function render_text_preview(self, item)
  local buf, win = self.preview_buf, self.preview_win
  if not (buf and api.nvim_buf_is_valid(buf) and win and api.nvim_win_is_valid(win)) then return end
  if self.preview_text then
    return require("volt-picker.sections").render(win, buf, self.preview_text,
      item and item.preview, self.presentation.focus == "preview")
  end
  local text = item and item.preview and item.preview.text or ""
  if self._heading_overflow then text = text .. "\n\n" .. self._status_current.heading end
  if self._preview_last_key == text then return end
  local lines = vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })
  table.insert(lines, 1, "")
  vim.bo[buf].readonly, vim.bo[buf].modifiable = false, true
  local ok, err = pcall(api.nvim_buf_set_lines, buf, 0, -1, false, lines)
  vim.bo[buf].modified, vim.bo[buf].modifiable, vim.bo[buf].readonly = false, false, true
  if not ok then error(err) end
  api.nvim_win_set_cursor(win, { 1, 0 })
  self._preview_last_key = text
end

function UI:set_preview(item)
  if not self.preview_enabled then return end
  if self.preview_src == "text" then return render_text_preview(self, item) end
  local descriptor = require("volt-picker.preview_provider").resolve(item, {
    preview_fn = self.preview_fn,
  })
  if item and _preview_key(item, descriptor) == self._preview_last_key then
    self._preview_pending_item = nil
    self._preview_render_pending = false
    return
  end
  self._preview_pending_item = item
  self._preview_render_pending = true
  vim.defer_fn(function()
    local pending = self._preview_pending_item
    if pending ~= item then return end
    self._preview_pending_item = nil
    local rendered, render_error = pcall(self._render_preview, self, item)
    self._preview_render_pending = false
    local transition = self._preview_transition_generation
    self._preview_transition_generation = nil
    if transition ~= nil then self:_finish_presentation_transition(transition) end
    if not rendered then
      vim.schedule(function() error(render_error) end)
    end
  end, 30)
end

function UI:is_render_ready()
  return self._preview_render_pending ~= true
end

-- ─── Lifecycle ────────────────────────────────────────────────────────────────

function UI:_install_keymaps()
  -- All keymaps live on the input buf (the focused buf). They never need to
  -- target the list/preview bufs because those wins never receive cursor.
  --
  -- iter BL: base keymaps installed here (navigation, Esc, CR, Tab, …) are
  -- intentionally NOT tracked in self._installed_keys. That tracking set is
  -- owned exclusively by UI:update_keymaps() and covers only the per-node
  -- ACTION keys it swaps on each session update. If base keys were tracked
  -- here, update_keymaps would unbind them when re-installing action keys,
  -- breaking Esc/CR/Tab/… after every router nav transition.
  local map_opts = { buffer = self.input_buf, nowait = true, silent = true }
  local function map(modes, lhs, rhs)
    vim.keymap.set(modes, lhs, rhs, map_opts)
  end

  map({ "i", "n" }, "<Down>",  function() self:move(1) end)
  map({ "i", "n" }, "<Up>",    function() self:move(-1) end)
  local nav = require('volt-picker.config').get().navigation
  map({ "i", "n" }, nav.control_down, function() self:move(1) end)
  map({ "i", "n" }, nav.control_up, function() self:move(-1) end)
  map({ "i", "n" }, '<C-Up>', function() self:move(-1) end)
  map({ "i", "n" }, '<C-Down>', function() self:move(1) end)
  if nav.control_left then
    map({ 'i', 'n' }, nav.control_left, '<Left>')
    map({ 'i', 'n' }, nav.control_right, '<Right>')
  end
  if nav.scroll_up then
    map({ 'i', 'n' }, nav.scroll_up, function() self:scroll_preview_viewport(-1) end)
    map({ 'i', 'n' }, nav.scroll_down, function() self:scroll_preview_viewport(1) end)
  end

  -- iter P3/Task 2: multi-select toggle + move (<Tab> down, <S-Tab> up).
  map({ "i", "n" }, "<Tab>",   function() self:toggle_mark(); self:move(1) end)
  map({ "i", "n" }, "<S-Tab>", function() self:toggle_mark(); self:move(-1) end)
  map({ "i", "n" }, "<C-d>",   function() self:scroll(self.visible_count) end)
  map({ "i", "n" }, "<C-u>",   function() self:scroll(-self.visible_count) end)

  map("n", nav.down, function() self:move(1) end)
  map("n", nav.up, function() self:move(-1) end)
  map('n', nav.left, '<Left>')
  map('n', nav.right, '<Right>')
  map('n', nav.insert, 'i')

  map({ "i", "n" }, "<CR>", function()
    local item = self:get_selected()
    if item and self._on_select then
      pcall(self._on_select, item)
    end
  end)

  -- Insert-mode <Esc> drops to NORMAL mode (for quick motion / deletion in
  -- the query) instead of closing. Normal-mode <Esc> / q close the picker.
  -- <C-c> force-closes from any mode.
  map("i", "<Esc>", function()
    if self._on_dismiss then
      self:_dispatch_dismiss()
    else
      vim.cmd("stopinsert")
    end
  end)
  map("n", "<Esc>", function()
    if self._on_dismiss then
      self:_dispatch_dismiss()
    else
      self:close()
    end
  end)
  map("n", "q", function() self:close() end)
  map({ "i", "n" }, "<C-c>", function() self:close() end)
  local toggle_key = self._hints_initial and self._hints_initial.toggle_key
  if toggle_key and toggle_key ~= "" then
    map({ "i", "n" }, toggle_key, function() self:toggle_hint_labels() end)
  end
  self:_install_presentation_keymaps_for(self.input_buf)
end

--- iter BL: re-installable keymap binding for in-place picker refresh.
--- Unbinds previously-installed ACTION keys on self.input_buf (tracked in
--- self._installed_keys) and installs the new spec. Base navigation keys
--- (Esc/CR/Tab/j/k/…) bound by UI:_install_keymaps are NOT tracked and
--- are NEVER touched here — they persist for the lifetime of the picker.
--- The opts shape mirrors what M.open passes as opts.actions: a flat
--- `{ ["<key>"] = fn, ... }` OR `{ ["<key>"] = { fn, mode = ..., desc = ... } }`.
function UI:update_keymaps(keys)
  if not self.input_buf or not api.nvim_buf_is_valid(self.input_buf) then
    return
  end
  if self._installed_keys then
    for k, _ in pairs(self._installed_keys) do
      for _, mode in ipairs({ "i", "n" }) do
        pcall(vim.keymap.del, mode, k, { buffer = self.input_buf })
      end
    end
  end
  self._installed_keys = {}
  -- Node-local tree directions may shadow base query movements. Restore the
  -- configured base maps before installing the next node's actions.
  self:_install_keymaps()
  for k, spec in pairs(keys or {}) do
    local fn = (type(spec) == "function") and spec
            or (type(spec) == "table" and type(spec[1]) == "function" and spec[1])
    if fn then
      local mode = (type(spec) == "table" and spec.mode) or { "i", "n" }
      local desc = type(spec) == "table" and spec.desc or nil
      vim.keymap.set(mode, k, fn,
        { buffer = self.input_buf, nowait = true, silent = true, desc = desc })
      self._installed_keys[k] = true
    end
  end
end

function UI:_install_input_autocmds()
  -- iter V: TextChangedI fires on edits to buf row 0 (lnum 1 — single-row
  -- input buf, no pad rows).
  -- Fires on insert-mode typing (TextChangedI) AND normal-mode edits
  -- (TextChanged: x / dw / p / etc. while the query box is in normal mode).
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    buffer = self.input_buf,
    callback = function()
      if not (self.input_buf and api.nvim_buf_is_valid(self.input_buf)) then return end
      local line = api.nvim_buf_get_lines(self.input_buf, 0, 1, false)[1] or ""
      local prefix = string.rep(" ", self.input_lead) .. (self.prompt or "")
      local pat
      if line:sub(1, #prefix) == prefix then
        pat = line:sub(#prefix + 1)
      else
        -- user smashed through prefix; restore via redraw_input.
        pat = self.pattern or ""
        self:redraw_input()
      end
      if pat == self.pattern then return end
      self.pattern = pat
      -- Refresh prompt extmark (now on buf row 0).
      if self.input_ns then
        pcall(api.nvim_buf_clear_namespace, self.input_buf, self.input_ns, 0, -1)
        if (self.prompt or "") ~= "" then
          pcall(api.nvim_buf_set_extmark, self.input_buf, self.input_ns, 0, self.input_lead, {
            end_col = self.input_lead + #self.prompt,
            hl_group = "PickerPrompt",
          })
        end
      end
      preview_hint(self)
      -- Coalesce: rapid typing must not stack one schedule-per-keystroke,
      -- each of which would synchronously call matcher:run → inner:init
      -- (~1-2ms regex compile). Keep only one pending flush; latest
      -- pattern wins. Drops 10-key burst from ~20ms blocking to ~2ms.
      if self._on_pattern_change then
        self._pending_pattern = pat
        if not self._pattern_flush_pending then
          self._pattern_flush_pending = true
          local cb = self._on_pattern_change
          vim.schedule(function()
            self._pattern_flush_pending = false
            if self._on_pattern_change == cb then
              pcall(cb, self._pending_pattern)
            end
          end)
        end
      end
    end,
  })

  -- iter V: cursor pin to lnum 1 (single-row input buf, no pad rows).
  local function pin_cursor()
    if not (self.input_buf and api.nvim_buf_is_valid(self.input_buf)) then return end
    if not (self.input_win and api.nvim_win_is_valid(self.input_win)) then return end
    local pos = api.nvim_win_get_cursor(self.input_win)
    local min_col = self.input_lead + #(self.prompt or "")
    if pos[1] ~= 1 then
      local line0 = api.nvim_buf_get_lines(self.input_buf, 0, 1, false)[1] or ""
      pcall(api.nvim_win_set_cursor, self.input_win, { 1, math.max(min_col, #line0) })
      return
    end
    if pos[2] < min_col then
      pcall(api.nvim_win_set_cursor, self.input_win, { 1, min_col })
    end
  end
  api.nvim_create_autocmd("CursorMovedI", { buffer = self.input_buf, callback = pin_cursor })
  api.nvim_create_autocmd("CursorMoved",  { buffer = self.input_buf, callback = pin_cursor })

  -- iter AJ: focus guard. If the user clicks / <C-w>w into the list or
  -- preview, neovim will scroll/redraw those windows under j/k and the
  -- left half visually shifts. The picker is an input-only UI: focus
  -- belongs on input_win. Snap back whenever focus lands elsewhere.
  self._focus_autocmd = api.nvim_create_autocmd("WinEnter", {
    callback = function()
      local cur = api.nvim_get_current_win()
      local preview_is_target = cur == self.preview_win
        and self.presentation and self.presentation.focus == "preview"
      if cur == self.list_win or (cur == self.preview_win and not preview_is_target) then
        if self.input_win and api.nvim_win_is_valid(self.input_win) then
          pcall(api.nvim_set_current_win, self.input_win)
        end
      end
    end,
  })

  if self.responsive_enabled then
    self._responsive_autocmd = api.nvim_create_autocmd("VimResized", {
      callback = function()
        if not (self.input_win and api.nvim_win_is_valid(self.input_win)) then return end
        self.responsive_mode = self.presentation.form == "drawer" and "single"
            or responsive_mode(vim.o.columns)
        self.total_width = picker_width(self.preferred_width, self._hints_initial)
        if self.preview_text and self.presentation.focus == "list" and self.responsive_mode == "dual" then
          self.presentation.preview_visible = self._wide_visible ~= false
        end
        self:_resize_status()
        self:_reflow_presentation()
        self:_apply_presentation_focus()
        self:_sync_presentation_context()
      end,
    })
  end
end

--- Internal: create the preview buf+win and apply the standard preview
--- option set (wo/bo: bufhidden, modifiable, readonly, winhl, wrap,
--- linebreak, breakindent, number, numberwidth). Used by both UI:open()
--- and UI:reconcile() so the two creation paths can't drift.
--- Returns (buf, win).
function UI:_create_preview_win(width, row, col, height)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden  = "wipe"
  -- iter AI: read-only preview. modifiable=false + readonly=true gives
  -- the standard E21 / E212 messages on edit attempts. _render_preview
  -- lifts these only while swapping content.
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly   = true
  local win = api.nvim_open_win(buf, false, {
    relative  = "editor",
    row       = row,
    col       = col,
    width     = width,
    height    = height,
    style     = "minimal",
    border    = self.border,
    zindex    = self.zindex,
  })
  pcall(function()
    -- SignColumn mapped to the preview bg so the xpad-wide gutter below reads
    -- as seamless padding, not a differently-coloured stripe.
    vim.wo[win].winhl =
      "Normal:PickerPreviewBg,FloatBorder:PickerPreviewBorder,SignColumn:PickerPreviewBg"
  end)
  -- Left padding to match the list's `xpad` inset (content shouldn't sit flush
  -- against the border). A fixed sign column is a blank, bg-coloured gutter.
  pcall(function() vim.wo[win].signcolumn = "yes:" .. tostring(self.xpad or 1) end)
  -- iter AC: wrap on. Long lines in source files (URLs, JSON, prose)
  -- are unreadable when truncated to the preview pane width; wrap
  -- lets the user see the full content without horizontal scroll.
  pcall(function()
    vim.wo[win].wrap = true
    vim.wo[win].linebreak = true   -- break at word boundary
    vim.wo[win].breakindent = true -- continuation aligns
  end)
  -- Structured choices have prose rather than source line addresses.
  pcall(function()
    vim.wo[win].number = self.preview_src ~= "text"
    vim.wo[win].numberwidth = 4
  end)
  vim.schedule(function()
    if self.preview_buf == buf and api.nvim_buf_is_valid(buf) then
      self:_install_preview_buffer_keymaps()
    end
  end)
  return buf, win
end

function UI:open()
  if self.input_win and api.nvim_win_is_valid(self.input_win) then return end

  -- ── Bufs ──
  self.input_buf = api.nvim_create_buf(false, true)
  self.list_buf  = api.nvim_create_buf(false, true)
  vim.bo[self.input_buf].bufhidden = "wipe"
  vim.bo[self.list_buf].bufhidden  = "wipe"

  self.volt_ns  = api.nvim_create_namespace("picker_ui_volt")
  self.sel_ns   = api.nvim_create_namespace("picker_ui_sel")
  self.input_ns = api.nvim_create_namespace("picker_ui_input")
  self.mark_ns  = api.nvim_create_namespace("picker_ui_mark")

  -- ── Pre-fill list buf with complete target blocks ──
  local total_rows = self.visible_count * (self.row_height or 3)
  do
    local empty = {}
    for _ = 1, total_rows do empty[#empty + 1] = "" end
    api.nvim_buf_set_lines(self.list_buf, 0, -1, false, empty)
  end

  -- ── Geometry (iter W — no pane labels) ──
  --   row origin_r        : input top border
  --   row origin_r + 1    : input content (single row, flush to both borders)
  --   row origin_r + 2    : input bottom border
  -- Overlay:
  --   row origin_r + 3    : vertical gap (1 row)
  --   row origin_r + 4    : list top border
  --   row origin_r + 5    : list content start (items, no lead pad)
  -- Drawer removes that breathing row, so List border/content start at +3/+4.
  -- Preview top border at origin_r, content from origin_r+1.
  local H = self.height
  local origin_r = picker_origin_row(self)
  local origin_c = picker_origin_col(self)
  local left_w  = self.left_w
  local right_w = self.right_w

  local drawer = self.presentation.form == "drawer"
  local list_float_h = self.list_content_h       -- list_content only, no pad
  local input_float_row = origin_r + 1
  local list_float_row  = origin_r + (drawer and 4 or 5)
  local preview_float_row = origin_r + 1
  local preview_float_col = origin_c + left_w + 4
  local preview_content_h = math.max(1, H - 2)   -- top border + content + bot border = H visible

  -- ── Input float ──
  self.input_win = api.nvim_open_win(self.input_buf, true, {
    -- Entering during nvim_open_win can run redraw-triggering WinEnter
    -- callbacks before Neovim has replaced the inherited caller buffer.
    -- Publish only the initialized input; presentation focus is applied below.
    noautocmd = true,
    relative  = "editor",
    row       = input_float_row,
    col       = origin_c,
    width     = left_w,
    height    = 1,  -- iter V/W: 1 row (content only, no inner pad)
    style     = "minimal",
    border    = self.border,
    zindex    = self.zindex,
  })
  pcall(function()
    vim.wo[self.input_win].winhl = "Normal:PickerInputBg,FloatBorder:PickerInputBorder"
  end)
  pcall(function() vim.wo[self.input_win].wrap = false end)
  pcall(function() vim.wo[self.input_win].cursorline = false end)

  -- ── List float ──
  self.list_win = api.nvim_open_win(self.list_buf, false, {
    relative  = "editor",
    row       = list_float_row,
    col       = origin_c,
    width     = left_w,
    height    = list_float_h,
    style     = "minimal",
    border    = self.border,
    zindex    = self.zindex,
  })
  pcall(function()
    vim.wo[self.list_win].winhl = "Normal:PickerListBg,FloatBorder:PickerListBorder"
  end)
  pcall(function() vim.wo[self.list_win].wrap = false end)
  pcall(function() vim.wo[self.list_win].cursorline = false end)

  -- ── Preview float ──
  if self.preview_enabled then
    self.preview_buf, self.preview_win =
      self:_create_preview_win(right_w, preview_float_row, preview_float_col, preview_content_h)
  end

  -- ── volt section on list buf (single section, starts at row 0) ──
  local layout = {
    { name = "list", lines = function(b) return self:_build_list(b) end },
  }
  volt.gen_data({ { buf = self.list_buf, ns = self.volt_ns, layout = layout, xpad = self.xpad } })
  volt.run(self.list_buf, {
    h = total_rows,
    w = left_w,
    custom_empty_lines = function()
      -- Don't reset; we laid empty lines above.
    end,
  })

  -- ── Back-compat aliases (for harnesses + WinClosed in init.lua) ──
  self.win = self.input_win
  self.buf = self.list_buf

  -- ── Initial paint of input row + sel bg ──
  pcall(function() vim.bo[self.input_buf].modifiable = true end)
  self:redraw_input()
  self:_apply_sel_bg()

  -- Project explicit presentation state after the stable Input/List
  -- container exists. Single-region modes mount Preview as an overlay page;
  -- they never need to destroy the container windows.
  if self.responsive_mode ~= "dual" then self:_reflow_presentation() end

  -- iter AP: status bar (statusline-style). Opens above (or below)
  -- the picker frame when opts.status is provided at construction.
  if type(self._status_initial) == "table" then
    self:_open_status_bar()
    self:set_status(self._status_initial)
  end
  if type(self._hints_initial) == "table" then self:_open_hint_bar() end

  self:_install_keymaps()
  self:_install_input_autocmds()
  self:_sync_presentation_context()

  -- ── Cursor & insert mode on input float (lnum 1 — single content row) ──
  local init_col = self.input_lead + #(self.prompt or "")
  pcall(api.nvim_win_set_cursor, self.input_win, { 1, init_col })
  self:_apply_presentation_focus()
  vim.schedule(function()
    if self.input_win and api.nvim_win_is_valid(self.input_win) then
      -- A synchronous handoff can already have a filter at this point.
      local line = api.nvim_buf_get_lines(self.input_buf, 0, 1, false)[1]
      if line and #line <= init_col then pcall(api.nvim_win_set_cursor, self.input_win, { 1, init_col }) end
      -- Preserve restored semantic focus after all open-time scheduled work.
      -- The historical unconditional input focus silently disagreed with
      -- snapshot.presentation.focus="preview".
      self:_apply_presentation_focus()
    end
  end)
end

-- ─── Segmented Chrome shelf (iter AO) ───────────────────────────────────────

local function border_thickness(border)
  if border == nil or border == "none" or border == "" or border == "shadow" then
    return 0
  end
  return 1  -- single / double / rounded / solid / table
end

-- iter AP/AQ/AR: status shelf geometry. Two independent floats:
--   left  — above the input/list column
--   right — above the preview column (symmetry with the right pane);
--           when preview is disabled, omitted.
-- A 1-row gap between the bar and the picker's outer frame gives a
-- detached "floating tag" feel rather than glued to the border.
local STATUS_GAP = 1

local function keycap(key)
  return tostring(key or ""):gsub("^<", ""):gsub(">$", "")
end

local function ctrl_suffix(key, hints, explicit)
  if explicit ~= nil then return tostring(explicit) end
  if hints and hints.key_style == "literal" then return tostring(key or "") end
  local suffix = tostring(key or ""):match("^<C%-(.+)>$")
  return suffix and suffix:upper() or keycap(key)
end

-- The visible segment envelope is the square, not the inner key field. Keep
-- the one-cell inset inside that envelope so GUI frontends do not turn a
-- nominally square Hint into a wide card after padding is added.
local function hint_geometry(hints)
  local rows, outer_cols = hint_segment_geometry(hints)
  local body_pad = math.max(0,
    math.floor(tonumber(hints and hints.body_padding) or 1))
  local icon_cols = math.max(3, outer_cols - body_pad * 2)
  outer_cols = icon_cols + body_pad * 2
  return rows, icon_cols, outer_cols, body_pad
end

local function hint_rail_layout(hints, expanded)
  local items = hints.items or {}
  local icon_rows, icon_cols, segment_width, body_pad = hint_geometry(hints)
  local label_width = 0
  local suffix_width = 1
  for _, item in ipairs(items) do
    label_width = math.max(label_width, strw(item.label or ""))
    suffix_width = math.max(suffix_width,
      strw(ctrl_suffix(item.key, hints, item.suffix)))
  end
  local content_width = expanded and (label_width + 1 + icon_cols) or icon_cols
  local optical_inset = body_pad + math.ceil((icon_cols - suffix_width) / 2)
  local label_inset = expanded and optical_inset or body_pad
  return {
    icon_rows = icon_rows,
    icon_cols = icon_cols,
    body_pad = body_pad,
    label_width = label_width,
    optical_inset = optical_inset,
    label_inset = label_inset,
    key_col = label_inset + (expanded and (label_width + 1) or 0),
    width = expanded and (label_inset + content_width + body_pad) or segment_width,
  }
end

-- Keep the Hint rail in the same spatial rhythm as the Picker/Preview pair.
-- This is measured in grid cells so it remains stable in terminal and GUI
-- frontends regardless of their pixel-level font metrics.
-- Shared Segmented Chrome separator. `orientation` describes the content
-- flow, so a vertical Rail receives a horizontal divider and a horizontal
-- Breadcrumb receives a vertical divider.
local function segment_divider(orientation, span)
  local glyph = orientation == "vertical" and "─" or "│"
  return { string.rep(glyph, math.max(1, span or 1)), "PickerChromeDivider" }
end

function UI:_render_hint_header(layout)
  layout = layout or hint_rail_layout(self._hints_initial or {}, false)
  if not (self.hint_header_win and api.nvim_win_is_valid(self.hint_header_win)) then
    self.hint_header_buf = api.nvim_create_buf(false, true)
    vim.bo[self.hint_header_buf].bufhidden = "wipe"
    self.hint_header_ns = api.nvim_create_namespace("picker_ui_hint_header")
    self.hint_header_win = api.nvim_open_win(self.hint_header_buf, false, {
      relative = "editor", row = 0, col = 0, width = layout.width,
      height = layout.icon_rows, style = "minimal", border = "none", focusable = false,
      zindex = (api.nvim_win_get_config(self.input_win).zindex or 50) + 1,
      noautocmd = true,
    })
    vim.wo[self.hint_header_win].winhl =
      "Normal:PickerChromeSurface,EndOfBuffer:PickerChromeSurface"
  end
  local input_pos = api.nvim_win_get_position(self.input_win)
  api.nvim_win_set_config(self.hint_header_win, {
    relative = "editor", row = input_pos[1],
    col = math.max(0,
      input_pos[2] - layout.width - hint_picker_gap(self._hints_initial)),
    width = layout.width, height = layout.icon_rows, style = "minimal",
    border = "none", focusable = false,
    zindex = (api.nvim_win_get_config(self.input_win).zindex or 50) + 1,
  })
  local lines = {}
  for _ = 1, layout.icon_rows do lines[#lines + 1] = "" end
  api.nvim_buf_set_lines(self.hint_header_buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(self.hint_header_buf, self.hint_header_ns, 0, -1)
  local middle = math.floor(layout.icon_rows / 2)
  local modifier = tostring((self._hints_initial or {}).modifier or "CTRL")
  local ctrl_col = layout.key_col
    + math.floor((layout.icon_cols - strw(modifier)) / 2)
  local left = math.max(0, ctrl_col)
  local right = math.max(0, layout.width - left - strw(modifier))
  api.nvim_buf_set_extmark(self.hint_header_buf, self.hint_header_ns, middle, 0, {
    virt_text = { { string.rep(" ", left) .. modifier .. string.rep(" ", right),
      "PickerHintModifier" } },
    virt_text_pos = "overlay",
  })
end

function UI:_render_hint_rail(expanded)
  local hints, items = self._hints_initial or {}, self._hints_initial.items or {}
  local layout = hint_rail_layout(hints, expanded == true)
  local icon_rows, icon_cols, body_pad = layout.icon_rows, layout.icon_cols, layout.body_pad
  local label_width, label_inset = layout.label_width, layout.label_inset
  local width = layout.width
  if not (self.hint_win and api.nvim_win_is_valid(self.hint_win)) then
    self.hint_buf = api.nvim_create_buf(false, true)
    vim.bo[self.hint_buf].bufhidden = "wipe"
    self.hint_ns = api.nvim_create_namespace("picker_ui_hints")
    self.hint_win = api.nvim_open_win(self.hint_buf, false, {
      relative = "editor", row = 0, col = 0, width = width, height = 1,
      style = "minimal", border = "none", focusable = false,
      zindex = (api.nvim_win_get_config(self.input_win).zindex or 50) + 1,
      noautocmd = true,
    })
    vim.wo[self.hint_win].winhl = "Normal:PickerChromeSurface,EndOfBuffer:PickerChromeSurface"
    vim.wo[self.hint_win].winblend = 0
  end
  local input_pos = api.nvim_win_get_position(self.input_win)
  -- An editor has no list. Anchor its rail to the same grid as a picker.
  local row = self.list_win and api.nvim_win_get_position(self.list_win)[1] or input_pos[1] + 4
  local content = self.list_win and api.nvim_win_get_height(self.list_win) or self.list_content_h
  local height = math.max(1, content + body_pad * 2)
  api.nvim_win_set_config(self.hint_win, {
    relative = "editor", row = row,
    col = math.max(0,
      input_pos[2] - width - hint_picker_gap(self._hints_initial)),
    width = width, height = height, style = "minimal",
    border = "none", focusable = false,
    zindex = (api.nvim_win_get_config(self.input_win).zindex or 50) + 1,
  })
  local lines = {}
  for _ = 1, height do lines[#lines + 1] = "" end
  api.nvim_buf_set_lines(self.hint_buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(self.hint_buf, self.hint_ns, 0, -1)
  for index, item in ipairs(items) do
    local label = item.label or ""
    local chunks, first_row = {}, body_pad + (index - 1) * icon_rows
    if first_row + icon_rows > height - body_pad then break end
    -- The fixed-width label field expands left. Its text starts at the same
    -- inset on every row while the key column keeps its screen position.
    local key_hl = "PickerHintKey"
    local middle = math.floor(icon_rows / 2)
    if expanded then
      chunks[#chunks + 1] = { label .. string.rep(" ", label_width - strw(label)) .. " ",
        "PickerHintLabel" }
    end
    local suffix = ctrl_suffix(item.key, hints, item.suffix)
    local remaining = math.max(0, icon_cols - strw(suffix))
    chunks[#chunks + 1] = { string.rep(" ", math.floor(remaining / 2)) .. suffix
      .. string.rep(" ", math.ceil(remaining / 2)), key_hl }
    api.nvim_buf_set_extmark(self.hint_buf, self.hint_ns, first_row + middle, 0, {
      virt_text = chunks, virt_text_pos = "overlay",
      virt_text_win_col = label_inset, hl_mode = "combine",
    })
    if hints.divider ~= false and index < #items then
      local divider_inset = expanded and layout.optical_inset or (body_pad + 1)
      api.nvim_buf_set_extmark(self.hint_buf, self.hint_ns,
        first_row + icon_rows - 1, 0, {
          virt_text = { segment_divider("vertical", width - divider_inset * 2) },
          virt_text_pos = "overlay", virt_text_win_col = divider_inset,
          hl_mode = "combine",
        })
      end
  end
  -- CTRL is the stable control handle for every visible state. Extend only
  -- reallocates the Body; widening the Header creates an empty, ambiguous
  -- surface because the modifier must remain above the fixed suffix column.
  self:_render_hint_header(hint_rail_layout(hints, false))
end

local function canonical_hint_state(state)
  -- Preserve the original public aliases while projecting Router's
  -- render-neutral hidden/compact/expanded vocabulary internally.
  return ({ toggle = "compact", extend = "expanded" })[state] or state
end

function UI:set_hint_state(state)
  local hints = self._hints_initial
  if not hints or hints.placement ~= "left" then return false end
  state = canonical_hint_state(state)
  if state ~= "hidden" and state ~= "compact" and state ~= "expanded" then return false end
  if state ~= "hidden" and self.input_win and api.nvim_win_is_valid(self.input_win) then
    local layout = hint_rail_layout(hints, state == "expanded")
    local input_col = api.nvim_win_get_position(self.input_win)[2]
    if input_col - layout.width - hint_picker_gap(hints) < 0 then
      -- A narrow/fullscreen grid has no real side channel. Labels collapse
      -- first; if even the compact Rail cannot fit, keep it fully hidden
      -- rather than clamping it over Query/List.
      if state == "expanded" and self.hint_state == "compact" then return false end
      self.hint_state = "hidden"
      self.hint_labels_visible = false
      self:_close_hint_body()
      self:_close_hint_header()
      return false
    end
  end
  self.hint_state = state
  self.hint_labels_visible = state == "expanded"
  if state == "hidden" then
    self:_close_hint_body()
    self:_close_hint_header()
  else
    self:_render_hint_rail(state == "expanded")
  end
  return true
end

function UI:cycle_hint_state()
  local next_state = ({ hidden = "compact", compact = "expanded", expanded = "hidden" })
    [self.hint_state or "hidden"] or "hidden"
  if self:set_hint_state(next_state) then return true end
  -- When only the compact rail fits, the next toggle must still close it.
  if next_state == "expanded" then return self:set_hint_state("hidden") end
  return false
end

-- Compatibility name retained for Router configs that already bind this
-- action. Its behavior is the complete hidden -> compact -> expanded cycle.
function UI:toggle_hint_labels()
  return self:cycle_hint_state()
end

--- Replace Hint content without changing the user's disclosure state.
--- Router uses this after presentation transitions to add/remove the P/E/N
--- affordances while hidden stays hidden and an open Rail redraws in place.
function UI:update_hints(hints)
  if type(hints) ~= "table" then return false end
  local state = self.hint_state or "hidden"
  self._hints_initial = vim.deepcopy(hints)
  if hints.placement == "left" then
    if state == "compact" or state == "expanded" then
      self:_render_hint_rail(state == "expanded")
    else
      self:_close_hint_body()
      self:_close_hint_header()
    end
    self.hint_state = state
    self.hint_labels_visible = state == "expanded"
    return true
  end

  -- Non-Rail placements have no three-state disclosure surface. Rebuild
  -- their bar while retaining the semantic state for a later return to left.
  self:_close_hint_body()
  self:_close_hint_header()
  self:_open_hint_bar()
  self.hint_state = state
  self.hint_labels_visible = state == "expanded"
  return true
end

function UI:_sync_rail()
  local hints = self._hints_initial
  if not (hints and hints.placement == "left") then return end
  if hints.items_for then
    hints.items = hints.items_for(self.responsive_mode == "dual" and self.preview_enabled,
      self.presentation.focus == "preview")
  end
  if self.hint_state ~= "hidden" and not self:set_hint_state(self.hint_state) then
    self:set_hint_state("compact")
  end
end

function UI:_open_hint_bar()
  local hints = self._hints_initial
  if hints and hints.placement == "left" and self.input_win then
    self.hint_state = hints.initial_state or "hidden"
    self.hint_labels_visible = false
    self:_sync_rail()
    return
  end
  if not hints or (hints.placement ~= "bottom" and hints.placement ~= "top")
      or not self.input_win then return end
  local input_pos = api.nvim_win_get_position(self.input_win)
  local bottom = self.list_win
  if self.preview_win and api.nvim_win_is_valid(self.preview_win) then bottom = self.preview_win end
  local bottom_pos = api.nvim_win_get_position(bottom)
  local bottom_cfg = api.nvim_win_get_config(bottom)
  -- Hint is attached to the component's bottom edge. Breadcrumb/status tags
  -- may float with breathing room; action grammar must read as one persistent
  -- chrome row, matching the Tool Drawer adapter.
  local row = bottom_pos[1] + bottom_cfg.height + border_thickness(bottom_cfg.border)
  if hints.placement == "top" then row = math.max(0, input_pos[1] - 2) end
  row = math.min(math.max(0, row), math.max(0, vim.o.lines - 2))
  self.hint_buf = api.nvim_create_buf(false, true)
  vim.bo[self.hint_buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(self.hint_buf, 0, -1, false, { "" })
  self.hint_ns = api.nvim_create_namespace("picker_ui_hints")
  local function build(items)
    local chunks, width = {}, 0
    for index, item in ipairs(items) do
      if index > 1 then chunks[#chunks + 1], width = { " " }, width + 1 end
      local hl = item.emphasis == "focus" and "PickerHintFocus" or "PickerHintKey"
      local text = " " .. keycap(item.key) .. " "
      chunks[#chunks + 1], width = { text, hl }, width + strw(text)
      if hints.mode ~= "compact" and item.label then
        text = " " .. item.label
        chunks[#chunks + 1], width = { text, "PickerHintLabel" }, width + strw(text)
      end
    end
    return chunks, width
  end
  local items = vim.deepcopy(hints.items or {})
  local chunks, hint_width = build(items)
  while hint_width > self.total_width and #items > 1 do
    table.remove(items)
    chunks, hint_width = build(items)
  end
  hint_width = math.min(self.total_width, math.max(1, hint_width))
  self.hint_win = api.nvim_open_win(self.hint_buf, false, {
    relative = "editor", row = row, col = input_pos[2], width = hint_width,
    height = 1, style = "minimal", border = "none", focusable = false,
    zindex = (api.nvim_win_get_config(self.input_win).zindex or 50) + 1,
    noautocmd = true,
  })
  vim.wo[self.hint_win].winhl = "Normal:PickerHintCanvas,EndOfBuffer:PickerHintCanvas"
  vim.wo[self.hint_win].winblend = 0
  api.nvim_buf_set_extmark(self.hint_buf, self.hint_ns, 0, 0, {
    virt_text = chunks, virt_text_pos = "overlay", hl_mode = "combine",
  })
end

function UI:_close_hint_body()
  if self.hint_win and api.nvim_win_is_valid(self.hint_win) then
    pcall(api.nvim_win_close, self.hint_win, true)
  end
  if self.hint_buf and api.nvim_buf_is_valid(self.hint_buf) then
    pcall(api.nvim_buf_delete, self.hint_buf, { force = true })
  end
  self.hint_win, self.hint_buf, self.hint_ns = nil, nil, nil
end

function UI:_close_hint_header()
  if self.hint_header_win and api.nvim_win_is_valid(self.hint_header_win) then
    pcall(api.nvim_win_close, self.hint_header_win, true)
  end
  if self.hint_header_buf and api.nvim_buf_is_valid(self.hint_header_buf) then
    pcall(api.nvim_buf_delete, self.hint_header_buf, { force = true })
  end
  self.hint_header_win, self.hint_header_buf, self.hint_header_ns = nil, nil, nil
end

function UI:_close_hint_bar()
  self:_close_hint_header()
  self:_close_hint_body()
  self.hint_state = "hidden"
  self.hint_labels_visible = false
end

function UI:_resize_status()
  self.status_rows = status_rows(self._status_current or self._status_initial, self._hints_initial)
  self.height, self.list_content_h = picker_height(
    self.preferred_height, self.presentation.form, self.row_height, self.status_rows)
  self.visible_count = math.max(1, math.floor(self.list_content_h / self.row_height))
  self:_recompute_top()
end

local function status_row(self)
  if not (self.input_win and api.nvim_win_is_valid(self.input_win)) then return nil end
  local in_pos = api.nvim_win_get_position(self.input_win)
  local pos    = self.status_position or "top"
  if pos == "bottom" then
    local bottom_win  = self.preview_win or self.list_win or self.input_win
    if not (bottom_win and api.nvim_win_is_valid(bottom_win)) then return nil end
    local cfg = api.nvim_win_get_config(bottom_win)
    local p   = api.nvim_win_get_position(bottom_win)
    local row = p[1] + cfg.height + border_thickness(cfg.border) + STATUS_GAP
    if row >= vim.o.lines then row = math.max(0, vim.o.lines - 1) end
    return row
  end
  return math.max(in_pos[1] - self.status_rows - STATUS_GAP, 0)
end

local function side_geometry(self, side)
  local row = status_row(self)
  if not row then return nil end
  local target
  if side == "right" and self.preview_win and api.nvim_win_is_valid(self.preview_win) then
    target = self.preview_win
  else
    target = self.input_win
  end
  if not (target and api.nvim_win_is_valid(target)) then return nil end
  local cfg = api.nvim_win_get_config(target)
  local pos = api.nvim_win_get_position(target)
  local pad = border_thickness(cfg.border) * 2
  return { row = row, col = pos[2], width = has_heading(self) and self.total_width or cfg.width + pad }
end

local function open_side_win(self, side)
  local g = side_geometry(self, side)
  if not g then return nil, nil, nil end
  local buf = api.nvim_create_buf(false, true)
  local rows = self.status_rows
  local lines = {}
  for _ = 1, rows do lines[#lines + 1] = "" end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden = "wipe"
  local ns = api.nvim_create_namespace("picker_ui_status_" .. side)
  local in_cfg = api.nvim_win_get_config(self.input_win)
  local ok, win = pcall(api.nvim_open_win, buf, false, {
    relative  = "editor",
    row       = g.row,
    col       = g.col,
    width     = g.width,
    height    = rows,
    style     = "minimal",
    border    = "none",
    focusable = false,
    zindex    = (in_cfg.zindex or 50) + 1,
    noautocmd = true,
  })
  if not ok then
    pcall(api.nvim_buf_delete, buf, { force = true })
    return nil, nil, nil
  end
  pcall(function()
    vim.wo[win].winhl = "Normal:PickerChromeSurface,EndOfBuffer:PickerChromeSurface"
  end)
  return win, buf, ns
end

function UI:_open_status_bar()
  if not (self.input_win and api.nvim_win_is_valid(self.input_win)) then return end
  if self.status_left_win and api.nvim_win_is_valid(self.status_left_win) then return end
  if self.status_rows == 0 then self.status_rows = status_rows({}, self._hints_initial) end
  self.status_left_win,  self.status_left_buf,  self.status_left_ns  = open_side_win(self, "left")
  if not has_heading(self) and self.preview_enabled and self.responsive_mode == "dual" then
    self.status_right_win, self.status_right_buf, self.status_right_ns = open_side_win(self, "right")
  end
end

function UI:_close_status_bar()
  self._heading_overflow = nil
  for _, side in ipairs({ "left", "right" }) do
    local w = self["status_" .. side .. "_win"]
    local b = self["status_" .. side .. "_buf"]
    if w and api.nvim_win_is_valid(w) then pcall(api.nvim_win_close, w, true) end
    if b and api.nvim_buf_is_valid(b) then pcall(api.nvim_buf_delete, b, { force = true }) end
    self["status_" .. side .. "_win"] = nil
    self["status_" .. side .. "_buf"] = nil
    self["status_" .. side .. "_ns"]  = nil
  end
end

-- iter BR: a segment's source family → the icon's semantic hue group.
-- Colour rides the glyph only (label stays neutral). The `kind` token is set
-- by router.footer.crumb_kind; unknown / nil falls back to the nav family.
local KIND_ICON_HL = {
  search     = "PickerChipSearch",
  git        = "PickerChipGit",
  lsp        = "PickerChipLsp",
  diagnostic = "PickerChipDiag",
  nav        = "PickerChipNav",
  alt        = "PickerChipAlt",
}
local function icon_hl_for(kind)
  return KIND_ICON_HL[kind or ""] or "PickerChipNav"
end

-- Render an ordered list of content segments on one continuous shelf.
-- Segments use horizontal padding and inset vertical dividers; the window's
-- PickerChromeSurface supplies the only background. Icon glyphs may carry a
-- semantic hue, while labels and current/dim emphasis remain fg-only.
-- align ∈ "left" (default) | "right". Overflow drops the oldest left segment.
local function render_pills(
    buf, ns, win, pills, hl_group, align, emphasis, cell_aspect, content_pad,
    width_override, priority)
  if not (buf and api.nvim_buf_is_valid(buf)) then return 0 end
  pcall(api.nvim_buf_clear_namespace, buf, ns, 0, -1)
  if not pills or #pills == 0 then return 0 end

  local cfg = win and api.nvim_win_get_config(win) or {}
  local width = math.max(0, math.min(cfg.width or 0, width_override or math.huge))
  if width == 0 then return 0 end
  local rows = cfg.height or 1
  local PAD = rows > 1
      and math.max(2, math.floor(((rows - 1) / 2) * (cell_aspect or 2) + 0.5)) or 2
  -- The first left-aligned segment shares the query field's fixed prefix
  -- column. Later segments keep the compact optical padding derived from
  -- the frontend cell aspect; otherwise a long breadcrumb loses a segment.
  local function left_pad(index)
    if align ~= "right" and index == 1 and content_pad then return content_pad end
    return PAD
  end
  -- Normalize to { icon, text, kind } records.
  local items = {}
  for _, p in ipairs(pills) do
    local icon, text, kind = "", "", nil
    if type(p) == "string" then
      text = p
    elseif type(p) == "table" then
      icon = (p.icon and p.icon ~= "") and p.icon or ""
      local parts = {}
      if p.label and p.label ~= "" then parts[#parts + 1] = p.label end
      if p.value and p.value ~= "" then parts[#parts + 1] = p.value end
      text = table.concat(parts, " ")
      kind = p.kind
    end
    if icon ~= "" or text ~= "" then
      items[#items + 1] = {
        icon = icon, text = text, kind = kind, emphasis = p.emphasis, truncate = p.truncate,
      }
    end
  end
  if #items == 0 then return 0 end
  local function right_pad(index)
    if align ~= "right" and index == #items and content_pad and content_pad > PAD then
      return math.max(0, PAD - (content_pad - PAD))
    end
    return PAD
  end

  local function pill_w(it, index)
    return left_pad(index)
      + strw(it.icon) + (it.icon ~= "" and 1 or 0)
      + strw(it.text) + right_pad(index)
  end
  local function total_width()
    local total = 0
    for i, it in ipairs(items) do
      total = total + pill_w(it, i)
      if i > 1 then total = total + 3 end
    end
    return total
  end

  -- Total content width = segments + inset vertical dividers (` │ `).
  local content_w = total_width()

  -- Overflow: drop pills from the LEFT (oldest crumb) until we fit, or
  -- ellipsize the single remaining one's text.
  while content_w > width and #items > 1 do
    table.remove(items, 1)
    content_w = total_width()
  end
  if content_w > width and #items == 1 then
    local it = items[1]
    local budget = width - left_pad(1)
      - strw(it.icon) - (it.icon ~= "" and 1 or 0) - right_pad(1) - 1
    if budget < 2 then
      return 0  -- nothing sensible fits
    end
    it.text = truncate_path(it.text, budget + 1, it.truncate or "head")
    content_w = pill_w(it, 1)
  end

  local active = emphasis and #items or nil  -- last pill is "current"
  local lead = (align == "right") and math.max(0, (cfg.width or width) - content_w) or 0
  local function surface_hl(index, item)
    local is_active = (active == nil) or (index == active)
    return item.emphasis == "focus" and "PickerHintFocus"
      or (is_active and hl_group or "PickerStatusDim")
  end
  local chunks = {}
  if lead > 0 then chunks[#chunks + 1] = { string.rep(" ", lead) } end
  for i, it in ipairs(items) do
    if i > 1 then
      chunks[#chunks + 1] = { " " }
      chunks[#chunks + 1] = segment_divider("horizontal", 1)
      chunks[#chunks + 1] = { " " }
    end
    local pill_hl = surface_hl(i, it)
    chunks[#chunks + 1] = { string.rep(" ", left_pad(i)), pill_hl }
    if it.icon ~= "" then
      -- icon hue layered UNDER the pill bg group: pill_hl provides the
      -- surface (or none, when dim), icon hl overrides the fg.
      chunks[#chunks + 1] = { it.icon, { pill_hl, icon_hl_for(it.kind) } }
      chunks[#chunks + 1] = { " ", pill_hl }
    end
    if it.text ~= "" then chunks[#chunks + 1] = { it.text, pill_hl } end
    chunks[#chunks + 1] = { string.rep(" ", right_pad(i)), pill_hl }
  end
  pcall(api.nvim_buf_set_extmark, buf, ns, math.floor((rows - 1) / 2), 0, {
    virt_text     = chunks,
    virt_text_pos = "overlay",
    hl_mode       = "combine",
    priority      = priority or 100,
  })
  return content_w
end

local function as_list(side)
  if side == nil or side == "" then return {} end
  if type(side) == "string" then return { side } end
  if type(side) == "table" then
    if side.icon or side.label or side.value then return { side } end  -- single chip dict
    return side                                                         -- already a list
  end
  return {}
end

--- Render the status bar from `{ left = ..., right = ... }`. Each side
--- accepts:
---   string                              → single pill
---   chip dict { icon, label, value, truncate } → single pill, defaults to head truncation
---   array of strings / chip dicts       → multiple pills with gaps
function UI:set_status(segments)
  segments = segments or {}
  local was_heading = has_heading(self)
  self._heading_overflow = nil
  self._status_current = vim.deepcopy(segments)
  if self.status_left_win and (was_heading ~= has_heading(self)
      or self.status_rows ~= status_rows(segments, self._hints_initial)) then
    self:_resize_status()
    return self:_reflow_presentation()
  end
  if has_heading(self) then
    local buf, ns = self.status_left_buf, self.status_left_ns
    if not (buf and api.nvim_buf_is_valid(buf)) then return end
    self._heading_overflow = heading.render(buf, ns, segments, self.total_width, self.status_rows)
    return
  end
  local aspect = self._hints_initial and tonumber(self._hints_initial.cell_aspect) or nil
  -- The shelf has no border while the query float retains an invisible,
  -- background-coloured border as optical padding. Match screen columns,
  -- not merely buffer-local columns, by including that one-cell inset.
  local query_frame_inset = border_thickness(self.border)
  render_pills(self.status_left_buf,  self.status_left_ns,  self.status_left_win,
    as_list(segments.left), "PickerStatusLeft", "left", true, aspect,
    self.input_lead + query_frame_inset)
  local right_width = self.status_right_win and api.nvim_win_is_valid(self.status_right_win)
      and api.nvim_win_get_width(self.status_right_win) or 0
  -- Keep an explicit pane label visible even with a long project path.
  local scope_limit = segments.preview_label and math.max(0, right_width - strw(segments.preview_label) - 7)
  local scope_width = render_pills(
    self.status_right_buf, self.status_right_ns, self.status_right_win,
    as_list(segments.right), "PickerStatusRight", "right", false, aspect,
    nil, scope_limit, 100)

  self.status_preview_ns = self.status_preview_ns
    or api.nvim_create_namespace("picker_ui_status_preview")
  local preview_context = {}
  if self.status_right_win and api.nvim_win_is_valid(self.status_right_win)
      and self.preview_win and api.nvim_win_is_valid(self.preview_win)
      and self.presentation.preview_visible then
    preview_context = {
      {
        value = segments.preview_label or self:_preview_identity(self:get_selected()),
        kind = "nav",
        emphasis = self.presentation.focus == "preview" and "focus" or nil,
      },
    }
  end
  local context_width = math.max(0, right_width - scope_width - (scope_width > 0 and 1 or 0))
  render_pills(
    self.status_right_buf, self.status_preview_ns, self.status_right_win,
    preview_context, "PickerPreviewHeader", "left", false, aspect,
    self.input_lead + query_frame_inset, context_width, 110)
end

function UI:_reflow_chrome()
  local function place(side, win)
    if not (win and api.nvim_win_is_valid(win)) then return end
    local g = side_geometry(self, side)
    if not g then return end
    local cfg = api.nvim_win_get_config(win)
    if cfg.height ~= self.status_rows then
      local lines = {}
      for _ = 1, self.status_rows do lines[#lines + 1] = "" end
      api.nvim_buf_set_lines(api.nvim_win_get_buf(win), 0, -1, false, lines)
    end
    api.nvim_win_set_config(win, {
      relative = "editor", row = g.row, col = g.col, width = g.width,
      height = self.status_rows, style = "minimal", border = "none", focusable = false,
      zindex = cfg.zindex, noautocmd = true,
    })
  end
  place("left", self.status_left_win)
  if not has_heading(self) and self.responsive_mode == "dual" and self.preview_enabled then
    if self.status_left_win and api.nvim_win_is_valid(self.status_left_win)
        and not (self.status_right_win and api.nvim_win_is_valid(self.status_right_win)) then
      self.status_right_win, self.status_right_buf, self.status_right_ns = open_side_win(self, "right")
    end
    place("right", self.status_right_win)
  elseif self.status_right_win or self.status_right_buf then
    if self.status_right_win and api.nvim_win_is_valid(self.status_right_win) then
      pcall(api.nvim_win_close, self.status_right_win, true)
    end
    if self.status_right_buf and api.nvim_buf_is_valid(self.status_right_buf) then
      pcall(api.nvim_buf_delete, self.status_right_buf, { force = true })
    end
    self.status_right_win, self.status_right_buf, self.status_right_ns = nil, nil, nil
  end
  if self._status_current then self:set_status(self._status_current) end
  self:_sync_rail()
end

-- Attach the normal segmented header and rail to an editor's own windows.
-- The editor retains ownership of its buffer, keymaps and preview lifetime.
function UI:sync_editor(frame, preview, geometry, focused)
  self.input_win, self.preview_win = frame, preview
  self.total_width, self.status_rows = geometry.width, geometry.rows
  self.height, self.list_content_h = geometry.height, geometry.height - 6
  self.responsive_mode = geometry.dual and "dual" or "single"
  self.preview_enabled = preview ~= nil
  self.presentation.preview_visible = self.preview_enabled
  self.presentation.focus = focused and "preview" or "list"
  if not self.status_left_win then
    self:_open_status_bar()
    self:set_status(self._status_initial)
    self:_open_hint_bar()
  else
    self:_reflow_chrome()
  end
end

function UI:close_editor()
  self:_close_hint_bar()
  self:_close_status_bar()
end

--- Fine-grained layout reconciliation for in-place picker refresh
--- (iter BL). Compares the new opts against the current UI shape and
--- only closes / reopens the windows whose shape actually changed.
--- Currently only `preview` (boolean) is reconciled; width/height/
--- preview_pct are deferred — they don't differ between the four
--- router nav twin targets that this work enables.
function UI:reconcile(opts)
  opts = opts or {}
  -- Coerce truthy non-boolean values ("fn", "item", function — all set
  -- by router.backend.translate when the node ships a custom preview fn
  -- or string variant) to plain true. Without this, want_preview = "fn"
  -- compared against self.preview_enabled = true is FALSE, and the
  -- off->on branch fires every time, leaking a new preview win on every
  -- nav transition into a custom-items node.
  local want_preview = opts.preview
  if want_preview == nil then
    want_preview = self.preview_enabled
  else
    want_preview = want_preview ~= false  -- any non-false value → enable
  end

  if want_preview == self.preview_enabled then
    return  -- nothing to do at layout level
  end

  if want_preview then
    -- off → on: create preview buf/win mirroring UI:open()'s preview branch.
    -- Recompute geometry against the live editor: right_w cached in self
    -- is 0 when the UI was constructed with preview=false, so we re-derive
    -- left_w/right_w from total_width + preview_pct using the same formula
    -- as M.new (iter S: total = left+right+6, 2-cell visible gap).
    local pct = self.preview_pct
    local budget = math.max(8, self.total_width - 6)
    local right_w = math.max(8, math.floor(budget * pct))
    local left_w  = math.max(8, budget - right_w)

    -- Anchor preview row/col against the live input window so we don't
    -- drift if the editor was resized after open().
    local in_cfg = api.nvim_win_get_config(self.input_win)
    local origin_r = in_cfg.row - 1   -- input_float_row = origin_r + 1
    local origin_c = in_cfg.col
    local preview_float_row = origin_r + 1
    local preview_float_col = origin_c + left_w + 4
    local preview_content_h = math.max(1, self.height - 2)

    self.preview_buf, self.preview_win =
      self:_create_preview_win(right_w, preview_float_row, preview_float_col, preview_content_h)

    -- Update cached geometry so callers (status bar, preview render) see
    -- the new right column width.
    self.right_w = right_w
    self.preview_width = right_w
    self.preview_enabled = true

    -- If a status bar is currently up (left side exists), restore the right
    -- pill too so set_status({right=...}) still has somewhere to render.
    -- _open_status_bar (called once at open time) creates the right side
    -- only when preview_enabled was true at the time; reconciling preview
    -- on later must do the same recovery.
    if not has_heading(self) and self.status_left_win and api.nvim_win_is_valid(self.status_left_win)
       and not (self.status_right_win and api.nvim_win_is_valid(self.status_right_win)) then
      self.status_right_win, self.status_right_buf, self.status_right_ns =
        open_side_win(self, "right")
    end
  else
    -- on → off: tear down preview win/buf and the right-side status (if any).
    if self.preview_win and api.nvim_win_is_valid(self.preview_win) then
      pcall(api.nvim_win_close, self.preview_win, true)
    end
    if self.preview_buf and api.nvim_buf_is_valid(self.preview_buf) then
      pcall(api.nvim_buf_delete, self.preview_buf, { force = true })
    end
    self.preview_win, self.preview_buf = nil, nil
    -- Clear preview render state so a future on→off→on cycle doesn't
    -- replay a stale pending render against the new buffer.
    self._preview_pending_item = nil
    self._preview_last_key     = nil
    if self.status_right_win and api.nvim_win_is_valid(self.status_right_win) then
      pcall(api.nvim_win_close, self.status_right_win, true)
    end
    if self.status_right_buf and api.nvim_buf_is_valid(self.status_right_buf) then
      pcall(api.nvim_buf_delete, self.status_right_buf, { force = true })
    end
    self.status_right_win, self.status_right_buf, self.status_right_ns = nil, nil, nil
    self.preview_enabled = false
  end
end

function UI:close()
  self._preview_pending_item = nil
  self._preview_render_pending = false
  self._preview_transition_generation = nil
  -- Invalidate pending preview completion before retiring the regions, then
  -- restore the leased cursor only after the caller is visible again.
  self._presentation_transition_generation =
    (self._presentation_transition_generation or 0) + 1
  local closing_cursor = self._presentation_transition_cursor
  self._presentation_transition_cursor = nil
  if self._focus_autocmd then
    pcall(api.nvim_del_autocmd, self._focus_autocmd)
    self._focus_autocmd = nil
  end
  if self._responsive_autocmd then
    pcall(api.nvim_del_autocmd, self._responsive_autocmd)
    self._responsive_autocmd = nil
  end

  -- Clear extmark namespaces.
  if self.input_buf and api.nvim_buf_is_valid(self.input_buf) and self.input_ns then
    pcall(api.nvim_buf_clear_namespace, self.input_buf, self.input_ns, 0, -1)
  end
  if self.list_buf and api.nvim_buf_is_valid(self.list_buf) then
    if self.sel_ns  then pcall(api.nvim_buf_clear_namespace, self.list_buf, self.sel_ns,  0, -1) end
    if self.volt_ns then pcall(api.nvim_buf_clear_namespace, self.list_buf, self.volt_ns, 0, -1) end
  end

  -- iter AP: status bar teardown first (must precede input_win close).
  self:_close_status_bar()
  self:_close_hint_bar()

  -- Close wins.
  for _, key in ipairs({ "preview_win", "list_win", "input_win" }) do
    local w = self[key]
    if w and api.nvim_win_is_valid(w) then
      pcall(api.nvim_win_close, w, true)
    end
  end

  -- Delete bufs.
  for _, key in ipairs({ "preview_buf", "list_buf", "input_buf" }) do
    local b = self[key]
    if b and api.nvim_buf_is_valid(b) then
      pcall(api.nvim_buf_delete, b, { force = true })
    end
  end

  -- iter X: deliberate reach into volt's internal per-buf state table.
  -- volt exposes no public teardown (M.close just feeds a `q` keypress),
  -- so we clear the entry directly. Type-guarded against volt API drift.
  local ok, volt_state = pcall(require, "volt.state")
  if ok and type(volt_state) == "table" and self.list_buf then
    volt_state[self.list_buf] = nil
  end

  self.input_win, self.input_buf = nil, nil
  self.list_win,  self.list_buf  = nil, nil
  self.preview_win, self.preview_buf = nil, nil
  self.win, self.buf = nil, nil
  self.volt_ns, self.sel_ns, self.input_ns, self.mark_ns = nil, nil, nil, nil
  self._preview_last_key = nil

  flush_redraw()
  if closing_cursor ~= nil then vim.o.guicursor = closing_cursor end
end

-- Exports for tests + config plumbing.
M.UI = UI
M._split_by_positions = split_by_positions
M._basename = basename
M._truncate_middle = truncate_middle
M._truncate_path = truncate_path
M._segs_from_snacks = segs_from_snacks

-- Called by picker.config.setup() after option merges. Re-runs the
-- highlight setup so config.highlight.* takes effect immediately.
function M._reapply_highlights()
  sel_variant_cache = {}
  pcall(setup_highlights)
end

-- Base46 emits User NvThemeReload instead of ColorScheme. Wait until
-- providers have refreshed both the list palette and the focus surface.
api.nvim_create_autocmd("User", {
  group = "PickerUiBlendBorders", pattern = "NvThemeReload",
  callback = function() vim.schedule(M._reapply_highlights) end,
})

return M
