-- Minimal init for running volt-picker specs standalone.
-- Usage:
--   nvim --headless -u tests/minimal_init.lua \
--     -c "lua dofile('tests/picker/<name>.lua')" -c "qa!"
--
-- Adds volt-picker + its companions (router for the cross-repo joint gate,
-- snacks for the matcher / fd-rg / git source primitives) to the runtimepath.
-- nvchad is optional — the specs' nvdash guard is pcall'd and degrades when
-- it is absent.
local function add(p)
  local x = vim.fn.expand(p)
  if vim.fn.isdirectory(x) == 1 then vim.opt.runtimepath:append(x) end
end

-- this repo (lua/volt-picker/)
local here = vim.fn.fnamemodify(vim.fn.resolve(debug.getinfo(1, "S").source:sub(2)), ":p:h:h")
vim.opt.runtimepath:append(here)

-- companions / dependencies
add("~/.local/share/nvim/lazy/volt")          -- volt UI rendering lib (require("volt"))
add("~/.local/share/nvim/lazy/snacks.nvim")   -- matcher + fd/rg/git sources
add("~/code/neovim/plugins/router.nvim")      -- cross-repo joint gate
add("~/.local/share/nvim/lazy/router.nvim")

-- make modules require()-able through any internal pcall chains
package.path = package.path
  .. ";" .. here .. "/lua/?.lua;" .. here .. "/lua/?/init.lua"

-- Apply the picker's own highlights + register its :Volt* commands so the
-- UI specs (sel-bg highlight, command registration) have what the host config
-- would normally wire. Deferred + pcall'd so a missing companion never aborts
-- the harness; a handful of deeply theme-coupled assertions (exact base46
-- colours, config-specific window width) still only hold under the full config.
pcall(function() require("snacks").setup({ picker = { enabled = true } }) end)
pcall(function() require("volt-picker").setup({}) end)
pcall(function() require("volt-picker.commands") end)
