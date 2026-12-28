local M = {}

M.defaults = {
  files = {},
  notebooks = vim.fs.joinpath(vim.fn.stdpath("data"), "straps", "collab"),
  todo = { "TODO | DONE" },
  priorities = { highest = "A", lowest = "C", default = "B" },
  archive = "%s_archive::",
  log_drawer = "LOGBOOK",
  repeat_to_state = false,
  startup = { "logdone", "logrepeat", "logdrawer" },
  usage_properties = { "AGENT_REQUESTS", "AGENT_INPUT_TOKENS", "AGENT_OUTPUT_TOKENS" },
  looks = {},
  prefix = "<Leader>o",
  inherit_tags = true,
  own_tags = {},
  agenda = {
    span = "week",
    week_start = 1,
    start_day = "",
    warning_days = 14,
    repeats = true,
    skip_done_deadline = false,
    skip_done_scheduled = false,
    hide_tags = false,
    hide_empty = false,
    log = false,
    report = false,
    grid = { 8, 10, 12, 14, 16, 18, 20 },
    grid_on = "today",
    window = "split",
    height = 16,
    sort = {
      agenda = { "time-up", "late-down", "priority-down" },
      tasks = { "priority-down", "deadline-up" },
      match = { "priority-down" },
      search = {},
    },
  },
  views = {},
  clock = { state = false, note = false },
  notes = false,
  capture = {
    t = { about = "task", template = "* TODO %?\n  %u" },
    n = { about = "note", template = "* %?\n  %U\n  %a" },
  },
  link_types = {},
  link_ids = false,
  copy_ids = true,
  source = { window = "split", headers = { tangle = "no", noweb = "no" }, languages = {}, extensions = {},
    run = {}, timeout = 600, most_lines = 1000 },
  export = { folder = false, author = false, email = false, language = "en", style = false, math = false, open = false, options = {},
    pandoc = "pandoc", latex = "pdflatex" },
  exporters = {}, server = true, motion = true,
  columns = { default = "%25ITEM %TODO %3PRIORITY %TAGS" },
  formulas = { constants = {}, duration = "hours" },
  agents = { models = {}, states = { running = "", waiting = "", done = "REVIEW", stopped = "", failed = "" } },
  remind = { active = false, before = { 10, 0 }, kinds = { deadline = true, scheduled = true, date = true }, all_day = false,
    notify = false },
  schedule = { day_starts = "9:00" },
}

local options = vim.deepcopy(M.defaults)
local generation = 0

local function check(condition, message) if not condition then error("straps-org: " .. message, 0) end end

local LOOKS = { open = true, running = true, waiting = true, done = true, dropped = true, failed = true }

local function text_list(value, name)
  if type(value) == "string" then return { value } end
  check(type(value) == "table" and vim.islist(value), name .. " must be a list of strings")
  local out = {}
  for _, entry in ipairs(value) do
    if name == "todo" and type(entry) == "table" and vim.islist(entry) then
      for _, word in ipairs(entry) do check(type(word) == "string", "a todo sequence must be a list of strings") end
      entry = table.concat(entry, " ")
    end
    check(type(entry) == "string", name .. " must be a list of strings")
    out[#out + 1] = entry
  end
  return out
end

local function todo_list(value)
  local out = text_list(value, "todo")
  local one_sequence = type(value) == "table" and #out > 1
  for index, entry in ipairs(out) do
    if type(value) == "table" and type(value[index]) == "table" or entry:find("%s") then one_sequence = false end
  end
  if one_sequence then out = { table.concat(out, " ") } end
  check(#out > 0, "todo needs at least one state")
  for _, entry in ipairs(out) do check(entry:find("[^%s|]"), "each todo sequence needs at least one state") end
  return out
end

local SPANS = { day = true, week = true, month = true, year = true }

local function check_span(value, name)
  check(SPANS[value] or type(value) == "number" and value >= 1 and value <= 366 and value % 1 == 0,
    name .. " must be day, week, month, year or a number of days")
end

local function sort_list(value, name)
  local out = text_list(value, name)
  for _, word in ipairs(out) do check(require("straps-org.days").is_sort_key(word), ("%s: %s is not a sort rule"):format(name, word)) end
  return out
end

local function one_of(...)
  local allowed = { ... }
  return function(value, name) check(vim.tbl_contains(allowed, value), name .. " must be " .. table.concat(allowed, ", ")) end
end

local function whole_number(low, high)
  return function(value, name)
    local good = type(value) == "number" and value % 1 == 0 and value >= low and value <= high
    check(good, ("%s must be a number from %d to %d"):format(name, low, high))
  end
end

local function flag(value, name) check(type(value) == "boolean", name .. " must be true or false") end

local AGENDA = {
  span = check_span,
  week_start = whole_number(0, 6),
  start_day = function(value, name) check(value == "" or tostring(value):find("^[+-]%d+[dwm]$"), name .. " must be a step such as -1d") end,
  warning_days = whole_number(0, 366),
  repeats = function(value, name)
    local good = type(value) == "boolean" or value == "next" or type(value) == "number" and value >= 1
    check(good, name .. ' must be true, false, "next" or a number')
  end,
  skip_done_deadline = flag,
  skip_done_scheduled = flag,
  hide_tags = flag,
  hide_empty = flag,
  log = flag,
  report = flag,
  grid = function(value, name)
    check(type(value) == "table" and vim.islist(value), name .. " must be a list of hours")
    for _, hour in ipairs(value) do
      check(type(hour) == "number" and hour >= 0 and hour < 24, name .. " must be a list of hours below 24")
    end
  end,
  grid_on = one_of("today", "day", "always", "never"),
  window = one_of("split", "vsplit", "tab", "current"),
  height = whole_number(3, 500),
}

local CLOCK = {
  state = function(value, name) check(value == false or type(value) == "string" and value ~= "", name .. " must be a state or false") end,
  note = flag,
}

local function word_table(value, name)
  check(type(value) == "table", name .. " must be a table")
  for key, word in pairs(value) do
    check(type(key) == "string" and (type(word) == "string" or type(word) == "number"), name .. " must hold names and text")
  end
end

local STDIN_LANGUAGES = { python = true, py = true, js = true, javascript = true }

local function program_table(value, name)
  check(type(value) == "table", name .. " must be a table")
  for language, entry in pairs(value) do
    local place = ("%s.%s"):format(name, tostring(language))
    check(type(language) == "string" and type(entry) == "table", place .. " must be a list of words, or a table with compile and run")
    local commands = entry
    if entry.run then
      for key in pairs(entry) do check(key == "run" or key == "compile", place .. ": unknown option " .. tostring(key)) end
      commands = { entry.compile, entry.run }
    else
      commands = { entry }
    end
    local takes_file = false
    for _, command in pairs(commands) do
      check(type(command) == "table" and vim.islist(command) and #command > 0, place .. " must hold lists of words")
      for _, word in ipairs(command) do
        check(type(word) == "string" and word ~= "" and not word:find("%z"), place .. " must hold lists of words")
        takes_file = takes_file or word:find("{file}", 1, true) ~= nil
      end
    end
    check(takes_file or STDIN_LANGUAGES[language:lower()] and not entry.run, place .. " must name {file}")
  end
end

local function count_from_one(value, name)
  check(type(value) == "number" and value >= 1 and value % 1 == 0, name .. " must be a whole number from 1")
end

local SOURCE = { run = program_table, timeout = count_from_one, most_lines = count_from_one,
  window = one_of("split", "vsplit", "tab", "current"), headers = word_table, languages = word_table,
  extensions = word_table }

local function text_or_false(value, name)
  check(value == false or type(value) == "string" and value ~= "", name .. " must be text or false")
end

local EXPORT = { folder = text_or_false, author = text_or_false, email = text_or_false, language = text_or_false, style = text_or_false,
  math = text_or_false, open = flag, options = function(value, name) check(type(value) == "table", name .. " must be a table") end,
  pandoc = function(value, name) check(type(value) == "string" and value ~= "", name .. " must be a program") end,
  latex = function(value, name)
    check(type(value) == "string" and vim.fs.basename(value):find("^pdflatex") ~= nil, name
      .. " must be pdflatex or a path to it. Other LaTeX programs can read files outside the export")
  end }

local REMIND = {
  active = flag,
  before = function(value, name)
    check(vim.islist(value) and #value > 0 and #value <= 20, name .. " must be a list of minutes")
    for _, each in ipairs(value) do check(type(each) == "number" and each >= 0 and each <= 40320 and each % 1 == 0, name
      .. " must be a list of minutes") end
  end,
  kinds = function(value, name)
    check(vim.islist(value), name .. " must be a list")
    for _, each in ipairs(value) do check(each == "deadline" or each == "scheduled" or each == "date", name
      .. " takes deadline, scheduled and date") end
  end,
  all_day = function(value, name)
    local hour, minute = tostring(value):match("^(%d%d?):(%d%d)$")
    check(value == false or hour and tonumber(hour) < 24 and tonumber(minute) < 60, name .. " must be a time such as 9:00, or false")
  end,
  notify = function(value, name) check(value == false or vim.is_callable(value), name .. " must be a function or false") end,
}

local function remind_options(given, new)
  if given == true then given = { active = true } end
  check(type(given) == "table", "remind must be a table, or true")
  if next(given) and given.active == nil then new.active = true end
  for name, value in pairs(given) do
    check(REMIND[name], "remind: unknown option " .. tostring(name))
    REMIND[name](value, "remind." .. name)
    if name == "kinds" then
      new.kinds = {}
      for _, each in ipairs(value) do new.kinds[each] = true end
    elseif name == "all_day" and value then
      local hour, minute = value:match("^(%d+):(%d+)$")
      new.all_day = tonumber(hour) * 60 + tonumber(minute)
    else
      new[name] = value
    end
  end
end

local function schedule_options(given, new)
  check(type(given) == "table", "schedule must be a table")
  for name, value in pairs(given) do
    check(name == "day_starts", "schedule: unknown option " .. tostring(name))
    local hour, minute = tostring(value):match("^(%d%d?):(%d%d)$")
    check(hour and tonumber(hour) < 24 and tonumber(minute) < 60, "schedule.day_starts must be a time such as 9:00")
    new.day_starts = value
  end
end

local function exporter_options(given)
  check(type(given) == "table", "exporters must be a table")
  local out = {}
  for key, one in pairs(given) do
    local where = "exporters." .. tostring(key)
    check(type(key) == "string" and vim.fn.strchars(key) == 1, "the name of an exporter is one key")
    check(type(one) == "table" and type(one.about) == "string" and vim.is_callable(one.run), where .. " needs about and run")
    check(one.name == nil or type(one.name) == "string" and one.name:find("^%w+$"), where .. ".name must be one word")
    out[key] = { about = one.about, run = one.run, name = one.name }
  end
  return out
end

local LINK_TYPE = { follow = true, url = true, complete = true, about = true }

local function link_type_options(types)
  check(type(types) == "table", "link_types must be a table")
  local inline, out = require("straps-org.inline"), {}
  for name, kind in pairs(types) do
    local where = "link_types." .. tostring(name)
    check(type(name) == "string" and name:find("^%l[%w+-]*$"), "link_types: a type is one word in small letters")
    check(not inline.is_own_type(name), where .. ": this type exists already")
    if type(kind) == "string" then kind = { url = kind } end
    check(type(kind) == "table", where .. " must be an address or a table")
    for field, value in pairs(kind) do
      check(LINK_TYPE[field], where .. ": unknown field " .. tostring(field))
      if field == "url" or field == "about" then check(type(value) == "string" and value ~= "", ("%s.%s must be text"):format(where, field))
      else check(vim.is_callable(value), ("%s.%s must be a function"):format(where, field)) end
    end
    check(kind.follow or kind.url, where .. " needs follow or url")
    out[name] = vim.tbl_extend("force", {}, kind)
  end
  return out
end

local PARTS = { agenda = true, tasks = true, match = true, search = true }
local PART_FIELDS = { type = true, title = true, match = true, files = true, filter = true, sort = true, without = true }
local PLANS = { past = true, future = true, all = true, near = true, far = true }

local function agenda_options(given)
  local out = vim.deepcopy(M.defaults.agenda)
  check(type(given) == "table", "agenda must be a table")
  for name, value in pairs(given) do
    if name == "sort" then
      check(type(value) == "table", "agenda.sort must be a table")
      for part, words in pairs(value) do
        check(PARTS[part], "agenda.sort: unknown part " .. tostring(part))
        out.sort[part] = sort_list(words, "agenda.sort." .. part)
      end
    else
      check(AGENDA[name], "unknown option agenda." .. tostring(name))
      AGENDA[name](value, "agenda." .. name)
      out[name] = vim.deepcopy(value)
    end
  end
  return out
end

local function view_options(given)
  check(type(given) == "table", "views must be a table")
  local query, out = require("straps-org.query"), {}
  for name, view in pairs(given) do
    local at = "views." .. tostring(name)
    check(type(name) == "string" and name:find("^%S+$"), "the name of a view is one word")
    check(type(view) == "table", at .. " must be a table")
    local parts = view.parts or { view }
    check(vim.islist(parts) and #parts > 0, at .. ".parts must be a list")
    local made = { about = view.about or name, parts = {} }
    check(type(made.about) == "string", at .. ".about must be text")
    local shared = {}
    for field, value in pairs(view.parts and view or {}) do if field ~= "parts" and field ~= "about" then shared[field] = value end end
    for index, own in ipairs(parts) do
      check(type(own) == "table", ("%s part %d must be a table"):format(at, index))
      local part = vim.tbl_extend("force", shared, own)
      local where, copy = ("%s part %d"):format(at, index), {}
      check(PARTS[part.type] or part.type == "agents", where .. ": type must be agenda, tasks, match, search or agents")
      for field, value in pairs(part) do
        if AGENDA[field] then
          AGENDA[field](value, where .. ": " .. field)
        elseif field == "files" or field == "sort" then
          value = field == "sort" and sort_list(value, where .. ": sort") or text_list(value, where .. ": files")
        elseif field == "without" then
          check(type(value) == "table", where .. ": without must be a table")
          for kind, which in pairs(value) do
            local good = (kind == "deadline" or kind == "scheduled") and PLANS[which]
            check(good, where .. ": without has deadline or scheduled = past, future, near, far or all")
          end
        else
          check(PART_FIELDS[field] or field == "about" and parts[1] == view, where .. ": unknown field " .. tostring(field))
          check(type(value) == "string", ("%s: %s must be text"):format(where, field))
        end
        copy[field] = vim.deepcopy(value)
      end
      check(part.type ~= "match" and part.type ~= "search" or part.match, where .. " needs match")
      local _, problem
      if part.match then _, problem = query[part.type == "search" and "text" or "match"](part.match) end
      check(not problem, ("%s: match: %s"):format(where, tostring(problem)))
      if part.filter then _, problem = query.filter(part.filter) end
      check(not problem, ("%s: filter: %s"):format(where, tostring(problem)))
      made.parts[index] = copy
    end
    out[name] = made
  end
  return out
end

local function resolve_entries(new)
  local paths = require("straps-org.paths")
  local function resolve_list(list, name)
    for index, value in ipairs(list) do
      local found, reason = paths.entry(value)
      check(found, name .. ": " .. tostring(reason))
      list[index] = found
    end
  end
  resolve_list(new.files, "files")
  for name, view in pairs(new.views) do
    for _, part in ipairs(view.parts) do resolve_list(part.files or {}, "views." .. name) end
  end
  local found, reason = paths.directory(new.notebooks)
  check(found, "notebooks: " .. tostring(reason))
  new.notebooks = found
end

local function agent_options(given, agents)
  check(type(given) == "table", "agents must be a table")
  for name, value in pairs(given) do
    check(agents[name], "agents: unknown option " .. tostring(name))
    if name == "models" then
      agents.models = text_list(value, "agents.models")
    else
      check(type(value) == "table", "agents.states must be a table")
      for phase, word in pairs(value) do
        check(agents.states[phase], "agents.states: unknown phase " .. tostring(phase))
        check(type(word) == "string" and not word:find("%s"), ("agents.states.%s must be one word, or empty"):format(phase))
        agents.states[phase] = word
      end
    end
  end
end

local RESERVED = {
  AGENT = true, AGENT_LAST = true, ARCHIVE = true, AUTOSTART = true, BUDGET = true, CATEGORY = true, CHECK = true, COOKIE_DATA = true,
  CUSTOM_ID = true, DEPENDS = true, EFFORT = true, END = true, ID = true, LAST_REPEAT = true, MODEL = true, PROPERTIES = true,
  REPEAT_TO_STATE = true,
  TOOLS = true, UNNUMBERED = true,
}

local function check_usage_names(names)
  local seen = {}
  for index, name in ipairs(names) do
    local key = name:upper()
    check(name:find("^[%w_-]+$"), "usage_properties: each name is one word of letters, digits, _ and -")
    check(not RESERVED[key] and not key:find("^ARCHIVE_") and not key:find("^EXPORT_"),
      ("usage_properties: %s has another meaning"):format(name))
    check(not seen[key], "usage_properties: each name occurs once")
    seen[key] = index
  end
  check(#names >= 3, "usage_properties needs three names: requests, input tokens and output tokens")
end

local FORMULAS = {
  constants = function(value, name)
    check(type(value) == "table", name .. " must be a table of name = value")
    for key, each in pairs(value) do
      check(type(key) == "string" and key:find("^%a[%w_]*$"), name .. ": a name has letters, digits and _")
      check(type(each) == "number" or type(each) == "string", ("%s.%s must be a number or text"):format(name, tostring(key)))
    end
  end,
  duration = one_of("days", "hours", "minutes", "seconds"),
}

function M.setup(opts)
  opts = opts or {}
  for name in pairs(opts) do check(M.defaults[name] ~= nil, "unknown option " .. tostring(name)) end
  local new = vim.deepcopy(M.defaults)
  for _, name in ipairs({ "files", "startup", "usage_properties", "own_tags" }) do
    if opts[name] ~= nil then new[name] = text_list(opts[name], name) end
  end
  check_usage_names(new.usage_properties)
  agent_options(opts.agents or {}, new.agents)
  if opts.todo ~= nil then new.todo = todo_list(opts.todo) end
  for _, name in ipairs({ "archive", "log_drawer", "notebooks", "prefix" }) do
    if opts[name] ~= nil then
      check(type(opts[name]) == "string" and opts[name] ~= "", name .. " must be text")
      new[name] = opts[name]
    end
  end
  check(M.is_drawer_name(new.log_drawer), "log_drawer must be one word of letters, digits, _ and -, and not PROPERTIES or END")
  local target = opts.repeat_to_state
  check(target == nil or type(target) == "boolean" or type(target) == "string", "repeat_to_state must be a state, true or false")
  new.repeat_to_state = target or false
  if opts.inherit_tags ~= nil then
    flag(opts.inherit_tags, "inherit_tags")
    new.inherit_tags = opts.inherit_tags
  end
  new.agenda, new.views = agenda_options(opts.agenda or {}), opts.views and view_options(opts.views) or {}
  check(opts.clock == nil or type(opts.clock) == "table", "clock must be a table")
  for name, value in pairs(opts.clock or {}) do
    check(CLOCK[name], "clock: unknown option " .. tostring(name))
    CLOCK[name](value, "clock." .. name)
    new.clock[name] = value
  end
  check(opts.export == nil or type(opts.export) == "table", "export must be a table")
  for name, value in pairs(opts.export or {}) do
    check(EXPORT[name], "export: unknown option " .. tostring(name))
    EXPORT[name](value, "export." .. name)
    new.export[name] = vim.deepcopy(value)
  end
  new.exporters = exporter_options(opts.exporters or {})
  remind_options(opts.remind or {}, new.remind)
  schedule_options(opts.schedule or {}, new.schedule)
  if opts.motion ~= nil then
    flag(opts.motion, "motion")
    new.motion = opts.motion
  end
  if opts.server ~= nil then
    flag(opts.server, "server")
    new.server = opts.server
  end
  check(opts.source == nil or type(opts.source) == "table", "source must be a table")
  for name, value in pairs(opts.source or {}) do
    check(SOURCE[name], "source: unknown option " .. tostring(name))
    SOURCE[name](value, "source." .. name)
    if type(value) ~= "table" then new.source[name] = value else
      for key, word in pairs(value) do new.source[name][name == "headers" and key:gsub("^:", "") or key:lower()] = vim.deepcopy(word) end
    end
  end
  check(opts.columns == nil or type(opts.columns) == "table", "columns must be a table")
  for name, value in pairs(opts.columns or {}) do
    check(name == "default", "columns: unknown option " .. tostring(name))
    check(type(value) == "string" and value:find("%%%d*[%w_-]"), "columns.default must be text such as %25ITEM %TODO")
    new.columns.default = value
  end
  check(opts.formulas == nil or type(opts.formulas) == "table", "formulas must be a table")
  for name, value in pairs(opts.formulas or {}) do
    check(FORMULAS[name], "formulas: unknown option " .. tostring(name))
    FORMULAS[name](value, "formulas." .. name)
    new.formulas[name] = vim.deepcopy(value)
  end
  new.link_types = opts.link_types and link_type_options(opts.link_types) or {}
  if opts.copy_ids ~= nil then
    flag(opts.copy_ids, "copy_ids")
    new.copy_ids = opts.copy_ids
  end
  if opts.link_ids ~= nil then
    flag(opts.link_ids, "link_ids")
    new.link_ids = opts.link_ids
  end
  if opts.capture ~= nil then new.capture = opts.capture end
  new.capture = require("straps-org.templates").check(new.capture)
  check(not opts.notes or type(opts.notes) == "string", "notes must be the path of a file")
  new.notes = opts.notes and vim.fs.normalize(opts.notes) or false
  resolve_entries(new)
  check(opts.priorities == nil or type(opts.priorities) == "table", "priorities must be a table")
  for name, value in pairs(opts.priorities or {}) do
    check(new.priorities[name], "unknown priority setting " .. tostring(name))
    local number = tostring(value):find("^%d%d?$") and tonumber(value)
    check(tostring(value):find("^%a$") or number and number < 65, "a priority is one letter or a number below 65")
    new.priorities[name] = tostring(value)
  end
  check(opts.looks == nil or type(opts.looks) == "table", "looks must be a table of state = look")
  for state, look in pairs(opts.looks or {}) do
    check(type(state) == "string" and LOOKS[look],
      "looks: each state needs one of " .. table.concat(vim.fn.sort(vim.tbl_keys(LOOKS)), ", "))
    new.looks[state] = look
  end
  if next(new.link_types) or package.loaded["straps-org.inline"] then
    require("straps-org.inline").set_link_types(vim.tbl_keys(new.link_types))
  end
  options = new
  generation = generation + 1
end

function M.options()
  if type(options.notebooks) == "string" then resolve_entries(options) end
  return options
end
function M.generation() return generation end

local LITERAL = { src = true, example = true, export = true, comment = true, verse = true }

local LOG_WORDS = {
  logdone = { "done", "time" }, lognotedone = { "done", "note" }, nologdone = { "done" },
  logrepeat = { "repeated", "time" }, lognoterepeat = { "repeated", "note" }, nologrepeat = { "repeated" },
  logreschedule = { "reschedule", "time" }, lognotereschedule = { "reschedule", "note" }, nologreschedule = { "reschedule" },
  logredeadline = { "redeadline", "time" }, lognoteredeadline = { "redeadline", "note" }, nologredeadline = { "redeadline" },
  logrefile = { "refile", "time" }, lognoterefile = { "refile", "note" }, nologrefile = { "refile" },
  logdrawer = { "drawer", true }, nologdrawer = { "drawer" },
}

local function trim_end(text) return text:sub(1, (text:match("^.*[^ \t]()") or 1) - 1) end

local function closing_line(lines, index, close)
  for i = index + 1, #lines do
    local line = lines[i]
    if line:byte(1) == 42 and line:find("^%*+ ") then return nil, i end
    if line:find("#+", 1, true) and line:lower():find(close) then return i end
  end
  return nil, #lines + 1
end

local function latex_ends(lines, index)
  local names = {}
  for i = index, #lines do
    if lines[i]:find("^%*+ ") then return names, i end
    local name = lines[i]:find("\\", 1, true) and lines[i]:lower():match("^.*\\end{([%w*]+)}%s*$")
    if name then
      names[name] = names[name] or { at = 1 }
      table.insert(names[name], i)
    end
  end
  return names, #lines + 1
end

local function keyword_at(lines, row)
  local key, value = lines[row + 1]:match("^%s*#%+(%S-):%s*(.*)$")
  return key and { key = key:upper(), value = trim_end(value), row = row }
end

local function parsed_keywords(lines, row)
  local parse = require("straps-org.parse")
  local first, last = row, row + 1
  while first > 0 and not lines[first + 1]:find("^%*+ ") do first = first - 1 end
  while last < #lines and not lines[last + 1]:find("^%*+ ") do last = last + 1 end
  local outline, out = parse.outline(vim.list_slice(lines, first + 1, last), {}), {}
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if node.type == "keyword" then out[#out + 1] = keyword_at(lines, first + node.row) end
      visit(node.children)
    end
  end
  visit(parse.section(outline, outline.headings[1]).elements)
  return out, first, last
end

local function resolve_sections(lines, found, rows)
  local done = 0
  for _, row in ipairs(rows) do
    if row >= done then
      local exact, first, last = parsed_keywords(lines, row)
      found = vim.tbl_filter(function(entry) return entry.row < first or entry.row >= last end, found)
      vim.list_extend(found, exact)
      done = last
    end
  end
  table.sort(found, function(a, b) return a.row < b.row end)
  return found
end

local function keywords(lines)
  local ends, ends_until, unsure = {}, 0, {}
  local function passed(from, to)
    for i = from + 1, to - 1 do
      local line = lines[i]
      if line:find("^%s*#%+%S-:") or line:find("^%s*#%+[Bb][Ee][Gg][Ii][Nn]_") or line:find("^%s*\\[Bb][Ee][Gg][Ii][Nn]{") then
        unsure[#unsure + 1] = from - 1
        break
      end
    end
    return to
  end
  local found, i, open_until = {}, 1, {}
  local function skip(index, pattern)
    if index < (open_until[pattern] or 0) then return index end
    local close, searched = closing_line(lines, index, pattern)
    if not close then open_until[pattern] = searched end
    return close or index
  end
  while i <= #lines do
    local line = lines[i]
    if line:find("#+", 1, true) then
      local keyword = keyword_at(lines, i - 1)
      if keyword then
        found[#found + 1] = keyword
      else
        local kind = line:match("^%s*#%+[Bb][Ee][Gg][Ii][Nn]_(%S+)")
        kind = kind and kind:lower()
        if LITERAL[kind] then i = passed(i, skip(i, "^%s*#%+end_" .. kind .. "%s*$")) end
      end
    elseif line:find("\\", 1, true) then
      local name = line:match("^%s*\\[Bb][Ee][Gg][Ii][Nn]{([%w*]+)}")
      if name then
        if i >= ends_until then ends, ends_until = latex_ends(lines, i) end
        local rows = ends[name:lower()]
        while rows and rows[rows.at] and rows[rows.at] < i do rows.at = rows.at + 1 end
        i = passed(i, rows and rows[rows.at] or i)
      end
    end
    i = i + 1
  end
  return #unsure > 0 and resolve_sections(lines, found, unsure) or found
end

local function read_state(word)
  local name, flags
  if word:sub(-1) == ")" then name, flags = word:match("^([^(]+)%((.-)%)$") end
  local state = { name = name or word }
  if flags then
    state.key = flags:match("^[^@!/\128-\255]") or flags:match("^[\194-\244][\128-\191]+")
    local marks = flags:sub(#(state.key or "") + 1)
    state.enter = marks:match("^([@!])$") or marks:match("^([@!])/[@!]$")
    state.leave = marks:match("^[@!]?/([@!])$")
  end
  return state
end

function M.local_log(value, settings)
  local out = { states = {} }
  for word in value:gmatch("%S+") do
    local rule = LOG_WORDS[word:lower()]
    if rule and (rule[1] == "done" or rule[1] == "repeated") then
      out[rule[1]] = rule[2]
    elseif not rule then
      local state = read_state(word)
      if settings.states[state.name] then out.states[state.name] = state end
    end
  end
  return out
end

function M.is_drawer_name(name)
  return name:find("^[%w_\128-\255-]+$") ~= nil and name:upper() ~= "PROPERTIES" and name:upper() ~= "END"
end

local function sequence(text, kind)
  local out, bar = { kind = kind }, nil
  for word in text:gmatch("%S+") do
    if word == "|" then
      bar = bar or #out
    else
      out[#out + 1] = read_state(word)
    end
  end
  bar = bar or #out - 1
  for index, state in ipairs(out) do state.done = index > bar end
  return out
end

local function tag_words(out, text)
  local group
  for word in text:gmatch("%S+") do
    if word == "{" or word == "[" then
      group = { exclusive = word == "{" }
    elseif word == "}" or word == "]" then
      group = nil
    elseif word == ":" then
      if group and #out > 0 then group.head = out[#out].name end
    else
      local name, key
      if word:sub(-1) == ")" then name, key = word:match("^([^(]+)%((.-)%)$") end
      out[#out + 1] = { name = name or word, key = key, group = group }
    end
  end
end

local function tag_list(text)
  local out = {}
  for tag in text:gmatch("[^:%s]+") do out[#out + 1] = tag end
  return out
end

function M.split(text)
  local lines = vim.split((text:gsub("^\239\187\191", ""):gsub("\r\n", "\n")), "\n", { plain = true })
  if lines[#lines] == "" then lines[#lines] = nil end
  return lines
end

local function why_not_text(text)
  local start = text:sub(1, 2)
  if start == "\255\254" or start == "\254\255" then return "it is written in UTF-16 or UTF-32" end
  if text:find("%z") then return "it has NUL bytes" end
  if text:find("\r%f[^\r\n]") then return "it has line endings of old Macs" end
end

local function read_file(path)
  local stat = vim.uv.fs_stat(path)
  local file = stat and stat.type == "file" and io.open(path, "rb")
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  if not text then return nil end
  local reason = why_not_text(text)
  if reason then return nil, reason end
  return M.split(text)
end

local MAX_SETUP_FILES = 50

local function why_unread(path)
  local stat, problem, code = vim.uv.fs_stat(path)
  if not stat then return code == "ENOENT" and "it does not exist" or problem end
  return stat.type == "file" and "it cannot be read" or "it is not a file"
end

local function with_setup_files(lines, path, read, seen, files, main, unread)
  local out = {}
  for _, keyword in ipairs(keywords(lines)) do
    out[#out + 1] = keyword
    if keyword.key == "SETUPFILE" then
      local target = keyword.value:match('^"(.*)"$') or keyword.value
      if target:find("^%a+://") then
        unread[#unread + 1] = { path = target, reason = "only files on this computer are read" }
      elseif target ~= "" then
        if not target:find("^/") and not target:find("^~/") then
          target = vim.fs.joinpath(path and vim.fs.dirname(path) or vim.fn.getcwd(), target)
        end
        target = vim.fs.normalize(target, { expand_env = false })
        local paths = require("straps-org.paths")
        local key = paths.resolve(target) or target
        if not seen[key] and #files >= MAX_SETUP_FILES then
          seen[key] = true
          unread[#unread + 1] = { path = target, reason = ("only the first %d setup files are read"):format(MAX_SETUP_FILES) }
        elseif not seen[key] then
          seen[key] = true
          local allowed, refused, resolved = paths.includable(target, main)
          local content, not_text
          if allowed then content, not_text = read(resolved) end
          files[#files + 1] = { path = target, found = content ~= nil, refused = refused }
          if not content then unread[#unread + 1] = { path = target, reason = refused or not_text or why_unread(resolved) } end
          for _, nested in ipairs(content and with_setup_files(content, target, read, seen, files, main, unread) or {}) do
            nested.row = nil
            out[#out + 1] = nested
          end
        end
      end
    end
  end
  return out
end

function M.setup_keywords(lines, path)
  local all = with_setup_files(lines, path, read_file, { [require("straps-org.paths").resolve(path) or path] = true }, {}, path, {})
  return vim.tbl_filter(function(keyword) return keyword.row == nil end, all)
end

local lenders = {}

function M.lend(path, lines, from) lenders[path] = lines and { lines = lines, path = from } or nil end

function M.for_lines(lines, path, read)
  local files, unread = {}, {}
  local found = { todo = {}, tags = {}, filetags = {}, properties = {}, setting_lines = {}, startup = {}, link_words = {},
    added_properties = {}, empty_properties = {}, property_values = {} }
  local seen = path and { [require("straps-org.paths").resolve(path) or path] = true } or {}
  local all = with_setup_files(lines, path, read or read_file, seen, files, path, unread)
  local lender = path and lenders[path]
  local lent = lender and with_setup_files(lender.lines, lender.path, read or read_file, {}, {}, lender.path, unread) or {}
  for _, keyword in ipairs(lent) do
    if keyword.key ~= "FILETAGS" then all[#all + 1] = vim.tbl_extend("force", keyword, { row = false }) end
  end
  for _, keyword in ipairs(all) do
    local key, value = keyword.key, keyword.value
    if key == "TODO" or key == "SEQ_TODO" or key == "TYP_TODO" then
      local seq = sequence(value, key == "TYP_TODO" and "type" or "sequence")
      if #seq > 0 then found.todo[#found.todo + 1] = seq end
    elseif key == "PRIORITIES" then
      local highest, lowest, default = value:match("^(%w+)%s+(%w+)%s+(%w+)$")
      if highest and not found.priorities then found.priorities = { highest = highest, lowest = lowest, default = default } end
    elseif key == "ARCHIVE" then
      found.archive = found.archive or value
    elseif key == "CATEGORY" then
      if keyword.row then found.own_category = value else found.category = found.category or value end
    elseif key == "TAGS" then
      tag_words(found.tags, value)
    elseif key == "FILETAGS" then
      vim.list_extend(found.filetags, tag_list(value))
    elseif key == "PROPERTY" then
      local name, content = value:match("^(%S+)%s*(.*)$")
      if name then
        local base = name:match("^(.*)%+$")
        name = (base or name):upper()
        if keyword.row then table.insert(found.setting_lines, { name = name, adds = base ~= nil, value = content }) end
        if base then found.added_properties[name] = true end
        if content == "" then found.empty_properties[name] = true
        elseif base and found.properties[name] then table.insert(found.properties[name], content)
        else found.properties[name] = { content } end
        if not base and content ~= "" then
          found.property_values[name] = found.property_values[name] or {}
          table.insert(found.property_values[name], content)
        end
      end
    elseif key == "LINK" then
      local name, url = value:match('^"([^"]+)"%s+(.*)$')
      if not name then name, url = value:match("^(%S+)%s+(.*)$") end
      if name and url ~= "" then found.link_words[name] = found.link_words[name] or url end
    elseif key == "SETUPFILE" and keyword.row then
      table.insert(found.setting_lines, { setup_file = value })
    elseif key == "STARTUP" then
      for word in value:gmatch("%S+") do found.startup[#found.startup + 1] = word end
    end
  end
  for name, contents in pairs(found.properties) do found.properties[name] = table.concat(contents, " ") end
  if #found.todo == 0 then
    for _, text in ipairs(options.todo) do found.todo[#found.todo + 1] = sequence(text, "sequence") end
  end
  local startup, log = vim.list_extend(vim.list_extend({}, options.startup), found.startup), {}
  for _, word in ipairs(startup) do
    local rule = LOG_WORDS[word:lower()]
    if rule then log[rule[1]] = rule[2] end
  end
  local states = {}
  for _, seq in ipairs(found.todo) do
    for index, state in ipairs(seq) do
      state.sequence, state.index = seq, index
      states[state.name] = states[state.name] or state
    end
  end
  return {
    sequences = found.todo,
    states = states,
    priorities = found.priorities or vim.deepcopy(options.priorities),
    archive = found.archive or options.archive,
    tags = found.tags,
    filetags = found.filetags,
    properties = found.properties,
    added_properties = found.added_properties,
    empty_properties = found.empty_properties,
    property_values = found.property_values,
    setting_lines = found.setting_lines,
    category = found.own_category or found.category,
    link_words = found.link_words,
    startup = startup,
    log = log,
    log_drawer = options.log_drawer,
    usage_properties = vim.deepcopy(options.usage_properties),
    setup_files = files,
    unread_setup = unread,
    generation = generation,
    again = function(changed) return M.for_lines(changed, path, read) end,
  }
end

return M
