local config = require("straps-org.config")
local disk = require("straps-org.disk")
local messages = require("straps-org.messages")

local function later(name)
  return setmetatable({}, { __index = function(_, key) return require("straps-org." .. name)[key] end })
end

local address, date, days = later("address"), later("date"), later("days")
local approval, index, links, parse = later("approval"), later("index"), later("links"), later("parse")
local paths, sessions = later("paths"), later("sessions")

local M = {}
local api, uv = vim.api, vim.uv

local DAY, MINUTE = 1440, 60000
local LATER, READ_AGAIN = 3600, 600
local WORDS = { ask = true, unattended = true }
local KNOWN = "Known are: ask and unattended"
local LINE = "^[ \t]*:[Aa][Uu][Tt][Oo][Ss][Tt][Aa][Rr][Tt]%+?:"
local SIZES = { h = 60, d = DAY, w = 7 * DAY }
local LONGEST_TITLE, MOST_DONES = 40, 10
local PRIVATE_FOLDER, PRIVATE_FILE = "0700", 384
local MARK_AGAIN, FRESH, NAMED = 30000, 150, 3
local START_FIELD, START_KEPT = 20, 5000
local NEEDS_TIME = "SCHEDULED needs a time, because its repeater counts hours"
local ENDS = { ended = true, failed = true, stopped = true }
local WAITS = { due = true, held = true, twice = true }
local CAN_END = { due = true, later = true }
local STARTS = { approved = true, unsaved = true, held = true, twice = true }

M.FIRST = 1500
M.SOON = 50
M.PROCESS_FILE = "/proc/%d/stat"
function M.clock() return os.time() end
function M.clocks() return uv.clock_gettime("realtime").sec, uv.hrtime() / 1e9 end
M.REQUEST = "This is a scheduled task. When it is finished, write the result into the log of the heading with org_update, and set DONE."
M.REQUEST_UNATTENDED = "Write the result only there. The text of this heading and the headings below it stay as they are. "
  .. "Collect the results of child sessions, and then finish."

local timer, has_tasks, read_at, is_waiting, marked_at = nil, false, nil, false, nil
local told, stages, starting, kept, last_change = {}, {}, {}, {}, nil
local marked_files = {}
local process_starts, own_start = {}, nil

local function shown(text)
  local cinch = require("straps-org.cinch")
  return (cinch.clipped((cinch.written(vim.trim((text:gsub("[%c%s]+", " "))))), LONGEST_TITLE))
end

function M.mode(value)
  local words = vim.split(value, "%s+", { trimempty = true })
  if #words == 0 then return nil, "AUTOSTART is empty. " .. KNOWN end
  if #words > 1 then return nil, "AUTOSTART has more than one word. " .. KNOWN end
  if WORDS[words[1]] then return words[1] end
  return nil, ("AUTOSTART: %s is unknown. %s"):format(shown(words[1]), KNOWN)
end

function M.now()
  local now = os.date("*t", M.clock())
  return date.day_number(now.year, now.month, now.day) * DAY + now.hour * 60 + now.min
end

local function first_time(value)
  if value.hour then return date.minutes(value) end
  local hour, minute = config.options().schedule.day_starts:match("^(%d+):(%d+)$")
  return days.number(value) * DAY + tonumber(hour) * 60 + tonumber(minute)
end

local function time_of(value, step)
  local repeater, first = value.repeater or value.stop and value.stop.repeater, first_time(value)
  if step == 0 then return first end
  if SIZES[repeater.unit] then return first + step * repeater.count * SIZES[repeater.unit] end
  local months = step * repeater.count * (repeater.unit == "y" and 12 or 1)
  return date.day_number(value.year, value.month + months, value.day) * DAY + first % DAY
end

local function step_before(value, now)
  local repeater = value.repeater or value.stop and value.stop.repeater
  if not date.repeats(value) then return 0 end
  if SIZES[repeater.unit] then return math.floor((now - first_time(value)) / (repeater.count * SIZES[repeater.unit])) end
  local year, month = date.from_day_number(math.floor(now / DAY))
  local size = repeater.count * (repeater.unit == "y" and 12 or 1)
  local step = math.floor(((year - value.year) * 12 + month - value.month) / size)
  while step > 0 and time_of(value, step) > now do step = step - 1 end
  return step
end

local function counts(value) return value and value.active and value.valid ~= false and date.is_shown(value) or false end

local function delay_of(value) return value.warning and days.days_of(value.warning) * DAY or 0 end

function M.latest(value, now)
  if not counts(value) then return nil end
  if now < first_time(value) + delay_of(value) then return nil end
  return time_of(value, step_before(value, now))
end

function M.following(value, now)
  if not counts(value) then return nil end
  local start = first_time(value) + delay_of(value)
  if now < start then return start end
  return date.repeats(value) and time_of(value, step_before(value, now) + 1) or nil
end

function M.text(minutes)
  local year, month, day = date.from_day_number(math.floor(minutes / DAY))
  local value = { year = year, month = month, day = day, hour = math.floor(minutes % DAY / 60), minute = minutes % 60 }
  return (date.format(value):sub(2, -2))
end

local function folder() return vim.fs.joinpath(vim.fn.stdpath("state"), "straps-org", "schedule") end
M.folder = folder
local function open_folder() return vim.fs.joinpath(vim.fn.stdpath("state"), "straps-org", "open") end
local function own_mark() return vim.fs.joinpath(open_folder(), uv.os_getpid() .. ".json") end

local function key_of(kind, ...) return vim.fn.sha256(table.concat({ kind, ... }, "\n")) end

local function put(path, flags, fields)
  if not pcall(vim.fn.mkdir, vim.fs.dirname(path), "p", PRIVATE_FOLDER) then return nil, vim.fs.dirname(path) .. " cannot be made" end
  local file, problem, code = uv.fs_open(path, flags, PRIVATE_FILE)
  if not file then return nil, problem, code end
  local text = vim.json.encode(fields)
  local written, reason = uv.fs_write(file, text)
  uv.fs_close(file)
  if written == #text then return true end
  uv.fs_unlink(path)
  return nil, reason or "the file was not written whole"
end

local function state_path(key) return vim.fs.joinpath(folder(), key .. ".json") end
local function claim_path(key, occurrence, try) return vim.fs.joinpath(folder(), ("%s.%d.%d.claim"):format(key, occurrence, try)) end

local function stop_path(key) return vim.fs.joinpath(folder(), key .. ".stop") end

local function replace(place, fields)
  local beside = ("%s.%d.%s"):format(place, uv.os_getpid(), uv.hrtime())
  local done, problem = put(beside, "wx", fields)
  if done then done, problem = uv.fs_rename(beside, place) end
  if done then return true end
  uv.fs_unlink(beside)
  return nil, problem
end

local function drop_old_claims(key, handled)
  for name in vim.fs.dir(folder()) do
    local occurrence = vim.startswith(name, key) and name:match("^%x+%.(%-?%d+)%.%d+%.claim$")
    if occurrence and tonumber(occurrence) < handled then uv.fs_unlink(vim.fs.joinpath(folder(), name)) end
  end
end

local function read_state(key) return kept[key] or disk.read_json(state_path(key)) or {} end

local function change_state(key, fields)
  local place = state_path(key)
  local state = vim.tbl_extend("force", read_state(key), fields)
  for name, value in pairs(state) do if value == vim.NIL then state[name] = nil end end
  local done, problem = replace(place, state)
  if not done then return nil, problem, state end
  kept[key] = nil
  return true
end

local function start_from_file(pid)
  local file = io.open(M.PROCESS_FILE:format(pid), "rb")
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  return vim.split((text or ""):match("^.*%) (.*)$") or "", " ", { plain = true })[START_FIELD]
end

local function start_from_ps(pid)
  local before = process_starts[pid]
  if before and uv.now() - before.at < START_KEPT then return before.text end
  local output = io.popen(("LC_ALL=C TZ=UTC0 ps -o lstart= -p %d 2>/dev/null"):format(pid))
  local text = output and vim.trim(output:read("*a") or "") or ""
  if output then output:close() end
  process_starts[pid] = { at = uv.now(), text = text ~= "" and text or nil }
  return process_starts[pid].text
end

function M.start_of(pid) return start_from_file(pid) or start_from_ps(pid) end

local function start_here()
  own_start = own_start or M.start_of(uv.os_getpid())
  return own_start
end

local function writer() return { pid = uv.os_getpid(), server = vim.v.servername, pid_start = start_here() } end

local function is_alive(by)
  if type(by.pid) ~= "number" or by.pid <= 0 then return false end
  if by.pid == uv.os_getpid() then
    return by.server == vim.v.servername and (not by.pid_start or by.pid_start == (start_here() or by.pid_start))
  end
  local _, _, code = uv.kill(by.pid, 0)
  if code == "ESRCH" then return false end
  local start = by.pid_start and M.start_of(by.pid)
  if start then return start == by.pid_start end
  return type(by.server) ~= "string" or by.server == "" or uv.fs_stat(by.server) ~= nil
end

local function is_org_buffer(buf)
  if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" then return false end
  local name = api.nvim_buf_get_name(buf)
  return name ~= "" and (vim.bo[buf].filetype == "org" or name:find("%.org$") ~= nil or name:find("%.org_archive$") ~= nil)
end

local function org_buffers(is_modified)
  return vim.tbl_filter(function(buf) return is_org_buffer(buf) and vim.bo[buf].modified == is_modified end, api.nvim_list_bufs())
end

local function unsaved_files()
  return vim.iter(org_buffers(true)):map(function(buf) return (paths.resolve(api.nvim_buf_get_name(buf))) end):totable()
end

local function mark_open(is_changed)
  if #api.nvim_list_uis() == 0 or not is_changed and marked_at and uv.now() - marked_at < MARK_AGAIN then return end
  local files = unsaved_files()
  if is_changed and vim.deep_equal(files, marked_files) then return end
  if not has_tasks and not marked_at and #files == 0 then return end
  local _, awake = M.clocks()
  local fields = vim.tbl_extend("force", writer(), { awake = awake, asks = has_tasks, unsaved = files })
  if replace(own_mark(), fields) then marked_at, marked_files = uv.now(), files end
end

local function unmark()
  if marked_at then uv.fs_unlink(own_mark()) end
  marked_at, marked_files = nil, {}
end

local function is_fresh(stat, by)
  local now, awake = M.clocks()
  if stat and math.abs(now - stat.mtime.sec) <= FRESH then return true end
  local age = by and type(by.awake) == "number" and awake - by.awake
  return age and age >= 0 and age <= FRESH
end

local function each_open(use)
  for name in vim.fs.dir(open_folder()) do
    local place = vim.fs.joinpath(open_folder(), name)
    local stat, by = uv.fs_stat(place), disk.read_json(place)
    if by and not is_alive(by) then uv.fs_unlink(place) else use(stat, by) end
  end
end

function M.is_neovim_open()
  local is_open = false
  each_open(function(stat, by) is_open = is_open or (not by or by.asks ~= false) and is_fresh(stat, by) or false end)
  return is_open
end

function M.unsaved_elsewhere(path)
  local found
  each_open(function(_, by)
    if by and by.pid ~= uv.os_getpid() and vim.list_contains(type(by.unsaved) == "table" and by.unsaved or {}, path) then
      found = ("%s has unsaved changes in another Neovim, with the process ID %d"):format(path, by.pid)
    end
  end)
  return found
end

local function is_unsaved(path) return vim.list_contains(unsaved_files(), path) or M.unsaved_elsewhere(path) ~= nil end

local function claims_of(key, occurrence)
  local last, by = 0, nil
  for name in vim.fs.dir(folder()) do
    local try = vim.startswith(name, key) and name:match("^%x+%." .. vim.pesc(tostring(occurrence)) .. "%.(%d+)%.claim$")
    if try and tonumber(try) > last then last = tonumber(try) end
  end
  if last > 0 then by = disk.read_json(claim_path(key, occurrence, last)) or {} end
  return last, by
end

local function property(outline, heading, name) return (parse.property(parse.properties(outline, heading), name)) end
M.property = property

local function is_left_out(outline, heading)
  if vim.tbl_contains(outline.settings.filetags, "ARCHIVE") then return true end
  while heading do
    if heading.commented or vim.tbl_contains(heading.tags, "ARCHIVE") then return true end
    heading = heading.parent
  end
  return false
end

local function read_mode(value, planned)
  local mode, problem = M.mode(value)
  local repeater = planned and planned.active and (planned.repeater or planned.stop and planned.stop.repeater)
  if mode and repeater and repeater.unit == "h" and not planned.hour then return nil, NEEDS_TIME end
  return mode, problem
end

local function written(value) return value and date.format(value) or nil end

local function task_of(outline, heading, path, id)
  local value = heading and property(outline, heading, "AUTOSTART")
  if not value then return nil end
  local planned = parse.planning(outline, heading).scheduled
  local mode, problem = read_mode(value, planned)
  local own = property(outline, heading, "ID")
  id = own and own:find("%S") and own or id
  local by_title = key_of("title", path, unpack(address.path(heading)))
  local has_state = heading.state ~= nil and not is_left_out(outline, heading)
  return { outline = outline, heading = heading, path = path, id = id, key = id and key_of("id", id) or by_title, by_title = by_title,
    mode = mode, problem = problem, date = planned, has_id = own ~= nil and own:find("%S") ~= nil,
    is_open = has_state and not heading.done, is_done = has_state and heading.done == true }
end

local function does_count(task) return task ~= nil and task.mode ~= nil and task.is_open and counts(task.date) end

function M.count() return #vim.tbl_filter(does_count, M.tasks()) end

function M.count_unusable()
  return #vim.tbl_filter(function(task) return task.problem ~= nil and not task.heading.done end, M.tasks())
end

local known = setmetatable({}, { __mode = "k" })

local function headings_in(outline)
  if known[outline] then return known[outline] end
  local out = {}
  for row, line in ipairs(outline.lines) do
    local heading = line:find(LINE) and parse.at(outline, row - 1)
    if heading and heading ~= out[#out] and property(outline, heading, "AUTOSTART") then out[#out + 1] = heading end
  end
  known[outline] = out
  return out
end

function M.tasks()
  local out = {}
  for _, entry in ipairs(index.entries()) do
    if not entry.path:find("%.org_archive$") then
      for _, heading in ipairs(headings_in(entry.outline)) do out[#out + 1] = task_of(entry.outline, heading, entry.path) end
    end
  end
  return out
end

local function last_repeat(task)
  local text = property(task.outline, task.heading, "LAST_REPEAT")
  local value = text and date.at(text, 0)
  return value and value.valid ~= false and value.hour and date.minutes(value) or -math.huge
end

local function dones_before(state, from)
  local out = {}
  for _, done in ipairs(type(state.dones) == "table" and state.dones or {}) do
    if type(done) ~= "table" or from and done.from == from then break end
    if type(done.at) == "number" then out[#out + 1] = done end
  end
  return out
end

local function handled_until(state, value)
  local handled = tonumber(state.handled) or -math.huge
  for _, done in ipairs(dones_before(state, written(value))) do handled = math.max(handled, done.at) end
  return handled
end

local function dones_with(state, from)
  local out = vim.tbl_filter(function(done) return done.at > (tonumber(state.handled) or -math.huge) end, dones_before(state, from))
  out[#out + 1] = { from = from, at = M.now() }
  return vim.list_slice(out, math.max(1, #out - MOST_DONES + 1))
end

local function state_of(task)
  local state = vim.deepcopy(read_state(task.key))
  local before = task.key ~= task.by_title and read_state(task.by_title) or {}
  state.handled = math.max(handled_until(state, task.date), handled_until(before, task.date), last_repeat(task))
  return state
end

local function has_agent_here(task)
  local record = task.id and require("straps-org.records").of_id(task.id)
  return record ~= nil and record.is_busy == true
end

local function is_approved(task, state)
  if task.mode ~= "unattended" or not task.has_id or state.approval_ended then return false end
  return approval.holds(task.outline, task.heading, task.path, task.id)
end

local function starts_alone(task, state) return (is_approved(task, state)) and require("straps-org.timer").starts_runs() end

local function waits_for_save(task, state)
  local holds, difference = is_approved(task, state)
  return (holds or difference ~= nil) and require("straps-org.timer").starts_runs() and is_unsaved(task.path)
end

local function is_put_off(state)
  local left = (tonumber(state.later) or 0) - M.clock()
  return left > 0 and left <= LATER
end

local function waiting_stage(task, state, latest)
  local last, by = claims_of(task.key, latest)
  if last > 0 then return is_alive(by) and "elsewhere" or "broken" end
  if task.id and #index.find_id(task.id) > 1 then return "twice" end
  if property(task.outline, task.heading, "AGENT") then return "held" end
  if waits_for_save(task, state) then return "unsaved" end
  if starts_alone(task, state) then return "approved" end
  return is_put_off(state) and "later" or "due"
end

local function stage_of(task, now)
  if task.is_done and task.mode and counts(task.date) and date.repeats(task.date) and not has_agent_here(task) then
    local state = state_of(task)
    return state.result == "unmoved" and "unmoved" or nil, nil, state
  end
  if not does_count(task) or has_agent_here(task) then return nil end
  local latest, state = M.latest(task.date, now), state_of(task)
  local runs = state.result == "started" and is_alive(state)
  if runs then return state.pid ~= uv.os_getpid() and "elsewhere" or nil, latest, state end
  if latest and latest > state.handled then return waiting_stage(task, state, latest), latest, state end
  if state.is_seen then return nil, latest, state end
  if state.result == "started" then return "broken", latest, state end
  return ENDS[state.result] and state.result or nil, latest, state
end

local function key_name(name) return require("straps-org.actions").by_name[name].keys[1] end
local function whole_key(name) return config.options().prefix .. key_name(name) end
function M.key(name) return whole_key(name) end

local function words_for(front, help, group)
  local short = "◆ " .. front
  local whole = help and ("%s: %s"):format(short, help) or short
  return { front = whole, title = "", back = "", short = short, least = "◆", shorter = help and { short } or nil, group = group,
    wins = true, is_schedule = true }
end

local function next_step(task, state)
  if property(task.outline, task.heading, "AGENT") then return key_name("agent_release") .. " takes it back" end
  return state.session and key_name("agent_open") .. " shows it" or key_name("agent_assign") .. " starts it again"
end

local MAKE = {
  due = function() return words_for("due, waits for your yes", key_name("agent_assign") .. " shows it", "waiting") end,
  held = function() return words_for("due, an agent holds it", key_name("agent_release") .. " takes it back", "waiting") end,
  twice = function() return words_for("due, its ID is at two places", nil, "waiting") end,
  later = function(_, state)
    return words_for("due, asks again at " .. os.date("%H:%M", state.later), key_name("agent_assign") .. " shows it")
  end,
  approved = function() return words_for("due, starts by itself", key_name("agent_assign") .. " shows it") end,
  unsaved = function() return words_for("due, waits until its file is saved", key_name("agent_assign") .. " shows it") end,
  elsewhere = function(_, state)
    return state.is_alone and words_for("works unattended", key_name("agent_stop") .. " stops it") or words_for("works in another Neovim")
  end,
  broken = function(task, state) return words_for("its run did not end", next_step(task, state), "waiting") end,
  ended = function(task, state) return words_for("ended without DONE", next_step(task, state), "waiting") end,
  failed = function(task, state) return words_for("its run failed", next_step(task, state), "failed") end,
  stopped = function(task, state) return words_for("stopped without DONE", next_step(task, state), "waiting") end,
  unmoved = function() return words_for("done, but its date did not move", "set TODO and then DONE", "waiting") end,
}

local function wrong_words(problem)
  local is_date = problem == NEEDS_TIME
  return { front = "! " .. problem, title = "", back = "", group = "failed", is_schedule = true,
    short = is_date and "! SCHEDULED needs a time" or "! AUTOSTART: " .. KNOWN:lower(), least = is_date and "! SCHEDULED" or "! AUTOSTART" }
end

local function place_key(id, path, heading)
  return id and id:find("%S") and id or path .. "\n" .. table.concat(address.path(heading), "\n")
end

function M.words(value, id, outline, heading, path)
  local mode, problem = read_mode(value, parse.planning(outline, heading).scheduled)
  if not mode then return not heading.done and wrong_words(problem) or nil end
  return next(stages) and (stages[place_key(id, path, heading)] or {}).words or nil
end

local function show_stages(new)
  local old, changed = stages, {}
  for key, each in pairs(new) do if not vim.deep_equal(each, old[key]) then changed[each.id or false] = true end end
  for key, each in pairs(old) do if not new[key] then changed[each.id or false] = true end end
  stages = new
  for id in pairs(changed) do
    api.nvim_exec_autocmds("User", { pattern = "StrapsOrgAgent", modeline = false, data = { id = id, is_plan = true } })
  end
end

local function quoted(title) return ('"%s"'):format(shown(links.plain(title))) end
local function name_of(task) return quoted(address.title(task.heading)) end

local TEXTS = {
  due = "%s is due. %s shows the question",
  held = "%s is due, and an agent that is not at work here holds it. %s goes there",
  twice = "%s is due, and its ID is at two places, so it cannot start. %s shows the question",
}
local RANKS = { due = 1, twice = 2, held = 3, later = 4 }

local function found_now(now)
  local out, new = {}, {}
  local tasks = M.tasks()
  has_tasks = #tasks > 0
  for _, task in ipairs(tasks) do
    local stage, latest, state = stage_of(task, now)
    if stage then
      new[place_key(task.has_id and task.id or nil, task.path, task.heading)] = { id = task.has_id and task.id or nil,
        words = MAKE[stage](task, state) }
      out[#out + 1] = { task = task, stage = stage, latest = latest or 0, later = state.later, state = state,
        is_alone = STARTS[stage] and (stage == "unsaved" or starts_alone(task, state)) or false }
    end
  end
  show_stages(new)
  table.sort(out, function(a, b)
    if a.latest ~= b.latest then return a.latest < b.latest end
    if a.task.path ~= b.task.path then return a.task.path < b.task.path end
    return a.task.heading.row < b.task.heading.row
  end)
  return out
end

local function waiting(found) return vim.tbl_filter(function(each) return WAITS[each.stage] and not each.is_alone end, found) end

local function text_for(list)
  local key = whole_key("scheduled_task")
  if #list == 1 then return TEXTS[list[1].stage]:format(name_of(list[1].task), key) end
  return ("%d scheduled tasks are due. %s shows the first question"):format(#list, key)
end

local function tell(list)
  if #list == 0 then return end
  local is_told = {}
  for _, each in ipairs(list) do is_told[each.task.key] = true end
  local function still_waits()
    return vim.iter(waiting(found_now(M.now()))):any(function(each) return is_told[each.task.key] == true end)
  end
  messages.show_if(still_waits, "Org: " .. text_for(list), vim.log.levels.INFO)
end

function M.end_changed()
  local out = {}
  for _, each in ipairs(found_now(M.now())) do
    local reason = CAN_END[each.stage] and select(2, is_approved(each.task, each.state))
    if reason and not is_unsaved(each.task.path) then
      each.reason = reason
      M.end_approval({ key = each.task.key, title = address.title(each.task.heading) }, reason)
      out[#out + 1] = each
    end
  end
  return out
end

function M.end_text(reason)
  return ("Its approval for unattended runs ended, because %s. %s at the heading shows the question"):format(reason, M.key("agent_assign"))
end

function M.look()
  if #api.nvim_list_uis() == 0 or not sessions.available() or not index.status().complete then return end
  local before, has_ended = told, {}
  told = {}
  for _, each in ipairs(M.end_changed()) do
    if M.is_first_time(each, "changed") then
      has_ended[each.task.key] = true
      messages.show(("Org: %s is due. %s"):format(name_of(each.task), M.end_text(each.reason)))
    end
  end
  tell(vim.tbl_filter(function(each)
    local token = ("%s %d %s %s"):format(each.task.key, each.latest, each.stage, each.later or "")
    local is_new = not before[token] and not told[token]
    told[token] = true
    return is_new and not has_ended[each.task.key]
  end, waiting(found_now(M.now()))))
  mark_open()
end

function M.due() return waiting(found_now(M.now())) end

function M.runs()
  local list = vim.tbl_filter(function(each) return each.is_alone end, found_now(M.now()))
  local places, failed_at = {}, {}
  for place, each in ipairs(list) do
    places[each], failed_at[each] = place, each.state.failed_start == each.latest and tonumber(each.state.failed_at) or 0
  end
  table.sort(list, function(a, b)
    if failed_at[a] ~= failed_at[b] then return failed_at[a] < failed_at[b] end
    return places[a] < places[b]
  end)
  return list
end

function M.killed()
  local out, now = {}, M.now()
  for _, task in ipairs(M.tasks()) do
    local state = task.mode and read_state(task.key) or {}
    local was_started = state.result == "started" and state.is_alone == true and not is_alive(state)
    if was_started or task.mode == "unattended" and task.has_id and state.result ~= "started" and stage_of(task, now) == "broken" then
      out[#out + 1] = { task = task, state = state, was_started = was_started,
        latest = was_started and state.occurrence or M.latest(task.date, now) or 0 }
    end
  end
  return out
end

local function told_path(each, reason)
  return vim.fs.joinpath(folder(), ("%s.%d.%s.told"):format(each.task.key, each.latest, reason or tostring(tonumber(each.later) or 0)))
end

local function drop_told(list, only_other_dates)
  local dates, places = {}, {}
  for _, each in ipairs(list) do
    dates[each.task.key] = dates[each.task.key] or {}
    dates[each.task.key][each.latest], places[told_path(each)] = true, true
  end
  for name in vim.fs.dir(folder()) do
    local place = vim.fs.joinpath(folder(), name)
    local key, occurrence, reason = name:match("^(%x+)%.(%-?%d+)%.([%w_]+)%.told$")
    if key and dates[key] then
      local is_other = not only_other_dates and tonumber(reason) ~= nil and not places[place]
      if is_other or not dates[key][tonumber(occurrence)] then uv.fs_unlink(place) end
    end
  end
end

function M.is_first_time(each, reason)
  local done, _, code = put(told_path(each, reason), "wx", writer())
  if done then
    local same = vim.tbl_filter(function(task) return task.key == each.task.key end, M.tasks())
    drop_told(vim.tbl_map(function(task) return { task = task, latest = M.latest(task.date, M.now()) or 0 } end, same), true)
  end
  return code ~= "EEXIST"
end

function M.give_back(list) for _, each in ipairs(list) do uv.fs_unlink(told_path(each)) end end

function M.take_untold(list)
  local taken = {}
  for _, each in ipairs(list) do
    local done, problem, code = put(told_path(each), "wx", vim.tbl_extend("force", writer(), { is_unknown = true }))
    if done then
      taken[#taken + 1] = each
    elseif code ~= "EEXIST" then
      M.give_back(taken)
      return nil, problem
    end
  end
  drop_told(list)
  return taken
end

function M.confirm_told(list) for _, each in ipairs(list) do put(told_path(each), "w", writer()) end end

function M.unknown(list)
  return vim.tbl_filter(function(each) return (disk.read_json(told_path(each)) or {}).is_unknown == true end, list)
end

function M.outside_text(list)
  local names = vim.tbl_map(function(each) return name_of(each.task) end, vim.list_slice(list, 1, NAMED))
  local more = #list > NAMED and (" and %d more"):format(#list - NAMED) or ""
  local is_held = not vim.iter(list):any(function(each) return each.stage ~= "held" end)
  local hint = is_held and "An agent that is not at work holds %s. In Neovim, %s goes there" or "In Neovim, %s shows the question"
  local key, object = whole_key("scheduled_task"), #list == 1 and "it" or "them"
  return #list == 1 and "A scheduled task is due" or ("%d scheduled tasks are due"):format(#list),
    ("%s%s\n%s"):format(table.concat(names, ", "), more, is_held and hint:format(object, key) or hint:format(key))
end

function M.check() require("straps-org.timer").check() end

function M.tell_rest() tell(index.status().complete and waiting(found_now(M.now())) or {}) end

function M.of(outline, heading, path, id)
  local task = task_of(outline, heading, path, id)
  if not task or task.problem then return nil, task and task.problem end
  if not does_count(task) then return nil end
  local latest, state = M.latest(task.date, M.now()), state_of(task)
  local is_due = starting[task.key]
  local claim_key = task.has_id and task.key or task.by_title
  if is_due == nil then is_due = latest ~= nil and latest > state.handled and (claims_of(claim_key, latest)) == 0 end
  local is_held = is_approved(task, state)
  return { key = task.key, claim_key = claim_key, id = task.id, has_id = task.has_id, path = path, occurrence = latest or 0,
    date = task.date, last_repeat = property(outline, heading, "LAST_REPEAT"), title = address.title(heading), is_due = is_due,
    mode = task.mode, is_approved = is_held, approval_ended = state.approval_ended,
    starts_alone = is_held and require("straps-org.timer").starts_runs() }
end

function M.has_moved(about, outline, heading, is_repeated)
  if written(parse.planning(outline, heading).scheduled) == written(about.date) then return false end
  return is_repeated or property(outline, heading, "LAST_REPEAT") ~= about.last_repeat
end

function M.refusal(about)
  if not about.has_id then return nil end
  local unread = index.unread()
  if unread then return ("it is not known whether its ID is at two places, because %s"):format(unread) end
  local places = index.find_id(about.id)
  if #places < 2 then return nil end
  local other = vim.iter(places):find(function(place) return place.path ~= about.path end) or places[1]
  return ("its ID is at %d places, also in %s. Give the copy another ID"):format(#places, other.path)
end

local function every(value)
  local repeater = date.repeats(value) and (value.repeater or value.stop.repeater)
  return repeater and (", with the repeater %s%d%s"):format(repeater.mark, repeater.count, repeater.unit) or ", without a repeater"
end

function M.fact_text(about)
  local following = M.following(about.date, about.is_due and about.occurrence or M.now())
  if about.is_due then return "due since " .. M.text(about.occurrence) .. every(about.date) end
  return "not due now, " .. (following and "next on " .. M.text(following) or "with no later date") .. every(about.date)
end

local function when_again(about)
  local following = M.following(about.date, math.max(about.occurrence, M.now()))
  return following and "the task waits for " .. M.text(following) or "the task has no later date, so it does not ask again"
end

function M.next_start(about)
  if about.is_due then return "it is due now and starts within 10 minutes if no other run works" end
  local following = M.following(about.date, M.now())
  return following and M.text(following) or "no later date, so it does not start"
end

function M.runs_in_a_week(about)
  local repeater = date.repeats(about.date) and (about.date.repeater or about.date.stop.repeater)
  local size = repeater and SIZES[repeater.unit]
  return size and math.max(1, math.ceil(7 * DAY / (size * repeater.count))) or 1
end

function M.approve(about)
  local done, problem = change_state(about.key, { id = about.id, path = about.path, title = about.title, later = vim.NIL,
    approval_ended = vim.NIL })
  uv.fs_unlink(told_path({ task = about, latest = about.occurrence }, "changed"))
  M.look_soon()
  if not done then return nil, "the approval could not be noted: " .. tostring(problem) end
  return true
end

function M.note_failed_start(about) return change_state(about.key, { failed_start = about.occurrence, failed_at = M.clock() }) end

function M.note_time(about, clock) return change_state(about.key, { last = M.clock(), clock = clock }) end

function M.ask_to_stop(key) return replace(stop_path(key), writer()) end

function M.is_stop_wanted(about) return uv.fs_stat(stop_path(about.key)) ~= nil end

function M.note_repair(each, reason) return change_state(each.task.key, { result = "failed", reason = reason, is_alone = vim.NIL }) end

function M.no_or_later(about) return ("With n, %s. With l, it asks again in an hour"):format(when_again(about)) end

function M.answer(about, answer)
  local fields = { id = about.id, path = about.path, title = about.title, answer = answer, is_seen = true }
  if answer == "no" then fields.handled, fields.later = about.occurrence, vim.NIL else fields.later = M.clock() + LATER end
  local done, problem = change_state(about.key, fields)
  if not done then return nil, "the answer could not be kept: " .. tostring(problem) end
  return answer == "no" and when_again(about) or "the task asks again at " .. os.date("%H:%M", fields.later)
end

function M.claim(about)
  local state = read_state(about.key)
  if state.result == "started" and state.pid ~= uv.os_getpid() and is_alive(state) then return nil, "it works in another Neovim", true end
  if about.is_due and handled_until(state, about.date) >= about.occurrence then
    return nil, "it was answered in another Neovim meanwhile", true
  end
  local try = about.is_due and 1 or (claims_of(about.claim_key, about.occurrence)) + 1
  local place = claim_path(about.claim_key, about.occurrence, try)
  local done, problem, code = put(place, "wx", writer())
  if done then
    starting[about.key] = about.is_due
    return place
  end
  if code == "EEXIST" then return nil, "another Neovim starts it now", true end
  return nil, "its start could not be noted: " .. tostring(problem)
end

function M.unclaim(about, place)
  starting[about.key] = nil
  uv.fs_unlink(place)
end

local function note(about, fields, key)
  key = key or about.key
  local done, problem, state = change_state(key, fields)
  if done then return end
  kept[key] = state
  messages.show(("Org: the state of %s could not be noted: %s"):format(quoted(about.title), tostring(problem)))
end

function M.end_approval(about, reason) note(about, { approval_ended = reason }) end

function M.begun(about, session, alone)
  starting[about.key] = nil
  uv.fs_unlink(stop_path(about.key))
  local handled = math.max(M.now(), about.occurrence)
  about.is_alone = alone ~= nil
  local given = alone or { is_alone = vim.NIL, agent = vim.NIL, clock = vim.NIL, last = vim.NIL }
  note(about, vim.tbl_extend("force", writer(), { id = about.id, path = about.path, title = about.title, answer = "yes", handled = handled,
    later = vim.NIL, occurrence = about.occurrence,
    result = "started", started = M.clock(), session = session, reason = vim.NIL, is_seen = vim.NIL,
    failed_start = vim.NIL, failed_at = vim.NIL }, given))
  drop_old_claims(about.claim_key, about.has_id and about.occurrence or math.huge)
  M.look_soon()
end

function M.broke(about, reason)
  starting[about.key] = nil
  note(about, { id = about.id, path = about.path, title = about.title, handled = math.max(M.now(), about.occurrence), result = "failed",
    reason = tostring(reason), session = vim.NIL, is_seen = vim.NIL }, #index.find_id(about.id) == 0 and about.claim_key or nil)
  M.look_soon()
end

local END_TEXTS = { ended = "%s ended without DONE. %s at the heading opens its session",
  failed = "the run of %s failed. %s at the heading opens its session",
  unmoved = "%s is done, but its date did not move, so it does not come again. Set it to TODO and then to DONE, and the date moves" }

local function result_of(about, phase, outline, heading, is_done, is_repeated)
  if heading and heading.done then
    local value = parse.planning(outline, heading).scheduled
    return counts(value) and date.repeats(value) and "unmoved" or "done"
  end
  if heading and M.has_moved(about, outline, heading, is_repeated) or not heading and is_done then return "done" end
  return phase == "finished" and "ended" or phase
end

function M.result(about) return read_state(about.key).result end
function M.is_result_open(about) return M.result(about) == "started" end

function M.stopping(about, phase) note(about, { result = phase == "finished" and "ended" or phase }) end

function M.ended(about, phase, outline, heading, is_done, is_repeated)
  local result = result_of(about, phase, outline, heading, is_done, is_repeated)
  note(about, { result = result, is_seen = result == "done" or vim.NIL })
  if END_TEXTS[result] and (result == "unmoved" or not about.is_alone) then
    messages.show("Org: " .. END_TEXTS[result]:format(quoted(about.title), whole_key("agent_open")))
  end
  M.look_soon()
end

local function finish_date(outline, heading, path, fields_for)
  local task = task_of(outline, heading, path)
  if not task or not task.mode then return end
  local state = read_state(task.key)
  local is_at_work = state.result == "started" and is_alive(state)
  change_state(task.key, vim.tbl_extend("force", { id = task.has_id and task.id or nil, path = path, title = address.title(heading),
    later = vim.NIL, is_seen = not is_at_work or nil }, fields_for(state)))
  M.look_soon()
end

function M.handled(outline, heading, path) finish_date(outline, heading, path, function() return { handled = M.now() } end) end

function M.saved(outline, heading, path)
  local task = task_of(outline, heading, path)
  local state = task and read_state(task.key)
  if not state or type(state.session) ~= "string" then return nil end
  return { path = state.session, is_elsewhere = state.result == "started" and state.pid ~= uv.os_getpid() and is_alive(state),
    pid = state.pid, is_alone = state.is_alone == true, key = task.key }
end

function M.seen(outline, heading, path)
  local task = task_of(outline, heading, path)
  local stage, latest = nil, nil
  if task then stage, latest = stage_of(task, M.now()) end
  if not (ENDS[stage] or stage == "broken") then return end
  change_state(task.key, { is_seen = true, handled = latest })
  M.look_soon()
end

function M.next(ctx)
  local agents, jump = require("straps-org.agents"), require("straps-org.jump")
  local unread = index.unread()
  if unread then return messages.answer("Org: " .. unread) end
  local found = found_now(M.now())
  local asks = vim.tbl_filter(function(each) return WAITS[each.stage] and not each.is_alone or each.stage == "later" end, found)
  local place
  for _, name in ipairs({ "agenda", "columnview" }) do
    local shown_in = package.loaded["straps-org." .. name]
    place = place or shown_in and shown_in.place_here()
  end
  if ctx.heading and ctx.buf then
    place = { path = paths.resolve(api.nvim_buf_get_name(ctx.buf)), address = address.of(ctx.state.outline, ctx.heading) }
  end
  local function is_here(each)
    if not place or place.path ~= each.task.path then return false end
    local ok, heading = address.find(each.task.outline, place.address)
    return ok and heading ~= nil and heading.row == each.task.heading.row
  end
  local first = vim.iter(asks):find(is_here)
  for _, each in ipairs(first and {} or asks) do
    if not first or RANKS[each.stage] < RANKS[first.stage] then first = each end
  end
  if not first then return messages.answer("Org: no scheduled task is due", vim.log.levels.INFO) end
  local at = address.of(first.task.outline, first.task.heading)
  if first.stage ~= "held" then return agents.assign_at(first.task.path, at) end
  jump.to(first.task.path, at)
  messages.answer(("Org: %s is due: %s takes it back, and then the question can come"):format(name_of(first.task),
    whole_key("agent_release")))
end

local function guarded_look()
  local ok, problem = pcall(M.look)
  if ok then return end
  M.stop()
  messages.show("Org: scheduled tasks are not checked any more: " .. tostring(problem), vim.log.levels.ERROR)
end

function M.look_soon()
  if is_waiting or not timer then return end
  is_waiting = true
  vim.defer_fn(function()
    is_waiting = false
    guarded_look()
  end, M.SOON)
end

local function read_and_look()
  read_at = uv.now()
  index.refresh(function(status)
    if status.complete then return guarded_look() end
    if status.failure then messages.show_once("Org: scheduled tasks are not checked: " .. status.failure) end
  end)
end

local function each_minute()
  if #api.nvim_list_uis() == 0 or not timer or not sessions.available() then return end
  for _, buf in ipairs(org_buffers(false)) do require("straps-org.save").reload(buf) end
  if has_tasks or not read_at or uv.now() - read_at >= READ_AGAIN * 1000 then return read_and_look() end
  guarded_look()
end

function M.stop()
  if timer then timer:close() end
  timer = nil
  unmark()
  api.nvim_create_augroup("StrapsOrgSchedule", { clear = true })
end

local function on_change(event)
  local data = event.data
  if type(data) ~= "table" or type(data.old) ~= "table" then return end
  last_change = { path = data.path, old = data.old }
  vim.schedule(function() last_change = nil end)
end

local function date_before(path, at)
  if not last_change or last_change.path ~= path then return nil end
  local outline = parse.outline(last_change.old, config.for_lines(last_change.old, path))
  local ok, heading = address.find(outline, at)
  if not ok and at.line then
    heading = parse.at(outline, at.line - 1)
    ok = heading and heading.row == at.line - 1 and vim.deep_equal(address.path(heading), at.path)
  end
  return ok and heading and written(parse.planning(outline, heading).scheduled) or nil
end

local function on_state(event)
  local data = event.data
  if type(data) ~= "table" or not data.done or data.bookkeeping or not data.address then return end
  local entry = index.fresh(data.path)
  local ok, heading = false, nil
  if entry then ok, heading = address.find(entry.outline, data.address) end
  if not ok or not heading or not property(entry.outline, heading, "AUTOSTART") then return end
  local from = date_before(data.path, data.address)
  finish_date(entry.outline, heading, entry.path, function(state) return { dones = dones_with(state, from) } end)
end

function M.setup()
  M.stop()
  local group = api.nvim_create_augroup("StrapsOrgSchedule", { clear = true })
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgChanged", callback = on_change })
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgState", callback = on_state })
  api.nvim_create_autocmd("BufWritePost", { group = group, callback = function(event)
    if vim.bo[event.buf].filetype == "org" then M.look_soon() end
  end })
  local has_old_event = vim.fn.exists("##BufModifiedSet") == 1
  api.nvim_create_autocmd(has_old_event and "BufModifiedSet" or "OptionSet", { group = group, pattern = has_old_event and "*" or "modified",
    callback = function() mark_open(true) end })
  api.nvim_create_autocmd("BufUnload", { group = group, callback = function()
    if #marked_files > 0 then vim.schedule(function() if timer then mark_open(true) end end) end
  end })
  api.nvim_create_autocmd("VimLeavePre", { group = group, callback = unmark })
  timer = uv.new_timer()
  local minute = vim.schedule_wrap(each_minute)
  timer:start(M.FIRST, 0, vim.schedule_wrap(function()
    if not timer then return end
    each_minute()
    timer:start(MINUTE - uv.clock_gettime("realtime").sec % 60 * 1000, MINUTE, minute)
  end))
end

return M
