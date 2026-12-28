local T = ...
local config, parse, logbook = require("straps-org.config"), require("straps-org.parse"), require("straps-org.logbook")

local NOW = { year = 2026, month = 1, day = 5, hour = 12, minute = 5 }
local STAMP = "[2026-01-05 Mon 12:05]"

local function act(text, name, ...)
  local lines = vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  local outline = parse.outline(lines, settings)
  local heading
  for _, candidate in ipairs(outline.headings) do
    if not heading and candidate.title:find("X", 1, true) then heading = candidate end
  end
  local new, report
  if name == "set" then
    local fields = vim.tbl_extend("force", { heading = heading }, (...))
    new, report = logbook.fields(outline, settings, { fields }, NOW)
    report = new and report[1] or report
  elseif name == "note" or name == "clock_out" then
    if name == "note" then new, report = logbook.note(outline, settings, heading, (...), NOW, select(2, ...))
    else new, report = logbook.clock_out(outline, settings, heading, NOW, (...)) end
  else
    new, report = logbook[name](outline, settings, heading, NOW)
  end
  if not new then return report.reason .. ": " .. report.message end
  return table.concat(new, "\n"), report
end
local function state(text, value) return (act(text, "set", { state = value })) end

T.test("CLOSED follows the state", function()
  T.eq("* DONE X\nCLOSED: " .. STAMP .. "\ntext", state("* TODO X\ntext", "DONE"))
  T.eq("* TODO X\nDEADLINE: <2026-01-09 Fri>\ntext", state("* DONE X\nCLOSED: [2026-01-01 Thu 10:00] DEADLINE: <2026-01-09 Fri>\ntext", "TODO"))
  T.eq("* X", state("* DONE X\nCLOSED: [2026-01-01 Thu 10:00]", false))
  T.eq("#+STARTUP: nologdone\n* DONE X", state("#+STARTUP: nologdone\n* TODO X", "DONE"))
  T.eq("#+TODO: A | B C\n* C X\nCLOSED: [2026-01-01 Thu 10:00]", state("#+TODO: A | B C\n* B X\nCLOSED: [2026-01-01 Thu 10:00]", "C"))
  T.eq("* DONE X\nCLOSED: [2025-01-01 Wed]", (act("* TODO X", "set", { state = "DONE", planning = { closed = "[2025-01-01 Wed]" } })))
end)

T.test("state marks write a log line as Emacs does", function()
  local rules = "#+TODO: TODO(t!) WAIT(w!) | DONE(d!)\n#+STARTUP: nologdone\n"
  local drawer = ":LOGBOOK:\n- State \"WAIT\"       from \"TODO\"       " .. STAMP .. "\n:END:"
  T.eq(rules .. "* WAIT X\n:PROPERTIES:\n:A: 1\n:END:\n" .. drawer .. "\ntext", state(rules .. "* TODO X\n:PROPERTIES:\n:A: 1\n:END:\ntext", "WAIT"))
  T.eq(rules .. "* TODO X\n:LOGBOOK:\n- State \"TODO\"       from              " .. STAMP .. "\n:END:", state(rules .. "* X", "TODO"))
  T.eq(rules .. "* X", state(rules .. "* TODO X", false))
  T.eq(rules .. "* TODO X", state(rules .. "* TODO X", "TODO"))
  local leave = "#+TODO: TODO(t!/!) | DONE(d)\n#+STARTUP: nologdone\n"
  T.eq(leave .. "* DONE X\n:LOGBOOK:\n- State \"DONE\"       from \"TODO\"       " .. STAMP .. "\n:END:", state(leave .. "* TODO X", "DONE"))
  local wide = "#+TODO: ÄÖ(a!) | D(d!)\n#+STARTUP: nologdone\n"
  T.eq(wide .. "* D X\n:LOGBOOK:\n- State \"D\"          from \"ÄÖ\"         " .. STAMP .. "\n:END:", state(wide .. "* ÄÖ X", "D"))
end)

T.test("a log line goes to the top of the drawer that exists", function()
  local rules = "#+TODO: TODO(t!) | DONE(d!)\n"
  local line = "- State \"TODO\"       from \"DONE\"       " .. STAMP
  local clock = "CLOCK: [2026-01-01 Thu 10:00]--[2026-01-01 Thu 11:00] =>  1:00"
  T.eq(rules .. "* TODO X\ntext\n\n:LOGBOOK:\n" .. line .. "\n" .. clock .. "\n:END:\nmore", state(rules .. "* DONE X\ntext\n\n:LOGBOOK:\n" .. clock .. "\n:END:\nmore", "TODO"))
  T.eq(rules .. "* TODO X\n  :LOGBOOK:\n    " .. line .. "\n    - old\n  :END:", state(rules .. "* DONE X\n  :LOGBOOK:\n    - old\n  :END:", "TODO"))
  T.eq(rules .. "#+STARTUP: nologdrawer\n* TODO X\n" .. line .. "\n- item", state(rules .. "#+STARTUP: nologdrawer\n* DONE X\n- item", "TODO"))
  T.eq(rules .. "#+STARTUP: nologdrawer\n* TODO X\n  " .. line .. "\n  text", state(rules .. "#+STARTUP: nologdrawer\n* DONE X\n  text", "TODO"))
end)

T.test("the LOGGING property replaces the rules, also for children", function()
  T.eq("* DONE X\n:PROPERTIES:\n:LOGGING: nologging\n:END:", state("* TODO X\n:PROPERTIES:\n:LOGGING: nologging\n:END:", "DONE"))
  T.eq("* p\n:PROPERTIES:\n:LOGGING: DONE(!)\n:END:\n** DONE X\n:LOGBOOK:\n- State \"DONE\"       from \"TODO\"       " .. STAMP .. "\n:END:", state("* p\n:PROPERTIES:\n:LOGGING: DONE(!)\n:END:\n** TODO X", "DONE"))
  T.eq("#+PROPERTY: LOGGING nologging\n* DONE X", state("#+PROPERTY: LOGGING nologging\n* TODO X", "DONE"))
end)

T.test("notes are asked for and written under their line", function()
  local rules = "#+TODO: TODO | DONE(d@)\n#+STARTUP: nologdone\n"
  local new, report = act(rules .. "* TODO X", "set", { state = "DONE" })
  T.eq({ rules .. "* DONE X\n:LOGBOOK:\n- State \"DONE\"       from \"TODO\"       " .. STAMP .. "\n:END:", { "state" } }, { new, report.questions })
  new, report = act(rules .. "* TODO X", "set", { state = "DONE", note = "one\n\n* two\n" })
  T.eq({ rules .. "* DONE X\n:LOGBOOK:\n- State \"DONE\"       from \"TODO\"       " .. STAMP .. " \\\\\n  one\n\n  * two\n:END:", {} }, { new, report.questions })
  T.eq("#+STARTUP: lognotedone\n* DONE X\nCLOSED: " .. STAMP .. "\n:LOGBOOK:\n- CLOSING NOTE " .. STAMP .. " \\\\\n  n\n:END:", (act("#+STARTUP: lognotedone\n* TODO X", "set", { state = "DONE", note = "n" })))
  T.eq("#+STARTUP: lognotedone\n* TODO X\nSCHEDULED: <2026-01-06 Tue +1d>\n:PROPERTIES:\n:LAST_REPEAT: " .. STAMP .. "\n:END:\n:LOGBOOK:\n- CLOSING NOTE " .. STAMP .. "\n:END:", state("#+STARTUP: lognotedone\n* TODO X\nSCHEDULED: <2026-01-05 Mon +1d>", "DONE"))
  T.eq("#+STARTUP: lognotedone nologrepeat\n* TODO X\nSCHEDULED: <2026-01-06 Tue +1d>\n:LOGBOOK:\n- CLOSING NOTE " .. STAMP .. " \\\\\n  n\n:END:", (act("#+STARTUP: lognotedone nologrepeat\n* TODO X\nSCHEDULED: <2026-01-05 Mon +1d>", "set", { state = "DONE", note = "n" })))
  T.eq("* TODO X\n:LOGBOOK:\n- State \"TODO\"       from \"DONE\"       " .. STAMP .. " \\\\\n  n\n:END:", (act("* DONE X", "set", { state = "TODO", note = "n" })))
  T.eq("invalid: a note needs a new state or a date that is logged", (act("* DONE X", "set", { priority = "A", note = "n" })))
end)

T.test("a repeating task moves to its next date", function()
  local text = "* TODO X\nDEADLINE: <2026-01-05 Mon +1w> SCHEDULED: <2026-01-02 Fri>\n:PROPERTIES:\n:P: <2026-01-05 Mon +1d>\n:END:\ntext <2026-01-01 Thu +1m> and [2026-01-01 Thu +1m] =<2026-01-01 Thu +1m>=\n# <2026-01-01 Thu +1m>\n#+begin_example\n<2026-01-01 Thu +1m>\n#+end_example"
  local new, report = act(text, "set", { state = "DONE" })
  T.eq("* TODO X\nDEADLINE: <2026-01-12 Mon +1w>\n:PROPERTIES:\n:P: <2026-01-06 Tue +1d>\n:LAST_REPEAT: " .. STAMP .. "\n:END:\n:LOGBOOK:\n- State \"DONE\"       from \"TODO\"       " .. STAMP .. "\n:END:\ntext <2026-02-01 Sun +1m> and [2026-01-01 Thu +1m] =<2026-01-01 Thu +1m>=\n# <2026-01-01 Thu +1m>\n#+begin_example\n<2026-01-01 Thu +1m>\n#+end_example", new)
  T.eq({ "<2026-01-06 Tue +1d>", { "<2026-01-02 Fri>" } }, { report.next_date, report.dropped })
end)

T.test("dates in titles, tables, tags and verses repeat", function()
  local quiet = "#+STARTUP: nologrepeat\n"
  T.eq(quiet .. "* TODO X <2026-01-06 Tue +1d> [1/2]\n** TODO a\n** DONE b", state(quiet .. "* TODO X <2026-01-05 Mon +1d> [1/2]\n** TODO a\n** DONE b", "DONE"))
  local function body(day) return quiet .. ("* TODO X\n| a | %s |\n- t %s :: b\n  %s\n#+begin_verse\n%s\n#+end_verse"):format(day, day, day, day) end
  T.eq(body("<2026-01-06 Tue +1d>"), state(body("<2026-01-05 Mon +1d>"), "DONE"))
end)

T.test("the state after a repeat", function()
  local quiet = "#+STARTUP: nologrepeat\n#+TODO: A B | C\n"
  local planning = "\nSCHEDULED: <2026-01-%s +1d>"
  T.eq(quiet .. "* A X" .. planning:format("06 Tue"), state(quiet .. "* B X" .. planning:format("05 Mon"), "C"))
  local property = "\n:PROPERTIES:\n:REPEAT_TO_STATE: B\n:END:"
  T.eq(quiet .. "* B X" .. planning:format("06 Tue") .. property, state(quiet .. "* A X" .. planning:format("05 Mon") .. property, "C"))
  local typed = "#+STARTUP: nologrepeat\n#+TYP_TODO: A B | C\n"
  T.eq(typed .. "* B X" .. planning:format("06 Tue"), state(typed .. "* B X" .. planning:format("05 Mon"), "C"))
  T.eq(quiet .. "* X" .. planning:format("06 Tue"), state(quiet .. "* X" .. planning:format("05 Mon"), "C"))
  config.setup({ repeat_to_state = true })
  T.eq(quiet .. "* B X" .. planning:format("06 Tue"), state(quiet .. "* B X" .. planning:format("05 Mon"), "C"))
  config.setup({ repeat_to_state = "B" })
  T.eq(quiet .. "* B X" .. planning:format("06 Tue"), state(quiet .. "* A X" .. planning:format("05 Mon"), "C"))
  config.setup()
end)

T.test("dates that do not repeat finish the task", function()
  T.eq("* DONE X\nSCHEDULED: <2026-01-05 Mon +0d> CLOSED: " .. STAMP, state("* TODO X\nSCHEDULED: <2026-01-05 Mon +0d>", "DONE"))
  T.eq("invalid: the date <2026-01-05 Mon +2h> repeats by hours but has no time of day", state("* TODO X\nSCHEDULED: <2026-01-05 Mon +2h>", "DONE"))
  T.eq("#+TODO: A | B C\n* C X\nSCHEDULED: <2026-01-05 Mon +1d>", state("#+TODO: A | B C\n* B X\nSCHEDULED: <2026-01-05 Mon +1d>", "C"))
end)

T.test("a changed date is logged when the file asks for it", function()
  local rules = "#+STARTUP: logreschedule logredeadline\n"
  local function plan(text, planning) return (act(rules .. text, "set", { planning = planning })) end
  local function log(text) return "\n:LOGBOOK:\n- " .. text .. " on " .. STAMP .. "\n:END:" end
  T.eq(rules .. "* X\nSCHEDULED: <2026-01-08 Thu>" .. log('Rescheduled from "[2026-01-05 Mon]"'), plan("* X\nSCHEDULED: <2026-01-05 Mon>", { scheduled = "<2026-01-08 Thu>" }))
  T.eq(rules .. "* X" .. log('Not scheduled, was "[2026-01-05 Mon +1w]"'), plan("* X\nSCHEDULED: <2026-01-05 Mon +1w>", { scheduled = false }))
  T.eq(rules .. "* X\nDEADLINE: <2026-01-08 Thu>" .. log('New deadline from "[2026-01-05 Mon]"'), plan("* X\nDEADLINE: <2026-01-05 Mon>", { deadline = "<2026-01-08 Thu>" }))
  T.eq(rules .. "* X" .. log('Removed deadline, was "[2026-01-05 Mon]"'), plan("* X\nDEADLINE: <2026-01-05 Mon>", { deadline = false }))
  T.eq(rules .. "* X\nSCHEDULED: <2026-01-08 Thu>", plan("* X", { scheduled = "<2026-01-08 Thu>" }))
end)

T.test("clocks start, stop and are cancelled", function()
  local started = "* TODO X\nSCHEDULED: <2026-01-05 Mon>\n:LOGBOOK:\nCLOCK: " .. STAMP .. "\n:END:\ntext"
  T.eq(started, (act("* TODO X\nSCHEDULED: <2026-01-05 Mon>\ntext", "clock_in")))
  T.eq("running_clock: a clock is already running in this heading", (act(started, "clock_in")))
  T.eq("* TODO X\nSCHEDULED: <2026-01-05 Mon>\ntext", (act(started, "clock_cancel")))
  local open = "* X\n:LOGBOOK:\nCLOCK: [2026-01-04 Sun 22:00]\n- old\n:END:"
  local closed = "CLOCK: [2026-01-04 Sun 22:00]--" .. STAMP .. " => 14:05"
  local new, report = act(open, "clock_out")
  T.eq({ "* X\n:LOGBOOK:\n" .. closed .. "\n- old\n:END:", 845 }, { new, report.minutes })
  T.eq("* X\n:LOGBOOK:\n" .. closed .. "\n- done\n  more\n- old\n:END:", (act(open, "clock_out", "done\nmore")))
  T.eq("* X\n:LOGBOOK:\n- old\n:END:", (act(open, "clock_cancel")))
  T.eq("invalid: no clock is running in this heading", (act("* X", "clock_out")))
  T.eq("invalid: the clock starts after the time given", (act("* X\nCLOCK: [2026-01-06 Tue 10:00]", "clock_out")))
  T.eq("* X\n:LOGBOOK:\nCLOCK: " .. STAMP .. "\n- old\n:END:", (act("* X\n:LOGBOOK:\n- old\n:END:", "clock_in")))
end)

T.test("finishing a task closes its clock, not a child's", function()
  local child = "\n** c\nCLOCK: [2026-01-05 Mon 11:00]"
  T.eq("* DONE X\nCLOSED: " .. STAMP .. "\nCLOCK: [2026-01-05 Mon 11:00]--" .. STAMP .. " =>  1:05" .. child, state("* TODO X\nCLOCK: [2026-01-05 Mon 11:00]" .. child, "DONE"))
  local quiet = "#+STARTUP: nologrepeat\n"
  T.eq(quiet .. "* TODO X\nSCHEDULED: <2026-01-06 Tue +1d>\n:PROPERTIES:\n:LAST_REPEAT: " .. STAMP .. "\n:END:\nCLOCK: [2026-01-05 Mon 11:00]--" .. STAMP .. " =>  1:05", state(quiet .. "* TODO X\nSCHEDULED: <2026-01-05 Mon +1d>\nCLOCK: [2026-01-05 Mon 11:00]", "DONE"))
end)

T.test("counters above follow a new state", function()
  T.eq("* p [0/1]\n** DONE X\nSCHEDULED: <2026-01-08 Thu>", (act("* p [0/1]\n** DONE X", "set", { planning = { scheduled = "<2026-01-08 Thu>" } })))
  T.eq("* p [1/2]\n** DONE X\nCLOSED: " .. STAMP .. "\n** TODO b", state("* p [0/2]\n** TODO X\n** TODO b", "DONE"))
end)

T.test("notes that would be read as something else are refused", function()
  T.eq("* X\n:LOGBOOK:\n- Note taken on " .. STAMP .. " \\\\\n  a\n:END:\ntext", (act("* X\ntext", "note", "a")))
  T.eq("* X\n:LOGBOOK:\n- Refiled on " .. STAMP .. "\n:END:", (act("* X", "note", nil, "refile")))
  local early = "invalid: the note would end early; it has two blank lines or a line that closes its drawer"
  T.eq({ early, early }, { act("* X", "note", "a\n:END:\nb"), (act("* X", "note", "a\n\n\nb")) })
  T.eq("invalid: the note has a line that would be read as a clock line", (act("* X", "note", "a\nCLOCK: => 9:00")))
  T.eq("invalid: the note has a line that would be read as a keyword", (act("* X", "note", "a\n#+TODO: Q | R")))
  T.eq("invalid: the note is empty", (act("* X", "note", " \n")))
end)

T.test("several headings change together", function()
  local lines = { "* p [/]", "** TODO a", "** TODO b", "SCHEDULED: <2026-01-05 Mon +1d>" }
  local settings = config.for_lines(lines)
  local o = parse.outline(lines, settings)
  local new, report = logbook.fields(o, settings, { { heading = o.headings[2], state = "DONE" }, { heading = o.headings[3], state = "DONE", note = "n\nm" }, { heading = o.headings[2], priority = "A" } }, NOW)
  T.eq({ "* p [1/2]", "** DONE [#A] a", "CLOSED: " .. STAMP, "** TODO b", "SCHEDULED: <2026-01-06 Tue +1d>", ":PROPERTIES:", ":LAST_REPEAT: " .. STAMP, ":END:", ":LOGBOOK:", '- State "DONE"       from "TODO"       ' .. STAMP .. " \\\\", "  n", "  m", ":END:" }, new)
  T.eq({ 2, "<2026-01-06 Tue +1d>" }, { #report, report[2].next_date })
end)

T.test("only the first drawer gets log lines, and its dates do not repeat", function()
  local rules = "#+STARTUP: nologrepeat\n#+TODO: TODO | DONE(d!)\n"
  local text = "* TODO X\nSCHEDULED: <2026-01-0%s +1d>\n:LOGBOOK:\n%s- see <2026-01-05 Mon +1d>\n:END:\n:LOGBOOK:\n- b\n:END:"
  T.eq(rules .. text:format("6 Tue", '- State "DONE"       from "TODO"       ' .. STAMP .. "\n"), state(rules .. text:format("5 Mon", ""), "DONE"))
end)

T.test("a repeat removes an old CLOSED date and leaves inactive dates alone", function()
  local quiet = "#+STARTUP: nologrepeat\n"
  local text = "* TODO X\nSCHEDULED: <2026-01-0%s +1d>%s\n:PROPERTIES:\n:A: [2026-01-05 Mon +1d]\n:END:"
  T.eq(quiet .. text:format("6 Tue", ""), state(quiet .. text:format("5 Mon", " CLOSED: [2026-01-01 Thu]"), "DONE"))
end)

T.test("LOGGING: nil switches logging off", function()
  local parent = "* p\n:PROPERTIES:\n:LOGGING: logdone\n:END:\n"
  T.eq(parent .. "** DONE X\n:PROPERTIES:\n:LOGGING: nil\n:END:", state(parent .. "** TODO X\n:PROPERTIES:\n:LOGGING: nil\n:END:", "DONE"))
end)

T.test("a change between unfinished states keeps CLOSED", function()
  T.eq("#+TODO: A B | C\n* B X\nCLOSED: [2026-01-01 Thu]", state("#+TODO: A B | C\n* A X\nCLOSED: [2026-01-01 Thu]", "B"))
end)

T.test("a date that stays the same is not logged", function()
  local text = "#+STARTUP: logreschedule\n* X\nSCHEDULED: <2026-01-05 Mon>"
  T.eq(text, (act(text, "set", { planning = { scheduled = "<2026-01-05 Mon>" } })))
end)

T.test("a note goes to the line that asks for one", function()
  local rules = "#+STARTUP: lognotereschedule nologdone\n#+TODO: TODO | DONE(d!)\n"
  local state_line = '- State "DONE"       from "TODO"       ' .. STAMP
  T.eq(rules .. "* DONE X\nSCHEDULED: <2026-01-08 Thu>\n:LOGBOOK:\n" .. state_line .. '\n- Rescheduled from "[2026-01-05 Mon]" on ' .. STAMP .. " \\\\\n  n\n:END:", (act(rules .. "* TODO X\nSCHEDULED: <2026-01-05 Mon>", "set", { state = "DONE", planning = { scheduled = "<2026-01-08 Thu>" }, note = "n" })))
end)

T.test("cancelling a clock keeps a drawer that has a name", function()
  T.eq("* X\n#+name: n\n:LOGBOOK:\n:END:\n| a |", (act("* X\n#+name: n\n:LOGBOOK:\nCLOCK: " .. STAMP .. "\n:END:\n| a |", "clock_cancel")))
end)

T.test("a new title gets a current counter", function()
  T.eq("* p X [1/1]\n** DONE a", (act("* X\n** DONE a", "set", { title = "p X [/]" })))
end)

T.test("wrong requests are refused", function()
  T.eq("* X\nCLOCK: [2026-01-02 Fri 10:00]\nCLOCK: " .. STAMP .. "--" .. STAMP .. " =>  0:00",
    (act("* X\nCLOCK: [2026-01-02 Fri 10:00]\nCLOCK: " .. STAMP, "clock_out")))
  local lines = { "* TODO X" }
  local settings = config.for_lines(lines)
  local o = parse.outline(lines, settings)
  local function message(...) return (select(2, logbook.fields(o, settings, ...)) or {}).message end
  local h = o.headings[1]
  T.eq("two changes add a note to the same heading", message({ { heading = h, note = "a", state = "DONE" }, { heading = h, note = "b" } }, NOW))
  T.eq("the time is not a date of the calendar", message({ { heading = h, state = "DONE" } }, { year = 2026, month = 2, day = 30, hour = 1, minute = 1 }))
  T.eq("the time has no hour", message({ { heading = h, state = "DONE" } }, { year = 2026, month = 2, day = 3 }))
  T.eq("a note needs a heading", message({ { note = "a" } }, NOW))
  T.eq("the changes are a list", message("x", NOW))
  T.eq("a change is a table of fields", message({ 1 }, NOW))
  T.eq("the state Q is not defined in this file", message({ { heading = h, state = "Q" } }, NOW))
end)

T.test("a note cannot take the text below it", function()
  T.eq("invalid: the change would give line 3 another meaning", (act("* X\n:LOGBOOK:\n- old\n  #+end_example\n:END:", "note", "#+begin_example")))
  local text = "#+STARTUP: nologdrawer\n* X\n#+TODO: TODO | Q\n#+end_example\n* Q y"
  T.eq("invalid: the change would alter the states of headings", (act(text, "note", "#+begin_example")))
end)

T.test("a clock with an impossible start is not closed", function()
  T.eq("invalid: the start of the clock is not a date of the calendar", (act("* X\nCLOCK: [2026-02-31 Sat 10:00]", "clock_out")))
  T.eq("* DONE X\nCLOSED: " .. STAMP .. "\nCLOCK: [2025-02-31 Sat 10:00]", state("* TODO X\nCLOCK: [2025-02-31 Sat 10:00]", "DONE"))
end)

T.test("each heading of a batch is checked where it is after the change", function()
  local lines = { "#+TODO: TODO | DONE(d!)", "#+STARTUP: nologdone nologdrawer", "* TODO a", "text", "* TODO b", "- x", "  #+end_example" }
  local settings = config.for_lines(lines)
  local o = parse.outline(lines, settings)
  local function change(note) return logbook.fields(o, settings, { { heading = o.headings[1], state = "DONE", note = "one\ntwo" }, { heading = o.headings[2], state = "DONE", note = note } }, NOW) end
  T.eq(12, #change("n"))
  T.eq("the change would give line 6 another meaning", select(2, change("#+begin_example")).message)
end)

local function drawer(name, line) return "\n:" .. name .. ":\n" .. line .. "\n:END:" end
local DONE_LINE = '- State "DONE"       from "TODO"       ' .. STAMP

T.test("a new state keeps the heading's own counter", function()
  T.eq("* DONE X [3/10]\nCLOSED: " .. STAMP, state("* TODO X [3/10]", "DONE"))
  T.eq("* Y [40%]", (act("* X [40%]", "set", { title = "Y" })))
end)

T.test("LOGGING is read from the whole outline and can be extended", function()
  local marks = ":PROPERTIES:\n:LOGGING: DONE(!)\n:END:\n"
  T.eq(marks .. "* DONE X" .. drawer("LOGBOOK", DONE_LINE), state(marks .. "* TODO X", "DONE"))
  local own = "\n:PROPERTIES:\n:LOGGING+: logdone\n:END:"
  for _, above in ipairs({ "* p\n" .. marks .. "*", "#+PROPERTY: LOGGING DONE(!)\n", marks }) do
    T.eq(above .. "* DONE X\nCLOSED: " .. STAMP .. own .. drawer("LOGBOOK", DONE_LINE), state(above .. "* TODO X" .. own, "DONE"))
  end
end)

T.test("an extension without a value above counts alone", function()
  local own = "\n:PROPERTIES:\n:LOGGING+: DONE(!)\n:END:"
  T.eq("* DONE X" .. own .. drawer("LOGBOOK", DONE_LINE), state("* TODO X" .. own, "DONE"))
end)

T.test("properties choose the drawer", function()
  local rules = "#+STARTUP: nologdone\n#+TODO: TODO | DONE(d!)\n"
  local function property(text) return "\n:PROPERTIES:\n:" .. text .. "\n:END:" end
  local mine, none, on = property("LOG_INTO_DRAWER: mine"), property("LOG_INTO_DRAWER: nil"), property("LOG_INTO_DRAWER: t")
  T.eq(rules .. "* DONE X" .. mine .. drawer("mine", DONE_LINE), state(rules .. "* TODO X" .. mine, "DONE"))
  T.eq(rules .. "* DONE X" .. none .. "\n" .. DONE_LINE, state(rules .. "* TODO X" .. none, "DONE"))
  T.eq("#+STARTUP: nologdrawer\n" .. rules .. "* DONE X" .. on .. drawer("LOGBOOK", DONE_LINE), state("#+STARTUP: nologdrawer\n" .. rules .. "* TODO X" .. on, "DONE"))
  local clock = "CLOCK: " .. STAMP
  T.eq("* X" .. mine .. drawer("mine", clock), (act("* X" .. mine, "clock_in")))
  T.eq("* X" .. none .. drawer("LOGBOOK", clock), (act("* X" .. none, "clock_in")))
  local clocks, bare = property("CLOCK_INTO_DRAWER: c"), property("CLOCK_INTO_DRAWER: nil")
  T.eq("* X" .. clocks .. drawer("c", clock), (act("* X" .. clocks, "clock_in")))
  T.eq("* X" .. clocks, (act("* X" .. clocks .. drawer("c", clock), "clock_cancel")))
  T.eq("* X" .. bare .. "\n" .. clock, (act("* X" .. bare, "clock_in")))
  local wrong = property("LOG_INTO_DRAWER: a b")
  T.eq("invalid: LOG_INTO_DRAWER is not the name of a drawer", state(rules .. "* TODO X" .. wrong, "DONE"))
  T.eq("* Y" .. wrong, (act("* X" .. wrong, "set", { title = "Y" })))
  T.eq("invalid: CLOCK_INTO_DRAWER is not the name of a drawer", (act("* X" .. property("CLOCK_INTO_DRAWER: END"), "clock_in")))
end)

T.test("a drawer name in the settings must be able to name a drawer", function()
  for _, name in ipairs({ "my log", "PROPERTIES", "end" }) do T.eq(false, (pcall(config.setup, { log_drawer = name }))) end
  config.setup({ log_drawer = "log-1" })
  T.eq("* X" .. drawer("log-1", "CLOCK: " .. STAMP), (act("* X", "clock_in")))
  config.setup()
  T.eq("* X\n:logbook:\nCLOCK: " .. STAMP .. "\n- a\n:END:", (act("* X\n:logbook:\n- a\n:END:", "clock_in")))
end)

T.test("every repeating date of the planning line moves", function()
  local quiet = "#+STARTUP: nologrepeat\n"
  T.eq(quiet .. "* TODO X\nDEADLINE: <2026-01-04 Sun> <2026-01-11 Sun +1w>", state(quiet .. "* TODO X\nDEADLINE: <2026-01-04 Sun> <2026-01-04 Sun +1w>", "DONE"))
  T.eq(quiet .. "* TODO X\nDEADLINE: <2026-01-04 Sun>--<2026-01-13 Tue +1w>", state(quiet .. "* TODO X\nDEADLINE: <2025-12-28 Sun>--<2026-01-06 Tue +1w>", "DONE"))
  T.eq("invalid: the repeating date <2026-02-31 Tue +1m> is not in the calendar", state("* TODO X\nSCHEDULED: <2026-02-31 Tue +1m>", "DONE"))
  T.eq("invalid: the next date is outside the years 0 to 9999", state("* TODO X\nSCHEDULED: <9999-12-31 Fri +1d>", "DONE"))
end)

T.test("which dates stay when another date repeats", function()
  local quiet = "#+STARTUP: nologrepeat\n"
  local function planning(first, second) return quiet .. "* TODO X\nDEADLINE: <2026-01-0" .. first .. " +1d> SCHEDULED: " .. second end
  T.eq(planning("6 Tue", "[2026-01-01 Thu]"), state(planning("5 Mon", "[2026-01-01 Thu]"), "DONE"))
  T.eq(planning("6 Tue", "<2026-01-02 Fri>--<2026-01-04 Sun +1d>"), state(planning("5 Mon", "<2026-01-01 Thu>--<2026-01-03 Sat +1d>"), "DONE"))
  T.eq(planning("6 Tue", "<2026-01-01 Thu +0d>"), state(planning("5 Mon", "<2026-01-01 Thu +0d>"), "DONE"))
  local two = quiet .. "* TODO X\n:PROPERTIES:\n:A: <2026-01-0%s +1d> <2026-01-0%s +1d>\n:END:"
  T.eq(two:format("6 Tue", "7 Wed"), state(two:format("5 Mon", "6 Tue"), "DONE"))
  T.eq("#+STARTUP: nologrepeat\n* TODO X\nSCHEDULED: <2026-01-06 Tue +1d>", (act(quiet .. "* TODO X\nSCHEDULED: <2026-01-05 Mon +1d>", "set", { state = "DONE", planning = { closed = STAMP } })))
end)

T.test("which rule wins when several ask for a line", function()
  local both = "#+STARTUP: lognotedone\n#+TODO: TODO | DONE(d!)\n"
  local new, report = act(both .. "* TODO X", "set", { state = "DONE" })
  T.eq({ both .. "* DONE X\nCLOSED: " .. STAMP .. drawer("LOGBOOK", DONE_LINE), {} }, { new, report.questions })
  local again = "#+STARTUP: lognoterepeat\n#+TODO: TODO | DONE(d!)\n* TODO X\nSCHEDULED: <2026-01-05 Mon +1d>"
  T.eq({ "state" }, select(2, act(again, "set", { state = "DONE" })).questions)
  T.eq("* TODO X", state("* X\nCLOSED: [2026-01-01 Thu]", "TODO"))
  local timed = "#+STARTUP: logreschedule\n* X\nSCHEDULED: "
  T.eq(timed .. "<2026-01-08 Thu>" .. drawer("LOGBOOK", '- Rescheduled from "[2026-01-05 Mon]" on ' .. STAMP .. " \\\\\n  n"), (act(timed .. "<2026-01-05 Mon>", "set", { planning = { scheduled = "<2026-01-08 Thu>" }, note = "n" })))
  local property = "\n:PROPERTIES:\n:REPEAT_TO_STATE: Q\n:END:"
  config.setup({ repeat_to_state = true })
  local quiet = "#+STARTUP: nologrepeat\n#+TODO: A B | C\n"
  T.eq(quiet .. "* A X\nSCHEDULED: <2026-01-06 Tue +1d>" .. property, state(quiet .. "* B X\nSCHEDULED: <2026-01-05 Mon +1d>" .. property, "C"))
  config.setup()
end)

T.test("log marks that Emacs does not read are ignored", function()
  for _, mark in ipairs({ "ab!", "!t", "t!!", "t!/" }) do
    local rules = "#+STARTUP: nologdone\n#+TODO: TODO | DONE(" .. mark .. ")\n"
    T.eq(rules .. "* DONE X", state(rules .. "* TODO X", "DONE"))
  end
  local wide = "#+STARTUP: nologdone\n#+TODO: 待办 | D(d!)\n"
  T.eq(wide .. "* D X" .. drawer("LOGBOOK", '- State "D"          from "待办"       ' .. STAMP), state(wide .. "* 待办 X", "D"))
end)

T.test("indentation follows the lines around", function()
  local properties = "* X\n  :PROPERTIES:\n  :A: 1\n  :END:"
  T.eq(properties .. "\n  :LOGBOOK:\n  CLOCK: " .. STAMP .. "\n  :END:", (act(properties, "clock_in")))
  T.eq("* X\n  CLOCK: [2026-01-05 Mon 11:05]--" .. STAMP .. " =>  1:00\n  - n\n    m", (act("* X\n  CLOCK: [2026-01-05 Mon 11:05]  ", "clock_out", "\n \nn\r\nm")))
end)

T.test("cancelling a clock leaves the text around it", function()
  local open = "\n:LOGBOOK:\n\nCLOCK: " .. STAMP .. "\n\n:END:\n"
  T.eq("* X\ntext", (act("* X" .. open .. "text", "clock_cancel")))
  T.eq("* X\n- a\n- b", (act("* X\n- a" .. open .. "- b", "clock_cancel")))
  T.eq("* X\n:LOGBOOK:\n\n\n:END:\n:PROPERTIES:\n:ID: 1\n:END:", (act("* X" .. open .. ":PROPERTIES:\n:ID: 1\n:END:", "clock_cancel")))
end)

T.test("wrong notes and times", function()
  T.eq("invalid: a note cannot hold a carriage return or a NUL character", (act("* X", "note", "a\rb")))
  T.eq("invalid: a note is text", (act("* X", "note", 5)))
  T.eq("invalid: this kind of note is not known", (act("* X", "note", "a", "other")))
  local lines = { "* X" }
  local settings = config.for_lines(lines)
  local o = parse.outline(lines, settings)
  T.eq("CLOCK: " .. STAMP, logbook.clock_in(o, settings, o.headings[1], { year = 2026, month = 1, day = 5, hour = 12, min = 5 })[3])
  T.eq(true, logbook.clock_in(o, settings, o.headings[1])[3]:find("^CLOCK: %[%d%d%d%d%-%d%d%-%d%d %a+ %d%d:%d%d%]$") ~= nil)
end)

T.test("a number or nil in CLOCK_INTO_DRAWER", function()
  local function property(value) return "* X\n:PROPERTIES:\n:CLOCK_INTO_DRAWER: " .. value .. "\n:END:" end
  T.eq(property("2") .. drawer("LOGBOOK", "CLOCK: " .. STAMP), (act(property("2"), "clock_in")))
  T.eq(property("nil"), (act(property("nil") .. drawer("LOGBOOK", "CLOCK: " .. STAMP), "clock_cancel")))
end)

T.test("a state with two marks uses the first when it is entered", function()
  local rules = "#+STARTUP: nologdone\n#+TODO: TODO | DONE(d@/!)\n"
  T.eq({ "state" }, select(2, act(rules .. "* TODO X", "set", { state = "DONE" })).questions)
end)

T.test("a repeating entry is not dropped with a fixed one", function()
  local quiet = "#+STARTUP: nologrepeat\n* TODO X\n"
  T.eq(quiet .. "SCHEDULED: <2026-01-06 Tue +1d> SCHEDULED: <2026-01-02 Fri>", state(quiet .. "SCHEDULED: <2026-01-05 Mon +1d> SCHEDULED: <2026-01-02 Fri>", "DONE"))
  local new, report = act(quiet .. "DEADLINE: <2026-01-05 Mon +1d> SCHEDULED: <2026-01-02 Fri> SCHEDULED: <2026-01-03 Sat>", "set", { state = "DONE" })
  T.eq({ quiet .. "DEADLINE: <2026-01-06 Tue +1d>", { "<2026-01-02 Fri>", "<2026-01-03 Sat>" } }, { new, report.dropped })
end)

T.test("dates in captions repeat", function()
  local text = "#+STARTUP: nologrepeat\n* TODO X\n#+caption[a: <2026-01-0%s +1d>]: b <2026-01-0%s +1d>\n#+attr_html: <2026-01-05 Mon +1d>\n| a |"
  T.eq(text:format("6 Tue", "6 Tue"), state(text:format("5 Mon", "5 Mon"), "DONE"))
  local quiet = "#+STARTUP: nologrepeat\n* TODO X\n#+caption[<2026-01-0%s +1d>]: b\n| a |"
  T.eq(quiet:format("6 Tue"), state(quiet:format("5 Mon"), "DONE"))
  T.eq("#+STARTUP: nologdone\n* DONE X\n#+plot: <2026-01-05 Mon +1d>\n| a |", state("#+STARTUP: nologdone\n* TODO X\n#+plot: <2026-01-05 Mon +1d>\n| a |", "DONE"))
end)

T.test("a log line does not join a list of another type", function()
  local note = "- Note taken on " .. STAMP .. " \\\\\n  n\n"
  local flat = "#+STARTUP: nologdrawer\n* X\n"
  for _, list in ipairs({ "1. a\n2. b", "- t :: b\n- u :: c" }) do
    T.eq(flat .. note .. "\n\n" .. list, (act(flat .. list, "note", "n")))
    T.eq(flat .. note .. "\n\n" .. list, (act(flat .. "\n" .. list, "note", "n")))
    T.eq("* X\n:LOGBOOK:\n" .. note .. "\n\n" .. list .. "\n:END:", (act("* X\n:LOGBOOK:\n" .. list .. "\n:END:", "note", "n")))
  end
  T.eq(flat .. note .. "- a", (act(flat .. "- a", "note", "n")))
  T.eq(flat .. note .. "\n\n\n1. a", (act(flat .. "\n\n\n1. a", "note", "n")))
  T.eq("* X\n:LOGBOOK:\n" .. note .. ":END:\n1. a", (act("* X\n1. a", "note", "n")))
  T.eq("* X\nCLOCK: [2026-01-05 Mon 11:05]--" .. STAMP .. " =>  1:00\n- n\n\n\n  text", (act("* X\nCLOCK: [2026-01-05 Mon 11:05]\n  text", "clock_out", "n")))
  local between = "* X\n- a\n:LOGBOOK:\n%s:END:\n1. b"
  T.eq(between:format(""), (act(between:format("CLOCK: " .. STAMP .. "\n"), "clock_cancel")))
end)

T.test("the report names what was not done", function()
  local _, report = act("* TODO X\nSCHEDULED: <2026-01-05 Mon +1d>\nCLOCK: [2026-01-06 Tue 10:00]", "set", { state = "DONE", planning = { closed = STAMP } })
  T.eq({ true, 1, {} }, { report.closed_ignored, report.open_clocks, report.minutes })
  _, report = act("* TODO X", "set", { state = "DONE" })
  T.eq({ false, 0, {} }, { report.closed_ignored, report.open_clocks, report.dropped })
end)

T.test("details of dates, clocks and counters", function()
  local quiet = "#+STARTUP: nologrepeat\n* TODO X\n"
  T.eq(quiet .. "- [ ] <2026-01-06 Tue +1d>\n#+begin_verse\n#+end_verse", state(quiet .. "- [ ] <2026-01-05 Mon +1d>\n#+begin_verse\n#+end_verse", "DONE"))
  T.eq("* p [5/9]\n** TODO X", state("* p [5/9]\n** TODO X", "TODO"))
  T.eq("* Y [100%]\n** DONE a", (act("* X\n** DONE a", "set", { title = "Y [%]" })))
  T.eq("invalid: no clock is running in this heading", (act("* X\nCLOCK: [2026-01-05 Mon 10:00] => 1:00", "clock_out")))
  T.eq("invalid: the repeating date <2026-01-05 Mon +1d>--<2026-02-31 Tue> is not in the calendar", state("* TODO X\nSCHEDULED: <2026-01-05 Mon +1d>--<2026-02-31 Tue>", "DONE"))
  T.eq("invalid: a note needs a new state or a date that is logged", (act("* TODO X", "set", { state = false, note = "n" })))
  local empty = "* X\n:PROPERTIES:\n:CLOCK_INTO_DRAWER:\n:END:"
  T.eq(empty .. drawer("LOGBOOK", "CLOCK: " .. STAMP), (act(empty, "clock_in")))
end)

T.test("words in LOGGING", function()
  local function text(kind, value) return "#+TODO: TODO | DONE\n* " .. kind .. " X" .. "%s\n:PROPERTIES:\n:LOGGING: " .. value .. "\n:END:" end
  T.eq(text("DONE", "logreschedule Q(!) LOGDONE"):format("\nCLOSED: " .. STAMP), state(text("TODO", "logreschedule Q(!) LOGDONE"):format(""), "DONE"))
end)

T.test("a table that cannot be text is refused", function()
  local odd = setmetatable({}, { __tostring = function() return 5 end })
  T.eq("invalid: the state given is not defined in this file", state("* X", odd))
  T.eq("invalid: a title is one line without spaces around it", (act("* X", "set", { title = odd })))
end)

T.test("dates in rule lines and citations do not repeat", function()
  local rules = "#+STARTUP: nologdone nologrepeat\n"
  for _, text in ipairs({ "| a |\n|-- <2026-01-05 Mon +1d>", "see [cite:@k <2026-01-05 Mon +1d>]" }) do
    T.eq(rules .. "* DONE X\n" .. text, state(rules .. "* TODO X\n" .. text, "DONE"))
  end
  T.eq(rules .. "* TODO X\n|<2026-01-06 Tue +1d>|", state(rules .. "* TODO X\n|<2026-01-05 Mon +1d>|", "DONE"))
  T.eq(rules .. "* TODO X\n|| <2026-01-06 Tue +1d>|", state(rules .. "* TODO X\n|| <2026-01-05 Mon +1d>|", "DONE"))
end)

T.test("a clock note keeps the text below it apart", function()
  local open, closed = "CLOCK: [2026-01-05 Mon 11:05]", "CLOCK: [2026-01-05 Mon 11:05]--" .. STAMP .. " =>  1:00"
  T.eq("* X\n  " .. closed .. "\n  - n\n\n\n\ttext", (act("* X\n  " .. open .. "\n\ttext", "clock_out", "n")))
  T.eq("* X\n\t" .. closed .. "\n\t- n\n  text", (act("* X\n\t" .. open .. "\n  text", "clock_out", "n")))
  T.eq("* X\n" .. closed .. "\n- 1 :: 2\n\n\n- a", (act("* X\n" .. open .. "\n- a", "clock_out", "1 :: 2")))
  T.eq("* X\n" .. closed .. "\n- 1 ::\n- a :: b", (act("* X\n" .. open .. "\n- a :: b", "clock_out", "1 ::")))
  T.eq("* X\n" .. closed .. "\n- n\n\n\n- a :: b", (act("* X\n" .. open .. "\n- a :: b", "clock_out", "n")))
end)

T.test("an empty note with a change is refused", function()
  T.eq("invalid: the note is empty", (act("* TODO X", "set", { state = "DONE", note = " \n" })))
end)

T.test("a refusal names the line of the text that was given", function()
  local text = "* TODO X\n%s:LOGBOOK:\n- old\n  #+end_quote\n:END:"
  T.eq("invalid: the change would give line 3 another meaning", (act(text:format(""), "set", { state = "DONE", note = "#+begin_quote" })))
  T.eq("invalid: the change would give line 4 another meaning", (act(text:format("SCHEDULED: <2026-01-05 Mon +1d>\n"), "set", { state = "DONE", note = "#+begin_quote" })))
end)

T.test("a wrong drawer name matters only when a line is logged", function()
  local own = "\n:PROPERTIES:\n:LOG_INTO_DRAWER: my log\n:END:"
  T.eq("* DONE X\nCLOSED: " .. STAMP .. own, state("* TODO X" .. own, "DONE"))
end)

T.test("bookkeeping cannot be requested", function()
  T.eq("invalid: bookkeeping is not a field of a heading", (act("* X", "set", { bookkeeping = true, properties = { { name = "LAST_REPEAT", value = "x" } } })))
end)

T.test("a clock between blank lines of an item can be cancelled", function()
  T.eq("* X\n- a\n\n  b", (act("* X\n- a\n\n  CLOCK: [2026-01-05 Mon 10:00]\n\n  b", "clock_cancel")))
  T.eq("* X\na\n\n\nb", (act("* X\na\n\nCLOCK: [2026-01-05 Mon 10:00]\n\nb", "clock_cancel")))
end)

T.test("a wrong drawer name keeps the dates of the usual drawer", function()
  local text = "#+STARTUP: nologdone nologrepeat\n* TODO X\nSCHEDULED: <2026-01-0%s +1d>\n:PROPERTIES:\n:LOG_INTO_DRAWER: a b\n:END:\n:LOGBOOK:\n- old <2026-01-01 Thu +1w>\n:END:"
  T.eq(text:format("6 Tue"), state(text:format("5 Mon"), "DONE"))
end)

T.test("a clock beside one blank line leaves it", function()
  T.eq("* X\na\n\nb", (act("* X\na\nCLOCK: [2026-01-05 Mon 10:00]\n\nb", "clock_cancel")))
end)

T.test("an open clock line is known and closed by its start", function()
  local lines = { "* A", "CLOCK: [2026-01-05 Mon 09:00]", "CLOCK: [2026-01-05 Mon 08:00]--[2026-01-05 Mon 08:30] =>  0:30", "* B", "CLOCK: [2026-01-05 Mon 07:00]" }
  local outline = parse.outline(lines, config.for_lines(lines))
  local function at(hour, minute) return { year = 2026, month = 1, day = 5, hour = hour, minute = minute } end
  local open = logbook.open_clocks(outline, parse.section(outline, outline.headings[1]))
  local function runs(hour, minute) return logbook.same_start(open[1], at(hour, minute)) end
  T.eq({ 1, true, false, false }, { #open, runs(9, 0), runs(9, 1), runs(8, 0) })
  T.eq(false, logbook.same_start({ start = vim.tbl_extend("force", at(9, 0), { valid = false }) }, at(9, 0)))
  local two = { "* A", "CLOCK: [2026-01-05 Mon 09:00]", "CLOCK: [2026-01-05 Mon 08:00]" }
  outline = parse.outline(two, config.for_lines(two))
  local new = logbook.clock_out(outline, outline.settings, outline.headings[1], at(9, 30), nil, at(8, 0))
  T.eq({ "* A", "CLOCK: [2026-01-05 Mon 09:00]", "CLOCK: [2026-01-05 Mon 08:00]--[2026-01-05 Mon 09:30] =>  1:30" }, new)
  local _, problem = logbook.clock_out(outline, outline.settings, outline.headings[1], at(9, 30), nil, at(7, 0))
  T.eq("no clock with this start is running in this heading", problem.message)
  T.eq("running_clock", select(2, logbook.clock_in(outline, outline.settings, outline.headings[1], at(9, 30))).reason)
  T.eq(2 + 1, #vim.tbl_filter(function(line) return line:find("%]$") ~= nil end, (logbook.clock_in(outline, outline.settings, outline.headings[1], at(9, 30), true))))
end)

T.test("the newest note is the topmost entry with text below its first line", function()
  local function newest(entries, name)
    local lines = vim.split("* A\n:LOGBOOK:\n" .. entries .. "\n:END:\nafter", "\n")
    local outline = parse.outline(lines, config.for_lines(lines))
    local found = logbook.newest_note(outline, outline.headings[1], name or "LOGBOOK")
    return found and { found.row, found.date or "no date" }
  end
  local note = "- Note taken on [2026-01-05 Mon 03:12] \\\\\n  text"
  local clocks = "CLOCK: [2026-01-05 Mon 09:00]\nCLOCK: [2026-01-05 Mon 08:00]--[2026-01-05 Mon 08:30] =>  0:30\n"
  local state = '- State "DONE"       from "TODO"       [2026-01-06 Tue 03:00]'
  T.eq({ 2, "[2026-01-05 Mon 03:12]" }, newest(note))
  T.eq({ 4, "[2026-01-05 Mon 03:12]" }, newest(clocks .. note))
  T.eq({ 3, "[2026-01-05 Mon 03:12]" }, newest(state .. "\n" .. note))
  T.eq({ 4, "[2026-01-05 Mon 03:12]" }, newest(state .. "\n\n" .. note))
  T.eq({ 2, "[2026-01-06 Tue 03:00]" }, newest(state .. " \\\\\n  result\n" .. note))
  T.eq({ 2, "[2026-01-07 Wed 03:00]" }, newest("- Note taken on [2026-01-07 Wed 03:00] \\\\\n  new\n" .. note))
  T.eq({ 2, "[2026-01-05 Mon 04:00]" }, newest('- Rescheduled from "[2026-01-04 Sun 03:00]" on [2026-01-05 Mon 04:00] \\\\\n  why'))
  for _, header in ipairs({ "Refiled on ", "CLOSING NOTE ", 'New deadline from "[2026-01-04 Sun]" on ',
    'Removed deadline, was "[2026-01-04 Sun]" on ', 'Not scheduled, was "[2026-01-04 Sun]" on ' }) do
    T.eq({ header, { 2, "[2026-01-05 Mon 04:00]" } }, { header, newest("- " .. header .. "[2026-01-05 Mon 04:00] \\\\\n  why") })
  end
  T.eq({ 3, "no date" }, newest("CLOCK: [2026-01-05 Mon 09:00]\n- measured since [2026-01-01 Thu 09:00]\n  and more"))
  T.eq({ 2, "no date" }, newest("- Note taken on Monday \\\\\n  text"))
  T.eq({}, { newest(clocks .. state), newest("- one line"), newest(note, "OTHER") })
  T.eq({ 2, "[2026-01-05 Mon 03:12]" }, newest(note, "logbook"))
end)
