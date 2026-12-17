-- A picker-wide question with a dim, right-aligned source or step indicator.
-- Measure the same chunks for the host's overflow decision and the renderer.
local M = {}
-- No tabs remain after sanitization. Measure independently of the focused
-- preview's wrap, number and linebreak options.
local cells = vim.api.nvim_strwidth

-- Slice on character boundaries, including composing marks. The tail of the
-- context carries the step counter, so it has priority over a long prefix.
local function fit(text, width, tail)
  if width <= 0 then return "" end
  local count = tail and vim.fn.strchars(text, true)
  local function part(n)
    return vim.fn.strcharpart(text, tail and count - n or 0, n, true)
  end
  local lo, hi = 0, math.min(count or width, width)
  while lo < hi do
    local n = math.ceil((lo + hi) / 2)
    if cells(part(n)) <= width then lo = n else hi = n - 1 end
  end
  return part(lo)
end

-- A short last word or a single full-width question mark should not form
-- an entire second row. Give a natural clause break precedence near halfway.
local function wrap_width(text, width, remaining)
  local total = cells(text)
  if total <= width or total > width + remaining then return width end
  local target = math.ceil(total / 2)
  local lead = fit(text, math.min(width, math.ceil(total * 0.65)))
  local clause = lead:match("^(.*，)") or lead:match("^(.*。)") or lead:match("^(.*[,;:])%s")
  if clause and cells(clause) >= math.max(total - remaining, total * 0.35) then
    return cells(clause)
  end
  return math.max(target, total - remaining)
end

function M.prefix(text, width)
  local line = fit(text, width)
  if #line == #text then return line end
  local next_char = vim.fn.strcharpart(text:sub(#line + 1), 0, 1, true)
  if next_char ~= "" and ("，。、；：？！）》,.;:?!"):find(next_char, 1, true) then
    local n = vim.fn.strchars(line, true)
    if n > 1 then line = vim.fn.strcharpart(line, 0, n - 1, true) end
  end
  -- Prefer a word boundary in prose. Unbroken paths and CJK can still use
  -- the entire line, even when their first word exceeds the cell budget.
  if line:find("%w$") and text:sub(#line + 1, #line + 1):find("%w") then
    line = line:match("^(.+)%s+%S*$") or line
  end
  return line
end

local function take(text, width, last)
  if last and cells(text) > width then
    local dots = cells("…") <= width and "…" or ""
    return vim.trim(fit(text, width - cells(dots))) .. dots, text
  end
  local line = M.prefix(text, width)
  return vim.trim(line), vim.trim(text:sub(#line + 1))
end

local function measure(heading, context, width)
  local pad = width >= 8 and 2 or 0
  local inner = width - 2 * pad
  local text = vim.trim(heading:gsub("%c", " "))
  context = vim.trim((context or ""):gsub("%c", " "))
  local limit = math.floor(inner * 0.6)
  if cells(context) > limit then
    local dots = limit > cells("…") and "…" or ""
    context = dots .. fit(context, limit - cells(dots), true)
  end
  local room = inner - (context == "" and 0 or cells(context) + 2)
  return text, context, pad, inner, math.max(0, room)
end

function M.key_label(key)
  return (key or ""):gsub("^<[Cc]%-(.)>$", function(k) return "Ctrl-" .. k:upper() end)
end

local function question_line(status, width)
  local text, context, pad, _, room = measure(status.heading, status.context, width)
  local first = vim.trim(status.heading):match("^([^\r\n]+)[\r\n]")
  if first then text = vim.trim(first:gsub("%c", " ")) end
  return first ~= nil or cells(text) > room, text, context, pad, room
end

function M.overflows(status, width)
  return (question_line(status, width))
end

-- A question owns only the middle row. Reserve the key even while reading
-- so that opening the preview never changes the visible prefix.
local function summary(status, width, rows, key, opened)
  local overflow, text, context, pad, room = question_line(status, width)
  local hint = M.key_label(key)
  if not overflow or hint == "" or cells(hint) + 4 > room then hint = "" end
  if hint ~= "" then hint = "  " .. hint end
  local title = text
  if overflow then
    local dots = room >= cells("…") and "…" or ""
    title = vim.trim(M.prefix(text, room - cells(hint) - cells(dots))) .. dots
  end
  local row = { { string.rep(" ", pad) }, { title, "PickerStatusLeft" } }
  if opened then hint = "" end
  if hint ~= "" then row[#row + 1] = { hint, "PickerChipNav" } end
  local gap = width - 2 * pad - cells(title) - cells(hint) - cells(context)
  row[#row + 1] = { string.rep(" ", gap) }
  row[#row + 1] = { context, "PickerStatusDim" }
  local output = {}
  for i = 1, rows do output[i] = i == math.ceil(rows / 2) and row or {} end
  return output, overflow
end

---Return one list of virtual text chunks per header row and a boolean that
---tells the caller when to include the full heading in the detail view.
---Width is the full outer width of the picker, before horizontal padding.
function M.layout(heading, context, width, rows)
  local text, context, pad, inner, room = measure(heading, context, width)
  local lines = {}
  for i = 1, rows do
    local last = i == rows
    local budget = last and room or wrap_width(text, inner, i + 1 == rows and room or inner)
    lines[i], text = take(text, budget, last)
    if text == "" then break end
  end
  local offset = math.floor((rows - #lines) / 2)
  local context_row = offset + #lines
  if cells(lines[#lines]) > room then context_row = context_row + 1 end
  local output = {}
  for i = 1, rows do
    local line = lines[i - offset] or ""
    local chunks = {}
    if line ~= "" then
      chunks = { { string.rep(" ", pad) }, { line, "PickerStatusLeft" } }
    end
    if context ~= "" and i == context_row then
      local start = line == "" and 0 or pad + cells(line)
      chunks[#chunks + 1] = { string.rep(" ", width - pad - cells(context) - start) }
      chunks[#chunks + 1] = { context, "PickerStatusDim" }
    end
    output[i] = chunks
  end
  return output, text ~= ""
end

function M.render(buf, ns, status, width, rows, key, opened)
  local chunks, overflow
  if status.question then
    chunks, overflow = summary(status, width, rows, key, opened)
  else
    chunks, overflow = M.layout(status.heading, status.context, width, rows)
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for row, line in ipairs(chunks) do
    if #line > 0 then
      vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
        virt_text = line, virt_text_pos = "overlay", hl_mode = "combine",
      })
    end
  end
  return overflow
end

return M
