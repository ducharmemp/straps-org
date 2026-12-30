local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))), "straps")
if not vim.uv.fs_stat(straps .. "/lua/straps/init.lua") then error("set STRAPS to the folder of straps") end

local PREPARE = [==[
local straps, folder, options = ...
vim.env.HOME, vim.env.XDG_RUNTIME_DIR, vim.env.TMPDIR = folder .. "/home", folder .. "/run", folder .. "/tmp"
for _, each in ipairs({ "/home", "/run", "/tmp", "/org", "/books", "/sessions", "/other" }) do vim.fn.mkdir(folder .. each, "p") end
for _, name in ipairs({ "data", "state", "cache", "config" }) do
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
local model = { context = 32000, max_output = 4096 }
require("straps").setup({ session_dir = folder .. "/sessions", provider = "anthropic", model = "fixture", gzip = false,
  models = { vim.tbl_extend("force", { id = "fixture" }, model), vim.tbl_extend("force", { id = "small" }, model) } })
require("straps-org").setup({ files = { folder .. "/org" }, notes = folder .. "/org/notes.org", notebooks = folder .. "/books",
  prefix = ",", todo = options.todo, agents = { models = { "small" }, states = options.states } })
_G.registry, _G.loop, _G.state = require("straps.registry"), require("straps.loop"), require("straps.state")
_G.sessions, _G.records, _G.agents = require("straps-org.sessions"), require("straps-org.records"), require("straps-org.agents")
_G.actions, _G.edit, _G.index = require("straps-org.actions"), require("straps-org.edit"), require("straps-org.index")
_G.plan = require("straps-org.plan")
agents.QUIET, agents.STANDS = 20, 20
plan.PAUSE, plan.LOOK, plan.TELL = options.PAUSE or 40, options.LOOK or 15, options.TELL or 60000
_G.requests, _G.replies, _G.held = {}, {}, {}
local function define(name, kind, source, more)
  registry.define(vim.tbl_extend("force", { name = name, kind = kind, source = source }, more or {}), { scope = "global" })
end
define("fn.provider", "fn", "return function(request, ctx) return _G.reply(request, ctx) end")
define("fn.anthropic_api_key", "fn", "return function() return 'fixture', 'env' end")
define("hook.confirm", "hook", "return function() return true end")
if options.classifier then
  define("hook.guard.wait_test", "hook", [=[return function(op, name, _, given)
    if op == "before" and name == "bash" and _G.guard_wait then
      given.await(function(resolve) vim.defer_fn(function() resolve() end, _G.guard_wait) end)
    end
    return true
  end]=])
  vim.opt.runtimepath:prepend(options.classifier)
  require("straps_classifier").setup({ models = { typesafe = "judge" }, best_effort = { enabled = true, acknowledge_risk = true,
    disclosure_approved = true, auto = true, second_judge = false, adapter = { name = "typesafe", votes = 1 } } })
  _G.verdict, _G.verdicts = { "ok", "fine" }, 0
  require("straps_classifier.best_effort").verdict = function(name)
    if name ~= "bash" then return "ok", "fine" end
    _G.verdicts = _G.verdicts + 1
    return _G.verdict[1], _G.verdict[2], nil, _G.verdict[3]
  end
end
define("tool.wait", "tool", "return function(input, ctx) _G.hold(ctx) return 'done' end", { capability = "read" })
function _G.hold(ctx)
  ctx.await(function(done)
    _G.held[ctx.bufnr] = function() _G.held[ctx.bufnr] = nil done() end
    ctx.on_cancel(function() _G.held[ctx.bufnr] = nil done() end)
  end)
end
local function revision_of(path, at)
  local address = require("straps-org.address")
  local outline = index.read(path).outline
  local found, all, out = address.ids(outline)[at:sub(4)][1], nil, {}
  all = address.revisions(outline, found)
  for position, part in ipairs({ "heading", "metadata", "body", "subtree" }) do out[position] = all[part]:sub(1, 6) end
  return table.concat(out, ".")
end
function _G.reply(request, ctx)
  if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  local id = sessions.heading_id(ctx.bufnr)
  local content = request.messages[#request.messages].content
  table.insert(_G.requests, { session = ctx.bufnr, id = id, messages = request.messages, model = ctx.model,
    text = type(content) == "string" and content or content[#content].text })
  local list = _G.replies[id or ctx.bufnr] or {}
  local next_one = table.remove(list, 1) or { text = "end" }
  if next_one.hold then
    hold(ctx)
    if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  end
  if next_one.run then loadstring(next_one.run)(ctx) end
  if next_one.fail then error("the provider failed", 0) end
  for _, call in ipairs(next_one.calls or {}) do
    if call[1] == "org_update" and not call[2].revision then call[2].revision = revision_of(call[2].file, call[2].at) end
  end
  local out = { { type = "text", text = next_one.text or "working" } }
  for index, call in ipairs(next_one.calls or {}) do
    out[#out + 1] = { type = "tool_use", id = ("t%d_%d"):format(#_G.requests, index), name = call[1], input = call[2] or vim.empty_dict() }
  end
  local usage = next_one.usage or { 30, 5 }
  return { content = out, stop_reason = next_one.calls and "tool_use" or "end_turn",
    usage = { input_tokens = usage[1], cache_read_input_tokens = 0, cache_creation_input_tokens = 0, output_tokens = usage[2] } }
end
function _G.child_of(session, text)
  local child = state.new_session({ subagent = true })
  vim.b[child].straps_parent = session
  registry.ensure_scope(child, session)
  if text then state.seed_user(child, text) end
  return child
end
function _G.act(name) return actions.guard(function() actions.by_name[name].run(actions.context()) end) end
function _G.idle()
  return vim.wait(4000, function()
    return vim.iter(records.all()):all(function(record) return not record.is_busy and not loop.running(record.session) end)
  end, 5)
end
function _G.asked()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local config = vim.api.nvim_win_get_config(win)
    if config.relative ~= "" and config.zindex == 70 then return win, config end
  end
end
function _G.let_go() for _, each in pairs(vim.tbl_extend("force", {}, held)) do each() end end
function _G.shown_at(id)
  local status = plan.status()
  local each = status and status.shown[id]
  return each and each.front .. each.title .. each.back or nil
end
local is_ready
index.refresh(function() is_ready = true end)
vim.wait(2000, function() return is_ready end, 1)
]==]

local M = {}

function M.begin(options)
  options = options or {}
  local start = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start
  local child = start(options.width or 110, options.height or 40, options.shows_messages)
  local folder = options.folder or vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. vim.fs.basename(vim.fn.tempname())
  child.lua(PREPARE, straps, folder, { states = options.states, todo = options.todo, PAUSE = options.PAUSE, LOOK = options.LOOK,
    TELL = options.TELL, classifier = options.classifier })
  local N = { child = child, folder = folder, lua = child.lua, told = {} }

  function N.put(name, text) vim.fn.writefile(vim.split(text, "\n"), folder .. "/" .. name) end
  function N.get(name) return table.concat(vim.fn.readfile(folder .. "/" .. name), "\n") end
  function N.open(name, text, line)
    if text then N.put(name, text) end
    child.lua([[
      vim.cmd("silent! only! | silent edit! " .. vim.fn.fnameescape((...)))
      vim.bo.filetype = "org"
      vim.cmd("runtime ftplugin/org.lua")
      require("straps-org.index").fresh((...))
    ]], folder .. "/" .. name)
    child.at(line or 1)
  end
  function N.act(name) child.lua("act(...)", name) end
  function N.health()
    return child.lua([[
      vim.cmd("checkhealth straps-org")
      vim.wait(5000, function() return vim.bo.filetype == "checkhealth" end, 5)
      return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    ]])
  end
  function N.to(id)
    child.lua([[
      for row, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
        if line == ":ID: " .. ... then return vim.api.nvim_win_set_cursor(0, { row - 1, 0 }) end
      end
      error("no heading has the ID " .. ...)
    ]], id)
  end
  function N.question()
    return child.lua([[
      local win = asked()
      return win and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n") or false
    ]])
  end
  function N.wait(code, ...)
    local ok = child.lua("local test = loadstring((...)) local rest = { select(2, ...) } "
      .. "return vim.wait(4000, function() return test(unpack(rest)) end, 5)", code, ...)
    if ok then return end
    local status = child.lua("return vim.inspect(plan.status())")
    error(("nothing came of %s\n%s\n%s"):format(code, status, vim.inspect(N.notices())), 2)
  end
  function N.ready() N.wait("local win, config = asked() return win ~= nil and #(config.footer or {}) > 1") end
  function N.key(key)
    N.ready()
    child.keys(key)
    child.settle()
  end
  function N.yes()
    for _ = 1, 300 do
      N.ready()
      local is_whole = child.lua("return vim.wait(150, function() return vim.inspect(select(2, asked()).footer):find('show the rest', 1, true) == nil end, 5)")
      N.key("y")
      if is_whole then return end
    end
    error("the text of the question has no end")
  end
  function N.notices()
    vim.list_extend(N.told, child.notices())
    return N.told
  end
  function N.saw(text)
    for _ = 1, 100 do
      for index, each in ipairs(N.notices()) do if each:find(text, 1, true) then return table.remove(N.told, index) end end
      child.lua("vim.wait(20)")
    end
    error(("no message has %q: %s"):format(text, vim.inspect(N.told)), 2)
  end
  function N.shows(id, text)
    local ok = child.lua("local id, text = ... return vim.wait(4000, function() return shown_at(id) == text end, 5)", id, text)
    if not ok then
      error(("%s shows %s and not %q\n%s"):format(id, vim.inspect(child.lua("return shown_at(...)", id)), text, vim.inspect(N.notices())), 2)
    end
  end
  function N.set(id, state)
    N.to(id)
    N.lua("local name = ... actions.guard(function() actions.by_name.state.run(actions.context(), name) end) vim.cmd('silent write')", state)
  end
  function N.type(from, to)
    N.lua([[
      local from, to = ...
      local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      for row, line in ipairs(lines) do
        if line == from then
          vim.api.nvim_buf_set_lines(0, row - 1, row, false, to and vim.split(to, "\n") or {})
          return vim.cmd("silent write")
        end
      end
      error("no line is " .. from)
    ]], from, to)
  end
  function N.play(id, list) child.lua("local id, list = ... replies[id] = list", id, list) end
  function N.started(id)
    N.wait("local id = ... return plan.status() ~= nil and plan.status().current == id and agents.of(id) ~= nil", id)
  end
  function N.holds() N.wait("return next(held) ~= nil") end
  function N.idle() if not child.lua("return idle()") then error("the agents do not end", 2) end end
  function N.over() N.wait("return plan.status() == nil") end
  function N.clear()
    N.lua([=[
      if plan.status() then plan.stop() end
      let_go()
      for _, record in ipairs(records.all()) do sessions.stop(record.session) end
      if asked() then vim.api.nvim_win_close(asked(), true) end
      vim.wait(20)
      idle()
      for _, record in ipairs(records.all()) do records.close(record.session) end
      requests, replies, held = {}, {}, {}
      vim.cmd("cd " .. folder)
      vim.cmd("silent! only! | enew!")
    ]=])
    child.keys("<C-\\><C-n>")
    child.notices()
    N.told = {}
  end
  return N
end

local function heading(each)
  local out = { ("%s %s %s"):format(each.stars or "*", each.state or "TODO", each.title), ":PROPERTIES:" }
  if each.id then out[#out + 1] = ":ID: " .. each.id end
  if each.budget ~= false then out[#out + 1] = ":BUDGET: " .. (each.budget or 1000) end
  if each.depends then out[#out + 1] = ":DEPENDS: " .. each.depends end
  for _, line in ipairs(each.more or {}) do out[#out + 1] = line end
  out[#out + 1] = ":END:"
  vim.list_extend(out, each.text or { "Text of " .. each.title .. "." })
  return table.concat(out, "\n")
end

function M.text(list) return table.concat(vim.tbl_map(function(each) return type(each) == "table" and heading(each) or each end, list), "\n") end

function M.done(path, id, state)
  return { { calls = { { "org_update", { file = path, at = "id:" .. id, state = state or "DONE" } } } }, {} }
end

return M
