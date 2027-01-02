local messages = require("straps-org.messages")

local M = {}
local api = vim.api

local SENTENCE = "This session works on the Org heading with the ID %s."
local CHECK_EVERY = 5000
local CANCELLED = { ["[straps] run cancelled (:StrapsStop)"] = true, ["[straps] run cancelled by the provider"] = true }
local WAKES = 5
local CATEGORIES = { "read", "define", "agent_tool", "edit", "delete", "exec", "lua", "net", "spawn" }
local NEEDED = {
  ["straps.registry"] = { "define", "define_default", "get", "try_call", "scope_parent", "set_active_scope", "guard_entries", "guards_frozen" },
  ["straps.state"] = { "new_session", "seed_user", "parse", "list_blocks", "last_user_text", "ensure_trailing_user", "session_title",
    "session_dir",    "set_session_title", "set_session_pin", "session_meta_path" },
  ["straps.loop"] = { "start", "stop", "user_stop", "running", "can_start", "steer", "user_activity" },
  ["straps.ui"] = { "load_registries", "show_session", "session_label" },
  ["straps.provider"] = { "resolve_provider", "resolve_model", "model_entry" },
  ["straps.provenance"] = { "start" },
  ["straps.permission_review"] = { "requests", "answer", "review_or_notify" },
  ["straps.attention"] = { "waiting", "wait_ms", "prompt" },
  ["straps.dock"] = { "confirm" },
}

local connected, complete = false, false

M.MISSING = "Straps is missing or too old. :checkhealth straps-org says what is missing"

local tell
local parents, created, refused, prompts = {}, {}, {}, {}
local guards, results, starts = {}, {}, {}
local followers, runs, timer = {}, {}, nil
local busy, around, ends, paused_by, notices = {}, {}, {}, {}, {}
local CHANGES_TEXT = { edit = true, delete = true, lua = true, define = true, unknown = true }

local function straps(name) return require("straps." .. name) end


local function is_session(session)
  return type(session) == "number" and api.nvim_buf_is_valid(session) and vim.b[session].straps_session == true
end

local function missing_in(name)
  local ok, module = pcall(require, name)
  local out = {}
  for _, each in ipairs(NEEDED[name]) do
    if not ok or type(module) ~= "table" or not vim.is_callable(module[each]) then out[#out + 1] = name .. "." .. each end
  end
  return out
end

function M.available()
  if complete then return true end
  local missing = {}
  for name in pairs(NEEDED) do vim.list_extend(missing, missing_in(name)) end
  table.sort(missing)
  if #missing > 0 then return nil, missing end
  complete = true
  return true
end

function M.categories()
  local out = vim.list_extend({}, CATEGORIES)
  local ok, registry = pcall(require, "straps.registry")
  local listed, more = pcall(function() return ok and registry.try_call("fn.capability") end)
  for _, name in ipairs(listed and type(more) == "table" and more or {}) do
    if type(name) == "string" and not vim.tbl_contains(out, name) then out[#out + 1] = name end
  end
  return out
end

function M.tool_category(name)
  local ok, registry = pcall(require, "straps.registry")
  if not ok or not registry.get("tool." .. name) then return nil end
  local known, category = pcall(registry.try_call, "fn.capability", name, {})
  return known and type(category) == "string" and category or nil
end

function M.tool_names()
  local ok, registry = pcall(require, "straps.registry")
  local out = {}
  for _, name in ipairs(ok and registry.names("tool") or {}) do
    name = name:gsub("^tool%.", "")
    local category = M.tool_category(name)
    if category then out[#out + 1] = { name = name, category = category } end
  end
  return out
end

function M.parent(session)
  local above = connected and straps("registry").scope_parent(session) or nil
  parents[session] = above or parents[session]
  return parents[session]
end

local function descends(session, root)
  local seen = {}
  while session and not seen[session] do
    if session == root then return true end
    seen[session] = true
    session = M.parent(session)
  end
  return false
end

function M.list() return vim.tbl_filter(is_session, api.nvim_list_bufs()) end

function M.children(session)
  return vim.tbl_filter(function(each) return M.parent(each) == session end, M.list())
end

function M.work(session) return runs[session] and runs[session].work or nil end

local function set_work(session, category)
  local run = runs[session]
  if not run or run.work == category then return end
  run.work = category
  tell(session, "on_work", category)
end

function M.running(session) return connected and straps("loop").running(session) end

function M.is_waiting(session) return is_session(session) and straps("attention").waiting(session) end

function M.has_phone()
  local ok, relay = pcall(straps, "relay")
  return ok and relay.active() == true
end

function M.results(session)
  if not is_session(session) then return {} end
  local out = {}
  for _, block in ipairs(straps("state").list_blocks(session)) do
    local attributes = block.kind == "tool_result" and block.attrs
    if attributes and attributes.id then
      out[#out + 1] = { id = attributes.id, is_error = attributes.is_error == true,
        text = api.nvim_buf_get_lines(session, block.first_lnum - 1, block.first_lnum, false)[1] or "" }
    end
  end
  return out
end

function M.allow(session, tools)
  local registry = straps("registry")
  local before = registry.set_active_scope(session)
  local ok, problem = pcall(function()
    for _, word in ipairs(tools) do registry.grant(session, word:find(":", 1, true) and word or registry.tool_grant_key(word)) end
  end)
  registry.set_active_scope(before)
  if not ok then error(problem, 0) end
end

function M.path(session)
  if not is_session(session) or vim.bo[session].buftype ~= "" then return nil end
  local name = api.nvim_buf_get_name(session)
  return name ~= "" and name or nil
end

local function path_arguments(session, tool, input)
  local out = {}
  local function add(value) if type(value) == "string" then out[#out + 1] = value end end
  for _, name in ipairs({ "path", "file", "from", "to" }) do add(input[name]) end
  for _, each in ipairs(type(input.paths) == "table" and input.paths or {}) do add(each) end
  for _, move in ipairs(type(input.moves) == "table" and input.moves or {}) do
    if type(move) == "table" then add(move.from) add(move.to) end
  end
  if tool == "bulk_replace" then
    for _, place in ipairs((straps("findings").get_locations(session))) do
      if type(place.bufnr) == "number" and api.nvim_buf_is_valid(place.bufnr) then add(api.nvim_buf_get_name(place.bufnr)) end
    end
  end
  return out
end

M.path_arguments = path_arguments

function M.session_file_in(session, tool, input)
  if type(input) ~= "table" then return nil end
  local paths, directory, open = require("straps-org.paths"), straps("state").session_dir(), {}
  for _, each in ipairs(M.list()) do open[paths.resolve(M.path(each) or "") or ""] = true end
  open[""] = nil
  directory = directory and paths.resolve(directory)
  for _, path in ipairs(path_arguments(session, tool, input)) do
    for _, place in ipairs(select(2, paths.resolve(path)) or {}) do
      local transcript = place:gsub("%.meta$", "")
      local is_inside = directory and vim.startswith(place, directory .. "/") and transcript:find("%.straps$") ~= nil
      if is_inside or open[transcript] then return path end
    end
  end
end

function M.title(session)
  if not is_session(session) then return nil end
  local path, task = M.path(session), vim.b[session].straps_task
  return path and straps("state").session_title(path) or type(task) == "string" and task or straps("ui").session_label(session)
end

function M.show(session)
  if not is_session(session) then return nil, "the session is closed" end
  straps("ui").show_session(session)
  return true
end

function M.open_file(path)
  local open = vim.iter(M.list()):find(function(session) return M.path(session) == path end)
  if open then return open end
  if not path:find("%.straps$") or not vim.uv.fs_stat(path) or not straps("state").open_session_file then return nil end
  local session = straps("state").open_session_file(path)
  return is_session(session) and session or nil
end

function M.heading_id(session)
  if not is_session(session) then return nil end
  local before, after = SENTENCE:match("^(.*)%%s(.*)$")
  local found
  for line in ((straps("state").parse(session).system or "") .. "\n"):gmatch("(.-)\n") do
    if vim.startswith(line, before) and vim.endswith(line, after) and #line > #before + #after then
      found = line:sub(#before + 1, -#after - 1)
    end
  end
  return found
end

function M.last_text(session)
  if not is_session(session) then return nil end
  local messages = straps("state").parse(session).messages
  for position = #messages, 1, -1 do
    local content = messages[position].content
    for part = #content, 1, -1 do
      if content[part].type == "text" and content[part].text:find("%S") then return content[part].text end
    end
  end
end

function M.last_heading(session, id)
  if not is_session(session) then return nil end
  local messages = straps("state").parse(session).messages
  for position = #messages, 1, -1 do
    for _, part in ipairs(messages[position].role == "user" and messages[position].content or {}) do
      local lines = part.type == "text" and vim.split(part.text, "\n") or {}
      for row, line in ipairs(lines) do
        local file, found = line:match("^Work on this heading of the Org file (.+)%. Its ID is (.+)%.$")
        if found == id then
          return { id = id, file = file, line = vim.iter(vim.list_slice(lines, row + 1)):find(function(each) return each:find("^%*+ ") end) }
        end
      end
    end
  end
end

function M.assignment_text(options)
  return type(options) == "table" and options.straps_org_id and SENTENCE:format(options.straps_org_id) or nil
end

function M.prompt_text(name, options) return prompts[name] and prompts[name](options) end

function M.guard_ready()
  if not connected then return false end
  for _, entry in ipairs(straps("registry").guard_entries()) do if entry.name == "hook.guard.straps_org" then return true end end
  return false
end

function M.guard(name, check) guards[name] = check end

function M.guard_result(name, check) results[name] = check end

function M.before_run(name, check) starts[name] = check end

function M.around_tool(name, run) around[name] = run end

function M.after_run(name, run) ends[name] = run end

function M.was_stopped(session, result)
  return result.reason == "cancelled" and is_session(session) and vim.b[session].straps_watch_paused == true
end

local function call_each(list, ...)
  for _, name in ipairs(vim.fn.sort(vim.tbl_keys(list))) do
    local ok, err = pcall(list[name], ...)
    if not ok then
      local message = ("straps-org: the listener %s failed: %s"):format(name, (tostring(err):gsub("%c", " ")))
      vim.schedule(function() messages.show(message, vim.log.levels.ERROR) end)
    end
  end
end

function M.writer()
  if not connected then return nil end
  local session = straps("registry").active_scope()
  return session and is_session(session) and straps("loop").running(session) and session or nil
end

function M.text_tool_runs()
  return vim.iter(pairs(busy)):any(function(session, category) return CHANGES_TEXT[category] and M.running(session) end)
end

function M.check_tool(operation, tool, input, ctx, info, after_ctx)
  if operation == "after" then
    local session, reason = after_ctx and after_ctx.bufnr, nil
    for _, name in ipairs(session and vim.fn.sort(vim.tbl_keys(results)) or {}) do
      local ok, problem = pcall(results[name], session, tool, input, ctx)
      if not ok then problem = ("the check %s failed: %s"):format(name, tostring(problem)) end
      reason = reason or problem
    end
    call_each(around, session, "after")
    if session then busy[session] = nil end
    if reason then return false, reason end
    return
  end
  if operation ~= "before" then return end
  local session = ctx and ctx.bufnr or info and info.active
  if not session then return end
  local ok, category = pcall(straps("registry").try_call, "fn.capability", tool, input)
  category = ok and type(category) == "string" and category or nil
  for _, name in ipairs(vim.fn.sort(vim.tbl_keys(guards))) do
    local reason = guards[name](session, tool, category, input, ctx)
    if reason then
      set_work(session, nil)
      return false, reason
    end
  end
  call_each(around, session)
  busy[session] = category or "unknown"
  set_work(session, category)
end

local function remember_family(session)
  local seen = {}
  while session and not seen[session] do
    seen[session] = true
    session = M.parent(session)
  end
end

local function start_problem(session, is_question)
  remember_family(session)
  local ok, reason = pcall(function()
    local id = M.heading_id(session)
    for _, name in ipairs(vim.fn.sort(vim.tbl_keys(starts))) do
      local problem = starts[name](session, id, is_question)
      if problem then return problem end
    end
  end)
  if not ok then return "the check before the run failed: " .. tostring(reason) end
  return reason
end

function M.may_run(session)
  if not is_session(session) then return nil, "the session is closed" end
  local reason = start_problem(session, true)
  if reason then return nil, reason end
  return true
end

function M.check_run(ctx)
  local session = ctx.bufnr
  local reason = start_problem(session, false)
  if not reason then return end
  refused[session] = reason
  straps("loop").stop(session)
  local show = api.nvim_get_current_buf() == session and messages.answer or messages.show
  show("straps-org: " .. reason)
end

local function send(follower, name, ...)
  local callback = follower.callbacks[name]
  if not callback then return end
  local ok, err = xpcall(callback, debug.traceback, ...)
  if not ok then vim.schedule(function() messages.show(tostring(err), vim.log.levels.ERROR) end) end
end

tell = function(session, name, ...)
  for _, follower in ipairs(vim.list_extend({}, followers)) do
    if descends(session, follower.session) then send(follower, name, session, ...) end
  end
end

local function is_followed(session)
  return vim.iter(followers):any(function(follower) return descends(session, follower.session) end)
end

local function copy_of(run)
  local usage = run.usage
  return { requests = usage.requests, input = usage.input, output = usage.output, complete = usage.complete }
end

local function note_uncounted(session, run)
  local compaction = vim.b[session].straps_context_compaction
  local compacted = type(compaction) == "table" and compaction.status ~= "unchanged" and not vim.deep_equal(compaction, run.compaction)
  if compacted or M.path(session) ~= run.path then run.usage.complete = false end
end

local function read_usage(session, run)
  if not api.nvim_buf_is_valid(session) then return end
  note_uncounted(session, run)
  local found = vim.b[session].straps_usage
  if type(found) ~= "table" or found.straps_org_old then return end
  local usage, requests = run.usage, tonumber(found.requests) or 0
  if requests <= run.before.requests then run.before = { requests = 0, output = 0 } end
  requests = requests - run.before.requests
  if requests <= usage.requests then return end
  if requests > usage.requests + 1 then usage.complete = false end
  usage.requests = requests
  usage.input = usage.input + (tonumber(found.input_billed) or 0)
  usage.output = found.output_total and math.max(0, found.output_total - run.before.output) or usage.output
  return true
end

local function waited_in(session)
  local ok, time = pcall(straps("attention").wait_ms, session)
  return ok and tonumber(time) or 0
end

local function begin(session, joined)
  local old, before = vim.b[session].straps_usage, { requests = 0, output = 0 }
  if type(old) == "table" then
    if joined then before = { requests = tonumber(old.requests) or 0, output = tonumber(old.output_total) or 0 } end
    old.straps_org_old = true
    vim.b[session].straps_usage = old
  end
  runs[session] = { began = vim.uv.hrtime(), waited = waited_in(session), before = before,
    path = M.path(session), compaction = vim.b[session].straps_context_compaction,
    usage = { requests = 0, input = 0, output = 0, complete = not joined } }
  tell(session, "on_start")
end

local function finish(session, reason, turns)
  local run = runs[session]
  if not run then return end
  local changed = read_usage(session, run)
  set_work(session, nil)
  runs[session] = nil
  if reason == "cancelled" or not turns or run.usage.requests < turns then run.usage.complete = false end
  if changed then tell(session, "on_usage", copy_of(run)) end
  if run.shown then tell(session, "on_wait") end
  local waited = math.max(run.last_wait or 0, waited_in(session)) - run.waited
  local seconds = math.max(0, (vim.uv.hrtime() - run.began) / 1e9 - math.max(0, waited) / 1000)
  tell(session, "on_end", { reason = reason, seconds = seconds, usage = copy_of(run) })
end

function M.seconds(session)
  local run = runs[session]
  if not run then return nil end
  return math.max(0, (vim.uv.hrtime() - run.began) / 1e9 - math.max(0, waited_in(session) - run.waited) / 1000)
end

function M.check_turn(ctx, turn)
  local run = runs[ctx.bufnr]
  set_work(ctx.bufnr, nil)
  if not run or turn < 2 then return end
  local changed = read_usage(ctx.bufnr, run)
  if run.usage.requests < turn - 1 then run.usage.complete = false end
  if changed then tell(ctx.bufnr, "on_usage", copy_of(run)) end
end

function M.is_file_edit(text) return text:find("\npath: [^\n]*\n") ~= nil and text:find("\n@@ ") ~= nil end

function M.request(session)
  if not is_session(session) then return nil end
  local first = straps("permission_review").requests(session)[1]
  if first then
    return { kind = "permission", id = first.id, title = first.title, text = first.text, answerable = first.answerable,
      is_file_edit = M.is_file_edit(first.text) }
  end
  if straps("attention").waiting(session) then
    return { kind = "question", title = "The agent waits for an answer", text = "", answerable = false, is_file_edit = false }
  end
end

local function report_wait(session)
  local run = runs[session]
  if not run then return end
  run.last_wait = waited_in(session)
  local request = M.request(session)
  local mark = request and table.concat({ request.kind, tostring(request.id), request.title, request.text }, "\0") or false
  if mark == (run.shown or false) then return end
  run.shown = mark
  tell(session, "on_wait", request)
end

local function stop_timer()
  if not timer then return end
  timer:stop()
  timer:close()
  timer = nil
end

local function look_again()
  for _, session in ipairs(vim.tbl_keys(runs)) do
    if not straps("loop").running(session) then finish(session, "error") else report_wait(session) end
  end
  if not next(runs) then stop_timer() end
end

local function watch()
  if timer then return end
  timer = vim.uv.new_timer()
  timer:start(CHECK_EVERY, CHECK_EVERY, vim.schedule_wrap(function() if timer then look_again() end end))
end

function M.follow(session, callbacks)
  local follower = { session = session, callbacks = callbacks }
  followers[#followers + 1] = follower
  for _, each in ipairs(M.list()) do
    if descends(each, session) and straps("loop").running(each) then
      if runs[each] then send(follower, "on_start", each) else begin(each, true) end
      watch()
    end
  end
  return function()
    followers = vim.tbl_filter(function(each) return each ~= follower end, followers)
    for each in pairs(runs) do if not is_followed(each) then runs[each] = nil end end
    if not next(runs) then stop_timer() end
  end
end

local function on_event(pattern, run)
  api.nvim_create_autocmd("User", { group = "StrapsOrgSessions", pattern = pattern, callback = function(event)
    local data = event.data
    if type(data) == "table" and type(data.bufnr) == "number" then run(data.bufnr, data) end
  end })
end

local function pause_below(session)
  for _, each in ipairs(M.list()) do
    if each ~= session and vim.b[each].straps_watch_paused ~= true and descends(each, session) then
      vim.b[each].straps_watch_paused, paused_by[each] = true, session
    end
  end
end

local function lift_pause(session)
  for each, stopped in pairs(paused_by) do
    if stopped == session or each == session then
      if is_session(each) and stopped == session then vim.b[each].straps_watch_paused = nil end
      paused_by[each] = nil
    end
  end
end

local HOOKS = {
  ["hook.before_tool.straps_org"] = "return function(...) require('straps-org.file_tools').approve(...) end",
  ["hook.on_run_start.straps_org"] = "return function(ctx) return require('straps-org.sessions').check_run(ctx) end",
  ["hook.on_turn_start.straps_org"] = "return function(ctx, turn) return require('straps-org.sessions').check_turn(ctx, turn) end",
}
local GUARD = "return function(...) return require('straps-org.sessions').check_tool(...) end"

local function define_hook(name, source)
  return pcall(straps("registry").define, { name = name, kind = "hook", source = source }, { scope = "global" })
end

local function connect()
  if not connected and #missing_in("straps.registry") > 0 then return false end
  for name, source in pairs(HOOKS) do
    if not straps("registry").get(name) then define_hook(name, source) end
  end
  if connected then return true end
  connected = true
  M.guard("limits", function(...) return require("straps-org.limits").check(...) end)
  M.guard("properties", function(...) return require("straps-org.file_tools").before(...) end)
  M.guard_result("properties", function(...) return require("straps-org.file_tools").after(...) end)
  M.after_run("properties", function(session) require("straps-org.file_tools").after_run(session) end)
  M.before_run("limits", function(session) return require("straps-org.limits").check_start(session) end)
  M.before_run("assignment", function(session, id, is_question)
    return id and require("straps-org.agents").check_run(session, id, is_question) or nil
  end)
  api.nvim_create_augroup("StrapsOrgSessions", { clear = true })
  on_event("StrapsRunStart", function(session)
    remember_family(session)
    lift_pause(session)
    if not is_followed(session) then return end
    begin(session)
    watch()
  end)
  on_event("StrapsRunEnd", function(session, data)
    busy[session] = nil
    if data.cancelled and is_session(session) and vim.b[session].straps_watch_paused == true then pause_below(session) end
    finish(session, data.cancelled and "cancelled" or data.reason, data.turns)
    vim.schedule(function() call_each(ends, session) end)
    if not next(runs) then stop_timer() end
  end)
  on_event("StrapsSessionClosed", function(session) notices[session] = nil end)
  for _, name in ipairs({ "StrapsBlocked", "StrapsUnblocked" }) do
    on_event(name, function(session) vim.schedule(function() report_wait(session) end) end)
  end
  return true
end

function M.set_guard()
  if not connect() then return false end
  if not M.guard_ready() then define_hook("hook.guard.straps_org", GUARD) end
  return M.guard_ready()
end

local function prepare()
  if not M.available() then return nil, M.MISSING end
  M.set_guard()
  return connect()
end

function M.setup() return connect() end

local function written(session)
  local state = straps("state")
  if M.unsent(session) then return true end
  local count = 0
  for _, block in ipairs(state.list_blocks(session)) do if block.kind ~= "system" then count = count + 1 end end
  return count > 1
end

local function written_file(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  local after_system = false
  for _, line in ipairs(ok and lines or {}) do
    local kind = line:match("^%%%%%[straps:(%a+)")
    after_system = after_system or kind ~= nil and kind ~= "system"
    if after_system and line:find("%S") and kind ~= "user" and kind ~= "draft" then return true end
  end
  return false
end

function M.discard(session)
  if not created[session] then return nil, "this session was not made for a heading" end
  local is_open = is_session(session)
  local path = is_open and M.path(session) or created[session].path
  if not is_open and path and vim.fn.bufloaded(path) == 1 then return nil, "the session is open again" end
  local has_text = is_open and written or written_file
  if M.running(session) or has_text(is_open and session or path or "") then return nil, "the session has text or runs" end
  local meta = path and straps("state").session_meta_path(path)
  if is_open then api.nvim_buf_delete(session, { force = true }) end
  for _, each in ipairs({ path, meta }) do if vim.uv.fs_stat(each) then vim.uv.fs_unlink(each) end end
  created[session], refused[session] = nil, nil
  return true
end

function M.unsent(session)
  if not is_session(session) then return nil end
  local state = straps("state")
  local draft = state.draft_text and state.draft_text(session) or ""
  local out = vim.tbl_filter(function(text) return text:find("%S") ~= nil end, { state.last_user_text(session) or "", draft })
  return #out > 0 and table.concat(out, "\n") or nil
end

function M.unanswered(session)
  if not is_session(session) then return {} end
  local messages, out, is_users = straps("state").parse(session).messages, {}, false
  local last = messages[#messages]
  for _, part in ipairs(last and last.role == "user" and last.content or {}) do
    if part.type == "text" and part.text:find("%S") then vim.list_extend(out, vim.split(part.text, "\n")) end
  end
  for _, line in ipairs(out) do is_users = is_users or line:find("%S") ~= nil and not CANCELLED[line] end
  return is_users and out or {}
end

local SOURCES = { user = "you", phone = "your phone", agent = "another agent", harness = "Straps or a plugin" }

function M.queued(session)
  local out = {}
  local queue = is_session(session) and vim.b[session].straps_steering
  for _, entry in ipairs(type(queue) == "table" and queue or {}) do
    local is_table = type(entry) == "table"
    local text = is_table and entry.text or entry
    if type(text) == "string" then
      local source = is_table and (entry.phone and "phone" or entry.source) or "user"
      out[#out + 1] = { from = SOURCES[source] or tostring(source), lines = vim.split(text, "\n") }
    end
  end
  return out
end

function M.failure(session)
  if not is_session(session) then return nil end
  local blocks = straps("state").list_blocks(session)
  for index = #blocks, 1, -1 do
    local block = blocks[index]
    if block.kind == "assistant" then
      local text = table.concat(api.nvim_buf_get_lines(session, block.first_lnum - 1, block.last_lnum, false), "\n")
      local reason = vim.trim(text):match("^straps: run error: (.*)$")
      return reason and vim.trim(reason):match("^[^\n]+")
    end
  end
end

function M.missing_key(session)
  local _, name = M.model(session)
  local providers, registry = straps("provider"), straps("registry")
  local slot = name and providers.provider_slot(name)
  if slot and slot.cli then return name .. " does not support unattended runs" end
  if not slot or not slot.key_required then return nil end
  local functions = { "fn.provider", "fn.provider_" .. name, slot.key_fn, name == "anthropic" and "fn.anthropic_messages" or nil }
  for _, each in ipairs(functions) do
    if not registry.is_default(each) then return nil end
  end
  local url = providers.base_url(name, require("straps").config or {})
  local ok, key = pcall(registry.call, slot.key_fn, { refresh = false, base_url = url })
  if ok then return nil end
  return ("the provider %s has no key or login that it can use (%s). A key that is only in the environment of a shell is not known to the "
    .. "timer"):format(name, (tostring(key):gsub("^straps: ", ""):match("[^\n]*")))
end

function M.model(session)
  local settings, providers = require("straps").config or {}, straps("provider")
  local provider, _, problem = providers.resolve_provider(session, settings)
  if not provider then return nil, problem or "Straps has no provider" end
  local model, reason = providers.resolve_model(provider, session, settings)
  if not model then return nil, reason or "Straps has no model" end
  return model, provider
end

function M.set_model(session, model)
  if not is_session(session) then return nil, "the session is closed" end
  local settings, providers = require("straps").config or {}, straps("provider")
  local provider, _, problem = providers.resolve_provider(session, settings)
  if not provider then return nil, problem or "Straps has no provider" end
  local done, reason = straps("state").set_session_pin(session, provider, model, (providers.model_entry(provider, model, settings)))
  if done == nil then return nil, reason or "the model cannot be set" end
  return true
end

function M.create(options)
  local ready, missing = prepare()
  if not ready then return nil, missing end
  if options.id ~= nil and (type(options.id) ~= "string" or not options.id:find("^[^%c]+$") or vim.trim(options.id) ~= options.id) then
    return nil, "the ID of the heading cannot be used"
  end
  local state = straps("state")
  straps("ui").load_registries()
  straps("registry").define_default({ name = "fn.system_prompt_layer.org_assignment", kind = "fn",
    source = "return function(options) return require('straps-org.sessions').assignment_text(options) end" })
  local ok, session = pcall(state.new_session, { straps_org_id = options.id })
  if not ok then return nil, "the session cannot be made: " .. tostring(session) end
  created[session] = { path = M.path(session) }
  local function fail(reason)
    pcall(M.discard, session)
    return nil, reason
  end
  local parsed, id = pcall(M.heading_id, session)
  if not parsed then return fail("the system text of the session cannot be read: " .. tostring(id)) end
  if id ~= options.id then
    return fail("the system text of the session does not name the heading. fn.system_prompt was replaced, or a layer names another heading")
  end
  if options.model then
    local ran, set, reason = pcall(M.set_model, session, options.model)
    if not (ran and set) then return fail(ran and reason or tostring(set)) end
  end
  local path = M.path(session)
  if options.title and path then
    local named, problem = pcall(state.set_session_title, path, options.title)
    if not named then return fail("the session cannot get its title: " .. tostring(problem)) end
  end
  return session
end

function M.run(session, text, quoted)
  if not is_session(session) then return nil, "the session is closed" end
  local ready, missing = prepare()
  if not ready then return nil, missing end
  local state = straps("state")
  local free, why = straps("loop").can_start(session)
  if not free then return nil, why == "running" and "the session runs already" or "Straps cannot start the session now" end
  if (state.last_user_text(session) or ""):find("%S") then return nil, "the session has text that was not sent" end
  refused[session] = nil
  local ok, started = pcall(function()
    state.ensure_trailing_user(session)
    state.seed_user(session, quoted and text .. "\n\n" .. quoted or text, text)
    return straps("provenance").start(session)
  end)
  if not ok then return nil, "the run failed: " .. tostring(started) end
  if refused[session] then return nil, refused[session] end
  if not started then return nil, "Straps did not start the run" end
  return true
end

function M.stop(session)
  if not connected then return end
  local loop = straps("loop")
  if is_session(session) then
    loop.user_stop(session, { quiet = true })
  end
  pause_below(session)
  for _, each in ipairs(M.list()) do
    if each ~= session and loop.running(each) and descends(each, session) then loop.stop(each) end
  end
end

function M.answer(session, id, answer, shown)
  local review = straps("permission_review")
  if not vim.iter(review.requests(session)):any(function(each) return each.id == id end) then
    return nil, "the request is no longer pending"
  end
  local ok, reason = review.answer(id, answer, shown)
  if not ok then return nil, reason end
  return true
end

function M.review(session)
  if not is_session(session) then return nil, "the session is closed" end
  local request = M.request(session)
  if request and request.kind == "permission" then straps("permission_review").review_or_notify(session) else M.show(session) end
  return true
end

local function wakes_of(session)
  local counted = notices[session]
  return counted and counted.activity == straps("loop").user_activity(session) and counted.count or 0
end

M.notices_sent = wakes_of

local function count_wake(session)
  notices[session] = { count = wakes_of(session) + 1, activity = straps("loop").user_activity(session) }
end

function M.must_wait(session) return is_session(session) and M.running(session) and wakes_of(session) >= WAKES end

function M.notify(session, text, options)
  if not is_session(session) then return nil, "the session is closed" end
  local ready, missing = prepare()
  if not ready then return nil, missing end
  local loop, registry = straps("loop"), straps("registry")
  local wakes, is_notice = wakes_of(session), options ~= nil and options.wake ~= nil
  if is_notice and M.must_wait(session) then return nil, "the session got its notices for this run" end
  local may_wake = options ~= nil and options.wake == true
  if loop.steer(session, text, { quiet = true, source = "harness", wake = may_wake }) then
    if is_notice then count_wake(session) end
    return "steer"
  end
  local wakes_it = options and options.wake and not M.unsent(session) and wakes < WAKES and vim.b[session].straps_watch_paused ~= true
    and loop.can_start(session)
  if not wakes_it then
    return registry.try_call("fn.session_notify", session, text, { quiet = true, source = "harness", wake = false })
  end
  local queue = vim.b[session].straps_steering
  queue = type(queue) == "table" and queue or {}
  queue[#queue + 1] = { text = text, source = "harness" }
  vim.b[session].straps_steering = queue
  count_wake(session)
  refused[session] = nil
  local before = registry.set_active_scope(session)
  local ok, started = pcall(loop.start, session, { source = "harness" })
  registry.set_active_scope(before)
  if not ok then return nil, tostring(started) end
  return refused[session] and "append" or "started"
end

function M.confirm(ctx, lines, choices)
  local listed, given = {}, {}
  for index, choice in ipairs(choices) do
    listed[index] = "&" .. choice
    given[index] = { key = choice:sub(1, 1):lower(), label = choice, index = index }
  end
  local text = table.concat(lines, "\n")
  local function present()
    return straps("attention").prompt(ctx, "permission", vim.fn.confirm, text, table.concat(listed, "\n"), #choices)
  end
  local chosen = straps("dock").confirm(ctx, present,
    { relay = true, name = "straps-org", title = lines[1], preview = table.concat(lines, "\n", 2), choices = given })
  return choices[chosen]
end

local function file_buffer(path)
  local full = vim.fs.normalize(path)
  return vim.iter(api.nvim_list_bufs()):find(function(buf) return api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_name(buf) == full end)
end

function M.mark_seen(session, path, wrote)
  local buf = file_buffer(path)
  if buf then straps("registry").try_call("fn.mark_seen", session, buf, wrote == true) end
end

function M.check_writer(session, path)
  local buf = file_buffer(path)
  if not buf or not straps("registry").get("fn.check_writer") then return true end
  local ok, reason = straps("registry").try_call("fn.check_writer", session, buf)
  if not ok then return nil, reason end
  return true
end

function M.on_write(event, session)
  local registry = straps("registry")
  local before = registry.set_active_scope(session)
  local ok, answer = pcall(registry.try_call, "hook.collab_on_write", event)
  registry.set_active_scope(before)
  if not ok then error(answer, 0) end
  return answer
end

function M.prompt_layer(name, text)
  if not connect() then return nil, "Straps is missing" end
  prompts[name] = text
  straps("registry").define_default({ name = "fn.system_prompt_layer." .. name, kind = "fn",
    source = ("return function(options) return require('straps-org.sessions').prompt_text(%q, options) end"):format(name) })
  return true
end

function M.define_tool(spec)
  if not connect() then return nil, "Straps is missing" end
  straps("registry").define_default(vim.tbl_extend("force", { kind = "tool" }, spec))
  return true
end

return M
