-- iter BF — picker/snacks_format adapter.
--
-- Verifies the formatting backend that lets volt drive snacks's own row
-- formatters (tree / lsp_symbol / git_status / file) without a live snacks
-- picker. Promotes the throwaway spike (spike_snacks_format.lua) into a
-- permanent regression harness against lua/picker/snacks_format.lua.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, tostring(detail))) end
end

-- snacks_format lives under the nvim config rtp; require directly.
package.path = package.path
  .. ";" .. vim.fn.expand("~/.config/nvim/lua/?.lua")
  .. ";" .. vim.fn.expand("~/.config/nvim/lua/?/init.lua")

local ok_mod, SF = pcall(require, "volt-picker.snacks_format")
check("module loads", ok_mod and type(SF) == "table", SF)
if not ok_mod then
  io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
  os.exit(1)
end

check("available()", SF.available() == true, "snacks formatting pipeline unavailable")

-- ── helper: does the extmark list carry a positioned highlight? ──
local function has_hl(extmarks, group_pat)
  for _, e in ipairs(extmarks or {}) do
    local g = e.hl_group
    if not g and e.virt_text then g = e.virt_text[1] and e.virt_text[1][2] end
    if type(g) == "string" and g:find(group_pat) then return true end
  end
  return false
end

-- ── CASE 1: tree formatter (the named blocker) ──
do
  local stub = SF.stub_for("lsp_symbols")
  check("tree: stub built", stub ~= nil, "nil stub")
  if stub then
    local root  = { text = "Root", name = "Root", kind = "Module", file = "/x.lua" }
    local child = { text = "child", name = "child", kind = "Function",
                    file = "/x.lua", parent = root, last = true, tree = true }
    local r = SF.format(stub, child, 80)
    check("tree: returns {text,extmarks}",
      r and type(r.text) == "string" and type(r.extmarks) == "table", r)
    check("tree: indent glyph present", r and r.text:find("[│├└]") ~= nil, r and r.text)
    check("tree: name in text", r and r.text:find("child") ~= nil, r and r.text)
    check("tree: emits extmarks", r and #r.extmarks > 0, r and #r.extmarks)
  end
end

-- ── CASE 2: lsp_symbol + match highlighting ──
do
  local stub = SF.stub_for("lsp_symbols")
  if stub then
    local item = { text = "child_fn", name = "child_fn", kind = "Function", file = "/x.lua" }
    local r = SF.format(stub, item, 80, "child")
    check("lsp_symbol: name in text", r and r.text:find("child_fn") ~= nil, r and r.text)
    check("lsp_symbol: kind icon extmark", r and #r.extmarks > 0, r and #r.extmarks)
    check("lsp_symbol: match highlight applied",
      r and has_hl(r.extmarks, "SnacksPickerMatch"), "no SnacksPickerMatch extmark")
  end
end

-- ── CASE 3: git_status formatter ──
do
  local stub = SF.stub_for("git_status")
  if stub then
    local item = { text = "M lua/x.lua", file = "lua/x.lua", status = "M " }
    local r = SF.format(stub, item, 80)
    check("git_status: filename in text", r and r.text:find("x%.lua") ~= nil, r and r.text)
    check("git_status: emits extmarks", r and #r.extmarks > 0, r and #r.extmarks)
  end
end

-- ── CASE 4: file formatter (baseline) ──
do
  local stub = SF.stub_for("files")
  if stub then
    local item = { text = "lua/picker/init.lua", file = "lua/picker/init.lua" }
    local r = SF.format(stub, item, 80, "init")
    check("file: path in text", r and r.text:find("init%.lua") ~= nil, r and r.text)
    check("file: emits extmarks", r and #r.extmarks > 0, r and #r.extmarks)
  end
end

-- ── CASE 5: stub cache returns same instance ──
do
  local a = SF.stub_for("files")
  local b = SF.stub_for("files")
  check("stub cache: same instance", a ~= nil and a == b, "stubs differ")
  SF.reset()
  local c = SF.stub_for("files")
  check("stub cache: reset() rebuilds", c ~= nil and c ~= a, "reset did not rebuild")
end

-- ── CASE 6: graceful nil handling ──
do
  local stub = SF.stub_for("files")
  check("format(nil item) → nil", SF.format(stub, nil, 80) == nil, "non-nil for nil item")
  check("format(nil stub) → nil", SF.format(nil, { text = "x" }, 80) == nil, "non-nil for nil stub")
end

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
