local M = {}

local api = vim.api
local action, already_done, place

local function here() return { win = api.nvim_get_current_win(), buf = api.nvim_get_current_buf(), cursor = api.nvim_win_get_cursor(0) } end

function M.run()
  local now, before = here(), place
  place = nil
  if before and before.win == now.win and before.buf == now.buf then pcall(api.nvim_win_set_cursor, 0, before.cursor) end
  if already_done then
    already_done = false
  elseif action then
    action(vim.v.count, not before and vim.fn.foldclosed(".") ~= -1)
  end
end

function M.set(run, done)
  action, already_done, place = run, done or false, here()
  vim.go.operatorfunc = "v:lua.require'straps-org.again'.run"
  api.nvim_feedkeys("g@l", "in", false)
end

function M.clear() M.set(function() end, true) end

return M
