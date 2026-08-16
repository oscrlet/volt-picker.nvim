-- Iter D §D.1: user commands wiring the volt picker so it can be
-- invoked side-by-side with the existing snacks rail. Source of
-- truth: docs/picker-volt-build.md §D.
--
-- This module exposes no public Lua API; calling `require` is a
-- side-effect that registers commands. Safe to require multiple
-- times — `nvim_create_user_command` replaces by name.

local LABELS = {
  files     = "Files",
  grep      = "Grep",
  buffers   = "Buffers",
  recent    = "Recent",
  git_files = "Git Files",
}

local function open(source, opts)
  -- Defer require so the picker chain is only loaded on first use.
  local ok, picker = pcall(require, "volt-picker")
  if not ok then
    vim.notify("picker module load failed: " .. tostring(picker),
      vim.log.levels.ERROR)
    return
  end
  opts = opts or {}
  opts.source_root = picker.source_root(source, opts)
  -- Status chip: these commands open the picker directly (not via router,
  -- which supplies its own breadcrumb status), so seed a statusline-style
  -- chip — left = source label, right = semantic source root — matching the
  -- router path (notably Git root for git_files).
  if opts.status == nil then
    opts.status = {
      left  = LABELS[source] or source,
      right = vim.fn.fnamemodify(opts.source_root, ":~"),
    }
  end
  picker.open(source, opts)
end

vim.api.nvim_create_user_command("VoltFiles", function(o)
  open("files", { cwd = o.args ~= "" and o.args or nil })
end, { nargs = "?", complete = "dir" })

vim.api.nvim_create_user_command("VoltGrep", function(o)
  if o.args == "" then
    vim.notify("VoltGrep requires a pattern argument", vim.log.levels.WARN)
    return
  end
  open("grep", { pattern = o.args })
end, { nargs = "+" })

vim.api.nvim_create_user_command("VoltGrepLive", function()
  open("grep", { live = true })
end, {})

vim.api.nvim_create_user_command("VoltBuffers", function() open("buffers", {}) end, {})
vim.api.nvim_create_user_command("VoltRecent",  function() open("recent",  {}) end, {})
vim.api.nvim_create_user_command("VoltGit",     function() open("git_files", {}) end, {})

return {}
