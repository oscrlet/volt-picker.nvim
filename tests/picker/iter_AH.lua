-- iter AH harness — picker.setup() overrides reach UI + hl groups.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")

picker.setup({
  highlight = {
    rail_glyph   = "▍ ",
    rail_fg      = "#ff8800",
    match_accent = "#ff00ff",
  },
  display = { dir_style = "hide", truncate = "tail" },
  input    = { prompt = ">> " },
  layout   = { preview_pct = 0.4 },
})

local h = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = true })
assert(h, "picker.open returned nil")
local ui = h.ui

check("ui.prompt picks up setup",        ui.prompt == ">> ")
check("ui.dir_style = 'hide'",           ui.dir_style == "hide")
check("ui.truncate_mode = 'tail'",       ui.truncate_mode == "tail")
check("ui.preview_pct = 0.4",            ui.preview_pct == 0.4)

-- hl groups updated.
local rail = api.nvim_get_hl(0, { name = "PickerSelRail", link = false })
check("PickerSelRail fg = #ff8800",
  rail.fg == tonumber("ff8800", 16),
  ("fg=%s"):format(tostring(rail.fg)))
local match_sel = api.nvim_get_hl(0, { name = "PickerMatchSel", link = false })
check("PickerMatchSel fg = #ff00ff",
  match_sel.fg == tonumber("ff00ff", 16),
  ("fg=%s"):format(tostring(match_sel.fg)))

-- rail glyph in built segs.
vim.wait(400, function() return #ui.matched >= 3 end, 20)
ui:set_selected(1)
local segs = ui:_build_item_row(ui.matched[1], true)
check("first seg uses configured rail_glyph",
  segs[1] and segs[1][1] == "▍ ",
  ("got=%q"):format(segs[1] and segs[1][1] or "nil"))

-- dir_style = hide → no dir segment.
local has_dir = false
for _, s in ipairs(segs) do
  if s[2] == "PickerDir" or s[2] == "PickerSel_PickerDir" then has_dir = true end
end
check("dir_style='hide' yields no dir segment", not has_dir)

h.teardown()
vim.wait(50)

-- Reset config so other harnesses get defaults.
picker.setup({
  highlight = { rail_glyph = "▌ ", rail_fg = nil, match_accent = nil },
  display   = { dir_style = "right", truncate = "middle" },
  input     = { prompt = "> " },
  layout    = { preview_pct = 0.5 },
})

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
