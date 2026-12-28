local T = ...
local date = require("straps-org.date")
local now = { year = 2026, month = 3, day = 10, hour = 12, minute = 0 }

local function next_text(text, at)
  local out = date.next_repeat(date.parse(text), at or now)
  return out and date.format(out)
end

T.test("day numbers round trip over 800 years and count weekdays", function()
  for number = -146097, 146097 do
    local year, month, day = date.from_day_number(number)
    if date.day_number(year, month, day) ~= number then error("day " .. number) end
  end
  T.eq({ 1970, 1, 1 }, { date.from_day_number(0) })
  T.eq("Fri", date.weekday({ year = 2026, month = 12, day = 25 }))
end)

T.test("a timestamp with every part survives parse and format", function()
  for _, text in ipairs({
    "<2026-01-05 Mon>", "[2026-01-05 Mon 09:30]", "<2026-01-05 Mon 09:30-10:45 +1w -2d>", "<2026-01-05 Mon .+2d/4d>", "<2026-01-05 Mon ++1m --3d>",
    "<2026-01-05 Mon>--<2026-01-07 Wed>",
  }) do
    T.eq(text, date.format(date.parse("x " .. text .. " y")))
  end
end)

T.test("positions and text that is not a timestamp", function()
  local stamp = date.parse("ab <2026-01-05 Mon>--<2026-01-06 Tue> c")
  T.eq({ 3, 37 }, { stamp.first, stamp.last })
  T.eq(nil, date.parse("<2026-1-05>"))
  T.eq(nil, date.parse("<2026-01-05x>"))
  T.eq(nil, date.parse("<2026-01-05 Mon>--[2026-01-06 Tue]").stop)
end)

T.test("adding crosses months, years and midnight", function()
  T.eq("<2026-03-03 Tue>", date.format(date.add(date.parse("<2026-01-31 Sat>"), 1, "m")))
  T.eq("<2025-12-31 Wed>", date.format(date.add(date.parse("<2026-01-01 Thu>"), -1, "d")))
  T.eq("<2025-03-01 Sat>", date.format(date.add(date.parse("<2024-02-29 Thu>"), 1, "y")))
  T.eq("<2026-01-02 Fri 01:30-02:30>", date.format(date.add(date.parse("<2026-01-01 Thu 23:30-00:30>"), 2, "h")))
end)

T.test("the three repeaters", function()
  T.eq("<2026-01-12 Mon +1w>", next_text("<2026-01-05 Mon +1w>"))
  T.eq("<2026-03-16 Mon ++1w>", next_text("<2026-01-05 Mon ++1w>"))
  T.eq("<2026-03-17 Tue .+1w>", next_text("<2026-01-05 Mon .+1w>"))
  T.eq("<2026-04-13 Mon ++1w>", next_text("<2026-04-06 Mon ++1w>"))
  T.eq(nil, next_text("<2026-01-05 Mon +0d>"))
  T.eq(nil, next_text("<2026-01-05 Mon +2h>"))
  T.eq(nil, next_text("<2026-01-05 Mon>"))
end)

T.test("text that the parser does not know survives", function()
  for _, text in ipairs({
    "<2026-01-05 lun.>", "<2026-01-05 月>", "<2026-01-05>", "<2026-01-05 Mon +1w text>", "<2026-01-05 Mon +1w -2d -3d>", "<2026-01-05 Mon -3d/2d>",
    "<2026-01-05 Mon 10:00+1w>", "<2026-01-05 Mon 10:00--11:00>", "<2026-01-05 Mon -2d +1w>", "<2026-01-05 Mon]", "<2026-13-45 Mon>", "<2026-01-05  Mon   9:30>",
  }) do
    T.eq(text, date.format(date.parse(text)))
  end
end)

T.test("a change rewrites only the parts that changed", function()
  local function changed(text, change)
    local stamp = date.parse(text)
    change(stamp)
    return date.format(stamp)
  end
  T.eq("<2026-01-06 Tue -2d +1w text>", date.format(date.add(date.parse("<2026-01-05 lun. -2d +1w text>"), 1, "d")))
  T.eq("<2026-01-06>", date.format(date.add(date.parse("<2026-01-05>"), 1, "d")))
  T.eq("<2026-01-05 lun. 10:00 +1w>", changed("<2026-01-05 lun. +1w>", function(s) s.hour, s.minute = 10, 0 end))
  T.eq("<2026-01-05 Mon 08:00 +2d -1d x>", changed("<2026-01-05 Mon 08:00 x>", function(s)
    s.repeater, s.warning = { mark = "+", count = 2, unit = "d" }, { mark = "-", count = 1, unit = "d" }
  end))
  T.eq("<2026-01-05 Mon +1w>", changed("<2026-01-05 Mon 10:00-11:00 +1w>", function(s) s.hour, s.end_hour = nil, nil end))
  T.eq("[2026-01-05 Mon 10:00]", changed("<2026-01-05 Mon 10:00 +1w>", function(s) s.active, s.repeater = false, nil end))
end)

T.test("dates that do not exist are kept and never shifted", function()
  for _, text in ipairs({ "<2026-13-05 Mon +1d>", "<2026-02-29 Sun +1d>", "<2026-01-05 Mon 25:00 +1d>", "<2026-01-05 Mon 10:60 +1d>" }) do
    local stamp = date.parse(text)
    T.eq({ false, false }, { stamp.valid, date.repeats(stamp) })
    T.eq(nil, date.add(stamp, 1, "d"))
  end
  T.eq({ true, true }, { date.parse("<2024-02-29 Thu>").valid, date.parse("<2026-01-05 Mon 24:00>").valid })
  T.eq({ true, false }, { date.parse("<2026-01-05>").matched, date.parse("<2026-01-05]").matched })
end)

T.test("repeats at the exact time, in hours, and over ranges", function()
  T.eq("<2026-03-10 Tue 13:00 ++1h>", next_text("<2026-03-10 Tue 12:00 ++1h>"))
  T.eq("<2026-03-10 Tue 15:00 .+3h>", next_text("<2026-03-01 Sun 08:30 .+3h>"))
  T.eq("<2026-01-12 Mon +1w>--<2026-01-14 Wed>", next_text("<2026-01-05 Mon +1w>--<2026-01-07 Wed>"))
  T.eq("<2026-03-16 Mon>--<2026-03-18 Wed ++1w>", next_text("<2026-01-05 Mon>--<2026-01-07 Wed ++1w>"))
end)

T.test("a repeat that would end at the present moves once more", function() T.eq("<2026-03-10 Tue 13:00 ++1h>", next_text("<2026-03-10 Tue 10:00 ++1h>")) end)

T.test("repeaters, warnings and times that touch the part before them", function()
  local function plus_day(text) return date.format(date.add(date.parse(text), 1, "d")) end
  T.eq("<2026-01-06 Tue+1w>", plus_day("<2026-01-05 Mon+1w>"))
  T.eq("<2026-01-06 Tue-2d>", plus_day("<2026-01-05 Mon-2d>"))
  T.eq("<2026-01-06 Tue,10:00>", plus_day("<2026-01-05 Mon,10:00>"))
  T.eq("<2026-01-06 10:00 Tue>", plus_day("<2026-01-05 10:00 Mon>"))
  T.eq("<2026-01-12 Mon 10:00+1w>", next_text("<2026-01-05 Mon 10:00+1w>"))
  local stamp = date.parse("<2026-01-05 Mon 10:00-11:30 -2d>")
  T.eq({ 11, 30, { mark = "-", count = 2, unit = "d" } }, { stamp.end_hour, stamp.end_minute, stamp.warning })
  stamp = date.parse("<2026-01-05 Mon+1w>")
  stamp.repeater = nil
  T.eq("<2026-01-05 Mon>", date.format(stamp))
  T.eq({ count = 3, unit = "w" }, date.parse("<2026-01-05 Mon .+2d/3w>").repeater.limit)
end)

T.test("changing a range's type changes both halves", function()
  local stamp = date.parse("<2026-01-05 Mon>--<2026-01-06 Tue>")
  stamp.active = false
  T.eq("[2026-01-05 Mon]--[2026-01-06 Tue]", date.format(stamp))
end)

T.test("midnight as 24:00, missing minutes and times over midnight", function()
  T.eq("<2026-03-11 Wed 22:00-24:00 .+1d>", next_text("<2026-03-01 Sun 22:00-24:00 .+1d>"))
  T.eq("<2026-01-05 Mon 24:00>", date.format(date.add(date.parse("<2026-01-05 Mon 24:00>"), 0, "d")))
  T.eq(false, date.parse("<2026-01-05 Mon 24:30>").valid)
  T.eq("<2026-01-05 Mon 09:00-10:00>", date.format({ active = true, year = 2026, month = 1, day = 5, hour = 9, end_hour = 10 }))
  T.eq("<2026-01-06 Tue 00:30-01:30>", date.format(date.add(date.parse("<2026-01-05 Mon 23:30-00:30>"), 1, "h")))
end)

T.test("parts without a space before them are read", function()
  T.eq({ 2, 10 }, { date.parse("<2026-01-05 Mon-2d>").warning.count, date.parse("<2026-01-05 Mon,10:00>").hour })
  T.eq("<2026-01-06 Tue 00:00-00:30>", date.format(date.add(date.parse("<2026-01-05 Mon 23:00-23:30>"), 1, "h")))
end)

T.test("a repeater or text in the weekday's place survives a change", function()
  for before, after in pairs({
    ["<2026-01-05 .+1w>"] = "<2026-01-06 .+1w>", ["<2026-01-05 Mon.+1w>"] = "<2026-01-06 Tue.+1w>", ["<2026-01-05 Mon/x>"] = "<2026-01-06 Tue/x>",
    ["<2026-01-05 (x) Mon>"] = "<2026-01-06 (x) Tue>", ["<2026-01-05 @10:00>"] = "<2026-01-06 @10:00>", ["<2026-01-05 lun.>"] = "<2026-01-06 Tue>",
    ["<2026-01-05 lun.+1w>"] = "<2026-01-06 Tue.+1w>",
  }) do
    T.eq(after, date.format(date.add(date.parse(before), 1, "d")))
  end
  T.eq("<2026-03-17 .+1w>", next_text("<2026-01-05 .+1w>"))
  local stamp = date.parse("<2026-01-05 .+1w>")
  stamp.hour, stamp.minute = 9, 0
  T.eq("<2026-01-05 09:00 .+1w>", date.format(stamp))
  stamp = date.parse("<2026-01-05 .+1w>")
  stamp.day, stamp.repeater = 6, nil
  T.eq("<2026-01-06>", date.format(stamp))
end)

T.test("an end hour without minutes can be shifted", function()
  local stamp = date.parse("<2026-01-05 Mon 10:00>")
  stamp.end_hour = 12
  T.eq("<2026-01-05 Mon 11:00-13:00>", date.format(date.add(stamp, 1, "h")))
end)

T.test("removing a part keeps the space that the next part needs", function()
  local function without(text, ...)
    local stamp = date.parse(text)
    for _, name in ipairs({ ... }) do stamp[name] = nil end
    return date.format(stamp)
  end
  T.eq("<2026-01-05 +1w>", without("<2026-01-05 10:00+1w>", "hour", "minute"))
  T.eq("<2026-01-05 -2d>", without("<2026-01-05 +1w-2d>", "repeater"))
  T.eq("<2026-01-05 +1w>", without("<2026-01-05 -2d+1w>", "warning"))
  T.eq("<2026-01-05>", without("<2026-01-05 10:00+1w>", "hour", "minute", "repeater"))
  T.eq("[2026-01-05 -2d]", without("[2026-01-05 10:00+1w-2d]", "hour", "minute", "repeater"))
end)

T.test("dates outside the years 0 to 9999 are refused", function()
  T.eq(nil, date.add(date.parse("<9999-12-31 Fri>"), 1, "d"))
  T.eq(nil, date.add(date.parse("<0000-01-01>"), -1, "d"))
  T.eq(nil, date.add(date.parse("<9999-12-30 Thu>--<9999-12-31 Fri>"), 1, "d"))
  T.eq(nil, date.next_repeat(date.parse("<2026-01-05 Mon .+1d>--<9999-12-31 Fri>"), now))
  T.eq("<0000-01-01 Sat>", date.format(date.add(date.parse("<0000-01-02 Sun>"), -1, "d")))
  for _, unit in ipairs({ "m", "y", "w", "h" }) do
    for _, mark in ipairs({ "+", "++", ".+" }) do T.eq(nil, date.next_repeat(date.parse("<2026-01-05 Mon 10:00 " .. mark .. ("9"):rep(320) .. unit .. ">"), now)) end
  end
end)

T.test("a word that only starts like a weekday is one word", function() T.eq("<2026-01-06 Tue>", date.format(date.add(date.parse("<2026-01-05 Monä>"), 1, "d"))) end)
