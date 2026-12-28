local T = ...
local draw, keys, view = require("straps-org.draw"), require("straps-org.keys"), require("straps-org.view")
local api = vim.api

local LIMIT_MS = 10

local function median_time(body)
  local times = {}
  for index = 1, 21 do
    local start = os.clock()
    body(index)
    view.refresh(api.nvim_get_current_buf())
    times[index] = (os.clock() - start) * 1e3
  end
  table.sort(times)
  return times[11]
end

local function best_of_three(body) return math.min(median_time(body), median_time(body), median_time(body)) end

T.test("one key takes at most 10 ms at 20,000 lines", function()
  vim.o.lines, vim.o.columns = 60, 120
  local lines = {}
  for index = 1, 2000 do
    lines[#lines + 1] = ("*"):rep(index % 4 + 1) .. " TODO Heading number " .. index .. "  :work:"
    lines[#lines + 1] = "SCHEDULED: <2026-01-05 Mon>"
    for row = 1, 8 do lines[#lines + 1] = row == 4 and "- [ ] an item in the list" or "Some *ordinary* text in line " .. row end
  end
  vim.cmd("silent! only | enew!")
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  view.attach(0)
  vim.cmd("redraw")
  api.nvim_win_set_cursor(0, { 10005, 0 })
  vim.cmd("normal! zz")
  local taken = {
    type = best_of_three(function() api.nvim_buf_set_text(0, 10004, 0, 10004, 0, { "x" }) end),
    line = best_of_three(function() api.nvim_buf_set_lines(0, 10006, 10006, false, { "new" }) end),
    move = best_of_three(function() keys.vertical(1) end),
    page = best_of_three(function() vim.cmd("normal! \6") end),
  }
  T.eq({}, draw.problems(0))
  for name, ms in pairs(taken) do T.eq({ name, true }, { name, ms <= LIMIT_MS or ms }) end
end)
