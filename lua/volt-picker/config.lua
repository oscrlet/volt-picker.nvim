-- picker/config.lua — module-level defaults + user setup().
--
-- User overrides via `require("volt-picker").setup({ ... })` are deep-merged
-- into `options`. Each `picker.open(...)` call's opts further override
-- at the call site. Order: defaults < setup() < picker.open(opts).
--
-- Categories:
--   layout     window size / position / preview split
--   highlight  selection bg, match accent, rail glyph
--   input      prompt glyph
--   display    dir-style, truncate strategy

local M = {}

M.defaults = {
  navigation = {
    up = 'k', down = 'j', left = 'h', right = 'l', insert = 'i',
    control_up = '<C-k>', control_down = '<C-j>',
  },
  layout = {
    width        = nil,         -- nil → max(120, columns*0.8) capped
    height       = nil,         -- nil → max(20, usable_lines*0.8) snapped
    border       = "rounded",
    preview      = true,        -- show preview pane
    preview_pct  = 0.5,         -- right-pane fraction of horizontal budget
    row          = nil,         -- nil → centered against usable_lines
    col          = nil,         -- nil → centered against columns
  },
  highlight = {
    sel_bg       = nil,         -- nil → SnacksPickerListCursorLine / Visual
    match_accent = nil,         -- nil → base46 yellow / red / "#e6c384"
    rail_fg      = nil,         -- nil → Workbench/base46 focus accent
    rail_glyph   = "▌ ",        -- 2-cell rail string (1 glyph + 1 space)
    mark_glyph   = "▐",         -- multi-select marker, right-aligned (mirrors the cursor rail)
    mark_fg      = nil,         -- nil → base46 green / "#6cc58c"
  },
  input = {
    prompt       = " ",
    prompt_hl    = "PickerPrompt",  -- link target controlled via highlights
  },
  display = {
    dir_style    = "right",     -- "right" | "hide" | "parent"
    truncate     = "middle",    -- "middle" | "head" | "tail"
  },
  status = {
    position     = "top",       -- "top" | "bottom"
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", M.options, opts or {})
  -- Re-apply highlights if the UI module was loaded.
  local ui = package.loaded["volt-picker.ui"]
  if type(ui) == "table" and ui._reapply_highlights then
    pcall(ui._reapply_highlights)
  end
end

function M.get() return M.options end

return M
