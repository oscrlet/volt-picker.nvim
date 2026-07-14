-- tests/picker/manual_smoke_snacks_format.lua
--
-- Eyeball the snacks-formatter rows (iter BF–BH). Headless tests prove the
-- segments are produced; this is the VISUAL check — tree indent, kind icons,
-- git status glyphs, commit subjects, severity — in a real nvim.
--
-- Run interactively:
--
--   :luafile tests/picker/manual_smoke_snacks_format.lua
--
-- A chooser opens each source under volt with snacks_format on.
-- Keys inside the picker:
--   <Down>/<Up> or <C-j>/<C-k>   move
--   <C-f>/<C-b>                   scroll preview
--   <C-]>                         action menu (demo actions wired below)
--   <C-o>                         "go back" → reopen the source chooser
--   <CR>                          confirm   <Esc>  close
--
-- NOTE on the action menu / go-back keys: this is a STANDALONE picker, not
-- router — so it has no navigation stack of its own. To exercise the same
-- machinery the router backend uses, this smoke wires demo opts.actions +
-- opts.action_menu_key + an opts.keys back-binding that tears down and
-- reopens the chooser (standing in for "go back a layer").
--
-- What to look for:
--   lsp_symbols   → │ ├ └ tree indent + kind icons (needs an LSP attached)
--   git_status    → A/M/D/? status glyph column before each filename
--   git_log       → short hash + commit subject (NOT a flat path)
--   diagnostics   → severity icon + message (needs diagnostics present)
--
-- Compare against the same source under snacks (Snacks.picker.<source>())
-- — the row layout should match.

local Picker = require("volt-picker")

local sources = {
  { source = "lsp_symbols",           note = "tree indent + kind icons (open a code file w/ LSP first)" },
  { source = "lsp_workspace_symbols", note = "kind icon + name + right-aligned filename (flat, no tree)" },
  { source = "lines",                 note = "current-buffer lines: lnum gutter + content (open a file first)" },
  { source = "git_status",            note = "status glyph column (A/M/D/?)" },
  { source = "git_log",               note = "short hash + commit subject" },
  { source = "diagnostics",           note = "severity icon + message (needs diagnostics)" },
  { source = "marks",                 note = "mark glyph + position + line" },
  { source = "qflist",                note = "quickfix entries (populate :copen first)" },
  { source = "files",                 note = "NATIVE row (volt hand-tuned, snacks_format OFF) — control" },
}

local show_menu  -- forward decl (back-key reopens the chooser)

local function open(source)
  -- snacks_format auto-enables for dynamic sources; files stays native.
  -- Pass a status so the floating chip/pill bar renders (left = source as
  -- the "layer" chip, right = cwd) — same shape the router backend feeds.
  Picker.open(source, {
    title  = " " .. source .. " ",
    status = {
      left  = source,
      right = vim.fn.fnamemodify(vim.fn.getcwd(), ":~"),
    },
    -- Demo actions so the action menu (<C-]>) has content to list. Each
    -- just notifies; real router nodes pass real handlers here.
    actions = {
      { key = "<C-y>", desc = "yank item.text", run = function(item)
          if item and item.text then
            vim.fn.setreg("+", item.text)
            vim.notify("yanked: " .. item.text, vim.log.levels.INFO)
          end
        end },
      { key = "<C-p>", desc = "print item (inspect)", run = function(item)
          vim.notify(vim.inspect(item), vim.log.levels.INFO)
        end },
    },
    -- Opt-in action-menu key (no default — <C-a> is i_CTRL-A in the input).
    action_menu_key = "<C-]>",
    -- "go back a layer": tear down and reopen the chooser. Stands in for
    -- router.go_back() in this stack-less standalone smoke.
    keys = {
      ["<C-o>"] = function(handle)
        if handle and handle.teardown then pcall(handle.teardown) end
        vim.schedule(function() show_menu() end)
      end,
    },
  })
end

-- Build a tiny chooser using vim.ui.select so this works without router.
show_menu = function()
  local labels = {}
  for i, s in ipairs(sources) do
    labels[#labels + 1] = ("%-22s — %s"):format(s.source, s.note)
    s.key = tostring(i)
  end
  vim.ui.select(labels, { prompt = "Verify snacks_format rows (volt picker):" }, function(choice, idx)
    if not choice or not idx then
      vim.notify("smoke: cancelled", vim.log.levels.INFO)
      return
    end
    local src = sources[idx].source
    vim.notify("smoke: opening '" .. src .. "' under volt (snacks_format "
      .. (src == "files" and "OFF — native" or "ON") .. ")  [<C-]> actions · <C-o> back]",
      vim.log.levels.INFO)
    open(src)
  end)
end

show_menu()
