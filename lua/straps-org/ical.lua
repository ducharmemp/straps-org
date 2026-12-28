local address = require("straps-org.address")
local config = require("straps-org.config")
local date = require("straps-org.date")
local document = require("straps-org.document")
local links = require("straps-org.links")
local parse = require("straps-org.parse")

local M = { extension = "ics", about = "calendar (iCalendar)" }

local RATES = { h = "HOURLY", d = "DAILY", w = "WEEKLY", m = "MONTHLY", y = "YEARLY" }

local function escaped(text) return (text:gsub("[\\;,]", "\\%0"):gsub("\r?\n", "\\n")) end

local function folded(line)
  local out, limit = {}, 75
  while #line > limit do
    local stop = limit
    while stop > 1 and line:byte(stop + 1) >= 128 and line:byte(stop + 1) < 192 do stop = stop - 1 end
    out[#out + 1], line, limit = line:sub(1, stop), line:sub(stop + 1), 74
  end
  out[#out + 1] = line
  return table.concat(out, "\r\n ")
end

local function day_text(value, shift)
  local year, month, day = date.from_day_number(date.day_number(value.year, value.month, value.day) + (shift or 0))
  return ("%04d%02d%02d"):format(year, month, day)
end

local function moment(name, value, hour, minute, shift)
  if not hour then return ("%s;VALUE=DATE:%s"):format(name, day_text(value, shift)) end
  if hour == 24 then hour, shift = 0, (shift or 0) + 1 end
  return ("%s:%sT%02d%02d00"):format(name, day_text(value, shift), hour, minute or 0)
end

local function minutes_of(value, hour, minute)
  return date.day_number(value.year, value.month, value.day) * 1440 + (hour or 0) * 60 + (minute or 0)
end

local function stop_of(value)
  local last = value.stop
  if not value.hour then
    local ends = last and minutes_of(last) > minutes_of(value) and last or value
    return moment("DTEND", ends, nil, nil, 1)
  end
  if last then
    local hour, minute = last.end_hour or last.hour or value.hour, last.end_hour and last.end_minute or last.hour and last.minute
      or value.minute
    return minutes_of(last, hour, minute) > minutes_of(value, value.hour, value.minute) and moment("DTEND", last, hour, minute) or nil
  end
  if not value.end_hour then return nil end
  local length = value.end_hour * 60 + value.end_minute - value.hour * 60 - value.minute
  return length ~= 0 and moment("DTEND", value, value.end_hour, value.end_minute, length < 0 and 1 or 0) or nil
end

local function rule_of(value)
  local repeater = value.repeater
  return repeater and repeater.count > 0 and (repeater.unit ~= "h" or value.hour)
    and ("RRULE:FREQ=%s;INTERVAL=%d"):format(RATES[repeater.unit], repeater.count) or nil
end

local function task_dates(start, due)
  if start and due and not (due.repeater and not start.repeater) then
    local timed = start.hour or due.hour
    local from = { start, timed and (start.hour or 0), start.minute }
    local to = { due, timed and (due.hour or 23), due.hour and due.minute or timed and 59 }
    if minutes_of(unpack(to, 1, 3)) > minutes_of(unpack(from, 1, 3)) then
      return { moment("DUE", unpack(to, 1, 3)), moment("DTSTART", unpack(from, 1, 3)) }, start
    end
  end
  local repeats = start and rule_of(start) and start or due and rule_of(due) and due
  if due and repeats then
    return { moment("DTSTART", repeats, repeats.hour, repeats.minute), repeats.hour and "DURATION:PT1M" or "DURATION:P1D" }, repeats
  end
  if due then return { moment("DUE", due, due.hour, due.minute) } end
  return start and { moment("DTSTART", start, start.hour, start.minute) } or {}, start
end

local UNSEEN = { clock = true, properties = true, planning = true, comment = true, ["comment-block"] = true, keyword = true }

local function body_text(outline, heading, shown)
  local out, log = {}, config.options().log_drawer:upper()
  for _, node in ipairs(parse.section(outline, heading).elements) do
    local skipped = UNSEEN[node.type] or node.type == "drawer" and (node.name or ""):upper() == log
    for row = (node.affiliated_row or node.row) + 1, skipped and 0 or node.end_row do
      if not shown[row]:find("^[ \t]*#$") then out[#out + 1] = shown[row] end
    end
  end
  return vim.trim(links.plain(table.concat(out, "\n")))
end

local PRIORITIES = { A = 1, B = 5, C = 9 }

function M.write(doc)
  local shown_lines = document.without_hidden(doc)
  local outline, stamp = doc.outline, os.date("!%Y%m%dT%H%M%SZ", doc.now)
  local out = { "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//straps-org//EN", "CALSCALE:GREGORIAN", "X-WR-CALNAME:"
    .. escaped(links.plain(doc.title)) }
  local dates, seen = {}, {}
  for _, each in ipairs(links.read(outline).dates) do
    if each.heading and (each.row == each.heading.row or each.row >= (parse.section(outline, each.heading).properties_end or 0)) then
      dates[each.heading] = dates[each.heading] or {}
      table.insert(dates[each.heading], each)
    end
  end

  local function add(kind, prefix, heading, lines)
    local own = parse.property(parse.properties(outline, heading), "ID")
    local base = own or vim.fn.sha256(doc.path .. "\n" .. table.concat(address.path(heading), "\n")):sub(1, 24)
    local uid = prefix .. "-" .. base
    seen[uid] = (seen[uid] or 0) + 1
    if seen[uid] > 1 then uid = uid .. "-" .. seen[uid] end
    local text = body_text(outline, heading, shown_lines)
    vim.list_extend(out, { "BEGIN:" .. kind, "UID:" .. escaped(uid), "DTSTAMP:" .. stamp })
    vim.list_extend(out, lines)
    if text ~= "" then out[#out + 1] = "DESCRIPTION:" .. escaped(vim.fn.strcharpart(text, 0, 2000)) end
    if #heading.tags > 0 then out[#out + 1] = "CATEGORIES:" .. table.concat(vim.tbl_map(escaped, heading.tags), ",") end
    local place = parse.property(parse.properties(outline, heading), "LOCATION")
    if place then out[#out + 1] = "LOCATION:" .. escaped(place) end
    out[#out + 1] = "END:" .. kind
  end

  for _, heading in ipairs(outline.headings) do
    if doc.anchors[heading] and not doc.hidden[heading] then
      local shown = address.title(heading):gsub("%-?%-?[<%[]%d%d%d%d%-%d%d%-%d%d[^>%]\n]*[>%]]", "")
      local title = vim.trim((links.plain(shown):gsub("%s+", " ")))
      local planning = parse.planning(outline, heading)
      local function event(prefix, value, name)
        add("VEVENT", prefix, heading, vim.tbl_filter(function(line) return line end, { moment("DTSTART", value, value.hour, value.minute),
          stop_of(value) or false, rule_of(value) or false, "SUMMARY:" .. escaped(name) }))
      end
      for _, each in ipairs(dates[heading] or {}) do if date.is_shown(each.date) and each.date.valid then event("TS", each.date,
        title) end end
      local due, start = planning.deadline, planning.scheduled
      due, start = due and due.active and due.valid and due, start and start.active and start.valid and start
      if heading.state and not heading.done then
        local lines, repeats = task_dates(start, due)
        vim.list_extend(lines, { "SUMMARY:" .. escaped(title), "STATUS:NEEDS-ACTION" })
        local rule = repeats and rule_of(repeats)
        if rule then lines[#lines + 1] = rule end
        if PRIORITIES[heading.priority] then lines[#lines + 1] = "PRIORITY:" .. PRIORITIES[heading.priority] end
        add("VTODO", "TODO", heading, lines)
      elseif not heading.state then
        if due then event("DL", due, "DL: " .. title) end
        if start then event("SC", start, "S: " .. title) end
      end
    end
  end
  out[#out + 1] = "END:VCALENDAR"
  return table.concat(vim.tbl_map(folded, out), "\r\n") .. "\r\n"
end

return M
