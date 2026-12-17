-- Read-only question and choice detail shared by select and input. No
-- request state lives here. Only a focused reader needs the entire document.
local api = vim.api
local heading = require("volt-picker.heading")
local ns = api.nvim_create_namespace("volt_question")
local M = {}

local function bar(width, label, keys, focused)
  keys = keys or {}
  local action = keys.toggle_preview and heading.key_label(keys.toggle_preview) .. " Hide" or ""
  if focused then action = "Esc  Back" end
  local read = heading.key_label(keys.toggle_focus) .. " Read  "
  local room = width - #label - 6
  if keys.toggle_focus and not focused and #action + #read <= room then action = read .. action end
  if #action > room then action = "" end
  return "  %#PickerChipNav#" .. label:gsub("%%", "%%%%") .. "%=" .. action:gsub("%%", "%%%%") .. "  "
end

function M.render(win, buf, question, choice, keys, focused)
  local width, height = api.nvim_win_get_width(win), api.nvim_win_get_height(win)
  local wo = vim.wo[win]
  local border = focused and "PickerPreviewBorderFocus" or "PickerPreviewBorder"
  wo.winhl = "Normal:PickerPreviewBg,NormalFloat:PickerPreviewBg,FloatBorder:" .. border
    .. ",SignColumn:PickerPreviewBg,WinBar:PickerPreviewBg,WinBarNC:PickerPreviewBg"
  wo.signcolumn, wo.wrap, wo.linebreak, wo.breakindent = "yes:1", true, false, false
  wo.smoothscroll, wo.scrolloff, wo.list, wo.showbreak = true, 0, false, ""
  local option = choice and choice.title or "Option"
  local title = question and "Question" or option
  wo.winbar = bar(width, title, keys, focused)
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
  -- Allow room for the bar, two blank rows, a gap and a three-row
  -- choice summary. A shorter question leaves more space for the choice.
  if question then append(question, choice and height - 7) end
  local question_rows = #lines - 1 + #pads
  if choice then
    if question then
      lines[#lines + 1] = ""
      section = #lines
      lines[section + 1] = option
    end
    append(choice.text, question and height - 5 - question_rows)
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
      end_col = #option, hl_group = "PickerChipNav",
    })
  end
  api.nvim_win_set_cursor(win, { 1, 0 })
end

return M
