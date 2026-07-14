-- iter AY — dynamic snacks source dispatch + grep auto-live.
--
-- Walks each router source string under cfg.backend = "volt" and asserts
-- the volt picker opens, items appear (or the source is documented as
-- inherently empty in headless mode), and no "unknown source" error fires.
local pass, fail = 0, 0
local function check(name, ok, detail)
  if ok then pass = pass + 1; io.write(("PASS  %s\n"):format(name))
  else fail = fail + 1; io.write(("FAIL  %s  -- %s\n"):format(name, detail or "")) end
end

local api = vim.api

-- Make router require()-able.
local router_path
for _, p in ipairs({
  "/Users/bytedance/code/neovim/plugins/router.nvim",
  vim.fn.expand("~/.local/share/nvim/lazy/router.nvim"),
}) do
  if vim.fn.isdirectory(p) == 1 then router_path = p; break end
end
assert(router_path, "router.nvim not found")
vim.opt.rtp:prepend(router_path)
package.path = package.path
  .. ";" .. router_path .. "/lua/?.lua"
  .. ";" .. router_path .. "/lua/?/init.lua"

local config  = require("router.config")
local backend = require("router.backend")
config.setup({ backend = "volt" })

-- Capture warnings (vim.notify) so we can fail the test if any source
-- triggers "unknown source" or "grep requires pattern".
local notifications = {}
local orig_notify = vim.notify
vim.notify = function(msg, level, opts)
  notifications[#notifications + 1] = tostring(msg)
  return orig_notify(msg, level, opts)
end

-- Open helper: returns handle. Some sources stream slowly; wait up to
-- 1200ms for items, then check.
local function open_source(source, extra_opts)
  notifications = {}
  local opts = vim.tbl_extend("force", { source = source, title = source }, extra_opts or {})
  local h = backend.pick(opts)
  vim.wait(1200, function()
    return h and h.ui and (#h.ui.matched > 0)
  end, 20)
  return h
end

local function teardown(h)
  if h and h.teardown then pcall(h.teardown) end
  vim.wait(80)
end

local function had_unknown_or_pattern_warn()
  for _, msg in ipairs(notifications) do
    if msg:find("unknown source", 1, true)
       or msg:find("grep requires", 1, true) then
      return true, msg
    end
  end
  return false
end

-- ─── Files (baseline regression) ─────────────────────────────────────
do
  local h = open_source("files")
  check("files: opens", h ~= nil and h.ui ~= nil)
  check("files: items present", h and #h.ui.matched > 0,
        ("matched=%d"):format(h and #h.ui.matched or -1))
  local bad, msg = had_unknown_or_pattern_warn()
  check("files: no warn", not bad, msg)
  teardown(h)
end

-- ─── Grep auto-live (regression for the user-reported bug) ──────────
do
  local h = open_source("grep")
  -- Live mode: no items until user types; just verify open + no warn.
  check("grep: opens (live default)", h ~= nil and h.ui ~= nil)
  local bad, msg = had_unknown_or_pattern_warn()
  check("grep: no 'requires pattern' warn (auto-live)", not bad, msg)
  teardown(h)
end

-- ─── Buffers / recent ───────────────────────────────────────────────
for _, src in ipairs({ "buffers", "recent" }) do
  local h = open_source(src)
  check(src .. ": opens", h ~= nil and h.ui ~= nil)
  local bad, msg = had_unknown_or_pattern_warn()
  check(src .. ": no warn", not bad, msg)
  teardown(h)
end

-- ─── Git subtree ────────────────────────────────────────────────────
-- log / status / branches / stash / diff. In a clean repo the lists
-- may be small but should be non-nil; we only assert "opens + no warn".
for _, src in ipairs({ "git_log", "git_status", "git_branches", "git_stash", "git_diff", "git_files" }) do
  local h = open_source(src)
  check(src .. ": opens", h ~= nil and h.ui ~= nil)
  local bad, msg = had_unknown_or_pattern_warn()
  check(src .. ": no warn", not bad, msg)
  teardown(h)
end

-- ─── LSP (workspace_symbols) ────────────────────────────────────────
-- Headless: no LSP attached → expected empty matched list, but it
-- must open and NOT emit "unknown source".
do
  local h = open_source("lsp_workspace_symbols")
  check("lsp_workspace_symbols: opens", h ~= nil and h.ui ~= nil)
  local bad, msg = had_unknown_or_pattern_warn()
  check("lsp_workspace_symbols: no 'unknown source' warn", not bad, msg)
  teardown(h)
end

-- ─── Diagnostics ────────────────────────────────────────────────────
do
  local h = open_source("diagnostics")
  check("diagnostics: opens", h ~= nil and h.ui ~= nil)
  local bad, msg = had_unknown_or_pattern_warn()
  check("diagnostics: no warn", not bad, msg)
  teardown(h)
end

-- ─── Utility (lines / marks / notifications / pickers / highlights) ─
-- `lines` requires a current buffer; the headless scratch buffer works.
-- `notifications` may be empty.
-- `pickers` (meta) lists snacks pickers — should have many.
-- `highlights` always has many.
-- `marks` may be empty.
for _, src in ipairs({ "lines", "marks", "notifications", "pickers", "highlights" }) do
  local h = open_source(src)
  check(src .. ": opens", h ~= nil and h.ui ~= nil)
  local bad, msg = had_unknown_or_pattern_warn()
  check(src .. ": no warn", not bad, msg)
  teardown(h)
end

-- ─── grep_word (snacks source with --word-regexp args) ──────────────
do
  -- grep_word runs grep on the word under cursor; in headless with an
  -- empty buffer there's no word → may emit nothing but should open.
  local h = open_source("grep_word")
  check("grep_word: opens", h ~= nil and h.ui ~= nil)
  local bad, msg = had_unknown_or_pattern_warn()
  check("grep_word: no 'unknown source' warn", not bad, msg)
  teardown(h)
end

-- Restore default for downstream harnesses.
config.setup({ backend = "snacks" })
vim.notify = orig_notify

io.write(("\n%d/%d PASS\n"):format(pass, pass + fail))
if fail > 0 then os.exit(1) end
