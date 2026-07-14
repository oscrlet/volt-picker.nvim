-- iter BG — _build_item_row routes through snacks_format when enabled.
--
-- Step 2 of the format-reuse refactor: ui.lua now renders rows via snacks's
-- own formatters (tree / lsp_symbol / git_status) when opts.snacks_format is
-- set to a source name, while the hand-tuned file/grep rows stay untouched
-- when it's not. Also unit-tests the segs_from_snacks byte→segment converter.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, tostring(detail))) end
end

package.path = package.path
  .. ";" .. vim.fn.expand("~/.config/nvim/lua/?.lua")
  .. ";" .. vim.fn.expand("~/.config/nvim/lua/?/init.lua")

local UI = require("volt-picker.ui")
check("ui loads", type(UI) == "table" and UI._segs_from_snacks ~= nil, "no _segs_from_snacks export")

-- ── helpers ──
local function seg_text(segs)
  local t = {}
  for _, s in ipairs(segs) do t[#t + 1] = s[1] end
  return table.concat(t)
end
local function has_hl(segs, group)
  for _, s in ipairs(segs) do if s[2] == group then return true end end
  return false
end

-- ════════════════════════════════════════════════════════════════════════
-- segs_from_snacks converter
-- ════════════════════════════════════════════════════════════════════════
do
  local C = UI._segs_from_snacks
  -- basic positioned hl coalescing
  local segs = C("abcdef", {
    { col = 0, end_col = 3, hl_group = "A" },
    { col = 3, end_col = 6, hl_group = "B" },
  })
  check("conv: text round-trips", seg_text(segs) == "abcdef", seg_text(segs))
  check("conv: two hl runs", #segs == 2 and segs[1][2] == "A" and segs[2][2] == "B",
    vim.inspect(segs))

  -- later extmark overrides earlier (match over base)
  local segs2 = C("hello", {
    { col = 0, end_col = 5, hl_group = "Base" },
    { col = 2, end_col = 4, hl_group = "SnacksPickerMatch" },
  })
  check("conv: match overrides base", has_hl(segs2, "SnacksPickerMatch"), vim.inspect(segs2))
  check("conv: override keeps full text", seg_text(segs2) == "hello", seg_text(segs2))

  -- multibyte: tree glyph (└╴, 3 bytes each) must not be split mid-codepoint
  local glyph = "└╴"
  local segs3 = C(glyph .. "x", { { col = 0, end_col = #glyph, hl_group = "SnacksPickerTree" } })
  check("conv: multibyte intact", seg_text(segs3) == glyph .. "x", seg_text(segs3))
  for _, s in ipairs(segs3) do
    check("conv: valid utf8 segment", vim.fn.strchars(s[1]) >= 0 and not s[1]:find("\xef\xbf\xbd"), s[1])
  end

  -- virt_text extmark skipped (no hl_group/end_col) — text still emitted
  local segs4 = C("ab", { { col = 0, virt_text = { { "!", "X" } }, virt_text_pos = "right_align" } })
  check("conv: virt_text skipped, text kept", seg_text(segs4) == "ab", seg_text(segs4))

  -- empty
  check("conv: empty text → filler", seg_text(C("", {})) == " ", "no filler")
end

-- ════════════════════════════════════════════════════════════════════════
-- _build_item_row dispatch
-- ════════════════════════════════════════════════════════════════════════

-- snacks_format ENABLED → tree/lsp/git_status routed through snacks formatter
do
  local ui = UI.new({ snacks_format = "lsp_symbols", preview = false })
  ui.pattern = ""
  local root  = { text = "Root", name = "Root", kind = "Module", file = "/x.lua" }
  local child = { text = "child", name = "child", kind = "Function",
                  file = "/x.lua", parent = root, last = true, tree = true }
  local segs = ui:_build_item_row({ item = child }, false)
  local txt = seg_text(segs)
  check("tree row: indent glyph rendered", txt:find("[│├└]") ~= nil, txt)
  check("tree row: name present", txt:find("child") ~= nil, txt)
end

do
  local ui = UI.new({ snacks_format = "git_status", preview = false })
  ui.pattern = ""
  local item = { text = "M lua/x.lua", file = "lua/x.lua", status = "M " }
  local segs = ui:_build_item_row({ item = item }, false)
  check("git_status row: filename present", seg_text(segs):find("x%.lua") ~= nil, seg_text(segs))
end

-- sel row through snacks_format: rail prepended, no crash
do
  local ui = UI.new({ snacks_format = "lsp_symbols", preview = false })
  ui.pattern = ""
  local item = { text = "fn", name = "fn", kind = "Function", file = "/x.lua" }
  local segs = ui:_build_item_row({ item = item }, true)
  check("sel row: rail glyph first", segs[1] ~= nil and has_hl({ segs[1] }, "PickerSelRail"),
    vim.inspect(segs[1]))
end

-- snacks_format DISABLED → file row unaffected (regression guard)
do
  local ui = UI.new({ preview = false })  -- no snacks_format
  ui.pattern = ""
  local item = { text = "lua/picker/init.lua", file = "lua/picker/init.lua" }
  local segs = ui:_build_item_row({ item = item }, false)
  local txt = seg_text(segs)
  check("file row: still custom (basename)", txt:find("init%.lua") ~= nil, txt)
  -- the volt file row uses PickerFile / PickerDir hls, not Snacks* groups
  check("file row: no snacks hl leak", not has_hl(segs, "SnacksPickerFile"), vim.inspect(segs))
end

-- explicit self.format wins over snacks_format
do
  local ui = UI.new({ snacks_format = "lsp_symbols", preview = false,
    format = function(_) return { { "CUSTOM", "PickerFile" } } end })
  ui.pattern = ""
  local segs = ui:_build_item_row({ item = { text = "x", name = "x", kind = "Function" } }, false)
  check("self.format precedence over snacks_format", seg_text(segs):find("CUSTOM") ~= nil,
    seg_text(segs))
end

-- ── buffer-backed preview (lines source: item.buf, no item.file) ──
do
  local fb = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(fb, 0, -1, false, { "alpha", "beta", "gamma" })
  vim.bo[fb].filetype = "lua"
  local ui = UI.new({ preview = true })
  ui:open()
  ui:_render_preview({ buf = fb, text = "alpha", pos = { 1, 0 } })
  local pl = vim.api.nvim_buf_get_lines(ui.preview_buf, 0, 3, false)
  check("buf preview: reads buffer content", pl[1] == "alpha" and pl[2] == "beta", vim.inspect(pl))
  check("buf preview: inherits buffer ft", vim.bo[ui.preview_buf].filetype == "lua",
    vim.bo[ui.preview_buf].filetype)
  -- item with neither file nor valid buf → preview cleared (empty)
  ui:_render_preview({ text = "nothing" })
  local empty = vim.api.nvim_buf_get_lines(ui.preview_buf, 0, -1, false)
  check("buf preview: no file/buf → cleared", #empty == 1 and empty[1] == "", vim.inspect(empty))
  ui:close()
  pcall(vim.api.nvim_buf_delete, fb, { force = true })
end

-- ── preview_fn bridge (router dir_peek / node_peek under volt) ──
do
  local seen = {}
  -- a router-style preview fn: writes via ctx.preview:{reset,set_lines,highlight}
  local function fake_preview(ctx)
    seen.item = ctx.item
    ctx.preview:reset()
    ctx.preview:set_lines({ "DIR: " .. (ctx.item.dir or "?"), "  a.lua", "  b.lua" })
    ctx.preview:highlight({ ft = "text" })
  end
  local ui = UI.new({ preview = true, preview_fn = fake_preview })
  ui:open()
  -- directory item: no file/commit/buf — only item.dir
  ui:_render_preview({ idx = 1, text = "/tmp/x", dir = "/tmp/x" })
  local pl = vim.api.nvim_buf_get_lines(ui.preview_buf, 0, 3, false)
  check("preview_fn: invoked for dir item", seen.item ~= nil and seen.item.dir == "/tmp/x",
    vim.inspect(seen.item))
  check("preview_fn: lines written to preview buf", pl[1] == "DIR: /tmp/x" and pl[2] == "  a.lua",
    vim.inspect(pl))
  -- item with no preview hints AND no preview_fn → cleared
  local ui2 = UI.new({ preview = true })
  ui2:open()
  ui2:_render_preview({ idx = 1, text = "nada" })
  local e = vim.api.nvim_buf_get_lines(ui2.preview_buf, 0, -1, false)
  check("no preview_fn + no hints → cleared", #e == 1 and e[1] == "", vim.inspect(e))
  ui:close(); ui2:close()
end

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
