local M = {}

local BRIGHT, CHEER, SHOCK = "StrapsOrgTitle", { "⟦^╹^⟧╯", "⟦^╹^⟧╮" }, { "⟦°╹°⟧!", "⟦>╻<⟧!" }
local SEW = { "⟦•╸•⟧╱", "⟦•╸•⟧╲" }
local LEAST, LEAST_ALONE, STITCHES = 6, 16, 6
local TIGHT, WIDEST_GAP, SEWN = 0.5, 10, 0.6

local function copy(cells)
  local out = {}
  for index, cell in ipairs(cells) do out[index] = { cell[1], cell[2] } end
  return out
end

local function characters(text) return vim.fn.split(text, "\\zs") end

local function write(cells, at, text, group)
  for index, char in ipairs(characters(text)) do
    if cells[at + index] then cells[at + index] = { char, group or cells[at + index][2] } end
  end
end

local function brighten(cells, at)
  for index = math.floor(at), math.floor(at) + 1 do if cells[index + 1] then cells[index + 1][2] = BRIGHT end end
end

local function plain(strap)
  local out = copy(strap.cells)
  local figure = strap.figure
  for index = figure and figure.at + 1 or 1, figure and figure.at + figure.width or 0 do out[index][1] = strap.char end
  return out
end

local function free_part(strap)
  local first = strap.figure and strap.figure.at + math.max(strap.figure.width, #characters(CHEER[1])) or 0
  return first, strap.width - first
end

local function tight(strap, part)
  local out, first, width = copy(strap.cells), free_part(strap)
  if width < LEAST then return out end
  local half = math.floor((width - 5) / 2)
  local gap = math.floor(math.min(WIDEST_GAP, half) * (1 - part) ^ 2 + 0.5)
  local from = first + half - gap
  for index = first + 1, #out do if index <= from or index > from + 5 + 2 * gap then out[index][1] = strap.char end end
  write(out, from, "⟦" .. (gap == 0 and "═══" or "═" .. (" "):rep(2 * gap + 1) .. "═") .. "⟧", BRIGHT)
  return out
end

local function pose(strap, cells, texts, part, group)
  local figure = strap.figure
  local text = texts[math.floor(part * 4) % #texts + 1]
  if figure and figure.at + #characters(text) <= strap.width then write(cells, figure.at, text, group) end
  return cells
end

local strap_frames, sign_frames = {}, {}

function strap_frames.done(strap, part)
  if strap.width < LEAST then
    local out = copy(strap.cells)
    brighten(out, part * (strap.width + 1) - 1)
    return out
  end
  if part < TIGHT then return pose(strap, tight(strap, part / TIGHT), CHEER, part) end
  local out, first, width = copy(strap.cells), free_part(strap)
  local far, middle = (part - TIGHT) / (1 - TIGHT) * (width + 3) / 2, first + (width - 1) / 2
  brighten(out, middle + far)
  if middle - far >= first then brighten(out, middle - far) end
  return pose(strap, out, CHEER, part)
end

function strap_frames.again(strap, part)
  local out = copy(strap.cells)
  brighten(out, (1 - math.abs(2 * part - 1)) * (strap.width - 1))
  return out
end

function strap_frames.closed(strap, part)
  local out = copy(strap.cells)
  local lit = math.floor(part * (#strap.marks + 1) / 0.8)
  for index, at in ipairs(strap.marks) do if index <= lit then out[at + 1][2] = BRIGHT end end
  return out
end

function strap_frames.failed(strap, part)
  local out, figure = copy(strap.cells), strap.figure
  if strap.width < LEAST then return out end
  local at = figure and figure.at + figure.width or math.floor(strap.width / 2) - 1
  if at + 2 > strap.width then at = figure and figure.at - 2 or strap.width - 2 end
  if at >= 0 then write(out, at, part < 0.6 and "  " or "╳" .. strap.char, part >= 0.6 and "StrapsOrgStatefailed" or nil) end
  return pose(strap, out, SHOCK, part, "StrapsOrgStatefailed")
end

function strap_frames.sewn(strap, part)
  if not strap.figure and strap.width >= LEAST_ALONE then
    strap = vim.tbl_extend("force", strap, { figure = { at = math.floor(strap.width / 2) - 8, width = 0 } })
  end
  local first = free_part(strap)
  local at = strap.figure and first + 1 or math.floor(strap.width / 2) - 1
  if part >= SEWN or strap.width < LEAST or at + 3 > strap.width then
    local out = strap_frames.done(strap, TIGHT + (1 - TIGHT) * math.max(0, (part - SEWN) / (1 - SEWN)))
    if strap.width >= LEAST and at + 3 <= strap.width then write(out, at, "╫", BRIGHT) end
    return part < SEWN and pose(strap, copy(strap.cells), SEW, part * 2, BRIGHT) or out
  end
  local out, step = copy(strap.cells), math.floor(part / SEWN * STITCHES)
  write(out, at - 1, step == 0 and " ╳ " or step % 2 == 1 and "╱╳ " or " ╳╲", "StrapsOrgStatefailed")
  if step >= STITCHES / 2 then write(out, at, "╫", BRIGHT) end
  if strap.figure then write(out, strap.figure.at, SEW[step % 2 + 1], BRIGHT) end
  return out
end

function strap_frames.assigned(strap, part)
  local figure = strap.figure
  if not figure then return strap_frames.again(strap, part / 2) end
  local out, from = plain(strap), strap.width - figure.width
  local at = math.floor(from + (figure.at - from) * math.min(1, part / 0.9) + 0.5)
  for index = 1, figure.width do out[at + index] = { unpack(strap.cells[figure.at + index]) } end
  return out
end

local function signed(steps)
  return function(sign, part)
    local char, step = sign.cells[1][1], steps[math.min(#steps, math.floor(part * #steps) + 1)]
    return { { char ~= "⟦" and step or char, BRIGHT } }
  end
end

sign_frames.done, sign_frames.again = signed({ "◌", false, false, false }), signed({ "◌", "╪", "╪", "◌" })
sign_frames.closed, sign_frames.assigned = signed({ false }), signed({ false })
sign_frames.sewn = signed({ "╳", "╱", "╳", "╲", false, false, false })
function sign_frames.failed(sign, part)
  return { { sign.cells[1][1], math.floor(part * 5) % 2 == 0 and "StrapsOrgStatefailed" or BRIGHT } }
end

function M.strap(name, strap, part) return part >= 1 and copy(strap.cells) or strap_frames[name](strap, part) end

function M.sign(name, sign, part) return part >= 1 and copy(sign.cells) or sign_frames[name](sign, part) end

function M.figure(strap, is_second)
  local cells = vim.list_slice(strap.cells, strap.figure.at + 1, strap.figure.at + strap.figure.width)
  local second = is_second and require("straps-org.cinch").second(table.concat(vim.tbl_map(function(cell) return cell[1] end, cells)))
  cells = copy(cells)
  if second then write(cells, 0, second) end
  return cells
end

return M
