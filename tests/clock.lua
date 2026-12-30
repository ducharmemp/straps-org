vim.env.TZ = ("AAA%d"):format(tonumber(os.date("!%H")) - 12)

local T = ...
local config, date, parse = require("straps-org.config"), require("straps-org.date"), require("straps-org.parse")
local clock, report = require("straps-org.clock"), require("straps-org.report")
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T)
local child, test = H.child, H.test

local NOW = { year = 2026, month = 12, day = 26, hour = 18, minute = 42 }
local SAMPLE = [==[
* Project
** Alpha
:LOGBOOK:
CLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:30] =>  1:30
CLOCK: [2026-12-20 Sun 10:00]--[2026-12-20 Sun 10:20] =>  0:20
:END:
*** Deep [[https://x.y][link]] :tag:
CLOCK: [2026-12-26 Sat 12:00]--[2026-12-26 Sat 12:45] =>  0:45
** Beta
CLOCK: =>  0:15
* Other
CLOCK: [2026-12-25 Fri 23:30]--[2026-12-26 Sat 00:30] =>  1:00]==]

local function entry(text)
  local lines = vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  return { path = "/x/a.org", outline = parse.outline(lines, settings), settings = settings }
end

local function made(options, text, heading)
  local here = entry(text or SAMPLE)
  here.heading = here.outline.headings[heading or 1]
  local out, problem = report.table(options, here, NOW)
  return out and table.concat(out, "\n") or "refused: " .. problem, problem
end

local function ago(minutes)
  local second = tonumber(os.date("%S"))
  if second >= 50 then vim.wait((61 - second) * 1000) end
  return os.date("[%Y-%m-%d %a %H:%M]", os.time() - minutes * 60)
end

T.test("a clock line is read with its time", function()
  local function minutes(line)
    local found = date.clock(line)
    return found and { found.minutes or false, found.running or false } or false
  end
  T.eq({ 90, false }, minutes("CLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:30] =>  9:99"))
  T.eq({ false, true }, minutes("  clock: [2026-12-26 Sat 10:00]"))
  T.eq({ false, false }, minutes("CLOCK: [2026-12-26 Sat 10:00] x"))
  T.eq({ 75, false }, minutes("CLOCK: =>  1:15"))
  T.eq({ false, false }, minutes("CLOCK: [2026-12-26 Sat 12:00]--[2026-12-26 Sat 11:00]"))
  T.eq({ false, false }, { minutes("CLOCK: soon"), minutes("x CLOCK: [2026-12-26 Sat 10:00]") })
end)

T.test("a clock table has the rows that Emacs writes", function()
  T.eq([[
#+CAPTION: Clock summary at [2026-12-26 Sat 18:42]
| Headline     |   Time |      |
|--------------+--------+------|
| *Total time* | *3:50* |      |
|--------------+--------+------|
| Project      |   2:50 |      |
| \_  Alpha    |        | 2:35 |
| \_  Beta     |        | 0:15 |
| Other        |   1:00 |      |]], made(":scope file :maxlevel 2"))
  T.eq([[

Daily report: [2026-12-25 Fri]
| Headline     | Time   |
|--------------+--------|
| *Total time* | *0:00* |

Daily report: [2026-12-26 Sat]
| Headline     |   Time |
|--------------+--------|
| *Total time* | *0:45* |
|--------------+--------|
| Project      |   0:45 |
| \_  Alpha    |   0:45 |]], made(':scope file :match "tag" :compact t :step day :tstart "2026-12-25" :tend "2026-12-27"'))
end)

T.test("a clock table counts only the part of a clock inside its period", function()
  local text = made(":block 2026-12-26 :maxlevel 1 :formula %")
  T.eq(true, text:find("for Saturday, December 26, 2026.", 1, true) ~= nil)
  T.eq({ "| Project      |   2:15 |  81.8 |", "| Other        |   0:30 |  18.2 |" }, { text:match("| Project[^\n]*"), text:match("| Other[^\n]*") })
end)

T.test("a clock table takes a subtree, tags, properties and links", function()
  T.eq({ true, false }, { made(":scope subtree", nil, 5):find("*1:00*", 1, true) ~= nil, made(":scope subtree", nil, 5):find("Project", 1, true) ~= nil })
  T.eq(true, made(":scope tree1", nil, 3):find("Beta", 1, true) ~= nil)
  T.eq(true, made(":maxlevel 3 :tags t"):find("| tag  | \\_    Deep link", 1, true) ~= nil)
  T.eq(true, made(":maxlevel 3 :link t"):find("[[*Deep \\[\\[https://x.y\\]\\[link\\]\\]][Deep link]]", 1, true) ~= nil)
  T.eq(true, made(':properties ("Owner")', "* A\n:PROPERTIES:\n:OWNER: me|you\n:END:\nCLOCK: => 1:00"):find("| me\\vert{}you | A", 1, true) ~= nil)
end)

T.test("a clock table says what it cannot do", function()
  T.eq(":block soon is not a period. Use today, thisweek, lastmonth-1, 2026, 2026-12, 2026-W52 or a date", select(2, made(":block soon")))
  T.eq(":step needs a :block, or :tstart and :tend", select(2, made(":step day")))
  T.eq("not used: narrow, sort", select(2, made(":narrow 40! :sort (1 . ?a) :maxlevel 1")))
  T.eq(":scope x is not known. Use file, subtree, tree, agenda or a list of files", select(2, made(":scope x")))
end)

T.test("periods are named by words, dates, weeks and quarters", function()
  local today = date.day_number(2026, 12, 26)
  local function span(text)
    local first, stop, name = report.block(text, today, 1)
    local function shown(day) return day and ("%d-%02d-%02d"):format(date.from_day_number(day)) or "-" end
    return shown(first) .. " " .. shown(stop) .. " " .. name
  end
  for text, expected in pairs({
    today = "2026-12-26 2026-12-27 Saturday, December 26, 2026", ["today-26"] = "2026-11-30 2026-12-01 Monday, November 30, 2026",
    thisweek = "2026-12-21 2026-12-28 week 2026-W52", ["lastweek-1"] = "2026-12-07 2026-12-14 week 2026-W50",
    lastmonth = "2026-11-01 2026-12-01 November 2026", ["thismonth+1"] = "2027-01-01 2027-02-01 January 2027",
    thisquarter = "2026-10-01 2027-01-01 quarter 4 of 2026", lastyear = "2025-01-01 2026-01-01 the year 2025",
    ["2027-W01"] = "2027-01-04 2027-01-11 week 2027-W01", ["2026-W53"] = "2026-12-28 2027-01-04 week 2026-W53",
    ["2026-Q1"] = "2026-01-01 2026-04-01 quarter 1 of 2026", ["2026-02"] = "2026-02-01 2026-03-01 February 2026",
    untilnow = "- 2026-12-27 all time until now",
  }) do T.eq(expected, span(text)) end
end)

T.test("time is added up the tree and blocks do not count", function()
  local outline = entry("* A\n** B\nCLOCK: => 1:00\n#+begin_example\nCLOCK: => 5:00\n#+end_example\n** C\nCLOCK: => 0:30").outline
  local function worked(index) return (clock.worked(outline, outline.headings[index])) end
  T.eq({ 90, 60, 30 }, { worked(1), worked(2), worked(3) })
  T.eq({ "━━━━●╌╌╌", "━━━━━━━╳", "●╌╌╌╌╌╌╌" }, { clock.bar(60, 120), clock.bar(130, 120), clock.bar(0, 120) })
end)

local function open_rows(outline)
  local scanned, logged = {}, {}
  for _, each in ipairs(clock.scan(outline).clocks) do if each.running then scanned[#scanned + 1] = each.row end end
  local places = vim.list_extend({ false }, outline.headings)
  for _, heading in ipairs(places) do
    for _, each in ipairs(require("straps-org.logbook").open_clocks(outline, parse.section(outline, heading or nil))) do
      if each.start.valid then logged[#logged + 1] = each.row end
    end
  end
  return scanned, logged
end

T.test("the same text is scanned like a new one after each change of the settings", function()
  local zone, folder = vim.env.TZ, vim.fn.tempname()
  local text = "* TODO A\n:LOGBOOK:\nCLOCK: [2026-03-28 Sat 12:00]--[2026-03-29 Sun 12:00] => 24:00\nCLOCK: [2026-12-26 Sat 09:00]\n:END:\n:CLOCKS:\n"
    .. "CLOCK: [2026-12-26 Sat 08:00]\n:END:\n* WAIT B\nCLOCK: [2026-10-25 Sun 00:00]--[2026-10-25 Sun 05:00]"
  local function read(name)
    package.loaded["straps-org.clock"] = nil
    local fresh = require("straps-org.clock").scan(entry(text).outline)
    package.loaded["straps-org.clock"] = clock
    local found = clock.scan(entry(text).outline)
    T.eq({ name, fresh.clocks, fresh.running, fresh.total }, { name, found.clocks, found.running, found.total })
    return found.total[1]
  end
  local minutes = {}
  local kept = entry(text).outline
  for _, name in ipairs({ "UTC0", "CET-1CEST,M3.5.0,M10.5.0/3", "UTC0" }) do
    vim.env.TZ = name
    minutes[#minutes + 1] = read(name)
    minutes[#minutes + 1] = clock.scan(kept).total[1]
  end
  vim.env.TZ = zone
  T.eq({ 1440, 1440, 1380, 1380, 1440, 1440 }, minutes)
  for _, options in ipairs({ { log_drawer = "CLOCKS" }, { todo = { "TODO WAIT | DONE" } }, { files = { folder .. "/other" } }, { usage_properties = { "R", "I", "O" } }, {} }) do
    config.setup(vim.tbl_extend("force", { files = { folder }, notes = folder .. "/notes.org", notebooks = folder .. "/books" }, options))
    read(vim.inspect(options))
  end
end)

T.test("the kept sections do not grow without limit", function()
  local body = ("x"):rep(100000)
  local function used()
    collectgarbage()
    collectgarbage()
    return collectgarbage("count") / 1024
  end
  local before = used()
  for each = 1, 400 do clock.scan(entry("* A " .. each .. "\nCLOCK: [2026-12-26 Sat 09:00]\n" .. body).outline) end
  T.eq(true, used() - before < 20, ("%.1f MB more"):format(used() - before))
end)

T.test("the clock and the logbook find the same open lines", function()
  local open = "CLOCK: [2026-12-26 Sat 09:00]"
  for _, case in ipairs({
    { "* A\n:LOGBOOK:\n#+begin_example\n" .. open .. "\n:END:\ntext\n#+end_example", { 3 } },
    { "* A\n#+begin_example\n:LOGBOOK:\n" .. open .. "\n:END:\n#+end_example", {} },
    { "#+begin_src x\n" .. open .. "\n#+end_src\n" .. open .. "\n* A\n#+begin_verse\n" .. open .. "\n#+end_verse\n- x\n  " .. open, { 3, 9 } },
    { "* A\nCLOCK: [2026-02-31 Tue 09:00]\n" .. open .. " x\n\\begin{a}\n" .. open .. "\n\\end{a}", {} },
  }) do
    local scanned, logged = open_rows(entry(case[1]).outline)
    T.eq({ case[2], case[2] }, { scanned, logged })
  end
  local closed = open .. "--[2026-12-26 Sat 10:00] =>  1:00"
  T.eq(1, #clock.scan(entry("* A\n#+begin_verse\n" .. closed .. "\n#+end_verse\n\\begin{a}\n" .. closed .. "\n\\end{a}\n" .. closed).outline).clocks)
  local function without_time(outline)
    return vim.tbl_filter(function(each) return not each.running and not each.minutes end, clock.scan(outline).clocks)
  end
  local parts = { open .. "--[2026-12-26 Sat 08:00]", "CLOCK: [2026-02-31 Tue 09:00]", open, "  " .. open, "\t" .. open:lower(), ":LOGBOOK:", ":END:", "#+begin_example", "#+end_example", "#+BEGIN_SRC x", "#+end_src", "- item",
    "  - deep", "text", "", "* H", "** H", "\\begin{a}", "\\end{a}", "#+begin_quote", "#+end_quote", ":PROPERTIES:", ":ID: x", "#+begin: x", "#+end:",
    "[fn:1] note", "#+caption: x", ": fixed", "| a |", "CLOCK: [2026-12-25 Fri 09:00]--[2026-12-25 Fri 10:00] =>  1:00", open .. " x", "# note", "#+begin_verse",
    "#+end_verse", "#+begin_comment", "#+end_comment" }
  local seed, found, literal = 7, 0, 0
  local function pick()
    seed = (seed * 16807) % 2147483647
    return parts[seed % #parts + 1]
  end
  for _ = 1, 4000 do
    local lines = {}
    for position = 1, 14 do lines[position] = pick() end
    local text = table.concat(lines, "\n")
    local outline = entry(text).outline
    local scanned, logged = open_rows(outline)
    T.eq({ text, logged, {} }, { text, scanned, without_time(outline) })
    local all = vim.tbl_filter(function(line) return (date.clock(line) or {}).running end, lines)
    found, literal = found + #logged, literal + #all - #logged
  end
  T.eq({ true, true }, { found > 2000, literal > 100 }, found .. " and " .. literal)
end)

test("the clock starts, stops the one before, and stops", function()
  H.begin({ ["a.org"] = "* TODO One\n* TODO Two", ["b.org"] = "* Three\nCLOCK: " .. ago(65) }, "{ clock = { state = 'DOING' }, todo = { 'TODO DOING | DONE' } }")
  child.lua([[
    _G.events = {}
    vim.api.nvim_create_autocmd("User", { pattern = "StrapsOrgClock", callback = function(event)
      table.insert(_G.events, event.data.kind .. " " .. event.data.title)
    end })
  ]])
  H.edit("a.org")
  child.keys(",wi")
  T.eq(true, H.get("b.org"):find("=>  1:05", 1, true) ~= nil)
  T.eq(true, child.text():find("^%* DOING One\n:LOGBOOK:\nCLOCK: %[[^%]]+%]\n:END:\n%* TODO Two$") ~= nil)
  child.at(#child.lines())
  child.keys(",wi")
  T.eq(true, child.text():find("%] =>  0:00\n:END:\n%* DOING Two\n:LOGBOOK:\nCLOCK: %[[^%]]+%]\n:END:$") ~= nil)
  child.keys(",wi")
  T.eq(true, vim.tbl_contains(child.notices(), "Org: the clock is already running here"))
  child.at(1)
  child.keys(",wo")
  T.eq(2, select(2, child.text():gsub("=>  0:00", "")))
  T.eq({ "in One", "out Three", "out One", "in Two", "out Two" }, child.lua("return _G.events"))
  T.eq({ "Org: worked 0:00 on Two, 1:05 today" }, os.date("*t").hour >= 2 and child.notices() or { "Org: worked 0:00 on Two, 1:05 today" })
end)

test("the clock is dropped, found again and started on the last heading", function()
  H.begin({ ["a.org"] = "* One\nCLOCK: [2026-01-02 Fri 10:00]--[2026-01-02 Fri 11:00] =>  1:00\n* Two\nCLOCK: " .. ago(5), ["b.org"] = "x" })
  H.edit("b.org")
  child.keys(",wj")
  T.eq({ "a.org", 3 }, { H.name(), child.cursor()[1] })
  child.keys(",wq")
  T.eq(false, H.has(ago(5):sub(1, 11)))
  child.keys(",wj")
  T.eq(1, child.cursor()[1])
  child.keys(",wl")
  T.eq(true, child.text():find("^%* One\n:LOGBOOK:\nCLOCK: %[[^%]]+%]\n:END:\nCLOCK: %[2026%-01%-02") ~= nil)
  child.keys(",wo")
  child.notices()
  child.keys(",wo")
  T.eq({ "Org: no clock is running" }, child.notices())
end)

test("a note is written with the clock and the planned time is checked", function()
  H.begin({ ["a.org"] = "* One\nCLOCK: " .. ago(30) }, "{ clock = { note = true } }")
  H.edit("a.org")
  H.answer("fixed it", "soon", "1:30")
  child.keys(",wo")
  T.eq(true, child.text():find("=>  0:30\n- fixed it", 1, true) ~= nil)
  child.notices()
  child.keys(",we")
  T.eq({ "Org: write the time as 1:30, 90min or 2h" }, child.notices())
  child.keys(",we")
  T.eq(true, H.has(":EFFORT:   1:30") or H.has(":EFFORT: 1:30"))
  T.eq(true, H.shown("◷ 0:30/1:30"))
end)

test("a heading shows the time below it and the status names the running clock", function()
  H.begin({ ["a.org"] = "* One\n:PROPERTIES:\n:EFFORT: 2:00\n:END:\nCLOCK: => 0:30\n** Two\nCLOCK: " .. ago(30) })
  H.edit("a.org")
  T.eq(true, H.shown("◷ 1:00/2:00") and H.shown("● 0:30"))
  T.eq("● 0:30 Two", child.lua("return require('straps-org.clock').status()"))
  child.lua("vim.api.nvim_buf_set_lines(0, 6, 7, true, {})")
  H.settle(1050)
  T.eq("", child.lua("return require('straps-org.clock').status()"))
end)

local EVERYWHERE = [==[
* All
CLOCK: [2026-12-26 Sat 18:00]
** Plain
CLOCK: [2026-12-26 Sat 08:00]--[2026-12-26 Sat 09:00] =>  1:00
** Old :ARCHIVE:
CLOCK: [2026-12-26 Sat 09:00]--[2026-12-26 Sat 11:00] =>  2:00
** COMMENT Off
CLOCK: [2026-12-26 Sat 11:00]--[2026-12-26 Sat 15:00] =>  4:00
*** Child
CLOCK: [2026-12-26 Sat 15:00]--[2026-12-26 Sat 16:00] =>  1:00
CLOCK: [2026-12-26 Sat 16:00]
* Tables
#+BEGIN: clocktable :scope file :maxlevel 1
#+END:
#+BEGIN: columnview :id global :format "%ITEM %CLOCKSUM %CLOCKSUM_T"
#+END:]==]

local function at_time(hour, minute)
  child.lua([[
    _G.real_date = _G.real_date or os.date
    local fixed = os.time({ year = 2026, month = 12, day = 26, hour = (...), min = select(2, ...), sec = 0 })
    os.date = function(format, time) return _G.real_date(format, time or fixed) end
  ]], hour, minute)
end

local function with_time(name, body)
  test(name, function()
    at_time(18, 30)
    local ok, problem = xpcall(body, debug.traceback)
    child.lua("os.date = _G.real_date")
    if not ok then error(problem, 0) end
  end)
end

local function line_with(text)
  for row, line in ipairs(child.lines()) do if line:find(text, 1, true) then return row, line end end
  return nil, ""
end

with_time("every place counts archived headings and running clocks, and no headings with COMMENT", function()
  H.begin({ ["a.org"] = EVERYWHERE })
  H.edit("a.org")
  local got = { status = child.lua("return require('straps-org.clock').status()"), strap = table.concat(child.screen(), "\n"):match(" All [^\n]-● (%d+:%d%d)") }
  got.hover = child.lua([[
    return vim.lsp.buf_request_sync(0, "textDocument/hover", { textDocument = { uri = require("straps-org.uri").from_buf(0) },
      position = { line = 0, character = 3 } }, 3000)
  ]])
  got.hover = vim.inspect(got.hover):match("Worked%*%* (%d+:%d%d)")
  local function tables()
    for _, name in ipairs({ "clocktable", "columnview" }) do
      child.at((line_with("#+BEGIN: " .. name)))
      child.keys(",u")
    end
    return { select(2, line_with("*Total time*")):match("%d+:%d%d"), select(2, line_with("| All ")):match("%d+:%d%d"),
      child.text():match("| All +| +(%d+:%d%d) | +(%d+:%d%d) |") }
  end
  got.tables = tables()
  at_time(18, 40)
  H.settle()
  got.kept = select(2, line_with("*Total time*")):match("%d+:%d%d")
  got.later = tables()
  at_time(18, 30)
  child.keys(":silent write<CR>:Org agenda day<CR>")
  child.keys("R")
  got.timeline = select(2, line_with("Worked")):match("%d+:%d%d")
  got.shows = { (line_with("  Old")) ~= nil, (line_with("Child")) ~= nil }
  H.edit("a.org")
  child.notices()
  child.keys(",wo")
  got.message = child.notices()
  T.eq({ status = "● 3:30 All", strap = "3:30", hover = "3:30", tables = { "3:30", "3:30", "3:30", "3:30" }, kept = "3:30",
    later = { "3:40", "3:40", "3:40", "3:40" }, timeline = "3:30", shows = { true, false },
    message = { "Org: worked 0:30 on All, 3:30 today" } }, got)
end)

with_time("the agenda shows the time of an archive file only together with archives, and an archived heading only in the time", function()
  local function clocked(title, hours)
    return ("* TODO %s\nSCHEDULED: <2026-12-26 Sat>\nCLOCK: [2026-12-26 Sat 08:00]--[2026-12-26 Sat %02d:00] =>  %d:00"):format(title, 8 + hours, hours)
  end
  H.begin({ ["a.org"] = clocked("Here", 1) .. "\n" .. clocked("Old :ARCHIVE:", 2), ["a.org_archive"] = clocked("Away", 4) },
    "{ files = { vim.fn.getcwd(), vim.fn.getcwd() .. '/*.org_archive' } }")
  child.keys(":Org agenda day<CR>")
  local function seen()
    local worked, text = line_with("Worked")
    local before = table.concat(vim.list_slice(child.lines(), 1, (worked or 1e6) - 1), "\n")
    return { text:match("%d+:%d%d") or "", before:find("Here", 1, true) ~= nil, before:find("Old", 1, true) ~= nil }
  end
  local got = { seen() }
  child.keys("R")
  got[2] = seen()
  child.keys("va")
  got[3] = seen()
  T.eq({ { "", true, false }, { "3:00", true, false }, { "7:00", true, true } }, got)
end)

test("a moved date and the update key change the total", function()
  local line = "CLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:00] =>  1:00"
  H.begin({ ["a.org"] = "* A\n" .. line .. "\n" .. line .. "\ntext" })
  H.edit("a.org", 2, line:find("11:00", 1, true) - 1)
  child.keys("2<C-a>")
  T.eq("CLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 13:00] =>  3:00", child.lines()[2])
  child.keys("u")
  T.eq(line, child.lines()[2])
  child.at(3, 9)
  child.keys("<C-x>")
  T.eq("=> 8761:00", child.lines()[3]:match("=>.*"))
  child.lua("vim.api.nvim_buf_set_lines(0, 2, 3, true, { (...) })", (line:gsub("1:00$", "7:00")))
  child.keys(",u")
  T.eq(line, child.lines()[3])
  child.at(4)
  child.notices()
  child.keys(",u")
  T.eq({ "Org: the cursor is not on a clock line, in a table or in a block" }, child.notices())
end)

test("a finished heading keeps its state when its clock starts", function()
  H.begin({ ["a.org"] = "* DONE One" }, "{ clock = { state = 'DOING' }, todo = { 'TODO DOING | DONE' } }")
  H.edit("a.org")
  child.keys(",wi")
  T.eq({ "* DONE One", ":LOGBOOK:" }, vim.list_slice(child.lines(), 1, 2))
end)

test("the clock of an agent is not yours", function()
  H.begin({ ["a.org"] = "* Agent\n:PROPERTIES:\n:AGENT: a1\n:END:\nCLOCK: " .. ago(5) .. "\n* Me\n* Past\nCLOCK: [2026-01-02 Fri 10:00]--[2026-01-02 Fri 11:00] =>  1:00\n* Agent past\n:PROPERTIES:\n:AGENT: a1\n:END:\nCLOCK: "
    .. ago(1) .. "--" .. ago(0) .. " =>  0:01" })
  H.edit("a.org", 6)
  child.keys(",wj")
  T.eq(7, child.cursor()[1])
  child.at(6)
  child.keys(",wi")
  child.keys(",wo")
  T.eq(true, H.has("CLOCK: " .. ago(5):sub(1, 11)))
  T.eq({ true, true }, { H.has("* Agent\n:PROPERTIES:\n:AGENT: a1\n:END:\nCLOCK: ["), child.text():match("a1\n:END:\nCLOCK: ([^\n]+)"):find("--", 1, true) == nil })
  T.eq({ "Org: worked 0:00 on Me, 0:00 today" }, child.notices())
end)

local function past(name, mark, from, to)
  return ("* %s\n%sCLOCK: %s--%s =>  0:01\n"):format(name, mark and ":PROPERTIES:\n:" .. mark .. ": a1\n:END:\n" or "", ago(from), ago(to))
end

test("a heading that an agent had is not your last one, and your clock on it runs", function()
  H.begin({ ["a.org"] = past("Mine", nil, 9, 8) .. past("Was", "AGENT_LAST", 5, 4) .. past("Is", "AGENT", 3, 2)
    .. "* Me\n* Open\n:PROPERTIES:\n:AGENT_LAST: a1\n:END:\nCLOCK: " .. ago(1) })
  H.edit("a.org", 1)
  T.eq({ "Mine", { "Open" } }, child.lua([=[
    local clock = require("straps-org.clock")
    return { clock.last().heading.title, vim.tbl_map(function(each) return each.heading.title end, clock.running()) }
  ]=]))
end)

test("the time of a heading that an agent had is not in your total", function()
  H.begin({ ["a.org"] = past("Mine", nil, 9, 8) .. past("Was", "AGENT_LAST", 5, 4) .. past("Is", "AGENT", 3, 2) .. "* Me" })
  H.edit("a.org", 13)
  child.keys(",wi")
  child.keys(",wo")
  T.eq({ "Org: worked 0:00 on Me, 0:01 today" }, child.notices())
end)

T.test("an end is the start plus the time that has passed, whatever the wall clock says", function()
  local zone, now, ticks = vim.env.TZ, clock.now, clock.ticks
  local function ended(name, start, seconds, wall)
    vim.env.TZ = name
    os.time()
    clock.now, clock.ticks = function() return start end, function() return 100 end
    local mark = clock.mark()
    mark.second = 30
    clock.ticks = function() return 100 + seconds end
    clock.now = function() return wall or { year = 2020, month = 1, day = 1, hour = 0, minute = 0 } end
    local stop = clock.after(mark)
    return date.format(stop):sub(2, -2) .. " " .. clock.text(date.span(start, stop))
  end
  local function at(month, day, hour, minute) return { year = 2026, month = month, day = day, hour = hour, minute = minute } end
  local got = { ended("UTC", at(12, 26, 10, 0), 29), ended("UTC", at(12, 26, 10, 0), 30), ended("UTC", at(12, 26, 10, 0), -500),
    ended("UTC", at(12, 31, 23, 50), 1800), ended("Europe/Amsterdam", at(10, 25, 2, 50), 1200), ended("Europe/Amsterdam", at(3, 29, 1, 50), 1200) }
  local later = { ended("UTC", at(12, 26, 10, 0), 600, at(12, 26, 9, 10)), ended("UTC", at(12, 26, 10, 0), 600, at(12, 26, 10, 9)),
    ended("UTC", at(12, 26, 10, 0), 600, at(12, 26, 12, 10)) }
  vim.env.TZ, clock.now, clock.ticks = zone, now, ticks
  T.eq({ "2026-12-26 Sat 10:10 0:10", "2026-12-26 Sat 10:10 0:10", "2026-12-26 Sat 12:10 2:10" }, later)
  T.eq({ "2026-12-26 Sat 10:00 0:00", "2026-12-26 Sat 10:01 0:01", "2026-12-26 Sat 10:00 0:00", "2027-01-01 Fri 00:20 0:30",
    "2026-10-25 Sun 03:10 0:20", "2026-03-29 Sun 03:10 0:20" }, got)
end)

T.test("the timeline shows the time of agents with another line than yours, also after a release", function()
  local lines = {}
  local timeline = require("straps-org.timeline")
  local function heading(title, property, hour)
    return ("* %s\n%sCLOCK: [2026-12-26 Sat %d:00]--[2026-12-26 Sat %d:00] =>  2:00\n"):format(title,
      property and (":PROPERTIES:\n:%s: x\n:END:\n"):format(property) or "", hour, hour + 2)
  end
  local here = entry(heading("Mine", nil, 10) .. heading("Is", "AGENT", 12) .. heading("Was", "AGENT_LAST", 14))
  local records = vim.tbl_map(function(each) return { path = here.path, outline = here.outline, heading = each } end, here.outline.headings)
  T.eq(360, timeline.rows(records, date.day_number(2026, 12, 26), 1, 80, function(row)
    lines[#lines + 1] = table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row.chunks))
  end))
  local function kinds(text) return { text:find("━", 1, true) ~= nil, text:find("═", 1, true) ~= nil } end
  local function of(title) return kinds(vim.iter(lines):find(function(line) return line:find(title .. "$") ~= nil end)) end
  T.eq({ { true, true }, { true, false }, { false, true }, { false, true } }, { kinds(lines[2]), of("Mine"), of("Is"), of("Was") })
  local yours, theirs = vim.fn.matchstr(lines[2], "━\\+\\ze═"), vim.fn.matchstr(lines[2], "═\\+")
  T.eq(true, vim.fn.strchars(yours) > 5 and vim.fn.strchars(theirs) > 1.5 * vim.fn.strchars(yours))
end)

T.test("a long timeline has one bar for each day or week, with months, sums and a line of bars for each heading", function()
  local timeline = require("straps-org.timeline")
  local first = date.day_number(2026, 1, 1)
  local function line(day, hour, hours)
    local year, month, number = date.from_day_number(first + day)
    local text = ("%d-%02d-%02d Mon"):format(year, month, number)
    return ("CLOCK: [%s %02d:00]--[%s %02d:00] => %2d:00"):format(text, hour, text, hour + hours, hours)
  end
  local here = entry(table.concat({ "* Top", "** Mine", line(0, 9, 1), line(1, 9, 8), line(14, 9, 4), line(60, 9, 2), line(364, 9, 2),
    "** Cinch", ":PROPERTIES:", ":AGENT: x", ":END:", line(1, 10, 4), "* Late", "CLOCK: [2026-01-03 Sat 23:00]--[2026-01-04 Sun 02:00] =>  3:00" }, "\n"))
  local records = vim.tbl_map(function(each) return { path = here.path, outline = here.outline, heading = each } end, here.outline.headings)
  local function rows(count, width, from)
    local out = {}
    timeline.rows(records, first + (from or 0), count, width, function(row)
      out[#out + 1] = (table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row.chunks)):gsub("%s+$", ""))
    end)
    return out
  end
  local fifteen = rows(15, 80)
  T.eq({ "           Jan", "  you      ▁▁▁███▁▁▁▂▂▂······························▄▄▄  16:00",
    "  agents   ···▄▄▄·······································   4:00", "  each bar is a day, the most is 12:00 on 2 January" },
    vim.list_slice(fifteen, 1, 4))
  T.eq({ "▁█▁▂··········▃", "▁█············▃", "▁█············▄", "·█·············", "··▄█···········" }, vim.tbl_map(function(text)
    return text:match("[^%s]+$")
  end, vim.list_slice(fifteen, 6, 10)))
  local quarter, longer, year = rows(90, 110), rows(91, 110), rows(365, 80)
  T.eq({ "           Jan                            Feb                         Mar", "each bar is a day, the most is 12:00 on 2 January", 90 },
    { quarter[1], vim.trim(quarter[4]), vim.fn.strchars(quarter[2]:match("  you%s+(%S+)")) })
  T.eq({ "each bar is a week, the most is 16:00 from 1 January", 42 }, { vim.trim(longer[4]), vim.fn.strchars(longer[2]:match("  you%s+(%S+)")) })
  T.eq({ "           Jan Feb Mar  Apr May  Jun Jul Aug  Sep Oct Nov  Dec", 53, "█·▃······▂··········································▂" },
    { year[1], vim.fn.strchars(year[2]:match("  you%s+(%S+)")), year[2]:match("  you%s+(%S+)") })
  T.eq({ "each bar is a day, the most is 4:00 on 15 January", "each bar is 4 weeks", "most 20:00 from 1 Jan" },
    { vim.trim(rows(20, 80, 3)[3]), vim.trim(rows(365, 40)[4]), vim.trim(rows(365, 40)[5]) })
  T.eq({ "each bar is 4 weeks", "most 20:00 from 1 Jan 2026" }, { vim.trim(rows(400, 40)[4]), vim.trim(rows(400, 40)[5]) })
  T.eq("each bar is a week, the most is 16:00 from 1 January 2026", vim.trim(rows(400, 80)[4]))
  T.eq({}, vim.tbl_filter(function(text) return vim.fn.strdisplaywidth(text) > 40 end, vim.list_slice(rows(400, 40), 1, 5)))
  T.eq(nil, table.concat(rows(15, 30), "\n"):match("each bar"))
  T.eq("each bar is a week, the most is 16:00 from 1 January", vim.trim(rows(91, 130)[4]))
  T.eq("           Jan" .. (" "):rep(27) .. "Mar", (rows(90, 110, 29)[1]:gsub("%s+Apr.*", "")))
  for _, text in ipairs(vim.list_extend(vim.list_extend(vim.list_slice(fifteen), rows(31, 60)), rows(365, 60))) do
    assert(vim.fn.strdisplaywidth(text) <= 80)
  end
  T.eq({}, vim.tbl_filter(function(text) return vim.fn.strdisplaywidth(text) > 60 end, rows(365, 60)))
  T.eq(-1, vim.fn.match(table.concat(rows(1, 80), "\n"), "[▁▂▃▄▅▆▇█]"))
  here = entry("* " .. ("x"):rep(50) .. "\n" .. line(0, 9, 1) .. "\n* Short\n" .. line(0, 9, 1))
  records = vim.tbl_map(function(each) return { path = here.path, outline = here.outline, heading = each } end, here.outline.headings)
  local titles = vim.list_slice(rows(15, 80), 6)
  T.eq({ true, true }, { vim.endswith(titles[1], "  " .. ("x"):rep(50)), vim.endswith(titles[2], " █··············") })
end)

T.test("the days of a long timeline begin at midnight also after a change to summer time", function()
  local timeline, zone = require("straps-org.timeline"), vim.env.TZ
  vim.env.TZ = "CET-1CEST,M3.5.0,M10.5.0/3"
  local here = entry("* A\nCLOCK: [2026-04-10 Fri 00:15]--[2026-04-10 Fri 00:45] =>  0:30\nCLOCK: [2026-11-10 Tue 23:15]--[2026-11-10 Tue 23:45] =>  0:30")
  local records = { { path = here.path, outline = here.outline, heading = here.outline.headings[1] } }
  local got, wanted = {}, {}
  for _, each in ipairs({ { { 2026, 3, 20 }, { 2026, 4, 10 }, "10 April" }, { { 2026, 10, 20 }, { 2026, 11, 10 }, "10 November" } }) do
    local first, day, days, texts = date.day_number(unpack(each[1])), date.day_number(unpack(each[2])), {}, {}
    timeline.rows(records, first, 30, 100, function(row)
      if row.day then days[#days + 1], texts[#texts + 1] = row.day, row.chunks[1][1] end
    end)
    got[#got + 1], wanted[#wanted + 1] = { days, texts }, { { day }, { "  each bar is a day, the most is 0:30 on " .. each[3] } }
  end
  vim.env.TZ = zone
  os.time(os.date("*t"))
  T.eq(wanted, got)
end)

test("a clock table is made, updated and undone", function()
  H.begin({ ["a.org"] = "* A\nCLOCK: => 1:00\n* B\nx" })
  H.edit("a.org", 1)
  child.keys(",wt")
  T.eq({ "* A", "#+BEGIN: clocktable :scope subtree :maxlevel 3" }, vim.list_slice(child.lines(), 1, 2))
  T.eq(true, H.has("| A            | 1:00   |"))
  child.lua([[
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    for row, line in ipairs(lines) do
      if line:find("^#%+END") then vim.api.nvim_buf_set_lines(0, row - 1, row - 1, true, { "#+TBLFM: @2$1=Sum" }) end
      if line:find("^CLOCK") then vim.api.nvim_buf_set_lines(0, row, row + 1, true, { "CLOCK: => 2:00" }) end
    end
  ]])
  child.at(4)
  child.keys(",u")
  T.eq(true, H.has("| A        | 2:00   |") and H.has("| Sum      | *2:00* |") and H.has("#+TBLFM: @2$1=Sum\n#+END:"))
  child.keys("u")
  T.eq(true, H.has("| A            | 1:00   |"))
end)

test("the agenda starts and stops clocks and reports the time", function()
  local day = os.date("%Y-%m-%d %a")
  H.begin({ ["a.org"] = ("* TODO One\nSCHEDULED: <%s>\nCLOCK: [%s 00:00]--[%s 02:00] =>  2:00\n** Sub\nCLOCK: [%s 03:00]--[%s 04:00] =>  1:00"):format(day, day, day, day, day),
    ["b.org"] = ("* TODO Two\nSCHEDULED: <%s>\nCLOCK: [%s 05:00]--[%s 06:00] =>  1:00"):format(day, day, day) })
  child.keys(":Org agenda day<CR>")
  child.keys("R")
  T.eq(true, H.has("Worked") and H.has("  4:00"))
  T.eq(true, H.has("    3:00  ━━━━━━━━╌╌  a\n    3:00  ━━━━━━━━╌╌    One\n    1:00  ━━━╌╌╌╌╌╌╌      Sub\n    1:00"))
  T.eq(true, H.has(os.date("  %a %d   "):gsub(" 0", "  ") .. "━━━━━━━━━····━━━━━····━━━━━···"))
  for line, text in ipairs(child.lines()) do if text:find("Two") then child.at(line) break end end
  child.keys("I")
  T.eq(true, H.get("b.org"):find("CLOCK: %[[^%]]+%]\n") ~= nil)
  child.at(1)
  child.keys("O")
  T.eq(true, H.get("b.org"):find("=>  0:00", 1, true) ~= nil)
  for line, text in ipairs(child.lines()) do if text:find("  Sub") then child.at(line) end end
  child.keys("<CR>")
  T.eq({ "a.org", 4 }, { H.name(), child.cursor()[1] })
end)

T.test("a clock table tells about a wrong value and keeps what stands behind a quote", function()
  T.eq(true, (select(2, made(':match "x+"')) or ""):find("^:match x%+: ") ~= nil)
  T.eq("* A|1:00", (function()
    local text = made(':match "TODO=\\"DONE\\"" :maxlevel 1', "* TODO B\nCLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:00]\n* DONE A\nCLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:00]")
    return "* " .. text:match("\n| (%w)  ") .. "|" .. text:match("%*(%d:%d%d)%*")
  end)())
  T.eq(":block (2026) is not a period. Use today, thisweek, lastmonth-1, 2026, 2026-12, 2026-W52 or a date", select(2, made(":block (2026)")))
  T.eq("not used: formula (only % is known)", select(2, made(':formula "$5=1"')))
end)

T.test("a clock table shows levels, inherited tags and facts of the heading", function()
  local text = made(':level t :tags t :properties ("TODO" "ITEM" "CATEGORY")', "* TODO A :x:\n** B :y:\nCLOCK: => 1:00")
  T.eq({ "| L | Tags | TODO | ITEM | CATEGORY | Headline     | Time   |      |", "| 2 | x, y |      | B    | a        | \\_  B        |        | 1:00 |" },
    { text:match("| L |[^\n]*"), text:match("| 2 |[^\n]*") })
end)

T.test("a clock table below a heading leaves out what is above it", function()
  local text = made(":scope subtree", "* P\nCLOCK: => 1:00\n** Q\nCLOCK: => 0:30", 2)
  T.eq({ false, true }, { text:find("| P ", 1, true) ~= nil, text:find("*0:30*", 1, true) ~= nil })
  T.eq(true, made(":scope subtree :maxlevel 4", "* P\n*** X\nCLOCK: => 1:00\n* Q\nCLOCK: => 0:30", 3):find("| Headline     | Time   |\n", 1, true) ~= nil)
  T.eq(false, made(":maxlevel 0"):find("Project", 1, true) ~= nil)
  T.eq("| a\\vert{}b    | 1:00   |", made(":link t", "* a|b\nCLOCK: => 1:00"):match("| a\\[^\n]*"))
end)

T.test("a clock table has a part for each quarter, half month and year", function()
  local function parts(step) return select(2, made((':step %s :tstart "2026-01-01" :tend "2027-01-01"'):format(step)):gsub(" report: ", "")) end
  T.eq({ 4, 24, 1 }, { parts("quarter"), parts("semimonth"), parts("year") })
end)

T.test("clocks in source blocks do not count, and a block without an end is no block", function()
  local outline = entry("* A\n#+begin_quote\nCLOCK: => 1:00\n#+end_quote\n#+begin_src x\nCLOCK: => 2:00\n#+end_src\n#+begin_example\nCLOCK: => 0:05").outline
  T.eq(65, (clock.worked(outline, outline.headings[1])))
  T.eq(false, date.duration("1:99") ~= nil)
end)

test("a new table stands behind the properties and never inside another element", function()
  local head = "* TODO One\nSCHEDULED: <2026-01-02 Fri>\n:PROPERTIES:\n:ID: x\n:END:"
  local function placed(text, line)
    H.begin({ ["a.org"] = text })
    H.edit("a.org", line)
    child.keys(",wt")
    local from = child.text():find("#+BEGIN: clocktable", 1, true)
    T.eq({ true, true }, { from ~= nil, child.text():find("#+END:", 1, true) ~= nil })
    return child.text():sub(1, from - 1)
  end
  T.eq(head .. "\n", placed(head .. "\ntext", 1))
  T.eq(head .. "\n", placed(head .. "\ntext", 4))
  T.eq("* A\n#+begin_src x\na\nb\n#+end_src\n", placed("* A\n#+begin_src x\na\nb\n#+end_src\nend", 3))
  T.eq("* A\n| a |\n| b |\n", placed("* A\n| a |\n| b |\nend", 2))
  T.eq("* A\n- a\n  b\n- c\n", placed("* A\n- a\n  b\n- c\nend", 2))
end)

test("writing a date into a clock renews its total", function()
  local text = "* A\nCLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:30] =>  9:99"
  for _, key in ipairs({ ",i.", ",i!", ",i~" }) do
    H.begin({ ["a.org"] = key == ",i~" and text:gsub("%[(2.-)%]", "<%1>") or text })
    H.edit("a.org", 2, 10)
    child.lua("require('straps-org.calendar').ask = function(_, done) done('2026-12-26 09:00') end")
    child.keys(key)
    T.eq({ key, key == ",i~" and " 1:30" or " 2:30" }, { key, child.lines()[2]:match("=> (.*)$") })
  end
end)

test("the total keeps text behind a clock and other blocks", function()
  local range = "[2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:30]"
  local text = "* A\nCLOCK: " .. range .. " was long\nCLOCK: " .. range .. " =>  1:30 my note\n#+begin_example\nCLOCK: " .. range .. " =>  9:00\n#+end_example\n#+BEGIN: clocktable-foo :a\nkeep\n#+END:"
  H.begin({ ["a.org"] = text })
  H.edit("a.org")
  for _, line in ipairs({ 2, 3, 5, 8 }) do
    child.at(line)
    child.keys(",u")
  end
  T.eq(text, child.text())
  T.eq({ "Org: other text follows the clock on this line", "Org: other text follows the clock on this line", "Org: the cursor is not on a clock line, in a table or in a block",
    "Org: only clocktable and columnview blocks are updated" }, child.notices())
  child.at(2, text:find("11:30", 1, true) - 5)
  child.keys("<C-a>")
  T.eq(true, child.lines()[2]:find("%] was long$") ~= nil)
end)

test("a refused start leaves the other clock running", function()
  H.begin({ ["a.org"] = "* A", ["b.org"] = "* B\nCLOCK: " .. ago(5) })
  H.edit("a.org")
  child.lua("vim.bo.modifiable = false")
  child.keys(",wi")
  T.eq("* B\nCLOCK: " .. ago(5), H.get("b.org"))
end)

test("a clock that cannot be stopped does not block a new one", function()
  local later = ago(-90)
  H.begin({ ["a.org"] = "* A\n* Twice\nCLOCK: " .. ago(5) .. "\nCLOCK: " .. ago(9) .. "\n* Later\nCLOCK: " .. later, ["b.org"] = "* B\nCLOCK: " .. ago(5) })
  vim.uv.fs_chmod(H.path("b.org"), 256)
  H.edit("a.org")
  child.keys(",wi")
  local notices = table.concat(child.notices(), "\n")
  T.eq({ true, true }, { notices:find('the clock of "Later" in a.org starts later than now', 1, true) ~= nil, notices:find('the clock of "B" in b.org still runs', 1, true) ~= nil })
  T.eq({ true, 2 }, { child.text():find("^%* A\n:LOGBOOK:\nCLOCK: %[[^%]]+%]\n:END:\n%* Twice\n") ~= nil, select(2, child.text():gsub("=>", "")) })
  vim.uv.fs_chmod(H.path("b.org"), 420)
  child.at(#child.lines())
  child.keys(",wo")
  T.eq({ 'Org: the clock of "Later" starts later than now. Drop it, or correct its start' }, child.notices())
end)

test("dropping a clock names the heading", function()
  H.begin({ ["a.org"] = "* A", ["b.org"] = "* B\nCLOCK: " .. ago(5) })
  H.edit("a.org")
  child.keys(",wq")
  T.eq({ { 'Org: dropped the clock of "B" (0:05)' }, "* B" }, { child.notices(), H.get("b.org") })
end)

test("a clock starts only when the other files are known", function()
  H.begin({ ["b.org"] = "* B\nCLOCK: " .. ago(5), ["a.org"] = "* A" })
  child.lua("require('straps-org').setup({ files = { (...) }, notebooks = (...) .. '/books', prefix = ',' })", H.folder)
  H.edit("a.org")
  child.keys(",wi")
  vim.wait(8000, function() return H.get("b.org"):find("=>", 1, true) ~= nil end, 20)
  T.eq(true, H.get("b.org"):find("=>  0:05", 1, true) ~= nil)
end)

test("a new table never closes a block that was open", function()
  for _, name in ipairs({ "clocktable :scope file", "foo" }) do
    local text = "* A\nCLOCK: => 1:00\n#+BEGIN: " .. name .. "\nmy notes\nmore notes"
    H.begin({ ["a.org"] = text })
    H.edit("a.org", 4)
    child.keys(",wt")
    T.eq({ text, { "Org: a clock table cannot stand here" } }, { child.text(), child.notices() })
  end
end)

test("all clocks of another file stop, also with equal titles and after a change on disk", function()
  local start = ago(5)
  H.begin({ ["a.org"] = "* A", ["b.org"] = "* D\nCLOCK: " .. start .. "\n* D\nCLOCK: " .. start .. "\nCLOCK: " .. ago(7) })
  H.edit("a.org")
  H.put("b.org", "new\n* D\nCLOCK: " .. start .. "\n* D\nCLOCK: " .. start .. "\nCLOCK: " .. ago(7))
  child.keys(",wi")
  T.eq({ 3, {} }, { select(2, H.get("b.org"):gsub("=>", "")), child.notices() })
end)

test("the last clock is the one that started last when two end together", function()
  H.begin({ ["a.org"] = "* A\n* B\n* C" })
  H.edit("a.org", 1)
  child.keys(",wi")
  for line, text in ipairs(child.lines()) do if text == "* B" then child.at(line) end end
  child.keys(",wi")
  child.keys(",wo")
  child.at(1)
  child.keys(",wj")
  T.eq("* B", child.lines()[child.cursor()[1]])
end)

T.test("clocks before the first heading and in LaTeX are left out of a table", function()
  T.eq(true, made("", "CLOCK: => 0:20\n* A\nCLOCK: => 0:07\n\\begin{a}\nCLOCK: => 3:00\n\\end{a}"):find("*0:07*", 1, true) ~= nil)
  T.eq(true, made(":properties (Effort)", "* A\n:PROPERTIES:\n:Effort: 9:00\n:END:\nCLOCK: => 0:07"):find("|   9:00 | A ", 1, true) ~= nil)
  T.eq(date.day_number(2026, 11, 1), (report.block("2026-W45", 0, 1, 0)))
end)

test("of two clocks with one end the later start counts", function()
  local stop = ago(1)
  H.begin({ ["a.org"] = "* A\nCLOCK: " .. ago(20) .. "--" .. stop .. " =>  0:19\n* B\nCLOCK: " .. ago(9) .. "--" .. stop .. " =>  0:08" })
  H.edit("a.org")
  child.keys(",wj")
  T.eq("* B", child.lines()[child.cursor()[1]])
end)

for name, text in vim.spairs({ ["heading renamed"] = "* Renamed\nCLOCK: " .. ago(5), ["start corrected"] = "* D\nCLOCK: " .. ago(8) }) do
  test("a clock that another program changed on disk stops too, " .. name, function()
    H.begin({ ["a.org"] = "* A", ["b.org"] = "* D\nCLOCK: " .. ago(5) })
    H.edit("a.org")
    H.put("b.org", text .. "\n")
    child.keys(",wi")
    vim.wait(5000, function() return H.get("b.org"):find("=>", 1, true) ~= nil end, 20)
    T.eq({ true, {} }, { H.get("b.org"):find("=>", 1, true) ~= nil, child.notices() })
  end)
end

test("a clock that starts later does not hide or block the normal one", function()
  local normal, later = ago(5), ago(-90)
  H.begin({ ["a.org"] = "* A\n* T\nCLOCK: " .. later .. "\nCLOCK: " .. normal })
  H.edit("a.org", 1)
  T.eq("● 0:05 T", child.lua("return require('straps-org.clock').status()"))
  child.keys(",wi")
  T.eq({ 1, true }, { select(2, child.text():gsub("=>", "")), child.text():find("CLOCK: " .. later .. "\n", 1, true) ~= nil })
  child.at(#child.lines())
  child.notices()
  child.keys(",wq")
  T.eq({ false, true }, { child.text():find(later, 1, true) ~= nil, child.notices()[1]:find('dropped the clock of "T"', 1, true) ~= nil })
end)

test("a line that is no clock does not stop another start", function()
  H.begin({ ["a.org"] = "* A\n* B\nCLOCK:" .. ago(5) .. "\n* C\nCLOCK: " .. ago(5):gsub("%[", "<"):gsub("%]", ">") })
  H.edit("a.org", 1)
  child.keys(",wi")
  T.eq({ 1, {} }, { select(2, child.text():gsub("LOGBOOK", "")), child.notices() })
end)

test("the last clock is read again from disk", function()
  H.begin({ ["a.org"] = "* A", ["b.org"] = "* B\nCLOCK: " .. ago(5) })
  H.edit("a.org")
  H.put("b.org", "* B\nCLOCK: " .. ago(5) .. "--" .. ago(1) .. " =>  0:04\n")
  child.keys(",wl")
  T.eq({ {}, 2 }, { child.notices(), select(2, H.get("b.org"):gsub("CLOCK", "")) })
end)

T.test("weeks with their own first day, LaTeX in capitals, and words after a value", function()
  T.eq(date.day_number(2026, 10, 31), (report.block("2026-W45", 0, 1, 6)))
  T.eq("week 2026-W45", select(3, report.block("2026-W45", 0, 1, 6)))
  T.eq(true, made("", "* A\nCLOCK: => 0:07\n\\begin{A}\nCLOCK: => 3:00\n\\end{a}\n\\begin{b}\nCLOCK: => 0:20\n\\end{b} x"):find("*0:27*", 1, true) ~= nil)
  local options, unknown = report.parameters(':scope ("/x/a).org" b) :properties ("A") extra :maxlevel 1')
  T.eq({ { "/x/a).org", "b" }, { "A" }, "1", { '"extra" after :properties' } }, { options.scope, options.properties, options.maxlevel, unknown })
end)

T.test("a clock table names stray words and reads what stands without a gap", function()
  local parameters = require("straps-org.report").parameters
  local function read(text)
    local out, unknown = parameters(text)
    return { out, unknown }
  end
  T.eq({ { maxlevel = "2" }, { '"abc" before the options' } }, read("abc :maxlevel 2"))
  T.eq({ {}, { '"only words" before the options' } }, read("only words"))
  local both = read(':scope ("a.org"):link t')
  T.eq({ "t", {} }, { both[1].link, both[2] })
  T.eq({ '"x" after :maxlevel' }, read(':maxlevel "2" x :link t')[2])
end)

test("the clock display starts after indexing when a clock runs in a file that is not open", function()
  child.lua("require('straps-org.clock') _G.usual_watch = package.loaded['straps-org.clock'].watch")
  local function watched(text)
    child.lua("_G.watched = 0 package.loaded['straps-org.clock'].watch = function() _G.watched = _G.watched + 1 end")
    H.begin({ ["a.org"] = text })
    H.settle()
    return child.lua("return { _G.watched > 0, #require('straps-org.clock').running() }")
  end
  local stopped = watched("* One\nCLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:00] =>  1:00")
  local running = watched("* One\nCLOCK: " .. ago(30))
  child.lua("package.loaded['straps-org.clock'].watch = _G.usual_watch")
  T.eq({ { false, 0 }, { true, 1 } }, { stopped, running })
end)
