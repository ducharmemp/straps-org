local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(here)), "straps")
local classifier = vim.env.STRAPS_CLASSIFIER or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(here)), "straps-classifier")

for _, with_straps in ipairs({ false, true }) do
  T.test("quitting Neovim ends the block and removes its folder, " .. (with_straps and "with" or "without") .. " Straps", function()
    local folder = vim.fn.tempname()
    for _, name in ipairs({ "", "/tmp", "/home", "/run" }) do vim.fn.mkdir(folder .. name, "", 448) end
    vim.fn.writefile({ "#+begin_src sh", "echo $$ > pid; sleep 50", "#+end_src" }, folder .. "/a.org")
    vim.fn.writefile(vim.split([[
      local root, folder, straps = unpack(vim.g.places)
      vim.opt.runtimepath:prepend(root)
      vim.cmd("runtime plugin/straps-org.lua")
      require("straps-org").setup({ files = {}, notebooks = folder .. "/books", notes = folder .. "/notes.org" })
      if straps then
        vim.opt.runtimepath:prepend(straps)
        require("straps").setup({ session_dir = folder .. "/sessions", gzip = false })
      end
      require("straps-org.agents").question = function(_, options) options.on_answer("y") end
      vim.cmd("edit " .. folder .. "/a.org")
      vim.bo.filetype = "org"
      vim.fn.cursor(2, 1)
      require("straps-org.actions").run("run_block")
      vim.wait(8000, function() return vim.fn.getfsize(folder .. "/pid") > 0 end, 10)
      vim.fn.writefile({ tostring(#vim.fn.glob(folder .. "/tmp/straps-org-*", true, true)) }, folder .. "/count")
      vim.cmd("qa!")]], "\n"), folder .. "/quit.lua")
    local places = vim.inspect({ vim.fs.dirname(here), folder, with_straps and straps or nil }, { newline = "", indent = "" })
    local done = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "--cmd", "lua vim.g.places = " .. places,
      "-c", "luafile " .. folder .. "/quit.lua" }, { env = { HOME = folder .. "/home", TMPDIR = folder .. "/tmp",
      XDG_RUNTIME_DIR = folder .. "/run" }, timeout = 20000 }):wait()
    T.eq({ 0, "" }, { done.code, done.stderr })
    T.eq({ "1" }, vim.fn.readfile(folder .. "/count"))
    local pid = tonumber(vim.fn.readfile(folder .. "/pid")[1])
    T.eq(true, vim.wait(1000, function() return vim.uv.kill(pid, 0) ~= 0 end, 10))
    T.eq({}, vim.fn.glob(folder .. "/tmp/straps-org-*", true, true))
  end)
end

local H = dofile(here .. "/org.lua").start(T, 110, 45)
local child, test = H.child, H.test
local has_python = vim.fn.executable("python3") == 1

local PREPARE = [==[
local folder, straps, classifier = ...
vim.env.HOME, vim.env.TMPDIR, vim.env.XDG_RUNTIME_DIR = folder .. "/home", folder .. "/tmp", folder .. "/run"
for _, name in ipairs({ "home", "tmp", "run", "sessions" }) do vim.fn.mkdir(folder .. "/" .. name, "p", 448) end
_G.folder = folder
local agents = require("straps-org.agents")
agents.QUIET, agents.STANDS = 15, 15
if straps and not package.loaded["straps"] then
  vim.opt.runtimepath:prepend(straps)
  require("straps").setup({ session_dir = folder .. "/sessions", gzip = false })
  _G.registry, _G.mode = require("straps.registry"), ""
  _G.waits, _G.seen_grants = { wait = { 30 }, twice = { 100, 100 }, longwait = { 2000 } }, {}
  function _G.see(site) _G.seen_grants[site] = math.max(_G.seen_grants[site] or 0, vim.tbl_count(registry.granted(vim.fn.bufnr("a.org")))) end
  registry.define({ name = "fn.subprocess_limit", kind = "fn", source = [=[return function()
    _G.see("limit")
    return math.huge
  end]=] }, { scope = "global" })
  registry.define({ name = "hook.before_tool.block_test", kind = "hook", source = [=[return function(name)
    if name == "bash" then _G.see("tool") end
  end]=] }, { scope = "global" })
  registry.define({ name = "hook.guard.block_test", kind = "hook", source = [=[return function(op, name, input, given)
    if name ~= "bash" then return true end
    _G.see(op)
    for _, time in ipairs(op == "before" and _G.waits[_G.mode] or {}) do
      given.await(function(resolve) vim.defer_fn(function() resolve() end, time) end)
      _G.see("waited")
    end
    if op == "before" and _G.mode == "ask" then
      local choice = require("straps.dock").confirm(given, function() return 2 end, { name = "bash", title = "the test guard asks", preview = "text",
        choices = { { label = "yes", key = "y", index = 1 }, { label = "no", key = "n", index = 2 } } })
      if choice ~= 1 then return false, "declined" end
    end
    if op == "before" and _G.mode == "veto" then return false, "not here" end
    if op == "after" and _G.mode == "change" then return (given:gsub("one", "[hidden]")) end
    return true
  end]=] }, { scope = "global" })
  if classifier then
    vim.opt.runtimepath:prepend(classifier)
    require("straps_classifier").setup({ models = { typesafe = "judge" }, best_effort = { enabled = true, acknowledge_risk = true,
      disclosure_approved = true, auto = true, second_judge = false, adapter = { name = "typesafe", votes = 1 } } })
    _G.verdict, _G.verdicts = { "ok", "fine" }, 0
    require("straps_classifier.best_effort").verdict = function()
      _G.verdicts = _G.verdicts + 1
      return _G.verdict[1], _G.verdict[2], nil, _G.verdict[3]
    end
  end
end
function _G.window()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local config = vim.api.nvim_win_get_config(win)
    if config.relative ~= "" and config.zindex == 70 then return win, config end
  end
end
function _G.question()
  local win = window()
  return win and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n") or false
end
function _G.output()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(buf):find("[Org output", 1, true) and vim.fn.bufwinid(buf) ~= -1 then
      return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    end
  end
  return false
end
function _G.is_running()
  local ns = vim.api.nvim_get_namespaces()["straps-org-run"]
  for _, buf in ipairs(ns and vim.api.nvim_list_bufs() or {}) do
    if vim.api.nvim_buf_is_loaded(buf) and #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) > 0 then return true end
  end
  return false
end
]==]

local function begin(text, options, with_straps, with_classifier)
  H.begin({ ["a.org"] = text }, options)
  child.lua(PREPARE, H.folder, with_straps and straps or nil, with_classifier and classifier or nil)
  H.edit("a.org")
end

local function wait(code, time)
  local found = child.lua(("local got vim.wait(%d, function() got = (function() %s end)() return got end, 5) return got"):format(time or 8000, code))
  return found
end

local function act(name, line)
  if line then child.at(line, 0) end
  child.lua([[require("straps-org.actions").run(...)]], name)
end

local function answer(key)
  for _ = 1, 60 do
    child.keys(key)
    child.lua("vim.wait(25)")
    if not child.lua("return question()") then return end
  end
  error("the question stays: " .. child.lua("return question()"))
end

local function finished()
  wait("return not is_running()")
  child.lua("vim.wait(15)")
end

local function run(line, name)
  child.notices()
  act(name or "run_block", line)
  local shown = wait("return question()", 600)
  if not shown then return nil end
  answer("y")
  finished()
  return shown
end

test("the message at the end of a run waits, and a refusal comes at once", function()
  begin("#+begin_src sh :results silent\necho told\n#+end_src")
  T.eq({ "show", 1 }, child.kind("ran. told", function() run(1) end))
  T.eq({ "answer", 1 }, child.kind("no block of this file runs", function() act("run_stop", 1) end))
end)

test("the message about a run that you stop waits, and a refusal to start a second one comes at once", function()
  begin("#+begin_src sh\nsleep 20\n#+end_src")
  act("run_block", 1)
  wait("return question()")
  answer("y")
  wait("return is_running()")
  T.eq({ "answer", 1 }, child.kind("a block of this file runs already", function() act("run_block", 1) end))
  T.eq({ "show", 1 }, child.kind("stopped. Its output is dropped", function()
    act("run_stop", 1)
    finished()
  end))
end)

local function text()
  return child.lua([[return table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr("a.org"), 0, -1, false), "\n")]])
end

local function block(head, body) return ("#+begin_src %s\n%s\n#+end_src\n"):format(head, body) end

local function after(head, body, times, more)
  begin((more or "") .. block(head, body))
  local line = select(2, (more or ""):gsub("\n", "")) + 1
  for _ = 1, times or 1 do run(line) end
  return (text():gsub("^.-#%+end_src\n", "", 1))
end

local function made(name) return vim.uv.fs_stat(H.folder .. "/" .. name) ~= nil end

local function has(whole, part) if not (whole or ""):find(part, 1, true) then error(("%s\n--- is not in ---\n%s"):format(part, whole or "nothing"), 2) end end
local function lacks(whole, part) if (whole or ""):find(part, 1, true) then error(("%s\n--- is in ---\n%s"):format(part, whole), 2) end end
local function said() return table.concat(child.notices(), " ") end

local function asked(line)
  child.notices()
  act("run_block", line)
  return wait("return question()", 900)
end

local function press_until(key, code)
  for _ = 1, 60 do
    child.keys(key)
    child.lua("vim.wait(25)")
    if child.lua(code) then return end
  end
  error("nothing happened after " .. key)
end

for _, with_straps in ipairs({ false, true }) do
  local function rule(name, body) test((with_straps and "with Straps: " or "alone: ") .. name, body) end
  local function start(source_text, options) begin(source_text, options, with_straps) end

  rule("nothing runs before the answer, and only y runs it", function()
    for _, way in ipairs({ "n", "q", "<Esc>", "close", "leave" }) do
      start(block("sh", "echo ran > ran"))
      act("run_block", 2)
      T.eq(true, wait("return question()") ~= nil)
      child.lua("vim.wait(80)")
      T.eq(false, made("ran"))
      if way == "close" then
        child.lua("vim.api.nvim_win_close(window(), true)")
      elseif way == "leave" then
        child.lua("vim.cmd('wincmd p')")
      else
        child.keys(way)
      end
      child.lua("vim.wait(150)")
      T.eq(false, made("ran"))
      T.eq(false, child.lua("return question()"))
      T.eq({}, vim.fn.glob(H.folder .. "/tmp/*", true, true))
    end
    run(2)
    T.eq(true, made("ran"))
  end)

  rule("the question holds every line that bash gets", function()
    child.lua([[_G.commands = {}]])
    start("#+name: t\n| a |\n\n" .. block('sh :var x=t y="q" :noweb yes :prologue "echo first" :epilogue "echo last" :cmdline one :stdin t :foo 1',
      "<<part>>\necho \"$x$y\"") .. "\n#+name: part\n" .. block("sh", "echo inner"))
    child.lua([[
      _G.real_spawn = _G.real_spawn or vim.uv.spawn
      if not _G.registry then
        vim.uv.spawn = function(path, options, ...)
          if options.args[1] == "-lc" then table.insert(commands, options.args[2]) end
          return _G.real_spawn(path, options, ...)
        end
      else
        local pipeline = require("straps.pipeline")
        _G.real_observe = _G.real_observe or pipeline.observe_command
        pipeline.observe_command = function(input, ...) table.insert(commands, input.command) return _G.real_observe(input, ...) end
      end
    ]])
    local shown = run(5)
    local commands = child.lua([[
      vim.uv.spawn = _G.real_spawn
      if _G.registry then require("straps.pipeline").observe_command = _G.real_observe end
      return commands
    ]])
    T.eq(1, #commands)
    local lines = vim.split(shown, "\n", { plain = true })
    local tail = vim.list_slice(lines, #lines - #vim.split(commands[1], "\n", { plain = true }) + 1)
    T.eq(commands[1], table.concat(vim.tbl_map(function(line) return line:sub(2) end, tail), "\n"))
    for _, part in ipairs({ "login profile", "After 600 s", "Program", "/sh", H.folder, ":foo", "echo inner", "echo first", "echo last" }) do
      T.eq(true, shown:find(part, 1, true) ~= nil or part)
    end
    T.eq(true, text():find(": first\n: inner\n: aq\n: last", 1, true) ~= nil)
  end)

  rule("a block that changed behind the question is asked again", function()
    start(block("sh", "echo one > ran"))
    act("run_block", 2)
    wait("return question()")
    child.lua([[vim.api.nvim_buf_set_lines(vim.fn.bufnr("a.org"), 1, 2, false, { "echo two > ran" })]])
    child.lua("vim.wait(60)")
    for _ = 1, 20 do
      child.keys("y")
      child.lua("vim.wait(25)")
      if #child.lua("return notices") > 0 then break end
    end
    T.eq(false, made("ran"))
    T.eq(true, wait("return question() and question():find('echo two', 1, true)") ~= nil)
    answer("n")
    child.lua("vim.wait(80)")
    T.eq(false, made("ran"))
  end)

  rule("a block that a run changes is asked again in a row of blocks", function()
    start("#+name: one\n" .. block("sh", "echo 1") .. "\n#+name: two\n" .. block("sh :var x=one", "echo \"got $x\"") .. "\n#+name: three\n"
      .. block("sh", "echo 3"))
    act("run_all", 1)
    local shown = wait("return question()")
    T.eq(true, shown:find("asks again at its turn: two (line 7), it needs the result of one", 1, true) ~= nil)
    T.eq(true, shown:find("Files that an earlier block changes are not shown here", 1, true) ~= nil)
    for _ = 1, 40 do
      child.keys("y")
      child.lua("vim.wait(25)")
      if (child.lua("return question()") or ""):find("got", 1, true) then break end
    end
    T.eq(true, child.lua("return question()"):find("x='1'", 1, true) ~= nil)
    T.eq(nil, text():find("RESULTS: two", 1, true))
    answer("y")
    wait("return vim.fn.search('RESULTS: three', 'nw') > 0")
    finished()
    T.eq(true, text():find("#+RESULTS: two\n: got 1\n", 1, true) ~= nil)
    act("run_all", 1)
    shown = wait("return question()")
    T.eq(nil, shown:find("asks again", 1, true))
    answer("y")
    wait("return not is_running()")
    T.eq(false, child.lua("vim.wait(200) return question()"))
  end)

  rule("stop, a failure and quitting leave no process and no folder", function()
    start(block("sh", "echo $$ > pid; (sleep 30; echo late > late) & echo $! > pid2; sleep 30"))
    act("run_block", 2)
    wait("return question()")
    answer("y")
    wait("return vim.uv.fs_stat(folder .. '/pid2') ~= nil")
    child.lua("vim.wait(30)")
    act("run_stop", 2)
    finished()
    for _, name in ipairs({ "pid", "pid2" }) do
      local pid = tonumber(vim.fn.readfile(H.folder .. "/" .. name)[1])
      T.eq(true, vim.wait(1000, function() return vim.uv.kill(pid, 0) ~= 0 end, 10))
    end
    T.eq({}, vim.fn.glob(H.folder .. "/tmp/*", true, true))
    T.eq(nil, text():find("RESULTS", 1, true))
    T.eq(true, table.concat(child.notices(), " "):find("stopped", 1, true) ~= nil)
  end)

  rule("a block that takes too long is ended", function()
    start(block("sh", "echo $$ > pid; echo part; sleep 20"), "{ source = { timeout = 1 } }")
    run(2)
    T.eq(nil, text():find("RESULTS", 1, true))
    local pid = tonumber(vim.fn.readfile(H.folder .. "/pid")[1])
    T.eq(true, vim.wait(4000, function() return vim.uv.kill(pid, 0) ~= 0 end, 10))
  end)

  rule("a run ends although another process holds its output", function()
    for _, way in ipairs({ "stop", "time", "size" }) do
      start(block("sh", "setsid sh -c 'echo $$ > pid; exec sleep 25' &\nwhile ! [ -s pid ]; do sleep 0.01; done; "
        .. (way == "size" and "head -c 17000000 /dev/zero; " or "") .. "echo > begun; sleep 25"),
        way == "time" and "{ source = { timeout = 1 } }" or nil)
      asked(2)
      answer("y")
      wait("return vim.fn.getfsize(folder .. '/pid') > 0")
      if way == "stop" then
        wait("return vim.uv.fs_stat(folder .. '/begun') ~= nil")
        act("run_stop")
      end
      local from = vim.uv.hrtime()
      wait("return not is_running()", 20000)
      local seconds = (vim.uv.hrtime() - from) / 1e9
      vim.uv.kill(tonumber(vim.fn.readfile(H.folder .. "/pid")[1]), "sigkill")
      local longest = with_straps and way == "time" and 7 or not with_straps and way == "stop" and 1 or 4
      if seconds > longest then error(("%s took %.1f s"):format(way, seconds)) end
      has(said(), ({ stop = "stopped", time = with_straps and "exceeded its timeout" or "longer than 1 s",
        size = with_straps and "output exceeded" or "larger than 16 MiB" })[way])
      T.eq({}, vim.fn.glob(H.folder .. "/tmp/*", true, true))
      child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { '#+begin_src sh', 'echo again', '#+end_src' })")
      run(2)
      has(text(), ": again")
    end
  end)

  rule("too much output is dropped", function()
    start(block("sh", "head -c 17000000 /dev/zero | tr '\\0' 'a'"))
    run(2)
    T.eq(nil, text():find("RESULTS", 1, true))
    T.eq(true, #table.concat(child.notices(), " ") > 0)
  end)
end

test("nothing else runs a block or loads its module", function()
  begin("* TODO A\n" .. block("sh :tangle out.sh :results output", "echo ran > ran") .. "\n#+call: x()\nsrc_sh{echo ran > ran}\n")
  child.lua([[
    for _, name in ipairs({ "run", "run_code", "run_result" }) do
      package.loaded["straps-org." .. name] = nil
      package.preload["straps-org." .. name] = function() error("RUN LOADED " .. name) end
    end
    vim.fn.confirm = function() return 1 end
  ]])
  child.screen()
  for _, code in ipairs({
    [[require("straps-org.draw").refresh(0)]], [[require("straps-org.actions").run("tangle")]],
    [[require("straps-org.actions").run("next_state")]], [[vim.cmd("silent write")]], [[require("straps-org.index").refresh()]],
    [[vim.fn.cursor(2, 14) require("straps-org.complete").omnifunc(0, "")]], [[require("straps-org.actions").run("open")]],
    [[require("straps-org.complete").edits(0, 1, 5)]], [[require("straps-org.agenda").agenda()]], [[vim.cmd("only! | edit " .. folder .. "/a.org")]],
    [[for _, format in ipairs({ "html", "latex", "md", "txt", "text" }) do
      pcall(require("straps-org.export").text, vim.api.nvim_buf_get_lines(0, 0, -1, false), folder .. "/a.org", format) end]],
  }) do
    child.lua("local ok, problem = pcall(function() " .. code .. " end) if not ok then table.insert(notices, tostring(problem)) end vim.wait(30)")
    child.keys("<Esc>")
  end
  T.eq("", table.concat(child.notices(), " "):match("RUN LOADED.*") or "")
  T.eq(false, made("ran"))
  T.eq(true, made("out.sh"))
  T.eq(1, child.lua([[return #vim.tbl_filter(function(line) return line:find("RUN LOADED run", 1, true) end, vim.tbl_map(function(name)
    local _, problem = pcall(require, "straps-org." .. name) return tostring(problem) end, { "run" }))]]))
  child.lua([[for _, name in ipairs({ "run", "run_code", "run_result" }) do
    package.preload["straps-org." .. name], package.loaded["straps-org." .. name] = nil, nil end]])
end)

test("no tool of an agent and no function of the public API runs a block, and only a plan runs checks", function()
  local root = vim.fs.dirname(here) .. "/lua/straps-org/"
  for name, kind in vim.fs.dir(root) do
    local body = kind == "file" and table.concat(vim.fn.readfile(root .. name), "\n") or ""
    if name == "tutorial_text.lua" then body = body:gsub("~{run_block}~", "") end
    local names_run = false
    body = body:gsub('key%("run_%a+"%)', "")
    for _, word in ipairs({ 'straps-org.run"', "run_block", '"run_all"', "M.run_all" }) do names_run = names_run or body:find(word, 1, true) ~= nil end
    if names_run ~= (name == "source.lua" or name == "run.lua" or name == "check.lua") then error(name) end
    local names_check = body:find('straps-org.check"', 1, true) ~= nil
    if names_check ~= (name == "plan.lua" or name == "plan_question.lua") then error(name) end
  end
end)

test("a run is refused while a tool of an agent is at work", function()
  begin(block("sh", "echo ran > ran"), nil, true)
  child.lua([[
    registry.define({ name = "tool.press", kind = "tool", capability = "read",
      source = "return function() require('straps-org.actions').run('run_block') return 'ok' end" }, { scope = "global" })
    vim.fn.cursor(2, 1)
    local buf = vim.api.nvim_get_current_buf()
    registry.grant(buf, "cap:read")
    local allowed, why, press = registry.gate_tool("press", {}, { bufnr = buf })
    if allowed then press({ bufnr = buf }) else table.insert(notices, why) end
    registry.clear_grants(buf)
    vim.wait(100)
  ]])
  T.eq(false, child.lua("return question()"))
  T.eq(true, table.concat(child.notices(), " "):find("a tool of an agent runs now", 1, true) ~= nil)
end)

test("the grant lasts for one call, and guards and the user's own question still count", function()
  begin(block("sh", "echo one"), nil, true)
  child.lua([[
    function _G.grants() return vim.tbl_count(registry.granted(vim.fn.bufnr("a.org"))) end
  ]])
  run(2)
  T.eq(true, text():find(": one", 1, true) ~= nil)
  T.eq(0, child.lua("return grants()"))
  child.lua("_G.mode = 'change'")
  run(2)
  T.eq(true, text():find(": [hidden]", 1, true) ~= nil)
  child.lua("_G.mode = 'veto'")
  local before = text()
  run(2)
  T.eq(before, text())
  T.eq(true, table.concat(child.notices(), " "):find("blocked", 1, true) ~= nil)
  T.eq(0, child.lua("return grants()"))
  child.lua([[_G.mode = "" registry.grant(vim.fn.bufnr("a.org"), "cap:exec")]])
  run(2)
  T.eq(before, text())
  T.eq(true, table.concat(child.notices(), " "):find("holds permissions already", 1, true) ~= nil)
  child.lua([[registry.clear_grants(vim.fn.bufnr("a.org"))]])
  child.lua([[vim.api.nvim_buf_set_lines(0, 1, 2, false, { "sleep 0.4; exit 3" })]])
  act("run_block", 2)
  wait("return question()")
  answer("y")
  T.eq({ true, vim.NIL, 0 }, child.lua("vim.wait(100) return { is_running(), registry.active_scope() or vim.NIL, grants() }"))
  finished()
  T.eq(0, child.lua("return grants()"))
  child.lua([[
    registry.define({ name = "hook.confirm", kind = "hook", source = "return function() return false, 'the policy says no' end" }, { scope = vim.fn.bufnr("a.org") })
  ]])
  child.lua([[vim.api.nvim_buf_set_lines(0, 1, 2, false, { "echo ran > ran" })]])
  run(2)
  T.eq(false, made("ran"))
  T.eq(0, child.lua("return grants()"))
end)

local function guard_test(name, body, steps, with_classifier)
  test(name, function()
    begin(block("sh", body), nil, true, with_classifier)
    child.lua([[
      _G.review, _G.pipeline = require("straps.permission_review"), require("straps.pipeline")
      function _G.grants() return vim.tbl_count(registry.granted(vim.fn.bufnr("a.org"))) end
      _G.most, _G.seen_grants, _G.watch, _G.whole, _G.reports = 0, {}, vim.uv.new_timer(), pipeline.observe_command, pipeline.observe_command_on_confirm
      _G.stray = nil
      _G.watch:start(0, 5, vim.schedule_wrap(function()
        _G.most, _G.stray = math.max(_G.most, #review.entries()), _G.stray or registry.active_scope()
      end))
    ]])
    local ok, problem = xpcall(function()
      T.eq(0, child.lua("return #review.entries()"))
      steps()
    end, debug.traceback)
    child.lua([[
      _G.mode, pipeline.observe_command, pipeline.observe_command_on_confirm = "", _G.whole, _G.reports
      _G.watch:stop()
      _G.watch:close()
      for _, each in ipairs(review.requests()) do pcall(review.answer, each.id, "no") end
    ]])
    if not ok then
      pcall(act, "run_stop", 2)
      error(problem, 0)
    end
  end)
end

local function begin_run(mode)
  child.lua("_G.mode = ...", mode)
  act("run_block", 2)
  wait("return question()")
  answer("y")
end

local function yes() return child.lua("local request = review.requests()[1] return { review.answer(request.id, 'yes', request.text) }") end

guard_test("a block holds the permission for bash only while Straps asks, also after a guard waited twice", "sleep 0.3; echo one", function()
  begin_run("twice")
  T.eq(0, child.lua("vim.wait(50) return grants()"))
  T.eq(0, child.lua("vim.wait(100) return grants()"))
  finished()
  T.eq({ 0, 0, 0 }, child.lua("return { _G.most, #review.entries(), grants() }"))
  T.eq(true, text():find(": one", 1, true) ~= nil)
  T.eq({ before = 0, waited = 0, tool = 0, limit = 0, after = 0 }, child.lua("return _G.seen_grants"))
  T.eq(vim.NIL, child.lua("return _G.stray or registry.active_scope() or vim.NIL"))
end)

guard_test("a yes to the request of a guard runs the block, and a no refuses it", "echo one", function()
  begin_run("ask")
  T.eq(true, wait("return #review.entries() == 1", 2000))
  T.eq(0, child.lua("return grants()"))
  T.eq({ true }, yes())
  finished()
  T.eq(true, text():find(": one", 1, true) ~= nil)
  T.eq({ 1, 0, 0 }, child.lua("return { _G.most, #review.entries(), grants() }"))
  local before = text()
  child.notices()
  begin_run("ask")
  T.eq(true, wait("return #review.entries() == 1", 2000))
  T.eq({ true }, child.lua("return { review.answer(review.requests()[1].id, 'no') }"))
  finished()
  T.eq(before, text())
  T.eq(true, table.concat(child.notices(), " "):find("blocked", 1, true) ~= nil)
  T.eq({ 0, 0 }, child.lua("return { #review.entries(), grants() }"))
end)

guard_test("after a guard waited, the confirmation hook of the file still decides, and the permission lasts only while that hook runs", "echo ran >> ran", function()
  child.lua([[
    _G.confirm_mode, _G.in_confirm, _G.in_wait = "refuse", nil, nil
    registry.define({ name = "hook.confirm", kind = "hook", source = [=[return function(name, input, given)
      _G.in_confirm = vim.tbl_count(registry.granted(vim.fn.bufnr("a.org")))
      if _G.confirm_mode == "raise" then error("the policy broke", 0) end
      if _G.confirm_mode == "refuse" then return false, "the policy says no" end
      vim.defer_fn(function() _G.in_wait = vim.tbl_count(registry.granted(vim.fn.bufnr("a.org"))) end, 50)
      given.await(function(resolve) vim.defer_fn(function() resolve() end, 150) end)
      local function parts(...) return { select("#", ...), (select(2, ...)), (select(3, ...)) } end
      _G.three = parts(given.await(function(resolve) resolve(nil, "second", 3, nil) end))
      return true
    end]=] }, { scope = vim.fn.bufnr("a.org") })
  ]])
  child.notices()
  begin_run("wait")
  finished()
  T.eq(true, table.concat(child.notices(), " "):find("the policy says no", 1, true) ~= nil)
  T.eq({ 1, 0, 0, false }, { child.lua("return _G.in_confirm"), child.lua("return _G.most"), child.lua("return grants()"), made("ran") })
  child.lua("_G.confirm_mode = 'raise'")
  begin_run("")
  finished()
  T.eq(true, table.concat(child.notices(), " "):find("the policy broke", 1, true) ~= nil)
  T.eq({ 0, false }, { child.lua("return grants()"), made("ran") })
  child.lua("_G.confirm_mode = 'wait'")
  begin_run("")
  finished()
  T.eq({ 1, 0, 0, true }, { child.lua("return _G.in_confirm"), child.lua("return _G.in_wait"), child.lua("return grants()"), made("ran") })
  T.eq({ 4, "second", 3 }, child.lua("return _G.three"))
end)

guard_test("with a Straps that reports no confirmation, a block asks once more only after a guard waited", "echo ran >> ran; echo one", function()
  child.lua("pipeline.observe_command_on_confirm, pipeline.observe_command = nil, function(input, given) return _G.whole(input, given) end")
  begin_run("")
  finished()
  T.eq({ 0, 0 }, child.lua("return { _G.most, grants() }"))
  T.eq(true, text():find(": one", 1, true) ~= nil)
  begin_run("wait")
  T.eq(true, wait("return #review.entries() == 1", 2000))
  T.eq(0, child.lua("return grants()"))
  T.eq({ true }, yes())
  finished()
  T.eq({ 0, 0 }, child.lua("return { #review.entries(), grants() }"))
  T.eq({ "ran", "ran" }, vim.fn.readfile(H.folder .. "/ran"))
  begin_run("veto")
  finished()
  T.eq(0, child.lua("return grants()"))
  T.eq({ "ran", "ran" }, vim.fn.readfile(H.folder .. "/ran"))
end)

guard_test("a caller between the block and Straps that drops the confirmation report brings a question and no permission", "echo one", function()
  child.lua("pipeline.observe_command = function(input, given) return _G.whole(input, given) end")
  begin_run("")
  T.eq(true, wait("return #review.entries() == 1", 2000))
  T.eq({ true }, yes())
  finished()
  T.eq(true, text():find(": one", 1, true) ~= nil)
  T.eq({ before = 0, tool = 0, limit = 0, after = 0 }, child.lua("return _G.seen_grants"))
  T.eq({ 0, 0 }, child.lua("return { #review.entries(), grants() }"))
end)

guard_test("a stop while a guard waits leaves no request and no grant, and Straps does not reach the hooks before the tool", "echo ran > ran", function()
  begin_run("longwait")
  child.lua("vim.wait(100)")
  act("run_stop", 2)
  T.eq(true, wait("return _G.seen_grants.waited ~= nil", 4000))
  child.lua("vim.wait(300)")
  T.eq({ 0, 0, 0 }, child.lua("return { _G.most, #review.entries(), grants() }"))
  T.eq({ before = 0, waited = 0 }, child.lua("return _G.seen_grants"))
  T.eq(false, made("ran"))
end)

guard_test("unloading the Org file while a guard that asks nothing waits ends the run without a question", "echo ran > ran", function()
  begin_run("longwait")
  child.lua("vim.wait(100) vim.cmd('bdelete! ' .. vim.fn.bufnr('a.org'))")
  child.lua("vim.wait(2500)")
  T.eq(false, made("ran"))
  T.eq({ 0, 0 }, child.lua("return { _G.most, #review.entries() }"))
  T.eq(true, table.concat(child.notices(), " "):find("bash: its buffer was closed, so nothing was run", 1, true) ~= nil)
end)

guard_test("closing the Org file while a guard that asks nothing waits ends the run without a question", "echo ran > ran", function()
  begin_run("longwait")
  local buf = child.lua("vim.wait(100) return vim.fn.bufnr('a.org')")
  child.lua("vim.cmd('bwipeout! ' .. ...)", buf)
  child.lua("vim.wait(2500)")
  T.eq(false, child.lua("return (select(2, registry.scope_parent(...)))", buf))
  T.eq(false, made("ran"))
  T.eq({ 0, 0 }, child.lua("return { _G.most, #review.entries() }"))
  local told = table.concat(child.notices(), " ")
  T.eq({ true, false, false }, { told:find("bash: its buffer was closed, so nothing was run", 1, true) ~= nil, told:find("traceback", 1, true) ~= nil, told:find(".lua:", 1, true) ~= nil })
end)

test("results are written below the block and replaced", function()
  begin("  - item\n    #+begin_src sh\n    echo a\n    #+end_src\n  text\n")
  run(3)
  T.eq("  - item\n    #+begin_src sh\n    echo a\n    #+end_src\n\n    #+RESULTS:\n    : a\n\n  text\n", text())
  child.lua([[vim.api.nvim_buf_set_lines(0, 2, 3, false, { "    seq 12; echo '* x'" })]])
  run(3)
  local long = text()
  T.eq(true, long:find("    #+RESULTS:\n    #+begin_example\n    1\n", 1, true) ~= nil)
  T.eq(true, long:find("    12\n    ,* x\n    #+end_example\n\n  text\n", 1, true) ~= nil)
  run(3)
  T.eq(long, text())
  act("run_remove", 3)
  T.eq("  - item\n    #+begin_src sh\n    seq 12; echo '* x'\n    #+end_src\n\n  text\n", text())
end)

test("nine lines are short, ten are a block", function()
  T.eq(nil, after("sh", "seq 9"):find("begin_example", 1, true))
  T.eq(true, after("sh", "seq 10"):find("begin_example", 1, true) ~= nil)
end)

test("one undo takes a result away", function()
  begin(block("sh", "echo a"))
  local before = text()
  run(2)
  T.eq(true, before ~= text())
  child.keys("u")
  T.eq(before, text())
end)

for _, case in ipairs({
  { "output", "sh", "echo a; echo; echo b", "\n#+RESULTS:\n: a\n:\n: b\n" },
  { "nothing printed", "sh", "true", "\n#+RESULTS:\n" },
  { "raw text", "sh :results raw", "echo '*b*'", "\n#+RESULTS:\n:results:\n*b*\n:end:\n" },
  { "a drawer", "sh :results drawer", "echo x", "\n#+RESULTS:\n:results:\nx\n:end:\n" },
  { "code", "sh :results code", "echo x", "\n#+RESULTS:\n:results:\n#+begin_src sh\nx\n#+end_src\n:end:\n" },
  { "org", "sh :results org", "echo '* x'", "\n#+RESULTS:\n:results:\n#+begin_src org\n,* x\n#+end_src\n:end:\n" },
  { "html", "sh :results html", "echo '<b>'", "\n#+RESULTS:\n#+begin_export html\n<b>\n#+end_export\n" },
  { "wrap", "sh :wrap quote", "echo x", "\n#+RESULTS:\n#+begin_quote\nx\n#+end_quote\n" },
  { "a list", "sh :results list", "echo x; echo y", "\n#+RESULTS:\n- x\n- y\n" },
  { "a table", "sh :results table", "echo 'a b'; echo 'c|d e'", "\n#+RESULTS:\n| a         | b |\n| c\\vert{}d | e |\n" },
  { "value of a shell with one line", "sh :results value", "echo 'a b'", "\n#+RESULTS:\n: a b\n" },
  { "value of a shell with rows", "sh :results value", "echo 'a b'; echo 'c d'", "\n#+RESULTS:\n| a | b |\n| c | d |\n" },
  { "the last of two words of a group", "sh :results output value", "echo 'a b'; echo 'c d'", "\n#+RESULTS:\n| a | b |\n| c | d |\n" },
  { "a list of numbers", "js :results value", "return [1, 2.5, 1e21, null]", "\n#+RESULTS:\n| 1 | 2.5 | 1e+21 |   |\n" },
  { "rows and a rule", "js :results value", "return [['h'], null, [1]]", "\n#+RESULTS:\n| h |\n|---|\n| 1 |\n" },
  { "no value", "js :results value", "console.log('x')", "\n#+RESULTS:\n" },
  { "a promise", "js :results value", "return Promise.resolve('p')", "\n#+RESULTS:\n: p\n" },
  { "an object", "js :results value", "return { a: 1 }", "\n#+RESULTS:\n: { a: 1 }\n" },
  { "a quoted value", "js :results value", "return '1'", "\n#+RESULTS:\n: 1\n" },
  { "a list as text", "js :results value verbatim", "return [[1, 2], [3]]", "\n#+RESULTS:\n: 1\t2\n: 3\n" },
  { "a Perl list", "perl :results value", "(1, 'x')", "\n#+RESULTS:\n| 1 | x |\n" },
  { "colour and control characters", "sh", [[printf '\033[31mred\033[0m\001\377\303\251\r\n']], "\n#+RESULTS:\n: red��é\n" },
}) do
  test("result: " .. case[1], function() T.eq(case[4], after(case[2], case[3], 2)) end)
end

for _, case in ipairs({ { "a heading", "sh :results raw", "echo '* H'" }, { "the end of the drawer", "sh :results raw", "echo ':end:'; echo x" },
  { "a setting", "sh :results raw", "echo '#+TODO: A | B'" }, { "the end of a quote", "sh :wrap quote", "echo '#+end_quote'; echo x" },
  { "a list with a heading", "sh :results list", "printf 'a\\n\\n\\n\\nb\\n'" }, { "a heading", "sh :results raw :wrap note", "echo '* H'" } }) do
  test("a result cannot change the file: " .. case[1], function()
    begin("* A\n" .. block(case[2], case[3]) .. "after\n* B\n")
    run(3)
    T.eq({ 2, "after" }, child.lua([[
      local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      local settings = require("straps-org.config").for_lines(lines)
      local outline = require("straps-org.parse").outline(lines, settings)
      local nodes = require("straps-org.run_code").nodes(outline, outline.headings[1])
      return { #outline.headings, lines[nodes[#nodes].row + 1] }
    ]]))
    local first = text()
    run(3)
    T.eq(first, text())
  end)
end

test("text that a user wrote stays", function()
  for _, own in ipairs({ "my words\n", "#+begin_quote\nq\n#+end_quote\n", "#+begin_src sh\nx\n#+end_src\n", ":logbook:\nx\n:end:\n" }) do
    begin(block("sh", "echo a") .. "\n#+RESULTS:\n" .. own)
    run(2)
    T.eq(block("sh", "echo a") .. "\n#+RESULTS:\n: a\n\n" .. own, text())
  end
end)

test("captions, names and hashes at a result", function()
  begin("#+name: n\n" .. block("sh", "echo a") .. "\ntext\n\n#+caption: C\n#+RESULTS[abc]: n\n#+attr_html: :width 1\n: old\n\n#+begin_example\n#+RESULTS: n\n#+end_example\n")
  run(3)
  T.eq("\ntext\n\n#+caption: C\n#+RESULTS: n\n#+attr_html: :width 1\n: a\n\n#+begin_example\n#+RESULTS: n\n#+end_example\n",
    (text():gsub("^.-#%+end_src\n", "", 1)))
end)

test("append, prepend, silent and none", function()
  T.eq("\n#+RESULTS:\n: a\n: a\n", after("sh :results append", "echo a", 2))
  T.eq("\n#+RESULTS:\n- a\n- a\n", after("sh :results list append", "echo a", 2))
  T.eq("\n#+RESULTS:\n:results:\na\na\n:end:\n", after("sh :results drawer append", "echo a", 2))
  T.eq("\n#+RESULTS:\n| a | b |\n| a | b |\n", after("sh :results table append", "echo a b", 2))
  begin(block("sh :results prepend", "echo new") .. "\n#+RESULTS:\n: old\n")
  run(2)
  T.eq(block("sh :results prepend", "echo new") .. "\n#+RESULTS:\n: new\n: old\n", text())
  begin(block("sh :results table append", "echo a b > ran") .. "\n#+RESULTS:\n: old\n")
  T.eq(nil, run(2))
  T.eq(false, made("ran"))
  T.eq("", after("sh :results silent", "echo a"))
  T.eq(true, table.concat(child.notices(), " "):find("ran. a", 1, true) ~= nil)
  T.eq("", after("sh :results none", "echo a"))
end)

test("a failure keeps the earlier result and shows the messages", function()
  begin(block("sh", "echo out; echo bad >&2; exit 3") .. "\n#+RESULTS:\n: old\n")
  local before = text()
  run(2)
  T.eq(before, text())
  local shown = child.lua("return output()")
  T.eq(true, shown:find("exit code 3", 1, true) ~= nil and shown:find("bad", 1, true) ~= nil and shown:find("out", 1, true) ~= nil)
  begin(block("sh", "echo out; echo bad >&2"))
  run(2)
  T.eq(true, text():find(": out", 1, true) ~= nil)
  T.eq(true, table.concat(child.notices(), " "):find("bad", 1, true) ~= nil)
  act("run_output", 2)
  T.eq(true, child.lua("return output()"):find("bad", 1, true) ~= nil)
end)

test("a login profile that prints does not reach the result, and one that ends early is reported", function()
  begin(block("sh", "echo a"))
  child.lua([[vim.fn.writefile({ "echo profile; echo noise >&2" }, folder .. "/home/.bash_profile")]])
  run(2)
  T.eq(true, text():find("RESULTS:\n: a\n", 1, true) ~= nil)
  T.eq({}, child.notices())
  child.lua([[vim.fn.writefile({ "echo bye" }, folder .. "/home/.bash_logout")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "#+begin_src js", "console.log(1)", "#+end_src" })]])
  run(2)
  T.eq(block("js", "console.log(1)"):sub(1, -2) .. "\n\n#+RESULTS:\n: 1", (text():gsub("\n*$", "")))
  child.lua([[vim.fn.writefile({ "echo early; exit 0" }, folder .. "/home/.bash_profile")]])
  local before = text()
  run(2)
  T.eq(before, text())
  T.eq(true, child.lua("return output()"):find("login profile ended", 1, true) ~= nil)
end)

local TABLE = "#+name: t\n| h | k |\n|---+---|\n| a'\"\\$x | 007 |\n| b | 4 |\n\n"

for _, case in ipairs({
  { "sh", 'printf "%s" "$x"', ": a'\"\\$x\t007\n: b\t4\n" },
  { "bash", [[echo "${x[b]}"; echo "${x["a'\"\\\$x"]}"]], ": 4\n: 007\n" },
  { "fish", "echo $x", ": a'\"\\$x\t007\n: b\t4\n" },
  { "js", "console.log(JSON.stringify(x))", ': [["a\'\\"\\\\$x","007"],["b",4]]\n' },
  { "perl", 'print join("|", map { @$_ } @$x)', ": a'\"\\$x|007|b|4\n" },
  { "python", "print(x)", ': [[\'a\\\'"\\\\$x\', \'007\'], [\'b\', 4]]\n' },
}) do
  if case[1] ~= "python" or has_python then
    test("a table as a variable of " .. case[1], function()
      T.eq("\n#+RESULTS:\n" .. case[3], after(case[1] .. " :var x=t", case[2], 1, TABLE))
    end)
  end
end

test("variables: numbers, text, places in a table, lists, results and headers", function()
  local function got(var, more, language)
    local out = after((language or "js") .. " :var " .. var, "console.log(JSON.stringify(x))", 1, more or TABLE)
    return out:match(": ([^\n]*)")
  end
  T.eq("1.5", got("x=1.5"))
  T.eq('"a b=c"', got('x="a b=c"'))
  T.eq("2", got("x=1 :var x=2"))
  T.eq("3", got("y=1 x=3"))
  T.eq('["h","k"]', got("x=t[0]"))
  T.eq('4', got("x=t[3,1]"))
  T.eq('4', got("x=t[-1,-1]"))
  T.eq('["007",4]', got("x=t[2:3,1]"))
  T.eq('[["h","k"],["a\'\\"\\\\$x","007"],["b",4]]', got("x=t :colnames no"))
  T.eq('[["h","k"],null,["a\'\\"\\\\$x","007"],["b",4]]', got("x=t :colnames no :hlines yes"))
  T.eq('["one",2]', got("x=l", "#+name: l\n- one\n- 2\n\n"))
  T.eq('"a\\nb\\n"', got("x=e", "#+name: e\n#+begin_example\na\nb\n#+end_example\n\n"))
  T.eq('7', got("x=s", "#+name: s\n" .. block("sh", "echo 9") .. "\n#+RESULTS: s\n: 7\n\n"):gsub("^9$", "") ~= "" and "7")
end)

for _, case in ipairs({
  { "sh :var x=(shell-command \"touch ran\")", "Emacs Lisp" }, { "sh :var x=s()", "is not run" }, { "sh :var x=none", "nothing here has the name none" },
  { "sh :session a", "sessions are not supported" }, { "sh :cache yes", ":cache is not supported" }, { "sh :post x()", ":post is not supported" },
  { "sh :eval no", "stops this block" }, { "sh :eval never", "stops this block" }, { "sh :eval maybe", "stops this block" },
  { "sh :dir /ssh:host:/x", "another computer" }, { "sh :dir missing", "does not exist" }, { "python :python touch", "cannot choose the program" },
  { "sh :cmd touch", "cannot choose the program" }, { "emacs-lisp", "Emacs Lisp" }, { "nonsense", "no program is known" },
  { "awk :var x=1", ":var is not known" }, { "ruby", "ruby is not installed" }, { "sh :file missing/x", "does not exist" },
  { "sh :file a.org", "is the Org file itself" }, { "sh :var 1x=2", "is not a name" }, { "sh :noweb yes", "Emacs" , "<<s()>>" },
  { "sh :cmdline 'a", "open quote" }, { "sh :dir (concat \"a\")", "Emacs Lisp" }, { "sh :var x=1:2", "has the name" },
}) do
  test("refused before the question: " .. case[1], function()
    if case[2] == "ruby is not installed" and vim.fn.executable("ruby") == 1 then return end
    begin(block(case[1], case[3] or "echo ran > ran"))
    local shown = run(2)
    T.eq(nil, shown)
    local said = table.concat(child.notices(), " ")
    local wanted = case[3] and "is not run" or case[2]
    if not said:find(wanted, 1, true) then error(wanted .. " is not in " .. said) end
    T.eq(false, made("ran"))
  end)
end

test("a block without a file, in a rested heading and inside a result", function()
  begin("")
  child.lua([[vim.cmd("enew") vim.bo.filetype = "org" vim.api.nvim_buf_set_lines(0, 0, -1, false, { "#+begin_src sh", "echo ran > ran", "#+end_src" })]])
  T.eq(nil, run(2))
  begin("* COMMENT A\n" .. block("sh", "echo ran > ran") .. "* B\n" .. block("sh :results code", "echo 'echo ran > ran'"))
  run(7)
  local shown = run(13)
  T.eq(true, shown:find("A program wrote this block as a result", 1, true) ~= nil)
  begin("* COMMENT A\n" .. block("sh", "echo ran > ran") .. "* B\n" .. block("sh", "true") .. "\n#+RESULTS:\n:results:\n" .. block("sh", "echo ran > ran") .. ":end:\n")
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, 0, false, { "* All", "" }) vim.cmd("2,$s/^\\*/**/e")]])
  shown = run(1, "run_all")
  T.eq(true, shown:find("its heading rests", 1, true) ~= nil)
  T.eq(true, shown:find("a program wrote it as a result", 1, true) ~= nil)
  T.eq(false, made("ran"))
end)

test("noweb for a run differs from noweb for a tangled file", function()
  local part = "\n#+name: p\n" .. block("sh", "echo in")
  for mode, want in pairs({ yes = "in", eval = "in", ["no-export"] = "in", ["strip-tangle"] = "in", tangle = "<<p>>", no = "<<p>>" }) do
    begin(block("sh :noweb " .. mode, "cat <<'X'\n<<p>>\nX") .. part)
    local shown = run(2)
    T.eq(true, shown:find(want == "in" and "echo in" or "<<p>>", 1, true) ~= nil)
    T.eq(true, text():find(want == "in" and ": echo in\n" or ": <<p>>\n", 1, true) ~= nil)
  end
end)

test("files: the output, a file that the program writes, a link, a mode and a protected path", function()
  T.eq("\n#+RESULTS:\n[[file:o.txt]]\n", after("sh :file o.txt :file-mode o600", "echo a", 2))
  T.eq("a", vim.fn.readfile(H.folder .. "/o.txt")[1])
  T.eq(384, vim.uv.fs_stat(H.folder .. "/o.txt").mode % 512)
  T.eq("\n#+RESULTS:\n[[file:p.txt][the file]]\n", after('sh :file p.txt :file-desc "the file" :results link', "echo b > p.txt; echo words"))
  T.eq("b", vim.fn.readfile(H.folder .. "/p.txt")[1])
  T.eq("", after("sh :file never.txt :results link", "echo b"))
  T.eq("\n#+RESULTS:\n[[file:q.txt]]\n", after("sh :results file", "echo q.txt"))
  begin(block("sh :file o.txt", "echo second"))
  local shown = run(2)
  T.eq(true, shown:find(H.folder .. "/o.txt: is made", 1, true) ~= nil)
  vim.fn.writefile({ "mine" }, H.folder .. "/o.txt")
  shown = run(2)
  T.eq(true, shown:find(H.folder .. "/o.txt: is replaced", 1, true) ~= nil)
  begin(block("sh :dir new :mkdirp yes", "pwd"))
  shown = run(2)
  T.eq(true, shown:find("this folder is made", 1, true) ~= nil)
  T.eq(true, text():find(": " .. H.folder .. "/new\n", 1, true) ~= nil)
end)

test("a block cannot read its own code from /dev/stdin", function()
  local pad = ("# " .. ("x"):rep(56) .. "\n"):rep(1500)
  T.eq("\n#+RESULTS:\n: 0\n", after("js", "// " .. pad:gsub("# ", "// ") .. "console.log(require('fs').readFileSync('/dev/stdin').length)"))
  T.eq("\n#+RESULTS:\n: 0\n", after("js :results value", pad:gsub("# ", "// ") .. "return require('fs').readFileSync('/dev/stdin').length"))
  T.eq("\n#+RESULTS:\n: [0]\n", after("perl", "BEGIN { @l = <STDIN> }\nprint '[' . @l . ']';"))
  T.eq("\n#+RESULTS:\n: end\n", after("sh", "cat\necho end"))
  T.eq("\n#+RESULTS:\n: end\n", after("bash", "read -r line\necho \"${line}end\""))
  if has_python then
    T.eq("\n#+RESULTS:\n: 0\n", after("python", pad .. "print(len(open('/dev/stdin').read()))"))
    T.eq("\n#+RESULTS:\n: 0\n", after("python :results value", pad .. "return len(open('/dev/stdin').read())"))
  end
end)

test("text of the code and of its child programs is not the value", function()
  T.eq("\n#+RESULTS:\n: v\n", after("js :results value", "console.log('side'); require('child_process').execSync('echo child', { stdio: 'inherit' }); return 'v'"))
  T.eq(true, table.concat(child.notices(), " "):find("with messages", 1, true) ~= nil)
  T.eq("\n#+RESULTS:\n: v\n", after("perl :results value", "print \"side\\n\"; system('echo child'); 'v'"))
  if has_python then
    T.eq("\n#+RESULTS:\n: v\n", after("python :results value", "import os\nprint('side'); os.system('echo child')\nreturn 'v'"))
    after("python", "return 1")
    T.eq(true, child.lua("return output()"):find("Add :results value", 1, true) ~= nil)
  end
end)

test("input, arguments and source.run", function()
  T.eq("\n#+RESULTS:\n: a b|c\n: h\tk\n: a'\"\\$x\t007\n: b\t4\n", after("sh :stdin t :cmdline 'a b' c", 'echo "$1|$2"; cat', 1, TABLE))
  T.eq('\n#+RESULTS:\n: ["a b"]\n', after("js :cmdline 'a b'", "console.log(JSON.stringify(process.argv.slice(2)))"))
  begin(block("nonsense", "echo a"), "{ source = { run = { nonsense = { 'sh', '{file}', 'arg' }, sh = { compile = { 'cp', '{file}', '{program}' }, run = { 'sh', '{program}' } } } } }")
  local shown = run(2)
  T.eq(true, shown:find("/sh' '", 1, true) ~= nil and text():find(": a\n", 1, true) ~= nil)
  begin(block("sh", "echo two"), "{ source = { run = { sh = { compile = { 'cp', '{file}', '{program}' }, run = { 'sh', '{program}' } } } } }")
  run(2)
  T.eq(true, text():find(": two\n", 1, true) ~= nil)
  for _, bad in ipairs({ "{ sh = { 'sh' } }", "{ sh = 'sh' }", "{ sh = { run = { 'x' } } }", "{ sh = { '{file}', 1 } }" }) do
    T.eq(false, child.lua("return (pcall(require('straps-org').setup, { source = { run = " .. bad .. " } }))"))
  end
  T.eq(false, child.lua("return (pcall(require('straps-org').setup, { source = { timeout = 0 } }))"))
  T.eq(false, child.lua("return (pcall(require('straps-org').setup, { source = { most_lines = 'x' } }))"))
end)

test("limits: long results, long blocks and a changed block while it runs", function()
  begin(block("sh", "seq 30"), "{ source = { most_lines = 12 } }")
  run(2)
  T.eq(true, text():find("12\n... 18 more lines, not written here\n#+end_example", 1, true) ~= nil)
  act("run_output", 2)
  T.eq(true, child.lua("return output()"):find("\n30", 1, true) ~= nil)
  begin(block("sh", ("# " .. ("x"):rep(100) .. "\n"):rep(1000)))
  T.eq(nil, run(2))
  T.eq(true, table.concat(child.notices(), " "):find("At most 100000", 1, true) ~= nil)
  begin("top\n" .. block("sh", "sleep 0.4; echo a"))
  act("run_block", 3)
  wait("return question()")
  answer("y")
  child.lua([[vim.api.nvim_buf_set_lines(vim.fn.bufnr("a.org"), 0, 0, false, { "new line" })]])
  act("run_block", 4)
  finished()
  T.eq("new line\ntop\n" .. block("sh", "sleep 0.4; echo a") .. "\n#+RESULTS:\n: a\n", text())
  T.eq(true, table.concat(child.notices(), " "):find("runs already", 1, true) ~= nil)
  act("run_block", 4)
  wait("return question()")
  answer("y")
  child.lua([[vim.api.nvim_buf_set_lines(vim.fn.bufnr("a.org"), 3, 4, false, { "echo other" })]])
  local before = text()
  finished()
  T.eq(before, text())
  T.eq(true, child.lua("return output()"):find("the block changed while it ran", 1, true) ~= nil)
end)

test("the text that would run is shown without a run", function()
  begin(block("sh", "echo ran > ran"))
  act("run_text", 2)
  local shown = child.lua("return output()")
  T.eq(true, shown:find("Nothing was run", 1, true) ~= nil and shown:find("echo ran > ran", 1, true) ~= nil)
  T.eq(false, made("ran"))
  T.eq(false, child.lua("return question()"))
end)

test("languages without a program here, through stand-ins", function()
  begin("x\n")
  child.lua([==[
    _G.usual_path = _G.usual_path or vim.env.PATH
    vim.fn.mkdir(folder .. "/bin")
    local function program(name, text)
      vim.fn.writefile(vim.split("#!/bin/sh\n" .. text, "\n"), folder .. "/bin/" .. name)
      vim.uv.fs_chmod(folder .. "/bin/" .. name, 493)
    end
    local compile = [[
for last; do :; done
source=; program=; before=
for word; do case "$before" in -o) program=$word;; esac; case "$word" in */block.*) source=$word;; esac; before=$word; done
printf '#!/bin/sh\ncat <<"X"\nARGS %s\n%s\nX\n' "$*" "$(cat "$source")" > "$program"; chmod +x "$program"]]
    for _, name in ipairs({ "cc", "c++", "rustc" }) do program(name, compile) end
    for _, name in ipairs({ "ruby", "lua", "Rscript", "go", "zsh", "awk" }) do program(name, 'for word; do case "$word" in */block.*) cat "$word";; esac; done') end
    vim.env.PATH = folder .. "/bin:" .. _G.usual_path
  ]==])
  local function got(head, body)
    child.lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(..., "\n"))]], TABLE .. block(head, body))
    run(8)
    local out = text():gsub("^.-#%+end_src\n\n#%+RESULTS:\n", "", 1):gsub("\n: ", "\n"):gsub("^: ", ""):gsub("\n*$", "")
    return (out:gsub("^ARGS ([^\n]*)", function(words) return "ARGS " .. words:gsub("%S*/straps%-org%-%x+", "P"):gsub(vim.pesc(H.folder), "F") end))
  end
  T.eq("x = [['a\\'\"\\\\$x', '007'], ['b', 4]]\np x", got("ruby :var x=t", "p x"))
  T.eq("local x = {{\"a'\\\"\\\\$x\", \"007\"}, {\"b\", 4}}\nprint(x)", got("lua :var x=t", "print(x)"))
  T.eq("x <- data.frame(\"h\" = c(\"a'\\\"\\\\$x\", \"b\"), \"k\" = c(\"007\", \"4\"), check.names = FALSE, stringsAsFactors = FALSE)\nx", got("R :var x=t", "x"))
  T.eq("x='b\t4'\necho", got("zsh :var x=t[3:3]", "echo"))
  T.eq("package main", got("go", "package main"))
  T.eq("{ print }", got("awk", "{ print }"))
  T.eq("ARGS -I F P/block.c -o P/program -O2 a b -lm\n#include <stdio.h>\n#include \"x.h\"\n#define N 1\n#define M\nint main() {\nputs(\"x\");\nreturn 0;\n}",
    got('C :includes <stdio.h> x.h :defines N 1 :flags -O2 "a b" :libs -lm', "#define M\nputs(\"x\");"))
  T.eq("ARGS -I F P/block.cpp -o P/program\nint main(void) { }", got("c++", "int main(void) { }"))
  T.eq("ARGS -I F P/block.c -o P/program\nint x;", got("c :main no", "int x;"))
  T.eq("ARGS P/block.rs -o P/program\nfn main() {}", got("rust", "fn main() {}"))
  child.lua("vim.env.PATH = _G.usual_path")
end)

test("random text reaches the program unchanged as a variable, an argument and input", function()
  local code, config = require("straps-org.run_code"), require("straps-org.config")
  local parse, source = require("straps-org.parse"), require("straps-org.source")
  local parts = { "'", '"', "\\", "$", "`", "\n", " ", "a", "é", "$(touch ran)", "!", "%", "{", "}", "\\n", "*", "0", "~", "#", "\t", "<<x>>", "EOF" }
  local folder = vim.fn.tempname()
  vim.fn.mkdir(folder)
  local reads = {
    sh = 'printf "%s\\0%s\\0" "$x" "$1"; cat', bash = 'printf "%s\\0%s\\0" "$x" "$1"; cat', fish = 'printf "%s\\0%s\\0" "$x" "$argv[1]"; cat',
    js = 'process.stdout.write(x + "\\0" + process.argv[2] + "\\0" + require("fs").readFileSync(0, "utf8"))',
    perl = 'local $/; print $x, "\\0", $ARGV[0], "\\0", <STDIN>;',
    python = has_python and 'import sys\nsys.stdout.write(x + "\\0" + sys.argv[1] + "\\0" + sys.stdin.read())' or nil,
  }
  math.randomseed(7)
  for language, body in pairs(reads) do
    for _ = 1, 12 do
      local made_of = {}
      for index = 1, math.random(1, 14) do made_of[index] = parts[math.random(#parts)] end
      local value = "s" .. table.concat(made_of) .. "z"
      local argument = value:gsub("\n", " "):gsub("'", ""):gsub(":", "")
      local held = vim.tbl_map(source.escaped_line, vim.split(value, "\n", { plain = true }))
      local lines = vim.list_extend({ "#+name: v", "#+begin_example" }, held)
      vim.list_extend(lines, { "#+end_example", "", ("#+begin_src %s :var x=v :stdin v :cmdline 'q%s'"):format(language, argument) })
      vim.list_extend(lines, vim.split(body, "\n"))
      lines[#lines + 1] = "#+end_src"
      local settings = config.for_lines(lines)
      local outline = parse.outline(lines, settings)
      local blocks = source.blocks(outline, settings)
      local names = code.names()
      local item = code.build(blocks[1], blocks, outline, folder .. "/a.org", names)
      if item.problem then error(language .. " " .. vim.inspect(value) .. item.problem) end
      vim.fn.mkdir(names.folder, "", 448)
      local result = vim.system({ "bash", "-c", item.command }):wait()
      T.eq(value .. "\n\0q" .. argument .. "\0" .. value .. "\n", result.stdout:sub(#names.marker + 2))
      vim.fs.rm(names.folder, { recursive = true })
    end
  end
  T.eq(nil, vim.uv.fs_stat(folder .. "/ran"))
end)

test("a hundred thousand lines of output are written up to the limit", function()
  begin(block("sh", "seq 100000"))
  run(2)
  T.eq(true, text():find("\n1000\n... 99000 more lines, not written here\n#+end_example\n", 1, true) ~= nil)
end)

test("closing, reloading and locking the file during a run", function()
  local slow = block("sh", "sleep 0.4; echo done")
  local function started()
    begin(slow)
    child.lua("vim.cmd('silent! only!')")
    act("run_block", 2)
    wait("return question()")
    answer("y")
  end
  started()
  child.lua("vim.cmd('edit!')")
  finished()
  T.eq(slow .. "\n#+RESULTS:\n: done\n", text())
  started()
  child.lua("vim.bo.modifiable = false")
  finished()
  T.eq(slow, text())
  T.eq(true, child.lua("return output()"):find("read-only", 1, true) ~= nil and child.lua("return output()"):find("done", 1, true) ~= nil)
  started()
  child.lua("_G.old = vim.fn.bufnr('a.org') vim.cmd('enew') vim.api.nvim_buf_delete(_G.old, { force = true })")
  T.eq(true, wait("return output() and output():find('was closed', 1, true) ~= nil"))
end)

test("an edit window with text that is not written back stops a run", function()
  begin(block("sh", "echo ran > ran"))
  act("edit_block", 2)
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, { "echo other > ran" }) vim.cmd("wincmd p")]])
  child.lua([[vim.fn.win_gotoid(vim.fn.bufwinid("a.org"))]])
  T.eq(nil, run(2))
  T.eq(true, table.concat(child.notices(), " "):find("not written back", 1, true) ~= nil)
  T.eq(false, made("ran"))
end)

test("a block that moves while it runs gets its result, and one of two equal blocks does not", function()
  local slow = block("sh", "sleep 0.4; echo done")
  for _, copies in ipairs({ 1, 2 }) do
    begin(slow .. "\ntext\n")
    act("run_block", 2)
    wait("return question()")
    answer("y")
    local moved = "\ntext\n\n" .. (slow .. "\n"):rep(copies)
    child.lua([[vim.api.nvim_buf_set_lines(vim.fn.bufnr("a.org"), 0, -1, false, vim.split(..., "\n"))]], moved)
    finished()
    T.eq(copies == 1 and ": done" or nil, text():match("#%+RESULTS:\n(: done)"))
  end
end)

test("a failure ends a row of blocks and names the rest", function()
  begin("#+name: bad\n" .. block("sh", "exit 2") .. "\n#+name: next\n" .. block("sh", "echo ran > ran"))
  act("run_all", 1)
  wait("return question()")
  answer("y")
  wait("return table.concat(notices, ' '):find('did not run: next', 1, true) ~= nil", 5000)
  child.lua("vim.wait(300)")
  T.eq(false, made("ran"))
  T.eq(true, table.concat(child.notices(), " "):find("did not run: next", 1, true) ~= nil)
end)

test("a file is kept when the output is empty or the program wrote it", function()
  begin(block("sh :file o.txt", "true"))
  vim.fn.writefile({ "mine" }, H.folder .. "/o.txt")
  run(2)
  T.eq({ "mine" }, vim.fn.readfile(H.folder .. "/o.txt"))
  begin(block("sh :file o.txt", "echo own > o.txt; echo words"))
  run(2)
  T.eq({ "own" }, vim.fn.readfile(H.folder .. "/o.txt"))
  T.eq(true, child.lua("return output()"):find("words", 1, true) ~= nil)
end)

test("a setting in a result does not reach the file", function()
  begin(block("sh :results raw", "echo '#+TODO: A | B'"))
  run(2)
  T.eq("\n#+RESULTS:\n#+begin_example\n,#+TODO: A | B\n#+end_example\n", (text():gsub("^.-#%+end_src\n", "", 1)))
end)

test("words of :results from several levels are joined by group", function()
  T.eq("\n#+RESULTS:\n- a\n- b\n", after("sh :results append", "echo a; echo b", 1, "#+property: header-args :results silent list\n\n"))
  T.eq("\n#+RESULTS:\n: a b\n", after("sh :results verbatim", "echo a b", 1, "#+property: header-args :results table\n\n"))
end)

test("y counts only after the whole text was on the screen", function()
  begin(block("sh", ("# x\n"):rep(120) .. "echo ran > ran"))
  asked(2)
  child.lua("vim.wait(120)")
  child.keys("y")
  child.lua("vim.wait(120)")
  T.eq(false, made("ran"))
  T.eq(true, child.lua("return question()") ~= false)
  answer("y")
  finished()
  T.eq(true, made("ran"))
end)

for _, case in ipairs({
  { "a file that is there now", "sh :file o.txt", function() vim.fn.writefile({ "mine" }, H.folder .. "/o.txt") end, "is replaced" },
  { "a :file link that leads elsewhere", "sh :file l.txt", function() child.lua([[vim.uv.fs_unlink(folder .. "/l.txt") vim.uv.fs_symlink(folder .. "/two", folder .. "/l.txt")]]) end, "/two: is replaced" },
  { "a :dir link that leads elsewhere", "sh :dir d", function() child.lua([[vim.uv.fs_unlink(folder .. "/d") vim.uv.fs_symlink(folder .. "/dtwo", folder .. "/d")]]) end, "/dtwo" },
  { "an :output-dir link that leads elsewhere", "sh :output-dir d :file new.txt", function() child.lua([[vim.uv.fs_unlink(folder .. "/d") vim.uv.fs_symlink(folder .. "/dtwo", folder .. "/d")]]) end, "/dtwo/new.txt" },
  { "another time limit", "sh", function() child.lua([[require("straps-org.config").options().source.timeout = 77]]) end, "After 77 s" },
}) do
  test("asks again after a change behind the question: " .. case[1], function()
    begin(block(case[2], "echo ran > " .. "ran; pwd -P; pwd -P > \"$OLDPWD/ran\""), "{ source = { timeout = 30 } }")
    child.lua([[
      for _, name in ipairs({ "done", "dtwo" }) do vim.fn.mkdir(folder .. "/" .. name) end
      for _, name in ipairs({ "one", "two" }) do vim.fn.writefile({ name }, folder .. "/" .. name) end
      vim.uv.fs_symlink(folder .. "/one", folder .. "/l.txt")
      vim.uv.fs_symlink(folder .. "/done", folder .. "/d")
    ]])
    local shown = asked(2)
    lacks(shown, case[4])
    if case[2]:find("l.txt", 1, true) then has(shown, "/l.txt, which leads to " .. H.folder .. "/one: is replaced") end
    if case[2]:find("%f[%w]d%f[%W]") then has(shown, "/done") end
    case[3]()
    press_until("y", "return #notices > 0")
    has(said(), "changed since you saw it")
    has(wait("return question()"), case[4])
    child.keys("n")
    child.lua("vim.wait(60)")
    T.eq({ "one" }, vim.fn.readfile(H.folder .. "/one"))
    T.eq({ "two" }, vim.fn.readfile(H.folder .. "/two"))
    T.eq({ false, false, false }, { made("ran"), made("done/ran"), made("dtwo/ran") })
  end)
end

test("refusals count after the answer, and a private folder that exists stops the run", function()
  begin(block("sh", "echo ran > ran"), nil, true)
  asked(2)
  child.lua([[_G.usual_running = registry.tool_body_running_here registry.tool_body_running_here = function() return true end]])
  answer("y")
  child.lua([[vim.wait(100) registry.tool_body_running_here = _G.usual_running]])
  has(said(), "a tool of an agent runs now")
  T.eq(false, made("ran"))
  local place = asked(2):match("cat > '([^']+)/block")
  vim.fn.mkdir(place, "", 448)
  answer("y")
  finished()
  has(said(), "the private folder cannot be made")
  T.eq(false, made("ran"))
  T.eq(true, vim.uv.fs_stat(place) ~= nil)
end)

test(":file-mode is named, and it changes only a file that this run wrote", function()
  local function mode(name) return ("%03o"):format(vim.uv.fs_stat(H.folder .. "/" .. name).mode % 512) end
  begin(block("sh :file keep.txt :file-mode o777 :results link", "true"))
  vim.fn.writefile({ "mine" }, H.folder .. "/keep.txt")
  vim.uv.fs_chmod(H.folder .. "/keep.txt", 384)
  local shown = run(2)
  has(shown, H.folder .. "/keep.txt: the block writes it itself")
  has(shown, "the file gets, if this run writes it, the mode 777")
  T.eq("600", mode("keep.txt"))
  has(text(), "[[file:keep.txt]]")
  begin(block("sh :file made.txt :file-mode o640 :results link", "echo x > made.txt"))
  run(2)
  T.eq("640", mode("made.txt"))
  begin(block("sh :file out.txt :file-mode o640", "echo x"))
  has(run(2), "the file gets the mode 640")
  T.eq("640", mode("out.txt"))
  begin(block("sh :file out.txt :file-mode o777", "true"))
  vim.fn.writefile({ "mine" }, H.folder .. "/out.txt")
  vim.uv.fs_chmod(H.folder .. "/out.txt", 384)
  run(2)
  T.eq("600", mode("out.txt"))
end)

test("a protected file has its own question, also for :file-mode alone", function()
  for _, head in ipairs({ "sh :file ../.git/config", "sh :file ../.git/config :results link :file-mode o777" }) do
    begin("x\n")
    child.lua([[
      vim.fn.mkdir(folder .. "/.git") vim.fn.mkdir(folder .. "/work") vim.fn.writefile({ "mine" }, folder .. "/.git/config")
      _G.usual_confirm, _G.confirms, _G.choice = _G.usual_confirm or vim.fn.confirm, {}, 2
      vim.fn.confirm = function(words) table.insert(confirms, words) return choice end
      vim.fn.writefile(vim.split(..., "\n"), folder .. "/work/a.org")
      vim.cmd("silent! %bwipeout! | edit " .. folder .. "/work/a.org")
    ]], block(head, "echo new"))
    T.eq(false, asked(2) or false)
    local confirms = child.lua("return confirms")
    T.eq(1, #confirms)
    has(confirms[1], "/.git/config, which is protected")
    child.lua("_G.choice = 1")
    has(asked(2), "! The file is protected: inside a .git directory")
    answer("n")
    child.lua("vim.fn.confirm = _G.usual_confirm")
    T.eq({ "mine" }, vim.fn.readfile(H.folder .. "/.git/config"))
  end
end)

test("the exit code is the program's own, also when the code comes on stdin", function()
  for _, case in ipairs({ { "js", "console.log(1); process.exit(3)" }, { "js :results value", "process.exit(3)" },
    has_python and { "python", "import sys\nsys.exit(3)" } or nil }) do
    T.eq("", after(case[1], case[2]))
    has(child.lua("return output()"), "failed with exit code 3")
  end
end)

test("the end word of the plugin and a NUL byte in a block are refused", function()
  begin(block("sh", "echo a\nWORD\necho ran > ran"))
  child.lua([[
    local code = require("straps-org.run_code")
    _G.usual_names = code.names
    code.names = function() local names = _G.usual_names() names.word = "WORD" return names end
  ]])
  T.eq(false, asked(2) or false)
  has(said(), "holds the end word")
  child.lua([[require("straps-org.run_code").names = _G.usual_names vim.api.nvim_buf_set_lines(0, 1, 4, false, { "echo a\0b" })]])
  T.eq(false, asked(2) or false)
  has(said(), "NUL byte")
end)

test("a raw result is a variable", function()
  local raw = "#+name: s\n" .. block("sh :results raw", "%s") .. "\n" .. block("js :var x=s", "console.log(JSON.stringify(x))")
  for printed, wanted in pairs({ ["echo '*b* c'"] = '"*b* c"', ["echo 5"] = "5", ["echo a; echo b"] = '"a\\nb"', ["echo a; echo; echo b"] = '"a\\n\\nb"' }) do
    begin(raw:format(printed))
    run(3)
    child.lua("vim.fn.cursor(1, 1)")
    run(child.lua("return vim.fn.search('begin_src js') + 1"))
    has(text(), ": " .. wanted .. "\n")
  end
end)

test("a :file that cannot be written is refused in the question", function()
  for _, head in ipairs({ "sh :dir new :mkdirp yes :file sub/o.txt", "sh :file a.org/o.txt", "sh :file locked/o.txt" }) do
    begin(block(head, "echo ran > ran"))
    vim.fn.mkdir(H.folder .. "/locked", "", 320)
    T.eq(false, asked(2) or false)
    T.eq(1, #child.notices())
    T.eq(false, made("new"))
  end
  begin(block("sh :dir new/deep :mkdirp yes :file ../o.txt", "echo a"))
  run(2)
  T.eq({ "a" }, vim.fn.readfile(H.folder .. "/new/o.txt"))
end)

test("small points of the headers", function()
  T.eq("\n#+RESULTS:\n: sub\n: b\n", after("sh :prologue (echo sub) :eval", "echo b"))
  T.eq('\n#+RESULTS:\n: ["a\\\\","b"]\n', after([[js :var x="a\\" y="b"]], "console.log(JSON.stringify([x, y]))"))
  T.eq('\n#+RESULTS:\n: ["a\\" y=1",2]\n', after([[js :var x="a\" y=1" z=2]], "console.log(JSON.stringify([x, z]))"))
  local built = require("straps-org.run_code").complete_c
  T.eq("int main() {", built({ "// main (x)", 'puts("main(");' }, {})[1])
  T.eq("int main(void) {}", built({ "int main(void) {}" }, {})[1])
  begin(block("sh", "sleep 0.5"), nil, true)
  asked(2)
  answer("y")
  has(wait([[local ns = vim.api.nvim_get_namespaces()["straps-org-run"]
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(vim.fn.bufnr("a.org"), ns, 0, -1, { details = true })) do
      local text = mark[4].virt_text and mark[4].virt_text[1][1]
      if text and text:find("running") then return text end
    end]], 400), "running 0 s")
  act("run_block", 2)
  has(said(), "runs already. ,vk stops it")
  finished()
  begin(block("sh", "d=$(ls -d \"$TMPDIR\"/straps-org-*); mkdir \"$d/x\"; touch \"$d/x/y\"; chmod 000 \"$d/x\""))
  run(2)
  T.eq({}, vim.fn.glob(H.folder .. "/tmp/*", true, true))
end)

test("append and prepend never remove a result", function()
  for _, way in ipairs({ "append", "prepend" }) do
    for _, case in ipairs({
      { "output", "true", ": one\n: two\n" }, { "drawer", "true", ":results:\none\n:end:\n" }, { "table", "true", "| a |\n" }, { "list", "true", "- a\n" },
      { "drawer", "printf 'x\\n:end:\\ny\\n'", ":results:\nold1\nold2\n:end:\n" }, { "raw", "echo '* head'", ":results:\nold1\n:end:\n" },
    }) do
      begin(block(("sh :results %s %s"):format(case[1], way), case[2]) .. "\n#+RESULTS:\n" .. case[3] .. "\nown\n")
      local before = text()
      run(2)
      T.eq(before, text())
      if case[2] == "true" then has(said(), "the present result stays") else has(child.lua("return output()"), "nothing was added to it") end
      child.lua("vim.cmd('silent! only!')")
    end
  end
  T.eq("\n#+RESULTS:\n", after("sh :results append", "true"))
end)

test("adding keeps indentation, the kind of a :wrap block, and refuses another first line", function()
  local ten = after("sh :results append", "seq 11 | sed 's/^/   /'", 2)
  T.eq(22, select(2, ten:gsub("\n   %d+", "")))
  T.eq("\n#+RESULTS:\n#+begin_example\na\na\n#+end_example\n", after("sh :results append :wrap example", "echo a", 2))
  begin(block("sh :results html append", "echo new") .. "\n#+RESULTS:\n#+begin_export latex\nold\n#+end_export\n")
  local before = text()
  run(2)
  T.eq(before, text())
  has(child.lua("return output()"), "another form")
end)

test("own text after a result stays, also a list and text that belongs to it", function()
  for _, own in ipairs({ "- my own item\n", "  my indented words\n", "  - deeper\n", "- one\n\n  words\n" }) do
    begin(block("sh :results list", "echo b") .. "\n#+RESULTS:\n- a\n\n" .. own)
    run(2)
    T.eq(block("sh :results list", "echo b") .. "\n#+RESULTS:\n- b\n\n" .. own, text())
    act("run_remove", 2)
    T.eq(block("sh :results list", "echo b") .. "\n" .. own, text())
  end
  begin(block("sh :results list", "echo b") .. "\n- my own item\n")
  run(2)
  has(text(), "#+RESULTS:\n#+begin_example\nb\n#+end_example\n\n- my own item\n")
  begin("#+name: l\n#+begin_src sh :results list\nx\n#+end_src\n\n#+RESULTS: l\n- a\n\n- own\n\n" .. block("js :var x=l", "console.log(JSON.stringify(x))"))
  run(13)
  has(text(), ': ["a"]')
end)

test("a table goes into a file with :sep, with and without the word file", function()
  for _, word in ipairs({ "", " file" }) do
    begin(block("js :results value" .. word .. " :file t.csv :sep ,", "return [['a|b', 2], [null, 'é']]"))
    run(2)
    T.eq({ "a|b,2", ",é" }, vim.fn.readfile(H.folder .. "/t.csv"))
    has(text(), "[[file:t.csv]]")
  end
end)

test("a result above its block, and captions above an empty result", function()
  local own = "#+RESULTS: x\n%s\nwords\n\n#+name: x\n" .. block("sh", "%s")
  begin(own:format(": old\n", "seq 5"))
  run(8)
  T.eq(own:format(": 1\n: 2\n: 3\n: 4\n: 5\n", "seq 5"), text())
  begin(own:format(": 1\n: 2\n: 3\n: 4\n: 5\n", "echo a"))
  run(12)
  T.eq(own:format(": a\n", "echo a"), text())
  for _, line in ipairs({ "#+caption: mine", "#+name: mine", "#+attr_html: :width 1" }) do
    begin(block("sh", "cat words") .. "\n" .. line .. "\n#+RESULTS:\n\nown\n")
    for _, words in ipairs({ "a", "", "b" }) do
      vim.fn.writefile(words == "" and {} or { words }, H.folder .. "/words")
      run(2)
      T.eq(block("sh", "cat words") .. "\n" .. line .. "\n#+RESULTS:\n" .. (words == "" and "" or ": " .. words .. "\n") .. "\nown\n", text())
    end
  end
end)

test("a file gets the bytes of the output", function()
  for _, bytes in ipairs({ "\137PNG\r\n\26\n\0\1\255\27[31mred\r\nno end", "\255\216 without a zero" }) do
    begin(block("sh :file q.png", "cat p.png"))
    local file = assert(io.open(H.folder .. "/p.png", "wb"))
    file:write(bytes)
    file:close()
    for _ = 1, 2 do
      run(2)
      file = assert(io.open(H.folder .. "/q.png", "rb"))
      T.eq(bytes, file:read("*a"))
      file:close()
      vim.uv.fs_utime(H.folder .. "/q.png", 1, 1)
    end
    T.eq({}, vim.tbl_filter(function(line) return line:find("not written", 1, true) ~= nil end, child.notices()))
    T.eq(false, child.lua("return output()"))
  end
end)

test("text is not written into a picture that is there", function()
  begin(block("sh :file p.png", "if [ -e p.png ]; then echo cached; else printf '\\211PNG' > p.png; fi"))
  run(2)
  local first = text()
  run(2)
  T.eq("\137PNG", vim.fn.readblob(H.folder .. "/p.png"))
  T.eq(first, text())
  has(child.lua("return output()"), "is a picture")
end)

test("a carriage return keeps the text, and a long line takes no time", function()
  T.eq("\n#+RESULTS:\n: abc�d\n", after("sh", "printf 'abc\\rd\\r\\n'"))
  local lines = require("straps-org.run_result").lines
  local from = vim.uv.hrtime()
  for _, part in ipairs({ ("x"):rep(400000) .. "\rdone", ("\r"):rep(400000) .. "x", "x" .. ("\r"):rep(400000), "\27[" .. ("1"):rep(400000), ("\27]"):rep(200000),
    (" "):rep(400000) .. "x", ("\255"):rep(100000) }) do
    lines(part)
  end
  local seconds = (vim.uv.hrtime() - from) / 1e9
  if seconds > 3 then error(seconds .. " s") end
end)

test("an old result of Emacs in a source block is replaced when its language fits", function()
  for _, case in ipairs({ { "sh :results code", "sh" }, { "sh :results org", "org" }, { "sh :wrap src text", "text" }, { "bash :results code", "shell" } }) do
    begin(block(case[1], "echo a") .. "\n#+RESULTS:\n" .. block(case[2], "echo OLD") .. "\nown\n")
    run(2)
    lacks(text(), "OLD")
    has(text(), "\nown\n")
  end
  for _, case in ipairs({ { "sh :results code", "python" }, { "sh", "sh" }, { "sh :results org", "sh" } }) do
    local old = "#+RESULTS:\n" .. block(case[2], "echo OLD")
    begin(block(case[1], "true") .. "\n" .. old)
    has(run(1, "run_all"), "a program wrote it as a result")
    has(text(), block(case[2], "echo OLD"))
  end
end)

test("numbers of the languages are numbers for the next block", function()
  begin("#+name: v\n| 1e-07 | .5 | 1e5 | -.5 | 1.50 | 007 | 1e | -2 | 00.5 | 0 |\n\n" .. block("js :var x=v", "console.log(x[0].map((each) => typeof each === 'number' ? 1 : 0).join(''))"))
  run(5)
  has(text(), ": 1111100101\n")
end)

test("Perl text with use utf8", function()
  for _, first in ipairs({ "use utf8; ", "" }) do
    for _, words in ipairs({ "é ü", "é 日" }) do
      T.eq("\n#+RESULTS:\n: " .. words .. "\n", after("perl :results value", first .. "return '" .. words .. "';"))
    end
  end
end)

test("small points of the results", function()
  for name, link in pairs({ ["https://x.org/a.png"] = "[[https://x.org/a.png]]", ["file:///tmp/x.png"] = "[[file:///tmp/x.png]]" }) do
    has(after("sh :results file", "echo " .. name), "\n" .. link .. "\n")
  end
  has(after("sh :file a.txt :file-desc", "echo a"), "[[file:a.txt][a.txt]]")
  begin(block("sh :file a.txt :output-dir no/deep :mkdirp yes", "echo a"))
  has(run(2), "this folder is made: " .. H.folder .. "/no/deep")
  T.eq({ "a" }, vim.fn.readfile(H.folder .. "/no/deep/a.txt"))
  begin("#+name: s\n: a\n: b\n\n" .. block("js :var x=s", "console.log(JSON.stringify(x))"))
  run(6)
  has(text(), ': "a\\nb"\n')
  local wrapped = "\n#+RESULTS:\n:results:\n#+RESULTS: z\n: in\n:end:\n\n#+name: z\n"
  begin(block("sh :results raw", "true") .. wrapped .. block("sh", "echo z"))
  run(13)
  has(text(), wrapped .. block("sh", "echo z") .. "\n#+RESULTS: z\n: z\n")
end)

test("removing a result keeps its caption lines and says so", function()
  begin(block("sh", "true") .. "\n#+caption: mine\n#+RESULTS:\n#+attr_html: :width 1\n: a\nown\n")
  child.notices()
  act("run_remove", 2)
  T.eq(block("sh", "true") .. "\n#+caption: mine\n#+attr_html: :width 1\n\nown\n", text())
  has(said(), "lines stay")
end)

test("a formula line below a result table stays with a table, and its removal is named", function()
  local formula = "#+TBLFM: $2=vsum(1)\n"
  local old = "\n#+RESULTS:\n| a | 1 |\n" .. formula
  local removed = "this formula line of the earlier result is removed: #+TBLFM: $2=vsum(1)"
  local function second(head, body, present)
    begin(block(head, body) .. (present or old) .. "\nown\n")
    run(2)
    return (text():gsub("^.-#%+end_src\n", "", 1))
  end
  T.eq("\n#+RESULTS:\n| b | 2 |\n| c | 3 |\n" .. formula .. "\nown\n", second("sh :results table", "echo b 2; echo c 3"))
  lacks(said(), "formula")
  T.eq("\n#+RESULTS:\n:results:\n| b | 2 |\n" .. formula .. ":end:\n\nown\n",
    second("sh :results table drawer", "echo b 2", "\n#+RESULTS:\n:results:\n| a | 1 |\n" .. formula .. ":end:\n"))
  lacks(said(), "formula")
  T.eq("\n#+RESULTS:\n: b\n\nown\n", second("sh", "echo b"))
  has(said(), removed)
  T.eq("\n#+RESULTS:\n\nown\n", second("sh", "true"))
  has(said(), removed)
  begin("  #+begin_src sh :results table\n  echo b 2\n  #+end_src\n\n  #+RESULTS:\n  | a | 1 |\n  " .. formula .. "  #+TBLFM: $1=3\n")
  run(2)
  has(text(), "\n  | b | 2 |\n  " .. formula .. "  #+TBLFM: $1=3\n")
  child.notices()
  act("run_remove", 2)
  has(said(), "these formula lines of the earlier result are removed: #+TBLFM: $2=vsum(1) #+TBLFM: $1=3")
  lacks(text(), "TBLFM")
end)

test("rows are added above the formula line of a result table", function()
  local formula = "#+TBLFM: $2=vsum(1)\n"
  for way, rows in pairs({ append = "| a | 1 |\n| b | 2 |\n", prepend = "| b | 2 |\n| a | 1 |\n" }) do
    begin(block("sh :results table " .. way, "echo b 2") .. "\n#+RESULTS:\n| a | 1 |\n" .. formula)
    run(2)
    T.eq(block("sh :results table " .. way, "echo b 2") .. "\n#+RESULTS:\n" .. rows .. formula, text())
    lacks(said(), "formula")
  end
end)

test("the question says that the file of :file is open with unsaved changes", function()
  local warning = "The file is open in Neovim with unsaved changes"
  begin(block("sh :file ob.txt", "echo new"))
  vim.fn.writefile({ "old" }, H.folder .. "/ob.txt")
  child.lua([[_G.other = vim.fn.bufadd(folder .. "/ob.txt") vim.fn.bufload(other)]])
  lacks(asked(2), warning)
  answer("n")
  child.lua([[vim.api.nvim_buf_set_lines(other, 0, -1, false, { "unsaved" })]])
  has(run(2), warning)
  T.eq({ "new" }, vim.fn.readfile(H.folder .. "/ob.txt"))
  T.eq({ "unsaved" }, child.lua([[return vim.api.nvim_buf_get_lines(other, 0, -1, false)]]))
  T.eq(true, child.lua([[return vim.bo[other].modified]]))
end)

test("lines that are cut are not cleaned", function()
  begin("")
  local function cleaned(head, body)
    child.lua([[
      vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(..., "\n"))
      local disk = require("straps-org.disk")
      _G.usual_check = _G.usual_check or disk.is_utf8
      _G.checks = 0
      disk.is_utf8 = function(line) checks = checks + 1 return usual_check(line) end
    ]], block(head, body))
    run(2)
    return child.lua([[require("straps-org.disk").is_utf8 = usual_check return checks]])
  end
  for _, case in ipairs({ { "sh", ": x" }, { "sh :results table", "| x |" }, { "sh :results list", "- x" } }) do
    local count = cleaned(case[1], "yes x | head -20000; yes e | head -20000 >&2")
    if count > 3100 then error(case[1] .. ": " .. count .. " lines were cleaned") end
    has(said(), "19000 more lines are only in the output window")
  end
  T.eq(true, cleaned("js :results value", "return 'x\\n'.repeat(20000)") < 3100)
  has(text(), "\nx\n... 19000 more lines, not written here\n")
  T.eq(true, cleaned("js :results value", "return Array(20000).fill([1])") < 3100)
  T.eq(1000, select(2, text():gsub("\n| 1 |", "")))
  cleaned("sh :results file", "yes x | head -20000")
  has(text(), "\nx\n... 19000 more lines, not written here\n")
  cleaned("sh :results table :file all.txt", "yes x | head -20000")
  T.eq(20000, #vim.fn.readfile(H.folder .. "/all.txt"))
  local lines = require("straps-org.run_result").lines
  for _, output in ipairs({ "", "\n", "a", "a\n", "a\nb", "a\nb\n", "a\n\n", "\n\n\n", "a\r\nb\r\nc" }) do
    local all = lines(output)
    for most = 1, 4 do
      local some, more = lines(output, most)
      T.eq({ vim.list_slice(all, 1, most), math.max(0, #all - most) }, { some, more })
    end
  end
end)

test("the note about modules with :stdin comes only when they are not found", function()
  local note = "modules beside the Org file are not found"
  local cases = { { "js", "console.log(require('./beside.js'))", "return require('./beside.js')" } }
  if has_python then cases[2] = { "python", "import beside; print(beside.x)", "import beside\nreturn beside.x" } end
  for _, case in ipairs(cases) do
    for index, words in ipairs({ "", " :results value" }) do
      begin(block(case[1] .. " :stdin t" .. words, case[index + 1]) .. "\n#+name: t\n| a |\n")
      vim.fn.writefile({ "module.exports = 'found'" }, H.folder .. "/beside.js")
      vim.fn.writefile({ "x = 'found'" }, H.folder .. "/beside.py")
      local shown = run(2)
      if index == 1 then
        has(shown, note)
        lacks(text(), ": found")
      else
        lacks(shown, note)
        has(text(), ": found")
      end
    end
  end
end)

test("the output window names the time, and says when a later run was stopped", function()
  begin(block("sh", "sleep 20") .. block("sh", "echo first"), "{ source = { timeout = 1 } }")
  run(2)
  local why = said()
  has(why, "sh (line 1): ")
  act("run_output", 2)
  T.eq(why, said())
  T.eq(false, child.lua("return output()"))
  run(5)
  act("run_output", 5)
  local shown = child.lua("return output()")
  T.eq(true, shown:find("sh %(line 4%) ended at %d%d:%d%d:%d%d with exit code 0\n") ~= nil)
  has(shown, "first")
  child.lua("vim.cmd('silent! only!')")
  act("run_block", 2)
  wait("return question()")
  answer("y")
  act("run_stop", 2)
  finished()
  act("run_output", 2)
  shown = child.lua("return output()")
  has(shown, "with exit code 0. This is an earlier run. The last one is sh (line 1): stopped. Its output is dropped\n")
  has(shown, "first")
  run(5)
  act("run_output", 5)
  lacks(child.lua("return output()"), "earlier run")
end)

test("the result goes to the block that ran, although an equal one stands above", function()
  local equal = block("sh", "sleep 0.2; echo a")
  begin(equal .. "\nbetween\n\n" .. equal)
  run(8)
  T.eq(equal .. "\nbetween\n\n" .. equal .. "\n#+RESULTS:\n: a\n", text())
end)

test("every line of the user stays in random files with outputs that change", function()
  local code, config = require("straps-org.run_code"), require("straps-org.config")
  local parse, source, results = require("straps-org.parse"), require("straps-org.source"), require("straps-org.run_result")
  local seed = tonumber(vim.env.SEED) or 11
  math.randomseed(seed)
  local function pick(list) return list[math.random(#list)] end
  local outputs = { "", "a\n", "a b\nc d\n", ("line\n"):rep(12), "* head\n** x\n", "x\n:end:\ny\n", "#+end_example\n#+end_quote\n#+end_note\n",
    "#+title: x\n#+TODO: A | B\n", "| a | b |\n|---+---|\n| 1 | 2 |\n", "- a\n\n- b\n  - c\n", "\n\nx\n\n\n", "#+RESULTS:\n: x\n#+name: q\n", "a\1b\255\n",
    "   \n  x\n", "[[file:x.png]]\n", "#+caption: x\ntext\n", ":PROPERTIES:\n:ID: x\n:END:\n", "|-\n- - a\n-\n+\n", "#+begin_quote\nx\n", "[fn:1] n\n" }
  local words = vim.split("file list vector table scalar verbatim raw html latex org code pp drawer link graphics output value replace append prepend", " ")
  local wraps = { "", "", "", " :wrap", " :wrap note", " :wrap quote", " :wrap example", " :wrap src sh", " :wrap export html", " :wrap comment" }
  local old = { "", ": old\n", "| old |\n", "- old\n- old\n", ":results:\nold\n:end:\n", "#+begin_example\nold\n#+end_example\n", "[[file:old.png]]\n",
    "#+begin_src sh\nold\n#+end_src\n", "#+begin_quote\nold\n#+end_quote\n", "#+begin_export html\nold\n#+end_export\n" }
  local own = { "own words\n", "- own item\n  own rest\n- own two\n", "| own | x |\n", ": own\n", "  own indented\n", "  - own deep\n", "#+begin_example\nown\n#+end_example\n",
    "#+begin_src sh\nown code\n#+end_src\n", ":own:\nown\n:end:\n", "[[file:own.png]]\n", "#+caption: own\n[[file:own2.png]]\n", "* own heading\nown below\n", "#+begin_quote\nown\n#+end_quote\n", "" }
  local kinds = { [":"] = true, ["|"] = true, ["-"] = true }
  local function lines_of(whole) return vim.split(whole, "\n", { plain = true }) end
  local function own_lines(lines) return vim.tbl_filter(function(line) return line:find("own", 1, true) ~= nil or line:find("mine", 1, true) ~= nil end, lines) end
  local function places(outline)
    local out = {}
    for index, heading in ipairs(outline.headings) do out["heading " .. index] = outline.lines[heading.row + 1] end
    for index, line in ipairs(outline.lines) do
      if line:find("own", 1, true) then
        local around = {}
        for _, node in ipairs(code.nodes(outline, parse.at(outline, index - 1))) do
          if (node.affiliated_row or node.row) < index and node.end_row >= index then around[#around + 1] = node.type end
        end
        out[line] = table.concat(around, " ")
      end
    end
    return out
  end
  local written, refused = 0, 0
  for case = 1, tonumber(vim.env.CASES) or 1500 do
    local header = ":results " .. pick(words) .. " " .. pick(words) .. pick(wraps)
    local present, first = pick(old), pick(own)
    if present ~= "" and kinds[present:sub(1, 1)] and present:sub(1, 1) == first:sub(1, 1) then first = "\n" .. first end
    if present == "" and not (first:find("^%s*own") or first:find("^%*") or first:find("^:own")) then first = "\n" .. first end
    if present:sub(1, 1) == "-" and first:sub(1, 1) == " " then first = "\n" .. first end
    if math.random(3) == 1 then first = "\n" .. first end
    local caption = pick({ "", "", "#+caption: mine\n", "#+name: mine\n" })
    local name = math.random(2) == 1 and "#+name: b\n" or ""
    local result = caption .. "#+RESULTS:" .. (name ~= "" and " b" or "") .. "\n" .. present .. first
    local item_block = name .. "#+begin_src sh " .. header .. "\necho OUT\n#+end_src\n"
    local shape = math.random(4)
    local whole = shape == 1 and name ~= "" and result .. "\n" .. item_block .. "own last\n" or shape == 2 and item_block .. first .. "own last\n"
      or "own top\n\n" .. item_block .. "\n" .. result .. "\nown last\n"
    local lines = lines_of(whole)
    local wanted, before_places
    local function state()
      local settings = config.for_lines(lines)
      local outline = parse.outline(lines, settings)
      local blocks = source.blocks(outline, settings)
      local block = vim.iter(blocks):find(function(each) return each.lines[1] == "echo OUT" end)
      return outline, settings, blocks, block
    end
    local function apply(hunk)
      local next_lines = vim.list_slice(lines, 1, hunk.first - 1)
      if hunk.new ~= "" then vim.list_extend(next_lines, lines_of(hunk.new:sub(1, -2))) end
      lines = vim.list_extend(next_lines, lines, hunk.last + 1)
    end
    local function check(what)
      local now = own_lines(lines)
      local is_joined = present:sub(1, 1) == "-" and first:find("^%s*[- ] ") ~= nil
      if not vim.deep_equal(wanted, now) or not is_joined and not vim.deep_equal(before_places, places((state()))) then
        error(("seed %d, case %d, %s\n%s\n--- became ---\n%s"):format(seed, case, what, whole, table.concat(lines, "\n")))
      end
    end
    wanted, before_places = own_lines(lines), places((state()))
    for _ = 1, 4 do
      local outline, settings, blocks, block = state()
      local item = code.build(block, blocks, outline, "/tmp/a.org", code.names())
      if not item.problem then
        local output = pick(outputs)
        local value = item.words.type == "file" and { kind = "file", link = "[[file:new.png]]" } or results.read(item, output)
        local hunk = results.write(outline, settings, item, block, value)
        if hunk then
          written = written + 1
          apply(hunk)
          check(vim.inspect(output))
        else
          refused = refused + 1
        end
      end
    end
    local outline, _, _, block = state()
    local hunk = results.removal(outline, block)
    if hunk then
      apply(hunk)
      check("removal")
    end
  end
  T.eq(true, written > refused)
  if vim.env.CASES then print(("written %d, refused %d"):format(written, refused)) end
end)

child.stop()
H = dofile(here .. "/org.lua").start(T, 110, 45)
child, test = H.child, H.test

local function classifier_test(name, body, steps)
  if not vim.uv.fs_stat(classifier .. "/lua/straps_classifier/entries.lua") then
    return T.test(name, function() T.leave_out("set STRAPS_CLASSIFIER to the folder of straps-classifier") end)
  end
  guard_test(name, body, function()
    child.lua(dofile(here .. "/classifier_child.lua"))
    child.lua([[
      _G.plugin, _G.best = require("straps_classifier"), require("straps_classifier.best_effort")
      _G.effective, _G.stand_in = _G.effective or plugin.effective, _G.stand_in or best.verdict
      _G.verdict, _G.verdicts, _G.waits.short, plugin.effective, plugin.installed, best.verdict = { "ask", "it changes files" }, 0, { 400 }, _G.effective, true, _G.stand_in
    ]])
    steps()
  end, true)
end

classifier_test("your yes to a block also answers an objection of straps-classifier", "echo ran > ran", function()
  begin_run("")
  finished()
  T.eq(true, made("ran"))
  T.eq({ 0, 1, 0 }, child.lua("return { _G.most, _G.verdicts, grants() }"))
  T.eq({ 1, 0 }, child.lua("return allowances()"))
end)

classifier_test("a refusal of straps-classifier stops a block that you approved", "echo ran > ran", function()
  child.lua("_G.verdict = { 'deny', 'not this one' }")
  begin_run("")
  finished()
  T.eq(false, made("ran"))
  has(said(), "classifier: not this one")
  T.eq({ 0, 1 }, child.lua("return { _G.most, _G.verdicts }"))
  T.eq({ 1, 0 }, child.lua("return allowances()"))
end)

classifier_test("an objection that needs your own answer still asks about a block that you approved", "echo ran > ran", function()
  child.lua("_G.verdict = { 'ask', 'it names a control', true }")
  begin_run("")
  T.eq(true, wait("return #review.entries() == 1", 2000))
  T.eq(false, made("ran"))
  T.eq({ true }, yes())
  finished()
  T.eq(true, made("ran"))
end)

classifier_test("with a straps-classifier that cannot take an approval, an objection asks as before", "echo ran > ran", function()
  child.lua("entries.approve_call = nil")
  begin_run("")
  T.eq(true, wait("return #review.entries() == 1", 2000))
  T.eq(false, made("ran"))
  T.eq({ true }, yes())
  finished()
  T.eq(true, made("ran"))
end)

classifier_test("with a straps-classifier that is not set up, a block asks for no approval", "echo ran > ran", function()
  child.lua("plugin.installed = false")
  begin_run("")
  T.eq(true, wait("return #review.entries() == 1", 2000))
  T.eq(0, child.lua("return #_G.approved"))
  T.eq({ true }, yes())
  finished()
  T.eq(true, made("ran"))
end)

classifier_test("a block that you stop while straps-classifier assesses it runs when you start it again, and the first assessment asks nothing later", "echo ran >> ran", function()
  child.lua([[
    _G.returned = 0
    best.verdict = function(_, _, ctx)
      _G.verdicts = _G.verdicts + 1
      if _G.verdicts == 1 then ctx.await(function(resolve) vim.defer_fn(resolve, 1500) end) end
      _G.returned = _G.returned + 1
      return "ask", "it changes files"
    end
  ]])
  begin_run("")
  T.eq(true, wait("return _G.verdicts == 1", 2000))
  act("run_stop", 2)
  finished()
  T.eq(false, made("ran"))
  begin_run("")
  finished()
  T.eq(true, wait("return _G.returned == 2", 4000))
  child.lua("vim.wait(300)")
  T.eq({ 0, 2, 0 }, child.lua("return { _G.most, _G.verdicts, grants() }"))
  T.eq({ 2, 0 }, child.lua("return allowances()"))
  T.eq({ "ran" }, vim.fn.readfile(H.folder .. "/ran"))
end)

classifier_test("a block that you approved ends as blocked when straps-classifier raises an error", "echo ran > ran", function()
  child.lua([[best.verdict = function() _G.verdicts = _G.verdicts + 1 error("boom") end]])
  begin_run("")
  finished()
  T.eq(false, made("ran"))
  has(said(), "blocked by hook.guard.classifier")
  T.eq({ 1, 0 }, child.lua("return allowances()"))
  T.eq(false, child.lua("return is_running()"))
end)

classifier_test("a block that you approved runs over an objection while straps-classifier counts you as away", "echo ran > ran", function()
  child.lua([[plugin.effective = function()
    local now = _G.effective()
    now.best_effort.unattended = true
    return now
  end]])
  begin_run("")
  finished()
  T.eq(true, made("ran"))
  T.eq({ 0, 1 }, child.lua("return { _G.most, _G.verdicts }"))
end)

classifier_test("a block ends with its result when the function that removes the approval fails or is no function", "echo ran", function()
  child.lua("local set = entries.approve_call function entries.approve_call(...) set(...) return function() error('no removal') end end")
  begin_run("")
  finished()
  T.eq({ 1, false }, { select(2, text():gsub(": ran", "")), child.lua("return is_running()") })
  lacks(said(), "no removal")
  child.lua("local set = _G.approve_call function entries.approve_call(...) set(...) return true end")
  begin_run("")
  finished()
  T.eq({ 1, false }, { select(2, text():gsub(": ran", "")), child.lua("return is_running()") })
  T.eq(2, child.lua("return _G.verdicts"))
end)

classifier_test("a block that fails before Straps asks leaves no approval", "echo ran > ran", function()
  child.lua([[registry.define({ name = "tool.bash", kind = "tool", source = "return function() return 'other' end", capability = "exec" },
    { scope = vim.fn.bufnr("a.org") })]])
  begin_run("")
  finished()
  T.eq(false, made("ran"))
  T.eq({ 1, 0 }, child.lua("return allowances()"))
  T.eq(0, child.lua("return _G.verdicts"))
end)

classifier_test("a stop while an earlier guard waits removes the approval at once", "echo ran > ran", function()
  begin_run("longwait")
  T.eq({ 1, 1 }, child.lua("vim.wait(100) return allowances()"))
  act("run_stop", 2)
  T.eq({ 1, 0 }, child.lua("return allowances()"))
  T.eq(true, wait("return _G.seen_grants.waited ~= nil", 4000))
  child.lua("vim.wait(300)")
  T.eq(false, made("ran"))
end)

classifier_test("after a stop, a guard that returns later does not bring the block to straps-classifier", "echo ran > ran", function()
  begin_run("short")
  child.lua("vim.wait(100)")
  act("run_stop", 2)
  T.eq(true, wait("return _G.seen_grants.waited ~= nil", 4000))
  child.lua("vim.wait(300)")
  T.eq({ 0, 0 }, child.lua("return { _G.verdicts, _G.most }"))
  T.eq(false, made("ran"))
end)

child.stop()
