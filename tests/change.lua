local T = ...
local change, config, parse = require("straps-org.change"), require("straps-org.config"), require("straps-org.parse")

local function edit(text, request, number)
  local lines = vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  local outline = parse.outline(lines, settings)
  if number ~= 0 then request.heading = outline.headings[number or 1] end
  local new, refused = change.fields(outline, settings, { request })
  if not new then return refused.reason .. ": " .. refused.message end
  return table.concat(new, "\n")
end

T.test("each part of a heading line changes and leaves the others", function()
  local line = "**  TODO [#A] COMMENT  a  b \t :x:y:  "
  T.eq("**  DONE [#A] COMMENT  a  b \t :x:y:  ", edit(line, { state = "DONE" }))
  T.eq("**  [#A] COMMENT  a  b \t :x:y:  ", edit(line, { state = false }))
  T.eq("**  TODO [#12] COMMENT  a  b \t :x:y:  ", edit(line, { priority = "12" }))
  T.eq("**  TODO COMMENT  a  b \t :x:y:  ", edit(line, { priority = false }))
  T.eq("**  TODO [#A] a  b \t :x:y:  ", edit(line, { commented = false }))
  T.eq("**  TODO [#A] COMMENT  new \t :x:y:  ", edit(line, { title = "new" }))
  T.eq("**  TODO [#A] COMMENT \t :x:y:  ", edit(line, { title = "" }))
  T.eq("**  TODO [#A] COMMENT  a  b \t :é@:  ", edit(line, { tags = { "é@" } }))
  T.eq("**  TODO [#A] COMMENT  a  b  ", edit(line, { tags = {} }))
end)

T.test("parts are added in the order that the parser reads", function()
  T.eq("* TODO [#B] COMMENT x :t:", edit("* x", { state = "TODO", priority = "B", commented = true, tags = { "t" } }))
  T.eq("* TODO", edit("* ", { state = "TODO" }))
  T.eq("* new", edit("* ", { title = "new" }))
  T.eq("* ", edit("* x", { title = "" }))
  T.eq("* TODO x", edit("* TODO [#A]x", { priority = false }))
  T.eq("* :t:", edit("* ", { tags = { "t" } }))
end)

T.test("spacing that a part needs is repaired", function()
  T.eq("*** :x:", edit("***  a\t:x:", { title = "" }))
  T.eq("* TODO [#A] COMMENT a", edit("* TODO [#A]  a", { commented = true }))
  T.eq("* DONE a", edit("* a", { state = "DONE" }))
  T.eq("* DONE :x:", edit("* DONE a\t:x:", { title = "" }))
end)

T.test("a change that gives other text a new meaning is refused", function()
  T.eq("invalid: the change would also alter the state", edit("* TODO DONE x", { state = false }))
  T.eq("invalid: the change would also alter the priority", edit("* TODO [#A] [#B] x", { priority = false }))
  T.eq("invalid: the change would also alter the title", edit("* x :a: :b:", { tags = {} }))
  T.eq("invalid: the change would also alter the state", edit("* x", { title = "DONE x" }))
  T.eq("invalid: the change would also alter the SCHEDULED date", edit("* x\nDEADLINE: <2026-01-05 Mon>\nSCHEDULED: <2026-01-05 Mon>", { planning = { deadline = false } }))
end)

T.test("values that a heading cannot hold are refused", function()
  local priority, tag, title = "a priority is one letter or a number below 65", "a tag holds only letters, digits and _ @ # %", "a title is one line without spaces around it"
  local name, value = "a property name is one word that does not end in +", "a property value is one line without spaces around it"
  for _, case in ipairs({
    { { state = "NOPE" }, "the state NOPE is not defined in this file" }, { { priority = "65" }, priority }, { { priority = "AB" }, priority }, { { title = "a\nb" }, title }, { { title = " a" }, title },
    { { tags = { "a b" } }, tag }, { { tags = { "a", "a" } }, "the tag a is given twice" }, { { commented = "yes" }, "commented is true or false" },
    { { planning = { scheduled = "soon" } }, "the date for SCHEDULED cannot be read" }, { { planning = { scheduled = "<2026-13-05>" } }, "the date for SCHEDULED cannot be read" },
    { { planning = { scheduled = "<2026-01-05> x" } }, "the date for SCHEDULED cannot be read" }, { { planning = { scheduled = "<2026-01-05>--<2026-13-05>" } }, "the date for SCHEDULED cannot be read" },
    { { planning = { scheduled = "[2026-01-05 Mon]" } }, "SCHEDULED needs a date in angle brackets" }, { { planning = { closed = "<2026-01-05 Mon>" } }, "CLOSED needs a date in square brackets" },
    { { planning = { other = false } }, "other is not a planning keyword" }, { { properties = { { name = "a b", value = "x" } } }, name }, { { properties = { { name = "a+", value = "x" } } }, name },
    { { properties = { { name = "end", value = "x" } } }, "the property name end is not allowed" }, { { properties = { { name = "a", value = "x\ny" } } }, value },
  }) do
    T.eq("invalid: " .. case[2], edit("* x", case[1]))
  end
  T.eq("invalid: the top of the file has no title", edit("a", { title = "x" }, 0))
end)

T.test("planning is added, changed and removed", function()
  T.eq("* x\nSCHEDULED: <2026-01-05 Mon>\nbody", edit("* x\nbody", { planning = { scheduled = "<2026-01-05 Mon>" } }))
  T.eq("* x\n  DEADLINE: <2026-01-06 Tue>  SCHEDULED: <2026-01-05 Mon +1w>", edit("* x\n  DEADLINE: <2026-01-06 Tue>  SCHEDULED: <2025-01-01 Wed>", { planning = { scheduled = "<2026-01-05 Mon +1w>" } }))
  T.eq("* x\n  SCHEDULED: <2025-01-01 Wed>", edit("* x\n  DEADLINE: <2026-01-06 Tue>  SCHEDULED: <2025-01-01 Wed>", { planning = { deadline = false } }))
  T.eq("* x\n  DEADLINE: <2026-01-06 Tue>", edit("* x\n  DEADLINE: <2026-01-06 Tue>  SCHEDULED: <2025-01-01 Wed>", { planning = { scheduled = false } }))
  T.eq("* x\nbody", edit("* x\nSCHEDULED: <2025-01-01 Wed>\nbody", { planning = { scheduled = false } }))
  T.eq("* x\nSCHEDULED: <2025-01-01 Wed>", edit("* x\nSCHEDULED:", { planning = { scheduled = "<2025-01-01 Wed>" } }))
  T.eq("* x\nCLOSED: [2026-01-05 Mon]", edit("* x\nSCHEDULED: <2025-01-01 Wed>", { planning = { scheduled = false, closed = "[2026-01-05 Mon]" } }))
  T.eq("* x\nbody", edit("* x\nbody", { planning = { scheduled = false } }))
  T.eq("* x\nSCHEDULED: <2025-01-01 Wed> DEADLINE: <2026-01-06 Tue>", edit("* x\nSCHEDULED:DEADLINE: <2026-01-06 Tue>", { planning = { scheduled = "<2025-01-01 Wed>" } }))
  T.eq("* x\nSCHEDULED: <2024-01-01 Mon> SCHEDULED: <2025-01-01 Wed> SCHEDULED:", edit("* x\nSCHEDULED: <2024-01-01 Mon> SCHEDULED: <2024-01-02 Tue> SCHEDULED:", { planning = { scheduled = "<2025-01-01 Wed>" } }))
end)

T.test("text on the planning line is never lost", function()
  T.eq("invalid: the planning line has other text after SCHEDULED", edit("* x\nSCHEDULED: <2025-01-01 Wed> note", { planning = { scheduled = false } }))
  T.eq("* x\nSCHEDULED: <2025-01-02 Thu> note", edit("* x\nSCHEDULED: <2025-01-01 Wed> note", { planning = { scheduled = "<2025-01-02 Thu>" } }))
  T.eq("invalid: the planning line has text that is not a date after SCHEDULED", edit("* x\nSCHEDULED: soon", { planning = { scheduled = "<2025-01-02 Thu>" } }))
  T.eq("invalid: the planning line has a word that ends in SCHEDULED", edit("* x\nDEADLINE: RESCHEDULED: <2025-01-01 Wed>", { planning = { scheduled = false } }))
end)

T.test("properties are added, changed and removed", function()
  local text = "* x\nSCHEDULED: <2025-01-01 Wed>\n  :PROPERTIES:\n  :A:   1\n  :a+: 2\n  :B:\n  :END:\nbody"
  T.eq("* x\nSCHEDULED: <2025-01-01 Wed>\n  :PROPERTIES:\n  :A:   9\n  :B:\n  :END:\nbody", edit(text, { properties = { { name = "a", value = "9" } } }))
  T.eq("* x\nSCHEDULED: <2025-01-01 Wed>\n  :PROPERTIES:\n  :B: 3\n  :C: 4\n  :END:\nbody",
    edit(text, { properties = { { name = "B", value = "3" }, { name = "A", value = false }, { name = "C", value = "4" } } }))
  T.eq("* x\nSCHEDULED: <2025-01-01 Wed>\nbody", edit(text, { properties = { { name = "B", value = false }, { name = "A", value = false } } }))
  T.eq("* x\nSCHEDULED: <2025-01-01 Wed>\n:PROPERTIES:\n:ID: i\n:END:\nbody", edit("* x\nSCHEDULED: <2025-01-01 Wed>\nbody", { properties = { { name = "ID", value = "i" } } }))
  T.eq("* x\nSCHEDULED: <2025-01-01 Wed>\n:PROPERTIES:\n:ID: i\n:END:\nb", edit("* x\nb", { planning = { scheduled = "<2025-01-01 Wed>" }, properties = { { name = "ID", value = "i" } } }))
  T.eq(":PROPERTIES:\n:ID: i\n:END:\ntext\n* x", edit("text\n* x", { properties = { { name = "ID", value = "i" } } }, 0))
  T.eq("* x\n:PROPERTIES:\n:A: 3\n:END:", edit("* x\n:PROPERTIES:\n:A: 1\n:A: 2\n:END:", { properties = { { name = "A", value = "3" } } }))
  T.eq("* x", edit("* x", { properties = { { name = "ID", value = false } } }))
end)

T.test("requests of the wrong shape are refused", function()
  for _, case in ipairs({
    { { todo = "DONE" }, "todo is not a field of a heading" }, { { planning = "<2026-01-05>" }, "planning is a table of dates" }, { { planning = vim.NIL }, "planning is a table of dates" },
    { { planning = { deadline = { year = 2026 } } }, "the date for DEADLINE has no month" }, { { properties = { A = "1" } }, "properties are a list of names and values" },
    { { properties = { "A" } }, "properties are a list of names and values" }, { { planning = { deadline = "<2026-01-05 Mon]" } }, "the date for DEADLINE cannot be read" },
    { { properties = { { name = "last_repeat", value = false } } }, "last_repeat is written by the plugin only" }, { { properties = { { name = "AGENT_REQUESTS", value = "1" } } }, "AGENT_REQUESTS is written by the plugin only" },
  }) do
    T.eq("invalid: " .. case[2], edit("* x", case[1]))
  end
  T.eq("* x\n:PROPERTIES:\n:LAST_REPEAT: y\n:END:", edit("* x", { bookkeeping = true, properties = { { name = "LAST_REPEAT", value = "y" } } }))
end)

T.test("a drawer for the file goes below its first comments", function()
  T.eq("# -*- x -*-\n#\n:PROPERTIES:\n:ID: i\n:END:\n#+title: t\n* a", edit("# -*- x -*-\n#\n#+title: t\n* a", { properties = { { name = "ID", value = "i" } } }, 0))
end)

T.test("several entries of one keyword are removed in one pass", function()
  T.eq("* x\nDEADLINE: <2026-01-06 Tue>", edit("* x\nSCHEDULED: <2025-01-01 Wed>  SCHEDULED: DEADLINE: <2026-01-06 Tue> SCHEDULED: <2025-01-01 Wed>", { planning = { scheduled = false } }))
end)

T.test("insertions at one line go in the order fields, body, headings", function()
  T.eq({ "* a", "p", "b", "** n" }, change.apply({ "* a" }, { { from = 1, to = 1, lines = { "** n" }, rank = 2 }, { from = 1, to = 1, lines = { "b" }, rank = 1 }, { from = 1, to = 1, lines = { "p" } } }))
end)

T.test("two changes to one field overlap, and changes to several headings combine", function()
  local lines = { "* a", "** b", "* c" }
  local settings = config.for_lines(lines)
  local o = parse.outline(lines, settings)
  local h = o.headings
  local new = change.fields(o, settings, { { heading = h[3], state = "TODO" }, { heading = h[1], properties = { { name = "A", value = "1" } } }, { heading = h[2], title = "z" }, { heading = h[1], state = "DONE" } })
  T.eq({ "* DONE a", ":PROPERTIES:", ":A: 1", ":END:", "** z", "* TODO c" }, new)
  T.eq({ "* a", "** b", "* c" }, lines)
  local none, refused = change.fields(o, settings, { { heading = h[1], state = "TODO" }, { heading = h[1], state = "DONE" } })
  T.eq({ nil, "overlap" }, { none, refused.reason })
  none, refused = change.fields(o, settings, { { heading = h[1], properties = { { name = "a", value = "1" } } }, { heading = h[1], properties = { { name = "A", value = "2" } } } })
  T.eq("overlap", refused.reason)
  none, refused = change.fields(o, settings, { { heading = h[1], planning = { closed = false } }, { heading = h[1], planning = { closed = false } } })
  T.eq("overlap", refused.reason)
end)

T.test("line ranges apply in order and must not cross", function()
  T.eq({ "x", "y", "B", "c" }, change.apply({ "a", "b", "c" }, { { from = 1, to = 2, lines = { "B" } }, { from = 0, to = 1, lines = {} }, { from = 1, to = 1, lines = { "x" } }, { from = 1, to = 1, lines = { "y" } } }))
  T.eq(false, (pcall(change.apply, { "a", "b", "c" }, { { from = 0, to = 2, lines = {} }, { from = 1, to = 3, lines = {} } })))
end)

T.test("a title set without its counter keeps the counter", function()
  T.eq("* TODO b [1/2] [50%] :t:", edit("* TODO a [1/2] x [50%] :t:", { title = "b" }))
  T.eq("* b [0/0]", edit("* a [1/2]", { title = "b [0/0]" }))
  T.eq("* b", edit("* a =[1/2]=", { title = "b" }))
  T.eq("* [1/2]", edit("* a [1/2]", { title = "" }))
end)

T.test("dates, headings and lists of the wrong shape are refused", function()
  local day = { year = 2026, month = 1, day = 5, active = true }
  for _, extra in ipairs({ { hour = "x" }, { hour = 1, minute = "x" }, { repeater = "x" }, { repeater = {} }, { warning = {} }, { stop = "x" } }) do
    T.eq("invalid: the date for DEADLINE cannot be read", edit("* x", { planning = { deadline = vim.tbl_extend("force", day, extra) } }))
  end
  local lines = { "* x" }
  local settings = config.for_lines(lines)
  local outline = parse.outline(lines, settings)
  local function message(requests) return (select(2, change.fields(outline, settings, requests)) or {}).message end
  T.eq({ "the changes are a list", "the changes are a list" }, { message(nil), message({ heading = outline.headings[1], title = "z" }) })
  for _, wrong in ipairs({ 1, "x", {}, parse.outline(lines, settings).headings[1] }) do
    T.eq("the heading does not belong to this text", message({ { heading = wrong, title = "z" } }))
  end
end)

T.test("a date table must be written as given", function()
  local function set(extra) return edit("* x", { planning = { deadline = vim.tbl_extend("force", { year = 2026, month = 1, day = 5, active = true }, extra) } }) end
  T.eq("* x\nDEADLINE: <2026-01-05 Mon 10:00>", set({ hour = 10 }))
  T.eq("* x\nDEADLINE: <2026-01-05 Mon>--<2026-01-06 Tue>", set({ stop = { year = 2026, month = 1, day = 6 } }))
  for _, extra in ipairs({ { month = 1.7 }, { hour = 10.5 }, { minute = 5 } }) do T.eq("invalid: the date for DEADLINE has a part that cannot be written", set(extra)) end
  T.eq("invalid: repeter is not a part of a date", set({ repeter = "+1w" }))
end)

T.test("the names of drawers are not property names", function()
  T.eq("invalid: the property name PROPERTIES is not allowed", edit("* x", { properties = { { name = "PROPERTIES", value = "1" } } }))
end)

T.test("a date that was read can be written back, changed or not", function()
  local date = require("straps-org.date")
  for _, text in ipairs({ "<2026-01-05 Mon>", "<2026-01-05 Mon 10:00>", "<2026-01-05 Mon 10:00-11:30 +1w/2w -2d>", "<2026-01-05 Mon>--<2026-01-06 Tue>", "<2026-01-05>" }) do
    T.eq("* x\nDEADLINE: " .. text, edit("* x", { planning = { deadline = date.at(text, 0) } }))
  end
  T.eq("* x\nDEADLINE: <2026-01-06 Tue>", edit("* x", { planning = { deadline = date.add(date.at("<2026-01-05 Mon>", 0), 1, "d") } }))
  T.eq("invalid: the date for DEADLINE cannot be read", edit("* x", { planning = { deadline = "<2026-01-05 Mon]--<2026-01-06 Tue>" } }))
end)

T.test("the end of a date range is checked like its start", function()
  local function set(stop, active)
    return edit("* x", { planning = { deadline = { year = 2026, month = 1, day = 5, active = active == nil or active, stop = vim.tbl_extend("force", { year = 2026, month = 1, day = 6 }, stop) } } })
  end
  T.eq("invalid: the date for DEADLINE has no month", set({ month = false }))
  T.eq("invalid: repeter is not a part of a date", set({ repeter = "+1w" }))
  T.eq("invalid: both ends of a date have the same brackets", set({ active = false }))
  T.eq("invalid: the date for DEADLINE has a part that cannot be written", set({ minute = 5 }))
  T.eq("invalid: active is true or false", set({}, "x"))
  T.eq("invalid: the date for DEADLINE cannot be read", set({ stop = { year = 2026, month = 1, day = 7 } }))
  T.eq("invalid: the date for DEADLINE cannot be read", edit("* x", { planning = { deadline = "<2026-01-05 Mon>--<2026-01-06 Tue]" } }))
  T.eq("* x\nDEADLINE: <2026-01-05 Mon>--<2026-01-06 Tue 10:00-11:00>", set({ hour = 10, end_hour = 11 }))
end)

T.test("a title with outer spaces is refused with and without a counter", function()
  local message = "invalid: a title is one line without spaces around it"
  T.eq({ message, message }, { edit("* x [1/2]", { title = "b " }), edit("* x", { title = "b " }) })
end)
