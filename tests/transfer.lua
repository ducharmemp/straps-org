local T = ...
local address, config = require("straps-org.address"), require("straps-org.config")
local parse, transfer = require("straps-org.parse"), require("straps-org.transfer")

local NOW = { year = 2026, month = 1, day = 5, hour = 10, minute = 0 }
local TIME = ":ARCHIVE_TIME: 2026-01-05 Mon 10:00\n:ARCHIVE_FILE: /x/a.org\n"

local function open(text, path)
  local lines = text == "" and {} or vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  return { outline = parse.outline(lines, settings), settings = settings, path = path or "/x/a.org" }
end
local function at(...) return { path = { ... } } end
local function between(source, destination, operation, context)
  local from, to = open(source), open(destination, "/x/b.org")
  local out, problem = transfer.between(from, to, operation, vim.tbl_extend("force", { now = NOW }, context or {}))
  if not out then return problem.reason, problem end
  return table.concat(out.source, "\n"), table.concat(out.destination, "\n"), out
end
local function within(source, operation, context)
  local out, problem = transfer.within(open(source), operation, vim.tbl_extend("force", { now = NOW }, context or {}))
  if not out then return problem.reason, problem end
  return table.concat(out.source, "\n"), out.results[1]
end
local function location(source, path, operation)
  local out, problem = transfer.location(open(source, path), operation or { op = "archive", at = at("A") })
  return out and { out.file, out.heading } or problem.message
end

T.test("a heading moves to another file with its clocks and the counters follow", function()
  local clock = "CLOCK: [2026-01-04 Sun 10:00]--[2026-01-04 Sun 11:00] =>  1:00"
  local source = "* P [1/2]\n** DONE A\n:PROPERTIES:\n:ID: n\n:LAST_REPEAT: [2026-01-01 Thu 10:00]\n:END:\n" .. clock .. "\n*** a\n** TODO B"
  local old, new, out = between(source, "* X [0/1]\n** TODO Y\n* Z", { op = "refile", at = at("P", "A"), to = at("X") })
  T.eq("* P [0/1]\n** TODO B", old)
  T.eq("* X [1/2]\n** TODO Y\n" .. source:match("%*%* DONE A.-\n%*%*%* a") .. "\n* Z", new)
  T.eq({ { id = "n" }, 3, true, nil }, { out.results[1].address, out.results[1].line, out.has_id, out.results[1].other_states })
end)

T.test("a heading takes the level of its place", function()
  local source = "* P\n** A\n*** a\n* Q"
  for _, case in ipairs({
    { nil, "last", "* X\n** Y\n* A\n** a" }, { nil, "first", "* A\n** a\n* X\n** Y" }, { at("X"), "first", "* X\n** A\n*** a\n** Y" },
    { at("X", "Y"), "last", "* X\n** Y\n*** A\n**** a" }, { at("X", "Y"), "before", "* X\n** A\n*** a\n** Y" }, { at("X"), "after", "* X\n** Y\n* A\n** a" },
  }) do
    local old, new = between(source, "* X\n** Y", { op = "refile", at = at("P", "A"), to = case[1], place = case[2] })
    T.eq({ "* P\n* Q", case[3] }, { old, new })
  end
  T.eq("* A\n** a", select(2, between(source, "", { op = "refile", at = at("P", "A") })))
end)

T.test("states that the other file does not know are named", function()
  local _, new, out = between("#+TODO: WAIT | OK\n* WAIT A\n** OK a\n** TODO b", "", { op = "refile", at = at("A") })
  T.eq({ "* WAIT A\n** OK a\n** TODO b", { "WAIT", "OK", "TODO" } }, { new, out.results[1].other_states })
  _, _, out = between("#+TODO: A B | C\n* B A", "#+TODO: C | A B\n* P", { op = "refile", at = at("A") })
  T.eq({ "B" }, out.results[1].other_states)
end)

T.test("what cannot move to another file is refused", function()
  local clock = "CLOCK: [2026-01-04 Sun 10:00]"
  local function reason(source, destination, more, context)
    return (between(source, destination, vim.tbl_extend("force", { op = "refile", at = at("A") }, more or {}), context))
  end
  T.eq("running_clock", reason("* A\n** B\n" .. clock, ""))
  T.eq("duplicate_id", reason("* A\n:PROPERTIES:\n:ID: n\n:END:", "* B\n:PROPERTIES:\n:ID: n\n:END:"))
  T.eq("missing", reason("* A", "* B", { to = at("C") }))
  T.eq("missing", reason("* B", ""))
  T.eq("invalid", reason("* A", "", { at = { preamble = true } }))
  T.eq("invalid", reason("* A", "", {}, { checked = true }))
  T.eq("stale", reason("* A", "", { revisions = { subtree = "x" } }))
  T.eq("invalid", reason("* A", "", { place = "before" }))
  T.eq({ "invalid", "invalid" }, { reason("* A", "", { to = false }), reason("* A", "", { revisions = false }) })
end)

T.test("an agent cannot move a heading to a place that limits it less", function()
  local agent = { agent = true }
  config.setup({ agents = { models = { "small", "large" } } })
  local function limit(...) return "\n:PROPERTIES:\n" .. table.concat({ ... }, "\n") .. "\n:END:" end
  local function moved(old, new, own)
    local from, to, operation = "* P" .. old .. "\n** B" .. (own or ""), "* C" .. new, { op = "refile", at = at("P", "B"), to = at("C") }
    local outside, inside = between(from, to, operation, agent), within(from .. "\n" .. to, operation, agent)
    T.eq({ old, new, inside == "protected" }, { old, new, outside == "protected" })
    return outside == "protected" and "refused" or outside == "* P" .. old and "moved" or outside
  end
  local read, more = limit(":TOOLS: read"), limit(":TOOLS: read exec")
  for _, case in ipairs({
    { "refused", read, "" }, { "refused", read, more }, { "refused", read, limit(":TOOLS: exec") }, { "moved", more, read }, { "moved", "", read },
    { "moved", read, limit(":TOOLS+: read") }, { "refused", read, "", more }, { "moved", more, "", read }, { "refused", more, "", limit(":X: 1") },
    { "refused", limit(":BUDGET: 10"), limit(":BUDGET: 11") }, { "refused", limit(":BUDGET: 10"), "" }, { "moved", limit(":BUDGET: 10"), limit(":BUDGET: 9") },
    { "refused", limit(":MODEL: small"), limit(":MODEL: large") }, { "refused", limit(":MODEL: small"), "" }, { "moved", "", limit(":MODEL: small") },
    { "refused", limit(":BUDGET: 0"), "" }, { "moved", limit(":BUDGET: 0"), limit(":BUDGET: x") },
  }) do
    T.eq(case, { moved(case[2], case[3], case[4]), case[2], case[3], case[4] })
  end
  local function reason(source, destination, where, to)
    return (between(source, destination, { op = "refile", at = where, to = to }, agent))
  end
  T.eq("* P1" .. read .. "\n** P2" .. more, reason("* P1" .. read .. "\n** P2" .. more .. "\n*** H", "* Q" .. read, at("P1", "P2", "H"), at("Q")))
  T.eq("protected", reason("* P1" .. read .. "\n** P2" .. more .. "\n*** H", "* Q" .. more, at("P1", "P2", "H"), at("Q")))
  T.eq("", reason("* A\n** B" .. read, "", at("A")))
  T.eq("protected", reason("#+PROPERTY: MODEL small\n* B", "", at("B")))
  T.eq("#+PROPERTY: TOOLS read", reason("#+PROPERTY: TOOLS read\n* B", "#+PROPERTY: TOOLS read", at("B")))
  local archive = "#+ARCHIVE: ::* Old\n* P" .. read .. "\n** H" .. more
  local result, problem = within(archive, { op = "archive", at = at("P", "H") }, agent)
  T.eq({ "protected", 'an agent cannot move "H" there, because TOOLS would limit it less' }, { result, problem.message })
  T.eq(true, (within("#+ARCHIVE: ::* Old\n* H" .. read, { op = "archive", at = at("H") }, agent)):find("* Old\n** H\n", 1, true) ~= nil)
  for _, name in ipairs({ "TOOLS", "MODEL", "BUDGET", "DEPENDS", "CHECK", "AUTOSTART" }) do
    local line = "\n#+PROPERTY: " .. name .. " x"
    T.eq({ name, "protected" }, { name, reason("* A" .. line .. "\n* B", "* C", at("A")) })
    T.eq({ name, "protected" }, { name, reason("* A" .. line .. "\n* B" .. line, "* C", at("A")) })
    T.eq({ name, "protected" }, { name, reason("* A" .. line .. "\n* B", "* C" .. line, at("A")) })
  end
  T.eq("* P" .. read, (between("* P" .. read .. "\n** B", "", { op = "refile", at = at("P", "B") })))
  config.setup()
end)

T.test("an agent moves a heading with the control characters that it already holds", function()
  local AGENT = { agent = true }
  local operation = { op = "refile", at = at("A \1"), to = at("Z") }
  local function moved(text, what) return vim.list_slice({ between(text, "* Z", what, AGENT) }, 1, 2) end
  T.eq({ "* B", "* Z\n** A \1\n\12" }, moved("* A \1\n\12\n* B", operation))
  local modeline = "# vim: ff=mac"
  T.eq({ "* B", "* Z\n** A\n" .. modeline }, moved("* A\n" .. modeline .. "\n* B", { op = "refile", at = at("A"), to = at("Z") }))
end)

T.test("an agent archives a heading below a title that Vim reads as a modeline", function()
  local _, destination = between("* Use vim: binary files\n** A", "", { op = "archive", at = at("Use vim: binary files", "A") }, { agent = true })
  T.eq(true, destination:find("Use vim: binary files", 1, true) ~= nil)
end)

T.test("the archive setting names a file, a heading or both", function()
  T.eq({ "/x/a.org_archive" }, location("* A"))
  T.eq({ "/x/old/a.org", "* Old" }, location("#+ARCHIVE: old/%s::* Old\n* A"))
  T.eq({ "~/all.org" }, location("* A\n:PROPERTIES:\n:ARCHIVE: ~/all.org::\n:END:"))
  T.eq({ "/y/b.org" }, location("* P\n:PROPERTIES:\n:ARCHIVE: /y/b.org\n:END:\n** A", nil, { op = "archive", at = at("P", "A") }))
  T.eq({ nil, "* Old" }, location("#+PROPERTY: ARCHIVE ::* Old\n* A"))
  T.eq({ nil, "** Old" }, location("#+ARCHIVE: ::** Old\n* A", "/x/a.org_archive"))
  T.eq({ "/x/a.org_archive" }, location("#+ARCHIVE: %s::\n* A", "/x/a.org_archive"))
  T.eq({ "/x/50%.org_archive" }, location("* A", "/x/50%.org"))
  T.eq("/x/a.org_archive is an archive file already", location("* A", "/x/a.org_archive"))
  T.eq({ {}, { "/x/a.org" } }, { location("#+ARCHIVE: ::\n* A"), location("#+ARCHIVE: %s::\n* A") })
  T.eq({ "/x/b.org", "* From a.org 5%" }, location("#+ARCHIVE: b.org::* From %s 5%%\n* A"))
  T.eq({ "/x/b.org", "* x :: y" }, location("#+ARCHIVE: b.org::* x :: y\n* A"))
  local child = { op = "archive", at = at("P", "A") }
  local function parent(own, value) return "* P\n:PROPERTIES:\n:ARCHIVE: b.org::\n:END:\n** A\n:PROPERTIES:\n:" .. own .. ": " .. value .. "\n:END:" end
  T.eq({ "/x/a.org_archive" }, location(parent("ARCHIVE", "nil"), nil, child))
  T.eq({ "/x/b.org", "* X" }, location(parent("ARCHIVE+", "* X"), nil, child))
  T.eq({ "/x/b.org" }, location("* A\n:PROPERTIES:\n:ARCHIVE+: b.org::\n:END:"))
  T.eq({ "/x/b.org", "* Old" }, location("* A\n#+ARCHIVE: b.org::* Old"))
  T.eq('the archive heading "Old" does not start with a star and a space', location("#+ARCHIVE: x::Old\n* A"))
end)

T.test("an archived heading records where it came from", function()
  local source = "#+FILETAGS: :f:\n#+CATEGORY: cat\n* P :p:\n** Q [1/1] :q:p:\n*** DONE A :a:\ntext"
  local old, new = between(source, "* Z", { op = "archive", at = at("P", "Q", "A") })
  T.eq("#+FILETAGS: :f:\n#+CATEGORY: cat\n* P :p:\n** Q [0/0] :q:p:", old)
  T.eq("* Z\n* DONE A :a:\n:PROPERTIES:\n" .. TIME .. ":ARCHIVE_OLPATH: P/Q\n:ARCHIVE_CATEGORY: cat\n:ARCHIVE_TODO: DONE\n:ARCHIVE_ITAGS: p q f\n:END:\ntext", new)
  _, new = between("* A\n:PROPERTIES:\n:ARCHIVE_TIME: old\n:CATEGORY: own\n:END:", "", { op = "archive", at = at("A") })
  local above = "* P [[http://x][desc]] [[y]]\n:PROPERTIES:\n:CATEGORY: a\n:END:\n** A\n:PROPERTIES:\n:CATEGORY+: b\n:END:"
  local _, child = between(above, "", { op = "archive", at = at("P [[http://x][desc]] [[y]]", "A") })
  T.eq({ "a x y", "cat y" }, vim.tbl_map(function(top)
    return select(2, between(top .. "\n** A\n:PROPERTIES:\n:CATEGORY+: y\n:END:", "", { op = "archive", at = at("P", "A") })):match("ARCHIVE_CATEGORY: ([^\n]*)")
  end, { "* P\n:PROPERTIES:\n:CATEGORY+: x\n:END:", "#+PROPERTY: CATEGORY no\n#+CATEGORY: cat\n* P" }))
  T.eq({ "P desc y", "a b" }, { child:match("OLPATH: ([^\n]*)"), child:match("ARCHIVE_CATEGORY: ([^\n]*)") })
  T.eq("* A\n:PROPERTIES:\n:ARCHIVE_TIME: 2026-01-05 Mon 10:00\n:CATEGORY: own\n:ARCHIVE_FILE: /x/a.org\n:ARCHIVE_CATEGORY: own\n:END:", new)
end)

T.test("an archive heading is found or made", function()
  local drawer = "\n:PROPERTIES:\n" .. TIME .. ":ARCHIVE_CATEGORY: a\n:END:"
  local source = "#+ARCHIVE: b.org::* Old\n* A"
  T.eq("* X\n* Old\n** A" .. drawer, select(2, between(source, "* X", { op = "archive", at = at("A") })))
  T.eq("* X\n* old [0/0] :t:\n** A" .. drawer .. "\n** B",
    select(2, between("#+ARCHIVE: b.org::* Old [0/1] :u:\n* A", "* X\n* old [0/0] :t:\n** B", { op = "archive", at = at("A") })):gsub("%*%* B\n(.*)$", "%1\n** B"))
  for _, other in ipairs({ "* COMMENT Old", "* [#A] Old", "** Old" }) do
    T.eq(other .. "\n* Old\n** A" .. drawer, select(2, between(source, other, { op = "archive", at = at("A") })))
  end
  T.eq("invalid", (between("#+ARCHIVE: b.org::* :arch:\n* A", "* B", { op = "archive", at = at("A") })))
  T.eq("* x\0y\n* Old\n** A" .. drawer, select(2, between(source, "* x\0y", { op = "archive", at = at("A") })))
  T.eq("invalid", (within("#+ARCHIVE:\n* A\n* B", { op = "archive", at = at("A") })))
  T.eq("* Old :t:\n** B\n** A" .. drawer .. "\n* X", select(2, between(source, "* Old :t:\n** B\n* X", { op = "archive", at = at("A") })))
end)

T.test("an archive heading in the same file", function()
  local source = "#+ARCHIVE: ::* Old\n* P [0/1] :p:\n** TODO A :a:\n* B"
  local new, result = within(source, { op = "archive", at = at("P", "A") })
  T.eq("#+ARCHIVE: ::* Old\n* P [0/0] :p:\n* B\n* Old\n** TODO A :a:p:\n:PROPERTIES:\n" .. TIME
    .. ":ARCHIVE_OLPATH: P\n:ARCHIVE_CATEGORY: a\n:ARCHIVE_TODO: TODO\n:ARCHIVE_ITAGS: p\n:END:", new)
  T.eq({ { path = { "Old", "A" } }, 5 }, { result.address, result.line })
  new = within("#+ARCHIVE: ::* Old :t:\n* P\n** A\n** B", { op = "archive", at = at("P", "A") })
  T.eq("#+ARCHIVE: ::* Old :t:\n* P\n** B\n* Old :t:\n** A\n", (new:gsub(":PROPERTIES:.*", "")))
  T.eq("#+ARCHIVE: ::\n* B\n* A\n", (within("#+ARCHIVE: ::\n* A\n* B", { op = "archive", at = at("A") }):gsub(":PROPERTIES:.*", "")))
  local clock = "CLOCK: [2026-01-04 Sun 10:00]"
  T.eq("running_clock", (within("#+ARCHIVE: ::* Old\n* A\n" .. clock, { op = "archive", at = at("A") })))
  T.eq("running_clock", (within("* A\n" .. clock .. "\n* B", { op = "refile", at = at("A") })))
  T.eq("\n* Old\n** A :a:p:", (within("#+ARCHIVE: ::* Old\n* P :p:\n** A :a:a:", { op = "archive", at = at("P", "A") })):match("\n%* Old\n[^\n]*"))
  T.eq("overlap", (within("#+ARCHIVE: ::** Old\n* A\n** Old", { op = "archive", at = at("A") })))
  T.eq("* B\n** A", (within("* A\n* B", { op = "refile", at = at("A"), to = at("B") })))
  T.eq("* A", (within("* P\n** A", { op = "refile", at = at("P", "A") })):match("[^\n]*$"))
  T.eq("protected", (within("* P\n:PROPERTIES:\n:TOOLS: x\n:END:\n** A", { op = "refile", at = at("P", "A") }, { agent = true })))
end)

T.test("a wrong transfer is refused before it runs", function()
  T.eq("a transfer is refile or archive", transfer.check({ op = "move" }))
  T.eq("archive has no field file", transfer.check({ op = "archive", file = "x" }))
  T.eq("refile needs a file", transfer.check({ op = "refile", at = at("A") }))
  T.eq(nil, transfer.check({ op = "refile", at = at("A"), file = "x", to = at("B"), place = "last" }))
end)

T.test("an agent moves a heading that is given to an agent without a change of its marks", function()
  local given = "* A\n:PROPERTIES:\n:ID: a1\n:AGENT: Fix 7k2m\n:AGENT_REQUESTS: 3\n:END:\ntext"
  local context = { agent = true, assigned = { a1 = {} } }
  local _, new, out = between(given .. "\n* B", "* X", { op = "refile", at = { id = "a1" } }, context)
  T.eq({ "* X\n" .. given, "a1" }, { new, out.results[1].address.id })
  T.eq("TODO", select(3, between("* TODO Z", "* X", { op = "refile", at = at("Z") }, context)).results[1].state)
  T.eq("* B\n" .. given, (within(given .. "\n* B", { op = "refile", at = { id = "a1" } }, context)))
  local open = "\nCLOCK: [2026-01-05 Mon 09:00]"
  local words = 'the user\'s clock runs in "A", and only the user can stop it'
  local reason, problem = between(given .. open, "* X", { op = "refile", at = { id = "a1" } }, context)
  T.eq({ "running_clock", words }, { reason, problem.message })
  reason, problem = within("#+ARCHIVE: ::* Old\n" .. given .. open, { op = "archive", at = { id = "a1" } }, context)
  T.eq({ "running_clock", words }, { reason, problem.message })
  T.eq("a clock is running in \"A\"", select(2, between(given .. open, "* X", { op = "refile", at = { id = "a1" } }, {})).message)
  T.eq({ "* B" .. open, "* X" .. open .. "\n" .. given }, vim.list_slice({ between(given .. "\n* B" .. open, "* X" .. open, { op = "refile", at = { id = "a1" } }, context) }, 1, 2))
  local archived, result = within("#+ARCHIVE: ::* Old\n" .. given:gsub("%* A", "* TODO A"), { op = "archive", at = { id = "a1" } }, context)
  T.eq({ true, "TODO" }, { archived:find(":AGENT: Fix 7k2m\n:AGENT_REQUESTS: 3\n", 1, true) ~= nil, result.state })
end)

T.test("during an approved run its heading is not moved, and nothing is moved into it", function()
  local given, context = "* A\n:PROPERTIES:\n:ID: a1\n:END:\ntext\n** B\n* C", { agent = true, assigned = { a1 = { is_fixed = true } } }
  local words = 'an agent cannot change "A" or what is below it during this run. Only state and note of org_update are allowed'
  for index, case in ipairs({
    { given, "* X", { op = "refile", at = { id = "a1" } } }, { given, "* X", { op = "refile", at = at("A", "B") } },
    { "* X\n* Y", given, { op = "refile", at = at("X"), to = { id = "a1" }, place = "last" } },
  }) do
    local reason, problem = between(case[1], case[2], case[3], context)
    T.eq({ index, "protected", words }, { index, reason, problem.message })
  end
  T.eq("* X\n* C", (select(2, between(given, "* X", { op = "refile", at = at("C") }, context))))
end)
