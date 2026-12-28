local change = require("straps-org.change")
local config = require("straps-org.config")
local counters = require("straps-org.counters")
local date = require("straps-org.date")
local inline = require("straps-org.inline")
local meaning = require("straps-org.meaning")
local parse = require("straps-org.parse")

local M = {}

local NOTE_KINDS = { note = "Note taken on %s", refile = "Refiled on %s" }
local MOVED = {
  scheduled = { rule = "reschedule", changed = "Rescheduled from %s on %s", removed = "Not scheduled, was %s on %s" },
  deadline = { rule = "redeadline", changed = "New deadline from %s on %s", removed = "Removed deadline, was %s on %s" },
}

local function refuse(reason, message) error({ reason = reason, message = message }, 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

local function blank(line) return not line:find("[^ \t]") end

local function check_now(now)
  now = now or os.date("*t")
  need(type(now) == "table", "the time is a table with year, month, day, hour and minute")
  local out = { active = false, year = now.year, month = now.month, day = now.day, hour = now.hour, minute = now.minute or now.min }
  for _, part in ipairs({ "year", "month", "day", "hour", "minute" }) do
    need(type(out[part]) == "number" and out[part] % 1 == 0, "the time has no " .. part)
  end
  local read = date.at(date.format(out), 0)
  need(read and read.valid and change.same_date(read, out), "the time is not a date of the calendar")
  return out
end

local function note_lines(text)
  if text == nil then return {} end
  need(type(text) == "string", "a note is text")
  text = text:gsub("\r\n", "\n")
  need(not text:find("[%z\r]"), "a note cannot hold a carriage return or a NUL character")
  local lines = vim.split(text, "\n", { plain = true })
  local first, last = 1, #lines
  while first <= last and blank(lines[first]) do first = first + 1 end
  while last >= first and blank(lines[last]) do last = last - 1 end
  return vim.list_slice(lines, first, last)
end

local function entry_lines(header, note, indent)
  local out = {}
  if header then out[1] = indent .. "- " .. header .. (#note > 0 and " \\\\" or "") end
  for index, line in ipairs(note) do
    local start = not header and index == 1 and "- " or "  "
    out[#out + 1] = blank(line) and "" or indent .. start .. line
  end
  return out
end

local function padded(text) return text .. (" "):rep(12 - vim.fn.strdisplaywidth(text)) end

local function state_header(entry, stamp)
  local new, old = '"' .. entry.new .. '"', entry.old and '"' .. entry.old .. '"' or ""
  return ("State %s from %s %s"):format(padded(new), padded(old), stamp)
end

local function each_drawer(nodes, name, visit)
  for _, node in ipairs(nodes or {}) do
    if node.type == "drawer" and node.name:upper() == name:upper() then visit(node) end
    each_drawer(node.children, name, visit)
  end
end

local function find_drawer(section, name)
  local found
  each_drawer(section.elements, name, function(node) found = found or node end)
  return found
end

local function indent_from(lines, from, to)
  for row = from, to - 1 do
    if not blank(lines[row + 1]) then return lines[row + 1]:match("^[ \t]*") end
  end
end

local function body_start(heading, section)
  return section.properties_end or section.planning_row and section.planning_row + 1 or heading.row + 1
end

local function place(outline, heading, section, name)
  local lines, drawer = outline.lines, name and find_drawer(section, name)
  if drawer then
    local own = lines[drawer.row + 1]:match("^[ \t]*")
    return { row = drawer.row + 1, indent = indent_from(lines, drawer.row + 1, drawer.end_row - 1) or own }
  end
  local row = body_start(heading, section)
  local above = row > heading.row + 1 and lines[row]:match("^[ \t]*") or ""
  if name then return { row = row, indent = above, new_drawer = name } end
  return { row = row, indent = indent_from(lines, row, heading.section_end) or above }
end

local function width_of(text)
  local width = 0
  for char in text:gmatch(".") do width = char == "\t" and width + 8 - width % 8 or width + 1 end
  return width
end

local function separators(lines, section, row, indent, described)
  local at = row
  while at < #lines and blank(lines[at + 1]) do at = at + 1 end
  if at >= #lines then return {} end
  local other = width_of(lines[at + 1]:match("^[ \t]*")) > width_of(indent)
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if node.type == "list" and node.row == at and not node.affiliated_row then
        other = other or node.ordered or (node.children[1].tag ~= nil) ~= described
      end
      visit(node.children)
    end
  end
  visit(section.elements)
  local out = {}
  for _ = at - row + 1, other and 2 or 0 do out[#out + 1] = "" end
  return out
end

local function insertion(spot, lines)
  if spot.new_drawer then
    lines = vim.list_extend({ spot.indent .. ":" .. spot.new_drawer .. ":" }, lines)
    lines[#lines + 1] = spot.indent .. ":END:"
  end
  return { from = spot.row, to = spot.row, lines = lines }
end

local function each_clock(nodes, visit)
  for _, node in ipairs(nodes or {}) do
    if node.type == "clock" then visit(node) end
    each_clock(node.children, visit)
  end
end

local function read_clock(lines, node)
  local found = date.clock(lines[node.row + 1]) or {}
  local running = found.start ~= nil and not found.stop and blank(lines[node.row + 1]:sub(found.last + 1))
  return { row = node.row, start = found.start, running = running }
end

local function running_clocks(outline, section)
  local out = {}
  each_clock(section.elements, function(node)
    local clock = read_clock(outline.lines, node)
    if clock.running then out[#out + 1] = clock end
  end)
  return out
end

local function closed_clock(outline, clock, now)
  local minutes = date.span(clock.start, now)
  if not minutes then return nil end
  local text = outline.lines[clock.row + 1]:sub(1, clock.start.last)
  text = ("%s--%s => %2d:%02d"):format(text, date.format(now), math.floor(minutes / 60), minutes % 60)
  return { from = clock.row, to = clock.row + 1, lines = { text }, keeps = true }, minutes
end

local function origins(count, hunks)
  local rows, marked = {}, {}
  for row = 0, count - 1 do rows[row + 1] = row end
  for index, hunk in ipairs(hunks) do
    local lines = {}
    for i = 1, #hunk.lines do lines[i] = hunk.keeps and hunk.from + i - 1 or false end
    marked[index] = { from = hunk.from, to = hunk.to, lines = lines }
  end
  return change.apply(rows, marked)
end

local FORBIDDEN = { keyword = "a keyword", clock = "a clock line" }

local function check_added(new, heading, source, texts)
  local expected = {}
  for row = heading.row, heading.section_end - 1 do
    local line = new.lines[row + 1]
    if source[row + 1] == false and texts[line] == "clock" then expected[row] = true end
  end
  local ends = {}
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if source[node.row + 1] == false then
        local what = FORBIDDEN[node.type]
        need(not what or expected[node.row], "the note has a line that would be read as " .. tostring(what))
      end
      if node.type == "list" then
        for _, item in ipairs(node.children) do
          ends[item.row] = item.end_row
          visit(item.children)
        end
      else
        visit(node.children)
      end
    end
  end
  visit(parse.section(new, heading).elements)
  local row = heading.row
  while row < heading.section_end do
    local size = source[row + 1] == false and texts[new.lines[row + 1]]
    if type(size) == "number" then
      need(ends[row] == row + size, "the note would end early; it has two blank lines or a line that closes its drawer")
      row = row + size
    else
      row = row + 1
    end
  end
end

local function finish(outline, settings, hunks, headings, texts, touched, expected, joins, offsets)
  local lines = outline.lines
  local new = outline
  if #hunks > 0 then
    local source = origins(#lines, hunks)
    local affected
    new, affected = change.reread(change.apply(lines, hunks), settings)
    need(#new.headings == #outline.headings, "the change would add or remove a heading")
    need(#affected == 0, "the change would alter the states of headings")
    for _, heading in ipairs(headings) do
      local after = new.headings[heading.index]
      local function origin(row) return source[row + 1] or nil end
      local edit = { source = origin, inserted = false, expected = expected, joins = joins, keeps_style = true }
      edit.offset = offsets and offsets[heading]
      meaning.check(outline, new, heading, edit)
      check_added(new, after, source, texts[heading])
    end
  end
  local rows = {}
  for _, heading in ipairs(touched) do rows[#rows + 1] = new.headings[heading.index].row end
  if #rows == 0 then return new.lines, {} end
  return counters.refresh(new.lines, settings, rows)
end

local function add_stamps(out, text, context, locate)
  if not text:find("<%d%d%d%d%-") then return end
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if node.type == "timestamp" then
        local row, column = locate(node.first)
        out[#out + 1] = { row = row, first = column, last = column + node.last - node.first, date = node.date }
      end
      visit(node.children)
    end
  end
  visit(inline.parse(text, context))
end

local function add_cells(out, line, row)
  for at, cell in line:gmatch("()([^|]+)") do
    add_stamps(out, cell, "cell", function(offset) return row, at - 1 + offset end)
  end
end

local function add_rows(out, lines, from, to, indent)
  local text = { lines[from + 1]:sub(indent + 1) }
  for row = from + 1, to - 1 do text[#text + 1] = lines[row + 1] end
  text = table.concat(text, "\n")
  local position = inline.positions(text)
  add_stamps(out, text, "paragraph", function(offset)
    local at, column = position(offset)
    return from + at, column + (at == 0 and indent or 0)
  end)
end

local function add_line(out, lines, row, at)
  while true do
    local found = date.parse(lines[row + 1], at)
    if not found then return end
    out[#out + 1] = { row = row, first = found.first, last = found.last, date = found }
    at = found.last
  end
end

local function add_caption(out, line, row)
  local start = line:lower():match("^[ \t]*#%+caption()[:%[]")
  if not start then return end
  local short, close, after = line:match("^%[().*()%]:()", start)
  local function add(from, to)
    add_stamps(out, line:sub(from, to), "paragraph", function(offset) return row, from - 1 + offset end)
  end
  if short then add(short, close - 1) end
  add(after or start + 1, #line)
end

local function body_stamps(lines, section, name)
  local out, log = {}, name and find_drawer(section, name)
  local function visit(nodes, item)
    for _, node in ipairs(nodes or {}) do
      for row = node.affiliated_row or node.row, node.row - 1 do add_caption(out, lines[row + 1], row) end
      if node.type == "paragraph" then
        add_rows(out, lines, node.row, node.end_row, item and node.row == item.row and item.content or 0)
      elseif node.type == "verse" and node.end_row - node.row > 2 then
        add_rows(out, lines, node.row + 1, node.end_row - 1, 0)
      elseif node.type == "table" then
        for row = node.row, node.end_row - 1 do
          if lines[row + 1]:find("^[ \t]*|%f[^|-]") or lines[row + 1]:find("^[ \t]*||") then add_cells(out, lines[row + 1], row) end
        end
      elseif node.type == "list" then
        for _, child in ipairs(node.children) do
          local span = child.columns.tag
          if span then
            local text = lines[child.row + 1]:sub(span[1] + 1, span[2])
            local from = #out + 1
            add_stamps(out, text, "title", function(offset) return child.row, span[1] + offset end)
            for index = from, #out do out[index].tag, out[index].tag_first = text, span[1] end
          end
          visit(child.children, child)
        end
      elseif node ~= log then
        visit(node.children)
      end
    end
  end
  visit(section.elements)
  for _, property in ipairs(section.properties) do add_line(out, lines, property.row, property.first) end
  if section.planning_row then add_line(out, lines, section.planning_row, 0) end
  return out
end

local function repeats(value)
  if not value or not value.active then return false end
  local repeater = value.repeater or value.stop and value.stop.repeater
  if not repeater or repeater.count == 0 then return false end
  local valid = value.valid ~= false and (not value.stop or value.stop.valid ~= false)
  need(valid, "the repeating date " .. date.format(value) .. " is not in the calendar")
  need(repeater.unit ~= "h" or value.hour, "the date " .. date.format(value) .. " repeats by hours but has no time of day")
  return true
end

local function next_date(value, now)
  local out = date.next_repeat(value, now)
  need(out, "the next date is outside the years 0 to 9999")
  return out
end

local function heading_property(outline, settings, heading, name, known)
  local at, added = heading, {}
  while true do
    local key = at or outline.preamble
    known[key] = known[key] or parse.section(outline, at)
    local value, complete = parse.property(known[key], name)
    if value then table.insert(added, 1, value) end
    if complete then return table.concat(added, " ") end
    if not at then break end
    at = at.parent
  end
  if settings.properties[name] then table.insert(added, 1, settings.properties[name]) end
  return #added > 0 and table.concat(added, " ") or nil
end

local function log_drawer(outline, settings, heading, known, lenient)
  local value = heading_property(outline, settings, heading, "LOG_INTO_DRAWER", known)
  if value == nil then return settings.log.drawer and config.options().log_drawer or nil end
  if value == "nil" then return nil end
  if value == "t" then return config.options().log_drawer end
  local valid = config.is_drawer_name(value)
  need(valid or lenient, "LOG_INTO_DRAWER is not the name of a drawer")
  return valid and value or config.options().log_drawer
end

local function clock_drawer(outline, settings, heading)
  local known = {}
  local value = heading_property(outline, settings, heading, "CLOCK_INTO_DRAWER", known)
  if value == "nil" then return nil end
  if value == nil or value == "t" or value:find("^%d*$") then
    return log_drawer(outline, settings, heading, known) or config.options().log_drawer
  end
  need(config.is_drawer_name(value), "CLOCK_INTO_DRAWER is not the name of a drawer")
  return value
end

local function log_rules(outline, settings, heading, known)
  local value = heading_property(outline, settings, heading, "LOGGING", known)
  if value then return config.local_log(value, settings) end
  return { done = settings.log.done, repeated = settings.log.repeated, states = settings.states }
end

local HOW = { ["!"] = "time", ["@"] = "note" }

local function state_rule(rules, old, new)
  local entered, left = rules.states[new], old and rules.states[old]
  return HOW[entered and entered.enter or left and left.leave]
end

local function repeat_target(settings, section, old)
  local known = function(name) return type(name) == "string" and settings.states[name] and name end
  local wanted = parse.property(section, "REPEAT_TO_STATE") or config.options().repeat_to_state
  if known(wanted) then return wanted end
  if not old then return false end
  local sequence = settings.states[old].sequence
  return (wanted == true or sequence.kind == "type") and old or sequence[1].name
end

local function title_stamps(heading)
  local out = {}
  add_stamps(out, heading.title or "", "title", function(offset) return heading.row, offset end)
  return out
end

local function replaced(text, stamps, values)
  local changes = {}
  for index, stamp in ipairs(stamps) do
    changes[index] = { row = 0, first = stamp.first, last = stamp.last, text = date.format(values[index]) }
  end
  return counters.apply({ text }, changes)[1]
end

local function shifted(stamps, now)
  local kept, values = {}, {}
  for _, stamp in ipairs(stamps) do
    if repeats(stamp.date) then
      kept[#kept + 1], values[#values + 1] = stamp, next_date(stamp.date, now)
    end
  end
  return kept, values
end

local function dates_lost_by_repeat(section)
  local dropped = {}
  for _, entry in ipairs(section.planning_entries) do
    local value = entry.name == "scheduled" and entry.date
    if value then
      if not value.active or value.repeater ~= nil or value.stop ~= nil and value.stop.repeater ~= nil then return nil end
      dropped[#dropped + 1] = date.format(value)
    end
  end
  return #dropped > 0 and dropped or nil
end

function M.repeating_dates(outline, heading)
  local section, drawer = parse.section(outline, heading), M.log_drawer(outline, outline.settings, heading)
  local out = {}
  for _, stamp in ipairs(vim.list_extend(title_stamps(heading), body_stamps(outline.lines, section, drawer))) do
    if repeats(stamp.date) then out[#out + 1] = stamp.date end
  end
  return out, #out > 0 and dates_lost_by_repeat(section) ~= nil
end

local function derive_repeat(outline, settings, job, now)
  local heading, section, lines = job.heading, job.section, outline.lines
  local body, body_values = shifted(body_stamps(lines, section, job.drawer), now)
  local title, title_values = shifted(title_stamps(heading), now)
  local planning, dates = {}, vim.list_extend(vim.list_slice(title_values), body_values)
  if #dates == 0 then return false end
  job.dropped = dates_lost_by_repeat(section)
  if job.dropped then planning.scheduled = false end
  table.sort(dates, function(a, b) return date.minutes(a) < date.minutes(b) end)
  job.next_date = date.format(dates[1])
  job.shift = #body > 0
  local clocked = false
  each_clock(section.elements, function() clocked = true end)
  local request = { heading = heading, planning = planning, bookkeeping = true }
  request.state = repeat_target(settings, section, job.old)
  if #title > 0 then request.title = replaced(heading.title, title, title_values) end
  if job.rules.repeated or clocked then request.properties = { { name = "LAST_REPEAT", value = date.format(now) } } end
  return request
end

local function derive(outline, settings, job, now, known)
  local heading, section = job.heading, job.section
  local old, new = job.old, heading.state or false
  local entries, request = {}, { heading = heading, planning = {} }
  if new ~= old then
    job.rules = log_rules(outline, settings, heading, known)
    job.drawer = log_drawer(outline, settings, heading, known, true)
    local finished = heading.done and not job.old_done
    local how = new and state_rule(job.rules, old, new)
    local next_request = finished and derive_repeat(outline, settings, job, now)
    local closing = finished and not how and job.rules.done == "note"
    if closing then entries[1] = { kind = "done", how = "note" } end
    if next_request then
      request = next_request
      if not closing then how = (how == "note" or job.rules.repeated == "note") and "note" or how or job.rules.repeated end
    elseif finished and job.rules.done then
      request.planning.closed = now
    end
    local reopened = not new or not heading.done and (not old or job.old_done)
    if section.planning.closed and (reopened or next_request) then request.planning.closed = false end
    if how then entries[1] = { kind = "state", new = new, old = old, how = how } end
    job.finished, job.repeated, job.reached = finished, next_request and true or false, new
  end
  for _, name in ipairs({ "scheduled", "deadline" }) do
    local before, after = job.planning[name], section.planning[name]
    local rule = settings.log[MOVED[name].rule]
    if before and rule and not change.same_date(before, after) then
      entries[#entries + 1] = { kind = name, how = rule, before = before, removed = after == nil }
    end
  end
  if job.explicit.closed ~= nil and not job.repeated then request.planning.closed = nil end
  if #job.note > 0 then
    local target
    for _, entry in ipairs(entries) do target = target or entry.how == "note" and entry end
    target = target or entries[1]
    if not target then
      need(new ~= old and new, "a note needs a new state or a date that is logged")
      target = { kind = "state", new = new, old = old }
      entries[1] = target
    end
    target.note = job.note
  end
  if #entries > 0 then job.drawer = log_drawer(outline, settings, heading, known) end
  job.entries = entries
  return request
end

local function header(entry, stamp)
  if entry.kind == "state" then return state_header(entry, stamp) end
  if entry.kind == "done" then return "CLOSING NOTE " .. stamp end
  local text = date.format(vim.tbl_extend("force", vim.deepcopy(entry.before), { active = false }))
  return MOVED[entry.kind][entry.removed and "removed" or "changed"]:format('"' .. text .. '"', stamp)
end

local function log_hunk(outline, heading, section, entries, now, texts, drawer)
  local spot = place(outline, heading, section, drawer)
  local lines = {}
  for _, entry in ipairs(entries) do
    local own = entry_lines(entry.header or header(entry, date.format(now)), entry.note or {}, spot.indent)
    texts[own[1]] = #own
    vim.list_extend(lines, own)
  end
  if not spot.new_drawer then vim.list_extend(lines, separators(outline.lines, section, spot.row, spot.indent, false)) end
  return insertion(spot, lines)
end

local function stamp_hunks(lines, stamps, values, expected)
  local rows, hunks = {}, {}
  for index, stamp in ipairs(stamps) do
    local row = rows[stamp.row] or { stamps = {}, values = {}, tag_stamps = {}, tag_values = {} }
    rows[stamp.row] = row
    row.stamps[#row.stamps + 1], row.values[#row.values + 1] = stamp, values[index]
    if stamp.tag then
      row.tag = stamp.tag
      row.tag_stamps[#row.tag_stamps + 1] = { first = stamp.first - stamp.tag_first, last = stamp.last - stamp.tag_first }
      row.tag_values[#row.tag_values + 1] = values[index]
    end
  end
  for at, row in pairs(rows) do
    hunks[#hunks + 1] = { from = at, to = at + 1, lines = { replaced(lines[at + 1], row.stamps, row.values) }, keeps = true }
    if row.tag then expected[at] = { tag = replaced(row.tag, row.tag_stamps, row.tag_values) } end
  end
  return hunks
end

local function collect(outline, requests)
  need(type(requests) == "table" and vim.islist(requests), "the changes are a list")
  local jobs, by_heading, plain = {}, {}, {}
  for index, request in ipairs(requests) do
    need(type(request) == "table", "a change is a table of fields")
    plain[index] = vim.tbl_extend("force", request, {})
    plain[index].note, plain[index].keep_clocks = nil, nil
    need(request.bookkeeping == nil, "bookkeeping is not a field of a heading")
    local heading = request.heading
    need(request.note == nil or heading, "a note needs a heading")
    need(type(request.note) ~= "string" or request.note:find("%S"), "the note is empty")
    if heading then
      change.check_heading(outline, heading)
      local job = by_heading[heading]
      if not job then
        local section = parse.section(outline, heading)
        job = { index = heading.index, old = heading.state or false, old_done = heading.done, explicit = {}, note = {} }
        job.planning, job.body = section.planning, body_start(heading, section)
        by_heading[heading], jobs[#jobs + 1] = job, job
      end
      job.keep_clocks = job.keep_clocks or request.keep_clocks
      if request.note ~= nil then
        if #job.note > 0 then refuse("overlap", "two changes add a note to the same heading") end
        job.note = note_lines(request.note)
      end
      local title = type(request.title) == "string" and request.title or ""
      job.new_counter = job.new_counter or title:find("%[/%]") ~= nil or title:find("%[%%%]") ~= nil
      for _, property in ipairs(type(request.properties) == "table" and request.properties or {}) do
        local name = type(property) == "table" and type(property.name) == "string" and property.name or ""
        job.new_counter = job.new_counter or name:upper():gsub("%+$", "") == "COOKIE_DATA"
      end
      job.counted = job.counted or request.state ~= nil and request.state ~= job.old
      if type(request.planning) == "table" and request.planning.closed ~= nil then job.explicit.closed = true end
    end
  end
  return jobs, plain
end

local function applied(lines, reason)
  if not lines then error(reason, 0) end
  return lines
end

function M.fields(outline, settings, requests, now)
  now = check_now(now)
  local jobs, plain = collect(outline, requests)
  local current = parse.outline(applied(change.fields(outline, settings, plain)), settings)
  local derived, known = {}, {}
  for _, job in ipairs(jobs) do
    job.heading = current.headings[job.index]
    job.section = parse.section(current, job.heading)
    derived[#derived + 1] = derive(current, settings, job, now, known)
  end
  current = parse.outline(applied(change.fields(current, settings, derived)), settings)
  local hunks, headings, texts, touched, report, expected, offsets = {}, {}, {}, {}, {}, {}, {}
  for index, job in ipairs(jobs) do
    local heading = current.headings[job.index]
    local section = parse.section(current, heading)
    local own = {}
    local result = { heading = job.index, next_date = job.next_date, dropped = job.dropped or {}, minutes = {}, questions = {} }
    result.closed_ignored = job.repeated and job.explicit.closed or false
    result.reached = job.repeated and job.reached or nil
    result.open_clocks = 0
    if job.finished and not job.keep_clocks then
      for _, clock in ipairs(running_clocks(current, section)) do
        local hunk, minutes = closed_clock(current, clock, now)
        if hunk then
          own[#own + 1] = hunk
          result.minutes[#result.minutes + 1] = minutes
        else
          result.open_clocks = result.open_clocks + 1
        end
      end
    end
    if job.shift then
      local stamps, values = shifted(body_stamps(current.lines, section, job.drawer), now)
      vim.list_extend(own, stamp_hunks(current.lines, stamps, values, expected))
    end
    texts[heading] = {}
    if #job.entries > 0 then own[#own + 1] = log_hunk(current, heading, section, job.entries, now, texts[heading], job.drawer) end
    for _, entry in ipairs(job.entries) do
      if entry.how == "note" and not entry.note then result.questions[#result.questions + 1] = entry.kind end
    end
    offsets[heading] = body_start(heading, section) - job.body
    if #own > 0 then headings[#headings + 1] = heading end
    vim.list_extend(hunks, own)
    if job.new_counter then
      touched[#touched + 1] = heading
    elseif job.counted and heading.parent then
      touched[#touched + 1] = heading.parent
    end
    report[index] = result
  end
  return finish(current, settings, hunks, headings, texts, touched, expected, nil, offsets), report
end

function M.note(outline, settings, heading, text, now, kind)
  now = check_now(now)
  change.check_heading(outline, heading)
  local form = NOTE_KINDS[kind or "note"]
  need(form, "this kind of note is not known")
  local note = note_lines(text)
  need(#note > 0 or kind == "refile", "the note is empty")
  local texts = {}
  local entry = { header = form:format(date.format(now)), note = note }
  local drawer = log_drawer(outline, settings, heading, {})
  local hunk = log_hunk(outline, heading, parse.section(outline, heading), { entry }, now, texts, drawer)
  return finish(outline, settings, { hunk }, { heading }, { [heading] = texts }, {}), {}
end

function M.log_drawer(outline, settings, heading) return log_drawer(outline, settings, heading, {}) end

local HEADERS = { "^Note taken on ", "^Refiled on ", '^State "', "^CLOSING NOTE ", '^Rescheduled from "', '^Not scheduled, was "',
  '^New deadline from "', '^Removed deadline, was "' }

local function date_of_entry(text)
  if not vim.iter(HEADERS):any(function(header) return text:find(header) ~= nil end) then return nil end
  local found
  for stamp in text:gmatch("%[%d%d%d%d%-[^%[%]]*%]") do found = date.at(stamp, 0) or found end
  return found and found.valid ~= false and not found.active and date.format(found) or nil
end

function M.newest_note(outline, heading, name)
  local drawer = find_drawer(parse.section(outline, heading), name)
  for _, node in ipairs(drawer and drawer.children or {}) do
    for _, item in ipairs(node.type == "list" and node.children or {}) do
      if item.end_row > item.row + 1 then
        return { row = item.row, date = date_of_entry(outline.lines[item.row + 1]:sub(item.content + 1)) }
      end
    end
  end
end

function M.is_running(outline, section) return #running_clocks(outline, section) > 0 end

function M.open_clocks(outline, section) return running_clocks(outline, section) end

function M.same_start(clock, start)
  if not clock.start.valid then return false end
  for _, part in ipairs({ "year", "month", "day", "hour", "minute" }) do
    if (clock.start[part] or 0) ~= (start[part] or 0) then return false end
  end
  return true
end

local function one_running(outline, heading, now, start)
  change.check_heading(outline, heading)
  local section = parse.section(outline, heading)
  local clocks = running_clocks(outline, section)
  need(#clocks > 0, "no clock is running in this heading")
  if start then
    clocks = vim.tbl_filter(function(clock) return M.same_start(clock, start) end, clocks)
    need(#clocks > 0, "no clock with this start is running in this heading")
  end
  local function is_later(clock) return now ~= nil and clock.start.valid and date.epoch(clock.start) > date.epoch(now) end
  table.sort(clocks, function(a, b)
    if a.start.valid ~= b.start.valid then return a.start.valid == true end
    if is_later(a) ~= is_later(b) then return is_later(b) end
    if not a.start.valid or date.epoch(a.start) == date.epoch(b.start) then return a.row < b.row end
    return date.epoch(a.start) > date.epoch(b.start)
  end)
  return clocks[1], section
end

function M.clock_in(outline, settings, heading, now, beside)
  now = check_now(now)
  change.check_heading(outline, heading)
  local section = parse.section(outline, heading)
  if not beside and #running_clocks(outline, section) > 0 then refuse("running_clock", "a clock is already running in this heading") end
  local spot = place(outline, heading, section, clock_drawer(outline, settings, heading))
  local line = spot.indent .. "CLOCK: " .. date.format(now)
  local hunk = insertion(spot, { line })
  local row = spot.row + (spot.new_drawer and 1 or 0)
  return finish(outline, settings, { hunk }, { heading }, { [heading] = { [line] = "clock" } }, {}), { row = row }
end

function M.clock_out(outline, settings, heading, now, text, start)
  now = check_now(now)
  local note, clock, section = note_lines(text), one_running(outline, heading, now, start)
  need(clock.start.valid, "the start of the clock is not a date of the calendar")
  local hunk, minutes = closed_clock(outline, clock, now)
  need(hunk, "the clock starts after the time given")
  local hunks, texts = { hunk }, {}
  if #note > 0 then
    local indent = outline.lines[clock.row + 1]:match("^[ \t]*")
    local own = entry_lines(nil, note, indent)
    texts[own[1]] = #own
    local described = note[1]:find("[ \t]::[ \t]") ~= nil or note[1]:find("[ \t]::$") ~= nil
    vim.list_extend(own, separators(outline.lines, section, clock.row + 1, indent, described))
    hunks[2] = { from = clock.row + 1, to = clock.row + 1, lines = own }
  end
  local result = finish(outline, settings, hunks, { heading }, { [heading] = texts }, {})
  return result, { row = clock.row, minutes = minutes }
end

function M.clock_cancel(outline, settings, heading)
  local clock, section = one_running(outline, heading)
  local function without(from, to)
    return finish(outline, settings, { { from = from, to = to, lines = {} } }, { heading }, { [heading] = {} }, {}, nil, true)
  end
  local drawer
  each_drawer(section.elements, clock_drawer(outline, settings, heading) or config.options().log_drawer, function(node)
    local only = clock.row > node.row and clock.row < node.end_row and not node.affiliated_row
    for row = node.row + 1, node.end_row - 2 do only = only and (row == clock.row or blank(outline.lines[row + 1])) end
    if only then drawer = node end
  end)
  if drawer then
    local ok, result = pcall(without, drawer.row, drawer.end_row)
    if ok then return result, {} end
    if type(result) ~= "table" then error(result, 0) end
  end
  local ok, result = pcall(without, clock.row, clock.row + 1)
  if ok then return result, {} end
  local before, after = outline.lines[clock.row], outline.lines[clock.row + 2]
  if type(result) == "table" and before and after and blank(before) and blank(after) then return without(clock.row, clock.row + 2), {} end
  error(result, 0)
end

for _, name in ipairs({ "fields", "note", "clock_in", "clock_out", "clock_cancel" }) do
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
