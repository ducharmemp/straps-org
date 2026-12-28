local address = require("straps-org.address")
local change = require("straps-org.change")
local config = require("straps-org.config")
local counters = require("straps-org.counters")
local date = require("straps-org.date")
local depends = require("straps-org.depends")
local disk = require("straps-org.disk")
local limits = require("straps-org.limits")
local lists = require("straps-org.lists")
local logbook = require("straps-org.logbook")
local meaning = require("straps-org.meaning")
local parse = require("straps-org.parse")
local request_text = require("straps-org.request")
local structure = require("straps-org.structure")
local text = require("straps-org.text")

local M = {}

local PROTECTED = { "TOOLS", "MODEL", "BUDGET", "DEPENDS", "CHECK", "AUTOSTART" }

local function refuse(reason, message, more) error(vim.tbl_extend("force", { reason = reason, message = message }, more or {}), 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

local function used(result, report)
  if not result then error(report, 0) end
  return result, report
end

local OPERATIONS = {
  set = { phase = "fields", fields = { "state", "priority", "title", "tags", "commented", "planning", "properties", "note",
    "keep_clocks" } },
  note = { phase = "log", fields = { "text" } },
  clock_in = { phase = "log", fields = { "beside" } },
  clock_out = { phase = "log", fields = { "text", "start", "time" } },
  clock_cancel = { phase = "log", fields = {} },
  usage = { phase = "usage", fields = { "requests", "input", "output" } },
  body = { phase = "body", part = "body", fields = { "lines", "as_is" } },
  box = { phase = "body", part = "body", item = true, fields = { "value" } },
  bullet = { phase = "body", part = "body", item = "list", fields = { "value" } },
  renumber = { phase = "body", part = "body", item = "list", fields = {} },
  item_insert = { phase = "body", part = "body", item = "point", fields = { "place", "text", "box" } },
  item_delete = { phase = "body", part = "body", item = true, fields = {} },
  item_move = { phase = "body", part = "body", item = "list", fields = { "down" } },
  item_shift = { phase = "body", part = "body", item = "list", fields = { "right" } },
  insert = { phase = "structure", fields = { "place", "lines", "empty" } },
  copy = { phase = "structure", target = true, whole = true, fields = { "to", "place" } },
  move = { phase = "structure", part = "subtree", target = true, whole = true, fields = { "to", "place" } },
  delete = { phase = "structure", part = "subtree", whole = true, fields = {} },
  shift = { phase = "structure", fields = { "delta", "whole" } },
}

local HEADING_FIELDS = { "state", "priority", "title", "tags", "commented" }

local function parts_of(operation, spec)
  if operation.op == "shift" then return { operation.whole and "subtree" or "heading" } end
  if operation.op ~= "set" then return { spec.part } end
  local out = {}
  for _, name in ipairs(HEADING_FIELDS) do if operation[name] ~= nil then out[1] = "heading" end end
  if operation.planning ~= nil or operation.properties ~= nil then out[#out + 1] = "metadata" end
  return out
end

local function check_form(operation, spec)
  local known = { op = true, at = true, revisions = true, line = spec.item and true or nil }
  for _, name in ipairs(spec.fields) do known[name] = true end
  for name in pairs(operation) do need(known[name], ("%s has no field %s"):format(operation.op, tostring(name))) end
end

local function located(outline, at)
  local ok, heading = address.find(outline, at)
  if not ok then error(heading, 0) end
  return heading
end

local function item_range(found, spec)
  if spec.item == "list" then return found.list.row, found.list.end_row end
  if spec.item == "point" then return found.item.row, found.item.row end
  return found.item.row, found.stop
end

local CLOCK_WORDS = { clock_in = "start", clock_out = "stop", clock_cancel = "drop" }

local function read_operation(outline, operation, index, context)
  local spec, checked = OPERATIONS[operation.op], context.checked
  need(spec and (operation.op ~= "usage" or context.bookkeeping), tostring(operation.op) .. " is not an operation")
  check_form(operation, spec)
  for _, name in ipairs({ "start", "time" }) do
    local is_time = type(operation[name]) == "table" and vim.iter({ "year", "month", "day", "hour", "minute" }):all(function(part)
      return type(operation[name][part]) == "number"
    end)
    need(is_time or operation[name] == nil or operation.op ~= "clock_out", name .. " is a time with year, month, day, hour and minute")
  end
  need(not context.agent or context.bookkeeping or operation.beside == nil and operation.time == nil and operation.keep_clocks == nil,
    "beside, time and keep_clocks are not for agents")
  local job = { index = index, op = operation.op, operation = operation, spec = spec }
  job.heading = located(outline, operation.at)
  if job.heading and context.agent and not context.bookkeeping and CLOCK_WORDS[job.op] then
    refuse("protected", ('an agent cannot %s the clock of "%s". Only the user can'):format(CLOCK_WORDS[job.op], address.title(job.heading)))
  end
  local whole_file = operation.op == "insert" or operation.op == "set" or spec.phase == "body"
  need(job.heading or whole_file, operation.op .. " needs a heading")
  if spec.target then job.target = located(outline, operation.to) end
  local revisions = operation.revisions or {}
  local problem = address.check(outline, job.heading, revisions)
  if problem then error(problem, 0) end
  for _, part in ipairs(checked and parts_of(operation, spec) or {}) do
    need(revisions[part], ("%s needs the revision of the %s"):format(operation.op, part))
  end
  if spec.item then
    local rows = structure.body_rows(outline, job.heading)
    need(type(operation.line) == "number" and rows[operation.line], "the line is a line number of the heading's text")
    local found = used(lists.find(outline, rows[operation.line]))
    job.row = found.item.row
    job.from, job.to = item_range(found, spec)
    job.box = operation.box
    if job.box == nil then job.box = operation.place ~= "child" and found.item.checkbox ~= nil end
  elseif operation.op == "body" then
    job.row = structure.body_range(outline, job.heading, parse.section(outline, job.heading))
  end
  return job
end

local function named(job) return ("operation %d (%s)"):format(job.index, job.op) end

local function collide(a, b, why) refuse("overlap", ("%s and %s %s"):format(named(a), named(b), why)) end

local function moves_whole(job) return job.spec.whole or job.op == "shift" and job.operation.whole end

local function check_structure(a, b)
  if moves_whole(a) then
    local both_copy = a.op == "copy" and b.op == "copy"
    for _, heading in ipairs({ not both_copy and b.heading or false, b.target or false }) do
      local inside = heading and heading.row >= a.heading.row and heading.row < a.heading.subtree_end
      if inside then collide(a, b, "use the same subtree") end
    end
  end
  if a.op == "shift" and b.op == "shift" and a.heading == b.heading then collide(a, b, "change the level of the same heading") end
  if a.op == "shift" and b.spec.phase == "structure" and b.op ~= "shift" then collide(a, b, "cannot be in one request") end
end

local function check_bodies(a, b)
  if a.spec.phase ~= "body" or b.spec.phase ~= "body" or a.heading ~= b.heading then return end
  if a.op == "body" then collide(a, b, "change the same text") end
  local beside = b.spec.item == "point" and b.row == a.row and a.op == "box" and b.operation.place ~= "child"
  local inside = b.row >= a.from and b.row < a.to
  if inside and not beside then collide(a, b, "change the same list items") end
end

local function check_overlaps(jobs)
  for i, a in ipairs(jobs) do
    for j, b in ipairs(jobs) do
      if i ~= j then
        check_structure(a, b)
        check_bodies(a, b)
      end
    end
  end
  local clocked = {}
  for _, job in ipairs(jobs) do
    if vim.startswith(job.op, "clock_") then
      local start = job.operation.start
      local named = start and table.concat({ start.year, start.month, start.day, start.hour, start.minute }, " ")
      job.clock_line = job.op == "clock_in" and "new" or named
      local earlier = clocked[job.heading] or {}
      for _, each in ipairs(earlier) do
        if not each.clock_line or not job.clock_line or each.clock_line == job.clock_line then
          collide(each, job, "change the clock of the same heading")
        end
      end
      clocked[job.heading] = vim.list_extend(earlier, { job })
    end
  end
end

local BODY_ORDER = { after = 1, child = 2, before = 3 }

local function body_order(a, b)
  if a.row ~= b.row then return a.row > b.row end
  local first, second = BODY_ORDER[a.operation.place] or 0, BODY_ORDER[b.operation.place] or 0
  if first ~= second then return first < second end
  if a.operation.place == "child" then return a.index < b.index end
  return a.index > b.index
end

local function in_request_order(place) return place ~= "first" and place ~= "after" end

local function structure_order(a, b)
  if a.op == "shift" then return a.heading.row < b.heading.row end
  local first, second = in_request_order(a.operation.place), in_request_order(b.operation.place)
  if first ~= second then return not first end
  if first then return a.index < b.index end
  return a.index > b.index
end

local State = {}
State.__index = State

local function new_state(outline, settings, now)
  local self = setmetatable({ outline = outline, settings = settings, now = now, origin = {}, results = {} }, State)
  for index in ipairs(outline.headings) do self.origin[index] = index end
  return self
end

function State:find(mark)
  for index, origin in ipairs(self.origin) do if origin == mark then return self.outline.headings[index] end end
  error("straps-org: a heading of the batch is lost")
end

function State:heading(original) return original and self:find(original.index) end

function State:set(lines)
  self.settings = self.settings.again(lines)
  self.outline = parse.outline(lines, self.settings)
end

function State:refresh(headings)
  local rows = {}
  for _, heading in pairs(headings) do rows[#rows + 1] = heading.row end
  if #rows > 0 then self:set((counters.refresh(self.outline.lines, self.settings, rows))) end
end

function State:at_row(row)
  local heading = parse.at(self.outline, row)
  assert(heading and heading.row == row, "straps-org: the new heading is lost")
  return heading
end

local BODY = {
  body = function(state, heading, job)
    need(not (state.agent and job.operation.as_is), "as_is is not for agents")
    return structure.set_body(state.outline, state.settings, heading, job.operation.lines, job.operation.as_is)
  end,
  box = function(state, _, job) return lists.set_box(state.outline, state.settings, job.row, job.operation.value) end,
  bullet = function(state, _, job) return lists.set_bullet(state.outline, state.settings, job.row, job.operation.value) end,
  renumber = function(state, _, job) return lists.renumber(state.outline, state.settings, job.row) end,
  item_insert = function(state, _, job)
    local operation = job.operation
    return lists.insert(state.outline, state.settings, job.row, operation.place, operation.text, job.box)
  end,
  item_delete = function(state, _, job) return lists.delete(state.outline, state.settings, job.row) end,
  item_move = function(state, _, job) return lists.move(state.outline, state.settings, job.row, job.operation.down) end,
  item_shift = function(state, _, job) return lists.shift(state.outline, state.settings, job.row, job.operation.right) end,
}

local function run_body(state, job)
  local heading = state:heading(job.heading)
  local lines, report = used(BODY[job.op](state, heading, job))
  state:set(lines)
  if job.op == "body" then
    if heading or state.outline.preamble.section_end > 0 then state:refresh({ heading or state.outline.preamble }) end
    local above = {}
    for _, row in ipairs(report.affected) do above[#above + 1] = parse.at(state.outline, row).parent end
    state:refresh(above)
    state.results[job.index] = { escaped = report.escaped, clocks_dropped = report.dropped, clocks_carried = report.carried }
  end
end

local function created_mark(job) return job.op .. " " .. job.index end
local function is_inserted(origin) return type(origin) == "string" and vim.startswith(origin, "insert ") end

local function added(state, lines, report, count, job)
  state:set(lines)
  local heading = state:at_row(report.row)
  for _ = 2, count do table.insert(state.origin, heading.index, created_mark(job) .. " below") end
  table.insert(state.origin, heading.index, created_mark(job))
  return heading
end

local function renew_ids(state, from, count)
  local requests = {}
  for index = from, from + count - 1 do
    local heading = state.outline.headings[index]
    if parse.property(parse.section(state.outline, heading), "ID") then
      requests[#requests + 1] = { heading = heading, properties = { { name = "ID", value = address.new_id() } } }
    end
  end
  if #requests > 0 then state:set((used(change.fields(state.outline, state.settings, requests)))) end
end

local function headings_in(heading, outline)
  local last = heading.index
  while outline.headings[last + 1] and outline.headings[last + 1].row < heading.subtree_end do last = last + 1 end
  return last - heading.index + 1
end

local function refuse_running_clock(outline, heading, assigned, whole)
  local place = heading and ('"%s"'):format(address.title(heading)) or "the text above the first heading"
  local assignment = assigned[parse.property(parse.section(outline, heading), "ID") or false]
  if assignment and assignment.clock_start then
    local message = "an agent cannot change the running clock of %s, because it measures the work of an agent"
    refuse(whole and "running_clock" or "protected", message:format(place))
  end
  refuse("running_clock", ("the user's clock runs in %s, and only the user can stop it"):format(place))
end

local function clock_lines(outline, heading, author)
  local count = 0
  for index = heading.index, heading.index + headings_in(heading, outline) - 1 do
    local section = parse.section(outline, outline.headings[index])
    if logbook.is_running(outline, section) then
      if author and author.agent then refuse_running_clock(outline, outline.headings[index], author.assigned or {}, true) end
      refuse("running_clock", ('a clock is running in "%s"'):format(address.title(outline.headings[index])))
    end
    count = count + #select(2, structure.bookkeeping(section))
  end
  return count
end

local function bookkeeping_runs(section, first)
  local rows, clock_rows = structure.bookkeeping(section)
  local dropped, kept = vim.deepcopy(rows), 0
  for _, property in ipairs(section.properties) do
    local is_plugins = change.is_bookkeeping(property.name) or change.is_assignment(property.name)
    if is_plugins then dropped[property.row] = true else kept = kept + 1 end
  end
  if #section.properties > 0 and kept == 0 then
    for row = section.properties_row, section.properties_end - 1 do dropped[row] = true end
  end
  local runs, sorted = {}, vim.tbl_keys(dropped)
  table.sort(sorted)
  for _, row in ipairs(sorted) do
    local last = runs[#runs]
    if last and last.to == row - first then last.to = last.to + 1 else runs[#runs + 1] = { from = row - first, to = row - first + 1 } end
  end
  return runs, #clock_rows
end

local function same_meaning(outline, new, source)
  local function origin(row) return source[row + 1] or nil end
  local edit = { source = origin, inserted = false, joins = true, keeps_style = true, keeps_owner = true }
  meaning.check(outline, new, outline.headings[1], edit)
end

local function without_runs(lines, runs, settings)
  local outline, chosen, removed = parse.outline(lines, settings), {}, {}
  for _, run in ipairs(runs) do for row = run.from, run.to - 1 do removed[row] = true end end
  local function attempt(first, last, blanks, eats)
    local text, source, row = {}, {}, 0
    for index, run in ipairs(runs) do
      local way = chosen[index] or index >= first and index <= last and { blanks = blanks, eats = eats }
      if way then
        for each = row, run.from - 1 do text[#text + 1], source[#source + 1] = lines[each + 1], not removed[each] and each end
        for _ = 1, way.blanks do text[#text + 1], source[#source + 1] = "", false end
        row = math.max(row, run.to + way.eats)
      end
    end
    for each = row, #lines - 1 do text[#text + 1], source[#source + 1] = lines[each + 1], not removed[each] and each end
    local ok, problem = pcall(same_meaning, outline, parse.outline(text, settings), source)
    if not ok and type(problem) ~= "table" then error(problem, 0) end
    if ok then for index = first, last do chosen[index] = { blanks = blanks, eats = eats } end end
    return ok and text
  end
  local function settle(first, last)
    local text = attempt(first, last, 0, 0)
    if text then return text end
    if first < last then
      local middle = math.floor((first + last) / 2)
      settle(first, middle)
      return settle(middle + 1, last)
    end
    local following = lines[runs[first].to + 1]
    local blank_follows = following and following:find("^[ \t]*$")
    text = blank_follows and attempt(first, first, 0, 1) or attempt(first, first, 1, 0) or attempt(first, first, 2, 0)
    need(text, ('"%s" would mean something else without its clock lines'):format(address.title(outline.headings[1])))
    return text
  end
  return #runs == 0 and lines or settle(1, #runs)
end

local function drop_bookkeeping(state, from, count)
  local outline, below, clocks, row = state.outline, {}, 0, 0
  for index = from, from + count - 1 do
    local heading = outline.headings[index]
    local section = parse.section(outline, heading)
    local runs, clock_count = bookkeeping_runs(section, heading.row)
    vim.list_extend(below, outline.lines, row + 1, heading.row)
    vim.list_extend(below, without_runs(vim.list_slice(outline.lines, heading.row + 1, heading.section_end), runs, state.settings))
    row, clocks = heading.section_end, clocks + clock_count
  end
  vim.list_extend(below, outline.lines, row + 1)
  state:set(below)
  return clocks
end

local STRUCTURE = {}

function STRUCTURE.insert(state, heading, _, job)
  local before = #state.outline.headings
  local lines, report = used(structure.insert(state.outline, state.settings, heading, job.operation.place, job.operation.lines,
    job.operation.empty))
  local count = #parse.outline(lines, state.settings).headings - before
  local new = added(state, lines, report, count, job)
  local dropped = state.agent and drop_bookkeeping(state, new.index, count) or nil
  state:refresh(vim.list_slice(state.outline.headings, new.index, new.index + count - 1))
  return { escaped = report.escaped, clocks_dropped = dropped }
end

function STRUCTURE.copy(state, heading, target, job)
  clock_lines(state.outline, heading, state)
  local count = headings_in(heading, state.outline)
  local lines, report = used(structure.copy(state.outline, state.settings, heading, target, job.operation.place))
  local new = added(state, lines, report, count, job)
  drop_bookkeeping(state, new.index, count)
  renew_ids(state, new.index, count)
  state:refresh({ state:find(created_mark(job)).parent })
  return {}
end

function STRUCTURE.delete(state, heading)
  local clocks, count = clock_lines(state.outline, heading, state), headings_in(heading, state.outline)
  local parent = heading.parent and heading.parent.index
  state:set((used(structure.delete(state.outline, state.settings, heading))))
  for _ = 1, count do table.remove(state.origin, heading.index) end
  state:refresh({ state.outline.headings[parent] })
  return { clocks_removed = clocks }
end

function STRUCTURE.move(state, heading, target, job)
  local count, parent = headings_in(heading, state.outline), heading.parent and state.origin[heading.parent.index]
  local lines, report = used(structure.move(state.outline, state.settings, heading, target, job.operation.place))
  local moved = {}
  for index = 1, count do moved[index] = table.remove(state.origin, heading.index) end
  state:set(lines)
  local new = state:at_row(report.row)
  for index, origin in ipairs(moved) do table.insert(state.origin, new.index + index - 1, origin) end
  state:refresh({ new.parent, parent and state:find(parent) })
  return {}
end

function STRUCTURE.shift(state, heading, _, job)
  local parent, count = heading.parent and heading.parent.index, headings_in(heading, state.outline)
  state:set((used(structure.shift(state.outline, state.settings, heading, job.operation.delta, job.operation.whole))))
  local new, following = state.outline.headings[heading.index], state.outline.headings[heading.index + count]
  state:refresh({ new, new.parent, state.outline.headings[parent], following and following.parent })
  return {}
end

local function run_structure(state, job)
  state.results[job.index] = STRUCTURE[job.op](state, state:heading(job.heading), state:heading(job.target), job)
end

local LOG = {
  note = function(state, heading, job)
    need(type(job.operation.text) == "string", "a note is text")
    return logbook.note(state.outline, state.settings, heading, job.operation.text, state.now)
  end,
  clock_in = function(state, heading, job)
    return logbook.clock_in(state.outline, state.settings, heading, state.now, job.operation.beside)
  end,
  clock_out = function(state, heading, job)
    local given = job.operation
    return logbook.clock_out(state.outline, state.settings, heading, given.time or state.now, given.text, given.start)
  end,
  clock_cancel = function(state, heading) return logbook.clock_cancel(state.outline, state.settings, heading) end,
}

local function run_log(state, job)
  local lines, report = used(LOG[job.op](state, state:heading(job.heading), job))
  state:set(lines)
  state.results[job.index] = { minutes = report.minutes and { report.minutes } }
end

local USAGE = { "requests", "input", "output" }

local function run_usage(state, job)
  local names, properties = config.options().usage_properties, {}
  for index, field in ipairs(USAGE) do
    local value = job.operation[field]
    need(type(value) == "number" and value >= 0 and value % 1 == 0 and value < 2 ^ 53, field .. " is a whole number")
    properties[index] = { name = names[index], value = ("%d"):format(value) }
  end
  local wanted = { heading = state:heading(job.heading), properties = properties, bookkeeping = true }
  state:set((used(change.fields(state.outline, state.settings, { wanted }))))
end

local function run_fields(state, jobs)
  if #jobs == 0 then return end
  local requests = {}
  for index, job in ipairs(jobs) do
    local request = { heading = state:heading(job.heading) }
    for _, name in ipairs(job.spec.fields) do request[name] = job.operation[name] end
    if state.agent then request.keep_clocks = true end
    requests[index] = request
  end
  local lines, reports = logbook.fields(state.outline, state.settings, requests, state.now)
  if not lines then
    for index, job in ipairs(jobs) do
      local alone, problem = logbook.fields(state.outline, state.settings, { requests[index] }, state.now)
      if not alone and problem.message == reports.message then refuse(problem.reason, problem.message, { operation = job.index }) end
    end
    error(reports, 0)
  end
  local by_heading = {}
  for _, report in ipairs(reports) do by_heading[report.heading] = report end
  for index, job in ipairs(jobs) do
    local report = requests[index].heading and by_heading[requests[index].heading.index]
    local result = vim.tbl_extend("force", report or {}, {})
    result.heading = nil
    job.reached, result.reached = result.reached, nil
    state.results[job.index] = result
  end
  state:set(lines)
end

local function limits_of(outline)
  local out = {}
  local function read(heading)
    local above = heading and out[heading.parent and heading.parent.index or 0].effective or {}
    local section, own, effective = parse.properties(outline, heading), {}, vim.tbl_extend("force", {}, above)
    for _, line in ipairs(limits.lines(section, PROTECTED)) do
      own[line.name] = (own[line.name] or "") .. (line.adds and "\n+" or "\n=") .. line.value
    end
    for name, lines in pairs(own) do effective[name] = lines .. "\n^" .. (above[name] or "") end
    effective.DEPENDS, effective.CHECK, effective.AUTOSTART = nil, nil, nil
    return { own = own, effective = effective, id = heading and parse.property(section, "ID") or nil, section = section }
  end
  out[0] = read(nil)
  for index, heading in ipairs(outline.headings) do out[index] = read(heading) end
  return out
end

local function limit_lines(outline)
  return vim.tbl_filter(function(line) return line.setup_file or vim.tbl_contains(PROTECTED, line.name) end, outline.settings.setting_lines)
end

local function plugin_names()
  local out = { "AGENT", "AGENT_LAST" }
  for _, name in ipairs(config.options().usage_properties) do out[#out + 1] = name:upper() end
  return out
end

local function refuse_plugin_lines(names, place)
  refuse("protected", ("only the plugin and the user change %s of %s"):format(table.concat(names, ", "), place))
end

local CONTROL = "[%z\1-\8\10-\31\127]"
local MAX_MARKERS = 100

local function option_type(name)
  local known, info = pcall(vim.api.nvim_get_option_info2, name, {})
  return known and info.type or nil
end

local function effect(word)
  local name, rest = word:match("^(%a+)(.*)$")
  if not name then return "error" end
  local kind = option_type(name) or option_type(name:match("^no(.+)$") or "") or option_type(name:match("^inv(.+)$") or "")
  if not kind then return "error" end
  if rest:find("^[+^-]?[=\1]") or rest:find("^[!&<]") then return "set" end
  if rest == "" then return kind == "boolean" and "set" or "shown" end
  return rest == "?" and "shown" or "error"
end

local function options_set(text)
  local out = {}
  for part, colon in text:gsub("\\:", "\1"):gmatch("([^:]*)(:?)") do
    part = part:gsub("^%s+", ""):gsub("%s+([+^-]?=)", "%1")
    local only = part:match("^set? (.*)$")
    if only and colon == "" then return out end
    for word in (only or part):gmatch("%S+") do
      local result = effect(word)
      if result == "error" then return out end
      if result == "set" then out[#out + 1] = word end
    end
    if only then return out end
  end
  return out
end

local function marker_at(line, at)
  if at > 1 and not line:find("^%s", at - 1) then return nil end
  local stop = line:match("^vi:()", at) or at > 1 and line:match("^ex:()", at)
  if stop then return stop, true end
  local version
  version, stop = line:match("^[vV]im([<=>]%s*[+-]?%d*):()", at)
  if not stop then version, stop = line:match("^[vV]im(%d*):()", at) end
  if not stop or line:find("^V", at) and not line:find("^[ \t]*set", stop) then return nil end
  return stop, version == ""
end

local function modeline(line)
  if not (line:find("ex:", 1, true) or line:find("vi:", 1, true) or line:find("[vV]im[%d<=>:]")) then return nil end
  line = line:gsub("%z", "\n")
  local count = 0
  for at in line:gmatch("()[vVe][ix]") do
    local stop, always = marker_at(line, at)
    if stop then
      local set = options_set(line:sub(stop))
      if #set > 0 then return table.concat(set, " ") end
      count = count + 1
      if count == MAX_MARKERS then return "many markers" end
      if always then return nil end
    end
  end
end

local function control_count(lines)
  local count = 0
  for _, line in ipairs(lines) do
    if line:find(CONTROL) then count = count + select(2, line:gsub(CONTROL, "")) end
  end
  return count
end

local function check_characters(before, after, place, origin)
  origin = origin or { lines = {}, moved = {} }
  local known, known_modelines = {}, {}
  for _, lines in ipairs({ before, origin.lines }) do
    for _, line in ipairs(lines) do
      known[line] = true
      local options = modeline(line)
      if options then known_modelines[options] = true end
    end
  end
  local function refused(row, what, repair)
    if known[after[row]] then
      local message = "line %d of %s already %s. Agents cannot edit it until the user repairs the file%s"
      refuse("invalid", message:format(row, place, what[1], repair and " with " .. repair or ""))
    end
    refuse("invalid", ("line %d of %s would %s. An agent writes UTF-8 text without control characters"):format(row, place, what[2]))
  end
  if (after[1] or ""):sub(1, 3) == "\239\187\191" then
    refused(1, { "starts with a second byte order mark", "start with a second byte order mark" }, ":1s/\\%ufeff//")
  end
  local more_controls = control_count(after) > control_count(before) + control_count(origin.moved)
  for row, line in ipairs(after) do
    if line:sub(-1) == "\r" then
      local repair = ":%s/\\r\\+$//, or with :e ++ff=mac for old Mac line endings"
      refused(row, { "ends with a carriage return", "end with a carriage return" }, repair)
    end
    if line:find("\26", 1, true) then refused(row, { "holds a Ctrl-Z", "hold a Ctrl-Z" }, ":set noendoffile or :%s/\\%x1a//g") end
    if not disk.is_utf8(line) then refused(row, { "holds bytes that are not UTF-8", "hold bytes that are not UTF-8" }) end
    if not known[line] then
      if more_controls and line:find(CONTROL) then refused(row, { "", "get a control character" }) end
      local options = modeline(line)
      if options and not known_modelines[options] then
        refuse("protected", ("line %d of %s would be a Vim modeline that sets %s"):format(row, place, options))
      end
    end
  end
end

local function check_settings(before, after, place)
  for _, name in ipairs(PROTECTED) do
    if before.settings.properties[name] ~= after.settings.properties[name] then
      refuse("protected", ("an agent cannot change %s for %s"):format(name, place))
    end
  end
  if not vim.deep_equal(limit_lines(before), limit_lines(after)) then
    local names = table.concat(PROTECTED, ", ")
    refuse("protected", ("an agent cannot change the #+SETUPFILE lines of %s, or its #+PROPERTY lines for %s"):format(place, names))
  end
end

local function check_file_limits(before, after, place, origin)
  check_characters(before.lines, after.lines, place, origin)
  check_settings(before, after, place)
  local names = plugin_names()
  local function own_lines(outline)
    return vim.tbl_filter(function(line) return vim.list_contains(names, line.name) end, outline.settings.setting_lines)
  end
  if not vim.deep_equal(own_lines(before), own_lines(after)) then refuse_plugin_lines(names, "the #+PROPERTY lines of " .. place) end
end

local function by_identity(outline, all_limits)
  local out, taken = {}, {}
  for index, heading in ipairs(outline.headings) do
    local id = all_limits[index].id
    for _, key in ipairs({ "title " .. address.title(heading), id and "ID " .. id }) do
      out[key] = not taken[key] and index or nil
      taken[key] = true
    end
  end
  return out
end

local function signature(of_heading)
  local parts = {}
  for _, name in ipairs(PROTECTED) do parts[#parts + 1] = of_heading.effective[name] or of_heading.own[name] or "" end
  return table.concat(parts, "\n;")
end

local function check_same_owner(before, after, old, new)
  local now = by_identity(after, new)
  for key, index in pairs(by_identity(before, old)) do
    if now[key] and signature(old[index]) ~= signature(new[now[key]]) then
      local title = address.title(after.headings[now[key]])
      refuse("protected", ('an agent cannot give "%s" other values of %s'):format(title, table.concat(PROTECTED, ", ")))
    end
  end
end

local function refuse_dates(heading)
  refuse("protected", ('an agent cannot change the dates of "%s", because this heading has AUTOSTART'):format(address.title(heading)))
end

local function check_dates(state, before, old)
  for index, heading in ipairs(state.outline.headings) do
    local origin = state.origin[index]
    if old[origin] and old[origin].own.AUTOSTART and not (state.repeated and state.repeated[origin]) then
      local was, now = parse.planning(before, before.headings[origin]), parse.planning(state.outline, heading)
      for _, name in ipairs({ "scheduled", "deadline" }) do
        if (was[name] and date.format(was[name])) ~= (now[name] and date.format(now[name])) then refuse_dates(heading) end
      end
    end
  end
end

local function note_repeated(state, before, old, jobs)
  state.repeated = {}
  for _, job in ipairs(jobs) do
    local index = job.reached and job.heading and job.heading.index
    if index then state.repeated[index] = true end
    local planning = index and job.operation.planning
    if planning and old[index].own.AUTOSTART and (planning.scheduled ~= nil or planning.deadline ~= nil) then
      refuse_dates(before.headings[index])
    end
  end
end

local function check_headings(state, before, old, new, moves_limits, is_new)
  local function compare(a, b, place, is_new_step)
    for _, name in ipairs(PROTECTED) do
      local may_differ = is_new_step and name == "DEPENDS"
      if a[name] ~= b[name] and not may_differ then refuse("protected", ("an agent cannot change %s%s"):format(name, place)) end
    end
  end
  compare(old[0].own, new[0].own, " at the top of the file")
  check_dates(state, before, old)
  local kept = {}
  for index, heading in ipairs(state.outline.headings) do
    local place, origin = ('"%s"'):format(address.title(heading)), old[state.origin[index]]
    if origin then kept[state.origin[index]] = true end
    compare(origin and origin.own or {}, new[index].own, " of " .. place, not moves_limits and is_new(state.origin[index]))
    if origin and not moves_limits then compare(origin.effective, new[index].effective, (", which %s inherits"):format(place)) end
  end
  for index, heading in ipairs(before.headings) do
    if not kept[index] then compare(old[index].own, {}, (' of "%s"'):format(address.title(heading))) end
  end
  if not moves_limits then check_same_owner(before, state.outline, old, new) end
end

local function check_protected(state, before, old, new, moves_limits)
  check_file_limits(before, state.outline, "the file")
  check_headings(state, before, old, new, moves_limits, is_inserted)
end

local function check_new_steps(state)
  for index, heading in ipairs(state.outline.headings) do
    local problem = is_inserted(state.origin[index]) and depends.problem_of(state.outline, heading)
    if problem then refuse("invalid", ('DEPENDS of "%s": %s'):format(address.title(heading), problem)) end
  end
end

local function plugin_lines(section, names)
  local by_name, out = {}, {}
  for _, line in ipairs(limits.lines(section, names)) do
    by_name[line.name] = (by_name[line.name] or "") .. (line.adds and "\n+" or "\n=") .. line.value
  end
  for _, name in ipairs(names) do out[#out + 1] = by_name[name] and name .. by_name[name] or nil end
  return table.concat(out, "\n"), by_name.AGENT ~= nil
end

local function sections_with_open_clocks(outlines)
  local out = {}
  for _, outline in ipairs(outlines) do
    local read_to = 0
    for row, line in ipairs(outline.lines) do
      if row > read_to and line:find("^[ \t]*[cC][lL][oO][cC][kK]:") and not line:find("]--", 1, true) then
        local heading = parse.at(outline, row - 1)
        read_to = (heading or outline.preamble).section_end
        local lines = vim.tbl_map(function(clock) return outline.lines[clock.row + 1] end,
          logbook.open_clocks(outline, parse.section(outline, heading)))
        table.sort(lines)
        if #lines > 0 then
          out[#out + 1] = { outline = outline, heading = heading, position = heading and heading.index or 0,
            title = heading and address.title(heading), text = table.concat(lines, "\n"),
            whole = table.concat(outline.lines, "\n", heading and heading.row + 1 or 1, read_to) }
        end
      end
    end
  end
  return out
end

local function path_key(heading)
  return heading and vim.json.encode(address.path(heading)) or ""
end

local function places_of(outline)
  local out = { titles = {}, paths = {}, ids = address.ids(outline), outline = outline }
  for _, heading in ipairs(outline.headings) do
    for key, name in pairs({ titles = address.title(heading), paths = path_key(heading) }) do
      out[key][name] = out[key][name] or {}
      table.insert(out[key][name], heading.index)
    end
  end
  return out
end

local function count_of(places, kind, name) return #(places[kind][name] or {}) end

local function rank_of(places, others, title)
  local seen, before, position = {}, 0, nil
  for _, heading in ipairs(places.outline.headings) do
    local name = address.title(heading)
    if not seen[name] and count_of(places, "titles", name) > count_of(others, "titles", name) then
      seen[name], before = true, before + 1
      if name == title then position = before end
    end
  end
  return position, before
end

local function same_heading(before, after)
  local old, new = places_of(before), places_of(after)
  local function went(kind, from, to)
    return count_of(old, kind, from) > count_of(new, kind, from) and count_of(new, kind, to) > count_of(old, kind, to)
  end
  return function(from, to)
    if not from.heading or not to.heading then return from.heading == to.heading end
    local id, to_id = parse.property(parse.section(before, from.heading), "ID"), parse.property(parse.section(after, to.heading), "ID")
    local holders, known = id and new.ids[id] or {}, to_id and old.ids[to_id] or {}
    if #holders > 0 and not vim.list_contains(holders, to.heading) then return false end
    if #known > 0 and not vim.list_contains(known, from.heading) then return false end
    local old_path, new_path = path_key(from.heading), path_key(to.heading)
    if old_path == new_path then
      if count_of(old, "paths", old_path) ~= count_of(new, "paths", old_path) then return true end
      local function order(places, heading) return vim.fn.index(places.paths[old_path], heading.index) end
      return order(old, from.heading) == order(new, to.heading)
    end
    if from.title == to.title then
      local is_new_place = count_of(new, "paths", new_path) > count_of(old, "paths", new_path)
      return is_new_place and (#holders == 1 or went("paths", old_path, new_path))
    end
    local rank, vanished = rank_of(old, new, from.title)
    local new_rank, appeared = rank_of(new, old, to.title)
    return went("titles", from.title, to.title) and (vanished ~= appeared or rank == new_rank)
  end
end

local function check_open_clocks(before, after, is_same, assigned)
  local old, new = sections_with_open_clocks(before), sections_with_open_clocks(after)
  local function match(allowed)
    for _, to in ipairs(new) do
      local from = not to.match and vim.iter(old):find(function(each)
        return not each.match and each.text == to.text and allowed(each, to)
      end)
      if from then from.match, to.match = to, from end
    end
  end
  match(function(from, to) return from.whole == to.whole and path_key(from.heading) == path_key(to.heading) end)
  match(is_same)
  for _, section in ipairs(old) do
    if not section.match then refuse_running_clock(section.outline, section.heading, assigned) end
    local id = section.heading and parse.property(parse.section(section.outline, section.heading), "ID")
    if id and not vim.iter(after):any(function(outline) return address.ids(outline)[id] end) then
      refuse("running_clock", ('the ID of "%s" must stay while a clock runs there'):format(section.title))
    end
  end
  for _, section in ipairs(new) do
    if not section.match then
      local place = section.title and ('"%s"'):format(section.title) or "the text above the first heading"
      refuse("protected", ("the change would start a clock in %s, and only the user can start one"):format(place))
    end
  end
end

local function check_plugin_lines(state, before, old_limits, new_limits, assigned, is_raw)
  local now = {}
  for position in ipairs(state.outline.headings) do now[state.origin[position] or false] = position end
  local names = plugin_names()
  local function compare(old, new, place) if old ~= new then refuse_plugin_lines(names, place) end end
  local function lines_of(of_heading) return (plugin_lines(of_heading.section, names)) end
  compare(lines_of(old_limits[0]), lines_of(new_limits[0]), "the top of the file")
  for position, heading in ipairs(before.headings) do
    local place, at = ('"%s"'):format(address.title(heading)), now[position]
    local lines, has_agent = plugin_lines(old_limits[position].section, names)
    if at or has_agent then compare(lines, at and lines_of(new_limits[at]) or "", place) end
    local id = old_limits[position].id
    local assignment = id and assigned[id]
    if assignment then
      if not at or new_limits[at].id ~= id then
        refuse("protected", ("an agent cannot remove or change the ID of %s, because an agent works on it"):format(place))
      end
    end
  end
  for position, heading in ipairs(state.outline.headings) do
    local origin = state.origin[position]
    if not before.headings[origin] then
      compare("", lines_of(new_limits[position]), ('"%s"'):format(address.title(heading)))
    end
  end
  local function same_origin(from, to) return (state.origin[to.position] or 0) == from.position end
  check_open_clocks({ before }, { state.outline }, is_raw and same_heading(before, state.outline) or same_origin, assigned)
end

local function refuse_fixed(heading)
  refuse("protected", ('an agent cannot change "%s" or what is below it during this run. Only state and note of org_update are allowed')
    :format(address.title(heading)))
end

local function fixed_headings(outline, assigned)
  local out, ids = {}, nil
  for id, record in pairs(assigned) do
    if record.is_fixed then
      ids = ids or address.ids(outline)
      out[id] = (ids[id] or {})[1] or nil
    end
  end
  return out
end

local function check_fixed(before, after, assigned, is_raw)
  for id, old in pairs(fixed_headings(before, assigned)) do
    local found = address.ids(after)[id] or {}
    local new = #found == 1 and found[1]
    if not new then refuse_fixed(old) end
    local is_same = vim.deep_equal(request_text.lasting(before, old), request_text.lasting(after, new))
    if is_raw and is_same then
      is_same = vim.deep_equal(vim.list_slice(before.lines, old.row + 1, old.subtree_end),
        vim.list_slice(after.lines, new.row + 1, new.subtree_end))
    end
    if not is_same then refuse_fixed(old) end
  end
end

local AT_FIXED = { op = true, at = true, revisions = true, state = true, note = true, text = true }

function M.is_state_or_note(operation)
  return (operation.op == "note" or operation.op == "set")
    and vim.iter(pairs(operation)):all(function(name) return AT_FIXED[name] == true end)
end

local function check_fixed_jobs(outline, jobs, assigned)
  for _, heading in pairs(fixed_headings(outline, assigned)) do
    for _, job in ipairs(jobs) do
      local row = job.heading and job.heading.row
      if row and row >= heading.row and row < heading.subtree_end then
        if not M.is_state_or_note(job.operation) then refuse_fixed(heading) end
      end
    end
  end
end

local function check_ids(before, after)
  local old = address.ids(before)
  for id, places in pairs(address.ids(after)) do
    if #places > 1 and #places > #(old[id] or {}) then refuse("duplicate_id", ("the ID %s would be in %d places"):format(id, #places)) end
  end
end

function M.check_text(lines, place)
  local ok, problem = pcall(check_characters, lines, lines, place)
  if ok then return true end
  if type(problem) ~= "table" then error(problem, 0) end
  return nil, problem
end

M.check_ids, M.check_file_limits, M.check_clocks, M.check_open_clocks = check_ids, check_file_limits, clock_lines, check_open_clocks
M.check_fixed = check_fixed

local function describe(state, job)
  local out = state.results[job.index] or {}
  if job.op == "delete" then return out end
  local creates = job.op == "insert" or job.op == "copy"
  local heading = creates and state:find(created_mark(job)) or state:heading(job.heading)
  out.address, out.line = address.of(state.outline, heading), heading and heading.row + 1 or 1
  out.revisions = address.revisions(state.outline, heading)
  out.state = heading and heading.state
  return out
end

local function identities(outline, all_limits)
  local out = {}
  for index, heading in ipairs(outline.headings) do
    out[index] = { all_limits[index].id or false, address.title(heading), next(all_limits[index].own) and "limits" or false }
  end
  return out
end

local function pair_headings(before, state, old_limits, new_limits)
  local old, new, taken = identities(before, old_limits), identities(state.outline, new_limits), {}
  state.origin = {}
  local function pair(from, to) taken[from], state.origin[to] = true, from end
  local function free(list, used, kind)
    local out = {}
    for index, keys in ipairs(list) do
      local key = keys[kind]
      if key and not used[index] then
        out[key] = out[key] or {}
        table.insert(out[key], index)
      end
    end
    return out
  end
  for kind = 1, 3 do
    local from = free(old, taken, kind)
    for key, targets in pairs(free(new, state.origin, kind)) do
      local same, rest = {}, {}
      for _, index in ipairs(from[key] or {}) do
        local mark = signature(old_limits[index])
        same[mark] = same[mark] or {}
        table.insert(same[mark], index)
      end
      for _, index in ipairs(targets) do
        local matches = same[signature(new_limits[index])]
        if matches and #matches > 0 then pair(table.remove(matches, 1), index) else rest[#rest + 1] = index end
      end
      local left = vim.tbl_filter(function(index) return not taken[index] end, from[key] or {})
      for place = 1, math.min(#left, #rest) do pair(left[place], rest[place]) end
    end
  end
end

function M.check_replaced(before, after, old, new)
  local state = { outline = after }
  pair_headings(before, state, old, new)
  local removes = vim.tbl_count(state.origin) < #before.headings
  for index, heading in ipairs(after.headings) do
    if removes and not state.origin[index] and new[index].own.DEPENDS then
      local message = 'one edit cannot give "%s" DEPENDS and also remove or rename a heading'
      refuse("protected", message:format(address.title(heading)))
    end
  end
  check_headings(state, before, old, new, false, function(origin) return origin == nil end)
  return state.origin
end

M.check_settings = check_settings

local function located_problem(state, before, problem, index)
  if type(problem) ~= "table" then return problem end
  local message = problem.message
  if state.outline ~= before then message = message:gsub("on line %d+", "on a line"):gsub("give line %d+", "give a line") end
  return vim.tbl_extend("force", problem, { message = message, operation = index or problem.operation })
end

local function run(outline, settings, operations, context)
  need(type(operations) == "table" and vim.islist(operations) and #operations > 0, "the request has a list of operations")
  local jobs, phases = {}, { body = {}, structure = {}, log = {}, fields = {}, usage = {} }
  for index, operation in ipairs(operations) do
    need(type(operation) == "table", "an operation is a table")
    local ok, job = pcall(read_operation, outline, operation, index, context)
    if not ok then error(type(job) == "table" and vim.tbl_extend("force", job, { operation = index }) or job, 0) end
    jobs[index] = job
    table.insert(phases[job.spec.phase], job)
  end
  check_overlaps(jobs)
  table.sort(phases.body, body_order)
  table.sort(phases.structure, structure_order)
  local state = new_state(outline, settings, context.now)
  state.agent, state.assigned = context.agent, context.assigned
  local steps = { { phases.body, run_body }, { phases.structure, run_structure }, { phases.log, run_log } }
  for _, step in ipairs(steps) do
    for _, job in ipairs(step[1]) do
      local function trace(err) return type(err) == "table" and err or debug.traceback(err) end
      local ok, problem = xpcall(step[2], trace, state, job)
      if not ok then error(located_problem(state, outline, problem, job.index), 0) end
    end
  end
  local ok, problem = pcall(run_fields, state, phases.fields)
  if not ok then error(located_problem(state, outline, problem), 0) end
  for _, job in ipairs(phases.usage) do
    ok, problem = pcall(run_usage, state, job)
    if not ok then error(located_problem(state, outline, problem, job.index), 0) end
  end
  return state, jobs
end

local function rows_of(state, before)
  if #state.origin ~= #state.outline.headings then return nil end
  local rows = {}
  for index, origin in ipairs(state.origin) do
    if type(origin) == "number" then rows[before.headings[origin].row] = state.outline.headings[index].row end
  end
  return rows
end

local WATCHED = { set = true, shift = true, move = true }

local function changes_of(state, before, jobs)
  local out, watched, again, timed, started = {}, jobs == nil, {}, {}, {}
  local function add(heading, change)
    change.title, change.address, change.line = address.title(heading), address.of(state.outline, heading), heading.row + 1
    out[#out + 1] = change
  end
  for _, job in ipairs(jobs or {}) do
    if job.op == "clock_in" then started[state:heading(job.heading)] = true end
  end
  local function add_start(heading)
    if not started[heading] then return end
    started[heading] = nil
    add(heading, { kind = "clock", clock = "in" })
  end
  for _, job in ipairs(jobs or {}) do
    watched = watched or WATCHED[job.op] ~= nil
    local result = state.results[job.index]
    local clock = ({ clock_in = "in", clock_out = "out", clock_cancel = "cancel" })[job.op]
    local minutes = result and type(result.minutes) == "table" and result.minutes or {}
    if clock == "cancel" then add(state:heading(job.heading), { kind = "clock", clock = "cancel", minutes = 0 }) end
    for _, each in ipairs((clock == "out" or job.op == "set" and not timed[minutes]) and minutes or {}) do
      timed[minutes] = true
      if clock ~= "out" then add_start(state:heading(job.heading)) end
      add(state:heading(job.heading), { kind = "clock", clock = "out", minutes = each })
    end
    if job.reached and state:heading(job.heading) and not again[state:heading(job.heading)] then
      again[state:heading(job.heading)] = true
      add(state:heading(job.heading), { kind = "state", from = before.headings[job.heading.index].state, to = job.reached,
        was_done = false, done = true, repeated = true })
    end
    local note = (job.op == "note" or job.op == "clock_out") and job.operation.text or job.op == "set" and job.operation.note
    if note and tostring(note):find("%S") then add(state:heading(job.heading), { kind = "note", note = note }) end
  end
  for _, job in ipairs(jobs or {}) do if job.op == "clock_in" then add_start(state:heading(job.heading)) end end
  for position, heading in ipairs(watched and state.outline.headings or {}) do
    local old = before.headings[state.origin[position]]
    if old and old.state ~= heading.state and not again[heading] then
      add(heading, { kind = "state", from = old.state, to = heading.state, was_done = old.done == true, done = heading.done == true })
    end
    if old and old.level ~= heading.level then add(heading, { kind = "level", from = old.level, to = heading.level }) end
  end
  return out
end

local function apply(outline, settings, request, context)
  need(type(request) == "table", "the request is a table")
  if request.text then
    need(not request.operations, "a request has operations or text")
    local state = new_state(outline, settings, context.now)
    local lines, parts = text.apply(outline, request.text)
    state:set(lines)
    context.rows = text.rows(outline, state.outline, parts)
    local old, new = limits_of(outline), limits_of(state.outline)
    pair_headings(outline, state, old, new)
    if context.agent then
      check_protected(state, outline, old, new)
      check_plugin_lines(state, outline, old, new, context.assigned or {}, true)
      check_fixed(outline, state.outline, context.assigned or {}, true)
    end
    context.changes = changes_of(state, outline)
    check_ids(outline, state.outline)
    return state.outline, { { revisions = { file = address.revision(state.outline, nil, "file") } } }
  end
  local state, jobs = run(outline, settings, request.operations, context)
  if context.agent then
    local old, new = limits_of(outline), limits_of(state.outline)
    note_repeated(state, outline, old, jobs)
    check_protected(state, outline, old, new, context.moves_limits)
    if not context.bookkeeping then
      check_plugin_lines(state, outline, old, new, context.assigned or {})
      check_fixed_jobs(outline, jobs, context.assigned or {})
      check_fixed(outline, state.outline, context.assigned or {})
    end
  end
  check_ids(outline, state.outline)
  if context.agent and not context.moves_limits then check_new_steps(state) end
  context.rows = rows_of(state, outline)
  context.changes = changes_of(state, outline, jobs)
  return state.outline, vim.tbl_map(function(job) return describe(state, job) end, jobs)
end

function M.apply(outline, settings, request, context)
  local function trace(err) return type(err) == "table" and err or debug.traceback(err) end
  local ok, result, results = xpcall(apply, trace, outline, settings, request, context or {})
  if ok then return result, results end
  if type(result) == "table" then return nil, result end
  error(result, 0)
end

return M
