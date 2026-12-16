local M = {}
local api = vim.api
local namespace = api.nvim_create_namespace("VoltDrawer")

local function edge_width(columns, preferred)
  if columns < 60 then return math.max(columns - 2, 1) end
  if columns >= 160 then return math.max(42, math.min(math.floor(preferred or 52), 64)) end
  local maximum = columns >= 120 and 43 or math.min(38, columns - 6)
  return math.min(maximum, math.max(30, math.floor(preferred or maximum)))
end

---Resolve an integer rectangle. A split reserves one extra separator column.
function M.resolve(columns, lines, opts)
  opts = opts or {}
  columns, lines = math.floor(columns), math.floor(lines)
  assert(columns > 0 and lines > 1, "Drawer requires a non-empty grid")
  local side = opts.side or "right"
  local presentation = opts.presentation or "float"
  local visibility = opts.visibility or "expanded"
  assert(side == "left" or side == "right", "Invalid Drawer side")
  assert(presentation == "float" or presentation == "split", "Invalid Drawer presentation")
  assert(visibility == "hidden" or visibility == "rail" or visibility == "expanded", "Invalid Drawer visibility")
  local width = math.min(columns, visibility == "rail" and 8 or edge_width(columns, opts.width))
  if visibility == "hidden" then width = 0 end
  local inset = presentation == "float" and columns < 60 and visibility ~= "hidden" and 1 or 0
  local height = lines - 1
  local chrome_height = math.min(3, height)
  local scope_height = visibility == "expanded" and opts.scope ~= false
    and math.min(1, height - chrome_height) or 0
  local body_row = chrome_height + scope_height
  return {
    side = side, presentation = presentation, visibility = visibility,
    width = width, height = height, row = 0,
    col = side == "left" and inset or math.max(columns - width - inset, 0),
    zindex = opts.zindex or 44,
    chrome_height = chrome_height, scope_height = scope_height,
    body_row = body_row, body_height = math.max(height - body_row, 0),
    reserved = presentation == "split" and width > 0 and width + 1 or 0,
  }
end

---Resolve both requested sides without mutating caller preferences.
function M.arrange(columns, lines, opts)
  opts = opts or {}
  local focus = opts.focus == "left" and "left" or "right"
  local other = focus == "left" and "right" or "left"
  local spec = {
    left = vim.tbl_extend("force", { visibility = "hidden" }, opts.left or {}, { side = "left" }),
    right = vim.tbl_extend("force", { visibility = "hidden" }, opts.right or {}, { side = "right" }),
  }
  local rects = {}
  for side, requested in pairs(spec) do rects[side] = M.resolve(columns, lines, requested) end
  local min_canvas = math.min(columns, opts.min_canvas_columns or 40)
  local function fits()
    local left, right = rects.left, rects.right
    return columns - left.reserved - right.reserved >= min_canvas
      and (left.width == 0 or right.width == 0
        or left.col + left.width <= right.col
          - (left.presentation == "split" and 1 or 0)
          - (right.presentation == "split" and 1 or 0))
  end
  local function project(side, change)
    rects[side] = M.resolve(columns, lines, vim.tbl_extend("force", spec[side], change))
  end
  if not fits() and rects[other].visibility == "expanded" then
    project(other, { visibility = "rail" })
  end
  if not fits() and rects[other].visibility ~= "hidden" then
    project(other, { visibility = "hidden" })
  end
  if not fits() and rects[focus].presentation == "split" then
    project(focus, { presentation = "float" })
  end
  return rects
end

local function root_config(rect)
  if rect.presentation == "split" then
    return { split = rect.side, win = -1, width = rect.width, style = "minimal" }
  end
  return {
    relative = "editor", row = rect.row, col = rect.col,
    width = rect.width, height = rect.height, zindex = rect.zindex,
    border = "none", focusable = true, style = "minimal",
  }
end

function M.open_root(buf, rect, opts)
  local config = root_config(rect)
  config.noautocmd = opts and opts.noautocmd or nil
  local win = api.nvim_open_win(buf, false, config)
  vim.wo[win].winfixwidth = rect.presentation == "split"
  return win
end

function M.configure_root(win, rect)
  local config = api.nvim_win_get_config(win)
  local split = rect.presentation == "split"
  if split and config.relative == "" then
    if api.nvim_win_get_width(win) ~= rect.width then
      api.nvim_win_set_width(win, rect.width)
    end
  else
    local next_config = root_config(rect)
    local changed = false
    for key, value in pairs(next_config) do
      if config[key] ~= value then changed = true break end
    end
    if changed then api.nvim_win_set_config(win, next_config) end
  end
  vim.wo[win].winfixwidth = split
end

---Attach a child inside the edge root. A provider owns its buffer and mappings.
function M.ensure_region(parent, win, rect, opts)
  local cfg = {
    relative = "win", win = parent, row = rect.row, col = rect.col or 0,
    width = rect.width or api.nvim_win_get_width(parent),
    height = rect.height, zindex = opts.zindex or 47,
    focusable = opts.focusable == true, mouse = opts.mouse == true,
    style = "minimal", border = "none",
  }
  if win and api.nvim_win_is_valid(win) then
    local current = api.nvim_win_get_config(win)
    for key, value in pairs(cfg) do
      if current[key] ~= value then api.nvim_win_set_config(win, cfg); break end
    end
    return win, false
  end
  return api.nvim_open_win(opts.buffer(), opts.enter == true, cfg), true
end

local function line(value)
  return tostring(value or ""):gsub("[%c]", " ")
end

local function truncate(text, width, ellipsis)
  if width <= 0 then return "" end
  if vim.fn.strdisplaywidth(text) <= width then return text end
  if ellipsis then width = width - 1 end
  local low, high = 0, vim.fn.strchars(text, true)
  while low < high do
    local mid = math.ceil((low + high) / 2)
    if vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, mid, true)) <= width then
      low = mid
    else
      high = mid - 1
    end
  end
  return vim.fn.strcharpart(text, 0, low, true) .. (ellipsis and "…" or "")
end

local function set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
end

local function highlight(buf, row, first, last, group)
  if not group or last <= first then return end
  api.nvim_buf_set_extmark(buf, namespace, row, first, {
    end_col = last, hl_group = group,
  })
end

---Project common title and actions onto a three-row header.
---The returned regions contain one-indexed display column ranges.
function M.render_header(buf, width, title, actions, theme)
  theme = theme or {}
  if title == "" and actions and #actions == 1 then
    local text = truncate(line(actions[1].text), width)
    local pad = math.floor((width - vim.fn.strdisplaywidth(text)) / 2)
    set_lines(buf, { "", string.rep(" ", pad) .. text, "" })
    highlight(buf, 1, pad, pad + #text, theme.action)
    return { { id = actions[1].id, first = 1, last = width } }
  end
  local right = {}
  local reserved = 2
  for _, item in ipairs(actions or {}) do
    local text = line(item.text)
    local w = vim.fn.strdisplaywidth(text)
    if reserved + w + 2 <= width then
      reserved = reserved + w + 2
      right[#right + 1] = { text = text, width = w, id = item.id }
    end
  end
  if #right == 0 then reserved = 0 end
  local left = truncate("  " .. line(title), math.max(0, width - reserved))
  local text = left .. string.rep(" ", math.max(0, width - reserved - vim.fn.strdisplaywidth(left)))
  local regions = {}
  for _, item in ipairs(right) do
    local start = vim.fn.strdisplaywidth(text) + 1
    text = text .. "  " .. item.text
    regions[#regions + 1] = { id = item.id, first = start, last = start + item.width + 1 }
  end
  set_lines(buf, { "", text, "" })
  highlight(buf, 1, 0, #left, theme.identity)
  highlight(buf, 1, #left, #text, theme.action)
  return regions
end

function M.render_scope(buf, width, segments, theme)
  theme = theme or {}
  segments = type(segments) == "table" and segments or { segments or "" }
  local prefix = "  "
  if #segments > 1 then prefix = prefix .. table.concat(segments, " › ", 1, #segments - 1) .. " › " end
  local text = truncate(line(prefix .. (segments[#segments] or "")), math.max(width - 2, 0))
  set_lines(buf, { text })
  highlight(buf, 0, 0, math.min(#prefix, #text), theme.muted)
  highlight(buf, 0, math.min(#prefix, #text), #text, theme.current)
end

-- A node takes one row even when its children use three. Walk at most one
-- viewport back to keep the selected block intact when directories fold.
local function first_visible(entries, selected, top, height, rows)
  local function previous(last, first)
    local remaining = height - rows(last)
    while last > first and remaining >= rows(last - 1) do
      last = last - 1
      remaining = remaining - rows(last)
    end
    return last
  end
  top = math.max(1, math.min(top, selected))
  if #entries - top < height then top = math.min(top, previous(#entries, 1)) end
  return previous(selected, top)
end

---Project complete selection blocks and return row-to-entry hit regions.
---Badges keep their right edge when the title is truncated. Byte offsets
---style the buffer, while one-based cell ranges identify clickable badges.
function M.render_list(buf, entries, opts)
  local function rows(index)
    return (opts.height < 3 or opts.density == "tree" or entries[index].density == "tree") and 1 or 3
  end
  local selected = math.max(1, math.min(opts.selected or 1, #entries))
  local top = #entries > 0 and first_visible(entries, selected, opts.top or 1, opts.height, rows) or 1
  local lines, hits, marks, badges = {}, {}, {}, {}
  local center, cursor_col
  for index = top, #entries do
    local entry = entries[index]
    local count, first = rows(index), #lines + 1
    if #lines + count > opts.height then break end
    local focused = index == selected
    local rail = focused and not opts.rail and "▌" or ""
    if count == 3 then lines[first] = rail end
    local middle = #lines + 1
    -- Park the terminal cursor on the space after the rail. Neovim uses
    -- byte offsets here, even though the marker occupies one display cell.
    if focused then center, cursor_col = middle, #rail end
    local icon = line(entry.icon)
    local label = line(entry.name or entry.label or entry.id)
    local text, prefix, icon_start
    if opts.rail then
      icon_start = math.max(0, math.floor((opts.width - vim.fn.strdisplaywidth(icon)) / 2))
      text = string.rep(" ", icon_start) .. icon
    else
      local indent = (focused and rail or " ") .. " " .. line(entry.branch)
      icon_start = #indent
      prefix = indent .. (icon ~= "" and icon .. "  " or "")
      text = prefix .. label
    end
    local badge = (not opts.rail or entry.rail_badge) and line(entry.badge) or ""
    local limit = opts.width - (opts.rail and 1 or 2)
    local room = limit - vim.fn.strdisplaywidth(badge)
    local show_badge = badge ~= "" and room > vim.fn.strdisplaywidth(prefix or text) + (opts.rail and 0 or 2)
    text = truncate(text, show_badge and room - 1 or math.max(1, opts.rail and opts.width or limit), true)
    if not focused then marks[#marks + 1] = { middle - 1, 0, #text, entry.highlight } end
    if entry.icon_hl and icon ~= "" and text:sub(icon_start + 1, icon_start + #icon) == icon then
      marks[#marks + 1] = { middle - 1, icon_start, icon_start + #icon, entry.icon_hl }
    end
    if show_badge then
      text = text .. string.rep(" ", room - vim.fn.strdisplaywidth(text))
      marks[#marks + 1] = { middle - 1, #text, #text + #badge, entry.badge_hl or opts.muted }
      badges[middle] = { first = room + 1, last = limit }
      text = text .. badge
    end
    lines[middle] = text
    if count == 3 then
      local detail = line(entry.detail)
      local indent = prefix and vim.fn.strdisplaywidth(prefix) - vim.fn.strdisplaywidth(rail) or 0
      local suffix = prefix and detail ~= "" and (string.rep(" ", indent) .. detail) or ""
      lines[middle + 1] = truncate(rail .. suffix, math.max(1, opts.width - 2), true)
      marks[#marks + 1] = { middle, #rail, #lines[middle + 1], opts.muted }
    end
    for row = first, #lines do
      hits[row] = index
      if rail ~= "" then marks[#marks + 1] = { row - 1, 0, #rail, opts.accent } end
    end
  end
  if #lines == 0 then lines = { truncate("  " .. (opts.empty or "No items"), opts.width) } end
  set_lines(buf, lines)
  for row, index in ipairs(hits) do
    if index == selected and opts.highlight then
      api.nvim_buf_set_extmark(buf, namespace, row - 1, 0, {
        end_row = row, end_col = 0, hl_group = opts.highlight, hl_eol = true,
      })
    end
  end
  for _, mark in ipairs(marks) do highlight(buf, unpack(mark)) end
  return { top = top, selected = selected, center = center, cursor_col = cursor_col, hits = hits, badges = badges }
end

return M
