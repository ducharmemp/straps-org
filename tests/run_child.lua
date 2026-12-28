local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local root = vim.fs.dirname(here)
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(root), "straps")
if not vim.uv.fs_stat(straps .. "/lua/straps/init.lua") then error("set STRAPS to the folder of straps") end
local FOLDERS = { HOME = "home", XDG_CONFIG_HOME = "config", XDG_DATA_HOME = "data", XDG_STATE_HOME = "state", XDG_CACHE_HOME = "cache",
  XDG_RUNTIME_DIR = "run", XDG_CONFIG_DIRS = "system/config", XDG_DATA_DIRS = "system/data", TMPDIR = "tmp" }
local LONGEST = 25

local INIT = [==[
local root, straps, folder = ROOT, STRAPS, FOLDER
_G.folder = folder
for _, name in ipairs({ "data", "state", "cache", "config" }) do
  assert(vim.startswith(vim.fn.stdpath(name), folder .. "/"), name .. " is not private")
end
vim.opt.runtimepath:prepend(straps)
vim.opt.runtimepath:prepend(root)
vim.o.swapfile = false
local system = vim.system
vim.system = function(command, ...)
  if command[1]:find("curl") then error("a test must not send a request") end
  return system(command, ...)
end
local function log(name, value)
  local file = assert(io.open(folder .. "/" .. name, "a"))
  file:write(vim.json.encode(value) .. "\n")
  file:close()
end
_G.log = log
_G.control = dofile(folder .. "/control.lua")
local away, stopped = {}, {}
_G.classifier_stops = function(session) stopped[session] = true end
local function root_of(session)
  while session and vim.b[session].straps_parent do session = vim.b[session].straps_parent end
  return session
end
_G.phone = control.phone
require("straps.relay").set({ active = function() return _G.phone == true end, message = function() end,
  prompt = function(_, spec, answer)
    log("phone", { kind = spec.kind, text = spec.text })
    if control.answer then vim.defer_fn(function() control.answer(answer, spec) end, 10) end
    return function() end
  end })
local questions, waiting = require("straps.questions"), {}
local ask = questions.ask
questions.ask = function(input, ctx)
  if away[root_of(ctx.bufnr)] then return "the user is away and cannot answer. Decide yourself" end
  local register = ctx.on_cancel
  ctx.on_cancel = function(handler)
    waiting[#waiting + 1] = handler
    return register(handler)
  end
  return ask(input, ctx)
end
local function decline()
  for _, handler in ipairs(waiting) do handler() end
  waiting = {}
  local review = require("straps.permission_review")
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.b[buf].straps_session then for _, each in ipairs(review.requests(buf)) do review.answer(each.id, "no") end end
  end
end
if control.real then
  vim.opt.runtimepath:prepend(CLASSIFIER)
elseif control.classifier ~= false then
  package.loaded["straps_classifier"] = {
    installed = true, effective = function() return { best_effort = control.best_effort or { auto = true } } end,
    status = function() return vim.tbl_extend("force", { model = "judge", api_key = true, adapter = "stub" }, control.status or {}) end,
  }
  package.loaded["straps_classifier.presence"] = {
    set = function(session, is_away)
      away[root_of(session)] = is_away
      log("presence", is_away)
      if is_away and control.declines ~= false then vim.uv.new_timer():start(0, 20, vim.schedule_wrap(decline)) end
    end,
    away = function(session) return away[root_of(session)] == true end,
  }
  package.loaded["straps_classifier.entries"] = { braked = function(session) return stopped[root_of(session)] == true end }
end
if control.real then
  local best, presence = require("straps_classifier.best_effort"), require("straps_classifier.presence")
  local set = presence.set
  presence.set = function(session, is_away)
    set(session, is_away)
    log("presence", is_away)
  end
  best.verdict = function(name, input) return control.real(name, input) end
end
local model = { context = 32000, max_output = 4096 }
require("straps").setup({ session_dir = folder .. "/sessions", provider = "anthropic", model = "fixture", gzip = false,
  models = { vim.tbl_extend("force", { id = "fixture" }, model), vim.tbl_extend("force", { id = "small" }, model) } })
require("straps-org").setup(vim.tbl_extend("force", { files = { folder .. "/org" }, notes = folder .. "/org/notes.org",
  notebooks = folder .. "/books", agents = { models = { "small" } } }, control.options or {}))
local registry, state = require("straps.registry"), require("straps.state")
_G.registry, _G.state, _G.loop, _G.sessions = registry, state, require("straps.loop"), require("straps-org.sessions")
_G.records, _G.schedule, _G.unattended = require("straps-org.records"), require("straps-org.schedule"), require("straps-org.unattended")
local function define(name, kind, source, more)
  registry.define(vim.tbl_extend("force", { name = name, kind = kind, source = source }, more or {}), { scope = "global" })
end
define("fn.provider", "fn", "return function(request, ctx) return _G.reply(request, ctx) end")
define("fn.anthropic_api_key", "fn", "return function() return 'fixture', 'env' end")
define("tool.wait", "tool", "return function(input, ctx) _G.hold(ctx, input.time) return 'done' end", { capability = "read" })
if control.real then
  require("straps_classifier").setup(control.setup)
  local usual = require("straps_classifier").status
  require("straps_classifier").status = function() return vim.tbl_extend("force", usual(), { model = "judge", api_key = true }) end
end
if control.confirm then define("hook.confirm", "hook", control.confirm) end
function _G.hold(ctx, time)
  ctx.await(function(done)
    local is_done = false
    local function once()
      if is_done then return end
      is_done = true
      done()
    end
    ctx.on_cancel(once)
    if time then vim.defer_fn(once, time) end
  end)
end
local function revision_of(path, id)
  local address = require("straps-org.address")
  local outline = require("straps-org.index").read(path).outline
  local all = address.revisions(outline, address.ids(outline)[id][1])
  return table.concat(vim.tbl_map(function(part) return all[part]:sub(1, 6) end, { "heading", "metadata", "body", "subtree" }), ".")
end
_G.skipped, _G.looks = 0, 0
local elapsed = unattended.elapsed
unattended.elapsed = function()
  looks = looks + 1
  return elapsed() + skipped
end
local function after_looks(run)
  local from = looks
  local function again()
    if looks < from + 3 then return vim.defer_fn(again, 10) end
    run()
  end
  again()
end
function _G.skip(seconds, run)
  after_looks(function()
    skipped = skipped + seconds
    if run then after_looks(run) end
  end)
end
function _G.when_ended(session, run)
  local function again()
    local record = records.of_session(session)
    if record and record.has_ended then return run() end
    vim.defer_fn(again, 10)
  end
  again()
end
function _G.when_child_ends(run)
  vim.api.nvim_create_autocmd("User", { pattern = "StrapsRunEnd", callback = function(event)
    if not vim.b[event.data.bufnr].straps_parent then return end
    log("child_ends", event.data.bufnr)
    if run then run(event.data.bufnr) end
    return true
  end })
end
function _G.say_to(session)
  state.seed_user(session, "More.")
  loop.start(session)
end
function _G.start_child(ctx, text, tools)
  local child = state.new_session({ subagent = true })
  vim.b[child].straps_parent = ctx.bufnr
  registry.ensure_scope(child, ctx.bufnr)
  sessions.allow(child, tools or {})
  state.seed_user(child, text or "Look into it.")
  loop.start(child)
  return child
end
function _G.open_elsewhere(is_unsaved)
  local place = folder .. "/state/nvim/straps-org/open/" .. control.other .. ".json"
  vim.fn.mkdir(vim.fs.dirname(place), "p")
  vim.fn.writefile({ vim.json.encode({ pid = control.other, server = "", unsaved = is_unsaved and { folder .. "/org/a.org" }
    or {} }) }, place)
end
function _G.act(name, id)
  local actions, is_read = require("straps-org.actions"), nil
  require("straps-org.index").refresh(function() is_read = true end)
  assert(vim.wait(5000, function() return is_read end, 5), "the files were not read")
  vim.cmd("edit " .. folder .. "/org/a.org | setfiletype org")
  vim.fn.search("^:ID: " .. id .. "$")
  actions.guard(function() actions.by_name[name].run(actions.context()) end)
end
function _G.object(ctx, name)
  local relay = require("straps.relay")
  local answer = relay.confirm(ctx, function() return "no" end, name, "the text of the call", "yes", "no")
  return answer == 1 or answer == "yes", "classifier: objected; the user declined the call"
end
local replies, count = control.replies or {}, 0
function _G.reply(request, ctx)
  if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  local content = request.messages[#request.messages].content
  local texts = {}
  for _, part in ipairs(type(content) == "string" and { { text = content } } or content) do
    texts[#texts + 1] = part.text or part.content
  end
  log("requests", { texts = texts, model = require("straps-org.sessions").model(ctx.bufnr), cwd = vim.fn.getcwd(),
    is_child = vim.b[ctx.bufnr].straps_parent ~= nil })
  local list = vim.b[ctx.bufnr].straps_parent and control.child_replies or replies
  local next_one = table.remove(list, 1) or { text = "end" }
  if next_one.run then next_one.run(ctx) end
  if next_one.hold then
    hold(ctx, next_one.hold)
    if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  end
  if next_one.fail then error("the provider failed", 0) end
  local out = { { type = "text", text = next_one.text or "working" } }
  for _, call in ipairs(next_one.calls or {}) do
    count = count + 1
    local input = call[2] or vim.empty_dict()
    if input.at and not input.revision then input.revision = revision_of(input.file, input.at:sub(4)) end
    out[#out + 1] = { type = "tool_use", id = "t" .. count, name = call[1], input = input }
  end
  return { content = out, stop_reason = next_one.calls and "tool_use" or "end_turn",
    usage = { input_tokens = 30, cache_read_input_tokens = 0, cache_creation_input_tokens = 0, output_tokens = 5 } }
end
require("straps-org.timer").starts_runs = function() return control.timer ~= false end
unattended.LOOK, unattended.LEAVE = 20, 10
for name, value in pairs(control.limits or {}) do unattended[name] = value end
if control.before then control.before() end
]==]

local NOTIFY = [[#!SHELL
printf '%s\n' "$*" >> "$STUBS/notices"
exit 0
]]

local SYSTEMCTL = [[#!SHELL
printf '%s\n' "$*" >> "$STUBS/systemctl"
exit 0
]]

local APPROVE = [==[
local index, agents = require("straps-org.index"), require("straps-org.agents")
local is_read
index.refresh(function() is_read = true end)
assert(vim.wait(5000, function() return is_read end, 5), "the files were not read")
for _, id in ipairs(_G.wanted) do
  local place = assert(index.find_id(id)[1], "no heading has the ID " .. id)
  local view = agents.steps.inspect(agents.steps.target(place.path, { id = id }))
  assert(view.scheduled, "the heading is not scheduled")
  local refusal = require("straps-org.approval").refusal(view)
  assert(not refusal, refusal)
  assert(require("straps-org.approval").save(view))
  assert(require("straps-org.schedule").approve(view.scheduled))
end
]==]

local M = { classifier = vim.env.STRAPS_CLASSIFIER or vim.fs.joinpath(vim.fs.dirname(root), "straps-classifier") }

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
end

local function read(path)
  local file = io.open(path, "rb")
  local text = file and file:read("*a")
  if file then file:close() end
  return text
end

function M.begin()
  local folder = vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. vim.fs.basename(vim.fn.tempname())
  local R = { folder = folder, env = { PATH = folder .. "/bin", STUBS = folder .. "/stubs", TERM = "dumb", DISPLAY = "",
    WAYLAND_DISPLAY = "",
    NVIM_LOG_FILE = folder .. "/nvim.log" } }
  for name, place in pairs(FOLDERS) do
    R.env[name] = folder .. "/" .. place
    vim.fn.mkdir(R.env[name], "p", "0700")
  end
  for _, each in ipairs({ "bin", "stubs", "org", "books", "sessions", "project" }) do vim.fn.mkdir(folder .. "/" .. each, "p") end
  for _, name in ipairs({ "sh", "bash", "cat", "sleep" }) do assert(vim.uv.fs_symlink(vim.fn.exepath(name), folder .. "/bin/" .. name)) end
  write(folder .. "/bin/notify-send", (NOTIFY:gsub("SHELL", function() return vim.fn.exepath("sh") end)))
  vim.uv.fs_chmod(folder .. "/bin/notify-send", 493)
  function R.with_systemctl()
    write(folder .. "/bin/systemctl", (SYSTEMCTL:gsub("SHELL", function() return vim.fn.exepath("sh") end)))
    vim.uv.fs_chmod(folder .. "/bin/systemctl", 493)
  end
  write(folder .. "/init.lua", (INIT:gsub("ROOT, STRAPS, FOLDER", function() return ("%q, %q, %q"):format(root, straps, folder) end, 1)
    :gsub("CLASSIFIER", function() return ("%q"):format(M.classifier) end)))

  function R.put(name, text) write(folder .. "/" .. name, text) end
  function R.get(name) return read(folder .. "/" .. name) end
  function R.control(text) R.put("control.lua", "local folder = _G.folder\nreturn " .. (text or "{}")) end
  function R.start(code, cwd)
    R.put("code.lua", code)
    for name in pairs(FOLDERS) do assert(vim.startswith(R.env[name], folder .. "/"), name .. " is not private") end
    return vim.system({ vim.v.progpath, "--headless", "-u", folder .. "/init.lua", "-n", "-i", "NONE",
      "-c", "luafile " .. folder .. "/code.lua" }, { env = R.env, clear_env = true, cwd = cwd or folder .. "/project", text = true,
      timeout = LONGEST * 1000 })
  end
  function R.run(code, cwd)
    local result = R.start(code, cwd):wait()
    if result.code ~= 0 then error(("the process ended with code %d: %s"):format(result.code, result.stderr), 2) end
    return result
  end
  function R.approve(...)
    local ids = select("#", ...) > 0 and { ... } or { "week" }
    R.run(("local ok, problem = xpcall(function() _G.wanted = %s %s end, debug.traceback) "):format(vim.inspect(ids), APPROVE)
      .. "if not ok then io.stderr:write(tostring(problem)) vim.cmd('cquit 3') end vim.cmd('qall!')")
  end
  function R.go() return R.run("require('straps-org.unattended').run()", folder) end
  function R.begin()
    local process = R.start("require('straps-org.unattended').run()", folder)
    if not vim.wait(LONGEST * 1000, function() return #R.lines("requests") > 0 end, 10) then
      process:kill("sigkill")
      error("the run did not begin", 2)
    end
    return process
  end
  function R.check() return R.run("require('straps-org.schedule').check()", folder) end
  function R.trust_project(text)
    R.put("project/.straps.lua", text)
    R.put("data/nvim/straps/trusted.json", vim.json.encode({ [folder .. "/project/.straps.lua"] = vim.fn.sha256(text) }))
  end
  function R.lines(name)
    local out = {}
    for line in (R.get(name) or ""):gmatch("[^\n]+") do out[#out + 1] = vim.json.decode(line) end
    return out
  end
  function R.notices() return R.get("stubs/notices") or "" end
  function R.saved()
    local out = { reports = {}, told = {} }
    for name in vim.fs.dir(folder .. "/state/nvim/straps-org/schedule") do
      local text = read(folder .. "/state/nvim/straps-org/schedule/" .. name)
      if name:find("%.report$") then out.reports[#out.reports + 1] = vim.json.decode(text)
      elseif name:find("%.told$") then out.told[#out.told + 1] = name:match("%.([%w_]+)%.told$")
      elseif name:find("%.claim$") then out.claims = (out.claims or 0) + 1
      elseif name:find("^%x+%.json$") then
        local value = vim.json.decode(text)
        out[value.id or name] = value
      end
    end
    table.sort(out.told)
    return out
  end
  R.control()
  return R
end

function M.task(fields)
  fields = fields or {}
  local id = fields.id or "week"
  local out = { ("* %s %s"):format(fields.state or "TODO", fields.title or "Summarize the week"),
    "SCHEDULED: <" .. (fields.date or "2026-01-05 Mon 03:00 ++1w") .. ">", ":PROPERTIES:", ":ID: " .. id,
    ":TOOLS: " .. (fields.tools or "read edit exec lua"), ":MODEL: small", ":BUDGET: " .. (fields.budget or 50000),
    ":AUTOSTART: " .. (fields.value or "unattended") }
  vim.list_extend(out, fields.more or {})
  vim.list_extend(out, { ":END:", fields.text or "Write five lines." })
  return table.concat(out, "\n") .. "\n"
end

function M.finishes(id, note)
  return ('{ calls = { { "org_update", { file = folder .. "/org/a.org", at = "id:%s", state = "DONE", note = "%s" } } } }'):format(
    id or "week", note or "Five lines")
end

return M
