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

local function open_long(add)
  vim.o.lines, vim.o.columns = 60, 120
  local lines = {}
  for index = 1, 2000 do
    lines[#lines + 1] = ("*"):rep(index % 4 + 1) .. " TODO Heading number " .. index .. "  :work:"
    lines[#lines + 1] = "SCHEDULED: <2026-01-05 Mon>"
    add(lines)
  end
  vim.cmd("silent! only | enew!")
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  view.attach(0)
  vim.cmd("redraw")
  api.nvim_win_set_cursor(0, { 10005, 0 })
  vim.cmd("normal! zz")
end

T.test("one key takes at most 10 ms at 20,000 lines", function()
  open_long(function(lines)
    for row = 1, 8 do lines[#lines + 1] = row == 4 and "- [ ] an item in the list" or "Some *ordinary* text in line " .. row end
  end)
  local taken = {
    type = best_of_three(function() api.nvim_buf_set_text(0, 10004, 0, 10004, 0, { "x" }) end),
    line = best_of_three(function() api.nvim_buf_set_lines(0, 10006, 10006, false, { "new" }) end),
    move = best_of_three(function() keys.vertical(1) end),
    page = best_of_three(function() vim.cmd("normal! \6") end),
  }
  T.eq({}, draw.problems(0))
  for name, ms in pairs(taken) do T.eq({ name, true }, { name, ms <= LIMIT_MS or ms }) end
end)

local function with_numbers(body)
  vim.go.number, vim.go.relativenumber = true, true
  open_long(function(lines) vim.list_extend(lines, { ":PROPERTIES:", ":ID: x", ":END:", "| a | b |", "|---+---|", "| 1 | 2 |", "some text", "more text" }) end)
  vim.wo.number, vim.wo.relativenumber = true, true
  local ok, problem = xpcall(body, debug.traceback)
  vim.go.number, vim.go.relativenumber = false, false
  if not ok then error(problem, 0) end
end

T.test("a step with relative numbers takes at most 10 ms at 20,000 lines", function()
  with_numbers(function()
    local ms = best_of_three(function()
      keys.vertical(1)
      vim.cmd("redraw")
    end)
    if vim.env.SHOW_TIMES then io.write(("step with numbers: %.1f ms\n"):format(ms)) end
    T.eq(true, ms <= LIMIT_MS or ms)
  end)
end)

T.test("an operator in :global does not draw the numbers for each line", function()
  with_numbers(function()
    vim.cmd("redraw")
    local start = os.clock()
    vim.cmd("silent global/some text/normal yy")
    local ms = (os.clock() - start) * 1e3
    if vim.env.SHOW_TIMES then io.write((":global with an operator: %.0f ms\n"):format(ms)) end
    T.eq(true, ms <= 1500 or ms)
  end)
end)
