-- picker/matcher.lua — async matcher with render prioritization (iter N → Z).
--
-- Iter Z: thinned facade over snacks.picker.core.matcher. We delegate
-- pattern compilation, ticks, subset detection, and per-item scoring to
-- the snacks Matcher instance; we own only the 4-pass scheduler that
-- prioritizes the previous top-k (snacks's M:run requires a full Picker
-- object, which we don't have, so we keep our own scheduler).
--
-- Task ownership: WE own the Async task (`self._task`). The inner snacks
-- Matcher's task stays Async.nop() — we never call snacks's M:run. This
-- keeps abort cheap and avoids snacks pulling on a picker we don't own.
--
-- Public API (unchanged from iter M; init.lua + harnesses depend on it):
--   M.new(opts)              — legacy batch matcher (sync filter).
--   M.new_incremental(opts)  — IM with add_items/run/set_pattern/
--                              get_matched/reset/abort. `self.tick` is
--                              an alias for the inner snacks tick.
local Snacks        = require("volt-picker.adapters.snacks")
local SnacksMatcher = Snacks.matcher()
local Async         = Snacks.async()

local YIELD_MS         = 1
local PARTIAL_INTERVAL = 500

local M = {}

-- =====================================================================
-- Legacy batch matcher — preserved for sync callers.
-- =====================================================================

local Matcher = {}
Matcher.__index = Matcher

function M.new(opts)
  opts = vim.tbl_deep_extend("force", {
    fuzzy = true, smartcase = true, ignorecase = true,
  }, opts or {})
  return setmetatable({ _inner = SnacksMatcher.new(opts), _timer = nil }, Matcher)
end

function Matcher:filter_sync(items, pattern)
  self._inner:init(pattern or "")
  local results = {}
  for _, item in ipairs(items) do
    local score = self._inner:match(item)
    if score and score > 0 then
      local positions = (self._inner:positions(item) or {}).text or {}
      results[#results + 1] = { item = item, score = score, positions = positions }
    end
  end
  table.sort(results, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return (a.item.idx or 0) < (b.item.idx or 0)
  end)
  return results
end

function Matcher:set_pattern(pattern, items, callback)
  self:abort()
  self._timer = vim.defer_fn(function()
    self._timer = nil
    callback(self:filter_sync(items, pattern))
  end, 50)
end

function Matcher:abort()
  if self._timer then
    pcall(function() self._timer:stop(); self._timer:close() end)
    self._timer = nil
  end
end

-- =====================================================================
-- IncrementalMatcher — thin facade over SnacksMatcher.
-- =====================================================================

local IM = {}
IM.__index = IM

-- self.tick is our OWN counter (decoupled from inner.tick). Reason:
-- snacks M:init early-returns when pattern is unchanged, so we can't
-- rely on inner.tick to bump on run(""). add_items uses self.tick
-- BEFORE first run; run() bumps self.tick then tags under the new value.
-- This matches iter M/N semantics exactly.

function M.new_incremental(opts)
  opts = vim.tbl_deep_extend("force", {
    fuzzy = true, smartcase = true, ignorecase = true,
  }, opts or {})
  local self = setmetatable({
    _inner       = SnacksMatcher.new(opts),
    _all_items   = {},
    _matched     = {},
    _max_results = opts.max_results or 5000,
    _task        = nil,
    tick         = 0,
  }, IM)
  self._inner:init("")  -- empty pattern → :match returns DEFAULT_SCORE.
  return self
end

local function entry_lt(a, b)
  if a.score ~= b.score then return a.score > b.score end
  return (a.item.idx or 0) < (b.item.idx or 0)
end

function IM:_find_insert_pos(entry)
  local matched = self._matched
  local lo, hi = 1, #matched + 1
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    if entry_lt(matched[mid], entry) then lo = mid + 1 else hi = mid end
  end
  return lo
end

function IM:_insert_entry(entry, tick)
  local cap = self._max_results
  local pos = self:_find_insert_pos(entry)
  if pos <= cap then
    table.insert(self._matched, pos, entry)
    entry.item.match_topk = tick
    if #self._matched > cap then
      local removed = table.remove(self._matched)
      if removed and removed.item then removed.item.match_topk = nil end
    end
  end
end

function IM:_score_and_insert(item, tick)
  -- snacks matcher:match indexes item.text unconditionally (str:lower());
  -- some sources ship items whose text is computed by a lazy item.resolve
  -- (lsp symbols, etc.) and isn't populated until formatting. Resolve +
  -- coerce to a string here so matching a not-yet-resolved item can't crash
  -- with "attempt to index local 'str' (a nil value)".
  if type(item.text) ~= "string" then
    if item.resolve then pcall(item.resolve, item); item.resolve = nil end
    if type(item.text) ~= "string" then
      item.text = item.text ~= nil and tostring(item.text) or ""
    end
  end
  local score = self._inner:match(item)
  item.match_tick = tick
  item.score = score or 0
  if score and score > 0 then
    local positions = (self._inner:positions(item) or {}).text or {}
    self:_insert_entry({ item = item, score = score, positions = positions }, tick)
  end
  return score or 0
end

function IM:add_items(batch)
  local tick = self.tick
  local all  = self._all_items
  for _, item in ipairs(batch) do
    all[#all + 1] = item
    self:_score_and_insert(item, tick)
  end
end

---@param pattern string
---@param cb? { on_partial: fun(matched), on_done: fun(matched) }
function IM:run(pattern, cb)
  pattern = pattern or ""
  cb = cb or {}

  if self._task then pcall(function() self._task:abort() end) end

  -- Bump our own tick FIRST. Inner :init may early-return if pattern is
  -- unchanged (e.g. initial run("") after construction); we still need
  -- a fresh tick to drive Pass 1/2/4 over previously-added items.
  self.tick       = self.tick + 1
  local tick      = self.tick
  local prev_tick = tick - 1
  self._inner:init(pattern)  -- recomputes subset, recompiles mods.
  self._matched   = {}

  local items = self._all_items
  local total = #items

  if total == 0 then
    if cb.on_done then pcall(cb.on_done, self._matched) end
    return
  end

  self._task = Async.new(function()
    local yield = Async.yielder(YIELD_MS)
    local score_insert = self._score_and_insert

    -- Pass 1: previous top-k (viewport priority).
    for i = 1, total do
      if self.tick ~= tick then return end
      local item = items[i]
      if item.match_topk == prev_tick then
        item.match_topk = nil
        score_insert(self, item, tick)
        yield()
      end
    end
    if cb.on_partial then pcall(cb.on_partial, self._matched) end

    -- Pass 2: previously-matching items.
    for i = 1, total do
      if self.tick ~= tick then return end
      local item = items[i]
      if (item.score or 0) > 0 and item.match_tick ~= tick then
        score_insert(self, item, tick)
        yield()
      end
    end

    -- Pass 3: subset mass-skip (snacks already computed self._inner.subset).
    if self._inner.subset == true then
      for i = 1, total do
        local item = items[i]
        if (item.score or 0) == 0 and item.match_tick == prev_tick then
          item.match_tick = tick
        end
      end
    end

    -- Pass 4: cold items + non-subset case (throttled on_partial).
    local check_count, last_partial = 0, vim.loop.hrtime()
    local PARTIAL_MS = 30 * 1e6
    for i = 1, total do
      if self.tick ~= tick then return end
      local item = items[i]
      if item.match_tick ~= tick then
        score_insert(self, item, tick)
        yield()
        check_count = check_count + 1
        if check_count % PARTIAL_INTERVAL == 0 and cb.on_partial then
          local now = vim.loop.hrtime()
          if now - last_partial >= PARTIAL_MS then
            last_partial = now
            pcall(cb.on_partial, self._matched)
          end
        end
      end
    end

    if self.tick == tick then
      if cb.on_partial then pcall(cb.on_partial, self._matched) end
      if cb.on_done    then pcall(cb.on_done,    self._matched) end
    end
  end)
end

--- Sync convenience for harnesses C and M — waits up to 2s for :run.
function IM:set_pattern(new_pat)
  new_pat = new_pat or ""
  if new_pat == self._inner.pattern and self.tick > 0 then return end
  local done = false
  self:run(new_pat, { on_done = function() done = true end })
  if self._task and self._task.running and self._task:running() then
    vim.wait(2000, function() return done end, 1)
  end
end

function IM:get_matched() return self._matched end

--- Drop items + matched. Live-grep path resets the ITEM SET each
--- keystroke (rg pre-filters). self.tick keeps incrementing across
--- resets so add_items + Pass guards still distinguish ticks correctly.
function IM:reset()
  self._all_items = {}
  self._matched = {}
end

function IM:abort()
  if self._task then
    pcall(function() self._task:abort() end)
    self._task = nil
  end
  -- Inner task stays Async.nop() (we never drive it), but abort is cheap.
  pcall(function() self._inner:abort() end)
end

return M
