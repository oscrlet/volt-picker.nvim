-- iter BL (in-place refresh): UI:reconcile() — fine-grained preview win
-- shape diff. Verifies that when only the preview shape changes, only
-- the preview win/buf is touched; input/list windows are preserved.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then
    pass = pass + 1
    io.write(("PASS  %s\n"):format(name))
  else
    fail = fail + 1
    io.write(("FAIL  %s  -- %s\n"):format(name, detail or ""))
  end
end

-- Force a clean reload so module-level state starts from defaults.
for k, _ in pairs(package.loaded) do
  if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then
    package.loaded[k] = nil
  end
end

local ui_mod = require("volt-picker.ui")
local api = vim.api

local function make_ui(opts)
  local ui = ui_mod.new(opts or {})
  ui:open()
  return ui
end

local function safe_close(ui)
  pcall(function() ui:close() end)
end

-- Test 0: method exists
check("UI:reconcile is a function",
  type(ui_mod.UI.reconcile) == "function",
  "got " .. type(ui_mod.UI.reconcile))

-- Test 1: identical shape (preview=true → true) → no window changes
do
  local ui = make_ui({ preview = true })
  local before_input   = ui.input_win
  local before_list    = ui.list_win
  local before_preview = ui.preview_win

  ui:reconcile({ preview = true })

  check("identical shape: input_win unchanged",
    ui.input_win == before_input,
    ("before=%s after=%s"):format(tostring(before_input), tostring(ui.input_win)))
  check("identical shape: list_win unchanged",
    ui.list_win == before_list,
    ("before=%s after=%s"):format(tostring(before_list), tostring(ui.list_win)))
  check("identical shape: preview_win unchanged",
    ui.preview_win == before_preview,
    ("before=%s after=%s"):format(tostring(before_preview), tostring(ui.preview_win)))
  check("identical shape: input_win still valid",
    ui.input_win and api.nvim_win_is_valid(ui.input_win),
    "input_win invalid")
  check("identical shape: list_win still valid",
    ui.list_win and api.nvim_win_is_valid(ui.list_win),
    "list_win invalid")
  check("identical shape: preview_win still valid",
    ui.preview_win and api.nvim_win_is_valid(ui.preview_win),
    "preview_win invalid")
  check("identical shape: preview_enabled true",
    ui.preview_enabled == true,
    "got " .. tostring(ui.preview_enabled))

  safe_close(ui)
end

-- Test 2: preview true → false → preview_win destroyed, input/list kept
do
  local ui = make_ui({ preview = true })
  local before_input   = ui.input_win
  local before_list    = ui.list_win
  local before_preview = ui.preview_win

  ui:reconcile({ preview = false })

  check("on→off: input_win preserved",
    ui.input_win == before_input and api.nvim_win_is_valid(ui.input_win),
    ("before=%s after=%s valid=%s"):format(
      tostring(before_input), tostring(ui.input_win),
      tostring(ui.input_win and api.nvim_win_is_valid(ui.input_win))))
  check("on→off: list_win preserved",
    ui.list_win == before_list and api.nvim_win_is_valid(ui.list_win),
    ("before=%s after=%s valid=%s"):format(
      tostring(before_list), tostring(ui.list_win),
      tostring(ui.list_win and api.nvim_win_is_valid(ui.list_win))))
  check("on→off: previous preview_win invalid",
    before_preview and not api.nvim_win_is_valid(before_preview),
    ("before=%s valid=%s"):format(
      tostring(before_preview),
      tostring(before_preview and api.nvim_win_is_valid(before_preview))))
  check("on→off: preview_win field nil",
    ui.preview_win == nil,
    "got " .. tostring(ui.preview_win))
  check("on→off: preview_buf field nil",
    ui.preview_buf == nil,
    "got " .. tostring(ui.preview_buf))
  check("on→off: preview_enabled false",
    ui.preview_enabled == false,
    "got " .. tostring(ui.preview_enabled))

  safe_close(ui)
end

-- Test 3: preview false → true → preview_win created, input/list kept
do
  local ui = make_ui({ preview = false })
  local before_input   = ui.input_win
  local before_list    = ui.list_win
  check("baseline preview=false: preview_win nil",
    ui.preview_win == nil,
    "got " .. tostring(ui.preview_win))

  ui:reconcile({ preview = true })

  check("off→on: input_win preserved",
    ui.input_win == before_input and api.nvim_win_is_valid(ui.input_win),
    ("before=%s after=%s"):format(tostring(before_input), tostring(ui.input_win)))
  check("off→on: list_win preserved",
    ui.list_win == before_list and api.nvim_win_is_valid(ui.list_win),
    ("before=%s after=%s"):format(tostring(before_list), tostring(ui.list_win)))
  check("off→on: preview_win non-nil",
    ui.preview_win ~= nil,
    "got nil")
  check("off→on: preview_win valid",
    ui.preview_win and api.nvim_win_is_valid(ui.preview_win),
    "preview_win invalid")
  check("off→on: preview_buf valid",
    ui.preview_buf and api.nvim_buf_is_valid(ui.preview_buf),
    "preview_buf invalid")
  check("off→on: preview_enabled true",
    ui.preview_enabled == true,
    "got " .. tostring(ui.preview_enabled))

  safe_close(ui)
end

-- Test 4: off→on restores status_right pill when status bar is active
do
  local ui = ui_mod.new({ title = "t", preview = false })
  ui:open()
  ui:_open_status_bar()
  ui:set_status({ left = "hello", right = "world" })
  -- preview=false so status_right is nil
  check("precondition: status_right nil with preview=false",
    ui.status_right_win == nil,
    "got " .. tostring(ui.status_right_win))

  ui:reconcile({ preview = true })

  check("off→on reopens status_right when left is up",
    ui.status_right_win ~= nil and api.nvim_win_is_valid(ui.status_right_win),
    ("win=%s valid=%s"):format(
      tostring(ui.status_right_win),
      tostring(ui.status_right_win and api.nvim_win_is_valid(ui.status_right_win))))
  check("off→on reopens status_right buf",
    ui.status_right_buf ~= nil and api.nvim_buf_is_valid(ui.status_right_buf),
    ("buf=%s valid=%s"):format(
      tostring(ui.status_right_buf),
      tostring(ui.status_right_buf and api.nvim_buf_is_valid(ui.status_right_buf))))

  safe_close(ui)
end

-- ─── Task 3: UI:update_keymaps — re-installable input-buf keymaps ─────────────

-- Helper: fire a key on the input buf. feedkeys is unreliable in headless for
-- some test orderings, so we prefer invoking the keymap callback directly via
-- nvim_buf_get_keymap (which is what the binding installs anyway). Neovim
-- normalizes lhs case in storage (`<C-x>` → `<C-X>`), so we lowercase for
-- comparison.
local function find_keymap(buf, mode, lhs)
  local want = lhs:lower()
  for _, m in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
    if (m.lhs or ""):lower() == want then return m end
  end
  return nil
end

local function fire_key(buf, lhs)
  local m = find_keymap(buf, "n", lhs) or find_keymap(buf, "i", lhs)
  if m and m.callback then m.callback(); return true end
  return false
end

-- Test U0: method exists
check("UI:update_keymaps is a function",
  type(ui_mod.UI.update_keymaps) == "function",
  "got " .. type(ui_mod.UI.update_keymaps))

-- Test U1: replace fn — old callback NOT fired, new callback IS fired.
do
  local ui = make_ui({ preview = false })
  local called_old, called_new = 0, 0
  local fn_old = function() called_old = called_old + 1 end
  local fn_new = function() called_new = called_new + 1 end

  ui:update_keymaps({ ["<C-x>"] = fn_old })
  ui:update_keymaps({ ["<C-x>"] = fn_new })

  local fired = fire_key(ui.input_buf, "<C-x>")
  check("U1: <C-x> mapping resolvable after replace",
    fired, "no <C-x> keymap found on input_buf")
  check("U1: fn_new fired exactly once",
    called_new == 1, ("got %d"):format(called_new))
  check("U1: fn_old NOT fired",
    called_old == 0, ("got %d"):format(called_old))

  safe_close(ui)
end

-- Test U2: empty spec unbinds previously-installed key.
do
  local ui = make_ui({ preview = false })
  local called = 0
  local fn = function() called = called + 1 end

  ui:update_keymaps({ ["<C-x>"] = fn })
  ui:update_keymaps({})

  -- After empty update, the key must be gone entirely.
  check("U2: <C-x> unbound in normal mode after empty update",
    find_keymap(ui.input_buf, "n", "<C-x>") == nil, "still present in normal mode")
  check("U2: <C-x> unbound in insert mode after empty update",
    find_keymap(ui.input_buf, "i", "<C-x>") == nil, "still present in insert mode")
  check("U2: fn never fired",
    called == 0, ("got %d"):format(called))

  safe_close(ui)
end

-- Test U3: router-shaped spec { fn, mode = ..., desc = ... } is honored.
do
  local ui = make_ui({ preview = false })
  local called = 0
  local fn = function() called = called + 1 end

  ui:update_keymaps({ ["<C-y>"] = { fn, mode = "n", desc = "yank" } })

  local found = find_keymap(ui.input_buf, "n", "<C-y>")
  check("U3: router-shaped spec binds in normal mode",
    found ~= nil, "no <C-y> in normal mode")
  if found and found.callback then found.callback() end
  check("U3: router-shaped fn fired",
    called == 1, ("got %d"):format(called))

  safe_close(ui)
end

-- ─── Task 4: UI:set_title + UI:set_format — content swap helpers ────────────

-- Test ST0: methods exist
check("UI:set_title is a function",
  type(ui_mod.UI.set_title) == "function",
  "got " .. type(ui_mod.UI.set_title))
check("UI:set_format is a function",
  type(ui_mod.UI.set_format) == "function",
  "got " .. type(ui_mod.UI.set_format))

-- Test ST1: set_title updates self.title field.
-- NOTE on the title "surface": in this picker, opts.title is stored as
-- self.title but is NOT rendered to any window/buffer surface inside
-- ui.lua (no nvim_win_set_config({title=...}), no chrome line carrying
-- self.title). The breadcrumb/title is composed by router_adapter into
-- the status_left pill BEFORE ui.lua is opened, and set_status({left=...})
-- is the channel that visibly updates that pill at runtime.
-- Therefore set_title is a pure state setter here; M.update_session is
-- responsible for piping the new title into status_left via set_status.
-- The test pins the field, and additionally verifies that calling
-- set_title does not destabilize the open picker (no thrown errors,
-- input/list still valid).
do
  local ui = ui_mod.new({ title = "Old", preview = false })
  ui:open()
  local before_input = ui.input_win
  local before_list  = ui.list_win

  ui:set_title("New")

  check("ST1: ui.title swapped to New",
    ui.title == "New",
    "got " .. tostring(ui.title))
  check("ST1: input_win preserved after set_title",
    ui.input_win == before_input and api.nvim_win_is_valid(ui.input_win),
    ("before=%s after=%s"):format(tostring(before_input), tostring(ui.input_win)))
  check("ST1: list_win preserved after set_title",
    ui.list_win == before_list and api.nvim_win_is_valid(ui.list_win),
    ("before=%s after=%s"):format(tostring(before_list), tostring(ui.list_win)))

  safe_close(ui)
end

-- Test ST2: set_format swaps formatter, follow-up set_matched renders
-- rows with the NEW formatter (verified via list-buf content).
do
  local fn_old = function(it, _sel)
    return { { "OLD:" .. tostring(it.text or ""), "Normal" } }
  end
  local fn_new = function(it, _sel)
    return { { "NEW:" .. tostring(it.text or ""), "Normal" } }
  end

  local ui = ui_mod.new({ title = "t", preview = false, format = fn_old })
  ui:open()
  ui:set_matched({ { text = "row1", idx = 1, item = { text = "row1", idx = 1 } } })
  -- Drain the scheduled redraw from set_matched.
  vim.wait(50, function() return false end)

  ui:set_format(fn_new)
  ui:set_matched({ { text = "row2", idx = 1, item = { text = "row2", idx = 1 } } })
  vim.wait(50, function() return false end)

  check("ST2: ui.format swapped to fn_new",
    ui.format == fn_new,
    "format field not updated")

  local lines = api.nvim_buf_get_lines(ui.list_buf, 0, -1, false)
  local joined = table.concat(lines, "\n")
  -- Volt renders via extmarks/virt_text so raw buf lines may be empty;
  -- check via extmarks for the formatter's text segment.
  local found_new = joined:find("NEW:row2", 1, true) ~= nil
  if not found_new then
    -- Fall back to scanning extmarks for the virt_text segment.
    local extmarks = api.nvim_buf_get_extmarks(ui.list_buf, -1, 0, -1, { details = true })
    for _, m in ipairs(extmarks) do
      local d = m[4]
      if d and d.virt_text then
        for _, seg in ipairs(d.virt_text) do
          if type(seg[1]) == "string" and seg[1]:find("NEW:row2", 1, true) then
            found_new = true
            break
          end
        end
      end
      if found_new then break end
    end
  end
  check("ST2: list buf rendered with new formatter (NEW:row2 visible)",
    found_new,
    "no NEW:row2 found in list_buf lines or extmark virt_text")

  safe_close(ui)
end

-- Test: reconcile coerces non-boolean truthy preview values to true.
-- Was bug: opts.preview = "fn" / "item" / function entered off→on branch
-- because "fn" ~= true under == comparison, leaking a new preview win on
-- every nav transition into a custom-items node.
do
  local ui = make_ui({ preview = true })
  local pw_before = ui.preview_win

  ui:reconcile({ preview = "fn" })
  check('reconcile preview="fn" → no-op (same win)',
    ui.preview_win == pw_before,
    ("before=%s after=%s"):format(tostring(pw_before), tostring(ui.preview_win)))
  check('reconcile preview="fn" → old preview_win still valid',
    ui.preview_win and api.nvim_win_is_valid(ui.preview_win),
    "preview_win invalid")

  ui:reconcile({ preview = "item" })
  check('reconcile preview="item" → no-op (same win)',
    ui.preview_win == pw_before,
    ("before=%s after=%s"):format(tostring(pw_before), tostring(ui.preview_win)))

  ui:reconcile({ preview = function() end })
  check("reconcile preview=function → no-op (same win)",
    ui.preview_win == pw_before,
    ("before=%s after=%s"):format(tostring(pw_before), tostring(ui.preview_win)))

  safe_close(ui)
end

-- Test: update_keymaps must NOT clobber base navigation keys (Esc/CR/Tab/j/k/…)
--
-- Was bug: _install_keymaps tracked base keys in self._installed_keys,
-- so a subsequent update_keymaps cleared ALL keys before re-installing only
-- the action keys → Esc/CR/Tab silently unbound after every router dive.
do
  local ui = make_ui({ preview = false })

  -- Snapshot base-key bindings on the input buf BEFORE update_keymaps.
  local function key_is_bound(lhs, mode)
    for _, m in ipairs(api.nvim_buf_get_keymap(ui.input_buf, mode)) do
      if m.lhs == lhs then return true end
    end
    return false
  end
  check("base <Esc> bound (n) before update_keymaps",
    key_is_bound("<Esc>", "n"), "Esc not bound after open")
  check("base <CR> bound (i) before update_keymaps",
    key_is_bound("<CR>", "i"), "CR not bound after open")
  check("base <Tab> bound (i) before update_keymaps",
    key_is_bound("<Tab>", "i"), "Tab not bound after open")

  -- Simulate the router dive path: update_keymaps with a NEW action set.
  ui:update_keymaps({
    ["<M-r>"] = function() end,
    ["<M-d>"] = function() end,
  })

  -- Base keys MUST still be bound. The bug unbound them.
  check("base <Esc> still bound (n) after update_keymaps",
    key_is_bound("<Esc>", "n"), "Esc unbound by update_keymaps — bug")
  check("base <CR> still bound (i) after update_keymaps",
    key_is_bound("<CR>", "i"), "CR unbound by update_keymaps — bug")
  check("base <Tab> still bound (i) after update_keymaps",
    key_is_bound("<Tab>", "i"), "Tab unbound by update_keymaps — bug")
  -- The new action keys should also be bound.
  check("action <M-r> bound after update_keymaps",
    key_is_bound("<M-r>", "i"), "<M-r> not installed")
  check("action <M-d> bound after update_keymaps",
    key_is_bound("<M-d>", "i"), "<M-d> not installed")

  -- A second update should swap action keys but still leave base keys intact.
  ui:update_keymaps({
    ["<M-n>"] = function() end,
  })
  check("after 2nd update: base <Esc> still bound",
    key_is_bound("<Esc>", "n"), "Esc unbound by 2nd update")
  check("after 2nd update: previous action <M-r> unbound",
    not key_is_bound("<M-r>", "i"), "<M-r> survived 2nd update — should have been swapped out")
  check("after 2nd update: new action <M-n> bound",
    key_is_bound("<M-n>", "i"), "<M-n> not installed by 2nd update")

  safe_close(ui)
end

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
