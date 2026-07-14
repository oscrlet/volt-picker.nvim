-- iter H.3 harness: preview ts ladder + signcolumn padding.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")
local handle = picker.open("files", { cwd = vim.fn.expand("~/.config/nvim"), preview = true })
assert(handle)
local ui = handle.ui

-- preview line numbers (iter T changed signcolumn → number)
local pnum = pcall(function() return vim.wo[ui.preview_win].number end) and vim.wo[ui.preview_win].number
check("preview win has number=true", pnum == true, ("number=%s"):format(tostring(pnum)))

-- Render a .lua preview directly via ui:_render_preview
-- Find a .lua item
vim.wait(800, function() return #ui.matched > 0 end, 20)
local lua_entry
for _, e in ipairs(ui.matched) do
  if e.item.file and e.item.file:match("%.lua$") then lua_entry = e; break end
end
check("found .lua item in matched", lua_entry ~= nil)

if lua_entry then
  -- Ensure file path is absolute so readfile + filetype.match both work.
  local abs = lua_entry.item.file
  if not abs:match("^/") then
    abs = vim.fn.expand("~/.config/nvim") .. "/" .. abs
  end
  -- Let any in-flight deferred set_preview drain, then clear dedup so our
  -- explicit render isn't no-op'd, then render synchronously.
  vim.wait(80)
  ui._preview_pending_item = nil
  ui._preview_last_key = nil
  ui:_render_preview({ file = abs, text = abs })
  vim.wait(50)
  -- Either treesitter attached OR syntax fell back to 'lua'
  local ft = vim.bo[ui.preview_buf].filetype
  check("preview ft = 'lua'", ft == "lua", ("ft=%s"):format(ft))
  local has_ts = false
  pcall(function()
    if vim.treesitter.highlighter and vim.treesitter.highlighter.active and
       vim.treesitter.highlighter.active[ui.preview_buf] then
      has_ts = true
    end
  end)
  pcall(function()
    local p = vim.treesitter.get_parser(ui.preview_buf, "lua")
    if p then has_ts = true end
  end)
  local syn = vim.bo[ui.preview_buf].syntax
  check("preview has ts attached OR syntax=lua",
    has_ts or syn == "lua",
    ("ts=%s syn=%s"):format(tostring(has_ts), syn))
end

handle.teardown()
io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
