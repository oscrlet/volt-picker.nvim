local M = {}
local namespace = vim.api.nvim_create_namespace("volt_picker_jump")

function M.buffer(item)
  if type(item.buf) == "number" and vim.api.nvim_buf_is_valid(item.buf)
      and vim.api.nvim_buf_is_loaded(item.buf) then
    if not item.file or vim.fs.normalize(vim.api.nvim_buf_get_name(item.buf))
        == vim.fs.normalize(item.file) then
      return item.buf
    end
  end
  if item.file then
    local buffer = vim.fn.bufnr(item.file)
    if buffer ~= -1 and vim.api.nvim_buf_is_loaded(buffer) then return buffer end
  end
end

function M.highlight(buffer, position, end_position, highlight_namespace)
  if not position or not vim.api.nvim_buf_is_valid(buffer) then return end
  local row = math.max(0, math.min(position[1] - 1, vim.api.nvim_buf_line_count(buffer) - 1))
  vim.api.nvim_buf_clear_namespace(buffer, highlight_namespace, 0, -1)
  vim.api.nvim_buf_set_extmark(buffer, highlight_namespace, row, 0, {
    line_hl_group = "PickerPreviewTarget",
    hl_eol = true,
    priority = 200,
  })
  if end_position and end_position[1] == position[1]
      and end_position[2] > position[2] then
    local line = vim.api.nvim_buf_get_lines(buffer, row, row + 1, false)[1] or ""
    local column = math.min(position[2], #line)
    local end_column = math.min(end_position[2], #line)
    if end_column <= column then return end
    vim.api.nvim_buf_set_extmark(buffer, highlight_namespace, row, column, {
      end_row = row,
      end_col = end_column,
      hl_group = "IncSearch",
      priority = 210,
      strict = false,
    })
  end
end

function M.jump(item, window)
  if window and vim.api.nvim_win_is_valid(window) then
    vim.api.nvim_set_current_win(window)
  else
    window = vim.api.nvim_get_current_win()
  end
  local buffer = M.buffer(item)
  if buffer then
    if vim.api.nvim_win_get_buf(window) ~= buffer then
      vim.api.nvim_win_set_buf(window, buffer)
    end
  elseif item.file then
    vim.cmd("edit " .. vim.fn.fnameescape(item.file))
    buffer = vim.api.nvim_get_current_buf()
  else
    return
  end
  if item.pos then
    local row = math.max(1, math.min(item.pos[1] or 1, vim.api.nvim_buf_line_count(buffer)))
    vim.api.nvim_win_set_cursor(window, { row, math.max(0, item.pos[2] or 0) })
    vim.api.nvim_win_call(window, function() vim.cmd("normal! zvzz") end)
    M.highlight(buffer, item.pos, item.end_pos, namespace)
    local marks = vim.api.nvim_buf_get_extmarks(buffer, namespace, 0, -1, {})
    vim.defer_fn(function()
      if not vim.api.nvim_buf_is_valid(buffer) then return end
      for _, mark in ipairs(marks) do
        vim.api.nvim_buf_del_extmark(buffer, namespace, mark[1])
      end
    end, 1500)
  end
end

return M
