local address = require("straps-org.address")
local agents = require("straps-org.agents")
local check = require("straps-org.check")
local cinch = require("straps-org.cinch")
local config = require("straps-org.config")
local depends = require("straps-org.depends")
local edit = require("straps-org.edit")
local index = require("straps-org.index")
local limits = require("straps-org.limits")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local question = require("straps-org.plan_question")
local sessions = require("straps-org.sessions")

local M = {}
local api, fn = vim.api, vim.fn
local steps = agents.steps

M.PAUSE = 2000
M.LOOK = 1000
M.TELL = 10000
M.KEYS = 150

local WAITS = { unsaved = true, disk_changed = true, not_writable = true, timeout = true }
local IN_SENTENCE = { ["budget used up"] = "used up its budget", stopped = "was stopped", ["taken back"] = "was taken back",
  ["opened again"] = "was opened again", dropped = "is dropped", ["no passed check is known"] = "has CHECK, and no passed check is known" }
local CHANGED = "The headings or a check changed since the question, so nothing was started yet"

local SHORT_CAUSES = { ["the check changed since your yes"] = "it changed", ["you took the heading back"] = "taken back",
  ["the run of the agent failed"] = "run failed", ["the run of the agent was stopped"] = "run stopped",
  ["the run of the agent used up its budget"] = "budget used up", ["the plugin set DONE"] = "DONE by plugin",
  ["somebody else set DONE"] = "DONE by others", ["no passed check is known"] = "no pass known" }
local SHORT_HELD = { ["has not run"] = "not run", ["has not run again"] = "not rerun", ["was stopped"] = "stopped" }
local NO_PROCESS = "no process is free"
local IN_AGENDA = { agent_continue = true, agent_open = true, agent_release = true }

local kit, plan
local look_soon, drop_plan

local function show(text, level) messages.show("Org: " .. text, level) end
local function fits(text) return api.nvim_strwidth("Org: " .. text) <= vim.v.echospace end
local function now() return vim.uv.now() end
local function file_name(path) return fn.fnamemodify(path, ":t") end
local shown_title = question.shown

local function entry_of(given)
  local entry = index.read(given.path)
  if entry then return entry end
  local settings = config.for_lines({})
  return { path = given.path, outline = parse.outline({}, settings), settings = settings, is_gone = true }
end

local function is_below(session, root)
  local seen = {}
  while session and not seen[session] do
    if session == root then return true end
    seen[session] = true
    session = sessions.parent(session)
  end
  return false
end

local function is_own(session)
  return plan.current ~= nil and type(session) == "number"
    and vim.iter(plan.current.sessions):any(function(root) return is_below(session, root) end)
end

local function checked_step() return plan.current or plan.last end

local function stop_check(step)
  local run = step and step.run
  if not run then return end
  step.run = nil
  if check.seconds(run.started) then step.last_run = "stopped" end
  if run.started then check.stop(run.started) end
end

local function forget_check(step)
  stop_check(step)
  step.result, step.cannot, step.is_confirmed = nil, nil, nil
end

local function note_open_state(outline, id, state)
  local rule = state and outline.settings.states[state]
  if rule and not rule.done then plan.opened[id] = state end
end

local function drop_pass(step)
  plan.passed[step.id] = nil
  if plan.proofs[step.id] and plan.proofs[step.id].what == "passed" then plan.proofs[step.id] = nil end
end

local function is_checked(id, outline, heading)
  return heading ~= nil and question.has_check(outline, heading) or vim.iter(plan.checked):any(function(each) return each.id == id end)
end

local function change_state(id, heading, by, outline)
  local current, state, step = plan.current, heading.state or false, checked_step()
  plan.states[id], plan.changed_at = { state = state, by = by }, now()
  if not heading.done then plan.opened[id], plan.passed[id] = heading.state or plan.opened[id], nil end
  local at_work = current and current.id == id and steps.condition(current.work).is_active
  plan.proofs[id] = by == "user" and question.reads(heading) == "done" and not at_work and { state = heading.state, what = "yours" } or nil
  local is_own_end = step and step.result and by == "plugin" and step.result.back == state
  if step and step.id == id and not is_own_end then
    forget_check(step)
    step.accepts_state, step.accepts_release = nil, nil
  end
  if current and current.id == id then
    current.freed = by == "user" and question.reads(heading) == "done" and not steps.condition(current.work).is_active
  end
  local finished = plan.finished[id]
  if finished then
    finished.by = by
    local is_yours = by == "user" and question.reads(heading) == "done"
    if finished.problem and is_yours and not plan.past[id] and is_checked(id, outline, heading) then finished.problem = nil end
  end
  plan.unsaved[id] = nil
end

local function is_quiet() return (plan.is_looking and plan.looked_at or now()) - plan.changed_at >= M.PAUSE end

local headings, known_ids = {}, {}

local function heading_of(session)
  if headings[session] then return headings[session] end
  local top = session
  while sessions.parent(top) do top = sessions.parent(top) end
  known_ids[top] = sessions.heading_id(top) or known_ids[top]
  known_ids[session] = known_ids[top] or known_ids[session]
  return { id = known_ids[session], is_own = top == session }
end

local function remember_running()
  local known = {}
  for _, session in ipairs(vim.tbl_filter(sessions.running, sessions.list())) do known[session] = heading_of(session) end
  headings = known
end

local function family_at_work(id)
  return vim.iter(sessions.list()):any(function(session) return sessions.running(session) and heading_of(session).id == id end)
end

local function on_run_start(session)
  headings[session] = nil
  headings[session] = heading_of(session)
  local step = plan and checked_step()
  if not step or headings[session].id ~= step.id then return end
  drop_pass(step)
  forget_check(step)
  look_soon()
end

local function on_run_end(session, reason)
  local heading, step = heading_of(session), plan and checked_step()
  headings[session] = nil
  if not step or heading.id ~= step.id then return end
  if heading.is_own then step.last_end = reason end
  look_soon()
end

local function proof_of(id, heading)
  local known = plan.states[id]
  return question.proof(plan, id, heading and { state = known and known.state or not known and heading.state or nil })
end

local function forget_checks_behind()
  local places = plan.places
  local place = places[plan.current.id]
  local function pass(id) if not places[id] or places[id] < place then plan.past[id] = true end end
  for id in pairs(plan.states) do pass(id) end
  for _, each in ipairs(plan.checked) do pass(each.id) end
  stop_check(plan.last)
  plan.last = nil
end

local function first_unproved(outline)
  local is_ahead = {}
  for _, step in ipairs(plan.rest) do is_ahead[step.id] = true end
  local all = vim.list_slice(plan.checked)
  for id, title in pairs(plan.titles) do
    local heading = question.heading(outline, id)
    if heading and question.has_check(outline, heading) then all[#all + 1] = { id = id, title = title } end
  end
  for _, each in ipairs(all) do
    if not is_ahead[each.id] and not plan.past[each.id] and not proof_of(each.id, question.heading(outline, each.id)) then return each end
  end
end

local function is_unsaved(entry)
  return entry ~= nil and entry.buf ~= nil and api.nvim_buf_is_valid(entry.buf) and vim.bo[entry.buf].modified
end

local function reads(outline, id, heading)
  local known = plan.states[id].state
  if (heading.state or false) == known then return question.reads(heading), heading.state end
  return question.reads_as(outline, known), known
end

local function states_in(outline)
  local out = {}
  for id in pairs(plan.states) do
    local heading = question.heading(outline, id)
    if heading then out[id] = heading.state or false end
  end
  return out
end

local function keep_changes(outline, before, by)
  for id, state in pairs(states_in(outline)) do
    if before[id] ~= nil and before[id] ~= state then plan.unsaved[id] = { state = state, by = by } end
  end
end

local function changed_by(id, state, by)
  local kept = plan.unsaved[id]
  if kept and kept.state == state then return kept.by end
  if by ~= "user" then return by end
  for session, before in pairs(plan.tools) do
    if sessions.running(session) and before[id] ~= nil and before[id] ~= state then
      by = is_own(session) and by ~= "agent" and "own" or "agent"
    end
  end
  return by
end

local function learn_states(by, given)
  local entry = given or entry_of(plan)
  if entry.is_gone or is_unsaved(entry) then return end
  for id, known in pairs(plan.states) do
    local heading = question.heading(entry.outline, id)
    local state = heading and heading.state or false
    if heading and state ~= known.state then
      change_state(id, heading, changed_by(id, state, by), entry.outline)
    elseif heading then
      plan.unsaved[id] = nil
    end
  end
end

local function take_save()
  local by = plan.was_saved and "user" or "program"
  plan.was_saved = nil
  return by
end

local function has_only_own_tools()
  return vim.iter(pairs(plan.tools)):all(function(session) return is_own(session) or not sessions.running(session) end)
end

local function around_tool(session, operation)
  if not plan or not session then return end
  if operation ~= "after" then
    learn_states(take_save())
    if sessions.path(session) then plan.tools[session] = states_in(entry_of(plan).outline) end
    return
  end
  local by = is_own(session) and has_only_own_tools() and "own" or "agent"
  if plan.tools[session] then keep_changes(entry_of(plan).outline, plan.tools[session], by) end
  plan.tools[session] = nil
  learn_states(plan.was_saved and take_save() or by)
  look_soon()
end

local function has_agent(outline, heading) return parse.property(parse.properties(outline, heading), "AGENT") ~= nil end

local function difference(entry, step, around)
  local outline = entry.outline
  local heading, count = question.heading(outline, step.id)
  if not heading then return count > 1 and "twice" or "gone" end
  local copy, was = question.copy(around, entry, heading, step.copy), step.copy
  local function without_finished(names) return vim.tbl_filter(function(id) return not plan.finished[id] end, names) end
  local what = question.what_changed(was, copy)
  if not what and not vim.deep_equal(without_finished(copy.names), without_finished(was.names)) then what = "what DEPENDS names" end
  if what then return "changed", what end
end

local function compare(entry)
  local outline = entry.outline
  local headings, around = {}, question.around(plan.path, plan.directory)
  for _, step in ipairs(plan.rest) do
    step.difference, step.what = difference(entry, step, around)
    headings[#headings + 1] = question.heading(outline, step.id)
  end
  if #headings < #plan.rest then return end
  local order = depends.order(outline, headings)
  for position, step in ipairs(plan.rest) do
    if not order or question.id_of(outline, order[position]) ~= step.id and not step.difference then
      step.difference, step.what = "changed", "the order of the steps"
    end
  end
end

local function check_finished(outline)
  for id, each in pairs(plan.finished) do
    local heading = question.heading(outline, id)
    if heading and each.by and is_quiet() then
      local now_reads, word = reads(outline, id, heading)
      if now_reads == "open" then each.problem = "opened again"
      elseif now_reads == "dropped" then each.problem = "dropped"
      elseif now_reads == "other" then each.problem = "set to " .. word
      elseif each.by ~= "user" then each.problem = "DONE, not set by you" end
      each.by = nil
    end
  end
end

local function note_foreign_agents(outline)
  local function look_at(id, each)
    local heading = question.heading(outline, id)
    each.has_agent = heading ~= nil and has_agent(outline, heading) and not (plan.leaving and plan.leaving.id == id)
    each.had_agent = each.had_agent or each.has_agent
  end
  for id, each in pairs(plan.finished) do look_at(id, each) end
  for _, step in ipairs(plan.rest) do look_at(step.id, step) end
end

local AGAIN = { "agent_plan", "shows the rest" }

local function changed_step(what) return { what = what, mark = "changed", also = "undo the change", is_difference = true } end

local function pause(id, word, help, more)
  local out = { id = id, word = word, key = help and help[1], help = help and help[2] }
  return vim.tbl_extend("force", out, more or {})
end

local function answer_key(work)
  local session = work.record.session
  if sessions.path(session) and sessions.may_run(session) then return { "agent_open", "opens the session" } end
  return { "agent_continue", "tries again" }
end

local function reason_of_end(outline)
  local current = plan.current
  local state, heading, count = steps.condition(current.work), question.heading(outline, current.id)
  if state.is_active then return nil end
  if count > 1 then return pause(current.id, "twice", AGAIN, { twice = current.title, is_difference = true }) end
  if not heading then return not current.freed and pause(current.id, "gone", AGAIN, { gone = current.title }) or nil end
  if current.freed then return nil end
  local by, now_reads, word = plan.states[current.id].by, reads(outline, current.id, heading)
  local is_done = now_reads == "done"
  if now_reads == "dropped" then return pause(current.id, "dropped", AGAIN, { also = "set it to DONE" }) end
  if now_reads == "other" then return pause(current.id, "set to " .. word, AGAIN, { also = "set it to DONE" }) end
  if not is_done and current.repeated then
    return pause(current.id, "repeats, so it cannot be DONE", nil, { tail = "remove the repeater, then set DONE" })
  end
  if not is_done and (not state.is_open or state.is_leaving) then
    return pause(current.id, "taken back", { "agent_plan", "starts it again" }, { also = "set it to DONE" })
  end
  if state.outcome ~= "finished" or state.stopped then
    local how = state.stopped == "budget" and "budget used up" or state.outcome == "failed" and "failed" or "stopped"
    if is_done then return pause(current.id, how, AGAIN, { after = ", so this DONE does not count" }) end
    return pause(current.id, how, { "agent_continue", "tries again" }, { also = "set it to DONE" })
  end
  if not is_done then return pause(current.id, "ended without DONE", answer_key(current.work), { also = "set it to DONE" }) end
  if by == "plugin" then return pause(current.id, "ended without DONE", AGAIN, { after = ", this state is from the plugin" }) end
  if by ~= "own" and by ~= "user" then return pause(current.id, "DONE, not set by you or its agent", AGAIN) end
end

local function reason_of_others(outline)
  local function agent_of(id, each)
    if not each.had_agent then return nil end
    if each.has_agent then return pause(id, "has an agent outside the plan", { "agent_release", "takes it back" }, { mark = "agent" }) end
    return pause(id, "had an agent outside the plan", AGAIN, { mark = "agent" })
  end
  for _, each in ipairs(plan.finished_order) do
    local found = agent_of(each.id, each)
    if found then return found end
  end
  for _, step in ipairs(plan.rest) do
    local found = agent_of(step.id, step)
    if found then return found end
  end
  for _, each in ipairs(plan.finished_order) do
    if select(2, question.heading(outline, each.id)) > 1 then
      return pause(each.id, "twice", AGAIN, { twice = each.title, is_difference = true })
    end
  end
  for _, each in ipairs(plan.finished_order) do if each.problem then return pause(each.id, each.problem, AGAIN) end end
  for _, step in ipairs(plan.rest) do
    if step.difference == "changed" then return pause(step.id, "changed since your yes", AGAIN, changed_step(step.what)) end
  end
  for _, step in ipairs(plan.rest) do
    if step.difference then
      local last = plan.current or plan.finished_order[#plan.finished_order]
      return pause(last and last.id, step.difference, AGAIN, { [step.difference] = step.title, is_difference = true })
    end
  end
  local first = plan.rest[1]
  if not first then return nil end
  if first.refused then return pause(first.id, first.refused, AGAIN, { is_refused = true }) end
  if not first.has_user or first.is_allowed then return nil end
  return pause(first.id, "waits for your yes", { "agent_plan", "asks for it" }, { is_user = true })
end

local function is_normal()
  local mode = api.nvim_get_mode().mode
  local is_free = mode:find("^n") and not mode:find("^no") and not mode:find("^ni") or mode:find("^t")
  return is_free and fn.reg_recording() == "" and fn.reg_executing() == "" and fn.getcmdwintype() == ""
end

local function folder_name(path) return fn.fnamemodify(path, ":~") end

local function title_of(id)
  for _, each in ipairs(vim.list_extend({ plan.current }, plan.finished_order)) do if each.id == id then return each.title end end
  for _, step in ipairs(plan.rest) do if step.id == id then return step.title end end
end

local function other_at_work(own)
  for _, work in ipairs(plan.works) do
    for _, session in ipairs(work.session ~= own and sessions.list() or {}) do
      if sessions.running(session) and is_below(session, work.session) then return title_of(work.record.id) or work.title end
    end
  end
end

local function cause_of_saving(entry, title)
  if is_unsaved(entry) then return "save the file first" end
  return is_normal() and ("the result of %s is being saved"):format(shown_title(title)) or "when you are in Normal mode"
end

local function cause_of_wait(entry)
  if plan.leaving then return cause_of_saving(entry, plan.leaving.title) end
  if not is_quiet() then return "" end
  local other = other_at_work()
  if other then return ("the session of %s is working"):format(shown_title(other)) end
  if not is_normal() then return "when you are in Normal mode" end
  if steps.is_asking() then return "after the open question" end
  if fn.getcwd(-1, -1) ~= plan.directory then return "when you are in " .. folder_name(plan.directory) end
  if fn.getcwd() ~= plan.window_directory then return "when you are in " .. folder_name(plan.window_directory) end
  local status = index.status()
  if not status.complete then
    if not status.loading then index.refresh() end
    return "the Org files are being read"
  end
end

local function cause_of_check(step, entry)
  local other = family_at_work(step.id) and step.title or other_at_work()
  if other then return { why = ("the session of %s is working"):format(shown_title(other)), short = "a session works" } end
  if step.work and step.work.record.is_busy then
    if not is_normal() then return { why = "go to Normal mode first" } end
    return { why = cause_of_saving(entry, step.title), short = not is_unsaved(entry) and "the result is being saved" or nil }
  end
  if not is_quiet() or edit.text_is_locked() then return { why = "" } end
  if check.is_blocked(plan.path) then return { why = "a block of this file runs" } end
end

local function file_mark(path)
  local stat, buf = vim.uv.fs_stat(path) or {}, fn.bufnr(path)
  local is_loaded = buf > 0 and api.nvim_buf_is_loaded(buf)
  return vim.inspect({ stat.ctime, stat.mtime, stat.size, stat.mode, is_loaded and { vim.b[buf].changedtick, vim.bo[buf].modified,
    vim.bo[buf].readonly, vim.bo[buf].modifiable } })
end

local function write_end(step, note, back, state)
  local result
  edit.apply({ actor = { kind = "user" }, origin = "agenda", bookkeeping = true, file = plan.path, operations = function(outline)
    local heading, at = question.heading(outline, step.id), { id = step.id }
    if not heading then return nil, "the heading is not in the file" end
    local out = { { op = "note", at = at, text = note } }
    if back and (heading.state or false) == state then out[2] = { op = "set", at = at, state = back, keep_clocks = true } end
    return out
  end }, function(each) result = each end)
  return result or { ok = false, message = "no answer" }
end

local function open_word(outline, id)
  local word = config.options().agents.states.failed
  local rule = word ~= "" and outline.settings.states[word]
  if rule and not rule.done then return word end
  if plan.opened[id] then return plan.opened[id] end
  for _, sequence in ipairs(outline.settings.sequences) do
    for _, state in ipairs(sequence) do if not state.done then return state.name end end
  end
end

local function write_result(step)
  local result, own = step.result, plan
  local written = write_end(step, result.note, result.back, result.state)
  if plan ~= own then return end
  result.is_written = written.ok
  if written.ok then
    if written.message then show(written.message) end
    return
  end
  local reason = steps.one_line(written.message or written.reason or "unknown"):sub(1, 200)
  result.is_locked = reason:find("E565", 1, true) ~= nil or edit.text_is_locked()
  result.problem, result.seen = reason, file_mark(plan.path)
  result.refusal = result.is_locked and ("its check %s, this is being saved"):format(result.words)
    or ("its check %s. Repair the file first: %s"):format(result.words, reason)
end

local function take_end(step, ended, state)
  local name = step.check.name
  if ended.kind == "error" then error(ended.problem, 0) end
  if ended.kind == "refused" then
    step.cannot = steps.one_line(ended.problem):sub(1, 200)
    return
  end
  step.last_run = "ended"
  if ended.kind == "exit" and ended.exit == 0 then
    plan.proofs[step.id], plan.passed[step.id] = { state = state or nil, what = "passed" }, true
    local written = write_end(step, ("The check %s passed in %d s"):format(name, ended.seconds))
    local problem = not written.ok and (written.message or written.reason) or written.message
    if problem then
      show(("the check of %s passed. %s%s"):format(question.quoted(step.title), written.ok and "" or "Its note is missing: ", problem))
    end
    return
  end
  local words, more, least = check.words_of_end(ended, step.check)
  step.result = { words = words, state = state, name = name, back = open_word(entry_of(plan).outline, step.id),
    note = ("The check %s %s%s"):format(name, words, more or ""), report = check.report(ended, step.check),
    sentence = words .. (more and ("%s. %s shows its output"):format(more, question.key("run_output")) or ", and its output is dropped"),
    short_sentence = words .. (more or ""), least_sentence = least }
  write_result(step)
end

local function end_with_error(own, problem)
  if plan == own then drop_plan() end
  show("the plan ended, because of an error in straps-org: " .. problem, vim.log.levels.ERROR)
end

local function start_check(step)
  local own, run = plan, { state = plan.states[step.id].state }
  step.run = run
  run.started = check.start(step.check, function(ended)
    if plan ~= own or step.run ~= run then return end
    step.run = nil
    local ran, problem = xpcall(take_end, debug.traceback, step, ended, run.state)
    if not ran then return end_with_error(own, problem) end
    look_soon()
  end)
end

local function is_check_changed(step, entry, heading, is_fresh)
  if not step.check and not question.has_check(entry.outline, heading) then return false end
  local known, began = step.compared, now()
  if not is_fresh and known and known.outline == entry.outline and began < known.ends then return known.is_changed end
  local is_changed = not check.is_same(step.check, entry, heading)
  step.compared = { outline = entry.outline, is_changed = is_changed, ends = now() + math.max(M.LOOK, 20 * (now() - began)) }
  return is_changed
end

local function reason_of_changed_check(entry, step)
  local heading = question.heading(entry.outline, step.id)
  if not heading or not is_check_changed(step, entry, heading, true) then return nil end
  return pause(step.id, "the check changed since your yes", AGAIN, { is_difference = true, sentence = "changed since your yes",
    least_sentence = "changed" })
end

local function is_taken_back(step)
  local state = step.work and steps.condition(step.work)
  return not state or not state.is_open or state.is_leaving
end

local function is_taken_back_later(step) return step.work ~= nil and not step.accepts_release and is_taken_back(step) end

local function why_held_back(step, entry, heading)
  if is_check_changed(step, entry, heading) then return "the check changed since your yes", "it changed since your yes" end
  if step.cannot then return "it cannot run: " .. step.cannot end
  if not step.is_confirmed then
    local state = step.work and steps.condition(step.work) or {}
    if state.stopped == "budget" then return "the run of the agent used up its budget" end
    if state.stopped or state.outcome == "stopped" or step.last_end == "cancelled" then return "the run of the agent was stopped" end
    if state.outcome == "failed" or (step.last_end or "ok") ~= "ok" then return "the run of the agent failed" end
  end
  if step.accepts_state then return is_taken_back_later(step) and "you took the heading back" or nil end
  local by = plan.states[step.id].by
  if by == "plugin" then return "the plugin set DONE" end
  if not by then return "no passed check is known" end
  if by ~= "own" and by ~= "user" then return "somebody else set DONE" end
  if is_taken_back_later(step) then return "you took the heading back" end
end

local WITHOUT_CHECK = ". To go on without it, set the heading to TODO and then to DONE, and save after each word that you type"

local function pause_held_back(step, outline, heading, why, long_why)
  local has_check = question.has_check(outline, heading)
  local help = has_check and { "agent_plan", "runs it" } or AGAIN
  local words = question.held_words(step)
  local unchecked = SHORT_CAUSES[why] or why:find("^it cannot run") and "it cannot run" or why
  return pause(step.id, ("its check %s, because %s"):format(words, why), help, { is_difference = long_why ~= nil,
    short = "its check " .. words, sentence = ("%s, because %s"):format(words, long_why or why), unchecked = unchecked,
    least = SHORT_HELD[words],
    long_help = has_check and "shows it and runs it after your yes" or nil,
    after_message = has_check and WITHOUT_CHECK or nil })
end

local function with_unsaved_done(entry, step, reason)
  local heading = reason and reason.also == "set it to DONE" and question.heading(entry.outline, step.id)
  if heading and question.reads(heading) == "done" and is_unsaved(entry) then
    reason.mark, reason.key, reason.help = { reason.word, reason.key }, nil, nil
    reason.tail = "save the file, then this DONE counts"
  end
  return reason
end

local function reason_of_current(entry) return with_unsaved_done(entry, plan.current, reason_of_end(entry.outline)) end

local function look_at_result(step, entry)
  local result = step.result
  if not result.is_written and (result.is_locked or file_mark(plan.path) ~= result.seen) then
    write_result(step)
    if step.result ~= result then return nil, { why = "" } end
  end
  if not result.is_written then
    if result.is_locked then return nil, { text = result.refusal } end
    return pause(step.id, ("its check %s. Repair the file first"):format(result.words), nil, { tail = result.problem, is_difference = true,
      is_blocked = true, sentence = ("%s, and this cannot be written: %s"):format(result.short_sentence, result.problem) })
  end
  local help = is_taken_back(step) and { "agent_plan", "starts it again" } or { "agent_continue", "tries again" }
  return with_unsaved_done(entry, step, pause(step.id, "its check " .. result.words, help, { also = "set it to DONE",
    sentence = result.sentence, least_sentence = result.least_sentence }))
end

local function look_at_check(step, entry)
  local outline = entry.outline
  local heading = question.heading(outline, step.id)
  if not heading then return stop_check(step) end
  if step.result then return look_at_result(step, entry) end
  if not step.check and not question.has_check(outline, heading) then return nil end
  if reads(outline, step.id, heading) ~= "done" then return stop_check(step) end
  local state, known = step.work and steps.condition(step.work), plan.states[step.id]
  if state and known.by == "user" and state.outcome == "finished" and not state.stopped and (step.last_end or "ok") == "ok" then
    plan.proofs[step.id] = plan.proofs[step.id] or { state = known.state or nil, what = "yours" }
  end
  if proof_of(step.id, heading) then
    stop_check(step)
    if plan.current == step then step.freed = true end
    return nil
  end
  if step.run and not is_taken_back_later(step) then
    step.is_held_back = false
    return nil, { why = "" }
  end
  local why, long_why = "you took the heading back", nil
  if not step.run then why, long_why = why_held_back(step, entry, heading) end
  local cause = not why and not step.run and cause_of_check(step, entry) or nil
  if not why and not step.run and not cause and is_check_changed(step, entry, heading, true) then
    why, long_why = why_held_back(step, entry, heading)
  end
  step.is_held_back = why ~= nil
  if why then
    stop_check(step)
    return pause_held_back(step, outline, heading, why, long_why)
  end
  if not step.run and not cause then start_check(step) end
  return nil, cause or { why = "" }
end

local function tokens_and_time()
  local tokens = 0
  for _, work in ipairs(plan.works) do
    local usage, before = work.record.usage, work.record.before
    tokens = tokens + usage.input + usage.output - before.input - before.output
  end
  return tokens, os.time() - plan.began
end

local function show_again(ids)
  for id in pairs(ids) do
    api.nvim_exec_autocmds("User", { pattern = "StrapsOrgAgent", modeline = false, data = { id = id, is_plan = true } })
  end
end

local function set_shown(shown)
  local changed = {}
  for id, each in pairs(shown) do if not vim.deep_equal(each, plan.shown[id]) then changed[id] = true end end
  for id in pairs(plan.shown) do if not shown[id] then changed[id] = true end end
  plan.shown = shown
  show_again(changed)
end

function drop_plan()
  local shown = plan.shown
  stop_check(checked_step())
  api.nvim_create_augroup("StrapsOrgPlan", { clear = true })
  plan = nil
  show_again(shown)
end

local function words_of_passed()
  local total, passed = #plan.checked, 0
  for _, each in ipairs(plan.checked) do if plan.passed[each.id] then passed = passed + 1 end end
  if total == 0 then return nil end
  return ("%s %s passed"):format(passed == total and passed or ("%d of %d"):format(passed, total), total == 1 and "check" or "checks")
end

local function finish_plan()
  local tokens, seconds = tokens_and_time()
  local parts = { ("%d %s"):format(plan.count, plan.count == 1 and "step" or "steps") }
  parts[#parts + 1] = words_of_passed()
  local least = #parts
  vim.list_extend(parts, { question.number(tokens) .. " tokens", cinch.duration(seconds) })
  drop_plan()
  local text = "The plan is finished: " .. table.concat(parts, ", ")
  for last = #parts, least, -1 do
    if fits(text) then break end
    text = "Plan finished: " .. table.concat(parts, ", ", 1, last)
  end
  show(text, vim.log.levels.INFO)
end

local function accept()
  local current = plan.current
  local each = { id = current.id, title = current.title }
  steps.finish(current.work)
  local known = plan.states[current.id]
  plan.last = { id = current.id, title = current.title, check = current.check, accepts_state = current.accepts_state,
    last_run = current.last_run }
  if known.by == "user" and not plan.proofs[current.id] then plan.proofs[current.id] = { state = known.state, what = "yours" } end
  plan.finished[each.id], plan.finished_order[#plan.finished_order + 1] = each, each
  plan.current = nil
  if steps.condition(current.work).is_open then plan.leaving = { id = current.id, title = current.title, work = current.work } end
end

local function start_next(entry)
  local step = plan.rest[1]
  local own = plan
  local added = question.with_check_lines(step)
  local target = { path = plan.path, address = { id = step.id }, way = "assign", added = added, is_step = true, entry = entry }
  local ran, view = pcall(steps.inspect, target)
  target.entry = nil
  if not ran then
    step.refused = type(view) == "table" and view.message or tostring(view)
    return nil
  end
  if view.refused then
    if WAITS[view.refusal_code] then return view.refusal_code == "unsaved" and "save the file first" or view.refused end
    step.refused = view.refused
    return nil
  end
  local started, work, problem, changed = pcall(steps.start, view)
  if plan ~= own then return nil end
  if not started then
    step.refused = "the start failed: " .. steps.one_line(tostring(work)):sub(1, 200)
  elseif changed then
    return "the file is being changed"
  elseif not work then
    step.refused = "nothing was started: " .. (problem or "unknown")
  end
  return nil
end

local function chunk(front, title, back, short, group, more)
  return vim.tbl_extend("force", { front = front, title = title and shown_title(title) or "", back = back or "", short = short,
    group = group }, more or {})
end

local function pause_words(reason)
  local words = (reason.what and reason.what .. " " or "") .. reason.word .. (reason.after or "")
  if reason.gone then words = ("the ID of %s is not in this file"):format(question.quoted(reason.gone)) end
  if reason.twice then words = ("the ID of %s is in this file twice"):format(question.quoted(reason.twice)) end
  return words
end

local function key_name(name) return require("straps-org.actions").by_name[name].keys[1] end

local function pause_in_agenda(reason, words)
  if not reason.repair and (not reason.key or IN_AGENDA[reason.key]) then return nil end
  local front = "◆ " .. words
  local whole = reason.short_tail and ("%s: %s"):format(front, reason.short_tail) or front
  return { front = whole, shorter = { front }, least = "◆ paused" }
end

local function pause_chunk(reason)
  local words = pause_words(reason)
  local help = reason.key and ("%s %s"):format(key_name(reason.key), reason.help) or reason.tail
  local short = "◆ " .. (reason.short or reason.what and reason.what .. " changed" or reason.after and reason.word or words)
  local key = reason.key and key_name(reason.key)
  local shorter = { reason.short_tail and ("%s: %s"):format(short, reason.short_tail) }
  if key then
    local help_in_short = ("%s %s"):format(key, reason.short_help or reason.help)
    local unchecked = reason.unchecked and ("◆ check %s, %s"):format(reason.least, reason.unchecked)
    for _, words_in_short in ipairs(unchecked and { unchecked, "◆ check " .. reason.least } or { short }) do
      vim.list_extend(shorter, { ("%s: %s"):format(words_in_short, help_in_short), ("%s: %s"):format(words_in_short, key) })
    end
  end
  return chunk("◆ " .. words .. ": " .. help, nil, nil, short, "waiting",
    { wins = true, shorter = shorter, least = "◆ " .. (key or "paused"), in_agenda = pause_in_agenda(reason, words) })
end

local function message_in(err) return steps.one_line(type(err) == "table" and err.message or tostring(err)):sub(1, 200) end

local function refusal_of_plan(entry)
  local known, began = plan.refusal, now()
  if known and known.outline == entry.outline and began < known.ends then return known.found end
  local ran, err = pcall(question.compose, { path = plan.path, ids = {}, of_armed = true }, plan)
  local found = not ran and (question.refusal_in(err) or { message = message_in(err) }) or nil
  plan.refusal = { outline = entry.outline, found = found, ends = now() + math.max(M.LOOK, 20 * (now() - began)) }
  return found
end

local function with_help(entry, reason)
  if not reason then return nil end
  if reason.key == "agent_continue" then
    local other = other_at_work(plan.current.work.session)
    if other then
      reason.short_help = reason.help
      reason.help = ("tries again when the session of %s has ended"):format(shown_title(other))
    end
    return reason
  end
  local refused = reason.key == "agent_plan" and refusal_of_plan(entry)
  if not refused then return reason end
  local line = refused.line and refused.line > 0 and refused.line or nil
  reason.repair = { line = line, text = refused.text or refused.message }
  reason.mark = reason.mark or { reason.word, reason.key }
  local repair = refused.code == "unsaved" and "save the file" or reason.is_refused and "repair this" or line and "repair line " .. line
  reason.tail, reason.short_tail = ("%s, then press %s"):format(repair or refused.text or refused.message, key_name("agent_plan")), repair
  reason.key, reason.help = nil, nil
  return reason
end

local function draw_check(shown, step, cause)
  local seconds, stops = step.run and check.seconds(step.run.started), key_name("run_stop") .. " stops it"
  local why, waits = step.run and NO_PROCESS or cause.why, "its check waits"
  local text = seconds and ("its check runs %d s"):format(seconds) or cause.text or why == "" and waits or ("%s: %s"):format(waits, why)
  local shorter = (seconds or cause.text) and { text } or { cause.short and ("%s: %s"):format(waits, cause.short) or text, waits }
  shown[step.id] = chunk(step.run and ("%s, %s"):format(text, stops) or text, nil, nil, "its check", nil,
    { wins = true, is_check = true, shorter = shorter, least = "check", in_agenda = step.run and { front = text } or nil })
  local first = plan.rest[1]
  if first then
    shown[first.id] = chunk("next, the check of ", step.title, seconds and " runs" or " waits", "next", nil, { is_dashed = true })
  end
end

local function draw(reason, others, cause, check_cause)
  local shown, current = {}, plan.current
  local is_active = current and steps.condition(current.work).is_active
  local shown_reason = reason or others
  local last = current
  for position, step in ipairs(plan.rest) do
    if reason then
      shown[step.id] = chunk("paused at ", reason.title, nil, "paused", "waiting", { is_dashed = true })
    elseif position > 1 or not (is_active or cause) then
      local before = position > 1 and plan.rest[position - 1] or last
      shown[step.id] = before and chunk("after ", before.title, nil, "after", nil, { is_dashed = true })
        or chunk("next", nil, nil, "next", nil, { is_dashed = true })
    elseif is_active then
      shown[step.id] = chunk("next, ", current.title, " is at work", "next", nil, { is_dashed = true })
    else
      shown[step.id] = chunk(cause == "" and "next" or "next, " .. cause, nil, nil, "next", nil, { is_dashed = true })
    end
  end
  if shown_reason and shown_reason.id then
    local is_step = vim.iter(plan.rest):any(function(step) return step.id == shown_reason.id end)
    shown[shown_reason.id] = vim.tbl_extend("force", pause_chunk(shown_reason), { is_dashed = is_step })
  end
  if check_cause then draw_check(shown, checked_step(), check_cause) end
  set_shown(shown)
end

local function clipped(form, title, ...)
  local room = vim.v.echospace - api.nvim_strwidth(("Org: " .. form):format("", ...)) - 2
  return form:format(question.quoted(cinch.clipped(shown_title(title), math.max(5, room))), ...)
end

local function short_message(reason)
  if reason.repair or reason.is_blocked or not reason.key then return nil end
  local key, help = question.key(reason.key), reason.short_help or reason.help
  if reason.unchecked then return clipped("check of %s %s, %s: %s %s", reason.title, reason.least, reason.unchecked, key,
    reason.is_difference and "shows it" or help) end
  if reason.least_sentence then return clipped("check of %s %s: %s %s", reason.title, reason.least_sentence, key, help) end
  if reason.word == "no passed check is known" then return clipped("%s has no passed check: %s %s", reason.title, key, help) end
end

local function message_of(reason)
  local place = ("%s in %s"):format(question.quoted(reason.title), file_name(plan.path))
  local repair = reason.repair and (". Repair %s first: %s. Then press %s"):format(reason.repair.line and "line " .. reason.repair.line
    or "this", reason.repair.text, question.key("agent_plan"))
  if reason.is_user then
    return ("Everything before %s is done%s"):format(place, repair or (". %s there asks for your yes"):format(question.key("agent_plan")))
  end
  if reason.sentence then
    local text = ("The plan stopped: the check of %s %s"):format(place, reason.sentence)
    if reason.is_blocked then return text end
    if repair then return text .. repair .. (reason.after_message or "") end
    if not reason.key then return ("%s. Go there and %s"):format(text, reason.tail) end
    return ("%s. Go there: %s %s%s%s"):format(text, question.key(reason.key), reason.long_help or reason.help,
      reason.also and ", or " .. reason.also or "", reason.after_message or "")
  end
  local words = pause_words(reason)
  local what = reason.gone or reason.twice
  if what then return ("The plan stopped: %s%s"):format(words, repair or (". %s shows the rest"):format(question.key("agent_plan"))) end
  local how = IN_SENTENCE[reason.word] and IN_SENTENCE[reason.word] .. (reason.after or "")
    or reason.what and "is not as you saw it: " .. words
    or (words:find("^set to ") or words:find("^DONE, ")) and "is " .. words
    or reason.is_refused and "cannot start: " .. words or words
  local text = ("The plan stopped: %s %s"):format(place, how)
  if repair then return text .. repair end
  if reason.tail then return ("%s. Go there and %s"):format(text, reason.tail) end
  return ("%s. Go there: %s %s%s"):format(text, question.key(reason.key), reason.help, reason.also and ", or " .. reason.also or "")
end

local function tell_pause(reason)
  local mark = vim.inspect({ reason.id, reason.mark or { pause_words(reason), reason.key } })
  if plan.told and plan.told.mark == mark then return end
  local own, told, whole, short = plan, { mark = mark }, message_of(reason), short_message(reason)
  plan.told = told
  local text = short and not fits(whole) and short or whole
  messages.show_if(function() return plan == own and own.told == told end, "Org: " .. text)
end

local function drop_untold(cause)
  if plan.told_wait and not plan.told_wait.is_shown and plan.told_wait.cause ~= cause then plan.told_wait = nil end
end

local function tell_after_wait(what, cause, text)
  plan.waits_since = messages.is_free() and plan.waits_since or now()
  drop_untold(cause)
  if cause == "" or plan.told_wait and plan.told_wait.what == what or now() - plan.waits_since < M.TELL then return end
  local own, told = plan, { what = what, cause = cause }
  plan.told_wait = told
  messages.show_if(function()
    told.is_shown = plan == own and own.told_wait == told
    return told.is_shown
  end, text)
end

local function tell_wait(cause)
  local step = plan.rest[1]
  local how = (cause:find("^when ") or cause:find("^after ")) and "It starts " .. cause or cause
  tell_after_wait(step and step.id, step and cause or "",
    ("Org: The next step waits: %s in %s. %s"):format(step and question.quoted(step.title) or "", file_name(plan.path), how))
end

local function tell_check_wait(step, cause)
  local why = step.run and not check.seconds(step.run.started) and NO_PROCESS or cause.why
  if step.run and why ~= NO_PROCESS or cause.text then
    plan.waits_since = nil
    return drop_untold()
  end
  local text = ("The check of %s in %s waits: %s"):format(question.quoted(step.title), file_name(plan.path), why)
  if not fits(text) then text = clipped("check of %s waits: %s", step.title, cause.short or why) end
  tell_after_wait(step.id .. " check", why, "Org: " .. text)
end

local function wake_after(time)
  plan.wakes = (plan.wakes or 0) + 1
  local own, wake = plan, plan.wakes
  vim.defer_fn(function() if plan == own and plan.wakes == wake then M.look() end end, math.max(1, math.floor(time)))
end

local function note_end()
  local current = plan.current
  local is_active = current and steps.condition(current.work).is_active or false
  if plan.was_active and not is_active then plan.changed_at = now() end
  plan.was_active = is_active
  return is_active
end

local function pause_unproved(each) return pause(each.id, "no passed check is known", AGAIN, { given = each.title }) end

local function step_on()
  local entry = entry_of(plan)
  learn_states(take_save(), entry)
  local is_active = note_end()
  if plan.leaving and not steps.condition(plan.leaving.work).is_open then plan.leaving = nil end
  local outline = entry.outline
  compare(entry)
  check_finished(outline)
  note_foreign_agents(outline)
  if is_active then
    plan.told, plan.waits_since, plan.told_wait = nil, nil, nil
    draw(nil, with_help(entry, reason_of_others(outline)), nil)
    return not is_quiet() and M.PAUSE - (now() - plan.changed_at) or nil
  end
  local step, reason, cause = checked_step(), nil, nil
  if step and not plan.leaving then
    local check_cause
    reason, check_cause = look_at_check(step, entry)
    if check_cause then
      plan.told = nil
      draw(nil, with_help(entry, reason_of_others(outline)), nil, check_cause)
      tell_check_wait(step, check_cause)
      return is_quiet() and M.LOOK or math.min(M.LOOK, M.PAUSE - (now() - plan.changed_at) + 1)
    end
  end
  reason = reason or plan.current and reason_of_current(entry) or nil
  if not reason and plan.current then
    local is_at_work = family_at_work(plan.current.id)
    if is_quiet() and not is_at_work then
      accept()
      return 1
    end
    cause = is_at_work and ("the session of %s is working"):format(shown_title(plan.current.title)) or ""
  end
  if not reason and not cause and not plan.current and not plan.leaving then
    reason = reason_of_others(outline)
  end
  if not reason and not cause then
    local unproved = not plan.leaving and first_unproved(outline)
    if unproved then reason = pause_unproved(unproved) end
    if not reason and not cause and #plan.rest == 0 and not plan.leaving then return finish_plan() end
    cause = cause or not reason and cause_of_wait(entry) or nil
    if not reason and not cause and #plan.rest > 0 then reason = reason_of_changed_check(entry, plan.rest[1]) end
    if not reason and not cause and #plan.rest > 0 then
      local own = plan
      cause = start_next(entry)
      if plan ~= own then return end
      if plan.current then return 1 end
      if not cause then reason = reason_of_others(outline) end
    end
  end
  if reason then
    reason.title = reason.given or reason.id and title_of(reason.id) or plan.rest[1] and plan.rest[1].title or ""
    plan.waits_since, plan.told_wait = nil, nil
    with_help(entry, reason)
    draw(reason, nil, nil)
    if is_quiet() then tell_pause(reason) end
    return not is_quiet() and M.PAUSE - (now() - plan.changed_at) + 1 or reason.is_difference and M.LOOK or nil
  end
  plan.told = nil
  draw(nil, with_help(entry, reason_of_others(outline)), cause or "")
  tell_wait(cause or "")
  return is_quiet() and M.LOOK or math.min(M.LOOK, M.PAUSE - (now() - plan.changed_at) + 1)
end

function M.look()
  if not plan then return end
  local own = plan
  own.is_due = false
  if own.is_looking then
    own.is_missed = true
    return
  end
  own.is_looking, own.is_missed, own.looked_at = true, false, now()
  local ran, after = xpcall(step_on, debug.traceback)
  own.is_looking = false
  if not ran then return end_with_error(own, after) end
  if plan == own and own.is_missed then return look_soon() end
  if plan and after then wake_after(after) end
end

function look_soon()
  if not plan or plan.is_due then return end
  local own = plan
  plan.is_due = true
  vim.schedule(function() if plan == own then M.look() end end)
end

local function look_after_keys()
  if not plan then return end
  local own = plan
  plan.keys = (plan.keys or 0) + 1
  local this = plan.keys
  vim.defer_fn(function() if plan == own and plan.keys == this then look_soon() end end, M.KEYS)
end

local function on_state(event)
  local data = event.data
  if not plan or type(data) ~= "table" or type(data.address) ~= "table" or not plan.states[data.address.id or ""] then return end
  if (paths.resolve(data.path) or data.path) ~= plan.path then return end
  local id, actor = data.address.id, data.actor or {}
  local by = is_own(actor.session) and "own" or "agent"
  if data.bookkeeping then by = "plugin" elseif actor.kind == "user" then by = data.program and "program" or "user" end
  local outline = entry_of(plan).outline
  local heading = question.heading(outline, id)
  if data.repeated and plan.current and plan.current.id == id then plan.current.repeated = true end
  if heading then change_state(id, heading, by, outline) end
  look_soon()
end

local function listen()
  local group = api.nvim_create_augroup("StrapsOrgPlan", { clear = true })
  local function on(events, pattern, run) api.nvim_create_autocmd(events, { group = group, pattern = pattern, callback = run }) end
  on("User", "StrapsOrgState", on_state)
  on("User", "StrapsOrgAgent", function(event) if not (event.data and event.data.is_plan) then look_soon() end end)
  on("User", { "StrapsOrgChanged", "StrapsOrgIndexed" }, look_soon)
  on("BufWritePost", nil, function(event)
    local path = plan and paths.resolve(fn.fnamemodify(event.match, ":p"))
    if path == plan.path and not sessions.writer() then plan.was_saved = true end
    look_soon()
  end)
  on({ "BufReadPost", "FileChangedShellPost" }, nil, function(event)
    if plan and paths.resolve(fn.fnamemodify(event.match, ":p")) == plan.path then learn_states(take_save()) end
    look_soon()
  end)
  on({ "ModeChanged", "WinEnter", "DirChanged", "InsertLeave", "TextChanged" }, nil, look_after_keys)
  on("User", "StrapsRunStart", function(event) on_run_start(event.data.bufnr) end)
  on("User", "StrapsRunEnd", function(event) on_run_end(event.data.bufnr, event.data.cancelled and "cancelled" or event.data.reason) end)
  remember_running()
  sessions.around_tool("plan", around_tool)
end

local function step_of(each)
  return { id = each.id, title = each.title, added = each.added, copy = each.copy, has_user = each.has_user, is_allowed = each.is_allowed,
    check = each.check }
end

local function arm(composed)
  local before = composed.goes_on and plan or nil
  if plan and not before then drop_plan() end
  if before then
    stop_check(before.current)
    stop_check(before.last)
  end
  local kept, current = composed.kept, before and before.current
  local new = { path = composed.path, directory = composed.directory, window_directory = composed.window_directory, finished = {},
    finished_order = {}, rest = vim.tbl_map(step_of, composed.steps), states = {}, copies = {}, tools = before and before.tools or {},
    unsaved = before and before.unsaved or {},
    shown = before and before.shown or {}, works = before and before.works or {}, count = before and before.count or 0,
    began = before and before.began or os.time(), leaving = before and before.leaving,
    changed_at = before and before.changed_at or -M.PAUSE, current = kept and current or nil }
  if kept and kept.how == "ends" then current.freed = true end
  new.past, new.last, new.places = before and before.past or {}, before and before.last, composed.places
  for _, each in ipairs(new.rest) do
    new.past[each.id] = nil
    if new.last and new.last.id == each.id then new.last = nil end
  end
  new.opened, new.passed = before and before.opened or {}, before and before.passed or {}
  if current and kept and kept.how ~= "ends" then
    current.check, current.compared, current.added = kept.check, nil, kept.added or current.added
  end
  local to_check = composed.checks and (new.current or new.last)
  if to_check then
    forget_check(to_check)
    to_check.check, to_check.compared = composed.checks.check, nil
    to_check.is_confirmed, to_check.accepts_state, to_check.accepts_release = true, true, to_check.work ~= nil and is_taken_back(to_check)
  elseif composed.goes_on and not (kept and kept.how ~= "ends") then
    local finished = new.current or new.last
    if finished then finished.check, finished.compared = composed.repeats and composed.repeats.check, nil end
  end
  new.checked, new.proofs, new.titles = composed.checked, vim.tbl_extend("force", before and before.proofs or {}, composed.unproved), {}
  if to_check then new.proofs[to_check.id] = nil end
  for _, each in ipairs(composed.finished) do
    local one = { id = each.id, title = each.title }
    new.finished[one.id], new.finished_order[#new.finished_order + 1] = one, one
  end
  plan = new
  local entry, around = entry_of(plan), question.around(plan.path, plan.directory)
  local function add(id)
    local heading = question.heading(entry.outline, id)
    local known = before and before.states[id]
    local state = heading and heading.state or false
    plan.states[id] = known and known.state == state and known or { state = state }
    note_open_state(entry.outline, id, state)
    if heading then plan.copies[id] = question.copy(around, entry, heading) end
    if heading then plan.titles[id] = question.title(heading) end
    plan.copies[id] = plan.copies[id] or before and before.copies[id] or { names = {} }
  end
  for _, each in ipairs(plan.finished_order) do add(each.id) end
  for _, each in ipairs(plan.rest) do add(each.id) end
  if plan.current then add(plan.current.id) end
  listen()
  M.look()
end

local function write_ids(composed)
  if #composed.operations == 0 then return end
  local result
  edit.apply({ actor = { kind = "user" }, origin = "agenda", file = composed.path, operations = composed.operations,
    permit = function(path, reason, done) done(path == composed.path and reason == composed.place.protected) end },
    function(each) result = each end)
  if not (result and result.ok) then kit.stop("nothing was started: " .. (result and (result.message or result.reason) or "no answer")) end
  if result.message then kit.stop("nothing was started: " .. result.message) end
end

local function compose(request)
  local ran, composed = xpcall(question.compose, function(err)
    return type(err) == "table" and err or debug.traceback(err)
  end, request, plan)
  if ran then return composed end
  local refused = question.refusal_in(composed)
  if refused then kit.stop(refused.message) end
  error(composed, 0)
end

local function ask(request, remark)
  if not sessions.available() then kit.stop(sessions.MISSING) end
  local composed = compose(request)
  local rows = vim.list_slice(composed.rows)
  if remark then table.insert(rows, 1, steps.warning(remark)) end
  steps.ask(rows, { title = "Plan", heading = question.shown((composed.steps[1] or composed.kept or composed.finished[1]).title),
    does = composed.does,
    keys = { { "y", "yes", whole = true }, { "n", "no" } }, on_answer = steps.guarded(function(key)
      if key ~= "y" then return look_soon() end
      local again = compose(request)
      if not vim.deep_equal(again.print, composed.print) then return ask(request, CHANGED) end
      write_ids(again)
      arm(again)
    end) })
end

function M.start(ctx)
  local path = kit.path(ctx)
  if path == "" then kit.stop("save the buffer to a file first") end
  ask({ path = path, address = ctx.heading and address.of(ctx.state.outline, ctx.heading) or nil, ids = {} })
end

function M.stop()
  if not plan then kit.stop("no plan is running") end
  local path, current = plan.path, plan.current
  local is_active = current and steps.condition(current.work).is_active
  drop_plan()
  local rest = is_active and (". The agent goes on at %s"):format(question.quoted(current.title)) or ""
  kit.say(("The plan in %s has ended%s"):format(file_name(path), rest), vim.log.levels.INFO)
end

local function on_run(work)
  if plan and plan.current and plan.current.work == work then
    plan.current.freed, plan.current.repeated = nil, nil
  end
end

local function current_at(id, path)
  return plan and plan.current and plan.current.id == id and (paths.resolve(path) or path) == plan.path and plan.current or nil
end

local function after_done(step)
  local entry = entry_of(plan)
  local heading = question.heading(entry.outline, step.id)
  local has_check = heading ~= nil and question.has_check(entry.outline, heading)
  if not step.check and not has_check then return "goes on" end
  if heading and check.is_same(step.check, entry, heading) then return "check" end
  return not has_check and "gone" or step.check and "changed" or "not shown"
end

local function refusal_to_assign(id, path)
  if not plan or (paths.resolve(path) or path) ~= plan.path or current_at(id, path) then return nil end
  local title = title_of(id)
  local outline = title and entry_of(plan).outline
  if not outline or not is_checked(id, outline, question.heading(outline, id)) then return nil end
  local shows, ends = question.key("agent_plan"), question.key("agent_plan_end")
  if not plan.finished[id] then
    return ("%s belongs to the plan and starts in its turn. %s shows the plan, and %s ends it"):format(question.quoted(title), shows, ends)
  end
  local has_session = vim.iter(plan.works):any(function(work) return work.record.id == id end)
  return ("%s belongs to the plan. To go on there, %spress %s for the plan, or %s to end the plan"):format(question.quoted(title),
    has_session and ("send a message to its session, which %s opens, "):format(question.key("agent_open")) or "", shows, ends)
end

local function on_start(work)
  if not plan then return end
  local id = work.record.id
  local first = plan.rest[1]
  if work.record.file ~= plan.path then return end
  if current_at(id, work.record.file) then
    plan.current.work, plan.current.freed, plan.current.repeated, plan.current.last_end = work, nil, nil, nil
    plan.current.accepts_release = nil
  elseif plan.is_looking and first and first.id == id then
    table.remove(plan.rest, 1)
    plan.current = { id = id, title = first.title, added = first.added, check = first.check, work = work, sessions = {} }
    plan.count = plan.count + 1
    forget_checks_behind()
  else
    return
  end
  table.insert(plan.current.sessions, work.session)
  plan.works[#plan.works + 1] = work
end

local function keeps_state(id, path) return plan ~= nil and path == plan.path and plan.states[id] ~= nil end
local function after_end(work)
  local known = plan and plan.current and plan.current.work == work and plan.states[plan.current.id]
  if not known then return nil end
  local outline, step = entry_of(plan).outline, plan.current
  local counts = known.by == "user"
    or known.by == "own" and not step.check and not is_checked(step.id, outline, question.heading(outline, step.id))
  if not counts or question.reads_as(outline, known.state) ~= "done" then return ". Then the plan pauses" end
  return ". If it ends without an error, the plan goes on"
end

local function other_beside(id, path)
  if not plan or plan.path ~= path then return nil end
  local current = plan.current
  local is_step = current and current.id == id or vim.iter(plan.rest):any(function(step) return step.id == id end)
  return is_step and other_at_work(current and current.work.session) or nil
end

local function added_text(id, path, has_session, given)
  local current = current_at(id, path)
  if not current then return nil end
  local after = given or (current.result or not has_session) and after_done(current)
  local out = has_session and {} or after == "check" and question.with_check_lines(current) or vim.list_slice(current.added)
  if current.result then
    if #out > 0 then out[#out + 1] = "" end
    out[#out + 1] = check.request(current.result, after == "check")
    vim.list_extend(out, current.result.report)
  end
  return #out > 0 and out or nil
end

local AFTER_ASSIGN = {
  changed = "The plan goes on with this agent, and its check changed since your last yes to %s. "
    .. "After DONE the plan pauses, and %s shows the check",
  ["not shown"] = "The plan goes on with this agent, and your last yes to %s did not show its check. "
    .. "After DONE the plan pauses, and %s shows the check",
  gone = "The plan goes on with this agent, and CHECK is gone. After DONE the plan pauses, and %s goes on without a check",
}

local function for_assign(id, path, outline, heading)
  local step = current_at(id, path)
  local below = question.check_below(outline, heading)
  local warnings = below and { steps.warning(below) } or {}
  if not step then
    if not question.has_check(outline, heading) then return nil, warnings end
    local set = depends.set(outline, heading)
    local is_alone = #set == 1 and set[1] == heading and not heading.done
    local how = is_alone and (". %s starts this heading as one"):format(question.key("agent_plan")) or ""
    return nil, vim.list_extend({ steps.warning("CHECK counts only in a plan" .. how) }, warnings)
  end
  local after = after_done(step)
  if after == "goes on" then return nil, warnings end
  local shows = question.key("agent_plan")
  if after ~= "check" then return nil, vim.list_extend({ steps.warning(AFTER_ASSIGN[after]:format(shows, shows)) }, warnings) end
  local text = { { { "" } }, { { " The plan goes on with this agent, and its check runs after DONE:", "StrapsOrgTitle" } } }
  vim.list_extend(text, step.check.warnings or {})
  return added_text(id, path, false, after), warnings, vim.list_extend(text, check.rows(step.check))
end

local function refusal_of(id, path)
  local current = current_at(id, path)
  return current and current.result and not current.result.is_written and current.result.refusal or nil
end

local function is_checking(id, path)
  local current = current_at(id, path)
  return current ~= nil and current.run ~= nil and (check.seconds(current.run.started) and "runs" or "waits") or nil
end

function M.words(id, outline, heading, path)
  if not plan or plan.path ~= path or not id or not plan.states[id] then return nil, false end
  local shown, found, count = plan.shown[id], question.heading(outline, id)
  if count > 1 and not (shown and shown.wins) or count == 1 and found ~= heading then return nil, false end
  return shown, true
end

function M.paused_id(path)
  if not plan or plan.path ~= path then return nil end
  for id, each in pairs(plan.shown) do if each.wins and not each.is_check then return id end end
end

function M.is_armed() return plan ~= nil end

function M.status()
  if not plan then return nil end
  local step = checked_step()
  return { path = plan.path, checked_step = step and step.id, current = plan.current and plan.current.id,
    rest = vim.tbl_map(function(each) return each.id end, plan.rest),
    finished = vim.tbl_map(function(each) return each.id end, plan.finished_order), shown = plan.shown, leaving = plan.leaving ~= nil }
end

function M.define(given)
  kit = given
  agents.set_plan({ on_start = on_start, on_run = on_run, keeps_state = keeps_state, added_text = added_text,
    is_current = function(id, path) return current_at(id, path) ~= nil end,
    after_end = after_end, other_at_work = other_beside, refusal_of = refusal_of, is_checking = is_checking,
    for_assign = for_assign, refusal_to_assign = refusal_to_assign })
  kit.define("agent_plan", { "mp" }, "let agents work through the plan", M.start)
  kit.define("agent_plan_end", { "mx" }, "end the plan", M.stop)
end

return M
