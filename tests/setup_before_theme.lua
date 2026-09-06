-- setup is configuration, not a request to initialize rendering/highlights.
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.opt.rtp:append(vim.fn.stdpath('data') .. '/lazy/snacks.nvim')
vim.api.nvim_set_hl(0, 'PickerInputBorder', { fg = '#123456', bg = '#123456' })
local before = vim.api.nvim_get_hl(0, { name = 'PickerInputBorder', link = false })
require('volt-picker').setup({ navigation = { up = 'i', down = 'k' } })
assert(vim.deep_equal(before, vim.api.nvim_get_hl(0, { name = 'PickerInputBorder', link = false })),
  'configuring keys before the theme must not initialize derived highlight colors')
print('Volt configuration before theme: ok')
