local address = require("straps-org.address")
local batch = require("straps-org.batch")
local config = require("straps-org.config")
local depends = require("straps-org.depends")
local limits = require("straps-org.limits")
local parse = require("straps-org.parse")
local records = require("straps-org.records")

local M = {}

local PROTECTED = { TOOLS = true, MODEL = true, BUDGET = true, DEPENDS = true, CHECK = true, AUTOSTART = true }
local INHERITED = { "TOOLS", "MODEL", "BUDGET" }
local NAMES = vim.tbl_keys(PROTECTED)
local NONE = {}
local MARK = "\239\187\191"

local function is_end(line) return line:upper():find("^[ \t]*:END:[ \t]*$") ~= nil end

local function surely_has_none(lines, row, limit)
  for number = row, limit do
    local line = lines[number]
    if is_end(line) or not line:find("^[ \t]*:") then return true end
    local name = line:match("^[ \t]*:([%w_-]+)%+?:")
    name = name and name:upper()
    if not name or name == "END" or name == "ID" or name == "AGENT" or PROTECTED[name] then return false end
  end
  return true
end

local function read_heading(outline, heading)
  local lines, row, limit = outline.lines, heading and heading.row + 2 or 1, (heading or outline.preamble).section_end
  if heading then
    if row <= limit and parse.is_planning(lines[row]) then row = row + 1 end
    if surely_has_none(lines, row, limit) then return NONE, nil, { properties = {} } end
  end
  local section, own = parse.properties(outline, heading), {}
  for _, line in ipairs(limits.lines(section, NAMES)) do
    own[line.name] = (own[line.name] or "") .. (line.adds and "\n+" or "\n=") .. line.value
  end
  return own, parse.property(section, "ID"), section
end

local function reader(outline)
  local known = {}
  local function read(index)
    if known[index] then return known[index] end
    local heading = outline.headings[index]
    local above = heading and read(heading.parent and heading.parent.index or 0).effective or NONE
    local own, id, section = read_heading(outline, heading)
    local effective = above
    for _, name in ipairs(INHERITED) do
      if own[name] then
        if effective == above then effective = vim.tbl_extend("force", {}, above) end
        effective[name] = own[name] .. "\n^" .. (above[name] or "")
      end
    end
    known[index] = { own = own, effective = effective, id = id, section = section }
    return known[index]
  end
  return read
end

local function is_metadata(line) return line ~= nil and (line:find("^[ \t]*:") ~= nil or parse.is_planning(line) == true) end

local function same_properties(old, new, from, to)
  local a, b = old.headings[from], new.headings[to]
  if a.level ~= b.level then return false end
  if old.lines[a.row + 1] ~= new.lines[b.row + 1] and address.title(a) ~= address.title(b) then return false end
  for step = 2, math.huge do
    local line = a.row + step <= a.section_end and old.lines[a.row + step] or nil
    local now = b.row + step <= b.section_end and new.lines[b.row + step] or nil
    if line ~= now then return not is_metadata(line) and not is_metadata(now) end
    if not is_metadata(line) or is_end(line) then return true end
  end
end

local function same_inherited(old, new)
  for _, name in ipairs(INHERITED) do if old[name] ~= new[name] then return false end end
  return true
end

local function unchanged_headings(old, new, read_old, read_new)
  local origin, first, shift = {}, 1, #new.headings - #old.headings
  local least = math.min(#old.headings, #new.headings)
  local function above(read, heading) return read(heading.parent and heading.parent.index or 0).effective end
  local function is_same(from, to)
    return same_properties(old, new, from, to) and same_inherited(above(read_old, old.headings[from]), above(read_new, new.headings[to]))
  end
  while first <= least and is_same(first, first) do
    origin[first] = first
    first = first + 1
  end
  for index = #old.headings, first, -1 do
    if index + shift < first then break end
    if is_same(index, index + shift) then origin[index + shift] = index elseif shift ~= 0 then break end
  end
  return origin
end

local function rest_of(outline, read, skipped)
  local rest = { headings = {}, lines = outline.lines, settings = outline.settings }
  local all_limits = { [0] = read(0) }
  for index, heading in ipairs(outline.headings) do
    if not skipped[index] then
      rest.headings[#rest.headings + 1] = heading
      all_limits[#rest.headings] = read(index)
    end
  end
  return rest, all_limits
end

local function refuse(message, ...) error({ message = message:format(...) }, 0) end
local function names_of(own) return table.concat(vim.fn.sort(vim.tbl_keys(own)), ", ") end

local function takes_title(before, after, old, new)
  local now, was, gone = {}, {}, {}
  for _, heading in ipairs(after.headings) do now[address.title(heading)] = true end
  for index, heading in ipairs(before.headings) do
    local title = address.title(heading)
    was[title] = true
    if not now[title] and next(old[index].own) then gone[vim.inspect(old[index].own)] = true end
  end
  for index, heading in ipairs(after.headings) do
    if next(new[index].own) and was[address.title(heading)] and gone[vim.inspect(new[index].own)] then return true end
  end
  return false
end

local function check(old, new)
  local read_old, read_new = reader(old), reader(new)
  local origin, kept = unchanged_headings(old, new, read_old, read_new), {}
  for index, from in pairs(origin) do kept[from] = index end
  local before, old_limits = rest_of(old, read_old, kept)
  local after, new_limits = rest_of(new, read_new, origin)
  local ok, pairs_of_rest = pcall(batch.check_replaced, before, after, old_limits, new_limits)
  if not ok then
    if type(pairs_of_rest) ~= "table" or not takes_title(before, after, old_limits, new_limits) then error(pairs_of_rest, 0) end
    refuse("%s in an edit that also removes or renames a heading", pairs_of_rest.message)
  end
  local stays = {}
  for _, from in pairs(pairs_of_rest) do stays[from] = true end
  for index, heading in ipairs(before.headings) do
    if not stays[index] and parse.property(old_limits[index].section, "AGENT") then
      refuse('an agent cannot remove "%s", because this heading has AGENT', address.title(heading))
    end
  end
  for index, heading in ipairs(after.headings) do
    local known = old_limits[pairs_of_rest[index]]
    if known then
      if known.id and next(known.own) and known.id ~= new_limits[index].id then
        refuse('an agent cannot change the ID of "%s", because this heading has %s', address.title(heading), names_of(known.own))
      end
    elseif new_limits[index].own.DEPENDS then
      local problem = depends.problem_of(new, heading)
      if problem then refuse('DEPENDS of "%s": %s', address.title(heading), problem) end
    end
  end
end

local function without_returns(lines)
  if not lines or not lines[1] or lines[1]:byte(-1) ~= 13 then return lines end
  for row = 2, #lines - 1 do if lines[row]:byte(-1) ~= 13 then return lines end end
  return vim.tbl_map(function(line) return (line:gsub("\r$", "")) end, lines)
end

local function has_mark(lines) return lines ~= nil and lines[1] ~= nil and vim.startswith(lines[1], MARK) end

local function without_mark(lines)
  if not has_mark(lines) then return lines end
  local out = vim.list_slice(lines)
  out[1] = out[1]:sub(#MARK + 1)
  return out
end

local function drop_setup_lines(settings)
  settings.setting_lines = vim.tbl_filter(function(line) return not line.setup_file end, settings.setting_lines)
end

local function same_lines(old, new)
  if #old ~= #new then return false end
  for row, line in ipairs(old) do if new[row] ~= line then return false end end
  return true
end

local function compare(before, after, from, to)
  if from == to and before and after and same_lines(before, after) then return nil end
  local function outline_of(lines, path) return parse.outline(lines, config.for_lines(lines, path)) end
  local old, new = outline_of(before or {}, from), outline_of(after or {}, to)
  if not before or not after then
    drop_setup_lines(old.settings)
    drop_setup_lines(new.settings)
  end
  local ok, problem = pcall(function()
    batch.check_settings(old, new, "the file")
    check(old, new)
    batch.check_fixed(old, new, records.by_id(), true)
  end)
  if ok then return nil end
  if type(problem) ~= "table" then error(problem, 0) end
  return problem.message
end

function M.problem(before, after, from, to)
  before, after, to = without_returns(before), without_returns(after), to or from
  local problem = compare(without_mark(before), without_mark(after), from, to)
  if problem or not before or not has_mark(after) then return problem end
  return compare(before, after, from, to)
end

return M
