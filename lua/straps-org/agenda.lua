local actions = require("straps-org.actions")
local address = require("straps-org.address")
local calendar = require("straps-org.calendar")
local chars = require("straps-org.chars")
local chord = require("straps-org.chord")
local cinch = require("straps-org.cinch")
local config = require("straps-org.config")
local date = require("straps-org.date")
local days = require("straps-org.days")
local facts = require("straps-org.facts")
local grid = require("straps-org.grid")
local index = require("straps-org.index")
local look = require("straps-org.look")
local mappings = require("straps-org.mappings")
local menu = require("straps-org.menu")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local property_question = require("straps-org.property_question")
local query = require("straps-org.query")
local refile = require("straps-org.refile")
local strap = require("straps-org.strap")
local timeline = require("straps-org.timeline")
local tutorial = require("straps-org.tutorial")
local worked = require("straps-org.clock")
local messages = require("straps-org.messages")
local clipped = strap.clipped

local M = {}
local api, fn = vim.api, vim.fn
local NS = api.nvim_create_namespace("straps-org-agenda")
local TIMES = api.nvim_create_namespace("straps-org-agenda-times")
local NAME = "org://agenda"
local LABEL = 18
local NARROW = 70
local WEEKDAY_NAMES = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

local current

local function say(message, level) messages.answer("Org: " .. message, level) end

local function today_number() return days.number(calendar.today()) end

local function now_minutes()
  local now = os.date("*t")
  return now.hour * 60 + now.min
end

local function clock(minutes) return ("%02d:%02d"):format(math.floor(minutes / 60), minutes % 60) end

local function plural(count, word) return ("%d %s%s"):format(count, word, count == 1 and "" or "s") end

local function range_of(view, options)
  local span, year, month = view.span or options.span, date.from_day_number(view.day)
  if type(span) == "number" then return view.day, span end
  if span == "day" then return view.day, 1 end
  if span == "week" then
    local first = view.day
    if options.start_day == "" then first = first - (calendar.weekday_number(first) - options.week_start) % 7 end
    return first, 7
  end
  local first = date.day_number(year, span == "month" and month or 1, 1)
  local after = span == "month" and date.day_number(year, month + 1, 1) or date.day_number(year + 1, 1, 1)
  return first, after - first
end

local function day_text(day, with_year)
  local year, month, number = date.from_day_number(day)
  return ("%d %s%s"):format(number, calendar.MONTHS[month], with_year and " " .. year or "")
end

local function range_title(span, first, count)
  local year, month = date.from_day_number(first)
  if span == "month" then return calendar.MONTHS[month] .. " " .. year end
  if span == "year" then return tostring(year) end
  if count == 1 then return WEEKDAY_NAMES[calendar.weekday_number(first) + 1] .. " " .. day_text(first, true) end
  local week = span == "week" and ("Week %d, "):format(tonumber(os.date("!%V", (first + 3) * 86400))) or ""
  local last = first + count - 1
  local last_year, last_month = date.from_day_number(last)
  if last_year == year and last_month == month then
    return ("%s%d to %s"):format(week, select(3, date.from_day_number(first)), day_text(last, true))
  end
  return ("%s%s to %s"):format(week, day_text(first, last_year ~= year), day_text(last, true))
end

local function label_of(item)
  local time = item.first and clock(item.first) .. (item.last and "-" .. clock(item.last) or "") or ""
  local function with(word)
    if item.parts then word = ("%s%d of %d"):format(word ~= "" and word .. " " or "", item.part, item.parts) end
    return time == "" and word or time .. " " .. word
  end
  if item.kind == "deadline" then
    if item.offset > 0 then return plural(item.offset, "day") .. " late", "StrapsOrgLate" end
    local soon = item.offset >= -3 and not item.record.done
    if item.offset < 0 then return "due in " .. plural(-item.offset, "day"), soon and "StrapsOrgSoon" or "StrapsOrgDim" end
    return with("due"), soon and "StrapsOrgSoon" or "StrapsOrgDim"
  elseif item.kind == "scheduled" then
    if item.offset > 0 then return "since " .. plural(item.offset, "day"), "StrapsOrgSoon" end
    return with("start"), "StrapsOrgDate"
  elseif item.kind == "closed" then
    return with("done"), look.state("done")
  elseif item.kind == "clock" then
    local spent = item.minutes and ("%d:%02d"):format(math.floor(item.minutes / 60), item.minutes % 60) or "now"
    return clock(item.first) .. " worked " .. spent, "StrapsOrgDim"
  elseif item.parts then
    return with(""), "StrapsOrgDate"
  end
  return time, "StrapsOrgDate"
end

local function plan_label(record)
  local today, planning = today_number(), record.planning
  for _, kind in ipairs({ "deadline", "scheduled" }) do
    local value = planning[kind]
    if value and date.is_shown(value) and not record.done then
      local now = days.standing(value, today)
      if kind == "deadline" or now.offset >= 0 then
        return label_of({ record = record, kind = kind, offset = now.offset, part = now.part, parts = now.parts, date = value })
      end
      return "starts in " .. plural(-now.offset, "day"), "StrapsOrgDim"
    end
  end
  return "", nil
end

local soonest, timer = nil, nil

local function note_time(seconds)
  if seconds and (not soonest or seconds < soonest) then soonest = seconds end
end

local function facts_of(record)
  if not rawget(record, "facts") then rawset(record, "facts", facts.of(record.outline, record.heading)) end
  return record.facts
end

local function title_of(record)
  if not rawget(record, "drawn") then
    rawset(record, "drawn", grid.chunks(record.heading.title, "title", record.done and "StrapsOrgTitleDone" or "StrapsOrgTitle"))
  end
  return record.drawn
end

local function item_row(view, item, width, options, label, group)
  local record = item.record
  local info = facts_of(record).look_again(record.path)
  if info.plan and info.plan.in_agenda then info.plan = vim.tbl_extend("force", info.plan, info.plan.in_agenda) end
  local heading, narrow = record.heading, width < NARROW
  if info.now and info.now.phase == "running" then note_time(info.now.seconds) end
  if not label then label, group = label_of(item) end
  local room = narrow and 12 or LABEL
  if chars.width(label) > room then label = label:gsub("%-%d%d:%d%d", "", 1) end
  local marked = view.marks[item.key]
  local out = { { marked and "▌ " or "  ", "StrapsOrgSoon" }, { label .. (" "):rep(math.max(1, room - chars.width(label) + 1)), group } }
  local kind, state_look = strap.kind_of(info), strap.look(info)
  local buckle = strap.buckle(2, state_look, info)
  local group_of_sign = state_look and look.state(state_look) or look.gradient(kind, 1)
  item.places = strap.places(info, buckle, group_of_sign, strap.width_of(out))
  out[#out + 1] = { buckle, group_of_sign }
  if heading.priority then
    local highest = heading.priority:upper() == record.settings.priorities.highest:upper()
    out[#out + 1] = { heading.priority .. " ", highest and "StrapsOrgHigh" or "StrapsOrgDim" }
  end
  local tail = {}
  if info.look then tail[1] = { " " .. info.word, look.state(info.look) } end
  local needs_sign = narrow and info.now and info.now.leaves
  if info.total > 0 and not needs_sign then tail[#tail + 1] = { ("  %d/%d"):format(info.done, info.total), "StrapsOrgDim" } end
  if not narrow then
    local tags = vim.tbl_filter(function(tag) return tag ~= record.category end, options.hide_tags and {} or record.tags)
    if #tags > 0 then tail[#tail + 1] = { "  " .. table.concat(tags, " "), "StrapsOrgTag" } end
    vim.list_extend(tail, strap.time(info))
    tail[#tail + 1] = { "  " .. record.category, "StrapsOrgDim" }
  end
  local title = title_of(record)
  if #title == 0 then title = { { "(no title)", "StrapsOrgDim" } } end
  local used, tail_width = strap.width_of(out), strap.width_of(tail)
  if info.agent or info.plan and info.plan.is_schedule then
    local least = math.min(strap.width_of(title), narrow and 14 or 24)
    local agent, is_told = strap.agent(info, width - used - tail_width - least - 2, item.kind == "agents")
    if used + tail_width + math.min(least, 8) + strap.width_of(agent) + 2 > width then agent, is_told = {}, false end
    local sign = info.now and not is_told and cinch.leaving_sign(info.now) or {}
    if used + tail_width + strap.width_of(sign) + 10 <= width then vim.list_extend(tail, sign) end
    vim.list_extend(tail, agent)
    tail_width = strap.width_of(tail)
  end
  local stitches = info.total > 0 and 3 * #info.marks + 3 or 0
  local room = width - used - strap.width_of(title) - tail_width - (stitches > 0 and stitches + 3 or 2)
  vim.list_extend(tail, strap.last_agent(info, room))
  tail_width = strap.width_of(tail)
  vim.list_extend(out, clipped(title, math.max(8, width - used - tail_width - 2)))
  used = strap.width_of(out)
  local free = width - used - tail_width - 1
  local figure = info.now and cinch.figure(info.now, info.look, free - 6) or {}
  local wanted = stitches + (#figure > 0 and strap.width_of(figure) + 2 or 0)
  local band = math.min(wanted, free - 2)
  if band >= 4 then
    out[#out + 1] = { " " }
    local char, marks = info.agent and "╌" or "─", info.total > 0 and info.marks or {}
    vim.list_extend(out, strap.band(kind, char, used, band, width, marks, figure, item.places))
    if item.places.strap then item.places.strap.at = used + 1 end
    free = free - band - 1
  end
  out[#out + 1] = { (" "):rep(math.max(0, free)) }
  return vim.list_extend(out, tail)
end

local function belt(title, cells, tail, width)
  local edge = look.gradient("You", 1)
  local out = { { "⟦ ", edge }, { title, "StrapsOrgTitle" }, { " ⟧", edge } }
  local used = strap.width_of(out)
  local room = math.max(0, width - used - strap.width_of(tail) - 1)
  local gap = #cells > 0 and math.min(4, math.floor((room - 1) / #cells)) or 0
  local taken = 0
  if gap >= 2 then
    for _, cell in ipairs(cells) do
      vim.list_extend(out, strap.band("You", "━", used + taken, gap - chars.width(cell[1]), width))
      out[#out + 1] = cell
      taken = taken + gap
    end
  end
  vim.list_extend(out, strap.band("You", "━", used + taken, room - taken, width))
  return vim.list_extend(out, tail)
end

local function counts_tail(open, finished)
  local out = {}
  if finished > 0 then out[#out + 1] = { "  " .. finished .. " done", look.state("done") } end
  out[#out + 1] = { "  " .. open .. " open", "StrapsOrgDim" }
  return out
end

local function key_of(path, heading) return ("%s\0%s\0%d"):format(path, heading.title, heading.row) end

local function place_key(key, kind, day) return ("%s\0%s\0%s"):format(key, kind, day or "") end

local function keyed(item, day)
  item.key = key_of(item.record.path, item.record.heading)
  item.day, item.place = day, place_key(item.key, item.kind, day)
  return item
end

local function shows_log(options, view)
  if view.log ~= nil then return view.log end
  return options.log
end

local function shows_report(options, view)
  if view.report ~= nil then return view.report end
  return options.report
end

local function setup_of(options, view)
  return {
    today = today_number(), warning_days = options.warning_days, repeats = options.repeats, skip_done_deadline = options.skip_done_deadline,
    skip_done_scheduled = options.skip_done_scheduled, log = shows_log(options, view),
  }
end

local function options_of(part)
  local out = vim.tbl_extend("force", {}, config.options().agenda)
  for name in pairs(out) do if name ~= "sort" and part[name] ~= nil then out[name] = part[name] end end
  out.sort = part.sort or out.sort[part.type]
  return out
end

local function records_for(view, part, archived_headings)
  local out = query.records({ files = part.files, archives = view.archives, archived_headings = archived_headings })
  for _, text in ipairs({ part.filter or "", view.filter or "" }) do
    local keep = query.filter(text)
    if text ~= "" and keep then out = vim.tbl_filter(keep, out) end
  end
  return out
end

local function wants_grid(options, count, day, today, timed)
  local rule = options.grid_on
  if rule == "never" or not timed and rule ~= "always" then return false end
  return rule == "always" or rule == "day" and count == 1 or day == today
end

local function grid_rows(options, items, day, today, width)
  local out = {}
  local function line(minutes, text, group)
    local head = "  " .. clock(minutes) .. " "
    out[#out + 1] = { minutes = minutes, chunks = { { head, group }, { text, group } } }
  end
  for _, hour in ipairs(options.grid) do
    local minutes, taken = math.floor(hour * 60), false
    for _, item in ipairs(items) do
      if item.first and minutes >= item.first and minutes <= (item.last or item.first) then taken = true end
    end
    if not taken then line(minutes, ("┄"):rep(12), "StrapsOrgFaint") end
  end
  if day == today then
    local dashes = math.max(4, math.min(40, width - 20))
    line(now_minutes(), "now " .. ("─"):rep(dashes), "StrapsOrgSoon")
  end
  table.sort(out, function(a, b) return a.minutes < b.minutes end)
  return out
end

local function day_heading(day, today, width, finished)
  local name = WEEKDAY_NAMES[calendar.weekday_number(day) + 1]
  local weekend = calendar.weekday_number(day) % 6 == 0
  local group = day == today and "StrapsOrgSoon" or weekend and "StrapsOrgDim" or "StrapsOrgTitle3"
  local out = { { (" %-10s%s"):format(name, day_text(day)), group } }
  if day == today then out[#out + 1] = { "  today", "StrapsOrgSoon" } end
  if finished > 0 then out[#out + 1] = { "  " .. ("╪"):rep(math.min(finished, 12)), look.state("done") } end
  local used = strap.width_of(out)
  out[#out + 1] = { " " .. ("─"):rep(math.max(0, width - used - 1)), "StrapsOrgFaint" }
  return out
end

local function is_left_out(record, rules, usual)
  for kind, rule in pairs(rules or {}) do
    local warning = usual
    local value = record.planning[kind]
    if value and date.is_shown(value) then
      local ahead = -days.standing(value, today_number()).offset
      warning = kind == "deadline" and value.warning and days.days_of(value.warning) or warning
      if rule == "all" or rule == "past" and ahead <= 0 or rule == "future" and ahead > 0 or rule == "near" and ahead <= warning
        or rule == "far" and ahead > warning then
        return true
      end
    end
  end
  return false
end

local function nothing(text) return index.status().complete and text or "not all files are read yet" end

local function agenda_part(view, part, width, add)
  local options, today = options_of(part), today_number()
  local first, count = range_of(vim.tbl_extend("force", view, { span = part.span or view.span }), options)
  local test = part.match and query.match(part.match)
  local with_report = shows_report(options, view)
  local clocked = vim.tbl_filter(function(record)
    return (not test or test(record)) and not is_left_out(record, part.without, options.warning_days)
  end, records_for(view, part, with_report))
  local records = with_report and not view.archives and vim.tbl_filter(function(record) return not record.archived end, clocked) or clocked
  local list = days.build(records, first, count, setup_of(options, view))
  local cells, finished, open, seen = {}, 0, 0, {}
  for position, place in ipairs(list) do
    finished = finished + place.finished
    cells[position] = place.finished > 0 and { "╪", look.state("done") } or place.day == today and { "●", look.state("running") }
      or { "∘", look.state("open") }
    for _, item in ipairs(place.items) do
      if not item.record.done and not seen[item.record] then seen[item.record], open = true, open + 1 end
    end
  end
  if count > 31 then cells = {} end
  local title = part.title or range_title(part.span or view.span or options.span, first, count)
  add({ chunks = belt(title, cells, counts_tail(open, finished), width), day = first })
  local hide = options.hide_empty or count > 31
  for _, place in ipairs(list) do
    local items = days.sort(place.items, options.sort)
    if #items > 0 or not hide or place.day == today or place.day == view.day then
      add({ chunks = day_heading(place.day, today, width, place.finished), day = place.day, heading = true })
      local timed = vim.iter(items):any(function(item) return item.first ~= nil end)
      local lines = options.sort[1] == "time-up" and wants_grid(options, count, place.day, today, timed)
        and grid_rows(options, items, place.day, today, width) or {}
      local at = 1
      for _, item in ipairs(items) do
        while lines[at] and (not item.first or lines[at].minutes < item.first) do
          add({ chunks = lines[at].chunks, day = place.day })
          at = at + 1
        end
        add({ chunks = item_row(view, keyed(item, place.day), width, options), item = item, day = place.day })
      end
      for rest = at, #lines do add({ chunks = lines[rest].chunks, day = place.day }) end
      if place.day == today and #items == 0 then
        local chunks = { { "  ╪ all done for today", look.state("done") } }
        if place.finished == 0 then
          chunks = { { "  " .. cinch.ASLEEP, look.gradient("Cinch", 1) }, { "  " .. nothing("nothing planned"), "StrapsOrgDim" } }
        end
        add({ chunks = chunks, day = place.day })
      end
    end
  end
  if not with_report then return end
  local rows = {}
  local all = timeline.rows(clocked, first, count, width, function(row)
    if row.record then row.item = keyed({ record = row.record, kind = "report", offset = 0 }) end
    rows[#rows + 1] = row
  end)
  add({ chunks = {} })
  add({ chunks = belt("Worked", {}, { { "  " .. worked.text(all), "StrapsOrgTitle3" } }, width) })
  for _, row in ipairs(rows) do add(row) end
end

local TITLES = { tasks = "Tasks", match = "Match", search = "Search" }

local function list_part(view, part, width, add)
  local options = options_of(part)
  local test, problem
  if part.match then test, problem = query[part.type == "search" and "text" or "match"](part.match) end
  local items = {}
  for _, record in ipairs(problem and {} or records_for(view, part)) do
    local wanted = part.type ~= "tasks" or record.state and not record.done
    if wanted and (not test or test(record)) and not is_left_out(record, part.without, options.warning_days) then
      items[#items + 1] = keyed({ record = record, kind = part.type, offset = 0 })
    end
  end
  days.sort(items, options.sort)
  if options.hide_empty and #items == 0 and not problem then return end
  local title = part.title or TITLES[part.type] .. (part.match and " " .. part.match or "")
  add({ chunks = belt(title, {}, { { ("  %d"):format(#items), "StrapsOrgDim" } }, width) })
  for _, item in ipairs(items) do
    local label, group = plan_label(item.record)
    add({ chunks = item_row(view, item, width, options, label, group), item = item })
  end
  if #items > 0 then return end
  add({ chunks = { { "  " .. (problem or "∘──∘──∘  " .. nothing("nothing found")), problem and "StrapsOrgLate" or "StrapsOrgDim" } } })
end

local function notes(view, add)
  local status = index.status()
  if #config.options().files == 0 then
    add({ chunks = { { ' no files: set files = { "~/org" } in the setup of straps-org', "StrapsOrgLate" } } })
  end
  if not status.complete then
    local text = status.total > 0 and (" reading %d of %d files …"):format(status.done, status.total) or " reading the files …"
    add({ chunks = { { status.loading and text or " not all files are read. r reads them again", "StrapsOrgSoon" } } })
  end
  local problems = vim.tbl_count(status.problems or {})
  if problems > 0 then add({ chunks = { { (" %s could not be read"):format(plural(problems, "place")), "StrapsOrgLate" } } }) end
  local parts = {}
  if view.filter and view.filter ~= "" then parts[#parts + 1] = "filter " .. view.filter end
  if view.archives then parts[#parts + 1] = "with archives" end
  if view.log then parts[#parts + 1] = "with finished work" end
  local marked = vim.tbl_count(view.marks)
  if marked > 0 then parts[#parts + 1] = marked .. " marked" end
  if #parts > 0 then add({ chunks = { { " " .. table.concat(parts, " · "), "StrapsOrgDate" } } }) end
end

local function window_of(buf)
  local here = api.nvim_get_current_win()
  if api.nvim_win_get_buf(here) == buf then return here end
  return fn.win_findbuf(buf)[1]
end

local function follow_marks(view)
  local marks, lost = {}, 0
  for _, mark in pairs(view.marks) do
    local entry = index.get(mark.path)
    local ok, heading = false, nil
    if entry then ok, heading = address.find(entry.outline, mark.address) end
    if ok then marks[key_of(mark.path, heading)] = mark else lost = lost + 1 end
  end
  if lost > 0 then
    messages.show(("Org: %s gone, because the file changed"):format(lost == 1 and "1 mark is" or lost .. " marks are"))
  end
  view.marks = marks
end

local function drop_unseen_marks(view, rows)
  local seen = {}
  for _, row in ipairs(rows) do if row.item then seen[row.item.key] = true end end
  for key in pairs(view.marks) do if not seen[key] then view.marks[key] = nil end end
end

local function place_now(item, is_exact)
  local record = item.record
  local entry = index.get(record.path)
  if not entry then return nil end
  local ok, heading = address.find(entry.outline, record.address)
  if not ok and is_exact then return nil end
  if not ok then heading = address.nth(entry.outline, address.path(record.heading), address.position(record.outline, record.heading)) end
  return heading and place_key(key_of(record.path, heading), item.kind, item.day)
end

local function body_rows(view, width)
  local body = {}
  local function add(row) body[#body + 1] = row end
  if not view.in_tutorial and vim.iter(view.parts):any(function(part) return part.type == "agenda" or part.type == "agents" end) then
    require("straps-org.results").part(width, add, belt)
  end
  for position, part in ipairs(view.parts) do
    if position > 1 then add({ chunks = {} }) end
    if part.type == "agenda" then agenda_part(view, part, width, add)
    elseif part.type == "agents" then
      local _, problem = require("straps-org.lanes").part(view, part, width, add,
        { belt = belt, item_row = item_row, keyed = keyed, options_of = options_of, note_time = note_time })
      if problem then add({ chunks = { { problem, "StrapsOrgDim" } } }) end
    else list_part(view, part, width, add) end
  end
  return body
end

function M.rows(view, width)
  look.setup()
  view = vim.tbl_extend("keep", view, { marks = {}, day = today_number() })
  return body_rows(view, width)
end

local function is_in_sight(buf)
  return vim.iter(api.nvim_tabpage_list_wins(0)):any(function(win) return api.nvim_win_get_buf(win) == buf end)
end

local function keep_time()
  if not timer then return end
  if not soonest and timer:is_active() then return end
  local wait = soonest and math.floor(require("straps-org.draw").wait_for(soonest)) or 60000
  timer:start(wait, 0, vim.schedule_wrap(M.next_step))
end

local function hold_cursor(view, win, cursor, before, below)
  local rows = view.rows
  local target, title, same_agent
  local place = before and before.item and place_now(before.item, before.within ~= nil)
  local home = before and (before.within or before.lane)
  for line, row in ipairs(rows) do
    local same_day = before and before.heading and row.heading and row.day == before.day
    if home and row.lane == home then target = target or line end
    if row.lane and row.lane ~= "" and not title then title = line end
    if same_day and (not target or math.abs(line - cursor[1]) < math.abs(target - cursor[1])) then target = line end
    if before and before.agent and row.agent == before.agent and (not same_agent or row.asks == before.asks) then
      target, same_agent = line, true
    end
    if place and row.item and row.item.place == place and row.item.nth <= before.item.nth then target = line end
  end
  if home and not target then target = title or math.min(view.header + 1, #rows) end
  local line = math.max(1, math.min(target or below and below + view.header or cursor[1], #rows))
  api.nvim_win_set_cursor(win, { line, target and math.min(cursor[2], #api.nvim_buf_get_lines(view.buf, line - 1, line, true)[1]) or 0 })
end

local function changed_part(old, new)
  local first, old_last, new_last = 1, #old, #new
  while first <= old_last and first <= new_last and vim.deep_equal(old[first], new[first]) do first = first + 1 end
  while old_last >= first and new_last >= first and vim.deep_equal(old[old_last], new[new_last]) do
    old_last, new_last = old_last - 1, new_last - 1
  end
  local chunks, col = vim.list_slice(new, first, new_last), 0
  for index = 1, first - 1 do col = col + #old[index][1] end
  if strap.width_of(chunks) ~= strap.width_of(vim.list_slice(old, first, old_last)) then return nil end
  return { col = col, chunks = chunks }
end

local function without_time(row)
  local text = table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row.chunks))
  return (text:gsub("at work [%dhms]+ *", "at work "):gsub("%d", "0"))
end

local function is_same_row(old, new)
  return (old.item and old.item.place) == (new.item and new.item.place) and without_time(old) == without_time(new)
end

local function parts_over(view, rows)
  if not view.written or #view.written ~= #rows then return nil end
  local out = {}
  for index, row in ipairs(rows) do
    local part = is_same_row(view.written[index], row) and changed_part(view.written[index].chunks, row.chunks)
    if not part then return nil end
    if #part.chunks > 0 then out[index] = part end
  end
  return out
end

local function write(view, rows, only_time)
  local parts = only_time and parts_over(view, rows)
  api.nvim_buf_clear_namespace(view.buf, TIMES, 0, -1)
  for index, part in pairs(parts or {}) do
    local options = { virt_text = part.chunks, virt_text_pos = "overlay", hl_mode = "combine" }
    api.nvim_buf_set_extmark(view.buf, TIMES, index - 1, part.col, options)
  end
  if parts then return end
  view.written = rows
  vim.bo[view.buf].modifiable = true
  calendar.write_text(view.buf, vim.tbl_map(function(row) return row.chunks end, rows))
  vim.bo[view.buf].modifiable, vim.bo[view.buf].modified = false, false
end

local function render(view, only_time)
  local win = window_of(view.buf)
  if not win then return end
  local width = math.max(30, api.nvim_win_get_width(win) - fn.getwininfo(win)[1].textoff)
  local held = vim.tbl_map(function(each)
    local cursor = api.nvim_win_get_cursor(each)
    return { win = each, cursor = cursor, before = view.rows and view.rows[cursor[1]],
      below = view.header and cursor[1] > view.header and cursor[1] - view.header }
  end, fn.win_findbuf(view.buf))
  soonest, view.is_stale = nil, nil
  follow_marks(view)
  local body, rows = body_rows(view, width), {}
  drop_unseen_marks(view, body)
  notes(view, function(row) rows[#rows + 1] = row end)
  view.header = #rows
  vim.list_extend(rows, body)
  view.rows = rows
  write(view, rows, only_time)
  local seen, wanted = {}, nil
  for line, row in ipairs(rows) do
    if row.item then
      seen[row.item.place] = (seen[row.item.place] or 0) + 1
      row.item.nth = seen[row.item.place]
    end
    if not wanted and view.wanted_day and row.heading and row.day == view.wanted_day then wanted = line end
  end
  view.wanted_day = nil
  for _, each in ipairs(held) do
    if wanted and each.win == win then
      local length = #api.nvim_buf_get_lines(view.buf, wanted - 1, wanted, true)[1]
      api.nvim_win_set_cursor(win, { wanted, math.min(each.cursor[2], length) })
    else
      hold_cursor(view, each.win, each.cursor, each.before, each.below)
    end
  end
  keep_time()
end

api.nvim_set_decoration_provider(NS, {
  on_win = function(_, _, buf) return current ~= nil and current.buf == buf and current.written ~= nil end,
  on_line = function(_, _, buf, row)
    local shown = current.written[row + 1]
    if shown then pcall(calendar.color, buf, NS, row, shown.chunks, true) end
  end,
})

function M.refresh() if current and api.nvim_buf_is_valid(current.buf) then render(current) end end

function M.next_step()
  if timer and current and is_in_sight(current.buf) then render(current, true) end
end

local waiting = false
local function refresh_soon()
  if waiting then return end
  waiting = true
  vim.schedule(function()
    waiting = false
    if current and #fn.win_findbuf(current.buf) > 0 and not is_in_sight(current.buf) then
      current.is_stale = true
      return
    end
    M.refresh()
  end)
end

local function shows_agent(id)
  if vim.iter(current.parts):any(function(part) return part.type == "agents" end) then return true end
  return id ~= nil and vim.iter(current.rows or {}):any(function(row)
    local info = row.item and rawget(row.item.record, "facts")
    return info ~= nil and info.id == id
  end)
end

local function mark_of(item) return { path = item.record.path, address = item.record.address } end

local function item_here()
  local row = current.rows[api.nvim_win_get_cursor(0)[1]]
  return row and row.item
end

local function row_here() return current.rows[api.nvim_win_get_cursor(0)[1]] end

local function is_on_title() return row_here() ~= nil and row_here().lane ~= nil end

local function track(path, wanted)
  local entry = index.get(path)
  if not entry then return nil, "the file is gone" end
  local ok, heading = address.find(entry.outline, wanted)
  if not ok then return nil, "the heading changed meanwhile: " .. heading.message end
  return { path = path, heading = heading, row = heading.row, id = wanted.id and wanted, titles = address.path(heading),
    position = address.position(entry.outline, heading) }
end

local function present(target)
  local entry = index.get(target.path)
  if not entry then return nil end
  if not target.id then return address.nth(entry.outline, target.titles, target.position), entry end
  local ok, heading = address.find(entry.outline, target.id)
  return ok and heading or nil, entry
end

local function refused(problem)
  say(problem)
  index.refresh(refresh_soon)
end

local function has_parent_in(heading, chosen)
  while heading.parent do
    heading = heading.parent
    if chosen[heading] then return true end
  end
  return false
end

local function targets(marks, whole)
  local out, chosen = {}, {}
  for _, mark in pairs(marks) do
    local target, problem = track(mark.path, mark.address)
    if target then out[#out + 1], chosen[target.heading] = target, true else refused(problem) end
  end
  if whole then out = vim.tbl_filter(function(target) return not has_parent_in(target.heading, chosen) end, out) end
  table.sort(out, function(a, b)
    if a.path ~= b.path then return a.path < b.path end
    if whole then return a.row > b.row end
    return a.row < b.row
  end)
  return out
end

local function run_on(target, name, ...)
  local heading, entry = present(target)
  if not heading then return refused("the heading is gone") end
  local is_accepted = true
  local place = { path = target.path, address = address.of(entry.outline, heading), win = api.nvim_get_current_win(), after = refresh_soon,
    refused = function()
      is_accepted = false
      index.refresh(refresh_soon)
    end }
  return actions.run_at(place, name, ...), is_accepted
end

local QUESTIONS = { state = "State (none for no state): ", priority = "Priority, empty for none: ", property = "Property (NAME value): ",
  note = "Note: ", tags = "Tags (+add -remove): " }

local function changed_tags(target, text)
  local tags = vim.list_slice((present(target) or { tags = {} }).tags)
  for sign, tag in text:gmatch("([+-]?)([^%s:+-]+)") do
    local at = vim.iter(ipairs(tags)):find(function(_, each) return each == tag end)
    if sign == "-" then
      if at then table.remove(tags, at) end
    elseif not at then
      tags[#tags + 1] = tag
    end
  end
  return table.concat(tags, " ")
end

local function hold(marks)
  local all = vim.tbl_map(function(mark) return { mark = mark, held = actions.hold_place(mark) } end, marks)
  local out = {}

  function out.drop() for _, each in ipairs(all) do each.held.drop() end end

  function out.now(name, text)
    local same, changed = {}, {}
    for _, each in ipairs(all) do
      local now, problem = each.held.now(name, text)
      if now then
        same[#same + 1] = { path = each.mark.path, address = address.of(now.state.outline, now.heading) }
      else
        changed[#changed + 1] = each.mark
        refused(problem)
      end
    end
    return same, changed
  end

  return out
end

local function run_all(marks, name, value, count, left)
  local all, done = targets(marks, name == "archive"), {}
  for index_of, target in ipairs(all) do
    for _ = 1, actions.by_name[name].counted and count or 1 do
      local ok, is_accepted = run_on(target, name, name == "tags" and value and changed_tags(target, value) or value, true)
      done[index_of] = ok and is_accepted
      if not ok then break end
    end
  end
  if not current then return done end
  current.marks = {}
  for index_of, target in ipairs(name ~= "archive" and all or {}) do
    local heading, entry = present(target)
    if heading then current.marks[index_of] = { path = target.path, address = address.of(entry.outline, heading) } end
  end
  for index_of, mark in ipairs(left or {}) do current.marks[#all + index_of] = mark end
  refresh_soon()
  return done
end

local function in_order(marks)
  local all = targets(marks, true)
  table.sort(all, function(a, b) return a.path < b.path or a.path == b.path and a.row < b.row end)
  return all
end

local function standing(place)
  local entry = index.get(place.path)
  local heading = entry and parse.at(entry.outline, place.row)
  if heading and heading.row == place.row and address.title(heading) == place.title then return heading, entry end
  return refused(('"%s" changed meanwhile'):format(place.title))
end

local function refile_all(marks)
  local all = in_order(marks)
  if #all == 0 then return end
  local inside = #vim.tbl_filter(function(target) return tutorial.holds(target.path) end, all)
  if inside > 0 and inside < #all then
    return say("some of the marked headings are in the tutorial and some are not. Mark only one kind to move them")
  end
  local function keep(entry, heading)
    return not vim.iter(all):any(function(target)
      return target.path == entry.path and heading.row >= target.heading.row and heading.row < target.heading.subtree_end
    end)
  end
  local held = hold(marks)
  refile.choose(("Move %s to"):format(plural(#all, "heading")), keep, function(chosen)
    for _, target in ipairs(all) do index.fresh(target.path) end
    local same, changed = held.now("refile")
    local moving = in_order(same)
    if #changed > 0 or #moving ~= #all then return end
    local below, problem = refile.now(chosen)
    if problem then return refused(problem) end
    local places, stopped = {}, false
    for position, target in ipairs(moving) do
      places[position] = { path = target.path, row = target.row, title = address.title(target.heading) }
    end
    local goal = below and { path = chosen.path, row = below.row, title = address.title(below) }
    for position, target in ipairs(places) do
      local heading, source = standing(target)
      if not heading then return end
      if goal then
        local now, held = standing(goal)
        if not now then return end
        chosen.address = address.of(held.outline, now)
      end
      local size, before = heading.subtree_end - heading.row, #index.get(chosen.path).outline.lines
      local place = { path = target.path, address = address.of(source.outline, heading), win = api.nvim_get_current_win(),
        after = refresh_soon, refused = function()
          stopped = true
          index.refresh(refresh_soon)
        end }
      if not actions.run_at(place, "refile", chosen) or stopped then return end
      local waiting = vim.list_slice(places, position + 1)
      waiting[#waiting + 1] = goal
      for _, each in ipairs(waiting) do
        if each.path == target.path and each.row > target.row then each.row = each.row - size end
      end
      local now = goal and parse.at(index.get(chosen.path).outline, goal.row)
      local grown = #index.get(chosen.path).outline.lines - before + (target.path == chosen.path and size or 0)
      for _, each in ipairs(waiting) do
        local behind = now and each.path == chosen.path and each.row > goal.row and each.row >= now.subtree_end - grown
        if behind then each.row = each.row + grown end
      end
    end
    if current then current.marks = {} end
    refresh_soon()
  end, held.drop, all[1].path)
end

local FOR_RECORD = { agent_stop = true, agent_open = true, agent_allow = true, agent_deny = true }
local ANSWERS = { agent_allow = true, agent_deny = true }

local function run_for(row, name) return require("straps-org.screen").reviewing(actions.run_for, row.agent, name) end

local ONE = { clock_in = true, clock_out = true, clock_cancel = true, effort = true, agent_assign = true, agent_continue = true,
  agent_stop = true, agent_release = true, agent_allow = true, agent_deny = true, agent_open = true, scheduled_task = true }

local function chosen_here()
  local row = row_here()
  return { marks = vim.tbl_values(current.marks), left = {}, row = row, place = row and row.item and mark_of(row.item) }
end

function M.place_here() return M.is_open(api.nvim_get_current_buf()) and chosen_here().place or nil end

local function hold_here()
  local chosen = chosen_here()
  local marked, one = hold(chosen.marks), hold({ chosen.place })
  return function(name)
    local uses_marks = #chosen.marks > 0 and not ONE[name]
    if not name or name == "agents" or uses_marks then one.drop() end
    if not name or name == "agents" or not uses_marks then marked.drop() end
    if not name then return nil end
    if name == "agents" then return chosen end
    if uses_marks then
      chosen.marks, chosen.left = marked.now(name)
      return #chosen.marks > 0 and chosen
    end
    local place = chosen.place
    chosen.place = one.now(name)[1]
    return (chosen.place or not place) and chosen
  end
end

local function property_options(prompt, items)
  local first = targets(items)[1]
  local entry = first and index.get(first.path)
  if not entry then return { prompt = prompt } end
  return property_question.options(prompt, entry.outline, entry.path)
end

local function own_value(target, name)
  local heading, entry = present(target)
  local value = heading and parse.property(parse.properties(entry.outline, heading), name)
  return value and vim.trim(value) or nil
end

local function limit_teller(text, answered)
  local name, content = actions.property_named(text)
  if name == "" or not property_question.is_limit(name) then return nil end
  local all = targets(answered)
  local is_wanted = vim.tbl_map(function(target) return content ~= "" or own_value(target, name) ~= nil end, all)
  return function(done)
    local places = {}
    for index_of, target in ipairs(all) do
      local heading, entry = present(target)
      if heading and done[index_of] and is_wanted[index_of] then
        places[#places + 1] = { outline = entry.outline, address = address.of(entry.outline, heading) }
      end
    end
    property_question.tell_limits({ say = say, property_named = actions.property_named }, text, places)
  end
end

function M.act(name, chosen)
  if name == "agents" then return M.commands.agents() end
  chosen = chosen or chosen_here()
  if name == "scheduled_task" then return actions.guard(actions.by_name[name].run, { outside = true }) end
  local items, count, left = ONE[name] and {} or chosen.marks, vim.v.count1, chosen.left
  if #items > 0 then
    if name == "refile" then return refile_all(items) end
    if name == "deadline" or name == "schedule" then
      local held = hold(items)
      local function use(text)
        if not text then return held.drop() end
        local same, changed = held.now(name)
        run_all(same, name, text, nil, vim.list_extend(changed, left))
      end
      local prompt = name == "deadline" and "Due" or "Starts"
      return calendar.ask({ prompt = prompt, none = true, empty = "type a date, or none to remove it" }, use)
    elseif QUESTIONS[name] then
      local held = hold(items)
      local options = { prompt = ("%s for %s: %s"):format(name, plural(#items, "heading"), QUESTIONS[name]) }
      if name == "property" then options = property_options(options.prompt, items) end
      return vim.ui.input(options, function(text)
        if not text then return held.drop() end
        local same, changed = held.now(name, text)
        local tell = name == "property" and limit_teller(text, same)
        local done = run_all(same, name, text, nil, vim.list_extend(changed, left))
        if tell then tell(done) end
      end)
    end
    return run_all(items, name, nil, count, left)
  end
  local row, place = chosen.row, chosen.place
  if not place and (name == "clock_out" or name == "clock_cancel") and worked.running()[1] then
    return actions.run_at(vim.tbl_extend("force", worked.running()[1], { after = refresh_soon }), name)
  end
  local ignores_marks = name == "agent_stop" and #chosen.marks > 0
  local function told(ok)
    if ok and ignores_marks then say("only the agent under the cursor was stopped, not the marked ones", vim.log.levels.INFO) end
  end
  if not place and row and row.agent and FOR_RECORD[name] then return told(run_for(row, name)) end
  if not place then return say(("there is no %s on this line"):format(FOR_RECORD[name] and "agent" or "heading")) end
  local target, problem = track(place.path, place.address)
  if not target then return refused(problem) end
  if ANSWERS[name] then return require("straps-org.screen").reviewing(run_on, target, name) end
  for _ = 1, actions.by_name[name].counted and count or 1 do if not run_on(target, name) then return end end
  told(true)
end

local function find_row(item)
  local entry = index.get(item.record.path)
  if not entry then return nil, say("the file is gone") end
  local ok, heading = address.find(entry.outline, item.record.address)
  if not ok then return nil, refused("the heading changed meanwhile: " .. heading.message) end
  return heading.row, entry, heading
end

local function is_plain(win)
  local buf = api.nvim_win_get_buf(win)
  return api.nvim_win_get_config(win).relative == "" and buf ~= current.buf and vim.bo[buf].buftype == ""
end

local function other_window()
  local back = fn.win_getid(fn.winnr("#"))
  if back ~= 0 and is_plain(back) then return back end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do if is_plain(win) then return win end end
  vim.cmd("aboveleft split")
  return api.nvim_get_current_win()
end

function M.place_here()
  local item = current and item_here()
  return item and { path = item.record.path, address = item.record.address } or nil
end

function M.open_item(elsewhere)
  local item = item_here()
  if not item then
    local row = row_here()
    if row and row.result then
      local before = elsewhere and function() api.nvim_set_current_win(other_window()) end
      if require("straps-org.results").open(row.result, before) then M.refresh() end
    elseif row and row.agent then run_for(row, "agent_open") elseif is_on_title() then say("there is no heading on this line") end
    return
  end
  local row = find_row(item)
  if not row then return end
  local win = elsewhere and other_window() or api.nvim_get_current_win()
  api.nvim_set_current_win(win)
  local held = vim.iter(api.nvim_list_bufs()):find(function(buf)
    return api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and paths.resolve(api.nvim_buf_get_name(buf)) == item.record.path
  end)
  vim.cmd("normal! m'")
  local ok, err = true, nil
  if held ~= api.nvim_win_get_buf(win) then
    if held then ok, err = pcall(vim.cmd.buffer, held) else
      ok, err = pcall(vim.cmd.edit, { args = { item.record.path }, magic = { file = false } })
    end
  end
  if not ok then return say(tostring(err)) end
  local found, now = address.find(require("straps-org.draw").parsed(api.nvim_win_get_buf(win)).outline, item.record.address)
  if found then row = now.row else say("the heading changed meanwhile: " .. now.message) end
  api.nvim_win_set_cursor(win, { math.min(row + 1, api.nvim_buf_line_count(0)), 0 })
  vim.cmd("normal! zvzz")
end

function M.preview()
  local item = item_here()
  if not item then return end
  local row, entry, heading = find_row(item)
  if not row then return end
  local lines = vim.list_slice(entry.outline.lines, heading.row + 1, heading.subtree_end)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local width = math.min(100, vim.o.columns - 8)
  local height = math.max(1, math.min(#lines + 1, math.floor(vim.o.lines * 0.6)))
  local win = api.nvim_open_win(buf, false, { relative = "editor", row = math.floor((vim.o.lines - height) / 3),
    col = math.floor((vim.o.columns - width) / 2), width = width, height = height, style = "minimal", border = "rounded", zindex = 70 })
  vim.bo[buf].filetype = "org"
  require("straps-org.view").attach(buf)
  vim.bo[buf].modifiable = false
  vim.wo[win][0].foldenable = false
  api.nvim_create_autocmd({ "CursorMoved", "BufLeave", "WinLeave" }, { buffer = current.buf, once = true, callback = function()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end })
end

local function mark_here(value)
  local item = item_here()
  if item then current.marks[item.key] = value and mark_of(item) or nil end
  render(current)
  local line = api.nvim_win_get_cursor(0)[1]
  for next_line = line + 1, #current.rows do
    if current.rows[next_line].item then return api.nvim_win_set_cursor(0, { next_line, 0 }) end
  end
end

local function mark_all()
  local all = next(current.marks) == nil
  current.marks = {}
  for _, row in ipairs(all and current.rows or {}) do if row.item then current.marks[row.item.key] = mark_of(row.item) end end
  render(current)
end

local function has_agenda()
  for _, part in ipairs(current.parts) do if part.type == "agenda" then return true end end
  say("this view has no days")
  return false
end

local function first_agenda() for _, part in ipairs(current.parts) do if part.type == "agenda" then return part end end end

local function go_to(day)
  current.day, current.wanted_day = day, day
  render(current)
end

function M.file_of(buf) return current and current.buf == buf and current.in_tutorial and tutorial.file() or nil end

function M.is_open(buf) return current ~= nil and current.buf == buf and current.rows ~= nil end

function M.row(row) return current and current.rows and current.rows[row + 1] end

function M.strap_at(win, row)
  local shown = M.row(row)
  return shown and shown.item and shown.item.places and strap.on_screen(win, row, shown.item.places)
end

local function step(by)
  if not has_agenda() then return end
  local part = first_agenda()
  local span = current.span or part.span or options_of(part).span
  by = by * vim.v.count1
  if span == "month" or span == "year" then
    local year, month = date.from_day_number(current.day)
    return go_to(date.day_number(year + (span == "year" and by or 0), month + (span == "month" and by or 0), 1))
  end
  go_to(current.day + by * (span == "week" and 7 or span == "day" and 1 or span))
end

local function set_span(span)
  return function()
    if not has_agenda() then return end
    local row = row_here()
    for _, part in ipairs(current.parts) do part.span = nil end
    current.span = span
    go_to(row and row.day or current.day)
  end
end

local function jump_day(by)
  return function()
    local line = api.nvim_win_get_cursor(0)[1] + by
    while current.rows[line] and not current.rows[line].heading do line = line + by end
    if current.rows[line] then api.nvim_win_set_cursor(0, { line, 0 }) end
  end
end

function M.complete_filter(lead)
  local seen, out = {}, {}
  local before, word = lead:match("^(.-)([^+%s-]*)$")
  local longer_before, longer = lead:match("^(.-)([^+%s]*)$")
  for _, row in ipairs(current.rows) do
    local record = row.item and row.item.record
    for _, name in ipairs(record and vim.list_extend({ record.category }, record.tags) or {}) do
      if not seen[name] and vim.startswith(name, (word:gsub('^"', ""))) then
        seen[name], out[#out + 1] = true, before .. (name:find("[%s+/-]") and '"' .. name .. '"' or name)
      elseif not seen[name] and longer:find("^[^-].*-") and vim.startswith(name, longer) then
        seen[name], out[#out + 1] = true, longer_before .. '"' .. name .. '"'
      end
    end
  end
  table.sort(out)
  return out
end

local function ask_filter()
  vim.ui.input({ prompt = "Filter (category +tag -tag /text/): ", default = current.filter,
    completion = "customlist,v:lua.require'straps-org.agenda'.complete_filter" }, function(text)
    if not text then return end
    local _, problem = query.filter(text)
    if problem then return say(problem) end
    current.filter = text
    M.refresh()
  end)
end

local function toggle(name)
  return function()
    if name == "log" then
      current.log = not shows_log(options_of(first_agenda() or current.parts[1]), current)
    elseif name == "report" then
      current.report = not shows_report(options_of(first_agenda() or current.parts[1]), current)
    else
      current[name] = not current[name]
    end
    render(current)
  end
end

local function close()
  local win = api.nvim_get_current_win()
  local before = vim.w[win].straps_org_before
  local others = #api.nvim_list_wins() > 1 and (not before or #fn.win_findbuf(current.buf) > 1)
  if others and pcall(api.nvim_win_close, win, false) then return end
  local back = before and api.nvim_buf_is_valid(before) and before or fn.bufnr("#")
  if back > 0 and back ~= current.buf and (before or fn.buflisted(back) == 1) then vim.cmd.buffer(back) else vim.cmd.enew() end
end

local function pick_here()
  if not has_agenda() then return end
  local year, month, day = date.from_day_number((row_here() or {}).day or current.day)
  calendar.ask({ prompt = "Go to", base = { year = year, month = month, day = day } }, function(text)
    if not text or not text:find("%S") then return end
    local written = require("straps-org.when").read(text, calendar.today())
    if written then go_to(days.number(date.at(written, 0))) end
  end)
end

local function elsewhere_actions()
  return vim.tbl_map(function(name) return actions.by_name[name] end, actions.ELSEWHERE)
end

local help

local function with_result(use)
  return function()
    local row = row_here()
    if not (row and row.result) then return say("there is no result of an unattended run on this line") end
    use(row.result)
  end
end

local KEYS = {
  { "<CR>", function() M.open_item(false) end, "open the heading here" },
  { "<Tab>", function() M.open_item(true) end, "open the heading in another window" },
  { "K", function() M.preview() end, "look at the heading" },
  { "f", function() step(1) end, "later" },
  { "b", function() step(-1) end, "earlier" },
  { ".", function() if has_agenda() then go_to(today_number()) end end, "today" },
  { "J", pick_here, "go to a date" },
  { "]]", jump_day(1), "next day" },
  { "[[", jump_day(-1), "previous day" },
  { "vd", set_span("day"), "one day" },
  { "vw", set_span("week"), "one week" },
  { "vm", set_span("month"), "one month" },
  { "vy", set_span("year"), "one year" },
  { "va", toggle("archives"), "show archived headings" },
  { "vl", toggle("log"), "show finished work" },
  { "R", toggle("report"), "show the time worked" },
  { "/", ask_filter, "filter" },
  { "m", function() mark_here(true) end, "mark" },
  { "u", function() mark_here(false) end, "remove the mark" },
  { "*", mark_all, "mark everything, or remove all marks" },
  { "t", function() M.act("next_state") end, "next state" },
  { "T", function() M.act("previous_state") end, "previous state" },
  { "+", function() M.act("priority_up") end, "raise the priority" },
  { "-", function() M.act("priority_down") end, "lower the priority" },
  { "I", function() M.act("clock_in") end, "start the clock" },
  { "O", function() M.act("clock_out") end, "stop the clock" },
  { "X", function() M.act("clock_cancel") end, "drop the running clock" },
  { "c", function() require("straps-org.capture").start(nil, { day = (row_here() or {}).day }) end,
    "write a new note or task for this day" },
  { "x", with_result(function(result) require("straps-org.results").remove(result) M.refresh() end),
    "remove the result of an unattended run" },
  { "Y", with_result(function(result) say(require("straps-org.results").copy(result), vim.log.levels.INFO) end),
    "copy the note that the run could not write" },
  { "r", function() index.refresh() M.refresh() end, "read the files again" },
  { "q", close, "close" },
  { "g?", function() help() end, "this list" },
}

help = function()
  local rows, widest = {}, 0
  for position, each in ipairs(KEYS) do
    rows[position] = { { "  " .. each[1] .. (" "):rep(7 - #each[1]), "StrapsOrgSoon" }, { each[3] } }
    widest = math.max(widest, strap.width_of(rows[position]))
  end
  rows[#rows + 1] = { { "  " .. config.options().prefix, "StrapsOrgSoon" }, { "  actions on the heading, or on all marked ones  " } }
  widest = math.max(widest, strap.width_of(rows[#rows]))
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  calendar.write(buf, NS, rows)
  local height = math.min(#rows, vim.o.lines - 4)
  api.nvim_open_win(buf, true, { relative = "editor", row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.floor((vim.o.columns - widest) / 2), width = math.min(widest, vim.o.columns - 4), height = height,
    style = "minimal", border = "rounded", title = " agenda keys ", zindex = 90 })
  for _, key in ipairs({ "q", "<Esc>", "g?", "<CR>" }) do vim.keymap.set("n", key, "<Cmd>close<CR>", { buffer = buf, nowait = true }) end
end

local function attach(buf)
  for _, each in ipairs(KEYS) do vim.keymap.set("n", each[1], each[2], { buffer = buf, desc = "Org: " .. each[3], nowait = true }) end
  if not mappings.has_global("n", "v") then chord.wait_for_second(buf, { "n" }, "v", true) end
  vim.keymap.set("n", config.options().prefix, function()
    local held = hold_here()
    local name = menu.read(nil, elsewhere_actions(), nil, menu.GROUPS)
    local chosen = held(name)
    if chosen then M.act(name, chosen) end
  end, { buffer = buf, desc = "Org: actions", nowait = true })
  local group = api.nvim_create_augroup("StrapsOrgAgenda", {})
  api.nvim_create_autocmd("User", { group = group, pattern = { "StrapsOrgChanged", "StrapsOrgIndexed" }, callback = refresh_soon })
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgAgent", callback = function(event)
    if shows_agent(event.data and event.data.id) then refresh_soon() end
  end })
  api.nvim_create_autocmd("BufEnter", { group = group, buffer = buf, callback = refresh_soon })
  api.nvim_create_autocmd("TabEnter", { group = group, callback = function()
    if is_in_sight(buf) and (current.is_stale or not timer:is_active()) then refresh_soon() end
  end })
  api.nvim_create_autocmd({ "WinResized", "VimResized", "ColorScheme" }, { group = group, callback = refresh_soon })
  timer = vim.uv.new_timer()
  timer:start(60000, 0, vim.schedule_wrap(M.next_step))
  api.nvim_create_autocmd("BufWipeout", { group = group, buffer = buf, callback = function()
    timer:stop()
    timer:close()
    timer = nil
    api.nvim_del_augroup_by_id(group)
    current = nil
  end })
end

local function make_window(buf)
  local here = fn.win_findbuf(buf)[1]
  if here then return api.nvim_set_current_win(here) end
  local options = options_of(current.parts[1])
  local how, height = options.window, options.height
  if how == "tab" then vim.cmd("tab split") elseif how == "vsplit" then vim.cmd("botright vsplit") elseif how == "split" then
    vim.cmd("botright split")
    api.nvim_win_set_height(0, math.max(height, math.floor(vim.o.lines / 2)))
  end
  vim.w.straps_org_before = how == "current" and api.nvim_get_current_buf() or nil
  if pcall(api.nvim_win_set_buf, 0, buf) then return end
  vim.w.straps_org_before = nil
  vim.cmd("botright split")
  api.nvim_win_set_buf(0, buf)
end

local function start_day(part)
  local today, step_text = calendar.today(), options_of(part).start_day
  local count, unit = step_text:match("^([+-]%d+)([dwm])$")
  return days.number(count and date.add(today, tonumber(count), unit) or today)
end

function M.open(view)
  look.setup()
  local in_tutorial = tutorial.is_here()
  local buf = current and api.nvim_buf_is_valid(current.buf) and current.buf
  if buf and not api.nvim_buf_is_loaded(buf) then
    api.nvim_buf_delete(buf, { force = true })
    buf = nil
  end
  local fresh = not buf
  if fresh then
    buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(buf, NAME)
    vim.bo[buf].bufhidden, vim.bo[buf].filetype = "hide", "straps-org-agenda"
  end
  current = { buf = buf, parts = in_tutorial and tutorial.parts(view.parts) or vim.deepcopy(view.parts), span = view.span, marks = {},
    in_tutorial = in_tutorial, wanted_day = view.day or today_number(), filter = view.filter }
  current.day = view.day or start_day(first_agenda() or current.parts[1])
  if fresh then attach(buf) end
  make_window(buf)
  local win = api.nvim_get_current_win()
  api.nvim_win_set_cursor(win, { 1, 0 })
  for name, value in pairs({ wrap = false, number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", cursorline = true,
    list = false, spell = false, foldenable = false }) do vim.wo[win][0][name] = value end
  index.refresh()
  render(current)
end

function M.view(name)
  local view = config.options().views[name]
  if not view then return say("there is no view " .. name) end
  M.open({ parts = view.parts })
end

function M.agenda(span, day) M.open({ parts = { { type = "agenda" } }, span = span, day = day }) end

local function asked(kind, prompt)
  local read = kind == "search" and "text" or "match"
  local function use(text)
    if not text or not text:find("%S") then return end
    local _, problem = query[read](text)
    if problem then return say(problem) end
    M.open({ parts = { { type = kind, match = text } } })
  end
  return function(text)
    if text then return use(text) end
    vim.ui.input({ prompt = prompt }, use)
  end
end

function M.pick_day()
  calendar.ask({ prompt = "Go to" }, function(text)
    if not text then return end
    local written = require("straps-org.when").read(text:find("%S") and text or "today", calendar.today())
    if written then M.agenda("day", days.number(date.at(written, 0))) end
  end)
end

local SPAN = { day = true, week = true, month = true, year = true }

M.commands = {
  menu = function() M.choose() end,
  agenda = function(name)
    if name and config.options().views[name] then return M.view(name) end
    local span = name and (SPAN[name] and name or tonumber(name))
    if name and not span then return say("there is no view " .. name) end
    if type(span) == "number" and (span < 1 or span > 366 or span % 1 ~= 0) then return say("the number of days is from 1 to 366") end
    M.agenda(span)
  end,
  tasks = function(match)
    local _, problem = query.match(match or "")
    if problem then return say(problem) end
    M.open({ parts = { { type = "tasks", match = match } } })
  end,
  match = asked("match", 'Match (+tag-tag|tag  PROP="x"  /TODO): '),
  search = asked("search", "Search (words, or +word -word {pattern}): "),
  calendar = function() M.pick_day() end,
  agents = function() M.open({ parts = { { type = "agents" } } }) end,
  tutorial = function() tutorial.open() end,
}

function M.complete(lead)
  local names = vim.list_extend({ "day", "week", "month", "year" }, vim.tbl_keys(config.options().views))
  table.sort(names)
  return vim.tbl_filter(function(name) return vim.startswith(name, lead) end, names)
end

function M.choose()
  local list, runs = {}, {}
  local function add(key, about, run)
    list[#list + 1] = { name = key, keys = { key }, about = about }
    runs[key] = runs[key] or run
  end
  for name, view in vim.spairs(config.options().views) do add(name, view.about, function() M.view(name) end) end
  add("a", "agenda", function() M.agenda() end)
  add("d", "today", function() M.agenda("day") end)
  add("t", "open tasks", function() M.commands.tasks() end)
  add("m", "match tags and properties", function() M.commands.match() end)
  add("s", "search text", function() M.commands.search() end)
  add("c", "calendar", function() M.pick_day() end)
  add("l", "all agents", function() M.commands.agents() end)
  local name = menu.read(nil, list, "Agenda")
  if name then runs[name]() end
end

local function is_busy_kind(item) return item.kind == "deadline" and "StrapsOrgLate" or "StrapsOrgDate" end

function M.busy(first, count)
  local out = {}
  local setup = { today = -1, warning_days = 0, repeats = true, skip_done_deadline = true, skip_done_scheduled = true, log = false }
  for _, place in ipairs(days.build(query.records({}), first, count, setup)) do
    for _, item in ipairs(place.items) do
      if out[place.day] ~= "StrapsOrgLate" then out[place.day] = is_busy_kind(item) end
    end
  end
  return out
end

return M
