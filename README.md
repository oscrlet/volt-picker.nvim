# volt-picker.nvim

A fully configurable picker **front-end** for Neovim — a fuzzy-finding UI
that only cares about drawing: type, filter, and preview in real time. You
supply the data and a little config; it owns the layout, windows, and colors.

> The module is `volt-picker`: `require("volt-picker")`.

Keyboard directions are configurable through `setup({ navigation = { ... } })`.
Fields: `up`, `down`, `left`, `right`, `insert`, `control_up`, `control_down`,
optional `control_left`, `control_right`, `scroll_up`, `scroll_down`.
The policy covers lists, focused previews and submenus. Modified scroll keys
scroll the preview viewport one line, not its selection. Defaults remain vi;
for ijkl use `up='i', left='j', down='k', right='l', insert='h'` and matching
Ctrl/Alt keys. Tab retains multi-selection; Ctrl-Up/Down remain navigation
fallbacks for terminals that cannot distinguish Ctrl-I from Tab.

## Preview

![Volt Picker custom source, dark](docs/demo-dark.png)

<details>
<summary>Light theme</summary>

![Volt Picker custom source, light](docs/demo-light.png)

</details>

Actual custom-source captures with Workbench colors supplied by the capture host.
Workbench is not a runtime dependency. [Capture notes](docs/PREVIEWS.md).

Hosts may set `preview.transform` in `setup()` to a function accepting
`{ lines, ft, buf, pos, end_pos }`. Return `{ lines, pos, end_pos }` to compact
the displayed content and remap target byte columns, or nil to leave it unchanged.
This only affects the scratch preview; confirmation uses the original item.
Loaded MLIR excerpts retain complete lines when this hook is present, so the
host can hide long dense payloads without losing trailing type information.

> See [The four windows](#the-four-windows) below for the labeled breakdown.

---

## The four windows

```
┌─ ① status bar ───────────────────────┐
│  Find Files  │  git:main    ~/project │   ← segmented breadcrumb / source / cwd
└───────────────────────────────────────┘
┌─ ② input ────────────────┐ ┌─ ④ previewer ──────────┐
│ > init                    │ │  1 local M = {}        │   ← live per-selection
└───────────────────────────┘ │  2                     │
┌─ ③ finder body ──────────┐ │  3 M.opts = {          │
│ ▌ init.lua        lua     │ │  4   theme = "onedark" │
│   init.lua    lua/mappings│ │  5 }                   │
│   config      lua/core    │ │                        │
└───────────────────────────┘ └────────────────────────┘
```

| Window | What it is | Config |
|--------|------------|--------|
| ① status bar | Continuous Chrome shelf; breadcrumb segments use inset vertical dividers | `status.position = "top"｜"bottom"` |
| ② input | Query box; matched characters are highlighted | `input.prompt = " "` · `highlight.match_accent` |
| ③ finder body | Result list; `▌` rail marks the current row | `highlight.rail_glyph` / `sel_bg` · `display.dir_style` |
| ④ previewer | Previews the current selection on the right | `layout.preview` · `layout.preview_pct` |

## Why volt-picker?

Most pickers ship a **fixed interface** — how the windows are arranged, where
the preview goes, what the colors are; you only get to tweak around the edges.
volt-picker pulls "presentation" out into a standalone front-end: it renders
any searchable list as a set of floating windows that converge as you type,
and the layout, windows, and highlights are entirely yours. If you want a
picker whose **look you fully own**, this is it.

## Requirements

Neovim 0.11+ is the documented baseline for this coordinated plugin stack.

| Dependency | Purpose |
|------------|---------|
| [`nvzone/volt`](https://github.com/nvzone/volt) | UI rendering library (floating windows + extmark rendering — the "volt" in the name comes from here) |
| [`folke/snacks.nvim`](https://github.com/folke/snacks.nvim) | Fuzzy matcher + fd / rg / git data primitives |

It does **not** depend on router or workspace.
Base46 and Workbench are optional palette providers, not installation requirements.
`fd` / `rg` / `git` are needed only by sources that use those programs; custom
in-memory lists do not need them. See [dependency/license notes](DEPENDENCIES.md).

### Snacks compatibility boundary

Volt Picker treats Snacks as a data/matching backend. Access to Snacks picker
sources, matcher, async runtime, source/layout configuration, diff renderer,
and row formatting is isolated behind `volt-picker.adapters.snacks`. Core and
UI modules depend on that adapter rather than Snacks's internal module layout,
so compatibility work for future Snacks releases stays local to one boundary.

`volt-picker.snacks_format` remains as a compatibility alias for callers that
used the previous formatter module directly.

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "oscrlet/volt-picker.nvim",
  dependencies = { "nvzone/volt", "folke/snacks.nvim" },
  opts = {},   -- optional; see defaults below
}
```

Or call `require("volt-picker").setup({ ... })` yourself.

## Configuration

Defaults (deep-merged with your `setup()` opts; each `open(...)` call can
override again at the call site — order: defaults < `setup()` < `open(opts)`):

```lua
require("volt-picker").setup({
  layout = {
    width       = nil,          -- nil → max(120, columns*0.8), capped
    height      = nil,          -- nil → max(20, usable_lines*0.8), snapped
    border      = "rounded",
    preview     = true,         -- show the preview pane
    preview_pct = 0.5,          -- right-pane fraction of the horizontal budget
    row         = nil,          -- nil → vertically centered
    col         = nil,          -- nil → horizontally centered
  },
  highlight = {
    sel_bg       = nil,         -- nil → SnacksPickerListCursorLine / Visual
    match_accent = nil,         -- nil → base46 yellow / red / "#e6c384"
    rail_fg      = nil,         -- nil → Workbench/base46 focus accent
    rail_glyph   = "▌ ",        -- 2-cell rail string (1 glyph + 1 space)
    mark_glyph   = "▐",         -- multi-select marker, right-aligned
    mark_fg      = nil,         -- nil → base46 green / "#6cc58c"
  },
  input   = { prompt = " " },
  display = {
    dir_style = "right",        -- "right" | "hide" | "parent"
    truncate  = "middle",       -- "middle" | "head" | "tail"
  },
  status  = { position = "top" }, -- "top" | "bottom"
})
```

## Usage

Open a source:

```lua
require("volt-picker").open("files")   -- source: "files" / "grep" / custom items
```

Drop-in `vim.ui.select` replacement:

```lua
require("volt-picker").select(items, { prompt = "Pick one:" }, function(choice)
  -- ...
end)
```

For a question with longer options, pass `opts.volt` as a table or as a
function of the wrapped entries. The callback still receives the original
item and index. Keep search text independent of the rendered label.

```lua
require("volt-picker").select(choices, {
  format_item = function(choice) return choice.label end,
  volt = function(entries)
    for i, entry in ipairs(entries) do
      entry.label = entry.text
      entry.text = entry.label .. " " .. choices[i].description
      entry.preview = { text = entry.label .. "\n\n" .. choices[i].description }
    end
    return {
      width = 134, height = 18,
      status = { rows = 3, heading = "Which project?", context = "1/2" },
      format = function(entry) return { { entry.label, "PickerFile" } } end,
      preview = "text",
      presentation = { preview_visible = true },
      presentation_keys = { toggle_preview = "<C-p>", toggle_focus = "<C-n>" },
    }
  end,
}, on_choice)
```

`status.rows` is independent of the shortcut rail. A heading spans the entire
picker and wraps within its rows, with context aligned right. Overflow adds
the original heading to the read-only text preview. Text is rendered directly
with soft wrapping and no file lookup or line numbers. In single-pane mode,
`presentation.narrow_focus = "preview"` opens the detail first. Esc returns
to the list. Plain selects retain their compact layout.

For segmented headers, set `status.left` to breadcrumbs, `status.right` to
the scope, and `status.preview_label` to the preview pane name. Use
`preview = "text"` with `preview_text` for an introduction above the
selected item's `entry.preview.title` and `entry.preview.text`. Focus the
preview to read both sections in full. The narrow reader covers the whole
body. Set `presentation.narrow_focus = "preview"` for a read-first page.
Use `on_presentation_change(state, mode)` to retain the dual-pane visibility
and allocation when handing off to an editor.

A left rail accepts `hints.initial_state = "compact"`, `hints.reserve = true`
and an optional `hints.items_for(split, reading)` function returning the
currently available key and label pairs. On smaller screens the disclosure
cycle skips labels that would overlap the body.

### Input

Use `require("volt-picker").input(opts, on_confirm)` for an individual field.
This leaves the global `vim.ui.input` and its completion behaviour unchanged.

```lua
local cancel = require("volt-picker").input({
  mode = "buffer", heading = "Which projects should reopen?",
  context = "alpha · 1/2", placeholder = "Your answer",
  width = 104, height = 12, max_lines = 8, preview_key = "<C-p>",
  required = true,
}, function(text)
  if text then print(text) end
end)
```

- The default is a single field. Enter or Ctrl-S confirms, Esc cancels.
  Use `prompt` for a short title and `default` for an initial value.
- In `mode = "buffer"`, Enter inserts a newline, Esc returns to Normal, and
  normal-mode q cancels. Ctrl-S in either mode or an explicit `:w` or
  `:write` confirms the text. Bulk writes do not confirm fields. Empty
  answers stay editable when `required` is true.
- The heading, padding and placeholder stay outside the value. The editor
  wraps and grows up to `max_lines` display rows and the available height.
  Pass the preceding picker's width and height to preserve its header
  position. The optional preview key opens the full heading for reading.
  Esc returns to the same editing position.
- To retain a segmented layout, pass the same `status`, `hints`,
  `preview_text`, `preview_visible` and `allocation`. Ctrl-P toggles the
  preview and Ctrl-N focuses it on wide screens. Set `narrow_focus` to
  `"preview"` to show the text before editing on a narrow screen.
- Calling the returned function cancels that field. The callback receives
  a string or nil once, after the editor closes. In a sequence of fields,
  `select` layouts can opt into `confirm_inline` to call the choice callback
  synchronously on confirm and `continuation` to open the next field
  immediately after the previous surface closes.

### Presentation forms

The default `presentation.form = "overlay"` keeps the centered Picker/Preview
composition and its one-row vertical breathing space. A semantic owner such as
Router can instead project `form = "drawer"`: Volt uses the same Input/List
renderer, keeps a single body region, attaches the envelope to the right edge,
and places its body immediately after the three-row Input header. Width and
height remain ordinary picker options, so applications retain their responsive
sizing policy.

```lua
require("volt-picker").open("custom", {
  width = 43,
  height = vim.o.lines - 1,
  presentation = {
    form = "drawer",
    preview_available = false,
    preview_visible = false,
    allocation = "list",
    list_render = "full",
    list_density = "comfortable",
    focus = "list",
  },
})
```

`list_render` controls how much identity/detail a formatter emits, while
`list_density` controls the physical target rhythm. `comfortable` uses a
three-cell selection block suited to command/tool menus; `compact` uses one
cell per target for tree and Git views. Either value can change with the
presentation when a Router view switches in place.

The shared `volt-picker.drawer.render_list` accepts an optional `icon_hl`
per entry and keeps a trailing badge in the narrow rail when
`entry.rail_badge` is true. For a rendered badge, `badges[row]` describes
its inclusive, one-based display cell range as `{ first, last }`.

### Reusable Hint Rail

`opts.hints` is a renderer-neutral projection for the same three-state Hint
component used by Router and drawer-style tools. Its semantic owner supplies
the ordered actions and current state; Volt only renders the rail beside the
picker. `hidden` allocates no space, `compact` shows square key cells, and
`expanded` adds labels to the left without moving the key column or picker.

```lua
require("volt-picker").open("files", {
  hints = {
    placement = "left",
    mode = "hidden",
    toggle_key = "<C-b>",
    modifier = "CTRL",
    states = { "hidden", "compact", "expanded" },
    gap = 2,
    icon_rows = 3,
    cell_aspect = 2,
    body_padding = 1,
    divider = true,
    key_style = "ctrl_suffix",
    label_align = "left",
    expand_direction = "left",
    items = {
      { key = "<C-b>", suffix = "B", label = "Hints" },
      { key = "<C-]>", suffix = "]", label = "Actions" },
      { key = "<C-o>", suffix = "O", label = "Back" },
    },
  },
})
```

The modifier header remains compact in every visible state. Details such as
the modifier text, gap, cell geometry, padding, dividers and key rendering are
configurable, while lifecycle and action dispatch stay outside Volt.

### Keymaps

| Key | Action |
|-----|--------|
| `<Tab>` | Toggle multi-select on the current item |
| `<C-]>` | Open the action menu |
| `<CR>` | Confirm |
| `<C-c>` / `<Esc>` | Close |

### Live custom results

Use `live_finder(pattern, publish)` on a custom source that ranks its own matches. Call `publish(items, initial_id)` on the main loop to replace the result list, including for an empty query. Stable item IDs keep the current selection across pages. Return a cancellation function to stop pending work on query change, in-place navigation or dismissal. The view ignores late publications. For callback previews, `item.preview_key` identifies the content and `item.preview_title` sets the label above it.

## Testing

```sh
./tests/picker/run_all.sh          # all picker harnesses
./tests/picker/run_all.sh B M Q    # subset by iter name
```

A few UI specs that are deeply coupled to theme/geometry (exact base46 colors,
window widths) only hold inside a host config environment; the rest pass
standalone under `tests/minimal_init.lua`.

## Special Thanks

- [nvzone/volt](https://github.com/nvzone/volt) — the floating-window +
  extmark rendering toolkit this front-end is built on (and named after).
- [folke/snacks.nvim](https://github.com/folke/snacks.nvim) — its `picker`
  supplies the fuzzy matcher and fd / rg / git data primitives.
- [NvChad/base46](https://github.com/NvChad/base46) — the highlight system
  the default colors derive from.

## License

Repository-authored code and documentation are licensed under [MIT](LICENSE).
See [dependency and license notes](DEPENDENCIES.md). Volt is GPL-3.0 and Snacks
is Apache-2.0; their licenses are not replaced by this repository's license.
