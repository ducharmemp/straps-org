local date = require("straps-org.date")

local M = {}

local MONTHS = { "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december" }
local DAYS = { "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday" }
local NEAR = { today = 0, tomorrow = 1, tom = 1, yesterday = -1 }

local function name_in(names, word)
  if #word < 3 then return nil end
  for index, name in ipairs(names) do if vim.startswith(name, word) then return index end end
end

local function month_of(word) return name_in(MONTHS, word) end
local function day_of(word) return name_in(DAYS, word) end

local function interval(word)
  local mark, count, unit, rest = word:match("^([.+]?%+)(%d+)([hdwmy])(.*)$")
  local most, most_unit = (rest or ""):match("^/(%d+)([hdwmy])$")
  if mark and (rest == "" or most) then
    return { mark = mark, count = tonumber(count), unit = unit, limit = most and { count = tonumber(most), unit = most_unit } or nil }
  end
  mark, count, unit = word:match("^(%-%-?)(%d+)([hdwmy])$")
  if mark then return nil, { mark = mark, count = tonumber(count), unit = unit } end
end

local function clock(word)
  local hour, minute, end_hour, end_minute = word:match("^(%d%d?):(%d%d)%-(%d%d?):(%d%d)$")
  if not hour then hour, minute = word:match("^(%d%d?):(%d%d)$") end
  if not hour then return nil end
  local out = { hour = tonumber(hour), minute = tonumber(minute), end_hour = tonumber(end_hour), end_minute = tonumber(end_minute) }
  local ends = { hour = out.end_hour or 0, minute = out.end_minute or 0 }
  for _, each in ipairs({ out, ends }) do
    if each.hour * 60 + each.minute > 1440 or each.minute > 59 then return nil end
  end
  return out
end

local function move(day, count, unit)
  local moved = date.add({ year = day.year, month = day.month, day = day.day }, count, unit)
  return moved and { year = moved.year, month = moved.month, day = moved.day }
end

local NOT_IN_CALENDAR = "that day is not in the calendar"

local function next_weekday(today, weekday)
  local now = date.day_number(today.year, today.month, today.day)
  return move(today, (weekday - (now + 4) % 7 - 2) % 7 + 1, "d")
end

local function next_time(today, year, month, day)
  local out = { year = year or today.year, month = month or today.month, day = day }
  local now = date.day_number(today.year, today.month, today.day)
  if not year and month and date.day_number(out.year, out.month, out.day) < now then out.year = out.year + 1 end
  if not year and not month and day < today.day then
    out.month = out.month % 12 + 1
    if out.month == 1 then out.year = out.year + 1 end
  end
  return out
end

local function read_one(text, today, base, shown)
  shown = shown or base
  local own_weekday = shown and shown.source and shown.source.text:match("^[<%[]%d+%-%d+%-%d+%s+([^%s%d<>%[%]+-]+)")
  own_weekday = own_weekday and own_weekday:lower()
  local out, day, weekday, ending = {}, nil, nil, nil
  local words = vim.split(vim.trim(text:lower():gsub("[<>%[%]]", " "):gsub(",", " ")), "%s+", { trimempty = true })
  local at = 1
  while at <= #words do
    local word, following = words[at], words[at + 1]
    local year, month, number = word:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)$")
    local short_month, short_day = word:match("^(%d%d?)%-(%d%d?)$")
    local sign, count, unit = word:match("^([+-])(%d+)([hdwmy]?)$")
    local time = clock(word)
    local repeater, warning = interval(word)
    local before, day_word = day, day_of(word)
    if time then
      if out.hour then return nil, "there are two times" end
      out = vim.tbl_extend("force", out, time)
    elseif year then
      day = { year = tonumber(year), month = tonumber(month), day = tonumber(number) }
      if following and (day_of(following) or following == own_weekday) then at = at + 1 end
    elseif NEAR[word] then
      day = move(today, NEAR[word], "d")
    elseif sign and unit == "h" and not day and not out.hour and not weekday then
      if #count > 6 then return nil, NOT_IN_CALENDAR end
      local then_at = os.date("*t", os.time() + tonumber(sign .. count) * 3600)
      day = { year = then_at.year, month = then_at.month, day = then_at.day }
      out.hour, out.minute = then_at.hour, then_at.min
    elseif sign and not day and not out.hour and not weekday then
      day = move(today, tonumber(sign .. count), unit ~= "" and unit or "d")
      if not day then return nil, NOT_IN_CALENDAR end
    elseif repeater then
      if out.repeater then return nil, "there are two repeaters" end
      out.repeater = repeater
    elseif warning then
      if out.warning then return nil, "there are two warnings" end
      out.warning = warning
    elseif short_month then
      day = next_time(today, nil, tonumber(short_month), tonumber(short_day))
    elseif month_of(word) and following and following:find("^%d%d?$") then
      local given = (words[at + 2] or ""):match("^%d%d%d%d$")
      day, at = next_time(today, tonumber(given), month_of(word), tonumber(following)), at + (given and 2 or 1)
    elseif word:find("^%d%d?$") and following and month_of(following) then
      local given = (words[at + 2] or ""):match("^%d%d%d%d$")
      day, at = next_time(today, tonumber(given), month_of(following), tonumber(word)), at + (given and 2 or 1)
    elseif day_word then
      if weekday and weekday ~= day_word then return nil, "there are two weekdays" end
      weekday = day_word
    elseif word:find("^%d%d?$") and not day then
      day = next_time(today, nil, nil, tonumber(word))
    else
      return nil, ('"%s" is not a date'):format(word)
    end
    if before and day ~= before then return nil, "there are two dates" end
    at = at + 1
  end
  if day and weekday and (date.day_number(day.year, day.month, day.day) + 4) % 7 + 1 ~= weekday then
    return nil, "that date is not on that weekday"
  end
  if not day and weekday then day = next_weekday(today, weekday) end
  if not day and base then
    day = { year = base.year, month = base.month, day = base.day }
    ending = base.stop and vim.deepcopy(base.stop)
    if ending and out.repeater then ending.repeater = nil end
    out = vim.tbl_extend("keep", out, { hour = base.hour, minute = base.minute, end_hour = not out.hour and base.end_hour or nil,
      end_minute = not out.hour and base.end_minute or nil, repeater = base.repeater, warning = base.warning })
  end
  if not day and next(out) then day = { year = today.year, month = today.month, day = today.day } end
  if not day then return nil, "no date was given" end
  local result = vim.tbl_extend("force", out, day)
  result.active = true
  local shown = date.format(result)
  local again = date.at(shown, 0)
  if not again or not again.valid then return nil, NOT_IN_CALENDAR end
  return shown .. (ending and "--" .. date.format(ending) or "")
end

function M.read(text, today, base)
  local first, last = text:match("^(.-)%-%-%s*(<?%d%d%d%d%-%d.*)$")
  if not first then return read_one(text, today, base) end
  local start, problem = read_one(first, today, base and vim.tbl_extend("force", base, { stop = false }))
  if not start then return nil, problem end
  local stop, stop_problem = read_one(last, today, nil, base and base.stop or base)
  return stop and start .. "--" .. stop, stop_problem
end

local function moved_stop(old, new)
  local stop = vim.deepcopy(old.stop)
  local count = date.day_number(new.year, new.month, new.day) - date.day_number(old.year, old.month, old.day)
  stop.year, stop.month, stop.day = date.from_day_number(date.day_number(stop.year, stop.month, stop.day) + count)
  return stop
end

function M.keep(found, old)
  if not old then return found end
  local new = date.at(found, 0)
  local typed = new.repeater or new.stop and new.stop.repeater
  if not new.hour then
    new.hour, new.minute = old.hour, old.minute
    if not new.stop then new.end_hour, new.end_minute = old.end_hour, old.end_minute end
  end
  new.repeater, new.warning = new.repeater or not typed and old.repeater or nil, new.warning or old.warning
  if old.stop then
    local moved = moved_stop(old, new)
    new.stop = new.stop or moved
    if typed and new.repeater then new.stop.repeater = nil elseif not typed then new.stop.repeater = moved.repeater end
  end
  return date.format(new)
end

return M
