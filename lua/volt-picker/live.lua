-- A live source owns matching and ranking. Each publish replaces its previous
-- result set. Keep an explicitly selected row stable as later pages arrive.
local M = {}

function M.bind(view, opts)
  local state, ui = view.state, view.ui
  local restore = opts.selected_id
  local function query(pattern)
    if state.torn_down then return end
    if state.cancel_finder then state.cancel_finder() end
    local cancel, cancelled, first_selection
    state.cancel_finder = function()
      cancelled = true
      if cancel then cancel() end
    end
    state.items = {}
    view.matcher:abort()
    view.matcher:reset()
    ui:set_matched({})
    local function publish(items, initial)
      if cancelled or state.torn_down or ui:get_pattern() ~= pattern then return end
      local selected = ui:get_selected()
      local key = selected and not selected.disabled and selected.id
      if not key or key == first_selection then key = restore or initial or key end
      local matched = {}
      for i, item in ipairs(items) do
        item.idx = i
        matched[i] = { item = item, score = 0, positions = item.positions or {} }
        if key and key == item.id then ui.cursor, restore = i, nil end
      end
      state.items = items
      ui:set_matched(matched)
      if not first_selection and ui:get_selected() and not ui:get_selected().disabled then
        first_selection = ui:get_selected().id
      end
    end
    vim.schedule(function()
      if cancelled or state.torn_down then return end
      cancel = opts.live_finder(pattern, publish)
      if cancelled and cancel then cancel() end
    end)
  end
  view.on_pattern_change = query
  ui:on_pattern_change(query)
  query(ui:get_pattern())
  view.refresh_dispatch = { live_finder = true }
  return { custom_finder = true, live = true }
end

return M
