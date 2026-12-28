local address = require("straps-org.address")
local date = require("straps-org.date")
local index = require("straps-org.index")
local links = require("straps-org.links")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local when = require("straps-org.when")

local M = {}

local function property_of(record, name) return (parse.property(parse.properties(record.outline, record.heading), name)) end

local function inherited(record, name)
  local heading = record.heading
  while heading do
    local value = parse.property(parse.properties(record.outline, heading), name)
    if value then return value end
    heading = heading.parent
  end
end

local function above(heading, test)
  while heading do
    if test(heading) then return true end
    heading = heading.parent
  end
  return false
end

local function all_tags(record)
  local options = require("straps-org.config").options()
  local out, seen, chain, heading = {}, {}, {}, record.heading
  while heading do
    table.insert(chain, 1, heading)
    heading = options.inherit_tags and heading.parent or nil
  end
  local function add(tag, own)
    if seen[tag] or not own and vim.tbl_contains(options.own_tags, tag) then return end
    seen[tag], out[#out + 1] = true, tag
  end
  for _, tag in ipairs(options.inherit_tags and record.settings.filetags or {}) do add(tag) end
  for _, each in ipairs(chain) do for _, tag in ipairs(each.tags) do add(tag, each == record.heading) end end
  return out
end

local FIELDS = {
  state = function(record) return record.heading.state end,
  done = function(record) return record.heading.done == true end,
  title = function(record) return address.title(record.heading) end,
  tags = all_tags,
  category = function(record)
    return inherited(record, "CATEGORY") or record.settings.category or vim.fn.fnamemodify(record.path, ":t:r")
  end,
  planning = function(record) return parse.planning(record.outline, record.heading) end,
  commented = function(record) return above(record.heading, function(each) return each.commented end) end,
  in_archive_file = function(record) return record.path:find("%.org_archive$") ~= nil end,
  archived = function(record)
    return record.in_archive_file or vim.tbl_contains(record.settings.filetags, "ARCHIVE")
      or above(record.heading, function(each) return vim.tbl_contains(each.tags, "ARCHIVE") end)
  end,
  dates = function(record) return record.shared.dates[record.heading] or {} end,
  clocks = function(record) return record.shared.clocks[record.heading] or {} end,
  address = function(record) return address.of(record.outline, record.heading) end,
}

local Record = {}

function Record.__index(record, key)
  local read = FIELDS[key]
  if not read then return nil end
  local value = read(record)
  rawset(record, key, value == nil and false or value)
  return value
end

local known = setmetatable({}, { __mode = "k" })

local function by_heading(list)
  local out = {}
  for _, each in ipairs(list) do
    if each.heading then
      out[each.heading] = out[each.heading] or {}
      table.insert(out[each.heading], each)
    end
  end
  return out
end

local function records_of(entry)
  local cached = known[entry.outline]
  local generation = require("straps-org.config").generation()
  if cached and cached.generation == generation and cached.path == entry.path then return cached.list end
  local list = {}
  local shared = setmetatable({}, { __index = function(all, name)
    all[name] = by_heading(links.read(entry.outline)[name])
    return all[name]
  end })
  for position, heading in ipairs(entry.outline.headings) do
    list[position] = setmetatable({ path = entry.path, outline = entry.outline, settings = entry.settings, heading = heading,
      shared = shared }, Record)
  end
  known[entry.outline] = { generation = generation, path = entry.path, list = list }
  return list
end

M.of_entry = records_of

local function in_files(entry, files)
  for _, each in ipairs(files) do if paths.held(each, entry.path, paths.resolve(each.path) or each.path) then return true end end
  return false
end

function M.entries(files)
  if not files then return index.entries("files") end
  return vim.tbl_filter(function(entry) return in_files(entry, files) end, index.entries())
end

function M.records(options)
  local out = {}
  for _, entry in ipairs(M.entries(options.files)) do
    for _, record in ipairs(records_of(entry)) do
      if not record.commented and (options.archives or not record[options.archived_headings and "in_archive_file" or "archived"]) then
        out[#out + 1] = record
        record.position = #out
      end
    end
  end
  return out
end

local function refuse(message) error({ message = message }, 0) end

local function regex(pattern)
  local ok, made = pcall(vim.regex, pattern)
  if not ok then refuse(("the pattern {%s} is not valid"):format(pattern)) end
  return function(text) return made:match_str(text) ~= nil end
end

local COMPARE = {
  ["="] = function(a, b) return a == b end,
  ["<>"] = function(a, b) return a ~= b end,
  ["<"] = function(a, b) return a < b end,
  [">"] = function(a, b) return a > b end,
  ["<="] = function(a, b) return a <= b end,
  [">="] = function(a, b) return a >= b end,
}
local SAME = { ["=="] = "=", ["!="] = "<>", ["/="] = "<>" }

local function today()
  local now = os.date("*t")
  return { year = now.year, month = now.month, day = now.day }
end

local PLANNED = { DEADLINE = "deadline", SCHEDULED = "scheduled", CLOSED = "closed" }

local VALUES = {
  ITEM = function(record) return record.title end,
  TODO = function(record) return record.state end,
  PRIORITY = function(record) return record.heading.priority or record.settings.priorities.default end,
  LEVEL = function(record) return tostring(record.heading.level) end,
  CATEGORY = function(record) return record.category end,
  FILE = function(record) return record.path end,
  TAGS = function(record) return #record.heading.tags > 0 and ":" .. table.concat(record.heading.tags, ":") .. ":" or nil end,
  ALLTAGS = function(record) return #record.tags > 0 and ":" .. table.concat(record.tags, ":") .. ":" or nil end,
}

local function first_inactive(record)
  local heading, plan = record.heading, next(record.planning) and record.heading.row + 1
  for row = heading.row, heading.section_end - 1 do
    local line = record.outline.lines[row + 1]
    local each = row ~= plan and not line:find("^[ \t]*CLOCK:") and date.parse(line)
    while each do
      if not each.active then return each end
      each = date.parse(line, each.last)
    end
  end
end

local STAMPS = {
  TIMESTAMP = function(record) return record.dates[1] and record.dates[1].date end,
  TIMESTAMP_IA = first_inactive,
}

local function value_of(record, name)
  if STAMPS[name] then
    local found = STAMPS[name](record)
    return found and date.format(found) or nil
  end
  if PLANNED[name] then
    local found = record.planning[PLANNED[name]]
    return found and date.format(found) or nil
  end
  return VALUES[name] and VALUES[name](record) or not VALUES[name] and property_of(record, name) or nil
end

M.value = value_of

local function moment(found, by_day) return by_day and math.floor(date.minutes(found) / 1440) or date.minutes(found) end

local function read_moment(text)
  local word = text:lower()
  if word == "now" then
    local now = os.date("*t")
    return { year = now.year, month = now.month, day = now.day, hour = now.hour, minute = now.min }, false
  end
  local written, problem = when.read(text, today())
  if not written then refuse(problem) end
  local found = date.at(written, 0)
  return found, found.hour == nil
end

local groups = setmetatable({}, { __mode = "k" })

local function vim_pattern(text)
  local out, at, inside = {}, 1, false
  while at <= #text do
    local char = text:sub(at, at)
    if char == "\\" then
      out[#out + 1], at = text:sub(at, at + 1), at + 1
    elseif char == "[" and not inside then
      local head = text:match("^%[%^?%]?", at)
      out[#out + 1], at, inside = head, at + #head - 1, true
    elseif inside or char ~= "+" and char ~= "?" then
      out[#out + 1], inside = char, inside and char ~= "]"
    else
      out[#out + 1] = char == "+" and "\\+" or "\\="
    end
    at = at + 1
  end
  return table.concat(out)
end

local function members(settings, name)
  if not groups[settings] then
    local below, patterns = {}, {}
    for _, tag in ipairs(settings.tags or {}) do
      local head = tag.group and tag.group.head
      if head and head ~= tag.name then
        below[head] = below[head] or {}
        table.insert(below[head], tag.name)
        local pattern = tag.name:match("^{(.+)}$")
        local ok, made = pcall(vim.regex, pattern and vim_pattern(pattern) or "\\%(")
        if ok then patterns[tag.name] = made end
      end
    end
    groups[settings] = { below = below, patterns = patterns, all = {} }
  end
  local known_groups = groups[settings]
  if not known_groups.all[name] then
    local out, patterns = {}, {}
    local function visit(tag)
      if out[tag] then return end
      out[tag] = true
      patterns[#patterns + 1] = known_groups.patterns[tag]
      for _, each in ipairs(known_groups.below[tag] or {}) do visit(each) end
    end
    visit(name)
    known_groups.all[name] = { names = out, patterns = patterns }
  end
  return known_groups.all[name]
end

local function has_tag(record, name)
  local wanted = members(record.settings, name)
  for _, tag in ipairs(record.tags) do
    if wanted.names[tag] then return true end
    for _, pattern in ipairs(wanted.patterns) do if pattern:match_str(tag) then return true end end
  end
  return false
end

local function number_of(text)
  return tonumber(text:match("^%s*([+-]?%d*%.?%d+[eE][+-]?%d+)") or text:match("^%s*([+-]?%d*%.?%d+)") or "") or 0
end

local function comparison(name, operator, only_present, value)
  name = name:gsub("\\(.)", "%1"):upper()
  local compare = COMPARE[SAME[operator] or operator]
  local negated = compare == COMPARE["<>"]
  local test
  local quoted, pattern = value:match('^"(.*)"$'), value:match("^{(.*)}$")
  local stamp = quoted and (quoted:match("^<(.+)>$") or quoted:match("^%[(.+)%]$"))
  if pattern then
    if not negated and compare ~= COMPARE["="] then refuse("a pattern needs = or <>") end
    local matches = regex(pattern)
    test = function(text) return matches(text or "") ~= negated end
  elseif stamp then
    local wanted, by_day = read_moment(stamp)
    test = function(text)
      local found = text and date.parse(text)
      return found ~= nil and date.is_shown(found) and compare(moment(found, by_day), moment(wanted, by_day))
    end
  elseif quoted then
    local minutes = (name == "EFFORT" or name == "CLOCKSUM") and date.duration(quoted)
    test = function(text)
      local given = minutes and text and date.duration(text)
      if given then return compare(given, minutes) end
      return compare(text or "", quoted)
    end
  else
    local wanted = tonumber(value)
    test = function(text) return compare(number_of(text or ""), wanted) end
  end
  return function(record)
    local text = value_of(record, name)
    if only_present and not text then return false end
    return test(text)
  end
end

local TAG = "^([%w_@#%%\128-\255]+)()"

local function closing(text, at, close)
  local stop = text:find(close, at + 1, true)
  return stop or refuse(("%s is missing in %s"):format(close, text:sub(at)))
end

local function read_term(text, at)
  if text:sub(at, at) == "{" then
    local stop = closing(text, at, "}")
    local matches = regex(text:sub(at + 1, stop - 1))
    return function(record) return vim.iter(record.tags):any(matches) end, stop + 1
  end
  local name, operator, star, after = text:match("^([%w_\\\128-\255][%w_\\%-\128-\255]-)%s*([=<>!/][=>]?)(%*?)%s*()", at)
  if name and not name:gsub("\\%-", ""):find("-", 1, true) and (COMPARE[operator] or SAME[operator]) then
    local first, stop = text:sub(after, after), nil
    if first == '"' then
      stop = closing(text, after, '"')
    elseif first == "{" then
      stop = closing(text, after, "}")
    else
      stop = select(2, text:find("^[+-]?%d+%.?%d*", after)) or select(2, text:find("^[+-]?%.%d+", after))
      if not stop then refuse(("write the value of %s in quotes"):format(name)) end
    end
    return comparison(name, operator, star == "*", text:sub(after, stop)), stop + 1
  end
  local tag, stop = text:match(TAG, at)
  if not tag then refuse(('"%s" is not a tag or a comparison'):format(text:sub(at))) end
  return function(record) return has_tag(record, tag) end, stop
end

local function known_state(text, at)
  local word, longest = text:match("^[^%s|&+{}]+", at) or "", nil
  if not word:find("-", 1, true) then return nil end
  for _, entry in ipairs(index.entries()) do
    for name in pairs(entry.settings.states) do
      local after = word:sub(#name + 1, #name + 1)
      if vim.startswith(word, name) and (after == "" or after == "-") and #name > #(longest or "") then longest = name end
    end
  end
  return longest
end

local function read_state(text, at)
  if text:sub(at, at) == "{" then
    local stop = closing(text, at, "}")
    local matches = regex(text:sub(at + 1, stop - 1))
    return function(record) return record.state and matches(record.state) or false end, stop + 1
  end
  local name, stop = text:match("^([^%s|&+{}]-)()%f[%s|&+%z-]", at)
  local longer = known_state(text, at)
  if longer then name, stop = longer, at + #longer end
  if not name or name == "" then refuse(('"%s" is not a state'):format(text:sub(at))) end
  return function(record) return record.state == name end, stop
end

local function expression(text, read)
  local any, all, at = {}, {}, 1
  local pending = false
  while true do
    at = text:match("^%s*()", at)
    if at > #text then break end
    local sign = text:match("^[|&+-]", at)
    if sign == "|" then
      if #all == 0 then refuse("there is nothing before |") end
      any[#any + 1], all, pending, at = all, {}, true, at + 1
    elseif sign == "&" then
      if #all == 0 then refuse("there is nothing before &") end
      pending, at = true, at + 1
    else
      local test, stop = read(text, text:match("^%s*()", at + (sign and 1 or 0)))
      all[#all + 1] = { test = test, wanted = sign ~= "-" }
      pending, at = false, stop
    end
  end
  if pending then refuse("the expression ends too early") end
  if #all > 0 then any[#any + 1] = all end
  if #any == 0 then return function() return true end end
  return function(record)
    for _, group in ipairs(any) do
      local good = true
      for _, term in ipairs(group) do
        if (term.test(record) and true or false) ~= term.wanted then
          good = false
          break
        end
      end
      if good then return true end
    end
    return false
  end
end

local function split_states(text)
  local at, close = 1, nil
  while at <= #text do
    local char = text:sub(at, at)
    if close then
      if char == close then close = nil end
    elseif char == '"' then
      close = '"'
    elseif char == "{" then
      close = "}"
    elseif char == "/" and text:sub(at + 1, at + 1) ~= "=" then
      return text:sub(1, at - 1), text:sub(at + 1)
    end
    at = at + 1
  end
  return text, nil
end

local function caught(run, ...)
  local ok, result = xpcall(run, function(err) return type(err) == "table" and err or debug.traceback(err) end, ...)
  if ok then return result end
  if type(result) == "table" then return nil, result.message end
  error(result, 0)
end

function M.match(text)
  return caught(function()
    local tags, states = split_states(text)
    local open_only = states ~= nil and states:find("^%s*!") ~= nil
    local first = expression(tags, read_term)
    local second = states and expression((states:gsub("^%s*!", "")), read_state)
    return function(record)
      if open_only and (not record.state or record.done) then return false end
      return first(record) and (not second or second(record))
    end
  end)
end

local function words_of(text)
  local out, at = {}, 1
  while true do
    at = text:match("^%s*()", at)
    if at > #text then return out end
    local sign = text:match("^[+-]", at)
    at = at + (sign and 1 or 0)
    local first, word, stop = text:sub(at, at), nil, nil
    if first == '"' or first == "{" then
      stop = closing(text, at, first == "{" and "}" or '"')
      word = text:sub(at + 1, stop - 1)
    else
      word = text:match("^%S+", at)
      if not word then refuse("there is no word after the sign") end
      stop = at + #word - 1
    end
    out[#out + 1] = { text = word, wanted = sign ~= "-", pattern = first == "{" and regex(word) or nil }
    at = stop + 1
  end
end

local function folded(text) return text:find("[\128-\255]") and vim.fn.tolower(text) or text:lower() end

function M.text(text)
  return caught(function()
    local open_only = text:find("^%s*!") ~= nil
    text = vim.trim((text:gsub("^%s*!", "")))
    if text == "" then refuse("no text was given") end
    local words = text:find('^[+{"-]') and words_of(text) or { { text = text:gsub("%s+", " "), wanted = true, loose = true } }
    for _, word in ipairs(words) do word.text = folded(word.text) end
    return function(record)
      if open_only and (not record.state or record.done) then return false end
      local lines = vim.list_slice(record.outline.lines, record.heading.row + 1, record.heading.section_end)
      local whole = table.concat(lines, "\n")
      local lower = folded(whole)
      local joined = words[1].loose and lower:gsub("%s+", " ") or lower
      for _, word in ipairs(words) do
        local found
        if word.pattern then found = vim.iter(lines):any(word.pattern) else found = joined:find(word.text, 1, true) ~= nil end
        if found ~= word.wanted then return false end
      end
      return true
    end
  end)
end

function M.filter(text)
  return caught(function()
    local terms, patterns = {}, {}
    local at = 1
    while true do
      at = text:match("^%s*()", at)
      if at > #text then break end
      local sign = text:match("^[+-]", at)
      at = at + (sign and 1 or 0)
      local name, pattern, stop
      if text:sub(at, at) == "/" then
        pattern, stop = text:match("^/([^/]*)/?()", at)
        if pattern ~= "" then patterns[#patterns + 1] = { matches = regex(pattern), wanted = sign ~= "-" } end
      elseif text:sub(at, at) == '"' then
        stop = closing(text, at, '"') + 1
        name = text:sub(at + 1, stop - 2)
      else
        name, stop = text:match("^([^+%s/-]+)()", at)
        if not name then refuse("there is no name after the sign") end
      end
      if name then terms[#terms + 1] = { name = name, wanted = sign ~= "-" } end
      at = stop
    end
    return function(record)
      for _, term in ipairs(terms) do
        local has = record.category == term.name or has_tag(record, term.name)
        if has ~= term.wanted then return false end
      end
      for _, each in ipairs(patterns) do if each.matches(record.title) ~= each.wanted then return false end end
      return true
    end
  end)
end

return M
