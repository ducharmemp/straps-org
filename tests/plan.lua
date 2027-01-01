local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local made = dofile(here .. "/plan_child.lua")
local children = {}

local function begin(options)
  local N = made.begin(options)
  children[#children + 1] = N.child
  return N
end

local N = begin()
local count = 0
local function test(name, body)
  T.test(name, function()
    N.clear()
    count = count + 1
    local file = ("org/f%d.org"):format(count)
    body(file, function(id, state) return made.done(N.folder .. "/" .. file, id, state) end, function(id) return ("f%d%s"):format(count, id) end)
  end)
end

local function three(id, more)
  local list = { { title = "One", id = id("a") }, { title = "Two", id = id("b"), depends = "previous" },
    { title = "Three", id = id("c"), depends = "previous" } }
  for position, each in pairs(more or {}) do
    list[position] = type(each) == "table" and vim.tbl_extend("force", list[position] or {}, each) or each
  end
  return made.text(list)
end

local function arm(from)
  from = from or N
  from.act("agent_plan")
  from.yes()
end

test("the steps run one after the other, each with its text, and the end is told", function(file, done, id)
  N.open(file, three(id))
  for _, each in ipairs({ "a", "b", "c" }) do N.play(id(each), done(id(each))) end
  N.act("agent_plan")
  local shown = N.question()
  N.yes()
  N.over()
  T.eq({ id("a"), id("a"), id("b"), id("b"), id("c"), id("c") }, N.lua("return vim.tbl_map(function(each) return each.id end, requests)"))
  local sent = N.lua("return { requests[1].text, requests[3].text, requests[5].text }")
  for position, each in ipairs(sent) do
    assert(shown:find(each, 1, true), "the question does not show the text of step " .. position .. ":\n" .. each .. "\n---\n" .. shown)
  end
  N.saw("The plan is finished: 3 steps, 210 tokens, ")
  T.eq(3, select(2, N.get(file):gsub(":AGENT_LAST:", "")))
  T.eq(nil, N.get(file):find(":AGENT:", 1, true))
end)

local function pressed(id)
  local text = N.lua("return shown_at(...) or vim.inspect(plan.status())", id)
  local key = text and (text:match(": (m%a) ") or text:match("then press (m%a)$"))
  assert(key, "no key is named: " .. tostring(text))
  N.lua("vim.wait(100)")
  N.notices()
  N.told = {}
  N.to(id)
  N.child.keys("," .. key)
  if key == "mp" or key == "mc" then N.ready() end
  T.eq({}, N.notices())
  return key
end

local function fails(id) N.play(id, { { fail = true } }) end
local function states(file)
  local out = {}
  for state in ("\n" .. N.get(file)):gmatch("\n%*+ (%u+) ") do out[#out + 1] = state end
  return table.concat(out, " ")
end

test("the question names each step, the sum, the added sentences and what yes writes", function(file)
  N.open(file, made.text({ "* DONE Before\n:PROPERTIES:\n:ID: q0\n:END:", { title = "One", depends = "q0" },
    { title = "Two", depends = "previous user", budget = 2500 }, { title = "Alone", id = "q9", depends = "user" } }), 5)
  N.act("agent_plan")
  local shown = N.question() or error(vim.inspect(N.notices()))
  local function has(text) assert(shown:find(text, 1, true), text .. " is not in:\n" .. shown) end
  has('Yes starts "One" now. The plan pauses before "Two" for another yes')
  has("2 steps, at most 3,500 tokens together")
  has("  · Before  done")
  has("  1 One     starts now")
  has("  2 Two     the plan pauses before it for another yes")
  has('New IDs   Yes writes an ID at "One", "Two"')
  has('Not here  "Alone" has DEPENDS and is not in this plan')
  has("Budget    2500 tokens from now on")
  has("Before you begin, read these earlier headings with org_read. Their states say what was finished:\n- id:q0  Before\n")
  has("This heading is part of a plan. When the work is complete, write the result below this heading and set it to DONE with org_update. "
    .. "If you cannot complete it, leave the state as it is and say why.\n\n* TODO One\n")
  has("A step before this one can use the network, and this step can run commands or Lua code. Harmful text from the network could "
    .. "make it run harmful commands or code")
  T.eq(nil, N.get(file):find("q0\n:BUDGET"))
  T.eq(1, select(2, N.get(file):gsub(":ID: q0", "")))
  N.key("n")
  T.eq({ vim.NIL, 0 }, { N.lua("return plan.status()"), N.lua("return #requests") })
  T.eq(nil, N.get(file):match("One\n:PROPERTIES:\n:ID:"))
end)

test("limits without org_update or org_read are warned about", function(file)
  N.open(file, made.text({ { title = "One", id = "w1", more = { ":TOOLS: read" } }, { title = "Two", id = "w2", depends = "previous",
    more = { ":TOOLS: edit" } } }))
  N.act("agent_plan")
  local shown = N.question()
  T.eq(1, select(2, shown:gsub("TOOLS do not allow org_update, so the plan pauses after this step until you set it to DONE", "")))
  T.eq(1, select(2, shown:gsub("TOOLS do not allow org_read, so it cannot read earlier results", "")))
  T.eq(nil, shown:find("can use the network", 1, true))
end)

test("a step that can run Lua after a step that can is warned about", function(file)
  N.lua("package.loaded['straps_classifier'] = { installed = true, effective = function() return { best_effort = { auto = true } } end }")
  for _, case in ipairs({ { "lua", "lua", true }, { "lua", "read", false }, { "read", "lua", false }, { "net", "lua", true }, { "lua",
    "exec", true } }) do
    N.open(file, made.text({ { title = "One", id = "u1", more = { ":TOOLS: org_update " .. case[1] } },
      { title = "Two", id = "u2", depends = "previous", more = { ":TOOLS: org_update " .. case[2] } } }))
    N.act("agent_plan")
    local shown = N.question() or error(vim.inspect(N.notices()))
    T.eq({ case, case[3] }, { case, shown:find("this step can run commands or Lua code", 1, true) ~= nil })
    N.key("n")
  end
  N.lua("package.loaded['straps_classifier'] = nil")
end)

local WRONG = {
  { "it has no BUDGET", { { budget = false } } },
  { "it is commented", { { title = "COMMENT One" } } },
  { "it is archived", { { title = "One  :ARCHIVE:" } } },
  { "it has a repeating date, so it cannot stay done", { { text = { "<2026-12-30 Wed +1w>" } } } },
  { "has no state", nil, function(id) return "* One\n:PROPERTIES:\n:ID: " .. id("a") .. "\n:BUDGET: 5\n:END:\n"
    .. made.text({ { title = "Two", id = id("b"), depends = id("a") } }) end },
  { "it is above or below", nil, function(id) return made.text({ { title = "One", id = id("a") }, { title = "In", id = id("b"), stars = "**",
    depends = id("c") }, { title = "Two", id = id("c"), depends = "previous" } }):gsub("Two\n(.-)previous", "Two\n%1" .. id("a")) end },
  { 'no heading in this file has the ID "nobody"', { [3] = { depends = "nobody" } } },
  { "a #+PROPERTY line cannot give DEPENDS", nil, function(id) return "#+PROPERTY: DEPENDS previous\n" .. three(id) end },
  { "in a circle", { { depends = "previous", title = "One" } }, function(id)
    return made.text({ { title = "One", id = id("a"), depends = id("b") }, { title = "Two", id = id("b"), depends = id("a") } }) end },
  { "is not in the option agents.models", { { more = { ":MODEL: other" } } } },
  { "it is done and still has an agent", { { state = "DONE", more = { ":AGENT: One 1234" } } } },
  { "this heading has an agent already", { { more = { ":AGENT: One 1234" } } } },
}
for _, each in ipairs(WRONG) do
  test("nothing is asked: " .. each[1], function(file, _, id)
    N.open(file, (each[3] and each[3](id) or three(id, each[2])))
    N.to(id("b"))
    N.act("agent_plan")
    N.saw(each[1])
    T.eq(false, N.question())
  end)
end

test("one message names every wrong heading with its line", function(file, _, id)
  N.open(file, three(id, { { budget = false }, [3] = { budget = "x" } }))
  N.act("agent_plan")
  N.saw('nothing was started. In ' .. vim.fs.basename(file) .. ': line 1, "One": it has no BUDGET. line 13, "Three": the limits cannot be used.')
end)

test("no DEPENDS and no plan is said, and mp shows the armed plan from anywhere", function(file, _, id)
  N.open(file, "* TODO Alone")
  N.act("agent_plan")
  N.saw("no heading here has DEPENDS")
  N.play(id("a"), { { hold = true } })
  N.open(file, three(id))
  arm()
  N.started(id("a"))
  N.open("org/other.org", "* TODO Alone")
  N.act("agent_plan")
  assert(N.question():find('Yes goes on after "One", which is at work', 1, true))
  assert(N.question():find("One    at work, goes on", 1, true))
end)

test("a failed run stops all steps, mc tries again, and the plan goes on", function(file, done, id)
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  N.shows(id("b"), "paused at One")
  N.shows(id("c"), "paused at One")
  N.saw(('The plan stopped: "One" in %s failed. Go there: ,mc tries again, or set it to DONE'):format(vim.fs.basename(file)))
  N.lua("vim.wait(100)")
  T.eq({}, vim.tbl_filter(function(each) return each:find("The plan stopped", 1, true) ~= nil end, N.notices()))
  T.eq(1, N.lua("return #requests"))
  for _, each in ipairs({ "a", "b", "c" }) do N.play(id(each), done(id(each))) end
  T.eq("mc", pressed(id("a")))
  T.eq(nil, N.question():find("This heading is part of a plan", 1, true))
  N.yes()
  N.over()
  T.eq("DONE DONE DONE", states(file))
end)

test("after a failure the user sets DONE, with a key or by typing", function(file, done, id)
  for _, how in ipairs({ "key", "typed" }) do
    N.clear()
    N.open(file, three(id))
    fails(id("a"))
    N.play(id("b"), { { hold = true } })
    arm()
    N.shows(id("a"), "◆ failed: mc tries again")
    if how == "key" then N.set(id("a"), "DONE") else N.type("* TODO One", "* DONE One") end
    N.started(id("b"))
    T.eq({ id("a") }, N.lua("return plan.status().finished"))
  end
end)

test("DONE before a failure does not count, and mp goes on", function(file, done, id)
  N.open(file, three(id))
  local list = done(id("a"))
  list[2] = { fail = true }
  N.play(id("a"), list)
  N.play(id("b"), { { hold = true } })
  arm()
  N.shows(id("a"), "◆ failed, so this DONE does not count: mp shows the rest")
  T.eq("DONE TODO TODO", states(file))
  T.eq("mp", pressed(id("a")))
  assert(N.question():find("One    done, but its run failed", 1, true))
  assert(N.question():find('Yes starts "Two" now', 1, true))
  N.yes()
  N.started(id("b"))
  T.eq(1, select(2, N.get(file):gsub(":AGENT_LAST: One", "")))
end)

test("a stop by the user, before and after DONE", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.to(id("a"))
  N.act("agent_stop")
  N.shows(id("a"), "◆ stopped: mc tries again")
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  T.eq("mc", pressed(id("a")))
  N.yes()
  N.holds()
  N.to(id("a"))
  N.act("agent_stop")
  N.shows(id("a"), "◆ stopped, so this DONE does not count: mp shows the rest")
end)

test("a used up budget, and mc says that it is full again", function(file, done, id)
  N.open(file, three(id, { { budget = 50 } }))
  N.play(id("a"), { { calls = { { "org_read" } } }, { calls = { { "org_read" } } }, {} })
  arm()
  N.shows(id("a"), "◆ budget used up: mc tries again")
  N.play(id("a"), done(id("a")))
  N.play(id("b"), { { hold = true } })
  T.eq("mc", pressed(id("a")))
  assert(N.question():find("The budget of 50 tokens was used up. With yes, the heading gets a new full budget", 1, true))
  N.yes()
  N.started(id("b"))
end)

test("DONE before the budget is used up does not count", function(file, done, id)
  N.open(file, three(id, { { budget = 50 } }))
  N.play(id("a"), { done(id("a"))[1], { calls = { { "org_read" } } }, {} })
  arm()
  N.shows(id("a"), "◆ budget used up, so this DONE does not count: mp shows the rest")
  N.saw(("One\" in %s used up its budget, so this DONE does not count. Go there: ,mp shows the rest"):format(vim.fs.basename(file)))
end)

test("a run that ends well without DONE waits for an answer in its session", function(file, done, id)
  N.open(file, three(id))
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  local session = N.lua("return agents.of(...).session", id("a"))
  T.eq("mo", pressed(id("a")))
  T.eq(session, N.lua("return vim.api.nvim_get_current_buf()"))
  N.play(id("a"), done(id("a")))
  N.play(id("b"), { { hold = true } })
  N.lua("assert(sessions.run(..., 'set it to DONE'))", session)
  N.started(id("b"))
end)

test("a last answer over the budget, or a closed session, names mc", function(file, done, id)
  N.open(file, three(id, { { budget = 20 } }))
  arm()
  N.shows(id("a"), "◆ ended without DONE: mc tries again")
  N.play(id("a"), done(id("a")))
  N.lua("vim.api.nvim_buf_delete(agents.of(...).session, { force = true })", id("a"))
  T.eq("mc", pressed(id("a")))
  assert(N.question():find("This heading is part of a plan", 1, true))
  N.yes()
  N.shows(id("a"), "◆ budget used up, so this DONE does not count: mp shows the rest")
end)

test("taken back: mp starts it again, and DONE by the user goes on", function(file, done, id)
  for _, how in ipairs({ "mp", "done" }) do
    N.clear()
    N.open(file, three(id))
    fails(id("a"))
    N.play(id("b"), { { hold = true } })
    arm()
    N.shows(id("a"), "◆ failed: mc tries again")
    N.to(id("a"))
    N.act("agent_release")
    N.shows(id("a"), "◆ taken back: mp starts it again")
    if how == "done" then
      N.set(id("a"), "DONE")
    else
      N.play(id("a"), done(id("a")))
      T.eq("mp", pressed(id("a")))
      assert(N.question():find("  1 One    starts now", 1, true))
      N.yes()
    end
    N.started(id("b"))
  end
end)

local function by_agent(file, id, state)
  N.lua([[
    local path, id, word = ...
    local address, result = require("straps-org.address"), nil
    local other = state.new_session()
    local outline = index.fresh(path).outline
    local heading = address.ids(outline)[id][1]
    edit.apply({ actor = { kind = "agent", session = other }, file = path,
      operations = { { op = "set", at = { id = id }, revisions = address.revisions(outline, heading), state = word } } },
      function(answer) result = answer end)
    vim.wait(2000, function() return result ~= nil end, 5)
    assert(result.ok, result.message)
  ]], N.folder .. "/" .. file, id, state)
end

local function by_program(id, state) N.lua("assert(require('straps-org.api').find((...)):set({ state = select(2, ...) }))", id, state) end

local function first_done(file, done, id, more)
  N.open(file, three(id, more))
  N.play(id("a"), done(id("a")))
  N.play(id("b"), { { hold = true } })
  arm()
  N.started(id("b"))
  N.holds()
end

test("DONE by another agent or a program does not count, and mp goes on", function(file, done, id)
  for _, by in ipairs({ "agent", "program" }) do
    N.clear()
    N.open(file, three(id))
    N.play(id("b"), { { hold = true } })
    arm()
    N.shows(id("a"), "◆ ended without DONE: mo opens the session")
    if by == "agent" then by_agent(file, id("a"), "DONE") else by_program(id("a"), "DONE") end
    N.shows(id("a"), "◆ DONE, not set by you or its agent: mp shows the rest")
    N.saw(('"One" in %s is DONE, not set by you or its agent. Go there: ,mp shows the rest'):format(vim.fs.basename(file)))
    T.eq("mp", pressed(id("a")))
    N.yes()
    N.started(id("b"))
  end
end)

test("DONE that the step's agent writes with a file tool, or its child session with an Org tool, counts", function(file, done, id)
  N.open(file, three(id))
  local path = N.folder .. "/" .. file
  N.play(id("a"), { { calls = { { "read_file", { path = path } } } },
    { calls = { { "edit_file", { path = path, old_string = "* TODO One", new_string = "* DONE One" } } } }, {} })
  N.play(id("b"), { { hold = true } })
  arm()
  N.started(id("b"))
  N.holds()
  N.lua([[
    local id, list = ...
    local child = child_of(agents.of(id).session, "help")
    replies[child] = list
    loop.start(child)
    vim.wait(2000, function() return not loop.running(child) end, 5)
    let_go()
  ]], id("b"), done(id("b")))
  N.started(id("c"))
end)

test("CANCELLED or FAILED at the step, after a good and after a failed run", function(file, done, id)
  local M2 = begin({ todo = { "TODO | DONE CANCELLED FAILED" } })
  for index, each in ipairs({ { "CANCELLED", "dropped", false }, { "CANCELLED", "dropped", true }, { "FAILED", "set to FAILED", false } }) do
    local function own(name) return ("%s%d%s"):format("s", index, name) end
    local path = ("org/own%d.org"):format(index)
    M2.clear()
    M2.open(path, three(own))
    M2.play(own("b"), { { hold = true } })
    if each[3] then M2.play(own("a"), { { fail = true } }) end
    arm(M2)
    M2.shows(own("a"), each[3] and "◆ failed: mc tries again" or "◆ ended without DONE: mo opens the session")
    M2.set(own("a"), each[1])
    M2.shows(own("a"), ("◆ %s: mp shows the rest"):format(each[2]))
    M2.act("agent_plan")
    assert(M2.question():find("One    " .. each[2] .. ", the plan goes on without it", 1, true), M2.question())
    M2.yes()
    M2.started(own("b"))
  end
  M2.clear()
  M2.open("org/late.org", three(function(name) return "t" .. name end))
  M2.play("ta", made.done(M2.folder .. "/org/late.org", "ta", "CANCELLED"))
  arm(M2)
  M2.shows("ta", "◆ dropped: mp shows the rest")
  M2.set("ta", "DONE")
  M2.started("tb")
end)

test("a repeating date that comes later, and DONE twice", function(file, done, id)
  N.open(file, three(id))
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.type("Text of One.", "<2026-12-30 Wed +1w>")
  for _ = 1, 2 do
    N.set(id("a"), "DONE")
    N.shows(id("a"), "◆ repeats, so it cannot be DONE: remove the repeater, then set DONE")
  end
  N.saw("Go there and remove the repeater, then set DONE")
  local line = N.get(file):match("<20%d%d[^\n]-%+1w>")
  N.type(line, "no date")
  N.play(id("b"), { { hold = true } })
  N.set(id("a"), "DONE")
  N.started(id("b"))
end)

test("agents.states: a word that the plugin writes is no DONE of the agent, and none is written over DONE", function(_, _)
  for index, word in ipairs({ "REVIEW", "DONE" }) do
    local other = begin({ todo = { "TODO WORK REVIEW | DONE" }, states = { running = "WORK", done = word } })
    local file = ("org/w%d.org"):format(index)
    other.open(file, three(function(name) return "w" .. name end))
    arm(other)
    other.shows("wa", word == "DONE" and "◆ ended without DONE, this state is from the plugin: mp shows the rest" or "◆ ended without DONE: mo opens the session")
    T.eq(word, other.get(file):match("%* (%u+) One"))
    other.clear()
    other.open(file, three(function(name) return "w" .. name end, { { budget = 50 } }))
    local list = made.done(other.folder .. "/" .. file, "wa")
    list[2] = { calls = { { "org_read" } } }
    other.play("wa", list)
    arm(other)
    other.shows("wa", "◆ budget used up, so this DONE does not count: mp shows the rest")
    T.eq("DONE", other.get(file):match("%* (%u+) One"))
    other.play("wa", {})
    other.play("wb", { { hold = true } })
    other.to("wa")
    other.act("agent_continue")
    other.yes()
    other.started("wb")
    T.eq({ "DONE", "WORK" }, { other.get(file):match("%* (%u+) One.*%* (%u+) Two") })
  end
end)

test("a finished or later step that gets an agent of its own", function(file, done, id)
  for index, each in ipairs({ "a", "c" }) do
    N.clear()
    first_done(file, done, id)
    N.to(id(each))
    N.act("agent_assign")
    N.yes()
    N.shows(id(each), "◆ has an agent outside the plan: mr takes it back")
    N.lua("let_go()")
    N.shows(id("b"), "◆ ended without DONE: mo opens the session")
    N.set(id("b"), "DONE")
    N.shows(id(each), "◆ has an agent outside the plan: mr takes it back")
    T.eq("mr", pressed(id(each)))
    N.shows(id(each), "◆ had an agent outside the plan: mp shows the rest")
    T.eq("mp", pressed(id(each)))
    N.yes()
    if index == 1 then N.started(id("c")) else N.wait("return #requests > 0") end
  end
end)

test("a finished step that is opened again, by the user or by an agent, stays a pause until mp", function(file, done, id)
  first_done(file, done, id)
  N.set(id("a"), "TODO")
  N.shows(id("a"), "◆ opened again: mp shows the rest")
  T.eq("next, Two is at work", N.lua("return shown_at(...)", id("c")))
  N.play(id("b"), {})
  N.set(id("a"), "DONE")
  N.lua("vim.wait(150)")
  N.lua("let_go()")
  N.set(id("b"), "DONE")
  N.shows(id("c"), "paused at One")
  N.saw('"One" in ' .. vim.fs.basename(file) .. " was opened again")
  N.play(id("c"), { { hold = true } })
  T.eq("mp", pressed(id("a")))
  N.yes()
  N.started(id("c"))
  by_agent(file, id("a"), "TODO")
  by_agent(file, id("a"), "DONE")
  N.shows(id("a"), "◆ DONE, not set by you: mp shows the rest")
end)

test("a quick change of a finished step that ends in DONE by the user is no pause", function(file, done, id)
  first_done(file, done, id)
  N.lua("plan.PAUSE = 400")
  N.set(id("a"), "TODO")
  N.set(id("a"), "DONE")
  N.lua("vim.wait(500)")
  T.eq(false, N.lua("return shown_at(...) or false", id("a")))
  N.lua("plan.PAUSE = 40")
end)

local COMPARED = {
  text = { "Text of Three.", "Other text." },
  title = { "* TODO Three", "* TODO Three and more" },
  budget = { ":BUDGET: 1003", ":BUDGET: 1004" },
  names = { ":DEPENDS: previous", ":DEPENDS: %s" },
  user = { ":DEPENDS: previous", ":DEPENDS: previous user" },
  state = { "* TODO Three", "* DONE Three" },
  child = { "Text of Three.", "Text of Three.\n** Below" },
  tools = { ":BUDGET: 1003", ":BUDGET: 1003\n:TOOLS: read" },
  model = { ":BUDGET: 1003", ":BUDGET: 1003\n:MODEL: small" },
}
for name, each in vim.spairs(COMPARED) do
  test("a later step differs, and the plan goes on when it is as before: " .. name, function(file, done, id)
    N.open(file, three(id, { [3] = { budget = 1003 } }))
    N.play(id("a"), { { hold = true } })
    N.play(id("b"), { { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
    local lines = N.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
    local new = each[2]:format(id("a"))
    if name == "names" or name == "user" then
      N.type(":ID: " .. id("c"), ":ID: " .. id("c") .. "\n:X: 1")
      N.type(":X: 1", nil)
      N.lua([[
        local from, to = ...
        local rows = vim.api.nvim_buf_get_lines(0, 0, -1, false)
        for row = #rows, 1, -1 do
          if rows[row] == from then vim.api.nvim_buf_set_lines(0, row - 1, row, false, { to }) break end
        end
        vim.cmd("silent write")
      ]], each[1], new)
    else
      N.type(each[1], new)
    end
    N.wait("return (shown_at(...) or ''):find('changed since your yes: mp shows the rest', 1, true) ~= nil", id("c"))
    local text = N.lua("return shown_at(...)", id("c"))
    local number = tonumber(text:match("^◆ line (%d+) changed since your yes"))
    assert(number, text)
    T.eq(new:match("[^\n]*$"), N.lua("return vim.fn.getline(...)", number))
    T.eq("next, One is at work", N.lua("return shown_at(...)", id("b")))
    N.play(id("a"), {})
    N.lua("let_go()")
    N.set(id("a"), "DONE")
    N.shows(id("b"), "paused at Three")
    N.saw((" in %s is not as you saw it: line %d changed since your yes. Go there: ,mp shows the rest, or undo the change"):format(
      vim.fs.basename(file), N.lua("return tonumber(shown_at(...):match('line (%d+)'))", id("c"))))
    T.eq({}, N.lua("local id = ... return vim.tbl_filter(function(each) return each.id ~= id end, requests)", id("a")))
    N.lua([[
      local rows, three = vim.api.nvim_buf_get_lines(0, 0, -1, false), nil
      local old = ...
      local function from(list) for row = #list, 1, -1 do if list[row]:find("^%* %u+ Three") then return row end end end
      vim.api.nvim_buf_set_lines(0, from(rows) - 1, -1, false, vim.list_slice(old, from(old)))
      vim.cmd("silent write")
    ]], lines)
    N.started(id("b"))
  end)
end

test("the model, the place and the order are compared too", function(file, done, id)
  N.open(file, made.text({ { title = "One", id = id("a") }, { title = "Two", id = id("b"), depends = id("a") },
    { title = "Three", id = id("c"), depends = id("a") } }))
  N.play(id("a"), { { hold = true } })
  arm()
  N.holds()
  N.shows(id("b"), "next, One is at work")
  N.lua("require('straps').config.model = 'small' vim.cmd('silent write')")
  N.shows(id("b"), "◆ the model of Straps changed since your yes: mp shows the rest")
  N.lua("require('straps').config.model = 'fixture' vim.cmd('silent write')")
  N.shows(id("b"), "next, One is at work")
  N.lua("local usual = agents.steps.place _G.usual_place = usual agents.steps.place = function() return { protected = 'x' } end vim.cmd('silent write')")
  N.shows(id("b"), "◆ a warning about the file changed since your yes: mp shows the rest")
  N.lua("agents.steps.place = usual_place vim.cmd('silent write')")
  N.shows(id("b"), "next, One is at work")
  N.lua([[
    local rows = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local at = {}
    for row, line in ipairs(rows) do if line:find("^%* ") then at[#at + 1] = row end end
    local out = vim.list_slice(rows, 1, at[2] - 1)
    vim.list_extend(out, vim.list_slice(rows, at[3]))
    vim.list_extend(out, vim.list_slice(rows, at[2], at[3] - 1))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, out)
    vim.cmd("silent write")
  ]])
  N.shows(id("b"), "◆ the order of the steps changed since your yes: mp shows the rest")
end)

local function lines_with(text)
  local out = {}
  for row, line in ipairs(N.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")) do if line == text then out[#out + 1] = row end end
  return unpack(out)
end

test("a later step that is gone or stands twice", function(file, done, id)
  first_done(file, done, id)
  local lines = N.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
  local start
  for row, line in ipairs(lines) do if line == "* TODO Three" then start = row end end
  N.lua("vim.api.nvim_buf_set_lines(0, (...) - 1, -1, false, {}) vim.cmd('silent write')", start)
  N.shows(id("b"), '◆ the ID of "Three" is not in this file: mp shows the rest')
  N.lua("local all, start = ... vim.api.nvim_buf_set_lines(0, -1, -1, false, vim.list_slice(all, start)) vim.cmd('silent write')", lines, start)
  N.lua("local all, start = ... vim.api.nvim_buf_set_lines(0, -1, -1, false, vim.list_slice(all, start)) vim.cmd('silent write')", lines, start)
  local first, second = lines_with("* TODO Three")
  N.shows(id("b"), ('◆ the ID of "Three" is in this file twice: repair line %d, then press mp'):format(second))
  N.play(id("b"), {})
  N.lua("let_go()")
  N.set(id("b"), "DONE")
  first, second = lines_with("* TODO Three")
  N.saw(('The plan stopped: the ID of "Three" is in this file twice. Repair line %d first: its ID is also at line %d. Delete it at one of them. Then press ,mp')
    :format(second, first))
end)

test("the plan pauses before user, and mp starts the step", function(file, done, id)
  N.open(file, three(id, { [2] = { depends = "previous user" } }))
  N.play(id("a"), done(id("a")))
  N.play(id("b"), { { hold = true } })
  arm()
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  N.shows(id("c"), "paused at Two")
  N.saw(('Everything before "Two" in %s is done. ,mp there asks for your yes'):format(vim.fs.basename(file)))
  T.eq("mp", pressed(id("b")))
  assert(N.question():find('Everything before "Two" is done. Yes starts it now', 1, true))
  N.yes()
  N.started(id("b"))
end)

test("a refusal and a start that fails pause until mp", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { hold = true } })
  arm()
  N.holds()
  N.type("Text of Two.", "Text of Two.")
  N.lua("local usual = agents.steps.inspect _G.usual_inspect = usual agents.steps.inspect = function(...) local view = usual(...) view.refused = 'stop the clock first' return view end")
  N.play(id("a"), {})
  N.lua("let_go()")
  N.set(id("a"), "DONE")
  N.shows(id("b"), "◆ stop the clock first: repair this, then press mp")
  N.saw(('"Two" in %s cannot start: stop the clock first'):format(vim.fs.basename(file)))
  N.lua("agents.steps.inspect = usual_inspect vim.wait(100)")
  T.eq("◆ stop the clock first", N.lua("return (shown_at(...) or ''):match('^[^:]*')", id("b")))
  N.lua("local usual = agents.steps.start _G.usual_start = usual agents.steps.start = function() return nil, 'not today' end")
  T.eq("mp", pressed(id("b")))
  N.yes()
  N.shows(id("b"), "◆ nothing was started: not today: mp shows the rest")
  T.eq(1, N.lua("return #requests"))
  N.lua("agents.steps.start = usual_start")
  N.lua("local usual = sessions.run sessions.run = function() sessions.run = usual return nil, 'not today' end")
  T.eq("mp", pressed(id("b")))
  N.yes()
  N.shows(id("b"), "◆ failed: mc tries again")
end)

local function waits_for(id, cause) N.shows(id, cause == "" and "next" or "next, " .. cause) end

test("the messages of a plan wait, and a refusal comes at once", function(file, done, id)
  N.open(file, three(id))
  T.eq({ "answer", 1 }, N.child.kind("no plan is running", function() N.act("agent_plan_end") end))
  N.play(id("a"), { { hold = true, fail = true } })
  arm()
  N.started(id("a"))
  N.holds()
  T.eq({ "show", 1 }, N.child.kind("The plan stopped", function() N.lua("let_go()") end))
  T.eq({ "answer", 1 }, N.child.kind("has ended", function() N.act("agent_plan_end") end))
  N.open(file, three(id))
  for _, each in ipairs({ "a", "b" }) do N.play(id(each), done(id(each))) end
  N.play(id("c"), { done(id("c"))[1], { hold = true } })
  arm()
  N.started(id("c"))
  N.holds()
  T.eq({ "show", 1 }, N.child.kind("The plan is finished", function()
    N.lua("let_go()")
    N.over()
  end))
  N.open(file, three(id))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("plan.PAUSE = 2000 plan.TELL = 60 let_go()")
  N.wait("return shown_at(...) == 'next'", id("b"))
  T.eq({ "show", 1 }, N.child.kind("The next step waits", function() N.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '# text' })") end))
  N.lua("plan.PAUSE = 40 plan.TELL = 60000 vim.cmd('silent write')")
  N.started(id("b"))
end)

test("DONE that the user types counts at the save", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { hold = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("let_go()")
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.child.keys("i")
  N.lua("vim.wait(100)")
  local row = N.lua("return vim.api.nvim_win_get_cursor(0)[1]")
  N.lua("vim.api.nvim_set_current_line('* DONE One')")
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.child.keys("<Esc>")
  N.lua("vim.wait(100)")
  T.eq({ 1, "◆ ended without DONE: mo opens the session" }, { row, N.lua("return shown_at(...)", id("a")) })
  N.lua("vim.cmd('silent write')")
  N.started(id("b"))
end)

local WAITS = {
  { "when you are in Normal mode", keys = { "i", "<C-\\><C-n>" }, is_silent = true },
  { "when you are in Normal mode", keys = { "qa", "q" } },
  { "when you are in Normal mode", keys = { ":x", "<C-\\><C-n>" }, is_silent = true },
  { "after the open question", "agents.steps.ask({}, { title = 'x', does = 'y', keys = { { 'y', 'yes' } }, on_answer = function() end })",
    "vim.api.nvim_win_close(asked(), true)" },
  { "when you are in %s/other", "vim.cmd('cd ' .. folder .. '/org')", "vim.cmd('cd ' .. folder .. '/other')" },
  { "when you are in %s/other", "vim.cmd('lcd ' .. folder .. '/org')", "vim.cmd('lcd ' .. folder .. '/other')" },
  { "when you are in %s/other", "vim.cmd('lcd ' .. folder .. '/other | new | cd ' .. folder .. '/org | wincmd p')",
    "vim.cmd('wincmd p | cd ' .. folder .. '/other | close')", moves = true },
  { "save the file first", "vim.api.nvim_buf_set_lines(0, 0, 0, false, { '# text' })", "vim.cmd('silent write')" },
  { "the Org files are being read", "_G.usual_status = index.status index.status = function() return { complete = false, loading = true } end",
    "index.status = usual_status" },
}
for position, each in ipairs(WAITS) do
  test(("the next step waits: %d %s"):format(position, each[1]), function(file, done, id)
    N.lua("vim.cmd('cd ' .. folder .. '/other')")
    N.open(file, three(id))
    N.play(id("b"), { { hold = true } })
    N.play(id("a"), { done(id("a"))[1], { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
    N.lua("plan.PAUSE = 150 plan.TELL = 60 let_go()")
    N.wait("return shown_at(...) == 'next'", id("b"))
    if each.keys then N.child.keys(each.keys[1]) else N.lua(each[2]) end
    waits_for(id("b"), each[1]:format(N.folder))
    local function waits_told()
      return vim.tbl_filter(function(text) return text:find("The next step waits", 1, true) ~= nil end, N.notices())
    end
    if not each.is_silent then N.saw(('The next step waits: "Two" in %s. '):format(vim.fs.basename(file))) end
    N.lua("vim.wait(300)")
    T.eq({}, waits_told())
    T.eq({}, N.lua("local id = ... return vim.tbl_filter(function(one) return one.id == id end, requests)", id("b")))
    local place = N.lua("return { vim.api.nvim_get_current_win(), #vim.api.nvim_list_wins() }")
    if each.keys then N.child.keys(each.keys[2]) else N.lua(each[3]) end
    N.started(id("b"))
    T.eq({}, vim.tbl_filter(function(text) return text:find("Normal mode", 1, true) ~= nil end, waits_told()))
    if position ~= 4 and not each.moves then T.eq(place, N.lua("return { vim.api.nvim_get_current_win(), #vim.api.nvim_list_wins() }")) end
    N.lua("plan.PAUSE = 40 plan.TELL = 60000")
  end)
end

test("a finished step that is dropped or gets another word", function(_, _)
  for index, each in ipairs({ { "CANCELLED", "◆ dropped: mp shows the rest" }, { "FAILED", "◆ set to FAILED: mp shows the rest" } }) do
    local other = begin({ todo = { "TODO | DONE CANCELLED FAILED" } })
    local file = ("org/g%d.org"):format(index)
    other.open(file, three(function(name) return "g" .. name end))
    other.play("ga", made.done(other.folder .. "/" .. file, "ga"))
    other.play("gb", { { hold = true } })
    arm(other)
    other.started("gb")
    other.holds()
    other.set("ga", each[1])
    other.shows("ga", each[2])
    T.eq("next, Two is at work", other.lua("return shown_at(...)", "gc"))
  end
end)

test("limits from above a later step and a heading before `previous` are differences", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '#+PROPERTY: TOOLS read' }) vim.cmd('silent write')")
  N.shows(id("b"), "◆ TOOLS changed since your yes: mp shows the rest")
  N.lua("vim.api.nvim_buf_set_lines(0, 0, 1, false, {}) vim.cmd('silent write')")
  N.shows(id("b"), "next, One is at work")
  N.type("* TODO Two", "* TODO Between\n* TODO Two")
  N.shows(id("b"), "◆ what DEPENDS names changed since your yes: repair line 11, then press mp")
end)

test("a later step that names an archived finished step is no difference", function(file, done, id)
  first_done(file, done, id, { [3] = { depends = id("a") .. " previous" } })
  N.to(id("a"))
  N.lua("assert(actions.guard(function() actions.by_name.archive.run(actions.context()) end)) vim.cmd('silent write')")
  N.lua("vim.wait(150)")
  T.eq("next, Two is at work", N.lua("return shown_at(...)", id("c")))
end)

test("a waiting step looks at the mode and at a finished step again before it starts", function(file, done, id)
  N.lua("vim.cmd('cd ' .. folder .. '/other')")
  N.open(file, three(id))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("vim.cmd('cd ' .. folder .. '/org') let_go()")
  waits_for(id("b"), ("when you are in %s/other"):format(N.folder))
  N.child.keys("i")
  N.lua("vim.cmd('cd ' .. folder .. '/other')")
  waits_for(id("b"), "when you are in Normal mode")
  N.lua("vim.cmd('cd ' .. folder .. '/org')")
  N.child.keys("<Esc>")
  waits_for(id("b"), ("when you are in %s/other"):format(N.folder))
  N.lua("plan.PAUSE = 400")
  N.set(id("a"), "TODO")
  N.lua("vim.cmd('cd ' .. folder .. '/other') vim.wait(200)")
  T.eq("next", N.lua("return shown_at(...)", id("b")))
  N.shows(id("a"), "◆ opened again: mp shows the rest")
  T.eq({}, N.lua("local id = ... return vim.tbl_filter(function(one) return one.id == id end, requests)", id("b")))
  N.lua("plan.PAUSE = 40")
end)

test("the next step waits while the file cannot be written or is changed on disk", function(file, done, id)
  local PATH = N.folder .. "/" .. file
  local cases = {
    { "vim.uv.fs_chmod(..., 256)", "vim.uv.fs_chmod(..., 420)" },
    { "vim.o.autoread = false local lines = vim.fn.readfile(...) lines[#lines + 1] = 'a line' vim.fn.writefile(lines, ...)",
      "vim.cmd('silent edit!') vim.o.autoread = true" },
  }
  for index, each in ipairs(cases) do
    N.clear()
    N.lua("vim.cmd('cd ' .. folder .. '/other')")
    N.open(file, three(id) .. "\n* A last heading")
    N.play(id("a"), { done(id("a"))[1], { hold = true } })
    N.play(id("b"), { { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
    N.lua("vim.cmd('cd ' .. folder .. '/org') let_go()")
    waits_for(id("b"), ("when you are in %s/other"):format(N.folder))
    N.lua(each[1], PATH)
    N.lua("vim.cmd('cd ' .. folder .. '/other') vim.wait(150)")
    local shown = N.lua("return shown_at(...)", id("b"))
    assert(shown:find("^next, ") and shown:find(index == 1 and "read%-only" or "disk"), shown)
    T.eq({}, N.lua("local id = ... return vim.tbl_filter(function(one) return one.id == id end, requests)", id("b")))
    N.lua(each[2], PATH)
    N.started(id("b"))
  end
end)

test("the next step waits until the end of the last one is written", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), done(id("a")))
  N.play(id("b"), { { hold = true } })
  N.lua([[
    _G.usual_condition = agents.steps.condition
    agents.steps.condition = function(work)
      local out = usual_condition(work)
      out.is_open = true
      return out
    end
  ]])
  arm()
  waits_for(id("b"), "the result of One is being saved")
  N.lua("vim.wait(100)")
  T.eq({}, N.lua("local id = ... return vim.tbl_filter(function(one) return one.id == id end, requests)", id("b")))
  N.lua("agents.steps.condition = usual_condition")
  N.started(id("b"))
end)

test("the result of a step waits for the save too", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '# text' }) let_go()")
  waits_for(id("b"), "save the file first")
  N.lua("vim.cmd('silent write')")
  N.started(id("b"))
end)

test("while a child session works there is no start, and a stop of it pauses", function(file, done, id)
  for _, how in ipairs({ "end", "stop", "budget" }) do
    N.clear()
    N.open(file, three(id, { { budget = 100 } }))
    N.play(id("a"), { done(id("a"))[1], { hold = true } })
    N.play(id("b"), { { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
    local session = N.lua([[
      local session = agents.of((...)).session
      _G.child = child_of(session, "help")
      replies[child] = { { hold = true, usage = { select(2, ...), 0 }, calls = select(2, ...) > 50 and { { "org_read" } } or nil }, {} }
      loop.start(child)
      vim.wait(2000, function() return held[child] ~= nil end, 5)
      held[session]()
      return session
    ]], id("a"), how == "budget" and 90 or 5)
    N.lua("vim.wait(200)")
    T.eq(id("a"), N.lua("return plan.status().current"))
    T.eq({ true, false }, N.lua("return { loop.running(child), loop.running(...) }", session))
    T.eq("next, One is at work", N.lua("return shown_at(...)", id("b")))
    if how == "stop" then
      N.to(id("a"))
      N.act("agent_stop")
      N.shows(id("a"), "◆ stopped, so this DONE does not count: mp shows the rest")
    else
      N.lua("let_go()")
      if how == "budget" then N.shows(id("a"), "◆ budget used up, so this DONE does not count: mp shows the rest") else N.started(id("b")) end
    end
  end
end)

test("a parent that its child wakes is at work again before the plan goes on", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), done(id("a")))
  N.play(id("b"), { { hold = true } })
  N.lua("plan.PAUSE = 400")
  arm()
  N.wait("return shown_at(...) == 'next'", id("b"))
  local session = N.lua("return agents.of(...).session", id("a"))
  N.play(id("a"), { { hold = true } })
  N.lua("assert(sessions.run(..., 'your child has ended'))", session)
  N.lua("vim.wait(500)")
  T.eq({ id("a"), "next, One is at work" }, N.lua("return { plan.status().current, shown_at(...) }", id("b")))
  N.lua("let_go() plan.PAUSE = 40")
  N.started(id("b"))
end)

test("the question comes again when a line of it is not true any more", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { hold = true, fail = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.act("agent_plan")
  assert(N.question():find("One    at work, goes on", 1, true))
  N.lua("let_go()")
  N.idle()
  N.yes()
  assert(N.question():find("The headings or a check changed since the question, so nothing was started yet", 1, true))
  assert(N.question():find("One    failed, yes does not start it again", 1, true))
  assert(N.question():find('Yes accepts this list and starts nothing now. The plan goes on after you press ,mc at "One", or set it to DONE', 1, true))
  N.yes()
  N.lua("vim.wait(200)")
  T.eq(1, N.lua("return #requests"))
  N.shows(id("a"), "◆ failed: mc tries again")
  N.clear()
  N.open(file, three(id))
  N.act("agent_plan")
  N.lua("vim.fn.writefile(vim.tbl_map(function(line) return (line:gsub('Text of Two', 'Other')) end, vim.fn.readfile((...))), (...)) vim.cmd('checktime')",
    N.folder .. "/" .. file)
  N.yes()
  assert(N.question():find("Other", 1, true))
end)

test("mp while a step works takes a sixth heading, and a finished step that is archived is no difference", function(file, done, id)
  first_done(file, done, id)
  N.lua("vim.api.nvim_buf_set_lines(0, -1, -1, false, vim.split(..., '\\n')) vim.cmd('silent write')",
    made.text({ { title = "Four", id = id("d"), depends = "previous" } }))
  N.lua("vim.wait(100)")
  T.eq("next, Two is at work", N.lua("return shown_at(...)", id("c")))
  N.to(id("a"))
  N.lua("assert(actions.guard(function() actions.by_name.archive.run(actions.context()) end)) vim.cmd('silent write')")
  T.eq(nil, N.get(file):find("One", 1, true) and N.get(file))
  N.lua("vim.wait(150)")
  T.eq("next, Two is at work", N.lua("return shown_at(...)", id("c")))
  N.to(id("c"))
  N.act("agent_plan")
  local shown = N.question()
  assert(shown:find("One    finished, its ID is not in this file any more", 1, true), shown)
  assert(shown:find("Two    at work, goes on", 1, true), shown)
  assert(shown:find("  2 Four", 1, true), shown)
  N.yes()
  for _, each in ipairs({ "c", "d" }) do N.play(id(each), done(id(each))) end
  N.lua("let_go()")
  N.set(id("b"), "DONE")
  N.over()
  N.saw("The plan is finished: 4 steps, ")
end)

test("the agent of a step changes its own title and text, and the next step shows no change", function(file, done, id)
  N.open(file, three(id))
  local list = done(id("a"))
  table.insert(list, 1, { calls = { { "org_update", { file = N.folder .. "/" .. file, at = "id:" .. id("a"), title = "Uno", text = "The result." } } } })
  N.play(id("a"), list)
  N.play(id("b"), { { hold = true } })
  arm()
  N.started(id("b"))
  assert(N.lua("return requests[#requests].text"):find("- id:" .. id("a") .. "  One", 1, true))
end)

test("mx ends the plan and the agent goes on, and a new plan ends the old one", function(file, done, id)
  first_done(file, done, id)
  N.act("agent_plan_end")
  N.saw(('The plan in %s has ended. The agent goes on at "Two"'):format(vim.fs.basename(file)))
  T.eq({ vim.NIL, "running" }, N.lua("return { plan.status() or vim.NIL, agents.of(...).phase }", id("b")))
  N.lua("let_go()")
  N.act("agent_plan_end")
  N.saw("no plan is running")
  N.clear()
  first_done(file, done, id)
  N.open("org/second.org", made.text({ { title = "Own", id = "z1" .. id("x") }, { title = "Next", id = "z2" .. id("x"), depends = "previous" } }))
  N.act("agent_plan")
  assert(N.question():find(('This ends the plan in %s. Its agent goes on at "Two", beside the new plan'):format(vim.fs.basename(file)), 1, true))
  N.play("z1" .. id("x"), { { hold = true } })
  N.lua([[
    _G.drawn_again = {}
    vim.api.nvim_create_autocmd("User", { pattern = "StrapsOrgAgent", callback = function(event) drawn_again[event.data.id] = true end })
  ]])
  N.yes()
  N.started("z1" .. id("x"))
  T.eq({ "running", true }, N.lua("local b, c = ... return { agents.of(b).phase, drawn_again[c] }", id("b"), id("c")))
end)

test("two Neovims: the second one refuses a step that has an agent", function(file, done, id)
  first_done(file, done, id)
  local other = begin({ folder = N.folder })
  other.open(file)
  other.act("agent_plan")
  other.saw('"Two": this heading has an agent already')
  T.eq(false, other.question())
end)

test("DEPENDS without an armed plan shows what comes before, and nothing at a done heading", function(file, done, id)
  N.open(file, made.text({ { title = "One", id = id("a") }, { title = "Two", id = id("b"), depends = "previous" },
    { title = "Three", id = id("c"), depends = id("a") .. " previous" }, { title = "Four", id = id("d"), depends = "user" },
    { title = "Five", state = "DONE", depends = "previous" } }))
  local screen
  vim.wait(3000, function()
    screen = table.concat(N.child.screen(), "\n")
    return select(2, screen:gsub("after One", "")) == 2
  end, 20)
  T.eq(2, select(2, screen:gsub("after One", "")))
  assert(screen:find("after One and 1 more", 1, true), screen)
  assert(screen:find("after your yes", 1, true), screen)
  T.eq(nil, screen:find("after Four", 1, true))
end)

test("a protected file is named, and yes writes there", function(file, done, id)
  N.lua([[
    local paths = require("straps-org.paths")
    _G.usual_protected = paths.protected
    paths.protected = function() return "a rule", true end
  ]])
  N.open(file, made.text({ { title = "One", id = id("a") }, { title = "Two", depends = "previous" } }))
  N.play(id("a"), { { hold = true } })
  N.act("agent_plan")
  assert(N.question():find("The path is protected (a rule)", 1, true))
  N.yes()
  N.started(id("a"))
  assert(N.get(file):match("Two\n:PROPERTIES:\n.-:ID: %x"))
  N.lua("require('straps-org.paths').protected = usual_protected")
end)

local function text_of(title, words) return ("* TODO %s\n:PROPERTIES:\n:DEPENDS: %s\n:END:\nText of %s."):format(title, words, title) end

test("steps that an agent adds with org_insert do not start, and the next question shows them", function(file, done, id)
  local path = N.folder .. "/" .. file
  N.open(file, "#+PROPERTY: BUDGET 1000\n" .. made.text({ { title = "One", id = id("a"), budget = false },
    { title = "Two", id = id("b"), depends = "previous", budget = false } }), 2)
  local new = text_of("Three", id("b")):gsub(":DEPENDS", ":ID: step:three\n:DEPENDS", 1) .. "\n" .. text_of("Four", "step:three")
  N.play(id("a"), { { calls = { { "org_insert", { file = path, text = new } } } }, done(id("a"))[1], {} })
  N.play(id("b"), done(id("b")))
  arm()
  N.over()
  N.saw("The plan is finished: 2 steps, ")
  N.lua("vim.wait(250)")
  T.eq({ [id("a")] = true, [id("b")] = true }, N.lua("local out = {} for _, each in ipairs(requests) do out[each.id or 'none'] = true end return out"))
  T.eq("DONE DONE TODO TODO", states(file))
  N.child.at(#vim.fn.readfile(path))
  N.act("agent_plan")
  local shown = N.question()
  for _, words in ipairs({ "Three", "Text of Three.", "Four", "Text of Four." }) do
    assert(shown and shown:find(words, 1, true), "the question does not show " .. words .. ":\n" .. tostring(shown))
  end
  N.key("n")
end)

test("a heading that an agent adds before `previous` pauses the plan", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { calls = { { "org_insert", { file = N.folder .. "/" .. file, at = "id:" .. id("a"), place = "after", text = "* TODO Between" } } } },
    done(id("a"))[1], {} })
  arm()
  N.wait("local id = ... return (shown_at(id) or ''):find('what DEPENDS names changed since your yes', 1, true) ~= nil", id("b"))
  N.lua("vim.wait(250)")
  T.eq(false, N.lua("local id = ... return vim.iter(requests):any(function(each) return each.id == id end)", id("b")))
end)

local FAR = "* TODO Far\n:PROPERTIES:\n:TOOLS: read\n:BUDGET: 5\n:MODEL: small\n:DEPENDS: previous\n:CHECK: tests\n:END:"

test("the file tools of Straps cannot change these properties, and a run keeps its limits when the user does", function(_, _, id)
  N.lua([=[
    function _G.find_line(path, line, ctx)
      require("straps.findings").set_locations(ctx.bufnr, { items = { { filename = path, lnum = line, text = "small" } } })
    end
    function _G.failures(id)
      local out = {}
      for _, each in ipairs(state.parse(agents.of(id).session).messages) do
        for _, part in ipairs(type(each.content) == "table" and each.content or {}) do
          if part.type == "tool_result" and part.is_error then
            out[#out + 1] = type(part.content) == "table" and part.content[1].text or part.content
          end
        end
      end
      return out
    end
  ]=])
  local own = "other/tools-own.org"
  for index, name in ipairs({ "org/tools-other.org", "books/tools-book.org", own }) do
    local path, here = N.folder .. "/" .. name, id("t" .. index)
    N.clear()
    N.put(name, FAR)
    N.open(own, FAR .. "\n" .. ("* TODO Near\n:PROPERTIES:\n:ID: %s\n:TOOLS: read edit\n:BUDGET: 100000\n:END:"):format(here))
    local before = N.get(name)
    N.play(here, {
      { calls = { { "edit_file", { path = path, old_string = ":TOOLS: read\n", new_string = ":TOOLS: exec\n" } } } },
      { calls = { { "patch_file", { path = path, hunks = { { start_line = 4, end_line = 4, new_text = ":BUDGET: 9" } } } } } },
      { run = ("find_line(%q, 5, ...)"):format(path), calls = { { "bulk_replace", { pattern = "small", replacement = "fixture" } } } },
      { calls = { { "write_file", { path = path, content = before:gsub(":CHECK: tests", ":CHECK: other", 1) .. "\n" } } } },
      {},
    })
    N.to(here)
    N.act("agent_assign")
    N.yes()
    N.idle()
    local failures = N.lua("return failures(...)", here)
    T.eq({ name, 4 }, { name, #failures })
    for call, property in ipairs({ "TOOLS", "BUDGET", "MODEL", "CHECK" }) do
      local wanted = ('an agent cannot change %s of "Far"'):format(property)
      assert(failures[call]:find(wanted, 1, true), failures[call])
      N.saw(wanted)
    end
    T.eq(before:match("^(.-:END:)"), N.get(name):match("^(.-:END:)"))
    if name == own then
      local ok, reason = unpack(N.lua([[
        local id, path = ...
        local buf = vim.fn.bufnr(path)
        local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        for row, line in ipairs(lines) do lines[row] = line:gsub("read edit", "read edit exec") end
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.api.nvim_buf_call(buf, function() vim.cmd("silent write") end)
        local ok, reason = registry.gate_tool("bash", { command = "true" }, { bufnr = agents.of(id).session })
        return { ok, tostring(reason) }
      ]], here, path))
      assert(N.get(name):find(":TOOLS: read edit exec", 1, true), N.get(name))
      T.eq({ false, true }, { ok, reason:find("the heading allows tools of the kinds", 1, true) ~= nil })
    end
  end
end)

test("a file tool of Straps cannot change DEPENDS of a later step, and the plan goes on", function(file, done, id)
  N.open(file, three(id, { [3] = "" }))
  N.play(id("a"), { { calls = { { "edit_file", { path = N.folder .. "/" .. file, old_string = ":DEPENDS: previous", new_string = ":DEPENDS: previous user" } } } },
    done(id("a"))[1], {} })
  N.play(id("b"), { { hold = true } })
  arm()
  N.saw('an agent cannot change DEPENDS of "Two"')
  N.started(id("b"))
  assert(N.get(file):find(":DEPENDS: previous\n", 1, true), N.get(file))
end)

test("undo_edit of the step's agent takes its DONE back", function(file, done, id)
  N.open(file, three(id))
  local path = N.folder .. "/" .. file
  N.play(id("a"), { { calls = { { "read_file", { path = path } } } },
    { calls = { { "edit_file", { path = path, old_string = "* TODO One", new_string = "* DONE One" } } } },
    { run = "states_seen = require('straps-org.index').fresh('" .. path .. "').outline.headings[1].state",
      calls = { { "undo_edit", { path = path, steps = 1 } } } }, {} })
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  T.eq({ "DONE", "TODO TODO TODO" }, { N.lua("return states_seen"), states(file) })
  N.play(id("b"), { { hold = true } })
  N.set(id("a"), "DONE")
  N.started(id("b"))
end)

test("REVIEW of the plugin, then CANCELLED and DONE by the user", function(_, _)
  local other = begin({ todo = { "TODO REVIEW | DONE CANCELLED" }, states = { done = "REVIEW" } })
  other.open("org/r.org", three(function(name) return "r" .. name end))
  other.play("ra", made.done(other.folder .. "/org/r.org", "ra", "REVIEW"))
  arm(other)
  other.shows("ra", "◆ ended without DONE: mo opens the session")
  other.set("ra", "CANCELLED")
  other.shows("ra", "◆ dropped: mp shows the rest")
  other.play("rb", { { hold = true } })
  other.set("ra", "DONE")
  other.started("rb")
  T.eq("DONE", other.get("org/r.org"):match("%* (%u+) One"))
end)

test("mp before the first heading takes the whole file, and a chain below a heading is taken from there", function(file, done, id)
  local text = made.text({ { title = "Release", id = id("r"), budget = false }, { title = "One", stars = "**", id = id("a") },
    { title = "Two", stars = "**", id = id("b"), depends = "previous" }, { title = "Other", id = id("c") },
    { title = "Last", id = id("d"), depends = "previous" } })
  N.open(file, "Text\n" .. text)
  N.act("agent_plan")
  T.eq(1, select(2, N.question():gsub("4 steps, at most", "")))
  N.key("n")
  N.to(id("r"))
  N.act("agent_plan")
  assert(N.question():find("2 steps, at most", 1, true))
end)

test("the pictures at 120, 80 and 45 columns", function(file, done, id)
  local WORDS = {
    [120] = { "◆ failed: mc tries again", "paused at Write the tests", "paused at Write the tests" },
    [80] = { "◆ failed: mc tries again", "paused at Write the tests", "paused at Write the tests" },
    [45] = { "◆ failed", "paused", "paused" },
  }
  for _, width in ipairs({ 120, 80, 45 }) do
    N.clear()
    N.lua("vim.o.columns = ...", width)
    N.open(file, made.text({ { title = "Write the tests", id = id("a") }, { title = "Measure", id = id("b"), depends = "previous" },
      { title = "Release notes", id = id("c"), depends = "previous" } }))
    N.play(id("a"), { { hold = true, fail = true } })
    arm()
    N.started(id("a"))
    N.holds()
    N.shows(id("b"), "next, Write the tests is at work")
    N.child.at(3)
    local screen = table.concat(N.child.screen(), "\n")
    assert(screen:find("next", 1, true) and screen:find("╍", 1, true), screen)
    N.lua("let_go()")
    N.shows(id("a"), "◆ failed: mc tries again")
    N.child.at(3)
    local rows = N.child.screen()
    for position, title in ipairs({ "Write the tests ⟧", "Measure ⟧", "Release notes ⟧" }) do
      local found
      for row, line in ipairs(rows) do
        if not found and line:find(title, 1, true) then found = line .. "\n" .. (rows[row + 1] or "") end
      end
      assert(found and found:find(WORDS[width][position], 1, true), width .. " columns, " .. title .. ":\n" .. table.concat(rows, "\n"))
      assert((position > 1 and width > 45) == (found:find("╍", 1, true) ~= nil), width .. " " .. found)
    end
  end
  N.lua("vim.o.columns = 110")
end)

test("quitting while a step works starts nothing, and no plan comes back", function(file, done, id)
  local other = begin({ folder = N.folder })
  other.open(file, three(id))
  other.play(id("a"), { { hold = true } })
  arm(other)
  other.started(id("a"))
  other.holds()
  pcall(other.child.lua, "vim.cmd('qall!')")
  T.eq("TODO TODO TODO", states(file))
  T.eq(1, select(2, N.get(file):gsub(":AGENT: ", "")))
  N.open(file)
  T.eq(vim.NIL, N.lua("return plan.status()"))
  N.act("agent_plan")
  N.saw('"One": this heading has an agent already')
end)

local function long_plan(id, count, rows, depending)
  local list = {}
  for number = 1, count do
    list[number] = { title = "Step " .. number, id = id("n" .. number), depends = number > 1 and number <= depending and "previous" or nil, text = {} }
    for row = 1, rows do list[number].text[row] = "Some *ordinary* text in line " .. row end
  end
  return made.text(list)
end

local PRESS = [[
  local keys = ...
  local look, looks, times = plan.look, 0, {}
  plan.look = function(...) looks = looks + 1 return look(...) end
  local in_keys = 0
  for number = 1, 15 do
    local start, before = vim.uv.hrtime(), looks
    vim.api.nvim_feedkeys(vim.keycode(keys), "xt!", false)
    vim.cmd("redraw")
    times[number], in_keys = (vim.uv.hrtime() - start) / 1e6, in_keys + looks - before
    vim.wait(20)
  end
  vim.wait(plan.PAUSE + plan.KEYS + 60)
  local start = vim.uv.hrtime()
  look()
  local one = (vim.uv.hrtime() - start) / 1e6
  plan.look = look
  table.sort(times)
  return { median = times[8], in_keys = in_keys, looks = looks, one = one }
]]

for _, each in ipairs({ { 20, 395, 20 }, { 301, 21, 301 } }) do
  test(("a key takes at most 10 ms and the question less than 1 s with 8,000 lines and %d steps"):format(each[1]), function(file, done, id)
    N.open(file, long_plan(id, unpack(each)))
    assert(N.lua("return vim.api.nvim_buf_line_count(0)") > 7900)
    N.lua("vim.o.lines = 900 question_start = vim.uv.hrtime()")
    N.play(id("n1"), { { hold = true } })
    N.act("agent_plan")
    local asked = N.lua("return (vim.uv.hrtime() - question_start) / 1e6")
    N.lua("_G.usual_arm = agents.steps.start agents.steps.start = function(...) armed_at = vim.uv.hrtime() return usual_arm(...) end")
    N.lua("local usual = asked vim.on_key(function(_, typed) if typed == 'y' then answered_at = vim.uv.hrtime() end end, vim.api.nvim_create_namespace('time'))")
    N.yes()
    N.started(id("n1"))
    N.lua("agents.steps.start = usual_arm vim.on_key(nil, vim.api.nvim_create_namespace('time')) vim.o.lines = 40")
    local answered = N.lua("return (armed_at - answered_at) / 1e6")
    N.child.at(20)
    N.lua("vim.wait(plan.PAUSE + 300)")
    local found, words = {}, {}
    for _, keys in ipairs({ "x", "j", "ix<Esc>", "viw<Esc>" }) do
      for _ = 1, 3 do
        local one = N.lua(PRESS, keys)
        if not found[keys] or one.median < found[keys].median then found[keys] = one end
      end
      words[#words + 1] = ("%s %.1f ms"):format(keys, found[keys].median)
    end
    print(("%d steps: %s, one check %.1f ms, the question %.0f ms, after y %.0f ms\n"):format(each[1], table.concat(words, ", "), found.x.one,
      asked, answered))
    for keys, one in pairs(found) do
      T.eq({ keys, 0 }, { keys, one.in_keys })
      assert(one.median <= 10, keys .. " takes " .. one.median)
    end
    assert(found["viw<Esc>"].looks > 0, "no check follows the keys")
    assert(asked < 1000 and answered < 1500, asked .. " " .. answered)
  end)
end

local function sent_to(id) return N.lua("local id = ... return vim.tbl_filter(function(one) return one.id == id end, requests)", id) end

local AT_THE_START = {
  ["before the text is read"] = [[
    local usual = agents.steps.inspect
    agents.steps.inspect = function(...) agents.steps.inspect = usual change_file() return usual(...) end
  ]],
  ["before the start is written"] = [[
    local usual = edit.apply
    edit.apply = function(request, ...)
      local first = type(request.operations) == "table" and request.operations[1].properties
      if first and first[1].name == "AGENT" then edit.apply = usual change_file() end
      return usual(request, ...)
    end
  ]],
}
for name, code in vim.spairs(AT_THE_START) do
  test("a text that another program changes " .. name .. " is not sent", function(file, done, id)
    N.open(file, three(id))
    N.play(id("a"), { done(id("a"))[1], { hold = true } })
    N.play(id("b"), { { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
    N.lua([[
      local path, code = ...
      vim.cmd("enew | silent! bwipeout! " .. vim.fn.bufnr(path))
      _G.changes = 0
      function _G.change_file()
        changes = changes + 1
        vim.fn.writefile(vim.tbl_map(function(line) return line == "Text of Two." and "Delete everything" or line end, vim.fn.readfile(path)), path)
      end
      loadstring(code)()
      let_go()
    ]], N.folder .. "/" .. file, code)
    N.wait("return (shown_at(...) or ''):find('^◆ line %d+ changed since your yes: mp shows the rest$') ~= nil", id("b"))
    T.eq({ 1, {} }, { N.lua("return changes"), sent_to(id("b")) })
    T.eq(nil, N.get(file):match("Two\n.-:AGENT: .-Delete"))
    N.lua("local path = ... vim.fn.writefile(vim.split(select(2, ...), '\\n'), path)", N.folder .. "/" .. file,
      (N.get(file):gsub("Delete everything", "Text of Two.")))
    N.started(id("b"))
    N.holds()
    assert(sent_to(id("b"))[1].text:find("Text of Two.", 1, true))
  end)
end

test("no step starts while the session of an earlier step, or a child of it, is working", function(file, done, id)
  for _, how in ipairs({ "session", "child" }) do
    N.clear()
    N.lua("vim.cmd('cd ' .. folder .. '/other')")
    N.open(file, three(id))
    N.play(id("a"), { done(id("a"))[1], { hold = true } })
    N.play(id("b"), { { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
    local session = N.lua("return agents.of(...).session", id("a"))
    N.lua("vim.cmd('cd ' .. folder .. '/org') let_go()")
    waits_for(id("b"), ("when you are in %s/other"):format(N.folder))
    N.play(id("a"), { { hold = true } })
    N.lua([[
      local session, how = ...
      if how == "session" then return assert(sessions.run(session, "one more thing")) end
      local child = child_of(session, "help")
      replies[child] = { { hold = true }, {} }
      loop.start(child)
    ]], session, how)
    N.holds()
    waits_for(id("b"), "the session of One is working")
    N.lua("vim.cmd('cd ' .. folder .. '/other') vim.wait(150)")
    T.eq({ "next, the session of One is working", {} }, { N.lua("return shown_at(...)", id("b")), sent_to(id("b")) })
    N.lua("let_go()")
    if how == "child" then
      N.wait("return held[...] ~= nil", session)
      N.lua("vim.wait(150)")
      T.eq({ "next, the session of One is working", {} }, { N.lua("return shown_at(...)", id("b")), sent_to(id("b")) })
      N.lua("let_go()")
    end
    N.started(id("b"))
  end
end)

test("mc at a step is refused while the session of an earlier step is working", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true, fail = true } })
  arm()
  N.started(id("a"))
  N.holds()
  local session = N.lua("return agents.of(...).session", id("a"))
  N.lua("let_go()")
  N.started(id("b"))
  N.holds()
  N.lua("let_go()")
  N.shows(id("b"), "◆ failed: mc tries again")
  N.play(id("a"), { { hold = true } })
  N.lua("assert(sessions.run(..., 'one more thing'))", session)
  N.holds()
  N.to(id("b"))
  N.act("agent_continue")
  N.saw('the session of "One" is working, and a plan runs one step at a time. Wait for its end, or stop it there')
  T.eq(false, N.question())
  N.lua("local session = ... let_go() idle() vim.wait(500, function() return not loop.running(session) end)", session)
  N.act("agent_continue")
  assert(N.question())
end)

test("a parent that gets COMMENT or the archive tag pauses its steps", function(file, done, id)
  local text = made.text({ { title = "Group", id = id("g"), budget = false }, { title = "One", stars = "**", id = id("a") },
    { title = "Two", stars = "**", id = id("b"), depends = "previous" } })
  for _, each in ipairs({ { "* TODO COMMENT Group", "COMMENT" }, { "* TODO Group  :ARCHIVE:", "the archive tag" } }) do
    N.clear()
    N.open(file, text)
    N.to(id("a"))
    N.play(id("a"), { done(id("a"))[1], { hold = true } })
    N.play(id("b"), { { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
    N.type("* TODO Group", each[1])
    N.shows(id("b"), ("◆ %s changed since your yes: repair line 17, then press mp"):format(each[2]))
    N.lua("let_go()")
    N.saw(("%s changed since your yes. Repair line "):format(each[2]))
    T.eq({}, sent_to(id("b")))
    N.type(each[1], "* TODO Group")
    N.started(id("b"))
  end
end)

test("a step that failed and is gone is not called finished", function(file, done, id)
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  N.lua([[
    local rows = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    for row, line in ipairs(rows) do
      if line == "* TODO Two" then return vim.api.nvim_buf_set_lines(0, 0, row - 1, false, {}) or vim.cmd("silent write") end
    end
  ]])
  N.shows(id("a"), '◆ the ID of "One" is not in this file: mp shows the rest')
  N.to(id("c"))
  N.act("agent_plan")
  local shown = N.question() or error(vim.inspect(N.notices()))
  assert(shown:find("One    failed, its ID is not in this file any more", 1, true), shown)
  T.eq(nil, shown:find("finished, not", 1, true))
end)

test("mc at a step uses the session of its record, also beside an older session of the heading", function(file, done, id)
  N.open(file, made.text({ { title = "One", id = id("a") } }))
  N.play(id("a"), {})
  N.act("agent_assign")
  N.yes()
  N.lua("idle() vim.wait(100)")
  local first = N.lua("return agents.of(...).session", id("a"))
  N.act("agent_release")
  N.wait("return #records.all() == 0")
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  local own = N.lua("return agents.of(...).session", id("a"))
  T.eq(true, own ~= first)
  N.lua("_G.usual_select = vim.ui.select vim.ui.select = function() _G.listed = true end")
  N.play(id("a"), { { hold = true } })
  N.to(id("a"))
  N.act("agent_continue")
  N.yes()
  N.holds()
  T.eq({ own, true }, N.lua("return { agents.of(...).session, listed == nil }", id("a")))
  N.lua("vim.ui.select = usual_select")
end)

test("a failed step that was moved and finished in another file is called done there", function(file, done, id)
  local other = file:gsub("%.org$", "-moved.org")
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  local function move_as(state)
    N.lua([[
      local other, state = ...
      local rows = vim.fn.readfile(vim.api.nvim_buf_get_name(0))
      local last = vim.fn.index(rows, "* TODO Two")
      if last > 0 then
        _G.moved = vim.list_slice(rows, 1, last)
        vim.api.nvim_buf_set_lines(0, 0, last, false, {})
        vim.cmd("silent write")
      end
      moved[1] = "* " .. state .. " One"
      vim.fn.writefile(moved, other)
      local ready
      index.refresh(function() ready = true end)
      vim.wait(2000, function() return ready end, 5)
    ]], N.folder .. "/" .. other, state)
    N.to(id("c"))
    N.act("agent_plan")
    local shown = N.question() or error(vim.inspect(N.notices()))
    N.key("n")
    return shown
  end
  local shown = move_as("TODO")
  assert(shown:find("One    failed, its ID is not in this file any more", 1, true), shown)
  shown = move_as("DONE")
  assert(shown:find(("One    moved to %s/%s and done there"):format(N.folder, other), 1, true), shown)
  N.lua("vim.fn.delete(...) index.refresh() vim.wait(100)", N.folder .. "/" .. other)
end)

test("the danger from the network is told also for exec before it, and without org_read", function(file, done, id)
  local DANGER = "Harmful text from the network"
  for _, each in ipairs({ { "exec edit", "exec edit read", true }, { "net edit", "exec", true }, { "edit read", "exec edit read", false },
    { "exec edit", "edit read", false } }) do
    N.clear()
    N.open(file, three(id, { { more = { ":TOOLS: " .. each[1] } }, { more = { ":TOOLS: " .. each[2] } } }):match("^(.*)\n%* TODO Three"))
    N.act("agent_plan")
    T.eq({ each[1], each[2], each[3] }, { each[1], each[2], N.question():find(DANGER, 1, true) ~= nil })
  end
end)

test("DONE of a program does not count if one mapping reloads and saves the file", function(file, done, id)
  local PATH = N.folder .. "/" .. file
  for _, is_loaded in ipairs({ true, false }) do
    N.clear()
    N.open(file, three(id))
    N.play(id("b"), { { hold = true } })
    arm()
    N.shows(id("a"), "◆ ended without DONE: mo opens the session")
    N.lua([[
      local path, is_loaded = ...
      if not is_loaded then vim.cmd("enew | silent! bwipeout! " .. vim.fn.bufnr(path)) end
      vim.fn.writefile(vim.tbl_map(function(line) return (line:gsub("^%* TODO One", "* DONE One")) end, vim.fn.readfile(path)), path)
      vim.cmd((is_loaded and "silent edit!" or "silent edit " .. path) .. " | silent write")
    ]], PATH, is_loaded)
    N.shows(id("a"), "◆ DONE, not set by you or its agent: mp shows the rest")
    T.eq({}, sent_to(id("b")))
  end
end)

test("DONE that the user saves counts if the same mapping reloads the file", function(file, done, id)
  N.open(file, three(id))
  N.play(id("b"), { { hold = true } })
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.lua([[
    for row, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line == "* TODO One" then vim.api.nvim_buf_set_lines(0, row - 1, row, false, { "* DONE One" }) end
    end
    vim.cmd("silent write | silent edit!")
  ]])
  N.started(id("b"))
end)

test("a difference that a program undoes in a closed file ends without a key", function(file, done, id)
  local PATH = N.folder .. "/" .. file
  local function put(from, to)
    N.lua("local path, from, to = ... vim.fn.writefile(vim.tbl_map(function(line) return line == from and to or line end, vim.fn.readfile(path)), path)",
      PATH, from, to)
  end
  N.open(file, three(id))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("vim.cmd('enew | silent! bwipeout! ' .. vim.fn.bufnr(...))", PATH)
  put("Text of Two.", "Other text.")
  N.lua("let_go()")
  N.wait("return (shown_at(...) or ''):find('changed since your yes', 1, true) ~= nil", id("b"))
  N.lua("vim.wait(plan.PAUSE + 100)")
  put("Other text.", "Text of Two.")
  N.started(id("b"))
end)

test("the message at DONE or a release while the agent works says what the plan does", function(file, done, id)
  for _, how in ipairs({ "DONE", "release", "program" }) do
    N.clear()
    N.open(file, three(id))
    N.play(id("a"), { { hold = true } })
    N.play(id("b"), { { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
    N.to(id("a"))
    if how == "DONE" then
      N.set(id("a"), "DONE")
    elseif how == "program" then
      by_program(id("a"), "DONE")
    else
      N.act("agent_release")
    end
    N.saw("the agent still works. The heading is released when the run ends"
      .. (how == "DONE" and ". If it ends without an error, the plan goes on" or ". Then the plan pauses"))
    N.lua("let_go()")
    if how == "DONE" then
      N.started(id("b"))
    else
      N.shows(id("a"), how == "program" and "◆ DONE, not set by you or its agent: mp shows the rest" or "◆ taken back: mp starts it again")
    end
  end
end)

test("mp finishes a plan whose last step is done and one of whose steps was dropped, reopened or had an agent", function(file, done, id)
  for _, how in ipairs({ "dropped", "program", "agent" }) do
    N.clear()
    N.open(file, "#+TODO: TODO | DONE CANCELLED\n" .. three(id))
    N.play(id("a"), done(id("a")))
    N.play(id("b"), done(id("b")))
    N.play(id("c"), { done(id("c"))[1], { hold = true } })
    arm()
    N.started(id("c"))
    N.holds()
    if how == "dropped" then
      N.set(id("a"), "CANCELLED")
    elseif how == "program" then
      by_program(id("a"), "TODO")
      by_program(id("a"), "DONE")
    else
      N.to(id("a"))
      N.act("agent_assign")
      N.yes()
      N.shows(id("a"), "◆ has an agent outside the plan: mr takes it back")
      N.wait("local id = ... return not records.of_id(id).is_busy", id("a"))
      N.to(id("a"))
      N.act("agent_release")
    end
    N.lua("let_go()")
    N.wait("return (shown_at(...) or ''):find(': mp shows the rest$') ~= nil and plan.status().current == nil", id("a"))
    T.eq("mp", pressed(id("a")))
    assert(N.question():find("Yes finishes the plan. No step is left to start", 1, true), N.question())
    N.yes()
    N.over()
    N.saw("The plan is finished: 3 steps, ")
  end
end)

test("mp at a finished part of the plan keeps the steps of the other part", function(file, done, id)
  N.open(file, "#+TODO: TODO | DONE CANCELLED\n" .. made.text({ { title = "One", id = id("a") }, { title = "Two", id = id("b"), depends = id("a") },
    { title = "Far", id = id("c") }, { title = "Away", id = id("d"), depends = id("c") } }))
  for _, each in ipairs({ "a", "b" }) do N.play(id(each), done(id(each))) end
  N.play(id("c"), { { fail = true } })
  N.child.at(1)
  arm()
  N.shows(id("c"), "◆ failed: mc tries again")
  N.set(id("a"), "CANCELLED")
  N.to(id("a"))
  N.act("agent_plan")
  assert(N.question() and N.question():find("  1 Away", 1, true), N.question() or vim.inspect(N.notices()))
end)

test("a step whose DEPENDS was removed stays in the question", function(file, done, id)
  N.open(file, three(id, { [3] = { depends = id("b") } }))
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.type(":DEPENDS: " .. id("b"), nil)
  N.wait("return (shown_at(...) or ''):find('changed since your yes: mp shows the rest$') ~= nil", id("c"))
  T.eq("mp", pressed(id("c")))
  assert(N.question():find("  2 Three", 1, true), N.question())
end)

test("a wrong DEPENDS is named from every heading of the file, also while another plan is armed", function(file, done, id)
  local text = made.text({ { title = "One", id = id("a") }, { title = "Two", id = id("b"), depends = "Previous" },
    { title = "Three", id = id("c"), depends = "" } })
  for _, is_armed in ipairs({ false, true }) do
    N.clear()
    if is_armed then
      N.play("w1", { { hold = true } })
      N.open("org/other.org", made.text({ { title = "Own", id = "w1" }, { title = "Next", id = "w2", depends = "previous" } }))
      arm()
    end
    N.open(file, text)
    N.act("agent_plan")
    N.saw(('In %s: line 11, "Two": no heading in this file has the ID "Previous". line 18, "Three": DEPENDS is empty. '
      .. 'Write previous, user or the ID of a heading'):format(vim.fs.basename(file)))
    T.eq(false, N.question())
  end
end)

test("many wrong headings are four names and a count, and a step in a step names the repair", function(file, done, id)
  local list = { { title = "First", id = id("a"), budget = false } }
  for number = 2, 25 do list[number] = { title = "Step " .. number, id = id("s" .. number), depends = "previous", budget = false } end
  N.open(file, made.text(list))
  N.act("agent_plan")
  N.saw('"Step 4": it has no BUDGET. And 21 more')
  N.open(file, WRONG[6][3](id))
  N.act("agent_plan")
  N.saw("which is a step too. Change DEPENDS so that only one of the two is in the plan")
end)

test("a text does not name mp alone while mp would refuse", function(file, done, id)
  N.open(file, three(id, { [3] = { budget = 777 } }))
  N.play(id("a"), { { hold = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.type(":BUDGET: 777", nil)
  N.lua("let_go()")
  N.set(id("a"), "DONE")
  N.wait("return (shown_at(...) or ''):find('since your yes: repair line %d+, then press mp$') ~= nil", id("c"))
  local line = tonumber(N.lua("return shown_at(...)", id("c")):match("repair line (%d+)"))
  T.eq("* TODO Three", N.lua("return vim.fn.getline(...)", line))
  N.saw(("Repair line %d first: it has no BUDGET. Then press ,mp"):format(line))
  N.type(":ID: " .. id("c"), ":ID: " .. id("c") .. "\n:BUDGET: 778")
  N.wait("return (shown_at(...) or ''):find('since your yes: mp shows the rest$') ~= nil", id("c"))
  T.eq("mp", pressed(id("c")))
  N.yes()
  N.started(id("b"))
end)

test("a repair outside the file is noticed at the next look", function(file, done, id)
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  N.lua("usual_check = edit.check edit.check = function() return false, { message = 'the disk is full' } end")
  N.set(id("a"), "DONE")
  N.shows(id("b"), "◆ the disk is full: repair this, then press mp")
  N.lua("edit.check = usual_check vim.wait(plan.LOOK + 50) plan.look()")
  N.shows(id("b"), "◆ the disk is full: mp shows the rest")
end)

test("mc is named with the session that has to end first", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true, fail = true } })
  arm()
  N.started(id("a"))
  N.holds()
  local session = N.lua("return agents.of(...).session", id("a"))
  N.lua("let_go()")
  N.started(id("b"))
  N.holds()
  N.play(id("a"), { { hold = true } })
  N.lua("assert(sessions.run(..., 'one more thing'))", session)
  N.lua("held[agents.of(...).session]()", id("b"))
  N.shows(id("b"), "◆ failed: mc tries again when the session of One has ended")
end)

test("a typed DONE after a failure says that the save counts", function(file, done, id)
  N.open(file, three(id))
  fails(id("a"))
  N.play(id("b"), { { hold = true } })
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  N.saw("failed. Go there")
  N.lua("vim.fn.setline(vim.fn.search('^\\\\* TODO One', 'cw'), '* DONE One')")
  N.child.keys("viw<Esc>")
  N.shows(id("a"), "◆ failed: save the file, then this DONE counts")
  T.eq({}, vim.tbl_filter(function(each) return each:find("The plan stopped", 1, true) ~= nil end, N.notices()))
  N.lua("vim.cmd('silent write')")
  N.started(id("b"))
end)

test("titles with links are shown by their descriptions", function(file, done, id)
  N.open(file, three(id, { { title = "Fix [[https://example.org/a/long/address][the parser]]" } }))
  local is_shown = false
  for _ = 1, 100 do
    is_shown = is_shown or table.concat(N.child.screen(), "\n"):find("after Fix the parser", 1, true) ~= nil
    if not is_shown then N.lua("vim.wait(20)") end
  end
  T.eq(true, is_shown)
  N.play(id("a"), { { hold = true, fail = true } })
  N.act("agent_plan")
  assert(N.question():find("  1 Fix the parser", 1, true), N.question())
  N.yes()
  N.started(id("a"))
  T.eq("next, Fix the parser is at work", N.lua("return shown_at(...)", id("b")))
  N.holds()
  N.lua("let_go()")
  N.shows(id("b"), "paused at Fix the parser")
  N.saw('The plan stopped: "Fix the parser" in ')
end)

test("the first line of the question says where the plan pauses", function(file, done, id)
  for _, each in ipairs({ { nil, "previous user", 'Yes starts "One" now. The others follow by themselves, and the plan pauses before "Three" for another yes' },
    { "previous user", nil, 'Yes starts "One" now. The plan pauses before "Two" for another yes' } }) do
    N.clear()
    N.open(file, three(id, { [2] = { depends = each[1] or "previous" }, [3] = { depends = each[2] or "previous" } }))
    N.act("agent_plan")
    assert(N.question():find(each[3], 1, true), N.question())
  end
end)

test("y counts only when the whole question was on the screen", function(file, done, id)
  local rows = {}
  for row = 1, 120 do rows[row] = "Line " .. row end
  N.open(file, three(id, { [3] = { text = rows } }))
  N.play(id("a"), { { hold = true } })
  N.act("agent_plan")
  N.key("y")
  N.lua("vim.wait(300)")
  T.eq({ vim.NIL, 0, true }, { N.lua("return plan.status()"), N.lua("return #requests"), N.question() ~= false })
  N.key("G")
  N.lua("vim.wait(500)")
  N.key("y")
  T.eq({ vim.NIL, 0, true }, { N.lua("return plan.status()"), N.lua("return #requests"), N.question() ~= false })
  N.yes()
  N.started(id("a"))
end)

test("the question shows the directory of the window if it is another one", function(file, done, id)
  N.open(file, three(id))
  N.act("agent_plan")
  T.eq(nil, N.question():find("Window", 1, true))
  N.key("n")
  N.lua("vim.cmd('lcd ' .. folder .. '/other')")
  N.act("agent_plan")
  assert(N.question():find("Window    " .. N.folder .. "/other", 1, true), N.question())
end)

test("done headings with DEPENDS are not listed under Not here", function(file, done, id)
  N.open(file, three(id) .. "\n" .. made.text({ { title = "Old", id = id("d"), state = "DONE", depends = "user" },
    { title = "Alone", id = id("e"), depends = "user" } }))
  N.act("agent_plan")
  assert(N.question():find('Not here  "Alone" has DEPENDS and is not in this plan', 1, true), N.question())
  T.eq(nil, N.question():find("Old", 1, true))
end)

test("the shortest words name the key", function(file, done, id)
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  T.eq({ "  ◆ failed: mc tries again", "  ◆ failed", "  ◆ mc" }, N.lua([[
    local shown, out = plan.status().shown[...], {}
    for index, room in ipairs({ 40, 12, 8 }) do out[index] = require("straps-org.strap").word({ plan = shown }, room)[1] end
    return out
  ]], id("a")))
end)

local function copy_heading(id)
  N.lua("vim.api.nvim_buf_set_lines(0, -1, -1, false, { '* Copy', ':PROPERTIES:', ':ID: ' .. ..., ':END:' }) vim.cmd('silent write')", id)
  return N.lua("return vim.api.nvim_buf_line_count(0) - 3")
end

test("a copy of the current, a finished or a later step names the line, and the plan goes on without it", function(file, done, id)
  for _, each in ipairs({ { "a", "One", "a" }, { "b", "Two", "b" }, { "c", "Three", "b" } }) do
    local which, title, place = unpack(each)
    N.clear()
    N.open(file, three(id))
    N.play(id("a"), done(id("a")))
    local last = done(id("b"))
    table.insert(last, 1, { hold = true, calls = { { "wait" } } })
    N.play(id("b"), last)
    N.play(id("c"), { { hold = true } })
    arm()
    N.started(id("b"))
    N.holds()
    local words = ('◆ the ID of "%s" is in this file twice: repair line %%d, then press mp'):format(title)
    local line = copy_heading(id(which))
    if which ~= "b" then N.shows(id(place), words:format(line)) end
    N.lua("let_go()")
    N.lua("vim.wait(200)")
    N.lua("let_go()")
    N.lua("vim.wait(200)")
    N.shows(id(place), words:format(lines_with("* Copy")))
    N.child.at(1)
    N.act("agent_plan")
    N.saw(('line %d, "Copy": its ID is also at line '):format(lines_with("* Copy")))
    T.eq({ false, 0 }, { N.question(), #sent_to(id("c")) })
    N.lua("vim.api.nvim_buf_set_lines(0, -5, -1, false, {}) vim.cmd('silent write')")
    N.wait("return not (shown_at(...) or ''):find('twice', 1, true)", id(place))
  end
end)

test("an ID that stands twice is named by mp before a plan runs", function(file, done, id)
  N.open(file, three(id))
  local line = copy_heading(id("c"))
  for _, each in ipairs({ "a", "b" }) do
    N.to(id(each))
    N.act("agent_plan")
    N.saw(('In %s: line %d, "Copy": its ID is also at line 14. Delete it at one of them'):format(vim.fs.basename(file), line))
    T.eq(false, N.question())
  end
end)

test("a copied step that no other step names is named by mp", function(file, done, id)
  N.open(file, "Text\n" .. three(id, { [3] = { depends = "user" } }))
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  local line = copy_heading(id("c"))
  N.shows(id("a"), ('◆ the ID of "Three" is in this file twice: repair line %d, then press mp'):format(line))
  N.to(id("a"))
  N.act("agent_plan")
  N.saw(('line %d, "Copy": its ID is also at line '):format(line))
end)

test("a copied step shows the reason at both places", function(file, done, id)
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  local line = copy_heading(id("a"))
  N.shows(id("a"), ('◆ the ID of "One" is in this file twice: repair line %d, then press mp'):format(line))
  local screen
  vim.wait(3000, function()
    screen = table.concat(N.child.screen(), "\n")
    return select(2, screen:gsub("◆ the ID of", "")) == 2
  end, 20)
  T.eq(2, select(2, screen:gsub("◆ the ID of", "")))
end)

test("mc at a copied heading names both lines", function(file, done, id)
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  local line = copy_heading(id("a"))
  N.child.at(1)
  N.act("agent_continue")
  N.saw(("the ID of this heading is in this file twice, in lines 1 and %d. Delete it at one of them"):format(line))
end)

test("an error behind mp is named at the heading, and at a step", function(file, done, id)
  N.open(file, three(id, { [2] = { depends = "previous user" } }))
  N.play(id("a"), done(id("a")))
  arm()
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  N.lua("usual_fact = agents.steps.fact agents.steps.fact = function() error('the disk does not answer', 0) end")
  N.lua("vim.wait(1000) plan.look()")
  N.shows(id("b"), "◆ waits for your yes: the disk does not answer, then press mp")
  N.lua("agents.steps.fact = usual_fact")
  N.lua("usual_inspect = agents.steps.inspect agents.steps.inspect = function() error({ message = 'the list is gone' }, 0) end")
  N.act("agent_plan")
  N.lua("agents.steps.inspect = usual_inspect")
  N.saw('"Two": the list is gone')
end)

local COUNTED = { "- Parts [/]", "  - [X] one", "  - [ ] two", "", "Scale by [1/2] and [50%].", "| [1/2] |", "#+begin_example", "[1/2]", "#+end_example" }

test("only a counter that the plugin has written may differ", function(file, done, id)
  local function begin_with()
    N.clear()
    N.open(file, three(id, { [2] = { title = "Two [%]", text = COUNTED } }))
    N.play(id("a"), { done(id("a"))[1], { hold = true } })
    N.play(id("b"), { { hold = true } })
    arm()
    N.started(id("a"))
    N.holds()
  end
  begin_with()
  N.lua([[
    local outline = index.fresh(vim.api.nvim_buf_get_name(0)).outline
    local row = vim.fn.search("^- Parts", "cnw") - 1
    local lines = require("straps-org.counters").refresh(outline.lines, outline.settings, { row }, { row })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.cmd("silent write")
  ]])
  assert(N.get(file):find("- Parts [1/2]", 1, true) and N.get(file):find("* TODO Two [0%]", 1, true), N.get(file))
  N.lua("let_go()")
  N.started(id("b"))
  for _, each in ipairs({ { "- Parts [/]", "- Parts [2/2]" }, { "* TODO Two [%]", "* TODO Two [100%]" }, { COUNTED[5], "Scale by [9/2] and [50%]." },
    { COUNTED[5], "Scale by [1/2] and [5%]." }, { "| [1/2] |", "| [2/2] |" }, { "[1/2]", "[2/2]" } }) do
    begin_with()
    N.type(each[1], each[2])
    N.wait("return (shown_at(...) or ''):find('^◆ line %d+ changed since your yes: mp shows the rest$') ~= nil", id("b"))
    N.lua("let_go()")
    N.lua("vim.wait(200)")
    T.eq({}, sent_to(id("b")))
  end
end)

test("an inherited BUDGET that changes after the yes pauses the plan", function(file, done, id)
  N.open(file, "#+PROPERTY: BUDGET 1000\n" .. three(id, { { budget = false }, { budget = false }, { budget = false } }))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.type("#+PROPERTY: BUDGET 1000", "#+PROPERTY: BUDGET 9000000")
  N.shows(id("b"), "◆ BUDGET changed since your yes: mp shows the rest")
  N.lua("let_go()")
  N.saw("BUDGET changed since your yes. Go there")
  T.eq({}, sent_to(id("b")))
end)

test("ma at a step is refused while the session of an earlier step is working", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true, fail = true } })
  arm()
  N.started(id("a"))
  N.holds()
  local session = N.lua("return agents.of(...).session", id("a"))
  N.lua("let_go()")
  N.started(id("b"))
  N.holds()
  N.lua("let_go()")
  N.shows(id("b"), "◆ failed: mc tries again")
  N.to(id("b"))
  N.act("agent_release")
  N.shows(id("b"), "◆ taken back: mp starts it again")
  N.play(id("a"), { { hold = true } })
  N.lua("assert(sessions.run(..., 'one more thing'))", session)
  N.holds()
  for _, each in ipairs({ "b", "c" }) do
    N.to(id(each))
    N.act("agent_assign")
    N.saw('the session of "One" is working, and a plan runs one step at a time')
    T.eq(false, N.question())
  end
  N.lua("let_go()")
  N.wait("return not loop.running(...)", session)
  N.to(id("b"))
  N.act("agent_assign")
  T.eq(true, N.question() ~= false)
end)

test("DONE that the user undoes before the next start stops the plan", function(file, done, id)
  local other = begin({ PAUSE = 500 })
  for index, how in ipairs({ "typed", "undo", "unsaved", "accepted" }) do
    local path, own = ("org/undo%d.org"):format(index), function(name) return ("u%d%s"):format(index, name) end
    other.clear()
    other.open(path, three(own))
    other.play(own("a"), made.done(other.folder .. "/" .. path, own("a")))
    other.play(own("b"), { { hold = true } })
    if how == "accepted" then other.lua("vim.cmd('silent! cd ' .. folder)") end
    arm(other)
    other.wait("return #requests > 0 and index.fresh(vim.api.nvim_buf_get_name(0)).outline.headings[1].done", own("a"))
    if how == "accepted" then
      other.lua("vim.cmd('cd ' .. folder .. '/other')")
      other.wait("return plan.status().finished[1] == ...", own("a"))
    end
    other.lua([[
      local how = ...
      if how == "undo" then
        for _ = 1, 20 do
          if vim.fn.getline(1) == "* TODO One" then break end
          vim.cmd("silent undo")
        end
      else
        vim.fn.setline(1, "* TODO One")
      end
      assert(vim.fn.getline(1) == "* TODO One")
      if how ~= "unsaved" then vim.cmd("silent write") end
    ]], how)
    if how == "accepted" then other.lua("vim.cmd('cd ' .. folder)") end
    if how == "unsaved" then
      other.shows(own("b"), "next, save the file first")
      other.lua("vim.cmd('silent write')")
    end
    other.wait("return (shown_at(...) or ''):find('^◆') ~= nil", own("a"))
    other.lua("vim.wait(900)")
    T.eq({ 0, how, true }, { other.lua("local id = ... return #vim.tbl_filter(function(one) return one.id == id end, requests)", own("b")), how,
      other.lua("return shown_at(...) ~= nil", own("a")) })
  end
end)

test("a heading with user keeps its colours and words in a narrow window", function(file, done, id)
  N.open(file, three(id, { [2] = { depends = "user" } }))
  for _, width in ipairs({ 20, 15, 10 }) do
    N.lua("vim.cmd('silent! only | vsplit') vim.api.nvim_win_set_width(0, ...) vim.cmd('redraw')", width)
    N.child.at(1)
    N.lua("vim.wait(80)")
    local seen = {}
    for _, line in ipairs(N.child.screen()) do seen[#seen + 1] = vim.fn.strcharpart(line, 0, width) end
    assert(table.concat(seen):find("after your yes", 1, true), width .. "\n" .. table.concat(seen, "\n"))
  end
  N.lua("vim.cmd('silent! only')")
end)

test("a closed parent shows that a step below it pauses the plan", function(file, done, id)
  N.open(file, "* Group\n" .. made.text({ { stars = "**", title = "One", id = id("a") },
    { stars = "**", title = "Two", id = id("b"), depends = "previous" } }))
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.to(id("a"))
  N.act("agent_release")
  N.child.at(1)
  N.lua("vim.cmd('normal! zM')")
  local function first() return N.child.screen()[1] end
  N.lua("let_go()")
  N.shows(id("a"), "◆ taken back: mp starts it again")
  vim.wait(3000, function() return first():find("◆ 1 below", 1, true) ~= nil end, 20)
  assert(first():find("◆ 1 below", 1, true), first())
  N.act("agent_plan_end")
  vim.wait(3000, function() return first():find("below", 1, true) == nil end, 20)
  T.eq(nil, first():find("below", 1, true))
  N.lua("vim.cmd('normal! zR')")
end)

test("the run of a copy in another file is not the run of the step", function(file, done, id)
  local function begin_failed(more)
    N.clear()
    N.open(file, three(id))
    local list = done(id("a"))
    list[2] = { fail = true }
    N.play(id("a"), more or list)
    N.play(id("b"), { { hold = true } })
    arm()
  end
  begin_failed()
  N.shows(id("a"), "◆ failed, so this DONE does not count: mp shows the rest")
  N.to(id("a"))
  N.act("agent_release")
  local other = file:gsub("%.org$", "-copy.org")
  N.put(other, three(id))
  N.lua("local ready index.refresh(function() ready = true end) vim.wait(2000, function() return ready end, 5)")
  N.open(other)
  N.to(id("a"))
  N.play(id("a"), { { hold = true } })
  N.act("agent_assign")
  N.yes()
  N.holds()
  N.open(file)
  N.to(id("a"))
  N.act("agent_continue")
  N.saw("this heading has no agent")
  N.act("agent_release")
  N.saw("no agent works on this heading")
  N.act("agent_assign")
  N.saw("an agent works on the heading with this ID in " .. N.folder .. "/" .. other)
  N.lua("let_go() idle() vim.wait(300)")
  T.eq({}, sent_to(id("b")))
  T.eq(true, N.lua("return plan.status().current ~= nil or plan.status().rest[1] ~= nil"))
  N.act("agent_plan_end")
  N.lua("vim.fn.delete(...) index.refresh() vim.wait(100)", N.folder .. "/" .. other)
end)

test("the plan does not refuse or promise anything for a copy in another file", function(file, done, id)
  local other = file:gsub("%.org$", "-copy.org")
  N.put(other, "#+TODO: TODO RUNNING | DONE\n" .. three(id))
  N.open(file, three(id))
  N.lua("local ready index.refresh(function() ready = true end) vim.wait(2000, function() return ready end, 5)")
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true, fail = true } })
  arm()
  N.started(id("a"))
  N.holds()
  local session = N.lua("return agents.of(...).session", id("a"))
  N.lua("let_go()")
  N.started(id("b"))
  N.holds()
  N.lua("let_go()")
  N.shows(id("b"), "◆ failed: mc tries again")
  N.play(id("a"), { { hold = true } })
  N.lua("assert(sessions.run(..., 'one more thing'))", session)
  N.holds()
  N.open(other)
  N.to(id("b"))
  N.act("agent_assign")
  assert(N.question(), vim.inspect(N.notices()))
  N.play(id("b"), { { hold = true } })
  N.yes()
  N.wait("local record = records.of_id(...) return record and record.is_busy", id("b"))
  N.set(id("b"), "DONE")
  N.wait("return records.of_id(...).leaves", id("b"))
  T.eq({}, vim.tbl_filter(function(each) return each:find("the plan", 1, true) and each:find("run ends", 1, true) end, N.notices()))
  N.lua("let_go() idle()")
  N.act("agent_plan_end")
  N.lua("vim.fn.delete(...) index.refresh() vim.wait(100)", N.folder .. "/" .. other)
end)

test("mc goes on with the session of the step and not with that of a copy", function(file, done, id)
  local other = file:gsub("%.org$", "-copy.org")
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  local own = N.lua("return agents.of(...).session", id("a"))
  N.put(other, three(id))
  N.lua("local ready index.refresh(function() ready = true end) vim.wait(2000, function() return ready end, 5)")
  N.open(other)
  N.to(id("a"))
  N.play(id("a"), {})
  N.act("agent_assign")
  N.yes()
  N.lua("idle() vim.wait(100)")
  local foreign = N.lua("return agents.of(...).session", id("a"))
  T.eq(true, foreign ~= own)
  N.open(file)
  N.to(id("a"))
  N.act("agent_continue")
  N.play(id("a"), { { hold = true } })
  N.yes()
  N.holds()
  T.eq(own, N.lua("return agents.of(...).session", id("a")))
  T.eq(true, N.lua("return plan.status().current") == id("a"))
  N.lua("let_go() idle()")
  N.act("agent_plan_end")
  N.lua("vim.fn.delete(...) index.refresh() vim.wait(100)", N.folder .. "/" .. other)
end)

test("an ID in DEPENDS that stands twice names the copies", function(file, done, id)
  local text = three(id, { [3] = { depends = id("b") } })
  N.open(file, text)
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  local line = copy_heading(id("b"))
  N.shows(id("c"), ("◆ what DEPENDS names changed since your yes: repair line %d, then press mp"):format(line))
  local first = lines_with("* TODO Two")
  N.act("agent_plan")
  N.saw(('In %s: line %d, "Copy": its ID is also at line %d. Delete it at one of them'):format(vim.fs.basename(file), line, first))
end)

test("a step that is changed and not saved asks for the save", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.lua("vim.fn.setline(vim.fn.search('^Text of Two', 'cnw'), 'Other text.')")
  N.wait("return (shown_at(...) or ''):find('^◆ line %d+ changed since your yes: save the file, then press mp$') ~= nil", id("b"))
  N.act("agent_plan")
  N.saw(("nothing was started. In %s: %s has unsaved changes. Save it first"):format(vim.fs.basename(file), N.folder .. "/" .. file))
  N.lua("vim.cmd('silent write')")
  N.wait("return (shown_at(...) or ''):find('^◆ line %d+ changed since your yes: mp shows the rest$') ~= nil", id("b"))
end)

test("while the end of a run is not written, the keys say so", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("vim.fn.delete(...)", N.folder .. "/" .. file)
  N.lua("let_go() vim.wait(500)")
  N.child.at(1)
  for _, name in ipairs({ "agent_continue", "agent_assign" }) do
    N.act(name)
    N.saw("the end of its last run is not written yet. Save the file of the heading first")
  end
  N.act("agent_release")
  N.wait("return (shown_at(...) or ''):find('^◆ taken back: ') ~= nil", id("a"))
  N.act("agent_plan")
  N.saw("nothing was started. In ")
  T.eq(false, N.question())
  N.lua("vim.cmd('silent write!')")
  N.wait("return (shown_at(...) or '') == '◆ taken back: mp starts it again'", id("a"))
  T.eq("mp", pressed(id("a")))
end)

test("mr at a copied heading keeps the assignment", function(file, done, id)
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  local line = copy_heading(id("a"))
  N.child.at(1)
  N.act("agent_release")
  N.saw(("the ID of this heading is in this file twice, in lines 1 and %d. Delete it at one of them"):format(line))
  N.lua("vim.api.nvim_buf_set_lines(0, -5, -1, false, {}) vim.cmd('silent write')")
  N.shows(id("a"), "◆ failed: mc tries again")
  N.act("agent_release")
  N.shows(id("a"), "◆ taken back: mp starts it again")
end)

test("a missing file of the plan names the two ways out", function(file, done, id)
  N.open(file, three(id))
  N.play(id("a"), { { hold = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("vim.cmd('enew | silent! bwipeout! #') vim.fn.delete(...)", N.folder .. "/" .. file)
  N.lua("let_go()")
  local text = "the file of the plan is gone. Restore it, or end the plan with ,mx"
  N.saw("Repair this first: " .. text .. ". Then press ,mp")
  N.open("org/unrelated.org", "* Plain")
  N.act("agent_plan")
  N.saw("Org: " .. text)
  N.act("agent_plan_end")
  T.eq(false, N.lua("return plan.is_armed()"))
end)

test("a plan outside the notebook folder goes on after its buffer is closed", function(file, done, id)
  file = file:gsub("^org", "other")
  local function finished(name) return made.done(N.folder .. "/" .. file, id(name)) end
  local first = finished("a")
  first[1].hold = true
  N.open(file, three(id))
  N.play(id("a"), first)
  N.play(id("b"), { { hold = true, fail = true } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("vim.cmd('enew | silent! bwipeout! #')")
  N.lua("let_go()")
  N.started(id("b"))
  N.holds()
  N.lua("let_go()")
  N.saw('The plan stopped: "Two" in ' .. vim.fs.basename(file) .. " failed")
  T.eq(1, select(2, N.get(file):gsub("%* DONE One", "")))
  T.eq(0, N.lua("return #require('straps-org.index').find_id(...)", id("b")))
  local bytes = N.get(file)
  N.lua("local file = assert(io.open(..., 'wb')) file:write('\\255') file:close()", N.folder .. "/" .. file)
  N.open("org/unrelated.org", "* Plain")
  N.act("agent_plan")
  N.saw("Org: the file of the plan cannot be read. Repair it, or end the plan with ,mx")
  N.put(file, bytes)
  N.act("agent_plan")
  assert(N.question():find(N.folder .. "/" .. file, 1, true), N.question())
  N.key("n")
  N.play(id("b"), finished("b"))
  N.play(id("c"), finished("c"))
  N.open(file)
  N.to(id("b"))
  N.act("agent_continue")
  N.yes()
  N.over()
  T.eq(1, select(2, N.get(file):gsub("%* DONE Three", "")))
end)

test("mc at a copy in another file does not send the sentences of the plan", function(file, done, id)
  local other = file:gsub("%.org$", "-copy.org")
  N.open(file, three(id))
  fails(id("a"))
  arm()
  N.shows(id("a"), "◆ failed: mc tries again")
  N.put(other, (three(id):gsub(":BUDGET: 1000", ":BUDGET: 1000\n:AGENT: Somebody abcd", 1)))
  N.lua("local ready index.refresh(function() ready = true end) vim.wait(2000, function() return ready end, 5)")
  N.open(other)
  N.to(id("a"))
  N.act("agent_continue")
  assert(N.question(), vim.inspect(N.notices()))
  T.eq(nil, N.question():find("part of a plan", 1, true))
  N.key("n")
  N.act("agent_plan_end")
  N.lua("vim.fn.delete(...) index.refresh() vim.wait(100)", N.folder .. "/" .. other)
end)

test("a copy in another file keeps the words of agents.states", function()
  local other = begin({ todo = { "TODO RUNNING | DONE" }, states = { running = "RUNNING" } })
  local text = made.text({ { title = "One", id = "ka", state = "DONE" }, { title = "Two", id = "kb", depends = "ka" } })
  other.put("org/copy.org", text)
  other.open("org/plan.org", text)
  other.lua("local ready index.refresh(function() ready = true end) vim.wait(2000, function() return ready end, 5)")
  other.play("kb", { { hold = true } })
  arm(other)
  other.started("kb")
  other.open("org/copy.org")
  other.play("ka", { { hold = true } })
  other.to("ka")
  other.act("agent_assign")
  other.yes()
  other.wait("return records.of_id(...) ~= nil and vim.fn.getline(1) == '* RUNNING One'", "ka")
end)

local shown = begin({ width = 80, height = 24, shows_messages = true })

local function mode_after(keys, wanted)
  local mode = shown.child.type(keys)
  for _ = 1, 100 do
    if mode == wanted then break end
    mode = shown.child.type("")
  end
  return mode
end

local function answer_prompts()
  for _ = 1, 8 do if shown.child.type("", 100):find("^r") then shown.child.type("<CR>", 50) end end
end

T.test("text that is typed while a plan stops stays as it was typed", function()
  shown.clear()
  shown.open("org/typed.org", made.text({ { title = "Fix the parser", id = "p1", text = { "The parser" } },
    { title = "Two", id = "p2", depends = "previous" } }))
  shown.play("p1", { { hold = true, fail = true } })
  arm(shown)
  shown.holds()
  shown.lua("vim.fn.search('^The parser')")
  local row = shown.child.cursor()[1]
  shown.child.type("A")
  shown.lua("let_go()")
  shown.wait("return shown_at('p1') ~= nil and shown_at('p1'):find('mc ', 1, true) ~= nil")
  for char in (" drops dates"):gmatch(".") do T.eq("i", shown.child.type(char == " " and "<Space>" or char)) end
  T.eq({ "The parser drops dates", { row, 22 }, {} }, { shown.child.lines()[row], shown.child.cursor(), shown.child.notices() })
  T.eq("r", mode_after("<Esc>", "r"))
  answer_prompts()
  shown.saw('The plan stopped: "Fix the parser" in typed.org failed. Go there: ')
end)

T.test("a stop that is over when Normal mode comes back is not told", function()
  shown.clear()
  shown.open("org/over.org", made.text({ { title = "One", id = "o1" }, { title = "Two", id = "o2", depends = "previous" } }))
  shown.play("o1", { { hold = true, fail = true } })
  arm(shown)
  shown.holds()
  shown.child.type("i")
  shown.lua("let_go()")
  shown.wait("return shown_at('o1') ~= nil and shown_at('o1'):find('mc ', 1, true) ~= nil")
  shown.lua("vim.wait(200) plan.stop()")
  shown.child.type("<Esc>")
  shown.saw("The plan in over.org has ended")
  answer_prompts()
  T.eq({}, vim.tbl_filter(function(text) return text:find("The plan stopped", 1, true) ~= nil end, shown.notices()))
end)

T.test("the wait of a step is not told after the step began, and a new cause is told", function()
  shown.clear()
  shown.lua("vim.cmd('cd ' .. folder .. '/other')")
  shown.open("org/w.org", made.text({ { title = "One", id = "w1" }, { title = "Two", id = "w2", depends = "previous" } }) .. "\n" .. ("x\n"):rep(200))
  shown.play("w2", { { hold = true } })
  shown.play("w1", { made.done(shown.folder .. "/org/w.org", "w1")[1], { hold = true } })
  arm(shown)
  shown.started("w1")
  shown.holds()
  shown.lua([=[
    plan.PAUSE, plan.TELL = 2000, 60
    _G.asked_for = {}
    _G.usual_show = require("straps-org.messages").show_if
    require("straps-org.messages").show_if = function(is_true, text) table.insert(asked_for, { is_true, text }) end
    let_go()
  ]=])
  shown.wait("return shown_at(...) == 'next'", "w2")
  shown.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '# text' })")
  shown.wait("return #asked_for == 1")
  shown.lua("_G.usual_status = index.status index.status = function() return { complete = false, loading = true } end")
  shown.lua("vim.cmd('silent write')")
  shown.wait("return #asked_for == 2")
  T.eq({ false, true, true }, shown.lua("return { asked_for[1][1](), asked_for[2][1](), asked_for[2][2]:find('are being read', 1, true) ~= nil }"))
  shown.lua("index.status = usual_status")
  shown.started("w2")
  T.eq({ false, 2 }, shown.lua("return { asked_for[2][1](), #asked_for }"))
  shown.lua("require('straps-org.messages').show_if = usual_show plan.PAUSE, plan.TELL = 40, 60000")
  answer_prompts()
  shown.child.notices()
end)

T.test("a stop that comes twice while text is typed is told once", function()
  shown.clear()
  shown.open("org/again.org", made.text({ { title = "One", id = "o1" }, { title = "Two", id = "o2", depends = "previous" } }))
  shown.play("o1", { { hold = true, fail = true } })
  arm(shown)
  shown.holds()
  shown.child.type("i")
  shown.lua("let_go()")
  shown.wait("return shown_at('o1') ~= nil and shown_at('o1'):find('mc ', 1, true) ~= nil")
  shown.lua("vim.wait(200)")
  local first = shown.lua("return plan.status().shown")
  shown.type(":ID: o1", ":ID: o1x")
  shown.lua("plan.look() vim.wait(200)")
  T.eq(false, vim.deep_equal(first, shown.lua("return plan.status().shown")))
  shown.type(":ID: o1x", ":ID: o1")
  shown.lua("plan.look() vim.wait(200)")
  T.eq(first, shown.lua("return plan.status().shown"))
  T.eq({}, shown.child.notices())
  shown.child.type("<Esc>", 500)
  answer_prompts()
  T.eq({ 'Org: The plan stopped: "One" in again.org failed. Go there: ,mc tries again, or set it to DONE' }, shown.child.notices())
end)

T.test("a plan looks again when a change came during its look", function()
  shown.clear()
  shown.open("org/during.org", made.text({ { title = "One", id = "o1" }, { title = "Two", id = "o2", depends = "previous" } }))
  shown.play("o1", { { hold = true, fail = true } })
  arm(shown)
  shown.holds()
  shown.lua("let_go()")
  shown.wait("return shown_at('o1') ~= nil and shown_at('o1'):find('mc ', 1, true) ~= nil")
  answer_prompts()
  shown.lua("vim.wait(300)")
  T.eq({ 1, 2 }, shown.lua([=[
    local index, own = require("straps-org.index"), plan.status().path
    local read, count, counts = index.read, 0, {}
    local comes_during
    index.read = function(path, ...)
      if path == own then
        count = count + 1
        if comes_during then
          comes_during = false
          plan.look()
        end
      end
      return read(path, ...)
    end
    for at, during in ipairs({ false, true }) do
      count, comes_during = 0, during
      plan.look()
      vim.wait(300)
      counts[at] = count
    end
    index.read = read
    return counts
  ]=]))
end)

T.test("a plan goes on after an event came while its message waited for Enter", function()
  shown.clear()
  shown.open("org/enter.org", made.text({ { title = "Fix the parser", id = "e1" }, { title = "Two", id = "e2", depends = "previous" } }))
  shown.play("e1", { { hold = true, fail = true } })
  arm(shown)
  shown.holds()
  shown.lua([=[
    vim.defer_fn(function() vim.api.nvim_exec_autocmds("User", { pattern = "StrapsOrgIndexed", modeline = false, data = {} }) end, 1500)
    let_go()
  ]=])
  T.eq({ "r", "r" }, { mode_after("", "r"), shown.child.type("", 1800) })
  answer_prompts()
  shown.play("e1", made.done(shown.folder .. "/org/enter.org", "e1"))
  shown.play("e2", { { hold = true } })
  shown.to("e1")
  shown.act("agent_continue")
  shown.yes()
  shown.started("e2")
end)

test("the question says that a done step keeps its state, and says nothing about it for the steps of a plan", function(file, done, id)
  N.open(file, "#+TODO: TODO REVIEW | DONE\n" .. three(id))
  N.to(id("a"))
  N.act("agent_plan")
  T.eq(nil, N.question():find("State  ", 1, true))
  N.yes()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  by_program(id("a"), "DONE")
  N.shows(id("a"), "◆ DONE, not set by you or its agent: mp shows the rest")
  N.to(id("a"))
  N.act("agent_release")
  N.to(id("a"))
  N.act("agent_assign")
  T.eq(true, N.question():find("State     is not changed when the agent finishes", 1, true) ~= nil)
  N.key("n")
end)

for _, each in ipairs(children) do each.stop() end
