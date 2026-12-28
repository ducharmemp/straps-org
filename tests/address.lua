local T = ...
local config, parse, address = require("straps-org.config"), require("straps-org.parse"), require("straps-org.address")

local function open(text)
  local lines = vim.split(text, "\n", { plain = true })
  return parse.outline(lines, config.for_lines(lines))
end
local function find(text, wanted)
  local ok, result = address.find(open(text), wanted)
  if not ok then return result.reason .. ": " .. result.message, result end
  return result and result.row or "preamble"
end
local function same(part, before, after, number)
  local a, b = open(before), open(after)
  return address.revision(a, a.headings[number or 1], part) == address.revision(b, b.headings[number or 1], part)
end

local FILE = "top\n* TODO [#A] a [1/2] :t:\n** b\n*** c\n** b\n* COMMENT d  e\n:PROPERTIES:\n:ID: x-1\n:END:"

T.test("a path leaves out state, priority, tags, counters and the COMMENT mark", function()
  local o = open(FILE)
  T.eq({ { "a" }, { "a", "b", "c" }, { "d e" } }, { address.path(o.headings[1]), address.path(o.headings[3]), address.path(o.headings[5]) })
  T.eq({ 1, 3, 5 }, { find(FILE, { path = { "a" } }), find(FILE, { path = { "a", "b", "c" } }), find(FILE, { path = { "d  e" } }) })
  T.eq(1, find(FILE, { path = { "a [0/2]" } }))
end)

T.test("a missing heading names the part of the path that was not found", function()
  T.eq('missing: there is no heading "z"', (find(FILE, { path = { "z", "b" } })))
  T.eq('missing: there is no heading "z" under "a / b"', (find(FILE, { path = { "a", "b", "z" } })))
end)

T.test("several matches are listed, and line with revision chooses one", function()
  local message, result = find(FILE, { path = { "a", "b" } })
  T.eq('ambiguous: 2 headings have the path "a / b"; give the line and revision of one', message)
  T.eq({ 3, 5 }, { result.matches[1].line, result.matches[2].line })
  local second = result.matches[2]
  T.eq(4, find(FILE, { path = second.path, line = second.line, revision = second.revision }))
  T.eq('missing: line 4 has no heading with the path "a / b"', (find(FILE, { path = second.path, line = 4, revision = second.revision })))
  T.eq("stale", find(FILE, { path = second.path, line = 5, revision = "x" }):match("^%a+"))
end)

T.test("an ID finds its heading or the top of the file", function()
  T.eq(5, find(FILE, { id = "x-1" }))
  T.eq("preamble", find(":PROPERTIES:\n:ID: f\n:END:\n* a", { id = "f" }))
  T.eq("missing: no heading in this file has the ID q", (find(FILE, { id = "q" })))
  T.eq("missing: no heading in this file has the ID q", (find("* a\ntext\n:ID: q", { id = "q" })))
  local copy = "\n:PROPERTIES:\n:id: q\n:END:"
  local message, result = find("* a" .. copy .. "\n* b" .. copy, { id = "q" })
  T.eq({ "duplicate_id: 2 places have the ID q; use the path or preamble of one", 1, 5 }, { message, result.matches[1].line, result.matches[2].line })
end)

T.test("wrong addresses are refused", function()
  for _, wrong in ipairs({ 5, {}, { id = "a", path = { "a" } }, { path = {} }, { path = "a" }, { path = { 1 } }, { id = 5 }, { path = { "a" }, line = "1", revision = "x" }, { path = { "a" }, line = 1, revision = 1 }, { path = { "a", x = 1 } }, { preamble = 1 }, { path = { "a" }, line = "1" }, { path = { "a" }, revision = 1 }, { path = { "a" }, other = 1 } }) do
    T.eq("invalid", find(FILE, wrong):match("^%a+"))
  end
end)

T.test("the address of a heading finds it again", function()
  local o = open(FILE)
  for index, heading in ipairs(o.headings) do
    local ok, found = address.find(o, address.of(o, heading))
    T.eq({ true, index }, { ok, found.index })
  end
  T.eq({ { id = "x-1" }, { preamble = true }, { path = { "a" } } }, { address.of(o, o.headings[5]), address.of(o), address.of(o, o.headings[1]) })
end)

T.test("bookkeeping and counters do not change revisions", function()
  local before = "* TODO a [1/2]\ntext\n** b"
  local after = "* TODO a [2/2]\n:PROPERTIES:\n:LAST_REPEAT: [2026-01-05 Mon]\n:AGENT_REQUESTS: 3\n:END:\n:LOGBOOK:\nCLOCK: [2026-01-05 Mon 10:00]\n:END:\ntext\n** b"
  for _, part in ipairs({ "heading", "metadata", "body", "subtree" }) do T.eq({ part, true }, { part, same(part, before, after) }) end
end)

T.test("each part has its own revision", function()
  local base = "* TODO a\nSCHEDULED: <2026-01-05 Mon>\n:PROPERTIES:\n:A: 1\n:END:\ntext\n** b\nB"
  local function changed(from, to)
    local after, out = base:gsub(from, to), {}
    for _, part in ipairs({ "heading", "metadata", "body", "subtree" }) do if not same(part, base, after) then out[#out + 1] = part end end
    return out
  end
  T.eq({ "heading", "subtree" }, changed("TODO a", "DONE a"))
  T.eq({ "metadata", "subtree" }, changed("05 Mon", "06 Tue"))
  T.eq({ "metadata", "subtree" }, changed(":A: 1", ":A: 2"))
  T.eq({ "body", "subtree" }, changed("text", "text\n:LOGBOOK:\n- note\n:END:"))
  T.eq({ "subtree" }, changed("\nB", "\nC"))
  T.eq({ "subtree" }, changed("%*%* b", "*** b"))
  T.eq({ "metadata", "subtree" }, changed(":A: 1\n", ""))
  local o = open("a\n* b")
  T.eq(false, address.revision(o, nil, "preamble") == address.revision(open("a \n* b"), nil, "preamble"))
  T.eq(false, address.revision(o, nil, "file") == address.revision(open("a\n* c"), nil, "file"))
end)

T.test("a stale part is reported with its present text", function()
  local old, now = open("* a\nold"), open("* a\nnew")
  local expected = address.revisions(old, old.headings[1])
  T.eq(nil, address.check(old, old.headings[1], expected))
  local result = address.check(now, now.headings[1], expected)
  T.eq({ "stale", "changed since it was read: text, subtree", "new" }, { result.reason, result.message, result.current.body.text })
  T.eq({ address.revision(now, now.headings[1], "body"), nil }, { result.current.body.revision, result.current.heading })
  T.eq("invalid", address.check(now, now.headings[1], { other = "x" }).reason)
  T.eq("invalid", address.check(now, now.headings[1], { body = 1 }).reason)
  T.eq("invalid", address.check(now, now.headings[1], { preamble = "x" }).reason)
  T.eq("invalid", address.check(now, nil, { subtree = "x" }).reason)
  T.eq("invalid", address.check(now, nil, 5).reason)
  T.eq("stale", address.check(now, nil, { preamble = "x" }).reason)
end)

T.test("new IDs are random version 4 UUIDs", function()
  local a, b = address.new_id(), address.new_id()
  T.eq({ true, false }, { a:find("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil, a == b })
end)

T.test("two ID lines of one heading, shared IDs and empty IDs", function()
  T.eq(0, find("* a\n:PROPERTIES:\n:ID: q\n:ID: q\n:END:", { id = "q" }))
  local shared = "\n:PROPERTIES:\n:ID: q\n:END:"
  local o = open("* a" .. shared .. "\n* b" .. shared)
  T.eq({ path = { "b" } }, address.of(o, o.headings[2]))
  o = open("* a\n:PROPERTIES:\n:ID: \n:END:")
  T.eq({ { path = { "a" } }, {} }, { address.of(o, o.headings[1]), address.ids(o) })
end)

T.test("a chosen heading that is gone is not replaced by another one", function()
  local before = open("* TODO b\nfirst\n* TODO b\nsecond")
  local first, second = address.of(before, before.headings[1]), address.of(before, before.headings[2])
  local message, result = find("* TODO b\nsecond", first)
  local stale = 'stale: the file changed since the address of "b" was made'
  T.eq({ stale, 1 }, { message, result.matches[1].line })
  T.eq(stale, (find("* TODO c\nfirst\n* TODO b\nsecond", first)))
  T.eq(stale, (find("* TODO b\nsecond", second)))
  local clock = "\nCLOCK: [2026-01-0%d Mon 10:00]--[2026-01-0%d Mon 11:00] =>  1:00"
  local log = open("* b" .. clock:format(5, 5) .. "\n* b" .. clock:format(6, 6))
  T.eq(stale, (find("* b" .. clock:format(6, 6), address.of(log, log.headings[1]))))
  T.eq("invalid: the line and revision of an address belong together", (find("* b", { path = { "b" }, line = 1 })))
end)

T.test("lines that the plugin writes do not change revisions", function()
  local logbook = "\n:LOGBOOK:\nCLOCK: [2026-01-05 Mon 10:00]\n:END:"
  for _, pair in ipairs({
    { "* a\n:PROPERTIES:\n:END:", "* a\n:PROPERTIES:\n:AGENT_REQUESTS: 1\n:END:" }, { "* a\n:PROPERTIES:\n:END:", "* a" },
    { "* a\ntext\n", "* a\ntext\n" .. logbook }, { "* a\ntext", "* a\ntext\n\nCLOCK: [2026-01-05 Mon 10:00]" }, { "* a", "* a\n" .. logbook },
    { "* a\nx", "* a\n:CLOCKING:\nCLOCK: [2026-01-05 Mon 10:00]\n:END:\nx" },
  }) do
    for _, part in ipairs({ "heading", "metadata", "body", "subtree" }) do T.eq({ pair[2], part, true }, { pair[2], part, same(part, pair[1], pair[2]) }) end
  end
  T.eq(false, same("body", "* a", "* a\n:OTHER:\n:END:"))
  T.eq(false, same("body", "* a", "* a\n:OTHER:\nCLOCK: [2026-01-05 Mon 10:00]\nnote\n:END:"))
end)

T.test("texts with another meaning have other revisions", function()
  T.eq(false, same("subtree", "* a\nCLOCK: [2026-01-05 Mon 10:00]\nSCHEDULED: <2026-01-06 Tue>", "* a\nSCHEDULED: <2026-01-06 Tue>"))
  T.eq(false, same("heading", "* NEXT a", "* NEXT a\n#+TODO: NEXT | DONE"))
  T.eq(false, same("heading", "* B a\n#+TODO: A B C", "* B a\n#+TODO: A | B C"))
  T.eq(false, same("heading", "* a :t:", "* a :u:"))
  T.eq(false, same("heading", "* [1/2][#A] x", "* [#A] x"))
  T.eq(false, same("heading", "* a [1/2]:t:", "* a :t:"))
  T.eq(false, same("heading", "* [1/2]COMMENT a", "* COMMENT a"))
  T.eq(false, same("heading", "* x :[1/2]::", "* x :::"))
  T.eq(false, same("heading", "* [1/2] TODO a", "* [2/2] TODO a :t:"))
  T.eq(true, same("subtree", "* a\n* b", "* a\n* c"))
  T.eq(false, same("preamble", "* a", "\n* a"))
end)

T.test("the present text is the text of the file", function()
  local text = "* TODO a [1/2] :t:\nSCHEDULED: <2026-01-05 Mon>\n:PROPERTIES:\n:LAST_REPEAT: x\n:END:\n:LOGBOOK:\nCLOCK: [2026-01-05 Mon 10:00]\n:END:\nb\n\n** c"
  local o = open(text)
  local current = address.check(o, o.headings[1], { heading = "", metadata = "", body = "", subtree = "", file = "" }).current
  local lines = vim.split(text, "\n")
  T.eq({ lines[1], table.concat(lines, "\n", 2, 5), table.concat(lines, "\n", 6, 9), text, text },
    { current.heading.text, current.metadata.text, current.body.text, current.subtree.text, current.file.text })
  T.eq("changed since it was read: text, file, heading line, planning and properties, subtree",
    address.check(o, o.headings[1], { heading = "", metadata = "", body = "", subtree = "", file = "" }).message)
end)

T.test("a counter that appears when another is removed is left out too", function()
  local text = "* =[1/2]=[3/4]b\n* ==b"
  local o = open(text)
  for index, heading in ipairs(o.headings) do T.eq(index - 1, find(text, address.of(o, heading))) end
  T.eq({ { "==b" }, { "b" } }, { address.path(o.headings[1]), address.path(open("* [1[1/2]/2] b").headings[1]) })
end)

T.test("messages name the wrong field", function()
  T.eq("invalid: an address has no field extra", (find("* a", { path = { "a" }, extra = 1 })))
  local o = open("* a")
  T.eq("there is no revision for titel", address.check(o, o.headings[1], { titel = "x" }).message)
  T.eq("the revision of body is text", address.check(o, o.headings[1], { body = 5 }).message)
end)

T.test("IDs in indented drawers and a shared ID at the top of the file", function()
  T.eq(0, find("* a\n  :PROPERTIES:\n  :ID: q\n  :END:", { id = "q" }))
  local copy = ":PROPERTIES:\n:ID: q\n:END:\n"
  local _, result = find(copy .. "* a\n" .. copy, { id = "q" })
  T.eq({ true, 4 }, { result.matches[1].preamble, result.matches[2].line })
end)

T.test("only a path has a line and a revision", function()
  T.eq("invalid: only a path has a line and a revision", (find(FILE, { id = "x-1", line = 1, revision = "x" })))
  T.eq("invalid: only a path has a line and a revision", (find(FILE, { preamble = true, line = 1, revision = "x" })))
end)

T.test("each listed match is an address", function()
  local copy = ":PROPERTIES:\n:ID: q\n:END:\n"
  for _, case in ipairs({ { copy .. "* a\n" .. copy .. "* b", { id = "q" }, { "preamble", 3 } }, { "* a\n* a", { path = { "a" } }, { 0, 1 } } }) do
    local _, result = find(case[1], case[2])
    for index, match in ipairs(result.matches) do T.eq(case[3][index], (find(case[1], match))) end
  end
end)

T.test("the top of the file has parts like a heading", function()
  local text = "# c\n:PROPERTIES:\n:A: 1\n:END:\nx\n\n* a"
  local o = open(text)
  T.eq(nil, address.check(o, nil, address.revisions(o)))
  local current = address.check(o, nil, { metadata = "", body = "", preamble = "" }).current
  T.eq({ "# c\n:PROPERTIES:\n:A: 1\n:END:", "x", "# c\n:PROPERTIES:\n:A: 1\n:END:\nx\n" }, { current.metadata.text, current.body.text, current.preamble.text })
  T.eq("invalid", address.check(o, nil, { subtree = "" }).reason)
  T.eq("invalid", address.check(o, nil, { heading = "" }).reason)
  local expected = address.revisions(o)
  for _, changed in ipairs({ (text:gsub("c", "d")), "\n" .. text }) do
    T.eq("changed since it was read: planning and properties, top of the file", address.check(open(changed), nil, expected).message)
  end
end)

T.test("a heading of another text is refused", function()
  local o, other = open("* a"), open("* b")
  for _, wrong in ipairs({ "x", 5, {}, other.headings[1] }) do T.eq("invalid", address.check(o, wrong, { body = "x" }).reason) end
end)

T.test("a NUL byte in a line is not a line break", function()
  local clock = "\nCLOCK: [2026-01-05 Mon 10:00]"
  T.eq(false, same("subtree", "* a\nSCHEDULED: <2026-01-06 Tue>\n\0e", "* a" .. clock .. "\nSCHEDULED: <2026-01-06 Tue>\n\0e"))
  local settings = config.for_lines({})
  local one, two = parse.outline({ "* a", "x\ny" }, settings), parse.outline({ "* a", "x", "y" }, settings)
  for _, part in ipairs({ "body", "subtree", "file" }) do
    T.eq(false, address.revision(one, one.headings[1], part) == address.revision(two, two.headings[1], part))
  end
end)

T.test("a title with very many nested counters is found", function()
  local title = ("[1"):rep(4000) .. ("/2]"):rep(4000)
  local o = open("* " .. title)
  local started = vim.uv.hrtime()
  T.eq({ true, o.headings[1] }, { address.find(o, address.of(o, o.headings[1])) })
  T.eq(true, vim.uv.hrtime() - started < 1e9)
end)

T.test("an empty ID, tabs in a title and the length of a revision", function()
  T.eq("invalid: the ID is empty", (find(FILE, { id = " " })))
  T.eq({ "a b" }, address.path(open("* a\t b").headings[1]))
  local o = open("* a")
  T.eq(16, #address.revision(o, nil, "file"))
end)

T.test("the holders of an ID stay known over edits that leave the headings and their IDs", function()
  local function rows(outline, id) return vim.tbl_map(function(heading) return heading.row end, address.holders(outline, id)) end
  local base = "top\n* a\n:PROPERTIES:\n:ID: x\n:END:\ntext\n* b\n:PROPERTIES:\n:ID: y\n:END:\n** c\n:PROPERTIES:\n:ID: x\n:END:\nend"
  local lines = vim.split(base, "\n")
  local seed = 7
  local function random(count)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return math.floor(seed / 65536) % count + 1
  end
  local pieces = { "text", "", "* new", "** new", ":ID: x", ":ID: y", ":ID+: x", ":PROPERTIES:", ":END:", "SCHEDULED: <2026-01-01>", "*bold*" }
  local before = open(base)
  T.eq({ { 1, 10 }, { 6 }, {} }, { rows(before, "x"), rows(before, "y"), rows(before, "none") })
  local reused, all = 0, parse.properties
  for step = 1, 3000 do
    local kind, at = random(3), random(#lines)
    if kind == 1 then lines[at] = pieces[random(#pieces)] elseif kind == 2 then table.insert(lines, at, pieces[random(#pieces)])
    elseif #lines > 8 then table.remove(lines, at) end
    if step % 40 == 0 then lines = vim.split(base, "\n") end
    local text = table.concat(lines, "\n")
    local now, fresh = open(text), open(text)
    address.keep_ids(before, now)
    local calls = 0
    parse.properties = function(...) calls = calls + 1 return all(...) end
    local found = { rows(now, "x"), rows(now, "y") }
    parse.properties = all
    if calls == 0 then reused = reused + 1 end
    T.eq({ step, text, { rows(fresh, "x"), rows(fresh, "y") } }, { step, text, found })
    before = now
  end
  T.eq(true, reused > 800 or reused)
end)

T.test("a heading whose ID stands only in ID+ is read again after each edit", function()
  local function count(outline) return #address.holders(outline, "x") end
  local added = "* a\n:PROPERTIES:\n:ID+: x\n:END:\n"
  local own = added:gsub("+", "")
  for _, texts in ipairs({ { added .. ":ID: loose", added .. "text" }, { added .. "text", added .. ":ID: loose" }, { added, own }, { own, added } }) do
    local before, now, fresh = open(texts[1]), open(texts[2]), open(texts[2])
    T.eq(false, count(before) == count(fresh))
    address.keep_ids(before, now)
    T.eq(count(fresh), count(now))
  end
end)
