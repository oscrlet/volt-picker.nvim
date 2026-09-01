-- Preview presentation contract: Router owns semantic state; Volt projects it.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api
local picker = require("volt-picker")
local h

local function close_active()
  if h and h.teardown then pcall(h.teardown) end
  h = nil
  vim.wait(40)
end

-- Semantic Preview identity is rooted at the search scope. Relative explicit
-- roots and single-directory scopes resolve against opts.cwd; when that cwd
-- is itself relative (or absent), the process cwd is the final anchor.
local process_cwd = vim.fs.normalize(vim.fn.getcwd())
check("relative source_root anchors to absolute opts.cwd",
  picker.source_root("files", {
    source_root = "lua/actions", cwd = "/repo",
  }) == "/repo/lua/actions")
check("relative dirs scope anchors to absolute opts.cwd",
  picker.source_root("files", {
    dirs = { "lua/actions" }, cwd = "/repo",
  }) == "/repo/lua/actions")
check("relative source_root without cwd anchors to process cwd",
  picker.source_root("files", { source_root = "lua/actions" })
    == process_cwd .. "/lua/actions")
check("relative dirs and cwd anchor through process cwd",
  picker.source_root("files", {
    dirs = { "lua/actions" }, cwd = "workspace",
  }) == process_cwd .. "/workspace/lua/actions")

-- Slice 1: all four presentation dimensions are independent and survive a
-- public handle -> snapshot round-trip.
h = picker.open("custom", {
  items = {
    { text = "alpha.lua", file = vim.fn.tempname() },
    { text = "beta.lua", file = vim.fn.tempname() },
  },
  presentation = {
    preview_visible = true,
    allocation = "preview",
    list_render = "compact",
    focus = "list",
  },
})
assert(h, "picker did not open")
vim.wait(80)
local snap = h.snapshot()
check("snapshot carries presentation state", type(snap.presentation) == "table")
check("preview visibility round-trips", snap.presentation and snap.presentation.preview_visible == true)
check("allocation round-trips", snap.presentation and snap.presentation.allocation == "preview")
check("list rendering round-trips", snap.presentation and snap.presentation.list_render == "compact")
check("focus round-trips", snap.presentation and snap.presentation.focus == "list")
close_active()

-- Presentation form is backend geometry, not an application-local window
-- trick. Drawer uses the same Input/List renderer, but right-anchors the
-- envelope and removes the Overlay form's breathing row between them.
do
  local saved_columns = vim.o.columns
  vim.o.columns = 140
  h = picker.open("custom", {
    width = 40,
    height = 30,
    items = { { text = "Explorer" }, { text = "Git Status" } },
    preview = false,
    presentation = {
      form = "drawer",
      preview_available = false,
      preview_visible = false,
      allocation = "list",
      list_render = "full",
      focus = "list",
    },
  })
  assert(h)
  vim.wait(80)
  local input_pos = api.nvim_win_get_position(h.ui.input_win)
  local input_cfg = api.nvim_win_get_config(h.ui.input_win)
  local list_pos = api.nvim_win_get_position(h.ui.list_win)
  check("drawer form round-trips through snapshot",
    h.snapshot().presentation.form == "drawer")
  check("drawer form attaches its visual envelope to the right edge",
    input_pos[2] + input_cfg.width + 2 == vim.o.columns,
    vim.inspect({ pos = input_pos, config = input_cfg, columns = vim.o.columns }))
  check("drawer Body attaches directly below its three-row Header",
    list_pos[1] - input_pos[1] == 3,
    vim.inspect({ input = input_pos, list = list_pos }))
  close_active()
  vim.o.columns = saved_columns
end

-- Target density is a view-level presentation choice. Comfortable Router
-- bodies keep the existing three-cell target rhythm; tree/git-like views can
-- opt into a genuine single-cell row without changing their formatter.
do
  h = picker.open("custom", {
    width = 40,
    height = 20,
    items = { { text = "Explorer" }, { text = "Git Status" } },
    preview = false,
    presentation = {
      preview_available = false,
      preview_visible = false,
      allocation = "list",
      list_render = "full",
      list_density = "comfortable",
      focus = "list",
    },
  })
  assert(h)
  vim.wait(80)
  local comfortable_count = h.ui.visible_count
  local comfortable_lines = api.nvim_buf_get_lines(h.ui.list_buf, 0, -1, false)
  local input_win, list_win = h.ui.input_win, h.ui.list_win
  check("comfortable target density renders three-row blocks",
    #comfortable_lines == comfortable_count * 3)
  check("target density switches in place", h.set_presentation({
    list_density = "compact",
  }) and h.ui.input_win == input_win and h.ui.list_win == list_win)
  local compact = h.snapshot().presentation
  local compact_lines = api.nvim_buf_get_lines(h.ui.list_buf, 0, -1, false)
  check("compact target density round-trips", compact.list_density == "compact")
  check("compact target density renders one buffer row per visible target",
    #compact_lines == h.ui.visible_count,
    ("lines=%d visible=%d"):format(#compact_lines, h.ui.visible_count))
  close_active()
end

-- Slice 2: wide layout reflows in place, preserving envelope + selection.
local old_columns = vim.o.columns
vim.o.columns = 140
local renders = 0
local changed
h = picker.open("custom", {
  width = 120,
  items = {
    { text = "one", preview = { text = "one preview", ft = "text" } },
    { text = "/deep/tree/two.lua", preview = { text = "two preview", ft = "text" } },
  },
  preview = "item",
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "list",
  },
  on_presentation_change = function(state) changed = state end,
})
assert(h)
vim.wait(80)
h.ui:set_selected(2)
local input_win, list_win = h.ui.input_win, h.ui.list_win
local envelope_col = api.nvim_win_get_position(input_win)[2]
local balanced_left = api.nvim_win_get_config(input_win).width
check("wide presentation mounts two panes", h.ui.preview_win and api.nvim_win_is_valid(h.ui.preview_win))
check("initial projection does not emit presentation change", changed == nil)
check("public allocation cycle succeeds", h.cycle_preview_allocation and h.cycle_preview_allocation())
check("presentation action reports new semantic state",
  changed and changed.allocation == "preview" and changed.list_render == "compact")
changed = nil
check("idempotent set is silent", h.set_presentation({ allocation = "preview" }) and changed == nil)
local preview_left = api.nvim_win_get_config(input_win).width
check("preview allocation narrows list", preview_left < balanced_left,
  ("%d !< %d"):format(preview_left, balanced_left))
check("reflow reuses input and list windows", h.ui.input_win == input_win and h.ui.list_win == list_win)
check("reflow keeps envelope anchor", api.nvim_win_get_position(h.ui.input_win)[2] == envelope_col)
check("reflow preserves selection", h.current() and h.current().text == "/deep/tree/two.lua")
local rendered = {}
for _, mark in ipairs(api.nvim_buf_get_extmarks(h.ui.list_buf, h.ui.volt_ns, 0, -1,
    { details = true })) do
  for _, chunk in ipairs((mark[4] or {}).virt_text or {}) do rendered[#rendered + 1] = chunk[1] end
end
local rendered_text = table.concat(rendered, " ")
check("compact list rendering removes directory detail",
  rendered_text:find("two.lua", 1, true) ~= nil
    and rendered_text:find("deep/tree", 1, true) == nil, rendered_text)
check("toggle preview hides preview", h.toggle_preview and h.toggle_preview()
  and not (h.ui.preview_win and api.nvim_win_is_valid(h.ui.preview_win)))
check("hidden preview state is semantic", h.snapshot().presentation.preview_visible == false)
close_active()
vim.o.columns = old_columns

-- Action menus are transient children of the List region. A styled menu may
-- reuse the Picker renderer, but it must not allocate its own Preview or cross
-- into the live parent Preview surface.
vim.o.columns = 180
h = picker.open("custom", {
  width = 150,
  items = {
    { text = "target", preview = { text = "parent preview" } },
  },
  preview = "item",
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "list",
  },
})
assert(h)
vim.wait(80)
local function float_rect(win)
  local cfg = api.nvim_win_get_config(win)
  local pos = api.nvim_win_get_position(win)
  return { row = pos[1], col = pos[2], width = cfg.width, height = cfg.height }
end
local function intersects(a, b)
  return a.col < b.col + b.width and b.col < a.col + a.width
    and a.row < b.row + b.height and b.row < a.row + a.height
end
local preview_rect = float_rect(h.ui.preview_win)
local menu_id = picker.new_menu("parent", {
  items = { { text = "first" }, { text = "second" } },
  format = function(item) return item.text end,
})
vim.wait(80)
local menu = picker._menu_handle(menu_id)
check("action menu reuses only the parent List region",
  menu and menu.ui.preview_enabled == false
    and float_rect(menu.ui.input_win).col == float_rect(h.ui.input_win).col
    and not intersects(float_rect(menu.ui.input_win), preview_rect)
    and not intersects(float_rect(menu.ui.list_win), preview_rect),
  menu and vim.inspect({
    parent = { left = h.ui.left_w, preview = preview_rect },
    menu = {
      preview_enabled = menu.ui.preview_enabled,
      input = float_rect(menu.ui.input_win),
      list = float_rect(menu.ui.list_win),
    },
  }) or "menu missing")
picker._menu_dismiss(menu_id)
close_active()
vim.o.columns = old_columns

-- Review hardening: compact rows and Preview chrome retain the shortest
-- unique path suffix, rather than collapsing same-basename entries into an
-- ambiguous label.
vim.o.columns = 140
h = picker.open("custom", {
  width = 120,
  source_root = "/repo",
  items = {
    { text = "first init", file = "/repo/src/alpha/init.lua",
      preview = { text = "alpha" } },
    { text = "second init", file = "/repo/tests/beta/init.lua",
      preview = { text = "beta" } },
  },
  preview = "item",
  status = {
    left = { { label = "Router" } },
    right = { { icon = "󰉋", value = "/repo" } },
  },
  presentation = {
    preview_visible = true, allocation = "preview", list_render = "compact", focus = "list",
  },
})
assert(h)
vim.wait(80)
local compact_chunks = {}
for _, mark in ipairs(api.nvim_buf_get_extmarks(h.ui.list_buf, h.ui.volt_ns, 0, -1,
    { details = true })) do
  for _, chunk in ipairs((mark[4] or {}).virt_text or {}) do
    compact_chunks[#compact_chunks + 1] = chunk[1]
  end
end
local compact_rows = table.concat(compact_chunks, " ")
check("compact rows keep shortest unique suffixes",
  compact_rows:find("alpha/init.lua", 1, true)
    and compact_rows:find("beta/init.lua", 1, true), compact_rows)
local preview_status_text = {}
for _, mark in ipairs(api.nvim_buf_get_extmarks(
    h.ui.status_right_buf, -1, 0, -1, { details = true })) do
  for _, chunk in ipairs((mark[4] or {}).virt_text or {}) do
    preview_status_text[#preview_status_text + 1] = chunk[1]
  end
end
preview_status_text = table.concat(preview_status_text, "")
check("Preview path is source-root relative in the right top chrome",
  preview_status_text:find("Preview", 1, true) == nil
    and preview_status_text:find("src/alpha/init.lua", 1, true)
    and preview_status_text:find("/repo", 1, true), preview_status_text)
check("externalized Preview chrome removes the internal header row",
  vim.wo[h.ui.preview_win].winbar == "", vim.wo[h.ui.preview_win].winbar)
check("wide Preview focus succeeds before responsive fallback", h.focus_preview())
vim.o.columns = 80
api.nvim_exec_autocmds("VimResized", {})
vim.wait(40)
check("single-region fallback restores Preview identity inside the body",
  h.ui.status_right_win == nil
    and vim.wo[h.ui.preview_win].winbar:find("alpha/init.lua", 1, true) ~= nil,
  vim.wo[h.ui.preview_win].winbar)
close_active()
vim.o.columns = old_columns

-- Capability gate: a node without Preview can never be toggled into one.
h = picker.open("custom", {
  items = { { text = "unavailable" } },
  presentation = {
    preview_available = false, preview_visible = true,
    allocation = "balanced", list_render = "full", focus = "preview",
  },
})
assert(h)
vim.wait(40)
local unavailable = h.snapshot().presentation
check("preview availability gate is preserved", unavailable.preview_available == false)
check("unavailable preview is forced hidden and list-focused",
  unavailable.preview_visible == false and unavailable.focus == "list")
check("unavailable preview cannot be toggled", h.toggle_preview() == false)
close_active()

-- Slice 3: focus changes only the cue, Preview carries semantic identity, and
-- a hidden Preview never invokes the expensive renderer.
vim.o.columns = 140
renders = 0
h = picker.open("custom", {
  width = 120,
  items = { { text = "semantic target", file = "/tmp/semantic.lua" } },
  preview = function(ctx)
    renders = renders + 1
    ctx.preview:set_lines({ "rendered" })
  end,
  presentation = {
    preview_visible = false, allocation = "balanced", list_render = "full", focus = "list",
  },
})
assert(h)
vim.wait(80)
check("hidden preview skips renderer", renders == 0, "renders=" .. renders)
local preview_render_saw_shield = false
local cursor_before_preview_transition = vim.o.guicursor
local original_render_preview = h.ui._render_preview
h.ui._render_preview = function(self, item)
  local shield = self._presentation_transition_shield
  preview_render_saw_shield = shield ~= nil and api.nvim_win_is_valid(shield)
  return original_render_preview(self, item)
end
check("showing preview mounts and renders", h.toggle_preview() == true)
local opening_shield = h.ui._presentation_transition_shield
check("Preview remains occluded while its debounced content is incomplete",
  opening_shield ~= nil and api.nvim_win_is_valid(opening_shield))
check("Preview transition owns an invisible GUI cursor",
  vim.o.guicursor == "a:VoltPickerTransitionCursor", vim.o.guicursor)
vim.wait(80)
check("visible preview invokes renderer", renders == 1, "renders=" .. renders)
check("Preview renderer commits behind the transition shield",
  preview_render_saw_shield)
check("complete Preview releases its transition shield",
  h.ui._presentation_transition_shield == nil)
check("complete Preview restores its target cursor policy",
  vim.o.guicursor == cursor_before_preview_transition, vim.o.guicursor)
local normal_role = vim.wo[h.ui.preview_win].winhl:match("Normal:([^,]+)")
check("preview header identifies target", vim.wo[h.ui.preview_win].winbar:find("semantic.lua", 1, true) ~= nil,
  vim.wo[h.ui.preview_win].winbar)
check("preview focus succeeds", h.focus_preview())
check("preview focus keeps surface role",
  vim.wo[h.ui.preview_win].winhl:match("Normal:([^,]+)") == normal_role)
check("preview focus changes only border cue",
  vim.wo[h.ui.preview_win].winhl:find("FloatBorder:PickerPreviewBorderFocus", 1, true) ~= nil)
local esc_map = vim.fn.maparg("<Esc>", "n", false, true)
check("Preview Esc mapping is installed", type(esc_map) == "table" and esc_map.buffer == 1)
if type(esc_map) == "table" and type(esc_map.callback) == "function" then esc_map.callback() end
check("Preview Esc returns to List", api.nvim_get_current_win() == h.ui.input_win
  and h.snapshot().presentation.focus == "list")
check("preview can be focused again after Esc", h.focus_preview())
check("return to list restores input focus", h.focus_list()
  and api.nvim_get_current_win() == h.ui.input_win)
close_active()
vim.o.columns = old_columns

-- Slice 4: medium/narrow screens project the same state as one-region pages.
vim.o.columns = 80
local medium_changes = {}
h = picker.open("custom", {
  items = {
    { text = "first", preview = { text = "first preview", ft = "text" } },
    { text = "second", preview = { text = "second preview", ft = "text" } },
  },
  preview = "item",
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "list",
  },
  on_presentation_change = function(state) medium_changes[#medium_changes + 1] = state end,
})
assert(h)
vim.wait(80)
h.ui:set_selected(2)
local medium_input, medium_list = h.ui.input_win, h.ui.list_win
local medium_pos = api.nvim_win_get_position(medium_input)
local medium_list_pos = api.nvim_win_get_position(medium_list)
local medium_width = api.nvim_win_get_config(medium_input).width
check("60-89 columns selects single-region mode", h.ui.responsive_mode == "single")
check("list page does not mount preview", not (h.ui.preview_win and api.nvim_win_is_valid(h.ui.preview_win)))
check("single-page Preview toggle enters preview page", h.toggle_preview())
vim.wait(80)
local medium_preview_valid = h.ui.preview_win and api.nvim_win_is_valid(h.ui.preview_win)
local medium_preview_pos = medium_preview_valid
    and api.nvim_win_get_position(h.ui.preview_win) or { -1, -1 }
check("preview page reuses envelope origin",
  medium_preview_pos[1] == medium_list_pos[1] and medium_preview_pos[2] == medium_pos[2])
check("single preview preserves query chrome", medium_preview_pos[1] > medium_pos[1])
check("preview page spans list envelope", medium_preview_valid
  and api.nvim_win_get_config(h.ui.preview_win).width == medium_width)
check("single-page switch preserves selection", h.current() and h.current().text == "second")
check("focus toggle returns List without disabling Preview", h.toggle_preview_focus()
  and h.snapshot().presentation.preview_visible == true
  and not (h.ui.preview_win and api.nvim_win_is_valid(h.ui.preview_win)))
check("single-page switch keeps container windows", h.ui.input_win == medium_input and h.ui.list_win == medium_list)
check("focus toggle re-enters enabled Preview page", h.toggle_preview_focus()
  and h.snapshot().presentation.preview_visible == true
  and api.nvim_get_current_win() == h.ui.preview_win)
check("Preview toggle closes page and returns list", h.toggle_preview()
  and h.snapshot().presentation.focus == "list"
  and h.snapshot().presentation.preview_visible == false
  and api.nvim_get_current_win() == h.ui.input_win)
local last_medium_change = medium_changes[#medium_changes]
check("single-page callback reports complete final state", last_medium_change
  and last_medium_change.preview_available == true
  and last_medium_change.preview_visible == false
  and last_medium_change.focus == "list"
  and last_medium_change.allocation == "balanced"
  and last_medium_change.list_render == "full")
close_active()

vim.o.columns = 55
h = picker.open("custom", {
  items = { { text = "narrow", preview = { text = "narrow preview" } } },
  preview = "item",
  presentation = {
    preview_visible = true, allocation = "preview", list_render = "compact", focus = "preview",
  },
})
assert(h)
vim.wait(80)
check("below 60 columns selects fullscreen mode", h.ui.responsive_mode == "fullscreen")
check("fullscreen respects four-column safety inset", h.ui.total_width == vim.o.columns - 4,
  ("width=%d columns=%d"):format(h.ui.total_width, vim.o.columns))
check("fullscreen preview is the only visible page", h.ui.preview_win
  and api.nvim_win_is_valid(h.ui.preview_win)
  and api.nvim_win_get_config(h.ui.preview_win).width == h.ui.total_width - 2)
check("initial preview focus survives scheduled input focus",
  api.nvim_get_current_win() == h.ui.preview_win,
  ("current=%s preview=%s"):format(api.nvim_get_current_win(), h.ui.preview_win))
vim.o.columns = 95
api.nvim_exec_autocmds("VimResized", {})
vim.wait(40)
check("VimResized recomputes responsive mode", h.ui.responsive_mode == "dual")
close_active()
vim.o.columns = old_columns

-- Review hardening: ultra-narrow grids must cap every float to the actual
-- screen width. The >=60 responsive thresholds above remain unchanged.
vim.o.columns = 42
h = picker.open("custom", {
  width = 120,
  items = { { text = "narrow", preview = { text = "narrow preview" } } },
  preview = "item",
  status = { left = "Narrow" },
  hints = { placement = "left", items = { { key = "<C-b>", label = "Hints" } } },
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "list",
  },
})
assert(h)
vim.wait(80)
check("under-44 width is capped below columns", h.ui.total_width <= vim.o.columns,
  ("width=%d columns=%d"):format(h.ui.total_width, vim.o.columns))
local all_widths_safe = true
for _, win in ipairs({ h.ui.input_win, h.ui.list_win, h.ui.preview_win,
    h.ui.status_left_win, h.ui.status_right_win }) do
  if win and api.nvim_win_is_valid(win) then
    all_widths_safe = all_widths_safe and api.nvim_win_get_config(win).width <= vim.o.columns
  end
end
check("under-44 floats never exceed columns", all_widths_safe)
close_active()
vim.o.columns = old_columns

-- Slice 5: presentation actions are injectable; C-b remains exclusively
-- available to Hint, and snapshot restore does not require private UI access.
vim.o.columns = 140
h = picker.open("custom", {
  items = { { text = "keys", preview = { text = table.concat(vim.tbl_map(tostring,
    vim.fn.range(1, 120)), "\n") } } },
  preview = "item",
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "list",
  },
  presentation_keys = {
    toggle_preview = "<C-p>", cycle_allocation = "<C-e>", toggle_focus = "<C-n>",
  },
})
assert(h)
vim.wait(80)
api.nvim_set_current_win(h.ui.input_win)
local cb = vim.fn.maparg("<C-b>", "i", false, true)
local cp = vim.fn.maparg("<C-p>", "i", false, true)
check("C-b is not claimed by Preview", type(cb) ~= "table" or cb.buffer ~= 1)
check("presentation toggle key is injected", type(cp) == "table" and cp.buffer == 1)
check("toggle focus action enters Preview", h.toggle_preview_focus and h.toggle_preview_focus()
  and api.nvim_get_current_win() == h.ui.preview_win)
local before_scroll = api.nvim_win_get_cursor(h.ui.preview_win)[1]
check("public Preview scroll works", h.scroll_preview and h.scroll_preview(12))
local after_scroll = api.nvim_win_get_cursor(h.ui.preview_win)[1]
check("Preview scroll changes only Preview cursor", after_scroll > before_scroll,
  ("%d !> %d"):format(after_scroll, before_scroll))
local restore = h.snapshot()
close_active()

h = picker.open("custom", {
  items = { { text = "restored", preview = { text = "restored preview" } } },
  preview = "item", snapshot = restore,
})
assert(h)
vim.wait(80)
check("snapshot restores presentation when Router omits an override",
  h.snapshot().presentation.focus == "preview"
    and h.snapshot().presentation.allocation == "balanced")
check("snapshot-restored preview owns actual focus after scheduled tick",
  api.nvim_get_current_win() == h.ui.preview_win,
  ("current=%s preview=%s"):format(api.nvim_get_current_win(), h.ui.preview_win))
close_active()
vim.o.columns = old_columns

-- Router can refresh capability-derived Hint content on mount and resize
-- without performing a semantic transition.
vim.o.columns = 80
local contexts = {}
h = picker.open("custom", {
  items = { { text = "context", preview = { text = "context preview" } } },
  preview = "item",
  hints = {
    placement = "left", toggle_key = "<C-b>",
    items = { { key = "<C-e>", label = "Size" } },
  },
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "list",
  },
  on_presentation_context = function(context)
    contexts[#contexts + 1] = context
    return {
      presentation = context.presentation,
      hints = {
        placement = "left", toggle_key = "<C-b>",
        items = context.dual and { { key = "<C-e>", label = "Size" } }
          or { { key = "<C-p>", label = "Preview" } },
      },
    }
  end,
})
assert(h)
vim.wait(80)
check("mount reports single-region presentation context",
  contexts[1] and contexts[1].mode == "single" and contexts[1].dual == false)
check("mount refresh removes dual-only Hint",
  h.ui._hints_initial.items[1].key == "<C-p>")
vim.o.columns = 140
api.nvim_exec_autocmds("VimResized", {})
vim.wait(40)
local resized_context = contexts[#contexts]
check("resize reports dual presentation context",
  resized_context and resized_context.mode == "dual" and resized_context.dual == true)
check("resize refresh restores dual-only Hint",
  h.ui._hints_initial.items[1].key == "<C-e>")
close_active()
vim.o.columns = old_columns

-- Router-owned actions: mapped keys emit intent and apply only the returned
-- projection. The same response can refresh semantic Hint items in place.
vim.o.columns = 140
local action_calls = {}
local state_during_action
h = picker.open("custom", {
  items = { { text = "owned", preview = { text = "owned preview" } } },
  preview = "item",
  hints = {
    placement = "left", toggle_key = "<C-b>",
    items = { { key = "<C-b>", label = "Hints" } },
  },
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "list",
  },
  presentation_keys = {
    toggle_preview = "<C-p>", cycle_allocation = "<C-e>", toggle_focus = "<C-n>",
  },
  on_presentation_action = function(action, context)
    action_calls[#action_calls + 1] = action
    state_during_action = h.snapshot().presentation.preview_visible
    if #action_calls == 1 then
      check("presentation action context carries current projection",
        context.presentation.preview_visible == true
          and context.mode == "dual" and context.dual == true)
    end
    return {
      presentation = {
        preview_available = true, preview_visible = false,
        allocation = "balanced", list_render = "full", focus = "list",
      },
      hints = {
        placement = "left", toggle_key = "<C-b>",
        items = { { key = "<C-p>", label = "Preview" } },
      },
    }
  end,
})
assert(h)
vim.wait(80)
local owned_map = vim.fn.maparg("<C-p>", "i", false, true)
assert(type(owned_map) == "table" and type(owned_map.callback) == "function")
owned_map.callback()
check("Router-owned key emits toggle_preview intent", action_calls[1] == "toggle_preview")
check("Router-owned key does not reduce before callback", state_during_action == true)
check("Router response is silently projected", h.snapshot().presentation.preview_visible == false)
check("Router response refreshes Hint source", h.ui._hints_initial.items[1].key == "<C-p>")
check("public presentation handle also emits Router intent",
  h.toggle_preview() and action_calls[2] == "toggle_preview")
check("dynamic hints preserve hidden state", h.ui.hint_state == "hidden"
  and h.ui.hint_win == nil)
check("public update_hints is available", h.update_hints and h.update_hints({
  placement = "left", toggle_key = "<C-b>",
  items = { { key = "<C-e>", label = "Extend" } },
}))
check("update_hints keeps hidden state", h.ui.hint_state == "hidden")
assert(h.ui:set_hint_state("toggle"))
check("public update_hints preserves visible state", h.update_hints({
  placement = "left", toggle_key = "<C-b>",
  items = { { key = "<C-n>", label = "Focus" } },
}) and h.ui.hint_state == "compact" and h.ui.hint_win
  and api.nvim_win_is_valid(h.ui.hint_win))
local hint_text = ""
for _, mark in ipairs(api.nvim_buf_get_extmarks(h.ui.hint_buf, h.ui.hint_ns, 0, -1,
    { details = true })) do
  for _, chunk in ipairs((mark[4] or {}).virt_text or {}) do hint_text = hint_text .. chunk[1] end
end
check("visible dynamic Hint rail redraws", hint_text:find(" N ", 1, true) ~= nil, hint_text)
close_active()
vim.o.columns = old_columns

-- Owner responses are one semantic commit. An invalid presentation must not
-- partially commit its companion Hint model.
local invalid_owner_calls = 0
h = picker.open("custom", {
  items = { { text = "atomic", preview = { text = "atomic preview" } } },
  preview = "item",
  hints = {
    placement = "left", toggle_key = "<C-b>",
    items = { { key = "<C-p>", label = "Original" } },
  },
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "list",
  },
  on_presentation_action = function()
    invalid_owner_calls = invalid_owner_calls + 1
    return {
      presentation = { allocation = "invalid-allocation" },
      hints = {
        placement = "left", toggle_key = "<C-b>",
        items = { { key = "<C-e>", label = "Must not commit" } },
      },
    }
  end,
})
assert(h)
vim.wait(80)
local before_invalid = h.snapshot().presentation
local before_hint_key = h.ui._hints_initial.items[1].key
check("invalid owner projection rejects the whole response", h.cycle_preview_allocation() == false)
check("invalid owner projection leaves presentation unchanged",
  vim.deep_equal(h.snapshot().presentation, before_invalid))
check("invalid owner projection leaves Hint model unchanged",
  invalid_owner_calls == 1 and h.ui._hints_initial.items[1].key == before_hint_key,
  h.ui._hints_initial.items[1].key)
close_active()

-- Unified Dismiss is Router-owned. Preview Esc reports live context through
-- the callback and applies only the explicit presentation effect it returns.
vim.o.columns = 140
local dismiss_contexts = {}
h = picker.open("custom", {
  items = { { text = "dismiss", preview = { text = "dismiss preview" } } },
  preview = "item",
  presentation = {
    preview_visible = true, allocation = "balanced", list_render = "full", focus = "preview",
  },
  on_dismiss = function(context)
    dismiss_contexts[#dismiss_contexts + 1] = context
    return {
      kind = "presentation",
      presentation = {
        preview_available = true, preview_visible = true,
        allocation = "balanced", list_render = "full", focus = "list",
      },
    }
  end,
})
assert(h)
vim.wait(80)
local preview_esc = vim.fn.maparg("<Esc>", "n", false, true)
assert(type(preview_esc) == "table" and type(preview_esc.callback) == "function")
preview_esc.callback()
vim.wait(40)
check("Preview Esc reports unified Dismiss context", #dismiss_contexts == 1
  and dismiss_contexts[1].presentation.focus == "preview")
check("Preview Esc applies only Router's presentation effect",
  h.snapshot().presentation.focus == "list"
    and api.nvim_get_current_win() == h.ui.input_win)
close_active()
vim.o.columns = old_columns

-- Query dismissal uses the same Router seam from the List/Input region. The
-- effect clears only the query and preserves the selected item identity even
-- when the expanded result set changes its row index.
local clear_contexts = {}
h = picker.open("custom", {
  items = { { text = "alpha" }, { text = "beta" } },
  preview = false,
  presentation = {
    preview_visible = false, allocation = "balanced", list_render = "full", focus = "list",
  },
  on_dismiss = function(context)
    clear_contexts[#clear_contexts + 1] = context
    return { kind = "clear_query", query = "" }
  end,
})
assert(h)
vim.wait(80)
h.ui:set_pattern("beta")
vim.wait(100)
check("query setup selects the filtered identity", h.ui:get_selected().text == "beta")
local input_esc = vim.fn.maparg("<Esc>", "i", false, true)
assert(type(input_esc) == "table" and type(input_esc.callback) == "function")
input_esc.callback()
vim.wait(100)
check("Input Esc reports live query and selected identity", #clear_contexts == 1
  and clear_contexts[1].query == "beta"
  and clear_contexts[1].item.text == "beta")
check("clear-query effect preserves the selected identity",
  h.ui:get_pattern() == "" and h.ui:get_selected().text == "beta",
  h.ui:get_pattern() .. ":" .. tostring(h.ui:get_selected() and h.ui:get_selected().text)
    .. ":pending=" .. tostring(h.ui._dismiss_selection_key)
    .. ":rows=" .. vim.inspect(vim.tbl_map(function(entry)
      return entry.item and entry.item.text
    end, h.ui.matched)))
check("clear-query effect keeps the picker open",
  h.ui.input_win and api.nvim_win_is_valid(h.ui.input_win))
close_active()

-- Stable ids, not display text, own selection restoration. Duplicate labels
-- are common in diagnostics/tests and must not collapse to the first row.
local duplicate_contexts = {}
h = picker.open("custom", {
  items = {
    { id = "first", text = "duplicate" },
    { id = "second", text = "duplicate" },
    { id = "other", text = "other" },
  },
  preview = false,
  on_dismiss = function(context)
    duplicate_contexts[#duplicate_contexts + 1] = context
    return { kind = "clear_query", query = "" }
  end,
})
assert(h)
vim.wait(80)
h.ui:set_pattern("duplicate")
vim.wait(100)
h.ui:set_selected(2)
check("duplicate-label setup selects stable second id",
  h.ui:get_selected().id == "second")
local duplicate_esc = vim.fn.maparg("<Esc>", "i", false, true)
duplicate_esc.callback()
vim.wait(100)
check("clear-query preserves duplicate-label selection by stable id",
  h.ui:get_selected().id == "second",
  vim.inspect(h.ui:get_selected()))
close_active()

-- Root close is executed by Router inside the callback. Volt must tolerate
-- receiving the explicit close effect after its own windows were destroyed.
h = picker.open("custom", {
  items = { { text = "root" } },
  preview = false,
  on_dismiss = function()
    h.teardown()
    return { kind = "close" }
  end,
})
assert(h)
vim.wait(60)
local root_input_win, root_list_win = h.ui.input_win, h.ui.list_win
local root_input_buf, root_list_buf = h.ui.input_buf, h.ui.list_buf
local root_esc = vim.fn.maparg("<Esc>", "i", false, true)
local root_ok = pcall(root_esc.callback)
vim.wait(60)
check("root Dismiss tolerates Router teardown during callback", root_ok)
check("root Dismiss cleans every picker window and buffer",
  not api.nvim_win_is_valid(root_input_win)
    and not api.nvim_win_is_valid(root_list_win)
    and not api.nvim_buf_is_valid(root_input_buf)
    and not api.nvim_buf_is_valid(root_list_buf))

-- In-place navigation replaces the semantic owner's callback together with
-- the source. Esc after a node swap must never call the stale child owner.
local stale_calls, live_calls = 0, 0
h = picker.open("custom", {
  items = { { text = "before" } },
  preview = false,
  on_dismiss = function() stale_calls = stale_calls + 1; return { kind = "clear_query" } end,
})
assert(h)
picker.update_session("custom", {
  items = { { text = "after" } },
  preview = false,
  on_dismiss = function() live_calls = live_calls + 1; return { kind = "clear_query" } end,
})
vim.wait(60)
local swapped_esc = vim.fn.maparg("<Esc>", "i", false, true)
swapped_esc.callback()
check("in-place navigation swaps the Dismiss owner callback",
  stale_calls == 0 and live_calls == 1)
close_active()

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
