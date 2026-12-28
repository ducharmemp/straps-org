local look = require("straps-org.look")

local M = {}
local api, fn = vim.api, vim.fn

M.MOST_ROWS, M.LEAST_WIDTH = 8, 20
local OPEN, SPREAD, FALL, SHUT = 0.2, 0.25, 0.45, 0.82
local STRAP = { "⟦", "═", "═", "═", "⟧" }

function M.bodies(rows, width)
  local out, middle, center = {}, (width + 1) / 2, (#rows + 1) / 2
  for row, cells in ipairs(rows) do
    for col = 1, width do
      local char = cells[col] or ""
      if char:find("%S") then
        local x, y = col - middle, (row - center) * 2
        out[#out + 1] = { char = char, size = math.max(1, api.nvim_strwidth(char)), row = row, col = col,
          radius = math.sqrt(x * x + y * y), angle = math.atan2(y, x) }
      end
    end
  end
  return out
end

local function gradient(part) return look.gradient("Cinch", math.max(1, math.min(look.STEPS, math.ceil(part * look.STEPS)))) end

local function draw_bodies(cells, bodies, part, width, height)
  local middle, center = (width + 1) / 2, (height + 1) / 2
  local flat = math.max(0.5, (height - 1) / 2)
  local farthest, turn = math.sqrt(middle * middle + center * center * 4), 5.5 * math.min(1, (height - 1) / 4)
  for _, body in ipairs(bodies) do
    local fallen = math.max(0, math.min(1, (part - OPEN / 2 - body.radius / farthest * SPREAD) / FALL))
    if fallen == 0 then
      cells[body.row][body.col] = { body.char, "StrapsOrgTitle" }
      if body.size == 2 and body.col < width then cells[body.row][body.col + 1] = { "", "StrapsOrgTitle" } end
    elseif fallen < 1 then
      local radius, angle = body.radius * (1 - fallen ^ 2.2), body.angle + turn * fallen ^ 1.6
      local x = math.floor(middle + math.cos(angle) * radius + 0.5)
      local y = math.floor(center + math.sin(angle) * math.min(flat, radius / 2) + 0.5)
      local cell = cells[y] and cells[y][x]
      if cell and cell[1] == " " then cells[y][x] = { body.size == 1 and body.char or "·", gradient(fallen) } end
    end
  end
end

local function draw_ring(cells, part, width, height)
  local size = math.min(6, 1 + height * 0.6) * math.min(1, part / OPEN) * math.max(0, math.min(1, (SHUT - part) / 0.12))
  if size <= 0.4 then return end
  local middle, center = (width + 1) / 2, (height + 1) / 2
  for y = 1, height do
    for x = 1, width do
      local across, down = x - middle, (y - center) * 2
      local distance = math.sqrt(across * across + down * down)
      if distance < size then
        cells[y][x] = { " ", "StrapsOrgTitle" }
      elseif distance < size + 3 then
        cells[y][x] = { distance < size + 1.2 and "█" or distance < size + 2.1 and "▓" or "░", gradient((distance - size) / 3) }
      end
    end
  end
end

local function draw_strap(cells, width, height)
  local row, from = cells[math.ceil(height / 2)], math.floor((width - #STRAP) / 2)
  for index, char in ipairs(STRAP) do if row[from + index] then row[from + index] = { char, "StrapsOrgTitle" } end end
end

local function whole(row, width)
  for col = 1, width do
    local is_wide = api.nvim_strwidth(row[col][1]) == 2
    if is_wide and not (row[col + 1] and row[col + 1][1] == "") then row[col] = { "·", row[col][2] } end
    if row[col][1] == "" and not (col > 1 and api.nvim_strwidth(row[col - 1][1]) == 2) then row[col] = { " ", row[col][2] } end
  end
end

function M.frame(bodies, width, height, part)
  local cells = {}
  for row = 1, height do
    cells[row] = {}
    for col = 1, width do cells[row][col] = { " ", "StrapsOrgTitle" } end
  end
  if part < SHUT then
    draw_bodies(cells, bodies, part, width, height)
    draw_ring(cells, part, width, height)
  else
    draw_strap(cells, width, height)
  end
  for _, row in ipairs(cells) do whole(row, width) end
  return cells
end

function M.area(win, row, stop)
  local info, first = fn.getwininfo(win)[1], fn.screenpos(win, row + 1, 1).row
  if first == 0 or info.width < M.LEAST_WIDTH then return nil end
  local closed = api.nvim_win_call(win, function() return fn.foldclosed(row + 1) end)
  if closed ~= -1 and closed ~= row + 1 then return nil end
  local height = api.nvim_win_text_height(win, { start_row = row, end_row = math.max(row, stop - 1) }).all
  local bottom = info.winrow + info.winbar + info.height - 1
  return { row = first, col = info.wincol, width = info.width, height = math.min(height, bottom - first + 1, M.MOST_ROWS) }
end

function M.text(area)
  local rows = {}
  for row = 1, area.height do
    rows[row] = {}
    for col = 1, area.width do rows[row][col] = fn.screenstring(area.row + row - 1, area.col + col - 1) end
  end
  return rows
end

return M
