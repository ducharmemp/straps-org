local M = {}
local api = vim.api

local SPLICES = 20

local copies = {}

function M.track(buf) copies[buf] = {} end

function M.forget(buf) copies[buf] = nil end

function M.drop(buf) if copies[buf] then copies[buf] = {} end end

function M.pending(buf)
  local copy = copies[buf]
  return copy ~= nil and copy.lines ~= nil and copy.tick ~= api.nvim_buf_get_changedtick(buf)
end

function M.ticked(buf, tick) if copies[buf] then copies[buf].tick = tick end end

local function holds(lines, fresh, first)
  for index, line in ipairs(fresh) do if lines[first + index] ~= line then return false end end
  return true
end

function M.change(buf, tick, first, last, stop)
  local copy = copies[buf]
  if not copy or not copy.lines then return end
  local fresh, count = api.nvim_buf_get_lines(buf, first, stop, false), #copy.lines
  if copy.read_early and tick <= copy.tick then
    if count ~= api.nvim_buf_line_count(buf) or not holds(copy.lines, fresh, first) then M.drop(buf) end
    return
  end
  copy.read_early, copy.tick, copy.splices = false, tick, copy.splices + 1
  if copy.splices > SPLICES then return M.drop(buf) end
  if copy.lent then copy.lines, copy.lent = vim.list_slice(copy.lines), false end
  local lines, by = copy.lines, stop - last
  if by ~= 0 then
    table.move(lines, last + 1, count, stop + 1)
    for index = count + by + 1, count do lines[index] = nil end
  end
  table.move(fresh, 1, #fresh, first + 1, lines)
end

function M.lines(buf)
  local copy = copies[buf]
  if not copy then return api.nvim_buf_get_lines(buf, 0, -1, false) end
  local tick = api.nvim_buf_get_changedtick(buf)
  if not copy.lines or copy.tick ~= tick or #copy.lines ~= api.nvim_buf_line_count(buf) then
    copy.lines, copy.tick, copy.read_early = api.nvim_buf_get_lines(buf, 0, -1, false), tick, true
  end
  copy.lent, copy.splices = true, 0
  return copy.lines
end

return M
