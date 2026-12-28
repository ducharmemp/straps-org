local change = require("straps-org.change")
local counters = require("straps-org.counters")
local meaning = require("straps-org.meaning")
local parse = require("straps-org.parse")

local M = {}

local MARKS = { on = "X", off = " ", partial = "-" }
local VERBATIM = { src = true, example = true, export = true, ["comment-block"] = true, verse = true, latex = true }
local LARGEST_NUMBER = 999999999

local function refuse(reason, message) error({ reason = reason, message = message }, 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

local function blank(line) return not line:find("[^ \t]") end

local function item_stop(list, index) return list.children[index + 1] and list.children[index + 1].row or list.end_row end

local function find(outline, row)
  need(type(row) == "number" and row % 1 == 0 and row >= 0 and row < #outline.lines, "the row is not a line of this file")
  local found
  local function visit(nodes, parent, container, enclosed)
    for _, node in ipairs(nodes or {}) do
      if row >= node.row and row < node.end_row then
        if node.type == "list" then
          for index, item in ipairs(node.children) do
            local stop = item_stop(node, index)
            if row >= item.row and row < stop then
              found = { item = item, list = node, index = index, parent = parent, stop = stop, container = container, enclosed = enclosed }
              visit(item.children, found, container)
            end
          end
        else
          visit(node.children, parent, node.row, true)
        end
      end
    end
  end
  visit(parse.section(outline, parse.at(outline, row)).elements)
  need(found, "there is no list item on this line")
  return found
end

local function finish(outline, settings, lines, row, edit)
  local heading = parse.at(outline, row)
  local new, affected = change.reread(lines, settings)
  meaning.check(outline, new, heading, edit)
  need(#affected == 0, "the change would alter the states of headings")
  local rows = heading and { heading.row } or new.preamble.section_end > 0 and { 0 } or {}
  local result = counters.refresh(lines, new.settings, rows, edit.settle or {})
  return result, { row = edit.row or row, value = edit.value }
end

local function indent_of(line)
  local width = 0
  for char in line:match("^[ \t]*"):gmatch(".") do width = char == "\t" and width + 8 - width % 8 or width + 1 end
  return width
end

local function fixed_rows(lines, item, by)
  local fixed = {}
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if VERBATIM[node.type] then
        local movable = true
        for row = node.row + 1, node.end_row - 2 do
          local space = lines[row + 1]:match("^[ \t]*")
          movable = movable and (space == lines[row + 1] or not space:find("\t") and #space >= -by)
        end
        if not movable then for row = node.row + 1, node.end_row - 2 do fixed[row] = true end end
      end
      visit(node.children)
    end
  end
  visit(item.children)
  return fixed
end

local function shift_lines(out, lines, item, by, inner)
  local fixed = fixed_rows(lines, item, inner)
  for row = item.row, item.end_row - 1 do
    local line, distance = lines[row + 1], row == item.row and by or inner
    if distance ~= 0 and not fixed[row] and not blank(line) then
      out[row + 1] = (" "):rep(math.max(0, indent_of(line) + distance)) .. line:match("^[ \t]*(.*)$")
    end
  end
end

local function has_colons(line) return line:find("[ \t]::[ \t]") ~= nil or line:find("[ \t]::$") ~= nil end

local function slice(lines, from, to) return vim.list_slice(lines, from + 1, to) end

local function splice(lines, from, to, new)
  local out = slice(lines, 0, from)
  vim.list_extend(out, new)
  return vim.list_extend(out, lines, to + 1)
end

local function inner_distance(lines, item, target, by, widened)
  if widened >= 0 then return by + widened end
  for row = item.row + 1, item.end_row - 1 do
    if not blank(lines[row + 1]) and indent_of(lines[row + 1]) + by + widened <= target then return by end
  end
  return by + widened
end

local function renumber(lines, settings, row, style)
  local list = find(parse.outline(lines, settings), row).list
  local out, number = vim.list_slice(lines), 0
  for _, item in ipairs(list.children) do
    local bullet, span = style or item.bullet, item.columns.bullet
    number = item.counter or number + 1
    if bullet:find("%d") then
      need(number <= LARGEST_NUMBER, "the number of an item is too large")
      bullet = ("%d%s"):format(number, bullet:match("[.)]"))
    end
    local widened = #bullet - #item.bullet
    if widened ~= 0 then shift_lines(out, lines, item, 0, inner_distance(lines, item, item.indent, 0, widened)) end
    local line = lines[item.row + 1]
    out[item.row + 1] = line:sub(1, span[1]) .. bullet .. line:sub(span[2] + 1)
  end
  return out
end

local function gap_beside(list, index, place)
  local first = place == "before" and list.children[index - 1] and index - 1 or index
  if not list.children[first + 1] then first = first - 1 end
  return list.children[first] ~= nil and list.children[first].end_row < list.children[first + 1].row
end

local function box_change(line, item, value)
  local span = item.columns.checkbox
  if span and value then return { row = item.row, first = span[1], last = span[2], text = "[" .. MARKS[value] .. "]" } end
  if span then return { row = item.row, first = span[1], last = math.min(span[2] + 1, #line), text = "" } end
  local at = (item.columns.counter or item.columns.bullet)[2]
  return { row = item.row, first = at, last = at, text = " [" .. MARKS[value] .. "]" .. (line:sub(at + 1):find("^[ \t]") and "" or " ") }
end

local function each_box(nodes, visit)
  for _, node in ipairs(nodes or {}) do
    if node.type == "item" and node.checkbox then visit(node) end
    each_box(node.children, visit)
  end
end

function M.renumber(outline, settings, row)
  local item = find(outline, row).item
  return finish(outline, settings, renumber(outline.lines, settings, item.row), item.row, {})
end

function M.set_bullet(outline, settings, row, bullet)
  need(bullet == "-" or bullet == "+" or bullet == "*" or bullet == "1." or bullet == "1)", "a bullet is -, +, *, 1. or 1)")
  local found = find(outline, row)
  need(bullet ~= "*" or found.item.indent > 0, "a list at the left edge cannot use *")
  if bullet:find("%d") then
    for _, item in ipairs(found.list.children) do need(not item.tag, "a list with descriptions cannot be numbered") end
  else
    for _, item in ipairs(found.list.children) do
      local text = outline.lines[item.row + 1]
      need(item.tag or not has_colons(text), "a numbered item with :: would become a description")
    end
  end
  return finish(outline, settings, renumber(outline.lines, settings, found.item.row, bullet), found.item.row, {})
end

function M.set_box(outline, settings, row, value)
  local item, changes, expected, settle = find(outline, row).item, {}, {}, {}
  if value == "toggle" then
    need(item.checkbox, "this item has no checkbox")
    value = item.checkbox == "on" and "off" or "on"
  end
  need(value == false or MARKS[value], "a checkbox is on, off, partial, toggle or false")
  local function set(target)
    if target.checkbox or value then changes[#changes + 1] = box_change(outline.lines[target.row + 1], target, value) end
    expected[target.row] = { box = value }
    settle[#settle + 1] = target.row
  end
  set(item)
  if value == "on" or value == "off" then each_box(item.children, set) end
  local lines, report = finish(outline, settings, counters.apply(outline.lines, changes), item.row,
    { expected = expected, settle = settle, value = value })
  local after = find(parse.outline(lines, settings), item.row).item
  need((after.checkbox or false) == value, "the boxes below this item decide its box")
  return lines, report
end

function M.insert(outline, settings, row, place, text, box)
  need(type(text) == "string" and not text:find("[%z\r\n]"), "the text of an item is one line")
  need(place == "before" or place == "after" or place == "child", "the place is before, after or child")
  need(box == nil or type(box) == "boolean" or box == "on", "box is true, false or on")
  local found = find(outline, row)
  local item, lines, owner = found.item, outline.lines, found.parent and found.parent.item.row
  local indent, bullet, list_row = lines[item.row + 1]:match("^[ \t]*"), item.bullet, found.list.row
  local at = place == "before" and item.row or item.end_row
  if place == "child" then
    local list
    for _, node in ipairs(item.children) do if node.type == "list" then list = node end end
    if list then return M.insert(outline, settings, list.children[#list.children].row, "after", text, box) end
    indent, owner, list_row = (" "):rep(item.indent + #item.bullet + 1), item.row, "new"
  end
  if box == nil then box = place ~= "child" and item.checkbox ~= nil end
  local tag = not bullet:find("%d") and (text:match("^(.*[^ \t])[ \t]+::$") or text:match("^(.*[^ \t])[ \t]+::[ \t]")) or nil
  local added = { indent .. bullet .. " " .. (box == "on" and "[X] " or box and "[ ] " or "") .. text }
  local spaced = place ~= "child" and #found.list.children > 1 and gap_beside(found.list, found.index, place)
  if spaced then table.insert(added, place == "before" and 2 or 1, "") end
  local new_row = spaced and place == "after" and at + 1 or at
  local new = splice(lines, at, at, added)
  local edit = {
    source = function(to)
      if to == new_row then return nil end
      if to < at then return to end
      return to < at + #added and -1 or to - #added
    end,
    inserted = {
      kind = "item", owner = owner, container = found.container, group = list_row,
      box = box and (box == "on" and "on" or "off"), tag = tag and vim.trim(tag),
    },
    settle = { owner }, row = new_row,
  }
  return finish(outline, settings, renumber(new, settings, new_row), item.row, edit)
end

function M.delete(outline, settings, row)
  local found = find(outline, row)
  local item, following, before = found.item, found.list.children[found.index + 1], found.list.children[found.index - 1]
  local from, to, lines = item.row, found.stop, outline.lines
  while from > 0 and to < #lines and blank(lines[from]) and blank(lines[to + 1]) do from, to = from - 1, to + 1 end
  to = found.stop
  local size, left = to - from, following and item.row or before and before.row
  lines = splice(lines, from, to, {})
  if left then lines = renumber(lines, settings, left) end
  local parent = found.parent and found.parent.item.row
  local heading = parse.at(outline, row)
  local result, report = finish(outline, settings, lines, heading and heading.row or 0, {
    source = function(to) return to < from and to or to + size end,
    settle = { parent }, row = left or parent or math.max(item.row - 1, 0),
  })
  return result, report
end

function M.move(outline, settings, row, down)
  need(type(down) == "boolean", "an item moves down (true) or up (false)")
  local found = find(outline, row)
  local first, second = found.list.children[found.index - 1], found.item
  if down then first, second = found.item, found.list.children[found.index + 1] end
  need(first and second, down and "this is the last item" or "this is the first item")
  local lines = outline.lines
  local new = slice(lines, second.row, second.end_row)
  vim.list_extend(new, slice(lines, first.end_row, second.row))
  vim.list_extend(new, slice(lines, first.row, first.end_row))
  local top, gap, bottom = second.end_row - second.row, second.row - first.end_row, first.end_row - first.row
  local function source(to)
    local at = to - first.row
    if at < 0 or at >= top + gap + bottom then return to end
    if at < top then return second.row + at end
    return at < top + gap and first.end_row + at - top or first.row + at - top - gap
  end
  local result = renumber(splice(lines, first.row, second.end_row, new), settings, first.row)
  return finish(outline, settings, result, first.row, { source = source, row = down and first.row + top + gap or first.row })
end

local function child_list(item)
  local list
  for _, node in ipairs(item.children) do if node.type == "list" then list = node end end
  return list, list ~= nil and list == item.children[#item.children]
end

local function place_item(out, lines, item, target, model)
  local by, widened = target - item.indent, 0
  local same_kind = model and (model:find("%d") ~= nil) == (item.bullet:find("%d") ~= nil)
  local adopts = same_kind or model and not has_colons(lines[item.row + 1])
  if adopts then widened = #model - #item.bullet end
  local inner = inner_distance(lines, item, target, by, widened)
  shift_lines(out, lines, item, by, inner)
  if adopts then out[item.row + 1] = out[item.row + 1]:gsub("^([ \t]*)[^ \t]+", function(space) return space .. model end) end
  return inner
end

local function shift_right(found)
  local previous = found.list.children[found.index - 1]
  need(previous, "the first item of a list cannot move right")
  local list, joins = child_list(previous)
  local target = list and list.children[1].indent or previous.indent + #previous.bullet + 1
  return target, joins and list.children[1].bullet or nil, { owner = previous.row, group = joins and list.row or "new" }
end

local function shift_left(found)
  need(found.parent and not found.enclosed, "this item is not inside another item")
  local parent = found.parent
  need(found.list == parent.item.children[#parent.item.children], "text that follows the list would move into this item")
  local owner = parent.parent and parent.parent.item.row or false
  return parent.item.indent, parent.item.bullet, { owner = owner, group = parent.list.row }
end

function M.shift(outline, settings, row, right)
  need(type(right) == "boolean", "an item moves right (true) or left (false)")
  local found = find(outline, row)
  local item, siblings, expected, settle = found.item, found.list.children, {}, { found.item.row }
  local target, model, place = (right and shift_right or shift_left)(found)
  local lines = vim.list_slice(outline.lines)
  local inner = place_item(lines, outline.lines, item, target, model)
  expected[item.row] = place
  if not right then
    settle[2] = found.parent.item.row
    local list, joins = child_list(item)
    for index = found.index + 1, #siblings do
      local sibling = siblings[index]
      if list then
        place_item(lines, outline.lines, sibling, list.children[1].indent + inner, joins and list.children[1].bullet or nil)
      end
      expected[sibling.row] = { owner = item.row, group = joins and list.row or "taken" }
    end
  end
  if target == 0 and lines[item.row + 1]:sub(1, 1) == "*" then lines[item.row + 1] = "-" .. lines[item.row + 1]:sub(2) end
  lines = renumber(lines, settings, item.row)
  for _, other in ipairs({ siblings[found.index - 1] or false, siblings[found.index + 1] or false }) do
    if other then lines = renumber(lines, settings, other.row) end
  end
  return finish(outline, settings, lines, item.row, { expected = expected, settle = settle })
end

for _, name in ipairs({ "find", "renumber", "set_bullet", "set_box", "insert", "delete", "move", "shift" }) do
  local run = name == "find" and find or M[name]
  M[name] = function(...)
    local function trace(err) return type(err) == "table" and err or debug.traceback(err) end
    local ok, result, report = xpcall(run, trace, ...)
    if ok then return result, report end
    if type(result) == "table" then return nil, result end
    error(result, 0)
  end
end

return M
