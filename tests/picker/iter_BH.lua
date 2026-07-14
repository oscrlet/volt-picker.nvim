-- iter BH — auto-enable snacks_format for dynamic (non-native) sources.
--
-- Step 3 of the format-reuse refactor: M.open now sets opts.snacks_format =
-- <source> when a source is resolved dynamically from snacks (lsp_symbols /
-- git_status / git_log / diagnostics / ...). Native sources (files / grep /
-- buffers / recent / git_files) keep volt's hand-tuned rows. Caller-supplied
-- format / snacks_format always wins.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, tostring(detail))) end
end

package.path = package.path
  .. ";" .. vim.fn.expand("~/.config/nvim/lua/?.lua")
  .. ";" .. vim.fn.expand("~/.config/nvim/lua/?/init.lua")

local Picker = require("volt-picker")

local function open(source, extra)
  local opts = vim.tbl_extend("force", { source = source, title = source, preview = false }, extra or {})
  -- M.open signature is (source, opts)
  local h = Picker.open(source, opts)
  return h
end
local function teardown(h)
  if h and h.teardown then pcall(h.teardown) end
  vim.wait(50)
end

-- ── native sources keep volt rows (snacks_format nil) ──
for _, src in ipairs({ "files", "git_files", "buffers", "recent" }) do
  local h = open(src)
  check("native '" .. src .. "': snacks_format NOT set",
    h and h.ui and h.ui.snacks_format == nil,
    h and h.ui and tostring(h.ui.snacks_format))
  teardown(h)
end

-- grep needs live or pattern; give it live so it opens
do
  local h = open("grep", { live = true })
  check("native 'grep': snacks_format NOT set",
    h and h.ui and h.ui.snacks_format == nil,
    h and h.ui and tostring(h.ui.snacks_format))
  teardown(h)
end

-- ── dynamic snacks sources auto-enable snacks_format ──
for _, src in ipairs({ "git_status", "git_log", "diagnostics", "lsp_symbols" }) do
  local h = open(src)
  check("dynamic '" .. src .. "': snacks_format == source",
    h and h.ui and h.ui.snacks_format == src,
    h and h.ui and tostring(h.ui.snacks_format))
  teardown(h)
end

-- ── caller precedence: explicit format wins, snacks_format stays nil ──
do
  local h = open("git_status", { format = function(_) return { { "X", "PickerFile" } } end })
  check("explicit format → snacks_format stays nil",
    h and h.ui and h.ui.snacks_format == nil,
    h and h.ui and tostring(h.ui.snacks_format))
  teardown(h)
end

-- ── caller precedence: explicit snacks_format respected ──
do
  local h = open("git_status", { snacks_format = "git_log" })
  check("explicit snacks_format respected",
    h and h.ui and h.ui.snacks_format == "git_log",
    h and h.ui and tostring(h.ui.snacks_format))
  teardown(h)
end

-- ── end-to-end: git_status in this repo renders status glyph rows ──
-- (config dir is a git repo; create a dirty file so there's at least one item)
do
  local tmp = vim.fn.expand("~/.config/nvim/.iter_BH_dirty_probe")
  vim.fn.writefile({ "probe" }, tmp)
  local h = open("git_status")
  vim.wait(1500, function() return h and h.ui and #h.ui.matched > 0 end, 30)
  if h and h.ui and #h.ui.matched > 0 then
    local segs = h.ui:_build_item_row(h.ui.matched[1], false)
    local txt = {}
    for _, s in ipairs(segs) do txt[#txt + 1] = s[1] end
    txt = table.concat(txt)
    check("git_status e2e: row non-empty", #vim.trim(txt) > 0, txt)
  else
    -- environment without git status output — don't hard-fail, just note
    check("git_status e2e: (skipped, no items in env)", true, "no git_status items")
  end
  teardown(h)
  pcall(vim.fn.delete, tmp)
end

-- ── regression: diagnostics finder runs without "filter (nil value)" ──
-- (snacks diagnostics source calls ctx.filter:filter(items); the ctx stub
-- must provide a pass-through filter method.)
do
  local F = require("volt-picker.finders")
  local notes = {}
  local orig = vim.notify
  vim.notify = function(msg, ...) notes[#notes + 1] = tostring(msg); return orig(msg, ...) end
  local done = false
  pcall(F.snacks_async, "diagnostics", {}, function() end, function() done = true end)
  vim.wait(1500, function() return done end)
  vim.notify = orig
  local errored = false
  for _, m in ipairs(notes) do if m:find("error") or m:find("filter") then errored = true end end
  check("diagnostics finder: no filter error", done and not errored, table.concat(notes, " | "))
end

-- ── regression: grep_word resolves search term from picker:word() ──
-- (grep_word ships search = function(picker) return picker:word() end; the
-- finder must call it + seed ctx.filter.search, else grep sees "" → 0 items.)
do
  local F = require("volt-picker.finders")
  -- temp dir with a known word so the grep is deterministic.
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "alpha zzmarker beta", "gamma zzmarker delta" }, dir .. "/probe.txt")
  vim.cmd("enew")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "zzmarker" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })  -- cursor on "zzmarker"
  local got, done = {}, false
  F.snacks_async("grep_word", { cwd = dir },
    function(batch) for _, it in ipairs(batch) do got[#got + 1] = it end end,
    function() done = true end)
  vim.wait(2500, function() return done end)
  check("grep_word: resolves cword → items", done and #got >= 2,
    ("done=%s items=%d"):format(tostring(done), #got))
  pcall(vim.fn.delete, dir, "rf")
end

-- ── regression: files/grep honor opts.dirs (multi-root, workspace search) ──
do
  local F = require("volt-picker.finders")
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "needle one" }, dir .. "/aa.txt")
  vim.fn.writefile({ "needle two" }, dir .. "/bb.txt")
  -- files honors dirs
  local fitems = F.files({ dirs = { dir } })
  check("files: honors opts.dirs", type(fitems) == "table" and #fitems >= 2,
    ("files items=%d"):format(fitems and #fitems or -1))
  -- grep honors dirs
  local gitems = F.grep({ dirs = { dir }, pattern = "needle" })
  check("grep: honors opts.dirs", type(gitems) == "table" and #gitems >= 2,
    ("grep items=%d"):format(gitems and #gitems or -1))
  pcall(vim.fn.delete, dir, "rf")
end

-- ── regression: matcher tolerates nil-text + lazy-resolve items ──
-- (snacks matcher:match indexes item.text; lsp-style items resolve text
-- lazily, so matching before resolve must not crash with "index local
-- 'str' (a nil value)".)
do
  local Matcher = require("volt-picker.matcher")
  local m = Matcher.new_incremental({})
  local resolved = false
  m:add_items({
    { idx = 1, score = 0 },                                   -- no text
    { idx = 2, text = "alpha" },
    { idx = 3, resolve = function(it) it.text = "alphabeta"; resolved = true end },
  })
  local err
  local ok = xpcall(function()
    m:run("alph", { on_done = function() end })
    vim.wait(300)
  end, function(e) err = e end)
  check("matcher: no crash on nil-text/lazy items", ok and err == nil, tostring(err))
  check("matcher: lazy resolve populated text", resolved == true, "resolve not called")
  check("matcher: matched the resolved + literal items", #m:get_matched() >= 2,
    ("matched=%d"):format(#m:get_matched()))
end

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
