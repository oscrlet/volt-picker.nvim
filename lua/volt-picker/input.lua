-- A transient answer editor. Decoration and prompt text never enter the
-- editable buffer, undo history or callback value.
local api = vim.api
local heading = require("volt-picker.heading")
local ui = require("volt-picker.ui")
local surface = require("volt-picker.surface")
local ns = api.nvim_create_namespace("volt_input")
local M = {}

local function place(pane, row, col, width, height, border, passive)
  local config = {
    relative = "editor", row = row, col = col, width = math.max(1, width),
    height = math.max(1, height), border = border or "none",
  }
  if pane.win and api.nvim_win_is_valid(pane.win) then
    api.nvim_win_set_config(pane.win, config)
    return
  end
  config.style, config.zindex = "minimal", pane.z
  config.focusable, config.noautocmd = pane.focus == true, not pane.focus
  pane.win = api.nvim_open_win(pane.buf, pane.focus == true and not passive, config)
  local wo = vim.wo[pane.win]
  wo.winhl = "Normal:" .. pane.hl .. ",NormalFloat:" .. pane.hl .. ",EndOfBuffer:" .. pane.hl
    .. ",FloatBorder:PickerInputBorder,FloatFooter:PickerStatusDim"
  wo.winbar, wo.signcolumn, wo.statuscolumn = "", "no", ""
  wo.wrap, wo.linebreak, wo.smoothscroll = true, false, true
  wo.scrolloff, wo.cursorline = 0, false
end

local function pane(hl, z, focus)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  return { buf = buf, hl = hl, z = z, focus = focus }
end

local function close(p)
  if not p then return end
  if p.win and api.nvim_win_is_valid(p.win) and api.nvim_win_get_buf(p.win) == p.buf then
    pcall(api.nvim_win_close, p.win, true)
  end
  if api.nvim_buf_is_valid(p.buf) then pcall(api.nvim_buf_delete, p.buf, { force = true }) end
end

function M.open(opts, callback)
  opts = opts or {}
  opts = vim.tbl_extend("keep", opts, { heading = opts.prompt or "", rows = 3 })
  if opts.preview_text then
    opts.preview_key = opts.preview_key or "<C-p>"
    opts.focus_key = opts.focus_key or "<C-n>"
  end
  local multiline = opts.mode == "buffer"
  local origin = api.nvim_get_current_win()
  local chrome = opts.status and ui.new(opts)
  local title = not chrome and pane("PickerChromeSurface", 75)
  local function rail(target)
    local toggle = opts.hints and opts.hints.toggle_key
    if chrome and toggle and toggle ~= "" then
      vim.keymap.set({ "n", "i" }, toggle, function() chrome:cycle_hint_state() end,
        { buffer = target, silent = true, nowait = true })
    end
  end
  local frame = pane("PickerInputBg", 76)
  local editor = pane("PickerInputBg", 77, true)
  local buf = editor.buf
  local group = api.nvim_create_augroup("VoltInput" .. buf, {})
  local border = require("volt-picker.config").get().layout.border
  local preview, layout, done
  local function finish(value)
    if done then return end
    done = true
    api.nvim_del_augroup_by_id(group)
    local current = api.nvim_get_current_win()
    local owned = current == editor.win or (preview and current == preview.win)
    if owned then vim.cmd("stopinsert") end
    if chrome then chrome:close_editor() end
    close(preview)
    close(editor)
    close(frame)
    close(title)
    if owned and api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
    callback(value)
  end
  local function cancel() finish(nil) end

  local function fit()
    if done or not api.nvim_win_is_valid(editor.win) then return end
    local cap = math.max(1, math.min(opts.max_lines or 8, layout.available - 4))
    local rows = api.nvim_win_text_height(editor.win, { max_height = cap + 1 }).all
    local height = math.max(1, math.min(rows, cap))
    if api.nvim_win_get_height(editor.win) ~= height then
      api.nvim_win_set_height(editor.win, height)
      -- Inserting the last line can scroll the old, smaller viewport.
      if rows <= cap then
        api.nvim_win_call(editor.win, function() vim.fn.winrestview({ topline = 1, skipcol = 0 }) end)
      end
    end
    if api.nvim_win_get_height(frame.win) ~= height + 2 then api.nvim_win_set_height(frame.win, height + 2) end
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    if opts.placeholder and api.nvim_buf_line_count(buf) == 1 and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "" then
      api.nvim_buf_set_extmark(buf, ns, 0, 0, {
        virt_text = { { opts.placeholder, "PickerStatusDim" } }, virt_text_pos = "overlay",
      })
    end
  end

  -- Visibility belongs to this field. Reading temporarily owns focus and
  -- is independent of the wide-screen preference that survives a resize.
  local visible, reading = opts.preview_visible ~= false, nil
  local back, toggle
  local function new_preview()
    local view = pane("PickerPreviewBg", 78, true)
    rail(view.buf)
    local keys = { buffer = view.buf, silent = true, nowait = true }
    for _, key in ipairs({ "q", "<Esc>", opts.focus_key }) do
      vim.keymap.set("n", key, back, keys)
    end
    vim.keymap.set("n", opts.preview_key, toggle, keys)
    vim.keymap.set("n", "<CR>", "<Nop>", keys)
    vim.keymap.set("n", "<Down>", "gj", keys)
    vim.keymap.set("n", "<Up>", "gk", keys)
    for key, motion in pairs({ ["<PageDown>"] = "gj", ["<PageUp>"] = "gk" }) do
      vim.keymap.set("n", key, function()
        vim.cmd("normal! " .. math.max(1, api.nvim_win_get_height(view.win) - 2) .. motion)
      end, keys)
    end
    if not opts.preview_text then
      local lines = vim.split(opts.heading:gsub("\r\n", "\n"), "\n", { plain = true })
      api.nvim_buf_set_lines(view.buf, 0, -1, false, lines)
      vim.bo[view.buf].modifiable, vim.bo[view.buf].readonly = false, true
    end
    return view
  end

  local function reflow()
    if done then return end
    layout = ui.input_geometry(opts, chrome)
    local g = layout
    local body = g.row + g.rows + 1
    local side = opts.preview_text and g.dual and (visible or reading ~= nil)
    local opened = reading ~= nil or side
    local left, right = ui.pane_widths(g.width, side, opts.allocation)
    local overflow
    if title then
      api.nvim_buf_set_lines(title.buf, 0, -1, false, vim.fn["repeat"]({ "" }, g.rows))
      place(title, g.row, g.col, g.width, g.rows)
      overflow = heading.render(title.buf, ns, opts, g.width, g.rows)
    end
    local h = editor.win and api.nvim_win_get_height(editor.win) or 1
    place(frame, body, g.col, left, h + 2, border)
    place(editor, body + 2, g.col + 3, left - 4, h)
    fit()
    if opts.preview_key and not opts.preview_text then
      local footer = overflow and (" " .. heading.key_label(opts.preview_key) .. "  Question ") or ""
      api.nvim_win_set_config(frame.win, { footer = footer, footer_pos = "right" })
    end
    if not opened then
      local old = preview
      preview = nil
      close(old)
      if chrome then chrome:sync_editor(frame.win, nil, g, false) end
      return
    end
    preview = preview or new_preview()
    local height = opts.preview_text and g.height or g.available
    place(preview, body, side and g.col + left + 4 or g.col,
      side and right or left, height - 2, border, true)
    if opts.preview_text then
      api.nvim_win_set_config(preview.win, { focusable = reading ~= nil })
      require("volt-picker.sections").render(preview.win, preview.buf, opts.preview_text, nil, reading ~= nil)
    else
      vim.wo[preview.win].signcolumn = "yes:1"
    end
    if chrome then chrome:sync_editor(frame.win, preview.win, g, reading ~= nil) end
  end

  back = function()
    if done or not reading then return end
    local old = reading
    reading = nil
    if not api.nvim_win_is_valid(editor.win) then return cancel() end
    api.nvim_set_current_win(editor.win)
    reflow()
    vim.fn.winrestview(old.view)
    if old.insert then
      surface.enter_input(editor.win, old.view.col >= #api.nvim_get_current_line())
    end
  end

  local function read(initial)
    if reading then return back() end
    reading = { insert = initial or api.nvim_get_mode().mode:sub(1, 1) == "i", view = vim.fn.winsaveview() }
    vim.cmd("stopinsert")
    reflow()
    api.nvim_set_current_win(preview.win)
  end

  toggle = function()
    if not opts.preview_text or not layout.dual then return read() end
    visible = not visible
    if reading then return back() end
    reflow()
  end

  local function value()
    local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), multiline and "\n" or " ")
    if opts.required and vim.trim(text) == "" then return nil end
    return text
  end
  local function submit()
    local text = value()
    if text then finish(text) end
  end

  local function open()
    local bo = vim.bo[buf]
    bo.buftype, bo.swapfile, bo.undofile, bo.filetype = "acwrite", false, false, "volt-input"
    api.nvim_buf_set_name(buf, "volt-input://" .. buf)
    if opts.default then api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(opts.default, "\n", { plain = true })) end
    bo.modified = false
    reflow()
    rail(buf)
    local keys = { buffer = buf, silent = true, nowait = true }
    vim.keymap.set({ "n", "i" }, "<C-s>", submit, keys)
    vim.keymap.set("n", "q", cancel, keys)
    if multiline then
      vim.keymap.set("i", "<CR>", "<CR>", keys)
    else
      vim.keymap.set({ "n", "i" }, "<CR>", submit, keys)
      vim.keymap.set({ "n", "i" }, "<Esc>", cancel, keys)
    end
    if opts.preview_key then
      vim.keymap.set({ "n", "i" }, opts.preview_key, toggle, keys)
      if opts.focus_key then
        vim.keymap.set({ "n", "i" }, opts.focus_key, function()
          if preview then read() end
        end, keys)
      end
    end

    -- Only a deliberate :w / :write confirms an answer. A session save,
    -- :wall or :update must not submit anything to the caller.
    local intent
    api.nvim_create_autocmd("CmdlineLeave", { group = group, pattern = ":", callback = function()
      if vim.v.event.abort or api.nvim_get_current_buf() ~= buf then return end
      local command = vim.trim(vim.fn.getcmdline())
      intent = command == "w" or command == "write"
      vim.schedule(function() intent = false end)
    end })
    api.nvim_create_autocmd("BufWriteCmd", { group = group, buffer = buf, callback = function(event)
      if event.match ~= api.nvim_buf_get_name(buf) then error("Use :write to confirm this input") end
      bo.modified = false
      if intent then
        intent = false
        local text = value()
        if not text then return end
        vim.schedule(function() if not done and api.nvim_buf_is_valid(buf) then finish(text) end end)
      end
    end })
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, { group = group, buffer = buf, callback = fit })
    api.nvim_create_autocmd("VimResized", { group = group, callback = reflow })
    api.nvim_create_autocmd("BufWipeout", { group = group, buffer = buf, callback = function() vim.schedule(cancel) end })
    api.nvim_create_autocmd("WinClosed", { group = group, callback = function(event)
      local win = tonumber(event.match)
      if win == editor.win or win == frame.win or (title and win == title.win) or (chrome and win == chrome.status_left_win) then vim.schedule(cancel)
      elseif preview and win == preview.win then
        preview, visible = nil, false
        vim.schedule(function()
          if reading then back() else reflow() end
        end)
      end
    end })
    api.nvim_win_set_cursor(editor.win, { api.nvim_buf_line_count(buf), 0 })
    if opts.preview_text and not layout.dual and opts.narrow_focus == "preview" then
      read(true)
    else
      surface.enter_input(editor.win, true)
    end
  end
  local ok, err = pcall(open)
  if not ok then cancel(); error(err) end
  return cancel
end

return M
