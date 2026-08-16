-- Renderer-neutral preview selection at the public Snacks item seam.
-- Consumers decide how to paint the returned descriptor.

local M = {}

---@param item? table
---@param opts? { preview_fn?: function }
---@return table|nil
function M.resolve(item, opts)
  if type(item) ~= "table" then return nil end
  if opts and type(opts.preview_fn) == "function" then
    return { kind = "callback", fn = opts.preview_fn }
  end
  if type(item.preview) == "table" and type(item.preview.text) == "string" then
    return {
      kind = "text",
      text = item.preview.text,
      ft = item.preview.ft,
    }
  end
  if type(item.diff) == "string" and item.diff ~= "" then
    return { kind = "diff", text = item.diff, ft = "git" }
  end
  if item.commit and item.commit ~= "" then
    local argv = {
      "git", "-C", item.cwd or vim.fn.getcwd(), "--no-pager", "show",
      item.commit,
    }
    local pathspec = item.files or item.file
    if type(pathspec) == "string" then pathspec = { pathspec } end
    if type(pathspec) == "table" and #pathspec > 0 then
      argv[#argv + 1] = "--"
      vim.list_extend(argv, pathspec)
    end
    return { kind = "command", argv = argv, ft = "git", fancy_diff = true }
  end
  if item.tag and item.file and item.search then
    return {
      kind = "file",
      file = item.file,
      search = item.search,
      ft = "help",
    }
  end
  -- File identity wins when both file and buf are present (diagnostics,
  -- marks): target positions then use the same stable file semantics as
  -- Snacks. Buffer-only items (Lines) still preview unsaved live content.
  if type(item.file) == "string" and item.file ~= "" then
    return { kind = "file", file = item.file, pos = item.pos }
  end
  if type(item.buf) == "number"
      and vim.api.nvim_buf_is_valid(item.buf)
      and vim.api.nvim_buf_is_loaded(item.buf) then
    return { kind = "buffer", buf = item.buf, pos = item.pos }
  end
  return nil
end

return M
