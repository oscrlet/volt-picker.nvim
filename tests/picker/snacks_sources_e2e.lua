-- End-to-end probe of every snacks picker source driven through the volt
-- finder path (require("volt-picker.finders").snacks_async). Reports, per source:
--   FALLBACK <name>     source is in picker.FALLBACK_SOURCES — skipped; will
--                       open real Snacks.picker at runtime (not a volt error)
--   ERR <name>: <msg>   non-fallback finder raised an error
--   EMPTY <name>        finder ran but produced 0 items
--   OK <name> (<n>)     finder produced items
--
-- Run:  nvim --headless -c "luafile tests/picker/snacks_sources_e2e.lua" -c "qa!"
-- ERR=0 is the success target; FALLBACK sources are expected/classified separately.

local ok_f, Finders = pcall(require, "volt-picker.finders")
local ok_s, sources = pcall(require, "snacks.picker.config.sources")
if not ok_f or not ok_s then
  print("HARNESS-FAIL: missing picker.finders or snacks sources")
  return
end

-- Import the canonical fallback set from the picker module itself so this
-- harness stays in sync without a separate list to maintain.
local ok_p, Picker = pcall(require, "volt-picker")
local FALLBACK_SOURCES = (ok_p and type(Picker.FALLBACK_SOURCES) == "table")
    and Picker.FALLBACK_SOURCES or {}

-- meta-meta sources excluded from the Everything catalog too
local SKIP = {
  pickers = true, picker_actions = true, picker_format = true,
  picker_layouts = true, picker_preview = true,
}

local names = {}
for name, spec in pairs(sources) do
  if type(spec) == "table" and spec.finder and not SKIP[name] then
    names[#names + 1] = name
  end
end
table.sort(names)

local report = {}
local n_err, n_empty, n_ok, n_fallback = 0, 0, 0, 0

for _, name in ipairs(names) do
  -- Fallback sources must NOT be driven through the volt finder path.
  -- Classify them as FALLBACK and skip driving their finder.
  if FALLBACK_SOURCES[name] then
    n_fallback = n_fallback + 1
    report[#report + 1] = ("FALLBACK %-26s"):format(name)
  else
    local items, done = {}, false
    local _, err = Finders.snacks_async(name, { pattern = "a" },
      function(batch) for _, it in ipairs(batch) do items[#items + 1] = it end end,
      function() done = true end)
    -- give async finders (vim.system / coroutine) a moment
    vim.wait(800, function() return done end)
    if err then
      n_err = n_err + 1
      report[#report + 1] = ("ERR   %-26s %s"):format(name, tostring(err):gsub("\n", " "))
    elseif #items == 0 then
      n_empty = n_empty + 1
      report[#report + 1] = ("EMPTY %-26s"):format(name)
    else
      n_ok = n_ok + 1
      report[#report + 1] = ("OK    %-26s (%d)"):format(name, #items)
    end
  end
end

print("===== snacks source e2e (volt finder path) =====")
for _, line in ipairs(report) do print(line) end
print(("===== total=%d  OK=%d  EMPTY=%d  FALLBACK=%d  ERR=%d ====="):format(
  #names, n_ok, n_empty, n_fallback, n_err))
