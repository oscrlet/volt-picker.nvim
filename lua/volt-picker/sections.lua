-- A stable introduction followed by the selected item. Focus reveals both in full.
local api = vim.api
local heading = require("volt-picker.heading")
local ns = api.nvim_create_namespace("volt_sections")
local M = {}

function M.render(win, buf, intro, detail, focused)
  local width, height = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
  local wo = vim.wo[win]
  local border = focused and "PickerPreviewBorderFocus" or "PickerPreviewBorder"
  wo.winhl = "Normal:PickerPreviewBg,NormalFloat:PickerPreviewBg,FloatBorder:" .. border
    .. ",SignColumn:PickerPreviewBg,WinBar:PickerPreviewBg,WinBarNC:PickerPreviewBg"
  wo.signcolumn, wo.wrap, wo.linebreak, wo.breakindent = "yes:1", true, false, false
  wo.smoothscroll, wo.scrolloff, wo.list, wo.showbreak = true, 0, false, ""
  wo.winbar = ""
  wo.fillchars = "eob: ,lastline:."

  -- Pad a soft wrap to the next display row without inserting spaces or
  -- hard breaks into the source text. The sign column takes two cells.
  local lines, section, pads = { "" }, nil, {}
  local room = math.max(2, width - 4)
  local function append(text, limit)
    local remaining = not focused and limit and math.max(1, limit) or math.huge
    local parts = vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })
    for i, line in ipairs(parts) do
      local pos = 0
      repeat
        local rest = line:sub(pos + 1)
        local piece = heading.prefix(rest, room)
        local last = #piece == #rest or piece == ""
        remaining = remaining - 1
        if remaining == 0 and (not last or i < #parts) then
          lines[#lines + 1] = line:sub(1, pos) .. vim.trim(heading.prefix(rest, room - 1)) .. "…"
          return
        end
        if last then break end
        if #piece + 1 < #rest and rest:sub(#piece + 1, #piece + 1) == " " then piece = piece .. " " end
        pos = pos + #piece
        pads[#pads + 1] = { #lines, pos, width - 2 - api.nvim_strwidth(piece) }
      until pos >= #line
      lines[#lines + 1] = line
    end
  end
  -- Leave a gap, a section label and three rows of detail on short grids.
  append(intro, detail and height - 6)
  if detail then
    lines[#lines + 1] = ""
    if detail.title then
      section = #lines
      lines[section + 1] = detail.title
    end
    append(detail.text, height - #lines - #pads - 1)
  end
  local bo = vim.bo[buf]
  bo.readonly, bo.modifiable = false, true
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  bo.modified, bo.modifiable, bo.readonly = false, false, true
  for _, pad in ipairs(pads) do
    api.nvim_buf_set_extmark(buf, ns, pad[1], pad[2], {
      virt_text = { { string.rep(" ", pad[3]) } }, virt_text_pos = "inline",
    })
  end
  if section then
    api.nvim_buf_set_extmark(buf, ns, section, 0, {
      end_col = #detail.title, hl_group = "PickerChipNav",
    })
  end
  api.nvim_win_set_cursor(win, { 1, 0 })
end

return M
