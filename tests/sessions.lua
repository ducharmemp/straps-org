local T = ...
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))), "straps")
if not vim.uv.fs_stat(straps .. "/lua/straps/init.lua") then error("set STRAPS to the folder of straps") end
local children = {}

local PREPARE = [==[
local straps, folder, early = ...
vim.env.HOME, vim.env.XDG_RUNTIME_DIR = folder .. "/home", folder .. "/run"
for _, each in ipairs({ "/home", "/run", "/org", "/books", "/sessions" }) do vim.fn.mkdir(folder .. each, "p") end
for _, name in ipairs({ "data", "state", "cache", "config", "run" }) do
  local path = vim.fn.stdpath(name)
  assert(vim.startswith(path, vim.fs.dirname(folder)) or vim.startswith(path, vim.fs.dirname(vim.fs.dirname(folder))), name .. " is not private: " .. path)
end
assert(not vim.fn.stdpath("data"):find("/.local/share", 1, true))
vim.cmd("cd " .. folder)
local system = vim.system
vim.system = function(command, ...)
  if command[1]:find("curl") then error("a test must not send a request") end
  return system(command, ...)
end
vim.opt.runtimepath:prepend(straps)
_G.early = early
local function org()
  require("straps-org").setup({ files = { folder .. "/org" }, notes = folder .. "/org/notes.org", notebooks = folder .. "/books" })
end
local function main()
  require("straps").setup({ session_dir = folder .. "/sessions", provider = "anthropic", model = "fixture", gzip = false,
    models = { { id = "fixture", context = 32000, max_output = 4096 }, { id = "small", context = 32000, max_output = 4096 } } })
end
if early == "late" then
  main()
  require("straps.registry").freeze_guards()
  org()
else
  main()
  org()
end
_G.registry, _G.loop, _G.state = require("straps.registry"), require("straps.loop"), require("straps.state")
_G.sessions, _G.limits = require("straps-org.sessions"), require("straps-org.limits")
sessions.before_run("assignment", nil)
_G.requests, _G.replies, _G.ran, _G.events = {}, {}, {}, {}
local function define(name, kind, source, more)
  registry.define(vim.tbl_extend("force", { name = name, kind = kind, source = source }, more or {}), { scope = "global" })
end
_G.usual_provider = registry.get("fn.provider").source
define("fn.provider", "fn", "return function(request, ctx) return _G.reply(request, ctx) end")
define("fn.anthropic_api_key", "fn", "return function() return 'fixture', 'env' end")
define("hook.confirm", "hook", "return function() return true end")
for name, kind in pairs({ look = "read", change = "edit", shell = "exec", code = "lua" }) do
  define("tool." .. name, "tool", ("return function() table.insert(_G.ran, %q) return 'done' end"):format(name), { capability = kind })
end
function _G.reply(request, ctx)
  if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  table.insert(_G.requests, { session = ctx.bufnr, system = request.system, messages = request.messages })
  local list = _G.replies[ctx.bufnr] or _G.replies.any or {}
  local next_one = table.remove(list, 1) or { text = "end" }
  if next_one.hold then
    ctx.await(function(done)
      _G.release = function() done() end
      ctx.on_cancel(function() done() end)
    end)
    if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  end
  if next_one.fail then error("the provider failed", 0) end
  local content = { { type = "text", text = next_one.text or "working" } }
  for index, call in ipairs(next_one.calls or {}) do
    content[#content + 1] = { type = "tool_use", id = ("t%d_%d"):format(#_G.requests, index), name = call[1], input = call[2] or vim.empty_dict() }
  end
  local usage = next_one.usage
  return { content = content, stop_reason = next_one.calls and "tool_use" or "end_turn",
    usage = usage and { input_tokens = usage[1], cache_read_input_tokens = usage[2], cache_creation_input_tokens = usage[3], output_tokens = usage[4] } }
end
function _G.settle(session)
  vim.wait(6000, function() return not loop.running(session) end, 5)
  vim.wait(20)
end
function _G.record(session)
  local out = {}
  local function add(name) return function(each, value) table.insert(out, { name, each, value }) end end
  return out, sessions.follow(session, { on_start = add("start"), on_usage = add("usage"), on_wait = add("wait"), on_end = add("end") })
end
function _G.child_of(session, text)
  local child = state.new_session({ subagent = true })
  vim.b[child].straps_parent = session
  registry.ensure_scope(child, session)
  if text then state.seed_user(child, text) end
  return child
end
]==]

local function begin(early)
  local child = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(100, 40)
  children[#children + 1] = child
  child.lua(PREPARE, straps, vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. vim.fs.basename(vim.fn.tempname()), early)
  return child
end
local child = begin()
local function test(name, body)
  T.test(name, function()
    child.lua([=[
      _G.requests, _G.replies, _G.ran = {}, {}, {}
      vim.notify = function(message) table.insert(_G.notices, message) end
      _G.notices = {}
    ]=])
    body()
  end)
end

test("Straps is there, and the guard was defined in time", function()
  T.eq({ true, true, true }, child.lua("return { sessions.available(), sessions.guard_ready(), registry.guards_frozen() == false }"))
end)

test("a session names its heading and nothing runs", function()
  local out = child.lua([=[
    local session = assert(sessions.create({ title = "Fix login", id = "11aa-22 b.x%s", model = "small" }))
    local plain = assert(sessions.create({}))
    local path = sessions.path(session)
    return { sessions.heading_id(session), sessions.heading_id(plain) == nil, sessions.title(session), vim.startswith(path, vim.fn.getcwd() .. "/sessions/"),
      #requests, sessions.running(session), vim.fn.win_findbuf(session), registry.guards_frozen(), sessions.guard_ready(),
      (select(2, state.session_pin(path))), #vim.tbl_filter(function(each) return each == session end, sessions.list()) }
  ]=])
  T.eq({ "11aa-22 b.x%s", true, "Fix login", true, 0, false, {}, true, true, "small", 1 }, out)
  T.eq("the ID of the heading cannot be used", child.lua("return select(2, sessions.create({ id = 'a\\nb' }))"))
end)

test("a session whose system text does not name the heading is removed", function()
  local out = child.lua([=[
    local usual, before = registry.get("fn.system_prompt").source, #vim.fn.readdir("sessions")
    registry.define({ name = "fn.system_prompt", kind = "fn", source = "return function() return 'mine' end" }, { scope = "global" })
    local session, reason = sessions.create({ id = "a1" })
    registry.define({ name = "fn.system_prompt", kind = "fn", source = usual }, { scope = "global" })
    return { session == nil, reason, #vim.fn.readdir("sessions") - before }
  ]=])
  T.eq({ true, "the system text of the session does not name the heading. fn.system_prompt was replaced, or a layer names another heading", 0 }, out)
end)

test("discard removes only an unused session of a heading", function()
  local out = child.lua([=[
    local before = #vim.fn.readdir("sessions")
    local unused, used, foreign, draft = sessions.create({ id = "a", title = "x" }), sessions.create({ id = "b" }), state.new_session(), sessions.create({ id = "c" })
    assert(sessions.run(used, "go"))
    settle(used)
    state.add_to_trailing_user(draft, "typed")
    local waiting = sessions.create({ id = "d" })
    state.prepend_draft(waiting, "not sent")
    local path = sessions.path(unused)
    return { sessions.discard(unused), vim.api.nvim_buf_is_valid(unused), vim.uv.fs_stat(path) == nil, vim.uv.fs_stat(path .. ".meta") == nil,
      select(2, sessions.discard(used)), select(2, sessions.discard(foreign)), select(2, sessions.discard(draft)), select(2, sessions.discard(unused)),
      vim.uv.fs_stat(sessions.path(used)) ~= nil, select(2, sessions.discard(waiting)) }
  ]=])
  local text, other = "the session has text or runs", "this session was not made for a heading"
  T.eq({ true, false, true, true, text, other, text, other, true, text }, out)
end)

test("discard removes the file of a session whose buffer is gone", function()
  local out = child.lua([=[
    local unused, used, again = sessions.create({ id = "a", title = "x" }), sessions.create({ id = "b" }), sessions.create({ id = "c" })
    assert(sessions.run(used, "go"))
    settle(used)
    local paths = {}
    for index, each in ipairs({ unused, used, again }) do
      paths[index] = sessions.path(each)
      vim.cmd("silent bwipeout! " .. each)
    end
    state.open_session_file(paths[3])
    return { sessions.discard(unused), vim.uv.fs_stat(paths[1]) == nil, vim.uv.fs_stat(paths[1] .. ".meta") == nil, select(2, sessions.discard(unused)),
      select(2, sessions.discard(used)), vim.uv.fs_stat(paths[2]) ~= nil, select(2, sessions.discard(again)), vim.uv.fs_stat(paths[3]) ~= nil }
  ]=])
  T.eq({ true, true, true, "this session was not made for a heading", "the session has text or runs", true, "the session is open again", true }, out)
end)

test("a project file with the sentence of another heading does not hide the plugin's own", function()
  T.eq({ "a1", "a1" }, child.lua([=[
    vim.fn.writefile({ "This session works on the Org heading with the ID other." }, "AGENTS.md")
    local session = assert(sessions.create({ id = "a1" }))
    vim.fn.delete("AGENTS.md")
    assert(state.parse(session).system:find("the ID other.", 1, true))
    local path = sessions.path(session)
    local first = sessions.heading_id(session)
    vim.cmd("silent bwipeout! " .. session)
    return { first, sessions.heading_id(state.open_session_file(path)) }
  ]=]))
end)

test("run sends the text and the quoted part", function()
  local out = child.lua([=[
    local session = sessions.create({ id = "a1" })
    local started = sessions.run(session, "Work on this.", "* TODO A\n%%[straps:assistant]%%\nx")
    settle(session)
    local last = requests[1].messages[#requests[1].messages]
    local text = type(last.content) == "string" and last.content or last.content[#last.content].text
    local again = { sessions.run(session, "More") }
    settle(session)
    return { started, #requests, text, requests[1].system:find("ID a1.", 1, true) ~= nil, again[1], (select(2, sessions.run(-1, "x"))) }
  ]=])
  T.eq({ true, 2, "Work on this.\n\n* TODO A\n%%[straps:assistant]%%\nx", true, true, "the session is closed" }, out)
end)

test("run gives a reason when the session is busy or has unsent text", function()
  local out = child.lua([=[
    local session, typed = sessions.create({}), sessions.create({})
    replies[session] = { { hold = true } }
    sessions.run(session, "go")
    local busy = select(2, sessions.run(session, "go"))
    release()
    settle(session)
    state.add_to_trailing_user(typed, "typed")
    return { busy, select(2, sessions.run(typed, "go")), #requests }
  ]=])
  T.eq({ "the session runs already", "the session has text that was not sent", 1 }, out)
end)

test("a refused run sends no request", function()
  local out = child.lua([=[
    local seen = {}
    sessions.before_run("test", function(session, id)
      table.insert(seen, { session, id or "none" })
      if id == "a2" then return "no record" elseif id == "a3" then error("oops", 0) end
    end)
    local one, two, three = sessions.create({ id = "a1" }), sessions.create({ id = "a2" }), sessions.create({ id = "a3" })
    local out = { sessions.run(one, "go"), select(2, sessions.run(two, "go")), select(2, sessions.run(three, "go")) }
    for _, each in ipairs({ one, two, three }) do settle(each) end
    state.ensure_trailing_user(two)
    state.add_to_trailing_user(two, "by hand")
    loop.start(two)
    settle(two)
    sessions.before_run("test", nil)
    return { out, #requests, { seen[1][2], seen[2][2], seen[4][2] }, notices[#notices] }
  ]=])
  T.eq({ { true, "no record", "the check before the run failed: oops" }, 1, { "a1", "a2", "a2" }, "straps-org: no record" }, out)
end)

test("may_run asks the same checks and starts nothing", function()
  local out = child.lua([=[
    local seen = {}
    sessions.before_run("test", function(session, id, is_question)
      seen[#seen + 1] = { id or "none", is_question }
      if id == "a2" then return "no record" elseif id == "a3" then error("oops", 0) end
    end)
    local out = {}
    local function ask(session)
      local may, reason = sessions.may_run(session)
      out[#out + 1] = reason or may
    end
    for _, id in ipairs({ "a1", "a2", "a3" }) do ask(sessions.create({ id = id })) end
    local plain, poor = sessions.create({}), sessions.create({})
    limits.set(poor, { budget = 5, problems = {} })
    limits.spend(poor, 5)
    ask(poor)
    ask(-1)
    ask(plain)
    local before = #requests
    sessions.run(plain, "go")
    settle(plain)
    sessions.before_run("test", nil)
    return { out, seen, before, #requests, #notices }
  ]=])
  T.eq({ true, "no record", "the check before the run failed: oops", "the budget of 5 tokens is used up", "the session is closed", true }, out[1])
  T.eq({ { "a1", true }, { "a2", true }, { "a3", true }, { "none", true }, { "none", false } }, out[2])
  T.eq({ 0, 1, 0 }, vim.list_slice(out, 3))
end)

test("a session without the sentence never meets the check of the assignment", function()
  local out = child.lua([=[
    require("straps-org.agents").setup()
    local plain = state.new_session()
    local out = { sessions.may_run(plain), (sessions.run(plain, "go")) }
    settle(plain)
    sessions.before_run("assignment", nil)
    return { out, #requests, #notices }
  ]=])
  T.eq({ { true, true }, 1, 0 }, out)
end)

test("the hook of a saved notebook runs in the scope of the session", function()
  local out = child.lua([=[
    local one, two = sessions.create({}), sessions.create({})
    local function define(scope, text)
      registry.define({ name = "hook.collab_on_write", kind = "hook", source = ("return function(event) %s end"):format(text) }, { scope = scope })
    end
    define("global", "return 'all ' .. event.diff")
    define(one, "return 'one ' .. event.diff")
    define(two, "error('broken', 0)")
    local function scope()
      local now = registry.set_active_scope(nil)
      registry.set_active_scope(now)
      return now
    end
    local before = scope()
    local ok, err = pcall(sessions.on_write, {}, two)
    local out = { sessions.on_write({ diff = "x" }, one), sessions.on_write({ diff = "x" }, sessions.create({})), ok, tostring(err):find("broken") ~= nil, scope() == before }
    registry.remove("hook.collab_on_write", { scope = "global" })
    return out
  ]=])
  T.eq({ "one x", "all x", false, true, true }, out)
end)

test("the kind of the running tool is known until the run ends, fails or is stopped", function()
  local out = child.lua([=[
    registry.define({ name = "tool.slow", kind = "tool", capability = "exec", source = "return function(input, ctx) "
      .. "ctx.await(function(done) _G.finish_tool = done ctx.on_cancel(function() done() end) end) return 'x' end" }, { scope = "global" })
    local out = {}
    for _, way in ipairs({ "ok", "error", "cancelled" }) do
      local session = sessions.create({})
      local told, last = {}, nil
      local stop = sessions.follow(session, { on_work = function(_, category) told[#told + 1] = category or "none" end,
        on_end = function(_, result) last = { result.reason, sessions.work(session) or "none" } end })
      replies[session] = { { calls = { { "look" }, { "slow" } } }, way == "error" and { fail = true } or { hold = true } }
      sessions.run(session, "go")
      vim.wait(1000, function() return finish_tool ~= nil end, 5)
      local during = sessions.work(session)
      if way == "cancelled" then
        sessions.stop(session)
      else
        finish_tool()
        vim.wait(1000, function() return sessions.work(session) == nil end, 5)
        if way == "ok" then
          vim.wait(1000, function() return #requests == 2 end, 5)
          during = during .. (sessions.running(session) and " then " .. (sessions.work(session) or "none") or " ended")
          release()
        end
      end
      finish_tool = nil
      settle(session)
      stop()
      out[#out + 1] = { way, during, told, last, sessions.work(session) or "none" }
    end
    return out
  ]=])
  for index, way in ipairs({ "ok", "error", "cancelled" }) do
    T.eq({ way, way == "ok" and "exec then none" or "exec", { "read", "exec", "none" }, { way, "none" }, "none" }, out[index])
  end
end)

test("a tool that the guard refuses does not count as running", function()
  local out = child.lua([=[
    local session, told = sessions.create({}), {}
    limits.set(session, { tools = { read = true }, problems = {} })
    local stop = sessions.follow(session, { on_work = function(_, category) told[#told + 1] = category or "none" end })
    replies[session] = { { hold = true, calls = { { "shell" } } }, { hold = true } }
    sessions.run(session, "go")
    release()
    vim.wait(1000, function() return #requests == 2 end, 5)
    local first = #told
    release()
    settle(session)
    replies[session] = { { hold = true } }
    sessions.run(session, "go")
    local free = release
    registry.gate_tool("look", {}, { bufnr = session })
    local allowed = sessions.work(session)
    registry.gate_tool("shell", {}, { bufnr = session })
    local after = sessions.work(session) or "none"
    free()
    settle(session)
    stop()
    return { first, allowed, after, told, #ran }
  ]=])
  T.eq({ 0, "read", "none", { "read", "none" }, 0 }, out)
end)

test("the mark of a heading is found when the session is opened again", function()
  T.eq({ "a7", "a7" }, child.lua([=[
    local session = sessions.create({ id = "a7" })
    sessions.run(session, "go")
    settle(session)
    local path, seen = sessions.path(session), nil
    vim.cmd("silent bwipeout! " .. session)
    local again = state.open_session_file(path)
    sessions.before_run("test", function(_, id) seen = id return "refused" end)
    state.ensure_trailing_user(again)
    state.add_to_trailing_user(again, "go on")
    loop.start(again)
    settle(again)
    sessions.before_run("test", nil)
    return { sessions.heading_id(again), seen }
  ]=]))
end)

test("tokens are counted for each run and never from the run before", function()
  local out = child.lua([=[
    local session = sessions.create({})
    replies[session] = {
      { calls = { { "look" } }, usage = { 10, 100, 1000, 5 } }, { calls = { { "look" } }, usage = { 20, 200, 0, 6 } }, { usage = { 1, 0, 0, 7 } },
      { usage = { 1, 0, 0, 7 } }, { usage = { 1, 0, 0, 7 } }, {}, { fail = true },
      { calls = { { "look" } } }, { usage = { 3, 0, 0, 4 } },
    }
    local log, stop = record(session)
    for _ = 1, 6 do
      sessions.run(session, "go")
      settle(session)
    end
    stop()
    sessions.run(session, "go")
    settle(session)
    return vim.tbl_map(function(each)
      local usage = each[3] and (each[3].usage or each[3])
      return { each[1], each[2] == session, usage and { usage.requests, usage.input, usage.output, usage.complete }, each[3] and each[3].reason }
    end, log)
  ]=])
  T.eq({
    { "start", true }, { "usage", true, { 1, 1110, 5, true } }, { "usage", true, { 2, 1330, 11, true } }, { "usage", true, { 3, 1331, 18, true } },
    { "end", true, { 3, 1331, 18, true }, "ok" },
    { "start", true }, { "usage", true, { 1, 1, 7, true } }, { "end", true, { 1, 1, 7, true }, "ok" },
    { "start", true }, { "usage", true, { 1, 1, 7, true } }, { "end", true, { 1, 1, 7, true }, "ok" },
    { "start", true }, { "end", true, { 0, 0, 0, false }, "ok" },
    { "start", true }, { "end", true, { 0, 0, 0, false }, "error" },
    { "start", true }, { "usage", true, { 1, 3, 4, false } }, { "end", true, { 1, 3, 4, false }, "ok" },
  }, out)
end)

test("a follower that joins a run counts only what comes later", function()
  local out = child.lua([=[
    local session, late, out = sessions.create({}), sessions.create({}), {}
    local function add(log)
      local last = log[#log][3]
      out[#out + 1] = { #vim.tbl_filter(function(each) return each[1] == "usage" end, log), last.reason, last.usage }
    end
    local look = { calls = { { "look" } }, usage = { 100, 0, 0, 10 } }
    replies[session] = { look, { usage = { 200, 0, 0, 10 } }, { hold = true } }
    sessions.run(session, "go")
    settle(session)
    sessions.run(session, "go")
    local log, stop = record(session)
    sessions.stop(session)
    settle(session)
    stop()
    add(log)
    replies[session] = { { hold = true, calls = { { "look" } }, usage = { 5, 0, 0, 1 } }, look, { usage = { 7, 0, 0, 2 } } }
    sessions.run(session, "go")
    log, stop = record(session)
    release()
    settle(session)
    stop()
    add(log)
    replies[late] = { look, look, { hold = true, calls = { { "look" } }, usage = { 5, 0, 0, 1 } }, { usage = { 7, 0, 0, 2 } } }
    local before = #requests
    sessions.run(late, "go")
    vim.wait(1000, function() return #requests == before + 3 end, 5)
    log, stop = record(late)
    release()
    settle(late)
    stop()
    add(log)
    return out
  ]=])
  T.eq({
    { 0, "cancelled", { requests = 0, input = 0, output = 0, complete = false } },
    { 3, "ok", { requests = 3, input = 112, output = 13, complete = false } },
    { 2, "ok", { requests = 2, input = 12, output = 3, complete = false } },
  }, out)
end)

test("a compaction during a run makes the total a lower bound", function()
  local out = child.lua([=[
    local out = {}
    for _, status in ipairs({ "none", "unchanged", "applied", "refused" }) do
      local session = sessions.create({})
      vim.b[session].straps_context_compaction = { status = "applied", before = 9 }
      _G.during = function() if status ~= "none" then vim.b[session].straps_context_compaction = { status = status, before = 5 } end end
      registry.define({ name = "tool.during", kind = "tool", capability = "read", source = "return function() _G.during() return 'x' end" }, { scope = "global" })
      replies[session] = { { calls = { { "during" } }, usage = { 1, 0, 0, 1 } }, { usage = { 1, 0, 0, 1 } } }
      local log, stop = record(session)
      assert(sessions.run(session, "go"))
      settle(session)
      stop()
      out[#out + 1] = { status, log[#log][3].usage.requests, log[#log][3].usage.complete }
    end
    return out
  ]=])
  T.eq({ { "none", 2, true }, { "unchanged", 2, true }, { "applied", 2, false }, { "refused", 2, false } }, out)
end)

test("a rollover during a run makes the total a lower bound", function()
  T.eq({ true, 2, false }, child.lua([=[
    local store, session = require("straps.rollover_store"), sessions.create({})
    local path, committed = sessions.path(session), nil
    registry.define({ name = "hook.on_turn_start.zz_roll", kind = "hook", source = "return function(ctx, turn) if turn == 2 then _G.roll() end end" }, { scope = session })
    _G.roll = function()
      local snap = assert(store.capture(session))
      committed = assert(store.commit(session, snap, snap.lines, function() return true end))
    end
    replies[session] = { { calls = { { "look" } }, usage = { 1, 0, 0, 1 } }, { usage = { 1, 0, 0, 1 } } }
    local log, stop = record(session)
    sessions.run(session, "go")
    settle(session)
    stop()
    return { committed ~= nil and path ~= sessions.path(session), log[#log][3].usage.requests, log[#log][3].usage.complete }
  ]=]))
end)

test("a name in TOOLS stops counting when the tool gets another category", function()
  local out = child.lua([=[
    local parse, config = require("straps-org.parse"), require("straps-org.config")
    local function read(value)
      local lines = { "* T", ":PROPERTIES:", ":TOOLS: " .. value, ":END:" }
      local outline = parse.outline(lines, config.for_lines(lines))
      return limits.read(outline, outline.headings[1])
    end
    local held, session, out = read("look change"), sessions.create({}), {}
    limits.set(session, held)
    local function gate(name) out[#out + 1] = (registry.gate_tool(name, {}, { bufnr = session })) end
    gate("look")
    gate("change")
    gate("shell")
    local usual = registry.get("tool.change").source
    registry.define({ name = "tool.change", kind = "tool", source = usual, capability = "exec" }, { scope = "global" })
    gate("change")
    registry.define({ name = "tool.change", kind = "tool", source = usual, capability = "edit" }, { scope = "global" })
    gate("change")
    return { held.tools, held.problems, out, read("code").problems, read("nosuch").problems }
  ]=])
  T.eq({ { look = "read", change = "edit" }, {}, { true, true, false, false, true },
    {}, { '"T": TOOLS has the unknown word nosuch' } }, out)
end)

test("usage that was not seen makes the total a lower bound", function()
  local out = child.lua([=[
    local gap, blind = sessions.create({}), sessions.create({})
    replies[gap] = { { calls = { { "look" } } }, { calls = { { "look" } }, usage = { 2, 0, 0, 1 } }, { usage = { 3, 0, 0, 1 } } }
    replies[blind] = { { calls = { { "look" } }, usage = { 2, 0, 0, 1 } }, { usage = { 3, 0, 0, 1 } } }
    registry.define({ name = "hook.on_turn_start.straps_org", kind = "hook", source = "return function() end" }, { scope = blind })
    local out = {}
    for _, session in ipairs({ gap, blind }) do
      local log, stop = record(session)
      sessions.run(session, "go")
      settle(session)
      stop()
      for _, each in ipairs(log) do
        if each[1] == "usage" then out[#out + 1] = { each[3].requests, each[3].input, each[3].output, each[3].complete } end
      end
    end
    return out
  ]=])
  T.eq({ { 1, 2, 1, false }, { 2, 5, 2, false }, { 2, 3, 2, false } }, out)
end)

test("a cancelled run counts what was answered before", function()
  local out = child.lua([=[
    local session = sessions.create({})
    replies[session] = { { calls = { { "look" } }, usage = { 10, 0, 0, 5 } }, { hold = true } }
    local log = record(session)
    sessions.run(session, "go")
    vim.wait(1000, function() return #requests == 2 end, 5)
    sessions.stop(session)
    settle(session)
    local last = log[#log][3]
    return { last.reason, last.usage, vim.b[session].straps_watch_paused, last.seconds >= 0 }
  ]=])
  T.eq({ "cancelled", { requests = 1, input = 10, output = 5, complete = false }, true, true }, out)
end)

test("follow includes children and their children, and stop ends them when the parent is idle", function()
  local out = child.lua([=[
    local session, other = sessions.create({}), sessions.create({})
    local one = child_of(session, "a")
    local two = child_of(one, "b")
    local log, stop = record(session)
    replies[one], replies[two] = { { hold = true } }, { { hold = true } }
    loop.start(one)
    loop.start(two)
    replies[other] = { { hold = true } }
    sessions.run(other, "x")
    local free = release
    local before = { loop.running(one), loop.running(two), loop.running(session) }
    local family = { sessions.parent(two) == one, sessions.children(session)[1] == one, #sessions.children(session) }
    sessions.stop(session)
    settle(one)
    settle(two)
    local still = loop.running(other)
    free()
    settle(other)
    local names = { [one] = "one", [two] = "two" }
    local told = vim.tbl_map(function(each) return each[1] .. " " .. (names[each[2]] or "other") .. " " .. ((each[3] or {}).reason or "") end, log)
    table.sort(told)
    stop()
    return { before, family, told, vim.b[session].straps_watch_paused, still }
  ]=])
  T.eq({ { true, true, false }, { true, true, 1 }, { "end one cancelled", "end two cancelled", "start one ", "start two " }, true, true }, out)
end)

test("a grandchild stays in the family when the session between is wiped", function()
  T.eq({ true, true, "exec refused", {} }, child.lua([=[
    local session = sessions.create({})
    limits.set(session, { tools = { read = true }, problems = {} })
    local one = child_of(session, "a")
    local two = child_of(one, "b")
    loop.start(two)
    settle(two)
    vim.cmd("silent bwipeout! " .. one)
    local above = sessions.parent(two)
    vim.cmd("silent bwipeout! " .. session)
    ran = {}
    local allowed = registry.gate_tool("shell", {}, { bufnr = two })
    return { above == one and sessions.parent(one) == session, limits.of(two) ~= nil, allowed and "allowed" or "exec refused", ran }
  ]=]))
end)

test("the guard refuses tools that the limits do not list, in children too", function()
  local out = child.lua([=[
    local session = sessions.create({})
    limits.set(session, { tools = { read = true, edit = true }, problems = {} })
    replies[session] = { { calls = { { "look" }, { "change" }, { "shell" }, { "code" } } } }
    sessions.run(session, "go")
    settle(session)
    local first = ran
    ran = {}
    local one = child_of(session, "a")
    replies[one] = { { calls = { { "shell" }, { "look" } } } }
    loop.start(one)
    settle(one)
    local results = {}
    for _, block in ipairs(requests[2].messages[#requests[2].messages].content) do results[#results + 1] = block.is_error == true end
    return { first, ran, results }
  ]=])
  T.eq({ { "look", "change" }, { "look" }, { false, false, true, true } }, out)
end)

test("a child that Straps itself spawns has the limits and is followed", function()
  local out = child.lua([=[
    require("straps.delegation").resolve_route = function()
      return { provider = "anthropic", base = "https://x.invalid", endpoint = "https://x.invalid/v1/messages", auth = "none", definitions = {},
        transport = { curl = { "/x/curl", 0, 0, 0, 0, 0 } } }
    end
    local session = sessions.create({})
    limits.set(session, { tools = { read = true, spawn = true }, budget = 1000, problems = {} })
    replies[session] = { { calls = { { "spawn", { task = "Look around" } } } } }
    replies.any = { { calls = { { "shell" }, { "look" } }, usage = { 5, 0, 0, 1 } }, {} }
    local log = record(session)
    sessions.run(session, "go")
    settle(session)
    local spawned = sessions.children(session)[1]
    if not spawned then return { "no child", requests[2].messages[#requests[2].messages] } end
    settle(spawned)
    local ends = vim.tbl_filter(function(each) return each[1] == "end" and each[2] == spawned end, log)
    return { ran, limits.of(spawned) == limits.of(session), #ends, ends[1][3].usage.requests, sessions.title(spawned) }
  ]=])
  T.eq({ { "look" }, true, 1, 1 }, vim.list_slice(out, 1, 4))
end)

test("no change of the registry inside a session opens the limits", function()
  local out = child.lua([=[
    local session = sessions.create({})
    limits.set(session, { tools = { read = true, exec = true }, problems = {} })
    local ctx, out = { bufnr = session }, {}
    local function gate(name) out[#out + 1] = (registry.gate_tool(name, {}, ctx)) end
    gate("shell")
    gate("change")
    gate("missing")
    registry.define({ name = "tool.own", kind = "tool", capability = "read", source = "return function() end" }, { scope = session })
    registry.define_agent({ name = "tool.agents", kind = "tool", source = "return function() end" }, { scope = session })
    gate("agents")
    registry.define({ name = "fn.capability", kind = "fn", source = "return function() error('x') end" }, { scope = session })
    gate("shell")
    registry.define({ name = "fn.capability", kind = "fn", source = "return function() return nil end" }, { scope = session })
    gate("shell")
    registry.remove("fn.capability", { scope = session })
    out[#out + 1] = pcall(registry.remove, "hook.guard.straps_org")
    out[#out + 1] = pcall(registry.define, { name = "hook.guard.straps_org", kind = "hook", source = "return function() end" }, { scope = "global" })
    local before = registry.set_active_scope(session)
    out[#out + 1] = pcall(registry.call, "tool.change", {})
    registry.set_active_scope(before)
    out[#out + 1] = (registry.gate_tool("change", {}, nil))
    vim.b[session].straps_parent = 1
    gate("change")
    return out
  ]=])
  T.eq({ true, false, false, false, false, false, false, false, false, true, false }, out)
end)

test("a budget stops the run at the next turn and refuses the next run", function()
  local out = child.lua([=[
    local session = sessions.create({})
    limits.set(session, { budget = 50, problems = {} })
    local before = 0
    local stop = sessions.follow(session, { on_usage = function(each, usage)
      local all = usage.input + usage.output
      if limits.spend(each, all - before) then sessions.stop(each) end
      before = all
    end })
    replies[session] = { { calls = { { "look" } }, usage = { 20, 0, 0, 5 } }, { calls = { { "look" } }, usage = { 30, 0, 0, 5 } }, { usage = { 1, 0, 0, 1 } } }
    sessions.run(session, "go")
    settle(session)
    local first = { #requests, limits.spent(session), #ran }
    local again = { sessions.run(session, "go") }
    settle(session)
    stop()
    return { first, #requests, again[2] }
  ]=])
  T.eq({ { 2, 60, 2 }, 2, "the budget of 50 tokens is used up" }, out)
end)

test("a stop at the next turn kills Straps' own request in the same step", function()
  local out = child.lua([=[
    local stub, before, sent = registry.get("fn.provider").source, vim.system, 0
    registry.define({ name = "fn.provider", kind = "fn", source = usual_provider }, { scope = "global" })
    vim.system = function(command, options, done)
      assert(command[1]:find("curl"), command[1])
      local killed = false
      vim.schedule(function()
        if killed then return done({ code = 0, signal = 9, stderr = "" }) end
        sent = sent + 1
        local function event(each) options.stdout(nil, "data: " .. vim.json.encode(each) .. "\n\n") end
        event({ type = "message_start", message = { usage = { input_tokens = 40, output_tokens = 0 } } })
        event({ type = "content_block_start", index = 0, content_block = { type = "tool_use", id = "t" .. sent, name = "look", input = vim.empty_dict() } })
        event({ type = "content_block_delta", index = 0, delta = { type = "input_json_delta", partial_json = "{}" } })
        event({ type = "content_block_stop", index = 0 })
        event({ type = "message_delta", delta = { stop_reason = "tool_use" }, usage = { output_tokens = 10 } })
        event({ type = "message_stop" })
        done({ code = 0, stderr = "STRAPS_HTTP_STATUS:200\n" })
      end)
      return { kill = function() killed = true end }
    end
    local session, seen = sessions.create({ id = "a1" }), nil
    local stop = sessions.follow(session, { on_usage = function(each, usage) seen = usage if usage.requests == 2 then sessions.stop(each) end end })
    sessions.run(session, "go")
    settle(session)
    stop()
    local counted = sent
    sessions.before_run("test", function() return "refused" end)
    local reason = select(2, sessions.run(session, "go"))
    settle(session)
    sessions.before_run("test", nil)
    vim.system = before
    registry.define({ name = "fn.provider", kind = "fn", source = stub }, { scope = "global" })
    return { counted, seen, #ran, sent, reason }
  ]=])
  T.eq({ 2, { requests = 2, input = 80, output = 20, complete = true }, 2, 2, "refused" }, out)
end)

test("a waiting tool is reported, answered and not counted as work", function()
  local out = child.lua([=[
    registry.define({ name = "tool.ask", kind = "tool", capability = "read", source = "return function(input, ctx) "
      .. "return require('straps-org.sessions').confirm(ctx, { 'Edit a.org?', 'It is protected' }, { 'yes', 'no' }) or 'none' end" }, { scope = "global" })
    require("straps").config.permission_mode = "deferred"
    local session = sessions.create({})
    replies[session] = { { calls = { { "ask" } } } }
    local log = record(session)
    sessions.run(session, "go")
    vim.wait(1000, function() return sessions.request(session) ~= nil end, 5)
    vim.wait(300)
    local request = sessions.request(session)
    local working, idle = sessions.seconds(session), sessions.seconds(sessions.create({}))
    local wrong = { select(2, sessions.answer(session, request.id + 100, "yes", request.text)), select(2, sessions.answer(session, request.id, "yes", "other")) }
    local right = { sessions.answer(session, request.id, "yes", request.text) }
    settle(session)
    local seconds, waits = nil, {}
    for _, each in ipairs(log) do
      if each[1] == "wait" then waits[#waits + 1] = each[3] and each[3].kind or "none" end
      if each[1] == "end" then seconds = each[3].seconds end
    end
    local result = requests[2].messages[#requests[2].messages].content[1].content
    return { { request.kind, request.title, request.text:find("It is protected", 1, true) ~= nil, request.answerable }, wrong, right, waits,
      seconds < 0.3 and "short" or seconds, type(result) == "string" and result or result[1].text, sessions.request(session) == nil,
      working < 0.3, idle == nil }
  ]=])
  T.eq({ { "permission", "Edit a.org?", true, true }, { "the request is no longer pending", "the request changed since it was shown" }, { true }, { "permission", "none" }, "short", "yes", true, true, true }, out)
end)

test("a question of the agent cannot be answered from the heading", function()
  local out = child.lua([=[
    local session = sessions.create({})
    replies[session] = { { hold = true } }
    sessions.run(session, "go")
    local free = require("straps.attention").wait({ bufnr = session }, "question")
    local request, before = sessions.request(session), #vim.fn.win_findbuf(session)
    local shown = { before, sessions.review(session), #vim.fn.win_findbuf(session), (select(2, sessions.review(-1))) }
    free()
    release()
    settle(session)
    return { request.kind, request.answerable, request.id == nil, shown }
  ]=])
  T.eq({ "question", false, true, { 0, true, 1, "the session is closed" } }, out)
end)

test("a run that ends without an event is found by the timer", function()
  local out = child.lua([=[
    local session = sessions.create({})
    replies[session] = { { calls = { { "look" } }, usage = { 10, 0, 0, 5 } }, { hold = true } }
    local log = record(session)
    sessions.run(session, "go")
    vim.wait(1000, function() return #requests == 2 end, 5)
    vim.o.eventignore = "User"
    loop.stop(session)
    settle(session)
    vim.o.eventignore = ""
    _G.kept = log
    return { session, #log }
  ]=])
  T.eq(2, out[2])
  child.lua("vim.wait(3000)")
  child.lua("vim.wait(2600)")
  T.eq({ 3, "end", out[1], "error", { requests = 1, input = 10, output = 5, complete = false } }, child.lua([=[
    local last = kept[#kept]
    return { #kept, last[1], last[2], last[3].reason, last[3].usage }
  ]=]))
end)

test("a wiped buffer keeps the usage that was read", function()
  local out = child.lua([=[
    local session = sessions.create({})
    replies[session] = { { calls = { { "look" } }, usage = { 10, 0, 0, 5 } }, { hold = true } }
    local log = record(session)
    sessions.run(session, "go")
    vim.wait(1000, function() return #requests == 2 end, 5)
    vim.cmd("silent bwipeout! " .. session)
    vim.wait(200)
    local last = log[#log]
    return { last[1], last[2] == session, last[3].usage.requests, sessions.title(session) == nil, sessions.request(session) == nil }
  ]=])
  T.eq({ "end", true, 1, true, true }, out)
end)

test("notices reach a session five times, running or idle, and keep unsent text", function()
  local out = child.lua([=[
    local session, typed, paused = sessions.create({}), sessions.create({}), sessions.create({})
    local out = {}
    replies[session] = { { hold = true } }
    sessions.run(session, "go")
    out[1] = sessions.notify(session, "[straps] one", { wake = true })
    release()
    settle(session)
    for index = 1, 7 do
      out[#out + 1] = sessions.notify(session, "[straps] wake " .. index, { wake = true })
      settle(session)
    end
    state.add_to_trailing_user(typed, "typed")
    local count = #requests
    out[#out + 1] = sessions.notify(typed, "[straps] x", { wake = true })
    out[#out + 1] = sessions.notify(paused, "[straps] x")
    vim.b[paused].straps_watch_paused = true
    out[#out + 1] = sessions.notify(paused, "[straps] x", { wake = true })
    settle(typed)
    return { out, #requests - count, select(2, sessions.notify(-1, "x")) }
  ]=])
  T.eq({ { "steer", "started", "started", "started", "started", "append", "append", "append", "append", "append", "append" }, 0, "the session is closed" }, out)
end)

test("a message by the user or a new run gives a session its notices again", function()
  local out = child.lua([=[
    local session = sessions.create({})
    replies[session] = { { hold = true }, { hold = true } }
    sessions.run(session, "go")
    local out = {}
    for index = 1, 6 do out[index] = sessions.notify(session, "[straps] " .. index, { wake = true }) or "waits" end
    local full, plain = sessions.must_wait(session), sessions.notify(session, "no limit")
    local reason = select(2, sessions.notify(session, "[straps] x", { wake = true }))
    loop.steer(session, "from the user")
    local after = { sessions.must_wait(session), sessions.notify(session, "[straps] 7", { wake = true }) }
    release()
    vim.wait(50)
    if loop.running(session) and release then release() end
    settle(session)
    return { out, full, plain, reason, after, sessions.must_wait(session) }
  ]=])
  T.eq({ { "steer", "steer", "steer", "steer", "steer", "waits" }, true, "steer", "the session got its notices for this run", { false, "steer" }, false }, out)
end)

test("a closed session loses its count of notices", function()
  local out = child.lua([=[
    local session = sessions.create({})
    sessions.notify(session, "[straps] one", { wake = true })
    settle(session)
    local before = sessions.notices_sent(session)
    vim.cmd("bdelete! " .. session)
    vim.wait(50)
    return { before, sessions.notices_sent(session) }
  ]=])
  T.eq({ 1, 0 }, out)
end)

test("a stop by the user keeps notices from starting descendants until a message to or above them, or a new run of the parent", function()
  local out = child.lua([=[
    local parent = sessions.create({})
    local one = child_of(parent, "a")
    local two, idle, other = child_of(one, "b"), child_of(parent), sessions.create({})
    replies[parent], replies[one] = { { hold = true } }, { { hold = true } }
    sessions.run(parent, "go")
    loop.start(one)
    state.clear_draft(two)
    sessions.stop(parent)
    settle(parent)
    settle(one)
    local function paused() return vim.tbl_map(function(each) return vim.b[each].straps_watch_paused == true end, { parent, one, two, idle, other }) end
    local first, how = paused(), sessions.notify(idle, "[straps] x", { wake = true })
    local before = #requests
    loop.note_user_activity(one)
    local second = paused()
    sessions.run(parent, "again")
    settle(parent)
    local third = paused()
    return { first, how, #requests - before, second, third }
  ]=])
  T.eq({ { true, true, true, true, false }, "append", 1, { true, false, false, true, false }, { false, false, false, false, false } }, out)
end)

test("a stop of an idle parent pauses its idle children too", function()
  local out = child.lua([=[
    local parent = sessions.create({})
    local kid = child_of(parent)
    sessions.stop(parent)
    local other = sessions.create({})
    local child = child_of(other)
    replies[other] = { { hold = true } }
    sessions.run(other, "go")
    loop.user_stop(other)
    settle(other)
    return { sessions.notify(kid, "[straps] x", { wake = true }), vim.b[kid].straps_watch_paused, vim.b[child].straps_watch_paused }
  ]=])
  T.eq({ "append", true, true }, out)
end)

test("text that was not sent is found in the last message and in the draft", function()
  local out = child.lua([=[
    local empty, typed, draft = sessions.create({}), sessions.create({}), sessions.create({})
    state.add_to_trailing_user(typed, "typed")
    state.prepend_draft(draft, "in the draft")
    return { sessions.unsent(empty) == nil, sessions.unsent(typed), sessions.unsent(draft), sessions.unsent(-1) == nil }
  ]=])
  T.eq({ true, "typed", "in the draft", true }, out)
end)

test("the session whose tool runs is known before and after the tool, and a failing listener harms nobody", function()
  local out = child.lua([=[
    local seen, ended = {}, {}
    sessions.around_tool("bad", function() error("oops\nnext line", 0) end)
    sessions.around_tool("test", function(session) table.insert(seen, { session, sessions.writer() or 0, sessions.text_tool_runs() }) end)
    sessions.after_run("test", function(session) table.insert(ended, session) end)
    local inside
    registry.define({ name = "tool.who", kind = "tool", capability = "edit", source = "return function() _G.inside = { require('straps-org.sessions').writer(), "
      .. "require('straps-org.sessions').text_tool_runs() } return 'x' end" }, { scope = "global" })
    local session = sessions.create({})
    replies[session] = { { calls = { { "who" } } } }
    sessions.run(session, "go")
    settle(session)
    sessions.around_tool("bad", nil)
    sessions.around_tool("test", nil)
    sessions.after_run("test", nil)
    return { #seen, seen[1][1] == session, _G.inside[1] == session, _G.inside[2], sessions.writer() == nil, sessions.text_tool_runs() or false,
      ended[1] == session, #requests, notices }
  ]=])
  local notice = "straps-org: the listener bad failed: oops next line"
  T.eq({ 2, true, true, true, true, false, true, 2, { notice, notice } }, out)
end)

test("a request whose text changes under the same ID is told again", function()
  local out = child.lua([=[
    local review = require("straps.permission_review")
    local usual, text = review.requests, "one"
    local session = sessions.create({})
    replies[session] = { { hold = true } }
    local log, stop = record(session)
    sessions.run(session, "go")
    review.requests = function() return { { id = 7, title = "T", text = text, answerable = true } } end
    local function look()
      vim.api.nvim_exec_autocmds("User", { pattern = "StrapsBlocked", data = { bufnr = session, kind = "permission" } })
      vim.wait(30)
    end
    look()
    local count = #log
    look()
    local quiet = #log == count
    text = "T\npath: /x\n@@ -1 +1 @@\n-a\n+b"
    look()
    local last = log[#log]
    review.requests = usual
    release()
    settle(session)
    stop()
    return { quiet, last[1], last[3].id, last[3].text == text, last[3].is_file_edit, log[count][3].is_file_edit }
  ]=])
  T.eq({ true, "wait", 7, true, true, false }, out)
end)

test("tools, prompt parts and file marks reach Straps", function()
  local out = child.lua([=[
    sessions.define_tool({ name = "tool.org_test", capability = "read", doc = "d", input_schema = { type = "object", properties = {} }, source = "return function() return 'x' end" })
    sessions.prompt_layer("notebooks_test", function() return "NOTEBOOK PART" end)
    local one, two = sessions.create({}), sessions.create({})
    vim.fn.writefile({ "a" }, "org/x.org")
    local path = vim.fn.getcwd() .. "/org/x.org"
    local closed = { sessions.check_writer(one, path) }
    vim.cmd("silent edit " .. path)
    sessions.mark_seen(one, path)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "b" })
    sessions.mark_seen(two, path, true)
    local ok, reason = sessions.check_writer(one, path)
    vim.cmd("silent write")
    return { registry.get("tool.org_test").capability, state.parse(one).system:find("NOTEBOOK PART", 1, true) ~= nil, closed, ok == nil,
      reason:find("another agent", 1, true) ~= nil, sessions.check_writer(two, path), sessions.on_write({ diff = "x" }) == nil,
      vim.tbl_contains(sessions.categories(), "exec"), #sessions.categories() == #vim.fn.uniq(vim.fn.sort(sessions.categories())) }
  ]=])
  T.eq({ "read", true, { true }, true, true, true, true, true, true }, out)
end)

test("show opens the session in a window", function()
  T.eq({ true, 1, "the session is closed" }, child.lua([=[
    local session = sessions.create({})
    return { sessions.show(session), #vim.fn.win_findbuf(session), select(2, sessions.show(-1)) }
  ]=]))
end)

T.test("a guard that comes too late is reported", function()
  local late = begin("late")
  T.eq({ true, false }, late.lua("return { sessions.available(), sessions.guard_ready() }"))
  local health = [=[
    local out, usual = {}, vim.health
    vim.health = setmetatable({}, { __index = function(_, kind) return function(text) out[#out + 1] = kind .. " " .. text end end })
    local ok, err = pcall(require("straps-org.health").check)
    vim.health = usual
    return ok and out[#out] or err
  ]=]
  T.eq("warn The guard for TOOLS and BUDGET is missing, so headings with these properties cannot be given to agents.", late.lua(health))
  T.eq("ok Straps found. Headings with TOOLS or BUDGET can be given to agents.", child.lua(health))
end)

T.test("setup loads only the registry of Straps", function()
  local quick = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(80, 20)
  children[#children + 1] = quick
  local out = quick.lua([=[
    local folder = vim.fn.tempname()
    vim.opt.runtimepath:prepend(...)
    require("straps-org").setup({ files = { folder }, notebooks = folder .. "/books" })
    local loaded = {}
    for _, name in ipairs({ "registry", "state", "loop", "ui", "provider", "provenance", "permission_review", "attention", "dock" }) do
      if package.loaded["straps." .. name] then loaded[#loaded + 1] = name end
    end
    return { loaded, require("straps-org.sessions").guard_ready(), require("straps-org.sessions").available(), package.loaded["straps.loop"] ~= nil }
  ]=], straps)
  T.eq({ { "registry" }, true, true, true }, out)
end)

T.test("limits hold when nobody has called setup", function()
  local bare = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(80, 20)
  children[#children + 1] = bare
  local out = bare.lua([=[
    local folder = vim.fn.tempname()
    vim.opt.runtimepath:prepend(...)
    require("straps").setup({ session_dir = folder, provider = "anthropic", model = "fixture", gzip = false })
    local sessions = require("straps-org.sessions")
    local session, reason = sessions.create({ cwd = vim.fn.getcwd() })
    if not session then return { reason } end
    require("straps-org.limits").set(session, { tools = { read = true } })
    return { sessions.guard_ready(), sessions.check_tool("before", "bash", {}, { bufnr = session }) }
  ]=], straps)
  T.eq({ true, false, "the heading allows tools of the kinds read only, and bash is of the kind exec" }, vim.list_slice(out, 1, 3))
end)

T.test("without Straps the plugin starts and says what is missing", function()
  local bare = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(80, 20)
  children[#children + 1] = bare
  local out = bare.lua([=[
    local folder = vim.fn.tempname()
    require("straps-org").setup({ files = { folder }, notebooks = folder .. "/books" })
    local sessions = require("straps-org.sessions")
    local ready, missing = sessions.available()
    local made, reason = sessions.create({})
    return { ready == nil, vim.tbl_contains(missing, "straps.loop.start"), sessions.guard_ready(), made == nil, reason, #sessions.categories(),
      require("straps-org.limits").check(1, "x", "exec") == nil }
  ]=])
  T.eq({ true, true, false, true, "Straps is missing or too old. :checkhealth straps-org says what is missing", 9, true }, out)
end)

for _, each in ipairs(children) do each.stop() end
