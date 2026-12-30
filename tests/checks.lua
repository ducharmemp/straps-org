local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local made = dofile(here .. "/plan_child.lua")
local children = {}

local function begin(options)
  local N = made.begin(vim.tbl_extend("keep", options or {}, { width = 150, height = 70, todo = { "TODO WAITING | DONE CANCELLED" } }))
  children[#children + 1] = N.child
  N.lua([[
    registry.define({ name = "tool.change", kind = "tool", capability = "read",
      source = "return function(input, ctx) return _G.change(input, ctx) end" }, { scope = "global" })
    registry.define({ name = "tool.change_text", kind = "tool", capability = "read",
      source = "return function(input, ctx) return _G.change_text(input, ctx) end" }, { scope = "global" })
    function _G.change_text(input)
      local name = folder .. "/" .. input.file
      local text = table.concat(vim.fn.readfile(name), "\n")
      local first, last = text:find(input.from, 1, true)
      assert(first, "the file does not hold " .. input.from)
      vim.fn.writefile(vim.split(text:sub(1, first - 1) .. input.to .. text:sub(last + 1), "\n"), name)
      vim.cmd("silent! checktime")
      return "changed"
    end
  ]])
  return N
end

local N = begin()
local count = 0

local function test_in(from, name, body)
  T.test(name, function()
    from.clear()
    count = count + 1
    local file = ("org/c%d.org"):format(count)
    local function done(id, state) return made.done(from.folder .. "/" .. file, id, state) end
    body(file, done, function(id) return ("c%d%s"):format(count, id) end)
  end)
end

local function test(name, body) return test_in(N, name, body) end

local function arm(from)
  from = from or N
  from.act("agent_plan")
  from.yes()
end

local function wait(time) N.lua("vim.wait(...)", time or 250) end

local function with_end(clean, body)
  local ran_well, problem = xpcall(body, debug.traceback)
  clean()
  if not ran_well then error(problem, 0) end
end

local function not_started(id)
  wait()
  T.eq(false, N.lua("local id = ... return vim.iter(requests):any(function(each) return each.id == id end)", id))
end

local function two(id, more)
  local first = vim.tbl_extend("force", { title = "One", id = id("a") }, more or {})
  return made.text({ first, { title = "Two", id = id("b"), depends = "previous" } })
end

N.lua([[
  function _G.change(input)
    local buf = vim.fn.bufnr(folder .. "/" .. input.file)
    local command = ("silent keeppatterns %%s/^\\* %s %s/* %s %s/"):format(input.from, input.title, input.to, input.title)
    vim.api.nvim_buf_call(buf, function() vim.cmd(command) end)
    return "changed"
  end
  function _G.other_session(calls)
    local session = state.new_session({})
    replies[session] = { { calls = calls }, {} }
    sessions.run(session, "begin")
    assert(vim.wait(4000, function() return #replies[session] == 0 and not loop.running(session) end, 5), "the other session does not end")
  end
]])

local function change(file, title, from, to) return { "change", { file = file, title = title, from = from, to = to } } end

test("a DONE that the tool of another session writes into the open buffer is not yours after your save", function(file, _, id)
  N.open(file, two(id))
  N.play(id("a"), { {} })
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.lua("other_session(...)", { change(file, "One", "TODO", "DONE") })
  T.eq(true, N.lua("return vim.bo.modified"))
  T.eq("* DONE One", N.child.lines()[1])
  N.lua("vim.cmd('silent write')")
  N.shows(id("a"), "◆ DONE, not set by you or its agent: mp shows the rest")
  not_started(id("b"))
end)

test("a state that you type after the tool of another session is yours", function(file, _, id)
  N.open(file, two(id))
  N.play(id("a"), { {} })
  N.play(id("b"), { { hold = true } })
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.lua("other_session(...)", { change(file, "One", "TODO", "WAITING") })
  N.type("* WAITING One", "* DONE One")
  N.started(id("b"))
end)

test("a DONE that you type counts after you saved the open state that a tool had changed", function(file, _, id)
  N.open(file, two(id))
  N.play(id("a"), { {} })
  N.play(id("b"), { { hold = true } })
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.lua("other_session(...)", { change(file, "One", "TODO", "DONE") })
  N.type("* DONE One", "* TODO One")
  wait(100)
  N.type("* TODO One", "* DONE One")
  N.started(id("b"))
end)

test("a DONE that you typed before the tool of another session began is yours", function(file, _, id)
  N.open(file, two(id))
  N.play(id("a"), { {} })
  N.play(id("b"), { { hold = true } })
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.lua("vim.api.nvim_buf_set_lines(0, 0, 1, false, { '* DONE One' })")
  N.lua("other_session(...)", { change(file, "Two", "TODO", "TODO") })
  N.lua("vim.cmd('silent write')")
  N.started(id("b"))
end)

test("a DONE that the agent of the step writes into the open buffer is its own after your save", function(file, _, id)
  N.open(file, two(id))
  N.play(id("a"), { { calls = { change(file, "One", "TODO", "DONE") } }, {} })
  N.play(id("b"), { { hold = true } })
  arm()
  N.saw("Go there and save the file, then this DONE counts")
  N.lua("vim.cmd('silent write')")
  N.started(id("b"))
end)

test("a DONE that you type and save while a tool of another session works is not yours", function(file, _, id)
  N.open(file, two(id))
  N.play(id("a"), { {} })
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.lua([[
    local session = state.new_session({})
    replies[session] = { { calls = { { "wait" } } }, {} }
    sessions.run(session, "begin")
  ]])
  N.holds()
  N.type("* TODO One", "* DONE One")
  N.shows(id("a"), "◆ DONE, not set by you or its agent: mp shows the rest")
  not_started(id("b"))
end)

local function key_of(file) return file:match("(c%d+)%.org") end

local function decide(file, text) N.put(key_of(file) .. ".sh", text) end

local function runs(file)
  local name = N.folder .. "/" .. key_of(file) .. ".runs"
  return vim.fn.filereadable(name) == 1 and #vim.fn.readfile(name) or 0
end

local function script_of(file) return ("echo ran >> ../%s.runs\n. ../%s.sh"):format(key_of(file), key_of(file)) end

local function block(name, code, more)
  return ("#+NAME: %s\n#+begin_src sh%s\n%s\n#+end_src"):format(name, more and " " .. more or "", code)
end

local function with(name, ...) return { ":CHECK: " .. name, ... } end

local function plan_text(file, id, options)
  options = options or {}
  return made.text({ options.top or "#+PROPERTY: BUDGET 1000", { title = "One", id = id("a"), more = with("tests") },
    { title = "Two", id = id("b"), depends = options.depends or "previous", more = options.second },
    options.third and { title = "Three", id = id("c"), depends = "previous", more = options.third } or "",
    "* Checks", options.block or block("tests", script_of(file)) })
end

local function ready(file, done, id, code, options)
  decide(file, code or "exit 0")
  N.open(file, plan_text(file, id, options))
  N.play(id("a"), options and options.replies or done(id("a")))
  N.play(id("b"), { { hold = true } })
end

local function begin_plan(file, done, id, code, options)
  ready(file, done, id, code, options)
  arm()
end

local function reads(id, text)
  N.wait("local id, text = ... return (shown_at(id) or ''):find(text, 1, true) ~= nil", id, text)
end

local function ran(file, count)
  local name = N.folder .. "/" .. key_of(file) .. ".runs"
  N.wait("local name, count = ... return vim.fn.filereadable(name) == 1 and #vim.fn.readfile(name) >= count", name, count)
  T.eq(count, runs(file))
end

local function session_of(id)
  return N.lua("local id = ... for _, each in ipairs(requests) do if each.id == id then return each.session end end", id)
end

local function message(id, replies)
  if replies then N.play(id, replies) end
  T.eq(true, N.lua("return sessions.run(..., 'once more') ~= nil", session_of(id)))
end

local function ask(id)
  N.to(id)
  N.act("agent_plan")
  return N.question() or error("no question: " .. vim.inspect(N.notices()), 2)
end

local function has(text, wanted) if not text:find(wanted, 1, true) then error(("%q is not in\n%s"):format(wanted, text), 2) end end
local function lacks(text, wanted) if text:find(wanted, 1, true) then error(("%q is in\n%s"):format(wanted, text), 2) end end

local function refusal(id, name)
  N.notices()
  N.told = {}
  N.to(id)
  N.act(name or "agent_plan")
  if N.question() then error("a question came:\n" .. N.question(), 2) end
  return table.concat(N.notices(), "\n")
end

local LINE = "No passed check is known"

local function is_alive(name)
  local pid = tonumber(vim.fn.readfile(N.folder .. "/" .. name)[1])
  return pid ~= nil and vim.uv.kill(pid, 0) == 0
end

local function is_gone(name) T.eq(true, vim.wait(4000, function() return not is_alive(name) end, 10)) end

local HANG = "echo $$ > ../%s.pid; sleep 60"
local function hang(file) return HANG:format(key_of(file)) end
local function pid_of(file) return key_of(file) .. ".pid" end
local function gate(file, after) return ("while [ ! -e ../%s.go ]; do sleep 0.02; done; %s"):format(key_of(file), after) end
local function open_gate(file) N.put(key_of(file) .. ".go", "") end

local function runs_on(file)
  N.wait("local name = ... return vim.fn.getfsize(name) > 0", N.folder .. "/" .. pid_of(file))
  T.eq(true, is_alive(pid_of(file)))
end

local function output()
  N.act("run_output")
  return table.concat(N.lua([[    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.api.nvim_buf_get_name(buf):find("[Org output", 1, true) then return vim.api.nvim_buf_get_lines(buf, 0, -1, false) end
    end
    return {}
  ]]), "\n")
end

test("a check that passes starts the next step, a note says so, and the output can be read", function(file, done, id)
  begin_plan(file, done, id, "echo fine")
  N.started(id("b"))
  T.eq(1, runs(file))
  T.eq(true, N.get(file):find("The check tests passed in %d+ s") ~= nil)
  has(N.get(file), "* DONE One")
  has(output(), "fine")
end)

test("the question shows the check, its limits and the whole text, and the agent is told", function(file, done, id)
  ready(file, done, id, nil, { second = with("tests"), top = "#+PROPERTY: BUDGET 1000\n#+PROPERTY: header-args :var word=\"moss\"" })
  local shown = ask(id("a"))
  local line
  for number, text in ipairs(N.child.lua("return vim.api.nvim_buf_get_lines(vim.fn.bufnr(...), 0, -1, false)", N.folder .. "/" .. file)) do
    if text:find("^#%+begin_src") then line = number end
  end
  has(shown, "Check     tests (line " .. line .. "), runs after DONE, without another question. After 600 s it is stopped")
  has(shown, "Result    only the exit code counts. Nothing is written below the block")
  has(shown, "word='moss'")
  has(shown, "echo ran >> ../" .. key_of(file) .. ".runs")
  has(shown, "Check     tests (line " .. line .. "), the same as at step 1")
  has(shown, "The agent works in " .. N.folder .. ", and the check runs in " .. N.folder .. "/org. Add :dir to the block to change this")
  T.eq(2, select(2, shown:gsub("Agents of this plan can change files that the check runs", "")))
  local sentence = 'After you set this heading to DONE and your run has ended, the source block "tests" runs. DONE counts only if '
    .. "it ends with exit code 0. Do not change this block.\n#+begin_src sh"
  has(shown, sentence)
  lacks(shown, "CHECK counts only in a plan")
  N.yes()
  N.started(id("b"))
  has(N.lua("return requests[1].text"), sentence)
end)

test("the warning about changed files needs a step that can change files", function(file, _, id)
  local function shown(first, second, third)
    N.open(file, made.text({ "#+PROPERTY: header-args :dir " .. N.folder, { title = "One", id = id("a"), more = { ":TOOLS: " .. first } },
      { title = "Two", id = id("b"), depends = "previous", more = with("tests", ":TOOLS: " .. second) },
      { title = "Three", id = id("c"), depends = "previous", more = third and { ":TOOLS: " .. third } or nil },
      block("tests", "exit 0") }), 2)
    local out = ask(id("a"))
    N.key("n")
    return select(2, out:gsub("Agents of this plan can change files", "")), out
  end
  T.eq(0, (shown("read org_update", "read org_update", "read edit")))
  T.eq(1, (shown("read edit org_update", "read org_update")))
  T.eq(1, (shown("read delete org_update", "read org_update")))
  T.eq(1, (shown("read org_update", "read exec org_update")))
  T.eq(1, (shown("read org_update exec", "read org_update")))
  local _, out = shown("read org_update", "read org_update", "read")
  lacks(out, "the check runs in")
end)

test("a check that cannot run is refused before the question, with its line", function(file, _, id)
  local long = N.folder .. "/" .. file
  local cases = {
    { "", 'line 6, "One": no source block in this file has the name "tests"' },
    { block("tests", "exit 0") .. "\n" .. block("tests", "exit 1"),
      'the source blocks at lines 19 and 23 have the name "tests". Only one can have it' },
    { block("tests", ""), 'line 19, "One": the check "tests": it is empty' },
    { "* COMMENT Rest\n" .. block("tests", "exit 0"), "its heading is commented or archived" },
    { "* Rest :ARCHIVE:\n** Below\n" .. block("tests", "exit 0"), "its heading is commented or archived" },
    { "#+RESULTS: x\n:results:\n" .. block("tests", "exit 0") .. "\n:end:", "a program wrote it as a result" },
    { block("tests", "exit 0", ":eval no"), ":eval" },
    { block("tests", "exit 0", ":session s"), ":session" },
    { block("tests", "exit 0"):gsub("src sh", "src gibberish"), "gibberish" },
    { block("tests", "exit 0", ":var x=missing"), "missing" },
    { block("tests", "exit 0", ":dir ../none"), "none does not exist. Make it before the plan starts" },
    { block("tests", "exit 0", ":dir ../none :mkdirp yes"), "none does not exist. Make it before the plan starts" },
    { block("tests", "exit 0", ":file x.txt"), "a check writes no result, so remove :file and :file-ext" },
    { block("tests", "exit 0", ":file-ext txt"), "a check writes no result, so remove :file and :file-ext" },
  }
  local tried = 0
  for program, language in pairs({ python3 = "python", node = "js", perl = "perl" }) do
    if vim.fn.executable(program) == 1 then
      tried = tried + 1
      cases[#cases + 1] = { (block("tests", "return 0", ":results value"):gsub("src sh", "src " .. language)),
        ("the exit code of %s does not follow the value that it returns. Add :results output"):format(language) }
    end
  end
  assert(tried > 0, "python3, node and perl are missing, so the refusal of :results value was not tested")
  for number, each in ipairs(cases) do
    N.open(file, plan_text(file, id, { block = each[1] }))
    local ok, told = pcall(refusal, id("a"))
    if not ok or not told:find(each[2], 1, true) then error(("case %d: %s"):format(number, told)) end
    has(told, "nothing was started. In " .. vim.fs.basename(long) .. ": line ")
  end
  N.open(file, (plan_text(file, id):gsub(":CHECK: tests", ":CHECK:")))
  has(refusal(id("a")), "CHECK is empty. Write the name of a source block")
  N.open(file, plan_text(file, id, { top = "#+PROPERTY: CHECK tests\n#+PROPERTY: BUDGET 1000" }))
  has(refusal(id("a")), "a #+PROPERTY line cannot give CHECK. Write it at the heading")
end)

test("a shell block runs as a check when the options ask for :results value", function(file, done, id)
  N.lua("require('straps-org.config').options().source.headers = { results = 'value' }")
  with_end(function() N.lua("require('straps-org.config').options().source.headers = {}") end, function()
    begin_plan(file, done, id)
    N.started(id("b"))
    T.eq(1, runs(file))
  end)
end)

test("one heading with CHECK is a plan, and a heading with a plan below it is named", function(file, done, id)
  decide(file, "exit 0")
  N.open(file, made.text({ { title = "One", id = id("a"), more = with("tests") }, block("tests", script_of(file)) }))
  N.play(id("a"), done(id("a")))
  has(ask(id("a")), "1 step, at most 1,000 tokens")
  N.yes()
  N.over()
  T.eq(1, runs(file))
  N.saw("The plan is finished: 1 step, ")
  N.open(file, made.text({ { title = "Zero", id = id("z"), more = with("tests") }, { stars = "**", title = "One", id = id("a") },
    { stars = "**", title = "Two", id = id("b"), depends = "previous" }, block("tests", "exit 0") }))
  local shown = ask(id("z"))
  has(shown, "2 steps")
  has(shown, '"Zero" has CHECK and is not in this plan')
  N.key("n")
  N.open(file, made.text({ { title = "Zero", id = id("z") } }))
  has(refusal(id("z")), "no heading here has DEPENDS or CHECK")
end)

local ENDS = {
  { "exit 3", "failed", "failed with exit code 3. ,vo shows its output. Go there: ,mc tries again, or set it to DONE",
    "failed with exit code 3" },
  { "kill -9 $PPID", "was ended by the signal 9", "was ended by the signal 9, and its output is dropped. Go there: ,mc tries again",
    "was ended by the signal 9" },
  { "head -c 17000000 /dev/zero", "printed more than 16 MiB", "printed more than 16 MiB, and its output is dropped. Go there: ,mc",
    "printed more than 16 MiB" },
}

local REQUEST = 'The source block "tests" ran after this heading was last set to DONE, and it did not pass. Correct the cause and set this '
  .. "heading to DONE again."

for _, each in ipairs(ENDS) do
  local how = each[2] == "failed" and "fails" or each[2]
  test("a check that " .. how .. " sets the state back, and mc sends what happened", function(file, done, id)
    N.lua("vim.o.columns = 300")
    begin_plan(file, done, id, "echo first\necho wrong >&2\n" .. each[1])
    N.shows(id("a"), "◆ its check " .. each[2] .. ": mc tries again")
    N.shows(id("b"), "paused at One")
    N.saw(('The plan stopped: the check of "One" in %s '):format(vim.fs.basename(file)) .. each[3])
    N.lua("vim.o.columns = 150")
    has(N.get(file), "* TODO One")
    has(N.get(file), "The check tests " .. each[4])
    not_started(id("b"))
    N.to(id("a"))
    N.act("agent_continue")
    local shown = N.question()
    has(shown, REQUEST .. " The block then runs again.\nIt " .. each[4] .. ".")
    if each[2] == "failed" then has(shown, "This is its output:\nfirst\nwrong\n") else lacks(shown, "\nwrong") end
    decide(file, "exit 0")
    N.play(id("a"), done(id("a")))
    N.yes()
    N.started(id("b"))
    T.eq(2, runs(file))
  end)
end

test("a check that takes too long or that ovk stops counts as not passed", function(file, done, id)
  N.lua("require('straps-org.config').options().source.timeout = 1")
  with_end(function() N.lua("require('straps-org.config').options().source.timeout = 600") end, function()
    begin_plan(file, done, id, hang(file))
    N.shows(id("a"), "◆ its check took longer than 1 s: mc tries again")
    is_gone(pid_of(file))
  end)
  N.to(id("a"))
  N.play(id("a"), done(id("a")))
  N.act("agent_continue")
  has(N.question(), REQUEST .. "\nIt took longer than 1 s. Its output is not known.")
  N.yes()
  N.shows(id("a"), "◆ its check has not run again, because the check changed since your yes: mp runs it")
  vim.fn.delete(N.folder .. "/" .. pid_of(file))
  ask(id("a"))
  N.yes()
  runs_on(file)
  reads(id("a"), "its check runs ")
  reads(id("a"), " s, vk stops it")
  reads(id("b"), "next, the check of One runs")
  N.act("run_stop")
  N.shows(id("a"), "◆ its check was stopped: mc tries again")
  is_gone(pid_of(file))
  has(N.get(file), "The check tests was stopped")
end)

test("a check gets the end of the input at once, and a program in the background lives on", function(file, done, id)
  begin_plan(file, done, id, ("cat; read line; echo got; (sleep 60 & echo $! > ../%s) > /dev/null 2>&1 < /dev/null"):format(pid_of(file)))
  N.started(id("b"))
  T.eq(true, is_alive(pid_of(file)))
  vim.uv.kill(tonumber(vim.fn.readfile(N.folder .. "/" .. pid_of(file))[1]), "sigkill")
end)

test("a login profile that ends before the check begins is no pass", function(file, done, id)
  local profile = N.lua("return vim.env.HOME") .. "/.bash_profile"
  vim.fn.writefile({ "exit 0" }, profile)
  with_end(function() vim.fn.delete(profile) end, function()
    begin_plan(file, done, id)
    N.shows(id("a"), "◆ its check has not run, because it cannot run: the login profile ended before the block began: mp runs it")
    T.eq(0, runs(file))
    lacks(N.get(file), "The check tests")
    not_started(id("b"))
  end)
  ask(id("a"))
  N.yes()
  N.started(id("b"))
end)

test("a check runs again at the next DONE, and your DONE goes past a failed check", function(file, done, id)
  begin_plan(file, done, id, "exit 1")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.to(id("a"))
  N.play(id("a"), done(id("a")))
  N.act("agent_continue")
  N.yes()
  ran(file, 2)
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.set(id("a"), "DONE")
  N.started(id("b"))
  T.eq(2, runs(file))
end)

test("undo after a failed check brings DONE back, and your save makes it yours", function(file, done, id)
  begin_plan(file, done, id, "exit 1")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.child.keys("u")
  N.shows(id("a"), "◆ its check failed: save the file, then this DONE counts")
  N.lua("vim.cmd('silent write')")
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("a message to the agent after a failed check, and its DONE runs the check again", function(file, done, id)
  begin_plan(file, done, id, "test $(wc -l < ../" .. "X.runs) -ne 1")
  decide(file, ("test $(wc -l < ../%s.runs) -ne 1"):format(key_of(file)))
  N.wait("return plan.status() ~= nil")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  message(id("a"), done(id("a")))
  N.started(id("b"))
  T.eq(2, runs(file))
end)


local HELD = "its check has not run, because "
local AGAIN = "its check has not run again, because "
local NOT_FIRST = "test $(wc -l < ../%s.runs) -ne %d"
local function fails_at(file, number) return NOT_FIRST:format(key_of(file), number) end

local function changes(file, from, to) return { "change_text", { file = file, from = from, to = to } } end


local TABLE = "#+NAME: data\n| 1 |\n"
local SOURCES = {
  { "a line of the block", block("tests", "echo ran >> ../%s.runs"), "echo ran >>", "echo now >>" },
  { "a header argument", block("tests", "echo ran >> ../%s.runs", ":var x=1"), ":var x=1", ":var x=2" },
  { "an inherited header argument", block("tests", "echo ran >> ../%s.runs"), "header-args :var y=1", "header-args :var y=2",
    "#+PROPERTY: header-args :var y=1\n#+PROPERTY: BUDGET 1000" },
  { "a table of :var", TABLE .. block("tests", "echo ran >> ../%s.runs", ":var x=data"), "| 1 |", "| 2 |" },
  { "a noweb block", block("part", "true") .. "\n" .. block("tests", "<<part>>\necho ran >> ../%s.runs", ":noweb yes"),
    "\ntrue\n", "\nfalse\n" },
  { "the name of the block", block("tests", "echo ran >> ../%s.runs"), "#+NAME: tests", "#+NAME: other" },
  { "a second block with the name", block("tests", "echo ran >> ../%s.runs"),
    "* Checks\n", "* Checks\n" .. block("tests", "exit 0") .. "\n" },
}

for _, each in ipairs(SOURCES) do
  local name, code, from, to, top = unpack(each)
  test("nothing runs after the agent changed " .. name .. ", and undoing it runs the check", function(file, done, id)
    decide(file, "exit 0")
    local replies = done(id("a"))
    table.insert(replies, 1, { calls = { changes(file, from, to) } })
    N.play(id("a"), replies)
    N.play(id("b"), { { hold = true } })
    N.open(file, plan_text(file, id, { block = code:format(key_of(file)), top = top }))
    arm()
    reads(id("a"), "◆ " .. HELD .. "the check changed since your yes: ")
    N.saw(name:find("name", 1, true) and "has not run, because it changed since your yes. Repair line 7 first: "
      or 'check of "One" not run, it changed: ,mp shows it')
    not_started(id("b"))
    T.eq(0, runs(file))
    N.lua("change_text(...)", { file = file, from = to, to = from })
    N.started(id("b"))
    T.eq(1, runs(file))
  end)

  test("a later step does not start after a change of " .. name .. " for its check, and undoing it goes on", function(file, done, id)
    N.play(id("a"), { { calls = { changes(file, from, to) } }, done(id("a"))[1], {} })
    N.play(id("b"), { { hold = true } })
    local text = plan_text(file, id, { block = code:format(key_of(file)), top = top, second = with("tests") })
    N.open(file, (text:gsub(":CHECK: tests\n", "", 1)))
    arm()
    reads(id("b"), "◆ the check changed since your yes: ")
    N.saw('The plan stopped: the check of "Two" in ' .. vim.fs.basename(file) .. " changed since your yes")
    not_started(id("b"))
    N.lua("change_text(...)", { file = file, from = to, to = from })
    N.started(id("b"))
  end)
end

test("a check whose name changes, comes or goes while the agent works does not run without you", function(file, done, id)
  local other = "\n" .. block("other", script_of(file))
  for number, each in ipairs({ { ":CHECK: tests", ":CHECK: other", "mp runs it" }, { ":CHECK: tests\n", "", "mp shows the rest" },
    { ":BUDGET: 1000", ":BUDGET: 1000\n:CHECK: other", "mp runs it", true } }) do
    N.clear()
    local text = plan_text(file, id, {}) .. other
    if each[4] then text = text:gsub(":CHECK: tests\n", "") end
    decide(file, "exit 0")
    N.open(file, text)
    N.play(id("a"), { { calls = { changes(file, each[1], each[2]) } }, done(id("a"))[1], {} })
    N.play(id("b"), { { hold = true } })
    arm()
    N.shows(id("a"), "◆ " .. HELD .. "the check changed since your yes: " .. each[3])
    not_started(id("b"))
    local before = runs(file)
    local shown = ask(id("a"))
    if number == 2 then has(shown, "done. " .. LINE) else has(shown, "done, its check has not run") end
    N.yes()
    N.started(id("b"))
    T.eq(before + (number == 2 and 0 or 1), runs(file))
  end
end)

local function hold_end(id)
  N.lua("vim.cmd('cd ' .. folder .. '/other')")
  return function() N.lua("vim.cmd('cd ' .. folder) plan.look()") end, id
end

local function passed(file, done, id, code, options)
  ready(file, done, id, code, options)
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  arm()
  N.holds()
  local go_on = hold_end()
  N.lua("let_go()")
  ran(file, 1)
  N.wait("local id = ... return agents.of(id) == nil and #plan.status().finished == 1", id("a"))
  return go_on
end

test("a pass stays when no run follows, and the next step starts after the wait", function(file, done, id)
  local go_on = passed(file, done, id)
  not_started(id("b"))
  go_on()
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("a message after the pass makes the check run again, and the next step starts if it passes", function(file, done, id)
  local go_on = passed(file, done, id)
  message(id("a"), { {} })
  ran(file, 2)
  go_on()
  N.started(id("b"))
  T.eq(2, runs(file))
end)

test("the next step does not start when the second check fails", function(file, done, id)
  local go_on = passed(file, done, id, fails_at(file, 2))
  message(id("a"), { {} })
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  go_on()
  N.saw("Go there: ,mp starts it again, or set it to DONE")
  not_started(id("b"))
  has(N.get(file), "* TODO One")
  decide(file, "exit 0")
  N.play(id("a"), done(id("a")))
  has(ask(id("a")), "1 One  starts now")
  N.yes()
  N.started(id("b"))
  T.eq(3, runs(file))
end)

test("a failed or stopped run after the pass runs no check and holds the next step", function(file, done, id)
  for number, each in ipairs({ { { { fail = true } }, "failed" }, { { { hold = true } }, "was stopped" } }) do
    N.clear()
    vim.fn.delete(N.folder .. "/" .. key_of(file) .. ".runs")
    local go_on = passed(file, done, id)
    message(id("a"), each[1])
    if number == 2 then
      N.holds()
      N.lua("sessions.stop(...)", session_of(id("a")))
    end
    N.shows(id("a"), "◆ " .. AGAIN .. "the run of the agent " .. each[2] .. ": mp runs it")
    go_on()
    not_started(id("b"))
    T.eq(1, runs(file))
    if number == 1 then
      message(id("a"), { {} })
    else
      has(ask(id("a")), "done, its check has not run again")
      N.yes()
    end
    N.started(id("b"))
    T.eq(2, runs(file))
  end
end)

for _, how in ipairs({ "passes", "fails" }) do
  test("a message while the plan waits for your yes: the second check " .. how, function(file, done, id)
    begin_plan(file, done, id, how == "fails" and fails_at(file, 2) or "exit 0", { depends = "previous user" })
    N.shows(id("b"), "◆ waits for your yes: mp asks for it")
    message(id("a"), { {} })
    ran(file, 2)
    if how == "passes" then
      N.shows(id("b"), "◆ waits for your yes: mp asks for it")
      local shown = ask(id("b"))
      lacks(shown, LINE)
      lacks(shown, "its check")
    else
      N.shows(id("a"), "◆ its check failed: mp starts it again")
      has(ask(id("b")), "1 One  starts now")
    end
    N.key("n")
    not_started(id("b"))
    T.eq(2, runs(file))
  end)

  test("a message while the plan pauses for a changed step: the second check " .. how, function(file, done, id)
    ready(file, done, id, how == "fails" and fails_at(file, 2) or "exit 0")
    N.play(id("a"), { { calls = { changes(file, "Text of Two.", "Text of Two!") } }, done(id("a"))[1], {} })
    arm()
    reads(id("b"), "changed since your yes")
    message(id("a"), { {} })
    ran(file, 2)
    if how == "fails" then N.shows(id("a"), "◆ its check failed: mp starts it again") end
    wait(100)
    N.type("Text of Two!", "Text of Two.")
    if how == "fails" then not_started(id("b")) else N.started(id("b")) end
    T.eq(2, runs(file))
  end)
end

for _, how in ipairs({ "bdelete", "bwipeout" }) do
  test("a child session gets a message after :" .. how .. " of its parent, and the second check fails", function(file, done, id)
    begin_plan(file, done, id, fails_at(file, 2), { depends = "previous user" })
    N.shows(id("b"), "◆ waits for your yes: mp asks for it")
    N.lua([[
      local session, how = ...
      _G.kid = child_of(session, "help")
      sessions.heading_id(session)
      vim.cmd(how .. "! " .. session)
    ]], session_of(id("a")), how)
    wait(100)
    T.eq(1, runs(file))
    N.lua("loop.start(kid)")
    N.shows(id("a"), "◆ its check failed: mp starts it again")
    T.eq(2, runs(file))
    not_started(id("b"))
  end)
end

test("the check waits for a child session, and a run that begins during the check stops it", function(file, done, id)
  local go_on = passed(file, done, id)
  N.lua([[
    _G.kid = child_of(..., "help")
    replies[kid] = { { hold = true }, {} }
    loop.start(kid)
  ]], session_of(id("a")))
  N.holds()
  N.shows(id("a"), "its check waits: the session of One is working")
  wait()
  T.eq(1, runs(file))
  decide(file, hang(file))
  N.lua("let_go()")
  runs_on(file)
  T.eq(2, runs(file))
  decide(file, "exit 0")
  message(id("a"), { { hold = true } })
  is_gone(pid_of(file))
  N.shows(id("a"), "its check waits: the session of One is working")
  N.lua("let_go()")
  go_on()
  N.started(id("b"))
  T.eq(3, runs(file))
  T.eq(2, select(2, N.get(file):gsub("The check tests", "")))
end)

test("a session that was closed and opened again counts for the check", function(file, done, id)
  local go_on = passed(file, done, id, fails_at(file, 2))
  N.lua([[
    local session = ...
    local path = sessions.path(session)
    vim.api.nvim_buf_call(session, function() vim.cmd("silent! write") end)
    vim.api.nvim_buf_delete(session, { force = true })
    require("straps.ui").resume_session(path, "split")
    _G.again = vim.api.nvim_get_current_buf()
    vim.cmd("wincmd p")
    pcall(sessions.run, again, "once more")
  ]], session_of(id("a")))
  N.ready()
  wait()
  N.key("w")
  N.lua("sessions.run(again, 'once more') vim.cmd('silent! only')")
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  go_on()
  not_started(id("b"))
  T.eq(2, runs(file))
end)

test("a message to a step behind the position runs no check", function(file, done, id)
  begin_plan(file, done, id, "exit 0", { third = {} })
  N.started(id("b"))
  message(id("a"), { {} })
  N.wait("return not loop.running(...)", session_of(id("a")))
  wait()
  N.set(id("b"), "DONE")
  N.play(id("c"), { { hold = true } })
  N.lua("let_go()")
  N.started(id("c"))
  T.eq(1, runs(file))
end)

test("your DONE stays yours after a message to the session", function(file, done, id)
  begin_plan(file, done, id, "exit 1")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  local go_on = hold_end()
  N.set(id("a"), "DONE")
  N.wait("return #plan.status().finished == 1")
  message(id("a"), { { fail = true } })
  N.wait("return not loop.running(...)", session_of(id("a")))
  go_on()
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("yes to mp starts a running and a due check again, and does not go past it", function(file, done, id)
  begin_plan(file, done, id, hang(file))
  runs_on(file)
  local first = vim.fn.readfile(N.folder .. "/" .. pid_of(file))[1]
  local shown = ask(id("a"))
  has(shown, 'Yes runs the check of "One" now. If it passes, the others follow by themselves')
  has(shown, "One  done, its check runs")
  lacks(shown, LINE)
  lacks(shown, "starts now")
  N.yes()
  ran(file, 2)
  T.eq(true, vim.wait(4000, function() return vim.uv.kill(tonumber(first), 0) ~= 0 end, 10))
  not_started(id("b"))
  message(id("a"), { { hold = true } })
  N.holds()
  has(ask(id("a")), "at work, goes on")
  N.yes()
  decide(file, "exit 1")
  N.lua("let_go()")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  T.eq(3, runs(file))
  not_started(id("b"))
end)

test("yes to mp while the check of a finished step is due waits for its result", function(file, done, id)
  local go_on = passed(file, done, id, fails_at(file, 2))
  message(id("a"), { { hold = true } })
  N.holds()
  N.shows(id("a"), "its check waits: the session of One is working")
  go_on()
  local shown = ask(id("a"))
  has(shown, 'Yes runs the check of "One" now.')
  has(shown, "One  done, its check runs")
  lacks(shown, LINE)
  lacks(shown, "starts now")
  N.yes()
  not_started(id("b"))
  T.eq(1, runs(file))
  N.lua("let_go()")
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  not_started(id("b"))
  T.eq(2, runs(file))
end)

test("a plan without CHECK runs none, and two messages during one wait give one notice", function(file, done, id)
  N.open(file, made.text({ { title = "One", id = id("a") }, { title = "Two", id = id("b"), depends = "previous user" } }))
  N.play(id("a"), done(id("a")))
  arm()
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  N.saw("asks for your yes")
  for _ = 1, 2 do
    message(id("a"), { { hold = true } })
    N.holds()
    wait(100)
    N.lua("let_go()")
    wait()
  end
  for _, words in ipairs({ "asks for your yes", "check" }) do
    T.eq({}, vim.tbl_filter(function(each) return each:find(words, 1, true) ~= nil end, N.notices()))
  end
end)


test("a step with CHECK that is CANCELLED or deleted holds the plan, and the question shows the line", function(file, done, id)
  local ways = {
    { "CANCELLED", function() N.set(id("a"), "CANCELLED") end, "dropped, the plan goes on without it. " .. LINE },
    { "deleted", function()
      N.lua([[
        local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
        local first, last
        for row, line in ipairs(lines) do
          if line:find("^%* %u+ One") then first = row elseif first and not last and line:find("^%* ") then last = row - 1 end
        end
        vim.api.nvim_buf_set_lines(0, first - 1, last, false, {})
        vim.cmd("silent write")
      ]])
    end, "its ID is not in this file any more. " .. LINE },
  }
  for _, way in ipairs(ways) do
    N.clear()
    begin_plan(file, done, id, "exit 1")
    N.shows(id("a"), "◆ its check failed: mc tries again")
    way[2]()
    not_started(id("b"))
    local shown = ask(id("b"))
    has(shown, way[3])
    has(shown, "1 Two  starts now")
    N.yes()
    N.started(id("b"))
  end
end)

test("a step that is DONE before the plan begins has the line, and yes goes past it", function(file, _, id)
  decide(file, "exit 0")
  N.open(file, (plan_text(file, id):gsub("%* TODO One", "* DONE One")))
  N.play(id("b"), { { hold = true } })
  has(ask(id("b")), "One  done. " .. LINE)
  N.yes()
  N.started(id("b"))
  T.eq(0, runs(file))
end)

test("CHECK that is added at a finished step holds the plan, and a changed name keeps the pass", function(file, done, id)
  local go_on = passed(file, done, id)
  N.type(":CHECK: tests", ":CHECK: other")
  go_on()
  N.started(id("b"))
  T.eq(1, runs(file))
  N.clear()
  decide(file, "exit 0")
  N.open(file, (plan_text(file, id):gsub(":CHECK: tests\n", "")))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.holds()
  go_on = hold_end()
  N.lua("let_go()")
  N.wait("return #plan.status().finished == 1 and not plan.status().leaving")
  N.type(":ID: " .. id("a"), ":ID: " .. id("a") .. "\n:CHECK: tests")
  go_on()
  N.shows(id("a"), "◆ " .. HELD .. "the check changed since your yes: mp runs it")
  not_started(id("b"))
  has(ask(id("a")), "done, its check has not run")
  N.yes()
  N.started(id("b"))
  T.eq(2, runs(file))
end)

test("a step that passed and was then archived gives no line", function(file, done, id)
  local go_on = passed(file, done, id)
  N.to(id("a"))
  N.act("archive")
  N.lua("vim.cmd('silent wall')")
  lacks(N.get(file), ":ID: " .. id("a"))
  has(N.get(file .. "_archive"), ":ID: " .. id("a"))
  go_on()
  N.started(id("b"))
  lacks(ask(id("b")), LINE)
  N.key("n")
end)

test("a step that passed and was then deleted gives no line", function(file, done, id)
  local go_on = passed(file, done, id)
  N.lua([[
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local first, last
    for row, line in ipairs(lines) do
      if line:find("^%* DONE One") then first = row elseif first and not last and line:find("^%* ") then last = row - 1 end
    end
    vim.api.nvim_buf_set_lines(0, first - 1, last, false, {})
    vim.cmd("silent write")
  ]])
  go_on()
  N.started(id("b"))
  lacks(ask(id("b")), LINE)
  N.key("n")
end)

test("another agent sets a finished step to TODO and DONE: before the next start its check has to run", function(file, done, id)
  local go_on = passed(file, done, id)
  N.lua("other_session(...)", { change(file, "One", "DONE", "TODO") })
  N.lua("vim.cmd('silent write')")
  N.lua("other_session(...)", { change(file, "One", "TODO", "DONE") })
  N.lua("vim.cmd('silent write')")
  N.shows(id("a"), "◆ " .. AGAIN .. "somebody else set DONE: mp runs it")
  go_on()
  not_started(id("b"))
  has(ask(id("a")), "done, its check has not run")
  N.yes()
  N.started(id("b"))
  T.eq(2, runs(file))
  N.lua("other_session(...)", { change(file, "One", "DONE", "TODO") })
  N.lua("vim.cmd('silent write')")
  N.shows(id("a"), "◆ opened again: mp shows the rest")
end)

test("the last step does not finish the plan without a pass, and the first line says what yes does", function(file, done, id)
  decide(file, "exit 0")
  N.open(file, made.text({ { title = "One", id = id("a"), more = with("tests") }, block("tests", script_of(file)) }))
  N.play(id("a"), { { calls = { changes(file, "echo ran", "echo now") } }, done(id("a"))[1], {} })
  arm()
  N.shows(id("a"), "◆ " .. HELD .. "the check changed since your yes: mp runs it")
  has(ask(id("a")), 'Yes runs the check of "One" now. If it passes, the plan is finished')
  N.key("n")
  T.eq({}, vim.tbl_filter(function(each) return each:find("The plan is finished", 1, true) ~= nil end, N.notices()))
  ask(id("a"))
  N.yes()
  N.over()
  T.eq(1, runs(file))
end)

test("yes for a check does not count for a step with user", function(file, done, id)
  begin_plan(file, done, id, hang(file), { depends = "previous user", third = {} })
  runs_on(file)
  local shown = ask(id("a"))
  has(shown, 'Yes runs the check of "One" now. If it passes, the plan pauses before "Two" for another yes')
  lacks(shown, "starts now")
  decide(file, "exit 0")
  N.yes()
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  not_started(id("b"))
  N.clear()
  begin_plan(file, done, id, hang(file), { third = {} })
  reads(id("a"), "its check runs ")
  has(ask(id("a")), "If it passes, the others follow by themselves")
  N.key("n")
end)

test("with all steps DONE and no plan, mp says how a check runs again", function(file, done, id)
  local function wanted(told)
    has(told, "every heading of this plan is finished. If a check passed, the logbook of its step says so. To check a step again, "
      .. "press ,vv at the block, or set the step to TODO and press ,mp")
  end
  N.open(file, (plan_text(file, id):gsub("%* TODO", "* DONE")))
  wanted(refusal(id("a")))
  N.open(file, (made.text({ { title = "One", id = id("a"), more = with("tests") }, block("tests", "exit 0") }):gsub("%* TODO", "* DONE")))
  wanted(refusal(id("a")))
  local without = made.text({ { title = "One", id = id("a") }, { title = "Two", id = id("b"), depends = "previous" } })
  N.open(file, (without:gsub("%* TODO", "* DONE")))
  local told = refusal(id("a"))
  has(told, "every heading of this plan is finished")
  lacks(told, "check")
end)

test("while the agent works, the question shows the check, and yes replaces it", function(file, done, id)
  ready(file, done, id)
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  arm()
  N.holds()
  N.type(". ../" .. key_of(file) .. ".sh", "exit 0")
  local shown = ask(id("a"))
  has(shown, "at work, goes on")
  has(shown, "echo ran >> ../" .. key_of(file) .. ".runs\n exit 0\n")
  N.yes()
  N.lua("let_go()")
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("your DONE while the agent works counts only if the run ends well", function(file, done, id)
  for number, last in ipairs({ { hold = true }, { hold = true, fail = true } }) do
    N.clear()
    ready(file, done, id)
    N.play(id("a"), { last })
    arm()
    N.holds()
    N.set(id("a"), "DONE")
    N.lua("let_go()")
    if number == 1 then
      N.started(id("b"))
    else
      N.shows(id("a"), "◆ " .. HELD .. "the run of the agent failed: mp runs it")
      not_started(id("b"))
    end
    T.eq(0, runs(file))
  end
  ask(id("a"))
  N.yes()
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("a check waits while a block of the file runs, and one message says so", function(file, done, id)
  N.lua("plan.TELL = 300")
  with_end(function() N.lua("plan.TELL = 60000") end, function()
    ready(file, done, id, "exit 0", { block = block("tests", script_of(file)) .. "\n" .. block("long", hang(file)) })
    N.lua("vim.fn.search('^#+NAME: long') vim.cmd('normal! j') act('run_block')")
    N.yes()
    runs_on(file)
    N.play(id("a"), done(id("a")))
    N.to(id("a"))
    arm()
    N.shows(id("a"), "its check waits: a block of this file runs")
    N.shows(id("b"), "next, the check of One waits")
    N.saw(('The check of "One" in %s waits: a block of this file runs'):format(vim.fs.basename(file)))
    wait(400)
    T.eq({}, vim.tbl_filter(function(each) return each:find("waits:", 1, true) ~= nil end, N.notices()))
    T.eq(0, runs(file))
    has(refusal(id("a"), "agent_stop"), "the agent of this heading does not run")
    N.act("run_stop")
    N.started(id("b"))
    T.eq(1, runs(file))
  end)
end)

test("each key that takes the DONE away stops the check", function(file, done, id)
  for _, how in ipairs({ "TODO", "continue", "release", "end", "new plan" }) do
    N.clear()
    vim.fn.delete(N.folder .. "/" .. pid_of(file))
    begin_plan(file, done, id, hang(file))
    runs_on(file)
    N.to(id("a"))
    if how == "TODO" then
      N.set(id("a"), "TODO")
    elseif how == "continue" then
      N.play(id("a"), { { hold = true } })
      N.act("agent_continue")
      T.eq(true, is_alive(pid_of(file)))
      N.yes()
      N.holds()
    elseif how == "release" then
      has(refusal(id("a"), "agent_stop"), "the agent of this heading does not run. Its check runs, and ,vk in this file stops it")
      N.act("agent_release")
      N.shows(id("a"), "◆ its check was stopped, because you took the heading back: mp runs it")
    elseif how == "end" then
      N.act("agent_plan_end")
    else
      N.open("org/new.org", made.text({ { title = "New", id = "new", depends = "user" } }))
      ask("new")
      N.yes()
    end
    is_gone(pid_of(file))
    wait(100)
    lacks(N.get(file), "The check tests")
    T.eq(false, N.lua("return require('straps-org.run').is_running(...)", N.folder .. "/" .. file))
  end
end)

test("TODO and DONE go past a check that has not run, by key and with two saves, and not with one", function(file, done, id)
  local function held()
    N.clear()
    N.play(id("a"), { { calls = { changes(file, "echo ran", "echo now") } }, done(id("a"))[1], {} })
    decide(file, "exit 0")
    N.open(file, plan_text(file, id))
    N.play(id("b"), { { hold = true } })
    arm()
    N.shows(id("a"), "◆ " .. HELD .. "the check changed since your yes: mp runs it")
  end
  N.lua("vim.o.columns = 300")
  held()
  N.lua("vim.o.columns = 150")
  N.saw("To go on without it, set the heading to TODO and then to DONE, and save after each word that you type")
  N.set(id("a"), "TODO")
  N.set(id("a"), "DONE")
  N.started(id("b"))
  held()
  N.type("* DONE One", "* TODO One")
  wait(100)
  N.type("* TODO One", "* DONE One")
  N.started(id("b"))
  held()
  N.lua("vim.api.nvim_buf_set_lines(0, 1, 2, false, { '* TODO One' })")
  T.eq("* TODO One", N.child.lines()[2])
  N.lua("vim.api.nvim_buf_set_lines(0, 1, 2, false, { '* DONE One' }) vim.cmd('silent write')")
  N.shows(id("a"), "◆ " .. HELD .. "the check changed since your yes: mp runs it")
  not_started(id("b"))
  T.eq(0, runs(file))
end)

test("after mr, a failed check says that mp starts the step again, and mc refuses", function(file, done, id)
  begin_plan(file, done, id, "exit 1")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  has(ask(id("a")), "One  its check failed, yes does not start it again")
  N.yes()
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.to(id("a"))
  N.act("agent_release")
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  has(refusal(id("a"), "agent_continue"), "this heading has no agent. Give it to one")
  has(ask(id("a")), "1 One  starts now")
  decide(file, "exit 0")
  N.play(id("a"), done(id("a")))
  N.yes()
  N.started(id("b"))
end)

test("a failed check goes back to the failed state of the options, or to the last open state", function(file, done, id)
  local top = "#+TODO: TODO NEXT BROKEN | DONE FAILED\n#+PROPERTY: BUDGET 1000"
  with_end(function() N.lua("require('straps-org.config').options().agents.states.failed = ''") end, function()
    for _, each in ipairs({ { "BROKEN", "BROKEN" }, { "FAILED", "NEXT" }, { "", "NEXT" } }) do
      N.clear()
      N.lua("require('straps-org.config').options().agents.states.failed = ...", each[1])
      decide(file, "exit 1")
      N.open(file, (plan_text(file, id, { top = top }):gsub("%* TODO One", "* NEXT One")))
      N.play(id("a"), done(id("a")))
      arm()
      N.shows(id("a"), "◆ its check failed: mc tries again")
      has(N.get(file), "* " .. each[2] .. " One")
    end
  end)
end)

test("a result that cannot be written waits for the file, and the plan does not go on", function(file, done, id)
  local path = N.folder .. "/" .. file
  begin_plan(file, done, id, "chmod 444 " .. vim.fs.basename(file) .. "; exit 1")
  reads(id("a"), "◆ its check failed. Repair the file first: ")
  N.saw("failed with exit code 1, and this cannot be written: ")
  has(refusal(id("a")), "its check failed. Repair the file first: ")
  has(refusal(id("a"), "agent_continue"), "its check failed. Repair the file first: ")
  N.lua("_G.usual_apply, _G.tries = edit.apply, 0 edit.apply = function(...) tries = tries + 1 return usual_apply(...) end")
  wait()
  T.eq(0, N.lua("edit.apply = usual_apply return tries"))
  T.eq({}, vim.tbl_filter(function(each) return each:find("cannot be written", 1, true) ~= nil end, N.notices()))
  has(N.get(file), "* DONE One")
  not_started(id("b"))
  vim.uv.fs_chmod(path, 420)
  N.shows(id("a"), "◆ its check failed: mc tries again")
  has(N.get(file), "* TODO One")
  T.eq(1, select(2, N.get(file):gsub("The check tests failed", "")))
end)

test("a result that waits does not overwrite the state that you set meanwhile", function(file, done, id)
  begin_plan(file, done, id, "chmod 444 " .. vim.fs.basename(file) .. "; exit 1")
  reads(id("a"), "Repair the file first")
  vim.uv.fs_chmod(N.folder .. "/" .. file, 420)
  N.lua("vim.bo.readonly = false")
  N.set(id("a"), "CANCELLED")
  N.shows(id("a"), "◆ dropped: mp shows the rest")
  wait(100)
  has(N.get(file), "* CANCELLED One")
end)

test("a pass counts when its note cannot be written, and one message says so", function(file, done, id)
  begin_plan(file, done, id, "chmod 444 " .. vim.fs.basename(file))
  N.saw('the check of "One" passed. Its note is missing: ')
  wait()
  T.eq({}, vim.tbl_filter(function(each) return each:find("Its note is missing", 1, true) ~= nil end, N.notices()))
  vim.uv.fs_chmod(N.folder .. "/" .. file, 420)
  N.lua("vim.cmd('silent! write!')")
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("a result is written while you type", function(file, done, id)
  begin_plan(file, done, id, gate(file, "exit 1"))
  reads(id("a"), "its check runs ")
  N.child.keys("Go")
  T.eq("i", N.lua("return vim.api.nvim_get_mode().mode"))
  open_gate(file)
  N.shows(id("a"), "◆ its check failed: mc tries again")
  has(N.child.text(), "* TODO One")
  T.eq("i", N.lua("return vim.api.nvim_get_mode().mode"))
  N.child.keys("<Esc>u")
  N.lua("vim.cmd('silent write')")
end)

test("a result that arrives inside a mapping that locks the text is written afterwards", function(file, done, id)
  N.lua([[
    _G.is_locked, _G.is_released = false, false
    _G.locked = function()
      is_locked = true
      vim.wait(10000, function() return is_released end, 5)
      return ""
    end
    vim.keymap.set("n", "Q", "v:lua.locked()", { expr = true })
  ]])
  begin_plan(file, done, id, gate(file, "exit 1"))
  reads(id("a"), "its check runs ")
  vim.rpcrequest(N.child.channel, "nvim_input", "Q")
  T.eq(true, vim.wait(8000, function() return N.child.lua("return is_locked") end, 10))
  open_gate(file)
  T.eq(true, vim.wait(8000, function()
    return N.child.lua("return shown_at(...)", id("a")) == "its check failed, this is being saved"
  end, 50))
  has(refusal(id("a")), "its check failed, this is being saved")
  N.child.lua("is_released = true")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  has(N.child.text(), "* TODO One")
  T.eq({}, vim.tbl_filter(function(each) return each:find("cannot be written", 1, true) ~= nil end, N.notices()))
end)

test("a DONE that you type while a check of another step runs is yours", function(file, done, id)
  decide(file, ("echo $$ > ../%s; while [ ! -e ../%s.go ]; do sleep 0.05; done"):format(pid_of(file), key_of(file)))
  N.open(file, plan_text(file, id, { second = with("tests"), third = {} }))
  N.play(id("a"), done(id("a")))
  N.play(id("c"), { { hold = true } })
  arm()
  runs_on(file)
  N.lua("local row = vim.fn.search('^* TODO Two') vim.api.nvim_buf_set_lines(0, row - 1, row, false, { '* DONE Two' })")
  N.put(key_of(file) .. ".go", "")
  N.wait("return not require('straps-org.run').is_running(...)", N.folder .. "/" .. file)
  wait()
  N.lua("vim.cmd('silent write')")
  wait()
  lacks(ask(id("b")), LINE)
end)

test("a check needs no buffer of the file", function(file, done, id)
  ready(file, done, id, "echo of $PPID; exit 1")
  arm()
  N.lua("vim.cmd('silent! enew | bwipeout! ' .. vim.fn.bufnr(...))", N.folder .. "/" .. file)
  N.shows(id("a"), "◆ its check failed: mc tries again")
  has(N.get(file), "* TODO One")
  N.open(file)
  T.eq(true, output():find("of %d+") ~= nil)
end)

test("a pause for a changed check writes nothing, however long it lasts", function(file, done, id)
  N.play(id("a"), { { calls = { changes(file, "echo ran", "echo now") } }, done(id("a"))[1], {} })
  decide(file, "exit 0")
  N.open(file, plan_text(file, id))
  arm()
  N.shows(id("a"), "◆ " .. HELD .. "the check changed since your yes: mp runs it")
  local before = N.get(file)
  N.lua("for _ = 1, 20 do plan.look() vim.wait(20) end")
  T.eq(before, N.get(file))
end)

test("after mx during a check, mp refuses until mr, and then shows the line", function(file, done, id)
  begin_plan(file, done, id, hang(file))
  runs_on(file)
  N.act("agent_plan_end")
  is_gone(pid_of(file))
  has(refusal(id("a")), "it is done and still has an agent, and no passed check is known. ,mr takes it back and keeps this DONE. "
    .. "To try again, set it to TODO as well")
  N.to(id("a"))
  N.act("agent_release")
  N.wait("return agents.of(...) == nil", id("a"))
  has(ask(id("a")), "One  done. " .. LINE)
  N.yes()
  N.started(id("b"))
end)

test("ma says that CHECK counts only in a plan, and names mp only if it starts this heading alone", function(file, _, id)
  local function shown(at)
    N.to(id(at))
    N.act("agent_assign")
    local out = N.question()
    N.key("n")
    return out
  end
  N.open(file, plan_text(file, id))
  has(shown("a"), "CHECK counts only in a plan\n")
  lacks(shown("b"), "CHECK counts")
  N.open(file, made.text({ "#+PROPERTY: BUDGET 1000", { title = "One", id = id("a"), more = with("tests") }, "* Checks",
    block("tests", "exit 0") }))
  has(shown("a"), "CHECK counts only in a plan. ,mp starts this heading as one")
  N.open(file, made.text({ "#+PROPERTY: BUDGET 1000", { title = "Zero", id = id("z"), more = with("tests") },
    { stars = "**", title = "One", id = id("a") }, { stars = "**", title = "Two", id = id("b"), depends = "previous" },
    block("tests", "exit 0") }))
  has(shown("z"), "CHECK counts only in a plan\n")
end)


for _, how in ipairs({ "qall!", "sigkill" }) do
  test("after " .. how .. " during a check, the next Neovim accepts no DONE without a line", function(file, done, id)
    local other = begin({ folder = N.folder })
    decide(file, hang(file))
    other.open(file, plan_text(file, id))
    other.play(id("a"), done(id("a")))
    arm(other)
    N.wait("local name = ... return vim.fn.getfsize(name) > 0", N.folder .. "/" .. pid_of(file))
    local folders = vim.fn.glob(N.folder .. "/tmp/straps-org-*", true, true)
    T.eq(1, #folders)
    local folder = folders[1]
    if how == "qall!" then
      pcall(other.child.lua, "vim.cmd('qall!')")
      is_gone(pid_of(file))
      T.eq(true, vim.wait(4000, function() return vim.uv.fs_stat(folder) == nil end, 10))
    else
      pcall(other.child.lua, "vim.uv.kill(vim.fn.getpid(), 'sigkill')")
      local pid = vim.fn.readfile(N.folder .. "/" .. pid_of(file))[1]
      vim.uv.kill(-tonumber(vim.trim(vim.fn.system({ "ps", "-o", "pgid=", "-p", pid }))), "sigkill")
      vim.fs.rm(folder, { recursive = true, force = true })
    end
    has(N.get(file), "* DONE One")
    lacks(N.get(file), "The check tests")
    decide(file, "exit 0")
    N.open(file)
    N.play(id("b"), { { hold = true } })
    has(refusal(id("a")), "no passed check is known. ,mr takes it back")
    N.to(id("a"))
    N.act("agent_release")
    for _ = 1, 2 do
      wait(100)
      if N.lua("return vim.fn.mode()") ~= "n" then N.child.keys("<CR>") end
    end
    has(N.question(), "No passed check is known. The heading keeps DONE")
    N.key("y")
    has(ask(id("a")), "One  done. " .. LINE)
    N.yes()
    N.started(id("b"))
    T.eq(1, runs(file))
  end)
end

test("the end of the output has at most 200 lines and 10,000 bytes, and characters that are not readable are replaced", function()
  local function last(stdout, stderr)
    return unpack(N.lua([[
      local stdout, stderr = ...
      return { require("straps-org.check").end_of_output({ stdout = stdout, stderr = stderr }) }
    ]], stdout, stderr or ""))
  end
  T.eq({ { "a", "b" }, false }, { last("a\nb\n") })
  T.eq({ { "a", "wrong" }, false }, { last("a", "wrong\n") })
  local many = {}
  for number = 1, 300 do many[number] = "line " .. number end
  local lines, was_cut = last(table.concat(many, "\n") .. "\n")
  T.eq({ 200, "line 101", "line 300", true }, { #lines, lines[1], lines[200], was_cut })
  lines, was_cut = last(("x"):rep(9000) .. "\n" .. ("y"):rep(5000))
  T.eq({ 1, 5000, true }, { #lines, #lines[1], was_cut })
  lines, was_cut = last("ä" .. ("ö"):rep(30000))
  T.eq({ 1, 10000, true, true }, { #lines, #lines[1], lines[1]:find("^ö") ~= nil, was_cut })
  lines, was_cut = last("ä" .. ("ö"):rep(5200) .. "x")
  T.eq({ 1, 9999, "ö", true }, { #lines, #lines[1], lines[1]:sub(1, 2), was_cut })
  T.eq({ { "red \239\191\189 \239\191\189" }, false }, { last("\27[31mred\27[0m \255 \0") })
end)

test("the question of mc says when the output is cut or empty", function(file, done, id)
  for number, each in ipairs({ { "seq 1 300; exit 1", "This is the end of its output:\n101\n" }, { "exit 1", "It printed nothing." } }) do
    N.clear()
    begin_plan(file, done, id, each[1])
    N.shows(id("a"), "◆ its check failed: mc tries again")
    N.to(id("a"))
    N.act("agent_continue")
    has(N.question(), each[2])
    lacks(N.question(), "After you set this heading")
    if number == 1 then lacks(N.question(), "\n100\n") end
    N.key("n")
  end
end)


test("one question reads the source blocks of the file once", function(file, done, id)
  N.open(file, plan_text(file, id, { second = with("tests"), third = { ":CHECK: tests" } }))
  N.lua([[
    local check = require("straps-org.check")
    _G.usual_blocks, _G.times = check.blocks, 0
    check.blocks = function(...) times = times + 1 return usual_blocks(...) end
  ]])
  ask(id("a"))
  T.eq(1, N.lua("return times"))
  N.key("n")
  N.lua("require('straps-org.check').blocks = usual_blocks")
end)


test("a later step that somebody else set to DONE before its turn has the line, and yours has not", function(file, done, id)
  for number, by_agent in ipairs({ true, false }) do
    N.clear()
    N.open(file, plan_text(file, id, { second = with("tests"), third = {} }))
    local held = done(id("a"))
    held[1].hold = true
    N.play(id("a"), held)
    N.play(id("c"), { { hold = true } })
    decide(file, "exit 0")
    arm()
    N.holds()
    if by_agent then
      N.lua("other_session(...)", { change(file, "Two", "TODO", "DONE") })
      N.lua("vim.cmd('silent write')")
    else
      N.set(id("b"), "DONE")
    end
    wait()
    N.act("agent_plan")
    N.ready()
    T.eq({ number, by_agent }, { number, N.question():find("Two    done. " .. LINE, 1, true) ~= nil })
    N.yes()
    N.lua("let_go()")
    N.started(id("c"))
    T.eq(number, runs(file))
  end
end)

test("the check of the last step waits, says so, and the plan then finishes", function(file, done, id)
  N.lua("plan.TELL = 300")
  with_end(function() N.lua("plan.TELL = 60000") end, function()
    decide(file, "exit 0")
    local step = { title = "One", id = id("a"), more = with("tests") }
    N.open(file, made.text({ step, block("tests", script_of(file)), block("long", hang(file)) }))
    N.lua("vim.fn.search('^#+NAME: long') vim.cmd('normal! j') act('run_block')")
    N.yes()
    runs_on(file)
    N.play(id("a"), done(id("a")))
    N.to(id("a"))
    arm()
    N.shows(id("a"), "its check waits: a block of this file runs")
    N.saw(('The check of "One" in %s waits: a block of this file runs'):format(vim.fs.basename(file)))
    N.act("run_stop")
    N.over()
    T.eq(1, runs(file))
  end)
end)

test("a check runs and its failure is written while you type in another file", function(file, done, id)
  N.put("org/other.org", "* Other")
  ready(file, done, id, "exit 1")
  arm()
  N.lua("vim.cmd('silent edit ' .. ...)", N.folder .. "/org/other.org")
  N.child.keys("Go")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  T.eq("i", N.lua("return vim.fn.mode()"))
  has(N.get(file), "* TODO One")
  N.child.keys("<Esc>")
  N.lua("vim.cmd('silent write')")
end)

test("the agent gets the block only once if it stands below the step", function(file, done, id)
  decide(file, "exit 0")
  N.open(file, made.text({ { title = "One", id = id("a"), more = with("tests"), text = { block("tests", script_of(file)) } } }))
  N.play(id("a"), done(id("a")))
  arm()
  N.over()
  T.eq(1, select(2, N.lua("return requests[1].text"):gsub("#%+begin_src", "")))
  T.eq(1, runs(file))
end)

local function output()
  N.act("run_output")
  return N.lua([[
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      local is_output = vim.api.nvim_buf_get_name(buf):find("[Org output", 1, true) ~= nil
      if is_output then return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n") end
    end
  ]])
end

test("a check that was killed leaves no remark at the output of the one before", function(file, done, id)
  begin_plan(file, done, id, "echo fine; exit 1")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  local before = output()
  has(before, "fine")
  decide(file, hang(file))
  N.play(id("a"), done(id("a")))
  N.to(id("a"))
  N.act("agent_continue")
  N.yes()
  runs_on(file)
  N.set(id("a"), "TODO")
  is_gone(pid_of(file))
  wait(100)
  T.eq(before, output())
end)

test("a failed run of a child session does not hold the check", function(file, done, id)
  local go_on = passed(file, done, id)
  N.lua([[
    _G.kid = child_of(..., "help")
    replies[kid] = { { fail = true } }
    loop.start(kid)
  ]], session_of(id("a")))
  ran(file, 2)
  go_on()
  N.started(id("b"))
end)

test("a check starts only when no state changed for the time of PAUSE", function(file, done, id)
  local usual_pause = N.lua("local usual = plan.PAUSE plan.PAUSE = 1500 return usual")
  with_end(function() N.lua("plan.PAUSE = ...", usual_pause) end, function()
    begin_plan(file, done, id)
    N.shows(id("a"), "its check waits")
    wait(300)
    T.eq(0, runs(file))
    ran(file, 1)
  end)
  N.started(id("b"))
end)

test("a failed check does not change a state that you typed and did not save", function(file, done, id)
  begin_plan(file, done, id, gate(file, "exit 1"))
  reads(id("a"), "its check runs ")
  N.lua("local row = vim.fn.search('^* DONE One') vim.api.nvim_buf_set_lines(0, row - 1, row, false, { '* WAITING One' })")
  open_gate(file)
  N.wait("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false)):find('The check tests failed', 1, true) ~= nil")
  has(N.child.text(), "* WAITING One")
  N.lua("vim.cmd('silent write')")
end)

test("a check that is due while a mapping locks the text starts afterwards", function(file, done, id)
  local usual_pause = N.lua("local usual = plan.PAUSE plan.PAUSE = 1500 return usual")
  with_end(function()
    N.child.lua("is_released = true")
    N.lua("plan.PAUSE = ...", usual_pause)
  end, function()
    begin_plan(file, done, id)
    N.shows(id("a"), "its check waits")
    N.lua([[
      _G.is_released = false
      _G.locked = function()
        vim.wait(10000, function() return is_released end, 5)
        return ""
      end
      vim.keymap.set("n", "Q", "v:lua.locked()", { expr = true })
    ]])
    vim.rpcrequest(N.child.channel, "nvim_input", "Q")
    vim.wait(2200)
    T.eq({ "its check waits", 0 }, { N.child.lua("return shown_at(...)", id("a")), runs(file) })
  end)
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("the pause names how the run of the agent ended", function(file, done, id)
  local function held_back(why)
    N.shows(id("a"), "◆ " .. HELD .. why .. ": mp runs it")
    T.eq(0, runs(file))
    has(ask(id("a")), "done, its check has not run")
    N.key("n")
  end
  decide(file, "exit 0")
  N.open(file, (plan_text(file, id):gsub(":BUDGET: 1000", ":BUDGET: 50", 1)))
  N.play(id("a"), { done(id("a"))[1], { calls = { { "org_read" } } }, {} })
  arm()
  held_back("the run of the agent used up its budget")
  N.clear()
  ready(file, done, id, nil, { replies = { done(id("a"))[1], { hold = true } } })
  arm()
  N.holds()
  N.to(id("a"))
  N.act("agent_stop")
  held_back("the run of the agent was stopped")
end)

test("a DONE of the plugin does not start the check", function(file, _, id)
  local other = begin({ states = { done = "DONE" } })
  other.open(file, plan_text(file, id))
  other.play(id("a"), { {} })
  arm(other)
  other.shows(id("a"), "◆ " .. HELD .. "the plugin set DONE: mp runs it")
  T.eq(0, vim.fn.filereadable(other.folder .. "/" .. key_of(file) .. ".runs"))
end)

test("CHECK added at a heading that was DONE at the yes holds the next step", function(file, done, id)
  local text = plan_text(file, id, { third = {} }):gsub(":CHECK: tests\n", "")
  N.open(file, (text:gsub("%* TODO Two", "* DONE Two")))
  local held = done(id("a"))
  held[1].hold = true
  N.play(id("a"), held)
  N.play(id("c"), { { hold = true } })
  arm()
  N.holds()
  N.type(":ID: " .. id("b"), ":ID: " .. id("b") .. "\n:CHECK: tests")
  N.lua("let_go()")
  N.shows(id("b"), "◆ no passed check is known: mp shows the rest")
  N.saw('The plan stopped: "Two" in ' .. vim.fs.basename(file) .. " has CHECK, and no passed check is known. Go there: ,mp shows the rest")
  not_started(id("c"))
  has(ask(id("b")), "Two    done. " .. LINE)
  N.yes()
  N.started(id("c"))
end)

test("a new session gets the check that the last yes showed", function(file, done, id)
  ready(file, done, id)
  local held = done(id("a"))
  held[1].hold = true
  N.play(id("a"), held)
  arm()
  N.holds()
  N.type(". ../" .. key_of(file) .. ".sh", "exit 1")
  ask(id("a"))
  N.yes()
  N.lua("let_go()")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.lua("vim.cmd('bwipeout! ' .. ...)", session_of(id("a")))
  N.to(id("a"))
  N.act("agent_continue")
  has(N.question(), "echo ran >> ../" .. key_of(file) .. ".runs\nexit 1\n#+end_src")
  N.key("n")
end)

test("your yes to a DONE of somebody else does not count for the next one", function(file, done, id)
  ready(file, done, id, "exit 1", { replies = { {} } })
  arm()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  local function other_done()
    N.lua("other_session(...)", { change(file, "One", "TODO", "DONE") })
    N.lua("vim.cmd('silent write')")
    reads(id("a"), "because somebody else set DONE: mp runs it")
  end
  other_done()
  ask(id("a"))
  N.yes()
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  other_done()
  wait()
  T.eq(1, runs(file))
end)

test("your DONE during a run stays a fact when the step gets a CHECK afterwards", function(file, done, id)
  N.open(file, (plan_text(file, id):gsub(":CHECK: tests\n", "")))
  N.play(id("a"), { { hold = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.holds()
  N.set(id("a"), "DONE")
  local go_on = hold_end()
  N.lua("let_go()")
  N.wait("return #plan.status().finished == 1 and not plan.status().leaving")
  N.type(":ID: " .. id("a"), ":ID: " .. id("a") .. "\n:CHECK: tests")
  go_on()
  N.started(id("b"))
end)

test("CHECK added at a step that the plan has gone past changes nothing", function(file, done, id)
  N.open(file, (plan_text(file, id, { third = {} }):gsub(":CHECK: tests\n", "")))
  N.play(id("a"), done(id("a")))
  local held = done(id("b"))
  held[1].hold = true
  N.play(id("b"), held)
  N.play(id("c"), { { hold = true } })
  arm()
  N.started(id("b"))
  N.holds()
  N.type(":ID: " .. id("a"), ":ID: " .. id("a") .. "\n:CHECK: tests")
  N.lua("let_go()")
  N.started(id("c"))
  lacks(ask(id("c")), LINE)
  N.key("n")
end)

test("a finished step that your yes makes a step again needs its check again", function(file, done, id)
  ready(file, done, id)
  local held = done(id("b"))
  held[1].hold = true
  N.play(id("b"), held)
  arm()
  N.started(id("b"))
  N.holds()
  lacks(ask(id("b")), LINE)
  N.key("n")
  N.set(id("a"), "TODO")
  has(ask(id("b")), "1 One")
  N.yes()
  N.lua("other_session(...)", { change(file, "One", "TODO", "DONE") })
  N.lua("vim.cmd('silent write')")
  has(ask(id("b")), "One  done. " .. LINE)
  N.key("n")
end)

test("a fact belongs to the state in which it was found", function()
  local function proof(state)
    return N.lua([[
      local held = { proofs = { x = { state = "DONE", what = "passed" } } }
      return require("straps-org.plan_question").proof(held, "x", { state = ... }) ~= nil
    ]], state)
  end
  T.eq({ true, false }, { proof("DONE"), proof("TODO") })
end)

test("yes while the check of a finished step is due does not start a step with user", function(file, done, id)
  begin_plan(file, done, id, nil, { depends = "previous user" })
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  message(id("a"), { { hold = true } })
  N.holds()
  N.shows(id("a"), "its check waits: the session of One is working")
  has(ask(id("a")), 'If it passes, the plan pauses before "Two" for another yes')
  N.yes()
  N.lua("let_go()")
  ran(file, 2)
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  not_started(id("b"))
end)

test("a waiting check that changes only in a character that the question shows as its code is asked about again", function(file, done, id)
  local out = N.folder .. "/" .. key_of(file) .. ".out"
  N.open(file, made.text({ "#+PROPERTY: BUDGET 1000", { title = "One", id = id("a"), more = with("tests") },
    { title = "Two", id = id("b"), depends = "previous" }, "* Checks", block("tests", "printf '%s\\n' 'a<200b>b' >> " .. out .. "\nsleep 60") }))
  N.play(id("a"), done(id("a")))
  N.play(id("b"), { { hold = true } })
  N.to(id("a"))
  arm()
  N.wait("return vim.fn.filereadable(...) == 1 and #vim.fn.readfile(...) == 1", out)
  has(ask(id("a")), "a<200b>b")
  N.lua("change_text(...)", { file = file, from = "a<200b>b", to = "a\226\128\139b" })
  N.yes()
  wait(300)
  has(N.question() or "no question", "The headings or a check changed since the question, so nothing was started yet")
  N.key("n")
  T.eq({ "a<200b>b" }, vim.fn.readfile(out))
end)

test("the check of a step at work that changes only in a character that the question shows as its code is asked about again", function(file, done, id)
  N.open(file, plan_text(file, id, { block = block("tests", ": 'a<200b>b'\n" .. script_of(file)) }))
  N.play(id("a"), { { hold = true } })
  N.to(id("a"))
  arm()
  N.holds()
  has(ask(id("a")), "a<200b>b")
  N.lua("change_text(...)", { file = file, from = "a<200b>b", to = "a\226\128\139b" })
  N.yes()
  wait(300)
  has(N.question() or "no question", "The headings or a check changed since the question, so nothing was started yet")
  N.key("n")
end)

test("the check of a step that changes only in a character that the question shows as its code is asked about again", function(file, done, id)
  N.open(file, plan_text(file, id, { block = block("tests", ": 'a<200b>b'\n" .. script_of(file)) }))
  N.play(id("a"), done(id("a")))
  has(ask(id("a")), "a<200b>b")
  N.lua("change_text(...)", { file = file, from = "a<200b>b", to = "a\226\128\139b" })
  N.yes()
  wait(300)
  has(N.question() or "no question", "The headings or a check changed since the question, so nothing was started yet")
  N.key("n")
  not_started(id("a"))
end)

test("mp refuses a check that cannot run any more, with the line to repair", function(file, done, id)
  decide(file, "exit 0")
  N.open(file, plan_text(file, id))
  N.play(id("a"), { { calls = { changes(file, "#+NAME: tests", "#+NAME: other") } }, done(id("a"))[1], {} })
  arm()
  reads(id("a"), "the check changed since your yes: repair line ")
  has(refusal(id("a")), 'no source block in this file has the name "tests"')
end)

test("a check that changes while the question is open is asked about again", function(file, _, id)
  local code = "#+NAME: data\n| 1 |\n" .. block("tests", script_of(file), ":var x=data")
  ready(file, nil, id, nil, { replies = { { hold = true } }, block = code })
  has(ask(id("a")), "x='1'")
  N.lua("change_text(...)", { file = file, from = "| 1 |", to = "| 2 |" })
  N.yes()
  has(N.question(), "The headings or a check changed since the question, so nothing was started yet")
  has(N.question(), "x='2'")
  N.key("n")
  not_started(id("a"))
end)

test("the end of a check that the plan has dropped does not count", function(file, done, id)
  N.lua("local check = require('straps-org.check') _G.usual_stop = check.stop check.stop = function() end")
  with_end(function() N.lua("require('straps-org.check').stop = usual_stop") end, function()
    begin_plan(file, done, id, gate(file, "exit 1"))
    reads(id("a"), "its check runs ")
    N.set(id("a"), "TODO")
  end)
  open_gate(file)
  N.wait("return not require('straps-org.run').is_running(...)", N.folder .. "/" .. file)
  wait(100)
  lacks(N.get(file), "The check tests")
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
end)

test("ma at the step of the plan says that the plan goes on, shows the check, and tells the agent", function(file, done, id)
  begin_plan(file, done, id, "echo wrong\nexit 3")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.to(id("a"))
  N.act("agent_release")
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  N.act("agent_assign")
  local shown = N.question()
  has(shown, "The plan goes on with this agent, and its check runs after DONE:")
  lacks(shown, "CHECK counts only in a plan")
  has(shown, "Agents of this plan can change files that the check runs")
  has(shown, "Check     tests (line ")
  has(shown, "\n echo ran >> ../" .. key_of(file) .. ".runs\n")
  has(shown, 'After you set this heading to DONE and your run has ended, the source block "tests" runs.')
  has(shown, REQUEST .. " The block then runs again.\nIt failed with exit code 3. This is its output:\nwrong")
  decide(file, "exit 0")
  N.play(id("a"), done(id("a")))
  N.yes()
  N.started(id("b"))
  T.eq(2, runs(file))
  has(N.lua("return requests[3].text"), 'the source block "tests" runs. DONE counts only if it ends with exit code 0')
end)

test("ma at the step of the plan says when the check changed, and the changed check does not run", function(file, done, id)
  begin_plan(file, done, id, "exit 3")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.to(id("a"))
  N.act("agent_release")
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  N.type("echo ran >> ../" .. key_of(file) .. ".runs", "echo changed")
  N.to(id("a"))
  N.act("agent_assign")
  has(N.question(), "The plan goes on with this agent, and its check changed since your last yes to ,mp. After DONE the plan pauses, "
    .. "and ,mp shows the check")
  lacks(N.question(), "its check runs after DONE:")
  N.play(id("a"), done(id("a")))
  N.yes()
  N.shows(id("a"), "◆ " .. AGAIN .. "the check changed since your yes: mp runs it")
  T.eq(1, runs(file))
  local texts = N.lua("return vim.iter(requests):map(function(each) return each.text end):totable()")
  has(texts[1], 'the source block "tests" runs. DONE counts')
  lacks(texts[#texts], 'the source block "tests" runs')
end)

local WHILE_IT_RUNS = {
  { "a line of the block", "echo ran", "echo now" },
  { "the name of the block", "#+NAME: tests", "#+NAME: other" },
  { "the name in CHECK", ":CHECK: tests", ":CHECK: other" },
  { "CHECK, which is removed", ":CHECK: tests\n", "" },
  { "a second block", "* Checks\n", "* Checks\n" .. block("tests", "exit 0") .. "\n" },
  { "the folder", "#+NAME: tests\n#+begin_src sh", "#+NAME: tests\n#+begin_src sh :dir ../other" },
}

for _, each in ipairs(WHILE_IT_RUNS) do
  local name, from, to = unpack(each)
  test("a check goes on to its end and counts when a change comes meanwhile: " .. name, function(file, done, id)
    begin_plan(file, done, id, "echo $$ > ../" .. pid_of(file) .. "; " .. gate(file, "exit 0"))
    runs_on(file)
    N.lua("change_text(...)", { file = file, from = from, to = to })
    wait(200)
    T.eq(true, is_alive(pid_of(file)))
    reads(id("a"), "its check runs ")
    N.put(key_of(file) .. ".go", "")
    N.started(id("b"))
    T.eq(1, runs(file))
    for _, notice in ipairs(N.notices()) do lacks(notice, "The plan stopped") end
  end)
end

test("a check that deletes and makes its own folder passes", function(file, done, id)
  N.lua("vim.fn.mkdir(folder .. '/work', 'p')")
  local code = "echo ran >> ../" .. key_of(file) .. ".runs\ncd ..\nrm -rf work\nsleep 0.4\nmkdir work"
  ready(file, done, id, nil, { block = block("tests", code, ":dir ../work") })
  arm()
  N.started(id("b"))
  T.eq(1, runs(file))
  T.eq(1, vim.fn.isdirectory(N.folder .. "/work"))
end)

test("a change during a check holds the next step with the same check, and the pass stays", function(file, done, id)
  ready(file, done, id, "echo $$ > ../" .. pid_of(file) .. "; " .. gate(file, "exit 0"), { second = with("tests") })
  arm()
  runs_on(file)
  N.lua("change_text(...)", { file = file, from = "echo ran", to = "echo now" })
  N.put(key_of(file) .. ".go", "")
  N.shows(id("b"), "◆ the check changed since your yes: mp shows the rest")
  N.saw('the check of "Two" in ' .. vim.fs.basename(file) .. " changed since your yes")
  has(N.get(file), "The check tests passed")
  not_started(id("b"))
  N.lua("change_text(...)", { file = file, from = "echo now", to = "echo ran" })
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("a check that fails after a change meanwhile counts as failed", function(file, done, id)
  begin_plan(file, done, id, "echo $$ > ../" .. pid_of(file) .. "; " .. gate(file, "exit 3"))
  runs_on(file)
  N.lua("change_text(...)", { file = file, from = "echo ran", to = "echo now" })
  N.put(key_of(file) .. ".go", "")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  has(N.get(file), "The check tests failed with exit code 3")
end)

test("a line of exactly 10,000 bytes at the end of the output is kept whole, and the check fails once", function(file, done, id)
  local function last(stdout)
    return N.lua("local lines, was_cut = require('straps-org.check').end_of_output({ stdout = ..., stderr = '' }) "
      .. "return { #lines, #lines[1], was_cut }", stdout)
  end
  T.eq({ 1, 9999, false }, last(("x"):rep(9999) .. "\n"))
  T.eq({ 1, 10000, false }, last(("x"):rep(10000) .. "\n"))
  T.eq({ 1, 10000, true }, last("first\n" .. ("x"):rep(10000) .. "\n"))
  T.eq({ 1, 10000, true }, last(("x"):rep(10001) .. "\n"))
  begin_plan(file, done, id, "head -c 10000 /dev/zero | tr '\\0' x; echo; exit 1")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  wait()
  T.eq(1, runs(file))
  T.eq(1, select(2, N.get(file):gsub("The check tests failed", "")))
end)

local FAULTS = {
  { "the report", "local check = require('straps-org.check') local usual = check.report check.report = function() error('on purpose') end "
    .. "_G.repair = function() check.report = usual end", "exit 1" },
  { "the end of the run", "local usual = os.date os.date = function(form, ...) if form == '%H:%M:%S' then error('on purpose') end "
    .. "return usual(form, ...) end _G.repair = function() os.date = usual end", "exit 0" },
  { "the note", "local edit = require('straps-org.edit') local usual = edit.apply edit.apply = function(request, ...) "
    .. "if request.bookkeeping and debug.traceback():find('write_end') then error('on purpose') end "
    .. "return usual(request, ...) end _G.repair = function() edit.apply = usual end", "exit 0" },
}

for _, each in ipairs(FAULTS) do
  test("an error while the plan takes the result ends the plan with a message, and the check does not run again: " .. each[1],
    function(file, done, id)
      N.lua(each[2])
      begin_plan(file, done, id, each[3])
      local ran_well, problem = pcall(function()
        N.over()
        N.saw("the plan ended, because of an error in straps-org: ")
        wait()
        T.eq(1, runs(file))
        not_started(id("b"))
        N.wait("return not require('straps-org.run').is_running(...)", N.folder .. "/" .. file)
      end)
      N.lua("repair()")
      if not ran_well then error(problem, 0) end
    end)
end

test("a check that waits for a free process says so at the heading, in one message and to ms", function(file, done, id)
  N.lua("local slots = require('straps.registry').subprocess_state() _G.before = slots.in_flight slots.in_flight = 1000 "
    .. "_G.usual_tell, plan.TELL = plan.TELL, 100")
  local ran_well, problem = pcall(function()
    begin_plan(file, done, id)
    N.shows(id("a"), "its check waits: no process is free, vk stops it")
    N.shows(id("b"), "next, the check of One waits")
    N.saw('The check of "One" in ' .. vim.fs.basename(file) .. " waits: no process is free")
    has(refusal(id("a"), "agent_stop"), "Its check waits, and ,vk in this file stops it")
    T.eq(0, runs(file))
    N.act("run_stop")
    N.shows(id("a"), "◆ its check was stopped: mc tries again")
  end)
  N.lua("require('straps.registry').subprocess_state().in_flight, plan.TELL = before, usual_tell")
  if not ran_well then error(problem, 0) end
end)

test("your DONE after a failed second check goes on, before a step with user too", function(file, done, id)
  for _, depends in ipairs({ "previous user", "previous" }) do
    N.clear()
    vim.fn.delete(N.folder .. "/" .. key_of(file) .. ".runs")
    local go_on = passed(file, done, id, fails_at(file, 2), { depends = depends })
    message(id("a"), { {} })
    N.shows(id("a"), "◆ its check failed: mp starts it again")
    go_on()
    wait(300)
    N.set(id("a"), "DONE")
    if depends == "previous" then
      N.started(id("b"))
    else
      N.shows(id("b"), "◆ waits for your yes: mp asks for it")
      T.eq(false, N.lua("return shown_at(...) or false", id("a")))
    end
    T.eq(2, runs(file))
  end
end)

test("TODO and DONE at a finished step go on, however long you take between them", function(file, done, id)
  local go_on = passed(file, done, id)
  message(id("a"), { { fail = true } })
  N.shows(id("a"), "◆ " .. AGAIN .. "the run of the agent failed: mp runs it")
  go_on()
  N.set(id("a"), "TODO")
  N.shows(id("a"), "◆ opened again: mp shows the rest")
  wait(300)
  N.set(id("a"), "DONE")
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("in a plan without CHECK, TODO and later DONE at a finished step pause as before", function(file, done, id)
  N.open(file, (plan_text(file, id, { depends = "previous user" }):gsub(":CHECK: tests\n", "")))
  N.play(id("a"), done(id("a")))
  arm()
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  N.set(id("a"), "TODO")
  N.shows(id("a"), "◆ opened again: mp shows the rest")
  wait(300)
  N.set(id("a"), "DONE")
  wait(300)
  N.shows(id("a"), "◆ opened again: mp shows the rest")
end)

test("mr stops a check that your yes started, and a yes after mr runs it", function(file, done, id)
  begin_plan(file, done, id, hang(file))
  runs_on(file)
  ask(id("a"))
  vim.fn.delete(N.folder .. "/" .. pid_of(file))
  N.yes()
  runs_on(file)
  N.to(id("a"))
  N.act("agent_release")
  N.shows(id("a"), "◆ its check was stopped, because you took the heading back: mp runs it")
  is_gone(pid_of(file))
  not_started(id("b"))
  wait(300)
  reads(id("a"), "◆ its check was stopped, because you took the heading back: mp runs it")
  decide(file, "exit 0")
  has(ask(id("a")), "done, its check was stopped")
  N.yes()
  N.started(id("b"))
end)

test("mr also stops a check that waits after your yes", function(file, done, id)
  begin_plan(file, done, id, hang(file))
  runs_on(file)
  ask(id("a"))
  N.lua("local check = require('straps-org.check') _G.usual_blocked, check.is_blocked = check.is_blocked, function() return true end")
  with_end(function() N.lua("require('straps-org.check').is_blocked = usual_blocked") end, function()
    N.yes()
    N.shows(id("a"), "its check waits: a block of this file runs")
    N.to(id("a"))
    N.act("agent_release")
    N.shows(id("a"), "◆ its check was stopped, because you took the heading back: mp runs it")
    vim.fn.delete(N.folder .. "/" .. pid_of(file))
  end)
  wait(400)
  reads(id("a"), "◆ its check was stopped, because you took the heading back: mp runs it")
  T.eq(0, vim.fn.filereadable(N.folder .. "/" .. pid_of(file)))
end)

test("lines in a refusal and in the question are those of the file while headings have no ID", function(file)
  decide(file, "exit 0")
  local text = "#+PROPERTY: BUDGET 1000\n* TODO One\n:PROPERTIES:\n:CHECK: tests\n:END:\n"
    .. "* TODO Two\n:PROPERTIES:\n:DEPENDS: previous\n:END:\n* TODO Three\n* Checks\n"
  local function line_of(wanted)
    for number, line in ipairs(vim.fn.readfile(N.folder .. "/" .. file)) do if line:find(wanted, 1, true) == 1 then return number end end
  end
  local function told()
    N.notices()
    N.told = {}
    N.child.at(2)
    N.act("agent_plan")
    local out = N.question() or table.concat(N.notices(), "\n")
    if N.question() then N.key("n") end
    return out
  end
  N.open(file, text .. block("tests", ""))
  has(told(), ("line %d, \"One\": the check \"tests\": it is empty"):format(line_of("#+begin_src")))
  N.open(file, text .. block("tests", "exit 0") .. "\n" .. block("tests", "exit 1"))
  has(told(), 'line 4, "One": the source blocks at lines 13 and 17 have the name "tests"')
  N.open(file, text .. block("tests", "exit 0"))
  has(told(), "Check     tests (line " .. line_of("#+begin_src") .. ")")
  N.open(file, (text:gsub("%* TODO Three", ":CHECK: tests\n* TODO Three")) .. block("tests", "exit 0"))
  has(told(), "CHECK at line 10 does not count")
end)

test("no warning about the folder comes when :dir leads to the directory of the agent, and :dir is not advised twice", function(file, _, id)
  N.lua("vim.uv.fs_symlink(folder, folder .. '/other/link')")
  N.open(file, plan_text(file, id, { block = block("tests", "exit 0", ":dir ../other/link") }))
  lacks(ask(id("a")), "the check runs in")
  N.key("n")
  N.open(file, plan_text(file, id, { block = block("tests", "exit 0", ":dir ../other") }))
  has(ask(id("a")), "and the check runs in " .. N.folder .. "/other\n")
  lacks(N.question(), "Add :dir")
  N.key("n")
end)

test("the question says that CHECK is gone and that the plan pauses after this DONE", function(file, done, id)
  local GONE = "CHECK is gone, so the plan pauses after its DONE"
  ready(file, done, id, nil, { second = with("tests"), third = {} })
  local held = done(id("a"))
  held[1].hold = true
  N.play(id("a"), held)
  arm()
  N.holds()
  lacks(ask(id("a")), "CHECK is gone")
  N.key("n")
  N.type(":CHECK: tests")
  N.to(id("a"))
  has(ask(id("a")), "at work, goes on. " .. GONE)
  N.key("n")
  N.type(":CHECK: tests")
  has(ask(id("a")), "1 Two    " .. GONE)
  N.yes()
  N.lua("let_go()")
  N.shows(id("a"), "◆ no passed check is known: mp shows the rest")
end)

test("the question warns about properties that stand where they do not count", function(file, _, id)
  local function shown(first, code)
    local second = "\n* TODO Two\n:PROPERTIES:\n:ID: " .. id("b") .. "\n:DEPENDS: previous\n:END:\n"
    N.open(file, "#+PROPERTY: BUDGET 1000\n" .. first .. second .. (code or ""))
    local out = ask(id("b"))
    N.key("n")
    return out
  end
  local WHERE = " does not count. It counts only in the drawer directly below the heading"
  has(shown("* TODO One :CHECK: tests"), "CHECK at line 2" .. WHERE)
  has(shown("* TODO One\n:CHECK: tests"), "CHECK at line 3" .. WHERE)
  has(shown("* TODO One\nSome text.\n:PROPERTIES:\n:CHECK: tests\n:TOOLS: read\n:END:"), "CHECK at line 5" .. WHERE)
  has(shown("* TODO One\nSome text.\n:PROPERTIES:\n:CHECK: tests\n:TOOLS: read\n:END:"), "TOOLS at line 6" .. WHERE)
  has(shown("* TODO One\n:BUDGET: 50"), "BUDGET at line 3" .. WHERE)
  has(shown("* TODO One\n:DEPENDS: user"), "DEPENDS at line 3" .. WHERE)
  lacks(shown("* TODO One\n:PROPERTIES:\n:TOOLS: read\n:END:\n#+begin_example\n:CHECK: tests\n#+end_example\nA :CHECK: in the text"), WHERE)
  N.open(file, "* TODO One\n:PROPERTIES:\n:ID: " .. id("a") .. "\n:END:\n:CHECK: tests")
  has(refusal(id("a")), "no heading here has DEPENDS or CHECK. CHECK at line 5" .. WHERE)
  N.open(file, "* TODO One\n:PROPERTIES:\n:ID: " .. id("a") .. "\n:CHECK: tests\n:END:\n:BUDGET: 50\n" .. block("tests", "exit 0"))
  has(refusal(id("a")), "it has no BUDGET. BUDGET at line 6" .. WHERE)
end)

test("the last message counts the checks that passed", function(file, done, id)
  ready(file, done, id, nil, { second = with("tests") })
  N.play(id("b"), done(id("b")))
  arm()
  N.over()
  N.saw("The plan is finished: 2 steps, 2 checks passed, ")
  N.clear()
  ready(file, done, id, "exit 1", { second = with("tests") })
  N.play(id("b"), done(id("b")))
  arm()
  N.shows(id("a"), "◆ its check failed: mc tries again")
  decide(file, "exit 0")
  N.set(id("a"), "DONE")
  N.over()
  N.saw("The plan is finished: 2 steps, 1 of 2 checks passed, ")
  N.clear()
  vim.fn.delete(N.folder .. "/" .. key_of(file) .. ".runs")
  local go_on = passed(file, done, id)
  message(id("a"), { { fail = true } })
  N.shows(id("a"), "◆ " .. AGAIN .. "the run of the agent failed: mp runs it")
  N.set(id("a"), "TODO")
  N.play(id("b"), done(id("b")))
  N.set(id("a"), "DONE")
  go_on()
  N.over()
  N.saw("The plan is finished: 2 steps, 0 of 1 check passed, ")
  N.clear()
  N.open(file, (plan_text(file, id):gsub(":CHECK: tests\n", "")))
  N.play(id("a"), done(id("a")))
  N.play(id("b"), done(id("b")))
  arm()
  N.over()
  local told = table.concat(N.notices(), "\n")
  has(told, "The plan is finished: 2 steps, ")
  lacks(told, "passed")
end)

test("a check waits for a reopened session whose earlier runs have ended", function(file, done, id)
  local go_on = passed(file, done, id)
  N.lua([[
    local session = ...
    local path = sessions.path(session)
    vim.api.nvim_buf_call(session, function() vim.cmd("silent! write") end)
    vim.api.nvim_buf_delete(session, { force = true })
    require("straps.ui").resume_session(path, "split")
    _G.again = vim.api.nvim_get_current_buf()
    vim.cmd("wincmd p")
    pcall(sessions.run, again, "once more")
  ]], session_of(id("a")))
  N.ready()
  wait()
  N.play(id("a"), { {} })
  N.key("w")
  N.lua("sessions.run(again, 'once more')")
  ran(file, 2)
  wait(300)
  N.play(id("a"), { { hold = true }, {} })
  N.lua("replies[again] = { { hold = true }, {} } sessions.run(again, 'once more') vim.cmd('silent! only')")
  N.holds()
  wait(400)
  T.eq(2, runs(file))
  N.shows(id("a"), "its check waits: the session of One is working")
  N.lua("let_go()")
  go_on()
  N.started(id("b"))
  T.eq(3, runs(file))
end)

test("the usual messages of a check fit in 80 columns with the default prefix and keep the reason and the key", function(file, done, id)
  local function told(columns, code, options)
    N.clear()
    decide(file, code)
    N.open(file, (plan_text(file, id):gsub("One", options and options.title or "Fix the parser")))
    local replies = done(id("a"))
    if options and options.change then table.insert(replies, 1, { calls = { changes(file, "echo ran", "echo now") } }) end
    N.play(id("a"), replies)
    N.lua("vim.o.columns, require('straps-org.config').options().prefix = ...", columns, "<Leader>o")
    arm()
    local ran_well, out = pcall(function()
      N.wait("return vim.iter(notices):any(function(each) return each:find('check', 1, true) ~= nil end)")
      return table.concat(N.notices(), "\n")
    end)
    N.lua("vim.o.columns, require('straps-org.config').options().prefix = 150, ','")
    return ran_well and out or error(out, 0)
  end
  T.eq('Org: check of "Fix the parser" failed, exit 2: <Leader>omc tries again', told(80, "exit 2"))
  has(told(200, "exit 2"), 'Org: The plan stopped: the check of "Fix the parser" in ')
  T.eq('Org: check of "Fix the parser" not run, it changed: <Leader>omp shows it', told(80, "exit 0", { change = true }))
  local long = told(80, "exit 2", { title = "Fix the parser and all of its many dates" })
  T.eq(true, vim.api.nvim_strwidth(long) < 80)
  has(long, "…\" failed, exit 2: <Leader>omc tries again")
  T.eq('Org: check of "Fix the par…" failed, exit 2: <Leader>omc tries again', told(69, "exit 2"))
  T.eq('Org: check of "Fix the p…" not run, it changed: <Leader>omp shows it', told(69, "exit 0", { change = true }))
end)

test("the heading keeps a readable form of the pause when there is little room", function(file, done, id)
  N.play(id("a"), { { calls = { changes(file, "echo ran", "echo now") } }, done(id("a"))[1], {} })
  N.play(id("b"), { { hold = true } })
  decide(file, "exit 0")
  N.open(file, plan_text(file, id))
  arm()
  N.shows(id("a"), "◆ " .. HELD .. "the check changed since your yes: mp runs it")
  T.eq("◆ its check has not run", N.lua("return plan.status().shown[...].short", id("a")))
  local word = "local id, room = ... return require('straps-org.strap').word({ plan = plan.status().shown[id], marks = {} }, room)[1]"
  for room, wanted in pairs({ [45] = "check not run, it changed: mp runs it", [36] = "check not run, it changed: mp",
    [30] = "check not run: mp runs it", [23] = "check not run: mp", [12] = "mp" }) do
    T.eq("  ◆ " .. wanted, N.lua(word, id("a"), room))
  end
end)

local function last_text(id)
  return N.lua("local id = ... return vim.iter(requests):filter(function(each) return each.id == id and each.text end):last().text", id)
end

local REPEATS = "Its check runs again if an agent works at this step before the next one starts"

local function with_zero(file, id, block_text)
  return made.text({ "#+PROPERTY: BUDGET 1000", { title = "Zero", id = id("z") },
    { title = "One", id = id("a"), more = with("tests"), depends = "previous" }, { title = "Two", id = id("b"), depends = "previous" },
    "* Checks", block_text })
end

local function passed_after_zero(file, done, id)
  decide(file, "exit 0")
  N.open(file, with_zero(file, id, block("tests", script_of(file))))
  N.play(id("z"), done(id("z")))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true } })
  ask(id("z"))
  N.yes()
  N.wait("local id = ... return agents.of(id) ~= nil", id("a"))
  N.holds()
  hold_end()
  N.lua("let_go()")
  ran(file, 1)
  N.wait("local id = ... return agents.of(id) == nil and #plan.status().finished == 2", id("a"))
  message(id("z"), { { hold = true } })
  N.holds()
end

test("a yes after a pass shows the check that can run again, and a message then runs what this yes showed", function(file, done, id)
  passed_after_zero(file, done, id)
  N.lua("change_text(...)", { file = file, from = "echo ran", to = "true; echo ran" })
  local shown = ask(id("a"))
  has(shown, "  · One\n " .. REPEATS)
  has(shown, "Check     tests (line ")
  has(shown, "\n true; echo ran >> ../" .. key_of(file) .. ".runs\n")
  N.yes()
  message(id("a"), { {} })
  N.lua("let_go()")
  ran(file, 2)
  N.started(id("b"))
end)

test("a check that can run again and changes only in a character that the question shows as its code is asked about again", function(file, done, id)
  passed_after_zero(file, done, id)
  N.lua("change_text(...)", { file = file, from = "echo ran", to = ": 'a<200b>b'; echo ran" })
  has(ask(id("a")), "a<200b>b")
  N.lua("change_text(...)", { file = file, from = "a<200b>b", to = "a\226\128\139b" })
  N.yes()
  wait(300)
  has(N.question() or "no question", "The headings or a check changed since the question, so nothing was started yet")
  N.key("n")
  T.eq(1, runs(file))
end)

test("a check that the last yes could not show does not run again, and the pass stays", function(file, done, id)
  passed_after_zero(file, done, id)
  N.lua("change_text(...)", { file = file, from = "#+NAME: tests", to = "#+NAME: other" })
  lacks(ask(id("a")), "Check     ")
  N.yes()
  N.lua("change_text(...)", { file = file, from = "#+NAME: other", to = "#+NAME: tests" })
  message(id("a"), { {} })
  N.lua("let_go()")
  N.shows(id("a"), "◆ " .. AGAIN .. "the check changed since your yes: mp runs it")
  T.eq(1, runs(file))
  not_started(id("b"))
end)

test("ma at a finished step with CHECK refuses, and a message to its session goes on", function(file, done, id)
  local go_on = passed(file, done, id, nil, { depends = "previous user" })
  go_on()
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  local WORDS = '"One" belongs to the plan. To go on there, send a message to its session, which ,mo opens, press ,mp for the plan, or '
    .. ",mx to end the plan"
  has(refusal(id("a"), "agent_assign"), WORDS)
  N.act("agent_open")
  T.eq(session_of(id("a")), N.lua("return vim.api.nvim_get_current_buf()"))
  N.lua("vim.cmd('close')")
  message(id("a"), { {} })
  ran(file, 2)
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  N.set(id("a"), "TODO")
  N.shows(id("a"), "◆ opened again: mp shows the rest")
  has(refusal(id("a"), "agent_assign"), WORDS)
  N.play(id("a"), done(id("a")))
  has(ask(id("a")), 'Yes starts "One" now')
  N.yes()
  ran(file, 3)
  T.eq(true, N.lua("return agents.of(...) == nil", id("b")))
end)

test("ma at a step with CHECK that was DONE before the plan names no session, and after mx ma asks", function(file, _, id)
  decide(file, "exit 0")
  N.open(file, (plan_text(file, id):gsub("%* TODO One", "* DONE One")))
  N.play(id("b"), { { hold = true } })
  ask(id("b"))
  N.yes()
  N.started(id("b"))
  has(refusal(id("a"), "agent_assign"), '"One" belongs to the plan. To go on there, press ,mp for the plan, or ,mx to end the plan')
  N.act("agent_plan_end")
  N.lua("let_go()")
  N.idle()
  N.to(id("a"))
  N.act("agent_assign")
  has(N.question(), "CHECK counts only in a plan")
  N.key("n")
end)

test("ma at a later step with CHECK refuses, also while the plan pauses and after CHECK was removed", function(file, done, id)
  ready(file, done, id, "exit 1", { second = with("tests") })
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  arm()
  N.holds()
  local WORDS = '"Two" belongs to the plan and starts in its turn. ,mp shows the plan, and ,mx ends it'
  has(refusal(id("b"), "agent_assign"), WORDS)
  N.lua("let_go()")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  has(refusal(id("b"), "agent_assign"), WORDS)
  N.lua("change_text(...)", { file = file, from = ":DEPENDS: previous\n:CHECK: tests", to = ":DEPENDS: previous" })
  has(refusal(id("b"), "agent_assign"), WORDS)
end)

test("ma at a later step without CHECK asks as before", function(file, done, id)
  ready(file, done, id, "exit 1", { depends = "previous user" })
  arm()
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.to(id("b"))
  N.act("agent_assign")
  has(N.question(), "This text is sent")
  N.key("n")
end)

test("ma after CHECK was removed says that it is gone, and the agent is told of no check", function(file, done, id)
  begin_plan(file, done, id, "exit 3")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.to(id("a"))
  N.act("agent_release")
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  N.type(":CHECK: tests")
  N.to(id("a"))
  N.act("agent_assign")
  has(N.question(), "The plan goes on with this agent, and CHECK is gone. After DONE the plan pauses, and ,mp goes on without a check")
  lacks(N.question(), 'the source block "tests" runs')
  N.play(id("a"), done(id("a")))
  N.yes()
  N.shows(id("a"), "◆ " .. AGAIN .. "the check changed since your yes: mp shows the rest")
  lacks(last_text(id("a")), 'the source block "tests" runs')
  ask(id("a"))
  N.yes()
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("the short messages about the budget and about another DONE fit in the room of the default options", function(file, done, id)
  local function told(prepare)
    N.lua("vim.o.columns, require('straps-org.config').options().prefix = 69, '<Leader>o'")
    local ran_well, out = pcall(function()
      prepare()
      N.wait("return vim.iter(notices):any(function(each) return each:find('check of', 1, true) ~= nil end)")
      return vim.iter(N.notices()):filter(function(each) return each:find("check of", 1, true) ~= nil end):last()
    end)
    N.lua("vim.o.columns, require('straps-org.config').options().prefix = 150, ','")
    if not ran_well then error(out, 0) end
    T.eq(true, vim.api.nvim_strwidth(out) <= 68)
    return out
  end
  decide(file, "exit 0")
  N.open(file, (plan_text(file, id):gsub(":BUDGET: 1000", ":BUDGET: 50", 1):gsub("One", "Fix the parser")))
  N.play(id("a"), { done(id("a"))[1], { calls = { { "org_read" } } }, {} })
  T.eq('Org: check of "Fix th…" not run, budget used up: <Leader>omp runs it', told(arm))
  N.clear()
  vim.fn.delete(N.folder .. "/" .. key_of(file) .. ".runs")
  passed(file, done, id)
  T.eq('Org: check of "One" not rerun, DONE by others: <Leader>omp runs it', told(function()
    N.lua("other_session(...)", { change(file, "One", "DONE", "TODO") })
    N.lua("vim.cmd('silent write')")
    N.lua("other_session(...)", { change(file, "One", "TODO", "DONE") })
    N.lua("vim.cmd('silent write')")
  end))
end)

test("the warning about misplaced properties does not come for text that only names one", function(file, _, id)
  local WHERE = " does not count. It counts only in the drawer directly below the heading"
  local function shown(first)
    local second = "\n* TODO Two\n:PROPERTIES:\n:ID: " .. id("b") .. "\n:DEPENDS: previous\n:END:\n"
    N.open(file, "#+PROPERTY: BUDGET 1000\n" .. first .. second)
    local out = ask(id("b"))
    N.key("n")
    return out
  end
  for _, title in ipairs({ "Explain =:CHECK: tests= to users", "Remove ~:BUDGET: 5~ here", "Remove ~:BUDGET: 5~",
    "The :CHECK: property is wrong" }) do
    lacks(shown("* TODO " .. title), WHERE)
  end
  lacks(shown("* TODO One\nText.\n:results:\n:CHECK: tests\n:budget: 5\n:END:"), WHERE)
  has(shown("* TODO One\nText.\n:results:\n:x: y\n:END:\n:check: tests"), "CHECK at line 7" .. WHERE)
  has(shown("* TODO One\nText.\n:results:\n:CHECK: tests"), "CHECK at line 5" .. WHERE)
  has(shown("* TODO One :check: tests"), "CHECK at line 2" .. WHERE)
  has(shown("* TODO One :CHECK: tests :work:"), "CHECK at line 2" .. WHERE)
end)

test("a check that fails while the question of mc is open is in the next question and in the text for the agent", function(file, done, id)
  begin_plan(file, done, id, "while [ ! -e ../" .. key_of(file) .. ".go ]; do sleep 0.02; done; echo wrong; exit 4")
  N.wait("return (shown_at(...) or \"\"):find(\"its check runs\") ~= nil", id("a"))
  N.to(id("a"))
  N.play(id("a"), { { hold = true } })
  N.act("agent_continue")
  lacks(N.question(), "exit code 4")
  N.put(key_of(file) .. ".go", "")
  N.wait("return table.concat(vim.fn.readfile(...), '\\n'):find('The check tests failed', 1, true) ~= nil", N.folder .. "/" .. file)
  N.key("y")
  has(N.question(), "It failed with exit code 4. This is its output:\nwrong")
  N.yes()
  N.holds()
  has(N.lua("return requests[#requests].text"), "It failed with exit code 4. This is its output:\nwrong")
end)

test("your DONE after a failed second check goes on, also if you removed CHECK before", function(file, done, id)
  local go_on = passed(file, done, id, fails_at(file, 2))
  message(id("a"), { {} })
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  go_on()
  N.type(":CHECK: tests")
  wait(100)
  N.set(id("a"), "DONE")
  N.started(id("b"))
  T.eq(2, runs(file))
end)

test("an error at the message about the private folder ends the plan, and the check does not run again", function(file, done, id)
  N.lua([[
    local usual, notify = vim.fs.rm, vim.notify
    vim.fs.rm = function() error("busy") end
    vim.notify = function(text, ...)
      if text:find("the private folder of the run stays", 1, true) then error("on purpose") end
      return notify(text, ...)
    end
    _G.repair = function() vim.fs.rm, vim.notify = usual, notify end
  ]])
  begin_plan(file, done, id, "exit 0")
  local ran_well, problem = pcall(function()
    N.over()
    N.saw("the plan ended, because of an error in straps-org: ")
    wait()
    T.eq(1, runs(file))
    not_started(id("b"))
  end)
  N.lua("repair()")
  if not ran_well then error(problem, 0) end
end)

test("a step that you open again is named also if the time of PAUSE ends during a look", function(file, done, id)
  N.lua([[
    _G.usual_now, _G.skew, _G.readings = vim.uv.now, 0, 0
    vim.uv.now = function()
      if debug.getinfo(2, "S").source:find("/plan.lua", 1, true) then
        readings = readings + 1
        if readings == jump_at then skew = skew + plan.PAUSE end
      end
      return usual_now() + skew
    end
  ]])
  local ran_well, problem = pcall(function()
    for reading = 1, 12 do
      N.clear()
      N.lua("jump_at = nil")
      vim.fn.delete(N.folder .. "/" .. key_of(file) .. ".runs")
      local go_on = passed(file, done, id)
      message(id("a"), { { fail = true } })
      N.shows(id("a"), "◆ " .. AGAIN .. "the run of the agent failed: mp runs it")
      go_on()
      wait(200)
      N.lua("readings, jump_at = 0, ...", reading)
      N.set(id("a"), "TODO")
      wait(400)
      T.eq({ reading, "◆ opened again: mp shows the rest" }, { reading, N.lua("return shown_at(...)", id("a")) })
    end
  end)
  N.lua("vim.uv.now = usual_now")
  if not ran_well then error(problem, 0) end
end)

test("mr after DONE while the agent works says that the plan pauses, with a check and also when CHECK is new", function(file, done, id)
  for number, given in ipairs({ ":CHECK: tests\n", "" }) do
    N.clear()
    decide(file, "exit 0")
    N.open(file, (plan_text(file, id):gsub(":CHECK: tests\n", given)))
    N.play(id("a"), { done(id("a"))[1], { hold = true } })
    arm()
    N.holds()
    if number == 2 then N.type(":ID: " .. id("a"), ":ID: " .. id("a") .. "\n:CHECK: tests") end
    N.to(id("a"))
    N.act("agent_release")
    has(table.concat(N.notices(), "\n"), "The heading is released when the run ends. Then the plan pauses")
    N.lua("let_go()")
    N.shows(id("a"), "◆ " .. HELD .. (number == 1 and "you took the heading back" or "the check changed since your yes") .. ": mp runs it")
    T.eq(0, runs(file))
  end
  N.clear()
  N.open(file, (plan_text(file, id):gsub(":CHECK: tests\n", "")))
  N.play(id("a"), { done(id("a"))[1], { hold = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.holds()
  N.to(id("a"))
  N.act("agent_release")
  has(table.concat(N.notices(), "\n"), "If it ends without an error, the plan goes on")
  N.lua("let_go()")
  N.started(id("b"))
end)

local function fails_after_zero(file, done, id)
  decide(file, "exit 2")
  N.open(file, with_zero(file, id, block("tests", script_of(file))))
  N.play(id("z"), done(id("z")))
  N.play(id("a"), done(id("a")))
  ask(id("z"))
  N.yes()
  N.shows(id("a"), "◆ its check failed: mc tries again")
end

test("the question does not say that a check can run again when your DONE stands", function(file, done, id)
  fails_after_zero(file, done, id)
  message(id("z"), { { hold = true } })
  N.holds()
  N.set(id("a"), "DONE")
  local shown = ask(id("a"))
  lacks(shown, "Its check runs again")
  lacks(shown, "Check     ")
  N.yes()
  message(id("a"), { {} })
  N.lua("let_go()")
  N.wait("local id = ... return agents.of(id) ~= nil", id("b"))
  T.eq(1, runs(file))
end)

test("after a yes that did not show the check, ma says so, and the agent is told of no check", function(file, done, id)
  fails_after_zero(file, done, id)
  local usual_pause = N.lua("local usual = plan.PAUSE plan.PAUSE = 60000 return usual")
  with_end(function() N.lua("plan.PAUSE = ...", usual_pause) end, function()
    N.set(id("a"), "DONE")
    lacks(ask(id("a")), "Check     ")
    N.yes()
    N.set(id("a"), "TODO")
    N.to(id("a"))
    N.act("agent_release")
    N.idle()
    N.act("agent_assign")
  end)
  local shown = N.question()
  has(shown, "The plan goes on with this agent, and your last yes to ,mp did not show its check. After DONE the plan pauses, and ,mp shows")
  lacks(shown, "its check runs after DONE")
  lacks(shown, 'the source block "tests" runs')
  N.play(id("a"), done(id("a")))
  N.yes()
  N.shows(id("a"), "◆ " .. AGAIN .. "the check changed since your yes: mp runs it")
  T.eq(1, runs(file))
end)

test("one question of ma compares the check once", function(file, done, id)
  begin_plan(file, done, id, "exit 3")
  N.shows(id("a"), "◆ its check failed: mc tries again")
  N.to(id("a"))
  N.act("agent_release")
  N.shows(id("a"), "◆ its check failed: mp starts it again")
  N.lua([[
    local check = require("straps-org.check")
    _G.usual_same, _G.compared = check.is_same, 0
    check.is_same = function(...) compared = compared + 1 return usual_same(...) end
  ]])
  with_end(function() N.lua("require('straps-org.check').is_same = usual_same") end, function()
    N.to(id("a"))
    T.eq(1, N.lua("compared = 0 act('agent_assign') return compared"))
    has(N.question(), "its check runs after DONE")
  end)
  N.key("n")
end)

local usual, shown = N, begin({ width = 80, height = 24, shows_messages = true })

local function test_on_screen(name, body)
  test_in(shown, name, function(...)
    N = shown
    local given = { ... }
    with_end(function() N = usual end, function() body(unpack(given)) end)
  end)
end

local function answer_prompts()
  for _ = 1, 8 do if N.child.type("", 100):find("^r") then N.child.type("<CR>", 50) end end
end

local function mode_after(keys, wanted)
  local mode = N.child.type(keys)
  for _ = 1, 100 do
    if mode == wanted then break end
    mode = N.child.type("")
  end
  return mode
end

local function line_of(title)
  return vim.iter(N.child.screen()):find(function(line) return line:find("⟦ " .. title, 1, true) ~= nil end) or ""
end

local function on_screen(title, wanted)
  local line
  for _ = 1, 100 do
    answer_prompts()
    line = line_of(title)
    if line:find(wanted, 1, true) then return line end
    N.lua("vim.wait(20)")
  end
  error(("%q is not in %q\n%s"):format(wanted, line, table.concat(N.child.screen(), "\n")), 2)
end

local function screen_text(file, id, options)
  local text = plan_text(file, id, options):gsub("One", "Fix the parser"):gsub(":BUDGET: 1000", ":BUDGET: 200000")
  return text
end

test_on_screen("at 80 columns the heading shows why a check did not run and the key", function(file, done, id)
  decide(file, "exit 0")
  N.open(file, screen_text(file, id))
  N.play(id("a"), { { calls = { changes(file, "echo ran", "echo now") } }, done(id("a"))[1], {} })
  arm()
  on_screen("Fix the parser", "◆ check not run, it changed: mp runs it")
end)

test_on_screen("at 80 columns a run that you stopped after the pass is not called failed", function(file, done, id)
  decide(file, "exit 0")
  N.open(file, screen_text(file, id, { depends = "previous user" }))
  N.play(id("a"), done(id("a")))
  arm()
  on_screen("Two", "◆ waits for your yes: mp asks for it")
  message(id("a"), { { hold = true } })
  N.holds()
  N.lua("sessions.stop(...)", session_of(id("a")))
  on_screen("Fix the parser", "◆ check not rerun, run stopped: mp runs it")
  N.saw('Org: check of "Fix the parser" not rerun, run stopped: ,mp runs it')
end)

test_on_screen("at 80 columns a check that waits shows what it waits for", function(file, done, id)
  decide(file, "exit 0")
  N.open(file, screen_text(file, id, { depends = "previous user" }))
  N.play(id("a"), done(id("a")))
  arm()
  on_screen("Two", "◆ waits for your yes: mp asks for it")
  message(id("a"), { { hold = true } })
  N.holds()
  on_screen("Fix the parser", "its check waits: a session works")
  N.lua("let_go()")
  ran(file, 2)
  on_screen("Two", "◆ waits for your yes: mp asks for it")
end)

test_on_screen("at 80 columns a failed check shows the key while another session works, and its message is short", function(file, done, id)
  decide(file, gate(file, "exit 2"))
  N.open(file, (with_zero(file, id, block("tests", script_of(file))):gsub("One", "Fix the parser")))
  N.play(id("z"), done(id("z")))
  N.play(id("a"), done(id("a")))
  ask(id("z"))
  N.yes()
  on_screen("Fix the parser", "its check runs ")
  message(id("z"), { { hold = true } })
  N.holds()
  vim.fn.writefile({}, N.folder .. "/" .. key_of(file) .. ".go")
  N.saw('Org: check of "Fix the parser" failed, exit 2: ,mc tries again')
  T.eq({}, vim.tbl_filter(function(text) return text:find("has ended", 1, true) ~= nil end, N.notices()))
  on_screen("Fix the parser", "◆ its check failed: mc tries again")
  has(N.lua("return shown_at(...)", id("a")), "tries again when the session of Zero has ended")
end)

test_on_screen("at 80 columns a pause names the line to repair", function(file, done, id)
  decide(file, "exit 2")
  N.open(file, (screen_text(file, id):gsub("%* TODO Fix the parser", "%0 and its dates")))
  N.play(id("a"), done(id("a")))
  arm()
  on_screen("Fix the parser", "◆ its check failed: mc tries again")
  N.to(id("a"))
  N.act("agent_release")
  on_screen("Fix the parser", "◆ its check failed: mp")
  N.lua("change_text(...)", { file = file, from = "#+NAME: tests", to = "#+NAME: other" })
  lacks(on_screen("Fix the parser", "◆ its check failed: repair line 6"), "then press")
end)

test_on_screen("text that is typed with real keys while a check ends stays as it was typed", function(file, done, id)
  for _, code in ipairs({ "exit 0", "exit 1" }) do
    N.clear()
    vim.fn.delete(N.folder .. "/" .. key_of(file) .. ".go")
    decide(file, gate(file, code))
    N.open(file, screen_text(file, id, { third = {} }))
    N.play(id("a"), done(id("a")))
    N.play(id("b"), { { hold = true } })
    arm()
    on_screen("Fix the parser", "its check runs ")
    N.lua("vim.fn.search('^Text of Three')")
    local row = N.child.cursor()[1]
    N.child.type("A")
    N.child.type("x")
    vim.fn.writefile({}, N.folder .. "/" .. key_of(file) .. ".go")
    N.wait("local id, wanted = ... return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n'):find('The check tests') ~= nil")
    for char in (" drops dates"):gmatch(".") do T.eq("i", N.child.type(char == " " and "<Space>" or char)) end
    local typed = "Text of Three.x drops dates"
    row = N.lua("return vim.fn.search('^Text of Three', 'cnw')")
    T.eq({ typed, { row, #typed } }, { N.child.lines()[row], N.child.cursor() })
    N.child.type("<Esc>")
    answer_prompts()
    N.saw("had unsaved changes")
    answer_prompts()
    N.lua("vim.cmd('silent write')")
  end
end)

test_on_screen("after the prompt of a wide message, the real keys of mc and y bring the next step", function(file, done, id)
  decide(file, "exit 0")
  N.open(file, screen_text(file, id))
  N.play(id("a"), { { hold = true, fail = true } })
  N.play(id("b"), { { hold = true } })
  arm()
  N.holds()
  N.lua([=[
    vim.defer_fn(function() vim.api.nvim_exec_autocmds("User", { pattern = "StrapsOrgIndexed", modeline = false, data = {} }) end, 1500)
    let_go()
  ]=])
  T.eq({ "r", "r" }, { mode_after("", "r"), N.child.type("", 1800) })
  on_screen("Fix the parser", "◆ failed: mc tries again")
  N.play(id("a"), done(id("a")))
  N.to(id("a"))
  N.child.type(",mc", 100)
  N.wait("return asked() ~= nil")
  N.yes()
  N.started(id("b"))
  T.eq(1, runs(file))
end)

local function kind(text, run) return N.child.kind(text, run) end

test("the result of a check and the pause after it wait, and refusals of keys come at once", function(file, done, id)
  local slow = { { calls = done(id("a"))[1].calls }, { hold = true } }
  local function until_the_end(code, options)
    ready(file, done, id, code, vim.tbl_extend("force", { replies = slow }, options or {}))
    arm()
    N.started(id("a"))
    N.holds()
  end
  until_the_end("chmod 444 " .. vim.fs.basename(file))
  T.eq({ "show", 1 }, kind("Its note is missing: ", function() N.lua("let_go()") end))
  vim.uv.fs_chmod(N.folder .. "/" .. file, 420)
  N.lua("vim.cmd('silent! write!')")
  N.clear()
  until_the_end("exit 1", { second = with("tests") })
  T.eq({ "show", 1 }, kind("The plan stopped", function() N.lua("let_go()") end))
  T.eq({ "answer", 1 }, kind("belongs to the plan and starts in its turn", function()
    N.to(id("b"))
    N.act("agent_assign")
  end))
  N.clear()
  until_the_end("exit 1")
  T.eq({ "show", 1 }, kind("Org: /", function()
    N.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '# text' }) let_go()")
  end))
  N.lua("vim.cmd('silent write')")
end)

test("the messages about the end of a plan with checks wait", function(file, done, id)
  local last = { { calls = done(id("b"))[1].calls }, { hold = true } }
  ready(file, done, id, "exit 0", { second = with("tests") })
  N.play(id("b"), last)
  arm()
  N.started(id("b"))
  N.holds()
  T.eq({ "show", 1 }, kind("The plan is finished: 2 steps, 2 checks passed", function() N.lua("let_go()") end))
  N.clear()
  ready(file, done, id, "exit 0", { replies = { { calls = done(id("a"))[1].calls }, { hold = true } } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua("_G.usual_start = require('straps-org.check').start require('straps-org.check').start = function() error('on purpose') end")
  with_end(function() N.lua("require('straps-org.check').start = usual_start") end, function()
    T.eq({ "show", 1 }, kind("the plan ended, because of an error in straps-org", function() N.lua("let_go()") end))
  end)
end)

test("the message that a check waits comes once, and not after the check began", function(file, done, id)
  local function begin_wait(code)
    ready(file, done, id, code, { block = block("tests", script_of(file)) .. "\n" .. block("long", hang(file)) })
    N.lua("vim.fn.search('^#+NAME: long') vim.cmd('normal! j') act('run_block')")
    N.yes()
    runs_on(file)
    N.play(id("a"), done(id("a")))
    N.to(id("a"))
    arm()
    N.shows(id("a"), "its check waits: a block of this file runs")
  end
  begin_wait("exit 0")
  with_end(function() N.lua("plan.TELL = 60000") end, function()
    T.eq({ "show", 1 }, kind("waits: a block of this file runs", function() N.lua("plan.TELL = 50") end))
  end)
  N.act("run_stop")
  N.started(id("b"))
  N.clear()
  vim.fn.delete(N.folder .. "/" .. pid_of(file))
  begin_wait(gate(file, "exit 0"))
  N.lua([[
    _G.asked_for, _G.usual_show = {}, require("straps-org.messages").show_if
    require("straps-org.messages").show_if = function(is_true, text) table.insert(asked_for, { is_true, text }) end
    plan.TELL = 50
  ]])
  with_end(function() N.lua("require('straps-org.messages').show_if, plan.TELL = usual_show, 60000") end, function()
    N.wait("return #asked_for == 1")
    N.act("run_stop")
    reads(id("a"), "its check runs")
    T.eq({ true, false, 1 }, N.lua("return { asked_for[1][2]:find('The check of', 1, true) ~= nil, asked_for[1][1](), #asked_for }"))
  end)
  open_gate(file)
  N.started(id("b"))
end)

test("yes to mp after CHECK was removed stops the check before the next step starts", function(file, done, id)
  begin_plan(file, done, id, hang(file))
  runs_on(file)
  N.type(":CHECK: tests")
  has(ask(id("a")), LINE)
  T.eq(true, is_alive(pid_of(file)))
  N.yes()
  is_gone(pid_of(file))
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test("yes to mp after you typed an open state stops the check of the last step, and undo leaves no running check", function(file, done, id)
  decide(file, hang(file))
  N.open(file, made.text({ { title = "One", id = id("a"), more = with("tests") }, block("tests", script_of(file)) }))
  N.play(id("a"), done(id("a")))
  arm()
  runs_on(file)
  N.lua("vim.cmd('let &undolevels = &undolevels')")
  N.lua("local row = vim.fn.search('^* DONE One') vim.api.nvim_buf_set_lines(0, row - 1, row, false, { '* TODO One' })")
  ask(id("a"))
  N.yes()
  is_gone(pid_of(file))
  decide(file, "exit 0")
  N.child.keys("u")
  T.eq("* DONE One", N.child.lines()[1])
  reads(id("a"), "◆ its check was stopped, because ")
  has(ask(id("a")), 'Yes runs the check of "One" now')
  N.yes()
  N.over()
  T.eq(2, runs(file))
end)

test("a yes that promises the check runs it, also after an earlier yes that went past the step without it", function(file, done, id)
  begin_plan(file, done, id, hang(file))
  runs_on(file)
  N.type(":CHECK: tests")
  has(ask(id("a")), LINE)
  N.lua("_G.usual_status = index.status index.status = function() return { complete = false, loading = true } end")
  with_end(function() N.lua("index.status = usual_status") end, function()
    N.yes()
    N.wait("local status = plan.status() return #status.finished == 1 and not status.leaving")
    N.shows(id("b"), "next, the Org files are being read")
    T.eq(1, runs(file))
    N.type(":ID: " .. id("a"), ":ID: " .. id("a") .. "\n:CHECK: tests")
    decide(file, "exit 0")
    has(ask(id("a")), 'Yes runs the check of "One" now')
    N.yes()
    ran(file, 2)
  end)
  N.started(id("b"))
  T.eq(2, runs(file))
end)

test("ma names the block to the agent also when your yes came after the pass and before the next step", function(file, done, id)
  begin_plan(file, done, id, "echo $$ > ../" .. pid_of(file) .. "; " .. gate(file, "exit 0"))
  runs_on(file)
  local usual_pause = N.lua("local usual = plan.PAUSE plan.PAUSE = 60000 return usual")
  with_end(function() N.lua("plan.PAUSE = ...", usual_pause) end, function()
    open_gate(file)
    N.wait("return table.concat(vim.fn.readfile(...), '\\n'):find('The check tests passed', 1, true) ~= nil", N.folder .. "/" .. file)
    has(ask(id("a")), REPEATS)
    N.yes()
    N.set(id("a"), "TODO")
    N.to(id("a"))
    N.act("agent_release")
    N.idle()
    N.act("agent_assign")
    local shown = N.question()
    has(shown, "The plan goes on with this agent, and its check runs after DONE:")
    has(shown, 'After you set this heading to DONE and your run has ended, the source block "tests" runs.')
    N.key("n")
  end)
end)

test("the question says that the login profile runs before the check", function(file, done, id)
  ready(file, done, id, "exit 0", { second = with("tests") })
  local shown = ask(id("a"))
  T.eq(1, select(2, shown:gsub("bash runs the text of the check, after your login profile", "")))
  N.key("n")
end)

test("while you type in the file, the check waits for Normal mode, and unsaved text does not hold it", function(file, done, id)
  ready(file, done, id, "exit 0", { replies = { done(id("a"))[1], { hold = true } } })
  arm()
  N.started(id("a"))
  N.holds()
  N.child.keys("Go")
  T.eq({ "i", true }, N.lua("return { vim.api.nvim_get_mode().mode, vim.bo.modified }"))
  N.lua("let_go()")
  N.shows(id("a"), "its check waits: go to Normal mode first")
  T.eq(0, runs(file))
  N.child.keys("<Esc>")
  ran(file, 1)
  T.eq(true, N.lua("return vim.bo.modified"))
  N.lua("vim.cmd('silent write')")
  N.started(id("b"))
end)

local function in_agenda(file, text)
  N.lua("require('straps-org.agenda').open({ parts = { { type = 'match', match = '/DONE', files = { { path = ... } } } } })", N.folder .. "/" .. file)
  local screen
  for _ = 1, 100 do
    local top, height = unpack(N.lua("return { vim.api.nvim_win_get_position(0)[1], vim.api.nvim_win_get_height(0) }"))
    screen = table.concat(vim.list_slice(N.child.screen(), top + 1, top + height), "\n")
    if screen:find(text, 1, true) then return screen end
    N.lua("vim.wait(20)")
  end
  error(("%q is not in\n%s"):format(text, screen), 2)
end

test("the agenda shows the text of a check without a key that works only in the Org file", function(file, done, id)
  begin_plan(file, done, id, hang(file))
  runs_on(file)
  reads(id("a"), "vk stops it")
  lacks(in_agenda(file, "its check runs "), "vk stops it")
  N.clear()
  vim.fn.delete(N.folder .. "/" .. key_of(file) .. ".runs")
  decide(file, "exit 0")
  N.open(file, plan_text(file, id))
  N.play(id("a"), { { calls = { changes(file, "echo ran", "echo now") } }, done(id("a"))[1], {} })
  arm()
  N.shows(id("a"), "◆ " .. HELD .. "the check changed since your yes: mp runs it")
  lacks(in_agenda(file, "◆ its check has not run"), "mp runs it")
end)

test("the rare short messages of a check fit in the room of the default options", function(file, done, id)
  local function told(code)
    N.clear()
    decide(file, code)
    N.open(file, (plan_text(file, id):gsub("One", "Fix the parser")))
    N.play(id("a"), done(id("a")))
    N.lua("vim.o.columns, require('straps-org.config').options().prefix = 69, '<Leader>o'")
    local out
    with_end(function() N.lua("vim.o.columns, require('straps-org.config').options().prefix = 150, ','") end, function()
      arm()
      N.wait("return vim.iter(notices):any(function(each) return each:find('check of', 1, true) ~= nil end)")
      out = vim.iter(N.notices()):filter(function(each) return each:find("check of", 1, true) ~= nil end):last()
    end)
    T.eq(true, vim.api.nvim_strwidth(out) <= 68)
    return out
  end
  T.eq('Org: check of "Fix the parser" got signal 9: <Leader>omc tries again', told("kill -9 $PPID"))
  T.eq('Org: check of "Fix the p…" printed > 16 MiB: <Leader>omc tries again', told("head -c 17000000 /dev/zero"))
  local profile = N.lua("return vim.env.HOME") .. "/.bash_profile"
  vim.fn.writefile({ "exit 0" }, profile)
  with_end(function() vim.fn.delete(profile) end, function()
    T.eq('Org: check of "Fix the…" not run, it cannot run: <Leader>omp runs it', told("exit 0"))
  end)
end)

test("the last message of a plan with checks leaves out the time and then the tokens when there is little room", function(file, done, id)
  for _, each in ipairs({ { 150, "The plan is finished: 2 steps, 2 checks passed, 140 tokens, 0s" },
    { 66, "Plan finished: 2 steps, 2 checks passed, 140 tokens, 0s" }, { 59, "Plan finished: 2 steps, 2 checks passed, 140 tokens" },
    { 50, "Plan finished: 2 steps, 2 checks passed" } }) do
    N.clear()
    ready(file, done, id, "exit 0", { second = with("tests") })
    N.play(id("b"), { { calls = done(id("b"))[1].calls }, { hold = true } })
    arm()
    N.started(id("b"))
    N.holds()
    N.notices()
    N.told = {}
    N.lua("vim.o.columns = ...", each[1])
    with_end(function() N.lua("vim.o.columns = 150") end, function()
      N.lua("let_go()")
      N.over()
      N.wait("return #notices > 0")
    end)
    local last = vim.iter(N.notices()):filter(function(text) return text:find("finished: ", 1, true) ~= nil end):last()
    T.eq("Org: " .. each[2], (last:gsub("%d+s$", "0s")))
  end
end)

test("the message that a check waits has a short form when there is little room", function(file, done, id)
  begin_plan(file, done, id, "exit 0", { depends = "previous user" })
  N.shows(id("b"), "◆ waits for your yes: mp asks for it")
  message(id("a"), { { hold = true } })
  N.holds()
  N.lua("vim.o.columns, plan.TELL = 60, 50")
  with_end(function() N.lua("vim.o.columns, plan.TELL = 150, 60000") end, function()
    N.saw('Org: check of "One" waits: a session works')
  end)
  N.lua("let_go()")
  ran(file, 2)
end)

local function move_away(other, id)
  N.lua([[
    local other, id = ...
    local lines, title, first, last = vim.api.nvim_buf_get_lines(0, 0, -1, false), nil, nil, nil
    for row, line in ipairs(lines) do
      if line:find("^%* ") then
        if first and not last then last = row - 1 end
        title = row
      elseif line == ":ID: " .. id then
        first = title
      end
    end
    assert(lines[first]:find("^%* DONE One"), lines[first])
    vim.fn.writefile(vim.list_slice(lines, first, last), other)
    vim.api.nvim_buf_set_lines(0, first - 1, last, false, {})
    vim.cmd("silent write")
    local is_ready
    index.refresh(function() is_ready = true end)
    vim.wait(2000, function() return is_ready end, 5)
  ]], other, id)
end

test("a step that is moved to another file while its check runs stops the check and holds the plan", function(file, done, id)
  local other = N.folder .. "/" .. file:gsub("%.org$", "-moved.org")
  begin_plan(file, done, id, hang(file))
  runs_on(file)
  with_end(function() N.lua("vim.fn.delete(...) index.refresh() vim.wait(100)", other) end, function()
    move_away(other, id("a"))
    is_gone(pid_of(file))
    not_started(id("b"))
    has(ask(id("b")), "moved to " .. other .. " and done there. " .. LINE)
    N.yes()
    N.started(id("b"))
    T.eq(1, runs(file))
  end)
end)

test("a step that passed and was then moved to another file gives no line", function(file, done, id)
  local other = N.folder .. "/" .. file:gsub("%.org$", "-moved.org")
  local go_on = passed(file, done, id)
  with_end(function() N.lua("vim.fn.delete(...) index.refresh() vim.wait(100)", other) end, function()
    move_away(other, id("a"))
    go_on()
    N.started(id("b"))
    lacks(ask(id("b")), LINE)
    N.key("n")
    T.eq(1, runs(file))
  end)
end)

local function adds_a_line(file, after) return ("printf '* Added\\n' >> %s; %s"):format(vim.fs.basename(file), after) end

test("a failure is written after the file changed on disk, and the other change stays", function(file, done, id)
  begin_plan(file, done, id, adds_a_line(file, "exit 1"))
  N.shows(id("a"), "◆ its check failed: mc tries again")
  for _, text in ipairs({ "* TODO One", "The check tests failed with exit code 1", "* Added" }) do has(N.get(file), text) end
  T.eq(1, runs(file))
  not_started(id("b"))
end)

test("a failure waits for you when the file changed on disk and Neovim does not read it again by itself", function(file, done, id)
  N.lua("vim.o.autoread = false")
  with_end(function() N.lua("vim.o.autoread = true") end, function()
    begin_plan(file, done, id, adds_a_line(file, "exit 1"))
    reads(id("a"), "◆ its check failed. Repair the file first: ")
    has(N.get(file), "* DONE One")
    has(N.get(file), "* Added")
    lacks(N.get(file), "The check tests")
    not_started(id("b"))
    N.lua("vim.cmd('silent edit!')")
    N.shows(id("a"), "◆ its check failed: mc tries again")
  end)
  for _, text in ipairs({ "* TODO One", "The check tests failed with exit code 1", "* Added" }) do has(N.get(file), text) end
  T.eq(1, runs(file))
end)

test("a child session sets DONE itself, and the check runs when both sessions have ended", function(file, done, id)
  ready(file, done, id, "exit 0", { replies = { { hold = true }, {} } })
  arm()
  N.started(id("a"))
  N.holds()
  N.lua([[
    local session, replies_of_child = ...
    _G.kid = child_of(session, "help")
    replies[kid] = replies_of_child
    loop.start(kid)
    assert(vim.wait(4000, function() return not loop.running(kid) end, 5), "the child session does not end")
  ]], session_of(id("a")), { { calls = done(id("a"))[1].calls }, { text = "end" } })
  has(N.get(file), "* DONE One")
  wait()
  T.eq(0, runs(file))
  N.lua("let_go()")
  N.started(id("b"))
  T.eq(1, runs(file))
  has(N.get(file), "The check tests passed")
end)

local classifier = vim.env.STRAPS_CLASSIFIER or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(here)), "straps-classifier")
local has_classifier = vim.uv.fs_stat(classifier .. "/lua/straps_classifier/entries.lua") ~= nil
local judged = has_classifier and begin({ classifier = classifier }) or nil

local function test_with_classifier(name, body)
  if not judged then return T.test(name, function() T.leave_out("set STRAPS_CLASSIFIER to the folder of straps-classifier") end) end
  test_in(judged, name, function(...)
    N = judged
    local given = { ... }
    N.lua(dofile(here .. "/classifier_child.lua"))
    N.lua("_G.verdict, _G.verdicts, _G.guard_wait = { 'ask', 'it changes files' }, 0, nil")
    with_end(function()
      judged.lua("_G.guard_wait = nil for _, each in ipairs(review.requests()) do pcall(review.answer, each.id, 'no') end")
      N = usual
    end, function() body(unpack(given)) end)
  end)
end

test_with_classifier("your yes to a plan also answers an objection of straps-classifier to its check", function(file, done, id)
  begin_plan(file, done, id, "echo fine")
  N.started(id("b"))
  T.eq(1, runs(file))
  has(N.get(file), "The check tests passed")
  T.eq({ 0, 1 }, N.lua("return { #review.entries(), _G.verdicts }"))
  T.eq({ 1, 0 }, N.lua("return allowances()"))
end)

test_with_classifier("a refusal of straps-classifier stops a check that your yes to the plan approved", function(file, done, id)
  N.lua("_G.verdict = { 'deny', 'not this one' }")
  begin_plan(file, done, id, "echo fine")
  N.wait("return _G.verdicts == 1")
  N.saw([[check of "One" not run]])
  T.eq({ 0, 0 }, { runs(file), N.lua("return #review.entries()") })
  T.eq({ 1, 0 }, N.lua("return allowances()"))
end)

test_with_classifier("an objection that needs your own answer still asks about a check of a plan", function(file, done, id)
  N.lua("_G.verdict = { 'ask', 'it names a control', true }")
  begin_plan(file, done, id, "echo fine")
  N.wait("return #review.entries() == 1")
  T.eq(0, runs(file))
  T.eq({ true }, N.lua("local request = review.requests()[1] return { review.answer(request.id, 'yes', request.text) }"))
  N.started(id("b"))
  T.eq(1, runs(file))
end)

test_with_classifier("a check that the plan drops while an earlier guard waits leaves no approval", function(file, done, id)
  N.lua("_G.guard_wait = 600")
  begin_plan(file, done, id, "echo fine")
  N.wait("return #_G.approved == 1")
  T.eq({ 1, 1 }, N.lua("return allowances()"))
  T.eq({ 1, 0 }, N.lua("plan.stop() return allowances()"))
  wait(1000)
  T.eq({ 0, 0 }, { N.lua("return _G.verdicts"), runs(file) })
end)

test("giving a heading to an agent warns about a check below it, and names where the plan starts", function(file)
  local function warning(text)
    N.open(file, text .. "* Checks\n#+NAME: tests\n#+begin_src sh\nexit 0\n#+end_src\n#+PROPERTY: BUDGET 1000")
    N.to("top1")
    N.act("agent_assign")
    local shown = N.question()
    N.key("n")
    return shown:match("(CHECK of [^\n]*)") or false
  end
  local TOP = "* TODO Work\n:PROPERTIES:\n:ID: top1\n:END:\n"
  local FRUIT = "** %s Name a fruit%s\n:PROPERTIES:\n:ID: fr1\n:CHECK: tests\n:END:\n"
  local one = TOP .. FRUIT:format("TODO", "")
  T.eq('CHECK of "Name a fruit" counts only in a plan. Go to "Name a fruit" in its file and press ,mp', warning(one))
  has(refusal("top1"), 'Go to "Name a fruit" in its file and press ,mp')
  has(ask("fr1"), "1 step")
  N.key("n")
  T.eq('CHECK of "Name a fruit" counts only in a plan. Press ,mp at this heading in its file',
    warning(one .. "** TODO Eat it\n:PROPERTIES:\n:DEPENDS: previous\n:END:\n"))
  has(ask("top1"), "2 steps")
  N.key("n")
  N.open(file, one .. "* Checks\n#+NAME: tests\n#+begin_src sh\nexit 0\n#+end_src\n#+PROPERTY: BUDGET 1000")
  N.lua("local ready index.refresh(function() ready = true end) vim.wait(2000, function() return ready end, 5)")
  N.child.keys(":Org match TODO=\"TODO\"<CR>")
  N.lua("vim.wait(300) vim.fn.search('Work')")
  N.child.keys(",ma")
  has(N.question(), 'Go to "Name a fruit" in its file and press ,mp')
  N.key("n")
  N.open(file)
  N.to("fr1")
  N.child.keys(",mp")
  has(N.question(), "1 step")
  N.key("n")
  T.eq('CHECK of "Name a fruit" and 1 more below counts only in a plan. Go to "Name a fruit" in its file and press ,mp',
    warning(one .. "** TODO Second\n:PROPERTIES:\n:CHECK: tests\n:END:\n"))
  T.eq('CHECK of "Name a fruit" counts only in a plan. No plan has "Name a fruit", because only the headings below it are linked with DEPENDS',
    warning(one .. "*** TODO Pick\n*** TODO Wash\n:PROPERTIES:\n:DEPENDS: previous\n:END:\n"))
  T.eq(false, warning(TOP .. "* TODO Later\n" .. FRUIT:format("TODO", "")))
  T.eq(false, warning("#+FILETAGS: ARCHIVE\n" .. one))
  T.eq(false, warning(TOP .. "** Name a fruit\n:PROPERTIES:\n:CHECK: tests\n:END:\n"))
  local own = one:gsub(":ID: top1\n", "%0:CHECK: tests\n")
  N.open(file, own .. "* Checks\n#+NAME: tests\n#+begin_src sh\nexit 0\n#+end_src")
  N.to("top1")
  N.act("agent_assign")
  has(N.question(), "CHECK counts only in a plan")
  has(N.question(), 'CHECK of "Name a fruit" counts only in a plan')
  N.key("n")
  T.eq('CHECK of "Eat it" and 1 more below counts only in a plan. Go to "Eat it" in its file and press ,mp',
    warning(TOP .. "** TODO Buy\n:PROPERTIES:\n:CHECK: tests\n:END:\n** TODO Wash\n:PROPERTIES:\n:DEPENDS: previous\n:END:\n*** TODO Eat it\n:PROPERTIES:\n:CHECK: tests\n:END:\n"))
  T.eq(false, warning(TOP .. FRUIT:format("DONE", "")))
  T.eq(false, warning(TOP .. FRUIT:format("TODO COMMENT", "")))
  T.eq(false, warning(TOP .. FRUIT:format("TODO", " :ARCHIVE:")))
  T.eq(false, warning(TOP .. "** Notes :ARCHIVE:\n*" .. FRUIT:format("TODO", "")))
end)

test("a step that gets an agent again warns about a check below it", function(file, done, id)
  N.open(file, ("* TODO One\n:PROPERTIES:\n:ID: %s\n:END:\n** TODO Below\n:PROPERTIES:\n:CHECK: tests\n:END:\n* TODO Two\n:PROPERTIES:\n:ID: %s\n:DEPENDS: previous\n:END:\n* Checks\n#+NAME: tests\n#+begin_src sh\nexit 0\n#+end_src\n#+PROPERTY: BUDGET 1000"):format(id("a"), id("b")))
  N.to(id("a"))
  N.act("agent_plan")
  N.yes()
  N.shows(id("a"), "◆ ended without DONE: mo opens the session")
  N.to(id("a"))
  N.act("agent_release")
  N.act("agent_assign")
  has(N.question(), 'CHECK of "Below" counts only in a plan')
  N.key("n")
end)

for _, child in ipairs(children) do child.stop() end
