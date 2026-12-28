local address = require("straps-org.address")
local cinch = require("straps-org.cinch")
local org_links = require("straps-org.links")
local parse = require("straps-org.parse")
local structure = require("straps-org.structure")

local M = {}

local known = setmetatable({}, { __mode = "k" })

local function words_of(outline, heading)
  local out, seen = {}, {}
  for word in (parse.property(parse.properties(outline, heading), "DEPENDS") or ""):gmatch("[^%s,]+") do
    if not seen[word] then seen[word], out[#out + 1] = true, word end
  end
  return out
end

local function line_of(outline, heading)
  for _, property in ipairs(parse.properties(outline, heading).properties) do
    if property.name:upper():gsub("%+$", "") == "DEPENDS" then return property.row + 1 end
  end
  return heading.row + 1
end

local function previous_of(outline)
  local out, last = {}, {}
  for _, heading in ipairs(outline.headings) do
    local above = heading.parent or outline
    last[above] = last[above] or {}
    out[heading] = last[above][heading.level]
    if heading.state then last[above][heading.level] = heading end
  end
  return out
end

local function read_heading(outline, heading, previous)
  local link = { heading = heading, line = line_of(outline, heading), names = {}, user = false, wrong = {}, twice = {} }
  local named, words = {}, words_of(outline, heading)
  local function wrong(text, id) table.insert(link.wrong, { text = text, id = id }) end
  if #words == 0 then wrong("DEPENDS is empty. Write previous, user or the ID of a heading") end
  for _, word in ipairs(words) do
    local found = word ~= "previous" and address.ids(outline)[word] or {}
    local other = word == "previous" and previous[heading] or found[1] or nil
    if word == "user" then
      link.user = true
    elseif word == "previous" and not other then
      wrong("previous, but no heading with a state comes before it on the same level below the same parent", word)
    elseif word ~= "previous" and #found == 0 then
      wrong(('no heading in this file has the ID "%s"'):format(word), word)
    elseif #found > 1 then
      link.twice[#link.twice + 1] = word
    elseif not other then
      wrong(('"%s" is the ID of the file, and not of a heading'):format(word))
    elseif not named[other] then
      named[other], link.names[#link.names + 1] = true, other
    end
  end
  return link
end

local function read(outline)
  local out, previous = { by_heading = {}, list = {} }, nil
  for _, heading in ipairs(outline.headings) do
    if parse.property(parse.properties(outline, heading), "DEPENDS") then
      previous = previous or previous_of(outline)
      local link = read_heading(outline, heading, previous)
      out.by_heading[heading], out.list[#out.list + 1] = link, link
    end
  end
  return out
end

function M.read(outline)
  known[outline] = known[outline] or read(outline)
  return known[outline]
end

function M.link(outline, heading) return M.read(outline).by_heading[heading] end

local function names_of(links, heading)
  local link = links.by_heading[heading]
  return link and not heading.done and link.names or {}
end

local function circles(links)
  local out, state, path = {}, {}, {}
  local function visit(heading)
    if state[heading] == "left" then return end
    if state[heading] == "open" then
      local circle = {}
      for position = #path, 1, -1 do
        table.insert(circle, 1, path[position])
        if path[position] == heading then break end
      end
      out[#out + 1] = circle
      return
    end
    state[heading], path[#path + 1] = "open", heading
    for _, other in ipairs(names_of(links, heading)) do visit(other) end
    state[heading], path[#path] = "left", nil
  end
  for _, link in ipairs(links.list) do visit(link.heading) end
  return out
end

local function circle_text(circle)
  local titles = vim.tbl_map(function(heading) return ('"%s"'):format(address.title(heading)) end, circle)
  titles[#titles + 1] = titles[1]
  return "the headings wait for each other in a circle: " .. table.concat(titles, " after ")
end

local function circle_from(links, start)
  local seen, path = {}, { start }
  local function visit(heading)
    for _, other in ipairs((links.by_heading[heading] or { names = {} }).names) do
      if other == start then return true end
      if not seen[other] then
        seen[other], path[#path + 1] = true, other
        if visit(other) then return true end
        path[#path] = nil
      end
    end
  end
  return visit(start) and path or nil
end

function M.problem_of(outline, heading)
  local link = M.link(outline, heading)
  if not link then return nil end
  if link.wrong[1] then return link.wrong[1].text end
  if link.twice[1] then return ('more than one heading in this file has the ID "%s"'):format(link.twice[1]) end
  local circle = circle_from(M.read(outline), heading)
  return circle and circle_text(circle)
end

local function named_rows(outline)
  local out, is_read = { ID = {}, DEPENDS = {} }, {}
  for _, heading in ipairs(outline.headings) do
    for _, property in ipairs(parse.properties(outline, heading).properties) do
      local name = property.name:upper()
      local rows = out[name == "DEPENDS+" and "DEPENDS" or name]
      if rows then rows[#rows + 1] = property end
      is_read[property.row + 1] = true
    end
  end
  return out, is_read
end

local function misplaced_name(lines, is_read)
  local is_literal = structure.literal_rows(lines)
  for number, line in ipairs(lines) do
    local name = line:upper():match("^%s*:(%u+)%+?:%s")
    local has_name = (name == "ID" or name == "DEPENDS") and line:find("%f[%w]step:[%w_-]")
    if has_name and not is_literal[number] and not is_read[number] then
      return ('the line "%s" does not count. ID and DEPENDS go in the drawer directly below the heading'):format(vim.trim(line))
    end
  end
end

local function name_problem(word, name)
  if name:find("^[%w_-]+$") then return nil end
  return ('"%s" is no name. A name after step: holds only letters, digits, _ and -'):format(word)
end

function M.with_ids(lines, settings, given, ids_of_file)
  local rows, is_read = named_rows(parse.outline((structure.escape_literals(lines)), settings))
  local problem = misplaced_name(lines, is_read)
  if problem then return nil, problem end
  local function is_taken(name)
    return ids_of_file["step:" .. name] and ("step:%s is the ID of an existing heading. Choose another name"):format(name) or nil
  end
  local out, made, is_used = vim.list_slice(lines), {}, {}
  local function replace(property, value)
    local line = lines[property.row + 1]
    out[property.row + 1] = line:sub(1, property.first) .. value .. line:sub(property.last + 1)
  end
  for name in vim.spairs(given) do
    problem = is_taken(name)
    if problem then return nil, problem end
  end
  for _, property in ipairs(rows.ID) do
    local name = property.value:match("^step:(.*)$")
    problem = name and (name_problem(property.value, name) or is_taken(name))
    if problem then return nil, problem end
    if name and (made[name] or given[name]) then return nil, ("step:%s names two headings"):format(name) end
    if name then
      made[name] = address.new_id()
      replace(property, made[name])
    end
  end
  for _, property in ipairs(rows.DEPENDS) do
    replace(property, (property.value:gsub("[^%s,]+", function(word)
      local name = word:match("^step:(.*)$")
      if not name then return word end
      is_used[name] = true
      local id = made[name] or given[name]
      if not id and not ids_of_file[word] then
        problem = problem or name_problem(word, name) or ("DEPENDS has %s, and no heading has this name"):format(word)
      end
      return id or word
    end)))
  end
  if problem then return nil, problem end
  for _, name in ipairs(vim.fn.sort(vim.tbl_keys(given))) do
    if not is_used[name] then return nil, ("steps names %s, and no DEPENDS has step:%s"):format(name, name) end
  end
  return out, made
end

function M.twice(outline, id)
  local found = address.ids(outline)[id] or {}
  if #found < 2 then return nil end
  local first, second = found[1] and found[1].row + 1 or 1, found[2]
  return { heading = second, line = second.row + 1,
    text = ("its ID is also at line %d. Delete it at %s"):format(first, #found == 2 and "one of them" or "all but one") }
end

function M.problems(outline, is_known)
  local links, out, seen = M.read(outline), {}, {}
  local settings = outline.settings
  for _, name in ipairs({ "DEPENDS", "CHECK" }) do
    if settings.properties[name] or settings.empty_properties[name] then
      out[#out + 1] = { line = 0, text = ("a #+PROPERTY line cannot give %s. Write it at the heading"):format(name) }
    end
  end
  for _, link in ipairs(links.list) do
    for _, id in ipairs(link.heading.done and {} or link.twice) do
      if not seen[id] then seen[id], out[#out + 1] = true, M.twice(outline, id) end
    end
    for _, each in ipairs(link.heading.done and {} or link.wrong) do
      if not (each.id and is_known and is_known(link.heading, each.id)) then
        out[#out + 1] = { heading = link.heading, line = link.line, text = each.text }
      end
    end
  end
  for _, circle in ipairs(circles(links)) do
    out[#out + 1] = { heading = circle[1], line = links.by_heading[circle[1]].line, text = circle_text(circle) }
  end
  table.sort(out, function(a, b) return a.line < b.line end)
  return out
end

local function connected(links, starts)
  local near, taken, pending = {}, {}, {}
  local function join(a, b)
    near[a] = near[a] or {}
    table.insert(near[a], b)
  end
  for _, link in ipairs(links.list) do
    near[link.heading] = near[link.heading] or {}
    for _, other in ipairs(link.names) do
      join(link.heading, other)
      join(other, link.heading)
    end
  end
  for _, heading in ipairs(starts) do if near[heading] then pending[#pending + 1] = heading end end
  while #pending > 0 do
    local heading = table.remove(pending)
    if not taken[heading] then
      taken[heading] = true
      vim.list_extend(pending, near[heading])
    end
  end
  return taken
end

function M.connected(outline, starts) return connected(M.read(outline), starts) end

function M.set(outline, heading)
  local links = M.read(outline)
  local taken = heading and connected(links, { heading }) or {}
  if not next(taken) then
    local below = vim.tbl_filter(function(each)
      return not heading or each.row > heading.row and each.row < heading.subtree_end
    end, outline.headings)
    taken = connected(links, below)
  end
  if not next(taken) and heading and parse.property(parse.properties(outline, heading), "CHECK") then taken[heading] = true end
  return vim.tbl_filter(function(each) return taken[each] == true end, outline.headings)
end

function M.order(outline, headings, started)
  local links, waits, out, is_in = M.read(outline), {}, {}, {}
  for _, heading in ipairs(headings) do is_in[heading] = true end
  for _, heading in ipairs(headings) do
    waits[heading] = {}
    for _, other in ipairs(heading ~= started and names_of(links, heading) or {}) do
      if is_in[other] then waits[heading][other] = true end
    end
  end
  local left = vim.list_slice(headings)
  table.sort(left, function(a, b) return a.row < b.row end)
  while #left > 0 do
    local position
    for index, heading in ipairs(left) do
      if not next(waits[heading]) then
        position = index
        break
      end
    end
    if not position then return nil end
    local heading = table.remove(left, position)
    out[#out + 1] = heading
    for _, each in ipairs(left) do waits[each][heading] = nil end
  end
  return out
end

function M.words(outline, heading)
  local link = M.link(outline, heading)
  if not link or heading.done then return nil end
  local first, more = link.names[1], #link.names - 1
  if not first then return link.user and { front = "after your yes", title = "", back = "", short = "after your yes" } or nil end
  return { front = "after ", title = (cinch.written(org_links.plain(address.title(first)))),
    back = more > 0 and (" and %d more"):format(more) or "",
    short = "after" }
end

return M
