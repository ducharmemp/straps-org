local date = require("straps-org.date")

local M = {}

local BLOCK_TYPES = {
  center = "center", comment = "comment-block", example = "example", export = "export", quote = "quote", src = "src", verse = "verse",
}
local CONTAINER = { center = true, quote = true, special = true, dynamic = true, drawer = true, footnote = true }
local AFFILIATED = {
  caption = "dual", results = "dual", data = true, header = true, headers = true, label = true, name = true, plot = true,
  resname = true, result = true, source = true, srcname = true, tblname = true,
}

local function trim_end(text) return text:sub(1, (text:match("^.*[^ \t]()") or 1) - 1) end

local function blank(line) return not line:find("[^ \t]") end

local function property_end(lines, row, limit)
  if row >= limit or not lines[row + 1]:upper():find("^[ \t]*:PROPERTIES:[ \t]*$") then return nil end
  for i = row + 1, limit - 1 do
    local line = lines[i + 1]
    if line:upper():find("^[ \t]*:END:[ \t]*$") then return i + 1 end
    if not line:find("^[ \t]*:%S+:[ \t]*$") and not line:find("^[ \t]*:%S+:[ \t]") then return nil end
  end
end

local function is_planning(line)
  local word = line:match("^[ \t]*(%a+):")
  word = word and word:upper()
  return word == "SCHEDULED" or word == "DEADLINE" or word == "CLOSED"
end

M.is_planning = is_planning

local function metadata(lines, row, limit)
  local planning
  if row < limit and is_planning(lines[row + 1]) then
    planning = row
    row = row + 1
  end
  local stop = property_end(lines, row, limit)
  return planning, stop and row, stop, stop or row
end

local function split_heading(heading, line, settings)
  local columns, tags = {}, {}
  local at = line:match("^[ \t]*()", heading.level + 1)
  local word, after = line:match("^([^ ]+)()", at)
  local state = word and settings.states[word]
  if state then
    heading.state, heading.done = word, state.done
    columns.state = { at - 1, after - 1 }
    at = line:match("^[ \t]*()", after)
  end
  local priority, stop = line:match("^%[#(%w+)%]()", at)
  if priority and (priority:find("^%a$") or priority:find("^%d%d?$") and tonumber(priority) <= 64) then
    heading.priority = priority
    columns.priority = { at - 1, stop - 1 }
    at = line:match("^ ?()", stop)
  end
  if line:find("^COMMENT$", at) or line:find("^COMMENT ", at) then
    heading.commented = true
    columns.comment = { at - 1, at + 6 }
    at = line:match("^[ \t]*()", at + 7)
  end
  local text = trim_end(line)
  local from = text:match("^.*[ \t]()") or 1
  if text:find("^:[%w_@#%%:\128-\255]+:$", from) then
    for tag in text:sub(from):gmatch("[^:]+") do tags[#tags + 1] = tag end
    columns.tags = { from - 1, #text }
    text = trim_end(text:sub(1, from - 1))
  end
  at = math.min(line:match("^[ \t]*()", at), math.max(#text + 1, at))
  heading.title = text:sub(at)
  columns.title = { at - 1, math.max(at - 1, #text) }
  heading.columns, heading.tags = columns, tags
end

local LAZY = { state = true, done = true, priority = true, commented = true, tags = true, title = true, columns = true }

function M.outline(lines, settings)
  local headings, stack = {}, {}
  local meta = {
    __index = function(heading, key)
      if LAZY[key] and not rawget(heading, "tags") then
        split_heading(heading, lines[heading.row + 1], settings)
        return rawget(heading, key)
      elseif key == "body_row" then
        local _, _, _, body = metadata(lines, heading.row + 1, heading.section_end)
        heading.body_row = body
        return body
      end
    end,
  }
  local count, depth, total = 0, 0, #lines
  local byte, find = string.byte, string.find
  for i = 1, total do
    local line = lines[i]
    if byte(line, 1) == 42 then
      local _, stop = find(line, "^%*+ ")
      if stop then
        local level, row = stop - 1, i - 1
        while depth > 0 and stack[depth].level >= level do
          stack[depth].subtree_end = row
          stack[depth] = nil
          depth = depth - 1
        end
        local parent = stack[depth]
        local heading = setmetatable({ level = level, row = row, section_end = total, subtree_end = total, parent = parent,
          children = {} }, meta)
        if count > 0 then headings[count].section_end = row end
        count, depth = count + 1, depth + 1
        headings[count], stack[depth] = heading, heading
        heading.index = count
        if parent then parent.children[#parent.children + 1] = heading end
      end
    end
  end
  return { lines = lines, settings = settings, headings = headings, preamble = { row = 0, section_end = count > 0 and headings[1].row
    or total } }
end

function M.at(outline, row)
  local low, high, found = 1, #outline.headings, nil
  while low <= high do
    local middle = math.floor((low + high) / 2)
    if outline.headings[middle].row <= row then
      found, low = outline.headings[middle], middle + 1
    else
      high = middle - 1
    end
  end
  return found
end

local function column(line)
  local width = 0
  for i = 1, #line do
    local char = line:byte(i)
    if char == 32 then width = width + 1 elseif char == 9 then width = width + 8 - width % 8 else return width end
  end
  return width
end

local function item_start(line)
  local indent, bullet, stop = line:match("^([ \t]*)([-+])()")
  if not bullet then indent, bullet, stop = line:match("^([ \t]*)(%d+[.)])()") end
  if not bullet then indent, bullet, stop = line:match("^([ \t]+)(%*)()") end
  if not bullet or not line:find("^[ \t]", stop) and stop <= #line then return nil end
  return indent, bullet, stop
end

local END_KEYS = { ["#+end"] = "dynamic", ["#+end:"] = "dynamic" }

local function closing_rows(ctx)
  local out = {}
  local function add(key, row)
    out[key] = out[key] or {}
    table.insert(out[key], row)
  end
  for row = ctx.first, ctx.last - 1 do
    local line = ctx.lines[row + 1]
    local at = line:byte(1)
    if at == 32 or at == 9 then at = line:byte((line:find("[^ \t]"))) end
    if at == 35 or at == 58 then
      local word = trim_end(line:match("^[ \t]*(.*)$")):lower()
      if word == ":end:" then
        add("drawer", row)
      elseif END_KEYS[word] then
        add("dynamic", row)
        if word == "#+end:" then add("#:", row) end
      elseif word:find("^#%+end_%S+$") then
        add("#" .. word:sub(6), row)
      end
    end
    if line:find("\\", 1, true) and line:find("\\[Ee][Nn][Dd]{") then
      local name = trim_end(line):match("^.*\\[Ee][Nn][Dd]{([%w*]+)}$")
      if name then add("\\" .. name:lower(), row) end
    end
  end
  return out
end

local function find_close(ctx, key, from, limit)
  ctx.closing = ctx.closing or closing_rows(ctx)
  local rows = ctx.closing[key]
  if not rows then return nil end
  local low, high = 1, #rows + 1
  while low < high do
    local middle = math.floor((low + high) / 2)
    if rows[middle] < from then low = middle + 1 else high = middle end
  end
  return rows[low] and rows[low] < limit and rows[low] or nil
end

local function run(lines, row, limit, pattern)
  while row < limit and lines[row + 1]:find(pattern) do row = row + 1 end
  return row
end

function M.is_clock_line(line)
  local rest = line:upper():match("^[ \t]*CLOCK:[ \t]+(.*)$")
  if not rest then return false end
  rest = trim_end(rest)
  local stamp = "^%[%d%d%d%d%-%d%d%-%d%d%f[%] ][^%]]*%]"
  local duration = "^[ \t]*=>[ \t]+%d+:%d%d$"
  if rest:find(duration) then return true end
  local _, stop = rest:find(stamp)
  if not stop then return false end
  if stop == #rest then return true end
  if rest:sub(stop + 1, stop + 2) ~= "--" then return false end
  local _, finish = rest:sub(stop + 3):find(stamp)
  if not finish then return false end
  local tail = rest:sub(stop + 3 + finish)
  return tail == "" or tail:find("^[ \t]+=>[ \t]+%d+:%d%d$") ~= nil
end

local function identify(ctx, row, limit)
  local lines = ctx.lines
  local line = lines[row + 1]
  local char = line:match("^[ \t]*(.)")
  if char == "#" then
    if line:find("^[ \t]*#$") or line:find("^[ \t]*# ") then return "comment", run(lines, row, limit, "^[ \t]*#%f[ %z]") end
    if not line:find("^[ \t]*#%+") then return nil end
    local lower = line:lower()
    local kind = lower:match("^[ \t]*#%+begin_(%S+)")
    if kind then
      local close = find_close(ctx, "#_" .. kind, row + 1, limit)
      if close then return BLOCK_TYPES[kind] or "special", close + 1, kind end
      return nil
    end
    if lower:find("^[ \t]*#%+call:") then return "call", row + 1 end
    if lower:find("^[ \t]*#%+begin:[ \t]*%S") then
      local close = find_close(ctx, "dynamic", row + 1, limit)
      if close then return "dynamic", close + 1, line:match(":[ \t]*(%S+)") end
      return nil
    end
    local key = line:match("^[ \t]*#%+(%S+):")
    if key then return "keyword", row + 1, key end
  elseif char == ":" then
    if line:find("^[ \t]*:$") or line:find("^[ \t]*: ") then return "fixed", run(lines, row, limit, "^[ \t]*:%f[ %z]") end
    local name = line:match("^[ \t]*:([%w_\128-\255-]+):[ \t]*$")
    if name then
      local close = find_close(ctx, "drawer", row + 1, limit)
      if close then return "drawer", close + 1, name end
    end
  elseif char == "|" then
    return "table", run(lines, run(lines, row, limit, "^[ \t]*|"), limit, "^[ \t]*#%+[Tt][Bb][Ll][Ff][Mm]:")
  elseif char == "C" or char == "c" then
    if M.is_clock_line(line) then return "clock", row + 1 end
  elseif char == "\\" then
    local name = line:match("^[ \t]*\\[Bb][Ee][Gg][Ii][Nn]{([%w*]+)}")
    local close = name and find_close(ctx, "\\" .. name:lower(), row, limit)
    if close then return "latex", close + 1, name end
  elseif char == "[" then
    local label = line:match("^%[fn:([%w_\128-\255-]+)%]")
    if label then return "footnote", nil, label end
  elseif char == "%" then
    if line:find("^%%%%%(") then return "diary", row + 1 end
  elseif char == "-" and line:find("^[ \t]*%-%-%-%-%-+[ \t]*$") then
    return "rule", row + 1
  end
  if item_start(line) then return "list" end
end

local function ends_paragraph(ctx, row, limit)
  local line = ctx.lines[row + 1]
  if blank(line) then return true end
  local close = line:match("^.*()%]:")
  local option = close and line:sub(1, close - 1):match("^[ \t]*#%+(%S+)%[")
  if option then return AFFILIATED[option:lower()] == "dual" end
  if identify(ctx, row, limit) then return true end
  if line:lower():find("^[ \t]*#%+begin_%S") then return false end
  return line:find("^[ \t]*#%+%S+:") ~= nil or line == "*" or line:find("^[ \t]*%+%-[-+]*%+[ \t]*$") ~= nil
end

local function is_affiliated(line)
  local key, value = line:match("^[ \t]*#%+([%w_-]+)([:%[].*)$")
  key = key and key:lower()
  local rule = key and (AFFILIATED[key] or key:find("^attr_[%w_-]+$") and true)
  return rule and (value:sub(1, 1) == ":" or rule == "dual" and value:find("^%[.*%]:") ~= nil) or false
end

M.is_affiliated = is_affiliated

local function stops_affiliated(line)
  return blank(line) or line:find("^[ \t]*#$") or line:find("^[ \t]*# ") or line:upper():find("^[ \t]*CLOCK:") or line:find("^%*+ ")
end

local function affiliated_end(ctx, row, limit)
  local lines, from = ctx.lines, row
  if row < (ctx.orphans_until or 0) then return row end
  while row < limit and is_affiliated(lines[row + 1]) do row = row + 1 end
  if row == from then return from end
  ctx.orphans_until = row
  if row >= limit then
    if lines[row + 1] and not stops_affiliated(lines[row + 1]) then ctx.keywords_until = row end
    return from
  end
  if stops_affiliated(lines[row + 1]) then return from end
  ctx.orphans_until = nil
  return row
end

local function list_items(ctx, row, limit)
  local lines = ctx.lines
  local open, items, last = {}, {}, row
  local function close(stop)
    local item = table.remove(open)
    item.end_row = stop
  end
  while row < limit do
    local line = lines[row + 1]
    if blank(line) then
      if row + 1 < limit and blank(lines[row + 2]) then break end
      row = row + 1
    else
      local indent, bullet, stop = item_start(line)
      local width = column(line)
      if indent then
        while #open > 0 and width <= open[#open].indent do close(row) end
        local item = { type = "item", row = row, indent = width, bullet = bullet, content = stop }
        open[#open + 1], items[#items + 1] = item, item
        row = row + 1
      else
        while #open > 0 and width <= open[#open].indent do close(last) end
        if #open == 0 then break end
        local lower = line:lower()
        local kind = lower:match("^[ \t]*#%+begin(_%S+)") or lower:match("^[ \t]*#%+begin(:)")
        local target
        if kind then
          target = find_close(ctx, "#" .. kind, row + 1, limit)
        elseif line:find("^[ \t]*:[%w_\128-\255-]+:[ \t]*$") then
          target = find_close(ctx, "drawer", row, limit)
        end
        row = (target or row) + 1
      end
      last = row
    end
  end
  while #open > 0 do close(last) end
  local by_row = {}
  for _, item in ipairs(items) do by_row[item.row] = item end
  return by_row
end

local function trimmed(lines, row, stop)
  while stop > row + 1 and blank(lines[stop]) do stop = stop - 1 end
  return stop
end

local elements

local COUNTERS = { "^%[@(%d+)%]()", "^%[@[Ss][Tt][Aa][Rr][Tt]:(%d+)%]()", "^%[@(%a)%]()", "^%[@[Ss][Tt][Aa][Rr][Tt]:(%a)%]()" }

local function item_counter(line, at)
  for _, pattern in ipairs(COUNTERS) do
    local value, stop = line:match(pattern, at)
    if value then return tonumber(value) or value:upper():byte() - 64, stop end
  end
end

local function fill_item(ctx, item, items)
  local line = ctx.lines[item.row + 1]
  local columns = { bullet = { item.content - 1 - #item.bullet, item.content - 1 } }
  local at = line:match("^[ \t]*()", item.content)
  local counter, after = item_counter(line, at)
  if counter then
    item.counter, columns.counter = counter, { at - 1, after - 1 }
    at = line:match("^[ \t]*()", after)
  end
  local box, boxed = line:match("^%[([ xX-])%]()", at)
  if box and (boxed > #line or line:find("^[ \t]", boxed)) then
    item.checkbox = box == " " and "off" or box == "-" and "partial" or "on"
    columns.checkbox = { at - 1, boxed - 1 }
    at = line:match("^[ \t]*()", boxed)
  end
  if not item.bullet:find("%d") then
    local colons = line:match("^.*[ \t]()::$", at) or line:match("^.*[ \t]()::[ \t]", at)
    if colons then
      item.tag = trim_end(line:sub(at, colons - 1))
      columns.tag = { at - 1, at - 1 + #item.tag }
      at = line:match("^[ \t]*()", colons + 2)
    end
  end
  item.content, item.columns = at - 1, columns
  item.children = elements(ctx, item.row, item.end_row, at <= #line, items)
end

local function list(ctx, row, limit, items)
  items = items and items[row] and items or list_items(ctx, row, limit)
  local first = items[row]
  local out = { type = "list", row = row, children = {}, ordered = first.bullet:find("%d") ~= nil }
  local item, last = first, row
  while item and item.indent == first.indent and item.row < limit do
    out.children[#out.children + 1] = item
    last = item.end_row
    item = last > item.row and items[last] or nil
  end
  for _, child in ipairs(out.children) do
    child.end_row = trimmed(ctx.lines, child.row, child.end_row)
    fill_item(ctx, child, items)
  end
  out.end_row = out.children[#out.children].end_row
  return out
end

local function footnote_end(lines, row, limit)
  for i = row + 1, limit - 1 do
    local line = lines[i + 1]
    if line:find("^%[fn:[%w_\128-\255-]+%]") then
      local back = i
      while back > row + 1 and is_affiliated(lines[back]) do back = back - 1 end
      return back
    end
    if blank(line) and i + 1 < limit and blank(lines[i + 2]) then return i end
  end
  return limit
end

local MAX_DEPTH = 400

elements = function(ctx, row, limit, inside, items)
  local lines, out = ctx.lines, {}
  ctx.depth = (ctx.depth or 0) + 1
  if ctx.depth > MAX_DEPTH then
    ctx.depth = ctx.depth - 1
    return row < limit and { { type = "paragraph", row = row, end_row = trimmed(lines, row, limit), too_deep = true } } or out
  end
  if inside == false then row = row + 1 end
  while row < limit do
    if not inside and blank(lines[row + 1]) then
      row = row + 1
    else
      local begin = row
      if not inside then row = affiliated_end(ctx, row, limit) end
      local kind, stop, name
      if not inside then kind, stop, name = identify(ctx, row, limit) end
      if not kind and not inside and row < (ctx.keywords_until or 0) then
        kind, stop, name = "keyword", row + 1, lines[row + 1]:match("^[ \t]*#%+([%w_-]+)")
      end
      local node
      if kind == "list" then
        node = list(ctx, row, limit, items)
        stop = node.end_row
      elseif kind == "footnote" then
        stop = footnote_end(lines, row, limit)
        node = { type = kind, name = name, children = elements(ctx, row, stop, lines[row + 1]:find("^%[fn:[^%]]+%][ \t]*[^ \t]") ~= nil) }
      elseif kind then
        node = { type = kind, name = name }
        if CONTAINER[kind] then node.children = elements(ctx, row + 1, stop - 1) end
      else
        stop = row + 1
        while stop < limit and not ends_paragraph(ctx, stop, limit) do stop = stop + 1 end
        node = { type = "paragraph" }
      end
      node.row, node.end_row = row, trimmed(lines, row, stop)
      if begin < row then node.affiliated_row = begin end
      out[#out + 1] = node
      row, inside = stop, nil
    end
  end
  ctx.depth = ctx.depth - 1
  return out
end

local PLANNING = { "SCHEDULED", "DEADLINE", "CLOSED" }

local function read_planning(line)
  local out, entries, at = {}, {}, 1
  while true do
    local colon = line:find(":", at, true)
    if not colon then break end
    at = colon + 1
    for _, word in ipairs(PLANNING) do
      if line:sub(math.max(1, colon - #word), colon - 1) == word then
        local value = line:match("^[ \t]*()", colon + 1) - 1
        local entry = { name = word:lower(), first = colon - #word - 1, last = colon, value_first = value, date = date.at(line, value) }
        entries[#entries + 1] = entry
        out[entry.name] = entry.date or out[entry.name]
        if entry.date then at = entry.date.last + 1 end
      end
    end
  end
  for index, entry in ipairs(entries) do
    local stop = entries[index + 1] and entries[index + 1].first or #line
    while stop > entry.value_first and line:find("^[ \t]", stop) do stop = stop - 1 end
    entry.value_last = math.max(entry.value_first, stop)
  end
  return out, entries
end

local function read_properties(lines, row, stop)
  local out = {}
  for i = row + 1, stop - 2 do
    local line = lines[i + 1]
    local name, at = line:match("^[ \t]*:(%S+):[ \t]+()")
    if not name then name, at = line:match("^[ \t]*:(%S+):()$") end
    if name then
      local value = trim_end(line:sub(at))
      out[#out + 1] = { name = name, value = value, row = i, first = at - 1, last = at - 1 + #value }
    end
  end
  return out
end

function M.property(section, name)
  name = name:upper()
  local base, added = nil, {}
  for _, property in ipairs(section.properties) do
    local key = property.name:upper()
    if key == name then base = property.value elseif key == name .. "+" then added[#added + 1] = property.value end
  end
  if not base and #added == 0 then return nil, false end
  return table.concat(base and vim.list_extend({ base }, added) or added, " "), base ~= nil
end

local function metadata_rows(outline, heading)
  local lines, limit = outline.lines, (heading or outline.preamble).section_end
  if heading then return metadata(lines, heading.row + 1, limit) end
  local at = 0
  while at < limit and (blank(lines[at + 1]) or lines[at + 1]:find("^[ \t]*#$") or lines[at + 1]:find("^[ \t]*# ")) do at = at + 1 end
  local stop = property_end(lines, at, limit)
  return nil, stop and at, stop, stop or 0
end

function M.planning(outline, heading)
  local row = metadata_rows(outline, heading)
  if not row then return {} end
  return (read_planning(outline.lines[row + 1]))
end

function M.properties(outline, heading)
  local _, from, stop = metadata_rows(outline, heading)
  return { properties = from and read_properties(outline.lines, from, stop) or {} }
end

local UNPARSED = { src = true, example = true, export = true, ["comment-block"] = true }

function M.literal_rows(outline, near)
  local out = {}
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if UNPARSED[node.type] then
        for row = node.row + 2, node.end_row do out[row] = true end
      else
        visit(node.children)
      end
    end
  end
  if near then
    visit(M.section(outline, M.at(outline, near)).elements)
    return out
  end
  visit(M.section(outline, nil).elements)
  for _, heading in ipairs(outline.headings) do visit(M.section(outline, heading).elements) end
  return out
end

local RAW = { src = true, example = true, export = true, ["comment-block"] = true, verse = true, latex = true }

function M.raw_rows(section)
  local out = {}
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if RAW[node.type] then for row = node.row, node.end_row - 1 do out[row] = true end else visit(node.children) end
    end
  end
  visit(section.elements)
  return out
end

function M.section(outline, heading)
  local lines, limit = outline.lines, (heading or outline.preamble).section_end
  local out = { planning = {}, planning_entries = {}, properties = {}, elements = {} }
  local ctx = { lines = lines, first = heading and heading.row + 1 or 0, last = limit }
  local planning, from, stop, row = metadata_rows(outline, heading)
  if planning then
    out.planning, out.planning_entries = read_planning(lines[planning + 1])
    out.planning_row = planning
    out.elements[1] = { type = "planning", row = planning, end_row = planning + 1 }
  end
  if from and not heading then out.elements = elements(ctx, 0, from) end
  if from then
    out.properties, out.properties_row, out.properties_end = read_properties(lines, from, stop), from, stop
    out.elements[#out.elements + 1] = { type = "properties", row = from, end_row = stop }
  end
  vim.list_extend(out.elements, elements(ctx, row, limit))
  return out
end

return M
