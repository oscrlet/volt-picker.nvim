-- Regression: an in-place swap from a custom-item layer (a router menu / the
-- Everything catalog, which render via format_item) into a snacks SOURCE must
-- render that source through its own snacks_format — same as a fresh build.
-- The in-place path used to leave snacks_format unset AND keep the parent's
-- format_item, so e.g. git_log LOOKED different depending on whether it was
-- reached from the Git menu vs Everything (one fresh-built, one in-place).
--
-- Run: nvim --headless -c "lua dofile('tests/picker/inplace_snacks_format_spec.lua')" -c "qa!"
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end
local function reload()
  for k in pairs(package.loaded) do
    if k == "volt-picker" or k:sub(1, 12) == "volt-picker." then package.loaded[k] = nil end
  end
  return require("volt-picker")
end

-- Stub the snacks bridge so we don't need snacks loaded; we only assert how
-- the row renderer is wired, not the rows themselves.
local Finders = require("volt-picker.finders")
local orig = Finders.snacks_async
Finders.snacks_async = function(_, _, _, on_done)
  if on_done then on_done() end
  return function() end
end

local P = reload()
-- A custom-item parent layer (menu): renders via a format_item function.
P.open("custom", {
  items  = { { text = "Log" }, { text = "Status" } },
  format = function(it) return { { it.text } } end,
  _test_no_wait = true,
})
check("precondition: parent uses a custom format_item",
  type(P._session.ui.format) == "function", "no format fn at build")
check("precondition: no snacks_format yet", P._session.ui.snacks_format == nil,
  "got " .. tostring(P._session.ui.snacks_format))

-- In-place swap into a snacks source (no native volt finder → snacks bridge).
P.apply(P.active_view_id(), "git_log", { _test_no_wait = true }, nil,
  { container = "reuse" })

check("source swap applies the source's snacks_format",
  P._session.ui.snacks_format == "git_log",
  "got " .. tostring(P._session.ui.snacks_format))
check("source swap clears the stale parent format_item",
  P._session.ui.format == nil,
  "format_item leaked: " .. tostring(P._session.ui.format))

if P._session and P._session.teardown then pcall(P._session.teardown) end
Finders.snacks_async = orig
io.write(("%d/%d PASS\n"):format(pass, pass + fail))
