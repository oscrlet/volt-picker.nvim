-- Public compatibility contract for the Snacks-backed adapter boundary.
-- Run: nvim --headless -i NONE -u tests/minimal_init.lua -c "set noswapfile" \
--   -c "lua dofile('tests/picker/snacks_adapter_spec.lua')" -c "qa!"

local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local ok, adapter = pcall(require, "volt-picker.adapters.snacks")
check("Snacks adapter is publicly loadable", ok and type(adapter) == "table", tostring(adapter))

if ok then
  for _, name in ipairs({
    "matcher", "async", "default_score", "source", "sources", "layouts",
    "diff", "format", "file_icon",
  }) do
    check("adapter exposes " .. name, type(adapter[name]) == "function", type(adapter[name]))
  end
end

local root = vim.fn.getcwd() .. "/lua/volt-picker"
local offenders = {}
for _, path in ipairs(vim.fn.globpath(root, "**/*.lua", false, true)) do
  if not path:find("/adapters/snacks/") and not path:match("/adapters/snacks%.lua$") then
    for lnum, line in ipairs(vim.fn.readfile(path)) do
      if line:match("require%s*%(%s*['\"]snacks%.picker") then
        offenders[#offenders + 1] = path:gsub(root .. "/", "") .. ":" .. lnum
      end
    end
  end
end
check("Snacks picker internals are confined to the adapter", #offenders == 0,
  table.concat(offenders, ", "))

io.write(("%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then vim.cmd("cquit 1") end
