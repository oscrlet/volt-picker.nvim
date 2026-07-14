-- tests/picker/manual_smoke_phase2a.lua
--
-- Manual smoke covering Phase 0 + 1 + 1.5 + 2a + 2b:
--   * custom-items + format hook (parent menu)
--   * node.source dispatch (children: files / recent / buffers)
--   * stack snapshot + on_back via back_key = <C-o>
--   * status bar: left = breadcrumb pills, right = cwd
--   * <C-]> opens action menu listing all bound actions
--
-- Run in real nvim:
--   :luafile tests/picker/manual_smoke_phase2a.lua
--
-- Visual / interaction checks:
--   1. Parent menu opens, 3 entries.
--   2. Status pills: left "[Demo Menu]" above input, right "[~/.config/nvim]"
--      above preview, 1-row floating gap above the picker frame.
--   3. <CR> on "Find files" dives in → status left becomes two pills
--      "[Root] [Files]" with a transparent gap.
--   4. In a child picker, <C-]> opens an action menu listing the bound
--      actions. <CR> picks an action; it executes against the file you
--      were on, and the parent stays/refreshes/closes per `after`.
--   5. <C-o> → back to parent.
--   6. <Esc> → close everything.

local adapter = require("volt-picker.router_adapter")

local PARENT_NODE = {
  title = "Demo Menu",
  items = function()
    return {
      { id = "files",   text = "Find files",   target = "files"   },
      { id = "recent",  text = "Recent files", target = "recent"  },
      { id = "buffers", text = "Buffers",      target = "buffers" },
    }
  end,
  picker_opts = {
    format = function(it) return { { it.text, "PickerFile" } } end,
  },
}

-- Reusable file actions, exercised through the action menu.
local FILE_ACTIONS = {
  {
    key   = "<C-v>", desc = "Open in vsplit",
    run   = function(item) if item and item.file then vim.cmd.vsplit(item.file) end end,
    after = "close",
  },
  {
    key   = "<C-x>", desc = "Open in split",
    run   = function(item) if item and item.file then vim.cmd.split(item.file) end end,
    after = "close",
  },
  {
    key   = "<C-t>", desc = "Open in new tab",
    run   = function(item) if item and item.file then vim.cmd.tabedit(item.file) end end,
    after = "close",
  },
  {
    key   = "<C-y>", desc = "Yank file path",
    run   = function(item)
      if item and item.file then
        vim.fn.setreg("+", item.file)
        vim.notify("yanked: " .. item.file)
      end
    end,
    after = "stay",
  },
}

local CHILD_NODES = {
  files   = { title = "Files",   source = "files",   actions = FILE_ACTIONS },
  recent  = { title = "Recent",  source = "recent",  actions = FILE_ACTIONS },
  buffers = { title = "Buffers", source = "buffers", actions = FILE_ACTIONS },
}

local parent_snap
local open_parent
local open_child

function open_parent(snap)
  local handle
  local node = vim.tbl_extend("force", {}, PARENT_NODE)
  node.on_confirm = function(item)
    if item and item.target then
      parent_snap = handle and handle.snapshot() or nil
      vim.schedule(function() open_child(item.target) end)
    end
  end

  handle = adapter.open(node, {}, {
    breadcrumb = "",
    snapshot   = snap,
    -- status_position = "bottom",  -- uncomment to flip the bar below
  })
end

function open_child(id)
  local node = vim.tbl_extend("force", {}, CHILD_NODES[id] or {})
  adapter.open(node, {}, {
    breadcrumb      = "Root → ",
    on_back         = function(_) vim.schedule(function() open_parent(parent_snap) end) end,
    back_key        = "<C-o>",
    action_menu_key = "<C-]>",   -- iter AT: opt-in action menu
  })
end

open_parent(nil)
vim.notify(
  "[volt-picker smoke] <CR> dive in · <C-o> back · <C-]> action menu · <Esc> close.",
  vim.log.levels.INFO
)
