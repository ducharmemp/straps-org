local T = ...
local when = require("straps-org.when")
local SATURDAY = { year = 2026, month = 12, day = 26 }

local function read(text, base) return (when.read(text, SATURDAY, base)) end

T.test("dates are read as people write them", function()
  for text, expected in pairs({
    ["today"] = "<2026-12-26 Sat>", ["tomorrow"] = "<2026-12-27 Sun>", ["yesterday"] = "<2026-12-25 Fri>",
    ["+3"] = "<2026-12-29 Tue>", ["+2w"] = "<2027-01-09 Sat>", ["-1d"] = "<2026-12-25 Fri>", ["+1m"] = "<2027-01-26 Tue>",
    ["fri"] = "<2027-01-01 Fri>", ["Saturday"] = "<2027-01-02 Sat>", ["sun"] = "<2026-12-27 Sun>",
    ["2027-2-3"] = "<2027-02-03 Wed>", ["12-27"] = "<2026-12-27 Sun>", ["3-4"] = "<2027-03-04 Thu>",
    ["5 jan"] = "<2027-01-05 Tue>", ["Jan 5"] = "<2027-01-05 Tue>", ["jan 5 2028"] = "<2028-01-05 Wed>", ["5 january, 2028"] = "<2028-01-05 Wed>",
    ["26"] = "<2026-12-26 Sat>", ["3"] = "<2027-01-03 Sun>",
    ["fri 9:30"] = "<2027-01-01 Fri 09:30>", ["10:00-11:15"] = "<2026-12-26 Sat 10:00-11:15>",
    ["<2026-12-28 Mon 10:00 +1w -2d>"] = "<2026-12-28 Mon 10:00 +1w -2d>",
    ["tomorrow .+2d --3d"] = "<2026-12-27 Sun .+2d --3d>", ["+3d ++1m"] = "<2026-12-29 Tue ++1m>", ["today +1w"] = "<2026-12-26 Sat +1w>",
  }) do T.eq({ text, expected }, { text, read(text) }) end
end)

T.test("a time alone keeps the present date", function()
  T.eq("<2026-12-30 Wed 08:00>", read("8:00", { year = 2026, month = 12, day = 30 }))
end)

T.test("parts of a present date are kept when only the time is typed", function()
  local base = { year = 2026, month = 12, day = 30, hour = 10, minute = 0, end_hour = 11, end_minute = 0,
    repeater = { mark = "+", count = 1, unit = "w" }, warning = { mark = "-", count = 2, unit = "d" } }
  T.eq("<2026-12-30 Wed 08:00 +1w -2d>", read("8:00", base))
  T.eq("<2026-12-30 Wed 08:00 +2w -2d>", read("8:00 +2w", base))
  T.eq("<2026-12-30 Wed 10:00-11:00 .+3d -2d>", read(".+3d", base))
  T.eq("<2027-01-05 Tue>", read("5 jan", base))
  T.eq(read("fri"):sub(1, -2) .. " +1w>", read("fri +1w"))
  local range = require("straps-org.date").parse("<2026-12-28 Mon>--<2026-12-30 Wed>", 0)
  T.eq("<2026-12-28 Mon 08:00>--<2026-12-30 Wed>", read("8:00", range))
end)

T.test("a written date reads as itself", function()
  for _, text in ipairs({ "<2026-12-30 Wed +1w/2w>", "<2026-12-30 Wed 10:00>--<2026-12-31 Thu>" }) do
    T.eq(text, read(text))
    T.eq(text, read((text:gsub("[<>]", ""))))
  end
  local french = require("straps-org.date").parse("<2026-12-30 mer. 10:00>", 0)
  T.eq("<2026-12-30 Wed 10:00>", read("2026-12-30 mer. 10:00", french))
end)

T.test("contradictions are refused", function()
  for _, text in ipairs({ "today tomorrow", "mon tue", "13 friday", "+3d 5 jan", "2027-03-03 noon", "mon 2026-12-30", "8:00 9:00", "2026-12-30 mer.", "5 jan +1w +2w", "5 jan -1d -2d", "+9999999999999999m", "2026-12-30--2026-02-31" }) do
    T.eq({ text, nil }, { text, read(text) })
  end
  T.eq("<2027-01-01 Fri>", read("friday 1 jan"))
end)

T.test("text that is not a date is refused", function()
  for _, text in ipairs({ "", "soon", "31 feb", "2026-02-30", "25:00", "marvin 5", "monkey" }) do T.eq({ text, nil }, { text, read(text) }) end
  T.eq('"soon" is not a date', select(2, when.read("soon", SATURDAY)))
end)

T.test("the end of a range may have a weekday in another language", function()
  local base = require("straps-org.date").at("<2027-01-05 mar.>--<2027-01-08 ven.>", 0)
  T.eq("<2027-01-06 Wed>--<2027-01-09 Sat>", read("2027-01-06 mar.--2027-01-09 ven.", base))
end)

T.test("a typed range replaces the end, and 24:00 is a time", function()
  local base = require("straps-org.date").at("<2027-01-05 Tue>--<2027-01-08 Fri>", 0)
  T.eq("<2027-01-05 Tue 10:00>--<2027-01-09 Sat>", read("10:00--2027-01-09", base))
  T.eq("<2027-01-05 Tue>--<2027-01-09 Sat>", read("--2027-01-09", base))
  T.eq("<2027-01-05 Tue 09:00-24:00>", read("2027-01-05 9:00-24:00"))
  T.eq(nil, read("24:01"))
end)

T.test("hours count from now", function()
  local before = os.time() + 7200
  local found = require("straps-org.date").at(read("+2h"), 0)
  local seconds = os.time({ year = found.year, month = found.month, day = found.day, hour = found.hour, min = found.minute })
  T.eq({ true, nil }, { math.abs(seconds - before) <= 60, found.repeater })
  T.eq("<2026-12-26 Sat 10:00 +2h>", read("today 10:00 +2h"))
end)
