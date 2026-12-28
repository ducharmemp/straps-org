local change = require("straps-org.change")
local counters = require("straps-org.counters")
local parse = require("straps-org.parse")
local structure = require("straps-org.structure")

local M = {}

local PARTS = { heading = true, metadata = true, body = true, subtree = true, preamble = true, file = true }

local function refuse(reason, message, more) error(vim.tbl_extend("force", { reason = reason, message = message }, more or {}), 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

local PASSES = 8
local PART_END = "* "

local function hash(lines)
  local text = table.concat(lines, "\n")
  if select(2, text:gsub("\n", "")) ~= math.max(#lines - 1, 0) then
    text = table.concat(vim.tbl_map(function(line) return (line:gsub("\n", "\0n")) end, lines), "\n")
  end
  return vim.fn.sha256(text .. (#lines > 0 and "\n" or "")):sub(1, 16)
end

local function without_counters(text)
  if not text:find("[", 1, true) then return text end
  local changes = counters.cookies(text, "title")
  for _, cookie in ipairs(changes) do cookie.row, cookie.text = 0, "" end
  return counters.apply({ text }, changes)[1]
end

local function plain(title)
  if not title:find("[%[\t]") and not title:find("  ", 1, true) and not title:find("^%s") and not title:find("%s$") then return title end
  for _ = 1, PASSES do
    local out = vim.trim((without_counters(title):gsub("[ \t]+", " ")))
    if out == title then break end
    title = out
  end
  return title
end

function M.title(heading) return plain(heading.title) end

function M.path(heading)
  local out = {}
  while heading do
    table.insert(out, 1, M.title(heading))
    heading = heading.parent
  end
  return out
end

local function heading_lines(outline, heading)
  local line, span = outline.lines[heading.row + 1], heading.columns.title
  local text = line:sub(1, span[1]) .. without_counters(line:sub(span[1] + 1, span[2])) .. line:sub(span[2] + 1)
  local marks = { heading.done and "done" or "", heading.priority or "", heading.commented and "comment" or "" }
  return { text, without_counters(heading.title), heading.state or "", table.concat(marks, " "), table.concat(heading.tags, ":") }
end

local function metadata_text(outline, heading)
  local section = parse.section(outline, heading)
  local out = not heading and vim.list_slice(outline.lines, 1, section.properties_row or 0) or {}
  if section.planning_row then out[1] = outline.lines[section.planning_row + 1] end
  if not section.properties_row then return out end
  local skipped = {}
  for _, property in ipairs(section.properties) do skipped[property.row] = change.is_bookkeeping(property.name) or nil end
  local kept = {}
  for row = section.properties_row + 1, section.properties_end - 2 do
    if not skipped[row] then kept[#kept + 1] = outline.lines[row + 1] end
  end
  if #kept == 0 then return out end
  out[#out + 1] = outline.lines[section.properties_row + 1]
  vim.list_extend(out, kept)
  out[#out + 1] = outline.lines[section.properties_end]
  return out
end

local function each_in_subtree(outline, heading, visit)
  local index = heading.index
  while outline.headings[index] and outline.headings[index].row < heading.subtree_end do
    visit(outline.headings[index])
    index = index + 1
  end
end

local function subtree_text(outline, heading)
  local out = {}
  each_in_subtree(outline, heading, function(each)
    vim.list_extend(out, heading_lines(outline, each))
    vim.list_extend(out, metadata_text(outline, each))
    out[#out + 1] = PART_END
    vim.list_extend(out, structure.body(outline, each))
    out[#out + 1] = PART_END
  end)
  return out
end

local REVISIONS = {
  heading = heading_lines,
  metadata = function(outline, heading) return metadata_text(outline, heading) end,
  body = function(outline, heading) return structure.body(outline, heading) end,
  subtree = subtree_text,
  preamble = function(outline) return vim.list_slice(outline.lines, 1, outline.preamble.section_end) end,
  file = function(outline) return outline.lines end,
}

local function present_text(outline, heading, part)
  if part == "file" then return outline.lines end
  if part == "preamble" then return REVISIONS.preamble(outline) end
  if part == "heading" then return { outline.lines[heading.row + 1] } end
  if part == "subtree" then return vim.list_slice(outline.lines, heading.row + 1, heading.subtree_end) end
  local from, to = structure.body_range(outline, heading, parse.section(outline, heading))
  if part == "body" then return vim.list_slice(outline.lines, from + 1, to) end
  return vim.list_slice(outline.lines, heading and heading.row + 2 or 1, from)
end

function M.revision(outline, heading, part) return hash(REVISIONS[part](outline, heading)) end

function M.revisions(outline, heading)
  local out = {}
  if not heading then
    for _, part in ipairs({ "metadata", "body", "preamble" }) do out[part] = M.revision(outline, nil, part) end
    return out
  end
  for _, part in ipairs({ "heading", "metadata", "body", "subtree" }) do out[part] = M.revision(outline, heading, part) end
  return out
end

local function own_id(section) return (parse.property(section, "ID")) end

local function collect_ids(outline)
  local out, seen = {}, {}
  for index, line in ipairs(outline.lines) do
    if line:find("^[ \t]*:[Ii][Dd]:[ \t]") then
      local heading = parse.at(outline, index - 1)
      local key = heading or outline.preamble
      if not seen[key] then
        seen[key] = true
        local id = own_id(parse.properties(outline, heading))
        if id and id ~= "" then
          out[id] = out[id] or {}
          table.insert(out[id], heading or false)
        end
      end
    end
  end
  return out
end

local function collect_paths(outline)
  local top, nodes = { below = {}, headings = {} }, {}
  for _, heading in ipairs(outline.headings) do
    local above, title = heading.parent and nodes[heading.parent] or top, M.title(heading)
    local node = above.below[title] or { below = {}, headings = {} }
    above.below[title], nodes[heading] = node, node
    node.headings[#node.headings + 1] = heading
  end
  return top, nodes
end

local tables = setmetatable({}, { __mode = "k" })

local function known_about(outline)
  tables[outline] = tables[outline] or {}
  return tables[outline]
end

local function lookup(outline)
  local known = known_about(outline)
  if not known.top then known.top, known.nodes = collect_paths(outline) end
  return known
end

function M.ids(outline)
  local known = known_about(outline)
  known.ids = known.ids or collect_ids(outline)
  return known.ids
end

local function numbered_ids(outline)
  local out = {}
  for id, headings in pairs(M.ids(outline)) do
    out[id] = vim.tbl_map(function(heading) return heading and heading.index or 0 end, headings)
  end
  return out
end

function M.holders(outline, id)
  local known = known_about(outline)
  known.numbers = known.numbers or numbered_ids(outline)
  local out = {}
  for _, number in ipairs(known.numbers[id] or {}) do out[#out + 1] = outline.headings[number] end
  return out
end

local function changed_rows(old, new)
  local first, last, shift = 1, #old, #new - #old
  local shortest = math.min(#old, #new)
  while first <= shortest and old[first] == new[first] do first = first + 1 end
  while last >= first and last + shift >= first and old[last] == new[last + shift] do last = last - 1 end
  return first, last, last + shift
end

local function has_stars(lines, first, last)
  for index = first, last do if lines[index]:byte(1) == 42 then return true end end
  return false
end

function M.keep_ids(old, new)
  local numbers = tables[old] and tables[old].numbers
  if not numbers or #old.headings ~= #new.headings then return end
  local first, old_last, new_last = changed_rows(old.lines, new.lines)
  if has_stars(old.lines, first, old_last) or has_stars(new.lines, first, new_last) then return end
  local heading = parse.at(new, math.max(0, first - 2))
  local before = heading and old.headings[heading.index]
  local was, is = parse.properties(old, before), parse.properties(new, heading)
  if parse.property(was, "ID+") or parse.property(is, "ID+") then return end
  if own_id(was) == own_id(is) then known_about(new).numbers = numbers end
end

local function file_revision(outline)
  local known = known_about(outline)
  known.revision = known.revision or M.revision(outline, nil, "file")
  return known.revision
end

local function describe(outline, heading)
  if not heading then return { preamble = true } end
  return { line = heading.row + 1, path = M.path(heading), revision = file_revision(outline) }
end

local function by_id(outline, id)
  need(type(id) == "string", "an ID is text")
  need(id:find("%S"), "the ID is empty")
  local found = M.ids(outline)[id] or {}
  if #found == 0 then refuse("missing", "no heading in this file has the ID " .. id) end
  if #found > 1 then
    local matches = {}
    for index, heading in ipairs(found) do matches[index] = describe(outline, heading) end
    refuse("duplicate_id", ("%d places have the ID %s; use the path or preamble of one"):format(#found, id), { matches = matches })
  end
  return found[1] or nil
end

local function check_path(path)
  need(type(path) == "table" and vim.islist(path) and #path > 0, "a path is a list of titles")
  for _, title in ipairs(path) do need(type(title) == "string", "a path is a list of titles") end
end

local function by_path(outline, address)
  check_path(address.path)
  local node = lookup(outline).top
  for depth, title in ipairs(address.path) do
    node = node.below[title] or node.below[plain(title)]
    if not node then
      local above = depth > 1 and ' under "' .. table.concat(address.path, " / ", 1, depth - 1) .. '"' or ""
      refuse("missing", ('there is no heading "%s"%s'):format(title, above))
    end
  end
  local found = node.headings
  if address.revision then
    for _, heading in ipairs(found) do
      if heading.row + 1 == address.line and address.revision == file_revision(outline) then return heading end
    end
  elseif #found == 1 then
    return found[1]
  end
  local matches, path = {}, table.concat(address.path, " / ")
  for index, heading in ipairs(found) do matches[index] = describe(outline, heading) end
  if address.revision == file_revision(outline) then
    refuse("missing", ('line %s has no heading with the path "%s"'):format(address.line, path), { matches = matches })
  elseif address.revision then
    refuse("stale", ('the file changed since the address of "%s" was made'):format(path), { matches = matches })
  end
  refuse("ambiguous", ('%d headings have the path "%s"; give the line and revision of one'):format(#found, path), { matches = matches })
end

local KINDS = { id = true, path = true, preamble = true, line = true, revision = true }

local function find(outline, address)
  need(type(address) == "table", "an address is a table with an ID, a path or preamble")
  for name in pairs(address) do need(KINDS[name], "an address has no field " .. tostring(name)) end
  local given = (address.id ~= nil and 1 or 0) + (address.path ~= nil and 1 or 0) + (address.preamble ~= nil and 1 or 0)
  need(given == 1, "an address has one of ID, path or preamble")
  need(address.line == nil or type(address.line) == "number", "the line of an address is a number")
  need(address.revision == nil or type(address.revision) == "string", "the revision of an address is text")
  need((address.line == nil) == (address.revision == nil), "the line and revision of an address belong together")
  need(address.line == nil or address.path ~= nil, "only a path has a line and a revision")
  if address.preamble ~= nil then
    need(address.preamble == true, "preamble is true")
    return nil
  end
  if address.id ~= nil then return by_id(outline, address.id) end
  return by_path(outline, address)
end

function M.find(outline, address)
  local function trace(err) return type(err) == "table" and err or debug.traceback(err) end
  local ok, result = xpcall(find, trace, outline, address)
  if ok then return true, result end
  if type(result) == "table" then return false, result end
  error(result, 0)
end

function M.with_path(outline, path)
  local node = lookup(outline).top
  for _, title in ipairs(path) do node = node and node.below[title] end
  return node and node.headings or {}
end

function M.told_twice(outline, id)
  local found = M.ids(outline)[id] or {}
  if #found < 2 then return nil end
  local lines = vim.tbl_map(function(heading) return tostring(heading and heading.row + 1 or 1) end, found)
  local last = table.remove(lines)
  return ("in lines %s and %s. Delete it at %s"):format(table.concat(lines, ", "), last, #found == 2 and "one of them" or "all but one")
end

function M.position(outline, heading)
  for index, each in ipairs(lookup(outline).nodes[heading].headings) do if each == heading then return index end end
end

function M.nth(outline, path, index) return M.with_path(outline, path)[index] end

function M.of(outline, heading)
  if not heading then return { preamble = true } end
  local id = own_id(parse.section(outline, heading))
  if id and id ~= "" and #(M.ids(outline)[id] or {}) == 1 then return { id = id } end
  local address = { path = M.path(heading) }
  if #lookup(outline).nodes[heading].headings > 1 then
    address.line, address.revision = heading.row + 1, file_revision(outline)
  end
  return address
end

local NAMES = {
  heading = "heading line", metadata = "planning and properties", body = "text", subtree = "subtree",
  preamble = "top of the file", file = "file",
}

function M.check(outline, heading, expected)
  if type(expected) ~= "table" then return { reason = "invalid", message = "the revisions are a table" } end
  local known, problem = pcall(change.check_heading, outline, heading, true)
  if not known then return problem end
  local parts = vim.tbl_keys(expected)
  for _, part in ipairs(parts) do
    if not PARTS[part] then return { reason = "invalid", message = "there is no revision for " .. tostring(part) } end
    if type(expected[part]) ~= "string" then return { reason = "invalid", message = ("the revision of %s is text"):format(part) } end
    if not heading and (part == "heading" or part == "subtree") or heading and part == "preamble" then
      return { reason = "invalid", message = ("this address has no revision for the %s"):format(NAMES[part]) }
    end
  end
  table.sort(parts)
  local current, names = {}, {}
  for _, part in ipairs(parts) do
    local revision = M.revision(outline, heading, part)
    if revision ~= expected[part] then
      names[#names + 1] = NAMES[part]
      current[part] = { text = table.concat(present_text(outline, heading, part), "\n"), revision = revision }
    end
  end
  if #names == 0 then return nil end
  return { reason = "stale", message = "changed since it was read: " .. table.concat(names, ", "), current = current }
end

function M.new_id()
  local bytes = { vim.uv.random(16):byte(1, 16) }
  bytes[7], bytes[9] = bytes[7] % 16 + 64, bytes[9] % 64 + 128
  local text = ("%02x"):rep(16):format(unpack(bytes))
  return table.concat({ text:sub(1, 8), text:sub(9, 12), text:sub(13, 16), text:sub(17, 20), text:sub(21) }, "-")
end

return M
