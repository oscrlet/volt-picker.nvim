-- Regression: two reported bugs.
--  bug1: <Tab> mark on a grep/lines match must mark THAT item only, not every
--        row sharing the same item.file (mark_key must fold in item.pos).
--  bug2: the format/snacks_format render path (_wrap_segs_for_sel) must clamp
--        content width to inner_w — long lines were overflowing the right
--        padding on non-selected rows (sel rows masked it via _paint_sel_block).
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local strw = vim.fn.strdisplaywidth
local picker = require("volt-picker")
local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = true })
local ui = handle.ui
vim.wait(800, function() return #ui.matched > 3 end, 20)

-- ── bug1: per-item marking (file + pos), not per-file ─────────────────────
ui:clear_marks()
local itA = { file = "lua/x.lua", line = "first match",  pos = { 10, 0 }, positions = {} }
local itB = { file = "lua/x.lua", line = "second match", pos = { 20, 4 }, positions = {} }
local itC = { file = "lua/x.lua", line = "same line another col", pos = { 10, 8 }, positions = {} }
ui:toggle_mark(itA)
check("bug1: toggled item is marked", ui:is_marked(itA))
check("bug1: other line same file NOT marked", not ui:is_marked(itB),
  "itB (different pos, same file) leaked the mark")
check("bug1: same line different col NOT marked", not ui:is_marked(itC),
  "itC (same lnum, different col) leaked the mark")
ui:toggle_mark(itB)
check("bug1: marking second keeps first", ui:is_marked(itA) and ui:is_marked(itB))
check("bug1: get_marked returns 2 distinct", #ui:get_marked() == 2,
  ("got %d"):format(#ui:get_marked()))
-- Files without pos still key by file (unchanged behaviour).
ui:clear_marks()
local f1 = { file = "lua/a.lua" }
local f2 = { file = "lua/b.lua" }
ui:toggle_mark(f1)
check("bug1: no-pos item marks by file", ui:is_marked(f1) and not ui:is_marked(f2))
ui:clear_marks()

-- ── bug2: _wrap_segs_for_sel clamps to inner_w ────────────────────────────
local inner_w = ui:_inner_w()
local raw = { { string.rep("y", 300), "PickerFile" } }
for _, sel in ipairs({ false, true }) do
  local out = ui:_wrap_segs_for_sel(raw, sel, false)
  local w = 0
  for _, s in ipairs(out) do w = w + strw(s[1]) end
  check(("bug2: wrap clamps long line (sel=%s)"):format(tostring(sel)),
    w <= inner_w, ("total_w=%d inner_w=%d"):format(w, inner_w))
end
-- Multi-chunk raw (icon + name + long content) also clamps.
local raw2 = {
  { "󰈔 ", "PickerFile" },
  { "name.lua  ", "PickerDir" },
  { string.rep("z", 300), "PickerFile" },
}
local out2 = ui:_wrap_segs_for_sel(raw2, false, false)
local w2 = 0
for _, s in ipairs(out2) do w2 = w2 + strw(s[1]) end
check("bug2: multi-chunk wrap clamps", w2 <= inner_w,
  ("total_w=%d inner_w=%d"):format(w2, inner_w))
-- Short content is preserved intact (no over-truncation).
local rawS = { { "short text", "PickerFile" } }
local outS = ui:_wrap_segs_for_sel(rawS, false, false)
local joined = ""
for _, s in ipairs(outS) do joined = joined .. s[1] end
check("bug2: short content preserved", joined:find("short text", 1, true) ~= nil, joined)

handle.teardown()
io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
