local address = require("straps-org.address")
local messages = require("straps-org.messages")
local paths = require("straps-org.paths")

local M = {}
local api = vim.api

function M.buffer_of(path)
  return vim.iter(api.nvim_list_bufs()):find(function(buf)
    return api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and paths.resolve(api.nvim_buf_get_name(buf)) == path
  end)
end

local function is_plain(win) return api.nvim_win_get_config(win).relative == "" end

function M.leave_float()
  if is_plain(0) then return end
  local back = vim.fn.win_getid(vim.fn.winnr("#"))
  if back == 0 or not is_plain(back) then back = vim.iter(api.nvim_tabpage_list_wins(0)):find(is_plain) end
  api.nvim_set_current_win(back)
end

function M.open(path)
  M.leave_float()
  path = paths.resolve(path) or path
  local held = M.buffer_of(path)
  vim.cmd("normal! m'")
  if held == api.nvim_get_current_buf() then return true end
  local ok, err
  if held then ok, err = pcall(vim.cmd.buffer, held) else ok, err = pcall(vim.cmd.edit, { args = { path }, magic = { file = false } }) end
  if ok then return true end
  messages.answer("Org: " .. tostring(err))
  return false
end

function M.to(path, place) return M.open(path) and M.go(place) end

function M.go(place)
  local row, col = place.row, place.col or 0
  if not row then
    local found, heading = address.find(require("straps-org.draw").parsed(0).outline, place)
    if not found then
      messages.answer("Org: the heading changed meanwhile: " .. heading.message)
      return false
    end
    row, col = heading.row, heading.columns.title[1]
  end
  api.nvim_win_set_cursor(0, { math.max(1, math.min(row + 1, api.nvim_buf_line_count(0))), col })
  vim.cmd("normal! zvzz")
  return true
end

return M
