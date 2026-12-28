local address = require("straps-org.address")
local batch = require("straps-org.batch")
local counters = require("straps-org.counters")
local datetree = require("straps-org.datetree")
local limits = require("straps-org.limits")
local parse = require("straps-org.parse")
local structure = require("straps-org.structure")

local M = {}

local function refuse(reason, message, more) error(vim.tbl_extend("force", { reason = reason, message = message }, more or {}), 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

local function used(result, report)
  if not result then error(report, 0) end
  return result, report
end

local FIELDS = {
  refile = { op = true, at = true, revisions = true, file = true, to = true, place = true },
  archive = { op = true, at = true, revisions = true },
}

function M.check(operation)
  if type(operation) ~= "table" or not FIELDS[operation.op] then return "a transfer is refile or archive" end
  for name in pairs(operation) do
    if not FIELDS[operation.op][name] then return ("%s has no field %s"):format(operation.op, tostring(name)) end
  end
  if operation.op == "refile" and type(operation.file) ~= "string" then return "refile needs a file" end
end

local function located(outline, at)
  local ok, heading = address.find(outline, at)
  if not ok then error(heading, 0) end
  return heading
end

local function inherited(text, heading, name, base)
  local parts, above = {}, heading
  while true do
    local value, complete = parse.property(parse.section(text.outline, above), name)
    if value then table.insert(parts, 1, value) end
    if complete then break end
    if not above then
      if base then table.insert(parts, 1, base) end
      break
    end
    above = above.parent
  end
  local value = table.concat(parts, " ")
  return value ~= "" and value ~= "nil" and value or nil
end

local function expanded(setting, path)
  return (setting:gsub("%%([s%%])", function(letter) return letter == "s" and vim.fs.basename(path) or "%" end))
end

local function location_of(text, heading)
  local setting = inherited(text, heading, "ARCHIVE", text.settings.properties.ARCHIVE) or text.settings.archive
  need(vim.trim(setting) ~= "", "the archive setting of " .. text.path .. " is empty")
  local file, below = setting:match("^(.-)::(.*)$")
  file, below = expanded(vim.trim(file or setting), text.path), expanded(vim.trim(below or ""), text.path)
  local tree = below:match("^datetree/(.*)$")
  if tree then below = vim.trim(tree) end
  need(below == "" or below:find("^%*+ +%S"), ('the archive heading "%s" does not start with a star and a space'):format(below))
  below = below ~= "" and below or nil
  if file == "" then return { heading = below, tree = tree ~= nil } end
  if not file:find("^[/~]") then file = vim.fs.dirname(text.path) .. "/" .. file end
  need(file == text.path or not text.path:find("_archive$"), text.path .. " is an archive file already")
  return { file = file, heading = below, tree = tree ~= nil }
end

function M.archives_of(text)
  local out, seen = {}, {}
  local function add(heading)
    local ok, place = pcall(location_of, text, heading)
    if ok and place.file and not seen[place.file] then out[#out + 1], seen[place.file] = place.file, true end
  end
  add(nil)
  for number, line in ipairs(text.outline.lines) do
    if line:find("^%s*:[Aa][Rr][Cc][Hh][Ii][Vv][Ee]%+?:") then add(parse.at(text.outline, number - 1)) end
  end
  return out
end

local function category(text, heading)
  local base = text.settings.category or vim.fn.fnamemodify(text.path, ":t:r")
  return inherited(text, heading, "CATEGORY", base) or base
end

local function shown(title) return (title:gsub("%[%[[^%]]*%]%[(.-)%]%]", "%1"):gsub("%[%[([^%]]*)%]%]", "%1")) end

local function stamp(now)
  local time = now and os.time({ year = now.year, month = now.month, day = now.day, hour = now.hour, min = now.minute }) or os.time()
  local day = ({ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" })[os.date("*t", time).wday]
  return os.date("%Y-%m-%d ", time) .. day .. os.date(" %H:%M", time)
end

local function tags_above(heading)
  local out, seen, above = {}, {}, {}
  for _, tag in ipairs(heading.tags) do seen[tag] = true end
  local parent = heading.parent
  while parent do
    table.insert(above, 1, parent)
    parent = parent.parent
  end
  for _, each in ipairs(above) do
    for _, tag in ipairs(each.tags) do
      if not seen[tag] then out[#out + 1], seen[tag] = tag, true end
    end
  end
  return out, seen
end

local function archive_fields(text, heading, now, inside)
  local from_above, seen = tags_above(heading)
  local tags, properties = vim.list_extend({}, from_above), {}
  for _, tag in ipairs(text.settings.filetags) do if not seen[tag] then tags[#tags + 1], seen[tag] = tag, true end end
  local function add(name, value)
    value = vim.trim(value or "")
    if value ~= "" then properties[#properties + 1] = { name = "ARCHIVE_" .. name, value = value } end
  end
  add("TIME", stamp(now))
  add("FILE", vim.fn.fnamemodify(text.path, ":~"))
  add("OLPATH", heading.parent and table.concat(vim.tbl_map(shown, address.path(heading.parent)), "/"))
  add("CATEGORY", category(text, heading))
  add("TODO", heading.state)
  add("ITAGS", table.concat(tags, " "))
  local own = inside and #from_above > 0 and vim.list.unique(vim.list_extend(vim.list_extend({}, heading.tags), from_above)) or nil
  return { op = "set", properties = properties, tags = own }
end

local function read(lines, text)
  local settings = text.settings.again(lines)
  return { outline = parse.outline(lines, settings), settings = settings, path = text.path }
end

local function exact(outline, heading)
  return { path = address.path(heading), line = heading.row + 1, revision = address.revision(outline, nil, "file") }
end

local function change(text, heading, operation, agent, assigned, moves_limits)
  operation.at = exact(text.outline, heading)
  local context = { agent = agent, assigned = assigned, moves_limits = moves_limits }
  local new, results = batch.apply(text.outline, text.settings, { operations = { operation } }, context)
  if not new then
    results.operation = nil
    error(results, 0)
  end
  return read(new.lines, text), results[1], context.changes, context.rows
end

local function joined(first, second)
  if not first or not second then return nil end
  local out = {}
  for old, row in pairs(first) do out[old] = second[row] end
  return out
end

local function rows_after(before, after, added)
  local kept, rows = {}, {}
  for index in ipairs(after.headings) do kept[index] = index end
  for position = #added, 1, -1 do
    for _ = 1, added[position].headings do table.remove(kept, added[position].index) end
  end
  for index, heading in ipairs(before.headings) do rows[heading.row] = after.headings[kept[index]].row end
  return rows
end

local function heading_key(heading)
  local marks = { heading.level, heading.state or "", heading.priority or "", heading.commented and "comment" or "" }
  return table.concat(marks, " ") .. " " .. address.title(heading):gsub("%Z+", vim.fn.tolower)
end

local function with_archive_heading(text, line)
  local wanted = parse.outline({ line }, text.settings).headings[1]
  need(address.title(wanted) ~= "", ('the archive heading "%s" has no title'):format(line))
  local key = heading_key(wanted)
  for _, heading in ipairs(text.outline.headings) do
    if heading_key(heading) == key then return text, heading, {} end
  end
  local lines = vim.list_extend({}, text.outline.lines)
  lines[#lines + 1] = line
  local new = read(lines, text)
  local heading = new.outline.headings[#new.outline.headings]
  need(#new.outline.headings == #text.outline.headings + 1, "the archive heading cannot be added to " .. text.path)
  return new, heading, { { row = heading.row, index = heading.index, headings = 1 } }
end

local function with_archive_tree(text, day, line)
  local added = {}
  local function add(target, place, lines)
    local new, report = used(structure.place(text.outline, text.settings, target, place, lines))
    text = read(new, text)
    added[#added + 1] = { row = report.row, index = parse.at(text.outline, report.row).index, headings = #lines }
  end
  local titles = datetree.titles("day", day)
  local found = datetree.find(text.outline, nil, titles)
  if #found.missing > 0 then
    add(found.before or found.parent, found.before and "before" or "last", datetree.nested(found.missing, {}))
    found = datetree.find(text.outline, nil, titles)
  end
  if not line then return text, found.parent, added end
  local wanted = heading_key(parse.outline({ line }, text.settings).headings[1]):match("^%d+ (.*)$")
  local function child()
    return vim.iter(found.parent.children):find(function(each) return heading_key(each):match("^%d+ (.*)$") == wanted end)
  end
  if not child() then
    add(found.parent, "last", { (line:gsub("^%*+", "*")) })
    found = datetree.find(text.outline, nil, titles)
  end
  return text, child(), added
end

local function archive_target(text, place, heading, now)
  if place.tree then
    local closed = parse.section(heading.outline, heading.heading).planning.closed
    return with_archive_tree(text, closed and closed.valid and closed or now or os.date("*t"), place.heading)
  end
  if place.heading then
    return with_archive_heading(text, place.heading)
  end
  return text, nil, {}
end

local function each_heading(outline, heading, visit)
  local index = heading.index
  while outline.headings[index] and outline.headings[index].row < heading.subtree_end do
    visit(outline.headings[index], index - heading.index)
    index = index + 1
  end
end

local function check_rights(source, heading, destination, moved)
  local name = limits.wider(limits.read(source.outline, heading), limits.read(destination.outline, moved))
  if name then
    refuse("protected", ('an agent cannot move "%s" there, because %s would limit it less'):format(address.title(heading), name))
  end
end

local function other_states(source, heading, destination, moved)
  local out, seen = {}, {}
  each_heading(source.outline, heading, function(each, offset)
    local now = destination.outline.headings[moved.index + offset]
    local word = (each.state ~= now.state or each.done ~= now.done) and (each.state or now.state)
    if word and not seen[word] then out[#out + 1], seen[word] = word, true end
  end)
  return #out > 0 and out or nil
end

local function level_changes(source, heading, destination, moved)
  local out = {}
  each_heading(source.outline, heading, function(each, offset)
    local now = destination.outline.headings[moved.index + offset]
    if now.level ~= each.level then
      out[#out + 1] = { kind = "level", from = each.level, to = now.level, title = address.title(now),
        address = address.of(destination.outline, now), line = now.row + 1 }
    end
  end)
  return out
end

local function find_source(text, operation, context)
  local heading = located(text.outline, operation.at)
  need(heading, operation.op .. " needs a heading")
  local revisions = operation.revisions == nil and {} or operation.revisions
  need(type(revisions) == "table", "revisions are a table")
  local problem = address.check(text.outline, heading, revisions)
  if problem then error(problem, 0) end
  need(not context.checked or revisions.subtree, operation.op .. " needs the revision of the subtree")
  batch.check_clocks(text.outline, heading, context)
  return heading
end

local function location(text, operation, author)
  return location_of(text, find_source(text, operation, author and { agent = author.agent, assigned = author.assigned } or {}))
end

local function described(text, heading)
  return { address = address.of(text.outline, heading), line = heading.row + 1, revisions = address.revisions(text.outline, heading),
    state = heading.state }
end

local function target_of(text, operation)
  if operation.to == nil then return nil, operation.place or "last" end
  return located(text.outline, operation.to), operation.place or "last"
end

local function within(text, operation, context)
  local heading = find_source(text, operation, context)
  local index, place, start, target, rows = heading.index, "last", text.outline, nil, nil
  if operation.op == "archive" then
    local fields = archive_fields(text, heading, context.now, true)
    local added
    text, target, added = archive_target(text, location_of(text, heading), { outline = text.outline, heading = heading }, context.now)
    local row = heading.row
    for _, each in ipairs(added) do if each.row <= row then index, row = index + each.headings, row + each.headings end end
    rows = rows_after(start, text.outline, added)
    local changed, _, _, changed_rows = change(text, text.outline.headings[index], fields, context.agent, context.assigned)
    text, rows = changed, joined(rows, changed_rows)
    target = target and text.outline.headings[target.index]
  else
    target, place = target_of(text, operation)
  end
  local to = target and exact(text.outline, target) or { preamble = true }
  heading = text.outline.headings[index]
  local move = { op = "move", to = to, place = place }
  local new, result, changes, moved_rows = change(text, heading, move, context.agent, context.assigned, true)
  context.changes = changes
  if context.agent then check_rights(text, heading, new, parse.at(new.outline, result.line - 1)) end
  if operation.op == "archive" then rows = joined(rows, moved_rows) else rows = moved_rows end
  return { source = new.outline.lines, results = { result }, rows = rows }
end

local function between(source, destination, operation, context)
  local heading = find_source(source, operation, context)
  local original = vim.list_slice(source.outline.lines, heading.row + 1, heading.subtree_end)
  local rest, _, _, source_rows = change(source, heading, { op = "delete" }, false)
  local from, target, place, untouched, added = source, nil, "last", destination, {}
  if operation.op == "archive" then
    from = change(source, heading, archive_fields(source, heading, context.now, false), false)
    destination, target, added = archive_target(destination, location_of(source, heading),
      { outline = source.outline, heading = heading }, context.now)
  else
    target, place = target_of(destination, operation)
  end
  local moving = from.outline.headings[heading.index]
  local subtree = vim.list_slice(from.outline.lines, moving.row + 1, moving.subtree_end)
  local lines, report = used(structure.place(destination.outline, destination.settings, target, place, subtree))
  local placed = read(lines, destination)
  local moved = parse.at(placed.outline, report.row)
  if moved.parent then
    placed = read((counters.refresh(lines, placed.settings, { moved.parent.row })), destination)
    moved = placed.outline.headings[moved.index]
  end
  local count = 0
  each_heading(source.outline, heading, function() count = count + 1 end)
  added[#added + 1] = { index = moved.index, headings = count }
  batch.check_ids(untouched.outline, placed.outline)
  if context.agent then
    batch.check_file_limits(source.outline, rest.outline, source.path)
    batch.check_file_limits(untouched.outline, placed.outline, destination.path, { lines = source.outline.lines, moved = original })
    check_rights(source, heading, placed, moved)
    batch.check_open_clocks({ source.outline, untouched.outline }, { rest.outline, placed.outline },
      function(from, to) return from.title == to.title end, context.assigned or {})
    batch.check_fixed(source.outline, rest.outline, context.assigned or {})
    batch.check_fixed(untouched.outline, placed.outline, context.assigned or {})
  end
  context.changes = level_changes(source, heading, placed, moved)
  local result = described(placed, moved)
  result.other_states = other_states(source, heading, placed, moved)
  return {
    source = rest.outline.lines, destination = placed.outline.lines, results = { result },
    source_rows = source_rows, destination_rows = rows_after(untouched.outline, placed.outline, added),
    has_id = next(address.ids(parse.outline(original, source.settings))) ~= nil,
  }
end

for name, run in pairs({ location = location, within = within, between = between }) do
  M[name] = function(...)
    local function trace(err) return type(err) == "table" and err or debug.traceback(err) end
    local ok, result = xpcall(run, trace, ...)
    if ok then return result end
    if type(result) == "table" then return nil, result end
    error(result, 0)
  end
end

return M
