local address = require("straps-org.address")
local date = require("straps-org.date")
local inline = require("straps-org.inline")
local parse = require("straps-org.parse")

local M = {}

local CANDIDATES = { "%[%[", "<[%a<]", "%a:%S", "^[ \t]*#%+[Nn][Aa][Mm][Ee]:", ":[Cc][Uu][Ss][Tt][Oo][Mm]_[Ii][Dd]:[ \t]" }
local FILE = { file = true, ["file+sys"] = true, ["file+emacs"] = true }

local function lower(text) return (text:gsub("%Z+", vim.fn.tolower)) end

local function normal(text) return lower(vim.trim((text:gsub("[ \t\n]+", " ")))) end

M.normal = normal

local function is_candidate(line)
  for _, pattern in ipairs(CANDIDATES) do
    if line:find(pattern) then return true end
  end
  return false
end

local function has_time(line)
  return line:find("<%d%d%d%d%-%d%d%-%d%d") ~= nil or line:find("^[ \t]*[Cc][Ll][Oo][Cc][Kk]:[ \t]*[%[=]") ~= nil
end

local function add(places, name, place)
  places[name] = places[name] or {}
  table.insert(places[name], place)
end

local function encoded(text) return (text:gsub("[^%w._~-]", function(char) return ("%%%02X"):format(char:byte()) end)) end

function M.filled(url, text)
  if url:find("%%s") or url:find("%%h") then
    return (url:gsub("%%([sh])", function(letter) return letter == "s" and text or encoded(text) end))
  end
  return url .. text
end

function M.expanded(link, settings)
  if link.format ~= "bracket" then return link end
  local name, text = link.raw:match("^([%w_-]+)::?(.*)$")
  name, text = name or link.raw:match("^[%w_-]+$"), text or ""
  local url = name and settings.link_words[name]
  if not url then return link end
  local raw = M.filled(url, text)
  local kind, path = inline.link_target(raw)
  return vim.tbl_extend("force", link, { type = kind, path = path, raw = raw })
end

local function read_text(found, heading, lines, context)
  local text = {}
  for index, line in ipairs(lines) do text[index] = line.text end
  text = table.concat(text, "\n")
  local position = inline.positions(text)
  local function visit(nodes)
    for _, node in ipairs(nodes) do
      local index, column = position(node.first)
      local line = lines[index + 1]
      if node.type == "link" then
        local last_index, last_column = position(node.last)
        local last_line = lines[last_index + 1]
        found.links[#found.links + 1] = M.expanded({
          type = node.link_type, path = node.path, raw = node.raw_link, format = node.format, heading = heading, row = line.row,
          column = line.column + column, description = node.inner_first and text:sub(node.inner_first + 1, node.inner_last) or nil,
          last_row = last_line.row, last_column = last_line.column + last_column,
        }, found.settings)
      elseif node.type == "target" then
        add(found.targets, normal(node.name), { row = line.row, heading = heading })
      elseif node.type == "timestamp" and node.date.active and date.is_shown(node.date) then
        found.dates[#found.dates + 1] = { date = node.date, row = line.row, heading = heading }
      end
      if node.children then visit(node.children) end
    end
  end
  visit(inline.parse(text, context))
end

local function read_cells(found, heading, line, row)
  local column = line:find("|", 1, true)
  while column do
    local stop = line:find("|", column + 1, true) or #line + 1
    read_text(found, heading, { { text = line:sub(column + 1, stop - 1), row = row, column = column } }, "cell")
    column = stop < #line and stop or nil
  end
end

local function read_keywords(found, heading, outline, element)
  for row = element.affiliated_row or element.row, element.row - 1 do
    local line = outline.lines[row + 1]
    local name = line:match("^[ \t]*#%+[Nn][Aa][Mm][Ee]:[ \t]*(.-)[ \t]*$")
    local caption = line:match("^[ \t]*#%+[Cc][Aa][Pp][Tt][Ii][Oo][Nn]:()") or line:match("^[ \t]*#%+[Cc][Aa][Pp][Tt][Ii][Oo][Nn]%[.*%]:()")
    if caption and (is_candidate(line) or has_time(line)) then
      read_text(found, heading, { { text = line:sub(caption), row = row, column = caption - 1 } }, "title")
    end
    if name and name ~= "" then add(found.names, normal(name), { row = row, heading = heading }) end
  end
end

local function read_elements(found, heading, outline, elements, candidates, starts)
  for _, element in ipairs(elements) do
    read_keywords(found, heading, outline, element)
    local kind = element.type
    if kind == "paragraph" or kind == "verse" then
      local inner, text, wanted = kind == "verse" and 1 or 0, {}, false
      for row = element.row + inner, element.end_row - 1 - inner do
        local column = starts[row] or 0
        text[#text + 1] = { text = outline.lines[row + 1]:sub(column + 1), row = row, column = column }
        wanted = wanted or candidates[row]
      end
      if wanted then read_text(found, heading, text, "paragraph") end
    elseif kind == "table" then
      for row = element.row, element.end_row - 1 do
        local line = outline.lines[row + 1]
        if candidates[row] and line:find("^[ \t]*|") then read_cells(found, heading, line, row) end
      end
    elseif kind == "clock" then
      local clock = date.clock(outline.lines[element.row + 1])
      if clock and clock.start and clock.start.valid then
        found.clocks[#found.clocks + 1] = { date = clock.start,
          stop = clock.stop and clock.stop.valid and clock.stop or nil, minutes = clock.minutes,
          running = clock.running, row = element.row, heading = heading }
      elseif clock and not clock.start then
        found.spans[#found.spans + 1] = { minutes = clock.minutes, row = element.row, heading = heading }
      end
    elseif element.children then
      if kind == "item" then
        starts[element.row] = element.content
        local tag = candidates[element.row] and element.columns.tag
        if tag then read_text(found, heading, { { text = element.tag, row = element.row, column = tag[1] } }, "title") end
      end
      read_elements(found, heading, outline, element.children, candidates, starts)
    end
  end
end

local function read_section(found, outline, heading)
  local first, last = heading and heading.row + 1 or 0, (heading or outline.preamble).section_end
  if heading then
    if is_candidate(outline.lines[heading.row + 1]) or has_time(outline.lines[heading.row + 1]) then
      read_text(found, heading, { { text = heading.title, row = heading.row, column = heading.columns.title[1] } }, "title")
    end
  end
  local candidates = {}
  local word = heading and first < last and outline.lines[first + 1]:match("^[ \t]*(%u+):")
  local plan = (word == "SCHEDULED" or word == "DEADLINE" or word == "CLOSED") and first
  for row = first, last - 1 do
    local line = outline.lines[row + 1]
    if is_candidate(line) or row ~= plan and has_time(line) then candidates[row] = true end
  end
  if not next(candidates) then return end
  local section = parse.section(outline, heading)
  local custom = parse.property(section, "CUSTOM_ID")
  if custom and custom ~= "" then add(found.custom, lower(custom), { row = heading and heading.row or 0, heading = heading }) end
  for row = section.properties_row or 0, (section.properties_end or 0) - 1 do
    local each = candidates[row] and date.parse(outline.lines[row + 1])
    while each do
      if each.active and date.is_shown(each) then found.dates[#found.dates + 1] = { date = each, row = row, heading = heading } end
      each = date.parse(outline.lines[row + 1], each.last)
    end
  end
  read_elements(found, heading, outline, section.elements, candidates, {})
end

local known = setmetatable({}, { __mode = "k" })

function M.read(outline, pause)
  if known[outline] then return known[outline] end
  local found = { links = {}, targets = {}, names = {}, custom = {}, dates = {}, clocks = {}, spans = {}, settings = outline.settings }
  read_section(found, outline, nil)
  for _, heading in ipairs(outline.headings) do
    if pause then pause() end
    read_section(found, outline, heading)
  end
  known[outline] = found
  return found
end

local function titles(outline, pause)
  local found = M.read(outline, pause)
  if not found.titles then
    local out = {}
    for _, heading in ipairs(outline.headings) do
      if pause then pause() end
      add(out, normal(address.title(heading)), { row = heading.row, heading = heading })
    end
    found.titles = out
  end
  return found.titles
end

function M.prepare(outline, pause) titles(outline, pause) end

local function first(places, name, within)
  local list = places[name]
  if not list or not within then return list and list[1] end
  local low, high = 1, #list + 1
  while low < high do
    local middle = math.floor((low + high) / 2)
    if list[middle].row < within.row then low = middle + 1 else high = middle end
  end
  return list[low] and list[low].row < within.subtree_end and list[low] or nil
end

local function code_ref(outline, label, within)
  local stop, format
  for position, line in ipairs(outline.lines) do
    local lower_line = line:find("^[ \t]*#%+") and line:lower()
    local kind = lower_line and (lower_line:match("^[ \t]*#%+begin_(src)%f[%s%z]") or lower_line:match("^[ \t]*#%+begin_(example)%f[%s%z]"))
    if stop and lower_line and lower_line:find("^[ \t]*#%+end_" .. stop .. "[ \t]*$") then
      stop = nil
    elseif not stop and kind then
      stop, format = kind, line:match('%-l[ \t]+"([^"]*)"') or ""
      if not format:find("%s", 1, true) then format = "(ref:%s)" end
    elseif stop then
      local at = line:find((format:gsub("%%s", function() return label end, 1)), 1, true)
      local heading = at and parse.at(outline, position - 1)
      if at and (not within or heading == within) then return { row = position - 1, col = at - 1, heading = heading } end
    end
  end
end

function M.near(outline, heading)
  local found = { links = {}, targets = {}, names = {}, custom = {}, dates = {}, clocks = {}, spans = {}, settings = outline.settings }
  read_section(found, outline, heading)
  return found
end

function M.find(outline, search, within)
  local found = M.read(outline)
  if search:sub(1, 1) == "#" then return first(found.custom, lower(vim.trim(search:sub(2))), within) end
  if search:sub(1, 1) == "*" then return first(titles(outline), normal(search:sub(2)), within) end
  local label = search:match("^%((.+)%)$")
  local ref = label and code_ref(outline, label, within)
  if ref then return ref end
  local name = normal(search)
  if name == "" then return nil end
  return first(found.targets, name, within) or first(found.names, name, within) or first(titles(outline), name, within)
end

function M.escaped(text)
  return (text:gsub("(\\*)([%[%]]?)()", function(slashes, bracket, after)
    if bracket ~= "" then return slashes .. slashes .. "\\" .. bracket end
    if after > #text then return slashes .. slashes end
  end))
end

function M.plain(title)
  local out, at, close, last = {}, 1, 0, 0
  while true do
    local open = title:find("[[", at, true)
    if not open then break end
    if close < open + 2 then
      close = open + 2
      while close <= #title and title:sub(close, close) ~= "]" do close = close + (title:find("^\\[%[%]\\]", close) and 2 or 1) end
      if close > #title then break end
    end
    local text, stop
    if close == open + 2 then
      text = nil
    elseif title:sub(close + 1, close + 1) == "]" then
      text, stop = title:sub(open + 2, close - 1), close + 1
    elseif title:sub(close + 1, close + 1) == "[" and last then
      if last < close + 2 then last = title:find("]]", close + 2, true) end
      if last then text, stop = title:sub(close + 2, last - 1), last + 1 end
    end
    out[#out + 1] = title:sub(at, text and open - 1 or open)
    out[#out + 1] = text
    at = text and stop + 1 or open + 1
  end
  out[#out + 1] = title:sub(at)
  return table.concat(out)
end

local INSIDE = { heading = "*", ["custom-id"] = "#", fuzzy = "" }

function M.destination(link)
  if INSIDE[link.type] then return { search = INSIDE[link.type] .. link.path } end
  if link.type == "coderef" then return { search = "(" .. link.path .. ")" } end
  if link.type ~= "id" and not FILE[link.type] then return nil end
  local name, search = link.path:match("^(.-)::(.*)$")
  name = name or link.path
  if link.type == "id" then return { id = name, search = search } end
  local line = search and search:match("^%d+$")
  return { file = name ~= "" and name or nil, search = not line and search or nil, line = line and tonumber(line) or nil }
end

return M
