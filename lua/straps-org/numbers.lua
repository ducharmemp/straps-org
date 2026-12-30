local M = {}
local api, fn = vim.api, vim.fn
local GROUP = "StrapsOrgNumbers"
local LISTENER = api.nvim_create_namespace("straps-org:numbers")
local counts, tops = {}, {}
local native_win, is_checking, is_followed = nil, false, false

api.nvim_set_decoration_provider(api.nvim_create_namespace("straps-org:counts"), {
  on_win = function(_, win, _, top)
    counts[win], tops[win] = nil, top
    return false
  end,
})

local function counts_of(win)
  if counts[win] then return counts[win] end
  local out, next_row = {}, require("straps-org.keys").rows(win)
  local cursor, height, top = api.nvim_win_get_cursor(win)[1] - 1, api.nvim_win_get_height(win), tops[win] or 0
  for _, by in ipairs({ 1, -1 }) do
    local row, count = cursor, 0
    while row and count <= height do
      local closed = fn.foldclosed(row + 1)
      out[closed == -1 and row or closed - 1] = count
      if by < 0 and row < top then break end
      row, count = next_row(row, by), count + 1
    end
  end
  counts[win] = out
  return out
end

local function width_of(win)
  local wo = vim.wo[win]
  local largest = wo.number and api.nvim_buf_line_count(api.nvim_win_get_buf(win)) or api.nvim_win_get_height(win) - fn.getwininfo(win)[1].winbar
  return #tostring(largest)
end

local function has_sign(win, row)
  return #api.nvim_buf_get_extmarks(api.nvim_win_get_buf(win), -1, { row, 0 }, { row, -1 }, { type = "sign", limit = 1 }) > 0
end

function M.column(win)
  local wo = vim.wo[win]
  if not wo.number and not wo.relativenumber then return "%s" end
  if vim.v.virtnum ~= 0 then return "%s%= " end
  local is_native = not wo.relativenumber or vim.v.relnum == 0 or win == native_win
  if is_native or wo.signcolumn == "number" and has_sign(win, vim.v.lnum - 1) then return "%s%=%l " end
  local count = counts_of(win)[vim.v.lnum - 1]
  return ("%%s%%=%" .. width_of(win) .. "s "):format(count or "")
end

local function wanted_win()
  local mode = api.nvim_get_mode().mode
  if not mode:find("^no") and mode ~= "\22" then return nil end
  return require("straps-org.view").is_attached(api.nvim_get_current_buf()) and api.nvim_get_current_win() or nil
end

local function check_soon()
  if is_checking then return end
  is_checking = true
  vim.schedule(function()
    is_checking = false
    local before, now = native_win, wanted_win()
    if before == now then return end
    native_win = now
    for _, win in pairs({ before or false, now or false }) do
      if win and api.nvim_win_is_valid(win) then api.nvim__redraw({ win = win, statuscolumn = true, flush = true }) end
    end
  end)
end

function M.follow(is_wanted)
  if is_wanted then check_soon() end
  if is_followed == is_wanted then return end
  is_followed = is_wanted
  vim.on_key(is_wanted and function() check_soon() end or nil, LISTENER)
  local group = api.nvim_create_augroup(GROUP, { clear = true })
  if is_wanted then
    api.nvim_create_autocmd({ "ModeChanged", "WinEnter", "BufEnter" }, { group = group, callback = check_soon })
  else
    native_win = nil
  end
end

return M
