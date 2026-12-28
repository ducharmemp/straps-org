local date = require("straps-org.date")
local parse = require("straps-org.parse")

local M = {}

local UNIT_DAYS = { d = 1, w = 7 }

function M.number(value) return date.day_number(value.year, value.month, value.day) end

local function months_step(value, count, step)
  return date.day_number(value.year, value.month + count * step, value.day)
end

local function step_at(value, day)
  local repeater = value.repeater or value.stop and value.stop.repeater
  local base = M.number(value)
  if not date.repeats(value) or day < base then return day == base and 0 or nil, false end
  local size = UNIT_DAYS[repeater.unit]
  if size then
    local passed = day - base
    size = size * repeater.count
    return math.floor(passed / size), passed % size == 0
  end
  if repeater.unit == "h" then
    local start, length = date.minutes(value), repeater.count * 60
    local step = math.max(0, math.ceil((day * 1440 - start) / length))
    return day - base, start + step * length < (day + 1) * 1440, (start + step * length) % 1440
  end
  local size_months = repeater.count * (repeater.unit == "y" and 12 or 1)
  local year, month = date.from_day_number(day)
  local step = math.max(0, math.floor(((year - value.year) * 12 + month - value.month) / size_months))
  while step > 0 and months_step(value, step, size_months) > day do step = step - 1 end
  return step, months_step(value, step, size_months) == day
end

function M.occurs(value, day)
  if day == M.number(value) then return true, 0 end
  local step, exact, minutes = step_at(value, day)
  return exact and step ~= nil, step, minutes
end

function M.days_of(interval)
  if interval.unit == "h" then return 0 end
  return math.floor(interval.count * ({ d = 1, w = 7, m = 30.4, y = 365.25 })[interval.unit])
end

local function clock_of(value, minutes)
  if not value.hour or value.hour > 24 or (value.minute or 0) > 59 then return nil end
  local first = value.hour * 60 + (value.minute or 0)
  local last = value.end_hour and value.end_hour * 60 + (value.end_minute or 0)
  if not last and value.stop and value.stop.hour and M.number(value.stop) == M.number(value) then
    last = value.stop.hour * 60 + (value.stop.minute or 0)
  end
  if minutes then first, last = minutes, last and minutes + last - first end
  return first, last
end

local function is_shown_repeat(value, day, step, setup)
  local limit = setup.repeats
  if step == 0 or day <= setup.today or limit == true then return true end
  if limit == false then return false end
  local base = M.number(value)
  local passed = base > setup.today and -1 or (step_at(value, setup.today))
  return step - passed <= (limit == "next" and 1 or limit)
end

local function last_day(value) return math.max(M.number(value), value.stop and M.number(value.stop) or 0) end

function M.standing(value, today)
  local first, last = M.number(value), last_day(value)
  if today < first then return { offset = today - first } end
  if today > last then return { offset = today - last } end
  return { offset = 0, part = last > first and today - first + 1 or nil, parts = last > first and last - first + 1 or nil }
end

local function planned(record, kind, value, day, setup)
  if not value or not value.active or not date.is_shown(value) then return nil end
  local base, today = M.number(value), setup.today
  local delay = kind == "scheduled" and value.warning and M.days_of(value.warning) or 0
  if record.done and setup["skip_done_" .. kind] or day < base + delay and day ~= today then return nil end
  local item = { record = record, kind = kind, date = value }
  local length = last_day(value) - base
  for back = 0, length > 0 and length or -1 do
    local exact, step = M.occurs(value, day - back)
    local wanted = exact and day >= base + delay and (step == 0 or day > today and not record.done)
    if wanted and is_shown_repeat(value, day - back, step, setup) then
      item.offset, item.part, item.parts = 0, back + 1, length + 1
      if back == 0 then item.first = clock_of(value) elseif back == length then item.first = clock_of(value.stop) end
      return item
    end
  end
  if length > 0 and day ~= today then return nil end
  if day == today and not record.done then
    if base < today then
      if today < base + delay then return nil end
      item.offset = today - base - length
      return item
    end
    if kind == "deadline" and base > today then
      local ahead = value.warning and M.days_of(value.warning) or setup.warning_days
      if base - today > ahead then return nil end
      item.offset = base - today > 0 and today - base or 0
      return item
    end
  end
  local exact, step, minutes = M.occurs(value, day)
  if not exact or step > 0 and (day <= today or record.done) or delay > 0 and step == 0 then return nil end
  if not is_shown_repeat(value, day, step, setup) then return nil end
  item.first, item.last = clock_of(value, minutes)
  item.offset = 0
  return item
end

local function dated(record, value, day, setup)
  local item = { record = record, kind = "date", date = value, offset = 0 }
  local start, stop = M.number(value), value.stop and M.number(value.stop)
  if stop and stop > start then
    local length = stop - start
    for back = 0, length do
      local exact, step = M.occurs(value, day - back)
      if exact and is_shown_repeat(value, day - back, step, setup) then
        item.part, item.parts = back + 1, length + 1
        if back == 0 then
          item.first = clock_of(value)
        elseif back == length then
          item.first = clock_of(value.stop)
        end
        return item
      end
    end
    return nil
  end
  local exact, step, minutes = M.occurs(value, day)
  if not exact or not is_shown_repeat(value, day, step, setup) then return nil end
  item.first, item.last = clock_of(value, minutes)
  return item
end

local function each_day(out, value, today, visit)
  local first, count = out[1].day, #out
  if date.repeats(value) then
    for position = 1, count do visit(first + position - 1) end
    return
  end
  local base = M.number(value)
  local stop = value.stop and M.number(value.stop) or base
  for day = math.max(first, base), math.min(first + count - 1, math.max(base, stop)) do visit(day) end
  if today and (today < base or today > stop) and today >= first and today < first + count then visit(today) end
end

local function logged(record, log, add)
  local closed = record.planning.closed
  if closed and date.is_shown(closed) then
    add(M.number(closed), { record = record, kind = "closed", date = closed, first = clock_of(closed), offset = 0 }, true)
  end
  if not log then return end
  for _, clock in ipairs(record.clocks) do
    local first, last = clock_of(clock.date)
    add(M.number(clock.date), { record = record, kind = "clock", date = clock.date, first = first, last = last, minutes = clock.minutes,
      offset = 0 })
  end
end

function M.build(records, first, count, setup)
  local out = {}
  for position = 1, count do out[position] = { day = first + position - 1, items = {}, finished = 0 } end
  local function add(day, item, finished)
    local place = out[day - first + 1]
    if not place then return end
    if finished then place.finished = place.finished + 1 end
    if not finished or setup.log then place.items[#place.items + 1] = item end
  end
  for _, record in ipairs(records) do
    local deadline, scheduled = record.planning.deadline, record.planning.scheduled
    logged(record, setup.log, add)
    for kind, value in pairs({ deadline = deadline or nil, scheduled = scheduled or nil }) do
      if date.is_shown(value) then
        each_day(out, value, setup.today, function(day)
          local found = planned(record, kind, value, day, setup)
          if found then add(day, found) end
        end)
      end
    end
    for _, each in ipairs(record.dates) do
      each_day(out, each.date, nil, function(day)
        local found = dated(record, each.date, day, setup)
        if found then add(day, found) end
      end)
    end
  end
  return out
end

local function rank(record)
  local priority = record.heading.priority or record.settings.priorities.default
  return tonumber(priority) or priority:upper():byte()
end

local KEYS = {
  time = function(item) return item.first end,
  late = function(item)
    if item.kind == "deadline" then return item.offset + 1000 end
    return item.kind == "scheduled" and item.offset or nil
  end,
  priority = function(item) return -rank(item.record) end,
  tags = function(item) return #item.record.tags > 0 and table.concat(item.record.tags, ":") or nil end,
  state = function(item)
    local state = item.record.settings.states[item.record.state]
    return state and state.index or nil
  end,
  category = function(item) return item.record.category end,
  title = function(item) return item.record.title:lower() end,
  effort = function(item)
    local text = parse.property(parse.properties(item.record.outline, item.record.heading), "EFFORT")
    return text and (date.duration(text) or tonumber(text)) or nil
  end,
  deadline = function(item) return item.record.planning.deadline and date.minutes(item.record.planning.deadline) or nil end,
  scheduled = function(item) return item.record.planning.scheduled and date.minutes(item.record.planning.scheduled) or nil end,
}

function M.is_sort_key(word)
  local name, way = word:match("^(%a+)%-(%a+)$")
  return name ~= nil and KEYS[name] ~= nil and (way == "up" or way == "down")
end

function M.sort(items, words)
  local rules, keys = {}, {}
  for index, word in ipairs(words) do
    local name, way = word:match("^(%a+)%-(%a+)$")
    rules[index] = { read = KEYS[name], down = way == "down" }
  end
  for index, item in ipairs(items) do
    keys[item] = { index = index }
    for position, rule in ipairs(rules) do keys[item][position] = rule.read(item) or false end
  end
  table.sort(items, function(a, b)
    for position, rule in ipairs(rules) do
      local one, two = keys[a][position], keys[b][position]
      if one ~= two then
        if one == false or two == false then return two == false end
        if rule.down then return one > two end
        return one < two
      end
    end
    return keys[a].index < keys[b].index
  end)
  return items
end

return M
