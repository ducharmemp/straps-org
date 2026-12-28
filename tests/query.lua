local T = ...
local config, index, query, days = require("straps-org.config"), require("straps-org.index"), require("straps-org.query"), require("straps-org.days")
local date = require("straps-org.date")
local top = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/query"
local count, folder = 0, nil

local function setup(more) config.setup(vim.tbl_extend("force", { files = { folder }, notebooks = folder .. "/books" }, more or {})) end
local function files(texts, more)
  count = count + 1
  folder = top .. "/" .. count
  vim.fn.mkdir(folder .. "/books", "p")
  for name, text in pairs(texts) do vim.fn.writefile(vim.split(text, "\n"), folder .. "/" .. name) end
  setup(more)
  local ready
  index.refresh(function() ready = true end)
  assert(vim.wait(3000, function() return ready end, 1))
end
local function titles(records) return table.concat(vim.tbl_map(function(record) return record.title end, records), ",") end
local function having(test, problem, options)
  if not test then return problem end
  return titles(vim.tbl_filter(test, query.records(options or {})))
end
local function match(text) return having(query.match(text)) end
local function search(text) return having(query.text(text)) end
local function filter(text) return having(query.filter(text)) end

T.test("tags, states and properties are matched", function()
  files({ ["a.org"] = table.concat({ "#+FILETAGS: :all:", "* TODO [#A] one :work:boss:", ":PROPERTIES:", ":EFFORT: 1:30", ":SIZE: 12", ":A-B: x", ":END:",
    "** NEXT two :home:", "* DONE three :work:", "DEADLINE: <2020-01-01 Wed 10:00>", "* four", "* TODO five :lab@x:" }, "\n") },
    { todo = "TODO NEXT | DONE" })
  T.eq("one,two,three", match("work"))
  T.eq("one,three", match("+work-home"))
  T.eq("two", match("work&home"))
  T.eq("two,five", match("home|lab@x"))
  T.eq("one,two,three,four,five", match("all"))
  T.eq("four", match("-{^work$}-home-{lab}"))
  T.eq("one", match('PRIORITY="A"'))
  T.eq("one", match("SIZE>=12"))
  T.eq("two,three,four,five", match("SIZE<12"))
  T.eq("", match("SIZE<*12"))
  T.eq("one", match('EFFORT<*"2:00"'))
  T.eq("one", match('EFFORT>"1:05"'))
  T.eq("one", match('A\\-B="x"'))
  T.eq("two", match("LEVEL=2"))
  T.eq("one", match('ITEM={^on}'))
  T.eq("one,two,five", match("/!"))
  T.eq("one,five", match("/TODO"))
  T.eq("one,three", match("work-home/TODO|DONE"))
  T.eq("four,five", match("-boss/-DONE"))
  T.eq("three", match('DEADLINE<"<today>"'))
  T.eq("three", match('DEADLINE="<2020-01-01>"'))
  T.eq("", match('DEADLINE>"<-1d>"'))
  T.eq("one,two,three,four,five", match('CATEGORY="a"'))
end)

T.test("group tags, dates of the text and states with a hyphen are matched", function()
  files({ ["a.org"] = table.concat({ "#+TAGS: [ GTD : Control Persp ]", "#+TAGS: { Persp : vision goal }", "#+TODO: TODO IN-PROGRESS | DONE",
    "* TODO one :Control:", "<2020-02-02 Sun>", "* IN-PROGRESS two :GTD:", "[2021-02-02 Tue]", "* DONE three :goal:", "* four :other:",
    "CLOSED: [2021-02-02 Tue]" }, "\n") })
  T.eq("one,two,three", match("GTD"))
  T.eq("three", match("Persp"))
  T.eq("four", match("-GTD"))
  T.eq("one,two,three", filter("GTD"))
  T.eq("one", match('TIMESTAMP<"<today>"'))
  T.eq("two", match('TIMESTAMP_IA<"<today>"'))
  T.eq("two", match("/IN-PROGRESS"))
  T.eq("one", match("/!-IN-PROGRESS"))
  T.eq("one", match("/TODO-IN-PROGRESS-DONE"))
end)

T.test("group patterns, numbers with a unit and escaped names are matched", function()
  files({ ["a.org"] = table.concat({ "#+TAGS: [ Proj : {P@.+} ]", "* one :P@x:", ":PROPERTIES:", ":SIZE: 12 pages", ":X_Y: q", ":END:", "* two :P@:",
    ":PROPERTIES:", ":SIZE: 9 7", ":END:", "DEADLINE: x", "* three", "DEADLINE: <2026-02-30 Mon>", ":PROPERTIES:", ":SIZE: 0x20", ":END:" }, "\n") })
  T.eq("one", match("Proj"))
  T.eq("one", match("SIZE>10"))
  T.eq("two", match("SIZE=9"))
  T.eq("one,two,three", match("SIZE>=.0"))
  files({ ["a.org"] = "* one\n:PROPERTIES:\n:V: 1h\n:EFFORT: 1h\n:END:" })
  T.eq({ "", "one" }, { match('V="1:00"'), match('EFFORT="1:00"') })
  files({ ["a.org"] = table.concat({ "#+TAGS: [ Proj : {P@.+} ]", "* one :P@x:", ":PROPERTIES:", ":SIZE: 12 pages", ":X_Y: q", ":END:", "* two :P@:",
    ":PROPERTIES:", ":SIZE: 9 7", ":END:", "* three", "DEADLINE: <2026-02-30 Mon>", ":PROPERTIES:", ":SIZE: 0x20", ":END:" }, "\n") })
  T.eq("three", match("SIZE=0"))
  T.eq("one", match('X\\_Y="q"'))
  T.eq("three", match('DEADLINE<"<2026-03-11>"'))
  T.eq("that day is not in the calendar", (select(2, query.match('DEADLINE<"<+99999999999999h>"'))))
end)

T.test("wrong expressions say what is wrong", function()
  T.eq("the expression ends too early", (select(2, query.match("a|"))))
  T.eq("there is nothing before |", (select(2, query.match("|a"))))
  T.eq("write the value of SIZE in quotes", (select(2, query.match("SIZE=x"))))
  T.eq('" is missing in "x', (select(2, query.match('SIZE="x'))))
  T.eq("the pattern {\\(} is not valid", (select(2, query.match("{\\(}"))))
  T.eq("no text was given", (select(2, query.text(" "))))
  T.eq('"never" is not a date', (select(2, query.match('DEADLINE<"<never>"'))))
end)

T.test("text is searched in headings and their own text", function()
  files({ ["a.org"] = "* TODO Apple pie\nbake Ähnlich it\n** child\nsugar\n* DONE plum\napple" })
  T.eq("Apple pie,plum", search("apple"))
  T.eq("Apple pie", search("ähnlich"))
  T.eq("Apple pie", search("+apple -plum"))
  T.eq("Apple pie", search('+"apple pie"'))
  T.eq("Apple pie,plum", search("{^apple\\|bake}"))
  T.eq("Apple pie", search("!apple"))
  T.eq("child", search("sugar"))
  files({ ["a.org"] = "* one\nbake an apple\n  pie today\n* two\nan apple  pie\n* three\napple pie" })
  T.eq("one,two,three", search("apple  pie"))
  T.eq("three", search('+"apple pie"'))
end)

T.test("filters take categories, tags and patterns", function()
  files({ ["a.org"] = "* one :x:\n* two :x:y:\n#+CATEGORY: k", ["my-b.org"] = "* three :x:\n* four\n:PROPERTIES:\n:CATEGORY: own\n:END:\n** five" })
  T.eq("one,two,three", filter("x"))
  T.eq("one,three", filter("+x-y"))
  T.eq("three", filter('"my-b"'))
  T.eq("four,five", filter("own"))
  T.eq("two", filter("x/tw/"))
  T.eq("one,three", filter("x-/tw/"))
  T.eq('" is missing in "work', (select(2, query.filter('"work'))))
  files({ ["a.org"] = "* one\n:PROPERTIES:\n:CATEGORY: a/b\n:END:\n* two" })
  T.eq("one", filter('"a/b"'))
  T.eq("two", filter('-"a/b"'))
  files({ ["a.org"] = "* one :x:\n* two :x:y:\n#+CATEGORY: k", ["my-b.org"] = "* three :x:\n* four\n:PROPERTIES:\n:CATEGORY: own\n:END:\n** five" })
  T.eq("one,two,three,four,five", filter(""))
end)

T.test("archived and commented headings are left out", function()
  files({ ["a.org"] = "* one\n* two :ARCHIVE:\n** three\n* COMMENT four\n** five\n* six" })
  T.eq("one,six", titles(query.records({})))
  T.eq("one,two,three,six", titles(query.records({ archives = true })))
end)

T.test("tags are inherited as configured", function()
  files({ ["a.org"] = "* one :x:y:\n** two :z:" }, { own_tags = { "x" } })
  T.eq({ { "x", "y" }, { "y", "z" } }, vim.tbl_map(function(record) return record.tags end, query.records({})))
  setup({ inherit_tags = false })
  local ready
  index.refresh(function() ready = true end)
  vim.wait(3000, function() return ready end, 1)
  T.eq({ { "x", "y" }, { "z" } }, vim.tbl_map(function(record) return record.tags end, query.records({})))
end)

local TODAY = date.day_number(2026, 3, 11)
local function plan(text, first, length, more)
  files({ ["a.org"] = text })
  local options = vim.tbl_extend("force", { today = TODAY, warning_days = 14, repeats = true, skip_done_deadline = false, skip_done_scheduled = false,
    log = false }, more or {})
  local out = {}
  for _, place in ipairs(days.build(query.records({}), TODAY + first, length, options)) do
    for _, item in ipairs(place.items) do
      local time = item.first and ("%d-%s"):format(item.first / 60, item.last and item.last / 60 or "") or ""
      out[#out + 1] = vim.trim(("%d %s %d %s %s"):format(place.day - TODAY, item.kind, item.offset, time, item.parts and item.part .. "/" .. item.parts or ""))
    end
  end
  return out
end

T.test("deadlines warn, are due and are late", function()
  T.eq({ "0 deadline 6", "-6 deadline 0" }, vim.fn.reverse(plan("* a\nDEADLINE: <2026-03-05 Thu>", -7, 14)))
  T.eq({ "0 deadline -9", "9 deadline 0" }, plan("* a\nDEADLINE: <2026-03-20 Fri>", 0, 14))
  T.eq({ "9 deadline 0" }, plan("* a\nDEADLINE: <2026-03-20 Fri -3d>", 0, 14))
  T.eq({ "9 deadline 0" }, plan("* DONE a\nDEADLINE: <2026-03-20 Fri>", 0, 14))
  T.eq({}, plan("* DONE a\nDEADLINE: <2026-03-20 Fri>", 0, 14, { skip_done_deadline = true }))
  T.eq({ "0 deadline 0 10-" }, plan("* a\nDEADLINE: <2026-03-11 Wed 10:00>", 0, 3))
end)

T.test("starts stay until done and wait for their delay", function()
  T.eq({ "-1 scheduled 0", "0 scheduled 1" }, plan("* a\nSCHEDULED: <2026-03-10 Tue>", -2, 5))
  T.eq({}, plan("* a\nSCHEDULED: <2026-03-10 Tue -3d>", -2, 5))
  T.eq({ "0 scheduled 3" }, plan("* a\nSCHEDULED: <2026-03-08 Sun -3d>", -4, 8))
  T.eq({ "-1 scheduled 0" }, plan("* DONE a\nSCHEDULED: <2026-03-10 Tue>", -2, 5))
end)

T.test("repeats come on their days", function()
  local weekly = "* a\n<2026-03-04 Wed 10:00-11:00 +1w>"
  T.eq({ "-7 date 0 10-11", "0 date 0 10-11", "7 date 0 10-11" }, plan(weekly, -8, 17))
  T.eq({ "-7 date 0 10-11", "0 date 0 10-11" }, plan(weekly, -8, 17, { repeats = false }))
  T.eq({ "7 date 0 10-11" }, plan(weekly, 1, 30, { repeats = "next" }))
  T.eq({ "7 date 0 10-11", "14 date 0 10-11" }, plan(weekly, 1, 30, { repeats = 2 }))
  T.eq({ "2 date 0" }, plan("* a\n<2026-03-13 Fri +1w>", 0, 30, { repeats = "next" }))
  T.eq({ "2 date 0" }, plan("* a\n<2026-03-13 Fri +1w>", 0, 30, { repeats = false }))
  T.eq({ "20 date 0", "51 date 0" }, plan("* a\n<2025-12-31 Wed +1m>", 20, 40))
  T.eq({ "0 date 0", "365 date 0" }, plan("* a\n<2020-03-11 Wed +1y>", 0, 366))
  T.eq({ "0 deadline 2", "5 deadline 0", "12 deadline 0" }, plan("* a\nDEADLINE: <2026-03-09 Mon +1w>", 0, 14))
  T.eq({ "1 date 0 1-" }, plan("* a\n<2026-03-10 Tue 23:00 +26h>", 0, 2))
end)

T.test("repeats between the written date and today are not shown again", function()
  T.eq({ "-9 deadline 0", "0 deadline 9", "5 deadline 0" }, plan("* a\nDEADLINE: <2026-03-02 Mon +1w>", -10, 17))
end)

T.test("ranges cover each day", function()
  T.eq({ "-1 date 0  1/3", "0 date 0  2/3", "1 date 0  3/3" }, plan("* a\n<2026-03-10 Tue>--<2026-03-12 Thu>", -5, 10))
  T.eq({ "0 date 0 9-10" }, plan("* a\n<2026-03-11 Wed 9:00>--<2026-03-11 Wed 10:00>", 0, 3))
end)

T.test("only real active dates count", function()
  T.eq({}, plan("* a\n[2026-03-11 Wed]\n#+begin_src x\n<2026-03-11 Wed>\n#+end_src\n=<2026-03-11 Wed>=\n# <2026-03-11 Wed>", 0, 2))
  T.eq({ "0 date 0", "0 date 0", "0 date 0" }, plan("* a <2026-03-11 Wed>\n- x <2026-03-11 Wed>\n| <2026-03-11 Wed> |", 0, 2))
end)

T.test("dates in captions, drawers and lines that look like planning count", function()
  local day = "<2026-03-11 Wed>"
  T.eq({ "0 date 0" }, plan("* a\ntext\n\nDeadline: " .. day, 0, 2))
  T.eq({ "0 date 0" }, plan("* a\ntext\nDEADLINE: " .. day, 0, 2))
  T.eq({ "0 date 0" }, plan("* a\nCLOSED: [2026-03-01 Sun]\nDeadline: " .. day .. " pay", 0, 2))
  T.eq({ "0 date 0" }, plan("* a\n:PROPERTIES:\n:X: " .. day .. "\n:END:", 0, 2))
  T.eq({ "0 date 0" }, plan("* a\n#+CAPTION: x " .. day .. "\n| a |", 0, 2))
  T.eq({ "0 deadline 0" }, plan("* a\nDEADLINE: " .. day, 0, 2))
  T.eq({ "0 date 0" }, plan("* a\nDUE: " .. day, 0, 2))
  T.eq({ "0 clock 0 10-11" }, plan("* a\nCLOCK: [2026-03-11 Wed 10:00]--[2026-03-11 Wed 11:00] =>  1:00", 0, 2, { log = true }))
end)

T.test("planning ranges run until their last day", function()
  T.eq({ "0 scheduled 0  1/3", "1 scheduled 0  2/3", "2 scheduled 0  3/3" }, plan("* a\nSCHEDULED: <2026-03-11 Wed>--<2026-03-13 Fri>", 0, 5))
  T.eq({ "0 deadline 0  7/16", "1 deadline 0  8/16" }, plan("* a\nDEADLINE: <2026-03-05 Thu>--<2026-03-20 Fri>", 0, 2))
  T.eq({ "0 deadline 2" }, plan("* a\nDEADLINE: <2026-03-05 Thu>--<2026-03-09 Mon>", 0, 2))
  T.eq({ "0 deadline 0  1/2", "1 deadline 0  2/2", "7 deadline 0  1/2", "8 deadline 0  2/2" },
    plan("* a\nDEADLINE: <2026-03-11 Wed +1w>--<2026-03-12 Thu +1w>", 0, 10))
  T.eq({ "0 scheduled 0  2/2", "6 scheduled 0  1/2" }, plan("* a\nSCHEDULED: <2026-03-10 Tue +1w>--<2026-03-11 Wed +1w>", 0, 7))
end)

T.test("days and times that do not exist are still shown", function()
  T.eq({ "-9 scheduled 0", "0 scheduled 9" }, plan("* a\nSCHEDULED: <2026-02-30 Mon>", -12, 14))
  T.eq({ "0 date 0" }, plan("* a\n<2026-03-11 Wed 25:00>", 0, 2))
end)

T.test("a delay in months is counted in whole days", function()
  T.eq({ "0 scheduled 30" }, plan("* a\nSCHEDULED: <2026-02-09 Mon -1m>", 0, 1))
  T.eq({ "1 scheduled 0  3/4", "2 scheduled 0  4/4" }, plan("* a\nSCHEDULED: <2026-03-10 Tue -2d>--<2026-03-13 Fri>", -2, 8))
  T.eq({ "8 scheduled 0" }, plan("* a\nSCHEDULED: <2026-03-05 Thu +1w -10d>", 0, 9))
end)

T.test("efforts are sorted by their length", function()
  local out = {}
  for _, each in ipairs({ { "e1", "1:00" }, { "e2", "30min" }, { "e3", "1d 0:10" }, { "e4", "0:45" }, { "e5", "1:30:20" } }) do
    out[#out + 1] = ("* %s\n:PROPERTIES:\n:EFFORT: %s\n:END:"):format(each[1], each[2])
  end
  files({ ["a.org"] = table.concat(out, "\n") })
  local items = vim.tbl_map(function(record) return { record = record } end, query.records({}))
  T.eq("e2,e4,e1,e5,e3", titles(vim.tbl_map(function(item) return item.record end, days.sort(items, { "effort-up" }))))
end)

T.test("finished work and clocks are shown on request", function()
  local text = "* DONE a\nCLOSED: [2026-03-11 Wed 09:00]\n:LOGBOOK:\nCLOCK: [2026-03-10 Tue 10:00]--[2026-03-10 Tue 11:30] =>  1:30\n:END:"
  T.eq({}, plan(text, -2, 4))
  T.eq({ "-1 clock 0 10-11.5", "0 closed 0 9-" }, plan(text, -2, 4, { log = true }))
  local setup_text = { today = TODAY, warning_days = 14, repeats = true, log = false }
  T.eq({ 0, 1, 0 }, vim.tbl_map(function(place) return place.finished end, days.build(query.records({}), TODAY - 1, 3, setup_text)))
end)

T.test("items are sorted by several rules", function()
  files({ ["a.org"] = "* TODO [#C] b :z:\n* TODO [#A] a\n* TODO c\n* NEXT [#A] d :y:" }, { todo = "TODO NEXT | DONE" })
  local function sorted(...)
    local items = vim.tbl_map(function(record) return { record = record, kind = "tasks", offset = 0 } end, query.records({}))
    return titles(vim.tbl_map(function(item) return item.record end, days.sort(items, { ... })))
  end
  T.eq("a,d,c,b", sorted("priority-down"))
  T.eq("d,a,c,b", sorted("priority-down", "title-down"))
  T.eq("d,b,a,c", sorted("state-down", "tags-down"))
  T.eq("d,b,a,c", sorted("tags-up"))
  T.eq("b,a,c,d", sorted())
end)

T.test("the settings of views are checked", function()
  local function problem(options)
    local ok, err = pcall(config.setup, options)
    return not ok and err:gsub("^straps%-org: ", "") or nil
  end
  T.eq("agenda.span must be day, week, month, year or a number of days", problem({ agenda = { span = "decade" } }))
  T.eq("unknown option agenda.x", problem({ agenda = { x = 1 } }))
  T.eq("views.a part 1: type must be agenda, tasks, match, search or agents", problem({ views = { a = { type = "x" } } }))
  T.eq("views.a part 2: match: the expression ends too early", problem({ views = { a = { parts = { { type = "agenda" }, { type = "tasks", match = "a|" } } } } }))
  T.eq("views.a part 1: sort: up is not a sort rule", problem({ views = { a = { type = "tasks", sort = { "up" } } } }))
  T.eq("views.a part 1: unknown field bogus", problem({ views = { a = { bogus = 1, parts = { { type = "tasks" } } } } }))
  T.eq(nil, problem({ views = { a = { type = "agenda", span = "day", about = "x", files = { "~/x.org" }, without = { deadline = "far" } } } }))
end)
