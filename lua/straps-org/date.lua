local M = {}

local DAY_NAMES = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

function M.day_number(year, month, day)
  year = year + math.floor((month - 1) / 12)
  month = (month - 1) % 12 + 1
  if month <= 2 then year = year - 1 end
  local era = math.floor(year / 400)
  local of_era = year - era * 400
  local of_year = math.floor((153 * (month + (month > 2 and -3 or 9)) + 2) / 5) + day - 1
  return era * 146097 + of_era * 365 + math.floor(of_era / 4) - math.floor(of_era / 100) + of_year - 719468
end

function M.from_day_number(number)
  number = number + 719468
  local era = math.floor(number / 146097)
  local of_era = number - era * 146097
  local year = math.floor((of_era - math.floor(of_era / 1460) + math.floor(of_era / 36524) - math.floor(of_era / 146096)) / 365)
  local of_year = of_era - (365 * year + math.floor(year / 4) - math.floor(year / 100))
  local shifted = math.floor((5 * of_year + 2) / 153)
  local month = shifted + (shifted < 10 and 3 or -9)
  return year + era * 400 + (month <= 2 and 1 or 0), month, of_year - math.floor((153 * shifted + 2) / 5) + 1
end

function M.weekday(date) return DAY_NAMES[(M.day_number(date.year, date.month, date.day) + 4) % 7 + 1] end

local function month_length(year, month) return M.day_number(year, month + 1, 1) - M.day_number(year, month, 1) end

local function valid_clock(hour, minute) return hour == nil or minute < 60 and (hour < 24 or hour == 24 and minute == 0) end

local function format_interval(value)
  local text = value.mark .. value.count .. value.unit
  return value.limit and text .. "/" .. value.limit.count .. value.limit.unit or text
end

local function render(date)
  local clock = date.hour and ("%02d:%02d"):format(date.hour, date.minute or 0)
  if clock and date.end_hour then clock = ("%s-%02d:%02d"):format(clock, date.end_hour, date.end_minute or 0) end
  return {
    day = ("%04d-%02d-%02d"):format(date.year, date.month, date.day),
    clock = clock,
    repeater = date.repeater and format_interval(date.repeater),
    warning = date.warning and format_interval(date.warning),
  }
end

local IS_DAY_NAME = {}
for _, name in ipairs(DAY_NAMES) do IS_DAY_NAME[name] = true end

local function weekday_span(rest)
  for start, word, stop in rest:gmatch("%f[%a\128-\255]()([%a\128-\255]+)()") do
    if IS_DAY_NAME[word] then return start, stop, word end
  end
  local from, to = rest:match("^%s+()[%a\128-\255]+()")
  if not from then return nil end
  if rest:find("^%.", to) and not rest:find("^%.%+", to) then to = to + 1 end
  return from, to, rest:sub(from, to - 1)
end

local PART_ORDER = { "day", "clock", "repeater", "warning" }

local function read(text, col)
  local open, year, month, day, rest, close, stop = text:match("^([<%[])(%d%d%d%d)%-(%d%d)%-(%d%d)([^\n%]><%[]*)([%]>])()", col + 1)
  if not open or rest ~= "" and not rest:find("^ ") then return nil end
  local out = {
    active = open == "<",
    year = tonumber(year),
    month = tonumber(month),
    day = tonumber(day),
    first = col,
    last = stop - 1,
    matched = (open == "<") == (close == ">"),
  }
  local spans = { day = { 2, 12 } }
  local from, hour, minute, tail, after = rest:match("%f[%d]()(%d%d?):(%d%d)()(.*)$")
  if hour then
    out.hour, out.minute = tonumber(hour), tonumber(minute)
    local end_hour, end_minute, finish = after:match("^%-(%d%d?):(%d%d)()")
    if end_hour then out.end_hour, out.end_minute = tonumber(end_hour), tonumber(end_minute) end
    spans.clock = { from + 11, tail + 11 + (finish and finish - 1 or 0) }
  end
  for name, pattern in pairs({ repeater = "()([.+]?%+)(%d+)([hdwmy])()", warning = "()(%-%-?)(%d+)([hdwmy])()" }) do
    local start, mark, count, unit, ending = rest:match(pattern)
    if start then
      local value = { mark = mark, count = tonumber(count), unit = unit }
      local limit, limit_unit, limit_end = rest:match("^/(%d+)([hdwmy])()", ending)
      if limit and name == "repeater" then
        value.limit, ending = { count = tonumber(limit), unit = limit_unit }, limit_end
      end
      out[name], spans[name] = value, { start + 11, ending + 11 }
    end
  end
  local name_start, name_end, weekday = weekday_span(rest)
  if name_start then spans.weekday = { name_start + 11, name_end + 11 } end
  out.valid = out.month >= 1 and out.month <= 12 and out.day >= 1 and out.day <= month_length(out.year, out.month)
    and valid_clock(out.hour, out.minute) and valid_clock(out.end_hour, out.end_minute)
  out.source = { text = text:sub(col + 1, stop - 1), spans = spans, rendered = render(out), weekday = weekday }
  return out
end

function M.at(text, col)
  local out = read(text, col)
  if out and text:sub(out.last + 1, out.last + 2) == "--" then
    local stop = read(text, out.last + 2)
    if stop and stop.active == out.active then out.stop, out.last = stop, stop.last end
  end
  return out
end

function M.parse(text, col)
  local from = (col or 0) + 1
  while true do
    local first = text:find("[<%[]%d%d%d%d%-%d%d%-%d%d", from)
    if not first then return nil end
    local out = M.at(text, first - 1)
    if out then return out end
    from = first + 1
  end
end

local function rewrite(date, active)
  local source, now = date.source, render(date)
  local out, at = {}, 1
  local pieces, removed = {}, {}
  for _, name in ipairs(PART_ORDER) do
    local span = source.spans[name]
    if span and not now[name] then removed[span[1]] = span[2] end
  end
  for index, name in ipairs(PART_ORDER) do
    local span, before = source.spans[name], source.rendered[name]
    if span and before ~= now[name] then
      local follow = span[2]
      while removed[follow] do follow = removed[follow] end
      local spaced = not now[name] and source.text:sub(span[1] - 1, span[1] - 1) == " " and source.text:find("^[ %]>]", follow) ~= nil
      pieces[#pieces + 1] = { from = spaced and span[1] - 1 or span[1], to = span[2], text = now[name] or "", order = index }
    end
  end
  local after = 12
  if source.spans.weekday then
    after = source.spans.weekday[2]
    if source.rendered.day ~= now.day then
      pieces[#pieces + 1] = { from = source.spans.weekday[1], to = after, text = M.weekday(date), order = 1.5 }
    end
  end
  for index = 2, #PART_ORDER do
    local name = PART_ORDER[index]
    if source.spans[name] then
      after = math.max(after, source.spans[name][2])
    elseif now[name] then
      pieces[#pieces + 1] = { from = after, to = after, text = " " .. now[name], order = index }
    end
  end
  table.sort(pieces, function(a, b)
    if a.from ~= b.from then return a.from < b.from end
    return a.order < b.order
  end)
  for _, piece in ipairs(pieces) do
    out[#out + 1] = source.text:sub(at, piece.from - 1)
    out[#out + 1] = piece.text
    at = piece.to
  end
  out[#out + 1] = source.text:sub(at, -2)
  local text = table.concat(out)
  if active == (text:sub(1, 1) == "<") then return text .. source.text:sub(-1) end
  return (active and "<" or "[") .. text:sub(2) .. (active and ">" or "]")
end

local function format_one(date, active)
  if date.source then return rewrite(date, active) end
  local parts = render(date)
  local words = { parts.day, M.weekday(date) }
  for index = 2, #PART_ORDER do words[#words + 1] = parts[PART_ORDER[index]] end
  local text = table.concat(words, " ")
  return active and "<" .. text .. ">" or "[" .. text .. "]"
end

function M.format(date)
  local text = format_one(date, date.active)
  return date.stop and text .. "--" .. format_one(date.stop, date.active) or text
end

function M.is_shown(date)
  return date.month >= 1 and date.month <= 12 and date.day >= 1 and date.day <= 31 and (not date.stop or M.is_shown(date.stop))
end

function M.epoch(date)
  return os.time({ year = date.year, month = date.month, day = date.day, hour = date.hour or 0, min = date.minute or 0, sec = 0 })
end

function M.span(start, stop)
  if start.valid == false or stop.valid == false then return nil end
  local minutes = math.floor((M.epoch(stop) - M.epoch(start)) / 60)
  return minutes >= 0 and minutes or nil
end

function M.after(start, minutes)
  local read = os.date("*t", M.epoch(start) + minutes * 60)
  local shown = { year = read.year, month = read.month, day = read.day, hour = read.hour, minute = read.min }
  local total = (start.hour or 0) * 60 + (start.minute or 0) + minutes
  local counted = { hour = math.floor(total / 60) % 24, minute = total % 60 }
  counted.year, counted.month, counted.day = M.from_day_number(M.day_number(start.year, start.month, start.day) + math.floor(total / 1440))
  local function error_of(date) return math.abs((M.span(start, date) or math.huge) - minutes) end
  return error_of(counted) < error_of(shown) and counted or shown
end

function M.clock(line)
  local from = line:match("^[ \t]*[Cc][Ll][Oo][Cc][Kk]:[ \t]*()")
  if not from then return nil end
  local start = M.at(line, from - 1)
  if not start then
    local hours, minutes = line:match("^=>[ \t]*(%d+):(%d%d)[ \t]*$", from)
    return hours and { minutes = tonumber(hours) * 60 + tonumber(minutes) } or nil
  end
  local stop = start.stop
  return { start = start, stop = stop, last = start.last, minutes = stop and M.span(start, stop) or nil,
    running = not stop and start.valid and not line:find("%S", start.last + 1) }
end

local LENGTHS = { min = 1, h = 60, d = 1440, w = 10080, m = 43200, y = 525960 }

function M.duration(text)
  local rest, total, found = vim.trim(text), 0, false
  local before, hours, minutes, seconds = rest:match("^(.-)(%d+):(%d%d):?(%d*)$")
  if hours and tonumber(minutes) > 59 then return nil end
  if hours then rest, total, found = before, tonumber(hours) * 60 + tonumber(minutes) + (tonumber(seconds) or 0) / 60, true end
  for count, unit, stop in rest:gmatch("(%d+%.?%d*)[ \t]*(%a+)()") do
    if not LENGTHS[unit] then return nil end
    total, found = total + tonumber(count) * LENGTHS[unit], true
  end
  if rest:gsub("%d+%.?%d*[ \t]*%a+", ""):find("%S") then return nil end
  return found and total or nil
end

function M.minutes(date)
  return M.day_number(date.year, date.month, date.day) * 1440 + (date.hour or 0) * 60 + (date.minute or 0)
end

local function set_minutes(date, minutes)
  date.year, date.month, date.day = M.from_day_number(math.floor(minutes / 1440))
  if date.hour then
    date.hour, date.minute = math.floor(minutes % 1440 / 60), minutes % 60
  end
end

local function shift(date, count, unit)
  if unit == "y" or unit == "m" then
    local months = unit == "y" and count * 12 or count
    date.year, date.month, date.day = M.from_day_number(M.day_number(date.year, date.month + months, date.day))
    return
  end
  if unit == "d" or unit == "w" then
    local days = unit == "w" and count * 7 or count
    date.year, date.month, date.day = M.from_day_number(M.day_number(date.year, date.month, date.day) + days)
    return
  end
  local size = unit == "h" and 60 or 1
  local before = M.minutes(date)
  set_minutes(date, before + count * size)
  if date.end_hour then
    local finish = (date.end_hour * 60 + (date.end_minute or 0) + count * size) % 1440
    date.end_hour, date.end_minute = math.floor(finish / 60), finish % 60
  end
end

local function in_range(date) return date.year >= 0 and date.year <= 9999 end

function M.add(date, count, unit)
  if date.valid == false or date.stop and date.stop.valid == false then return nil end
  local out = vim.deepcopy(date)
  shift(out, count, unit)
  if out.stop then shift(out.stop, count, unit) end
  return in_range(out) and (not out.stop or in_range(out.stop)) and out or nil
end

function M.repeats(date)
  local repeater = date.repeater or date.stop and date.stop.repeater
  return date.valid ~= false and (not date.stop or date.stop.valid ~= false) and repeater ~= nil and repeater.count > 0
    and (repeater.unit ~= "h" or date.hour ~= nil)
end

function M.next_repeat(date, now)
  if not M.repeats(date) then return nil end
  local repeater, out = date.repeater or date.stop.repeater, date
  if repeater.mark == ".+" then
    local today
    if repeater.unit == "h" then
      today = M.add(date, M.minutes(now) - M.minutes(date), "M")
    else
      today = M.add(date, M.day_number(now.year, now.month, now.day) - M.day_number(date.year, date.month, date.day), "d")
    end
    return today and M.add(today, repeater.count, repeater.unit)
  end
  local size = ({ h = 60, d = 1440, w = 10080 })[repeater.unit]
  if repeater.mark == "++" and size then
    local steps = math.max(1, math.floor((M.minutes(now) - M.minutes(date)) / (repeater.count * size)) + 1)
    return M.add(date, steps * repeater.count, repeater.unit)
  end
  repeat
    out = M.add(out, repeater.count, repeater.unit)
  until not out or repeater.mark ~= "++" or M.minutes(out) > M.minutes(now)
  return out
end

return M
