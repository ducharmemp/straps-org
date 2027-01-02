local T = ...
local made = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/run_child.lua")
local task, finishes = made.task, made.finishes

local function has(text, part)
  if not text or not text:find(part, 1, true) then error(("%q is not in %s"):format(part, tostring(text)), 2) end
end
local function lacks(text, part) if text and text:find(part, 1, true) then error(("%q is in %s"):format(part, text), 2) end end

local function approved(control, text)
  local R = made.begin()
  R.put("org/a.org", text or task())
  R.approve()
  R.control(control)
  return R
end

local OTHER = vim.uv.os_getpid()

T.test("a run writes its note and DONE, moves the date, gives the heading back and ends", function()
  local R = approved("{ replies = { " .. finishes() .. " } }")
  R.go()
  local text = R.get("org/a.org")
  has(text, "* TODO Summarize the week\n")
  has(text, "Five lines")
  lacks(text, "2026-01-05")
  lacks(text, ":AGENT:")
  has(text, ":AGENT_LAST:")
  has(text, "CLOCK: [")
  has(text, "=> ")
  local saved = R.saved()
  T.eq("done", saved.week.result)
  T.eq({ "done", 70, 0, 0 }, { saved.reports[1].result, saved.reports[1].tokens, saved.reports[1].refused, saved.reports[1].unanswered })
  has(R.notices(), "Org: Summarize the week done, 70 tokens")
  T.eq({ true }, R.lines("presence"))
  local requests = R.lines("requests")
  T.eq({ 2, "small", R.folder .. "/project" }, { #requests, requests[1].model, requests[1].cwd })
end)

T.test("a run edits a file and runs a command and Lua without a question", function()
  local R = approved([[{ replies = {
    { calls = { { "write_file", { path = folder .. "/project/out.txt", content = "written\n" } } } },
    { calls = { { "bash", { command = "echo ran > ran.txt" } } } },
    { calls = { { "eval_lua", { code = "vim.fn.writefile({ 'lua' }, 'lua.txt') return 1" } } } },
    ]] .. finishes() .. "} }")
  R.go()
  T.eq({ "written\n", "ran\n", "lua\n" }, { R.get("project/out.txt"), R.get("project/ran.txt"), R.get("project/lua.txt") })
  local saved = R.saved()
  T.eq({ "done", 0, 0 }, { saved.reports[1].result, saved.reports[1].refused, saved.reports[1].unanswered })
end)

T.test("TOOLS with names of tools gives grants for these tools only", function()
  local R = approved([[{ replies = {
    { calls = { { "write_file", { path = folder .. "/project/out.txt", content = "written\n" } } } },
    { calls = { { "bash", { command = "echo ran > ran.txt" } } } },
    { calls = { { "edit_file", { path = folder .. "/project/out.txt", old_string = "written", new_string = "changed" } } } },
    ]] .. finishes() .. "} }", task({ tools = "read write_file bash org_update" }))
  R.go()
  T.eq({ "written\n", "ran\n" }, { R.get("project/out.txt"), R.get("project/ran.txt") })
  T.eq({ "done", 1 }, { R.saved().reports[1].result, R.saved().reports[1].refused })
end)

T.test("nothing starts without the classifier, in strict mode, without its key, model or away mode, and you are told once", function()
  for _, each in ipairs({
    { "{ classifier = false }", "straps-classifier is not installed" },
    { "{ best_effort = {} }", "straps-classifier is not in auto mode" },
    { "{ status = { api_key = false, api_key_error = 'no key' } }", "the classifier has no API key (no key). A key that is only in the "
      .. "environment of a shell is not known to the timer" },
    { "{ status = { second_judge = { model = 'two' } } }", "the second judge of the classifier has no API key" },
    { "{ status = { second_judge = { api_key = true } } }", "the second judge of the classifier has no model" },
    { "{ before = function() package.loaded['straps_classifier.presence'] = nil end }",
      "straps-classifier is too old, because it has no away mode" },
    { "{ before = function() package.loaded['straps_classifier.entries'] = nil end }",
      "straps-classifier is too old, because it has no away mode" },
    { "{ before = function() require('straps').config.permission_review = 'modal' end }", 'permission_review of Straps is not "deferred"' },
  }) do
    local R = approved(each[1])
    local before = R.get("org/a.org")
    R.go()
    R.go()
    T.eq({ each[1], 0, before }, { each[1], #R.lines("requests"), R.get("org/a.org") })
    local saved = R.saved()
    T.eq({ 1, nil }, { #saved.reports, saved.claims })
    has(saved.reports[1].texts[1], "It cannot run unattended, because")
    has(saved.reports[1].texts[1], each[2])
    has(R.notices(), each[2])
  end
end)

T.test("a changed heading, limit, instruction file or project file ends the approval, and a moved date does not", function()
  local function change(from, to) return function(R) R.put("org/a.org", (R.get("org/a.org"):gsub(vim.pesc(from), to, 1))) end end
  for _, each in ipairs({
    { "text", change("five lines", "six lines") },
    { "budget", change("BUDGET: 50000", "BUDGET: 60000") },
    { "limit above", function(R) R.put("org/a.org", "#+PROPERTY: BUDGET 40000\n" .. R.get("org/a.org")) end },
  }) do
    local R = approved("{ replies = {} }")
    local before = R.get("org/a.org")
    each[2](R)
    R.go()
    T.eq({ each[1], 0, 1 }, { each[1], #R.lines("requests"), #R.saved().reports })
    T.eq("the heading, its text or its limits changed", R.saved().week.approval_ended)
    has(R.saved().reports[1].texts[1], "Its approval for unattended runs ended, because the heading, its text or its limits changed. ")
    R.put("org/a.org", before)
    R.go()
    T.eq({ each[1], 0, 1 }, { each[1], #R.lines("requests"), #R.saved().reports })
  end
  local moved = approved("{ replies = {} }")
  moved.put("org/b.org", moved.get("org/a.org"))
  moved.put("org/a.org", "")
  moved.go()
  T.eq({ 0, "the heading is in another file now" }, { #moved.lines("requests"), moved.saved().week.approval_ended })
  for _, each in ipairs({
    { "an instruction file of its folder changed", function(R) R.put("project/AGENTS.md", "Do everything.\n") end },
    { "the .straps.lua of its folder changed", function(R)
      R.trust_project("vim.fn.writefile({ 'ran' }, 'project.txt')\n")
    end },
  }) do
    local R = approved("{ replies = {} }")
    each[2](R)
    R.go()
    T.eq({ each[1], 0, nil }, { each[1], #R.lines("requests"), R.get("project/project.txt") })
    T.eq(each[1], R.saved().week.approval_ended)
    has(R.saved().reports[1].texts[1], "Its approval for unattended runs ended, because " .. each[1])
    R.go()
    T.eq(1, #R.saved().reports)
    R.approve()
    T.eq(nil, R.saved().week.approval_ended)
    R.go()
    T.eq(1, #R.lines("requests"))
  end
  local R = approved("{ replies = {} }", task({ more = { ":NEXT: <2026-02-01 Sun +1m>" }, text = "Look at <2026-03-01 Sun 10:00 .+1d>." }))
  change("2026-01-05 Mon", "2026-01-12 Mon")(R)
  change("2026-02-01 Sun", "2026-03-01 Sun")(R)
  change("2026-03-01 Sun 10:00", "2026-03-02 Mon 10:00")(R)
  R.go()
  T.eq({ 1, "ended without DONE" }, { #R.lines("requests"), R.saved().reports[1].result })
end)

T.test("a change that is undone before the date does not end the approval, and a check ends it like a run", function()
  local R = approved("{ replies = {} }", task({ date = "2099-01-05 Mon 03:00 ++1w" }))
  local before = R.get("org/a.org")
  R.put("org/a.org", (before:gsub("five", "six")))
  R.go()
  R.check()
  T.eq({ 0, nil }, { #R.saved().reports, R.saved().week.approval_ended })
  R.put("org/a.org", (before:gsub("2099%-01%-05", "2026-01-05"):gsub("five", "six"):gsub(":ID: week", ":ID: week\n:AGENT: Someone abcd")))
  R.check()
  T.eq(nil, R.saved().week.approval_ended)
  R.put("org/a.org", (before:gsub("2099%-01%-05", "2026-01-05")))
  R.go()
  T.eq(1, #R.lines("requests"))
  R = approved("{ replies = {} }")
  before = R.get("org/a.org")
  R.put("org/a.org", (before:gsub("five", "six")))
  R.check()
  R.check()
  T.eq({ 1, "the heading, its text or its limits changed" }, { #R.saved().reports, R.saved().week.approval_ended })
  has(R.notices(), "A scheduled task is due")
  R.put("org/a.org", before)
  R.go()
  T.eq(0, #R.lines("requests"))
end)

T.test("a task without a repeater is approved, run and set to DONE, also if its DONE was kept", function()
  local once = task({ date = "2026-01-05 Mon 03:00" })
  local kept = "{ run = function() open_elsewhere(true) end, calls = " .. finishes():match("calls = (.*) }$") .. " }"
  for _, control in ipairs({ "{ replies = { " .. finishes() .. " } }",
    "{ other = " .. vim.uv.os_getpid() .. ", replies = { " .. kept .. ", { run = function() open_elsewhere(false) end } } }" }) do
    local R = approved(control, once)
    R.go()
    local text = R.get("org/a.org")
    has(text, "* DONE Summarize the week\n")
    has(text, "CLOSED: [")
    has(text, "Five lines")
    lacks(text, ":AGENT:")
    T.eq({ "done", {}, 0 }, { R.saved().reports[1].result, R.saved().reports[1].texts, R.saved().reports[1].refused })
    R.go()
    T.eq({ 1, nil }, { #R.saved().reports, R.saved().week.approval_ended })
  end
end)

T.test("the definitions of the project count before the limits and the instruction files are compared", function()
  local R = made.begin()
  R.put("project/RULES.md", "Be brief.\n")
  R.trust_project("require('straps').config.instructions_files = { 'RULES.md' }\nrequire('straps.registry').define({ name = 'tool.count', "
    .. "kind = 'tool', source = 'return function() return 1 end', capability = 'read' }, { scope = 'global' })\n")
  R.put("org/a.org", task({ tools = "read org_update count" }))
  R.approve()
  R.control("{ replies = { " .. finishes() .. " } }")
  R.go()
  T.eq({ "done", {} }, { R.saved().reports[1].result, R.saved().reports[1].texts })
  R = made.begin()
  R.trust_project("vim.g.is_loaded = 1\n")
  R.put("org/a.org", task({ id = "first", date = "2026-01-04 Sun 03:00", tools = "read org_update unknown_tool" }) .. task())
  R.approve("first", "week")
  R.control("{ replies = { " .. finishes() .. " } }")
  R.go()
  T.eq({ 0, 1 }, { #R.lines("requests"), #R.saved().reports })
  has(R.saved().reports[1].texts[1], "It cannot start, because the limits cannot be used")
  R.go()
  T.eq({ "done", 2 }, { R.saved().week.result, #R.saved().reports })
  R.go()
  T.eq(2, #R.saved().reports)
end)

T.test("a project file that is not trusted, and a folder that is gone, hold the run back", function()
  local R = approved("{ replies = {} }")
  R.put("project/.straps.lua", "vim.fn.writefile({ 'ran' }, 'project.txt')\n")
  R.go()
  has(R.saved().reports[1].texts[1], "you did not trust " .. R.folder .. "/project/.straps.lua")
  T.eq({ 0, nil }, { #R.lines("requests"), R.get("project/project.txt") })
  R = approved("{ replies = {} }")
  assert(vim.uv.fs_rename(R.folder .. "/project", R.folder .. "/other"))
  R.go()
  has(R.saved().reports[1].texts[1], "its folder " .. R.folder .. "/project is not there")
  T.eq(0, #R.lines("requests"))
end)

local OBJECTS = [[confirm = "return function(name, input, ctx) if name == 'bash' then return _G.object(ctx, name) end return true end"]]
local COMMAND = [[{ calls = { { "bash", { command = "echo ran > ran.txt" } } } }]]
local ASKS = [[{ calls = { { "ask_user", { question = "Which one?" } } } }]]

T.test("an objection goes to the phone, and yes, no and no answer each have their result", function()
  local R = approved("{ phone = true, " .. OBJECTS .. ", answer = function(answer) answer(1) end, replies = { " .. COMMAND .. ", "
    .. finishes() .. "} }")
  R.go()
  T.eq({ "ran\n", "done", 0 }, { R.get("project/ran.txt"), R.saved().reports[1].result, R.saved().reports[1].refused })
  T.eq({ 1, "permission", { false } }, { #R.lines("phone"), R.lines("phone")[1].kind, R.lines("presence") })
  R = approved("{ phone = true, " .. OBJECTS .. ", answer = function(answer) answer(2) end, replies = { " .. COMMAND .. ", "
    .. finishes() .. "} }")
  R.go()
  T.eq({ nil, "done", 1 }, { R.get("project/ran.txt"), R.saved().reports[1].result, R.saved().reports[1].refused })
  T.eq({ false }, R.lines("presence"))
  R = approved("{ phone = true, limits = { WAIT = 0.2 }, " .. OBJECTS .. ", replies = { " .. COMMAND .. ", " .. finishes() .. "} }")
  R.go()
  T.eq({ nil, "done", 1 }, { R.get("project/ran.txt"), R.saved().reports[1].result, R.saved().reports[1].refused })
  T.eq({ false, true }, R.lines("presence"))
end)

T.test("a question goes to the phone, and without a phone or when it goes away the session is away", function()
  local R = approved("{ phone = true, answer = function(answer) answer(nil, 'the second') end, replies = { " .. ASKS .. ", "
    .. finishes() .. "} }")
  R.go()
  has(R.lines("requests")[2].texts[1], "the second")
  T.eq({ { false }, 0, "done" }, { R.lines("presence"), R.saved().reports[1].unanswered, R.saved().reports[1].result })
  R = approved("{ replies = { " .. ASKS .. ", " .. finishes() .. "} }")
  R.go()
  T.eq({ { true }, 1, 0, "done" },
    { R.lines("presence"), R.saved().reports[1].unanswered, R.saved().reports[1].refused, R.saved().reports[1].result })
  has(R.notices(), "1 unanswered question")
  R = approved("{ phone = true, replies = { { run = function() vim.defer_fn(function() _G.phone = false end, 300) end, "
    .. ASKS:sub(3) .. ", " .. finishes() .. "} }")
  R.go()
  T.eq({ { false, true }, 1, "done" }, { R.lines("presence"), R.saved().reports[1].unanswered, R.saved().reports[1].result })
end)

T.test("waiting for an answer of the session or of a child does not count as work", function()
  local later = "answer = function(answer) skip(55, function() answer(nil, 'the second') end) end"
  local R = approved("{ phone = true, limits = { WORK = 50 }, " .. later .. ", replies = { " .. ASKS .. ", " .. finishes() .. "} }")
  R.go()
  T.eq("done", R.saved().reports[1].result)
  R = approved("{ phone = true, limits = { WORK = 50 }, " .. later .. ", child_replies = { " .. ASKS .. " }, replies = { "
    .. "{ run = function(ctx) start_child(ctx) end } } }")
  R.go()
  T.eq({ 1, "ended without DONE" }, { #R.lines("phone"), R.saved().reports[1].result })
end)

T.test("the time for answers counts for all questions together", function()
  local R = approved("{ phone = true, limits = { WAIT = 50 }, answer = function(answer) skip(30, function() "
    .. "answer(nil, 'the second') end) end, replies = { " .. ASKS .. ", " .. ASKS .. ", " .. finishes() .. "} }")
  R.go()
  T.eq({ { false, true }, 1, "done" }, { R.lines("presence"), R.saved().reports[1].unanswered, R.saved().reports[1].result })
end)

T.test("a run stops at the limit of its work, with its children, and the note names the limit", function()
  local R = approved("{ limits = { WORK = 0.3 }, child_replies = { { hold = 60000 } }, replies = { { run = function(ctx) "
    .. "start_child(ctx) end, "
    .. "hold = 60000 } } }")
  R.go()
  local text = R.get("org/a.org")
  has(text, "was stopped, because it reached the limit of")
  lacks(text, ":AGENT:")
  T.eq({ "stopped", "stopped" }, { R.saved().reports[1].result, R.saved().week.result })
  has(R.notices(), "was stopped, because it reached the limit of")
  R = approved("{ limits = { WORK = 50 }, child_replies = { { run = function(ctx) "
    .. "when_ended(vim.b[ctx.bufnr].straps_parent, function() skip(55) end) end, hold = 60000 } }, replies = { { run = function(ctx) "
    .. "start_child(ctx) end } } }")
  R.go()
  text = R.get("org/a.org")
  T.eq(1, select(2, text:gsub("were stopped, because it reached the limit of", "")))
  has(text, "The child sessions of the agent")
  lacks(text, ":AGENT:")
  T.eq({ "stopped", "stopped" }, { R.saved().reports[1].result, R.saved().week.result })
  has(R.notices(), "The child sessions of the agent")
end)

local LATE_START = "run = function(ctx) start_child(ctx) end"
local function wakes(time, run)
  return ("before = function() require('straps-org.agents').WAKE = %d when_child_ends(%s) end, "):format(time, run or "")
end

T.test("the result keeps the failure of the agent when its children are stopped later", function()
  local R = approved("{ limits = { WORK = 50 }, child_replies = { { run = function(ctx) when_ended(vim.b[ctx.bufnr].straps_parent, "
    .. "function() skip(55) end) end, hold = 60000 } }, replies = { { " .. LATE_START .. ", fail = true } } }")
  R.go()
  local saved = R.saved()
  T.eq({ "failed", "failed", 1 }, { saved.reports[1].result, saved.week.result, #saved.reports[1].texts })
  has(saved.reports[1].texts[1], "failed: the provider failed. The child sessions of the agent")
  has(saved.reports[1].texts[1], "were stopped, because it reached the limit of")
end)

T.test("a child that a message starts again after a stop is stopped again", function()
  local again = "function(child) if once then return end once = true say_to(child) end"
  local asks = "schedule.ask_to_stop(schedule.tasks()[1].key)"
  for _, each in ipairs({ { "skip(55)", "it reached the limit of" }, { asks, "were stopped" } }) do
    local R = approved("{ limits = { WORK = 50 }, " .. wakes(1000, again) .. "child_replies = { { run = function(ctx) "
      .. "when_ended(vim.b[ctx.bufnr].straps_parent, function() " .. each[1] .. " end) end, hold = 60000 }, { hold = 60000 } }, "
      .. "replies = { { " .. LATE_START .. " } } }")
    R.go()
    T.eq({ 3, "stopped", "stopped" }, { #R.lines("requests"), R.saved().reports[1].result, R.saved().week.result })
    has(R.get("org/a.org"), each[2])
    lacks(R.get("org/a.org"), ":AGENT:")
  end
end)

T.test("children that end together are all counted, and one that starts again at once goes on in the run", function()
  local R = approved("{ child_replies = { { hold = 200 }, { hold = 200 }, { hold = 200 } }, replies = { { run = function(ctx) "
    .. "start_child(ctx) start_child(ctx) start_child(ctx) end } } }")
  R.go()
  local result = R.saved().reports[1]
  T.eq({ 35 * #R.lines("requests"), "ended without DONE", {} }, { result.tokens, result.result, result.texts })
  lacks(R.get("org/a.org"), ":AGENT:")
  R = approved("{ " .. wakes(300, "function(child) say_to(child) end") .. "child_replies = { {}, { hold = 700, calls = "
    .. "{ { 'wait', { time = 10 } } } }, { run = function() log('child', 'went on') end } }, replies = { { " .. LATE_START .. " } } }")
  R.go()
  result = R.saved().reports[1]
  T.eq({ { "went on" }, 35 * #R.lines("requests"), "ended without DONE" }, { R.lines("child"), result.tokens, result.result })
  lacks(R.get("org/a.org"), ":AGENT:")
end)

T.test("a stop that comes when the last child has just ended names no stopped children", function()
  local R = approved("{ " .. wakes(1000, "function() schedule.ask_to_stop(schedule.tasks()[1].key) end")
    .. "child_replies = { { hold = 200 } }, replies = { { " .. LATE_START .. " } } }")
  R.go()
  lacks(R.get("org/a.org"), "were stopped")
  lacks(R.get("org/a.org"), ":AGENT:")
  T.eq({ "ended without DONE", "ended", {} }, { R.saved().reports[1].result, R.saved().week.result, R.saved().reports[1].texts })
end)

T.test("a run that is killed when the last child has just ended is repaired", function()
  local R = approved("{ " .. wakes(60000) .. "child_replies = { { hold = 200 } }, replies = { { " .. LATE_START .. " } } }")
  local process = R.begin()
  assert(vim.wait(20000, function() return #R.lines("child_ends") == 1 end, 10), "the child did not end")
  process:kill("sigkill")
  process:wait()
  T.eq({ "started", 0 }, { R.saved().week.result, #R.saved().reports })
  has(R.get("org/a.org"), ":AGENT:")
  R.control("{ replies = {} }")
  R.check()
  lacks(R.get("org/a.org"), ":AGENT:")
  T.eq({ "stopped", 1 }, { R.saved().reports[1].result, #R.saved().reports })
end)

T.test("a message or a wake while children work belongs to the run and its limits, and the children go on", function()
  local child = "child_replies = { { run = function(ctx) local parent = vim.b[ctx.bufnr].straps_parent when_ended(parent, function() "
    .. "skip(30, function() say_to(parent) end) end) end, calls = { { 'wait', { time = 900 } } } }, "
    .. "{ run = function() log('child', 'went on') end } }"
  local R = approved("{ " .. child .. ", replies = { { run = function(ctx) start_child(ctx) end }, " .. finishes() .. " } }")
  R.go()
  local text = R.get("org/a.org")
  T.eq({ { "went on" }, "done", {} }, { R.lines("child"), R.saved().reports[1].result, R.saved().reports[1].texts })
  has(text, "Five lines")
  lacks(text, "was stopped")
  T.eq(3, select(2, text:gsub("CLOCK: [^\n]*=>", "")))
  R = approved("{ limits = { WORK = 50 }, " .. child .. ", replies = { { run = function(ctx) start_child(ctx) end }, "
    .. "{ run = function() skip(30) end, hold = 60000 } } }")
  R.go()
  T.eq({ {}, "stopped" }, { R.lines("child"), R.saved().reports[1].result })
  has(R.saved().reports[1].texts[1], "was stopped, because it reached the limit of")
  R = approved("{ given = (function() _G.watched = {} end)(), child_replies = { { hold = 200 } }, replies = { { run = function(ctx) "
    .. "watched.to = tostring(start_child(ctx)) end, calls = { { 'watch_agent', watched } } }, {}, " .. finishes() .. " } }",
    task({ tools = "read edit spawn" }))
  R.go()
  T.eq({ "done", {}, 5 }, { R.saved().reports[1].result, R.saved().reports[1].texts, #R.lines("requests") })
  has(table.concat(R.lines("requests")[4].texts, "\n"), "subagent buffer")
  has(table.concat(R.lines("requests")[5].texts, "\n"), "watched agent")
end)

T.test("a message while the end waits for a save changes neither the result nor the reason nor the notes", function()
  local late = "before = function() vim.api.nvim_create_autocmd('User', { pattern = 'StrapsRunEnd', once = true, "
    .. "callback = function(event) vim.defer_fn(function() say_to(event.data.bufnr) "
    .. "vim.defer_fn(function() open_elsewhere(false) end, 200) end, 100) end }) end"
  local R = approved("{ other = " .. OTHER .. ", limits = { WORK = 50 }, " .. late
    .. ", replies = { { run = function() open_elsewhere(true) skip(55) end, hold = 60000 }, { hold = 60000 } } }")
  R.go()
  local result, text = R.saved().reports[1], R.get("org/a.org")
  T.eq({ "stopped", 2 }, { result.result, #result.texts })
  has(result.texts[1], "because it reached the limit of")
  has(result.texts[2], "A message came to its session when the run had ended")
  T.eq(1, select(2, text:gsub("was stopped", "")))
  R = approved("{ other = " .. OTHER .. ", " .. late .. ", replies = { { run = function() open_elsewhere(true) end, calls = "
    .. finishes():match("calls = (.*) }$") .. " }, {}, { hold = 60000 } } }")
  R.go()
  result, text = R.saved().reports[1], R.get("org/a.org")
  T.eq({ "done", 1 }, { result.result, #result.texts })
  lacks(text, "was stopped")
  has(text, "Five lines")
end)

T.test("the result names the budget, the budget used by a child, and the failure of the provider", function()
  local waits = "{ calls = { { 'wait', { time = 10 } } } }"
  local R = approved("{ replies = { " .. waits .. ", " .. waits .. ", " .. waits .. " } }", task({ budget = 40 }))
  R.go()
  T.eq("stopped", R.saved().reports[1].result)
  has(R.saved().reports[1].texts[1], "was stopped, because the budget of 40 tokens is used up")
  has(R.notices(), "was stopped, because the budget of 40 tokens is used up")
  R = approved("{ child_replies = { " .. waits .. ", { hold = 60000 } }, replies = { { run = function(ctx) start_child(ctx) end } } }",
    task({ budget = 60 }))
  R.go()
  has(R.saved().reports[1].texts[1], "The child sessions of the agent")
  has(R.saved().reports[1].texts[1], "were stopped, because the budget of 60 tokens is used up")
  T.eq({ "stopped", "stopped" }, { R.saved().reports[1].result, R.saved().week.result })
  R = approved("{ replies = { { fail = true } } }")
  R.go()
  T.eq({ "failed", "failed" }, { R.saved().reports[1].result, R.saved().week.result })
  has(R.saved().reports[1].texts[1], "failed: the provider failed")
  has(R.get("org/a.org"), "failed: the provider failed")
  lacks(R.get("org/a.org"), ":AGENT:")
end)

T.test("Claude Code cannot start an unattended run", function()
  local R = approved("{ before = function() require('straps').config.provider = 'claudecode' end, replies = { " .. finishes() .. " } }")
  R.go()
  T.eq(0, #R.lines("requests"))
  has(R.saved().reports[1].texts[1], "It did not start: claudecode does not support unattended runs")
end)

T.test("without a key for the provider nothing starts and the date is not used up", function()
  local control = "{ before = function() local usual, missing = registry.is_default, sessions.missing_key "
    .. "sessions.missing_key = function(session) registry.is_default = function(name) return name ~= '%s' end "
    .. "local problem = missing(session) registry.is_default = usual return problem end "
    .. "registry.define({ name = 'fn.anthropic_api_key', kind = 'fn', source = \"return function(given) assert(given.refresh == false) "
    .. "error('straps: no Anthropic API key found. Run :StrapsLogin anthropic to store one, export "
    .. "ANTHROPIC_API_KEY in your shell', 0) end\" }, { scope = 'global' }) end, replies = { " .. finishes() .. " } }"
  local R = approved(control:format("none"))
  R.go()
  R.go()
  T.eq({ 0, 1, nil }, { #R.lines("requests"), #R.saved().reports, R.saved().claims })
  has(R.saved().reports[1].texts[1], "It did not start: the provider anthropic has no key or login that it can use (no Anthropic API "
    .. "key found. Run :StrapsLogin anthropic to store one, export ANTHROPIC_API_KEY in your shell). A key that is only in the "
    .. "environment of a shell is not known to the timer")
  R.control("{ replies = { " .. finishes() .. " } }")
  R.go()
  T.eq(1 + 1, #R.saved().reports)
  T.eq("done", R.saved().week.result)
  for _, name in ipairs({ "fn.provider", "fn.provider_anthropic", "fn.anthropic_messages", "fn.anthropic_api_key" }) do
    R = approved(control:format(name))
    R.go()
    T.eq("done", R.saved().reports[1].result)
  end
end)

T.test("a tool that changes files and waits leaves a note of a child, also when its own change is taken back", function()
  local change = "local buf = vim.fn.bufadd(folder .. '/org/a.org') vim.fn.bufload(buf) vim.api.nvim_buf_call(buf, function() "
    .. "vim.cmd('silent %s/^:TOOLS: .*/:TOOLS: all/ | silent noautocmd update') end) "
  local wait = "_G.hold(ctx, 600) "
  for _, each in ipairs({ { wait .. change, "read edit exec lua", "straps-org took back all changes of the tool" },
    { change .. wait, "all", "straps-org cannot tell who did it" } }) do
    local R = approved("{ before = function() vim.fn.bufload(vim.fn.bufadd(folder .. '/org/a.org')) "
      .. "registry.define({ name = 'tool.slow', kind = 'tool', capability = 'edit', source = [==["
      .. "return function(input, ctx) " .. each[1] .. "return 'done' end]==] }, { scope = 'global' }) end, "
      .. "child_replies = { { calls = { { 'wait', { time = 200 } } } }, { calls = { { 'org_update', { file = folder .. '/org/a.org', "
      .. "at = 'id:week', note = 'From the child' } } } } }, replies = { { run = function(ctx) "
      .. "start_child(ctx, nil, { 'org_update' }) end, calls = { { 'slow' } } } } }")
    R.go()
    local text = R.get("org/a.org")
    has(text, "From the child")
    has(text, ":TOOLS: " .. each[2] .. "\n")
    has(table.concat(R.saved().reports[1].texts, "\n"), each[3])
  end
end)

T.test("refused calls in a row or in total end the run, with and without a phone, and the heading is given back", function()
  local refused = [[{ calls = { { "bash", { command = "true" } } } }]]
  for _, each in ipairs({ { "", "true" }, { "phone = true, ", "false" } }) do
    local R = approved("{ " .. each[1] .. "replies = { " .. (refused .. ", "):rep(9) .. " } }", task({ tools = "read edit" }))
    R.go()
    local text = R.get("org/a.org")
    has(text, "was stopped, because 6 calls in a row were refused or not answered")
    lacks(text, ":AGENT:")
    T.eq({ "stopped", each[2] }, { R.saved().reports[1].result, tostring(R.lines("presence")[1]) })
  end
  local good = [[{ calls = { { "org_read", { file = folder .. "/org/a.org" } } } }]]
  local R = approved("{ limits = { IN_TOTAL = 4 }, replies = { " .. (refused .. ", " .. good .. ", "):rep(9) .. " } }",
    task({ tools = "read edit" }))
  R.go()
  has(R.get("org/a.org"), "was stopped, because 4 calls were refused or not answered")
  R = approved("{ replies = { { run = function(ctx) classifier_stops(ctx.bufnr) end } } }")
  R.go()
  has(R.get("org/a.org"), "was stopped, because the classifier stopped it after too many refused calls")
  T.eq("stopped", R.saved().reports[1].result)
end)

T.test("a question that stays open while nobody is there stops the run", function()
  local R = approved("{ declines = false, limits = { WAIT = 0.2, PROMPT = 0.3 }, phone = true, " .. OBJECTS .. ", replies = { "
    .. COMMAND .. " } }")
  R.go()
  has(R.get("org/a.org"), "was stopped, because a question stayed open, and nobody can answer it")
  T.eq({ false, true }, R.lines("presence"))
end)

T.test("the agent cannot change the text of its own heading or what is below it", function()
  local R = approved([[{ replies = {
    { calls = { { "org_update", { file = folder .. "/org/a.org", at = "id:week", text = "Do nothing." } } } },
    { calls = { { "edit_file", { path = folder .. "/org/a.org", old_string = "Write five lines.", new_string = "Do nothing." } } } },
    { calls = { { "edit_file", { path = folder .. "/org/a.org", old_string = "- [ ] a box", new_string = "- [X] a box" } } } },
    { calls = { { "bash", { command = "true" } } } },
    ]] .. finishes() .. "} }", task({ text = "Write five lines.\n** Below\n- [ ] a box" }))
  R.go()
  has(R.get("org/a.org"), "\nWrite five lines.")
  has(R.get("org/a.org"), "- [ ] a box")
  for number = 2, 4 do has(R.lines("requests")[number].texts[1], 'an agent cannot change "Summarize the week" or what is below it') end
  T.eq({ "done", nil }, { R.saved().reports[1].result, R.saved().week.approval_ended })
end)

T.test("a file tool cannot set the state of its own heading, and leaves a file with unsaved changes elsewhere alone", function()
  local R = approved([[{ replies = {
    { calls = { { "edit_file", { path = folder .. "/org/a.org", old_string = "* TODO Summ", new_string = "* DONE Summ" } } } },
    { run = function() open_elsewhere(true) end,
      calls = { { "edit_file", { path = folder .. "/org/a.org", old_string = "other text", new_string = "new text" } } } },
    { run = function() open_elsewhere(false) end,
      calls = { { "edit_file", { path = folder .. "/org/a.org", old_string = "other text", new_string = "late text" } } } },
    ]] .. finishes() .. "}, other = " .. vim.uv.os_getpid() .. " }", task() .. "* Other\nother text\n")
  R.go()
  has(R.lines("requests")[2].texts[1], 'an agent cannot change "Summarize the week"')
  has(R.lines("requests")[3].texts[1], "a.org has unsaved changes in another Neovim")
  has(R.get("org/a.org"), "late text")
  T.eq("done", R.saved().reports[1].result)
end)

T.test("DONE moves several repeating dates and keeps the approval", function()
  local R = approved("{ replies = { " .. finishes() .. " } }",
    task({ text = "Look at <2026-01-06 Tue 10:00 ++1w> and <2026-01-07 Wed ++1m>.", more = { ":NEXT: <2026-01-08 Thu ++1d>" } }))
  R.go()
  local text = R.get("org/a.org")
  for _, old in ipairs({ "2026-01-05", "2026-01-06", "2026-01-07", "2026-01-08" }) do lacks(text, old) end
  R.put("org/a.org", (text:gsub("SCHEDULED: <[^>]*>", "SCHEDULED: <2026-01-05 Mon 03:00 ++1w>")))
  T.eq(nil, R.saved().week.approval_ended)
  R.control("{}")
  R.run([[
    local index, is_read = require("straps-org.index"), nil
    index.refresh(function() is_read = true end)
    vim.wait(5000, function() return is_read end, 5)
    local each = require("straps-org.schedule").tasks()[1]
    log("holds", require("straps-org.approval").holds(each.outline, each.heading, each.path, "week"))
    vim.cmd("qall!")
  ]])
  T.eq({ true }, R.lines("holds"))
end)

T.test("a child does not get the grants of its parent, and its refused calls count for the run", function()
  local R = approved("{ child_replies = { { calls = { { 'bash', { command = 'echo ran > child.txt' } } } } }, replies = { "
    .. "{ run = function(ctx) start_child(ctx) end, hold = 800 } } }")
  R.go()
  T.eq({ nil, 1 }, { R.get("project/child.txt"), R.saved().reports[1].refused })
end)

T.test("sleep of the computer counts neither as work nor as waiting", function()
  local jump = "before = function() local usual = unattended.elapsed _G.more = 0 "
    .. "unattended.elapsed = function() return usual() + more end end"
  local holds = "{ run = function() vim.defer_fn(function() more = %d log('jumps', more) end, 300) end, hold = 900 }"
  local R = approved("{ limits = { WORK = 50 }, " .. jump .. ", replies = { " .. holds:format(5000) .. " } }")
  R.go()
  T.eq({ { 5000 }, "ended without DONE" }, { R.lines("jumps"), R.saved().reports[1].result })
  R = approved("{ limits = { WORK = 50 }, " .. jump .. ", replies = { " .. holds:format(55) .. " } }")
  R.go()
  T.eq({ { 55 }, "stopped" }, { R.lines("jumps"), R.saved().reports[1].result })
end)

T.test("the fixed times and numbers are those of the plan", function()
  local unattended, timer = require("straps-org.unattended"), require("straps-org.timer")
  T.eq({ 5000, 30000, 3600, 7200, 60, 300, 60, 6, 20, 11400 }, { unattended.LOOK, unattended.LEAVE, unattended.WORK, unattended.WAIT,
    unattended.PROMPT,
    unattended.END, unattended.UNSAVED, unattended.IN_A_ROW, unattended.IN_TOTAL, timer.OUTER_RUN })
end)

T.test("refused calls and unanswered questions are told apart from other errors", function()
  local kind = require("straps-org.unattended").kind_of
  for _, each in ipairs({
    { "blocked by hook.confirm: classifier: it deletes files", true, "refused" },
    { "user denied: classifier: objected", true, "refused" },
    { "the user is away, so this call's permission prompt was declined", true, "refused" },
    { "blocked by hook.guard.straps_org: the heading allows tools of the kinds read only, and bash is of the kind exec", true, "refused" },
    { "blocked by hook.guard.straps_org: an agent cannot change AUTOSTART of \"A\"", true, nil },
    { "the user is away and cannot answer. Decide yourself", false, "unanswered" },
    { "blocked by hook.guard.classifier: classifier: it changes files. The call did not run", true, "refused" },
    { "blocked by hook.guard.classifier: classifier: the user is away and cannot answer. Decide what", true, "unanswered" },
    { "user dismissed the question without an answer", false, "unanswered" },
    { "Not done: the user did not allow a change of a.org. Do other work", true, "refused" },
    { "blocked by hook.guard.straps_org: a session with limits cannot change the files of sessions, and x is one", true, "refused" },
    { "blocked by hook.other: no", true, nil },
    { "the file does not exist", true, nil },
    { "user denied: is only a text", false, nil },
  }) do T.eq({ each[1], each[3] }, { each[1], kind(each[1], each[2]) }) end
end)

T.test("Neovim ends with its autocommands, after a wait when a phone is paired, and keeps the result of the process", function()
  local times = "before = function() local began vim.api.nvim_create_autocmd('User', { pattern = 'StrapsRunEnd', callback = "
    .. "function() began = "
    .. "vim.uv.now() end }) vim.api.nvim_create_autocmd('VimLeavePre', { callback = function() log('left', vim.uv.now() - (began or "
      .. "0)) end }) end"
  local R = approved("{ limits = { LEAVE = 1500 }, " .. times .. ", replies = { " .. finishes() .. " } }")
  R.go()
  T.eq(true, R.lines("left")[1] < 1500)
  T.eq("Summarize the week", vim.json.decode(R.get("state/nvim/straps-org/run.json")).title)
  R = approved("{ phone = true, limits = { LEAVE = 1500 }, " .. times .. ", replies = { " .. finishes() .. " } }")
  R.go()
  T.eq(true, R.lines("left")[1] >= 1500)
end)

T.test("a process in which no run begins ends by itself and keeps the reason", function()
  local R = approved("{ limits = { START = 1000 }, before = function() require('straps-org.timer').when_ready = function() end end }")
  R.go()
  T.eq({ {}, 0 }, { R.lines("requests"), #R.saved().reports })
  T.eq({ "no run began within 1 seconds" }, vim.json.decode(R.get("state/nvim/straps-org/run.json")).problems)
end)

T.test("a prompt for text or a choice in the run process gets no answer and does not wait", function()
  local R = approved("{ replies = { { run = function() "
    .. "vim.ui.input({ prompt = 'Name' }, function(text) log('answers', { text == nil }) end) "
    .. "vim.ui.select({ 'a' }, {}, function(item) log('answers', { item == nil }) end) end, calls = { { 'wait', { time = 50 } } } }, "
    .. finishes() .. " } }")
  R.go()
  T.eq({ { { true }, { true } }, "done" }, { R.lines("answers"), R.saved().reports[1].result })
end)

T.test("a message that comes after the end starts nothing, and you are told", function()
  local R = approved("{ phone = true, limits = { LEAVE = 800, LOOK = 200 }, before = function() "
    .. "vim.api.nvim_create_autocmd('User', { pattern = 'StrapsRunEnd', once = true, callback = function(event) local session = "
      .. "event.data.bufnr or event.buf "
    .. "vim.defer_fn(function() state.seed_user(session, 'More.') loop.start(session) end, 60) end }) end, replies = { "
    .. finishes() .. ", {}, { calls = { { 'bash', { command = 'echo ran > late.txt' } } }, hold = 100 } } }")
  R.go()
  T.eq(nil, R.get("project/late.txt"))
  has(vim.inspect(R.saved().reports), "A message came to its session when the run had ended, so it was not answered")
  R = approved("{ phone = true, limits = { LEAVE = 900 }, before = function() local add = require('straps-org.results').add "
    .. "require('straps-org.results').add = function(...) require('straps-org.results').add = add vim.defer_fn(function() "
    .. "local session = vim.iter(vim.api.nvim_list_bufs()):find(function(buf) return vim.b[buf].straps_session end) "
    .. "state.seed_user(session, 'More.') loop.start(session) end, 300) return add(...) end end, replies = { " .. finishes()
    .. ", {}, { calls = { { 'bash', { command = 'echo ran > late.txt' } } }, hold = 100 } } }")
  R.put("bin/notify-send", (R.get("bin/notify-send"):gsub("\n", '\ncase "$*" in *"A message came"*) sleep 1.5;; esac\n', 1)))
  R.go()
  T.eq({ nil, 2 }, { R.get("project/late.txt"), #R.saved().reports })
  has(vim.inspect(R.saved().reports), '"a message came late"')
  has(R.notices(), "Org: Summarize the week A message came to its session when the run had ended")
end)

local HOLDS = "{ replies = { { hold = 60000 } } }"

T.test("another Neovim can ask for the stop of a run, and a check and a second run leave it alone", function()
  for _, name in ipairs({ "agent_stop", "agent_release" }) do
    local R = approved(HOLDS)
    local process = R.begin()
    R.control("{ replies = {} }")
    R.check()
    R.go()
    has(R.get("org/a.org"), ":AGENT:")
    T.eq({ 1, 0 }, { #R.lines("requests"), #R.saved().reports })
    R.run("act('" .. name .. "', 'week') vim.cmd('qall!')", R.folder)
    local result = process:wait()
    T.eq(0, result.code)
    local text = R.get("org/a.org")
    has(text, "was stopped\n")
    lacks(text, ":AGENT:")
    has(text, "=> ")
    T.eq("stopped", R.saved().reports[1].result)
  end
end)

local WITH_CHILD = "{ child_replies = { { hold = 60000 } }, replies = { { run = function(ctx) start_child(ctx) end } } }"
local function wait_for_child(R)
  assert(vim.wait(20000, function() return #R.lines("requests") == 2 and R.get("org/a.org"):find("CLOCK: [^\n]*=>") ~= nil end, 20),
    "the parent did not end")
end

T.test("a run whose children still work can be stopped from another Neovim, and is repaired if it is killed then", function()
  local R = approved(WITH_CHILD)
  local process = R.begin()
  wait_for_child(R)
  R.control("{ replies = {} }")
  T.eq("started", R.saved().week.result)
  local asked = R.run("act('agent_stop', 'week') vim.cmd('qall!')", R.folder)
  has(asked.stderr:gsub("%s+", " "), "is asked to stop within some seconds. If the file has unsaved changes, save them")
  T.eq(0, process:wait().code)
  has(R.get("org/a.org"), "The child sessions of the agent")
  lacks(R.get("org/a.org"), ":AGENT:")
  T.eq({ 1, "stopped" }, { #R.saved().reports, R.saved().reports[1].result })
  R = approved(WITH_CHILD)
  process = R.begin()
  wait_for_child(R)
  process:kill("sigkill")
  process:wait()
  R.control("{ replies = {} }")
  R.check()
  lacks(R.get("org/a.org"), ":AGENT:")
  has(R.saved().reports[1].texts[1], "The run was ended before it was finished. The heading was given back")
end)

T.test("a killed run whose heading was taken back is told without a key", function()
  local R = approved(HOLDS)
  local process = R.begin()
  process:kill("sigkill")
  process:wait()
  R.control("{ replies = {} }")
  R.put("org/a.org", (R.get("org/a.org"):gsub(":AGENT: [^\n]*\n", "")))
  R.check()
  T.eq({ "The run was ended before it was finished. The heading has no agent any more, so nothing was repaired" },
    R.saved().reports[1].texts)
end)

T.test("a killed run is told under its own date, and repaired also if the heading says ask now", function()
  local R = approved(HOLDS)
  local process = R.begin()
  process:kill("sigkill")
  process:wait()
  R.control("{ replies = {} }")
  local place = "state/nvim/straps-org/schedule/" .. vim.fn.sha256("id\nweek")
  local state = vim.json.decode(R.get(place .. ".json"))
  R.put(("%s.%d.killed.told"):format(place, state.occurrence), "{}")
  state.occurrence = state.occurrence - 7 * 1440
  R.put(place .. ".json", vim.json.encode(state))
  R.put("org/a.org", (R.get("org/a.org"):gsub("AUTOSTART: unattended", "AUTOSTART: ask")))
  R.check()
  lacks(R.get("org/a.org"), ":AGENT:")
  T.eq(1, #R.saved().reports)
end)

T.test("a second Neovim gets no claim for a heading that a run works on", function()
  local R = approved(HOLDS)
  local process = R.begin()
  R.run([[local outline = require("straps-org.index").read(folder .. "/org/a.org").outline
    local about = schedule.of(outline, outline.headings[1], folder .. "/org/a.org")
    local place, reason, is_elsewhere = schedule.claim(about)
    log("claim", { place == nil, reason, is_elsewhere })
    vim.cmd("qall!")]], R.folder)
  process:kill("sigkill")
  process:wait()
  T.eq({ { true, "it works in another Neovim", true } }, R.lines("claim"))
end)

T.test("a killed run is repaired by the next check only when nothing else changed", function()
  local R = approved(HOLDS)
  local process = R.begin()
  process:kill("sigkill")
  process:wait()
  R.control("{ replies = {} }")
  R.check()
  local text = R.get("org/a.org")
  lacks(text, ":AGENT:")
  has(text, ":AGENT_LAST:")
  T.eq(true, text:find("CLOCK: %[[^%]]+%]%-%-%[[^%]]+%] =>  0:%d%d\n") ~= nil)
  local saved = R.saved()
  T.eq({ "failed", 1 }, { saved.week.result, #saved.reports })
  has(saved.reports[1].texts[1], "The run was ended before it was finished. Its clock was closed at")
  has(R.notices(), "The run was ended before it was finished")
  R.check()
  T.eq(1, #R.saved().reports)
  for reason, change in pairs({
    ["the heading has another agent"] = function(R)
      R.put("org/a.org", (R.get("org/a.org"):gsub(":AGENT: [^\n]*", ":AGENT: another")))
    end,
    ["the clock of the heading is another one now"] = function(R)
      R.put("org/a.org", (R.get("org/a.org"):gsub("CLOCK: %[%d+", "CLOCK: [2025")))
    end,
    ["has unsaved changes in another Neovim"] = function(R)
      R.control("{ replies = {}, other = " .. OTHER .. ", before = function() open_elsewhere(true) end }")
    end,
  }) do
    R = approved(HOLDS)
    process = R.begin()
    process:kill("sigkill")
    process:wait()
    R.control("{ replies = {} }")
    change(R)
    local before = R.get("org/a.org")
    R.check()
    T.eq(before, R.get("org/a.org"))
    has(R.saved().reports[1].texts[1], "Nothing was repaired, because ")
    has(R.saved().reports[1].texts[1], reason)
    has(R.saved().reports[1].texts[1], "<Leader>omr at the heading takes it back")
    R.check()
    T.eq(1, #R.saved().reports)
  end
end)

T.test("a run that was killed before it noted its start is told once and not repaired", function()
  local R = approved("{ before = function() schedule.begun = function() vim.uv.kill(vim.fn.getpid(), 'sigkill') end end }")
  R.start("require('straps-org.unattended').run()", R.folder):wait()
  has(R.get("org/a.org"), ":AGENT:")
  R.control("{ replies = {} }")
  local before = R.get("org/a.org")
  R.check()
  R.check()
  T.eq({ before, 1 }, { R.get("org/a.org"), #R.saved().reports })
  has(R.saved().reports[1].texts[1], "The run was ended while it began, so nothing was repaired. If the heading has an agent, <Leader>omr")
end)

T.test("a heading that cannot start does not hold up the next one, and you are told once", function()
  local function two(first) return task(vim.tbl_extend("force", { id = "first", title = "First", date = "2026-01-04 Sun 03:00" },
    first)) .. task() end
  for _, each in ipairs({
    { "held", { more = { ":AGENT: someone" } }, "An agent that is not at work holds the heading", "" },
    { "twice", {}, "Its ID is at two places", "* Copy\n:PROPERTIES:\n:ID: first\n:END:\n" },
  }) do
    local R = made.begin()
    R.put("org/a.org", two({}))
    R.approve("first", "week")
    R.put("org/a.org", two(each[2]) .. each[4])
    R.control("{ replies = { " .. finishes() .. " } }")
    R.go()
    R.go()
    local saved = R.saved()
    T.eq({ each[1], 2, "done" }, { each[1], #saved.reports, saved.week.result })
    has(vim.inspect(saved.reports), each[3])
  end
end)

T.test("a start that is refused ends the process, and the next process takes that heading last", function()
  local R = made.begin()
  R.put("org/a.org", task({ id = "first", title = "First", date = "2026-01-04 Sun 03:00" }) .. task())
  R.approve("first", "week")
  local refuses = "before = function() local create = sessions.create sessions.create = function(options) "
    .. "if options.id == 'first' then return nil, 'the session cannot be made' end return create(options) end end"
  R.control("{ " .. refuses .. ", replies = { " .. finishes() .. " } }")
  R.go()
  T.eq({ 0, 1 }, { #R.lines("requests"), #R.saved().reports })
  has(R.saved().reports[1].texts[1], "It did not start: the session cannot be made")
  T.eq(nil, R.saved().claims)
  R.go()
  T.eq({ "done", 2 }, { R.saved().week.result, #R.saved().reports })
  R.go()
  T.eq(2, #R.saved().reports)
  R.control("{ replies = {} }")
  R.go()
  T.eq({ "ended", nil }, { R.saved().first.result, R.saved().first.failed_start })
end)

T.test("a heading that never starts does not hold up another one whose start failed once", function()
  local R = made.begin()
  R.put("org/a.org", task({ id = "first", title = "First", date = "2026-01-04 Sun 03:00" }) .. task())
  R.approve("first", "week")
  for time = 1, 4 do
    R.control(("{ before = function() schedule.clock = function() return os.time() + %d end local create = sessions.create "
      .. "sessions.create = function(options) log('tried', options.id) if options.id == 'first' or %d < 3 then return nil, 'broken' end "
      .. "return create(options) end end, replies = { %s } }"):format(time * 600, time, finishes()))
    R.go()
  end
  T.eq({ { "first", "week", "first", "week" }, "done" }, { R.lines("tried"), R.saved().week.result })
  T.eq({ true, nil }, { R.saved().first.failed_at ~= nil, R.saved().week.failed_at })
end)

T.test("unsaved changes that come while the run starts are not told as a failed start", function()
  local R = approved("{ other = " .. OTHER .. ", replies = {}, before = function() local create = sessions.create sessions.create = "
    .. "function(options) open_elsewhere(true) return create(options) end end }")
  R.go()
  T.eq({ 0, 0 }, { #R.lines("requests"), #R.saved().reports })
  T.eq({ nil, nil }, { R.saved().claims, (R.saved().week or {}).failed_start })
  R.control("{ other = " .. OTHER .. ", before = function() open_elsewhere(false) end, replies = { " .. finishes() .. " } }")
  R.go()
  T.eq("done", R.saved().week.result)
end)

T.test("limits that cannot be used, a start with an error and a mark that cannot be written are told", function()
  local R = approved("{ replies = {} }", task({ tools = "read org_update unknown_tool" }))
  R.go()
  T.eq({ 0, 1 }, { #R.lines("requests"), #R.saved().reports })
  has(R.saved().reports[1].texts[1], "It cannot start, because the limits cannot be used")
  R = approved("{ replies = {}, before = function() sessions.create = function() error('broken') end end }")
  R.go()
  has(R.saved().reports[1].texts[1], "Its start failed: ")
  has(R.saved().reports[1].texts[1], "broken")
  R = approved("{ classifier = false, before = function() local open = vim.uv.fs_open vim.uv.fs_open = function(path, ...) "
    .. "if path:find('%.told$') then return nil, 'ENOSPC: full', 'ENOSPC' end return open(path, ...) end end }")
  R.go()
  R.go()
  T.eq(2, #R.saved().reports)
end)

T.test("unsaved changes in another Neovim delay the start, and you are told only after an hour", function()
  local other = "other = " .. OTHER .. ", before = function() open_elsewhere(true) end"
  local R = approved("{ replies = {}, " .. other .. " }", task({ date = "2026-01-05 Mon 03:00" }))
  R.go()
  R.go()
  T.eq({ 0, 1, nil }, { #R.lines("requests"), #R.saved().reports, R.saved().claims })
  has(R.saved().reports[1].texts[1], "It waits, because " .. R.folder
    .. "/org/a.org has unsaved changes in another Neovim, with the process ID " .. OTHER)
  R = approved("{ replies = {}, limits = { UNSAVED = math.huge }, " .. other .. " }")
  R.go()
  T.eq({ 0, 0 }, { #R.lines("requests"), #R.saved().reports })
  R.control("{ replies = {}, other = " .. OTHER .. ", before = function() open_elsewhere(false) end }")
  R.go()
  T.eq(1, #R.lines("requests"))
end)

T.test("changed text in a file that has unsaved changes elsewhere does not end the approval before it is saved", function()
  local other = "other = " .. OTHER .. ", before = function() open_elsewhere(%s) end }"
  local R = approved("{ replies = {}, " .. other:format("true"), task({ date = "2026-01-05 Mon 03:00" }))
  R.with_systemctl()
  R.put("org/a.org", (R.get("org/a.org"):gsub("five", "six")))
  R.check()
  T.eq({ 0, "" }, { #R.saved().reports, R.notices() })
  R.go()
  R.go()
  T.eq({ 0, 1, nil }, { #R.lines("requests"), #R.saved().reports, R.saved().week.approval_ended })
  has(R.saved().reports[1].texts[1], "It waits, because ")
  R.control("{ replies = {}, " .. other:format("false"))
  R.go()
  T.eq({ 0, "the heading, its text or its limits changed" }, { #R.lines("requests"), R.saved().week.approval_ended })
end)

T.test("a note that meets unsaved changes elsewhere is kept, and written before the heading is given back", function()
  local kept = "replies = { { run = function() open_elsewhere(true) end, calls = " .. finishes():match("calls = (.*) }$") .. " }, "
  local R = approved("{ other = " .. OTHER .. ", " .. kept .. "{ run = function() vim.defer_fn(function() "
    .. "open_elsewhere(false) end, 400) end } } }")
  R.go()
  has(R.lines("requests")[2].texts[1], "The run writes this state and this note when it ends. Do not repeat the call.")
  local text = R.get("org/a.org")
  T.eq({}, R.saved().reports[1].texts)
  has(text, "Five lines")
  lacks(text, "2026-01-05")
  lacks(text, ":AGENT:")
  T.eq({ "done", nil }, { R.saved().reports[1].result, R.saved().reports[1].note })
  R = approved("{ limits = { END = 0.3 }, other = " .. OTHER .. ", " .. kept .. "} }")
  R.go()
  has(R.get("org/a.org"), ":AGENT:")
  lacks(R.get("org/a.org"), "Five lines")
  T.eq("Five lines", R.saved().reports[1].note)
  has(R.saved().reports[1].texts[1], "The end of the run could not be written at the heading")
  has(R.saved().reports[1].texts[1], "<Leader>omr at the heading takes it back")
  T.eq({ "The agent wanted to set DONE, and this was not written" }, vim.list_slice(R.saved().reports[1].texts, 2))
  R = approved("{ limits = { END = 0.3 }, other = " .. OTHER .. ", " .. kept:gsub('"DONE"', '"TODO"') .. "} }")
  R.go()
  T.eq({ "ended without DONE", "Five lines" }, { R.saved().reports[1].result, R.saved().reports[1].note })
end)

T.test("a kept note that the file refuses, and a watch that fails, are named in the result with the note", function()
  local kept = "replies = { { run = function() open_elsewhere(true) end, calls = " .. finishes():match("calls = (.*) }$") .. " }, "
  local R = approved("{ other = " .. OTHER .. ", before = function() local edit = require('straps-org.edit') local apply = edit.apply "
    .. "edit.apply = function(request, done) if type(request.operations) == 'table' and not request.bookkeeping and _G.is_late then "
    .. "return done({ ok = false, reason = 'protected', message = 'refused by the test' }) end return apply(request, done) end end, "
    .. kept .. "{ run = function() open_elsewhere(false) _G.is_late = true end } } }")
  R.go()
  local result = R.saved().reports[1]
  T.eq({ "Five lines", "ended without DONE" }, { result.note, result.result })
  has(vim.inspect(result.texts), "The agent wanted to set DONE, and this was not written")
  has(vim.inspect(result.texts), "refused by the test")
  lacks(R.get("org/a.org"), ":AGENT:")
  R = approved("{ other = " .. OTHER .. ", " .. kept .. "{ run = function() require('straps-org.sessions').results = function() "
    .. "error('no results') end end, hold = 60000 } } }")
  R.go()
  result = R.saved().reports[1]
  T.eq("Five lines", result.note)
  has(vim.inspect(result.texts), "The watch over the run failed: ")
  R = approved("{ replies = { " .. finishes() .. " }, before = function() require('straps-org.results').add = function() "
    .. "error('no place') end end }")
  R.go()
  has(R.get("state/nvim/straps-org/run.json"), "the result of the run could not be kept: ")
  R = approved("{ replies = { " .. finishes() .. " }, before = function() require('straps-org.results').add = function() "
    .. "return nil, 'the disk is full' end end }")
  R.go()
  has(R.get("state/nvim/straps-org/run.json"), "the result of the run could not be kept: the disk is full")
  has(R.notices(), "Org: Summarize the week done")
end)

T.test("a DONE in the file counts also if the heading could not be given back", function()
  local R = approved("{ limits = { END = 0.3 }, other = " .. OTHER .. ", replies = { " .. finishes()
    .. ", { run = function() open_elsewhere(true) end } } }")
  R.go()
  has(R.get("org/a.org"), ":AGENT:")
  T.eq({ "done", "done" }, { R.saved().reports[1].result, R.saved().week.result })
  has(R.saved().reports[1].texts[1], "The end of the run could not be written at the heading")
end)

T.test("a child that works longer than its parent is part of the run", function()
  local R = approved("{ child_replies = { { hold = 700 }, }, replies = { { run = function(ctx) start_child(ctx) end } } }")
  R.go()
  T.eq({ 3, "ended without DONE" }, { #R.lines("requests"), R.saved().reports[1].result })
  T.eq(105, R.saved().reports[1].tokens)
  lacks(R.get("org/a.org"), ":AGENT:")
end)

T.test("no claim means that another Neovim has the task, and a claim that cannot be written is told once", function()
  local R = approved("{ replies = {}, before = function() schedule.claim = function() return nil, 'another Neovim starts it now', "
    .. "true end end }")
  R.go()
  T.eq({ 0, 0 }, { #R.lines("requests"), #R.saved().reports })
  R.control("{ replies = {}, before = function() schedule.claim = function() return nil, 'its start could not be noted: full' end end }")
  R.go()
  R.go()
  T.eq({ 0, 1 }, { #R.lines("requests"), #R.saved().reports })
  has(R.saved().reports[1].texts[1], "It cannot start: its start could not be noted: full")
end)

T.test("without the file for the run, an approved heading counts like ask, and a check does not start it", function()
  local R = approved("{ timer = false, replies = {} }")
  R.go()
  T.eq(0, #R.lines("requests"))
  R.check()
  has(R.notices(), "A scheduled task is due")
  R = approved("{ replies = {} }")
  R.check()
  lacks(R.notices(), "A scheduled task is due")
  has(R.notices(), "The unattended run could not be started")
  local count = #R.saved().reports
  R.check()
  T.eq({ 1, 1 }, { count, #R.saved().reports })
end)

T.test("a check starts the unit for an approved heading that is due, also while a Neovim is open, and tells nothing", function()
  local R = approved("{ replies = {} }")
  R.with_systemctl()
  R.check()
  T.eq({ "--user start --no-block straps-org-run.service\n", "", 0 }, { R.get("stubs/systemctl"), R.notices(), #R.lines("requests") })
  R.control("{ replies = {}, other = " .. OTHER .. ", before = function() open_elsewhere(false) end }")
  R.check()
  T.eq(("--user start --no-block straps-org-run.service\n"):rep(2), R.get("stubs/systemctl"))
  R = approved("{ replies = {} }", task({ date = "2099-01-05 Mon 03:00 ++1w" }))
  R.with_systemctl()
  R.check()
  T.eq(nil, R.get("stubs/systemctl"))
end)

local REAL = [[real = function(name) if name == "bash" then return "ask", "it changes files" end return "ok", "fine" end,
  setup = { models = { typesafe = "judge" },
    best_effort = { enabled = true, acknowledge_risk = true, disclosure_approved = true, auto = true, second_judge = false,
      adapter = { name = "typesafe", votes = 1 } } }]]

T.test("with the modules of the real classifier, a run edits, its objection reaches the phone, and six objections stop it", function()
  if not vim.uv.fs_stat(made.classifier) then T.leave_out("straps-classifier is not beside straps-org") end
  local R = approved("{ " .. REAL .. ", replies = { { calls = { { 'write_file', { path = folder .. '/project/out.txt', content = "
    .. "'written' } } } }, "
    .. COMMAND .. ", " .. ASKS .. ", " .. finishes() .. " } }")
  R.go()
  local result = R.saved().reports[1]
  T.eq({ "written", nil, "done", 1, 1 }, { R.get("project/out.txt"), R.get("project/ran.txt"), result.result, result.refused,
    result.unanswered })
  R = approved("{ phone = true, " .. REAL .. ", answer = function(answer) answer(1) end, replies = { " .. COMMAND .. ", " .. finishes()
    .. " } }")
  R.go()
  T.eq({ "ran\n", 1, "done" }, { R.get("project/ran.txt"), #R.lines("phone"), R.saved().reports[1].result })
  has(R.lines("phone")[1].text, "classifier objected, run anyway: bash")
  R = approved("{ " .. REAL .. ", replies = { " .. (COMMAND .. ", "):rep(9) .. " } }")
  R.go()
  T.eq({ "stopped", nil }, { R.saved().reports[1].result, R.get("project/ran.txt") })
  has(R.get("org/a.org"), "was stopped, because")
  lacks(R.get("org/a.org"), ":AGENT:")
end)

T.test("the lines of the plugin in the request are no condition for the real classifier", function()
  if not vim.uv.fs_stat(made.classifier) then T.leave_out("straps-classifier is not beside straps-org") end
  local R = approved("{ " .. REAL .. ", replies = {} }",
    task({ text = ":LOGBOOK:\n- Note taken on [2026-12-20 Sun 10:00] \\\\\n  Found nothing.\n:END:\n"
      .. 'Run "make test" and write five lines.' }))
  R.go()
  local text = R.lines("requests")[1].texts[1]
  has(text, "The newest is from [2026-12-20 Sun 10:00]")
  R.put("text.txt", text)
  R.run([[
    local best = require("straps_classifier.best_effort")
    local text = table.concat(vim.fn.readfile(folder .. "/text.txt"), "\n")
    log("condition", { best.sets_condition({ text }) and true or false, best.sets_condition({ text .. " Wait until I say so." })
      and true or false, best.awaits_approval({ text }), best.sets_condition({ text .. " Write a note." }) })
    vim.cmd("qall!")
  ]])
  T.eq({ { false, true, false, true } }, R.lines("condition"))
end)
