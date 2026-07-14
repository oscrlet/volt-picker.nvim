-- iter AX — router backend = "volt": renderer.show calls our adapter
-- via router.backend dispatch, not Snacks.picker.pick.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api

-- Make router require()-able.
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

local config  = require("router.config")
local backend = require("router.backend")

-- 1) Default backend is "snacks" (unchanged from upstream).
-- Hermetic: reset config to LIBRARY defaults first. `nvim --headless`
-- sources the user init.lua, whose router.setup() may opt into volt;
-- config.setup({}) merges defaults with an empty user table, so this
-- asserts the shipped default rather than the ambient editor config.
config.setup({})
check("default cfg.backend = 'snacks'", config.get().backend == "snacks")
check("default selects snacks backend", backend.pick_used_backend({}) == "snacks")

-- 2) After opt-in, simple source opts select volt.
config.setup({ backend = "volt" })
check("cfg.backend = 'volt' applied", config.get().backend == "volt")
check("source-string opts → volt backend",
  backend.pick_used_backend({ source = "files" }) == "volt")
check("items-only opts → volt backend",
  backend.pick_used_backend({ items = { { text = "x" } } }) == "volt")
check("opts.finder → volt backend",
  backend.pick_used_backend({ finder = function() end }) == "volt")

-- 3) Snacks-only features handling.
--    iter-volt-2: function previewer ACCEPTED — volt drops the custom
--    fn and uses its built-in file/item preview instead of falling back
--    entirely (better UX than dropping the whole node to snacks).
check("custom previewer fn still routes to volt (default preview)",
  backend.pick_used_backend({ preview = function() end }) == "volt")
check("multi-select falls back to snacks",
  backend.pick_used_backend({ multi = true }) == "snacks")
-- opts.confirm (as a TOP-LEVEL field, not opts.actions.confirm) is rare
-- in router's renderer; accept it as a fallback signal too if seen.
check("multi_select also falls back to snacks",
  backend.pick_used_backend({ multi_select = true }) == "snacks")

-- 4) End-to-end: dispatch a simple source-string opts table through
-- backend.pick → should return a volt handle (table with ui field).
local h = backend.pick({
  title  = "Files via volt backend",
  source = "files",
  items  = nil,
})
vim.wait(800, function() return h and h.ui and #h.ui.matched >= 5 end, 10)
check("backend.pick (source='files', volt) returns a volt handle",
  h ~= nil and h.ui ~= nil and api.nvim_win_is_valid(h.ui.input_win),
  ("h=%s"):format(tostring(h)))
check("volt-backed picker streams items",
  h and #h.ui.matched >= 5, ("matched=%d"):format(h and #h.ui.matched or -1))
if h then h.teardown() end
vim.wait(50)

-- 5) End-to-end: items-only opts.
local items = { { text = "alpha" }, { text = "bravo" } }
local h2 = backend.pick({
  title = "Items via volt",
  items = items,
  format = function(it) return { { it.text, "PickerFile" } } end,
})
vim.wait(300, function() return h2 and h2.ui and #h2.ui.matched >= 2 end, 10)
check("backend.pick (items, volt) returns handle",
  h2 ~= nil and h2.ui ~= nil)
check("items mode streams via volt backend",
  h2 and #h2.ui.matched == 2)
if h2 then h2.teardown() end

-- 6) Regression: renderer wraps node actions as `function(picker) local
-- item = picker:current() … end` — it pulls the item from the picker, not
-- the 2nd arg. The volt backend's stub picker MUST return the selected item
-- from :current(), else node actions (e.g. workspace session load) get nil
-- and crash. Mirror that exact shape end-to-end.
do
  local got = { fired = false }
  local h3 = backend.pick({
    title = "Action item via volt",
    items = { { text = "one", name = "ONE" }, { text = "two", name = "TWO" } },
    format = function(it) return { { it.text, "PickerFile" } } end,
    actions = {
      -- renderer-style handler: item comes from picker:current()
      do_load = function(picker)
        local item = picker:current()
        got.fired = true
        got.item  = item
        got.name  = item and item.name
      end,
    },
    win = { input = { keys = { ["<C-d>"] = "do_load" } } },
  })
  vim.wait(300, function() return h3 and h3.ui and #h3.ui.matched >= 1 end, 10)
  -- focus input + fire <C-d>
  if h3 and h3.ui then
    for _, w in ipairs(api.nvim_list_wins()) do
      if api.nvim_win_get_buf(w) == h3.ui.input_buf then api.nvim_set_current_win(w) end
    end
    api.nvim_feedkeys(api.nvim_replace_termcodes("<C-d>", true, false, true), "x", false)
    vim.wait(200)
  end
  check("node action fires under volt", got.fired == true, "action did not fire")
  check("picker:current() returns selected item (not nil)",
    got.item ~= nil and got.name == "ONE", ("name=%s"):format(tostring(got.name)))
  if h3 then h3.teardown() end
  vim.wait(50)
end

-- Restore default for downstream harnesses.
config.setup({ backend = "snacks" })

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
