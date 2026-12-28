local approval = require("straps-org.approval")
local address = require("straps-org.address")
local classifier = require("straps-org.classifier")
local date = require("straps-org.date")
local edit = require("straps-org.edit")
local index = require("straps-org.index")
local links = require("straps-org.links")
local logbook = require("straps-org.logbook")
local messages = require("straps-org.messages")
local notifier = require("straps-org.notifier")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local results = require("straps-org.results")
local schedule = require("straps-org.schedule")
local sessions = require("straps-org.sessions")

local M = {}
local uv = vim.uv

M.LOOK, M.START, M.LEAVE = 5000, 60000, 30000
M.WORK, M.WAIT, M.PROMPT, M.END, M.UNSAVED = 60 * 60, 2 * 60 * 60, 60, 5 * 60, 60
M.IN_A_ROW, M.IN_TOTAL, M.LONGEST_GAP, M.NOTE_EVERY = 6, 20, 60, 60
function M.elapsed() return uv.hrtime() / 1e9 end

local FILE_TOOLS = { write_file = true, edit_file = true, patch_file = true }
local GUARD = "^blocked by hook%.guard%.straps_org: "
local FRONT = { "^blocked by hook%.confirm: ", "^blocked by hook%.guard%.classifier: ", "^user denied: ", "^classifier: " }
local REFUSED = { "^the user is away, so this call's permission prompt was declined", "^the heading allows .* only, and ",
  "^the limits of this heading do not allow ", "^Lua can change the limits of this heading",
  "^a session with limits cannot change the files of sessions, ", "^Not done: the user did not allow a change of " }
local UNANSWERED = { "^the user is away and cannot answer", "^user dismissed the " }

local pending, on_quiet = 0, nil

local function matches(text, patterns) return vim.iter(patterns):any(function(pattern) return text:find(pattern) ~= nil end) end

function M.kind_of(text, is_error)
  local rest, was_refused = text:gsub(GUARD, ""), false
  for _, front in ipairs(FRONT) do
    local shorter = rest:gsub(front, "")
    was_refused, rest = was_refused or shorter ~= rest, shorter
  end
  if matches(rest, UNANSWERED) then return "unanswered" end
  return is_error and (was_refused or matches(rest, REFUSED)) and "refused" or nil
end

local function told()
  pending = pending - 1
  if pending > 0 or not on_quiet then return end
  local use = on_quiet
  on_quiet = nil
  use()
end

function M.when_told(use)
  if pending == 0 then return use() end
  on_quiet = use
end

local function notify(title, text)
  pending = pending + 1
  local ok = pcall(notifier.send, title, text, require("straps-org.timer").NOTIFY, vim.schedule_wrap(told))
  if not ok then told() end
end

local function title_of(task) return links.plain(address.title(task.heading)) end

function M.tell(each, reason, text, result)
  if not schedule.is_first_time(each, reason) then return end
  results.add({ id = each.task.id, path = each.task.path, title = title_of(each.task), result = result or "not started", texts = { text } })
  notify("Org: " .. title_of(each.task), text)
end

function M.end_changed()
  for _, each in ipairs(schedule.end_changed()) do M.tell(each, "changed", schedule.end_text(each.reason)) end
end

local function time_at(epoch)
  local now = os.date("*t", epoch)
  return { year = now.year, month = now.month, day = now.day, hour = now.hour, minute = now.min }
end

local function repair_one(each)
  local state, path = each.state, each.task.path
  local unsaved = schedule.unsaved_elsewhere(path)
  if unsaved then return nil, unsaved end
  local entry = index.fresh(path)
  local found = entry and address.ids(entry.outline)[each.task.id] or {}
  local heading = #found == 1 and found[1]
  if not heading then return nil, "its heading was not found" end
  local agent = schedule.property(entry.outline, heading, "AGENT")
  if not agent then return "The heading has no agent any more, so nothing was repaired" end
  if agent ~= state.agent then return nil, "the heading has another agent" end
  local clocks, at = logbook.open_clocks(entry.outline, parse.section(entry.outline, heading)), { id = each.task.id }
  if type(state.clock) ~= "table" or #clocks > 1 or clocks[1] and not logbook.same_start(clocks[1], state.clock) then
    return nil, "the clock of the heading is another one now"
  end
  local stop, revisions = time_at(math.max(tonumber(state.last) or 0, date.epoch(state.clock))), address.revisions(entry.outline, heading)
  local result
  local operations = { { op = "set", at = at, revisions = revisions,
    properties = { { name = "AGENT", value = false }, { name = "AGENT_LAST", value = state.agent } } } }
  if clocks[1] then table.insert(operations, 1, { op = "clock_out", at = at, revisions = revisions, start = state.clock, time = stop }) end
  edit.apply({ actor = { kind = "user" }, origin = "agenda", file = path, operations = operations,
    permit = function(asked, _, done) done(paths.resolve(asked) == paths.resolve(path)) end }, function(given) result = given end)
  if not (result and result.ok) then return nil, result and (result.message or result.reason) or "the file could not be written" end
  return clocks[1] and ("Its clock was closed at %s, and the heading was given back"):format(date.format(stop))
    or "The heading was given back"
end

function M.repair()
  local release = schedule.key("agent_release") .. " at the heading takes it back"
  for _, each in ipairs(schedule.killed()) do
    if each.was_started then
      local done, problem = repair_one(each)
      schedule.note_repair(each, "the run was ended from outside")
      M.tell(each, "killed", "The run was ended before it was finished. "
        .. (done or ("Nothing was repaired, because %s. %s"):format(problem, release)),
        "stopped")
    else
      M.tell(each, "killed", "The run was ended while it began, so nothing was repaired. "
        .. "If the heading has an agent, " .. release, "stopped")
    end
  end
end

local function allowed_tools(limits)
  local out = { "org_update" }
  for word, kind in vim.spairs(limits.tools) do
    out[#out + 1] = kind == true and "cap:" .. word or FILE_TOOLS[word] and "editfiles:*" or word
  end
  return out
end

local function new_run(each, texts)
  return { each = each, texts = texts, known = {}, seen = {}, in_a_row = {}, refused = 0, unanswered = 0, worked = 0, waited = 0,
    open = 0, most = 0,
    is_away = not sessions.has_phone() }
end

local function set_away(run, session)
  run.is_away = true
  classifier.set_away(session, true)
end

local function begin_session(run, view)
  return function(session)
    local unfit = classifier.unfit() or sessions.missing_key(session)
    if unfit then return unfit end
    sessions.allow(session, allowed_tools(view.limits))
    classifier.set_away(session, run.is_away)
    run.known[session] = true
  end
end

local function count_results(run)
  for session in pairs(run.known) do
    run.seen[session] = run.seen[session] or {}
    for _, result in ipairs(sessions.results(session)) do
      if not run.seen[session][result.id] then
        run.seen[session][result.id] = true
        local kind = M.kind_of(result.text, result.is_error)
        if kind then run[kind] = run[kind] + 1 end
        run.in_a_row[session] = kind and (run.in_a_row[session] or 0) + 1 or 0
        run.most = math.max(run.most, run.in_a_row[session])
      end
    end
  end
end

local function stop_of_classifier(run)
  return vim.iter(pairs(run.known)):any(classifier.has_stopped) and "the classifier stopped it after too many refused calls" or nil
end

local function too_many_refusals(run)
  if run.most >= M.IN_A_ROW then return ("%d calls in a row were refused or not answered"):format(run.most) end
  local total = run.refused + run.unanswered
  if total >= M.IN_TOTAL then return ("%d calls were refused or not answered"):format(total) end
end

local function reason_to_stop(run)
  local reason = too_many_refusals(run)
  if reason then return reason end
  if run.worked >= M.WORK then return ("it reached the limit of %d minutes of work"):format(M.WORK / 60) end
  if run.open >= M.PROMPT then return "a question stayed open, and nobody can answer it" end
end

local function on_ending(run)
  return function(work, ended)
    pcall(count_results, run)
    if work.cause then return end
    local reason = stop_of_classifier(run) or ended ~= "ok" and too_many_refusals(run)
    if reason then work.cause, work.cause_text = "limit", reason end
  end
end

local function change_folder(directory)
  local stat = uv.fs_stat(directory)
  if not stat or stat.type ~= "directory" then return nil, ("its folder %s is not there"):format(directory) end
  local ok, problem = pcall(vim.cmd.cd, { args = { directory }, magic = { file = false } })
  if not ok then return nil, ("its folder %s cannot be opened: %s"):format(directory, tostring(problem)) end
  return true
end

local function error_text(problem)
  local text = type(problem) == "table" and tostring(problem.message or problem[1]) or tostring(problem)
  return text:match("[^\n]+") or text
end

local function look_at(each)
  local task = each.task
  if each.stage == "twice" then return "twice", "Its ID is at two places, so it cannot start" end
  if each.stage == "held" then return "held", "An agent that is not at work holds the heading, so it cannot start" end
  local unsaved = schedule.unsaved_elsewhere(task.path)
  if unsaved then
    local is_long = schedule.now() - each.latest >= M.UNSAVED
    return "unsaved", is_long and "It waits, because " .. unsaved or nil
  end
  local unfit = classifier.unfit()
  if unfit then return "classifier", "It cannot run unattended, because " .. unfit end
  local known = approval.of(task.id)
  if not known then return "approval" end
  local there, problem = change_folder(known.directory)
  if not there then return "folder", "It cannot start, because " .. problem end
  local project = approval.untrusted(known.directory)
  if project then return "trust", ("It cannot start, because you did not trust %s in its present form"):format(project) end
end

local function view_of(each, run)
  local agents = require("straps-org.agents")
  local target = agents.steps.target(each.task.path, address.of(each.task.outline, each.task.heading))
  target.is_alone = true
  local view = agents.steps.inspect(target)
  view.on_session, view.on_ending = begin_session(run, view), on_ending(run)
  return view
end

local function begin(each, texts)
  local reason, text = look_at(each)
  if reason then
    if text then M.tell(each, reason, text) end
    return nil
  end
  local function end_approval(difference)
    schedule.end_approval({ key = each.task.key, title = address.title(each.task.heading) }, difference)
    M.tell(each, "changed", schedule.end_text(difference))
  end
  local difference = approval.project_difference(each.task.id)
  if difference then return end_approval(difference) end
  local is_loaded, has_project = approval.load_definitions()
  local is_end = not is_loaded or has_project
  local function refuse(why, words)
    if is_end then schedule.note_failed_start({ key = each.task.key, occurrence = each.latest }) end
    M.tell(each, why, words)
    return nil, is_end
  end
  if not is_loaded then return refuse("project", "It cannot start, because " .. has_project) end
  local run = new_run(each, texts)
  local ok, view = pcall(view_of, each, run)
  if not ok then return refuse("refused", "It cannot start: " .. error_text(view)) end
  local about = view.scheduled
  if not about or not about.is_due or not about.is_approved then return nil, is_end end
  difference = approval.difference(view)
  if difference then return end_approval(difference), is_end end
  if view.refused then return refuse("refused", "It cannot start, because " .. view.refused) end
  run.about = about
  local ran, work, problem, _, claim = pcall(require("straps-org.agents").steps.start_claimed, view)
  if not ran then
    M.tell(each, "failed", "Its start failed: " .. error_text(work))
    return nil, true
  end
  if claim == "elsewhere" then return nil, is_end end
  if claim == "unwritten" then return refuse("claim", "It cannot start: " .. problem) end
  if not work then
    if schedule.unsaved_elsewhere(each.task.path) then return nil, true end
    schedule.note_failed_start(about)
    M.tell(each, "start", "It did not start: " .. (problem or "the heading changed while it was started"))
    return nil, true
  end
  run.work = work
  return run
end

local function outcome_words(run)
  local result = schedule.result(run.about)
  if result == "done" or result == "unmoved" then return "done" end
  if result == "failed" or run.work.outcome == "failed" then return "failed" end
  return run.work.outcome == "stopped" and "stopped" or "ended without DONE"
end

local function finish_run(run, is_written)
  local work = run.work
  if schedule.is_result_open(run.about) then schedule.stopping(run.about, work.was_done and "done" or work.outcome) end
  local usage = work.record.usage
  local note, state = require("straps-org.agents").unwritten(work)
  local texts = vim.list_extend({}, run.texts)
  if state then table.insert(texts, 1, ("The agent wanted to set %s, and this was not written"):format(state)) end
  if work.end_note then table.insert(texts, 1, work.end_note) end
  if not is_written then table.insert(texts, 1, "The end of the run could not be written at the heading, so its agent and its clock "
    .. "can still be there. " .. schedule.key("agent_release") .. " at the heading takes it back") end
  local result = { id = run.about.id, path = run.about.path, title = links.plain(run.about.title), result = outcome_words(run),
    tokens = usage.input + usage.output, refused = run.refused, unanswered = run.unanswered, texts = texts,
    note = note ~= "" and note or nil }
  local is_kept, problem = results.add(result)
  local facts = results.facts(result)
  notify("Org: " .. result.title, table.concat(vim.list_extend({ result.result .. (facts ~= "" and ", " .. facts or "") }, texts), "\n"))
  run.is_finished = true
  if not is_kept then error(problem, 0) end
end

local function add_time(run, now)
  local passed = now - run.at
  run.at = now
  if passed > M.LONGEST_GAP then passed = 0 end
  local is_waiting = vim.iter(pairs(run.work.active)):any(sessions.is_waiting)
  if is_waiting then run.waited = run.waited + passed else run.worked = run.worked + passed end
  run.open = is_waiting and run.is_away and run.open + passed or 0
end

local function look(run)
  local work, agents, now = run.work, require("straps-org.agents"), M.elapsed()
  local condition = agents.steps.condition(work)
  if not condition.is_open then return "written" end
  if next(work.active) then
    run.ended_at = nil
    add_time(run, now)
    count_results(run)
    if not run.is_away and (not sessions.has_phone() or run.waited >= M.WAIT) then set_away(run, work.session) end
    if schedule.is_stop_wanted(run.about) then
      work.cause = work.cause or "user"
      sessions.stop(work.session)
    end
    local reason = reason_to_stop(run)
    if reason then agents.stop_run(work, reason) end
  else
    run.at, run.ended_at = now, run.ended_at or now
    if now - run.ended_at >= M.END then return "unwritten" end
  end
  if now - (run.noted_at or 0) >= M.NOTE_EVERY then
    run.noted_at = now
    schedule.note_time(run.about, condition.clock)
  end
  agents.steps.retry()
end

local function watch(run, on_end)
  local work, timer = run.work, uv.new_timer()
  run.at = M.elapsed()
  sessions.follow(work.session, { on_start = function(session)
    run.known[session] = true
    run.noted_at = nil
    if work.refused[session] ~= "over" and require("straps-org.agents").steps.condition(work).is_open then return end
    vim.schedule(function() sessions.stop(session) end)
    local text = "A message came to its session when the run had ended, so it was not answered"
    if not run.is_finished then
      run.texts[#run.texts + 1] = text
      return
    end
    local title = links.plain(run.about.title)
    results.add({ id = run.about.id, path = run.about.path, title = title, result = "a message came late", texts = { text } })
    notify("Org: " .. title, text)
  end })
  timer:start(M.LOOK, M.LOOK, vim.schedule_wrap(function()
    if timer:is_closing() then return end
    local ok, state = xpcall(look, debug.traceback, run)
    if ok and not state then return end
    timer:close()
    if not ok then
      run.texts[#run.texts + 1] = "The watch over the run failed: " .. tostring(state)
      sessions.stop(work.session)
    end
    pcall(count_results, run)
    local is_finished, problem = pcall(finish_run, run, state == "written")
    on_end(not is_finished and "the result of the run could not be kept: " .. error_text(problem) or nil)
  end))
end

function M.leave()
  vim.cmd("qall!")
end

function M.run()
  local timer = require("straps-org.timer")
  local result, texts, is_over, is_begun = { problems = {} }, {}, false, false
  local function leave(problem)
    if is_over then return end
    is_over, result.at = true, os.time()
    result.problems[#result.problems + 1] = problem
    timer.keep_run(result)
    M.when_told(function()
      vim.defer_fn(function() M.when_told(M.leave) end, is_begun and sessions.has_phone() and M.LEAVE or 0)
    end)
  end
  local function guarded(run)
    return function(...)
      if is_over then return end
      local ok, problem = pcall(run, ...)
      if not ok then leave(error_text(problem)) end
    end
  end

  vim.ui.input = function(_, done) vim.schedule(function() done(nil) end) end
  vim.ui.select = function(_, _, done) vim.schedule(function() done(nil) end) end
  messages.show = function(text)
    text = text:gsub("^Org: ", "")
    if not vim.list_contains(texts, text) then texts[#texts + 1] = text end
  end
  edit.hold(schedule.unsaved_elsewhere)

  local function take(status)
    if status.failure then return leave("the Org files could not be read: " .. status.failure) end
    M.end_changed()
    for _, each in ipairs(schedule.runs()) do
      local run, is_end = begin(each, texts)
      if run then
        is_begun, result.title = true, links.plain(run.about.title)
        return watch(run, leave)
      end
      if is_end then break end
    end
    leave()
  end

  vim.defer_fn(function() if not is_begun then leave(("no run began within %d seconds"):format(M.START / 1000)) end end, M.START)
  timer.when_ready(guarded, leave, function()
    if not sessions.available() then return leave("Straps is missing or too old, so no scheduled task can start") end
    index.refresh(guarded(take))
  end)
end

return M
