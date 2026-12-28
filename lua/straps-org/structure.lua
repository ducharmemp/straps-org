local change = require("straps-org.change")
local config = require("straps-org.config")
local parse = require("straps-org.parse")

local M = {}

local DEEPEST_LEVEL = 1000
local LITERAL = { src = true, example = true, export = true, comment = true }

local function refuse(reason, message) error({ reason = reason, message = message }, 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

local function blank(line) return not line:find("[^ \t]") end

local function slice(lines, from, to)
  local out = {}
  for row = from, to - 1 do out[#out + 1] = lines[row + 1] end
  return out
end

local function check_lines(lines)
  need(type(lines) == "table" and vim.islist(lines), "the text is a list of lines")
  for _, line in ipairs(lines) do
    need(type(line) == "string" and not line:find("[%z\n]"), "each line is text without a line break or a NUL byte")
  end
end

local function bookkeeping(section)
  local drawer_name = config.options().log_drawer:upper()
  local rows, clocks, drawer, clock_drawer = {}, {}, nil, nil
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if node.type == "clock" then
        rows[node.row] = true
        clocks[#clocks + 1] = node.row
      end
      visit(node.children)
      local is_log = node.type == "drawer" and node.name:upper() == drawer_name
      if is_log or node.type == "drawer" and #node.children > 0 then
        local only_clocks = true
        for _, child in ipairs(node.children) do only_clocks = only_clocks and child.type == "clock" end
        if only_clocks then
          for row = node.row, node.end_row - 1 do rows[row] = true end
          clock_drawer = clock_drawer or #node.children > 0 and node.name or nil
        elseif is_log then
          drawer = drawer or node.row
        end
      end
    end
  end
  visit(section.elements)
  return rows, clocks, drawer, clock_drawer
end

M.bookkeeping = bookkeeping

local function rows_without(from, to, rows)
  local out = {}
  for row = from, to - 1 do if not rows[row] then out[#out + 1] = row end end
  return out
end

local function without(lines, from, to, rows)
  return vim.tbl_map(function(row) return lines[row + 1] end, rows_without(from, to, rows))
end

local function body_range(outline, heading, section)
  local from = section.properties_end or section.planning_row and section.planning_row + 1 or heading and heading.row + 1 or 0
  local to = (heading or outline.preamble).section_end
  while to > from and blank(outline.lines[to]) do to = to - 1 end
  return from, to
end

M.body_range = body_range

function M.body_rows(outline, heading)
  local section = parse.section(outline, heading)
  local from, to = body_range(outline, heading, section)
  return rows_without(from, to, (bookkeeping(section)))
end

function M.body(outline, heading)
  local section = parse.section(outline, heading)
  local from, to = body_range(outline, heading, section)
  local out = without(outline.lines, from, to, (bookkeeping(section)))
  while #out > 0 and blank(out[#out]) do out[#out] = nil end
  return out
end

local function literal_ends(lines)
  local ends, open, nearest = {}, vim.defaulttable(), {}
  for at = #lines, 1, -1 do
    local word, kind = lines[at]:lower():match("^[ \t]*#%+(%a+)_(%S+)")
    if LITERAL[kind] and word == "end" and lines[at]:find("_%a+[ \t]*$") then
      table.insert(open[kind], at)
      nearest[kind] = at
    elseif LITERAL[kind] and word == "begin" then
      ends[at] = table.remove(open[kind]) or nearest[kind]
    elseif lines[at]:find("^%*+ ") then
      nearest = {}
    end
  end
  return ends
end

function M.literal_rows(lines)
  local ends, out, at = literal_ends(lines), {}, 1
  while at <= #lines do
    for row = at + 1, (ends[at] or at) - 1 do out[row] = true end
    at = (ends[at] or at) + 1
  end
  return out
end

local function escape_once(lines)
  local ends = literal_ends(lines)
  local out, escaped, i = {}, 0, 1
  while i <= #lines do
    local close = ends[i]
    out[#out + 1] = lines[i]
    for at = i + 1, (close or i) do
      local line = lines[at]
      if at < close and (line:find("^%*") or line:find("^[ \t]*#%+")) then
        local indent, rest = line:match("^([ \t]*)(.*)$")
        line, escaped = indent .. "," .. rest, escaped + 1
      end
      out[#out + 1] = line
    end
    i = (close or i) + 1
  end
  return out, escaped
end

local function escape_literals(lines)
  local total, count = 0, nil
  repeat
    lines, count = escape_once(lines)
    total = total + count
  until count == 0
  return lines, total
end

M.escape_literals = escape_literals

local function incoming_body(lines, settings)
  local wrapped = vim.list_extend({ "* x", "" }, lines)
  local outline = parse.outline(wrapped, settings)
  need(#outline.headings == 1, "the text has a heading line; insert it as a heading, or indent the line")
  local rows, clocks, drawer = bookkeeping(parse.section(outline, outline.headings[1]))
  local before = 0
  for row = 2, (drawer or 0) - 1 do if rows[row] then before = before + 1 end end
  return without(wrapped, 2, #wrapped, rows), #clocks, drawer and drawer - 2 - before
end

function M.set_body(outline, settings, heading, lines, as_is)
  check_lines(lines)
  change.check_heading(outline, heading, true)
  local section = parse.section(outline, heading)
  local from, to = body_range(outline, heading, section)
  local _, clocks, _, clock_drawer = bookkeeping(section)
  local escaped = 0
  if not as_is then lines, escaped = escape_literals(lines) end
  local text, dropped, drawer = incoming_body(lines, settings)
  while #text > 0 and blank(text[#text]) do text[#text] = nil end
  local expected = vim.list_slice(text)
  local carried = {}
  for _, row in ipairs(clocks) do carried[#carried + 1] = outline.lines[row + 1] end
  if #carried > 0 then
    if not drawer then
      local name = clock_drawer or config.options().log_drawer
      drawer = heading and 0 or change.comment_end(text)
      table.insert(text, drawer + 1, ":" .. name .. ":")
      table.insert(text, drawer + 2, ":END:")
    end
    text = change.apply(text, { { from = drawer + 1, to = drawer + 1, lines = carried } })
  end
  local hunk = { from = from, to = to, lines = text, rank = 1 }
  local new, affected = change.reread(change.apply(outline.lines, { hunk }), settings)
  local index = heading and heading.index
  need(#new.headings == #outline.headings, "the text would add or remove a heading")
  need(not heading or #affected == 0, "the text would change the states of other headings")
  local after_heading = index and new.headings[index]
  local after = parse.section(new, after_heading)
  need(after.planning_row == section.planning_row, "the text would become the heading's planning line")
  local same_drawer = after.properties_row == section.properties_row and after.properties_end == section.properties_end
  need(same_drawer, "the text would become a property drawer")
  local _, kept = bookkeeping(after)
  need(#kept == #clocks, "the text would hide clock lines")
  need(vim.deep_equal(M.body(new, after_heading), expected), "the text would be read as something else in this place")
  return new.lines, { hunks = { hunk }, escaped = escaped, dropped = dropped, carried = #carried, affected = affected }
end

local function relevel(lines, delta, settings)
  local outline, out = parse.outline(lines, settings), vim.list_slice(lines)
  for _, heading in ipairs(outline.headings) do
    need(heading.level + delta >= 1, "a heading cannot go above the top level")
    need(delta <= 0 or heading.level + delta <= DEEPEST_LEVEL, "a heading cannot go below level " .. DEEPEST_LEVEL)
    out[heading.row + 1] = ("*"):rep(heading.level + delta) .. lines[heading.row + 1]:sub(heading.level + 1)
  end
  return out, outline
end

local function first_level(outline, target, moved)
  local level = target and target.level + 1 or 1
  local child = outline.headings[target and target.index + 1 or 1]
  while child and moved and child.row >= moved.row and child.row < moved.subtree_end do child = outline.headings[child.index + 1] end
  return child and math.max(level, child.level) or level
end

local function destination(outline, target, place, moved)
  change.check_heading(outline, target, true)
  if place == "before" or place == "after" then
    need(target, "this place needs a heading")
    return place == "before" and target.row or target.subtree_end, target.level
  end
  need(place == "first" or place == "last", "the place is before, after, first or last")
  if place == "first" then return (target or outline.preamble).section_end, first_level(outline, target, moved) end
  return target and target.subtree_end or #outline.lines, target and target.level + 1 or 1
end

local function fitted(lines, level, settings)
  check_lines(lines)
  need(#lines > 0 and lines[1]:find("^%*+ "), "the text must start with a heading")
  local first = #lines[1]:match("^%*+")
  local out, outline = relevel(lines, level - first, settings)
  for _, heading in ipairs(outline.headings) do need(heading.level >= first, "a later heading is above the first one") end
  return out
end

local function finish(outline, settings, hunks, count)
  for _, hunk in ipairs(hunks) do hunk.rank = 2 end
  local new, affected = change.reread(change.apply(outline.lines, hunks), settings)
  need(#new.headings == #outline.headings + count, "the change would alter other headings")
  need(#affected == 0, "the change would alter the states of other headings")
  return new.lines, { hunks = hunks }
end

local function count_headings(lines, settings) return #parse.outline(lines, settings).headings end

local function insert(outline, settings, target, place, lines, before, after)
  local row, level = destination(outline, target, place)
  local text = vim.list_extend(vim.list_slice(before or {}), fitted(lines, level, settings))
  vim.list_extend(text, after or {})
  local result, report = finish(outline, settings, { { from = row, to = row, lines = text } }, count_headings(text, settings))
  report.row = row + #(before or {})
  return result, report
end

function M.place(outline, settings, target, place, lines) return insert(outline, settings, target, place, lines) end

local function blanks(count)
  need(count == nil or type(count) == "number" and count >= 0 and count % 1 == 0, "the number of empty lines is a whole number")
  return vim.fn["repeat"]({ "" }, count or 0)
end

function M.insert(outline, settings, target, place, lines, empty)
  check_lines(lines)
  need(empty == nil or type(empty) == "table", "empty is a table with before and after")
  local text, escaped = escape_literals(lines)
  local result, report = insert(outline, settings, target, place, text, empty and blanks(empty.before), empty and blanks(empty.after))
  report.escaped = escaped
  return result, report
end

local function subtree(outline, heading)
  change.check_heading(outline, heading)
  return slice(outline.lines, heading.row, heading.subtree_end)
end

function M.delete(outline, settings, heading)
  local lines = subtree(outline, heading)
  return finish(outline, settings, { { from = heading.row, to = heading.subtree_end, lines = {} } }, -count_headings(lines, settings))
end

function M.copy(outline, settings, heading, target, place)
  return insert(outline, settings, target, place, subtree(outline, heading))
end

function M.move(outline, settings, heading, target, place)
  change.check_heading(outline, heading)
  local row, level = destination(outline, target, place, heading)
  local inside = target and target.row >= heading.row and target.row < heading.subtree_end
  if inside then refuse("overlap", "a heading cannot move into itself") end
  local lines = fitted(subtree(outline, heading), level, settings)
  local size = heading.subtree_end - heading.row
  local hunks = { { from = heading.row, to = heading.subtree_end, lines = {} }, { from = row, to = row, lines = lines } }
  local result, report = finish(outline, settings, hunks, 0)
  report.row = row > heading.row and row - size or row
  return result, report
end

function M.shift(outline, settings, heading, delta, whole)
  change.check_heading(outline, heading)
  need(whole == nil or type(whole) == "boolean", "whole is true or false")
  need(type(delta) == "number" and delta % 1 == 0, "the level changes by a whole number")
  local to = whole and heading.subtree_end or heading.row + 1
  local lines = relevel(slice(outline.lines, heading.row, to), delta, settings)
  return finish(outline, settings, { { from = heading.row, to = to, lines = lines } }, 0)
end

for _, name in ipairs({ "set_body", "insert", "place", "delete", "copy", "move", "shift" }) do
  local run = M[name]
  M[name] = function(...)
    local function trace(err) return type(err) == "table" and err or debug.traceback(err) end
    local ok, result, report = xpcall(run, trace, ...)
    if ok then return result, report end
    if type(result) == "table" then return nil, result end
    error(result, 0)
  end
end

return M
