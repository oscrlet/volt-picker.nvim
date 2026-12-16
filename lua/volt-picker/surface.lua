-- Renderer-facing capability. Window storage stays inside Volt.
local M={}
local function windows(view)
  local result={}
  for key,win in pairs(type(view)=='table' and view.ui or {}) do
    if type(key)=='string' and key:match('_win$') and type(win)=='number'
        and vim.api.nvim_win_is_valid(win) then result[#result+1]=win end
  end
  return result
end
function M.raise(view,floor)
  floor=tonumber(floor) or 50
  local raised=false
  for _,win in ipairs(windows(view)) do
    local config=vim.api.nvim_win_get_config(win)
    local current=config.zindex or 50
    if config.relative~='' and current<floor then
      local previous=type(view)=='table' and view._surface_floor or 50
      local base=current>=previous and previous or 50
      vim.api.nvim_win_set_config(win,{zindex=floor+math.max(0,current-base)})
      raised=true
    end
  end
  if raised then view._surface_floor=floor end
  return raised
end
function M.info(view)
  local ui=type(view)=='table' and view.ui
  local input=type(ui)=='table' and ui.input_win
  if not input or not vim.api.nvim_win_is_valid(input) then return nil end
  local config=vim.api.nvim_win_get_config(input)
  if config.relative=='' then return nil end
  local origin=math.max(0,math.floor(tonumber(config.row) or 0)-1)
  local top=origin
  if ui.status_left_win and vim.api.nvim_win_is_valid(ui.status_left_win) then
    top=math.min(top,math.max(0,math.floor(tonumber(vim.api.nvim_win_get_config(ui.status_left_win).row) or top)))
  end
  local highest=0
  for _,win in ipairs(windows(view)) do
    highest=math.max(highest,vim.api.nvim_win_get_config(win).zindex or 0)
  end
  local width=math.floor(tonumber(ui.total_width) or 0)
  local height=math.floor(tonumber(ui.height) or 0)+origin-top
  return {input_window=input,windows=windows(view),zindex=highest,envelope=width>0 and height>0 and {
    row=top,col=math.max(0,math.floor(tonumber(config.col) or 0)),
    width=math.min(width,vim.o.columns),height=math.min(height,math.max(vim.o.lines-top-1,1)),
  } or nil}
end
function M.enter_input(win, append)
  -- Teardown may still be leaving Insert. Run before queued typing, but
  -- check ownership at execution time in case the request already expired.
  vim.cmd("stopinsert")
  local command = ("<Cmd>if win_getid() == %d && bufnr() == %d | startinsert%s | endif<CR>")
    :format(win, vim.api.nvim_win_get_buf(win), append and "!" or "")
  vim.api.nvim_feedkeys(vim.keycode(command), "ni", false)
end

return M
