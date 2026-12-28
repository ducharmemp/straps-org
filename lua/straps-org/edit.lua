local batch = require("straps-org.batch")
local config = require("straps-org.config")
local disk = require("straps-org.disk")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local records = require("straps-org.records")
local save = require("straps-org.save")
local transfer = require("straps-org.transfer")

local M = {}
local api = vim.api
local ffi = require("ffi")

ffi.cdef("unsigned int umask(unsigned int mask);")

local DEFAULT_TIMEOUT = 60000
local CHECK_EVERY = 100

local waiting, queues, timer = {}, {}, nil
local hold
local run_transfer

local function refusal(reason, message, more)
  return vim.tbl_extend("force", { ok = false, reason = reason, message = message }, more or {})
end

local function same_file(buf, resolved) return paths.leads_to(api.nvim_buf_get_name(buf), resolved) end

local function find_buffer(resolved)
  local best, best_rank
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and same_file(buf, resolved) then
      local rank = buf == api.nvim_get_current_buf() and 3 or api.nvim_buf_get_name(buf) == resolved and 2 or 1
      if not best or rank > best_rank then best, best_rank = buf, rank end
    end
  end
  return best
end

local function text_is_locked() return vim.fn.getcmdwintype() ~= "" or not pcall(api.nvim_set_current_win, api.nvim_get_current_win()) end

M.text_is_locked = text_is_locked

local function in_use(resolved)
  local mode = api.nvim_get_mode().mode
  if mode:sub(1, 1) == "r" or mode == "!" or text_is_locked() then return true end
  if mode:find("^n") and not mode:find("^no") and not mode:find("^ni") or mode:find("^n?t") then return false end
  return same_file(0, resolved)
end

local function make_directories(directory)
  local made = {}
  while not vim.uv.fs_stat(directory) do
    table.insert(made, 1, directory)
    directory = vim.fs.dirname(directory)
  end
  for index, each in ipairs(made) do
    local ok, err = vim.uv.fs_mkdir(each, paths.in_notebooks(each) and 448 or 493)
    if not ok then
      for back = index - 1, 1, -1 do vim.uv.fs_rmdir(made[back]) end
      return nil, err
    end
  end
  return function() for back = #made, 1, -1 do vim.uv.fs_rmdir(made[back]) end end
end

local function content(buf)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  return #lines == 1 and lines[1] == "" and {} or lines
end

local function unsaved_message(resolved, plan, save_modified, is_for_agent)
  if save_modified and plan.text_moved_out then
    return resolved .. " was not saved, because text was moved out of it and the user has not saved it since"
  end
  if plan.modified and plan.known then
    return ("%s had unsaved changes, so the edit is only in its buffer. %s the buffer: a reload loses the edit"):format(resolved,
      is_for_agent and "Ask the user to save" or "Save")
  end
  return ("%s was not saved: its buffer and the file on disk do not match. A reload loses the edit. "
    .. "Saving replaces the text on disk. %s both first"):format(resolved, is_for_agent and "Ask the user to compare" or "Compare")
end

local function context_of(request)
  return { agent = request.actor.kind == "agent", checked = request.origin ~= "buffer" and not request.bookkeeping, now = request.now,
    bookkeeping = request.bookkeeping, assigned = records.by_id() }
end

local function compute(job, old)
  local request = job.request
  local settings = config.for_lines(old, job.resolved)
  local context = context_of(request)
  local new, results
  if request.transfer then
    local text = { outline = parse.outline(old, settings), settings = settings, path = job.resolved }
    local place = request.transfer.op == "archive" and transfer.location(text, request.transfer, context)
    local file = job.inside
    if place then file = place.file or job.resolved end
    if not paths.leads_to(file, job.resolved) then
      return nil, refusal("denied", "the destination is another file now than the one that was permitted")
    end
    new, results = transfer.within(text, request.transfer, context)
    if new then new, results, context.rows = new.source, new.results, new.rows end
  else
    local outline, operations = parse.outline(old, settings), request.operations
    if vim.is_callable(operations) then
      local reason
      operations, reason = operations(outline)
      if not operations then return nil, refusal("stopped", reason or "there is nothing to write") end
    end
    new, results = batch.apply(outline, settings, { operations = operations, text = request.text }, context)
    new = new and new.lines
  end
  if not new then return nil, refusal(results.reason, results.message, results) end
  local changed = not vim.deep_equal(old, new)
  job.changes = context.changes
  return new, { ok = true, path = job.resolved, results = results, saved = false, changed = changed }, context.rows
end

local function event_of(job, old, new, buf, written, path)
  return { path = path or job.resolved, buf = buf, actor = job.request.actor, old = old, new = new, written = written,
    changes = job.changes, bookkeeping = job.request.bookkeeping, program = job.request.program }
end

local CONVERT = ":set fileencoding=utf-8 fileformat=unix noendoffile"

local function is_agent(job) return job.request.actor.kind == "agent" end

local function format_refused(job, buf)
  local encoding, format = vim.bo[buf].fileencoding:lower(), vim.bo[buf].fileformat
  local ends_with_mark = vim.bo[buf].endoffile
  if not is_agent(job) or (encoding == "" or encoding == "utf-8") and format ~= "mac" and not ends_with_mark then return nil end
  local message = "%s has the encoding %s and the line endings %s%s. Agents edit UTF-8 files with unix or dos line endings only. "
    .. "The user can convert it with %s and save it"
  encoding = encoding == "" and "utf-8" or encoding
  local mark = ends_with_mark and ", and ends with a Ctrl-Z" or ""
  return refusal("not_writable", message:format(api.nvim_buf_get_name(buf), encoding, format, mark, CONVERT))
end

local function save_text(buf, path, new, options)
  if vim.uv.fs_stat(path) or not paths.in_notebooks(path) then return save.change(buf, new, options) end
  local mask = ffi.C.umask(63)
  local ok, written, problem = xpcall(save.change, debug.traceback, buf, new, options)
  ffi.C.umask(mask)
  if not ok then error(written, 0) end
  return written, problem
end

local function change_buffer(job, buf)
  local unfit = format_refused(job, buf)
  if unfit then return unfit end
  local request, resolved = job.request, job.resolved
  local saves = request.origin ~= "buffer"
  local save_modified = request.save_modified and paths.in_notebooks(resolved)
  local plan, refused = save.prepare(buf, save_modified)
  if not plan then return refusal(refused.reason, refused.message) end
  local old, tick = content(buf), api.nvim_buf_get_changedtick(buf)
  local new, result, rows = compute(job, old)
  if not new then return result end
  if not api.nvim_buf_is_loaded(buf) or api.nvim_buf_get_changedtick(buf) ~= tick then
    return refusal("disk_changed", resolved .. " changed while the edit was prepared, so nothing was written")
  end
  if not result.changed then return result end
  local written, problem = save_text(buf, resolved, new, { save = saves, save_modified = save_modified, rows = rows })
  if not written then
    local events = problem.kept and { event_of(job, old, new, buf, false) } or nil
    return refusal(problem.reason, problem.message, { kept = problem.kept, events = events })
  end
  result.events = { event_of(job, old, new, buf, written.saved) }
  result.saved, result.note = written.saved, written.note
  if saves and not written.saved then
    result.message = unsaved_message(resolved, plan, save_modified, is_agent(job) and not request.bookkeeping)
  end
  return result
end

local function keep_text(path, lines)
  local buf = api.nvim_create_buf(true, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  pcall(api.nvim_buf_set_name, buf, path .. " (text before the damage)")
  return ". The buffer " .. buf .. " holds the text from before the edit"
end

local function read_unopened(job, path, exists)
  if not vim.o.write then return nil, refusal("not_writable", "the option 'write' is off") end
  local bytes, err = "", nil
  if exists and not vim.uv.fs_access(path, "W") then return nil, refusal("not_writable", path .. " is read-only") end
  if exists then bytes, err = disk.read(path) end
  if not bytes then return nil, refusal("not_writable", ("%s cannot be read: %s"):format(path, err)) end
  local old, format = disk.decode(bytes)
  if not old then
    local convert = "The user can open it in Neovim, convert it with " .. CONVERT .. " and save it"
    local advice = is_agent(job) and convert or "Open it in Neovim first"
    return nil, refusal("not_writable", ("%s: %s. %s"):format(path, format, advice))
  end
  return { path = path, old = old, format = format, bytes = exists and bytes or nil }
end

local function write_unopened(side, new)
  side.written = disk.encode(new, side.format)
  local written, problem = disk.write(side.path, side.written, side.bytes, false, paths.in_notebooks(side.path) and 384 or nil)
  if written then return true end
  local kept = problem.damaged and keep_text(side.path, side.old) or ""
  return nil, refusal(problem.reason, problem.message .. kept, { damaged = problem.damaged })
end

local function change_unopened(job, exists)
  local side, refused = read_unopened(job, job.resolved, exists)
  if not side then return refused end
  local old = side.old
  local new, result = compute(job, old)
  if not new or not result.changed then return result end
  local written, problem = write_unopened(side, new)
  if not written then return problem end
  result.saved, result.no_undo, result.events = true, true, { event_of(job, old, new, nil, true) }
  return result
end

local function permitted(job, side)
  local request = job.request
  if side == job and (request.origin == "buffer" or request.bookkeeping) then
    local resolved = paths.resolve(side.file)
    if not resolved then return nil, refusal("invalid", "the path cannot be resolved") end
    return { path = resolved, decision = "allow" }
  end
  local answer = paths.writable(side.file, request.actor)
  if answer.decision == "refuse" then return nil, refusal("denied", ("%s: %s"):format(side.file, answer.reason)) end
  return answer
end

local function still_permitted(job, side)
  local answer, refused = permitted(job, side)
  if not answer then return refused end
  if answer.path ~= side.resolved then
    return refusal("denied", side.file .. " is another file now than the one that was permitted")
  elseif answer.decision == "ask" and answer.reason ~= side.permitted then
    return refusal("denied", ("%s needs another permission now: %s"):format(side.file, answer.reason))
  end
end

local function create(job, path)
  if not job.request.create then return nil, refusal("missing", path .. " does not exist") end
  if job.request.actor.kind == "agent" and not paths.in_roots(path) and not paths.in_notebooks(path) then
    return nil, refusal("denied", "an agent creates files in the Org files and the notebooks only")
  end
  local remove, err = make_directories(vim.fs.dirname(path))
  if not remove then return nil, refusal("not_writable", ("the directory of %s cannot be made: %s"):format(path, err)) end
  return remove
end

local function change_file(job, exists)
  local buf = find_buffer(job.resolved)
  if buf then return change_buffer(job, buf) end
  if job.request.origin == "buffer" then return refusal("invalid", job.resolved .. " is not open in a buffer") end
  return change_unopened(job, exists)
end

local function open_side(job, path)
  local request = job.request
  local buf = find_buffer(path)
  local unfit = buf and format_refused(job, buf)
  if unfit then return nil, unfit end
  if buf then
    local save_modified = request.save_modified and paths.in_notebooks(path)
    local plan, refused = save.prepare(buf, save_modified)
    if not plan then return nil, refusal(refused.reason, refused.message) end
    return { path = path, buf = buf, plan = plan, old = content(buf), save_modified = save_modified, saves = plan.saves }
  end
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type ~= "file" then return nil, refusal("not_writable", path .. " is not a file") end
  local side, refused = read_unopened(job, path, stat ~= nil)
  if side then side.saves = true end
  return side, refused
end

local function write_side(side, new, saves, rows)
  if not side.buf then
    local written, refused = write_unopened(side, new)
    side.saved = written == true
    return written, refused
  end
  side.restore, side.saved = save.checkpoint(side.buf), false
  local written, problem = save_text(side.buf, side.path, new, { save = saves, save_modified = side.save_modified, rows = rows })
  if not written then return nil, refusal(problem.reason, problem.message, { kept = problem.kept }) end
  side.saved = written.saved
  return true
end

local function restore_side(side)
  if side.buf then return side.restore() end
  if side.bytes then return (disk.write(side.path, side.bytes, side.written)) == true end
  return disk.read(side.path) == side.written and vim.uv.fs_unlink(side.path) == true
end

local function unsaved_reason(side)
  if side.plan.modified and side.plan.known then return side.path .. " has unsaved changes. Save it first" end
  return "the buffer of " .. side.path .. " and the file on disk do not match. Save or reload the buffer first"
end

local function transfer_text(job, side)
  local settings = config.for_lines(side.old, side.path)
  return { outline = parse.outline(side.old, settings), settings = settings, path = side.path }
end

local function move_between(job, source, destination)
  local request = job.request
  local context = context_of(request)
  local from, to = transfer_text(job, source), transfer_text(job, destination)
  if request.transfer.op == "archive" then
    local place, problem = transfer.location(from, request.transfer, context)
    if not place then return refusal(problem.reason, problem.message, problem) end
    if not place.file or paths.resolve(place.file) ~= destination.path then
      return refusal("denied", "the archive is another file now than the one that was permitted")
    end
  end
  local moved, problem = transfer.between(from, to, request.transfer, context)
  if not moved then return refusal(problem.reason, problem.message, problem) end
  local by_key = request.origin == "buffer"
  local function event(side, new)
    job.changes = side == destination and context.changes or nil
    return event_of(job, side.old, new, side.buf, side.saved or false, side.path)
  end
  local written, refused = write_side(destination, moved.destination, not (by_key and destination.buf), moved.destination_rows)
  if not written then
    refused.events = refused.kept and { event(destination, moved.destination) } or nil
    return refused
  elseif not by_key and not destination.saved then
    destination.restore()
    return refusal("unsaved", "nothing was moved, because " .. destination.path .. " could not be saved")
  end
  local ran
  ran, written, refused = xpcall(write_side, debug.traceback, source, moved.source, not by_key and source.saves, moved.source_rows)
  if not ran then written, refused = nil, refusal("error", written, { damaged = true }) end
  if not written and (refused.kept or refused.damaged) then
    refused.events = { event(destination, moved.destination), refused.kept and event(source, moved.source) or nil }
    refused.message = ("%s. %s holds the subtree"):format(refused.message, destination.path)
    return refused
  elseif not written then
    if not restore_side(destination) then
      refused.message = ("%s. The change of %s could not be taken back, so check both files"):format(
        refused.message, destination.path)
      refused.events = { event(destination, moved.destination) }
    end
    return refused
  end
  if not source.saved then save.moved(source.buf, not destination.saved and destination.buf or nil) end
  local unsaved = vim.tbl_filter(function(side) return not side.saved end, { destination, source })
  local message = #unsaved > 0 and "not saved: " .. table.concat(vim.tbl_map(function(side) return side.path end, unsaved), " and ") or nil
  if #unsaved == 1 and vim.uv.fs_stat(source.path) then
    message = message .. ". Its file can still hold the subtree" .. (moved.has_id and ", so the ID can be there twice" or "")
  end
  return {
    ok = true, path = source.path, destination = destination.path, changed = true, results = moved.results,
    saved = source.saved, destination_saved = destination.saved, message = message,
    no_undo = not (source.buf and destination.buf) or nil,
    events = { event(destination, moved.destination), event(source, moved.source) },
  }
end

function run_transfer(job)
  local refused = still_permitted(job, job) or still_permitted(job, job.other)
  if refused then return refused end
  local source, destination
  source, refused = open_side(job, job.resolved)
  if not source then return refused end
  if not source.buf and not source.bytes then return refusal("missing", job.resolved .. " does not exist") end
  if job.request.origin == "buffer" and not source.buf then return refusal("invalid", job.resolved .. " is not open in a buffer") end
  destination, refused = open_side(job, job.other.resolved)
  if not destination then return refused end
  if paths.leads_to(source.path, destination.path) then
    return refusal("denied", "both names lead to one file now")
  end
  local by_key = job.request.origin == "buffer"
  if not by_key and not destination.saves then
    return refusal("unsaved", "nothing was moved, because the text could not be saved: " .. unsaved_reason(destination))
  end
  local makes_file = not (by_key and destination.buf)
  if not makes_file or vim.uv.fs_stat(destination.path) then return move_between(job, source, destination) end
  local remove, reason = create(job, destination.path)
  if not remove then return reason end
  local ran, result = xpcall(move_between, debug.traceback, job, source, destination)
  if not vim.uv.fs_stat(destination.path) then remove() end
  if not ran then error(result, 0) end
  return result
end

local function run(job)
  if job.other then return run_transfer(job) end
  local refused = still_permitted(job, job)
  if refused then return refused end
  local stat = vim.uv.fs_stat(job.resolved)
  if stat and stat.type ~= "file" then return refusal("not_writable", job.resolved .. " is not a file") end
  if stat or job.request.origin == "buffer" then return change_file(job, stat ~= nil) end
  local remove, reason = create(job, job.resolved)
  if not remove then return reason end
  local ran, result = xpcall(change_file, debug.traceback, job, false)
  if not (ran and result.saved) then remove() end
  if not ran then error(result, 0) end
  return result
end

local function report(err) vim.schedule(function() messages.show(tostring(err), vim.log.levels.ERROR) end) end

local EVENTS = { state = "StrapsOrgState", level = "StrapsOrgLevel", note = "StrapsOrgNote", clock = "StrapsOrgClock" }

local function finish(job, result)
  if job.finished then return end
  job.finished, waiting[job] = true, nil
  local events = result.events or {}
  result.events = nil
  local function send(name, data)
    local ok, err = pcall(api.nvim_exec_autocmds, "User", { pattern = name, modeline = false, data = data })
    if not ok then report(err) end
  end
  for _, event in ipairs(events) do
    send("StrapsOrgChanged", event)
    for _, change in ipairs(event.changes or {}) do
      send(EVENTS[change.kind], vim.tbl_extend("force", change, { path = event.path, buf = event.buf, actor = event.actor,
        kind = change.clock or change.kind, bookkeeping = event.bookkeeping, program = event.program }))
    end
  end
  local ok, err = xpcall(job.on_result, debug.traceback, result)
  if not ok then report(err) end
end

local function before_archive(job)
  local ok, played = pcall(function() return require("straps-org.motion").before_archive(job.resolved, job.request.transfer.at) end)
  return ok and played or nil
end

local function result_of(job)
  local transfer_of = job.request.transfer
  local archived = transfer_of and transfer_of.op == "archive" and before_archive(job)
  local ok, result = xpcall(run, debug.traceback, job)
  if ok and archived and result.ok and result.changed then pcall(archived) end
  return ok and result or refusal("error", tostring(result))
end

local function files_of(job) return job.other and { job.resolved, job.other.resolved } or { job.resolved } end

local function held_result(job)
  for _, path in ipairs(files_of(job)) do
    local reason = M.held(path)
    if reason then return refusal("elsewhere", reason) end
  end
end

local function run_and_finish(job) finish(job, held_result(job) or result_of(job)) end

local function cancelled(job)
  if not job.request.cancelled then return nil end
  local thread = coroutine.create(function() return job.request.cancelled() end)
  local ok, value = coroutine.resume(thread)
  if not ok then return refusal("error", tostring(value)) end
  if coroutine.status(thread) ~= "dead" then return refusal("error", "cancelled must answer without a wait") end
  return value and refusal("cancelled", "the request was cancelled") or nil
end

local function expired(job)
  if job.deadline and vim.uv.now() >= job.deadline then
    return refusal("timeout", job.resolved .. " was in use, so the edit was not made")
  end
end

local function queue_name(path)
  local stat = vim.uv.fs_stat(path)
  return stat and stat.nlink > 1 and ("%d:%d"):format(stat.dev, stat.ino) or path
end

local function first(name)
  local queue = queues[name]
  while queue[1] and queue[1].finished do table.remove(queue, 1) end
  return queue[1]
end

local function is_ready(job)
  return vim.iter(job.queues):all(function(name) return first(name) == job and not queues[name].running end)
    and not vim.iter(files_of(job)):any(in_use)
end

local function advance(current)
  local queue, others = queues[current], {}
  if not queue or queue.running then return end
  while queues[current] == queue and first(current) and is_ready(queue[1]) do
    local job = queue[1]
    for _, name in ipairs(job.queues) do
      table.remove(queues[name], 1)
      queues[name].running = true
      if name ~= current then others[name] = true end
    end
    local result = cancelled(job) or held_result(job) or result_of(job)
    for _, name in ipairs(job.queues) do queues[name].running = false end
    finish(job, result)
  end
  if #queue == 0 and queues[current] == queue then queues[current] = nil end
  for name in pairs(others) do advance(name) end
end

local function check_waiting()
  for _, job in ipairs(vim.tbl_keys(waiting)) do
    local late = cancelled(job) or expired(job)
    if late then finish(job, late) end
  end
  for _, resolved in ipairs(vim.tbl_keys(queues)) do advance(resolved) end
  if not next(waiting) and timer then
    timer:stop()
    timer:close()
    timer = nil
  end
end

local function wait(job)
  waiting[job] = true
  if timer then return end
  timer = vim.uv.new_timer()
  timer:start(CHECK_EVERY, CHECK_EVERY, vim.schedule_wrap(function() if timer then check_waiting() end end))
end

local function enqueue(job)
  job.deadline = vim.uv.now() + (job.request.timeout or DEFAULT_TIMEOUT)
  job.queues = vim.tbl_map(queue_name, files_of(job))
  for _, name in ipairs(job.queues) do
    queues[name] = queues[name] or {}
    table.insert(queues[name], job)
  end
  wait(job)
  advance(job.queues[1])
end

local function ask(job, side, answer, continue)
  local answered = false
  local done
  function done(allowed, message)
    if vim.in_fast_event() then return vim.schedule(function() done(allowed, message) end) end
    if answered or job.finished then return end
    answered = true
    if not allowed then return finish(job, refusal("denied", message or answer.reason)) end
    side.permitted = answer.reason
    continue(job)
  end
  if not job.request.permit then return done(false) end
  if job.request.actor.kind == "agent" then wait(job) end
  local ok, err = xpcall(job.request.permit, debug.traceback, answer.path, answer.reason, done)
  if not ok then return finish(job, refusal("error", tostring(err))) end
  if job.request.actor.kind == "user" then done(false, "no answer was given") end
end

local FIELDS = {
  actor = true, origin = true, file = true, operations = true, text = true, create = true, save_modified = true, permit = true,
  cancelled = true, timeout = true, now = true, transfer = true, bookkeeping = true, program = true,
}

local SESSION = { number = true, string = true }

local function check_request(request)
  if type(request) ~= "table" then return "the request is a table" end
  for name in pairs(request) do if not FIELDS[name] then return "a request has no field " .. tostring(name) end end
  local actor = request.actor
  local known = type(actor) == "table" and (actor.kind == "user" or actor.kind == "agent" and SESSION[type(actor.session)])
  if not known then return "the actor is the user or an agent with its session" end
  if actor.kind == "agent" and request.origin then return "an agent's request has no origin" end
  if actor.kind == "user" and request.origin ~= "buffer" and request.origin ~= "agenda" then return "the origin is buffer or agenda" end
  if type(request.file) ~= "string" then return "the request has a file" end
  for _, name in ipairs({ "bookkeeping", "program" }) do
    if request[name] ~= nil and request[name] ~= true then return name .. " is true or absent" end
  end
  if request.bookkeeping and request.operations == nil then return "a request with bookkeeping has operations" end
  if vim.is_callable(request.operations) and not request.bookkeeping then return "operations are a list" end
  if request.timeout ~= nil and not (type(request.timeout) == "number" and request.timeout >= 0) then return "the timeout is a number" end
  for _, name in ipairs({ "permit", "cancelled" }) do
    if request[name] ~= nil and not vim.is_callable(request[name]) then return name .. " is a function" end
  end
  local kinds = vim.tbl_filter(function(name) return request[name] ~= nil end, { "operations", "text", "transfer" })
  if #kinds ~= 1 then return "a request has operations, text or a transfer" end
  return request.transfer ~= nil and transfer.check(request.transfer) or nil
end

function M.check(file, actor)
  local wrong = check_request({ actor = actor, file = file, operations = {}, origin = actor.kind == "user" and "agenda" or nil })
  local path = not wrong and paths.absolute(file)
  local resolved = path and paths.resolve(path)
  if not resolved then return nil, refusal("invalid", wrong or "the path cannot be resolved") end
  local job = { request = { actor = actor }, file = path, resolved = resolved }
  local side, refused = open_side(job, resolved)
  if not side then return nil, refused end
  if not side.buf and not side.bytes then return nil, refusal("missing", resolved .. " does not exist") end
  if not side.saves then return nil, refusal("unsaved", unsaved_reason(side)) end
  if not is_agent(job) then return true end
  local fits, problem = batch.check_text(side.old, resolved)
  if not fits then return nil, refusal(problem.reason, problem.message) end
  return true
end

function M.hold(check) hold = check end
function M.held(path) return hold and hold(path) or nil end

function M.preview(request)
  local resolved = paths.resolve(request.file)
  if not resolved or request.transfer then return nil end
  local buf = find_buffer(resolved)
  local bytes = not buf and disk.read(resolved)
  local old = buf and content(buf) or bytes and disk.decode(bytes) or {}
  local ok, new = pcall(compute, { request = vim.deepcopy(request), resolved = resolved }, old)
  if ok and new then return old, new end
end

local function authorize(job, side, continue)
  if not side.file then return finish(job, refusal("invalid", "the path cannot be resolved")) end
  local answer, refused = permitted(job, side)
  if not answer then return finish(job, refused) end
  side.resolved = answer.path
  if answer.decision == "ask" then return ask(job, side, answer, continue) end
  continue(job)
end

local function destination_of(job)
  local operation = job.request.transfer
  if operation.op == "refile" then return operation.file end
  local buf, side, refused = find_buffer(job.resolved), nil, nil
  if buf then side = { path = job.resolved, old = content(buf) } else side, refused = open_side(job, job.resolved) end
  if not side then return nil, refused end
  if not buf and not side.bytes then return nil, refusal("missing", job.resolved .. " does not exist") end
  local place, problem = transfer.location(transfer_text(job, side), operation, context_of(job.request))
  if not place then return nil, refusal(problem.reason, problem.message, problem) end
  return place.file or job.resolved
end

local function continue_transfer(job, continue)
  local ok, file, refused = xpcall(destination_of, debug.traceback, job)
  if not ok then return finish(job, refusal("error", tostring(file))) end
  if not file then return finish(job, refused) end
  file = paths.absolute(file)
  if file and paths.leads_to(file, job.resolved) then
    job.inside = file
    return continue(job)
  end
  job.other = { file = file }
  authorize(job, job.other, continue)
end

function M.apply(request, on_result)
  assert(not vim.in_fast_event(), "straps-org: call edit.apply from the main loop")
  assert(vim.is_callable(on_result), "straps-org: edit.apply needs a function for the result")
  local wrong = check_request(request)
  if not wrong then
    request = vim.tbl_extend("force", request, { operations = vim.deepcopy(request.operations), text = vim.deepcopy(request.text) })
    request.transfer = vim.deepcopy(request.transfer)
    if request.transfer and request.transfer.op == "archive" then request.create = true end
    request.actor = vim.deepcopy(request.actor)
  end
  local job = { request = request, on_result = on_result, file = not wrong and paths.absolute(request.file) or nil }
  if not wrong and not job.file then wrong = "the path cannot be resolved" end
  if wrong then return finish(job, refusal("invalid", wrong)) end
  local continue = request.actor.kind == "agent" and enqueue or run_and_finish
  authorize(job, job, function() if request.transfer then continue_transfer(job, continue) else continue(job) end end)
end

return M
