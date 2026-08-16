-- Responsive/GUI acceptance matrix. Geometry is asserted in grid cells so
-- the same contract applies to TUI and measured Neovide cell profiles.

local api = vim.api
local UI = require("volt-picker.ui")
local pass, fail = 0, 0

local function check(name, ok, detail)
  if ok then
    pass = pass + 1
  else
    fail = fail + 1
    io.write("FAIL " .. name .. ": " .. tostring(detail) .. "\n")
  end
end

local function border_cells(border)
  return (border == nil or border == "none" or border == "" or border == "shadow")
      and 0 or 1
end

local function bounds(win)
  local pos, cfg = api.nvim_win_get_position(win), api.nvim_win_get_config(win)
  local border = border_cells(cfg.border)
  return {
    left = pos[2] - border,
    right = pos[2] + cfg.width + border,
    top = pos[1] - border,
    bottom = pos[1] + cfg.height + border,
  }
end

local function in_grid(rect)
  return rect.left >= 0 and rect.top >= 0
    and rect.right <= vim.o.columns and rect.bottom <= vim.o.lines
end

local function separated(a, b)
  return a.right <= b.left or b.right <= a.left
    or a.bottom <= b.top or b.bottom <= a.top
end

local function exercise(case)
  vim.o.columns, vim.o.lines = case.columns, 40
  local divider = case.separation == "lines"
      and { fg = "#8899aa", bg = "#223344" }
      or { fg = "#223344", bg = "#223344" }
  vim.api.nvim_set_hl(0, "PickerChromeDivider", divider)
  local applied_divider = vim.api.nvim_get_hl(0, {
    name = "PickerChromeDivider", link = false,
  })
  local ui = UI.new({
    items = {},
    preview = "item",
    status = { left = "Router", right = "/repo" },
    hints = {
      placement = "left", mode = "compact", icon_rows = 3,
      cell_aspect = case.cell_aspect,
      items = {
        { key = "<C-b>", label = "Hints" },
        { key = "<C-p>", label = "Preview" },
      },
    },
    presentation = {
      preview_available = true, preview_visible = true,
      allocation = "balanced", list_render = "full", focus = "list",
    },
  })
  ui:open()

  check(case.name .. " separation profile is active",
    case.separation == "lines" and applied_divider.fg ~= applied_divider.bg
      or case.separation == "tonal" and applied_divider.fg == applied_divider.bg,
    vim.inspect(applied_divider))

  check(case.name .. " responsive tier", ui.responsive_mode == case.mode,
    ui.responsive_mode)
  for _, key in ipairs({ "input_win", "list_win", "preview_win",
      "status_left_win", "status_right_win" }) do
    local win = ui[key]
    if win and api.nvim_win_is_valid(win) then
      check(case.name .. " " .. key .. " stays in grid", in_grid(bounds(win)),
        vim.inspect(bounds(win)))
    end
  end

  if case.mode == "dual" then
    check(case.name .. " List and Preview remain separated",
      ui.preview_win and separated(bounds(ui.list_win), bounds(ui.preview_win)),
      ui.preview_win and vim.inspect({
        list = bounds(ui.list_win), preview = bounds(ui.preview_win),
      }) or "preview missing")
    check(case.name .. " tonal/line chrome sides remain separated",
      ui.status_left_win and ui.status_right_win
        and separated(bounds(ui.status_left_win), bounds(ui.status_right_win)),
      case.separation)
  else
    check(case.name .. " list page initially omits Preview",
      not (ui.preview_win and api.nvim_win_is_valid(ui.preview_win)))
    ui:set_presentation({ focus = "preview", preview_visible = true })
    check(case.name .. " Preview page stays in grid",
      ui.preview_win and api.nvim_win_is_valid(ui.preview_win)
        and in_grid(bounds(ui.preview_win)),
      ui.preview_win and vim.inspect(bounds(ui.preview_win)) or "preview missing")
  end

  local shown = ui:toggle_hint_labels()
  if shown and ui.hint_win and api.nvim_win_is_valid(ui.hint_win) then
    check(case.name .. " Hint Body does not cover List",
      separated(bounds(ui.hint_win), bounds(ui.list_win)),
      vim.inspect({ hint = bounds(ui.hint_win), list = bounds(ui.list_win) }))
    check(case.name .. " CTRL does not cover Query",
      separated(bounds(ui.hint_header_win), bounds(ui.input_win)),
      vim.inspect({ ctrl = bounds(ui.hint_header_win), input = bounds(ui.input_win) }))
  else
    check(case.name .. " hides Hint when no side channel",
      ui.hint_win == nil and ui.hint_header_win == nil)
  end
  ui:close()
end

local widths = {
  { columns = 55, mode = "fullscreen", tier = "<60" },
  { columns = 80, mode = "single", tier = "60-89" },
  { columns = 105, mode = "dual", tier = "90-119" },
  { columns = 140, mode = "dual", tier = ">=120" },
}
local profiles = {
  { name = "TUI", cell_aspect = 2.53 },
  { name = "Neovide", cell_aspect = 2.44 },
}
for _, width in ipairs(widths) do
  for _, profile in ipairs(profiles) do
    for _, separation in ipairs({ "lines", "tonal" }) do
      exercise({
        name = table.concat({ width.tier, profile.name, separation }, "/"),
        columns = width.columns,
        mode = width.mode,
        cell_aspect = profile.cell_aspect,
        separation = separation,
      })
    end
  end
end

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then error("responsive preview matrix failed") end
