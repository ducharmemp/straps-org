local T = ...
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))), "straps")
if not vim.uv.fs_stat(straps .. "/lua/straps/init.lua") then error("set STRAPS to the folder of straps") end
local children = {}

local PREPARE = [==[
local straps, folder, early, states = ...
vim.env.HOME, vim.env.XDG_RUNTIME_DIR = folder .. "/home", folder .. "/run"
for _, each in ipairs({ "/home", "/run", "/org", "/books", "/sessions", "/other" }) do vim.fn.mkdir(folder .. each, "p") end
for _, name in ipairs({ "data", "state", "cache", "config" }) do
  assert(vim.startswith(vim.fn.stdpath(name), vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(folder)))), name .. " is not private")
  assert(not vim.fn.stdpath(name):find("/%.local/"), name .. " is not private")
end
vim.cmd("cd " .. folder)
local system = vim.system
vim.system = function(command, ...)
  if command[1]:find("curl") then error("a test must not send a request") end
  return system(command, ...)
end
vim.opt.runtimepath:prepend(straps)
_G.folder = folder
local function org()
  require("straps-org").setup({ files = { folder .. "/org" }, notes = folder .. "/org/notes.org", notebooks = folder .. "/books", prefix = ",",
    agents = { models = { "small" }, states = states } })
end
local function main()
  require("straps").setup({ session_dir = folder .. "/sessions", provider = "anthropic", model = "fixture", gzip = false,
    models = { { id = "fixture", context = 32000, max_output = 4096 }, { id = "small", context = 32000, max_output = 4096 } } })
end
main()
if early == "late" then require("straps.registry").freeze_guards() end
if early ~= "no setup" then org() end
_G.loaded_early = vim.tbl_filter(function(name) return package.loaded["straps-org." .. name] ~= nil end, { "agents", "edit", "batch", "transfer" })
_G.registry, _G.loop, _G.state = require("straps.registry"), require("straps.loop"), require("straps.state")
_G.sessions, _G.limits, _G.records = require("straps-org.sessions"), require("straps-org.limits"), require("straps-org.records")
_G.agents, _G.paths, _G.actions = require("straps-org.agents"), require("straps-org.paths"), require("straps-org.actions")
_G.usual_quiet, _G.seen_by, agents.QUIET, agents.seen_by = agents.QUIET, agents.seen_by, 20, function() end
_G.usual_stands, agents.STANDS = agents.STANDS, 20
_G.requests, _G.replies, _G.ran = {}, {}, {}
_G.prompted = 0
function _G.usual_input(_, done) _G.prompted = _G.prompted + 1 done('') end
vim.ui.input, _G.usual_choice = _G.usual_input, vim.ui.select
_G.usual_states = vim.deepcopy(require('straps-org.config').options().agents.states)
local function define(name, kind, source, more)
  registry.define(vim.tbl_extend("force", { name = name, kind = kind, source = source }, more or {}), { scope = "global" })
end
define("fn.provider", "fn", "return function(request, ctx) return _G.reply(request, ctx) end")
define("fn.anthropic_api_key", "fn", "return function() return 'fixture', 'env' end")
define("hook.confirm", "hook", "return function() return true end")
for name, kind in pairs({ look = "read", change = "edit", shell = "exec", code = "lua" }) do
  define("tool." .. name, "tool", ("return function() table.insert(_G.ran, %q) return 'done' end"):format(name), { capability = kind })
end
define("tool.ask", "tool", "return function(input, ctx) return require('straps-org.sessions').confirm(ctx, "
  .. "{ 'Edit a.org?', 'It is protected' }, { 'yes', 'no' }) or 'none' end", { capability = "read" })
_G.held = {}
function _G.reply(request, ctx)
  if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  table.insert(_G.requests, { session = ctx.bufnr, messages = request.messages, model = ctx.model })
  local list = _G.replies[ctx.bufnr] or _G.replies.any or {}
  local next_one = table.remove(list, 1) or { text = "end" }
  if next_one.hold then
    ctx.await(function(done)
      _G.held[ctx.bufnr] = function() _G.held[ctx.bufnr] = nil done() end
      ctx.on_cancel(function() done() end)
    end)
    if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  end
  if next_one.fail then error(next_one.fail == true and "the provider failed" or next_one.fail, 0) end
  local content = { { type = "text", text = next_one.text or "working" } }
  for index, call in ipairs(next_one.calls or {}) do
    content[#content + 1] = { type = "tool_use", id = ("t%d_%d"):format(#_G.requests, index), name = call[1], input = call[2] or vim.empty_dict() }
  end
  local usage = next_one.usage
  return { content = content, stop_reason = next_one.calls and "tool_use" or "end_turn",
    usage = usage and { input_tokens = usage[1], cache_read_input_tokens = 0, cache_creation_input_tokens = 0, output_tokens = usage[2] } }
end
function _G.child_of(session, text)
  local child = state.new_session({ subagent = true })
  vim.b[child].straps_parent = session
  registry.ensure_scope(child, session)
  if text then state.seed_user(child, text) end
  return child
end
function _G.act(name) return actions.guard(function() return agents[name](actions.context()) end) end
function _G.idle()
  return vim.wait(2500, function()
    return vim.iter(records.all()):all(function(record) return not record.is_busy and not loop.running(record.session) end)
  end, 5)
end
function _G.asked()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local config = vim.api.nvim_win_get_config(win)
    if config.relative ~= "" and config.zindex == 70 then return win, config end
  end
end
function _G.clock_at(hour, minute)
  wall_at(hour, minute)
  require("straps-org.clock").ticks = function() return hour * 3600 + (minute or 0) * 60 end
end
function _G.wall_at(hour, minute)
  require("straps-org.clock").now = function() return { year = 2026, month = 12, day = 26, hour = hour, minute = minute or 0 } end
end
_G.clock_at(10)
_G.ready = false
require("straps-org.index").refresh(function() _G.ready = true end)
vim.wait(2000, function() return _G.ready end, 1)
]==]

local function begin(folder, options)
  options = options or {}
  local child = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(110, 40)
  children[#children + 1] = child
  folder = folder or vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. vim.fs.basename(vim.fn.tempname())
  child.lua(PREPARE, straps, folder, options.early, options.states)
  local N = { child = child, folder = folder, lua = child.lua }

  function N.put(name, text) vim.fn.writefile(vim.split(text, "\n"), folder .. "/" .. name) end
  function N.get(name) return table.concat(vim.fn.readfile(folder .. "/" .. name), "\n") end
  function N.open(name, text, line)
    if text then N.put(name, text) end
    child.lua([[
      vim.cmd("silent! only! | silent edit! " .. vim.fn.fnameescape((...)))
      vim.bo.filetype = "org"
      require("straps-org.view").attach(0)
      require("straps-org.index").fresh((...))
    ]], folder .. "/" .. name)
    child.at(line or 1)
  end
  function N.act(name) child.lua("act(...)", name) end
  function N.question()
    return child.lua([[
      local win = asked()
      return win and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n") or false
    ]])
  end
  function N.ready()
    local ok = child.lua([[return vim.wait(1500, function()
    local win, config = asked()
    return win ~= nil and #(config.footer or {}) > 1
  end, 5)]])
    if not ok then error("no question is ready: " .. vim.inspect(child.notices()), 2) end
  end
  function N.key(key)
    N.ready()
    child.keys(key)
    child.settle()
  end
  function N.yes(key)
    for _ = 1, 200 do
      N.ready()
      local is_whole = child.lua("return vim.wait(150, function() return vim.inspect(select(2, asked()).footer):find('show the rest', 1, true) == nil end, 5)")
      N.key(key or "y")
      if is_whole then return end
    end
    error("the text of the question has no end")
  end
  function N.give()
    N.act("assign")
    N.yes()
    return child.lua("local all = records.all() return all[1] and all[1].session")
  end
  function N.idle() T.eq(true, child.lua("return idle()")) end
  function N.saw(text)
    local list = child.notices()
    for _, each in ipairs(list) do if each:find(text, 1, true) then return end end
    error(("no message has %q: %s"):format(text, vim.inspect(list)), 2)
  end
  function N.has(name, text)
    local all = N.get(name)
    if not all:find(text, 1, true) then error(("%q is not in:\n%s"):format(text, all), 2) end
  end
  function N.lacks(name, text)
    local all = N.get(name)
    if all:find(text, 1, true) then error(("%q is in:\n%s"):format(text, all), 2) end
  end
  function N.plain(name)
    return (N.get(name):gsub("(:AGENT%u*:%s+[^\n]-) %w%w%w%w\n", "%1 ????\n"):gsub("(:AGENT_LAST:%s+[^\n]-) %w%w%w%w\n", "%1 ????\n"))
  end
  return N
end

local N = begin()
local count = 0
local function test(name, body)
  T.test(name, function()
    N.lua([=[
      if next(held) then for _, each in pairs(held) do each() end end
      for _, record in ipairs(records.all()) do sessions.stop(record.session) end
      idle()
      for _, record in ipairs(records.all()) do records.close(record.session) end
      requests, replies, ran, held = {}, {}, {}, {}
      seen_by(nil)
      clock_at(10)
      vim.cmd("silent! only! | enew!")
    ]=])
    N.child.keys("<C-\\><C-n>")
    N.child.notices()
    count = count + 1
    body(("org/f%d.org"):format(count))
  end)
end

local ONE = "* TODO Fix login\n:PROPERTIES:\n:ID: %s\n:END:\nThe button\ndoes nothing.\n* Other"

test("a heading without an ID is given to an agent, and the run ends normally", function(file)
  N.open(file, "* TODO Fix login\nThe button\ndoes nothing.\n* Other")
  N.lua("replies.any = { { usage = { 30, 5 }, hold = true } }")
  N.act("assign")
  local shown = N.question()
  T.eq(0, N.lua("return #requests"))
  T.eq(true, N.get(file):find("AGENT", 1, true) == nil)
  N.yes()
  T.eq(true, N.lua("return vim.wait(1000, function() return #requests == 1 end, 5)"))
  local text = N.get(file)
  local id = text:match(":ID: +(%S+)")
  T.eq(true, text:match(":AGENT: +Fix login %w%w%w%w\n") ~= nil)
  N.has(file, "CLOCK: [2026-12-26 Sat 10:00]\n")
  T.eq({ "running", "nil", { requests = 0, input = 0, output = 0 }, true },
    N.lua("local now = agents.of(...) return { now.phase, tostring(now.request), now.usage, now.complete }", id))
  local sent = N.lua("local content = requests[1].messages[1].content return type(content) == 'string' and content or content[#content].text")
  T.eq(("Work on this heading of the Org file %s. Its ID is %s.\n\n* TODO Fix login\nThe button\ndoes nothing."):format(N.folder .. "/" .. file, id), sent)
  T.eq(sent, shown:match("This text is sent, 5 lines:\n(.*)$"))
  T.eq(true, N.lua("return sessions.seconds(agents.of(...).session) ~= nil", id))
  N.lua("clock_at(10, 25) for _, each in pairs(held) do each() end")
  N.idle()
  local plain = N.plain(file):gsub(vim.pesc(id), "ID")
  T.eq([[* TODO Fix login
:PROPERTIES:
:ID: ID
:AGENT: Fix login ????
:AGENT_REQUESTS: 1
:AGENT_INPUT_TOKENS: 30
:AGENT_OUTPUT_TOKENS: 5
:END:
:LOGBOOK:
CLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 10:25] =>  0:25
:END:
The button
does nothing.
* Other]], plain)
  T.eq({ "finished", { requests = 1, input = 30, output = 5 }, true },
    N.lua("local now = agents.of(...) return { now.phase, now.usage, records.of_id(...).clock_start == nil }", id))
end)

local function hold(more) return vim.tbl_extend("force", { usage = { 30, 5 }, hold = true }, more or {}) end
local function let_go(from) (from or N).lua("for _, each in pairs(vim.tbl_extend('force', {}, held)) do each() end") end
local function started(from) T.eq(true, (from or N).lua("return vim.wait(1500, function() return next(held) ~= nil end, 5)")) end
local function queue(list, from) (from or N).lua("replies.any = ...", list) end

test("setup loads neither this module nor what only it and the tools need, and the tools are there", function()
  T.eq({ {}, true, true }, N.lua("return { loaded_early, registry.get('tool.org_read') ~= nil, registry.get('tool.org_update') ~= nil }"))
end)

test("a tool that starts is told to the drawing", function(file)
  N.open(file, ONE:format("k1"))
  N.lua([=[
    _G.works = {}
    vim.api.nvim_create_autocmd("User", { pattern = "StrapsOrgAgent", callback = function(event)
      local kind = sessions.work(event.data.session)
      if kind then table.insert(_G.works, event.data.id .. " " .. kind) end
    end })
  ]=])
  queue({ { calls = { { "shell" } } }, {} })
  local session = N.give()
  N.idle()
  T.eq(true, vim.tbl_contains(N.lua("return works"), "k1 exec"))
  N.lua("agents.release(actions.context()) vim.wait(1000, function() return #records.all() == 0 end, 5)")
  N.lua("vim.v.errmsg = ''")
  queue({ { calls = { { "shell" } } }, {} })
  N.lua("local session = ... sessions.run(session, 'more') vim.wait(1000, function() return not loop.running(session) end, 5) vim.wait(50)", session)
  T.eq({ 2, "" }, N.lua("return { #ran, vim.v.errmsg }"))
end)

test("the name of a tool in TOOLS is shown as written, and the warning goes by its kind", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:TOOLS: look shell\n:END:")
  N.act("assign")
  T.eq(true, N.question():find("Tools     look, shell\n", 1, true) ~= nil)
  T.eq(true, N.question():find("exec is allowed", 1, true) ~= nil)
  N.key("n")
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:TOOLS: look\n:END:")
  N.act("assign")
  T.eq(true, N.question():find("exec is allowed", 1, true) == nil)
  N.key("n")
end)

test("with a classifier in auto mode TOOLS can allow lua, and the question warns about it", function(file)
  N.lua("package.loaded['straps_classifier'] = { installed = true, effective = function() return { best_effort = { auto = true } } end }")
  local rest = " can read and change files, use the network and start other programs, and these limits do not hold for them"
  for _, case in ipairs({
    { ":TOOLS: look lua", "Tools     look, lua\n", "lua is allowed. Lua code" .. rest },
    { ":TOOLS: exec lua", "Tools     exec, lua\n", "exec and lua are allowed. Shell commands and Lua code" .. rest },
    { ":TOOLS: exec", "Tools     exec\n", "exec is allowed. A shell command" .. rest },
    { ":BUDGET: 500", "Tools     all except define\n", "exec and lua are allowed. Shell commands and Lua code" .. rest },
  }) do
    N.open(file, "* TODO Fix login\n:PROPERTIES:\n" .. case[1] .. "\n:END:")
    N.act("assign")
    local shown = N.question()
    T.eq({ case[1], true, true }, { case[1], shown:find(case[2], 1, true) ~= nil, shown:find(case[3], 1, true) ~= nil })
    N.key("n")
  end
  N.lua("package.loaded['straps_classifier'] = nil")
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:BUDGET: 500\n:END:")
  N.act("assign")
  T.eq(true, N.question():find("Tools     all except lua and define\n", 1, true) ~= nil)
  N.key("n")
end)

test("a refused, failed or stopped run is written with a note, and the clock closes", function(file)
  N.open(file, ONE:format("e1"))
  queue({ { fail = true } })
  N.give()
  N.idle()
  T.eq("failed", N.lua("return agents.of('e1').phase"))
  N.has(file, "The run of the agent Fix login")
  N.has(file, "failed: the provider failed\n")
  N.has(file, "10:00] =>  0:00")
  N.child.notices()
  N.open(file, ONE:format("e2"))
  queue({ hold() })
  N.give()
  started()
  N.act("stop")
  N.idle()
  T.eq("stopped", N.lua("return agents.of('e2').phase"))
  N.has(file, "was stopped")
  N.has(file, "=>  0:00")
  N.open(file, ONE:format("e4"))
  queue({ hold() })
  N.give()
  started()
  N.lua("loop.user_stop(agents.of('e4').session)")
  N.idle()
  T.eq("stopped", N.lua("return agents.of('e4').phase"))
  N.act("stop")
  N.saw("does not run")
end)

test("a run that does not start after the edit is a failed run", function(file)
  N.open(file, ONE:format("e3"))
  N.lua("local usual = sessions.run sessions.run = function() sessions.run = usual return nil, 'not today' end")
  N.give()
  N.idle()
  T.eq({ "failed", 0 }, { N.lua("return agents.of('e3').phase"), N.lua("return #requests") })
  N.has(file, "failed: not today")
  N.lacks(file, "was stopped")
  N.has(file, "=>  0:00")
  N.saw("the run did not start: not today")
end)

test("a budget stops the run before the next turn, and holds after a release", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: b1\n:BUDGET: 50\n:END:\nText")
  queue({ { calls = { { "look" } }, usage = { 30, 5 } }, { calls = { { "look" } }, usage = { 30, 5 } }, { usage = { 30, 5 } } })
  local session = N.give()
  N.idle()
  T.eq({ "stopped", { requests = 2, input = 60, output = 10 }, false, "budget" },
    N.lua("local now = agents.of('b1') return { now.phase, now.usage, now.complete, records.of_id('b1').reason }"))
  N.has(file, "because the budget of 50 tokens is used up")
  N.has(file, ":AGENT_INPUT_TOKENS: 60\n")
  N.act("release")
  N.lua("vim.wait(1000, function() return #records.all() == 0 end, 5)")
  N.has(file, ":AGENT_LAST: Fix login")
  N.lacks(file, ":AGENT:")
  T.eq("the budget of 50 tokens is used up", N.lua("return select(2, sessions.run(..., 'more'))", session))
end)

test("a budget that the last response crosses leaves the run finished, and counts after a release", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: b2\n:BUDGET: 50\n:END:\nText")
  queue({ { usage = { 30, 5 } }, { usage = { 30, 5 } }, { usage = { 30, 5 } } })
  local session = N.give()
  N.idle()
  N.act("release")
  N.lua("vim.wait(1000, function() return #records.all() == 0 end, 5)")
  T.eq({ true, 2, 70, "the budget of 50 tokens is used up" }, N.lua([[
    local session = ...
    local first = sessions.run(session, "more")
    vim.wait(1500, function() return not loop.running(session) end, 5)
    vim.wait(20)
    return { first, #requests, limits.spent(session), (select(2, sessions.run(session, "again"))) }
  ]], session))
  N.lacks(file, ":AGENT_INPUT_TOKENS: 60")
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: b3\n:BUDGET: 20\n:END:\nText")
  queue({ { usage = { 30, 5 } } })
  N.give()
  N.idle()
  T.eq("finished", N.lua("return agents.of('b3').phase"))
end)

test("two runs in one session add to the values of the heading, each with its clock line", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: u1\n:AGENT_REQUESTS: 4\n:AGENT_INPUT_TOKENS: 100\n:AGENT_OUTPUT_TOKENS: 7\n:END:\nText")
  queue({ { usage = { 30, 5 } }, hold() })
  local session = N.give()
  N.idle()
  N.has(file, ":AGENT_REQUESTS: 5\n:AGENT_INPUT_TOKENS: 130\n:AGENT_OUTPUT_TOKENS: 12\n")
  N.lua("clock_at(11) assert(sessions.run(..., 'and now this'))", session)
  started()
  T.eq(true, N.lua([[return vim.wait(1000, function()
    local start = records.of_id("u1").clock_start
    return start ~= nil and start.hour == 11
  end, 5)]]))
  N.has(file, "CLOCK: [2026-12-26 Sat 11:00]\n")
  N.lua("clock_at(11, 30)")
  let_go()
  N.idle()
  N.has(file, "CLOCK: [2026-12-26 Sat 11:00]--[2026-12-26 Sat 11:30] =>  0:30")
  N.has(file, ":AGENT_REQUESTS: 6\n:AGENT_INPUT_TOKENS: 160\n:AGENT_OUTPUT_TOKENS: 17\n")
end)

test("a run that ends before its start is written still gets a whole clock line", function(file)
  N.open(file, ONE:format("u2"))
  local session = N.give()
  N.idle()
  N.child.keys("i")
  queue({ { usage = { 30, 5 } } })
  N.lua([[
    clock_at(12)
    local session = ...
    sessions.run(session, "more")
    vim.wait(1500, function() return not loop.running(session) end, 5)
  ]], session)
  N.lacks(file, "12:00")
  T.eq(true, N.lua("return records.of_id('u2').is_busy"))
  N.child.keys("<Esc>")
  N.idle()
  N.has(file, "CLOCK: [2026-12-26 Sat 12:00]--[2026-12-26 Sat 12:00]")
end)

test("the start is one undo step", function(file)
  N.open(file, "* TODO Fix login\nText")
  queue({ hold() })
  N.give()
  started()
  N.has(file, ":AGENT:")
  N.child.keys("u")
  T.eq("* TODO Fix login\nText", N.child.text())
  let_go()
  N.lua("vim.wait(200)")
  T.eq(1, N.lua("return #records.all()"))
  N.lua("vim.cmd('silent write')")
  N.idle()
  T.eq(0, N.lua("return #records.all()"))
  T.eq("* TODO Fix login\nText", N.child.text())
end)

test("the result waits while the user types, and nothing is lost", function(file)
  N.open(file, ONE:format("t1"), 6)
  queue({ hold() })
  N.give()
  started()
  N.child.keys("Go")
  N.child.keys("typed")
  let_go()
  N.lua("vim.wait(300)")
  T.eq(true, N.child.text():find("AGENT_REQUESTS", 1, true) == nil)
  T.eq({ "finished", true }, N.lua("return { agents.of('t1').phase, records.of_id('t1').is_busy }"))
  N.child.keys(" more<Esc>")
  N.idle()
  T.eq(true, N.child.text():find("typed more", 1, true) ~= nil)
  T.eq(true, N.child.text():find(":AGENT_REQUESTS: 1", 1, true) ~= nil)
end)

test("a result that cannot be written is tried again after a save", function(file)
  N.open(file, ONE:format("w1"))
  queue({ hold() })
  N.give()
  started()
  N.lua("local path = folder .. '/' .. ... vim.cmd('enew | bwipeout! ' .. vim.fn.bufnr(path)) assert(vim.uv.fs_chmod(path, 292))", file)
  let_go()
  N.lua("vim.wait(200)")
  N.saw("the result is not written yet")
  N.lacks(file, "AGENT_REQUESTS")
  T.eq(true, N.lua("return records.of_id('w1').is_busy"))
  N.lua("vim.cmd('silent write! ' .. folder .. '/other/x') vim.wait(200)")
  T.eq({}, vim.tbl_filter(function(each) return each:find("not written yet", 1, true) ~= nil end, N.child.notices()))
  N.lua("assert(vim.uv.fs_chmod(folder .. '/' .. ..., 420)) vim.cmd('silent write! ' .. folder .. '/other/x')", file)
  N.idle()
  N.has(file, "AGENT_REQUESTS: 1")
end)

test("a run that ends without an event is found, and written", function(file)
  N.open(file, ONE:format("x1"))
  queue({ hold() })
  local session = N.give()
  started()
  N.lua("local session = ... vim.o.eventignore = 'User' loop.stop(session) vim.wait(1000, function() return not loop.running(session) end, 5) vim.o.eventignore = ''", session)
  T.eq("running", N.lua("return agents.of('x1').phase"))
  for _ = 1, 3 do N.lua("vim.wait(2500, function() return not records.of_id('x1').is_busy end, 5)") end
  T.eq({ "failed", false }, N.lua("return { agents.of('x1').phase, records.of_id('x1').is_busy }"))
  N.has(file, "=>  0:00")
end)

test("a wiped session ends its run, and the heading can go on in a new one", function(file)
  N.open(file, ONE:format("x2"))
  queue({ hold() })
  local session = N.give()
  started()
  N.lua("vim.api.nvim_buf_delete(..., { force = true })", session)
  for _ = 1, 3 do N.lua("vim.wait(2500, function() return not records.of_id('x2').is_busy end, 5)") end
  T.eq(false, N.lua("return records.of_id('x2').is_busy"))
  N.has(file, "=>  0:00")
  N.act("open")
  N.saw("is not open in this Neovim")
  N.act("continue")
  T.eq(true, N.question():find("Session   a new one", 1, true) ~= nil)
  N.yes()
  N.idle()
  T.eq({ "finished", true }, N.lua("local now = agents.of('x2') return { now.phase, now.session ~= ... }", session))
end)

local function running(id, file)
  N.open(file, ONE:format(id))
  queue({ hold() })
  N.give()
  started()
end

test("a renamed or moved heading is followed by its ID", function(file)
  running("m1", file)
  N.lua([[
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    lines[1] = "* TODO Another title"
    table.insert(lines, 1, "* First")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.cmd("silent write")
  ]])
  let_go()
  N.idle()
  N.has(file, "* First\n* TODO Another title\n:PROPERTIES:\n:ID: m1\n:AGENT: Fix login")
  N.has(file, "AGENT_REQUESTS: 1")
end)

test("a heading that moved to another file is followed there, and the agent gets no right to that file", function(file)
  running("m2", file)
  local other = "org/archive-" .. vim.fs.basename(file)
  N.lua([[
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    vim.fn.writefile(vim.list_slice(lines, 1, #lines - 1), folder .. "/" .. ...)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { lines[#lines] })
    vim.cmd("silent write")
    require("straps-org.index").refresh()
    vim.wait(1000, function() return require("straps-org.index").status().complete and #require("straps-org.index").find_id("m2") > 0 end, 5)
  ]], other)
  let_go()
  N.idle()
  N.has(other, "AGENT_REQUESTS: 1")
  N.has(other, "=>  0:00")
  N.lacks(file, "AGENT")
  T.eq({ N.folder .. "/" .. other, "files" }, N.lua([[
    local record = records.of_id("m2")
    return { record.file, paths.writable(record.file, { kind = "agent", session = record.session }).rule }
  ]]))
end)

test("a deleted heading gets one message with the usage", function(file)
  running("m3", file)
  N.lua("vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) vim.cmd('silent write')")
  N.child.notices()
  let_go()
  N.idle()
  local list = vim.tbl_filter(function(each) return each:find("Fix login", 1, true) ~= nil end, N.child.notices())
  T.eq({ [=[Org: "Fix login": the heading is gone, so its usage was not written: 1 requests, 30 tokens in and 5 out. The assignment has ended. If the heading is in another file now, its clock line from [2026-12-26 Sat 10:00] is open there]=] }, list)
  T.eq(0, N.lua("return #records.all()"))
  T.eq("* Other", N.get(file))
end)

test("an assignment does not end while not all files are read", function(file)
  running("m3u", file)
  N.lua("vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) vim.cmd('silent write')")
  N.child.notices()
  N.lua([=[
    local index = require("straps-org.index")
    _G.old_status = index.status
    index.status = function() return vim.tbl_extend("force", _G.old_status(), { complete = false }) end
  ]=])
  let_go()
  N.lua("vim.wait(500)")
  local said = table.concat(N.child.notices(), "\n")
  local count = N.lua("require('straps-org.index').status = _G.old_status return #records.all()")
  T.eq({ 1, true, false }, { count, said:find("so its result waits", 1, true) ~= nil, said:find("heading is gone", 1, true) ~= nil })
  N.lua("require('straps-org.index').refresh() vim.wait(1000, function() return #records.all() == 0 end, 5)")
  N.saw("the heading is gone, so its usage was not written")
end)

local function unread_until_refresh()
  N.lua([=[
    local index = require("straps-org.index")
    local status, refresh = index.status, index.refresh
    index.status = function() return vim.tbl_extend("force", status(), { complete = false }) end
    index.refresh = function(done)
      index.status, index.refresh = status, refresh
      if _G.on_refresh then _G.on_refresh() end
      refresh(done)
    end
  ]=])
end

local COPY = [=[
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  for _, name in ipairs({ ... }) do vim.fn.writefile(vim.list_slice(lines, 1, #lines - 1), folder .. "/" .. name) end
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { lines[#lines] })
  vim.cmd("silent write")
]=]

test("a result is not written into the first copy while another file is not read", function()
  running("two1", "other/two.org")
  N.lua(COPY, "org/copy-one.org", "org/copy-two.org")
  N.lua("vim.cmd('silent split ' .. folder .. '/org/copy-one.org') vim.wait(100)")
  unread_until_refresh()
  N.child.notices()
  let_go()
  N.idle()
  N.saw("nothing was written, because the heading is in several files now")
  N.lacks("org/copy-one.org", "AGENT_REQUESTS")
  N.lacks("org/copy-two.org", "AGENT_REQUESTS")
  N.lua("vim.cmd('close') for _, name in ipairs({ 'one', 'two' }) do vim.fn.delete(folder .. '/org/copy-' .. name .. '.org') end")
end)

test("a setup() between the reading and the writing starts another reading, and the result is written", function(file)
  running("again1", file)
  N.lua(COPY, "org/again-moved.org")
  N.child.notices()
  N.lua([=[
    local index = require("straps-org.index")
    local refresh = index.refresh
    local function setup() require("straps-org").setup({ files = { folder .. "/org" }, notes = folder .. "/org/notes.org", notebooks = folder .. "/books",
      prefix = ",", agents = { models = { "small" } } }) end
    index.refresh = function(done)
      index.refresh = refresh
      refresh(function(...)
        done(...)
        setup()
      end)
    end
    setup()
  ]=])
  let_go()
  N.idle()
  N.has("org/again-moved.org", "AGENT_REQUESTS: 1")
  for _, each in ipairs(N.child.notices()) do T.eq(nil, each:find("its result waits", 1, true)) end
  N.lua("vim.fn.delete(folder .. '/org/again-moved.org')")
end)

test("a result waits without more readings when the reading fails", function(file)
  running("again2", file)
  N.lua(COPY, "org/again-moved.org")
  N.child.notices()
  N.lua([=[
    local index, links = require("straps-org.index"), require("straps-org.links")
    _G.usual_prepare, _G.usual_refresh, _G.readings = links.prepare, index.refresh, 0
    links.prepare = function() error("the reading broke") end
    index.refresh = function(done) _G.readings = _G.readings + 1 return _G.usual_refresh(done) end
    require("straps-org").setup({ files = { folder .. "/org" }, notes = folder .. "/org/notes.org", notebooks = folder .. "/books", prefix = ",",
      agents = { models = { "small" } } })
  ]=])
  let_go()
  N.lua("vim.wait(1500)")
  local readings = N.lua("require('straps-org.links').prepare = usual_prepare require('straps-org.index').refresh = usual_refresh return readings")
  N.saw("so its result waits")
  T.eq(1, readings)
  N.lua("require('straps-org.index').refresh()")
  N.idle()
  N.has("org/again-moved.org", "AGENT_REQUESTS: 1")
  N.lua("vim.fn.delete(folder .. '/org/again-moved.org')")
end)

test("done in another file ends the assignment also while not all files are read", function()
  N.open("other/three.org", ONE:format("three1"))
  N.give()
  N.idle()
  N.lua(COPY, "org/three-moved.org")
  N.lua("vim.cmd('silent edit ' .. folder .. '/org/three-moved.org') vim.bo.filetype = 'org'")
  N.child.at(1)
  unread_until_refresh()
  N.lua("_G.waits = 0 local index = require('straps-org.index') _G.old_wait = index.wait index.wait = function() _G.waits = _G.waits + 1 return _G.old_wait() end")
  N.lua("require('straps-org.actions').run('state', 'DONE')")
  T.eq(true, N.lua("return vim.wait(1500, function() return require('straps-org.records').of_id('three1') == nil end, 5)"))
  T.eq(0, N.lua("require('straps-org.index').wait = _G.old_wait return _G.waits"))
  N.lua("vim.cmd('enew!') vim.fn.delete(folder .. '/org/three-moved.org')")
end)

test("a heading that was deleted from a closed file outside the Org files is reported too", function()
  local file = "other/closed.org"
  running("m7", file)
  N.lua("local path = folder .. '/' .. ... vim.cmd('enew | bwipeout! ' .. vim.fn.bufnr(path)) vim.fn.writefile({ '* Other' }, path)", file)
  N.child.notices()
  let_go()
  N.idle()
  N.saw("the heading is gone, so its usage was not written: 1 requests")
end)

test("a clock line with another start is closed, and never before its start", function(file)
  running("m8", file)
  N.put(file, (N.get(file):gsub("10:00%]", "09:00]")))
  N.lua("vim.cmd('silent edit!')")
  let_go()
  N.idle()
  N.has(file, "CLOCK: [2026-12-26 Sat 09:00]--[2026-12-26 Sat 10:00] =>  1:00")
  N.has(file, "AGENT_REQUESTS: 1")
  running("m9", file)
  N.put(file, (N.get(file):gsub("10:00%]", "10:30]")))
  N.lua("vim.cmd('silent edit!') clock_at(10, 20)")
  let_go()
  N.idle()
  N.has(file, "CLOCK: [2026-12-26 Sat 10:30]--[2026-12-26 Sat 10:30] =>  0:00")
end)

test("a heading that is twice in its file is not written, and both lines are named", function(file)
  running("m4", file)
  N.lua([[
    local lines = vim.api.nvim_buf_get_lines(0, 0, -2, false)
    vim.api.nvim_buf_set_lines(0, -1, -1, false, lines)
    vim.cmd("silent write")
  ]])
  N.child.notices()
  local before = N.get(file)
  let_go()
  N.idle()
  T.eq(before, N.get(file))
  N.saw("because lines 1 and 12 of")
end)

test("with a copy in another file the recorded file counts", function(file)
  running("m5", file)
  local copy = "org/copy-" .. vim.fs.basename(file)
  N.put(copy, N.get(file))
  N.lua("require('straps-org.index').refresh() vim.wait(1000, function() return #require('straps-org.index').find_id('m5') == 2 end, 5)")
  let_go()
  N.idle()
  N.has(file, "AGENT_REQUESTS: 1")
  N.lacks(copy, "AGENT_REQUESTS")
end)

test("a heading without its agent, or with another one, is not written", function(file)
  for number, change in ipairs({ { ":AGENT:.-\n", "" }, { ":AGENT:.-\n", ":AGENT: Somebody else\n" } }) do
    running("m6" .. number, file)
    N.put(file, (N.get(file):gsub(change[1], change[2])))
    N.lua("vim.cmd('silent edit!')")
    N.child.notices()
    local before = N.get(file)
    let_go()
    N.idle()
    T.eq(before, N.get(file))
    N.saw("the heading has lost its agent or has another one now. Used: 1 requests, 30 tokens in and 5 out")
  end
end)

test("the message about a result that is not written waits, and a refusal comes at once", function(file)
  running("kd1", file)
  N.put(file, (N.get(file):gsub(":AGENT:.-\n", "")))
  N.lua("vim.cmd('silent edit!')")
  T.eq({ "show", 1 }, N.child.kind("the heading has lost its agent", function()
    let_go()
    N.idle()
  end))
  N.open(file, "* TODO Plain")
  T.eq({ "answer", 1 }, N.child.kind("no agent works on this heading", function() N.act("release") end))
end)

test("a change between the question and the start asks again", function(file)
  N.open(file, "* Above\n** TODO Fix login\n:PROPERTIES:\n:ID: q1\n:END:\nText", 2)
  local function changed(from, to, now)
    N.lua([[
      local name, from, to = ...
      local buf = vim.fn.bufnr(folder .. "/" .. name)
      local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):gsub(from, to)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n"))
      vim.api.nvim_buf_call(buf, function() vim.cmd("silent write") end)
    ]], file, from, to)
    N.yes()
    N.ready()
    T.eq(true, N.question():find("changed since the question, so nothing was started yet", 1, true) ~= nil)
    T.eq(true, N.question():find(now, 1, true) ~= nil)
    N.lacks(file, "AGENT")
  end
  N.act("assign")
  N.ready()
  changed("Text", "Other text", "\nOther text")
  changed("%* Above\n", "* Above\n:PROPERTIES:\n:TOOLS: read\n:END:\n", "Tools     read")
  N.lua("vim.cmd('cd ' .. folder .. '/other')")
  N.yes()
  N.ready()
  T.eq(true, N.question():find("Directory " .. N.folder .. "/other", 1, true) ~= nil)
  N.lua("vim.cmd('cd ' .. folder)")
  N.yes()
  N.key("n")
  T.eq({ 0, 0 }, N.lua("return { #requests, #records.all() }"))
  N.lacks(file, "AGENT")
end)

test("limits that change while the session is made ask again and leave no session", function(file)
  N.open(file, "* Above\n** TODO Fix login\n:PROPERTIES:\n:ID: q2\n:END:\nText", 2)
  local before = N.lua([[
    local name, usual = ..., sessions.create
    sessions.create = function(...)
      sessions.create = usual
      local out = usual(...)
      local buf = vim.fn.bufnr(folder .. "/" .. name)
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "* Above", ":PROPERTIES:", ":BUDGET: 9", ":END:" })
      vim.api.nvim_buf_call(buf, function() vim.cmd("silent write") end)
      return out
    end
    return #vim.fn.readdir("sessions")
  ]], file)
  N.act("assign")
  N.yes()
  N.ready()
  T.eq(true, N.question():find("Budget    9 tokens", 1, true) ~= nil)
  N.key("n")
  T.eq({ before, 0, 0 }, N.lua("return { #vim.fn.readdir('sessions'), #requests, #records.all() }"))
  N.lacks(file, "AGENT")
end)

local REFUSE = [[
  local edit = require("straps-org.edit")
  local usual = edit.apply
  edit.apply = function(request, done)
    if request.actor.kind ~= "user" then return usual(request, done) end
    edit.apply = usual
    done({ ok = false, reason = "disk_changed", message = "the file changed on disk" })
  end
]]

test("a refused start edit takes everything back", function()
  local file = "other/refused.org"
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: r1\n:BUDGET: 90\n:END:\nText")
  local before = N.lua("return #vim.fn.readdir('sessions')")
  N.lua([[
    local create = sessions.create
    sessions.create = function(...)
      sessions.create = create
      _G.made = create(...)
      return _G.made
    end
  ]] .. REFUSE)
  N.act("assign")
  N.yes()
  N.saw("nothing was started: the file changed on disk")
  T.eq({ before, 0, 0, true, "refuse", false }, N.lua([[return { #vim.fn.readdir("sessions"), #requests, #records.all(), limits.of(made) == nil,
    paths.writable(folder .. "/other/refused.org", { kind = "agent", session = made }).decision, vim.api.nvim_buf_is_valid(made) }]]))
  N.lacks(file, "AGENT")
  local session = N.give()
  N.idle()
  T.eq("attached", N.lua("return paths.writable(folder .. '/other/refused.org', { kind = 'agent', session = ... }).rule", session))
  N.put(file, (N.get(file):gsub(":BUDGET: 90", ":BUDGET: 80")))
  N.lua("vim.cmd('silent edit!') _G.old, _G.old_record = limits.of(...), records.of_id('r1') " .. REFUSE, session)
  N.act("continue")
  N.yes()
  T.eq({ true, 90, true, "attached", true }, N.lua([[return { limits.of(...) == old, limits.of(...).budget, records.of_id("r1") == old_record,
    paths.writable(folder .. "/other/refused.org", { kind = "agent", session = ... }).rule, agents.of("r1") ~= nil }]], session))
  queue({ { usage = { 1, 1 } } })
  N.lua("assert(sessions.run(..., 'go on'))", session)
  N.idle()
  N.has(file, ":AGENT_REQUESTS: 1\n")
  N.act("continue")
  N.yes()
  N.idle()
  T.eq({ 80, session, "attached" }, N.lua("return { limits.of(...).budget, agents.of('r1').session, "
    .. "paths.writable(folder .. '/other/refused.org', { kind = 'agent', session = ... }).rule }", session))
  queue({ { usage = { 1, 1 } } })
  N.lua("assert(sessions.run(..., 'go on'))", session)
  N.idle()
  T.eq(2, N.lua("return limits.spent(...)", session))
  N.act("release")
  N.lua("vim.wait(1000, function() return #records.all() == 0 end, 5)")
  T.eq("refuse", N.lua("return paths.writable(folder .. '/other/refused.org', { kind = 'agent', session = ... }).decision", session))
end)

test("a heading, its parents and its children have one agent", function(file)
  N.open(file, "* TODO Above\n** TODO Middle\n:PROPERTIES:\n:ID: p1\n:END:\n*** TODO Below", 2)
  queue({ hold() })
  N.give()
  started()
  N.act("assign")
  N.saw("an agent works on this heading already")
  N.act("continue")
  N.saw("an agent works on this heading already")
  local function last() return N.lua("return vim.api.nvim_buf_line_count(0)") end
  N.child.at(1)
  N.act("assign")
  N.saw([[the child "Middle" has an agent]])
  N.child.at(last())
  N.act("assign")
  N.saw([[the parent "Middle" has an agent]])
  N.put(file, (N.get(file):gsub(":AGENT:.-\n", "")))
  N.lua("vim.cmd('silent edit!')")
  N.child.at(1)
  N.act("assign")
  N.saw([[the child "Middle" has an agent]])
  N.child.at(2)
  N.act("assign")
  N.saw("an agent works on this heading already")
  T.eq(false, N.question())
  let_go()
  N.idle()
end)

test("a heading with an agent, a clock or bad limits is refused, and a file that agents cannot edit", function(file)
  for _, each in ipairs({
    { "* A\n:PROPERTIES:\n:AGENT: x\n:END:", "this heading has an agent already" },
    { "* A\nCLOCK: [2026-12-26 Sat 09:00]", "stop the clock first" },
    { "* A\n:PROPERTIES:\n:TOOLS: read define\n:END:", "TOOLS cannot allow define" },
    { "* A\n:PROPERTIES:\n:TOOLS: read lua\n:END:",
      "TOOLS allows lua, which can change these limits, so each call needs a check, and straps-classifier is not installed" },
    { "* A\n:PROPERTIES:\n:MODEL: huge\n:END:", "is not in the option agents.models" },
  }) do
    N.open(file, each[1])
    N.act("assign")
    N.saw(each[2])
    T.eq(false, N.question())
  end
  N.lua([[
    local file = assert(io.open(folder .. "/org/latin.org", "wb"))
    file:write("* A\nna\239ve\n")
    file:close()
  ]])
  N.open("org/latin.org")
  N.act("assign")
  T.eq(false, N.question())
  N.saw("latin.org")
  N.open(file, "* A\nText")
  N.child.keys("Ax<Esc>")
  N.act("assign")
  N.saw("unsaved changes")
end)

test("a release during a run waits for its end", function(file)
  running("l1", file)
  N.lua([=[
    local edit = require("straps-org.edit")
    local usual = edit.apply
    _G.edits = 0
    edit.apply = function(...) _G.edits = _G.edits + 1 return usual(...) end
  ]=])
  N.act("release")
  N.saw("released when the run ends")
  N.lua("vim.wait(100)")
  N.has(file, ":AGENT:")
  T.eq(0, N.lua("return edits"))
  let_go()
  T.eq(true, N.lua("return vim.wait(1500, function() return #records.all() == 0 end, 5)"))
  T.eq(1, N.lua("return edits"))
  N.has(file, ":AGENT_LAST: Fix login")
  N.lacks(file, ":AGENT:")
  N.has(file, "AGENT_REQUESTS: 1")
end)

test("the user ends an assignment with a done state, an agent does not", function(file)
  N.open(file, ONE:format("d1"))
  local session = N.give()
  N.idle()
  N.lua([[
    local session, name = ...
    local entry = require("straps-org.index").fresh(folder .. "/" .. name)
    local revisions = require("straps-org.address").revisions(entry.outline, entry.outline.headings[1])
    require("straps-org.edit").apply({ actor = { kind = "agent", session = session }, file = folder .. "/" .. name,
      operations = { { op = "set", at = { id = "d1" }, state = "DONE", revisions = revisions } } },
      function(result) assert(result.ok, result.message) end)
    vim.wait(50)
  ]], session, file)
  N.has(file, "* DONE Fix login")
  N.has(file, ":AGENT:")
  T.eq(1, N.lua("return #records.all()"))
  N.child.at(1)
  N.lua("actions.run('state', 'TODO') vim.wait(100)")
  T.eq(1, N.lua("return #records.all()"))
  N.lua("actions.run('state', 'DONE') vim.wait(500, function() return #records.all() == 0 end, 5)")
  T.eq(0, N.lua("return #records.all()"))
  N.lua("vim.cmd('silent write')")
  N.has(file, ":AGENT_LAST: Fix login")
  local before = N.get(file)
  T.eq(true, N.lua("return (sessions.run(..., 'still there'))", session))
  N.lua("local session = ... vim.wait(1000, function() return not loop.running(session) end, 5) vim.wait(50)", session)
  T.eq(before, N.get(file))
end)

test("a child that outlives its parent keeps the heading busy, and its usage is written", function(file)
  N.open(file, ONE:format("c1"))
  queue({ { usage = { 30, 5 } } })
  local session = N.give()
  N.idle()
  local child = N.lua([[
    local session = ...
    local child = child_of(session, "help")
    replies[child] = { { usage = { 200, 20 }, hold = true } }
    replies[session] = { { usage = { 30, 5 }, hold = true } }
    assert(sessions.run(session, "again"))
    loop.start(child)
    vim.wait(1000, function() return vim.tbl_count(held) == 2 end, 5)
    held[session]()
    vim.wait(1000, function() return not loop.running(session) end, 5)
    vim.wait(100)
    return child
  ]], session)
  N.has(file, "AGENT_REQUESTS: 2")
  T.eq({ "running", true }, N.lua("return { agents.of('c1').phase, records.of_id('c1').is_busy }"))
  N.lacks(file, "CLOCK: [2026-12-26 Sat 10:00]\n")
  N.act("release")
  N.has(file, ":AGENT:")
  N.lua("held[...]() vim.wait(1000, function() return #records.all() == 0 end, 5)", child)
  N.has(file, ":AGENT_LAST: Fix login")
  N.has(file, ":AGENT_REQUESTS: 3\n:AGENT_INPUT_TOKENS: 260\n:AGENT_OUTPUT_TOKENS: 30\n")
end)

test("a child that ends or fails says nothing about the run of the session, and a release waits for both", function(file)
  N.open(file, ONE:format("c2"))
  queue({ { usage = { 30, 5 } } })
  local session = N.give()
  N.idle()
  N.lua([=[
    local session = ...
    local one, two = child_of(session, "help"), child_of(session, "help")
    _G.one, _G.two = one, two
    replies[one] = { { usage = { 200, 20 }, hold = true } }
    replies[two] = { { fail = true, hold = true } }
    replies[session] = { { usage = { 30, 5 }, hold = true } }
    assert(sessions.run(session, "again"))
    loop.start(one)
    loop.start(two)
    vim.wait(1000, function() return vim.tbl_count(held) == 3 end, 5)
    held[one]()
    vim.wait(1000, function() return not loop.running(one) end, 5)
    vim.wait(100)
  ]=], session)
  N.has(file, "AGENT_REQUESTS: 1\n")
  N.act("release")
  N.lua("local session = ... held[session]() vim.wait(1000, function() return not loop.running(session) end, 5) vim.wait(100)", session)
  N.has(file, "AGENT_REQUESTS: 3\n")
  N.has(file, ":AGENT:")
  N.child.notices()
  N.lua("held[two]() vim.wait(1000, function() return #records.all() == 0 end, 5)")
  N.has(file, ":AGENT_LAST:")
  N.lacks(file, "failed")
  T.eq({}, vim.tbl_filter(function(each) return each:find("agent", 1, true) ~= nil end, N.child.notices()))
end)

test("text that was not sent keeps the agent from going on", function(file)
  N.open(file, ONE:format("c3"))
  local session = N.give()
  N.idle()
  N.lua("state.ensure_trailing_user(...) state.seed_user(..., 'draft')", session)
  local before = N.get(file)
  N.act("continue")
  N.saw("holds text that you did not send. Open the session, and send the text or delete it")
  T.eq(before, N.get(file))
  T.eq("finished", N.lua("return agents.of('c3').phase"))
end)

test("allow and deny answer what was shown in full, and open the review otherwise", function(file)
  N.lua("require('straps').config.permission_mode = 'deferred'")
  N.open(file, ONE:format("a1"))
  local asks = { calls = { { "ask" } } }
  queue({ asks, asks, asks, asks, {} })
  N.give()
  local last = 0
  local function waiting()
    T.eq(true, N.lua([[
      local last = ...
      return vim.wait(2000, function()
        local now = agents.of("a1")
        return now.request ~= nil and now.request.id ~= last
      end, 5)
    ]], last))
    local now = N.lua("return agents.of('a1')")
    last = now.request.id
    return now
  end
  local function reviewed()
    return N.lua([[
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(win).zindex == 250 then
          vim.api.nvim_win_close(win, true)
          vim.wait(20)
          return true
        end
      end
      return false
    ]])
  end
  local now = waiting()
  T.eq("Edit a.org?", now.request.title)
  T.eq(true, N.lua("return vim.wait(1500, function() return agents.of('a1').phase == 'waiting' end, 5)"))
  N.act("allow")
  T.eq(true, reviewed())
  local request = now.request
  local see = "local session, id, text, whole = ... seen_by(function(a, b, c) local same = a == session and b == id and c == text return same and whole, same end)"
  N.lua(see, now.session, request.id + 1, request.text, true)
  for _, name in ipairs({ "allow", "deny" }) do
    N.act(name)
    T.eq(true, reviewed())
  end
  T.eq(1, N.lua("return #requests"))
  N.lua(see, now.session, request.id, request.text, false)
  N.act("allow")
  T.eq({ true, 1 }, { reviewed(), N.lua("return #requests") })
  N.lua(see, now.session, request.id, request.text, true)
  N.act("allow")
  T.eq(false, reviewed())
  waiting()
  local function result(turn)
    return N.lua([[
      local list = requests[...].messages
      local content = list[#list].content[1].content
      return type(content) == "string" and content or content[1].text
    ]], turn)
  end
  T.eq("yes", result(2))
  N.act("deny")
  T.eq(true, reviewed())
  now = N.lua("return agents.of('a1')")
  N.lua(see, now.session, now.request.id, now.request.text, false)
  N.act("deny")
  T.eq(false, reviewed())
  waiting()
  T.eq("no", result(3))
  N.act("stop")
  N.idle()
  N.act("allow")
  N.saw("does not wait")
  T.eq(true, N.lua("return agents.of('a1').request == nil"))
end)

test("each of several requests in one response changes the record, and no key answers one that was not seen", function(file)
  N.lua("require('straps').config.permission_mode = 'deferred'")
  N.lua([=[
    _G.number, _G.told, _G.seen = 0, {}, {}
    registry.define({ name = "tool.ask_next", kind = "tool", capability = "read", source = "return function(input, ctx) _G.number = _G.number + 1 "
      .. "return require('straps-org.sessions').confirm(ctx, { 'Edit ' .. _G.number }, { 'yes', 'no' }) or 'none' end" }, { scope = "global" })
    vim.api.nvim_create_autocmd("User", { pattern = "StrapsOrgAgent", callback = function(event)
      local now = agents.of(event.data.id)
      local title = now and now.request and now.request.title
      if title and title ~= _G.told[#_G.told] then table.insert(_G.told, title) end
    end })
    seen_by(function(_, id) return _G.seen[id] == true, _G.seen[id] == true end)
  ]=])
  local function close_review() N.lua([=[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(win).zindex == 250 then vim.api.nvim_win_close(win, true) end
    end
  ]=]) end
  for number, count in ipairs({ 2, 3 }) do
    local id, calls = "w" .. (number + 1), {}
    for each = 1, count do calls[each] = { "ask_next" } end
    N.lua("_G.number, _G.told = 0, {}")
    N.open(file, ONE:format(id))
    queue({ { calls = calls }, {} })
    N.give()
    for each = 1, count do
      local title = "Edit " .. each
      T.eq(true, N.lua([=[
        local id, title = ...
        return vim.wait(1500, function() return told[#told] == title and agents.of(id).request.title == title end, 5)
      ]=], id, title))
      N.act("deny")
      N.act("allow")
      close_review()
      T.eq(title, N.lua("return agents.of(...).request.title", id))
      N.lua("_G.seen[agents.of(...).request.id] = true", id)
      N.act(each == 1 and "allow" or "deny")
    end
    N.idle()
    local expected = vim.tbl_map(function(each) return each == 1 and "yes" or "no" end, vim.fn.range(1, count))
    T.eq(expected, N.lua([=[
      local list = requests[#requests].messages
      return vim.tbl_map(function(each)
        return type(each.content) == "string" and each.content or each.content[1].text
      end, vim.tbl_filter(function(each) return each.type == "tool_result" end, list[#list].content))
    ]=]))
  end
end)

test("at the heading allow and deny answer the drawn requests of one response", function(file)
  N.lua("require('straps').config.permission_mode = 'deferred' seen_by(require('straps-org.screen').is_seen)")
  N.lua([=[
    _G.number = 0
    registry.define({ name = "tool.ask_drawn", kind = "tool", capability = "read", source = "return function(input, ctx) _G.number = _G.number + 1 "
      .. "return require('straps-org.sessions').confirm(ctx, { 'Run it', ('step ' .. _G.number .. ' '):rep(_G.number == 3 and 200 or 1) }, "
      .. "{ 'yes', 'no' }) or 'none' end" }, { scope = "global" })
  ]=])
  N.open(file, ONE:format("e1"))
  queue({ { calls = { { "ask_drawn" }, { "ask_drawn" }, { "ask_drawn" }, { "ask_drawn" } } }, {} })
  N.give()
  local function reviewed()
    return N.lua([=[
      local found = false
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(win).zindex == 250 then vim.api.nvim_win_close(win, true) found = true end
      end
      vim.cmd("redraw")
      return found
    ]=])
  end
  local function drawn(each, word)
    local ok = N.lua([=[
      local text, word = ...
      return vim.wait(2500, function()
        vim.cmd("redraw")
        local screen = {}
        for row = 1, vim.o.lines do
          for col = 1, vim.o.columns do screen[#screen + 1] = vim.fn.screenstring(row, col) end
        end
        screen = table.concat(screen)
        return screen:find(text, 1, true) ~= nil and screen:find("⟧  ,my " .. word, 1, true) ~= nil
      end, 10)
    ]=], "│ step " .. each .. " ", word)
    T.eq({ each, true }, { each, ok })
  end
  drawn(1, "allow")
  N.act("allow")
  T.eq({ true, 1 }, { reviewed(), N.lua("return _G.number") })
  N.lua("vim.wait(550)")
  N.act("allow")
  T.eq(false, reviewed())
  drawn(2, "allow")
  N.act("allow")
  T.eq({ true, 2 }, { reviewed(), N.lua("return _G.number") })
  N.act("deny")
  T.eq({ true, 2 }, { reviewed(), N.lua("return _G.number") })
  N.lua("vim.wait(550)")
  N.act("deny")
  T.eq(false, reviewed())
  drawn(3, "review")
  N.lua("vim.wait(550)")
  N.act("allow")
  T.eq({ true, 3 }, { reviewed(), N.lua("return _G.number") })
  N.act("deny")
  T.eq(false, reviewed())
  drawn(4, "allow")
  N.lua("vim.wait(550)")
  N.act("allow")
  T.eq(false, reviewed())
  N.idle()
  T.eq({ "yes", "no", "no", "yes" }, N.lua([=[
    local list = requests[#requests].messages
    return vim.tbl_map(function(each)
      return type(each.content) == "string" and each.content or each.content[1].text
    end, vim.tbl_filter(function(each) return each.type == "tool_result" end, list[#list].content))
  ]=]))
  N.lua("seen_by(nil)")
end)

test("an edit of a file is allowed in the review only", function(file)
  N.put("other/plain.txt", "one\ntwo")
  N.lua("seen_by(function() return true, true end)")
  N.open(file, ONE:format("a2"))
  N.lua([[
    registry.define({ name = "tool.fake_edit", kind = "tool", capability = "read", source = "return function(input, ctx) "
      .. "return require('straps-org.sessions').confirm(ctx, { 'Edit?', 'path: a.txt', '@@ -1 +1 @@', '-one', '+two' }, { 'yes', 'no' }) or 'none' end" },
      { scope = "global" })
  ]])
  queue({ { calls = { { "fake_edit" } } } })
  N.give()
  T.eq(true, N.lua("return vim.wait(2000, function() return agents.of('a2').request ~= nil end, 5)"))
  N.act("allow")
  T.eq(true, N.lua([[return vim.iter(vim.api.nvim_list_wins()):any(function(win) return vim.api.nvim_win_get_config(win).zindex == 250 end)]]))
  T.eq(1, N.lua("return #requests"))
end)

test("a protected file is named, and yes covers only this path", function()
  vim.fn.mkdir(N.folder .. "/org/.git", "p")
  local file = "org/.git/notes.org"
  N.open(file, ONE:format("g1"))
  N.act("assign")
  T.eq(true, N.question():find("The path is protected (inside a .git directory)", 1, true) ~= nil)
  N.yes()
  N.idle()
  N.has(file, "=>  0:00")
  T.eq({ "finished", "ask" }, N.lua([[
    local now = agents.of("g1")
    return { now.phase, paths.writable(folder .. "/" .. ..., { kind = "agent", session = now.session }).decision }
  ]], file))
end)

test("the question names model, limits, shell, children, directory, project and what is not visible", function()
  vim.fn.mkdir(N.folder .. "/other/project/.jj", "p")
  local file = "other/project/a.org"
  N.open(file, "* DONE Fix login\n:PROPERTIES:\n:MODEL: small\n:TOOLS: read exec spawn\n:BUDGET: 5000\n:END:\nText\nhid\226\128\139den")
  N.act("assign")
  local text = N.question()
  for _, each in ipairs({ "File      " .. N.folder .. "/" .. file, "Session   a new one", "Directory " .. N.folder .. "\n", "Model     small",
    "Tools     exec, read, spawn", "Budget    5000 tokens", "exec is allowed", "Child sessions can use another model", "The heading is done",
    "another project: " .. N.folder .. "/other/project", 'Line 10 below "This text is sent" has characters that are not visible' }) do
    if not text:find(each, 1, true) then error(each .. " is missing in " .. text) end
  end
  N.yes()
  N.idle()
  T.eq("small", N.lua("return (select(2, state.session_pin(sessions.path(records.all()[1].session))))"))
end)

test("a key that was pressed ahead does not answer, and yes needs the whole text", function(file)
  N.open(file, "* TODO Fix login\n" .. ("line\n"):rep(80) .. "last")
  N.lua("agents.QUIET = usual_quiet")
  N.lua("vim.api.nvim_input('yyyyy') act('assign')")
  N.child.settle()
  N.child.keys("y")
  T.eq(true, N.question() ~= false)
  N.lua("vim.wait(200) vim.api.nvim_feedkeys('yy', 'mt', false)")
  N.child.settle()
  N.lua("vim.wait(300)")
  T.eq({ true, 1 }, N.lua("local win, config = asked() return { win ~= nil, #config.footer }"))
  N.lua("agents.QUIET = 20")
  N.key("y")
  T.eq(true, N.question() ~= false)
  T.eq(0, N.lua("return #records.all()"))
  N.yes()
  T.eq({ false, 1 }, { N.question(), N.lua("return #records.all()") })
  N.idle()
end)

test("no, q and leaving the window start nothing", function(file)
  N.open(file, ONE:format("n1"))
  for _, key in ipairs({ "n", "q", "<Esc>", "<C-w>w" }) do
    N.act("assign")
    N.key(key)
    N.lua("vim.wait(20)")
    T.eq({ false, 0 }, { N.question(), N.lua("return #records.all()") })
  end
  for _ = 1, 40 do
    N.act("assign")
    N.ready()
    N.lua("vim.cmd.close() vim.wait(20)")
    T.eq(0, N.lua("return #records.all()"))
  end
end)

test("a question that opens while the user types takes no letter as an answer", function(file)
  N.open(file, ONE:format("n2"))
  N.child.keys("A and")
  N.lua("vim.cmd('silent write') agents.QUIET = 200 act('assign')")
  N.child.keys("y")
  N.child.keys("y")
  N.lua("agents.QUIET = 20")
  N.key("n")
  N.lua("vim.wait(20)")
  T.eq({ false, 0, "n" }, { N.question(), N.lua("return #records.all()"), N.lua("return vim.api.nvim_get_mode().mode") })
  T.eq((ONE:format("n2"):gsub("Fix login", "Fix login and")), N.child.text())
end)

test("the actions say why they do nothing", function(file)
  N.open(file, "* A\n* B\n:PROPERTIES:\n:AGENT: x\n:END:")
  for _, each in ipairs({ { "release", "no agent works on this heading" }, { "continue", "this heading has no agent" }, { "open", "is not open" },
    { "stop", "no agent works" }, { "allow", "no agent works" } }) do
    N.act(each[1])
    N.saw(each[2])
  end
  N.child.at(2)
  N.act("stop")
  N.saw("is not in this Neovim")
  N.act("continue")
  N.saw("no ID")
end)

local WORDS = "#+TODO: TODO NEXT(n!) WAIT HOLD FAIL | REVIEW DONE\n"

test("the state follows the run, unless somebody changed it", function(file)
  local W = begin(nil, { states = { running = "NEXT", waiting = "WAIT", done = "REVIEW", stopped = "HOLD", failed = "FAIL" } })
  W.lua("require('straps').config.permission_mode = 'deferred' seen_by(function() return true, true end)")
  W.open(file, WORDS .. ONE:format("s1"), 2)
  queue({ hold({ calls = { { "ask" } } }), hold() }, W)
  W.give()
  started(W)
  W.has(file, "* NEXT Fix login")
  let_go(W)
  T.eq(true, W.lua([[return vim.wait(2500, function()
    local record = records.of_id("s1")
    return record.phase == "waiting" and record.last_state == "WAIT"
  end, 5)]]))
  W.has(file, "* WAIT Fix login")
  W.act("deny")
  started(W)
  T.eq(true, W.lua("return vim.wait(1000, function() return records.of_id('s1').last_state == 'NEXT' end, 5)"))
  let_go(W)
  W.idle()
  W.has(file, "* REVIEW Fix login")
  for _, each in ipairs({ { "s2", { fail = true }, "FAIL" }, { "s3", hold(), "HOLD", "stop" }, { "s4", hold(), "DONE", "done" } }) do
    W.open(file, WORDS .. ONE:format(each[1]), 2)
    queue({ each[2] }, W)
    W.give()
    if each[4] then started(W) end
    if each[4] == "stop" then W.act("stop") end
    if each[4] == "done" then
      W.child.at(2)
      W.lua("actions.run('state', 'DONE') vim.cmd('silent write')")
      let_go(W)
    end
    W.idle()
    W.has(file, "* " .. each[3] .. " Fix login")
    W.lacks(file, "CLOCK: [2026-12-26 Sat 10:00]\n")
  end
  T.eq(true, W.lua("return vim.wait(500, function() return records.of_id('s4') == nil end, 5)"))
  W.child.stop()
end)

test("after a wait the heading gets back the state from before it", function(file)
  local W = begin(nil, { states = { waiting = "WAIT", done = "" } })
  W.lua("require('straps').config.permission_mode = 'deferred' seen_by(function() return true, true end)")
  W.open(file, WORDS .. ONE:format("s5"), 2)
  queue({ { calls = { { "ask" } } }, hold() }, W)
  W.give()
  T.eq(true, W.lua("return vim.wait(2500, function() return records.of_id('s5').last_state == 'WAIT' end, 5)"))
  W.act("deny")
  started(W)
  T.eq(true, W.lua("return vim.wait(1500, function() return records.of_id('s5').last_state == 'TODO' end, 5)"))
  W.has(file, "* TODO Fix login")
  W.child.stop()
end)

test("a state that is refused does not keep the usage and the clock from the file", function(file)
  local W = begin(nil, { states = { done = "DONE" } })
  W.open(file, ONE:format("h1"))
  queue({ hold() }, W)
  W.give()
  started(W)
  W.lua([[
    local batch = require("straps-org.batch")
    local usual = batch.apply
    batch.apply = function(outline, settings, request, context)
      for _, each in ipairs(request.operations or {}) do
        if each.state then return nil, { reason = "invalid", message = "the state is refused" } end
      end
      return usual(outline, settings, request, context)
    end
  ]])
  let_go(W)
  W.idle()
  W.has(file, "* TODO Fix login")
  W.has(file, "AGENT_REQUESTS: 1")
  W.has(file, "=>  0:00")
  W.saw("so it is written without the state")
  W.child.stop()
end)

test("limits are refused if the guard came too late", function(file)
  local W = begin(nil, { early = "late" })
  W.open(file, "* TODO Fix login\n:PROPERTIES:\n:BUDGET: 50\n:END:")
  W.act("assign")
  W.saw("the guard for them")
  T.eq(false, W.question())
  W.open(file, "* TODO Fix login")
  W.act("assign")
  T.eq(true, W.question() ~= false)
  W.child.stop()
end)

test("without a setup the first heading with limits prepares the guard", function(file)
  local W = begin(nil, { early = "no setup" })
  T.eq(false, W.lua("return sessions.guard_ready()"))
  W.open(file, "* TODO Fix login\n:PROPERTIES:\n:TOOLS: read\n:END:")
  W.act("assign")
  T.eq({ true, true }, { W.question() ~= false, W.lua("return sessions.guard_ready()") })
  W.child.stop()
end)

local function reopen(from, transcript)
  from.lua("_G.old = state.open_session_file(...)", transcript)
end

local SEND = [[
  state.ensure_trailing_user(old)
  state.seed_user(old, "my message")
  loop.start(old)
  vim.wait(500, function() return asked() ~= nil end, 5)
]]

test("two messages to old sessions within one wait ask one question, and it stays open", function()
  local A = begin()
  A.open("org/pair.org", "* TODO One\n:PROPERTIES:\n:ID: pair1\n:END:\n* TODO Two\n:PROPERTIES:\n:ID: pair2\n:END:")
  queue({ hold(), hold() }, A)
  local transcripts = {}
  for number, id in ipairs({ "pair1", "pair2" }) do
    A.child.at(A.lua("return vim.fn.search('^:ID: ' .. ..., 'nw') - 2", id))
    A.act("assign")
    A.yes()
    T.eq(true, A.lua("local count = ... return vim.wait(1500, function() return vim.tbl_count(held) == count end, 5)", number))
    transcripts[number] = A.lua("return sessions.path(agents.of(...).session)", id)
  end
  pcall(A.lua, "vim.uv.kill(vim.fn.getpid(), 'sigkill')")
  local C = begin(A.folder)
  C.open("org/pair.org")
  C.lua([=[
    _G.pair = vim.tbl_map(function(path) return state.open_session_file(path) end, ...)
    for _, session in ipairs(pair) do
      state.ensure_trailing_user(session)
      state.seed_user(session, "my message")
    end
    local index = require("straps-org.index")
    _G.old_wait, _G.depth, _G.deepest = index.wait, 0, 0
    index.wait = function()
      _G.depth = _G.depth + 1
      _G.deepest = math.max(_G.deepest, _G.depth)
      vim.wait(300)
      _G.depth = _G.depth - 1
      return true
    end
    loop.start(pair[1])
    vim.defer_fn(function() loop.start(pair[2]) end, 100)
    vim.wait(1500)
    index.wait = _G.old_wait
  ]=], transcripts)
  C.ready()
  T.eq({ 2, 1 }, C.lua([=[
    local count = 0
    for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_config(win).zindex == 70 then count = count + 1 end end
    return { deepest, count }
  ]=]))
  T.eq(true, C.question():find("Two", 1, true) ~= nil)
  C.saw("answer the open question first, and send the message again")
  C.key("n")
  T.eq({ false, 0 }, { C.question(), C.lua("return #requests") })
  C.lua("state.ensure_trailing_user(pair[1]) state.seed_user(pair[1], 'more') loop.start(pair[1]) vim.wait(1500, function() return asked() ~= nil end, 5)")
  T.eq(true, C.question():find("One", 1, true) ~= nil)
  C.child.stop()
end)

test("the message about the open question is an answer in the session, and one of the plugin elsewhere", function()
  local A = begin()
  A.open("org/two.org", "* TODO One\n:PROPERTIES:\n:ID: two1\n:END:\n* TODO Two\n:PROPERTIES:\n:ID: two2\n:END:")
  queue({ hold(), hold() }, A)
  local transcripts = {}
  for number, id in ipairs({ "two1", "two2" }) do
    A.child.at(A.lua("return vim.fn.search('^:ID: ' .. ..., 'nw') - 2", id))
    A.act("assign")
    A.yes()
    T.eq(true, A.lua("local count = ... return vim.wait(1500, function() return vim.tbl_count(held) == count end, 5)", number))
    transcripts[number] = A.lua("return sessions.path(agents.of(...).session)", id)
  end
  pcall(A.lua, "vim.uv.kill(vim.fn.getpid(), 'sigkill')")
  local C = begin(A.folder)
  C.open("org/two.org")
  C.lua([=[
    _G.pair = vim.tbl_map(function(path) return state.open_session_file(path) end, ...)
    _G.kinds = {}
    local messages = require("straps-org.messages")
    for _, kind in ipairs({ "answer", "show" }) do
      local usual = messages[kind]
      messages[kind] = function(text, ...)
        if text:find("answer the open question first", 1, true) then table.insert(kinds, kind) end
        return usual(text, ...)
      end
    end
    _G.send = function(session)
      state.ensure_trailing_user(session)
      state.seed_user(session, "my message")
      loop.start(session)
      vim.wait(1000)
    end
    send(pair[1])
  ]=], transcripts)
  C.ready()
  C.lua("send(pair[2])")
  T.eq({ "show" }, C.lua("return kinds"))
  C.lua([=[
    vim.o.eventignore = "all"
    vim.api.nvim_open_win(pair[2], true, { split = "right", win = vim.fn.win_getid(1) })
    vim.o.eventignore = ""
    send(pair[2])
  ]=])
  T.eq(true, C.lua("return vim.api.nvim_get_current_buf() == pair[2]"))
  T.eq({ "show", "answer" }, C.lua("return kinds"))
  T.eq(true, C.question():find("One", 1, true) ~= nil)
  C.key("n")
  C.child.stop()
end)

test("after a restart a message to the old session asks before it is sent", function(file)
  local A = begin()
  A.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: z1\n:TOOLS: read\n:BUDGET: 500\n:END:\nText")
  queue({ hold() }, A)
  A.give()
  started(A)
  local transcript = A.lua("return sessions.path(agents.of('z1').session)")
  pcall(A.lua, "vim.uv.kill(vim.fn.getpid(), 'sigkill')")
  local C = begin(A.folder)
  C.lua("clock_at(11)")
  C.open(file)
  T.eq(true, C.lua("return agents.of('z1') == nil"))
  C.act("stop")
  C.saw("is not in this Neovim")
  reopen(C, transcript)
  T.eq("z1", C.lua("return sessions.heading_id(old)"))
  T.eq({ true, false }, C.lua("local reason = select(2, sessions.may_run(old)) vim.wait(200) return { reason:find('does not know its limits', 1, true) ~= nil, asked() ~= nil }"))
  C.lua(SEND)
  C.ready()
  C.saw("does not know its limits")
  T.eq(true, C.question():find("without limits", 1, true) ~= nil)
  C.key("n")
  T.eq({ 0, false }, C.lua("return { #requests, records.is_closed(old) }"))
  C.lua(SEND)
  C.key("c")
  C.child.settle()
  C.child.keys("<End>")
  T.eq("2026-12-26 Sat 11:00", C.child.text())
  C.child.keys("<C-u>")
  C.child.keys("11:40<CR>")
  C.child.settle()
  C.saw("later than now")
  reopen(C, transcript)
  C.act("continue")
  C.child.settle()
  C.child.keys("<C-u>")
  C.child.keys("<CR>")
  C.child.settle()
  C.saw("the agent can go on only when the clock is closed, so a time is needed")
  T.eq(false, C.question())
  C.lua(SEND)
  C.key("c")
  C.child.settle()
  C.child.keys("10:40<CR>")
  C.ready()
  T.eq(true, vim.startswith(C.question(), " Yes closes the clock. A second question then shows what is sent\n"))
  T.eq(true, C.question():find("from [2026-12-26 Sat 10:00], closed at [2026-12-26 Sat 10:40]", 1, true) ~= nil)
  T.eq(true, C.question():find("Another Neovim may still work", 1, true) ~= nil)
  C.lacks(file, "0:40")
  C.yes()
  C.ready()
  C.has(file, "[2026-12-26 Sat 10:40] =>  0:40")
  T.eq(true, C.question():find("without an answer, %d+ lines:\n.*my message\n.*This text is sent") ~= nil)
  queue({ { usage = { 9, 1 } } }, C)
  C.yes()
  C.idle()
  T.eq({ 1, 500, "finished", true }, C.lua("return { #requests, limits.of(old).budget, agents.of('z1').phase, agents.of('z1').session == old }"))
  T.eq(true, C.lua("local sent = vim.inspect(requests[1].messages) return sent:find('my message', 1, true) ~= nil and sent:find('Fix login', 1, true) ~= nil"))
  C.has(file, "CLOCK: [2026-12-26 Sat 11:00]--[2026-12-26 Sat 11:00]")
  C.has(file, ":AGENT_REQUESTS: 1\n")
  C.child.stop()
  local F = begin(A.folder)
  F.open(file)
  local before = F.get(file)
  reopen(F, transcript)
  F.lua("local index = require('straps-org.index') _G.old_wait = index.wait index.wait = function() return false end")
  F.lua(SEND)
  F.lua("require('straps-org.index').wait = _G.old_wait")
  T.eq({ true, false }, { F.question():find("not all Org files are read yet", 1, true) ~= nil, F.question():find("continue the heading", 1, true) ~= nil })
  F.yes("w")
  T.eq({ true, true }, F.lua("return { records.is_closed(old), limits.of(old) == nil }"))
  F.lua("sessions.run(old, 'more') vim.wait(1000, function() return #requests == 1 and not loop.running(old) end, 5)")
  T.eq(1, F.lua("return #requests"))
  T.eq(before, F.get(file))
  F.child.stop()
end)

test("after a restart the heading goes on in its old session or in a new one, or is released", function(file)
  local A = begin()
  A.open(file, ONE:format("z2"))
  A.give()
  A.idle()
  local transcript = A.lua("return sessions.path(agents.of('z2').session)")
  A.child.stop()
  local D = begin(A.folder)
  D.open(file)
  D.act("continue")
  D.ready()
  T.eq(true, D.question():find("Another Neovim may still work", 1, true) ~= nil)
  T.eq(true, D.question():find("Session   a new one", 1, true) ~= nil)
  D.yes()
  D.idle()
  T.eq("finished", D.lua("return agents.of('z2').phase"))
  D.child.stop()
  local E = begin(A.folder)
  reopen(E, transcript)
  E.open(file)
  E.act("continue")
  E.ready()
  T.eq(true, E.question():find('Session   the open session "Fix login"', 1, true) ~= nil)
  E.yes()
  E.idle()
  T.eq({ true, "finished" }, E.lua("return { agents.of('z2').session == old, agents.of('z2').phase }"))
  E.child.stop()
  local F = begin(A.folder)
  F.open(file)
  F.act("release")
  F.key("n")
  F.has(file, ":AGENT:")
  F.act("release")
  F.yes()
  F.lacks(file, ":AGENT:")
  F.has(file, ":AGENT_LAST: Fix login")
  F.child.stop()
end)

test("of two Neovims with one file only the one with the present agent writes", function(file)
  local A = begin()
  A.open(file, ONE:format("y1"))
  queue({ hold() }, A)
  A.give()
  started(A)
  local C = begin(A.folder)
  C.open(file)
  C.act("assign")
  C.saw("has an agent already")
  C.act("continue")
  C.child.settle()
  C.child.keys("<CR>")
  C.yes()
  C.yes()
  C.idle()
  local before = C.get(file)
  A.child.notices()
  let_go(A)
  A.idle()
  T.eq(before, A.get(file))
  A.saw("has another one now")
  A.lua("vim.cmd('silent edit!')")
  A.child.at(1)
  A.act("stop")
  A.saw("is not in this Neovim")
  A.act("release")
  T.eq(true, A.question():find("Another Neovim may still work", 1, true) ~= nil)
  A.key("n")
  T.eq(before, A.get(file))
end)

local function change_file(from, name, first, last, lines, how)
  from.lua([[
    local name, first, last, lines, how = ...
    local buf = vim.fn.bufnr(folder .. "/" .. name)
    vim.api.nvim_buf_set_lines(buf, first, last, false, lines)
    vim.api.nvim_buf_call(buf, function() vim.cmd("silent " .. (how or "write")) end)
    vim.wait(60)
  ]], name, first, last, lines, how)
end
local function gone(id, from) T.eq(true, (from or N).lua("local id = ... return vim.wait(1500, function() return records.of_id(id) == nil end, 5)", id)) end
local function count_of(name, text, from) return select(2, (from or N).get(name):gsub(vim.pesc(text), "")) end
local function inject(module, name) N.lua([[
  local module, name = ...
  local usual = require("straps." .. module)[name]
  _G.restore = function() require("straps." .. module)[name] = usual end
  require("straps." .. module)[name] = function() error("injected " .. name, 0) end
]], module, name) end

test("limits in a setup file that another program changed are read before the question and before the start", function(file)
  N.put("org/limits.org", "#+PROPERTY: BUDGET 500")
  N.open(file, "#+SETUPFILE: limits.org\n* TODO Fix login\n:PROPERTIES:\n:ID: sf1\n:END:\nText", 2)
  T.eq(500, N.lua("local entry = require('straps-org.index').get(...) return limits.read(entry.outline, entry.outline.headings[1]).budget",
    N.folder .. "/" .. file))
  N.lua("vim.wait(120)")
  N.put("org/limits.org", "#+PROPERTY: TOOLS read")
  N.act("assign")
  T.eq(true, N.question():find("Tools     read\n", 1, true) ~= nil)
  T.eq(true, N.question():find("Budget    none", 1, true) ~= nil)
  N.lua("vim.wait(120)")
  N.put("org/limits.org", "#+PROPERTY: TOOLS look")
  N.yes()
  N.ready()
  T.eq(true, N.question():find("Tools     look\n", 1, true) ~= nil)
  N.key("n")
  T.eq(0, N.lua("return #requests"))
end)

test("an error of Straps after the start edit is a failed run, and the heading can be released", function(file)
  for number, each in ipairs({ { "loop", "can_start" }, { "state", "last_user_text" }, { "provenance", "start" } }) do
    N.open(file, ONE:format("er" .. number))
    N.act("assign")
    N.ready()
    inject(each[1], each[2])
    N.yes()
    N.lua("restore()")
    N.idle()
    T.eq({ "failed", false }, N.lua("local record = records.of_id(...) return { record.phase, record.is_busy }", "er" .. number))
    N.has(file, "injected " .. each[2])
    N.has(file, "=>  0:00")
    N.lacks(file, "10:00]\n")
    N.saw("the run did not start: ")
    N.act("release")
    gone("er" .. number)
    N.has(file, ":AGENT_LAST:")
  end
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: er9\n:MODEL: small\n:END:")
  N.give()
  N.idle()
  N.act("continue")
  N.ready()
  inject("state", "set_session_pin")
  N.yes()
  N.lua("restore()")
  N.idle()
  T.eq({ "failed", 1 }, N.lua("return { agents.of('er9').phase, #requests }"))
  N.has(file, "injected set_session_pin")
end)

test("a run that Straps leaves half started ends, and the heading can go on", function(file)
  N.open(file, ONE:format("hs1"))
  queue({ {} })
  N.act("assign")
  N.ready()
  N.lua([=[
    local real, count = registry.set_active_scope, 0
    _G.restore = function() registry.set_active_scope = real require("straps").config.stop_backstop_ms = nil end
    require("straps").config.stop_backstop_ms = 400
    registry.set_active_scope = function(...)
      count = count + 1
      if count == 3 then error("injected scope", 0) end
      return real(...)
    end
  ]=])
  N.yes()
  N.lua([=[
    restore()
    vim.wait(1000, function() return not records.of_id("hs1").is_busy end, 5)
    local edit = require("straps-org.edit")
    local was = edit.apply
    _G.later, _G.count_no_more = 0, function() edit.apply = was return later end
    edit.apply = function(...) later = later + 1 return was(...) end
    assert(loop.running(records.of_id("hs1").session))
  ]=])
  N.saw("the run did not start: ")
  N.idle()
  T.eq({ false, true, 0 }, N.lua("local record = records.of_id('hs1') return { record.is_busy, (loop.can_start(record.session)), #requests }"))
  N.lacks(file, "10:00]\n")
  N.lua("vim.wait(300)")
  T.eq(0, N.lua("return count_no_more()"))
  T.eq({ "failed", "error" }, N.lua("local record = records.of_id('hs1') return { record.phase, record.reason:find('injected scope') and 'error' }"))
  N.has(file, "failed: ")
  N.lacks(file, "was stopped")
  N.act("continue")
  N.yes()
  N.idle()
  T.eq({ "finished", 1 }, N.lua("return { records.of_id('hs1').phase, #requests }"))
end)

test("a run that is not counted is stopped", function(file)
  N.open(file, ONE:format("nc1"))
  queue({ hold() })
  N.act("assign")
  N.ready()
  N.lua("vim.o.eventignore = 'User'")
  N.yes()
  N.lua("vim.o.eventignore = ''")
  N.idle()
  T.eq({ "failed", false }, N.lua("return { agents.of('nc1').phase, loop.running(records.of_id('nc1').session) }"))
  N.lua("vim.wait(300)")
  T.eq("failed", N.lua("return agents.of('nc1').phase"))
  N.has(file, "its usage could not be counted")
  N.lacks(file, "The agent Fix login")
end)

test("what a failed run used until its end is written later without a second note", function(file)
  N.open(file, ONE:format("nc2"))
  queue({ { calls = { { "slow" } }, usage = { 40, 5 } } })
  N.act("assign")
  N.ready()
  N.lua([=[
    local was = sessions.run
    registry.define({ name = "tool.slow", kind = "tool", capability = "read",
      source = "return function(_, ctx) _G.is_slow = true ctx.await(function() end) return 'done' end" }, { scope = "global" })
    require("straps").config.stop_backstop_ms = 200
    sessions.run = function(...)
      sessions.run = was
      was(...)
      vim.wait(1000, function() return is_slow end, 5)
      error("injected after the start", 0)
    end
  ]=])
  N.yes()
  N.lua("vim.wait(1000, function() return not records.of_id('nc2').is_busy end, 5)")
  N.has(file, "failed: ")
  N.lacks(file, "AGENT_INPUT_TOKENS")
  N.idle()
  N.lua("vim.wait(100) require('straps').config.stop_backstop_ms = nil")
  N.has(file, "AGENT_INPUT_TOKENS: 40\n")
  N.lacks(file, "The agent Fix login")
  T.eq("failed", N.lua("return agents.of('nc2').phase"))
end)

test("a run in the session after a failed one whose end was not seen has its own end", function(file)
  N.open(file, ONE:format("nc3"))
  queue({ hold(), { usage = { 7, 1 } } })
  N.act("assign")
  N.ready()
  N.lua("vim.o.eventignore = 'User'")
  N.yes()
  N.lua("vim.wait(1000, function() return not loop.running(records.of_id('nc3').session) end, 5) vim.wait(50) vim.o.eventignore = ''")
  N.lua("assert(sessions.run(records.of_id('nc3').session, 'go on'))")
  N.idle()
  T.eq("finished", N.lua("return agents.of('nc3').phase"))
end)

test("an error while the session is made leaves no session, and an error in the waiting time does not end the counting", function(file)
  for _, each in ipairs({ "set_session_pin", "set_session_title" }) do
    N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: mk1\n:MODEL: small\n:END:")
    N.act("assign")
    N.ready()
    local before = N.lua("return { #sessions.list(), #vim.fn.readdir('sessions') }")
    inject("state", each)
    N.yes()
    N.lua("restore()")
    T.eq(before, N.lua("return { #sessions.list(), #vim.fn.readdir('sessions') }"))
    N.saw("nothing was started: ")
    N.lacks(file, "AGENT")
  end
  queue({ { usage = { 30, 5 } } })
  N.act("assign")
  N.ready()
  inject("attention", "wait_ms")
  N.yes()
  N.lua("idle() restore()")
  T.eq({ "failed", false }, N.lua("local record = records.of_id('mk1') return { record.phase, record.is_busy }"))
  N.lacks(file, "10:00]\n")
end)

test("a file that another program renamed is found again before the heading counts as gone", function(file)
  running("mv1", file)
  N.lua("vim.cmd('bwipeout!') assert(os.rename(folder .. '/' .. ..., folder .. '/org/renamed.org'))", file)
  let_go()
  N.idle()
  N.has("org/renamed.org", "AGENT_REQUESTS: 1")
  N.has("org/renamed.org", "=>  0:00")
  T.eq({}, N.child.notices())
  T.eq(N.folder .. "/org/renamed.org", N.lua("return records.of_id('mv1').file"))
end)

test("a clock line whose end was not written closes later, with the time of that end", function(file)
  running("ck1", file)
  local session = N.lua("return records.of_id('ck1').session")
  local lines = N.child.lines()
  change_file(N, file, -1, -1, vim.list_slice(lines, 1, #lines - 1))
  N.child.notices()
  N.lua("clock_at(10, 20)")
  let_go()
  N.idle()
  N.saw("Its clock line from [2026-12-26 Sat 10:00] stays open")
  N.has(file, "10:00]\n")
  change_file(N, file, 0, -1, lines)
  queue({ {} })
  N.lua("clock_at(12) assert(sessions.run(..., 'more')) vim.wait(20) clock_at(12, 30)", session)
  N.idle()
  N.has(file, "10:00]--[2026-12-26 Sat 10:20] =>  0:20")
  N.has(file, "CLOCK: [2026-12-26 Sat 12:00]--[2026-12-26 Sat 12:")
  T.eq(2, count_of(file, "CLOCK:"))
  T.eq("nil", N.lua("return tostring(records.of_id('ck1').clock_start)"))
end)

test("a release closes the clock line whose end was not written", function(file)
  running("ck2", file)
  local lines = N.child.lines()
  change_file(N, file, -1, -1, vim.list_slice(lines, 1, #lines - 1))
  N.lua("clock_at(10, 20)")
  let_go()
  N.idle()
  N.lua("clock_at(11) assert(sessions.run(..., 'more')) vim.wait(50) clock_at(11, 5)", N.lua("return records.of_id('ck2').session"))
  N.idle()
  change_file(N, file, 0, -1, lines)
  N.lua("clock_at(13)")
  N.child.at(1)
  N.act("release")
  gone("ck2")
  N.has(file, "10:00]--[2026-12-26 Sat 10:20] =>  0:20")
end)

test("characters that cannot be seen are shown as numbers, and named", function(file)
  for _, code in ipairs({ 0xE0142, 0xFE01, 0x34F, 0x61C, 0xAD, 0x115F, 0x3164, 0xFFA0, 0x17B4, 0x1D173, 0x200B }) do
    N.open(file, "* TODO Fix login\nBe nice" .. vim.fn.nr2char(code) .. " please\ta tab")
    N.act("assign")
    local text = N.question()
    T.eq({ code, true, true }, { code, text:find(("Be nice<%04x> please\ta tab"):format(code), 1, true) ~= nil,
      text:find('Line 4 below "This text is sent" has characters that are not visible', 1, true) ~= nil })
    N.key("n")
  end
  for _, text in ipairs({ "plain\ta tab, é and 漢字", "नमस्ते สวัสดี தமிழ்", "❤️ 👩‍💻 🇳🇱 👍🏽 1️⃣" }) do
    N.open(file, "* TODO Größe\n" .. text)
    N.act("assign")
    local shown = N.question()
    T.eq({ true, true, true }, { shown:find("not visible", 1, true) == nil, shown:find("right to left", 1, true) == nil, shown:find(text, 1, true) ~= nil })
    N.key("n")
  end
end)

test("text from right to left is readable, and the question names it in one line", function(file)
  for title, text in pairs({ ["Fix"] = "שָׁלוֹם", ["Fixed"] = "مَرْحَبًا", ["سلام"] = "plain" }) do
    N.open(file, ("* TODO %s\n%s"):format(title, text))
    N.act("assign")
    local shown = N.question()
    T.eq({ text, 1, true, true }, { text, select(2, shown:gsub("written from right to left", "")), shown:find("not visible", 1, true) == nil,
      shown:find(("* TODO %s\n%s"):format(title, text), 1, true) ~= nil })
    N.key("n")
  end
end)

test("a line that starts elsewhere stays open if the line of the agent is there too", function(file)
  running("m10", file)
  local lines = N.child.lines()
  local row = vim.iter(ipairs(lines)):find(function(_, line) return line:find("^CLOCK") end)
  change_file(N, file, row, row, { "CLOCK: [2026-12-26 Sat 09:40]" })
  N.lua("clock_at(10, 20)")
  let_go()
  N.idle()
  N.has(file, "10:00]--[2026-12-26 Sat 10:20] =>  0:20")
  N.has(file, "CLOCK: [2026-12-26 Sat 09:40]\n")
end)

local function comes(W, name, text)
  W.lua([[
    local path, text = ...
    vim.wait(1500, function() return table.concat(vim.fn.readfile(path), "\n"):find(text, 1, true) ~= nil end, 10)
  ]], W.folder .. "/" .. name, text)
  W.has(name, text)
end

local function doing_at(W, hour, minute, name)
  W.lua("local h, m, name = ... _G[name](h, m)", hour, minute, name or "clock_at")
end

test("a wall clock that goes back does not keep the state, the note and the clock from the file", function(file)
  local W = begin(nil, { states = { running = "DOING", done = "REVIEW", failed = "REVIEW" } })
  local text = "#+TODO: TODO DOING REVIEW | DONE\n" .. ONE:format("wb1")
  W.open(file, text, 2)
  doing_at(W, 2, 50)
  queue({ hold({ fail = true }) }, W)
  local session = W.give()
  started(W)
  W.lua("local ticks = require('straps-org.clock').ticks() require('straps-org.clock').ticks = function() return ticks + 1200 end")
  doing_at(W, 2, 10, "wall_at")
  let_go(W)
  W.idle()
  W.has(file, "* REVIEW Fix login")
  W.has(file, "02:50]--[2026-12-26 Sat 03:10] =>  0:20")
  W.has(file, "The run of the agent Fix login")
  doing_at(W, 9, 0)
  queue({ hold() }, W)
  W.lua("assert(sessions.run(..., 'more'))", session)
  started(W)
  comes(W, file, "CLOCK: [2026-12-26 Sat 09:00]\n")
  doing_at(W, 9, 30)
  let_go(W)
  W.idle()
  W.has(file, "09:00]--[2026-12-26 Sat 09:30] =>  0:30")
  W.child.at(2)
  W.act("release")
  gone("wb1", W)
  W.has(file, ":AGENT_LAST: Fix login")
  T.eq({ 2, 2 }, { count_of(file, "CLOCK:", W), count_of(file, "=>", W) })
  T.eq({}, vim.tbl_filter(function(each) return each:find("open", 1, true) ~= nil end, W.child.notices()))
  W.child.stop()
end)

test("a refused part of the end is left out, and the other parts are written", function(file)
  local cases = {
    { "clock", { "clock_out" }, "the clock is refused, so it is written without the clock", { "* REVIEW", "The run of the agent" }, { "=>" } },
    { "note", { "note" }, "the note is refused, so it is written without the note", { "* REVIEW", "=>  0:00" }, { "The run of the agent" } },
    { "state", { "state" }, "the state is refused, so it is written without the state", { "* DOING", "=>  0:00", "The run of the agent" }, { "* REVIEW" } },
    { "two", { "clock_out", "state" }, "the clock is refused; the state is refused, so it is written without the state and the clock",
      { "* DOING", "The run of the agent" }, { "* REVIEW", "=>" } },
  }
  local W = begin(nil, { states = { running = "DOING", failed = "REVIEW" } })
  W.lua([=[
    _G.refused = {}
    local batch = require("straps-org.batch")
    local usual = batch.apply
    batch.apply = function(outline, settings, request, context)
      for _, each in ipairs(request.operations or {}) do
        for _, name in ipairs(refused) do
          if each.op == name or each.op == "set" and each[name] then
            return nil, { reason = "invalid", message = "the " .. name:gsub("_out", "") .. " is refused" }
          end
        end
      end
      return usual(outline, settings, request, context)
    end
  ]=])
  for index, case in ipairs(cases) do
    local name = file:gsub("%.org", index .. ".org")
    W.lua("clock_at(10) refused = {}")
    W.open(name, "#+TODO: TODO DOING REVIEW | DONE\n" .. ONE:format("rp" .. index), 2)
    queue({ { calls = { { "look" } }, usage = { 7, 7 } }, hold({ fail = true }) }, W)
    W.give()
    started(W)
    W.lua("refused = ...", case[2])
    W.child.notices()
    let_go(W)
    W.idle()
    W.saw(case[3])
    W.has(name, "AGENT_REQUESTS: 1")
    for _, text in ipairs(case[4]) do W.has(name, text) end
    for _, text in ipairs(case[5]) do W.lacks(name, text) end
  end
  W.child.stop()
end)

test("a line that could not be closed is named, a later run has its own line, and both close later", function(file)
  running("cn1", file)
  local session = N.lua("return records.of_id('cn1').session")
  N.lua([=[
    local logbook = require("straps-org.logbook")
    _G.usual_out = logbook.clock_out
    logbook.clock_out = function(outline, settings, heading, now, text, start)
      if start and start.hour == 10 then return nil, { reason = "invalid", message = "not now" } end
      return usual_out(outline, settings, heading, now, text, start)
    end
  ]=])
  N.lua("clock_at(10, 20)")
  let_go()
  N.idle()
  N.saw(("the clock line from [2026-12-26 Sat 10:00] stays open on line 10 of %s/%s"):format(N.folder, file))
  queue({ hold() })
  N.lua("clock_at(11) assert(sessions.run(..., 'more'))", session)
  started()
  comes(N, file, "CLOCK: [2026-12-26 Sat 11:00]\nCLOCK: [2026-12-26 Sat 10:00]\n")
  T.eq({ true, false }, N.lua([=[
    vim.wait(100)
    local list = table.concat(notices, "\n")
    return { list:find("10:00] stays open on line 11", 1, true) ~= nil, list:find("11:00] stays open", 1, true) ~= nil }
  ]=]))
  N.lua("clock_at(11, 5)")
  let_go()
  N.idle()
  N.has(file, "11:00]--[2026-12-26 Sat 11:05] =>  0:05\nCLOCK: [2026-12-26 Sat 10:00]\n")
  N.lua("require('straps-org.logbook').clock_out = usual_out clock_at(12)")
  N.child.at(1)
  N.act("release")
  gone("cn1")
  N.has(file, "10:00]--[2026-12-26 Sat 10:20] =>  0:20")
end)

test("a run ends at the later of the wall clock and the time that has passed", function(file)
  for number, case in ipairs({
    { { { 9, 20 } }, "10:20] =>  0:20" }, { { { 10, 19 } }, "10:20] =>  0:20" }, { { { 12, 20 } }, "12:20] =>  2:20" },
    { { { 9, 10 }, { 11, 20 } }, "11:20] =>  1:20" }, { { { 12, 5 }, { 10, 1 } }, "10:20] =>  0:20" },
  }) do
    local name = file:gsub("%.org", number .. ".org")
    N.lua("clock_at(10)")
    running("wl" .. number, name)
    N.lua("clock_at(10, 20)")
    for _, wall in ipairs(case[1]) do N.lua("wall_at(...)", wall[1], wall[2]) end
    let_go()
    N.idle()
    N.has(name, "10:00]--[2026-12-26 Sat " .. case[2])
  end
end)

local function put_clock(code, minute, hour)
  N.child.at(1)
  N.lua("wall_at(...)", hour or 10, minute)
  N.lua([=[
    local code, minute, hour = ...
    local usual = os.date
    os.date = function(format, time)
      if format ~= "*t" or time then return usual(format, time) end
      return { year = 2026, month = 12, day = 26, hour = hour, min = minute, sec = 0 }
    end
    actions.run(code)
    vim.wait(50)
    os.date = usual
    vim.cmd("silent! write")
  ]=], code, minute, hour or 10)
  N.child.settle()
end

test("a clock that the user started after the wall clock went back is not closed", function(file)
  running("wu1", file)
  put_clock("clock_cancel", 5)
  put_clock("clock_in", 30, 9)
  N.lua("clock_at(10, 40)")
  let_go()
  N.idle()
  N.has(file, "CLOCK: [2026-12-26 Sat 09:30]\n")
end)

test("a clock that the user started in another Neovim is not closed", function(file)
  for number, start in ipairs({ "10:00", "09:30" }) do
    local name = file:gsub("%.org", number .. ".org")
    N.lua("clock_at(10)")
    running("wn" .. number, name)
    N.put(name, (N.get(name):gsub("CLOCK: %[2026%-12%-26 Sat 10:00%]",
      "CLOCK: [2026-12-26 Sat " .. start .. "]\nCLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 10:00] =>  0:00")))
    N.lua("vim.cmd('silent edit!') clock_at(10, 40)")
    let_go()
    N.idle()
    N.has(name, "CLOCK: [2026-12-26 Sat " .. start .. "]\n")
  end
end)

test("a clock that the user started at the heading is never closed", function(file)
  for number, minute in ipairs({ 5, 0 }) do
    for _, drop in ipairs({ "clock_out", "clock_cancel" }) do
      for _, way in ipairs({ "end", "next", "release" }) do
        local id = drop .. number .. way
        local name = file:gsub("%.org", id .. ".org")
        N.lua("clock_at(10)")
        running(id, name)
        local session = N.lua("return records.of_id(...).session", id)
        put_clock(drop, minute)
        put_clock("clock_in", minute)
        local line = ("CLOCK: [2026-12-26 Sat 10:%02d]\n"):format(minute)
        N.has(name, line)
        N.lua("clock_at(10, 40)")
        let_go()
        N.idle()
        N.has(name, line)
        if way == "next" then
          N.lua("clock_at(11) assert(sessions.run(..., 'more')) vim.wait(50) clock_at(11, 5)", session)
          N.idle()
          N.has(name, "11:00]--[2026-12-26 Sat 11:0")
        elseif way == "release" then
          N.child.at(1)
          N.act("release")
          N.child.settle()
          N.child.keys("<C-u>")
          N.child.keys("<CR>")
          gone(id)
        end
        N.has(name, line)
        T.eq({ id, 1 }, { id, select(2, N.get(name):gsub("CLOCK: %[[^%]]*%]\n", "")) })
      end
    end
  end
end)

test("a clock that the user started after the run ended is not taken for the agent's, also in the same minute", function(file)
  N.open(file, ONE:format("us1"))
  local session = N.give()
  N.idle()
  put_clock("clock_in", 0)
  queue({ hold(), hold() })
  for _, hour in ipairs({ 10, 11 }) do
    N.lua("clock_at(...)", hour)
    N.lua("assert(sessions.run(..., 'more'))", session)
    started()
    N.lua("vim.wait(100) clock_at(..., 5)", hour)
    let_go()
    N.idle()
    N.has(file, ("%d:00]--[2026-12-26 Sat %d:05]"):format(hour, hour))
    T.eq(1, select(2, N.get(file):gsub("CLOCK: %[2026%-12%-26 Sat 10:00%]\n", "")))
  end
  T.eq(4, count_of(file, "CLOCK:"))
end)

test("another line in the place of the agent's line stays open if it can be the user's, and is named", function(file)
  running("ow1", file)
  N.put(file, (N.get(file):gsub("10:00%]", "10:05]")))
  N.lua("vim.cmd('silent edit!') clock_at(10, 20)")
  N.child.notices()
  let_go()
  N.idle()
  N.has(file, "CLOCK: [2026-12-26 Sat 10:05]\n")
  N.saw("the clock line from [2026-12-26 Sat 10:05] stays open on line ")
end)

test("a done state after a run leaves a second open line, and closes the agent's", function(file)
  local W = begin(nil, { states = { done = "DONE" } })
  W.open(file, ONE:format("sd1"))
  queue({ hold() }, W)
  W.give()
  started(W)
  W.put(file, (W.get(file):gsub("(CLOCK: %[2026%-12%-26 Sat )10:00%]", "%109:50]\n%110:00]")))
  W.lua("vim.cmd('silent edit!') clock_at(10, 20)")
  let_go(W)
  W.idle()
  W.has(file, "* DONE Fix login")
  W.has(file, "CLOCK: [2026-12-26 Sat 09:50]\n")
  W.has(file, "10:00]--[2026-12-26 Sat 10:20] =>  0:20")
  W.child.stop()
end)

test("each release names a line that stays open, also if a message named it before", function(file)
  N.open(file, ONE:format("nm1"))
  local session = N.give()
  N.idle()
  local text = N.get(file):gsub("(CLOCK: %[2026%-12%-26 Sat )10:00", "%109:50]\n%110:00")
  N.put(file, text)
  N.lua("vim.cmd('silent edit!') assert(sessions.run(..., 'more')) vim.wait(100)", session)
  N.idle()
  local row = vim.iter(ipairs(vim.split(N.get(file), "\n"))):find(function(_, line) return line:find("09:50]", 1, true) ~= nil end)
  N.saw(("09:50] stays open on line %d of"):format(row))
  N.lua("vim.api.nvim_buf_set_lines(0, 0, 1, false, { '* DONE Fix login' }) vim.cmd('silent write')")
  gone("nm1")
  N.saw(("09:50] stays open on line %d of"):format(row))
end)

test("two runs that start in the same minute have their own ends", function(file)
  N.open(file, ONE:format("sm1"))
  local session = N.give()
  N.idle()
  queue({ hold() })
  N.lua("assert(sessions.run(..., 'more'))", session)
  started()
  N.lua("vim.wait(100) clock_at(10, 30)")
  let_go()
  N.idle()
  N.has(file, "10:00]--[2026-12-26 Sat 10:30] =>  0:30")
end)

local function undone(id, file)
  running(id, file)
  local session = N.lua("return records.of_id(...).session", id)
  N.lua("clock_at(10, 9)")
  let_go()
  N.idle()
  N.child.keys("u")
  N.lua("vim.cmd('silent write')")
  N.has(file, "CLOCK: [2026-12-26 Sat 10:00]\n")
  N.child.notices()
  return session
end

test("a run closes the line that an undo opened again, with its end, in one edit with its own start", function(file)
  local session = undone("ud1", file)
  local before = N.child.text()
  queue({ hold() })
  N.lua("clock_at(11) assert(sessions.run(..., 'more'))", session)
  started()
  comes(N, file, "CLOCK: [2026-12-26 Sat 11:00]\nCLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 10:09] =>  0:09\n")
  N.child.keys("u")
  T.eq(before, N.child.text())
  N.child.keys("<C-r>")
  N.lua("clock_at(11, 40)")
  let_go()
  N.idle()
  N.has(file, "11:00]--[2026-12-26 Sat 11:40] =>  0:40")
  T.eq({}, vim.tbl_filter(function(each) return each:find("open", 1, true) ~= nil end, N.child.notices()))
end)

test("a release closes the line that an undo opened again with its end, and does not ask", function(file)
  undone("ud2", file)
  N.lua("clock_at(12)")
  N.child.at(1)
  N.act("release")
  gone("ud2")
  N.has(file, "10:00]--[2026-12-26 Sat 10:09] =>  0:09")
  T.eq({}, N.child.notices())
end)

test("a release asks about the other line only, and closes the agent's with its own end", function(file)
  undone("ud4", file)
  N.put(file, (N.get(file):gsub("(CLOCK: %[2026%-12%-26 Sat )10:00", "%109:50]\n%110:00")))
  N.lua("vim.cmd('silent edit!') clock_at(12)")
  N.child.at(1)
  N.act("release")
  N.child.settle()
  N.child.keys("<C-u>")
  N.child.keys("11:15<CR>")
  gone("ud4")
  N.has(file, "09:50]--[2026-12-26 Sat 11:15] =>  1:25")
  N.has(file, "10:00]--[2026-12-26 Sat 10:09] =>  0:09")
end)

test("continue names the line that an undo opened again, and closes it with its end", function(file)
  undone("ud3", file)
  N.lua("clock_at(12)")
  N.child.at(1)
  N.act("continue")
  T.eq(true, N.question():find("the open line from [2026-12-26 Sat 10:00] is closed at [2026-12-26 Sat 10:09]", 1, true) ~= nil)
  queue({ hold() })
  N.yes()
  started()
  N.has(file, "CLOCK: [2026-12-26 Sat 12:00]\nCLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 10:09] =>  0:09\n")
  let_go()
  N.idle()
end)

test("a message about an open clock line looks at the heading first", function(file)
  running("lk1", file)
  N.child.keys("u")
  let_go()
  N.idle()
  local list = N.child.notices()
  T.eq({ true, false, true }, { list[1]:find("has lost its agent", 1, true) ~= nil, list[1]:find("stays open", 1, true) ~= nil,
    list[1]:find("The end of its clock line from [2026-12-26 Sat 10:00] is missing", 1, true) ~= nil })
  running("lk2", file)
  N.put(file, (N.get(file):gsub(":AGENT: [^\n]*\n", "")))
  N.lua("vim.cmd('silent edit!')")
  N.child.notices()
  let_go()
  N.idle()
  N.saw(("Its clock line from [2026-12-26 Sat 10:00] stays open on line 6 of %s/%s"):format(N.folder, file))
end)

test("each question says what yes does, in its first row and in its title", function()
  local long = "A title that is rather long and goes on and on, more than a line, 日本語の見出し"
  for _, size in ipairs({ { 80, 24 }, { 38, 14 } }) do
    local C = begin()
    C.child.lua("local width, height = ... vim.o.columns, vim.o.lines = width, height", size[1], size[2])
    local name = "org/title.org"
    local function check(what, does)
      C.ready()
      local got = C.lua([=[
        vim.cmd("redraw")
        local win, config = asked()
        local place, screen = vim.api.nvim_win_get_position(win), {}
        for row = place[1] + 1, place[1] + 4 do
          local text = ""
          for col = place[2] + 2, place[2] + 1 + config.width do text = text .. vim.fn.screenstring(row, col) end
          screen[#screen + 1] = vim.trim(text)
        end
        return screen
      ]=])
      T.eq({ size, true, true }, { size, vim.startswith(got[1], "⟦ " .. what), got[1]:find("… ⟧━━", 1, true) ~= nil })
      T.eq({ size, true }, { size, vim.startswith((table.concat(got, "", 2):gsub(" ", "")), (does:gsub(" ", ""))) })
    end
    for _, title in ipairs({ long, "日本語の見出し日本語の見出し日本語の見出し日本語の見出し日本語の見出し日本語の見出し" }) do
      C.open(name, "* TODO " .. title .. "\n:PROPERTIES:\n:ID: q1\n:END:\nText")
      C.act("assign")
      check("Give to an agent:", "Yes gives this heading to an agent, which starts now")
      C.key("n")
      C.open(name, "* TODO " .. title .. "\n:PROPERTIES:\n:ID: q1\n:AGENT: Old 7k2m\n:END:\nText")
      C.act("continue")
      check("Continue:", "Yes lets the agent go on with this heading now")
      C.key("n")
      C.act("release")
      check("Release:", "Yes takes this heading back from the agent")
      C.key("n")
    end
    C.child.stop()
  end
end)

test("the prompt for the clock keeps the time that was read in its window", function(file)
  local C = begin()
  C.lua("vim.o.columns = 38 clock_at(12)")
  C.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: pr1\n:AGENT: Old 7k2m\n:END:\nCLOCK: [2026-12-26 Sat 10:00]")
  C.act("release")
  C.child.settle()
  local text = C.lua("vim.cmd('redraw') local all = '' for row = 1, vim.o.lines do for col = 1, vim.o.columns do all = all .. vim.fn.screenstring(row, col) end end return all")
  T.eq({ true, true }, { text:find("  2026-12-26 Sat 12:00", 1, true) ~= nil, text:find("Clock since 2026-12…", 1, true) ~= nil })
  C.child.keys("<Esc>")
  C.child.settle()
  C.lua("vim.o.columns = 60")
  C.act("release")
  C.child.settle()
  T.eq(true, C.lua("vim.cmd('redraw') local all = '' for row = 1, vim.o.lines do for col = 1, vim.o.columns do all = all .. vim.fn.screenstring(row, col) end end return all")
    :find("Clock since 2026%-12%-26[^\n]-… 2026%-12%-26 Sat 12:00") ~= nil)
  C.child.keys("<Esc>")
  C.child.stop()
end)

test("a failed run names the first line of the reason, as plain text", function(file)
  local cases = {
    { "\n  HTTP 500 [[file:x][y]] <2026-12-26 Sat> {{{m}}} @@html:x@@ call_f() \27[31mred\226\128\139\n* Heading", "HTTP 500 ((file:x)(y)) ‹2026-12-26 Sat› (((m))) @html:x@ call f() (31mred‹200b›" },
    { ("é"):rep(300), ("é"):rep(160) .. "…" },
    { "* Star\n:END:", "* Star" },
  }
  for index, case in ipairs(cases) do
    local name = file:gsub("%.org", index .. ".org")
    N.open(name, ONE:format("why" .. index))
    queue({ { fail = case[1] } })
    N.give()
    N.idle()
    T.eq({ index, case[2] }, { index, N.get(name):match("\n  The run of the agent Fix login %w%w%w%w failed: ([^\n]*)\n") })
    N.has(name, "* TODO Fix login")
    T.eq(2, select(2, ("\n" .. N.get(name)):gsub("\n%*+ ", "")))
  end
end)

test("the line of Straps about a cancelled run is not text without an answer", function(file)
  N.open(file, ONE:format("cx1"))
  queue({ { calls = { { "look" } } }, hold() })
  local session = N.give()
  started()
  N.act("stop")
  N.idle()
  T.eq(true, N.lua("local messages = state.parse(...).messages return vim.inspect(messages[#messages]):find('run cancelled', 1, true) ~= nil", session))
  N.act("continue")
  T.eq(true, N.question():find("without an answer", 1, true) == nil)
  N.key("n")
  N.lua("local usual = sessions.unanswered sessions.unanswered = function() sessions.unanswered = usual return { 'hello' } end")
  N.act("continue")
  T.eq(true, N.question():find("without an answer, 1 line:\nhello\n", 1, true) ~= nil)
  N.key("n")
  N.lua("state.append(..., 'user', nil, '[straps] run cancelled (:StrapsStop) and more')", session)
  T.eq({ "[straps] run cancelled (:StrapsStop)", "[straps] run cancelled (:StrapsStop) and more" },
    N.lua("return vim.tbl_filter(function(line) return line ~= '' end, sessions.unanswered(...))", session))
end)

test("a release and a done state during a run are marked in the record, and say what happens", function(file)
  for number, how in ipairs({ "act('release')", "actions.run('state', 'DONE')", "vim.api.nvim_buf_set_lines(0, 0, 1, false, { '* DONE Fix login' }) vim.cmd('silent write')" }) do
    local id = "lv" .. number
    N.lua("clock_at(10)")
    running(id, file:gsub("%.org", number .. ".org"))
    T.eq(false, N.lua("return agents.of(...).leaves", id))
    N.lua("_G.sent = 0 vim.api.nvim_create_autocmd('User', { pattern = 'StrapsOrgAgent', callback = function() if (agents.of('" .. id .. "') or {}).leaves then sent = sent + 1 end end })")
    N.child.notices()
    N.lua("_G.messages = require('straps-org.messages') _G.answers = 0 _G.usual = messages.answer messages.answer = function(...) answers = answers + 1 return usual(...) end")
    N.lua(how .. " vim.wait(100)")
    T.eq({ how, number == 1 and 1 or 0 }, { how, N.lua("messages.answer = usual return answers") })
    T.eq({ how, true, true }, { how, N.lua("return { agents.of(...).leaves, sent > 0 }", id)[1], N.lua("return sent > 0") })
    N.saw("the agent still works. The heading is released when the run ends")
    let_go()
    gone(id)
  end
end)

test("stop, open, allow and deny work through the session when the heading is gone or doubled", function(file)
  N.lua("require('straps').config.permission_mode = 'deferred'")
  local wait = { calls = { { "ask" } } }
  for number, change in ipairs({ "", "* TODO Fix login\n:PROPERTIES:\n:ID: rs2\n:END:\n* TODO Fix login\n:PROPERTIES:\n:ID: rs2\n:END:" }) do
    local id = "rs" .. number
    N.open(file, ONE:format(id))
    queue({ wait, hold() })
    local session = N.give()
    T.eq(true, N.lua("local id = ... return vim.wait(2000, function() return agents.of(id).phase == 'waiting' end, 5)", id))
    N.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(..., '\\n')) vim.cmd('silent write') vim.wait(50)", change)
    N.lua("seen_by(function() return true, true end)")
    local function through(name) N.lua("local name, session = ... actions.guard(function() return agents[name]({ session = session }) end)", name, session) end
    through(number == 1 and "allow" or "deny")
    started()
    T.eq({ number * 2, true }, N.lua("return { #requests, next(held) ~= nil }"))
    N.lua("local usual = sessions.show sessions.show = function(session) _G.shown_session = session sessions.show = usual end")
    through("open")
    T.eq(session, N.lua("return shown_session"))
    through("stop")
    T.eq(true, N.lua("local session = ... return vim.wait(1500, function() return not loop.running(session) end, 5)", session))
    N.idle()
    N.child.notices()
    N.lua("records.close(...)", session)
    through("stop")
    N.saw("the agent is not in this Neovim")
  end
  N.lua("require('straps').config.permission_mode = nil")
end)

test("without Straps the actions say so in one sentence", function()
  local bare = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(80, 20)
  children[#children + 1] = bare
  local got = bare.lua([=[
    local folder = vim.fn.tempname()
    vim.fn.mkdir(folder, "p")
    vim.fn.writefile({ "* TODO A", ":PROPERTIES:", ":ID: a", ":AGENT: x", ":END:", "CLOCK: [2026-12-26 Sat 10:00]", "* B" }, folder .. "/a.org")
    require("straps-org").setup({ files = { folder }, notes = folder .. "/n.org", notebooks = folder .. "/books" })
    vim.cmd("edit " .. folder .. "/a.org")
    vim.bo.filetype = "org"
    require("straps-org.view").attach(0)
    local actions, agents = require("straps-org.actions"), require("straps-org.agents")
    actions.guard(function() return agents.continue(actions.context()) end)
    vim.api.nvim_win_set_cursor(0, { 7, 0 })
    actions.guard(function() return agents.assign(actions.context()) end)
    return notices
  ]=])
  local text = "Org: Straps is missing or too old. :checkhealth straps-org says what is missing"
  T.eq({ text, text }, got)
end)

test("text in the session without an answer is shown before the agent goes on", function(file)
  local A = begin()
  A.open(file, ONE:format("un1"))
  A.give()
  A.idle()
  A.act("continue")
  T.eq(true, A.question():find("without an answer", 1, true) == nil)
  A.key("n")
  local transcript = A.lua("return sessions.path(records.of_id('un1').session)")
  A.child.stop()
  local C = begin(A.folder)
  C.open(file)
  reopen(C, transcript)
  C.lua(SEND)
  C.key("n")
  C.act("continue")
  T.eq(true, C.question():find("The session has text without an answer, so the agent reads it too", 1, true) ~= nil)
  T.eq(true, C.question():find("This text is in the session without an answer, 2 lines:\nmy message\n", 1, true) ~= nil)
  C.key("n")
  C.child.stop()
end)

test("a message after the budget is used up writes nothing, and is shown at the next start", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: ub1\n:BUDGET: 50\n:END:\nText")
  queue({ { calls = { { "look" } }, usage = { 60, 5 } } })
  local session = N.give()
  N.idle()
  local before = N.get(file)
  N.lua("clock_at(11) state.ensure_trailing_user(...) state.seed_user(..., 'one more thing') loop.start(...)", session)
  N.lua("local session = ... vim.wait(1000, function() return not loop.running(session) end, 5) vim.wait(100)", session)
  N.idle()
  N.saw("the budget of 50 tokens is used up")
  T.eq(before, N.get(file))
  T.eq({ "stopped", "budget", 1 }, N.lua("local record = records.of_id('ub1') return { record.phase, record.reason, #requests }"))
  N.act("continue")
  T.eq(true, N.question():find("without an answer, %d+ lines:\n.*one more thing\n.*This text is sent") ~= nil)
  N.yes()
  N.idle()
  T.eq("finished", N.lua("return agents.of('ub1').phase"))
end)

test("a run that is refused at its start changes nothing", function(file)
  N.open(file, ONE:format("rf1"))
  local before = N.lua("return #vim.fn.readdir('sessions')")
  N.lua("sessions.before_run('test', function() return 'not today' end)")
  N.act("assign")
  N.yes()
  N.lua("sessions.before_run('test', nil)")
  N.saw("nothing was started: not today")
  T.eq({ 0, 0, before }, N.lua("return { #records.all(), #requests, #vim.fn.readdir('sessions') }"))
  T.eq(ONE:format("rf1"), N.get(file))
end)

local function child_runs(session, reply)
  return N.lua([[
    local session, reply = ...
    local child = child_of(session, "help")
    replies[child] = reply
    loop.start(child)
    vim.wait(500, function() return held[child] ~= nil end, 5)
    return child
  ]], session, reply)
end

test("a stop by the user stays the reason if the budget is crossed as well, and one note is written", function(file)
  N.lua([[registry.define({ name = "tool.slow", kind = "tool", capability = "read", source = "return function(input, ctx) "
    .. "ctx.await(function(done) _G.slow = done ctx.on_cancel(function() done() end) end) return 'x' end" }, { scope = "global" })]])
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: st1\n:BUDGET: 50\n:END:\nText")
  queue({ { calls = { { "slow" } }, usage = { 60, 5 } } })
  local session = N.give()
  N.lua("vim.wait(1000, function() return slow ~= nil end, 5)")
  child_runs(session, { hold({ usage = { 1, 1 } }) })
  N.act("stop")
  N.idle()
  T.eq({ "stopped", "user" }, N.lua("local record = records.of_id('st1') return { record.phase, record.reason }"))
  T.eq({ 1, 0 }, { count_of(file, "was stopped"), count_of(file, "is used up") })
end)

test("a parent that ends by itself stays finished if its last response crosses the budget while a child runs", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: st2\n:BUDGET: 50\n:END:\nText")
  queue({ hold({ usage = { 60, 5 } }) })
  local session = N.give()
  started()
  child_runs(session, { hold({ usage = { 1, 1 } }) })
  child_runs(session, { hold({ usage = { 1, 1 } }) })
  N.lua("held[...]()", session)
  N.idle()
  T.eq({ "finished", "ok" }, N.lua("local record = records.of_id('st2') return { record.phase, record.reason }"))
  T.eq({ 1, 1 }, { count_of(file, "is used up"), count_of(file, "The child sessions of the agent Fix login") })
end)

test("a budget that stops parent and child writes one note", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: st4\n:BUDGET: 50\n:END:\nText")
  queue({ hold({ usage = { 60, 5 }, calls = { { "look" } } }) })
  local session = N.give()
  started()
  child_runs(session, { hold({ usage = { 1, 1 } }) })
  N.lua("held[...]()", session)
  N.idle()
  T.eq({ "stopped", "budget" }, N.lua("local record = records.of_id('st4') return { record.phase, record.reason }"))
  T.eq(1, count_of(file, "is used up"))
end)

test("a stop by the user after the budget stopped the run keeps the budget as reason", function(file)
  N.lua([[
    registry.define({ name = "tool.stuck", kind = "tool", capability = "read", source = "return function(input, ctx) "
      .. "ctx.await(function(done) _G.stuck = done end) return 'x' end" }, { scope = "global" })
    require("straps").config.stop_backstop_ms = 600
  ]])
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: st3\n:BUDGET: 50\n:END:\nText")
  queue({ { calls = { { "stuck" } }, usage = { 5, 5 } } })
  local session = N.give()
  N.lua("vim.wait(1000, function() return stuck ~= nil end, 5)")
  child_runs(session, { { calls = { { "look" } }, usage = { 60, 1 } }, {} })
  T.eq(true, N.lua("return vim.wait(1000, function() return records.of_id('st3').usage.input >= 60 end, 5) and loop.running(...)", session))
  N.act("stop")
  N.idle()
  T.eq({ "stopped", "budget" }, N.lua("local record = records.of_id('st3') return { record.phase, record.reason }"))
end)

test("a release names a clock line that is not the agent's, and offers to close it", function(file)
  for number, answer in ipairs({ "11:15<CR>", "<CR>" }) do
    N.lua("clock_at(10)")
    N.open(file, ONE:format("op" .. number))
    queue({ hold() })
    N.give()
    started()
    N.lua("clock_at(10, 5)")
    let_go()
    N.idle()
    N.put(file, (N.get(file):gsub("(CLOCK: %[2026%-12%-26 Sat )10:00", "%109:50]\n%110:00")))
    N.lua("vim.cmd('silent edit!') clock_at(12)")
    T.eq(true, N.child.text():find("CLOCK: %[2026%-12%-26 Sat 09:50%]\n") ~= nil)
    N.child.at(1)
    N.child.notices()
    N.act("release")
    N.child.settle()
    T.eq({ true, 1 }, N.lua("vim.cmd('redraw') local seen = {} for row = 1, vim.o.lines do for col = 1, vim.o.columns do seen[#seen + 1] = vim.fn.screenstring(row, col) end end "
      .. "return { table.concat(seen):find('Clock since 2026-12-26 Sat 09:50, close at 2026-12-26 Sat 12:00', 1, true) ~= nil, #records.all() }"))
    N.child.keys("<C-u>")
    N.child.keys(answer)
    gone("op" .. number)
    N.child.settle()
    local open = N.child.text():find("Sat 09:50%]\n") ~= nil
    T.eq({ number, number == 2 }, { number, open })
    if number == 1 then T.eq(true, N.child.text():find("09:50]--[2026-12-26 Sat 11:15] =>  1:25", 1, true) ~= nil) end
    T.eq({}, vim.tbl_filter(function(each) return each:find("stays open", 1, true) ~= nil end, N.child.notices()))
  end
end)

local MOVE = [[
  local op, to = ...
  local name = vim.api.nvim_buf_get_name(0)
  local entry = require("straps-org.index").fresh(name)
  local heading = entry.outline.headings[1]
  local out
  require("straps-org.edit").apply({ actor = { kind = "user" }, origin = "buffer", file = name,
    transfer = { op = op, at = { id = require("straps-org.address").of(entry.outline, heading).id }, file = to,
      revisions = require("straps-org.address").revisions(entry.outline, heading) } }, function(result) out = result end)
  vim.wait(1000, function() return out ~= nil end, 5)
  return { out.ok == true, out.reason or "", out.message or "" }
]]

test("an archived heading outside the index is followed by the next run", function(file)
  N.open(file, ONE:format("ar1"))
  local session = N.give()
  N.idle()
  T.eq(true, N.lua(MOVE, "archive")[1])
  N.lua("vim.cmd('silent! wall') vim.wait(300)")
  queue({ { usage = { 1, 1 } } })
  N.lua("assert(sessions.run(..., 'more'))", session)
  N.idle()
  N.has(file .. "_archive", "AGENT_REQUESTS: 1")
  N.lacks(file, "AGENT")
end)

test("a done state that is typed names a clock line that stays open", function(file)
  running("lf1", file)
  let_go()
  N.idle()
  N.put(file, (N.get(file):gsub("(CLOCK: %[2026%-12%-26 Sat )10:00", "%109:50]\n%110:00")))
  N.lua("vim.cmd('silent edit!')")
  N.child.notices()
  change_file(N, file, 0, 1, { "* DONE Fix login" })
  gone("lf1")
  N.saw("the clock line from [2026-12-26 Sat 09:50] stays open on line 10 of ")
  T.eq("CLOCK: [2026-12-26 Sat 09:50]", vim.split(N.get(file), "\n")[10])
end)

test("a stop by the user stays the reason if a stopped child crosses the budget before the parent has ended", function(file)
  N.lua("_G.stuck, _G.slow = nil, nil")
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: st5\n:BUDGET: 50\n:END:\nText")
  queue({ { calls = { { "stuck" } }, usage = { 5, 5 } } })
  local session = N.give()
  N.lua("vim.wait(1000, function() return stuck ~= nil end, 5)")
  N.lua([=[
    local child = child_of(..., "help")
    replies[child] = { { calls = { { "slow" } }, usage = { 60, 1 } } }
    loop.start(child)
    vim.wait(1000, function() return slow ~= nil end, 5)
  ]=], session)
  N.act("stop")
  N.idle()
  T.eq({ "stopped", "user", 65 }, N.lua("local record = records.of_id('st5') return { record.phase, record.reason, record.usage.input }"))
  T.eq(0, count_of(file, "is used up"))
end)

test("a heading that is deleted while the session is idle ends the record and the access", function()
  local file = "other/deleted.org"
  N.open(file, ONE:format("dl1"))
  local session = N.give()
  N.idle()
  local function access() return N.lua("return paths.writable(folder .. '/other/deleted.org', { kind = 'agent', session = ... }).decision", session) end
  T.eq("allow", access())
  N.child.notices()
  change_file(N, file, 0, -2, {})
  gone("dl1")
  T.eq("refuse", access())
  N.saw("the heading is gone, so its assignment has ended")
end)

test("a heading that is deleted while not all files are read ends the record after they are read", function()
  local file = "other/unread.org"
  N.open(file, ONE:format("dl1u"))
  N.give()
  N.idle()
  N.child.notices()
  N.lua([=[
    local index = require("straps-org.index")
    local status, refresh = index.status, index.refresh
    index.status = function() return vim.tbl_extend("force", status(), { complete = false }) end
    index.refresh = function(done)
      index.status, index.refresh = status, refresh
      refresh(done)
    end
  ]=])
  change_file(N, file, 0, -2, {})
  gone("dl1u")
  N.saw("the heading is gone, so its assignment has ended")
end)

test("a heading that is cut into another file keeps its record", function(file)
  N.open(file, ONE:format("dl2"))
  N.give()
  N.idle()
  local lines = N.child.lines()
  N.put("org/target.org", table.concat(vim.list_slice(lines, 1, #lines - 1), "\n"))
  change_file(N, file, 0, -2, {})
  N.lua("vim.wait(300)")
  T.eq(1, N.lua("return #records.all()"))
end)

test("the question names the model that Straps uses, and a new one asks again", function(file)
  N.open(file, ONE:format("md1"))
  N.act("assign")
  T.eq(true, N.question():find("Model     fixture (anthropic)", 1, true) ~= nil)
  N.lua("require('straps').config.model = 'small'")
  N.yes()
  N.ready()
  T.eq(true, N.question():find("Model     small (anthropic)", 1, true) ~= nil)
  N.yes()
  N.idle()
  N.act("continue")
  T.eq(true, N.question():find("Model     small (anthropic)", 1, true) ~= nil)
  N.lua("require('straps').config.model = 'fixture'")
  N.key("n")
end)

test("a done state that the user types ends the assignment at the save", function(file)
  N.open(file, ONE:format("ty1"))
  local session = N.give()
  N.idle()
  N.lua("vim.api.nvim_buf_set_lines(0, 0, 1, false, { '* DONE Fix login' }) vim.wait(100)")
  T.eq(1, N.lua("return #records.all()"))
  N.lua("vim.cmd('silent write')")
  gone("ty1")
  N.lua("vim.cmd('silent write')")
  N.has(file, ":AGENT_LAST: Fix login")
  N.lacks(file, ":AGENT:")
  T.eq(true, N.lua("return records.is_closed(...)", session))
end)

test("a done state that the user types during a run closes the clock and ends the assignment after the run", function(file)
  running("ty2", file)
  N.lua("clock_at(10, 10)")
  change_file(N, file, 0, 1, { "* DONE Fix login" })
  T.eq(true, N.lua("return vim.wait(1000, function() return records.of_id('ty2').clock_start == nil end, 5)"))
  N.has(file, "10:00]--[2026-12-26 Sat 10:10] =>  0:10")
  N.has(file, ":AGENT: Fix login")
  N.lua("clock_at(10, 40)")
  let_go()
  gone("ty2")
  N.has(file, "* DONE Fix login")
  N.has(file, ":AGENT_LAST: Fix login")
  N.has(file, "AGENT_REQUESTS: 1")
  T.eq(1, count_of(file, "CLOCK:"))
end)

test("a done state from another program or from the agent does not end the assignment at a later save", function(file)
  N.open(file, ONE:format("ty3"))
  N.give()
  N.idle()
  N.put(file, (N.get(file):gsub("TODO", "DONE")))
  N.lua("vim.cmd('silent edit!') vim.wait(50)")
  change_file(N, file, -1, -1, { "* More" })
  N.lua("vim.wait(100)")
  T.eq(1, N.lua("return #records.all()"))
  N.lua([[
    registry.define({ name = "tool.rewrite", kind = "tool", capability = "read", source = "return function() "
      .. "vim.api.nvim_buf_set_lines(_G.org_buffer, 0, 1, false, { '* DONE Fix login' }) "
      .. "vim.api.nvim_buf_call(_G.org_buffer, function() vim.cmd('silent write') end) return 'x' end" }, { scope = "global" })
    _G.org_buffer = vim.api.nvim_get_current_buf()
  ]])
  change_file(N, file, 0, 1, { "* TODO Fix login" })
  queue({ { calls = { { "rewrite" } } }, {} })
  N.lua("assert(sessions.run(records.of_id('ty3').session, 'more'))")
  N.idle()
  N.has(file, "* DONE Fix login")
  change_file(N, file, -1, -1, { "* More" })
  N.lua("vim.wait(100)")
  T.eq(1, N.lua("return #records.all()"))
end)

test("a done state that the plugin wrote does not end the assignment at a save", function(file)
  local W = begin(nil, { states = { done = "REVIEW" } })
  W.open(file, "#+TODO: TODO | REVIEW DONE\n" .. ONE:format("ty4"), 2)
  W.give()
  W.idle()
  W.has(file, "* REVIEW Fix login")
  change_file(W, file, -1, -1, { "* More" })
  W.lua("vim.wait(100)")
  T.eq(1, W.lua("return #records.all()"))
  change_file(W, file, 1, 2, { "* DONE Fix login" })
  gone("ty4", W)
  W.child.stop()
end)


test("a refile or an archive by the user waits for the clock of the run, and the next run follows the heading", function(file)
  for number, op in ipairs({ "refile", "archive" }) do
    local id, target = "tr" .. number, "org/target" .. number .. ".org"
    N.put(target, "* Target")
    N.lua("clock_at(10)")
    running(id, file)
    local session = N.lua("return records.of_id(...).session", id)
    local to = op == "refile" and N.folder .. "/" .. target or nil
    T.eq({ false, "running_clock" }, vim.list_slice(N.lua(MOVE, op, to), 1, 2))
    N.lua("actions.run('clock_out')")
    N.child.settle()
    if op == "archive" then N.act("release") end
    local moved = N.lua(MOVE, op, to)
    T.eq({ true, "" }, vim.list_slice(moved, 1, 2))
    N.lua("vim.cmd('silent! wall')")
    N.child.notices()
    let_go()
    if op == "archive" then
      gone(id)
      N.has(file .. "_archive", ":AGENT_LAST: Fix login")
      N.has(file .. "_archive", "AGENT_REQUESTS: 1")
      return N.lacks(file, "AGENT")
    end
    N.idle()
    local place = N.lua("return records.of_id(...).file", id):sub(#N.folder + 2)
    T.eq(true, place ~= file)
    N.has(place, "AGENT_REQUESTS: 1")
    N.lacks(file, "AGENT")
    T.eq({}, vim.tbl_filter(function(each) return each:find("gone", 1, true) ~= nil end, N.child.notices()))
    queue({ { usage = { 1, 1 } } })
    N.lua("assert(sessions.run(..., 'more'))", session)
    N.idle()
    N.has(place, "AGENT_REQUESTS: 2")
  end
end)

test("quitting during a run, or while an end waits, leaves a whole file that the next Neovim can go on with", function(file)
  for number, waits in ipairs({ false, true }) do
    local A, id = begin(), "qu" .. number
    A.open(file, ONE:format(id), 6)
    queue({ hold() }, A)
    A.give()
    started(A)
    if waits then
      A.child.keys("Gotyped")
      let_go(A)
      A.lua("vim.wait(200)")
      T.eq({ true, "finished" }, A.lua("local record = records.of_id(...) return { record.is_busy, record.phase }", id))
    end
    local before = A.get(file)
    pcall(A.lua, waits and "vim.cmd('stopinsert | silent wqall!')" or "vim.cmd('qall!')")
    T.eq(true, vim.wait(2000, function() return not pcall(A.lua, "return 1") end, 20))
    local now = A.get(file)
    T.eq(true, vim.endswith(now, "\n:END:\nThe button\ndoes nothing.\n* Other" .. (waits and "\ntyped" or "")))
    T.eq(1, count_of(file, "CLOCK:", A))
    local is_open = now:find("10:00]\n", 1, true) ~= nil
    if is_open then T.eq(before, (now:gsub("\ntyped$", ""))) end
    local C = begin(A.folder)
    C.open(file)
    C.act("release")
    C.child.settle()
    if is_open then
      C.lua("clock_at(11)")
      C.child.keys("<C-u>")
      C.child.keys("10:05<CR>")
    end
    C.yes()
    C.has(file, is_open and "=>  0:05" or "=>  0:00")
    C.has(file, ":AGENT_LAST: Fix login")
    C.child.stop()
  end
end)

test("one session in two Neovims: only the last one that was confirmed writes", function(file)
  local A = begin()
  A.open(file, ONE:format("tw1"))
  A.give()
  A.idle()
  local transcript = A.lua("return sessions.path(records.of_id('tw1').session)")
  local C = begin(A.folder)
  C.open(file)
  reopen(C, transcript)
  queue({ hold({ usage = { 7, 7 } }) }, C)
  C.act("continue")
  C.yes()
  started(C)
  T.eq(true, C.lua("return records.of_id('tw1').session == old"))
  queue({ { usage = { 500, 500 } } }, A)
  A.lua("sessions.run(records.of_id('tw1').session, 'at the same time')")
  A.idle()
  A.saw("has another one now")
  C.lacks(file, "500")
  let_go(C)
  C.idle()
  C.has(file, ":AGENT_INPUT_TOKENS: 7\n")
  C.lacks(file, "2026-12-26 Sat 10:00]\n")
  A.child.stop()
  C.child.stop()
end)

test("a rollover during a run keeps the assignment, and the new transcript asks after a restart", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: ro1\n:TOOLS: read\n:END:\nText")
  N.lua([[
    registry.define({ name = "hook.on_turn_start.zz_roll", kind = "hook",
      source = "return function(ctx, turn) if turn == 2 and _G.roll then _G.roll(ctx.bufnr) end end" }, { scope = "global" })
    _G.roll = function(session)
      _G.roll = nil
      local store = require("straps.rollover_store")
      local snap = assert(store.capture(session))
      _G.before_roll = sessions.path(session)
      assert(store.commit(session, snap, snap.lines, function() return true end))
    end
  ]])
  queue({ { calls = { { "look" } }, usage = { 30, 5 } }, { calls = { { "shell" } }, usage = { 30, 5 } }, { usage = { 30, 5 } } })
  local session = N.give()
  N.idle()
  T.eq({ true, "finished", { requests = 3, input = 90, output = 15 }, false, { "look" }, "ro1" }, N.lua([[
    local now = agents.of("ro1")
    return { before_roll ~= sessions.path(...), now.phase, now.usage, now.complete, ran, sessions.heading_id(...) }
  ]], session))
  N.has(file, "AGENT_REQUESTS: 3")
  N.has(file, "=>  0:00")
  local C = begin(N.folder)
  reopen(C, N.lua("return sessions.path(...)", session))
  C.lua(SEND)
  T.eq({ true, 0 }, { C.question():find("ro1", 1, true) ~= nil or C.question():find("Fix login", 1, true) ~= nil, C.lua("return #requests") })
  C.child.stop()
end)

local function shows(text, times)
  local ok = N.lua([=[
    local text, times = ...
    return vim.wait(1800, function()
      vim.cmd("redraw")
      local all = {}
      for row = 1, vim.o.lines do
        local cells = {}
        for col = 1, vim.o.columns do cells[col] = vim.fn.screenstring(row, col) end
        all[row] = table.concat(cells)
      end
      local _, count = table.concat(all, "\n"):gsub(vim.pesc(text), "")
      return times and count == times or not times and count > 0
    end, 10)
  ]=], text, times)
  if not ok then error(("the screen does not show %q:\n%s"):format(text, table.concat(N.child.screen(), "\n")), 2) end
end

local function press(keys)
  N.child.keys(keys)
  N.child.settle()
end

test("the whole way with the keys: give, allow, stop, go on, work with the tools, finish, take back", function(file)
  N.lua("require('straps').config.permission_mode = 'deferred' seen_by(require('straps-org.screen').is_seen)")
  N.open(file, "#+TODO: TODO REVIEW | DONE\n* TODO Fix login\n:PROPERTIES:\n:ID: way1\n:END:\n- [ ] Find it\n- [ ] Mend it\n* Other")
  N.child.at(2)
  queue({ { calls = { { "ask" } }, usage = { 30, 5 } }, { hold = true } })
  press(",ma")
  N.yes()
  shows(",my allow  ,mn deny")
  N.lua("vim.wait(550)")
  press(",my")
  T.eq(true, N.lua("return vim.wait(2000, function() return next(held) ~= nil end, 5)"))
  shows("at work")
  press(",ms")
  N.idle()
  shows("stopped")
  local session = N.lua("return records.all()[1].session")
  T.eq("yes", N.lua([=[
    local list = requests[#requests].messages
    local content = list[#list].content
    for _, each in ipairs(content) do
      if each.type == "tool_result" then return type(each.content) == "string" and each.content or each.content[1].text end
    end
  ]=]))

  N.lua([=[
    replies.any = { { calls = { { "org_read", { at = "id:way1" } } }, usage = { 30, 5 } } }
    local reply = _G.reply
    _G.reply = function(request, ctx)
      local last = request.messages[#request.messages].content
      local text = type(last) == "table" and last[1].type == "tool_result" and (type(last[1].content) == "string" and last[1].content
        or last[1].content[1].text)
      local revision = text and text:match("\n%d+\t[^\t\n]+\t(%x+%.[%x.]+)")
      if revision and not _G.updated then
        _G.updated = text
        replies.any = { { calls = { { "org_update", { at = "id:way1", revision = revision, items = { { item = "Find it", action = "check" } }, note = "Found it." } } },
          usage = { 30, 5 } }, { usage = { 30, 5 } } }
      end
      return reply(request, ctx)
    end
    _G.usual_reply = reply
  ]=])
  press(",mc")
  N.yes()
  N.idle()
  T.eq(session, N.lua("return records.all()[1].session"))
  shows("finished")
  N.has(file, "* REVIEW Fix login")
  N.has(file, "- [X] Find it")
  N.has(file, "Found it.")
  N.has(file, ":AGENT_REQUESTS: 4")
  press(",mr")
  N.idle()
  N.has(file, ":AGENT_LAST: Fix login")
  N.lacks(file, ":AGENT: ")
  N.lua("_G.reply = usual_reply seen_by(nil)")
end)

test("an answer goes to the agent whose request is shown at the heading of the cursor", function(file)
  N.lua([=[
    require("straps").config.permission_mode = "deferred"
    seen_by(require("straps-org.screen").is_seen)
    registry.define({ name = "tool.ask_same", kind = "tool", capability = "read",
      source = "return function(input, ctx) return require('straps-org.sessions').confirm(ctx, { 'same text' }, { 'yes', 'no' }) or 'none' end" }, { scope = "global" })
    local screen = require("straps-org.screen")
    _G.answered, _G.usual_answer, _G.usual_review, _G.usual_wait = {}, sessions.answer, sessions.review, screen.SEEN_AFTER
    screen.SEEN_AFTER = 0
    sessions.answer = function(session, id, given) table.insert(answered, given .. " " .. records.of_session(session).id) return true end
    sessions.review = function(session) table.insert(answered, "review " .. records.of_session(session).id) return true end
  ]=])
  local text = ("before\n"):rep(8) .. "* TODO First\n:PROPERTIES:\n:ID: ans1\n:END:\n" .. ("text\n"):rep(60)
    .. "* TODO Second\n:PROPERTIES:\n:ID: ans2\n:END:\nmore text\n* Other\nend"
  N.open(file, text)
  for index, title in ipairs({ "First", "Second" }) do
    N.lua("vim.fn.search('TODO ' .. ..., 'w')", title)
    queue({ { calls = { { "ask_same" } }, usage = { 30, 5 } }, { hold = true } })
    press(",ma")
    N.yes()
    T.eq(true, N.lua([[
      local wanted = ...
      return vim.wait(3000, function()
        return #vim.tbl_filter(function(record) return sessions.request(record.session) ~= nil end, records.all()) == wanted
      end, 5)
    ]], index))
  end
  local function answers(...)
    for _, keys in ipairs({ ... }) do press(keys) end
    N.lua("answered = {} vim.cmd('redraw') vim.wait(100) vim.cmd('redraw') vim.wait(100)")
    press(",my")
    press(",mn")
    return N.lua("return answered")
  end
  T.eq({ "yes ans1", "no ans1" }, answers("gg", "/First<CR>"))
  T.eq({ "yes ans2", "no ans2" }, answers("/Second<CR>", "zz"))
  T.eq({ "review ans1", "review ans1" }, answers("k"))
  T.eq({ "yes ans2", "no ans2" }, answers("/Other<CR>", "yy", "/Second<CR>", "p"))
  shows("Other ⟧═")
  T.eq({}, answers("k"))
  N.saw("no agent works on this heading")
  N.lua("sessions.answer, sessions.review = usual_answer, usual_review require('straps-org.screen').SEEN_AFTER = usual_wait seen_by(nil)")
end)

test("the agents view gives, opens, denies and stops at the rows, and is reached from anywhere", function(file)
  N.open(file, ONE:format("view1"))
  queue({ { calls = { { "ask" } } }, { hold = true } })
  N.lua("require('straps').config.permission_mode = 'deferred'")
  press(",ma")
  N.yes()
  N.lua("vim.cmd('silent! only! | enew!')")
  press(",ml")
  shows("Needs you  1")

  N.lua("vim.api.nvim_win_set_cursor(0, { 3, 0 })")
  press(",mn")
  T.eq(true, N.lua([=[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(win).zindex == 250 then vim.api.nvim_win_close(win, true) return true end
    end
    return false
  ]=]))
  N.lua([=[
    local session = records.all()[1].session
    local request = sessions.request(session)
    assert(sessions.answer(session, request.id, "no"))
  ]=])
  T.eq(true, N.lua("return vim.wait(2000, function() return next(held) ~= nil end, 5)"))
  shows("At work  1")
  N.lua("vim.api.nvim_win_set_cursor(0, { 3, 0 })")
  press(",mo")
  T.eq(true, N.lua("return vim.fn.bufwinid(records.all()[1].session) ~= -1"))
  N.lua("vim.cmd('silent! only! | enew!')")
  press(",ml")
  N.lua("vim.api.nvim_win_set_cursor(0, { 3, 0 })")
  press(",ms")
  N.idle()
  shows("Finished today  1")
  shows("stopped")
end)

local PAIR = "* TODO First %s\n:PROPERTIES:\n:ID: %s\n:END:\nText of First\n* TODO Second %s\n:PROPERTIES:\n:ID: %s\n:END:\nText of Second\n* Last"

local function two_waiting(file, first, second)
  N.lua("require('straps').config.permission_mode = 'deferred' seen_by(function() return true, true end)")
  N.open(file, PAIR:format(first, first, second, second))
  queue({ { calls = { { "ask" } } }, { calls = { { "ask" } } }, hold(), hold() })
  for _, id in ipairs({ first, second }) do
    N.child.at(N.lua("return vim.fn.search('^:ID: ' .. ..., 'nw') - 2", id))
    press(",ma")
    N.yes()
    T.eq(true, N.lua("local id = ... return vim.wait(2000, function() return agents.of(id).request ~= nil end, 5)", id))
  end
  N.child.notices()
end

local function row_of(text) return N.lua("return vim.fn.search('\\\\V' .. ..., 'nw')", text) end
local function waits(id) return N.lua("return agents.of(...).request ~= nil", id) end
local function end_all()
  N.lua([=[
    for _, record in ipairs(records.all()) do sessions.stop(record.session) end
    idle()
    vim.wait(100)
    vim.cmd("silent! wall")
    vim.wait(500, function() return #records.all() == 0 end, 5)
    require("straps").config.permission_mode = nil
  ]=])
end

local OTHER = "these lines belong to another heading or agent"

test("on the drawer that a deleted heading line left behind, the keys do not reach the agent above", function(file)
  two_waiting(file, "od1", "od2")
  N.child.at(row_of("* TODO Second"))
  press("dd")
  local top = N.lua("return vim.fn.line('.')")
  T.eq(":PROPERTIES:", N.lua("return vim.fn.getline('.')"))
  T.eq(":END:", N.lua("return vim.fn.getline(vim.fn.search('^:END:', 'nW'))"))
  local last = N.lua("return vim.fn.search('^:END:', 'nW')")
  local before = N.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
  for _, line in ipairs({ top, row_of(":ID: od2"), last }) do
    for _, key in ipairs({ ",my", ",mn", ",ms", ",mr", ",ma", ",mc" }) do
      N.child.at(line)
      press(key)
      T.eq({ line, key, 1 }, { line, key, #vim.tbl_filter(function(each) return each:find(OTHER, 1, true) ~= nil end, N.child.notices()) })
      T.eq(false, N.question())
    end
  end
  T.eq({ true, true, 2 }, { waits("od1"), waits("od2"), N.lua("return #requests") })
  T.eq(before, N.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
  N.lua("local usual = sessions.show sessions.show = function(session) _G.shown_session = session sessions.show = usual end")
  press(",mo")
  T.eq(N.lua("return agents.of('od1').session"), N.lua("return shown_session"))
  N.child.at(row_of("Text of Second"))
  press(",my")
  T.eq(true, N.lua("return vim.wait(2000, function() return agents.of('od1').request == nil end, 5)"))
  T.eq(true, waits("od2"))
  end_all()
end)

test("on the planning line that a deleted heading line left behind, the keys do not reach the agent above", function(file)
  two_waiting(file, "pl1", "pl2")
  for _, word in ipairs({ "SCHEDULED", "DEADLINE", "CLOSED" }) do
    N.lua("local row, line = ... vim.api.nvim_buf_set_lines(0, row, row, false, { line })", row_of("* TODO Second"), word .. ": <2026-12-26 Sat>")
    N.child.at(row_of("* TODO Second"))
    press("dd")
    T.eq(word .. ": <2026-12-26 Sat>", N.lua("return vim.fn.getline('.')"))
    local line = N.lua("return vim.fn.line('.')")
    for _, key in ipairs({ ",my", ",mn", ",ms", ",mr", ",ma", ",mc" }) do
      N.child.at(line)
      press(key)
      T.eq({ word, key, 1 }, { word, key, #vim.tbl_filter(function(each) return each:find(OTHER, 1, true) ~= nil end, N.child.notices()) })
      T.eq(false, N.question())
    end
    T.eq({ true, true }, { waits("pl1"), waits("pl2") })
    N.child.at(line)
    press("dd")
    N.lua("local row = ... vim.api.nvim_buf_set_lines(0, row, row, false, { '* TODO Second pl2' })", line - 1)
  end
  N.lua("vim.api.nvim_buf_set_lines(0, 1, 1, false, { 'SCHEDULED: <2026-12-26 Sat>' })")
  N.child.at(2)
  press(",my")
  T.eq(true, N.lua("return vim.wait(2000, function() return agents.of('pl1').request == nil end, 5)"))
  end_all()
end)

test("on the logbook that a deleted heading line left behind, the keys do not reach the agent above", function(file)
  two_waiting(file, "lb1", "lb2")
  N.child.at(row_of("* TODO Second"))
  press("dd")
  local from = row_of("Text of First") + 5
  T.eq({ ":END:", ":LOGBOOK:", "Text of Second" }, N.lua("local at = ... return { vim.fn.getline(at - 1), vim.fn.getline(at), vim.fn.getline(at + 3) }", from))
  local clock = N.lua("return vim.fn.getline(...)", from + 1)
  local function refused(line, keys)
    for _, key in ipairs(keys) do
      N.child.at(line)
      press(key)
      T.eq({ line, key, 1 }, { line, key, #vim.tbl_filter(function(each) return each:find(OTHER, 1, true) ~= nil end, N.child.notices()) })
    end
  end
  for line = from, from + 2 do refused(line, { ",ms", ",my", ",mn", ",mr", ",ma", ",mc" }) end
  local function leftover(lines) N.lua("local from, to, lines = ... vim.api.nvim_buf_set_lines(0, from, to, false, lines)", from - 1, row_of("Text of Second") - 1, lines) end
  leftover({ "", "", ":LOGBOOK:", "- Note taken on [2026-12-26 Sat 10:00] \\\\", "  some text", clock, ":END:", "", ":NOTES:", "more", ":END:" })
  for _, line in ipairs({ from + 2, from + 4, from + 6, from + 9 }) do refused(line, { ",ms" }) end
  leftover({ clock })
  refused(from, { ",ms" })
  T.eq({ true, true }, { waits("lb1"), waits("lb2") })
  leftover({ "Text between", ":LOGBOOK:", clock, ":END:" })
  N.child.at(from + 2)
  press(",my")
  T.eq(true, N.lua("return vim.wait(2000, function() return agents.of('lb1').request == nil end, 5)"))
  N.child.at(row_of(":LOGBOOK:"))
  T.eq(true, N.lua("return vim.fn.line('.')") < from)
  N.child.notices()
  press(",ms")
  T.eq(true, N.lua("local session = agents.of('lb1').session return vim.wait(1500, function() return not loop.running(session) end, 5)"))
  T.eq(true, waits("lb2"))
  end_all()
end)

test("a key at a heading parses its section once, for the address", function(file)
  N.open(file, ONE:format("near1"))
  N.lua("vim.api.nvim_buf_set_lines(0, 5, 5, false, vim.split(('text\\n'):rep(200) .. '- item', '\\n'))")
  local parsed = N.lua([=[
    local parse, context = require("straps-org.parse"), actions.context
    local usual, count = parse.section, 0
    vim.api.nvim_win_set_cursor(0, { 150, 0 })
    local ctx = context()
    parse.section = function(...) count = count + 1 return usual(...) end
    actions.guard(function() return agents.stop(ctx) end)
    parse.section = usual
    return count
  ]=])
  T.eq(1, parsed)
  N.saw("no agent works on this heading")
end)

test("the own drawer, and one with the same or without ID and AGENT, still reach the agent", function(file)
  for number, more in ipairs({ "", "\n:PROPERTIES:\n:ID: own%d\n:END:", "\n:PROPERTIES:\n:CUSTOM_ID: x%d\n:END:", "\n:LOGBOOK:\n:ID: x%d\n:END:",
    "\n#+begin_example\n:PROPERTIES:\n:ID: x%d\n:END:\n#+end_example" }) do
    local id = "own" .. number
    N.lua("require('straps').config.permission_mode = 'deferred' seen_by(function() return true, true end)")
    N.open(file, ONE:format(id))
    queue({ { calls = { { "ask" } } }, {} })
    N.give()
    T.eq(true, N.lua("local id = ... return vim.wait(2000, function() return agents.of(id).request ~= nil end, 5)", id))
    local line = 3
    if more ~= "" then
      N.lua("vim.api.nvim_buf_set_lines(0, -2, -2, false, vim.split(..., '\\n'))", more:format(number):sub(2))
      line = N.lua("return vim.fn.search('ID: ', 'bw')")
    end
    N.child.at(line)
    press(",my")
    T.eq({ number, true }, { number, N.lua("local id = ... return vim.wait(2000, function() return agents.of(id).request == nil end, 5)", id) })
    N.idle()
  end
  end_all()
end)

test("a drawer with the same ID and another AGENT, or in a list, belongs to another agent", function(file)
  two_waiting(file, "ag1", "ag2")
  for _, drawer in ipairs({ { ":PROPERTIES:", ":ID: ag1", ":AGENT: Somebody 0000", ":END:" }, { "- one", "  :PROPERTIES:", "  :ID: zz", "  :END:" } }) do
    local line = row_of("Text of First")
    N.lua("local line, lines = ... vim.api.nvim_buf_set_lines(0, line, line, false, lines)", line, drawer)
    N.child.at(line + 3)
    press(",my")
    N.saw(OTHER)
    T.eq(true, waits("ag1"))
  end
  end_all()
end)

test("in the agenda and in the agents view the row counts, whatever the cursor of the file stands on", function(file)
  two_waiting(file, "av1", "av2")
  N.child.at(row_of("* TODO Second"))
  press("dd")
  N.lua("vim.cmd('silent write') vim.wait(100)")
  press(",ml")
  shows("Needs you  2")
  N.lua("vim.api.nvim_win_set_cursor(0, { vim.fn.search('First av1', 'nw'), 0 })")
  N.child.notices()
  press(",mn")
  T.eq({ true, true }, { N.lua("return vim.wait(2000, function() return agents.of('av1').request == nil end, 5)"), waits("av2") })
  N.lua("local id = ... for line = 1, vim.fn.line('$') do if vim.fn.getline(line):find('Second av2') then vim.api.nvim_win_set_cursor(0, { line, 0 }) end end")
  press(",mn")
  T.eq(true, N.lua("return vim.wait(2000, function() return agents.of('av2').request == nil end, 5)"))
  N.lua("require('straps-org.agenda').open({ parts = { { type = 'tasks' } } })")
  shows("First")
  N.lua("vim.api.nvim_win_set_cursor(0, { vim.fn.search('First av1', 'nw'), 0 })")
  press(",ms")
  T.eq(true, N.lua("local session = agents.of('av1').session return vim.wait(1500, function() return not loop.running(session) end, 5)"))
  T.eq(true, N.lua("return loop.running(agents.of('av2').session)"))
  for _, each in ipairs(N.child.notices()) do T.eq(nil, each:find(OTHER, 1, true)) end
  end_all()
end)

test("the menu names the group of the agent keys, in a file and in the agenda", function(file)
  N.open(file, ONE:format("menu1"))
  for _, place in ipairs({ "file", "agenda" }) do
    if place == "agenda" then press(",ml") end
    local text = N.lua([=[
      local seen
      local wait, api_open = vim.fn.getcharstr, vim.api.nvim_open_win
      vim.fn.getcharstr = function() return "\27" end
      vim.api.nvim_open_win = function(buf, ...)
        local rows = {}
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
          for _, chunk in ipairs(mark[4].virt_text or {}) do rows[#rows + 1] = chunk[1] end
        end
        seen = table.concat(rows)
        return api_open(buf, ...)
      end
      vim.fn.maparg(",", "n", false, true).callback()
      vim.fn.getcharstr, vim.api.nvim_open_win = wait, api_open
      return seen
    ]=])
    T.eq({ place, true }, { place, text:find("m    agent …", 1, true) ~= nil or text })
  end
end)

test("a setup file that is not read blocks the start, and names the file and the reason", function(file)
  N.put("other/limits.org", "#+PROPERTY: TOOLS read")
  N.lua("vim.fn.mkdir(folder .. '/org/folder.org', 'p') vim.fn.writefile({ '#+PROPERTY: TOOLS read\\r#+PROPERTY: BUDGET 5' }, folder .. '/org/mac.org')")
  for _, each in ipairs({ { "gone.org", "/org/gone.org is not read, so nobody knows its limits: it does not exist" },
    { N.folder .. "/other/limits.org", "/other/limits.org is not read, so nobody knows its limits: outside the Org files" },
    { "folder.org", "it is not a file" }, { "mac.org", "it has line endings of old Macs" }, { "https://example.com/x.org", "only files on this computer are read" } }) do
    N.open(file, "#+SETUPFILE: " .. each[1] .. "\n* TODO Fix login\nText", 2)
    N.act("assign")
    N.saw(each[2])
    T.eq(false, N.question())
  end
  N.put("org/later.org", "#+PROPERTY: TOOLS read")
  N.open(file, "#+SETUPFILE: later.org\n* TODO Fix login\nText", 2)
  N.act("assign")
  N.ready()
  N.lua("vim.uv.fs_unlink(folder .. '/org/later.org')")
  N.yes()
  N.saw("later.org is not read, so nobody knows its limits: it does not exist")
  T.eq({ false, 0 }, { N.question(), N.lua("return #requests") })
  N.lacks(file, "AGENT")
end)

local PAGES = [=[
  local key, rows = ..., {}
  for step = 1, 60 do
    local win = asked()
    if not win then return { rows, "closed" } end
    vim.wait(70)
    vim.cmd("redraw")
    local place = vim.api.nvim_win_get_position(win)
    for row = 1, vim.api.nvim_win_get_height(win) do
      local cells = {}
      for col = 1, vim.api.nvim_win_get_width(win) do cells[col] = vim.fn.screenstring(place[1] + row + 1, place[2] + col + 1) end
      rows[#rows + 1] = table.concat(cells)
    end
    local _, config = asked()
    if not vim.inspect(config.footer):find("show the rest", 1, true) then return { rows, "end" } end
    vim.api.nvim_feedkeys(vim.keycode(step % 2 == 0 and "y" or key), "mtx", false)
  end
  return { rows, "more" }
]=]

local function pages(key)
  local rows = {}
  for _ = 1, 10 do
    local seen, state = unpack(N.lua(PAGES, key))
    vim.list_extend(rows, seen)
    if state == "end" then N.key("n") end
    if state ~= "more" then return rows end
  end
  error("the text has no end")
end

test("each part of a long text is on the screen before yes counts", function(file)
  local sizes = { { 110, 40 }, { 40, 12 }, { 24, 7 } }
  for number, size in ipairs(sizes) do
    N.lua("vim.o.columns, vim.o.lines = ... vim.o.display, vim.o.scrolloff = 'uhex', 99", size[1], size[2])
    for _, kind in ipairs({ "short", "mixed", "wide", "one" }) do
      local lines, total = {}, 0
      for row = 1, kind == "one" and 1 or 12 do
        local words = {}
        for _ = 1, kind == "one" and 200 or kind == "short" and 1 or row % 5 == 0 and 60 or 3 do
          total = total + 1
          words[#words + 1] = (kind == "wide" and "漢字" or "") .. ("Q%04dZ"):format(total)
        end
        lines[row] = table.concat(words, " ")
      end
      N.open(file, "* TODO Fix login\n" .. table.concat(lines, "\n"))
      N.act("assign")
      N.ready()
      local seen, missing = {}, {}
      for word in table.concat(pages(number % 2 == 0 and "<C-f>" or "y")):gmatch("Q(%d%d%d%d)Z") do seen[tonumber(word)] = true end
      for each = 1, total do if not seen[each] then missing[#missing + 1] = each end end
      T.eq({ size, kind, {} }, { size, kind, missing })
    end
    local solid = {}
    for each = 1, 200 do solid[each] = ("Q%04dZ"):format(each) end
    solid = table.concat(solid)
    N.open(file, "* TODO Fix login\n" .. solid)
    N.act("assign")
    N.ready()
    local rows, width, missing = {}, N.lua("return vim.api.nvim_win_get_width((asked()))"), 0
    for _, row in ipairs(pages("y")) do rows[vim.trim(row)] = true end
    for at = 1, #solid, width do if not rows[solid:sub(at, at + width - 1)] then missing = missing + 1 end end
    T.eq({ size, 0 }, { size, missing })
  end
  T.eq("uhex", N.lua("return vim.o.display"))
  N.lua("vim.o.columns, vim.o.lines = 110, 40 vim.o.display, vim.o.scrolloff = 'lastline', 0")
end)

test("a session with limits cannot change session files with Straps' file tools", function(file)
  N.lua("vim.uv.fs_symlink(folder .. '/sessions', folder .. '/other/link') vim.uv.fs_symlink(folder .. '/other', folder .. '/other/up')")
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: sfa\n:TOOLS: read edit delete\n:END:\nText")
  local session = N.give()
  N.idle()
  N.lua("vim.uv.fs_symlink(sessions.path(...), folder .. '/other/notes.txt')", session)
  local out = N.lua([=[
    local session = ...
    local path = sessions.path(session)
    local name = vim.fs.basename(path)
    local sentence = { old_string = "This session works on", new_string = "nothing", replace_all = true }
    local calls = {
      { "edit_file", vim.tbl_extend("force", { path = path }, sentence) },
      { "edit_file", vim.tbl_extend("force", { path = "sessions/" .. name }, sentence) },
      { "edit_file", vim.tbl_extend("force", { path = "other/link/../sessions/" .. name }, sentence) },
      { "edit_file", vim.tbl_extend("force", { path = "other/up/link/" .. name }, sentence) },
      { "edit_file", vim.tbl_extend("force", { path = "other/notes.txt" }, sentence) },
      { "write_file", { path = path .. ".meta", content = "{}" } },
      { "write_file", { path = "sessions/new.straps", content = "x" } },
      { "delete_file", { path = path } },
      { "delete_files", { paths = { "other/plain.txt", path } } },
      { "move_file", { from = path, to = "other/a.txt" } },
      { "move_file", { from = "other/plain.txt", to = path } },
      { "move_files", { moves = { { from = "other/plain.txt", to = "other/b.txt" }, { from = path, to = "other/c.txt" } } } },
    }
    local before = table.concat(vim.fn.readfile(path), "\n")
    vim.fn.writefile({ "x" }, folder .. "/other/plain.txt")
    local allowed = {}
    for index, call in ipairs(calls) do
      local ok, reason = registry.gate_tool(call[1], call[2], { bufnr = session })
      if ok or not tostring(reason):find("cannot change the files of sessions", 1, true) then allowed[#allowed + 1] = { index, call[1], tostring(reason) } end
    end
    local set = require("straps.findings").set_locations(session, { items = { { filename = path, lnum = 1, text = "a" } } })
    local bulk, reason = registry.gate_tool("bulk_replace", { pattern = "This", replacement = "That" }, { bufnr = session })
    local child, settings = child_of(session), require("straps").config
    local usual = settings.session_dir
    settings.session_dir = folder .. "/other"
    local elsewhere = registry.gate_tool("edit_file", { path = path, old_string = "x", new_string = "y" }, { bufnr = session })
    settings.session_dir = usual
    if elsewhere then allowed[#allowed + 1] = "an open transcript in another folder" end
    return { allowed, bulk, tostring(reason):find("cannot change the files of sessions", 1, true) ~= nil,
      (registry.gate_tool("read_file", { path = path }, { bufnr = session })),
      (registry.gate_tool("edit_file", { path = "other/plain.txt", old_string = "x", new_string = "y" }, { bufnr = session })),
      (registry.gate_tool("edit_file", { path = path, old_string = "x", new_string = "y" }, { bufnr = child })),
      before == table.concat(vim.fn.readfile(path), "\n") }
  ]=], session)
  T.eq({ {}, false, true, true, true, false, true }, out)
  local function given(id)
    N.give()
    return N.lua("return records.of_id(...).session", id)
  end
  N.open(file, ONE:format("sfb"))
  T.eq(true, N.lua("local session = ... return (registry.gate_tool('edit_file', { path = sessions.path(session), old_string = 'x', new_string = 'y' }, "
    .. "{ bufnr = session }))", given("sfb")))
  N.idle()
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: sfc\n:MODEL: small\n:END:")
  T.eq(false, N.lua("local session = ... return (registry.gate_tool('edit_file', { path = sessions.path(session), old_string = 'x', new_string = 'y' }, "
    .. "{ bufnr = session }))", given("sfc")))
end)

test("an error while the new session is checked leaves no session", function(file)
  for number, each in ipairs({ { "state", "parse" }, { "registry", "scope_parent" } }) do
    N.open(file, ONE:format("he" .. number))
    N.act("assign")
    N.ready()
    local before = N.lua("return { #sessions.list(), #vim.fn.readdir('sessions') }")
    N.lua([=[
      local module, name = ...
      module = require("straps." .. module)
      local usual, create = module[name], state.new_session
      state.new_session = function(...)
        state.new_session = create
        local out = create(...)
        module[name] = function() module[name] = usual error("injected " .. name, 0) end
        _G.restore = function() module[name] = usual end
        return out
      end
    ]=], each[1], each[2])
    N.yes()
    N.lua("restore()")
    T.eq(before, N.lua("return { #sessions.list(), #vim.fn.readdir('sessions') }"))
    N.saw("injected " .. each[2])
    N.lacks(file, "AGENT")
  end
end)

local HOSTILE = [==[
  local bad = { wrap = false, linebreak = true, list = true, showbreak = ("x"):rep(40), number = true, relativenumber = true, numberwidth = 20,
    signcolumn = "yes:9", statuscolumn = ("s"):rep(30), foldcolumn = "9", foldenable = true, foldmethod = "expr", foldexpr = "v:lnum>1?1:0", foldlevel = 0,
    foldminlines = 0, conceallevel = 3, concealcursor = "nvic", spell = true, scrolloff = 999, sidescrolloff = 999, smoothscroll = false,
    winhighlight = "Normal:Ignore,NormalFloat:Ignore", winblend = 100, breakindent = true, breakindentopt = "shift:60", rightleft = true, scrollbind = true,
    cursorbind = true, cursorline = true, colorcolumn = "1,2,3", virtualedit = "all", winbar = "WINBAR", listchars = "eol:$,tab:>-", fillchars = "eob:z",
    winfixbuf = false, eventignorewin = "WinScrolled", diff = false }
  _G.wanted_bad = bad
  function _G.spoil(names)
    for name, value in pairs(bad) do
      if not names or names[name] then pcall(vim.api.nvim_set_option_value, name, value, { win = 0, scope = "local" }) end
    end
    if not names then vim.o.display = "" vim.bo.tabstop = 60 vim.bo.syntax = "org" end
  end
]==]

local function shown_text()
  return N.lua([[
    vim.cmd("redraw")
    local win, rows = asked(), {}
    if not win then return "" end
    local place, shift = vim.api.nvim_win_get_position(win), vim.fn.getwininfo(win)[1].textoff
    for row = place[1] + 2, place[1] + 1 + vim.api.nvim_win_get_height(win) do
      local cells = {}
      for col = place[2] + 2 + shift, place[2] + 1 + vim.api.nvim_win_get_width(win) do cells[#cells + 1] = vim.fn.screenstring(row, col) end
      rows[#rows + 1] = table.concat(cells)
    end
    return table.concat(rows)
  ]])
end

local function text_on_screen() return table.concat(N.child.screen(), "\n") end

test("no option of the user hides text of the question, also not from autocommands", function(file)
  local text = "* TODO Fix\n:PROPERTIES:\n:ID: %s\n:END:\nvisible {{{\n  secret one\n        secret two }}}\nend"
  N.lua(HOSTILE)
  for number, events in ipairs({ {}, { "BufWinEnter", "WinEnter", "FileType", "BufEnter", "WinNew", "WinResized" } }) do
    N.open(file, text:format("op" .. number))
    N.lua([[
      _G.kept = {}
      for name, value in pairs(wanted_bad) do
        kept[name] = vim.api.nvim_get_option_value(name, { scope = "global" })
        pcall(vim.api.nvim_set_option_value, name, value, { scope = "global" })
      end
      if #... > 0 then vim.api.nvim_create_autocmd(..., { group = vim.api.nvim_create_augroup("Hostile", {}), callback = function() spoil() end }) end
    ]], events)
    N.act("assign")
    N.ready()
    local wrong = N.lua([[
      local win, out = asked(), {}
      for name, value in pairs(wanted_bad) do
        if vim.deep_equal(vim.api.nvim_get_option_value(name, { win = win }), value) and not ({ winfixbuf = 1, diff = 1, foldlevel = 1, winbar = 1 })[name] then out[#out + 1] = name end
      end
      return out
    ]])
    local shown = text_on_screen()
    N.lua([[
      pcall(vim.api.nvim_del_augroup_by_name, "Hostile")
      for name, value in pairs(kept) do vim.api.nvim_set_option_value(name, value, { scope = "global" }) end
    ]])
    T.eq({ number, {} }, { number, wrong })
    T.eq(nil, shown:match("⟦.*$"):find("WINBAR", 1, true))
    for _, part in ipairs({ "visible {{{", "secret one", "secret two }}}", "end" }) do T.eq({ part, true }, { part, shown:find(part, 1, true) ~= nil }) end
    N.key("n")
    N.lacks(file, "AGENT")
  end
end)

test("an option that hides text after the question opened keeps yes from counting, once for each change", function(file)
  N.lua(HOSTILE)
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: oq1\n:END:\nx {{{\n  secret }}}")
  queue({ hold() })
  N.act("assign")
  N.ready()
  N.lua("agents.QUIET = 100")
  for _, name in ipairs({ "foldenable", "conceallevel", "wrap", "rightleft", "winblend", "winhighlight", "statuscolumn", "showbreak", "scrollbind", "foldenable" }) do
    N.lua("local name = ... vim.api.nvim_win_call(asked(), function() spoil({ [name] = true }) end)", name)
    N.key("y")
    T.eq({ name, true, true }, { name, N.question() ~= false, N.lua("return not vim.deep_equal(vim.wo[asked()][...], wanted_bad[...])", name) })
  end
  N.lacks(file, "AGENT")
  local told = table.concat(N.child.notices(), "\n")
  for _, name in ipairs({ "foldenable", "scrollbind" }) do
    T.eq({ name, 1 }, { name, select(2, told:gsub("the option " .. name .. " of the question window was changed", "")) })
  end
  N.lua("local buf = vim.api.nvim_win_get_buf((asked())) vim.bo[buf].modifiable = true vim.api.nvim_buf_set_lines(buf, -2, -1, false, { 'nothing' })")
  N.key("y")
  T.eq(true, N.question():find("  secret }}}", 1, true) ~= nil)
  N.lua("vim.wait(150) vim.api.nvim_win_call(asked(), function() spoil({ cursorline = true, colorcolumn = true }) end)")
  N.key("y")
  N.lua("agents.QUIET = 20")
  T.eq(false, N.question())
  started()
  let_go()
  N.idle()
end)

test("whatever keys, sizes and options are used, yes starts the agent only after every word was on the screen", function(file)
  local seed = tonumber(vim.env.SEED or 11)
  local function pick(list)
    seed = (seed * 16807) % 2147483647
    return list[seed % #list + 1]
  end
  local keys = { "y", "y", "y", "j", "5j", "k", "G", "gg", "20G", "}", "3}", ")", "$", "<C-End>", "<C-f>", "3<C-f>", "<C-d>", "9<C-d>", "50<C-e>", "<C-y>", "<C-b>", "w", "300w",
    "400l", "zt", "zz", "zb", "z+", "50%", "L", "<S-Down>", "9<CR>", "/w1<CR>", "3<ScrollWheelDown>", "<Space>", "gj", "7gj" }
  local options = { "number", "relativenumber", "scrolloff=8", "sidescrolloff=5", "cursorline", "foldenable", "nowrap", "conceallevel=3", "list", "showbreak=>>>>", "linebreak",
    "nosmoothscroll", "signcolumn=yes", "winhighlight=" }
  local forced = { "", "", "number", "relativenumber", "scrolloff=99", "cursorline" }
  N.lua("_G.size = { vim.o.columns, vim.o.lines }")
  for round = 1, tonumber(vim.env.ROUNDS or 12) do
    local count, lines, last = 0, {}, nil
    for row = 1, pick({ 1, 4, 9, 30 }) do
      local words = {}
      for _ = 1, pick({ 0, 1, 5, 20, 90, 200 }) do
        count = count + 1
        words[#words + 1] = pick({ "", "", "漢字", "\t" }) .. ("Q%04dZ"):format(count)
      end
      lines[row] = table.concat(words, " ")
    end
    N.lua("vim.o.columns, vim.o.lines = ...", pick({ 28, 40, 80, 110 }), pick({ 11, 16, 24, 40 }))
    N.lua([[
      local option, group = ..., vim.api.nvim_create_augroup("Hostile", {})
      if option ~= "" then vim.api.nvim_create_autocmd({ "WinScrolled", "CursorMoved", "WinEnter" }, { group = group, callback = function() if asked() then vim.cmd("setlocal " .. option) end end }) end
    ]], pick(forced))
    N.open(("org/%s%d.org"):format(("p"):rep(pick({ 1, 5, 9, 14, 19, 25 })), round), "* TODO Fix\n:PROPERTIES:\n:ID: rk" .. round .. "\n:END:\n" .. table.concat(lines, "\n"))
    queue({ {} })
    N.act("assign")
    N.ready()
    local seen, log = {}, {}
    for step = 1, 1500 do
      N.lua("vim.wait(60)")
      for word in shown_text():gmatch("Q(%d%d%d%d)Z") do seen[tonumber(word)] = true end
      if N.lua("return not asked()") then break end
      if step > 30 then last = "y" elseif step % 9 == 0 then
        last = pick(options)
        N.lua("local option = ... vim.api.nvim_win_call(asked(), function() vim.cmd('setlocal ' .. option) end)", last)
      elseif step % 11 == 0 then
        N.lua("vim.o.columns, vim.o.lines = ...", pick({ 28, 40, 80, 110 }), pick({ 11, 16, 24, 40 }))
        last = "size"
      else last = pick(keys) end
      log[#log + 1] = last
      if step % 9 ~= 0 and last ~= "size" or step > 30 then N.child.keys(last) end
    end
    T.eq({ round, false }, { round, N.question() }, table.concat(log, " "))
    local missing = {}
    for each = 1, count do if not seen[each] then missing[#missing + 1] = each end end
    T.eq({ round, {} }, { round, missing }, table.concat(log, " "))
    N.idle()
    N.lua("vim.api.nvim_del_augroup_by_name('Hostile')")
  end
  N.lua("vim.o.columns, vim.o.lines = unpack(size)")
end)

test("a key that is held down does not run through the text, and a text that fits needs one key", function(file)
  N.lua("_G.size = { vim.o.columns, vim.o.lines } vim.o.columns, vim.o.lines = 80, 24 agents.QUIET, agents.STANDS = usual_quiet, usual_stands")
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: ho1\n:END:\n" .. ("a line\n"):rep(60) .. "end")
  N.act("assign")
  N.ready()
  local function top() return N.lua("return vim.fn.line('w0', (asked()))") end
  N.key("y")
  local second = top()
  T.eq(true, second > 1)
  for _ = 1, 25 do N.child.keys("y") N.lua("vim.wait(33)") end
  T.eq({ true, second }, { N.question() ~= false, top() })
  N.lua("vim.wait(260)")
  N.child.keys("G")
  local last = top()
  N.child.keys("y")
  T.eq({ true, last }, { last > second, top() })
  N.lua("vim.wait(260)")
  N.key("y")
  T.eq(true, top() > second)
  N.key("n")
  N.lua("vim.o.columns, vim.o.lines = unpack(size)")
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: ho2\n:END:\nText")
  N.act("assign")
  N.key("y")
  T.eq(false, N.question())
  N.lua("agents.QUIET, agents.STANDS = 20, 20")
  N.idle()
end)

test("a result that is only in the buffer is named with what a reload does", function(file)
  running("ur1", file)
  N.lua("vim.api.nvim_buf_set_lines(0, -1, -1, false, { '* Mine' })")
  let_go()
  N.idle()
  N.saw("only in its buffer. Save the buffer: a reload loses the edit")
end)

test("each wide character of a long paragraph is on the screen before yes counts", function(file)
  N.lua("_G.size = { vim.o.columns, vim.o.lines } vim.o.columns, vim.o.lines = 43, 16")
  for _, case in ipairs({ { 21, 17 }, { 328, 16 }, { 458, 15 } }) do
    local seed, rows = unpack(case)
    local at, value, parts = 0, seed, {}
    while at < 420 do
      value = (value * 16807) % 2147483647
      local chars = {}
      for index = 1, 5 + value % 60 do chars[index] = vim.fn.nr2char(((value + index * 7) % 16 == 0 and 0x100 or 0x4E00) + at + index, true) end
      at = at + #chars
      parts[#parts + 1] = table.concat(chars)
    end
    N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: wi" .. seed .. "\n:END:\n" .. table.concat(parts, " "))
    N.act("assign")
    N.ready()
    N.child.keys("Gzt")
    N.child.keys(rows .. "<C-e>")
    local seen = {}
    for _ = 1, 90 do
      N.lua("vim.wait(60)")
      for _, char in ipairs(vim.fn.split(shown_text(), "\\zs")) do seen[char] = true end
      if N.lua("return vim.inspect(select(2, asked()).footer):find('show the rest', 1, true) == nil") then break end
      N.child.keys("y")
    end
    local missing = {}
    for _, char in ipairs(vim.fn.split(table.concat(parts), "\\zs")) do if not seen[char] then missing[#missing + 1] = char end end
    T.eq({ seed, {} }, { seed, missing })
    N.key("n")
  end
  N.lua("vim.o.columns, vim.o.lines = unpack(size)")
end)

test("a character before a tab that wraps in the last row is on the screen before yes counts", function(file)
  N.lua("_G.size = { vim.o.columns, vim.o.lines } vim.o.columns, vim.o.lines = 43, 16")
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: ta1\n:END:\n" .. ("filler\n"):rep(14) .. ("row\n"):rep(9) .. ("x"):rep(36) .. "Q\t\nend")
  N.act("assign")
  N.ready()
  N.child.keys("G10kzt")
  N.lua("vim.wait(60)")
  T.eq({ false, true }, { shown_text():find("Q", 1, true) ~= nil, shown_text():find("xxx@@@", 1, true) ~= nil })
  local is_seen = false
  for _ = 1, 30 do
    N.child.keys("y")
    N.lua("vim.wait(60)")
    is_seen = is_seen or shown_text():find("Q", 1, true) ~= nil
    if not N.question() then break end
  end
  T.eq({ false, true }, { N.question(), is_seen })
  N.idle()
  N.lua("vim.o.columns, vim.o.lines = unpack(size)")
end)

test("a question that is closed without events gives no error and leaves the keys to the user", function(file)
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: nc1\n:END:\n" .. ("a line\n"):rep(90) .. "end")
  for _, is_ready in ipairs({ true, false, true, false }) do
    N.act("assign")
    if is_ready then N.key("y") end
    N.lua("vim.cmd('noautocmd close') vim.wait(60)")
    N.child.settle()
    N.child.keys("G")
    T.eq({ is_ready, true, 0 }, { is_ready, N.lua("local at = vim.fn.line('.') vim.cmd('normal! gg') return at > 90"), N.lua("return #records.all()") })
  end
end)

test("on a narrow or low screen the footer begins with the key, and yes goes on to the end", function(file)
  N.lua("_G.size = { vim.o.columns, vim.o.lines }")
  local words = {}
  for each = 1, 60 do words[each] = ("Q%04dZ"):format(each) .. (each % 5 == 0 and "\t" or " ") end
  for number, size in ipairs({ { 24, 8 }, { 30, 8 }, { 40, 7 } }) do
    N.lua("vim.o.columns, vim.o.lines = ...", unpack(size))
    N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: na" .. number .. "\n:END:\n" .. table.concat(words))
    N.act("assign")
    N.ready()
    local row = N.lua("vim.cmd('redraw') local win = asked() return vim.api.nvim_win_get_position(win)[1] + vim.api.nvim_win_get_height(win) + 2")
    local footer = N.child.screen()[row]
    T.eq({ size, true }, { size, footer:find("╰ y show the rest " .. (size[1] == 24 and "n " or "%(%d+%%%) "):gsub("^n", " n")) ~= nil }, footer)
    N.yes()
    T.eq({ size, false }, { size, N.question() })
    N.idle()
  end
  N.lua("vim.o.columns, vim.o.lines = unpack(size)")
end)

test("text that was on the screen for a moment only does not count as shown", function(file)
  N.lua("_G.size = { vim.o.columns, vim.o.lines } vim.o.columns, vim.o.lines = 110, 20")
  local function footer() return N.lua("vim.wait(80) return select(2, asked()).footer[2][1]") end
  for number, text in ipairs({ ("a line\n"):rep(90) .. "end", ("word "):rep(900) }) do
    N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: mo" .. number .. "\n:END:\n" .. text)
    N.act("assign")
    N.ready()
    if number == 2 then N.child.keys("Gzt") end
    local before = footer()
    N.lua([[
      vim.api.nvim_create_autocmd("WinScrolled", { once = true, callback = function()
        local win = asked()
        vim.defer_fn(function() vim.api.nvim_win_call(win, function() vim.cmd("normal! " .. (vim.fn.line("$") > 50 and "gg0" or "0")) end) end, 10)
      end })
    ]])
    N.child.keys(number == 1 and "G" or "$")
    T.eq({ number, before }, { number, footer() })
    N.key("n")
  end
  N.lua("vim.o.columns, vim.o.lines = unpack(size)")
end)

test("a row that Neovim covers with a mark at the start or the end of a cut line does not count as shown", function(file)
  N.lua("_G.size = { vim.o.columns, vim.o.lines } vim.o.columns, vim.o.lines = 60, 16")
  local words = {}
  for each = 1, 400 do words[each] = ("Q%04dZ"):format(each) end
  for more = -3, 1 do
    N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: cv" .. more .. "\n:END:\n" .. table.concat(words, " "))
    N.act("assign")
    N.ready()
    local seen, key = {}, (N.lua("return vim.api.nvim_win_get_height((asked()))") + more) .. "<C-e>"
    for step = 1, 90 do
      N.lua("vim.wait(40)")
      for word in shown_text():gmatch("Q(%d%d%d%d)Z") do seen[word] = true end
      if N.lua("return vim.inspect(select(2, asked()).footer):find('show the rest', 1, true) == nil") then break end
      N.child.keys(step < 12 and key or "y")
    end
    T.eq({ more, 400 }, { more, vim.tbl_count(seen) })
    N.key("n")
  end
  N.lua("vim.o.columns, vim.o.lines = unpack(size)")
end)

test("yes leads to the first part that was not shown, also after a jump, and a change of size keeps what was shown", function(file)
  local seen = {}
  local function state()
    N.lua("vim.wait(60)")
    for word in shown_text():gmatch("line%d%d%d") do seen[word] = true end
    return N.lua([[
      local win, config = asked()
      if not win then return false end
      return { tonumber(vim.inspect(config.footer):match("show the rest %((%d+)%%%)")) or 0, vim.fn.line("w0", win) }
    ]])
  end
  N.lua("_G.size = { vim.o.columns, vim.o.lines } vim.o.columns, vim.o.lines = 110, 20")
  local words = {}
  for each = 1, 90 do words[each] = ("line%03d"):format(each) end
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: jp1\n:END:\n" .. table.concat(words, "\n"))
  N.act("assign")
  N.ready()
  local first = state()
  T.eq(true, first[1] > 50 and first[1] < 100, first[1])
  N.child.keys("L")
  T.eq(first, state())
  N.child.keys("6<C-e>")
  T.eq(true, state()[1] < first[1])
  first = state()
  N.child.keys("G")
  local jumped = state()
  T.eq({ true, true }, { jumped[1] > 0 and jumped[1] < first[1], jumped[2] > 80 }, vim.inspect(jumped))
  N.key("y")
  local after = state()
  T.eq({ true, true }, { after[1] < jumped[1], after[2] > 1 and after[2] < 30 }, vim.inspect(after))
  N.lua("vim.o.lines = 14")
  T.eq(after[1], state()[1])
  N.lua("vim.o.columns, vim.o.lines = 40, 11")
  T.eq(true, state()[1] <= after[1] and N.question() ~= false)
  N.child.keys("gg")
  N.lua("vim.api.nvim_win_call((asked()), function() vim.wo.foldenable = true end)")
  N.key("y")
  local again = state()
  T.eq({ true, true, 1 }, { again[1] > after[1], again[1] < 100, again[2] })
  N.child.keys("G")
  T.eq(true, state()[1] < again[1])
  N.child.notices()
  N.lua("vim.api.nvim_win_call((asked()), function() vim.wo.conceallevel = 2 vim.cmd('normal! gg') end)")
  T.eq(again, state())
  N.saw("the option conceallevel of the question window was changed")
  seen = {}
  N.lua("vim.api.nvim_win_call((asked()), function() vim.wo.linebreak = true end) vim.wait(30) vim.api.nvim_feedkeys('y', 'mtx', false) vim.api.nvim_feedkeys('G', 'mtx', false)")
  N.child.settle()
  T.eq(true, state()[2] > 1)
  N.key("y")
  T.eq(1, state()[2])
  for _ = 1, 200 do
    if not state() then break end
    N.key("y")
  end
  T.eq({ false, 90 }, { N.question(), vim.tbl_count(seen) })
  N.idle()
  N.act("continue")
  N.ready()
  N.key("n")
  T.eq(false, N.question())
  N.lua("vim.o.columns, vim.o.lines = unpack(size)")
end)

test("a plugin that hides text at each key keeps yes from ever counting", function(file)
  N.lua(HOSTILE)
  N.open(file, ONE:format("oq2"))
  N.lua([[vim.api.nvim_create_autocmd({ "WinScrolled", "CursorMoved", "SafeState" }, { group = vim.api.nvim_create_augroup("Hostile", {}),
    callback = function() local win = asked() if win then vim.wo[win][0].conceallevel = 3 end end })]])
  N.act("assign")
  N.ready()
  for _ = 1, 3 do
    N.child.keys("G")
    N.key("y")
    T.eq(true, N.question() ~= false)
  end
  N.lua("vim.api.nvim_del_augroup_by_name('Hostile')")
  N.lacks(file, "AGENT")
  N.key("n")
end)

local function sent_text()
  return N.lua([[
    local out = {}
    for _, message in ipairs(requests[#requests].messages) do
      for _, part in ipairs(type(message.content) == "table" and message.content or { { text = message.content } }) do out[#out + 1] = part.text or "" end
    end
    return table.concat(out, "\n")
  ]])
end

test("the text for the agent leaves out the logbook and the plugin's own properties, and the question shows what is sent", function(file)
  local kept = "SCHEDULED: <2026-12-27 Sun>\n:PROPERTIES:\n:ID: tx1\n:EFFORT: 1:00\n:END:\n"
  N.open(file, "* TODO Fix\n" .. kept .. ":LOGBOOK:\n- Note taken on [2026-12-25 Fri 10:00] \\\\\n  a note\nCLOCK: [2026-12-25 Fri 09:00]--[2026-12-25 Fri 10:00] =>  1:00\n"
    .. ":END:\nbody\n:DETAILS:\ninside\n:END:\n#+begin_example\n:LOGBOOK:\nCLOCK: [2026-12-25 Fri 09:00]\n:END:\n#+end_example\n** Child\n:PROPERTIES:\n"
    .. ":AGENT_LAST: Old 1234\n:AGENT_REQUESTS: 3\n:END:\nCLOCK: [2026-12-25 Fri 07:00]--[2026-12-25 Fri 08:00] =>  1:00\n:LOGBOOK:\nCLOCK: [2026-12-25 Fri 09:00]--[2026-12-25 Fri 10:00] =>  1:00\n:END:\nof the child\n* Other")
  local body = kept .. "body\n:DETAILS:\ninside\n:END:\n#+begin_example\n:LOGBOOK:\nCLOCK: [2026-12-25 Fri 09:00]\n:END:\n#+end_example\n** Child\nof the child"
  local first = ("Work on this heading of the Org file %s. Its ID is tx1.\n\n* TODO Fix\n"):format(N.folder .. "/" .. file) .. body
  local last = "local list = requests[#requests].messages local content = list[#list].content return type(content) == 'string' and content or content[#content].text"
  queue({ { usage = { 30, 5 } }, { usage = { 30, 5 } } })
  for _, act in ipairs({ "assign", "continue" }) do
    N.act(act)
    N.ready()
    local shown = N.question():match("This text is sent, %d+ lines:\n(.*)$")
    N.yes()
    N.idle()
    T.eq({ act, first, first }, { act, shown, N.lua(last) })
  end
  N.has(file, "  a note\n")
  N.has(file, ":AGENT_REQUESTS: 2")
end)

local function steer_three(session)
  N.lua([[
    local session = ...
    assert(sessions.notify(session, "NOTICE one\nsecond line", { wake = true }) == "steer")
    assert(registry.try_call("fn.session_notify", session, "CHILD says", { source = "agent" }) == "steer")
    assert(loop.steer(session, "PHONE says", { quiet = true, phone = true }))
  ]], session)
end

test("messages of a stopped session are in the question: those in its text, and those that wait with their source", function(file)
  N.open(file, ONE:format("qmstop"))
  queue({ hold(), {}, {} })
  N.give()
  started()
  local session = N.lua("return records.of_id(...).session", "qmstop")
  steer_three(session)
  N.act("stop")
  N.idle()
  N.act("continue")
  N.ready()
  local shown = N.question()
  local unanswered = shown:match("This text is in the session without an answer(.-)This text is sent") or ""
  T.eq({ true, true, true, true }, {
    unanswered:find("NOTICE one\nsecond line", 1, true) ~= nil, unanswered:find("CHILD says", 1, true) ~= nil,
    shown:find("Messages wait in the session", 1, true) ~= nil,
    shown:find("does nothing.\n\n Waiting message 1, from your phone, 1 line:\nPHONE says", 1, true) ~= nil,
  })
  N.lua("local s = ... local q = vim.b[s].straps_steering q[#q + 1] = { text = 'LATE one', source = 'agent' } "
    .. "vim.b[s].straps_steering = q", session)
  local count_before = N.lua("return #requests")
  N.yes()
  T.eq(count_before, N.lua("return #requests"))
  N.ready()
  T.eq({ true, true }, { N.question():find("changed since the question", 1, true) ~= nil,
    N.question():find("Waiting message 2, from another agent, 1 line:\nLATE one", 1, true) ~= nil })
  N.yes()
  N.idle()
  for _, part in ipairs({ "NOTICE one\nsecond line", "CHILD says", "PHONE says", "LATE one" }) do
    T.eq(true, sent_text():find(part, 1, true) ~= nil)
  end
  N.act("continue")
  N.ready()
  T.eq(nil, N.question():find("Waiting message", 1, true))
  N.key("n")
end)

test("messages that wait when a run fails go out with one more run, and the next question does not list them", function(file)
  N.open(file, ONE:format("qmfail"))
  queue({ hold({ fail = true }), {}, {} })
  N.give()
  started()
  steer_three(N.lua("return records.of_id(...).session", "qmfail"))
  local count_before = N.lua("return #requests")
  let_go()
  N.lua("local count = ... vim.wait(3000, function() return #requests > count end, 5)", count_before)
  N.idle()
  T.eq(count_before + 1, N.lua("return #requests"))
  for _, part in ipairs({ "NOTICE one\nsecond line", "CHILD says", "PHONE says" }) do T.eq(true, sent_text():find(part, 1, true) ~= nil) end
  N.act("continue")
  N.ready()
  T.eq(nil, N.question():find("Waiting message", 1, true))
  N.key("n")
end)

test("a message that arrives between yes and the run stops the run before a request", function(file)
  N.open(file, ONE:format("ql1"))
  queue({ {}, {} })
  local session = N.give()
  N.idle()
  N.act("continue")
  N.ready()
  N.lua([[
    local session, was = ..., require("straps-org.records").open
    require("straps-org.records").open = function(...)
      require("straps-org.records").open = was
      vim.b[session].straps_steering = { { text = "LATE", source = "agent" } }
      return was(...)
    end
  ]], session)
  N.yes()
  N.idle()
  T.eq(1, N.lua("return #requests"))
  N.saw("another message arrived in the session after your answer")
  N.act("continue")
  N.ready()
  T.eq(true, N.question():find("from another agent, 1 line:\nLATE", 1, true) ~= nil)
  N.yes()
  N.idle()
  T.eq({ 2, true }, { N.lua("return #requests"), sent_text():find("LATE", 1, true) ~= nil })
end)

test("options that hide nothing do not start the text again, and every word of a long paragraph is shown before yes counts", function(file)
  local words = {}
  for each = 1, 600 do words[each] = ("w%03d"):format(each) end
  N.lua("_G.size = { vim.o.columns, vim.o.lines } vim.o.columns, vim.o.lines = 80, 24")
  for number, case in ipairs({ { "", "j" }, { "", "<Down>" }, { "", "<CR>" }, { "scrolloff=8", "y" }, { "scrolloff=8", "j" }, { "number", "y" },
    { "relativenumber", "y" }, { "sidescrolloff=5", "y" }, { "numberwidth=7", "y" }, { "number", "j" }, { "", "5j" }, { "", "9<CR>" }, { "", "5gj" }, { "", "50<C-e>" },
    { "", "9<C-d>" }, { "", "3<C-f>" }, { "", "3<S-Down>" } }) do
    local text, at = {}, 0
    for _, size in ipairs({ 20, 20, 20, 320, 20, 20, 180 }) do
      text[#text + 1] = table.concat(words, " ", at + 1, at + size)
      at = at + size
    end
    N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: lp" .. number .. "\n:END:\n" .. (number % 2 == 0 and case[1] ~= "" and table.concat(words, " ") or table.concat(text, "\n")) .. "\nlast")
    N.lua([[
      local option, group = ..., vim.api.nvim_create_augroup("Hostile", {})
      if option ~= "" then vim.api.nvim_create_autocmd({ "WinScrolled", "CursorMoved" }, { group = group, callback = function() vim.cmd("setlocal " .. option) end }) end
    ]], case[1])
    N.child.notices()
    N.act("assign")
    N.ready()
    local seen, is_ready = {}, false
    for step = 1, 90 do
      for word in shown_text():gmatch("w%d%d%d") do seen[word] = true end
      is_ready = N.lua("return vim.inspect(vim.api.nvim_win_get_config((asked())).footer):find('show the rest', 1, true) == nil")
      if is_ready then break end
      N.child.keys(step > 14 and "y" or case[2])
      N.lua("vim.wait(60)")
    end
    T.eq({ case, true, 600, {} }, { case, is_ready, vim.tbl_count(seen), N.child.notices() })
    N.key("n")
  end
  N.lua("vim.api.nvim_del_augroup_by_name('Hostile') vim.o.columns, vim.o.lines = unpack(size)")
end)

test("the result waits for the title line of the first heading, and the assignment ends when the file is saved without it", function(file)
  for number, keys in ipairs({ "dd", "cc<Esc>", "cc<Esc>", "dd" }) do
    local id = "tl" .. number
    N.lua("clock_at(10)")
    running(id, file)
    N.child.at(1)
    N.child.keys(keys)
    N.child.notices()
    N.lua("clock_at(10, 25)")
    let_go()
    N.lua("vim.wait(300)")
    T.eq({ id, true }, { id, N.lua("return records.of_id(...).is_busy", id) })
    N.saw("the heading is missing in")
    if number < 4 then
      N.child.keys(({ "P", "u", "i* TODO Fix login<Esc>" })[number])
      N.idle()
      N.lua("vim.cmd('silent write')")
      N.has(file, "=>  0:25\n")
      N.has(file, "AGENT_REQUESTS: 1")
    else
      N.lua("vim.cmd('silent write') vim.wait(1000, function() return records.of_id('tl4') == nil end, 5)")
      T.eq(true, N.lua("return records.of_id('tl4') == nil"))
      N.saw("the heading is gone, so its usage was not written")
    end
  end
end)

test("a title that is typed again with pauses between the keys brings the result back", function(file)
  for number, keys in ipairs({ { "dd", "O", "* TODO", " Fix login", "<Esc>" }, { "cc<Esc>", "A", "* TODO", " Fix login", "<C-c>" } }) do
    running("ty" .. number, file)
    N.child.at(1)
    N.child.keys(keys[1])
    let_go()
    N.lua("vim.wait(400)")
    for each = 2, #keys do
      N.child.keys(keys[each])
      N.lua("vim.wait(100)")
    end
    N.idle()
    N.lua("vim.cmd('silent write')")
    N.has(file, "* TODO Fix login\n")
    T.eq({ keys, 1 }, { keys, select(2, N.get(file):gsub("AGENT_REQUESTS: 1", "")) })
  end
end)

test("a Neovim that is closed directly after the title was typed again leaves a whole file", function(file)
  for number, close in ipairs({ ":wq<CR>", ":qa!<CR>" }) do
    local A, id = begin(), "tq" .. number
    A.open(file, ONE:format(id))
    queue({ hold() }, A)
    A.give()
    started(A)
    local before = A.get(file)
    A.child.at(1)
    A.child.keys("dd")
    let_go(A)
    A.lua("vim.wait(400)")
    for _, keys in ipairs({ "O", "* TODO Fix", " login" }) do
      A.child.keys(keys)
      A.lua("vim.wait(100)")
    end
    pcall(A.child.keys, "<Esc>" .. close)
    T.eq(true, vim.wait(2000, function() return not pcall(A.lua, "return 1") end, 20))
    local now = A.get(file)
    if now ~= before then
      T.eq({ close, 1, 1 }, { close, count_of(file, "AGENT_REQUESTS: 1", A), count_of(file, "10:00]--[2026-12-26 Sat 10:00] =>  0:00", A) }, now)
      now = now:gsub(":AGENT_%u+[%u_]*: %d+\n", ""):gsub("%-%-%[[^\n]*", "")
    end
    T.eq({ close, before }, { close, now })
  end
end)

test("a message says that the end of the clock line is missing", function(file)
  local missing = "The end of its clock line from [2026-12-26 Sat 10:00] is missing"
  local moved = "Its clock line from [2026-12-26 Sat 10:00] starts at [2026-12-26 Sat 09:50] now, and it is closed"
  local open = "The clock line from [2026-12-26 Sat 10:00] stays open on line 7 of " .. N.folder .. "/" .. file
  for number, case in ipairs({ { "s/10:00\\]$/& x/", missing }, { "g/CLOCK:/d", missing }, { "s/:AGENT: .*/:AGENT: x/", open }, { "s/x/x/e", false },
    { "s/10:00\\]$/09:50]--[2026-12-26 Sat 10:10] =>  0:20/", moved }, { "s/:AGENT: .*/:AGENT: x/ | %s/10:00\\]$/09:50]--[2026-12-26 Sat 10:10] =>  0:20/", moved },
    { "s/10:00\\]$/09:50]--[2026-12-26 Sat 10:10] =>  0:20\\rCLOCK: [2026-12-26 Sat 09:40]--[2026-12-26 Sat 09:45] =>  0:05/", missing },
    { "s/\\(CLOCK: .*10:00\\]\\)$/\\1--[2026-12-26 Sat 10:10] =>  0:10/", false },
    { "s/:AGENT: .*/:AGENT: x/ | %s/\\(CLOCK: .*10:00\\]\\)$/\\1--[2026-12-26 Sat 10:10] =>  0:10/", false },
    { "s/10:00\\]$/09:00]\\rCLOCK: [2026-12-26 Sat 08:00]/", missing } }) do
    N.lua("clock_at(10)")
    running("em" .. number, file)
    N.child.notices()
    N.lua("vim.cmd('silent %' .. ...) vim.cmd('silent write')", case[1])
    N.lua("clock_at(10, 25)")
    let_go()
    N.idle()
    local all, found = table.concat(N.child.notices(), "\n"), false
    for _, each in ipairs({ missing, moved, open }) do if all:find(each, 1, true) then found = found and "two messages" or each end end
    T.eq({ case, case[2] }, { case, found }, all)
  end
end)

test("an older clock line and one of the user are not taken for the changed clock line of the agent", function(file)
  for number, is_users in ipairs({ false, true }) do
    local id = "ol" .. number
    N.lua("clock_at(10)")
    N.open(file, ONE:format(id) .. "\n")
    N.lua([[vim.api.nvim_buf_set_lines(0, 4, 4, false, { ":LOGBOOK:", "CLOCK: [2026-12-26 Sat 08:00]--[2026-12-26 Sat 08:30] =>  0:30", ":END:" }) vim.cmd("silent write")]])
    queue({ hold() })
    N.give()
    started()
    N.lua("vim.cmd('silent g/10:00\\\\]$/d') vim.cmd('silent write')")
    if is_users then
      put_clock("clock_in", 5)
      put_clock("clock_out", 9)
      N.has(file, "10:05]--[2026-12-26 Sat 10:09]")
    end
    N.child.notices()
    let_go()
    N.idle()
    local told = table.concat(N.child.notices(), "\n")
    T.eq({ id, true, false }, { id, told:find("The end of its clock line from [2026-12-26 Sat 10:00] is missing", 1, true) ~= nil, told:find("starts at", 1, true) ~= nil }, told)
  end
end)

test("while a result waits, its heading is looked for once after a pause and not at each change", function(file)
  running("ps1", file)
  local lines = N.lua("local lines = vim.api.nvim_buf_get_lines(0, 0, -2, false) vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) return lines")
  let_go()
  N.lua("vim.wait(300)")
  T.eq({ 0, 1 }, N.lua([=[
    local index, looks = require("straps-org.index"), 0
    local was = index.find_id
    index.find_id = function(...) looks = looks + 1 return was(...) end
    for each = 1, 12 do
      vim.api.nvim_buf_set_lines(0, -1, -1, false, { "x" .. each })
      vim.api.nvim_exec_autocmds(each % 3 == 0 and "ModeChanged" or "TextChanged", { group = "StrapsOrgAgents", pattern = each % 3 == 0 and "no:n" or nil })
      vim.wait(40)
    end
    local during = looks
    vim.wait(700)
    index.find_id = was
    return { during, looks }
  ]=]))
  N.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, ...) vim.api.nvim_exec_autocmds('TextChanged', {})", lines)
  N.idle()
  N.lua("vim.cmd('silent write')")
  N.has(file, "AGENT_REQUESTS: 1")
end)

test("after Neovim was closed while an edit waited, the next one goes on with usage, clock line and state", function(file)
  local options = { states = { running = "DOING", waiting = "WAIT", done = "REVIEW" } }
  local A = begin(nil, options)
  A.open(file, "#+TODO: TODO DOING WAIT REVIEW | DONE\n" .. ONE:format("nx1"), 2)
  queue({ hold() }, A)
  A.give()
  started(A)
  A.has(file, "* DOING Fix login")
  local before = A.get(file)
  A.lua("vim.api.nvim_buf_set_lines(0, 1, -2, false, {})")
  let_go(A)
  A.lua("vim.wait(300)")
  T.eq({ true, "finished" }, A.lua("local record = records.of_id('nx1') return { record.is_busy, record.phase }"))
  pcall(A.lua, "vim.cmd('qall!')")
  T.eq(true, vim.wait(2000, function() return not pcall(A.lua, "return 1") end, 20))
  T.eq(before, A.get(file))
  local C = begin(A.folder, options)
  C.open(file, nil, 2)
  C.lua("clock_at(11)")
  queue({ { usage = { 7, 1 } } }, C)
  C.act("continue")
  C.child.settle()
  C.child.keys("<C-u>")
  C.child.keys("10:05<CR>")
  C.yes()
  C.yes()
  C.idle()
  local now = C.get(file)
  T.eq({ 1, 1, 2 }, { count_of(file, "10:00]--[2026-12-26 Sat 10:05] =>  0:05", C), count_of(file, "11:00]--[2026-12-26 Sat 11:00] =>  0:00", C), count_of(file, "CLOCK:", C) }, now)
  for _, part in ipairs({ "* REVIEW Fix login", ":AGENT_REQUESTS: 1\n", ":AGENT_INPUT_TOKENS: 7\n", "\nThe button\ndoes nothing.\n* Other" }) do C.has(file, part) end
  C.child.stop()
end)

test("a heading that is cut and pasted again gets its result", function(file)
  for number, place in ipairs({ "same", "other" }) do
    local id = "cp" .. number
    N.lua("clock_at(10)")
    running(id, file)
    N.child.at(1)
    N.child.keys("V" .. (vim.fn.index(vim.split(N.child.text(), "\n"), "* Other") - 1) .. "jd")
    T.eq(nil, N.child.text():find(id, 1, true))
    N.child.notices()
    N.lua("clock_at(10, 25)")
    let_go()
    N.lua("vim.wait(300)")
    T.eq({ true, "finished" }, N.lua("local record = records.of_id(...) return { record.is_busy, record.phase }", id))
    N.saw("the heading is missing in")
    N.has(file, ":ID: " .. id)
    N.lacks(file, "AGENT_REQUESTS")
    local target = file
    if place == "other" then
      target = "org/paste.org"
      N.put(target, "* Target")
      N.lua("vim.cmd('silent hide edit ' .. folder .. '/org/paste.org')")
    end
    N.child.keys("Gp")
    N.lua("clock_at(11)")
    N.idle()
    N.lua("vim.cmd('silent write')")
    N.has(target, "AGENT_REQUESTS: 1")
    N.has(target, "CLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 10:25] =>  0:25")
    T.eq({}, vim.tbl_filter(function(each) return each:find("missing", 1, true) or each:find("gone", 1, true) end, N.child.notices()))
    N.lua("vim.cmd('silent! wall')")
  end
end)

test("a cut heading ends the assignment when the file is saved without it, and not before", function(file)
  running("cs1", file)
  N.lua("vim.api.nvim_buf_set_lines(0, 0, -2, false, {})")
  let_go()
  N.lua("vim.wait(300)")
  T.eq({ 1, true }, N.lua("return { #records.all(), records.of_id('cs1').is_busy }"))
  N.child.notices()
  N.lua("vim.cmd('silent write') vim.wait(1000, function() return #records.all() == 0 end, 5)")
  T.eq(0, N.lua("return #records.all()"))
  N.saw("the heading is gone, so its usage was not written: 1 requests, 30 tokens in and 5 out. The assignment has ended")
end)

test("the result waits for a heading that only the unsaved buffer or only the saved file had", function(file)
  local cut = "local lines = vim.api.nvim_buf_get_lines(0, 0, -2, false) vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) return lines"
  local back = "vim.api.nvim_buf_set_lines(0, 0, 0, false, ...) vim.api.nvim_exec_autocmds('TextChanged', {})"
  for _, id in ipairs({ "un1", "un2" }) do
    running(id, file)
    if id == "un1" then N.put(file, "* Nothing") end
    local lines = N.lua(cut)
    if id == "un2" then N.lua("vim.bo.modified = false") end
    let_go()
    N.lua("vim.wait(300)")
    T.eq({ id, true }, { id, N.lua("local record = records.of_id(...) return record ~= nil and record.is_busy", id) })
    if id == "un1" then N.put(file, table.concat(lines, "\n") .. "\n* Other") end
    N.lua(back, lines)
    N.idle()
    T.eq({ id, true }, { id, (N.child.text() .. N.get(file)):find("AGENT_REQUESTS: 1", 1, true) ~= nil })
    N.lua("records.close(records.of_id(...).session)", id)
  end
end)

test("a cut heading is found in a new file that another program wrote", function(file)
  running("nf1", file)
  local lines = N.lua("local lines = vim.api.nvim_buf_get_lines(0, 0, -2, false) vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) return lines")
  let_go()
  N.lua("vim.wait(300)")
  N.put("org/brand-new.org", table.concat(lines, "\n"))
  N.lua("require('straps-org.index').refresh()")
  N.idle()
  N.has("org/brand-new.org", "AGENT_REQUESTS: 1")
  N.lua("vim.cmd('silent write') vim.uv.fs_unlink(folder .. '/org/brand-new.org')")
end)

test("a cut heading is found when the user opens the file that has it now", function(file)
  running("nf2", file)
  local lines = N.lua("local lines = vim.api.nvim_buf_get_lines(0, 0, -2, false) vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) return lines")
  let_go()
  N.lua("vim.wait(300)")
  N.put("org/opened.org", table.concat(lines, "\n"))
  N.lua("vim.wait(100)")
  N.lacks("org/opened.org", "AGENT_REQUESTS")
  N.lua("vim.cmd('silent hide edit ' .. folder .. '/org/opened.org')")
  N.idle()
  N.has("org/opened.org", "AGENT_REQUESTS: 1")
  N.lua("vim.cmd('silent! wall') vim.uv.fs_unlink(folder .. '/org/opened.org')")
end)

test("a cut heading is found when an edit of the plugin writes it into a file that is not open", function(file)
  running("nf3", file)
  N.put("org/target.org", "* Target")
  local lines = N.lua("local lines = vim.api.nvim_buf_get_lines(0, 0, -2, false) vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) return lines")
  let_go()
  N.lua("vim.wait(300)")
  T.eq(true, N.lua([=[
    local lines, result = ..., nil
    require("straps-org.edit").apply({ actor = { kind = "user" }, origin = "agenda", file = folder .. "/org/target.org",
      text = { hunks = { { old = "* Target", new = "* Target\n" .. table.concat(lines, "\n") } } } }, function(given) result = given end)
    vim.wait(1000, function() return result end, 5)
    return result.ok or result
  ]=], lines))
  N.idle()
  N.has("org/target.org", "AGENT_REQUESTS: 1")
  N.lua("vim.cmd('silent! wall') vim.uv.fs_unlink(folder .. '/org/target.org')")
end)

for id, last in pairs({ aw1 = -2, aw2 = 1 }) do test("a heading that is away at each try is not given up, " .. id, function(file)
  running(id, file)
  N.lua([=[
    local last, edit = ..., require("straps-org.edit")
    local real, buf = edit.apply, vim.api.nvim_get_current_buf()
    _G.tries, _G.back = 0, function() edit.apply = real end
    edit.apply = function(request, done)
      _G.tries = _G.tries + 1
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      vim.api.nvim_buf_set_lines(buf, 0, last, false, {})
      return real(request, function(result)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.bo[buf].modified = false
        done(result)
      end)
    end
  ]=], last)
  let_go()
  N.lua("vim.wait(500)")
  T.eq({ 4, true }, N.lua("return { tries, records.of_id(...).is_busy }", id))
  N.saw("the heading is missing in")
  N.lua("back() vim.api.nvim_exec_autocmds('TextChanged', {})")
  N.idle()
  N.has(file, "AGENT_REQUESTS: 1")
end) end

test("the agent reads with org_read what the text for it leaves out", function(file)
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: rd1\n:LAST_REPEAT: [2026-12-25 Fri 10:00]\n:END:\n:LOGBOOK:\n- Note taken on [2026-12-25 Fri 10:00] \\\\\n  a note\n"
    .. "CLOCK: [2026-12-25 Fri 09:00]--[2026-12-25 Fri 10:00] =>  1:00\n:END:\nbody")
  queue({ { calls = { { "org_read", { at = "id:rd1" } } }, usage = { 30, 5 } } })
  N.act("assign")
  N.ready()
  local parts = { "LAST_REPEAT: [2026-12-25 Fri 10:00]", "a note", "CLOCK: [2026-12-25 Fri 09:00]--[2026-12-25 Fri 10:00] =>  1:00" }
  for _, part in ipairs(parts) do T.eq(nil, N.question():find(part, 1, true)) end
  N.yes()
  N.idle()
  local answer = N.lua("return vim.inspect(requests[2].messages[#requests[2].messages])")
  for _, part in ipairs(parts) do T.eq({ part, true }, { part, answer:find(part, 1, true) ~= nil }) end
end)

test("after an option was changed a long text must be seen again to its end", function(file)
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:ID: ls1\n:END:\n" .. ("a line\n"):rep(90) .. "end")
  N.act("assign")
  N.ready()
  N.child.keys("G")
  N.lua("vim.wait(50) vim.api.nvim_win_call(asked(), function() vim.wo.foldenable = true end)")
  N.key("G")
  N.lua("vim.api.nvim_win_call((asked()), function() vim.cmd('normal! gg') end) vim.wait(50) vim.wo[asked()].conceallevel = 2 vim.wait(10)")
  N.key("y")
  N.lua("vim.wait(50)")
  T.eq(1, N.lua("return vim.fn.line('w0', (asked()))"))
  N.key("y")
  T.eq(true, N.question() ~= false)
  N.lacks(file, "AGENT")
  N.yes()
  N.idle()
  N.has(file, "AGENT")
end)

test("a cut heading that comes back when the buffer is dropped gets its result", function(file)
  for number, how in ipairs({ "silent edit!", "enew! | silent bwipeout! #" }) do
    running("cd" .. number, file)
    N.lua("vim.api.nvim_buf_set_lines(0, 0, -2, false, {})")
    let_go()
    N.lua("vim.wait(200)")
    N.lacks(file, "AGENT_REQUESTS")
    N.lua("vim.cmd(...)", how)
    N.idle()
    N.has(file, "AGENT_REQUESTS: 1")
  end
end)

test("the result waits while the user types in the ID of the heading or next to the drawer", function(file)
  for number, keys in ipairs({ { 3, "Ax", "<BS><Esc>" }, { 7, "Ax", "<BS><Esc>" } }) do
    local id = "ti" .. number
    running(id, file)
    N.child.at(number == 1 and vim.fn.index(vim.split(N.child.text(), "\n"), ":ID: " .. id) + 1
      or vim.fn.index(vim.split(N.child.text(), "\n"), ":END:") + 1)
    N.child.keys(keys[2])
    let_go()
    N.lua("vim.wait(300)")
    T.eq({ id, true }, { id, N.lua("return records.of_id(...) ~= nil and records.of_id(...).is_busy", id) })
    N.child.keys(keys[3])
    N.idle()
    N.lua("vim.cmd('silent write')")
    N.has(file, "AGENT_REQUESTS: 1")
    N.has(file, "=>  0:00")
  end
end)

test("a later run that starts while the heading is cut is written when it is back", function(file)
  running("cl1", file)
  let_go()
  N.idle()
  N.lua("vim.cmd('silent write')")
  local lines = N.lua("local lines = vim.api.nvim_buf_get_lines(0, 0, -2, false) vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) return lines")
  queue({ hold() })
  N.lua("clock_at(11) assert(sessions.run(records.of_id('cl1').session, 'go on'))")
  started()
  N.lua("vim.wait(200)")
  T.eq(true, N.lua("return records.of_id('cl1') ~= nil"))
  N.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, ...) vim.api.nvim_exec_autocmds('TextChanged', {})", lines)
  N.lua("vim.wait(500, function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false)):find('11:00]', 1, true) ~= nil end, 5)")
  T.eq(true, N.child.text():find("CLOCK: [2026-12-26 Sat 11:00]\n", 1, true) ~= nil)
  N.lua("clock_at(11, 10)")
  let_go()
  N.idle()
  T.eq(true, N.child.text():find("11:00]--[2026-12-26 Sat 11:10] =>  0:10", 1, true) ~= nil)
  T.eq(true, N.child.text():find("AGENT_REQUESTS: 2", 1, true) ~= nil)
end)

test("compacting a session keeps its heading, record and limits", function(file)
  N.open(file, "* TODO Fix login\n:PROPERTIES:\n:ID: co1\n:TOOLS: read\n:BUDGET: 9000\n:END:\nText")
  queue({ { calls = { { "look" }, { "look" } }, usage = { 30, 5 } }, { usage = { 30, 5 } } })
  local session = N.give()
  N.idle()
  T.eq({ "co1", "co1", 70, true }, N.lua([=[
    local session = ...
    local lines = vim.api.nvim_buf_get_lines(session, 0, -1, false)
    for index, line in ipairs(lines) do if line == "done" then lines[index] = ("long "):rep(4000) end end
    vim.api.nvim_buf_set_lines(session, 0, -1, false, lines)
    local size = #table.concat(lines)
    registry.call("fn.compact", session, { keep_turns = 0, keep_recent = 0 })
    local after = #table.concat(vim.api.nvim_buf_get_lines(session, 0, -1, false))
    return { sessions.heading_id(session), records.of_session(session).id, limits.spent(session), after <= size }
  ]=], session))
end)

local PLACE = "* %s\n:PROPERTIES:\n:ID: place1\n%s:END:\n"
local function placed(title, agent) return PLACE:format(title, agent and ":AGENT: " .. agent .. "\n" or "") end

test("one function says whether a heading is the one of a run", function()
  local own, moved, copy, other = placed("One", "One abcd"), placed("Moved", "One abcd"), placed("Copy"), placed("Other", "Somebody else")
  local cases = {
    { "same file", { from = own }, "from", 1, "own" },
    { "same file, renamed heading without its agent", { from = copy }, "from", 1, "own" },
    { "same file, a copy without the agent", { from = own .. copy }, "from", 2, "unclear" },
    { "same file, the original beside a copy without the agent", { from = own .. copy }, "from", 1, "own" },
    { "same file, a full copy", { from = own .. own }, "from", 1, "unclear" },
    { "moved", { from = "* Rest", to = moved }, "to", 1, "own" },
    { "moved without its agent, and the only one", { from = "* Rest", to = copy }, "to", 1, "own" },
    { "moved, and the old file is gone", { to = moved }, "to", 1, "own" },
    { "moved beside a copy", { from = "* Rest", to = copy .. moved }, "to", 2, "own" },
    { "a copy beside the moved one", { from = "* Rest", to = copy .. moved }, "to", 1, "unclear" },
    { "a full copy, original there", { from = own, to = moved }, "to", 1, "copy", "from" },
    { "a copy, original there", { from = own, to = copy }, "to", 1, "copy", "from" },
    { "a copy, original there without its agent", { from = copy, to = moved }, "to", 1, "copy", "from" },
    { "another agent, original gone", { from = "* Rest", to = other }, "to", 1, "copy" },
    { "a copy, the moved one in a third file", { from = "* Rest", to = copy, third = moved }, "to", 1, "copy", "third" },
    { "another agent, the moved one in a third file", { from = "* Rest", to = other, third = moved }, "to", 1, "copy", "third" },
    { "the moved one, a copy in a third file", { from = "* Rest", to = moved, third = copy }, "to", 1, "own" },
    { "two copies, original gone", { from = "* Rest", to = copy, third = copy }, "to", 1, "unclear" },
    { "two full copies, original gone", { from = "* Rest", to = moved, third = moved }, "to", 1, "unclear" },
    { "a copy, the moved one in a file that is not known", { from = "* Rest", to = copy, third = moved }, "to", 1, "copy", "third", far = true },
    { "a full copy, the moved one in a file that is not known", { from = "* Rest", to = moved, third = moved }, "to", 1, "unclear", far = true },
    { "old file not readable", { from = own, to = moved }, "to", 1, "unclear", locked = true },
    { "old file not readable, no agent here", { from = own, to = copy }, "to", 1, "copy", locked = true },
    { "old file not in UTF-8", { from = "* Rest \255", to = moved }, "to", 1, "unclear" },
    { "the ID of the old file itself", { from = ":PROPERTIES:\n:ID: place1\n:END:\n* Rest", to = moved }, "to", 1, "own" },
  }
  for _, kind in ipairs({ "org", "other" }) do
    for _, state in ipairs({ "open", "closed", "unsaved" }) do
      for number, case in ipairs(cases) do
        local got = N.lua([[
          local kind, state, files, at, position, locked, folder, far = ...
          vim.cmd("silent! %bwipeout!")
          local index, names = require("straps-org.index"), {}
          for _, name in ipairs({ "from", "to", "third" }) do
            for _, each in ipairs({ "org", "other" }) do
              local path = ("%s/%s/st-%s.org"):format(folder, each, name)
              if each == (name == "third" and (far and "other" or "org") or kind) then names[name] = path end
              vim.uv.fs_chmod(path, 420)
              vim.fn.delete(path)
            end
          end
          local function write(path, text)
            local file = assert(io.open(path, "wb"))
            file:write(text)
            file:close()
          end
          for name, text in pairs(files) do write(names[name], state == "unsaved" and name == "from" and "* Before" or text) end
          if state ~= "closed" and files.from and not locked and not files.from:find("\255") then
            vim.cmd("silent edit " .. names.from)
            vim.bo.filetype = "org"
            require("straps-org.view").attach(0)
            if state == "unsaved" then vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(files.from, "\n")) end
          elseif state == "unsaved" and files.from then
            write(names.from, files.from)
          end
          if locked then vim.uv.fs_chmod(names.from, 0) end
          local ready
          index.refresh(function() ready = true end)
          assert(vim.wait(2000, function() return ready end, 2))
          local lines = vim.split(files[at], "\n")
          local outline = require("straps-org.parse").outline(lines, require("straps-org.config").for_lines(lines, names[at]))
          local record = { id = "place1", name = "One abcd", file = names.from, moved_to = far and names.third or nil }
          local standing, file = require("straps-org.cinch").standing(record, names[at], outline, outline.headings[position])
          for name, path in pairs(names) do if path == file then file = name end end
          return { standing, file or "" }
        ]], kind, state, case[2], case[3], case[4], case.locked or false, N.folder, case.far or false)
        T.eq({ number, case[1], kind, state, case[5], case[6] or "" }, { number, case[1], kind, state, got[1], got[2] })
      end
    end
  end
  N.lua([[
    vim.cmd("silent! %bwipeout!")
    for _, name in ipairs({ "/org/st-from.org", "/org/st-to.org", "/org/st-third.org", "/other/st-from.org", "/other/st-to.org", "/other/st-third.org" }) do
      vim.uv.fs_chmod(folder .. name, 420)
      vim.fn.delete(folder .. name)
    end
  ]])
end)

local function cut_to(target, is_saved)
  N.lua([[
    local target, is_saved = ...
    local lines, last = vim.api.nvim_buf_get_lines(0, 0, -1, false), 1
    while not lines[last + 1]:find("^%* ") do last = last + 1 end
    vim.api.nvim_buf_set_lines(0, 0, last, false, {})
    if is_saved then vim.cmd("silent write") end
    vim.cmd("silent hide edit " .. target)
    vim.bo.filetype = "org"
    require("straps-org.view").attach(0)
    vim.api.nvim_buf_set_lines(0, -1, -1, false, vim.list_slice(lines, 1, last))
    if is_saved then vim.cmd("silent write") end
    vim.api.nvim_win_set_cursor(0, { vim.fn.search("^\\* TODO Fix login", "cnw"), 0 })
  ]], N.folder .. "/" .. target, is_saved)
end

test("stop, allow, deny and release find the agent after its heading moved to another file", function(file)
  N.lua("require('straps').config.permission_mode = 'deferred'")
  local number = 0
  for _, from in ipairs({ "org", "other" }) do
    for _, to in ipairs({ "org", "other" }) do
      for _, state in ipairs({ "open", "closed", "unsaved" }) do
        number = number + 1
        local id, name = "mv" .. number, vim.fs.basename(file)
        local source, target = ("%s/%d-%s"):format(from, number, name), ("%s/%d-to-%s"):format(to, number, name)
        local label = ("%s to %s, old buffer %s: "):format(from, to, state)
        N.lua("requests = {} vim.o.hidden = true")
        N.put(target, "* Box")
        N.open(source, ONE:format(id))
        queue({ { calls = { { "ask" } } }, hold() })
        N.act("assign")
        N.yes()
        T.eq({ label, true }, { label, N.lua("local id = ... return vim.wait(2000, function() return agents.of(id).phase == 'waiting' end, 5)", id) })
        cut_to(target, state ~= "unsaved")
        if state == "closed" then N.lua("vim.cmd('bwipeout ' .. ...)", N.folder .. "/" .. source) end
        N.child.notices()
        T.eq({ label, "waiting" }, { label, N.lua([[
          local state = actions.context().state
          return require("straps-org.cinch").live(..., state.outline, state.outline.headings[#state.outline.headings], vim.api.nvim_buf_get_name(0)).phase
        ]], id) })
        N.lua("seen_by(function() return true, true end)")
        N.act(number % 2 == 0 and "allow" or "deny")
        T.eq({ label, {} }, { label, N.child.notices() })
        started()
        T.eq({ label, 2 }, { label, N.lua("return #requests") })
        N.act("assign")
        N.saw("an agent works on this heading already")
        N.act("stop")
        T.eq({ label, true }, { label, N.lua("local id = ... return vim.wait(1500, function() return not loop.running(agents.of(id).session) end, 5)", id) })
        if state == "unsaved" then N.saw("the edit is only in its buffer") end
        T.eq({ label, {} }, { label, N.child.notices() })
        if state == "unsaved" then N.lua("vim.cmd('silent wall')") end
        N.idle()
        N.lua("vim.api.nvim_win_set_cursor(0, { vim.fn.search('^\\\\* TODO Fix login', 'cnw'), 0 })")
        N.act("release")
        T.eq({ label, true }, { label, N.lua("return vim.wait(1500, function() return #records.all() == 0 end, 5)") })
        N.has(target, ":AGENT_LAST: Fix login")
        N.lacks(target, ":AGENT: ")
        N.lacks(source, "Fix login")
        N.lua("vim.cmd('silent! %bwipeout!')")
      end
    end
  end
  N.lua("require('straps').config.permission_mode = nil vim.o.hidden = vim.api.nvim_get_option_info2('hidden', {}).default")
end)

local function refreshed()
  T.eq(true, N.lua("local ready require('straps-org.index').refresh(function() ready = true end) return vim.wait(2000, function() return ready end, 5)"))
end

test("a clock that the user starts at a copy does not keep the clock line of the agent open", function(file)
  local copy = "org/copy-" .. vim.fs.basename(file)
  N.put(copy, ONE:format("cc1"))
  running("cc1", file)
  refreshed()
  N.open(copy)
  put_clock("clock_in", 0)
  N.has(copy, "CLOCK: [2026-12-26 Sat 10:00]")
  let_go()
  N.idle()
  N.has(file, "CLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 10:00] =>  0:00")
end)

test("a child may start while an agent works on a copy of its parent", function(file)
  local copy, text = "org/copy-" .. vim.fs.basename(file), "* TODO Top\n:PROPERTIES:\n:ID: pc1\n:END:\n** TODO Child\nText"
  N.put(copy, text)
  N.open(file, text)
  queue({ hold() })
  N.give()
  started()
  refreshed()
  N.open(copy, nil, 5)
  N.act("assign")
  T.eq(true, N.question():find("Text", 1, true) ~= nil)
  N.key("n")
  N.open(file)
  N.lua("vim.fn.search('^\\\\*\\\\* TODO Child')")
  N.act("assign")
  N.saw('the parent "Top" has an agent')
  let_go()
  N.idle()
end)

local function two_sessions(file, id, how)
  local copy = (how == "outside" and "other/" or "org/") .. "copy-" .. vim.fs.basename(file)
  N.open(file, ONE:format(id))
  queue({ { fail = true } })
  N.act("assign")
  N.yes()
  N.idle()
  local own = N.lua("return agents.of(...).session", id)
  N.open(copy, (ONE:format(id):gsub("The button", "The copy")))
  refreshed()
  queue({})
  N.act("assign")
  N.yes()
  N.idle()
  local foreign = N.lua("return agents.of(...).session", id)
  T.eq(true, own ~= foreign)
  if how == "deleted" then
    N.lua("vim.cmd('enew') vim.cmd('silent! bwipeout! ' .. ...) vim.fn.delete(...)", N.folder .. "/" .. copy)
  elseif how == "new ID" then
    N.lua("vim.cmd('silent %s/:ID: /:ID: new/') vim.cmd('silent write')")
  elseif how == "outside" then
    N.lua("vim.cmd('enew') vim.cmd('silent! bwipeout! ' .. ...)", N.folder .. "/" .. copy)
  end
  refreshed()
  return own, foreign, copy
end

local WITHOUT_AGENT = "vim.cmd('silent g/:AGENT:/d') vim.cmd('silent write') vim.api.nvim_win_set_cursor(0, { 1, 0 })"

test("mc takes the session of this file and not that of a copy", function(file)
  local number = 0
  for _, how in ipairs({ "deleted", "new ID", "outside", "kept" }) do
    for _, has_agent in ipairs({ true, false }) do
      number = number + 1
      local id, name = "ts" .. number, ("org/%d-%s"):format(number, vim.fs.basename(file))
      local own, foreign, copy = two_sessions(name, id, how)
      N.open(name)
      if not has_agent then N.lua(WITHOUT_AGENT) end
      N.child.notices()
      N.act("continue")
      if not has_agent and how ~= "deleted" and how ~= "new ID" then
        N.saw("this heading has no agent")
      else
        local words = ('last used for "Fix login" in %s/%s'):format(N.folder, copy)
        T.eq({ how, has_agent, not has_agent }, { how, has_agent, N.question():find(words, 1, true) ~= nil })
        queue({ hold() })
        N.yes()
        started()
        T.eq({ how, has_agent, has_agent and own or foreign }, { how, has_agent, N.lua("return agents.of(...).session", id) })
        let_go()
        N.idle()
      end
      N.lua("for _, record in ipairs(records.all()) do records.close(record.session) end")
    end
  end
end)

test("mc names the heading and the file that a session was used for, if they are not the ones here", function(file)
  local own, foreign, copy = two_sessions(file, "os1", "deleted")
  local words = 'last used for "Fix login" in ' .. N.folder .. "/" .. copy
  N.lua("vim.api.nvim_buf_delete(..., { force = true })", own)
  N.open(file)
  N.act("continue")
  T.eq(true, N.question():find("Session   a new one", 1, true) ~= nil)
  N.key("n")
  N.lua(WITHOUT_AGENT)
  N.act("continue")
  T.eq(true, N.question():find(words, 1, true) ~= nil)
  N.key("n")
  T.eq({ id = "os1", file = N.folder .. "/" .. copy, line = "* TODO Fix login" }, N.lua("return sessions.last_heading(..., 'os1')", foreign))
  T.eq(true, N.lua("return sessions.last_heading(..., 'os2') == nil", foreign))
end)

test("mo opens the session that works, also if another one was used in this file", function(file)
  local copy = "org/copy-" .. vim.fs.basename(file)
  N.open(file, ONE:format("bs1"))
  queue({})
  N.act("assign")
  N.yes()
  N.idle()
  N.lua(WITHOUT_AGENT)
  N.lua("for _, record in ipairs(records.all()) do records.close(record.session) end")
  running("bs1", copy)
  local session = N.lua("return agents.of('bs1').session")
  N.open(file)
  N.lua("vim.cmd('silent! bwipeout! ' .. ...) vim.fn.delete(...)", N.folder .. "/" .. copy)
  refreshed()
  N.lua("local usual = sessions.show sessions.show = function(session) _G.shown_session = session sessions.show = usual end")
  N.act("open")
  T.eq(session, N.lua("return shown_session"))
  let_go()
  N.idle()
end)

test("a heading of another agent with the ID of one at work says where that one started", function(file)
  local copy = "org/copy-" .. vim.fs.basename(file)
  running("oa1", file)
  N.put(copy, (ONE:format("oa1"):gsub(":END:", ":AGENT: Somebody else\n:END:")))
  N.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { '* Rest' }) vim.cmd('silent write')")
  refreshed()
  N.open(copy)
  N.act("assign")
  N.saw(("an agent works on a heading with this ID. It started in %s/%s, and the heading is not found there now"):format(N.folder, file))
  let_go()
  N.idle()
end)

test("mc after a move and after a restart names the heading and the file of the session", function(file)
  local M = begin()
  local moved = "other/moved-" .. vim.fs.basename(file)
  M.open(file, ONE:format("rm1"))
  M.give()
  M.idle()
  local session = M.lua("return agents.of('rm1').session")
  M.lua("vim.cmd('silent %s/Fix login$/Repair it/') vim.cmd('silent saveas ' .. ...) vim.fn.delete((select(2, ...)))", M.folder .. "/" .. moved, M.folder .. "/" .. file)
  M.open(moved)
  local words = ('the open session "Fix login", last used for "Fix login" in %s/%s'):format(M.folder, file)
  M.act("continue")
  T.eq(true, M.question():find(words, 1, true) ~= nil)
  M.key("n")
  local path = M.lua("return sessions.path(...)", session)
  local R = begin(M.folder)
  reopen(R, path)
  R.open(moved)
  R.act("continue")
  T.eq(true, R.question():find('last used for "Fix login" in ' .. M.folder .. "/" .. file, 1, true) ~= nil)
  R.key("n")
end)

local function run_twice(from, file, id)
  local transcripts = {}
  from.open(file, ONE:format(id))
  for number = 1, 2 do
    from.act("assign")
    from.yes()
    from.idle()
    transcripts[number] = from.lua("return sessions.path(agents.of(...).session)", id)
    if number == 1 then
      from.act("release")
      T.eq(true, from.lua("return vim.wait(1500, function() return #records.all() == 0 end, 5)"))
      from.lua("vim.wait(1100)")
    end
  end
  T.eq(true, transcripts[1] ~= transcripts[2])
  return transcripts
end

local function shown_by_mo(from)
  from.lua([[
    local usual = sessions.show
    sessions.show = function(session) _G.shown_path = sessions.path(session) sessions.show = usual end
  ]])
  from.act("open")
  return from.lua("return shown_path")
end

local function sent_by_mc(from, id)
  from.act("continue")
  local shown = from.question()
  from.yes()
  from.idle()
  return from.lua("return sessions.path(agents.of(...).session)", id), shown:find("last used for", 1, true) ~= nil
end

local function release_once(from, file)
  from.act("release")
  if from.question() then from.yes() end
  T.eq(true, from.lua("return vim.wait(1500, function() return #records.all() == 0 end, 5)"))
  from.has(file, ":AGENT_LAST: ")
  from.lacks(file, ":AGENT: ")
end

local function hold_lists(from)
  from.lua([[
    vim.ui.select = function(list, options, done)
      _G.listed, _G.prompt = vim.tbl_map(options.format_item, list), options.prompt
      _G.answer = function(number) done(number and list[number] or nil) end
    end
  ]])
end

local function listed_by(from, name)
  from.lua("_G.listed, _G.shown_path = nil, nil")
  if name == "open" then shown_by_mo(from) else from.act(name) end
  local shown = from.lua("return shown_path or false")
  T.eq({ name, false, false }, { name, shown, from.question() })
  return from.lua("return listed")
end

local function no_list(from) T.eq(true, from.lua("return listed == nil")) end

test("with a record, mo, mc and mr use its session without a list, also if an older one is opened later", function(file)
  local M = begin()
  hold_lists(M)
  local transcripts = run_twice(M, file, "lr1")
  M.lua([[
    local path = ...
    vim.api.nvim_buf_delete(vim.iter(sessions.list()):find(function(each) return sessions.path(each) == path end), { force = true })
  ]], transcripts[1])
  reopen(M, transcripts[1])
  T.eq(true, M.lua("return old > agents.of('lr1').session"))
  M.open(file)
  T.eq(transcripts[2], shown_by_mo(M))
  T.eq({ transcripts[2], false }, { sent_by_mc(M, "lr1") })
  release_once(M, file)
  no_list(M)
  M.open(file)
  T.eq(2, #listed_by(M, "open"))
end)

test("after a restart, mo and mc show the sessions, and the choice counts until the next run", function(file)
  local M = begin()
  M.lua("replies.any = { { text = 'The first answer\\nwith two lines' }, { text = ('long '):rep(20) } }")
  local transcripts = run_twice(M, file, "lr2")
  M.lua("vim.cmd('silent! wall')")
  local later = os.time() + 60
  vim.uv.fs_utime(transcripts[1], later, later)
  local R = begin(M.folder)
  hold_lists(R)
  reopen(R, transcripts[2])
  reopen(R, transcripts[1])
  R.open(file)
  local function line(transcript, text)
    local year, month, day, hour, minute = vim.fs.basename(transcript):match("^(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)")
    return ("%s-%s-%s %s:%s  %s"):format(year, month, day, hour, minute, text)
  end
  local wanted = { line(transcripts[2], vim.trim(("long "):rep(10)) .. "…"), line(transcripts[1], "The first answer with two lines") }
  T.eq(wanted, listed_by(R, "open"))
  T.eq('Session of "Fix login"', R.lua("return prompt"))
  R.lua("answer()")
  T.eq({ false, false }, { R.question(), R.lua("return shown_path or false") })
  T.eq(wanted, listed_by(R, "continue"))
  R.lua("answer(2)")
  R.ready()
  T.eq(nil, R.question():find("last used for", 1, true))
  R.key("n")
  R.lua("_G.listed = nil")
  T.eq(transcripts[1], shown_by_mo(R))
  T.eq({ transcripts[1], false }, { sent_by_mc(R, "lr2") })
  no_list(R)
  release_once(R, file)
  T.eq(2, #listed_by(R, "open"))
  local Q = begin(M.folder)
  hold_lists(Q)
  reopen(Q, transcripts[1])
  Q.open(file, (Q.get(file):gsub(":AGENT_LAST:", ":AGENT:")))
  T.eq(transcripts[1], shown_by_mo(Q))
  no_list(Q)
  reopen(Q, transcripts[2])
  Q.open(file)
  T.eq(2, #listed_by(Q, "open"))
  release_once(Q, file)
end)

test("a late choice of a session follows its heading, and does nothing if the heading or the session is gone", function(file)
  local M = begin()
  hold_lists(M)
  local transcripts = run_twice(M, file, "lr3")
  release_once(M, file)
  M.open(file)
  T.eq(2, #listed_by(M, "open"))
  M.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '* New', 'Text' }) vim.api.nvim_win_set_cursor(0, { 1, 0 }) answer(2)")
  T.eq(transcripts[1], M.lua("return shown_path or false"))
  M.lua("vim.cmd('silent undo') vim.cmd('silent write')")
  local R = begin(M.folder)
  hold_lists(R)
  reopen(R, transcripts[1])
  reopen(R, transcripts[2])
  R.open(file)
  T.eq(2, #listed_by(R, "open"))
  R.child.notices()
  R.lua("vim.api.nvim_buf_delete(old, { force = true }) answer(1)")
  T.eq({ { "Org: the session is not open any more" }, false }, { R.child.notices(), R.lua("return shown_path or false") })
  reopen(R, transcripts[2])
  R.open(file)
  T.eq(2, #listed_by(R, "open"))
  R.lua("vim.api.nvim_buf_set_lines(0, 0, -2, false, {}) answer(1)")
  R.saw("the heading changed meanwhile")
  T.eq(false, R.lua("return shown_path or false"))
  R.open(file, (R.get(file):gsub(":AGENT_LAST:", ":AGENT:")))
  T.eq(2, #listed_by(R, "continue"))
  R.lua("vim.cmd('silent g/:AGENT:/d') answer(1)")
  R.saw("this heading has no agent")
  T.eq(false, R.question())
end)

test("a choice that comes after a new run is not used, and is forgotten", function(file)
  local M = begin()
  hold_lists(M)
  run_twice(M, file, "lr6")
  release_once(M, file)
  M.open(file)
  T.eq(2, #listed_by(M, "open"))
  M.act("assign")
  M.yes()
  M.idle()
  local newest = M.lua("return sessions.path(agents.of('lr6').session)")
  M.lua("answer(2)")
  T.eq(newest, M.lua("return shown_path"))
  release_once(M, file)
  M.open(file)
  T.eq(3, #listed_by(M, "open"))
end)

test("a session without a start in its name comes last, and a line names another file", function(file)
  local M = begin()
  local transcripts = run_twice(M, file, "lr4")
  M.lua("vim.cmd('silent! wall')")
  local named, moved = M.folder .. "/sessions/zz-old.straps", "org/moved-" .. vim.fs.basename(file)
  vim.uv.fs_rename(transcripts[2], named)
  vim.uv.fs_rename(M.folder .. "/" .. file, M.folder .. "/" .. moved)
  local R = begin(M.folder)
  hold_lists(R)
  reopen(R, named)
  reopen(R, transcripts[1])
  R.open(moved)
  local lines = listed_by(R, "open")
  T.eq({ true, true }, { lines[1]:find("^%d%d%d%d%-") ~= nil, vim.startswith(lines[2], "start not known  ") })
  for _, line in ipairs(lines) do T.eq(true, line:find("  " .. vim.fn.fnamemodify(M.folder .. "/" .. file, ":~"), 1, true) ~= nil) end
end)

test("after a move away and back, mo and mc use the session of the last run and name its file", function(file)
  local M = begin()
  hold_lists(M)
  local other = "org/away-" .. vim.fs.basename(file)
  M.open(file, ONE:format("lr5"))
  M.give()
  M.idle()
  local function move(from, to)
    M.lua("vim.fn.rename((...), (select(2, ...))) vim.cmd('silent! %bwipeout!')", M.folder .. "/" .. from, M.folder .. "/" .. to)
    M.open(to)
  end
  local first = M.lua("return sessions.path(agents.of('lr5').session)")
  release_once(M, file)
  M.lua("vim.wait(1100)")
  M.open(file)
  move(file, other)
  reopen(M, first)
  M.open(other)
  M.act("assign")
  M.yes()
  M.idle()
  local second = M.lua("return agents.of('lr5').session")
  M.lua("vim.fn.rename((...), (select(2, ...)))", M.folder .. "/" .. other, M.folder .. "/" .. file)
  M.lua("vim.cmd('silent! bwipeout! ' .. ...)", M.folder .. "/" .. other)
  M.open(file)
  T.eq(M.lua("return sessions.path(...)", second), shown_by_mo(M))
  M.act("continue")
  T.eq(true, M.question():find(("last used for \"Fix login\" in %s/%s"):format(M.folder, other), 1, true) ~= nil)
  M.key("n")
  no_list(M)
end)

local real_test = test

local function test(name, body)
  real_test(name, function(file)
    local ok, problem = xpcall(body, debug.traceback, file)
    N.lua("vim.ui.input, vim.ui.select = _G.usual_input, _G.usual_choice require('straps-org.config').options().agents.states = vim.deepcopy(_G.usual_states)")
    if not ok then error(problem, 0) end
  end)
end

local function row_of(name) return (N.question() or ""):match("State     ([^\n]*)") or name end

test("the question says what happens to the state", function(file)
  local SAYS, STAYS, CAN = "becomes REVIEW when the agent finishes, unless the state changes before", "is not changed when the agent finishes", ". The agent can set it"
  local body = "* %s Fix\n:PROPERTIES:\n:ID: st\n%s:END:\n"
  local with = "#+TODO: TODO REVIEW | DONE\n"
  local function says(wanted, text)
    N.open(file, text, text:find("^#") and 2 or 1)
    N.act("assign")
    N.ready()
    T.eq({ text, wanted }, { text, row_of(false) })
    N.key("n")
  end
  says(SAYS .. CAN, with .. body:format("TODO", ""))
  says(STAYS .. CAN, body:format("TODO", ""))
  says(SAYS, with .. body:format("TODO", ":TOOLS: org_read\n"))
  says(SAYS .. CAN, with .. "* Fix\ntext")
  says(SAYS .. CAN, with .. body:format("DONE", ""))
  N.lua("local states = require('straps-org.config').options().agents.states states.done = 'DONE'")
  says("becomes DONE when the agent finishes, unless the state changes before" .. CAN, with .. body:format("TODO", ""))
  says(false, with .. "* TODO Fix\nDEADLINE: <2026-12-28 Mon +1w>\ntext")
  says(false, with .. "* TODO Fix\nSCHEDULED: <2026-12-28 Mon +1w>\ntext")
  N.lua("require('straps-org.config').options().agents.states.done = 'REVIEW'")
  says(SAYS .. CAN, with .. "* TODO Fix\nDEADLINE: <2026-12-28 Mon +1w>\ntext")
end)

test("a finished agent gets a message without the text of the heading, or the whole heading", function(file)
  local function input(code) N.lua("_G.prompted = 0 vim.ui.input = function(options, done) _G.prompted, _G.asked_for = _G.prompted + 1, options.prompt " .. code .. " end") end
  local function sent() return N.lua("local m = requests[#requests].messages local c = m[#m].content return type(c) == 'string' and c or c[#c].text") end
  N.open(file, ONE:format("cm1"))
  N.give()
  N.idle()
  local count = N.lua("return #requests")
  input("done(nil)")
  N.act("continue")
  T.eq({ false, 1, count }, { N.question(), N.lua("return prompted"), N.lua("return #requests") })
  T.eq("Message for the agent (empty sends the whole heading): ", N.lua("return asked_for"))
  input("done('Look again\\nat the button')")
  N.act("continue")
  N.ready()
  local question = N.question()
  T.eq({ true, true, nil }, { question:find("The heading's text is not sent again", 1, true) ~= nil,
    question:find("Look again\nat the button", 1, true) ~= nil, question:find("does nothing", 1, true) })
  N.yes()
  N.idle()
  T.eq(("This message is about the heading with the ID cm1 in the Org file %s.\n\nLook again\nat the button"):format(N.folder .. "/" .. file), sent())
  T.eq("cm1", N.lua("local r = records.all()[1] return sessions.last_heading(r.session, 'cm1').id"))
  input("done('  ')")
  N.act("continue")
  N.yes()
  N.idle()
  T.eq(true, sent():find("The button\ndoes nothing.", 1, true) ~= nil)
  input("done('x')")
  N.lua("local buf = records.all()[1].session require('straps.state').seed_user(buf, 'not sent yet')")
  N.child.notices()
  N.act("continue")
  T.eq({ 0, false }, { N.lua("return prompted"), N.question() })
  N.saw("holds text that you did not send")
  N.lua("vim.ui.input = _G.usual_input")
end)

test("the last page of a question fills the window, and every text can be confirmed", function(file)
  local function last_page()
    for _ = 1, 60 do
      N.ready()
      if N.lua("return vim.wait(200, function() return vim.inspect(select(2, asked()).footer):find('show the rest', 1, true) == nil end, 5)") then break end
      N.child.keys("y")
      N.child.settle()
    end
    return N.lua([[
      local win = asked()
      vim.cmd("redraw")
      local info, buf = vim.fn.getwininfo(win)[1], vim.api.nvim_win_get_buf(win)
      local last = vim.api.nvim_buf_line_count(buf)
      local cells = info.width - info.textoff
      local cut = vim.api.nvim_win_call(win, vim.fn.winsaveview).skipcol / cells
      local shown = vim.api.nvim_win_text_height(win, { start_row = info.topline - 1 }).all - cut
      return { vim.fn.screenpos(win, last, 1).row > 0 and info.botline == last, shown == info.height }
    ]])
  end
  for rest = 0, 7 do
    N.open(file, "* TODO Fix login\n" .. ("line\n"):rep(60 + rest) .. "last")
    N.act("assign")
    T.eq({ rest, { true, true } }, { rest, last_page() })
    N.key("n")
  end
  local child = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(33, 18)
  local wrong = {}
  for _, each in ipairs({ { 33, 18, { 5, 0, 209, 39, 21, 23, 190, 208, 299 }, 4 }, { 62, 14, { 30, 267, 5, 0, 31, 2 }, 2 },
    { 57, 16, { 38, 17, 245, 176, 375, 0, 34, 13, 41, 306, 13, 0, 10, 6, 12 }, 5 } }) do
    child.lua([[
      local columns, lines, sizes = ...
      vim.o.columns, vim.o.lines = columns, lines
      local agents = require("straps-org.agents")
      agents.QUIET, agents.STANDS, _G.answered = 10, 5, nil
      agents.question(vim.tbl_map(function(size) return { { (("word "):rep(80)):sub(1, size) } } end, sizes), { title = "T", does = "Does",
        keys = { { "y", "yes", whole = true }, { "n", "no" } }, on_answer = function(key) _G.answered = key end })]], each[1], each[2], each[3])
    local presses = 0
    while presses < 30 and child.lua("return _G.answered == nil") do
      vim.wait(100)
      child.type("y")
      presses = presses + 1
    end
    if presses ~= each[4] then wrong[#wrong + 1] = { each[1], presses } end
  end
  child.stop()
  T.eq({}, wrong)
  N.open(file, "* TODO Fix login\n" .. ("line\n"):rep(45) .. ("word "):rep(700))
  N.act("assign")
  T.eq(true, last_page()[2])
  N.key("n")
  for _, last in ipairs({ "\217\132\216\167", ("\217\132\216\167 "):rep(300), ("word "):rep(900) }) do
    N.open(file, "* TODO Fix login\n" .. ("line\n"):rep(45) .. last)
    N.act("assign")
    N.yes()
    T.eq({ false, 1 }, { N.question(), N.lua("return #records.all()") })
    N.idle()
    N.lua("for _, record in ipairs(records.all()) do records.close(record.session) end")
  end
end)

test("a change of a limit says what holds now", function(file)
  N.open(file, "* Parent\n:PROPERTIES:\n:TOOLS: org_read org_update\n:END:\n** TODO Fix", 5)
  local function says(text, wanted)
    N.child.notices()
    N.lua([[
      local text = ...
      vim.ui.select = function(list, _, done) done(list[1]) end
      vim.ui.input = function(_, done) done(text) end
      actions.run("property")]], text)
    T.eq({ text, { wanted } }, { text, N.child.notices() })
  end
  says("TOOLS org_read", "Org: Tools now: org_read")
  says("TOOLS nonsense", 'Org: the value was written, and no agent can start here: "Fix": TOOLS has the unknown word nonsense')
  says("TOOLS", "Org: Tools now: org_read, org_update")
  says("BUDGET 500", "Org: Budget now: 500 tokens")
  says("BUDGET", "Org: Budget now: no limit")
  says("MODEL small", "Org: Model now: small")
  says("MODEL", "Org: Model now: the one that Straps uses")
  says("TOOLS exec", "Org: Tools now: none")
  N.open(file, "* TODO Fix\n:PROPERTIES:\n:TOOLS: read\n:END:")
  says("TOOLS", "Org: Tools now: all")
  says("BUDGET 500", "Org: Budget now: 500 tokens")
  N.lua("_G.old_words = require('straps-org.limits').words({ budget = 500 }, 'TOOLS')")
  T.eq(true, N.lua("return old_words"):find("^Tools now: all except .*define$") ~= nil)
  N.open(file, "* Parent\n:PROPERTIES:\n:TOOLS: org_read org_update\n:END:\n** TODO Fix", 5)
  says("TOOLS org_read lua", "Org: Tools now: org_read")
  N.open(file, "* TODO Fix")
  N.child.notices()
  N.lua("vim.ui.input = function(_, done) done('TOOLS org_read lua') end actions.run('property')")
  N.saw("Org: the value was written, and no agent can start here: TOOLS allows lua")
  N.lua("vim.ui.input = _G.usual_input")
  local words = N.lua("local o = require('straps-org.draw').parsed(0).outline return vim.tbl_map(function(e) return e.word end, require('straps-org.complete').values({ outline = o, settings = o.settings, path = '' }, 'TOOLS'))")
  for _, each in ipairs({ { "read", true }, { "org_update", true }, { "define", false }, { "lua", false } }) do
    T.eq(each, { each[1], vim.list_contains(words, each[1]) })
  end
end)

test("the state becomes what the question says", function(file)
  local with = "#+TODO: TODO DOING REVIEW | DONE\n"
  local function ends(name, state, wanted, before_end)
    N.open(file, with .. ("* %s Fix\n:PROPERTIES:\n:ID: %s\n:END:"):format(state, name), 2)
    N.lua("replies.any = { { hold = true } }")
    N.act("assign")
    N.ready()
    T.eq({ name, "becomes REVIEW when the agent finishes, unless the state changes before. The agent can set it" }, { name, row_of(false) })
    N.yes()
    N.lua("vim.wait(1000, function() return next(held) ~= nil end, 5)")
    if before_end then before_end() end
    N.lua("for _, each in pairs(held) do each() end")
    N.idle()
    N.lua("vim.wait(60)")
    N.has(file, "* " .. wanted .. " Fix")
    N.lua("for _, record in ipairs(records.all()) do records.close(record.session) end replies.any = nil")
  end
  ends("se1", "TODO", "REVIEW")
  ends("se2", "DONE", "REVIEW")
  N.lua("local states = require('straps-org.config').options().agents.states states.running = 'DOING'")
  ends("se3", "TODO", "REVIEW")
  ends("se4", "TODO", "TODO", function()
    N.child.at(2)
    N.lua("actions.run('state', 'TODO') vim.cmd('silent write')")
  end)
end)

test("a message is not sent after a release, and a waiting message is shown", function(file)
  N.open(file, ONE:format("cm2"))
  N.give()
  N.idle()
  local count = N.lua("return #requests")
  N.lua("vim.ui.input = function(_, done) _G.later = done end")
  N.act("continue")
  N.act("release")
  N.child.notices()
  N.lua("later('Look again')")
  T.eq(false, N.question())
  N.saw("this heading has no agent")
  N.lacks(file, ":AGENT:")
  T.eq(count, N.lua("return #requests"))
  N.open(file, ONE:format("cm4"))
  N.give()
  N.idle()
  N.act("continue")
  N.act("release")
  N.give()
  N.idle()
  count = N.lua("return #requests")
  N.child.notices()
  N.lua("later('Look again')")
  T.eq({ false, count }, { N.question(), N.lua("return #requests") })
  N.saw("the agent changed meanwhile, so nothing was sent")
  N.lua("vim.ui.input = _G.usual_input for _, record in ipairs(records.all()) do records.close(record.session) end")
  N.open(file, ONE:format("cm3"))
  local session = N.give()
  N.idle()
  N.lua("vim.b[...].straps_steering = { { text = 'from elsewhere', source = 'harness' } } vim.ui.input = function(_, done) done('Look again') end", session)
  N.act("continue")
  N.ready()
  T.eq({ true, true }, { N.question():find("Messages wait in the session", 1, true) ~= nil, N.question():find("from elsewhere", 1, true) ~= nil })
  N.key("n")
  N.lua("vim.b[...].straps_steering = nil vim.ui.input = _G.usual_input", session)
end)

test("the row of a request has no relative number", function(file)
  N.lua("require('straps').config.permission_mode = 'deferred' vim.go.number, vim.go.relativenumber = true, true")
  N.open(file, ONE:format("rn1"))
  N.lua("vim.wo.number, vim.wo.relativenumber, vim.wo.rightleft = true, true, false")
  queue({ { calls = { { "ask" } } }, {} })
  N.give()
  N.lua("vim.wait(2500, function() return records.of_id('rn1').phase == 'waiting' end, 5) vim.wait(100)")
  N.child.at(1)
  local shown = N.child.screen()
  local title, body
  for row, line in ipairs(shown) do
    title, body = line:find("Fix login", 1, true) and not title and row or title, line:find("The button", 1, true) and not body and row or body
  end
  if not (title and body) then error(table.concat(shown, "\n")) end
  T.eq(true, body > title + 1)
  T.eq("1", shown[body]:match("^%s*(%d+)"))
  for row = title + 1, body - 1 do T.eq({ shown[row], nil }, { shown[row], shown[row]:match("^%s*(%d+)") }) end
  N.act("stop")
  N.idle()
  N.lua("vim.go.number, vim.go.relativenumber = false, false vim.wo.number, vim.wo.relativenumber = false, false require('straps').config.permission_mode = nil")
end)

for _, each in ipairs(children) do each.stop() end
