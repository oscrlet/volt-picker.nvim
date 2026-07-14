-- iter AW harness — multi-subtree end-to-end integration.
-- Loads REAL router.nvim subtree files and drives them through
-- router_adapter, validating volt picker can back the full router
-- node shape across source / custom-items / actions / preview paths.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local adapter = require("volt-picker.router_adapter")

-- Locate router source.
local router_path
for _, p in ipairs({
  "/Users/bytedance/code/neovim/plugins/router.nvim",
  vim.fn.expand("~/.local/share/nvim/lazy/router.nvim"),
}) do
  if vim.fn.isdirectory(p) == 1 then router_path = p; break end
end
assert(router_path, "router.nvim not found")
vim.opt.rtp:prepend(router_path)
package.path = package.path .. ";" .. router_path .. "/lua/?.lua;" .. router_path .. "/lua/?/init.lua"

local function load_subtree(name)
  return dofile(router_path .. "/lua/router/tree/" .. name .. ".lua")
end

-- ── 1. files subtree: files_find_files (source = "files") ──
local files_subtree = load_subtree("files")
local node_files = files_subtree.nodes.files_find_files
check("files subtree exposes files_find_files node",
  node_files and node_files.source == "files" and type(node_files.actions) == "table")

local h_files = adapter.open(node_files, {}, { breadcrumb = "Root → Files → " })
assert(h_files, "files adapter open returned nil")
vim.wait(800, function() return #h_files.ui.matched >= 5 end, 10)
check("files node streams items via volt picker",
  #h_files.ui.matched >= 5, ("matched=%d"):format(#h_files.ui.matched))

-- breadcrumb pills include all 3 segments. iter BR: a pill now spans several
-- chunks (pad / icon / space / text / pad); the icon chunk's hl is an array
-- { surface, hue } and inactive crumbs use PickerStatusDim. Reconstruct
-- logical pills by grouping consecutive surface-bearing chunks.
local lc = api.nvim_buf_get_extmarks(h_files.ui.status_left_buf, h_files.ui.status_left_ns, 0, -1, { details = true })
local SURFACES = { PickerStatusLeft = true, PickerStatusDim = true }
local crumbs, cur = {}, nil
for _, m in ipairs(lc) do
  if m[4] and m[4].virt_text then
    for _, c in ipairs(m[4].virt_text) do
      local hl = c[2]
      if type(hl) == "table" then hl = hl[1] end
      if type(hl) == "string" and SURFACES[hl] then
        if not cur then cur = ""; crumbs[#crumbs + 1] = false end
        cur = cur .. (c[1] or "")
        crumbs[#crumbs] = cur
      else
        cur = nil
      end
    end
  end
end
check("files breadcrumb has Root / Files / Find Files (3 pills)",
  #crumbs == 3 and crumbs[3]:find("Find Files", 1, true) ~= nil,
  ("crumbs=%s"):format(vim.inspect(crumbs)))

-- action <C-y> (yank file path, after = stay) registered.
local ck = vim.fn.maparg("<C-y>", "i", false, true)
check("files node <C-y> action bound", ck and ck.callback and ck.buffer == 1)
h_files.teardown()
vim.wait(50)

-- ── 2. buffers subtree: source = "buffers" ──
-- Seed a real buffer so the source has something to enumerate.
-- Our buffers finder excludes the current buf, so open TWO files.
vim.cmd("edit " .. vim.fn.expand("~/.config/nvim/init.lua"))
vim.cmd("edit " .. vim.fn.expand("~/.config/nvim/lua/picker/init.lua"))
local node_buffers = files_subtree.nodes.files_buffers
local h_buf = adapter.open(node_buffers, {}, { breadcrumb = "Root → Files → " })
assert(h_buf)
vim.wait(400, function() return #h_buf.ui.matched >= 1 end, 10)
check("buffers node opens (>= 1 entry — current buf)",
  #h_buf.ui.matched >= 1, ("matched=%d"):format(#h_buf.ui.matched))
h_buf.teardown()
vim.wait(50)

-- ── 3. clipboard subtree: custom items + format + actions ──
vim.env.XDG_DATA_HOME = vim.fn.stdpath("data") .. "/iter_AW_clip"
vim.fn.mkdir(vim.env.XDG_DATA_HOME, "p")
local clip_subtree = load_subtree("clipboard")
local node_clip = clip_subtree.nodes.clipboard
-- Seed the ring.
vim.cmd("new")
api.nvim_buf_set_lines(0, 0, -1, false, { "foo", "bar", "baz" })
for i = 1, 3 do
  api.nvim_win_set_cursor(0, { i, 0 })
  vim.cmd("normal! yy")
end
vim.cmd("bdelete!")
local h_clip = adapter.open(node_clip, {}, { breadcrumb = "Root → " })
assert(h_clip)
vim.wait(400, function() return #h_clip.ui.matched >= 3 end, 10)
check("clipboard node items reach matcher",
  #h_clip.ui.matched >= 3, ("matched=%d"):format(#h_clip.ui.matched))
check("clipboard format hook applied (segs > 1)",
  #h_clip.ui:_build_item_row(h_clip.ui.matched[1], false) > 1)
check("clipboard preview = 'item' from picker_opts.preview = 'preview'",
  h_clip.ui.preview_src == "item")
h_clip.teardown()
vim.wait(50)

-- ── 4. recent subtree: source = "recent" ──
local node_recent = files_subtree.nodes.files_oldfiles
local h_recent = adapter.open(node_recent, {}, { breadcrumb = "Root → Files → " })
assert(h_recent)
vim.wait(400)
check("recent node opens without error",
  h_recent.ui and h_recent.ui.input_win and api.nvim_win_is_valid(h_recent.ui.input_win))
h_recent.teardown()
vim.wait(50)

-- ── 5. custom finder (Phase 2c) sanity round-trip ──
local node_custom_finder = {
  title = "Synth",
  -- mimic router shape; we provide opts.finder by going around the adapter.
  -- Adapter only knows source/items; finder is a picker-level opt.
  picker_opts = {
    format = function(it) return { { it.text, "PickerFile" } } end,
  },
}
-- Custom finder skips the adapter (adapter doesn't surface opts.finder
-- yet). We call picker.open directly to confirm wiring.
local picker = require("volt-picker")
local hf = picker.open("synth", {
  title  = "Synth",
  finder = function(_, on_batch, on_done)
    on_batch({ { text = "alpha" }, { text = "beta" } })
    on_done()
    return function() end
  end,
  format = node_custom_finder.picker_opts.format,
})
vim.wait(400, function() return #hf.ui.matched >= 2 end, 10)
check("opts.finder + picker.open round-trip (Phase 2c)",
  #hf.ui.matched == 2)
hf.teardown()

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
