local config = require("straps-org.config")
local counters = require("straps-org.counters")
local date = require("straps-org.date")
local parse = require("straps-org.parse")

local M = {}

local PARTS = { "state", "priority", "comment", "title", "tags" }
local PLANNING = { scheduled = true, deadline = true, closed = true }

local function refuse(reason, message) error({ reason = reason, message = message }, 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

function M.check_heading(outline, heading, optional)
  if heading == nil and optional then return end
  need(heading ~= nil, "this change needs a heading")
  need(type(heading) == "table" and outline.headings[rawget(heading, "index")] == heading, "the heading does not belong to this text")
end

local function one_line(text) return type(text) == "string" and not text:find("[%z\r\n]") end
local function padded(text) return text:find("^[ \t]") or text:find("[ \t]$") end

local function heading_parts(heading, line)
  local texts, gaps, at = {}, {}, heading.level + 1
  for _, name in ipairs(PARTS) do
    local span = heading.columns[name]
    if span and span[2] > span[1] then
      texts[name], gaps[name] = line:sub(span[1] + 1, span[2]), line:sub(at, span[1])
      at = span[2] + 1
    end
  end
  return texts, gaps, line:sub(at)
end

local function following(texts, name)
  local passed = false
  for _, part in ipairs(PARTS) do
    if passed and texts[part] then return part end
    passed = passed or part == name
  end
end

local function set_part(texts, gaps, name, text)
  local next_part = following(texts, name)
  if text and not texts[name] then
    gaps[name] = next_part and gaps[next_part] or " "
    if next_part then gaps[next_part] = " " end
  elseif not text and texts[name] and next_part and next_part ~= "tags" then
    gaps[next_part] = gaps[name]
  end
  texts[name] = text or nil
end

local CHECKS = {
  state = function(value, settings)
    local name = type(value) == "string" and value or "given"
    need(value == false or settings.states[value], "the state " .. name .. " is not defined in this file")
  end,
  priority = function(value)
    local valid = type(value) == "string" and (value:find("^%a$") or value:find("^%d%d?$") and tonumber(value) <= 64)
    need(value == false or valid, "a priority is one letter or a number below 65")
  end,
  commented = function(value) need(type(value) == "boolean", "commented is true or false") end,
  title = function(value) need(one_line(value) and not padded(value), "a title is one line without spaces around it") end,
  tags = function(value)
    need(type(value) == "table" and vim.islist(value), "tags are a list")
    local seen = {}
    for _, tag in ipairs(value) do
      need(type(tag) == "string" and tag:find("^[%w_@#%%\128-\255]+$"), "a tag holds only letters, digits and _ @ # %")
      need(not seen[tag], "the tag " .. tag .. " is given twice")
      seen[tag] = true
    end
  end,
}

local function heading_line(heading, line, fields)
  local texts, gaps, rest = heading_parts(heading, line)
  if not next(texts) then rest = "" end
  if fields.state ~= nil then set_part(texts, gaps, "state", fields.state) end
  if fields.priority ~= nil then set_part(texts, gaps, "priority", fields.priority and "[#" .. fields.priority .. "]") end
  if fields.commented ~= nil then set_part(texts, gaps, "comment", fields.commented and "COMMENT") end
  if fields.title then set_part(texts, gaps, "title", fields.title ~= "" and fields.title) end
  if fields.tags then set_part(texts, gaps, "tags", #fields.tags > 0 and ":" .. table.concat(fields.tags, ":") .. ":") end
  local out, previous = { line:sub(1, heading.level) }, "stars"
  for _, name in ipairs(PARTS) do
    if texts[name] then
      local needs_space = (previous == "stars" or previous == "state") and gaps[name]:sub(1, 1) ~= " "
      local comment_after_priority = previous == "priority" and name == "comment" and #gaps[name] > 1
      out[#out + 1] = (needs_space or comment_after_priority) and " " or gaps[name]
      out[#out + 1] = texts[name]
      previous = name
    end
  end
  if #out == 1 then return out[1] .. " " end
  return table.concat(out) .. rest
end

local DATE_FIELDS = { "active", "year", "month", "day", "hour", "minute", "end_hour", "end_minute", "repeater", "warning" }
local READ_FIELDS = { stop = true, first = true, last = true, valid = true, source = true, matched = true }
for _, name in ipairs(DATE_FIELDS) do READ_FIELDS[name] = true end

function M.same_date(a, b)
  if not a or not b then return a == b end
  for _, name in ipairs(DATE_FIELDS) do if not vim.deep_equal(a[name], b[name]) then return false end end
  return M.same_date(a.stop, b.stop)
end

local complete
complete = function(value, active)
  local out = vim.tbl_extend("force", value, { active = active })
  out.minute = value.minute or value.hour and 0
  out.end_minute = value.end_minute or value.end_hour and 0
  if value.stop then out.stop = complete(value.stop, active) end
  return out
end

local check_date
check_date = function(name, value)
  for _, part in ipairs({ "year", "month", "day" }) do
    need(type(value[part]) == "number", "the date for " .. name .. " has no " .. part)
  end
  for field in pairs(value) do need(READ_FIELDS[field], tostring(field) .. " is not a part of a date") end
  need(value.active == nil or type(value.active) == "boolean", "active is true or false")
  local stop = value.stop
  if stop == nil then return end
  need(type(stop) == "table" and stop.stop == nil, "the date for " .. name .. " cannot be read")
  check_date(name, stop)
  need(stop.active == nil or stop.active == (value.active or false), "both ends of a date have the same brackets")
end

local function planning_date(name, value)
  if value == false then return false end
  if type(value) == "table" then check_date(name:upper(), value) end
  local text = value
  if type(value) == "table" then
    local formatted, result = pcall(date.format, value)
    text = formatted and result or ""
  end
  local found = one_line(text) and date.at(text, 0)
  local valid = found and found.last == #text and found.valid ~= false and (not found.stop or found.stop.valid ~= false)
  valid = valid and found.matched and (not found.stop or found.stop.matched)
  need(valid, "the date for " .. name:upper() .. " cannot be read")
  local kept = type(value) ~= "table" or M.same_date(complete(value, found.active), found)
  need(kept, "the date for " .. name:upper() .. " has a part that cannot be written")
  need(found.active == (name ~= "closed"), name:upper() .. " needs a date in " .. (name == "closed" and "square" or "angle") .. " brackets")
  return text
end

local function in_word(line, entry) return entry.first > 0 and line:find("^[%w_\128-\255]", entry.first) ~= nil end

local function planning_line(line, entries, wanted)
  local pieces, added = {}, {}
  for _, name in ipairs({ "closed", "scheduled", "deadline" }) do
    local value = wanted[name]
    local own = vim.tbl_filter(function(entry) return entry.name == name end, entries)
    if value ~= nil then
      for _, entry in ipairs(own) do need(not in_word(line, entry), "the planning line has a word that ends in " .. name:upper()) end
    end
    if value == false then
      for _, entry in ipairs(own) do
        local known = entry.date and entry.date.last or entry.value_first
        need(known == entry.value_last, "the planning line has other text after " .. name:upper())
        pieces[#pieces + 1] = { from = entry.first, to = entry.value_last, text = "" }
      end
    elseif value and #own > 0 then
      local entry = own[#own]
      for _, candidate in ipairs(own) do if candidate.date then entry = candidate end end
      if entry.date then
        pieces[#pieces + 1] = { from = entry.date.first, to = entry.date.last, text = value }
      else
        need(entry.value_first == entry.value_last, "the planning line has text that is not a date after " .. name:upper())
        local after = line:find("^[^ \t]", entry.value_first + 1) and " " or ""
        pieces[#pieces + 1] = { from = entry.last, to = entry.value_first, text = " " .. value .. after }
      end
    elseif value then
      added[#added + 1] = name:upper() .. ": " .. value
    end
  end
  table.sort(pieces, function(a, b) return a.from < b.from end)
  local out, at, removed = {}, 1, false
  for _, piece in ipairs(pieces) do
    out[#out + 1] = line:sub(at, piece.from)
    out[#out + 1] = piece.text
    at, removed = piece.to + 1, piece.text == ""
    if removed then at = line:match("^[ \t]*()", at) end
  end
  out[#out + 1] = line:sub(at)
  if removed and at > #line then line = table.concat(out):match("^.*[^ \t]") or "" else line = table.concat(out) end
  if #added == 0 then return line:find("[^ \t]") and line or nil end
  local text = table.concat(added, " ")
  if not line:find("[^ \t]") then return line .. text end
  return line .. (line:find("[ \t]$") and "" or " ") .. text
end

local function check_property(name, value)
  local word = type(name) == "string" and name:find("^%S+$") and not name:find("%z") and not name:find("%+$")
  need(word, "a property name is one word that does not end in +")
  local reserved = name:find("^:") or name:find(":$") or name:upper() == "END" or name:upper() == "PROPERTIES"
  need(not reserved, "the property name " .. name .. " is not allowed")
  need(value == false or one_line(value) and not padded(value), "a property value is one line without spaces around it")
end

local function property_text(name, value) return ":" .. name .. ":" .. (value ~= "" and " " .. value or "") end

local function property_lines(lines, section, wanted)
  if not section.properties_row then
    local out = {}
    for _, entry in ipairs(wanted) do if entry.value then out[#out + 1] = property_text(entry.name, entry.value) end end
    return #out > 0 and vim.list_extend(vim.list_extend({ ":PROPERTIES:" }, out), { ":END:" }) or {}
  end
  local out, base = {}, {}
  for _, property in ipairs(section.properties) do base[property.name:upper()] = property.row end
  local by_name = {}
  for _, entry in ipairs(wanted) do by_name[entry.name:upper()] = entry end
  local at = 1
  for row = section.properties_row + 1, section.properties_end - 2 do
    local line, property = lines[row + 1], section.properties[at]
    if property and property.row == row then at = at + 1 else property = nil end
    local key = property and property.name:upper()
    local entry = key and (by_name[key] or by_name[key:gsub("%+$", "")])
    if not entry then
      out[#out + 1] = line
    elseif entry.value and base[key] == row and key == entry.name:upper() then
      local colon = line:sub(1, property.first):match("^.*:()")
      local gap = line:sub(colon, property.first)
      out[#out + 1] = line:sub(1, colon - 1) .. (entry.value ~= "" and (gap ~= "" and gap or " ") .. entry.value or "")
      entry.done = true
    end
  end
  local indent = lines[section.properties_row + 1]:match("^[ \t]*")
  for _, entry in ipairs(wanted) do
    if entry.value and not entry.done then out[#out + 1] = indent .. property_text(entry.name, entry.value) end
  end
  if #out == 0 then return {} end
  table.insert(out, 1, lines[section.properties_row + 1])
  out[#out + 1] = lines[section.properties_end]
  return out
end

function M.apply(lines, hunks)
  local order = {}
  for index, hunk in ipairs(hunks) do order[index] = { hunk = hunk, index = index } end
  table.sort(order, function(a, b)
    if a.hunk.from ~= b.hunk.from then return a.hunk.from < b.hunk.from end
    if (a.hunk.to == a.hunk.from) ~= (b.hunk.to == b.hunk.from) then return a.hunk.to == a.hunk.from end
    if (a.hunk.rank or 0) ~= (b.hunk.rank or 0) then return (a.hunk.rank or 0) < (b.hunk.rank or 0) end
    return a.index < b.index
  end)
  local out, row = {}, 0
  for _, entry in ipairs(order) do
    local hunk = entry.hunk
    if hunk.from < row then refuse("overlap", ("two changes touch line %d"):format(hunk.from + 1)) end
    for i = row + 1, hunk.from do out[#out + 1] = lines[i] end
    vim.list_extend(out, hunk.lines)
    row = hunk.to
  end
  for i = row + 1, #lines do out[#out + 1] = lines[i] end
  return out
end

local FIELDS = { "state", "priority", "commented", "title", "tags" }

local KNOWN = { heading = true, planning = true, properties = true, bookkeeping = true }
for _, name in ipairs(FIELDS) do KNOWN[name] = true end

local function check_request(request)
  need(type(request) == "table", "a change is a table of fields")
  for name in pairs(request) do need(KNOWN[name], tostring(name) .. " is not a field of a heading") end
  need(request.planning == nil or type(request.planning) == "table", "planning is a table of dates")
  local list = request.properties
  need(list == nil or type(list) == "table" and vim.islist(list), "properties are a list of names and values")
  for _, property in ipairs(list or {}) do need(type(property) == "table", "properties are a list of names and values") end
end

local function is_bookkeeping(name)
  name = name:upper():gsub("%+$", "")
  if name == "LAST_REPEAT" then return true end
  return vim.iter(config.options().usage_properties):any(function(own) return own:upper():gsub("%+$", "") == name end)
end

M.is_bookkeeping = is_bookkeeping

function M.is_assignment(name)
  name = name:upper():gsub("%+$", "")
  return name == "AGENT" or name == "AGENT_LAST"
end

local function with_counter(heading, title)
  if type(title) ~= "string" or padded(title) or #counters.cookies(title, "title") > 0 then return title end
  local kept = { title ~= "" and title or nil }
  for _, cookie in ipairs(counters.cookies(heading.title, "title")) do
    kept[#kept + 1] = heading.title:sub(cookie.first + 1, cookie.last)
  end
  return table.concat(kept, " ")
end

local function merge(outline, requests)
  need(type(requests) == "table" and vim.islist(requests), "the changes are a list")
  local merged, order = {}, {}
  for _, request in ipairs(requests) do
    check_request(request)
    M.check_heading(outline, request.heading, true)
    local key = request.heading or outline.preamble
    local into = merged[key]
    if not into then
      into = { heading = request.heading, planning = {}, properties = {}, names = {} }
      merged[key] = into
      order[#order + 1] = into
    end
    local function once(present, name) if present then refuse("overlap", "two changes set " .. name .. " of the same heading") end end
    for _, name in ipairs(FIELDS) do
      if request[name] ~= nil then
        once(into[name] ~= nil, name)
        into[name] = name == "title" and request.heading and with_counter(request.heading, request.title) or request[name]
      end
    end
    for name, value in pairs(request.planning or {}) do
      need(PLANNING[name], tostring(name) .. " is not a planning keyword")
      once(into.planning[name] ~= nil, name:upper())
      into.planning[name] = planning_date(name, value)
    end
    for _, property in ipairs(request.properties or {}) do
      check_property(property.name, property.value)
      need(request.bookkeeping or not is_bookkeeping(property.name), property.name .. " is written by the plugin only")
      once(into.names[property.name:upper()], property.name)
      into.names[property.name:upper()] = true
      into.properties[#into.properties + 1] = { name = property.name, value = property.value }
    end
  end
  return order
end

function M.comment_end(lines)
  local row = 0
  while row < #lines and (lines[row + 1]:find("^[ \t]*#$") or lines[row + 1]:find("^[ \t]*# ")) do row = row + 1 end
  return row
end

local function field_hunks(outline, settings, wanted)
  local lines, heading, hunks = outline.lines, wanted.heading, {}
  local section = parse.section(outline, heading)
  local line_changed = false
  for _, name in ipairs(FIELDS) do
    if wanted[name] ~= nil then
      need(heading, "the top of the file has no " .. name)
      CHECKS[name](wanted[name], settings)
      line_changed = true
    end
  end
  if line_changed then
    hunks[#hunks + 1] = { from = heading.row, to = heading.row + 1, lines = { heading_line(heading, lines[heading.row + 1], wanted) } }
  end
  local top = heading and heading.row + 1 or M.comment_end(lines)
  if next(wanted.planning) then
    need(heading, "the top of the file has no planning line")
    local row = section.planning_row
    local line = planning_line(row and lines[row + 1] or "", section.planning_entries, wanted.planning)
    if row or line then hunks[#hunks + 1] = { from = row or top, to = row and row + 1 or top, lines = { line } } end
  end
  if #wanted.properties > 0 then
    local from = section.properties_row or section.planning_row and section.planning_row + 1 or top
    hunks[#hunks + 1] = { from = from, to = section.properties_end or from, lines = property_lines(lines, section, wanted.properties) }
  end
  return hunks, section
end

local function rows(lines, from, to)
  local out = {}
  for row = from, to - 1 do out[#out + 1] = lines[row + 1] end
  return out
end

local function planning_values(lines, section, skip)
  local out, line = {}, section.planning_row and lines[section.planning_row + 1]
  for _, entry in ipairs(section.planning_entries) do
    if skip[entry.name] == nil then out[#out + 1] = entry.name .. line:sub(entry.value_first + 1, entry.value_last) end
  end
  return out
end

local function property_values(section, skip)
  local out = {}
  for _, property in ipairs(section.properties) do
    if not skip[(property.name:upper():gsub("%+$", ""))] then out[#out + 1] = property.name .. ":" .. property.value end
  end
  return out
end

local function check_meaning(outline, new, wanted, section, heading)
  local old = wanted.heading
  local function same(condition, name)
    need(condition, "the change would also alter the " .. (name == "commented" and "COMMENT mark" or name))
  end
  if old then
    same(heading.level == old.level, "level")
    for _, name in ipairs(FIELDS) do
      local expected = wanted[name]
      if expected == nil then expected = old[name] end
      same(vim.deep_equal(expected or false, heading[name] or false), name)
    end
  end
  local after = parse.section(new, heading)
  for name in pairs(PLANNING) do
    local value = wanted.planning[name]
    local expected = section.planning[name]
    if value == false then expected = nil elseif value then expected = date.at(value, 0) end
    same(M.same_date(expected, after.planning[name]), name:upper() .. " date")
  end
  local before_values = planning_values(outline.lines, section, wanted.planning)
  local after_values = planning_values(new.lines, after, wanted.planning)
  same(vim.deep_equal(before_values, after_values), "planning line")
  local values = {}
  for _, property in ipairs(after.properties) do values[property.name:upper()] = property.value end
  for _, property in ipairs(wanted.properties) do
    local name = property.name:upper()
    same((values[name] or false) == property.value and not values[name .. "+"], property.name .. " property")
  end
  same(vim.deep_equal(property_values(section, wanted.names), property_values(after, wanted.names)), "other properties")
  local function body(lines, part, at)
    local from = part.properties_end or part.planning_row and part.planning_row + 1 or at and at.row + 1 or 0
    local top = not at and part.properties_row and rows(lines, 0, part.properties_row) or {}
    return vim.list_extend(top, rows(lines, from, (at or {}).section_end or 0))
  end
  if old then same(vim.deep_equal(body(outline.lines, section, old), body(new.lines, after, heading)), "text below the heading") end
end

local function set_fields(outline, settings, requests)
  local order, hunks, sections = merge(outline, requests), {}, {}
  for index, wanted in ipairs(order) do
    local own
    own, sections[index] = field_hunks(outline, settings, wanted)
    vim.list_extend(hunks, own)
  end
  local new = parse.outline(M.apply(outline.lines, hunks), settings)
  need(#new.headings == #outline.headings, "the change would add or remove a heading")
  for index, wanted in ipairs(order) do
    check_meaning(outline, new, wanted, sections[index], wanted.heading and new.headings[wanted.heading.index])
  end
  return new.lines, hunks
end

function M.reread(lines, settings)
  local fresh = settings.again(lines)
  local outline = parse.outline(lines, fresh)
  local changed = {}
  local names = vim.tbl_keys(vim.tbl_extend("force", settings.states, fresh.states))
  local same = vim.iter(names):all(function(name)
    local a, b = settings.states[name], fresh.states[name]
    return a ~= nil and b ~= nil and a.done == b.done
  end)
  if not same then
    local before = parse.outline(lines, settings)
    for index, heading in ipairs(outline.headings) do
      local old = before.headings[index]
      if heading.state ~= old.state or heading.done ~= old.done then changed[#changed + 1] = heading.row end
    end
  end
  return outline, changed
end

function M.fields(outline, settings, requests)
  local function trace(err) return type(err) == "table" and err or debug.traceback(err) end
  local ok, result, hunks = xpcall(set_fields, trace, outline, settings, requests)
  if ok then return result, hunks end
  if type(result) == "table" then return nil, result end
  error(result, 0)
end

return M
