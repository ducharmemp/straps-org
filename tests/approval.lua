local T = ...
local made = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/plan_child.lua")
local task = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/run_child.lua").task

local function has(text, part)
  if not text or not text:find(part, 1, true) then error(("%q is not in %s"):format(part, tostring(text)), 2) end
end
local function lacks(text, part) if text and text:find(part, 1, true) then error(("%q is in %s"):format(part, text), 2) end end

local NOW

local function harness()
  if NOW then NOW.clear() else NOW = made.begin() end
  local N = NOW
  N.lua([[
    _G.schedule, _G.approval, _G.timer = require("straps-org.schedule"), require("straps-org.approval"), require("straps-org.timer")
    _G.best_effort, _G.has_phone, _G.confirmed = { auto = true }, false, {}
    package.loaded["straps_classifier"] = { installed = true, effective = function() return { best_effort = _G.best_effort } end,
      status = function() return { model = "judge", api_key = true, adapter = "stub" } end }
    package.loaded["straps_classifier.presence"] = { set = function() _G.presence_changes = (_G.presence_changes or 0) + 1 end,
      away = function() return false end }
    package.loaded["straps_classifier.entries"] = { braked = function() return false end }
    require("straps.relay").set({ active = function() return _G.has_phone end, message = function() end, prompt = function() return
      function() end end })
    timer.starts_runs, timer.is_possible = function() return true end, function() return true end
    require("straps").config.permission_review = "deferred"
    vim.uv.fs_unlink(approval.place())
  ]])
  function N.press(key)
    for _ = 1, 300 do
      N.ready()
      local is_whole = N.lua("return vim.inspect(select(2, asked()).footer):find('show the rest', 1, true) == nil")
      N.key(key)
      if is_whole then return end
    end
    error("the text of the question has no end")
  end
  function N.type_unsaved(from, to)
    N.lua("local from, to = ... local row = vim.fn.search('\\\\V' .. from, 'nw') assert(row > 0, from) "
      .. "vim.api.nvim_buf_set_lines(0, row - 1, row, false, { to })", from, to)
  end
  function N.is_approved(id) return N.lua("return approval.of(...) ~= nil", id) end
  return N
end

local LATER = "2099-01-05 Mon 03:00 ++1w"

T.test("the approval question shows the limits, the next start, the runs per week and what the judges get", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER }))
  N.act("agent_assign")
  local text = N.question()
  for _, part in ipairs({ "Approve for unattended runs", "Write five lines.", "Starts 2099-01-05 Mon 03:00",
    "The text of this heading and the headings below it stay as they are.", "at most 1 run with 50000 tokens each",
    "60 minutes of work", "none is paired. What needs a yes from you is declined",
    "judge (stub) checks the calls of the agent before they run. It sees the call",
    "s starts it now, and you answer its questions here. n changes nothing",
    "The agent works in this folder itself and not in a copy. The classifier can be wrong", "Commands and Lua can change everything",
    "lua also covers definitions for the session (registry_define)",
    "later runs are told to read the notes in the log of this heading, also those of earlier runs" }) do
    has((N.lua("local win, c = asked() return vim.inspect(c.title)") .. text):gsub("%s+", " "), part)
  end
  for _, part in ipairs({ "read_file", "org_read", "The classifier reads only the first", "The timer for",
    "The classifier does not check calls" }) do lacks(text, part) end
  N.key("n")
  T.eq({ false, {} }, { N.is_approved("week"), N.lua("return requests") })
  N.lua("has_phone, best_effort = true, { auto = true, objections = 'agent' }")
  N.open("org/a.org", task({ date = "2099-01-05 Mon 03:00 ++1h", tools = "org_update" }))
  N.act("agent_assign")
  text = N.question():gsub("%s+", " ")
  for _, part in ipairs({ "at most 168 runs", "and 2 hours of waiting for your answers", "paired. It gets the questions of the run",
    'Objections of the classifier do not reach the phone, because best_effort.objections is "agent"',
    "TOOLS does not allow read_file, so the agent cannot read other files",
    "TOOLS does not allow org_read, so the agent cannot read the notes of earlier runs" }) do has(text, part) end
  lacks(text, "Commands and Lua")
  lacks(text, "registry_define")
  N.key("n")
end)

T.test("the question names the tools that the classifier does not check, and registry_define only when TOOLS allow lua", function()
  local N = harness()
  for _, each in ipairs({ { "edit spawn", "The classifier does not check calls of spawn, spawn_wait, send_message", "registry_define" },
    { "edit send_message", "The classifier does not check calls of send_message", "spawn" },
    { "edit eval_lua", "Commands and Lua can change everything", "registry_define" } }) do
    N.open("org/a.org", task({ date = LATER, tools = each[1] }))
    N.act("agent_assign")
    local text = N.question():gsub("%s+", " ")
    N.key("n")
    has(text, each[2])
    lacks(text:gsub(":TOOLS: [^:]*", ""):gsub("TOOLS edit [%w_ ]*", ""), each[3])
  end
end)

T.test("another place for the notes ends the approval, and an unchanged heading keeps it", function()
  local head = "* Parent\n:PROPERTIES:\n:CATEGORY: work\n:END:\n"
  local changes = {
    { "nothing", "vim.bo.modified = true" },
    { "startup", "vim.api.nvim_buf_set_lines(0, 0, 0, false, { '#+STARTUP: nologdrawer' })" },
    { "parent", "vim.api.nvim_buf_set_lines(0, 2, 2, false, { ':LOG_INTO_DRAWER: NOTES' })" },
    { "option", "require('straps-org.config').options().log_drawer = 'NOTES'", ":LOG_INTO_DRAWER: LOGBOOK" },
    { "both", "require('straps-org.config').options().log_drawer = 'NOTES'" },
  }
  for _, each in ipairs(changes) do
    local N = harness()
    N.open("org/a.org", head .. task({ id = each[1], more = { each[3] } }):gsub("^%*", "**"))
    N.lua("vim.fn.search('TODO')")
    N.act("agent_assign")
    N.press("a")
    N.wait("return #schedule.runs() == 1")
    N.lua("_G.usual_drawer = require('straps-org.config').options().log_drawer " .. each[2] .. " vim.cmd('silent write') schedule.look()")
    local ended = N.lua("local id = ... local each = vim.iter(schedule.tasks()):find(function(task) return task.id == id end) "
      .. "return schedule.of(each.outline, each.heading, each.path, each.id).approval_ended or 'no'", each[1])
    N.lua("require('straps-org.config').options().log_drawer = usual_drawer")
    T.eq((each[1] == "nothing" or each[1] == "both") and "no" or "its notes go to another place now", ended)
  end
end)

T.test("a file with unsaved changes cannot be approved, also when they come while the question is open", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER }))
  N.type_unsaved("Write five lines.", "Write six lines.")
  N.act("agent_assign")
  N.saw("org/a.org has unsaved changes. Save it first")
  T.eq({ false, false }, { N.lua("return asked() ~= nil"), N.is_approved("week") })
  N.lua("vim.cmd('silent write')")
  N.act("agent_assign")
  N.ready()
  N.lua("local buf = vim.fn.bufnr(folder .. '/org/a.org') vim.api.nvim_buf_set_lines(buf, -1, -1, false, { 'More.' })")
  N.press("a")
  N.saw("org/a.org has unsaved changes. Save it first")
  T.eq(false, N.is_approved("week"))
  N.lua("vim.cmd('silent wall')")
end)

T.test("withdrawing says that you are asked from now on", function()
  local N = harness()
  N.open("org/a.org", task({ id = "withdrawn", date = LATER }))
  N.act("agent_assign")
  N.press("a")
  N.wait("return approval.of('withdrawn') ~= nil")
  N.act("agent_assign")
  N.key("w")
  N.saw("the approval is withdrawn. From now on you are asked before it starts")
end)

T.test("the question names both judges, a judge without a model is left out, and without the classifier there is no judge", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER, tools = "read edit" }))
  local function text(status, missing)
    N.lua("local status, missing = ... package.loaded['straps_classifier'].status = function() return status end "
      .. "package.loaded['straps_classifier'].installed = missing ~= 'uninstalled' "
      .. "if missing == 'unloaded' then package.loaded['straps_classifier'] = nil end", status, missing)
    N.act("agent_assign")
    N.ready()
    local out = N.question():gsub("%s+", " ")
    N.key("n")
    return out
  end
  has(text({ model = "one", adapter = "A", second_judge = { model = "two", adapter = "B" } }),
    "one (A) checks the calls of the agent before they run, and two (B) checks the risky ones. Both see the call")
  lacks(text({ api_key = true }), "checks the calls")
  lacks(text({ model = "one" }, "uninstalled"), "checks the calls")
  N.lua("package.loaded['straps_classifier'].installed = true")
  local without = text({ model = "one" }, "unloaded")
  has(without, "straps-classifier is not installed")
  lacks(without, "checks the calls")
end)

T.test("the question says what holds when the timer is off, when no timer is possible, and when the classifier is missing", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER, tools = "read edit" }))
  N.lua("timer.starts_runs = function() return false end")
  N.act("agent_assign")
  has(N.question():gsub("%s+", " "), "The timer for unattended runs is off, so nothing starts by itself until :Org schedule on")
  N.key("n")
  N.lua("timer.is_possible = function() return false end package.loaded['straps_classifier'].installed = false")
  N.act("agent_assign")
  local text = N.question():gsub("%s+", " ")
  has(text, "Unattended runs are not possible on this system, because neither systemd nor launchd was found")
  has(text, "No run would start now, because straps-classifier is not installed")
end)

T.test("approve writes a missing ID, the agenda and the heading show it, and withdraw takes it back", function()
  local N = harness()
  N.open("org/a.org", (task({ date = LATER }):gsub(":ID: week\n", "")))
  N.act("agent_assign")
  N.press("a")
  N.saw("approved")
  local id = N.get("org/a.org"):match(":ID: ([^\n]+)")
  T.eq({ true, {} }, { N.is_approved(id), N.lua("return requests") })
  N.act("agent_assign")
  has(N.lua("return vim.inspect(select(2, asked()).title)"), "Approved for unattended runs")
  N.key("w")
  N.wait("return approval.of(...) == nil", id)
  N.act("agent_assign")
  has(N.lua("return vim.inspect(select(2, asked()).title)"), "Approve for unattended runs")
  N.key("n")
end)

T.test("start now at an approved heading is an ordinary run that asks and keeps its approval", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER }))
  N.act("agent_assign")
  N.press("a")
  N.wait("return approval.of('week') ~= nil")
  N.lua([[
    registry.define({ name = "hook.confirm", kind = "hook",
      source = "return function(name) table.insert(_G.confirmed, name) return true end" }, { scope = "global" })
  ]])
  N.play("week", { { calls = { { "bash", { command = "true" } } } },
    { calls = { { "org_update", { file = N.folder .. "/org/a.org", at = "id:week", text = "Other text." } } } },
    { calls = { { "org_update", { file = N.folder .. "/org/a.org", at = "id:week", state = "DONE", note = "Five lines" } } } } })
  N.act("agent_assign")
  N.press("s")
  N.wait("return #requests == 4")
  N.idle()
  N.wait("return agents.of('week') == nil")
  has(N.get("org/a.org"), "Write five lines.")
  has(N.get("org/a.org"), "Five lines")
  T.eq({ true, true, false }, { vim.tbl_contains(N.lua("return confirmed"), "bash"),
    N.lua("local e = require('straps-org.index').fresh(folder .. '/org/a.org') "
    .. "return approval.holds(e.outline, e.outline.headings[1], folder .. '/org/a.org', 'week')"),
      N.lua("return presence_changes ~= nil") })
end)

T.test("a due heading that is not approved offers later, and approving it lets the next check start it", function()
  local N = harness()
  N.open("org/a.org", task({ id = "due" }))
  N.act("agent_assign")
  N.ready()
  has(N.lua("return vim.inspect(select(2, asked()).footer)"), "later")
  has(N.question():gsub("%s+", " "), "it is due now and starts within 10 minutes if no other run works")
  has(N.question():gsub("%s+", " "), "With l, it asks again in an hour")
  N.key("l")
  T.eq(0, N.lua("return #schedule.runs()"))
  N.act("agent_assign")
  N.press("a")
  N.wait("return #schedule.runs() == 1")
  T.eq({ 0, "due" }, { N.lua("return #schedule.due()"), N.lua("return schedule.runs()[1].task.id") })
  N.act("agent_assign")
  N.ready()
  lacks(N.lua("return vim.inspect(select(2, asked()).footer)"), "later")
  has(N.question():gsub("%s+", " "), "n changes nothing")
  N.key("n")
  T.eq(1, N.lua("return #schedule.runs()"))
  N.lua("timer.starts_runs = function() return false end")
  T.eq({ 1, 0 }, { N.lua("return #schedule.due()"), N.lua("return #schedule.runs()") })
  N.act("agent_assign")
  N.ready()
  has(N.lua("return vim.inspect(select(2, asked()).footer)"), "later")
  has(N.question():gsub("%s+", " "), "With l, it asks again in an hour")
  N.key("l")
  N.wait("return #schedule.due() == 0")
end)

T.test("approving a due heading says what comes next, also with the timer off", function()
  for index, each in ipairs({ { "true", "Start: it is due now and starts within 10 minutes" },
    { "false", "The timer for unattended runs is off, so nothing starts by itself until :Org schedule on" } }) do
    local N = harness()
    N.lua("timer.starts_runs = function() return " .. each[1] .. " end")
    N.open("org/a.org", task({ id = "approved" .. index }))
    N.act("agent_assign")
    N.press("a")
    N.saw("approved for unattended runs. " .. each[2])
  end
end)

T.test("an open Neovim ends the approval of a due heading that changed, once, and old text does not bring it back", function()
  local N = harness()
  N.open("org/a.org", task({ id = "changed" }))
  N.act("agent_assign")
  N.press("a")
  N.wait("return #schedule.runs() == 1")
  N.type("Write five lines.", "Write six lines.")
  N.lua("vim.cmd('silent write')")
  N.wait("return #schedule.runs() == 0")
  N.lua("schedule.look()")
  N.saw("Its approval for unattended runs ended, because the heading, its text or its limits changed. "
    .. ",ma at the heading shows the question")
  local ended = "return vim.json.decode(table.concat(vim.fn.readfile(vim.fn.stdpath('state') .. '/straps-org/schedule/' "
    .. ".. schedule.tasks()[1].key .. '.json'), ''), { luanil = { object = true } }).approval_ended"
  T.eq("the heading, its text or its limits changed", N.lua(ended))
  N.type("Write six lines.", "Write five lines.")
  N.lua("vim.cmd('silent write') schedule.look()")
  T.eq({ 0, 1 }, { N.lua("return #schedule.runs()"), N.lua("return #schedule.due()") })
  N.act("agent_assign")
  N.press("a")
  N.wait("return #schedule.runs() == 1")
  T.eq(true, N.lua(ended .. " == nil"))
  N.told = {}
  N.type("Write five lines.", "Write seven lines.")
  N.lua("vim.cmd('silent write')")
  N.wait("return #schedule.runs() == 0")
  N.lua("schedule.look()")
  N.saw("Its approval for unattended runs ended")
end)

T.test("an unsaved edit does not end the approval, the heading waits, and only the saved text ends it", function()
  local N = harness()
  local ended = "schedule.look() local each = schedule.tasks()[1] return schedule.of(each.outline, each.heading, each.path, each.id)"
    .. ".approval_ended or 'no'"
  N.open("org/a.org", task({ id = "unsaved" }))
  N.act("agent_assign")
  N.press("a")
  N.wait("return #schedule.runs() == 1 and schedule.runs()[1].stage == 'approved'")
  for _, is_on in ipairs({ true, false }) do
    N.lua("local is_on = ... timer.starts_runs = function() return is_on end", is_on)
    N.type_unsaved("Write five lines.", "Write six lines.")
    T.eq({ true, "no" }, { N.lua("return vim.bo.modified"), N.lua(ended) })
    T.eq(is_on and { 1, "unsaved", 0 } or { 0, "none", 1 },
      N.lua("local all = schedule.runs() return { #all, all[1] and all[1].stage or 'none', #schedule.due() }"))
    N.type_unsaved("Write six lines.", "Write five lines.")
    T.eq("no", N.lua(ended))
    N.lua("vim.cmd('silent write')")
  end
  N.lua("timer.starts_runs = function() return true end")
  T.eq({ "no", "approved" }, { N.lua(ended), N.lua("return schedule.runs()[1].stage") })
  N.type_unsaved("Write five lines.", "Write six lines.")
  N.lua("vim.cmd('silent write')")
  T.eq("the heading, its text or its limits changed", N.lua(ended))
end)

T.test("if the approval cannot be noted, nothing stays approved, and you are told", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER }))
  N.lua("_G.usual_approve = schedule.approve schedule.approve = function() _G.was_saved = approval.of('week') ~= nil "
    .. "return nil, 'the approval could not be noted: full' end")
  N.act("agent_assign")
  N.press("a")
  N.saw("nothing was approved: the approval could not be noted: full")
  N.lua("schedule.approve = usual_approve")
  T.eq({ true, false }, { N.lua("return was_saved"), N.is_approved("week") })
end)

T.test("the row Ends names what ends the approval, with the instruction files that are there", function()
  local N = harness()
  local words = "Ends if one of these is different on its date: this text, its limits, whether its notes go into the usual drawer, its file, its ID, "
    .. "the instruction files of the folder, or its .straps.lua. A new file counts too"
  N.open("org/a.org", task({ date = LATER }))
  N.act("agent_assign")
  local text = N.question():gsub("%s+", " ")
  N.key("n")
  has(text, words)
  lacks(text, "Now there:")
  N.put("AGENTS.md", "Be brief.\n")
  N.act("agent_assign")
  text = N.question():gsub("%s+", " ")
  N.key("n")
  N.lua("vim.uv.fs_unlink(folder .. '/AGENTS.md')")
  has(text, words .. ". Now there: ")
  has(text, "AGENTS.md")
end)

T.test("an approved heading that cannot start shows its reason and can be withdrawn", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER }))
  N.act("agent_assign")
  N.press("a")
  N.wait("return approval.of('week') ~= nil")
  N.lua("package.loaded['straps_classifier'].installed = false")
  N.act("agent_assign")
  N.ready()
  local text = N.question():gsub("%s+", " ")
  has(text, "This task cannot start now. It is approved for unattended runs, and w withdraws the approval. n changes nothing")
  has(text, "straps-classifier is not installed")
  N.key("n")
  T.eq(true, N.is_approved("week"))
  N.act("agent_assign")
  N.key("w")
  N.wait("return approval.of('week') == nil")
  N.lua("package.loaded['straps_classifier'].installed = true")
  N.open("org/a.org", task({ id = "refused" }))
  N.act("agent_assign")
  N.press("a")
  N.wait("return #schedule.runs() == 1")
  N.lua("package.loaded['straps_classifier'].installed = false")
  N.act("agent_assign")
  N.ready()
  lacks(N.lua("return vim.inspect(select(2, asked()).footer)"), "later")
  N.key("n")
  T.eq(1, N.lua("return #schedule.runs()"))
end)

T.test("two Neovims that approve at once keep both approvals, a lock that is left is removed, and a held one is named", function()
  local N = harness()
  N.open("org/a.org", task({ id = "one", date = LATER }))
  N.lua([[
    _G.lock = vim.fn.stdpath("state") .. "/straps-org/schedule/approved.lock"
    vim.fn.mkdir(vim.fs.dirname(lock), "p")
    vim.fn.writefile({}, lock)
    vim.fn.writefile({ vim.json.encode({ other = { heading = "x" } }) }, approval.place())
    approval.LOCKED = 60
  ]])
  T.eq({ false, "another Neovim holds" }, N.lua("local done, problem = approval.withdraw('other') return { done == true, "
    .. "(problem or ''):sub(1, 20) }"))
  T.eq(true, N.is_approved("other"))
  N.lua("vim.uv.fs_utime(lock, os.time() - 60, os.time() - 60)")
  N.act("agent_assign")
  N.press("a")
  N.wait("return approval.of('one') ~= nil")
  T.eq({ true, false }, { N.is_approved("other"), N.lua("return vim.uv.fs_stat(lock) ~= nil") })
end)

T.test("a heading that cannot be approved names the reason, and start now stays possible", function()
  for _, each in ipairs({
    { { more = { ":CHECK: true" } }, "a heading with CHECK cannot run unattended" },
    { { more = { ":DEPENDS: other" } }, "a heading with DEPENDS cannot run unattended" },
    { { tools = "read exec" }, "TOOLS has neither edit nor org_update, so the agent cannot write its result" },
    { { more = { ":LOG_INTO_DRAWER: NOTES" } }, "its notes do not go into the drawer LOGBOOK, so each note would change the request" },
    { { more = { ":LOG_INTO_DRAWER: nil" } }, "its notes do not go into the drawer LOGBOOK" },
    { { date = "2099-01-05 lun. 03:00 ++1w" },
      "the date <2099-01-05 lun. 03:00 ++1w> has the weekday lun., and DONE writes English names" },
    { { date = "2099-01-05 Mon 03:00", text = "On <2099-01-06 Tue +1w>." },
      "SCHEDULED has no repeater and the date <2099-01-06 Tue +1w> has one, so DONE would remove SCHEDULED" },
  }) do
    local N = harness()
    each[1].date = each[1].date or LATER
    N.open("org/a.org", task(each[1]))
    N.act("agent_assign")
    has(N.question():gsub("%s+", " "), "This heading cannot be approved for unattended runs: " .. each[2])
    N.key("n")
  end
  for _, name in ipairs({ "TOOLS", "MODEL", "BUDGET" }) do
    local N = harness()
    N.open("org/a.org", (task({ date = LATER }):gsub(":" .. name .. ": [^\n]*\n", "")))
    N.act("agent_assign")
    has(N.question():gsub("%s+", " "), name .. " is missing")
    N.key("n")
  end
end)

T.test("a Straps that does not protect the approvals refuses them", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER }))
  N.lua("_G.kept = package.loaded['straps.protected_paths'] package.loaded['straps.protected_paths'] = { match = function() end }")
  N.act("agent_assign")
  local text = N.question():gsub("%s+", " ")
  N.key("n")
  N.lua("package.loaded['straps.protected_paths'] = kept")
  has(text, "this version of Straps does not protect the file with the approvals. Update Straps")
end)

T.test("a date without a repeater and a repeating date in the text can both be approved alone", function()
  for _, each in ipairs({ { date = "2099-01-05 Mon 03:00" }, { date = LATER, text = "On <2099-01-06 Tue +1w>." },
    { date = "2099-01-05 03:00 ++1w" } }) do
    local N = harness()
    N.open("org/a.org", task(each))
    N.act("agent_assign")
    N.press("a")
    N.wait("return approval.of('week') ~= nil")
  end
end)

T.test("only the bytes of the text count for the warning about the judge", function()
  local N = harness()
  local function at(text) return N.lua("local each = agents.steps.inspect(agents.steps.target(folder .. '/org/a.org', { id = 'week' "
    .. "})) return each.judged_bytes") end
  N.open("org/a.org", task({ date = LATER, text = "Write." }))
  local short = at()
  for _, each in ipairs({ { 2000, false }, { 2001, true } }) do
    N.open("org/a.org", task({ date = LATER, more = {}, text = "Write." .. ("x"):rep(each[1] - short) }))
    local bytes = at()
    N.lua("vim.api.nvim_buf_set_lines(0, 9, 9, false, { ':LOGBOOK:', '- Note taken on [2026-12-20 Sun 10:00] \\\\\\\\', '  Found.', "
      .. "':END:' }) vim.cmd('silent write')")
    N.act("agent_assign")
    local text = N.question():gsub("%s+", " ")
    N.key("n")
    has(text, "The newest is from [2026-12-20 Sun 10:00]")
    T.eq({ each[1], each[2] }, { bytes, text:find("The classifier reads only the first 2000 bytes of the request, and the text of "
      .. "this heading ends at byte 2001", 1, true) ~= nil })
  end
end)

T.test("the request names the newest note, and says nothing when the agent cannot read it or the notes go elsewhere", function()
  local N = harness()
  local function request(text)
    N.open("org/a.org", text)
    return N.lua("return table.concat(agents.steps.inspect(agents.steps.target(folder .. '/org/a.org', { id = 'week' })).message, '\\n')")
  end
  local drawer = ":LOGBOOK:\nCLOCK: [2026-12-21 Mon 03:00]--[2026-12-21 Mon 03:10] =>  0:10\n- State \"DONE\"       from \"TODO\"       "
    .. "[2026-12-21 Mon 03:12] \\\\\n  Newer result.\n- Note taken on [2026-12-14 Mon 03:12] \\\\\n  Older result.\n:END:\nWrite."
  for _, value in ipairs({ "unattended", "ask" }) do
    local text = request(task({ value = value, date = LATER, text = drawer }))
    has(text, "\n\nThe log of this heading has notes. The newest is from [2026-12-21 Mon 03:12]. Start by reading the heading with "
      .. "org_read and at = id:week, and look in the drawer LOGBOOK.")
    lacks(text, "Newer result")
  end
  for _, each in ipairs({
    { text = "Write." }, { text = drawer, tools = "exec org_update" },
    { text = (drawer:gsub("LOGBOOK", "NOTES")), more = { ":LOG_INTO_DRAWER: NOTES" } },
    { text = drawer, more = { ":LOG_INTO_DRAWER: nil" } }, { text = drawer, more = { ":LOG_INTO_DRAWER: a b:" } },
  }) do
    each.date = LATER
    lacks(request(task(each)), "The log of this heading")
  end
  lacks(request("#+STARTUP: nologdrawer\n" .. task({ date = LATER, text = drawer })), "The log of this heading")
  request(task({ date = LATER, more = { ":LOG_INTO_DRAWER: a b:" } }))
  N.act("agent_assign")
  has(N.question(), "This heading cannot be approved for unattended runs")
  N.key("n")
end)

T.test("the heading shows that it starts by itself, that it works unattended, and that its approval ended", function()
  local N = harness()
  local function words(id)
    return N.lua([[
      schedule.look()
      local place = require("straps-org.index").find_id(...)[1]
      local info = require("straps-org.facts").of(place.entry.outline, place.heading).look_again(place.path)
      return info.plan and info.plan.front or false
    ]], id)
  end
  N.open("org/a.org", task({ id = "words" }))
  N.act("agent_assign")
  N.press("a")
  N.wait("return #schedule.runs() == 1")
  T.eq("◆ due, starts by itself: ma shows it", words("words"))
  N.lua([[
    local each = schedule.runs()[1]
    local place = vim.fn.stdpath("state") .. "/straps-org/schedule/" .. each.task.key .. ".json"
    local value = vim.json.decode(table.concat(vim.fn.readfile(place), "\n"))
    local parent = vim.uv.os_getppid()
    _G.kept_state = vim.deepcopy(value)
    value.result, value.is_alone, value.handled, value.pid, value.server = "started", true, each.latest, parent, ""
    value.pid_start = schedule.start_of(parent)
    vim.fn.writefile({ vim.json.encode(value) }, place)
    schedule.look()
  ]])
  T.eq("◆ works unattended: ms stops it", words("words"))
  N.lua([[
    local each = schedule.tasks()[1]
    vim.fn.writefile({ vim.json.encode(kept_state) }, vim.fn.stdpath("state") .. "/straps-org/schedule/" .. each.key .. ".json")
  ]])
  N.type_unsaved("Write five lines.", "Write six lines.")
  T.eq("◆ due, waits until its file is saved: ma shows it", words("words"))
  N.lua("vim.cmd('silent write')")
  N.wait("return #schedule.runs() == 0 and #schedule.due() == 1")
  N.act("agent_assign")
  has(N.lua("return vim.inspect(select(2, asked()).title)"), "Approve for unattended runs")
  N.key("n")
end)

T.test("checkhealth counts the approved headings and names why no run could start", function()
  local N = harness()
  N.open("org/a.org", task({ id = "one", date = LATER, tools = "read edit" }) .. task({ id = "two", date = LATER, tools = "read edit" }))
  N.act("agent_assign")
  N.press("a")
  N.wait("return approval.of('one') ~= nil")
  local function health()
    N.lua("vim.cmd('checkhealth straps-org')")
    local text = N.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
    N.lua("vim.cmd('bwipeout!')")
    return text
  end
  local text = health()
  has(text, "Approved for unattended runs: 1. Without a valid approval, so they count like ask: 1.")
  lacks(text, "no unattended run could start")
  has(text, "except at headings that are approved for unattended runs.")
  lacks(text, "Approved headings count like ask")
  N.lua("timer.starts_runs = function() return false end")
  has(health(), "The timer for unattended runs is off, so nothing starts by itself until :Org schedule on. Approved headings "
    .. "count like ask.")
  N.lua("timer.starts_runs = function() return true end best_effort = {}")
  has(health(), "In this Neovim no unattended run could start, because straps-classifier is not in auto mode.")
end)

T.test("a Neovim with unsaved Org files says so in its mark, and takes it back after saving and closing", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER }))
  local function unsaved()
    return N.lua([[
      vim.wait(30)
      local place = vim.fn.stdpath("state") .. "/straps-org/open/" .. vim.uv.os_getpid() .. ".json"
      return vim.uv.fs_stat(place) and vim.json.decode(table.concat(vim.fn.readfile(place), "\n")).unsaved or "none"
    ]])
  end
  N.lua("schedule.look()")
  T.eq({}, unsaved())
  N.child.keys("omore<Esc>")
  T.eq({ N.folder .. "/org/a.org" }, unsaved())
  N.child.keys(":silent write<CR>")
  T.eq({}, unsaved())
  N.child.keys("omore<Esc>")
  T.eq(1, #unsaved())
  N.lua("vim.cmd('bwipeout!')")
  T.eq({}, unsaved())
  N.lua("vim.cmd('edit ' .. folder .. '/other/plain.txt') vim.api.nvim_buf_set_lines(0, -1, -1, false, { 'more' })")
  T.eq({}, unsaved())
  N.lua("vim.cmd('bwipeout!')")
end)

T.test("the minute check reads an unchanged Org buffer again and leaves a changed one alone", function()
  local N = harness()
  N.open("org/a.org", task({ date = LATER }))
  N.put("org/a.org", (task({ date = LATER }):gsub("five", "seven")))
  N.lua("_G.looks = 0 local usual = schedule.look schedule.look = function(...) looks = looks + 1 return usual(...) end")
  local function minute_check()
    N.lua("looks = 0 schedule.FIRST = 1 schedule.setup()")
    N.wait("return looks > 0")
  end
  minute_check()
  has(N.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')"), "seven")
  N.lua("vim.api.nvim_buf_set_lines(0, -1, -1, false, { 'mine' })")
  N.put("org/a.org", (task({ date = LATER }):gsub("five", "eight")))
  minute_check()
  local text = N.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
  has(text, "mine")
  lacks(text, "eight")
  N.lua("vim.cmd('bwipeout!')")
end)

if NOW then NOW.child.stop() end
