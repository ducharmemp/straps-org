local address = require("straps-org.address")
local agents = require("straps-org.agents")
local cinch = require("straps-org.cinch")
local config = require("straps-org.config")
local depends = require("straps-org.depends")
local edit = require("straps-org.edit")
local index = require("straps-org.index")
local limits = require("straps-org.limits")
local look = require("straps-org.look")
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
  ["opened again"] = "was opened again", dropped = "is dropped" }
local CHANGED = "The headings changed since the question, so nothing was started yet"

local kit, plan
local look_soon

local function say(text, level) vim.notify("Org: " .. text, level or vim.log.levels.WARN) end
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

local function change_state(id, heading, by)
  local current, state = plan.current, heading.state or false
  plan.states[id], plan.changed_at = { state = state, by = by }, now()
  if current and current.id == id then
    current.freed = by == "user" and question.reads(heading) == "done" and not steps.condition(current.work).is_active
  end
  if plan.finished[id] then plan.finished[id].by = by end
end

local function is_unsaved(entry)
  return entry ~= nil and entry.buf ~= nil and api.nvim_buf_is_valid(entry.buf) and vim.bo[entry.buf].modified
end

local function reads(outline, id, heading)
  local known = plan.states[id].state
  if (heading.state or false) == known then return question.reads(heading), heading.state end
  return question.reads_as(outline, known), known
end

local function learn_states(by, given)
  local entry = given or entry_of(plan)
  if entry.is_gone or is_unsaved(entry) then return end
  for id, known in pairs(plan.states) do
    local heading = question.heading(entry.outline, id)
    if heading and (heading.state or false) ~= known.state then change_state(id, heading, by) end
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
    plan.tools[session] = true
    return learn_states(take_save())
  end
  local by = is_own(session) and has_only_own_tools() and "own" or "agent"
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

local function is_quiet() return now() - plan.changed_at >= M.PAUSE end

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

local function reason_of_current(entry)
  local reason = reason_of_end(entry.outline)
  local heading = reason and reason.also == "set it to DONE" and question.heading(entry.outline, plan.current.id)
  if heading and question.reads(heading) == "done" and is_unsaved(entry) then
    reason.mark, reason.key, reason.help = { reason.word, reason.key }, nil, nil
    reason.tail = "save the file, then this DONE counts"
  end
  return reason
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

local function drop_plan()
  local shown = plan.shown
  api.nvim_create_augroup("StrapsOrgPlan", { clear = true })
  plan = nil
  show_again(shown)
end

local function finish_plan()
  local tokens, seconds = tokens_and_time()
  local count = plan.count
  drop_plan()
  say(("The plan is finished: %d %s, %s tokens, %s"):format(count, count == 1 and "step" or "steps", question.number(tokens),
    cinch.duration(seconds)), vim.log.levels.INFO)
end

local function accept()
  local current = plan.current
  local each = { id = current.id, title = current.title }
  steps.finish(current.work)
  plan.finished[each.id], plan.finished_order[#plan.finished_order + 1] = each, each
  plan.current = nil
  if steps.condition(current.work).is_open then plan.leaving = { id = current.id, title = current.title, work = current.work } end
end

local function start_next(entry)
  local step = plan.rest[1]
  local own = plan
  local target = { path = plan.path, address = { id = step.id }, way = "assign", added = step.added, is_step = true, entry = entry }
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

local function pause_chunk(reason)
  local words = pause_words(reason)
  local help = reason.key and ("%s %s"):format(key_name(reason.key), reason.help) or reason.tail
  local short = "◆ " .. (reason.what and reason.what .. " changed" or reason.after and reason.word or words)
  local least = "◆ " .. (reason.key and key_name(reason.key) or "paused")
  return chunk("◆ " .. words .. ": " .. help, nil, nil, short, "waiting", { wins = true, least = least })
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
    if other then reason.help = ("tries again when the session of %s has ended"):format(shown_title(other)) end
    return reason
  end
  local refused = reason.key == "agent_plan" and refusal_of_plan(entry)
  if not refused then return reason end
  local line = refused.line and refused.line > 0 and refused.line or nil
  reason.repair = { line = line, text = refused.text or refused.message }
  reason.mark = reason.mark or { reason.word, reason.key }
  local repair = refused.code == "unsaved" and "save the file" or reason.is_refused and "repair this" or line and "repair line " .. line
  reason.tail = ("%s, then press %s"):format(repair or refused.text or refused.message, key_name("agent_plan"))
  reason.key, reason.help = nil, nil
  return reason
end

local function draw(reason, others, cause)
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
  set_shown(shown)
end

local function message_of(reason)
  local place = ("%s in %s"):format(question.quoted(reason.title), file_name(plan.path))
  local repair = reason.repair and (". Repair %s first: %s. Then press %s"):format(reason.repair.line and "line " .. reason.repair.line
    or "this", reason.repair.text, question.key("agent_plan"))
  if reason.is_user then
    return ("Everything before %s is done%s"):format(place, repair or (". %s there asks for your yes"):format(question.key("agent_plan")))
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
  if plan.told == mark then return end
  plan.told = mark
  say(message_of(reason))
end

local function tell_wait(cause)
  plan.waits_since = plan.waits_since or now()
  local step = plan.rest[1]
  if not step or cause == "" or plan.told_wait == step.id or now() - plan.waits_since < M.TELL then return end
  plan.told_wait = step.id
  local how = (cause:find("^when ") or cause:find("^after ")) and "It starts " .. cause or cause
  say(("The next step waits: %s in %s. %s"):format(question.quoted(step.title), file_name(plan.path), how))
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
  local reason, cause = plan.current and reason_of_current(entry), nil
  if not reason and plan.current then
    if is_quiet() then
      accept()
      return 1
    end
    cause = ""
  end
  reason = reason or not plan.current and not plan.leaving and reason_of_others(outline) or nil
  if not reason and not cause then
    if #plan.rest == 0 and not plan.leaving then return finish_plan() end
    cause = cause_of_wait(entry)
    if not cause and #plan.rest > 0 then
      local own = plan
      cause = start_next(entry)
      if plan ~= own then return end
      if plan.current then return 1 end
      if not cause then reason = reason_of_others(outline) end
    end
  end
  if reason then
    reason.title = reason.id and title_of(reason.id) or plan.rest[1] and plan.rest[1].title or ""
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
  if not plan or plan.is_looking then return end
  plan.is_due, plan.is_looking = false, true
  local own = plan
  local ran, after = xpcall(step_on, debug.traceback)
  own.is_looking = false
  if not ran then
    if plan == own then drop_plan() end
    return say("the plan ended, because its check failed: " .. after, vim.log.levels.ERROR)
  end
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
  local heading = question.heading(entry_of(plan).outline, id)
  if data.repeated and plan.current and plan.current.id == id then plan.current.repeated = true end
  if heading then change_state(id, heading, by) end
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
  sessions.around_tool("plan", around_tool)
end

local function step_of(each)
  return { id = each.id, title = each.title, added = each.added, copy = each.copy, has_user = each.has_user, is_allowed = each.is_allowed }
end

local function arm(composed)
  local before = composed.goes_on and plan or nil
  if plan and not before then drop_plan() end
  local kept, current = composed.kept, before and before.current
  local new = { path = composed.path, directory = composed.directory, window_directory = composed.window_directory, finished = {},
    finished_order = {}, rest = vim.tbl_map(step_of, composed.steps), states = {}, copies = {}, tools = before and before.tools or {},
    shown = before and before.shown or {}, works = before and before.works or {}, count = before and before.count or 0,
    began = before and before.began or os.time(), leaving = before and before.leaving,
    changed_at = before and before.changed_at or -M.PAUSE, current = kept and current or nil }
  if kept and kept.how == "ends" then current.freed = true end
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
    if heading then plan.copies[id] = question.copy(around, entry, heading) end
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
  say(("The plan in %s has ended%s"):format(file_name(path), rest), vim.log.levels.INFO)
end

local function on_run(work)
  if plan and plan.current and plan.current.work == work then plan.current.freed, plan.current.repeated = nil, nil end
end

local function on_start(work)
  if not plan then return end
  local id = work.record.id
  local first = plan.rest[1]
  if work.record.file ~= plan.path then return end
  if plan.current and plan.current.id == id then
    plan.current.work, plan.current.freed, plan.current.repeated = work, nil, nil
  elseif plan.is_looking and first and first.id == id then
    table.remove(plan.rest, 1)
    plan.current = { id = id, title = first.title, added = first.added, work = work, sessions = {} }
    plan.count = plan.count + 1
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
  local counts = known.by == "own" or known.by == "user"
  local is_done = question.reads_as(entry_of(plan).outline, known.state) == "done"
  return is_done and counts and ". If it ends without an error, the plan goes on" or ". Then the plan pauses"
end
local function other_beside(id, path)
  if not plan or plan.path ~= path then return nil end
  local current = plan.current
  local is_step = current and current.id == id or vim.iter(plan.rest):any(function(step) return step.id == id end)
  return is_step and other_at_work(current and current.work.session) or nil
end
local function added_text(id, path)
  if not plan or not plan.current or plan.current.id ~= id or (paths.resolve(path) or path) ~= plan.path then return nil end
  return plan.current.added
end

function M.words(id, outline, heading, path)
  if not plan or plan.path ~= path or not id or not plan.states[id] then return nil, false end
  local shown, found, count = plan.shown[id], question.heading(outline, id)
  if count > 1 and not (shown and shown.wins) or count == 1 and found ~= heading then return nil, false end
  return shown, true
end

function M.paused_id(path)
  if not plan or plan.path ~= path then return nil end
  for id, each in pairs(plan.shown) do if each.wins then return id end end
end

function M.is_armed() return plan ~= nil end

function M.status()
  if not plan then return nil end
  return { path = plan.path, current = plan.current and plan.current.id, rest = vim.tbl_map(function(step) return step.id end, plan.rest),
    finished = vim.tbl_map(function(each) return each.id end, plan.finished_order), shown = plan.shown, leaving = plan.leaving ~= nil }
end

function M.define(given)
  kit = given
  agents.set_plan({ on_start = on_start, on_run = on_run, keeps_state = keeps_state, added_text = added_text,
    after_end = after_end, other_at_work = other_beside })
  kit.define("agent_plan", { "mp" }, "let agents work through the plan", M.start)
  kit.define("agent_plan_end", { "mx" }, "end the plan", M.stop)
end

return M
