-- Public preview-provider contract. Keep provider decisions renderer-neutral:
-- UI may use Snacks fancy diff, Treesitter, or plain text without changing
-- the observable item -> preview descriptor seam asserted here.

local provider = require("volt-picker.preview_provider")
local pass, fail = 0, 0

local function check(name, ok, detail)
  if ok then
    pass = pass + 1
  else
    fail = fail + 1
    io.write("FAIL " .. name .. ": " .. tostring(detail) .. "\n")
  end
end

local patch = table.concat({
  "diff --git a/lua/a.lua b/lua/a.lua",
  "--- a/lua/a.lua",
  "+++ b/lua/a.lua",
  "@@ -1 +1 @@",
  "-old",
  "+new",
}, "\n")

local resolved = provider.resolve({
  file = "lua/a.lua",
  diff = patch,
  pos = { 1, 0 },
})
check("git diff item uses its patch", vim.deep_equal(resolved, {
  kind = "diff",
  text = patch,
  ft = "git",
}), vim.inspect(resolved))

local help = provider.resolve({
  file = "/runtime/doc/options.txt",
  search = "/\\V*'number'*",
  tag = "'number'",
  ft = "vim",
})
check("help item preserves its tag target", vim.deep_equal(help, {
  kind = "file",
  file = "/runtime/doc/options.txt",
  search = "/\\V*'number'*",
  ft = "help",
}), vim.inspect(help))

local supplied = { text = "# Summary\nUseful details", ft = "markdown" }
local item_preview = provider.resolve({ preview = supplied })
check("Snacks item.preview passes through", vim.deep_equal(item_preview, {
  kind = "text",
  text = supplied.text,
  ft = supplied.ft,
}), vim.inspect(item_preview))

local commit = provider.resolve({
  commit = "abc1234",
  cwd = "/repo",
  files = { "lua/a.lua", "lua/b.lua" },
})
check("git commit delegates to git show", vim.deep_equal(commit, {
  kind = "command",
  argv = {
    "git", "-C", "/repo", "--no-pager", "show", "abc1234", "--",
    "lua/a.lua", "lua/b.lua",
  },
  ft = "git",
  fancy_diff = true,
}), vim.inspect(commit))

local diagnostic_buf = vim.api.nvim_create_buf(false, true)
local diagnostic = provider.resolve({
  file = "/repo/lua/a.lua",
  buf = diagnostic_buf,
  pos = { 41, 3 },
  severity = vim.diagnostic.severity.ERROR,
  comment = "undefined global",
})
check("diagnostic keeps file and target position", vim.deep_equal(diagnostic, {
  kind = "file",
  file = "/repo/lua/a.lua",
  pos = { 41, 3 },
}), vim.inspect(diagnostic))
vim.api.nvim_buf_delete(diagnostic_buf, { force = true })

local function summary(ctx) ctx.preview:set_lines({ "summary" }) end
local custom = provider.resolve({ target_node = "help", text = "Help" }, {
  preview_fn = summary,
})
check("custom summary keeps the router preview callback", custom
  and custom.kind == "callback" and custom.fn == summary,
  vim.inspect(custom))

local buffer = vim.api.nvim_create_buf(false, true)
local line_item = provider.resolve({ buf = buffer, pos = { 2, 0 }, text = "line" })
check("Lines item keeps its live buffer", vim.deep_equal(line_item, {
  kind = "buffer",
  buf = buffer,
  pos = { 2, 0 },
}), vim.inspect(line_item))
local unnamed = provider.resolve({ file = "", buf = buffer, pos = { 2, 0 } })
check("unnamed diagnostics fall back to their live buffer",
  unnamed and unnamed.kind == "buffer" and unnamed.buf == buffer,
  vim.inspect(unnamed))
vim.api.nvim_buf_delete(buffer, { force = true })

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then error("preview provider spec failed") end
