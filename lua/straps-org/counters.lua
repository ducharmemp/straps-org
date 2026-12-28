local inline = require("straps-org.inline")
local parse = require("straps-org.parse")

local M = {}

local BOX = { on = "[X]", off = "[ ]", partial = "[-]" }

local function each_item(nodes, visit, through)
  for _, node in ipairs(nodes or {}) do
    if node.type == "list" then
      for _, item in ipairs(node.children) do visit(item) end
    elseif through then
      each_item(node.children, visit, through)
    end
  end
end

local function count_boxes(nodes, state, recursive, through)
  local done, total = 0, 0
  each_item(nodes, function(item)
    if state.boxes[item] then
      total = total + 1
      if state.boxes[item] == "on" then done = done + 1 end
    end
    if recursive then done, total = done + state.deep[item][1], total + state.deep[item][2] end
  end, through)
  return done, total
end

local function count_states(heading, recursive)
  local done, total = 0, 0
  for _, child in ipairs(heading.children) do
    if child.state then
      total = total + 1
      if child.done then done = done + 1 end
    end
    if recursive then
      local inner_done, inner_total = count_states(child, true)
      done, total = done + inner_done, total + inner_total
    end
  end
  return done, total
end

function M.cookies(text, context)
  local out = {}
  if not text:find("%[%d*[/%%]%d*%]") then return out end
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if node.type == "cookie" then
        out[#out + 1] = { first = node.first, last = node.last, percent = node.value:find("%", 1, true) ~= nil }
      end
      visit(node.children)
    end
  end
  visit(inline.parse(text, context))
  return out
end

local function write_cookies(changes, cookies, done, total)
  for _, cookie in ipairs(cookies) do
    local text = ("[%d/%d]"):format(done, total)
    if cookie.percent then text = ("[%d%%]"):format(total > 0 and math.floor(done * 100 / total) or 0) end
    changes[#changes + 1] = { row = cookie.row, first = cookie.first, last = cookie.last, text = text, is_percent = cookie.percent }
  end
end

local function span_cookies(line, row, span)
  local out = M.cookies(line:sub(span[1] + 1, span[2]), "title")
  for _, cookie in ipairs(out) do cookie.row, cookie.first, cookie.last = row, span[1] + cookie.first, span[1] + cookie.last end
  return out
end

local function item_cookies(lines, item)
  local out = item.columns.tag and span_cookies(lines[item.row + 1], item.row, item.columns.tag) or {}
  for _, node in ipairs(item.children) do
    if node.type == "paragraph" then
      local indent = node.row == item.row and item.content or 0
      local text = { lines[node.row + 1]:sub(indent + 1) }
      for row = node.row + 1, node.end_row - 1 do text[#text + 1] = lines[row + 1] end
      text = table.concat(text, "\n")
      local position = inline.positions(text)
      for _, cookie in ipairs(M.cookies(text)) do
        local at, column = position(cookie.first)
        local first = column + (at == 0 and indent or 0)
        out[#out + 1] = { row = node.row + at, first = first, last = first + cookie.last - cookie.first, percent = cookie.percent }
      end
    end
  end
  return out
end

local function touches(rows, from, to)
  local low, high = 1, #rows + 1
  while low < high do
    local middle = math.floor((low + high) / 2)
    if rows[middle] < from then low = middle + 1 else high = middle end
  end
  return rows[low] ~= nil and rows[low] < to
end

local function item_changes(lines, section, settle, recursive, changes, only_counters)
  local state = { boxes = {}, deep = {} }
  local function visit_item(item, stop)
    local boxes = state.boxes
    boxes[item] = item.checkbox
    local own = touches(settle, item.row, stop)
    local done, total = count_boxes(item.children, state)
    if own and item.checkbox and total > 0 and not only_counters then
      local some = done > 0
      each_item(item.children, function(child) some = some or boxes[child] == "partial" end)
      boxes[item] = done == total and "on" or some and "partial" or "off"
      if boxes[item] ~= item.checkbox then
        local span = item.columns.checkbox
        changes[#changes + 1] = { row = item.row, first = span[1], last = span[2], text = BOX[boxes[item]] }
      end
    end
    state.deep[item] = { count_boxes(item.children, state, true, true) }
    if own then
      write_cookies(changes, item_cookies(lines, item), count_boxes(item.children, state, recursive, true))
    end
  end
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if node.type == "list" then
        for index, item in ipairs(node.children) do
          visit(item.children)
          visit_item(item, node.children[index + 1] and node.children[index + 1].row or node.end_row)
        end
      else
        visit(node.children)
      end
    end
  end
  visit(section.elements)
  return state
end

local function heading_changes(outline, heading, settle, changes, only_counters)
  local section = parse.section(outline, heading)
  local data = (parse.property(section, "COOKIE_DATA") or ""):lower()
  local recursive = data:find("recursive") ~= nil
  local state = item_changes(outline.lines, section, settle, recursive, changes, only_counters)
  if not heading then return end
  local cookies = span_cookies(outline.lines[heading.row + 1], heading.row, heading.columns.title)
  if #cookies == 0 then return end
  local done, total = count_states(heading, recursive)
  if data:find("checkbox") or total == 0 and not data:find("todo") then
    done, total = count_boxes(section.elements, state, recursive, true)
  end
  write_cookies(changes, cookies, done, total)
end

function M.of_section(outline, heading)
  local rows, has_counter, changes = {}, false, {}
  for row = heading.row, heading.section_end - 1 do
    rows[#rows + 1], has_counter = row, has_counter or outline.lines[row + 1]:find("%[%d*[/%%]%d*%]") ~= nil
  end
  if has_counter then heading_changes(outline, heading, rows, changes, true) end
  return changes
end

function M.apply(lines, changes)
  local out = vim.list_slice(lines)
  table.sort(changes, function(a, b)
    if a.row ~= b.row then return a.row < b.row end
    return a.first < b.first
  end)
  local index = 1
  while changes[index] do
    local row, at, pieces = changes[index].row, 0, {}
    local line = lines[row + 1]
    while changes[index] and changes[index].row == row do
      local change = changes[index]
      pieces[#pieces + 1] = line:sub(at + 1, change.first)
      pieces[#pieces + 1] = change.text
      at, index = change.last, index + 1
    end
    out[row + 1] = table.concat(pieces) .. line:sub(at + 1)
  end
  return out
end

function M.refresh(lines, settings, rows, settle)
  local outline, seen, changes = parse.outline(lines, settings), {}, {}
  settle = vim.list_slice(settle or {})
  table.sort(settle)
  for _, row in ipairs(rows) do
    local heading = parse.at(outline, row)
    if not heading and not seen.top then
      seen.top = true
      heading_changes(outline, nil, settle, changes)
    end
    while heading and not seen[heading] do
      seen[heading] = true
      heading_changes(outline, heading, settle, changes)
      heading = heading.parent
    end
  end
  return M.apply(lines, changes), changes
end

return M
