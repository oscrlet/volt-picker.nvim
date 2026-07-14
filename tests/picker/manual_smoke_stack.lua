-- tests/picker/manual_smoke_stack.lua
--
-- Live verification of Phase 1 + Phase 1.5 via router_adapter.
-- No router.nvim runtime needed. NOT run by run_all.sh — manual only.
--
--   :luafile tests/picker/manual_smoke_stack.lua
--
-- Behavior:
--   * Parent: custom-items menu (Files / Recent / Buffers)
--   * <CR>  on an item → push parent snap, open child (source node)
--   * <C-o> in child   → on_back fires, pop stack, reopen parent
--                        with parent's prior pattern + cursor restored
--   * <Esc> closes the current picker entirely (no auto-reopen)

local adapter = require("volt-picker.router_adapter")

local PARENT_NODE = {
  title = "Volt Picker Stack Demo",
  items = function()
    return {
      { id = "files",   text = "Find files",   target = "files"   },
      { id = "recent",  text = "Recent files", target = "recent"  },
      { id = "buffers", text = "Buffers",      target = "buffers" },
    }
  end,
  picker_opts = {
    format = function(it)
      return {
        { "  ", "PickerListBg" },
        { it.text, "PickerFile" },
      }
    end,
  },
}

local CHILD_NODES = {
  files   = { title = "Files",   source = "files"   },
  recent  = { title = "Recent",  source = "recent"  },
  buffers = { title = "Buffers", source = "buffers" },
}

local parent_snap          -- parent's snapshot, set when diving into a child
local open_parent          -- forward decl
local open_child           -- forward decl

function open_parent(snap)
  local parent_handle  -- captured for snapshot grab below

  local node = vim.tbl_extend("force", {}, PARENT_NODE)
  node.on_confirm = function(item)
    if item and item.target then
      -- Snapshot the parent BEFORE diving in.
      parent_snap = parent_handle and parent_handle.snapshot() or nil
      vim.schedule(function() open_child(item.target) end)
    end
  end

  parent_handle = adapter.open(node, {}, {
    breadcrumb = "",
    snapshot   = snap,
  })
end

function open_child(id)
  local node = vim.tbl_extend("force", {}, CHILD_NODES[id] or {})
  adapter.open(node, {}, {
    breadcrumb = "Root → ",
    on_back    = function(_child_snap)
      -- Discard child snap; restore parent's. <C-o> in child fires this.
      vim.schedule(function() open_parent(parent_snap) end)
    end,
    back_key   = "<C-o>",
  })
end

open_parent(nil)
print("[volt-picker-stack-demo] <CR> dives in, <C-o> back, <Esc> closes.")
