-- iter X harness: dir ellipsis + modified-dot chip + volt.state guard.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local ui_mod = require("volt-picker.ui")
local truncate_middle = ui_mod._truncate_middle
local strw = vim.fn.strdisplaywidth

-- 1) truncate_middle behavior
local s = string.rep("abcdef/", 30)  -- ~210 chars
local out = truncate_middle(s, 40)
check("truncate_middle inserts ellipsis",
  out:find("…", 1, true) ~= nil)
check("truncate_middle width ≤ max_w",
  strw(out) <= 40, ("got %d"):format(strw(out)))

-- short string: no truncation
local short = "lua/configs"
check("truncate_middle no-op on short", truncate_middle(short, 40) == short)

-- CJK / wide chars: codepoint-safe
local cjk = string.rep("一二三", 10)  -- each glyph width 2
local cjk_out = truncate_middle(cjk, 12)
check("truncate_middle handles CJK width budget",
  strw(cjk_out) <= 12)

-- 2) Picker rendering — open + assert no overflow on long paths.
local api = vim.api
local picker = require("volt-picker")
local handle = picker.open("custom", { items = {}, preview = false })
assert(handle)
local ui = handle.ui

local function latest_virt_text()
  local chunks = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(
      ui.list_buf, ui.volt_ns, 0, -1, { details = true })) do
    for _, vt in ipairs((m[4] or {}).virt_text or {}) do
      if type(vt) == "table" and vt[1] then
        chunks[#chunks + 1] = tostring(vt[1])
      end
    end
  end
  return table.concat(chunks)
end

local function wait_for_identity(identity)
  return vim.wait(1000, function()
    return latest_virt_text():find(identity, 1, true) ~= nil
  end, 20)
end

-- Inject a synthetic item with long dir
local long_dir = string.rep("very_long_segment_name/", 8) .. "deep"
local synth = {
  item = { text = long_dir .. "/file.lua", file = "/tmp/" .. long_dir .. "/file.lua", idx = 1 },
  score = 1000, positions = {},
}
ui:set_matched({ synth })
assert(wait_for_identity("file.lua"), "long-path render generation did not settle")
-- Walk volt virt_text extmarks for the content row, sum displayed widths,
-- assert ≤ inner_w (pane content budget).
local function row_virt_width(row)
  local total = 0
  for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.volt_ns,
        { row, 0 }, { row, -1 }, { details = true })) do
    for _, vt in ipairs((m[4] or {}).virt_text or {}) do
      if type(vt) == "table" and vt[1] then total = total + strw(tostring(vt[1])) end
    end
  end
  return total
end
local inner_w = ui:_inner_w()
-- Content row for item index 1 is buf row 1 (rel*3+1, rel=0).
local content_w = row_virt_width(1)
check("content row fits within inner_w (truncation kicked in)",
  content_w <= inner_w + 2,
  ("content_w=%d inner_w=%d"):format(content_w, inner_w))

-- And the rendered content carries the ellipsis when dir was long
local saw_ellipsis = false
for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.volt_ns, 0, -1, { details = true })) do
  for _, vt in ipairs((m[4] or {}).virt_text or {}) do
    if type(vt) == "table" and vt[1] and tostring(vt[1]):find("…", 1, true) then
      saw_ellipsis = true; break
    end
  end
  if saw_ellipsis then break end
end
check("long-dir item: ellipsis present", saw_ellipsis)

-- 3) Modified-dot chip via PickerModified extmark or rendered text.
-- Create a scratch buffer + mark modified, point item.file at its name.
local scratch_name = "/tmp/picker_x_modified_target_" .. tostring(vim.loop.hrtime())
local b = api.nvim_create_buf(true, false)
api.nvim_buf_set_name(b, scratch_name)
api.nvim_buf_set_lines(b, 0, -1, false, { "hello" })
vim.bo[b].modified = true
local synth_mod = {
  item = { text = "modified.lua", file = scratch_name, idx = 1 },
  score = 1000, positions = {},
}
ui:set_matched({ synth_mod })
assert(wait_for_identity("modified.lua"), "modified render generation did not settle")
-- volt renders via extmark virt_text — scan extmarks for ● glyph + PickerModified hl.
local found_mod = false
for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.volt_ns, 0, -1, { details = true })) do
  local d = m[4] or {}
  for _, vt in ipairs(d.virt_text or {}) do
    if type(vt) == "table" and vt[1] and tostring(vt[1]):find("●", 1, true) then
      found_mod = true; break
    end
  end
  if found_mod then break end
end
check("modified-dot ● glyph rendered for modified buffer",
  found_mod, "no ● virt_text found in volt extmarks")

-- 4) Unmodified short-dir item: NO ellipsis emitted
local synth_short = {
  item = { text = "lua/configs/options.lua", file = "/tmp/x.lua", idx = 1 },
  score = 1000, positions = {},
}
ui:set_matched({ synth_short })
assert(wait_for_identity("options.lua"), "short-path render generation did not settle")
local has_ellipsis = false
for _, m in ipairs(api.nvim_buf_get_extmarks(ui.list_buf, ui.volt_ns, 0, -1, { details = true })) do
  for _, vt in ipairs((m[4] or {}).virt_text or {}) do
    if type(vt) == "table" and vt[1] and tostring(vt[1]):find("…", 1, true) then
      has_ellipsis = true; break
    end
  end
  if has_ellipsis then break end
end
check("no ellipsis on short-dir item", not has_ellipsis)

-- cleanup synthetic buf
pcall(api.nvim_buf_delete, b, { force = true })

-- 5) close() runs cleanly (volt.state guard works regardless of availability)
local ok_close = pcall(function() handle.teardown() end)
check("teardown without error", ok_close)

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
