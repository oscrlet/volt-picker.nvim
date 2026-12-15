vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.o.columns, vim.o.lines, vim.o.laststatus, vim.o.cmdheight = 148, 34, 3, 0
local api = vim.api
local drawer = require("volt-picker.drawer")
local both = {
  left = { visibility = "expanded", presentation = "split" },
  right = { visibility = "expanded", presentation = "split" },
}
local wide = drawer.arrange(148, 34, both)
assert(wide.left.col == 0 and wide.right.col == 105)
assert(wide.left.width == 43 and wide.right.width == 43)
assert(wide.left.body_row == 4 and wide.left.body_height == 29)
for _, presentation in ipairs({ "split", "float" }) do
  local layout = drawer.arrange(148, 34, {
    left = { visibility = "expanded", presentation = presentation, scope = false },
    right = both.right,
  })
  assert(layout.left.scope_height == 0 and layout.left.body_row == 3 and layout.left.body_height == 30)
  assert(layout.right.scope_height == 1 and layout.right.body_row == 4 and layout.right.body_height == 29)
end
assert(148 - wide.left.reserved - wide.right.reserved == 60)
local narrow = drawer.arrange(90, 34, both)
assert(narrow.left.visibility == "rail" and narrow.left.width == 8)
assert(narrow.right.visibility == "expanded" and narrow.right.presentation == "split")
assert(both.left.visibility == "expanded")
local tiny = drawer.arrange(56, 34, both)
assert(tiny.left.visibility == "hidden" and tiny.right.presentation == "float")
local canvas = api.nvim_get_current_win()
local left = drawer.open_root(api.nvim_create_buf(false, true), wide.left)
local right = drawer.open_root(api.nvim_create_buf(false, true), wide.right)
assert(api.nvim_win_get_width(canvas) == 60)
assert(vim.deep_equal(api.nvim_win_get_position(left), { 0, 0 }))
assert(vim.deep_equal(api.nvim_win_get_position(right), { 0, 105 }))
local body = drawer.ensure_region(right, nil, { row = 4, height = 29 }, {
  buffer = function() return api.nvim_create_buf(false, true) end,
  focusable = true,
})
assert(api.nvim_win_get_config(body).win == right)
drawer.configure_root(right, drawer.resolve(148, 34, { side = "right" }))
assert(api.nvim_win_get_config(right).relative == "editor")
assert(api.nvim_win_get_config(body).win == right)
local buf = api.nvim_win_get_buf(body)
local view = drawer.render_list(buf, {
  { id = "a", name = "步入 test", detail = "metadata" }, { id = "b", name = "second" },
}, { width = 12, height = 5, selected = 1, highlight = "Visual" })
assert(view.center == 2 and view.hits[3] == 1 and not view.hits[4])
assert(api.nvim_buf_line_count(buf) == 3)
local regions = drawer.render_header(buf, 12, "两个字符 long", { { id = "hide", text = ">" } }, {})
assert(regions[1].last == 10)
assert(vim.fn.strdisplaywidth(api.nvim_buf_get_lines(buf, 1, 2, false)[1]) <= 12)
print("Volt drawer geometry, native root and list projection: ok")
