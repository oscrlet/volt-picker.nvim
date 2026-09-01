local api = vim.api
vim.o.columns = 140
vim.o.lines = 43
vim.o.laststatus = 2

-- An embedding workbench owns semantic Chrome colours. Volt may provide
-- standalone fallbacks, but opening a picker must preserve these links.
api.nvim_set_hl(0, "WorkbenchChrome", { fg = "#d3c6aa", bg = "#303630" })
api.nvim_set_hl(0, "WorkbenchChromeDivider", { fg = "#48504a" })
api.nvim_set_hl(0, "WorkbenchAccentFocus", { fg = "#a7c080" })
api.nvim_set_hl(0, "WorkbenchHintKey", { fg = "#d3c6aa" })
api.nvim_set_hl(0, "WorkbenchHintModifier", { fg = "#a7c080", bold = true })
api.nvim_set_hl(0, "WorkbenchHintLabel", { fg = "#859289" })
local picker = require("volt-picker")
picker.setup({})

local handle = assert(picker.open("custom", {
  width = 120,
  items = { { text = "alpha" } },
  status = { left = { "Router", "Files" }, right = "~" },
  hints = {
    placement = "left",
    mode = "compact",
    toggle_key = "<C-b>",
    cell_aspect = 3.70,
    icon_rows = 3,
    items = {
      { key = "<C-b>", label = "Hints", action = "toggle_labels" },
      { key = "<C-]>", label = "Actions", group = "ITEM" },
      { key = "<C-o>", label = "Back", group = "NAV" },
    },
  },
}))
vim.wait(100)

local ui = handle.ui
local focus_fg = api.nvim_get_hl(0, { name = "WorkbenchAccentFocus", link = false }).fg
local nav_fg = api.nvim_get_hl(0, { name = "PickerChipNav", link = false }).fg
local rail_fg = api.nvim_get_hl(0, { name = "PickerSelRail", link = false }).fg
assert(nav_fg == focus_fg,
  ("breadcrumb navigation icon must share the Workbench focus accent: %s ~= %s")
    :format(tostring(nav_fg), tostring(focus_fg)))
assert(rail_fg == focus_fg,
  ("selected-row rail must share the Workbench focus accent: %s ~= %s")
    :format(tostring(rail_fg), tostring(focus_fg)))
assert(api.nvim_get_hl(0, { name = "PickerChromeSurface" }).link == "WorkbenchChrome",
  "Volt must preserve the embedding Workbench Chrome surface")
assert(api.nvim_get_hl(0, { name = "PickerChromeDivider" }).link == "WorkbenchChromeDivider",
  "Volt must preserve the embedding Workbench divider token")
assert(ui.hint_win == nil and ui.hint_header_win == nil,
  "hidden must be the default state: neither CTRL nor Hint Body exists")
assert(api.nvim_win_get_height(ui.status_left_win) == 3,
  "breadcrumb shelf must use the same three-row physical rhythm")
assert(vim.wo[ui.status_left_win].winhl:find("Normal:PickerChromeSurface", 1, true),
  "breadcrumb must use the same continuous chrome surface as Hint")
local breadcrumb_marks = api.nvim_buf_get_extmarks(
  ui.status_left_buf, ui.status_left_ns, 0, -1, { details = true })
local vertical_dividers = 0
for _, mark in ipairs(breadcrumb_marks) do for _, chunk in ipairs(mark[4].virt_text or {}) do
  if chunk[2] == "PickerChromeDivider" and chunk[1] == "│" then
    vertical_dividers = vertical_dividers + 1
  end
end end
assert(vertical_dividers == 1,
  "two contiguous breadcrumb segments must have one inset vertical divider")
local envelope_bottom_win = ui.preview_win or ui.list_win
local envelope_bottom_pos = api.nvim_win_get_position(envelope_bottom_win)
local envelope_bottom_cfg = api.nvim_win_get_config(envelope_bottom_win)
local usable_lines = vim.o.lines - math.max(1, vim.o.cmdheight) - 1
local top_gap = api.nvim_win_get_position(ui.status_left_win)[1]
local bottom_gap = usable_lines
  - (envelope_bottom_pos[1] + envelope_bottom_cfg.height + 2)
assert(math.abs(top_gap - bottom_gap) <= 1,
  "breadcrumb and picker body must be centered as one balanced visual envelope")

-- hidden -> toggle: reveal the compact suffix-only Rail.
local focused_before = api.nvim_get_current_win()
assert(ui:toggle_hint_labels())
assert(api.nvim_get_current_win() == focused_before, "Hint transition must not steal picker focus")
assert(ui.hint_win and api.nvim_win_is_valid(ui.hint_win)
    and ui.hint_header_win and api.nvim_win_is_valid(ui.hint_header_win),
  "toggle state must reveal CTRL and the compact Hint Body")
local collapsed_width = api.nvim_win_get_width(ui.hint_win)
assert(collapsed_width == 12 and api.nvim_win_get_width(ui.hint_header_win) == collapsed_width,
  "toggle state must keep CTRL and Body on the same square width")
local list_cfg = api.nvim_win_get_config(ui.list_win)
assert(api.nvim_win_get_height(ui.hint_win) == list_cfg.height + 2,
  "Hint surface must be as tall as the bordered picker body")
assert(api.nvim_win_get_position(ui.hint_win)[1]
    == api.nvim_win_get_position(ui.list_win)[1],
  "Hint surface must align with the picker body")
assert(api.nvim_win_get_position(ui.hint_header_win)[1]
    == api.nvim_win_get_position(ui.input_win)[1],
  "highlighted CTRL modifier must align with the search field")
local collapsed_pos = api.nvim_win_get_position(ui.hint_win)
local header_pos = api.nvim_win_get_position(ui.hint_header_win)
assert(header_pos[2] == collapsed_pos[2],
  "toggle CTRL and Body must share one aligned Chrome column")
local collapsed_right = collapsed_pos[2] + collapsed_width
local input_pos = api.nvim_win_get_position(ui.input_win)
assert(collapsed_right < input_pos[2],
  "compact Rail must float outside the picker left edge")
local input_cfg = api.nvim_win_get_config(ui.input_win)
local preview_pos = api.nvim_win_get_position(ui.preview_win)
local picker_preview_gap = preview_pos[2] - (input_pos[2] + input_cfg.width + 2)
local hint_picker_gap = input_pos[2] - collapsed_right
assert(hint_picker_gap == picker_preview_gap,
  ("Hint-Picker gap must equal Picker-Preview gap: %d ~= %d")
    :format(hint_picker_gap, picker_preview_gap))
assert(vim.wo[ui.hint_header_win].winhl:find("Normal:PickerChromeSurface", 1, true),
  "CTRL must sit on the shared chrome surface")
assert(vim.wo[ui.hint_win].winblend == 0, "Hint Bar must be a stable tonal surface")
local measured_cell_w, measured_cell_h = 3434 / 202, 1827 / 29
local square_w = collapsed_width * measured_cell_w
local square_h = 3 * measured_cell_h
assert(math.abs(square_w - square_h) / math.max(square_w, square_h) < 0.10,
  "toggle segments must be physically square")
local header_marks = api.nvim_buf_get_extmarks(
  ui.hint_header_buf, ui.hint_header_ns, 0, -1, { details = true })
local modifier = false
for _, mark in ipairs(header_marks) do for _, chunk in ipairs(mark[4].virt_text or {}) do
  if chunk[1]:find("CTRL", 1, true) and chunk[2] == "PickerHintModifier" then modifier = true end
end end
assert(modifier, "CTRL must be the Rail's only accent modifier")
local marks = api.nvim_buf_get_extmarks(
  ui.hint_buf, ui.hint_ns, 0, -1, { details = true })
local compact_text, compact_dividers = "", 0
for _, mark in ipairs(marks) do for _, chunk in ipairs(mark[4].virt_text or {}) do
  compact_text = compact_text .. chunk[1]
  if chunk[2] == "PickerChromeDivider" and chunk[1]:find("─", 1, true) then
    compact_dividers = compact_dividers + 1
  end
end end
assert(compact_text:find(" B ", 1, true) and compact_text:find(" ] ", 1, true)
    and compact_text:find(" O ", 1, true),
  "toggle state must show CTRL suffixes")
assert(not compact_text:find("Hints", 1, true) and not compact_text:find("Actions", 1, true),
  "toggle state must stay compact and hide descriptions")
assert(compact_dividers == 2, "three compact Hint segments must have two inset dividers")

-- toggle -> extend: reveal descriptions by expanding only the Body left.
-- The 140-column breakpoint intentionally has room for the compact square
-- Rail but not its labels. Widening must preserve that disclosure state and
-- make the extended form available without rebuilding the picker.
vim.o.columns = 180
assert(ui:_reflow_presentation())
collapsed_pos = api.nvim_win_get_position(ui.hint_win)
header_pos = api.nvim_win_get_position(ui.hint_header_win)
collapsed_right = collapsed_pos[2] + api.nvim_win_get_width(ui.hint_win)
assert(ui:toggle_hint_labels())
assert(api.nvim_get_current_win() == focused_before, "extend transition must preserve picker focus")
assert(api.nvim_win_get_width(ui.hint_win) > collapsed_width,
  "extend state must reveal descriptions to the left")
local expanded_pos = api.nvim_win_get_position(ui.hint_win)
assert(expanded_pos[2] + api.nvim_win_get_width(ui.hint_win)
    == collapsed_right,
  "labels must expand left while the padded keycap column stays fixed")
assert(api.nvim_win_get_width(ui.hint_header_win) == collapsed_width
    and api.nvim_win_get_position(ui.hint_header_win)[2] == header_pos[2],
  "extend must keep CTRL as the original square control instead of widening it")
marks = api.nvim_buf_get_extmarks(
  ui.hint_buf, ui.hint_ns, 0, -1, { details = true })
local text, focus, dividers = "", false, 0
local labels = {}
local label_cols = {}
for _, mark in ipairs(marks) do
  assert(mark[2] > 0 and mark[2] < api.nvim_win_get_height(ui.hint_win) - 1,
    "Hint items must preserve the same top and bottom padding as the picker body")
  for _, chunk in ipairs(mark[4].virt_text or {}) do
    text = text .. chunk[1]
    if chunk[2] == "PickerHintFocus" then focus = true end
    if chunk[2] == "PickerChromeDivider" and chunk[1]:find("─", 1, true) then
      dividers = dividers + 1
    end
    if chunk[2] == "PickerHintLabel" then
      labels[#labels + 1] = chunk[1]
      label_cols[#label_cols + 1] = mark[4].virt_text_win_col
    end
  end
end
assert(text:find(" B ", 1, true) and text:find(" ] ", 1, true) and text:find(" O ", 1, true))
assert(text:find("Hints", 1, true) and text:find("Actions", 1, true)
    and text:find("Back", 1, true))
assert(not focus, "Rail keycaps must not impersonate a selected item")
assert(dividers == 2, "three contiguous Hint segments must have two inset dividers")
assert(#labels == 3 and labels[1]:match("^Hints") and labels[2]:match("^Actions")
    and labels[3]:match("^Back"),
  "expanded descriptions must share a fixed left inset and left alignment")
local expected_label_inset = 1 + math.ceil(((collapsed_width - 2) - 1) / 2)
assert(#label_cols == 3 and label_cols[1] == expected_label_inset
    and label_cols[2] == expected_label_inset and label_cols[3] == expected_label_inset,
  "description left inset must equal the suffix glyph's optical right inset")

-- extend -> hidden: remove both surfaces; the next cycle returns to compact.
local old_body_win, old_body_buf = ui.hint_win, ui.hint_buf
local old_header_win, old_header_buf = ui.hint_header_win, ui.hint_header_buf
assert(ui:toggle_hint_labels())
assert(ui.hint_win == nil and ui.hint_header_win == nil
    and not api.nvim_win_is_valid(old_body_win) and not api.nvim_buf_is_valid(old_body_buf)
    and not api.nvim_win_is_valid(old_header_win) and not api.nvim_buf_is_valid(old_header_buf),
  "hidden state must remove both CTRL and Hint Body surfaces")
assert(ui:toggle_hint_labels(), "the three-state cycle must reopen in compact toggle state")
assert(api.nvim_win_get_width(ui.hint_win) == collapsed_width
    and api.nvim_win_get_width(ui.hint_header_win) == collapsed_width,
  "hidden must cycle back to compact toggle rather than directly to extend")
local win, buf, header = ui.hint_win, ui.hint_buf, ui.hint_header_win
handle.teardown()
vim.wait(20)
assert(not api.nvim_win_is_valid(win) and not api.nvim_buf_is_valid(buf),
  "Hint Bar lifecycle must follow its picker")
assert(not api.nvim_win_is_valid(header), "CTRL modifier lifecycle must follow its picker")

local neovide = assert(picker.open("custom", {
  width = 120,
  items = { { text = "alpha" } },
  preview = false,
  status = { left = {
    { icon = vim.fn.nr2char(0xF105), label = "Router", kind = "nav" },
  } },
  hints = {
    placement = "left", cell_aspect = 3.70, icon_rows = 3,
    items = { { key = "<C-b>", label = "Hints" } },
  },
}))
vim.wait(50)
assert(neovide.ui.prompt == vim.fn.nr2char(0xF002) .. " ",
  "the query field must use a search glyph rather than the breadcrumb chevron")
assert(neovide.ui.hint_win == nil and neovide.ui.hint_header_win == nil,
  "Neovide must start in the same fully hidden state")
assert(neovide.ui:toggle_hint_labels(), "Neovide hidden must cycle to compact toggle")
assert(api.nvim_win_get_width(neovide.ui.hint_header_win) == 12,
  "an odd-width Rail must add one CTRL header column for symmetric padding")
assert(api.nvim_win_get_width(neovide.ui.hint_win) == 12,
  "Neovide compact CTRL and Body must share the parity-adjusted width")
local neo_header_pos = api.nvim_win_get_position(neovide.ui.hint_header_win)
local neo_collapsed_right = neo_header_pos[2]
  + api.nvim_win_get_width(neovide.ui.hint_header_win)
local neo_header_marks = api.nvim_buf_get_extmarks(
  neovide.ui.hint_header_buf, neovide.ui.hint_header_ns, 0, -1, { details = true })
local neo_ctrl
for _, mark in ipairs(neo_header_marks) do for _, chunk in ipairs(mark[4].virt_text or {}) do
  if chunk[1]:find("CTRL", 1, true) then neo_ctrl = chunk[1] end
end end
assert(neo_ctrl == "    CTRL    ", "CTRL must keep symmetric padding at the tall-cell ratio")
assert(neovide.ui:toggle_hint_labels())
local neo_hint_pos = api.nvim_win_get_position(neovide.ui.hint_win)
local neo_expanded_header_pos = api.nvim_win_get_position(neovide.ui.hint_header_win)
assert(api.nvim_win_get_width(neovide.ui.hint_header_win) == 12
    and neo_expanded_header_pos[2] == neo_header_pos[2],
  "Neovide extend must preserve the compact CTRL control")
assert(neo_hint_pos[2] + api.nvim_win_get_width(neovide.ui.hint_win)
    == neo_collapsed_right,
  ("Neovide extended Body must retain the compact Rail's right anchor: %d ~= %d")
    :format(neo_hint_pos[2] + api.nvim_win_get_width(neovide.ui.hint_win),
      neo_collapsed_right))

local prompt_col
for _, mark in ipairs(api.nvim_buf_get_extmarks(
    neovide.ui.input_buf, neovide.ui.input_ns, 0, -1, { details = true })) do
  if mark[4].hl_group == "PickerPrompt" then prompt_col = mark[3] end
end
local breadcrumb_icon_col
for _, mark in ipairs(api.nvim_buf_get_extmarks(
    neovide.ui.status_left_buf, neovide.ui.status_left_ns, 0, -1, { details = true })) do
  local col = mark[4].virt_text_win_col or mark[3]
  for _, chunk in ipairs(mark[4].virt_text or {}) do
    if chunk[1] == vim.fn.nr2char(0xF105) then
      breadcrumb_icon_col = col
      break
    end
    col = col + vim.fn.strdisplaywidth(chunk[1])
  end
end
local prompt_screen = vim.fn.screenpos(neovide.ui.input_win, 1, prompt_col + 1)
local breadcrumb_origin = vim.fn.screenpos(neovide.ui.status_left_win, 2, 1)
local prompt_screen_col = prompt_screen.col
local breadcrumb_screen_col = breadcrumb_origin.col + breadcrumb_icon_col
assert(prompt_screen_col == breadcrumb_screen_col,
  ("breadcrumb and query icons must share one absolute screen column: %s ~= %s")
    :format(tostring(breadcrumb_screen_col), tostring(prompt_screen_col)))
local rail_win_col
for _, mark in ipairs(api.nvim_buf_get_extmarks(
    neovide.ui.list_buf, neovide.ui.volt_ns, 0, -1, { details = true })) do
  for _, chunk in ipairs(mark[4].virt_text or {}) do
    if chunk[2] == "PickerSelRail" then
      rail_win_col = mark[4].virt_text_win_col
      break
    end
  end
  if rail_win_col then break end
end
local list_origin = vim.fn.screenpos(neovide.ui.list_win, 2, 1)
local rail_screen_col = list_origin.col + rail_win_col
assert(prompt_screen_col == rail_screen_col,
  ("breadcrumb/query icon baseline must match the Picker selection rail: %s ~= %s")
    :format(tostring(prompt_screen_col), tostring(rail_screen_col)))
neovide.teardown()

local context = assert(picker.open("custom", {
  items = { { text = "alpha" } },
  hints = { placement = "context", mode = "compact", items = {
    { key = "<C-]>", emphasis = "focus" },
  } },
  status = { left = "Files", right = {
    { label = "~", kind = "nav" },
    { label = "<C-]>", kind = "alt", emphasis = "focus" },
  } },
}))
vim.wait(50)
assert(context.ui.hint_win == nil,
  "context mode must preserve bottom padding instead of opening a Hint window")
local status_marks = api.nvim_buf_get_extmarks(
  context.ui.status_right_buf, context.ui.status_right_ns, 0, -1, { details = true })
local has_focus = false
for _, mark in ipairs(status_marks) do for _, chunk in ipairs(mark[4].virt_text or {}) do
  if chunk[1]:find("C%-]", 1) and type(chunk[2]) == "string"
      and chunk[2] == "PickerHintFocus" then has_focus = true end
end end
assert(has_focus, "context Action Menu must use Hint focus emphasis in top chrome")
context.teardown()

local configured = assert(picker.open("custom", {
  width = 100,
  items = { { text = "alpha" } },
  hints = {
    placement = "left",
    form = "rail",
    modifier = "CMD",
    gap = 3,
    icon_rows = 3,
    cell_aspect = 2,
    body_padding = 2,
    divider = false,
    items = {
      { key = "<C-b>", suffix = "B", label = "Hints" },
      { key = "<C-p>", suffix = "P", label = "Preview" },
    },
  },
}))
vim.wait(50)
assert(configured.ui:toggle_hint_labels())
local configured_header = ""
for _, mark in ipairs(api.nvim_buf_get_extmarks(
    configured.ui.hint_header_buf, configured.ui.hint_header_ns,
    0, -1, { details = true })) do
  for _, chunk in ipairs(mark[4].virt_text or {}) do configured_header = configured_header .. chunk[1] end
end
assert(configured_header:find("CMD", 1, true)
    and not configured_header:find("CTRL", 1, true),
  "the generic Rail must project a configured modifier")
local configured_hint_pos = api.nvim_win_get_position(configured.ui.hint_win)
local configured_input_pos = api.nvim_win_get_position(configured.ui.input_win)
assert(configured_input_pos[2]
    - (configured_hint_pos[2] + api.nvim_win_get_width(configured.ui.hint_win)) == 3,
  "the generic Rail must project a configured host gap")
assert(api.nvim_win_get_height(configured.ui.hint_win)
    == api.nvim_win_get_config(configured.ui.list_win).height + 4,
  "the generic Rail must project configurable Body padding")
local configured_dividers = 0
for _, mark in ipairs(api.nvim_buf_get_extmarks(
    configured.ui.hint_buf, configured.ui.hint_ns, 0, -1, { details = true })) do
  for _, chunk in ipairs(mark[4].virt_text or {}) do
    if chunk[2] == "PickerChromeDivider" then configured_dividers = configured_dividers + 1 end
  end
end
assert(configured_dividers == 0,
  "the generic Rail must allow hosts to disable segment dividers")
configured.teardown()
print("volt Hint Bar contract: ok")
