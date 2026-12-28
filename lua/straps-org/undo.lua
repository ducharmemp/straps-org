local M = {}
local api = vim.api

local function current_state() return vim.fn.undotree().seq_cur end

local function redo_target(entries)
  for _, entry in ipairs(entries or {}) do
    if entry.curhead then return entry.seq end
    local seq = redo_target(entry.alt)
    if seq then return seq end
  end
end

function M.start_step(buf)
  api.nvim_buf_call(buf, function() vim.cmd("let &l:undolevels = &l:undolevels") end)
end

function M.snapshot(buf)
  M.start_step(buf)
  local options = vim.bo[buf]
  return api.nvim_buf_call(buf, function()
    return {
      state = current_state(), redo = redo_target(vim.fn.undotree().entries),
      lines = api.nvim_buf_get_lines(buf, 0, -1, false), tick = api.nvim_buf_get_changedtick(buf),
      modified = options.modified, endofline = options.endofline, fixendofline = options.fixendofline,
    }
  end)
end

local function undo_to(before)
  if before.redo then
    pcall(vim.cmd, "silent undo " .. before.redo)
  else
    local current, last = current_state(), nil
    while current > before.state and current ~= last do
      pcall(vim.cmd, "silent undo! " .. before.state)
      last, current = current, current_state()
    end
  end
  pcall(vim.cmd, "silent undo " .. before.state)
end

function M.restore(buf, before)
  api.nvim_buf_call(buf, function()
    if api.nvim_buf_get_changedtick(buf) ~= before.tick then undo_to(before) end
    if vim.deep_equal(before.lines, api.nvim_buf_get_lines(buf, 0, -1, false)) then return end
    api.nvim_buf_set_lines(buf, 0, -1, false, before.lines)
  end)
  for _, name in ipairs({ "endofline", "fixendofline", "modified" }) do vim.bo[buf][name] = before[name] end
end

return M
