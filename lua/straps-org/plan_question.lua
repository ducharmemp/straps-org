local address = require("straps-org.address")
local agents = require("straps-org.agents")
local batch = require("straps-org.batch")
local check = require("straps-org.check")
local cinch = require("straps-org.cinch")
local config = require("straps-org.config")
local counters = require("straps-org.counters")
local depends = require("straps-org.depends")
local edit = require("straps-org.edit")
local index = require("straps-org.index")
local links = require("straps-org.links")
local limits = require("straps-org.limits")
local look = require("straps-org.look")
local parse = require("straps-org.parse")
local query = require("straps-org.query")

local M = {}
local fn = vim.fn
local steps = agents.steps

local PLAN_SENTENCE = "This heading is part of a plan. When the work is complete, write the result below this heading and set it to %s "
  .. "with org_update. If you cannot complete it, leave the state as it is and say why."
local READ_SENTENCE = "Before you begin, read these earlier headings with org_read. Their states say what was finished:"

local NETWORK = "A step before this one can use the network, and this step can run commands or Lua code. Harmful text from the "
  .. "network could make it run harmful commands or code"

local CHANGES = "Agents of this plan can change files that the check runs, such as a Makefile or tests. These commands then run without "
  .. "a question, also if TOOLS do not allow exec or lua"

local UNPROVED = "it is done and still has an agent, and no passed check is known. %s takes it back and keeps this DONE. To try again, set "
  .. "it to TODO as well"

local Refused = {}

local function refuse(message, more)
  error(setmetatable(vim.tbl_extend("force", { message = message }, more or {}), Refused), 0)
end

function M.refusal_in(err) return getmetatable(err) == Refused and err or nil end

function M.key(name) return config.options().prefix .. require("straps-org.actions").by_name[name].keys[1] end

function M.has_check(outline, heading) return check.name(outline, heading) ~= nil end

local function is_set_aside(heading)
  while heading do
    if heading.commented or vim.list_contains(heading.tags, "ARCHIVE") then return true end
    heading = heading.parent
  end
  return false
end

function M.check_below(outline, heading)
  if vim.list_contains(outline.settings.filetags, "ARCHIVE") then return nil end
  local found = vim.tbl_filter(function(each)
    return each.row > heading.row and each.row < heading.subtree_end and each.state ~= nil and not each.done
      and M.has_check(outline, each) and not is_set_aside(each)
  end, outline.headings)
  if #found == 0 then return nil end
  local here = depends.set(outline, heading)
  local other = vim.iter(found):find(function(each) return not vim.list_contains(here, each) end)
  local title = ('"%s"'):format(M.title(other or found[1]))
  local more = #found > 1 and (" and %d more below"):format(#found - 1) or ""
  local key = M.key("agent_plan")
  return ("CHECK of %s%s counts only in a plan. "):format(title, more)
    .. (not other and ("Press %s at this heading in its file"):format(key)
      or vim.list_contains(depends.set(outline, other), other) and ("Go to %s in its file and press %s"):format(title, key)
      or ("No plan has %s, because only the headings below it are linked with DEPENDS"):format(title))
end

function M.proof(held, id, heading)
  local proof = held and held.proofs[id]
  return proof and (not heading or heading.state == proof.state) and proof or nil
end

local HELD = { stopped = "was stopped", ended = "has not run again" }

function M.held_words(step) return HELD[step.last_run] or "has not run" end

function M.title(heading) return steps.one_line(address.title(heading)) end

local function shown(title) return (cinch.written(links.plain(title))) end
M.shown = shown
local function quoted(title) return ('"%s"'):format(shown(title)) end
M.quoted = quoted

local function property(outline, heading, name) return (parse.property(parse.properties(outline, heading), name)) end

function M.id_of(outline, heading)
  local id = property(outline, heading, "ID")
  return id and id:find("%S") and id or nil
end

function M.heading(outline, id)
  local found = address.ids(outline)[id] or {}
  return #found == 1 and found[1] or nil, #found
end

function M.reads(heading)
  if not heading.done then return "open" end
  local state_look = look.of(heading)
  return (state_look == "done" or state_look == "dropped") and state_look or "other"
end

function M.done_word(outline, heading)
  local own = heading.state and outline.settings.states[heading.state]
  for _, sequence in ipairs(vim.list_extend({ own and own.sequence or nil }, outline.settings.sequences)) do
    for _, state in ipairs(sequence) do
      if state.done and look.of({ state = state.name, done = true }) == "done" then return state.name end
    end
  end
end

function M.names(outline, heading)
  local link, out = depends.link(outline, heading), {}
  for _, other in ipairs(link and link.names or {}) do
    out[#out + 1] = { id = M.id_of(outline, other) or "title " .. M.title(other), title = M.title(other), heading = other }
  end
  return out, link ~= nil and link.user
end

function M.around(path, directory) return { place = steps.place(path, directory), uses = { steps.model() }, facts = {} } end

local function has_lines(was, outline, heading)
  if not was or #was.lines ~= heading.subtree_end - heading.row then return false end
  for position, line in ipairs(was.lines) do if outline.lines[heading.row + position] ~= line then return false end end
  return true
end

local function counted_lines(outline, heading)
  local by_row, out = {}, {}
  for position = heading.index, #outline.headings do
    local each = outline.headings[position]
    if each.row >= heading.subtree_end then break end
    for _, change in ipairs(counters.of_section(outline, each)) do
      by_row[change.row] = by_row[change.row] or {}
      table.insert(by_row[change.row], change)
    end
  end
  for row, changes in pairs(by_row) do
    local line, is_right = outline.lines[row + 1], true
    for _, change in ipairs(changes) do
      is_right = is_right and line:sub(change.first + 1, change.last) == change.text
      change.row, change.text = 0, change.is_percent and "[%]" or "[/]"
    end
    out[row + 1] = { without = counters.apply({ line }, changes)[1], is_right = is_right }
  end
  return out
end

local function lines_of(outline, heading)
  local text, rows = steps.text(outline, heading)
  local counted, by_position = counted_lines(outline, heading), {}
  for position, row in ipairs(rows) do by_position[position] = counted[row] or false end
  local lines = vim.list_slice(outline.lines, heading.row + 1, heading.subtree_end)
  return { lines = lines, text = text, rows = rows, counted = by_position }
end

function M.copy(around, entry, heading, was)
  local outline = entry.outline
  local held = limits.read(outline, heading)
  local names, record = M.names(outline, heading), query.of_entry(entry)[heading.index]
  local own = has_lines(was, outline, heading) and was or lines_of(outline, heading)
  return { lines = own.lines, text = own.text, rows = own.rows, counted = own.counted,
    commented = record.commented, archived = record.archived,
    limits = { tools = held.tools, budget = held.budget, model = held.model, problems = held.problems },
    place = around.place, uses = around.uses, names = vim.tbl_map(function(each) return each.id end, names) }
end

local function has_only_new_counters(was, copy, position)
  local before, now = was.counted[position], copy.counted[position]
  return before and now and now.is_right and before.without == now.without
end

local function changed_line(was, copy)
  for position, line in ipairs(copy.text) do
    if line ~= was.text[position] and not has_only_new_counters(was, copy, position) then return ("line %d"):format(copy.rows[position]) end
  end
  return #copy.text < #was.text and ("the text after line %d"):format(copy.rows[#copy.rows]) or nil
end

function M.what_changed(was, copy)
  local line = changed_line(was, copy)
  if line then return line end
  for _, each in ipairs({ { "tools", "TOOLS" }, { "budget", "BUDGET" }, { "model", "MODEL" }, { "problems", "a limit" } }) do
    if not vim.deep_equal(was.limits[each[1]], copy.limits[each[1]]) then return each[2] end
  end
  if was.commented ~= copy.commented then return "COMMENT" end
  if was.archived ~= copy.archived then return "the archive tag" end
  if not vim.deep_equal(was.uses, copy.uses) then return "the model of Straps" end
  if not vim.deep_equal(was.place, copy.place) then return "a warning about the file" end
end

local function with_ids(entry, headings, ids)
  local operations, titles = {}, {}
  for _, heading in ipairs(headings) do
    if not M.id_of(entry.outline, heading) then
      local place = vim.inspect({ address.path(heading), address.position(entry.outline, heading) })
      ids[place] = ids[place] or address.new_id()
      operations[#operations + 1] = { op = "set", at = address.of(entry.outline, heading),
        revisions = address.revisions(entry.outline, heading),
        properties = { { name = "ID", value = ids[place] } } }
      titles[#titles + 1] = M.title(heading)
    end
  end
  if #operations == 0 then return entry, operations, titles end
  local _, lines = edit.preview({ actor = { kind = "user" }, origin = "agenda", file = entry.path, operations = operations })
  if not lines then refuse("the missing IDs cannot be written in " .. entry.path) end
  local outline = parse.outline(lines, config.for_lines(lines, entry.path))
  return { path = entry.path, outline = outline, settings = outline.settings }, operations, titles
end

local function same_line(line) return line end

local function lines_in_file(given, entry)
  if given == entry then return same_line end
  local before, out, at = given.outline.lines, {}, 1
  for position, line in ipairs(entry.outline.lines) do
    out[position] = math.min(at, #before)
    if line == before[at] then at = at + 1 end
  end
  return at > #before and function(line) return out[line] or line end or same_line
end

local COUNTED = { "CHECK", "DEPENDS", "BUDGET", "TOOLS", "MODEL" }
local MISPLACED = "%s at line %d does not count. It counts only in the drawer directly below the heading"

local function end_of_drawer(outline, row, last)
  local name = outline.lines[row + 1]:match("^%s*:([%w_-]+):%s*$")
  if not name or vim.list_contains({ "PROPERTIES", "END" }, name:upper()) then return nil end
  for position = row + 1, last - 1 do
    if outline.lines[position + 1]:upper():find("^%s*:END:%s*$") then return position + 1 end
  end
end

function M.misplaced(outline, heading)
  local out, section = {}, parse.section(outline, heading)
  local skipped = parse.raw_rows(section)
  for row = section.properties_row or 0, (section.properties_end or 0) - 1 do skipped[row] = true end
  local function add(row, name)
    if name and vim.list_contains(COUNTED, name:upper()) then out[#out + 1] = { line = row + 1, name = name:upper() } end
  end
  add(heading.row, (" " .. heading.title):match("%s:(%a+)%+?:%s+%S+%s*$"))
  local after_drawer = heading.row + 1
  for row = heading.row + 1, heading.section_end - 1 do
    if row >= after_drawer and not skipped[row] then
      after_drawer = end_of_drawer(outline, row, heading.section_end) or after_drawer
      if row >= after_drawer then add(row, outline.lines[row + 1]:match("^%s*:(%a+)%+?:%s+%S")) end
    end
  end
  return out
end

function M.reads_as(outline, word)
  local rule = word and outline.settings.states[word]
  return M.reads({ state = word or nil, done = rule and rule.done or false })
end

local function done_elsewhere(armed)
  local places = vim.tbl_filter(function(place)
    return place.heading and place.path ~= armed.path
  end, index.find_id(armed.current.id))
  return #places == 1 and M.reads(places[1].heading) == "done" and places[1].path or nil
end

local function check_words(held, step, outline, heading)
  if not heading or not M.has_check(outline, heading) or M.reads(heading) ~= "done" then return nil end
  local proof = M.proof(held, step.id, heading)
  if proof and proof.what ~= "yes" then return nil end
  return "done, its check " .. (step.is_held_back and M.held_words(step) or "runs")
end

local function state_of_current(armed, outline, heading)
  local now = steps.condition(armed.current.work)
  if now.is_active then return "keeps", "at work, goes on" end
  local is_good = armed.current.freed or now.outcome == "finished" and not now.stopped
  local word = now.stopped == "budget" and "budget used up" or now.stopped and "stopped" or now.outcome == "failed" and "failed"
  if not heading then
    local other = done_elsewhere(armed)
    if other then return "ends", ("moved to %s and done there"):format(fn.fnamemodify(other, ":~")) end
    local reads = M.reads_as(outline, armed.states[armed.current.id].state)
    local how = reads == "open" and (word or "ended without DONE") or reads ~= "done" and "dropped"
    return "ends", (how or is_good and "finished" or "done, but its run failed") .. ", its ID is not in this file any more"
  end
  local reads, to_check = M.reads(heading), check_words(armed, armed.current, outline, heading)
  if to_check then return "checks", to_check end
  if reads == "done" then return "ends", is_good and "done" or "done, but its run failed" end
  if reads ~= "open" then return "ends", nil end
  if not now.is_open or now.is_leaving then return nil end
  local result = armed.current.result
  return "stays", (result and "its check " .. result.words or word or "ended without DONE") .. ", yes does not start it again"
end

local function words_of_finished(heading)
  local reads = M.reads(heading)
  if reads == "done" then return "done" end
  return (reads == "dropped" and "dropped" or "set to " .. heading.state) .. ", the plan goes on without it"
end

local function may_repeat(outline, heading)
  for row = heading.row + 1, heading.section_end do if outline.lines[row]:find("<%d.*%+%d+%a") then return true end end
  return false
end

local function repeats(entry, heading, id, word)
  if not may_repeat(entry.outline, heading) then return nil end
  local operations = { { op = "set", at = { id = id }, state = word } }
  local after, problem = batch.apply(entry.outline, entry.outline.settings, { operations = operations })
  if not after then return ("it cannot be set to %s: %s"):format(word, problem.message or problem.reason) end
  local now = M.heading(after, id)
  return not (now and now.done) and "it has a repeating date, so it cannot stay done" or nil
end

function M.with_check_lines(step) return vim.list_extend(vim.list_slice(step.added), step.check and step.check.lines_for_agent or {}) end

local function added_text(names, word)
  local out = {}
  if #names > 0 then
    out[1] = READ_SENTENCE
    for _, each in ipairs(names) do out[#out + 1] = ("- id:%s  %s"):format(each.id, each.title) end
  end
  out[#out + 1] = PLAN_SENTENCE:format(word)
  return out
end

local function read_check(request, entry, heading)
  if not M.has_check(entry.outline, heading) then return nil end
  request.names = request.names or check.new_names()
  if request.blocks_outline ~= entry.outline then request.blocks_outline, request.blocks = entry.outline, check.blocks(entry) end
  return check.read(entry, heading, request.names, request.blocks, request.line_now)
end

local function make_step(entry, heading, given, around, request)
  local id = M.id_of(entry.outline, heading)
  local names, has_user = M.names(entry.outline, heading)
  local step = { id = id, title = M.title(heading), heading = heading, names = names, has_user = has_user }
  if not heading.state then return step, "it has no state" end
  local record = query.of_entry(entry)[heading.index]
  if record.commented then return step, "it is commented" end
  if record.archived then return step, "it is archived" end
  local word = M.done_word(entry.outline, heading)
  if not word then return step, "this file has no state that reads as done" end
  local own = read_check(request, entry, heading)
  if own and own.problem then return step, own.problem, own.line end
  step.check, step.added = own, added_text(names, word)
  if own then own.lines_for_agent = check.lines_for_agent(own, entry.outline, heading, word) end
  local target = { path = entry.path, address = { id = id }, way = "assign", entry = entry, is_step = true,
    added = M.with_check_lines(step), facts = around.facts }
  local ran, view = pcall(steps.inspect, target)
  if given == entry then target.entry = nil end
  if not ran and type(view) == "table" and view.message then return step, view.message end
  if not ran then error(view, 0) end
  step.view = view
  step.budget = step.view.limits.budget
  step.copy = M.copy(around, entry, heading)
  if step.view.refused then return step, step.view.refused end
  step.misplaced = M.misplaced(entry.outline, heading)
  if not step.budget then
    local other = vim.iter(step.misplaced):find(function(each) return each.name == "BUDGET" end)
    return step, "it has no BUDGET" .. (other and ". " .. MISPLACED:format("BUDGET", request.line_now(other.line)) or "")
  end
  return step, repeats(entry, heading, id, word)
end

local NAMED = 4

local function related(list, step)
  for _, other in ipairs(list) do
    local a, b = other.heading, step.heading
    if a ~= b and (a.row < b.row and b.row < a.subtree_end or b.row < a.row and a.row < b.subtree_end) then return other end
  end
end

local function tell_problems(problems, line_now)
  if #problems == 0 then return end
  for _, each in ipairs(line_now and problems or {}) do
    if each.line > 0 and not each.is_in_file then each.line = line_now(each.line) end
  end
  table.sort(problems, function(a, b) return a.line < b.line end)
  local out = {}
  for _, each in ipairs(vim.list_slice(problems, 1, NAMED)) do
    out[#out + 1] = each.title and ("line %d, %s: %s"):format(each.line, quoted(each.title), each.text) or each.text
  end
  refuse("nothing was started. In " .. fn.fnamemodify(problems.path, ":t") .. ": " .. table.concat(out, ". ")
    .. (#problems > NAMED and (". And %d more"):format(#problems - NAMED) or ""),
    { line = problems[1].line, text = problems[1].text, code = problems[1].code })
end

local function is_known_to(armed, path, outline)
  return function(heading, word)
    if not armed or armed.path ~= path then return false end
    local function is_gone(id) return (armed.finished[id] or armed.current and armed.current.id == id) and M.heading(outline, id) == nil end
    if word ~= "previous" then return is_gone(word) end
    local step = armed.copies[M.id_of(outline, heading) or ""]
    return step ~= nil and vim.iter(step.names):any(is_gone)
  end
end

local function find_headings(request, armed, entry)
  local heading
  if request.address then
    local ok, found = address.find(entry.outline, request.address)
    if not ok then refuse(found.message) end
    heading = found
  end
  return depends.set(entry.outline, heading)
end

local function twice(outline, id)
  local found = depends.twice(outline, id)
  return found and { line = found.line, title = M.title(found.heading), text = found.text, is_in_file = true } or nil
end

local function tell_wrong_depends(entry, armed)
  local problems = vim.tbl_map(function(each)
    return { line = each.line, title = each.heading and M.title(each.heading), text = each.text }
  end, depends.problems(entry.outline, is_known_to(armed, entry.path, entry.outline)))
  problems.path = entry.path
  tell_problems(problems)
end

local function headings_of_plan(armed, entry)
  local known = {}
  for id in pairs(armed.copies) do vim.list_extend(known, address.ids(entry.outline)[id] or {}) end
  local taken = depends.connected(entry.outline, known)
  for _, heading in ipairs(known) do taken[heading] = true end
  local current = armed.current and M.heading(entry.outline, armed.current.id)
  if current then taken[current] = true end
  return vim.tbl_filter(function(each) return taken[each] == true end, entry.outline.headings)
end

local function missing_words(path)
  local _, _, code = vim.uv.fs_stat(path)
  local is_gone = code == "ENOENT" or code == "ENOTDIR"
  return ("the file of the plan %s, or end the plan with %s"):format(is_gone and "is gone. Restore it" or "cannot be read. Repair it",
    M.key("agent_plan_end"))
end

local function where_misplaced(request, entry)
  local ok, found = false, nil
  if request.address then ok, found = address.find(entry.outline, request.address) end
  for _, heading in ipairs(ok and { found } or entry.outline.headings) do
    for _, each in ipairs(M.misplaced(entry.outline, heading)) do
      if each.name == "CHECK" or each.name == "DEPENDS" then return ". " .. MISPLACED:format(each.name, each.line) end
    end
  end
  return ""
end

local function headings_of(request, armed)
  local entry = index.read(request.path)
  if not entry then refuse(armed and armed.path == request.path and missing_words(armed.path) or "the file is gone") end
  tell_wrong_depends(entry, armed)
  local list = request.of_armed and {} or find_headings(request, armed, entry)
  if #list > 0 then return entry, list end
  if not armed then
    local ok, heading = false, nil
    if request.address then ok, heading = address.find(entry.outline, request.address) end
    refuse(ok and heading and M.check_below(entry.outline, heading)
      or "no heading here has DEPENDS or CHECK" .. where_misplaced(request, entry))
  end
  entry = index.read(armed.path)
  if not entry then refuse(missing_words(armed.path)) end
  request.of_armed = true
  tell_wrong_depends(entry, armed)
  return entry, headings_of_plan(armed, entry)
end

local function in_plan(armed, entry, list)
  if not armed or armed.path ~= entry.path then return false end
  local ids = {}
  for _, heading in ipairs(list) do ids[M.id_of(entry.outline, heading) or ""] = true end
  local current = armed.current
  if current and (ids[current.id] or not M.heading(entry.outline, current.id)) then return true end
  return vim.iter(pairs(armed.copies)):any(function(id) return ids[id] == true end)
end

local function with_both(outline, a, b)
  local is_in = {}
  for _, list in ipairs({ a, b }) do for _, heading in ipairs(list) do is_in[heading] = true end end
  return vim.tbl_filter(function(each) return is_in[each] == true end, outline.headings)
end

local function with_finished(armed, entry, list)
  local is_in, out = {}, vim.list_slice(list)
  for _, heading in ipairs(list) do is_in[heading] = true end
  for id in pairs(armed and armed.finished or {}) do
    local heading = M.heading(entry.outline, id)
    if heading and heading.done and not is_in[heading] then out[#out + 1] = heading end
  end
  return out
end

local function number(value)
  local text = tostring(value):reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (text:gsub("^,", ""))
end
M.number = number

local function first_line_of_check(plan)
  local follow = #plan.steps > 0 and "the others follow by themselves" or "the plan is finished"
  for position, step in ipairs(plan.steps) do
    if step.has_user then
      follow = (position == 1 and "the plan pauses before %s for another yes"
        or "the others follow by themselves, and the plan pauses before %s for another yes"):format(quoted(step.title))
      break
    end
  end
  return ("Yes runs the check of %s now. If it passes, %s"):format(quoted(plan.checks.title), follow)
end

local function first_line(plan)
  local first, kept = plan.steps[1], plan.kept
  if plan.checks then return first_line_of_check(plan) end
  if kept and kept.how == "stays" then
    return ("Yes accepts this list and starts nothing now. The plan goes on after you press %s at %s, or set it to DONE"):format(
      M.key("agent_continue"), quoted(kept.title))
  end
  if kept and kept.how == "keeps" then return ("Yes goes on after %s, which is at work"):format(quoted(kept.title)) end
  if not first then return "Yes finishes the plan. No step is left to start" end
  if first.is_allowed and #plan.lines > #plan.steps then
    return ("Everything before %s is done. Yes starts it now"):format(quoted(first.title))
  end
  local rest = #plan.steps > 1 and ". The others follow by themselves, one after the other" or ""
  for position = 2, #plan.steps do
    if plan.steps[position].has_user then
      rest = (position == 2 and ". The plan pauses before %s for another yes"
        or ". The others follow by themselves, and the plan pauses before %s for another yes"):format(quoted(plan.steps[position].title))
      break
    end
  end
  return ("Yes starts %s now%s"):format(quoted(first.title), rest)
end

local function warnings_of(plan, step)
  local out, held = {}, step.view.limits
  for _, each in ipairs(step.misplaced) do
    out[#out + 1] = steps.warning(MISPLACED:format(each.name, plan.line_now(each.line)))
  end
  if not limits.permits(held, "org_update") then
    out[#out + 1] = steps.warning("TOOLS do not allow org_update, so the plan pauses after this step until you set it to DONE")
  end
  if #step.names > 0 and not limits.permits(held, "org_read") then
    out[#out + 1] = steps.warning("TOOLS do not allow org_read, so it cannot read earlier results")
  end
  local function runs_code(tools) return limits.includes(tools, "exec") or limits.includes(tools, "lua") end
  local function reaches_network(each)
    local before = limits.read(plan.outline, each.heading)
    return limits.includes(before, "net") or runs_code(before)
  end
  if runs_code(held) and vim.iter(step.names):any(reaches_network) then
    out[#out + 1] = steps.warning(NETWORK)
  end
  return out
end

local CHANGES_FILES = { edit = true, delete = true, exec = true, lua = true }

local function may_change_files(plan, last)
  for _, heading in ipairs(plan.order) do
    local tools = limits.read(plan.outline, heading).tools
    if not tools then return true end
    for word, kind in pairs(tools) do
      if kind == true and CHANGES_FILES[word] or CHANGES_FILES[kind] and not word:find("^org_") then return true end
    end
    if heading == last then return false end
  end
  return false
end

local function check_warnings(plan, own, heading)
  local rows, item = {}, own.item
  if may_change_files(plan, heading) then rows[1] = steps.warning(CHANGES) end
  if item.real_folder ~= (vim.uv.fs_realpath(plan.directory) or plan.directory) then
    local has_dir = (item.block.headers.dir or "") ~= ""
    rows[#rows + 1] = steps.warning(("The agent works in %s, and the check runs in %s%s"):format(plan.directory, item.folder,
      has_dir and "" or ". Add :dir to the block to change this"))
  end
  own.warnings = rows
  return rows
end

local function check_rows(plan, own, heading, number)
  local earlier = plan.shown_checks[own.signature]
  if earlier then return { steps.fact("Check", ("%s, the same as at %s"):format(own.item.label, earlier)) } end
  plan.shown_checks[own.signature] = number and "step " .. number or quoted(M.title(heading))
  return check.rows(own)
end

local function with_check_rows(plan, step)
  local before_text = #step.view.rows
  for position, row in ipairs(step.view.rows) do
    if row[1][1] == "" then
      before_text = position - 1
      break
    end
  end
  local rows = vim.list_slice(step.view.rows, 1, before_text)
  vim.list_extend(rows, check_rows(plan, step.check, step.heading, step.number))
  return vim.list_extend(rows, vim.list_slice(step.view.rows, before_text + 1))
end

local REPEATS = " Its check runs again if an agent works at this step before the next one starts"

local function rows_of(plan)
  local total = 0
  for _, step in ipairs(plan.steps) do total = total + step.budget end
  local count = #plan.steps
  local rows = {}
  if count > 0 then
    rows[1] = { { (" %d %s, at most %s tokens together"):format(count, count == 1 and "step" or "steps", number(total)), "StrapsOrgSoon" } }
  end
  local widest = 0
  for _, line in ipairs(plan.lines) do widest = math.max(widest, math.min(40, vim.api.nvim_strwidth(shown(line.title)))) end
  for _, line in ipairs(plan.lines) do
    local place, title = line.number and ("%3d "):format(line.number) or "  · ", shown(line.title)
    rows[#rows + 1] = { { place, "StrapsOrgDim" }, { title .. (" "):rep(math.max(2, widest + 2 - vim.api.nvim_strwidth(title))) },
      { line.text or "", "StrapsOrgDim" } }
  end
  rows[#rows + 1] = { { "" } }
  rows[#rows + 1] = steps.fact("File", plan.path)
  rows[#rows + 1] = steps.fact("Directory", plan.directory)
  if plan.window_directory ~= plan.directory then rows[#rows + 1] = steps.fact("Window", plan.window_directory) end
  vim.list_extend(rows, steps.place_warnings(plan.place))
  if plan.ends then
    rows[#rows + 1] = steps.warning(("This ends the plan in %s%s"):format(fn.fnamemodify(plan.ends.path, ":t"),
      plan.ends.title and (". Its agent goes on at %s, beside the new plan"):format(quoted(plan.ends.title)) or ""))
  end
  if #plan.new_ids > 0 then
    rows[#rows + 1] = steps.fact("New IDs", ("Yes writes an ID at %s"):format(table.concat(vim.tbl_map(quoted, plan.new_ids), ", ")))
  end
  for _, name in ipairs({ "DEPENDS", "CHECK" }) do
    local others = plan.others[name]
    if #others > 0 then
      rows[#rows + 1] = steps.fact("Not here", ("%s %s %s and %s not in this plan"):format(table.concat(vim.tbl_map(quoted, others), ", "),
        #others == 1 and "has" or "have", name, #others == 1 and "is" or "are"))
    end
  end
  plan.shown_checks = {}
  local held = plan.checks or plan.kept
  if not (held and held.check) then held = plan.repeats end
  if held and held.check then
    rows[#rows + 1] = { { "" } }
    rows[#rows + 1] = { { "  · ", "StrapsOrgDim" }, { shown(held.title), "StrapsOrgTitle" } }
    if held == plan.repeats then rows[#rows + 1] = { { REPEATS, "StrapsOrgDim" } } end
    vim.list_extend(rows, check_warnings(plan, held.check, held.heading))
    vim.list_extend(rows, check_rows(plan, held.check, held.heading))
  end
  for _, step in ipairs(plan.steps) do
    rows[#rows + 1] = { { "" } }
    rows[#rows + 1] = { { ("%3d "):format(step.number), "StrapsOrgDim" }, { shown(step.title), "StrapsOrgTitle" } }
    vim.list_extend(rows, warnings_of(plan, step))
    if step.check then vim.list_extend(rows, check_warnings(plan, step.check, step.heading)) end
    vim.list_extend(rows, step.check and with_check_rows(plan, step) or step.view.rows)
  end
  return rows
end

local function not_in(outline, is_in)
  local out = { DEPENDS = {}, CHECK = {} }
  for _, heading in ipairs(outline.headings) do
    if not is_in[heading] and not heading.done then
      local name = depends.link(outline, heading) and "DEPENDS" or M.has_check(outline, heading) and "CHECK"
      if name then table.insert(out[name], M.title(heading)) end
    end
  end
  return out
end

local function add_unproved(plan, held, headings, lines, is_open)
  local known, order = {}, {}
  local function add(id, title)
    if not known[id] then known[id], order[#order + 1] = true, { id = id, title = title } end
  end
  for _, each in ipairs(held and held.checked or {}) do add(each.id, each.title) end
  for _, heading in ipairs(headings) do
    if M.has_check(plan.outline, heading) then add(M.id_of(plan.outline, heading), M.title(heading)) end
  end
  plan.checked, plan.unproved = order, {}
  for _, each in ipairs(order) do
    local heading = M.heading(plan.outline, each.id)
    local proof = M.proof(held, each.id, heading)
    local is_checked = plan.checks and plan.checks.id == each.id
    if not is_open[each.id] and not is_checked and not (held and held.past[each.id]) and not (proof and proof.what ~= "yes") then
      local line = lines[each.id]
      if not line then
        line = { title = each.title, text = "is not in this file any more" }
        plan.lines[#plan.lines + 1] = line
      end
      line.text = (line.text or "") .. ". No passed check is known"
      plan.unproved[each.id] = { state = heading and heading.state, what = "yes" }
    elseif is_open[each.id] and heading and lines[each.id] and not M.has_check(plan.outline, heading) and not proof then
      local text = lines[each.id].text
      lines[each.id].text = (text and text .. ". " or "") .. "CHECK is gone, so the plan pauses after its DONE"
    end
  end
end

local RELATED = "it is above or below %s, which is a step too. Change DEPENDS so that only one of the two is in the plan"

local function compose(request, armed)
  local given, list = headings_of(request, armed)
  local problems = { path = given.path }
  local goes_on = in_plan(armed, given, list)
  local held = goes_on and armed or nil
  if held then list = with_both(given.outline, list, headings_of_plan(held, given)) end
  list = with_finished(held, given, list)
  local entry, operations, new_ids = with_ids(given, list, request.ids)
  local line_now = lines_in_file(given, entry)
  request.line_now = line_now
  local headings = vim.tbl_map(function(each) return entry.outline.headings[each.index] end, list)
  local current = held and held.current
  local current_heading = current and M.heading(entry.outline, current.id)
  local how, words = nil, nil
  local step_k = current or held and held.last
  if step_k and step_k.result and not step_k.result.is_written then refuse(step_k.result.refusal) end
  if current then how, words = state_of_current(held, entry.outline, current_heading) end
  local last_heading = held and held.last and M.heading(entry.outline, held.last.id)
  local last_words = last_heading and check_words(held, held.last, entry.outline, last_heading)
  local checks_first = how == "checks" or last_words ~= nil
  local around = M.around(entry.path, fn.getcwd(-1, -1))
  local plan = { path = entry.path, line_now = line_now, outline = entry.outline, goes_on = goes_on, steps = {}, lines = {}, finished = {},
    operations = operations, new_ids = new_ids, directory = fn.getcwd(-1, -1), window_directory = fn.getcwd(), place = around.place }
  if armed and not goes_on then plan.ends = { path = armed.path, title = armed.current and armed.current.title } end
  if how then plan.kept = { how = how, id = current.id, title = current.title, heading = current_heading } end
  if last_words then plan.checks = { id = held.last.id, title = held.last.title, heading = last_heading } end
  if how == "checks" then plan.checks = plan.kept end
  local with_check = plan.checks or how and how ~= "ends" and plan.kept or nil
  if with_check and with_check.heading then
    with_check.check = read_check(request, entry, with_check.heading)
    local problem = with_check.check and with_check.check.problem
    if problem then problems[1] = { line = with_check.check.line, title = with_check.title, text = problem } end
    local word = not problem and M.done_word(entry.outline, with_check.heading)
    if word and with_check.check then
      with_check.check.lines_for_agent = check.lines_for_agent(with_check.check, entry.outline, with_check.heading, word)
    end
    if word then with_check.added = added_text((M.names(entry.outline, with_check.heading)), word) end
  end
  local finished_heading = not with_check and (how and current_heading or not current and last_heading) or nil
  local proof = finished_heading and M.reads(finished_heading) == "done" and M.proof(held, step_k.id, finished_heading)
  local can_repeat = proof and proof.what == "passed" and read_check(request, entry, finished_heading)
  if can_repeat and not can_repeat.problem then
    local word = M.done_word(entry.outline, finished_heading)
    can_repeat.lines_for_agent = word and check.lines_for_agent(can_repeat, entry.outline, finished_heading, word)
    plan.repeats = { id = step_k.id, title = step_k.title, heading = finished_heading, check = can_repeat }
  end
  local gone = {}
  for _, each in ipairs(held and held.finished_order or {}) do
    if not M.heading(entry.outline, each.id) then
      plan.finished[#plan.finished + 1] = each
      plan.lines[#plan.lines + 1] = { title = each.title, text = "finished, its ID is not in this file any more" }
      gone[each.id] = plan.lines[#plan.lines]
    end
  end
  local by_id, is_open = {}, {}
  if how and not current_heading then
    plan.lines[#plan.lines + 1] = { title = current.title, text = words }
    by_id[current.id] = plan.lines[#plan.lines]
  end
  if how and how ~= "ends" then is_open[current.id] = true end
  local seen = {}
  for _, heading in ipairs(headings) do
    local id = M.id_of(entry.outline, heading)
    problems[#problems + 1] = not seen[id] and twice(given.outline, id) or nil
    seen[id] = true
  end
  tell_problems(problems, line_now)
  local is_in, is_told = {}, false
  plan.order, plan.places = depends.order(entry.outline, headings, how and current_heading or nil), {}
  for _, heading in ipairs(plan.order) do
    is_in[heading] = true
    local id, line = M.id_of(entry.outline, heading), { title = M.title(heading) }
    plan.lines[#plan.lines + 1] = line
    by_id[id], plan.places[id] = line, #plan.lines
    if how and heading == current_heading then
      line.text = words or words_of_finished(heading)
    elseif heading.done then
      line.text = heading == last_heading and last_words or words_of_finished(heading)
      plan.finished[#plan.finished + 1] = { id = id, title = line.title }
      if property(entry.outline, heading, "AGENT") and not (held and held.leaving and held.leaving.id == id) then
        local is_unproved = M.has_check(entry.outline, heading) and not M.proof(held, id, heading)
        problems[#problems + 1] = { line = heading.row + 1, title = line.title, text = (is_unproved and UNPROVED or
          "it is done and still has an agent. %s takes it back"):format(M.key("agent_release")) }
      end
    else
      local step, problem, problem_line = make_step(entry, heading, given, around, request)
      local other = related(plan.steps, step)
      problem = problem or other and RELATED:format(quoted(other.title)) or nil
      local code = step.view and step.view.refusal_code
      if code and not is_told then
        is_told, problems[#problems + 1] = true, { line = 0, text = problem, code = code }
      end
      if problem and not code then
        problems[#problems + 1] = { line = problem_line or heading.row + 1, title = line.title, text = problem }
      end
      plan.steps[#plan.steps + 1] = step
      step.number, step.is_allowed = #plan.steps, step.has_user and #plan.steps == 1 and (not how or how == "ends") and not checks_first
      line.number = step.number
      is_open[id] = true
      local is_now = step.number == 1 and (not how or how == "ends") and not checks_first
      line.text = is_now and "starts now" or step.has_user and "the plan pauses before it for another yes" or nil
    end
  end
  tell_problems(problems, line_now)
  plan.others = not_in(entry.outline, is_in)
  add_unproved(plan, held, headings, vim.tbl_extend("keep", by_id, gone), is_open)
  if #plan.steps == 0 and not goes_on then
    refuse("every heading of this plan is finished" .. (#plan.checked > 0 and (". If a check passed, the logbook of its step says so. "
      .. "To check a step again, press %s at the block, or set the step to TODO and press %s"):format(
        M.key("run_block"), M.key("agent_plan")) or ""))
  end
  plan.rows = rows_of(plan)
  plan.does = first_line(plan)
  local function signature_of(holder) return holder and holder.check and holder.check.signature or false end
  plan.print = { plan.does, plan.rows, vim.tbl_map(function(step) return { step.id, step.view.message, step.copy } end, plan.steps),
    { signature_of(plan.checks or plan.kept), signature_of(plan.repeats), vim.tbl_map(signature_of, plan.steps) } }
  return plan
end

function M.compose(request, armed) return compose(request, armed) end

return M
