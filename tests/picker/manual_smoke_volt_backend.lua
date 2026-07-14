-- tests/picker/manual_smoke_volt_backend.lua
--
-- Enable router.nvim's volt backend AND open the router root menu.
-- Run interactively:
--
--   :luafile tests/picker/manual_smoke_volt_backend.lua
--
-- The router root menu opens via volt picker (not snacks). Pick a
-- subtree → its children open, also under volt where possible
-- (source / items / opts.finder nodes). Snacks-only nodes (custom
-- previewer fn, multi-select) silently fall back to snacks with one
-- vim.notify warning.
--
-- Keys (under volt backend):
--   <CR>          confirm
--   <Esc>         close
--   <Down>/<Up>   move
--   <C-o>         router go_back (remapped from <C-h>)
--   <C-]>         router action menu (remapped from <C-a>)
--   <C-f>/<C-b>   preview page

-- Make sure router.nvim is on rtp.
local router_path
for _, p in ipairs({
  "/Users/bytedance/code/neovim/plugins/router.nvim",
  vim.fn.expand("~/.local/share/nvim/lazy/router.nvim"),
}) do
  if vim.fn.isdirectory(p) == 1 then router_path = p; break end
end
assert(router_path, "router.nvim not found at expected paths")
vim.opt.rtp:prepend(router_path)
package.path = package.path .. ";" .. router_path .. "/lua/?.lua;" .. router_path .. "/lua/?/init.lua"

require("router").setup({
  backend = "volt",
  keys = {
    go_back     = "<C-o>",   -- <C-h> conflicts with backspace
    action_menu = "<C-]>",   -- <C-a> conflicts with i_CTRL-A
  },
  -- Skip the lazy-loaded subtree path to make first-run smoke faster.
  lazy_subtrees = false,
})

-- Register the built-in subtrees (files / clipboard / buffers / etc.).
local ok, subtrees = pcall(require, "router.subtrees")
if ok and subtrees and subtrees.register_all then
  pcall(subtrees.register_all)
end

-- Open the root menu.
require("router").open("root")

vim.notify(
  "[volt-backend smoke] router opened via volt. <CR> dive in · " ..
  "<C-o> back · <C-]> action menu · <Esc> close. " ..
  "Snacks-only nodes fall back to snacks with a one-time warning.",
  vim.log.levels.INFO
)
