-- Segmented Chrome status shelf: two windows above input and preview,
-- contiguous breadcrumb segments with inset vertical dividers.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")
local adapter = require("volt-picker.router_adapter")

-- ── 1. Two side windows open with status opts ──
local h1 = picker.open("custom", {
  title = "Status Demo",
  items = { { text = "a" }, { text = "b" } },
  status = {
    left  = { "Root", "Files" },         -- two pills
    right = "~/.config/nvim",            -- single pill
  },
})
assert(h1)
vim.wait(200)

check("left win opened",  h1.ui.status_left_win  and api.nvim_win_is_valid(h1.ui.status_left_win))
check("right win opened", h1.ui.status_right_win and api.nvim_win_is_valid(h1.ui.status_right_win))

-- Position: row matches max(input_row - 2) (1-cell gap above input border).
local in_pos     = api.nvim_win_get_position(h1.ui.input_win)
local left_row   = api.nvim_win_get_position(h1.ui.status_left_win)[1]
local left_col   = api.nvim_win_get_position(h1.ui.status_left_win)[2]
local right_row  = api.nvim_win_get_position(h1.ui.status_right_win)[1]
local right_col  = api.nvim_win_get_position(h1.ui.status_right_win)[2]
local pv_pos     = api.nvim_win_get_position(h1.ui.preview_win)
check("left row above input (floating gap)",  left_row  == math.max(in_pos[1] - 2, 0))
check("right row matches left row",            right_row == left_row)
check("left col aligned to input col",          left_col  == in_pos[2])
check("right col aligned to preview col",       right_col == pv_pos[2])

-- ── 2. Left rendering: 2 segments + shared divider ──
local function chunks_of(buf, ns)
  local marks = api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
  local out = {}
  for _, m in ipairs(marks) do
    if m[4] and m[4].virt_text then
      for _, c in ipairs(m[4].virt_text) do out[#out + 1] = c end
    end
  end
  return out
end

-- iter BR: a pill now renders as several chunks (pad / icon / space / text /
-- pad). The icon chunk's hl is an ARRAY { pill_surface, icon_hue }; pad/text
-- chunks carry the bare surface string. Pills are separated by no-hl gap
-- chunks. Reconstruct logical pills by grouping consecutive chunks whose
-- surface is one of the PickerStatus* groups, concatenating their text.
local SURFACES = {
  PickerStatusLeft = true, PickerStatusDim = true, PickerStatusRight = true,
}
local function surface_of(c)
  local hl = c[2]
  if type(hl) == "table" then hl = hl[1] end      -- icon chunk: { surface, hue }
  return (type(hl) == "string" and SURFACES[hl]) and hl or nil
end
local function pills_of(chunks)
  local pills, cur = {}, nil
  for _, c in ipairs(chunks) do
    local s = surface_of(c)
    if s then
      if not cur then cur = { text = "", surface = s }; pills[#pills + 1] = cur end
      cur.text = cur.text .. (c[1] or "")
    else
      cur = nil                                    -- gap / lead spacer ends a pill
    end
  end
  return pills
end

local lc = chunks_of(h1.ui.status_left_buf, h1.ui.status_left_ns)
local lp = pills_of(lc)
local divider_count = 0
for _, c in ipairs(lc) do
  if c[2] == "PickerChromeDivider" and c[1] == "│" then
    divider_count = divider_count + 1
  end
end
check("left side renders 2 pills", #lp == 2, ("count=%d"):format(#lp))
check("left side has one vertical segment divider", divider_count == 1,
  ("count=%d"):format(divider_count))
check("left side uses continuous chrome surface",
  vim.wo[h1.ui.status_left_win].winhl:find("Normal:PickerChromeSurface", 1, true) ~= nil)

-- chip D: the LAST (current) crumb is emphasised (PickerStatusLeft surface),
-- earlier crumbs recede to PickerStatusDim.
check("left pill 1 contains 'Root'",  lp[1] and lp[1].text:find("Root", 1, true) ~= nil)
check("left pill 2 contains 'Files'", lp[2] and lp[2].text:find("Files", 1, true) ~= nil)
check("current (last) crumb emphasised", lp[2] and lp[2].surface == "PickerStatusLeft",
  lp[2] and lp[2].surface or "nil")
check("earlier crumb dimmed", lp[1] and lp[1].surface == "PickerStatusDim",
  lp[1] and lp[1].surface or "nil")

-- ── 3. Right rendering: single pill, right-aligned ──
local rc = chunks_of(h1.ui.status_right_buf, h1.ui.status_right_ns)
local rp = pills_of(rc)
local lead_chunk
for _, c in ipairs(rc) do
  if surface_of(c) == nil and (c[1] or ""):match("^ +$") then lead_chunk = c; break end
end
check("right pill rendered",       #rp == 1 and rp[1].surface == "PickerStatusRight")
check("right pill is right-aligned (leading spacer present)", lead_chunk ~= nil)
check("right pill contains cwd tail",
  rp[1] and rp[1].text:find("nvim", 1, true) ~= nil)

-- ── 4. set_status refreshes ──
h1.set_status({ left = { "A", "B", "C" }, right = "/tmp" })
vim.wait(50)
lc = chunks_of(h1.ui.status_left_buf, h1.ui.status_left_ns)
local pills = #pills_of(lc)
check("set_status updates left to 3 pills (or trimmed)",
  pills >= 1 and pills <= 3,
  ("count=%d"):format(pills))

-- ── 5. teardown closes both windows ──
local lw, lb, rw, rb = h1.ui.status_left_win, h1.ui.status_left_buf,
                       h1.ui.status_right_win, h1.ui.status_right_buf
h1.teardown()
vim.wait(50)
check("teardown closes left win",  not api.nvim_win_is_valid(lw))
check("teardown deletes left buf", not api.nvim_buf_is_valid(lb))
check("teardown closes right win", not api.nvim_win_is_valid(rw))
check("teardown deletes right buf", not api.nvim_buf_is_valid(rb))

-- ── 6. No preview → right side omitted gracefully ──
local h2 = picker.open("custom", {
  title = "no preview",
  items = { { text = "x" } },
  preview = false,
  status = { left = "x", right = "y" },
})
vim.wait(100)
check("no preview: left win present", h2.ui.status_left_win and api.nvim_win_is_valid(h2.ui.status_left_win))
check("no preview: right win omitted", h2.ui.status_right_win == nil)
h2.teardown()
vim.wait(50)

-- ── 7. adapter splits breadcrumb into pill segments ──
local node = {
  title = "ChildNode",
  items = { { text = "z" } },
  picker_opts = {
    format = function(it) return { { it.text, "PickerFile" } } end,
  },
}
local h3 = adapter.open(node, {}, { breadcrumb = "Root → Files → " })
vim.wait(100)
lc = chunks_of(h3.ui.status_left_buf, h3.ui.status_left_ns)
local crumb_pills = pills_of(lc)
check("adapter: breadcrumb split into 3 pills",
  #crumb_pills == 3, ("count=%d"):format(#crumb_pills))
check("adapter: pill 1 'Root'",       crumb_pills[1] and crumb_pills[1].text:find("Root", 1, true) ~= nil)
check("adapter: pill 2 'Files'",      crumb_pills[2] and crumb_pills[2].text:find("Files", 1, true) ~= nil)
check("adapter: pill 3 = node.title", crumb_pills[3] and crumb_pills[3].text:find("ChildNode", 1, true) ~= nil)
local adapter_dividers = 0
for _, c in ipairs(lc) do
  if c[2] == "PickerChromeDivider" and c[1] == "│" then
    adapter_dividers = adapter_dividers + 1
  end
end
check("adapter: three breadcrumb segments use two dividers", adapter_dividers == 2,
  ("count=%d"):format(adapter_dividers))
h3.teardown()

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
