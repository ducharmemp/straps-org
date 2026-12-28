local T = ...
local address, batch = require("straps-org.address"), require("straps-org.batch")
local config, parse = require("straps-org.config"), require("straps-org.parse")

local NOW = { year = 2026, month = 1, day = 5, hour = 10, minute = 0 }

local function open(text)
  local lines = vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  return parse.outline(lines, settings), settings
end
local function run(text, request, context)
  local outline, settings = open(text)
  if vim.islist(request) then request = { operations = request } end
  local new, results = batch.apply(outline, settings, request, vim.tbl_extend("force", { now = NOW }, context or {}))
  if not new then return results.reason, results end
  return table.concat(new.lines, "\n"), results, new
end
local function at(...) return { path = { ... } } end
local function revision(text, where, part)
  local outline = open(text)
  local _, heading = address.find(outline, where)
  return address.revision(outline, heading, part)
end

T.test("operations of every kind in one request", function()
  local text = "* TODO A [0/1]\ntext\n** TODO B\n- [ ] one\n- [ ] two\n* C\nold\n* D\n** E"
  local new, results = run(text, {
    { op = "insert", at = at("A"), place = "last", lines = { "* TODO New" } },
    { op = "body", at = at("C"), lines = { "new", "more" } },
    { op = "box", at = at("A", "B"), line = 2, value = "on" },
    { op = "set", at = at("A", "B"), state = "DONE", title = "Bee" },
    { op = "move", at = at("D", "E"), to = at("C"), place = "last" },
    { op = "delete", at = at("D") },
  })
  T.eq({ "overlap" }, { new })
  new, results = run(text, {
    { op = "insert", at = at("A"), place = "last", lines = { "* TODO New" } },
    { op = "body", at = at("C"), lines = { "new", "more" } },
    { op = "box", at = at("A", "B"), line = 2, value = "on" },
    { op = "set", at = at("A", "B"), state = "DONE", title = "Bee" },
    { op = "move", at = at("D", "E"), to = at("C"), place = "last" },
  })
  T.eq("* TODO A [1/2]\ntext\n** DONE Bee\nCLOSED: [2026-01-05 Mon 10:00]\n- [ ] one\n- [X] two\n** TODO New\n* C\nnew\nmore\n** E\n* D", new)
  T.eq({ at("A", "New"), at("C"), at("A", "Bee"), at("A", "Bee"), at("C", "E") }, vim.tbl_map(function(each) return each.address end, results))
  T.eq({ 7, 8, 3, 3, 11 }, vim.tbl_map(function(each) return each.line end, results))
end)

T.test("the results hold revisions that the next request can use", function()
  local text = "* A\nold"
  local new, results = run(text, { { op = "body", at = at("A"), lines = { "new" }, revisions = { body = revision(text, at("A"), "body") } } }, { checked = true })
  T.eq("* A\nnew", new)
  local again = { op = "body", at = results[1].address, lines = { "third" }, revisions = { body = results[1].revisions.body } }
  T.eq("* A\nthird", (run(new, { again }, { checked = true })))
  local reason, problem = run(text, { again }, { checked = true })
  T.eq({ "stale", "old", 1 }, { reason, problem.current.body.text, problem.operation })
end)

T.test("a checked request needs the revisions of the parts it replaces", function()
  local text = "* TODO A\n- [ ] x\n* B"
  local cases = {
    { { op = "set", at = at("A"), state = "DONE" }, "heading" },
    { { op = "set", at = at("A"), properties = { { name = "X", value = "1" } } }, "metadata" },
    { { op = "set", at = at("A"), planning = {} }, "metadata" },
    { { op = "body", at = at("A"), lines = {} }, "body" },
    { { op = "box", at = at("A"), line = 1, value = "on" }, "body" },
    { { op = "delete", at = at("A") }, "subtree" },
    { { op = "move", at = at("A"), to = at("B"), place = "last" }, "subtree" },
    { { op = "shift", at = at("A"), delta = 1 }, "heading" },
    { { op = "shift", at = at("A"), delta = 1, whole = true }, "subtree" },
  }
  for _, case in ipairs(cases) do
    local reason, problem = run(text, { case[1] }, { checked = true })
    T.eq({ case[1].op, "invalid", true }, { case[1].op, reason, problem.message:find("needs the revision of the " .. case[2], 1, true) ~= nil })
    case[1].revisions = { [case[2]] = revision(text, at("A"), case[2]) }
    T.eq({ case[1].op, true }, { case[1].op, select(3, run(text, { case[1] }, { checked = true })) ~= nil })
  end
  for _, operation in ipairs({
    { op = "insert", at = at("A"), place = "last", lines = { "* x" } }, { op = "copy", at = at("A"), to = at("B"), place = "last" },
    { op = "note", at = at("A"), text = "x" }, { op = "clock_in", at = at("A") },
  }) do T.eq({ operation.op, true }, { operation.op, select(3, run(text, { operation }, { checked = true })) ~= nil }) end
end)

T.test("operations that touch the same thing are refused", function()
  local text = "* A\n- [ ] one\n  - [ ] sub\n- [ ] two\n- three\n** B\n* C\n** D"
  local function refused(...)
    local reason, problem = run(text, { ... })
    return { reason, problem.message }
  end
  local function both(first, second, why) return { "overlap", ("operation %s and operation %s %s"):format(first, second, why) } end
  local same = "use the same subtree"
  T.eq(both("1 (delete)", "2 (set)", same), refused({ op = "delete", at = at("A") }, { op = "set", at = at("A", "B"), title = "x" }))
  T.eq(both("2 (move)", "1 (body)", same), refused({ op = "body", at = at("C", "D"), lines = {} }, { op = "move", at = at("C"), to = at("A"), place = "last" }))
  T.eq(both("1 (delete)", "2 (move)", same), refused({ op = "delete", at = at("A") }, { op = "move", at = at("C"), to = at("A"), place = "last" }))
  T.eq(both("1 (shift)", "2 (note)", same), refused({ op = "shift", at = at("C"), delta = 1, whole = true }, { op = "note", at = at("C", "D"), text = "x" }))
  T.eq(both("1 (shift)", "2 (shift)", "change the level of the same heading"), refused({ op = "shift", at = at("C"), delta = 1 }, { op = "shift", at = at("C"), delta = 1 }))
  T.eq(both("1 (shift)", "2 (insert)", "cannot be in one request"),
    refused({ op = "shift", at = at("C"), delta = 1 }, { op = "insert", at = at("C"), place = "last", lines = { "* x" } }))
  T.eq(both("1 (copy)", "2 (set)", same), refused({ op = "copy", at = at("A"), to = at("C"), place = "last" }, { op = "set", at = at("A", "B"), title = "x" }))
  T.eq(both("1 (copy)", "2 (insert)", same),
    refused({ op = "copy", at = at("A"), to = at("C"), place = "last" }, { op = "insert", at = at("A"), place = "last", lines = { "* x" } }))
  T.eq(both("1 (body)", "2 (box)", "change the same text"), refused({ op = "body", at = at("A"), lines = {} }, { op = "box", at = at("A"), line = 1, value = "on" }))
  local items = "change the same list items"
  T.eq(both("1 (box)", "2 (box)", items), refused({ op = "box", at = at("A"), line = 1, value = "on" }, { op = "box", at = at("A"), line = 2, value = "on" }))
  T.eq(both("2 (item_delete)", "1 (item_insert)", items),
    refused({ op = "item_insert", at = at("A"), line = 1, place = "before", text = "x" }, { op = "item_delete", at = at("A"), line = 1 }))
  T.eq(both("1 (item_move)", "2 (box)", items), refused({ op = "item_move", at = at("A"), line = 1, down = true }, { op = "box", at = at("A"), line = 3, value = "on" }))
  T.eq(both("1 (box)", "2 (item_insert)", items),
    refused({ op = "box", at = at("A"), line = 1, value = "on" }, { op = "item_insert", at = at("A"), line = 1, place = "child", text = "x" }))
  T.eq(both("1 (clock_in)", "2 (clock_out)", "change the clock of the same heading"), refused({ op = "clock_in", at = at("A") }, { op = "clock_out", at = at("A") }))
  T.eq({ "overlap", "two changes set state of the same heading" },
    refused({ op = "set", at = at("A"), state = "DONE" }, { op = "set", at = at("A"), state = "TODO" }))
end)

T.test("several items of one list, with insertions in the order of the request", function()
  local text = "* A\n- [ ] one\n- [ ] two\n- [ ] three"
  T.eq("* A\n- [ ] b1\n- [ ] b2\n- [X] one\n- [ ] a1\n- [ ] a2\n- [ ] three", (run(text, {
    { op = "item_insert", at = at("A"), line = 1, place = "after", text = "a1" },
    { op = "item_insert", at = at("A"), line = 1, place = "before", text = "b1" },
    { op = "item_delete", at = at("A"), line = 2 },
    { op = "box", at = at("A"), line = 1, value = "on" },
    { op = "item_insert", at = at("A"), line = 1, place = "before", text = "b2" },
    { op = "item_insert", at = at("A"), line = 1, place = "after", text = "a2" },
  })))
  T.eq("* A\n- [-] one\n  - [ ] c1\n  - [ ] c2\n- [ ] after\n- [ ] two\n- [ ] three", ((run(text, {
    { op = "item_insert", at = at("A"), line = 1, place = "child", text = "c1", box = true },
    { op = "item_insert", at = at("A"), line = 1, place = "after", text = "after" },
    { op = "item_insert", at = at("A"), line = 1, place = "child", text = "c2", box = true },
  })):gsub("%[ %] one", "[-] one")))
end)

T.test("an insertion beside an item leaves the rows of other operations right", function()
  T.eq("* A\n- new\n- [X] one\n  - [X] sub", (run("* A\n- [ ] one\n  - [ ] sub", {
    { op = "item_insert", at = at("A"), line = 1, place = "before", text = "new", box = false }, { op = "box", at = at("A"), line = 2, value = "on" },
  })))
  T.eq("* A\n- one\n- new\n- two\n- [X] three", (run("* A\n- one\n- two\n- [ ] three", {
    { op = "item_insert", at = at("A"), line = 1, place = "after", text = "new" }, { op = "box", at = at("A"), line = 3, value = "on" },
  })))
end)

T.test("insertions at two items do not depend on the order of the request", function()
  local first = { op = "item_insert", at = at("A"), line = 1, place = "after", text = "x" }
  local second = { op = "item_insert", at = at("A"), line = 3, place = "after", text = "y" }
  T.eq("* A\n- 1\n- x\n- 2\n- 3\n- y", (run("* A\n- 1\n- 2\n- 3", { first, second })))
  T.eq("* A\n- 1\n- x\n- 2\n- 3\n- y", (run("* A\n- 1\n- 2\n- 3", { second, first })))
end)

T.test("operations on headings after a deleted or inserted one find their heading", function()
  T.eq("* X\n* b", (run("* A\n** a\n* B\n* C", {
    { op = "delete", at = at("A") }, { op = "set", at = at("C"), title = "b" }, { op = "set", at = at("B"), title = "X" },
  })))
  for _, reverse in ipairs({ false, true }) do
    local operations = { { op = "insert", at = at("A"), place = "first", lines = { "* 1" } }, { op = "insert", at = at("A"), place = "last", lines = { "* 2" } } }
    T.eq("* A\n** 1\n** 2\n* B", (run("* A\n* B", reverse and { operations[2], operations[1] } or operations)))
  end
  T.eq("* A\n** x [0/1]\n*** TODO y", (run("* A", { { op = "insert", at = at("A"), place = "last", lines = { "* x [/]", "** TODO y" } } })))
end)

T.test("a refusal names the operation", function()
  local reason, problem = run("* A\n* B\nCLOCK: [2026-01-05 Mon 09:00]", { { op = "note", at = at("A"), text = "x" }, { op = "delete", at = at("B") } })
  T.eq({ "running_clock", 2 }, { reason, problem.operation })
  T.eq("running_clock", (run("* A\n* B\nCLOCK: [2026-01-05 Mon 09:00]", { { op = "copy", at = at("B"), to = at("A"), place = "last" } })))
  reason, problem = run("* A\n* B", { { op = "set", at = at("A"), title = "x" }, { op = "set", at = at("B"), state = "NOPE" } })
  T.eq({ "invalid", 2 }, { reason, problem.operation })
  reason, problem = run("* A", { { op = "set", at = at("A"), note = "hello" }, { op = "set", at = at("A"), state = "NOPE" } })
  T.eq({ "invalid", 2 }, { reason, problem.operation })
  reason, problem = run("* A", { { op = "set", at = at("A"), note = "x" }, { op = "set", at = at("A"), title = "b" }, { op = "set", at = at("A"), title = "c" } })
  T.eq({ "overlap", nil }, { reason, problem.operation })
end)

T.test("an ID that the file already holds twice does not block other edits", function()
  local twice = "* A\n:PROPERTIES:\n:ID: x\n:END:\n* B\n:PROPERTIES:\n:ID: x\n:END:"
  T.eq((twice:gsub("%* A", "* C")), (run(twice, { { op = "set", at = at("A"), title = "C" } })))
end)

T.test("insertions below and after one item keep the order of the request in every mix", function()
  for mix = 0, 63 do
    local operations, children, after = {}, {}, {}
    for index = 0, 5 do
      local child = bit.band(mix, 2 ^ index) ~= 0
      local list, name = child and children or after, "n" .. index
      list[#list + 1] = (child and "  - " or "- ") .. name
      operations[#operations + 1] = { op = "item_insert", at = at("A"), line = 1, place = child and "child" or "after", text = name }
    end
    local expected = vim.iter({ "* A", "- one", children, after, "- two" }):flatten():join("\n")
    T.eq({ mix, expected }, { mix, (run("* A\n- one\n- two", operations)) })
  end
end)

T.test("a new item has a box if the item beside it had one before the request", function()
  T.eq("* A\n- one\n- [ ] new", (run("* A\n- [ ] one", {
    { op = "box", at = at("A"), line = 1, value = false }, { op = "item_insert", at = at("A"), line = 1, place = "after", text = "new" },
  })))
end)

T.test("counters are right in every inserted heading, after a wide shift and after new state words", function()
  T.eq("* A [1/1]\n** x [0/1]\n*** TODO y\n** DONE z [0/1]\n*** TODO w [0/1]\n**** TODO v", (run("* A [/]", { { op = "insert", at = at("A"), place = "last",
    lines = { "* x [/]", "** TODO y", "* DONE z [/]", "** TODO w [/]", "*** TODO v" } } })))
  T.eq("* A\n* X\n** Y [1/1]\n*** DONE Z", (run("* A\n** B\n*** X\n**** Y [0/0]\n*** DONE Z", { { op = "shift", at = at("A", "B", "X"), delta = -2, whole = true } }))
    :gsub("%*%* B\n", ""))
  T.eq("#+todo: OPEN | TODO\n* A [1/1]\n** TODO b", (run("#+todo: TODO | DONE\n* A [0/1]\n** TODO b", {
    { op = "body", at = { preamble = true }, lines = { "#+todo: OPEN | TODO" } } })))
end)

T.test("the line of an item counts the text without clock lines", function()
  local clock = ":LOGBOOK:\nCLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00] =>  1:00\n:END:\n"
  T.eq("* A\n" .. clock .. "- one\n- [X] two", (run("* A\n" .. clock .. "- one\n- [ ] two", { { op = "box", at = at("A"), line = 2, value = "on" } })))
  T.eq("invalid", (run("* A\n- one", { { op = "box", at = at("A"), line = 2, value = "on" } })))
  T.eq("- [X] one\n* A", (run("- [ ] one\n* A", { { op = "box", at = { preamble = true }, line = 1, value = "on" } })))
end)

T.test("levels of several headings change from the top down, whatever the order of the request", function()
  local function shift(title) return { op = "shift", at = at(title), delta = 1, whole = true } end
  T.eq("* A [0/2]\n** TODO B\n*** x\n** TODO C\n*** y", (run("* A [/]\n* TODO B\n** x\n* TODO C\n** y", { shift("C"), shift("B") })))
end)

T.test("one heading is copied to two places", function()
  T.eq("* A\n* B\n** A\n* C\n** A", (run("* A\n* B\n* C", {
    { op = "copy", at = at("A"), to = at("B"), place = "last" }, { op = "copy", at = at("A"), to = at("C"), place = "last" },
  })))
end)

T.test("headings inserted at one place keep the order of the request", function()
  for place, expected in pairs({
    first = "* A\n** 1\n** 2\n** B\n* C", last = "* A\n** B\n** 1\n** 2\n* C", before = "* 1\n* 2\n* A\n** B\n* C", after = "* A\n** B\n* 1\n* 2\n* C",
  }) do
    local new, results = run("* A\n** B\n* C", {
      { op = "insert", at = at("A"), place = place, lines = { "* 1" } }, { op = "insert", at = at("A"), place = place, lines = { "* 2" } },
    })
    T.eq({ place, expected }, { place, new })
    local lines = vim.split(expected, "\n")
    T.eq({ place, "1", "2" }, { place, lines[results[1].line]:match("%d"), lines[results[2].line]:match("%d") })
  end
end)

T.test("counters follow headings that are added, removed and moved", function()
  local text = "* A [1/2]\n** DONE a\n** TODO b\n* B [0/0]"
  T.eq("* A [1/1]\n** DONE a\n* B [0/0]", (run(text, { { op = "delete", at = at("A", "b") } })))
  T.eq("* A [0/1]\n** TODO b\n* B [1/1]\n** DONE a", (run(text, { { op = "move", at = at("A", "a"), to = at("B"), place = "last" } })))
  T.eq("* A [1/2]\n** DONE a\n** TODO b\n* B [1/1]\n** DONE a", (run(text, { { op = "copy", at = at("A", "a"), to = at("B"), place = "last" } })))
  T.eq("* A [1/1]\n** DONE a\n* TODO b\n* B [0/0]", (run(text, { { op = "shift", at = at("A", "b"), delta = -1 } })))
  T.eq("* A [1/2]\n- [X] x\n- [ ] y", (run("* A [0/0]\nold", { { op = "body", at = at("A"), lines = { "- [X] x", "- [ ] y" } } })))
end)

T.test("a deleted subtree reports its clock lines and keeps a running clock", function()
  local closed = "CLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00] =>  1:00"
  local _, results = run("* A\n** B\n" .. closed .. "\n" .. closed .. "\n* C", { { op = "delete", at = at("A") } })
  T.eq({ { clocks_removed = 2 } }, results)
  T.eq("running_clock", (run("* A\n** B\nCLOCK: [2026-01-05 Mon 10:00]", { { op = "delete", at = at("A") } })))
end)

T.test("a copy leaves clock lines and usage properties behind", function()
  local clock = "CLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00] =>  1:00"
  local text = ("* A\n:PROPERTIES:\n:AGENT_REQUESTS: 3\n:END:\n:LOGBOOK:\n%s\n:END:\ntext\n** B\n:PROPERTIES:\n:X: 1\n:LAST_REPEAT: x\n:END:\n%s\n#+begin_src c\n,* x\n#+end_src\n* C")
    :format(clock, clock)
  local new, results = run(text, { { op = "copy", at = at("A"), to = at("C"), place = "last" }, { op = "set", at = at("C"), title = "D" } })
  T.eq(text:sub(1, -2) .. "D\n** A\ntext\n*** B\n:PROPERTIES:\n:X: 1\n:END:\n#+begin_src c\n,* x\n#+end_src", new)
  T.eq({ path = { "D", "A" } }, results[1].address)
end)

T.test("a copy without its clock lines means the same as the original, or is refused", function()
  local clock = "CLOCK: [2026-01-04 Sun 10:00]--[2026-01-04 Sun 11:00] =>  1:00"
  local function copy(body)
    body = body:gsub("@", clock)
    local new, problem = run("* A\n" .. body, { { op = "copy", at = at("A"), to = at("A"), place = "after" } })
    local before = "* A\n" .. body .. "\n* A"
    return vim.startswith(new, before) and new:sub(#before + 1):gsub("^\n", "") or { new, problem.message }
  end
  for body, expected in pairs({
    [":LOGBOOK:\n@\n:END:\ntext\n- a"] = "text\n- a",
    ["SCHEDULED: <2026-01-09 Fri>\n:LOGBOOK:\n@\n:END:"] = "SCHEDULED: <2026-01-09 Fri>",
    [":LOGBOOK:\n@\n- did 2\n@\n- did 1\n:END:"] = ":LOGBOOK:\n- did 2\n- did 1\n:END:",
    ["#+name: x\n:LOGBOOK:\n@\n- did 2\n@\n- did 1\n:END:"] = "#+name: x\n:LOGBOOK:\n- did 2\n- did 1\n:END:",
    [":LOGBOOK:\n@\n- did\n@\n- a :: b\n@\n- c :: d\n:END:"] = ":LOGBOOK:\n- did\n\n\n- a :: b\n- c :: d\n:END:",
    ["- note\n:LOGBOOK:\n@\n:END:\n1. step"] = "- note\n\n\n1. step",
    ["#+foo: x\n@\ntext"] = "#+foo: x\ntext",
    [":LOGBOOK:\n@\n:END:\nSCHEDULED: <2026-01-09 Fri>\ntext"] = "\nSCHEDULED: <2026-01-09 Fri>\ntext",
    ["@\n@\nDEADLINE: <2026-01-09 Fri>"] = "\nDEADLINE: <2026-01-09 Fri>",
    [":LOGBOOK:\n@\n:END:\n:PROPERTIES:\n:TOOLS: x\n:END:"] = "\n:PROPERTIES:\n:TOOLS: x\n:END:",
    [":PROPERTIES:\n:LAST_REPEAT: x\n:END:\nSCHEDULED: <2026-01-09 Fri>"] = "\nSCHEDULED: <2026-01-09 Fri>",
    ["- p\n  - a\n  @\n\n    @\n\n  text\n- q"] = "- p\n  - a\n\n  text\n- q",
    ["1. x\n@\n- y\n- a\n  - b\n  @\n\n    @\n- w8"] = "1. x\n\n\n- y\n- a\n  - b\n\n- w8",
    ["1. a\n\n   @\n\n2. b"] = "1. a\n\n2. b",
    ["- a\n\n  @\n\n  text"] = "- a\n\n  text",
    ["| a |\n@\n| b |"] = "| a |\n\n| b |",
  }) do T.eq({ body, expected }, { body, (copy(body)) }) end
  T.eq({ "invalid", '"A" would mean something else without its clock lines' }, copy("#+name: x\n:LOGBOOK:\n@\n:END:\n:NOTES:\ntext\n:END:"))
end)

T.test("an agent's new heading brings no clock lines or usage properties", function()
  local lines = { "* x", ":PROPERTIES:", ":AGENT_REQUESTS: 9", ":agent_requests+: 9", ":X: 1", ":END:", "CLOCK: [2026-01-04 Sun 10:00]--[2026-01-04 Sun 11:00] =>  1:00", "text" }
  local request = { { op = "insert", at = at("A"), place = "last", lines = lines } }
  local new, results = run("* A", request, { agent = true })
  T.eq({ "* A\n** x\n:PROPERTIES:\n:X: 1\n:END:\ntext", 1 }, { new, results[1].clocks_dropped })
  T.eq(true, (run("* A", request)):find("CLOCK", 1, true) ~= nil)
end)

T.test("an agent cannot add or take away a line that sets a limit", function()
  local line = "#+PROPERTY: TOOLS x"
  local function agent(text, operation) return (run(text, { operation }, { agent = true })) end
  T.eq("protected", agent(line .. "\n* A", { op = "insert", at = at("A"), place = "after", lines = { "* B", line } }))
  T.eq("protected", agent(line .. "\n* A\n" .. line, { op = "delete", at = at("A") }))
  T.eq("* A\n* B\n" .. line:gsub("TOOLS", "OTHER"), agent("* A", { op = "insert", at = at("A"), place = "after", lines = { "* B", (line:gsub("TOOLS", "OTHER")) } }))
end)

T.test("an agent cannot pass limits to another heading by changing titles", function()
  local limit = ":TOOLS: shell\n"
  local function agent(text, request)
    local lines = vim.split(text, "\n")
    local outline = parse.outline(lines, config.for_lines(lines))
    local new, results = batch.apply(outline, outline.settings, request(outline), { agent = true, now = NOW })
    return new and table.concat(new.lines, "\n") or results.reason
  end
  local function raw(before, after) return agent(before, function() return { text = { hunks = { { old = before, new = after } } } } end) end
  local deploy = "\n:PROPERTIES:\n" .. limit .. ":END:"
  T.eq("protected", raw("* Notes\ntext\n* Deploy" .. deploy, "* Log\n* Notes" .. deploy .. "\ntext"))
  local function pair(first, second) return ("* X%s\n:PROPERTIES:\n:ID: %s\n:END:\n* Y%s\n:PROPERTIES:\n%s:ID: %s\n:END:"):format(first, first, second, limit, second) end
  T.eq("protected", raw(pair("n", "d"), pair("d", "n"):gsub("Xd", "New"):gsub("Yn", "Newer")))
  T.eq("* Deploy 2" .. deploy, raw("* Deploy" .. deploy, "* Deploy 2" .. deploy))
  T.eq("protected", (agent("* Notes\n* Deploy" .. deploy, function()
    return { operations = { { op = "set", at = at("Notes"), title = "Deploy" }, { op = "set", at = at("Deploy"), title = "Notes" } } }
  end)))
end)

T.test("raw text pairs headings by ID and title before it compares limits", function()
  local function raw(before, after)
    local lines = vim.split(before, "\n")
    local outline = parse.outline(lines, config.for_lines(lines))
    local new, problem = batch.apply(outline, outline.settings, { text = { hunks = { { old = before, new = after } } } }, { agent = true, now = NOW })
    return new and "ok" or problem.reason
  end
  local function with(title, property) return title .. "\n:PROPERTIES:\n" .. property .. "\n:END:" end
  local p, notes, id = with("* P", ":TOOLS: x"), "* Notes", ":ID: n"
  for name, case in pairs({
    untouched_child_leaves = { "protected", p .. "\n** c\n* d", p .. "\n* d\n** c" },
    untouched_twins_leave = { "protected", p .. "\n** c\n** c", p .. "\n* d\n** c\n** c" },
    twin_leaves_beside_a_new_one = { "protected", p .. "\n** c\n** c", p .. "\n* d\n** c\n** c\n** c" },
    id_leaves_under_a_new_title = { "protected", p .. "\n" .. with("** a", id), p .. "\n* Q\n" .. with("** a2", id) },
    child_with_a_known_title = { "ok", p .. "\n" .. notes, p .. "\n** Notes\n" .. notes },
    child_with_a_known_title_and_id = { "ok", p .. "\n" .. with(notes, id), p .. "\n** Notes\n" .. with(notes, id) },
    twin_deleted = { "ok", p .. "\n** Notes\n" .. notes, p .. "\n" .. notes },
    limited_moves_down = { "ok", p .. "\n* a", "* a\n" .. p },
    limited_renamed_beside_a_new_one = { "ok", p .. "\n* a", with("* P2", ":TOOLS: x") .. "\n* b\n* a" },
    twins_swap = { "ok", notes .. "\n" .. with(notes, ":TOOLS: x"), with(notes, ":TOOLS: x") .. "\n" .. notes },
    ids_exchanged = { "protected", p .. "\n" .. with("** A", id) .. "\n" .. with("* B", ":ID: m"), p .. "\n" .. with("** B", id) .. "\n" .. with("* A", ":ID: m") },
    limited_renamed_and_changed = { "protected", p .. "\n* a", with("* P2", ":TOOLS: y") .. "\n* a" },
  }) do
    T.eq({ name, case[1] }, { name, raw(case[2], case[3]) })
  end
end)

T.test("an agent cannot write characters that the next read of the file drops", function()
  local mark, set = "\239\187\191", "#+PROPERTY: TOOLS x"
  local function agent(before, request) return (run(before, request, { agent = true })) end
  local block = { mark .. "#+begin_example", set, "#+end_example" }
  T.eq("invalid", agent(set .. "\n* A", { { op = "body", at = { preamble = true }, lines = block } }))
  T.eq("invalid", agent("* A", { { op = "insert", at = at("A"), place = "after", lines = { "* X\r", ":PROPERTIES:\r", ":TOOLS: y\r", ":END:\r" } } }))
  T.eq("invalid", agent("* A\n* B\r", { { op = "delete", at = at("A") } }))
  for added, expected in pairs({
    ["x\ry"] = "invalid", ["x\1"] = "invalid", ["x\12"] = "invalid", ["x\127"] = "invalid", ["x\26"] = "invalid", ["x\255"] = "invalid",
    ["x\tyé日" .. mark] = "* A\nx\tyé日" .. mark,
  }) do
    T.eq({ added, expected }, { added, agent("* A", { { op = "body", at = at("A"), lines = { added } } }) })
  end
  T.eq("* A\nx\12\1", agent("* A\nx\12\1\n* B", { { op = "delete", at = at("B") } }))
  T.eq("** TODO t\12 one", agent("* t\12 one", { { op = "set", at = at("t\12 one"), state = "TODO" }, { op = "shift", at = at("t\12 one"), delta = 1 } }))
  for line, expected in pairs({
    ["# vim: set ff=mac :"] = "protected", ["x vi:noeol"] = "protected", ["vim: ff=mac"] = "protected", ["# vim>700: ts=2:fenc=latin1"] = "protected", [" ex: set nobomb:"] = "protected", ["ex: set nobomb:"] = true,
    ["# Vim: set binary:"] = "protected", ["# vim: set ft=org :"] = "protected", ["# vim> 5: set ff=mac :"] = "protected",
    ["vim>-1: fo+=a"] = "protected", ["vi: ts=2 nonsense"] = "protected", ["- ex: se invbomb:"] = "protected", ["# vim: :set ff=mac :"] = "protected", ["vim::set fo+=a:"] = "protected",
    ["# vim1: x vi:ff=mac"] = "protected", ["# vim: ts&"] = "protected", ["# vim: ts =4"] = "protected", ["# vim: set invlist! :"] = "protected", ["# vim: nobomb< :"] = "protected", ["# vim: ff\\:mac"] = "protected", ["# vim: tags list"] = "protected",
    ["In vim: set number"] = true, ["neovim: list"] = true, ["Vim: list of plugins"] = true, ["see ex: tags"] = true, ["see ex: list, tuple"] = true,
    ["- ex: path/to/file"] = true, ["vim 9: list"] = true, ["see vi: x ex: list"] = true, ["use vim: binary files"] = "protected",
    ["set ff=mac"] = true, ["an avi: ff"] = true, ["- ex: put it in the bin"] = true, ["see vim: /usr/bin/vim"] = true, ["| vim: | eol |"] = true,
    ["Vim: how to handle eof"] = true, ["ex: set the table"] = true, ["vim: https://a.b"] = true,
  }) do
    local result = agent("* A", { { op = "body", at = at("A"), lines = { line } } })
    T.eq({ line, expected == true and "* A\n" .. line or expected }, { line, result })
  end
  T.eq("protected", agent("* A\na\0b", { text = { hunks = { { old = "a\0b", new = "a Vim:\0set x vim: list" } } } }))
  T.eq("protected", agent("* A\na\0b", { text = { hunks = { { old = "a\0b", new = "a\0vim: set ff=mac :" } } } }))
  for before, line in pairs({
    ["# vim: ts=2"] = "# vim: ts=2:set ff=mac:", ["# vim: set ff=mac"] = "# vim: ff=mac", ["ex: ff=mac"] = " ex: ff=mac",
    ["# vim: set ts=2: list"] = "# vim: ts=2 list",
  }) do
    T.eq({ before, "protected" }, { before, agent("* A\n" .. before, { { op = "body", at = at("A"), lines = { line } } }) })
  end
  for _, long in ipairs({ ("e"):rep(2e5), (" ex:"):rep(5e4), (" vim1: list"):rep(2e4), (" vim9:x"):rep(3e4), ("Vim "):rep(5e4) }) do
    local start = vim.uv.hrtime()
    agent("* A\n" .. long .. "\n* B", { { op = "delete", at = at("B") } })
    T.eq({ long:sub(1, 9), true }, { long:sub(1, 9), vim.uv.hrtime() - start < 1e9 })
  end
  T.eq("** TODO Use vim: binary files :x:", agent("* Use vim: binary files", {
    { op = "set", at = at("Use vim: binary files"), state = "TODO", tags = { "x" } }, { op = "shift", at = at("Use vim: binary files"), delta = 1 },
  }))
  T.eq("* A\n# vim: ff=mac", agent("* A\n# vim: ff=mac\n* B", { { op = "delete", at = at("B") } }))
  local _, mixed = run("* A\nx\r\n* B", { { op = "delete", at = at("B") } }, { agent = true })
  T.eq({ true, true }, { mixed.message:find("already ends with a carriage return", 1, true) ~= nil, mixed.message:find(":%s/\\r\\+$//", 1, true) ~= nil })
  T.eq("invalid", agent("* A\nx\26\n* B", { { op = "delete", at = at("B") } }))
  T.eq("* A\nx\1", (run("* A", { { op = "body", at = at("A"), lines = { "x\1" } } })))
  T.eq("* B", agent("* A\r\n* B", { { op = "delete", at = at("A") } }))
end)

T.test("the lines that set limits keep their order and their place outside of blocks", function()
  local function raw(before, after)
    local lines = vim.split(before, "\n")
    local outline = parse.outline(lines, config.for_lines(lines, "/n/s.org", function(path) return path:find("lim") and { "#+PROPERTY: TOOLS lim" } end))
    local new, problem = batch.apply(outline, outline.settings, { text = { hunks = { { old = before, new = after } } } }, { agent = true, now = NOW })
    return new and "ok" or problem.reason
  end
  local block = "%s\n#+begin_example\n%s\n#+end_example"
  local set, add = "#+PROPERTY: TOOLS a", "#+PROPERTY: TOOLS+ a"
  config.setup({ files = { "/n" } })
  T.eq("protected", raw(block:format(set, add), block:format(add, set)))
  T.eq("protected", raw(set, "#+SETUPFILE: lim.org\n" .. set))
  T.eq("protected", raw(set, "#+SETUPFILE: gone.org\n" .. set))
  T.eq("protected", raw("#+PROPERTY: TOOLS lim", "#+SETUPFILE: lim.org"))
  T.eq("ok", raw("#+SETUPFILE: lim.org\n* A", "#+SETUPFILE: lim.org\n* B"))
  T.eq("ok", raw(set, block:format(set, add)))
  T.eq("ok", raw(set, set .. "\n#+PROPERTY: OTHER a"))
  config.setup()
end)

T.test("a change of COOKIE_DATA counts again", function()
  T.eq("* A [1/2]\n:PROPERTIES:\n:COOKIE_DATA: recursive\n:END:\n** TODO B\n*** DONE c", (run("* A [0/1]\n** TODO B\n*** DONE c",
    { { op = "set", at = at("A"), properties = { { name = "COOKIE_DATA", value = "recursive" } } } })))
end)

T.test("a refusal names a line of the original text or none", function()
  local text = "* A\nold\n* B\n| a |\nCLOCK: [2026-01-05 Mon 09:00]\n| b |"
  local cancel = { op = "clock_cancel", at = at("B") }
  local _, problem = run(text, { cancel })
  T.eq("the table on line 6 would join another one", problem.message)
  _, problem = run(text, { { op = "delete", at = at("A") }, cancel })
  T.eq({ "the table on a line would join another one", 2 }, { problem.message, problem.operation })
end)

T.test("a copy gets new IDs, and an ID is never doubled", function()
  local text = "* A\n:PROPERTIES:\n:ID: one\n:END:\n** B\n:PROPERTIES:\n:ID: two\n:X: 1\n:END:\n* C"
  local new, results, outline = run(text, { { op = "copy", at = { id = "one" }, to = at("C"), place = "last" } })
  local ids = address.ids(outline)
  T.eq({ 4, 1, 1, "id" }, { vim.tbl_count(ids), #ids.one, #ids.two, (next(results[1].address)) })
  T.eq(2, select(2, new:gsub(":X: 1", "")))
  T.eq("duplicate_id", (run(text, { { op = "insert", at = at("C"), place = "last", lines = { "* x", ":PROPERTIES:", ":ID: one", ":END:" } } })))
  T.eq("duplicate_id", (run(text, { { op = "set", at = at("C"), properties = { { name = "ID", value = "one" } } } })))
  T.eq("duplicate_id", (run(text, { text = { hunks = { { old = ":ID: two", new = ":ID: one" } } } })))
end)

T.test("clocks, notes and a repeating task report what they did", function()
  local new, results = run("* TODO A\nSCHEDULED: <2026-01-01 Thu +1w>\nCLOCK: [2026-01-05 Mon 09:00]\n* B", {
    { op = "set", at = at("A"), state = "DONE" }, { op = "clock_in", at = at("B") }, { op = "note", at = at("B"), text = "hello" },
  })
  T.eq({ true, { 60 } }, { new:find("SCHEDULED: <2026-01-08 Thu +1w>", 1, true) ~= nil, results[1].minutes })
  T.eq({ true, true }, { new:find("CLOCK: [2026-01-05 Mon 10:00]\n", 1, true) ~= nil, new:find("  hello", 1, true) ~= nil })
  T.eq("<2026-01-08 Thu +1w>", results[1].next_date)
  T.eq(nil, results[1].heading)
  new, results = run(new, { { op = "clock_out", at = at("B") } })
  T.eq({ 0 }, results[1].minutes)
end)

T.test("new state words count for the next operation", function()
  T.eq("#+todo: OPEN | SHUT\n* SHUT A\nCLOSED: [2026-01-05 Mon 10:00]", (run("text\n* A", {
    { op = "set", at = at("A"), state = "SHUT" }, { op = "body", at = { preamble = true }, lines = { "#+todo: OPEN | SHUT" } },
  })))
end)

T.test("text is replaced by content or by lines", function()
  local text = "* A\none two\none\n* B"
  local function change(...) return (run(text, { text = { hunks = { ... } } })) end
  T.eq("* A\n1 two\none\n* B", change({ old = "one two", new = "1 two" }))
  T.eq("ambiguous", change({ old = "one", new = "1" }))
  T.eq("missing", change({ old = "none", new = "1" }))
  T.eq("ambiguous", (run("a\n-\na\n-\na", { text = { hunks = { { old = "a\n-\na", new = "b" } } } })))
  T.eq("* A\n1 two\n1\n* C", change({ old = "one", new = "1", all = true }, { old = "* B", new = "* C" }))
  T.eq("overlap", change({ old = "one two", new = "x" }, { old = "two\none", new = "y" }))
  T.eq("* C\none two\none\n* D", change({ old = "* B", new = "* D" }, { old = "* A", new = "* C" }))
  T.eq("* A\n1\n2\nx\none\n* B", change({ first = 2, last = 2, old = "one two", new = "x" }, { first = 2, last = 1, old = "", new = "1" }, { first = 2, last = 1, old = "", new = "2" }))
  T.eq("xa", (run("aaa", { text = { hunks = { { old = "aa", new = "x", all = true } } } })))
  T.eq("invalid", change({ first = 2, last = 5, old = "x", new = "x" }))
  T.eq("* A\nx\ny\none\n* B", change({ first = 2, last = 2, old = "one two", new = "x\ny" }))
  T.eq("* A\none\n* B", change({ first = 2, last = 2, old = "one two\n", new = "" }))
  T.eq("* A\nz\none two\none\n* B\nend", change({ first = 2, last = 1, old = "", new = "z" }, { first = 5, last = 4, old = "", new = "end" }))
  T.eq("stale", change({ first = 2, last = 2, old = "other", new = "x" }))
  T.eq("invalid", change({ first = 2, last = 2, new = "x" }))
  T.eq("invalid", change({ first = 2, last = 9, old = "x", new = "x" }))
  T.eq("* A\nx\none\n* B", (run(text, { text = { baseline = text, hunks = { { first = 2, last = 2, new = "x" } } } })))
  T.eq("stale", (run(text, { text = { baseline = text .. "x", hunks = { { first = 2, last = 2, new = "x" } } } })))
  local known = revision(text, { preamble = true }, "file")
  T.eq("* A\nx\none\n* B", (run(text, { text = { revision = known, hunks = { { first = 2, last = 2, new = "x" } } } })))
  T.eq("stale", (run(text, { text = { revision = "0", hunks = { { first = 2, last = 2, new = "x" } } } })))
  T.eq("", change({ first = 1, last = 4, old = text, new = "" }))
  local blank = "* A\n\nx"
  T.eq("* A\ny\nx", (run(blank, { text = { hunks = { { first = 2, last = 2, old = "", new = "y" } } } })))
  T.eq("* A\ny\nx", (run(blank, { text = { hunks = { { first = 2, last = 2, old = "\n", new = "y" } } } })))
  T.eq("y\nx", (run(blank, { text = { hunks = { { first = 1, last = 2, old = "* A\n", new = "y" } } } })))
  T.eq("stale", (run("* A\n", { text = { baseline = "* A", hunks = { { first = 1, last = 1, new = "y" } } } })))
  local settings = config.for_lines({})
  for _, request in ipairs({ { baseline = "", hunks = { { first = 1, last = 0, new = "* x" } } }, { hunks = { { first = 1, last = 0, old = "", new = "* x" } } } }) do
    T.eq({ "* x" }, batch.apply(parse.outline({}, settings), settings, { text = request }, {}).lines)
  end
end)

T.test("an agent cannot change a protected property", function()
  local own = "* A\n:PROPERTIES:\n:TOOLS: read\n:END:\nbody\n* B\n* A"
  local agent = { agent = true }
  local function reason(request) return (run(own, request, agent)) end
  for _, request in ipairs({
    { { op = "set", at = at("B"), properties = { { name = "tools", value = "bash" } } } },
    { text = { hunks = { { old = ":TOOLS: read", new = ":TOOLS: read\n:BUDGET+: 5" } } } },
    { { op = "insert", at = at("B"), place = "last", lines = { "* x", ":PROPERTIES:", ":MODEL: big", ":END:" } } },
    { { op = "body", at = { preamble = true }, lines = { "#+PROPERTY: DEPENDS x" } } },
    { text = { hunks = { { old = ":TOOLS: read", new = ":TOOLS: bash" } } } },
    { text = { hunks = { { old = ":TOOLS: read\n", new = "" } } } },
    { text = { hunks = { { old = "* B", new = "* B\n:PROPERTIES:\n:TOOLS: read\n:END:" } } } },
    { text = { hunks = { { old = "* A\n:PROP", new = "* A\n* C\n:PROP" } } } },
    { text = { hunks = { { first = 1, last = 1, old = "* A", new = "#+PROPERTY: TOOLS bash\n* A" } } } },
  }) do T.eq({ request, "protected" }, { request, reason(request) }) end
  T.eq("* A\n:PROPERTIES:\n:TOOLS: read\n:END:", (run("* 0\n* A\n:PROPERTIES:\n:TOOLS: read\n:END:", { text = { hunks = { { old = "* 0\n", new = "" } } } }, agent)))
  T.eq("* 0\n* A\n:PROPERTIES:\n:TOOLS: read\n:END:", (run("* A\n:PROPERTIES:\n:TOOLS: read\n:END:", { text = { hunks = { { old = "* A", new = "* 0\n* A" } } } }, agent)))
  local unique = own:gsub("\n%* A$", "")
  T.eq("protected", (run(unique, { { op = "delete", at = at("A") } }, agent)))
  T.eq("protected", (run(unique, { { op = "copy", at = at("A"), to = at("B"), place = "last" } }, agent)))
  T.eq("* B\n** A\n:PROPERTIES:\n:TOOLS: read\n:END:\nbody", (run(unique, { { op = "move", at = at("A"), to = at("B"), place = "last" } }, agent)))
  T.eq("* C", (run(unique, { { op = "set", at = at("A"), title = "C" } }, agent)):match("^[^\n]*"))
  T.eq("* B", (run(unique, { { op = "delete", at = at("A") } })))
  T.eq(true, reason({ text = { hunks = { { old = "body", new = "text" } } } }):find("\ntext\n", 1, true) ~= nil)
  T.eq(true, reason({ text = { hunks = { { old = "body\n* B\n* A", new = "* Z\nbody\n* B" } } } }):find("* Z", 1, true) ~= nil)
end)

T.test("an agent cannot add, change, remove or copy CHECK, and the headings below do not inherit it", function()
  local own = "* A\n:PROPERTIES:\n:CHECK: tests\n:END:\n** B\n* C"
  for _, each in ipairs({
    { { { op = "set", at = at("C"), properties = { { name = "CHECK", value = "x" } } } }, "* C\n:PROPERTIES:\n:CHECK: x\n:END:" },
    { { { op = "set", at = at("A"), properties = { { name = "CHECK", value = "other" } } } }, ":CHECK: other" },
    { { { op = "set", at = at("A"), properties = { { name = "CHECK", value = false } } } }, "^%* A\n%*%* B" },
    { { { op = "insert", at = at("C"), place = "last", lines = { "* x", ":PROPERTIES:", ":CHECK: tests", ":END:" } } },
      "** x\n:PROPERTIES:\n:CHECK: tests" },
    { { { op = "copy", at = at("A"), to = at("C"), place = "last" } }, "** A\n:PROPERTIES:\n:CHECK: tests" },
    { { { op = "body", at = { preamble = true }, lines = { "#+PROPERTY: CHECK x" } } }, "#+PROPERTY: CHECK x" },
    { { text = { hunks = { { old = ":CHECK: tests", new = ":CHECK: other" } } } }, ":CHECK: other" },
    { { text = { hunks = { { old = ":CHECK: tests\n", new = "" } } } }, ":PROPERTIES:\n:END:" },
  }) do
    T.eq({ each[1], "protected" }, { each[1], (run(own, each[1], { agent = true })) })
    local changed = run(own, each[1])
    T.eq({ each[1], true }, { each[1], changed:find(each[2], 1, each[2]:sub(1, 1) ~= "^") ~= nil })
  end
  T.eq("* A\n:PROPERTIES:\n:CHECK: tests\n:END:\n* B\n* C",
    (run(own, { { op = "shift", at = at("A", "B"), delta = -1 } }, { agent = true })))
end)

T.test("an agent can write DEPENDS only at headings that its insert operation makes", function()
  local own = "* TODO A\n:PROPERTIES:\n:ID: a1\n:DEPENDS: gone\n:END:\n* TODO B"
  local agent = { agent = true }
  local function step(title, words, id)
    return { "* TODO " .. title, ":PROPERTIES:", ":ID: " .. id, ":DEPENDS: " .. words, ":END:" }
  end
  local function insert(lines, more, at_heading)
    return run(own, { { op = "insert", at = at_heading or { preamble = true }, place = "last", lines = lines } }, more or agent)
  end
  local two = vim.list_extend(step("C", "a1 user", "c1"), step("D", "c1, previous", "d1"))
  T.eq(own .. "\n" .. table.concat(two, "\n"), (insert(two)))
  T.eq(own .. "\n** TODO C\n:PROPERTIES:\n:ID: c1\n:DEPENDS: a1\n:END:", (insert(step("C", "a1", "c1"), nil, at("B"))))
  T.eq("protected", (insert(two, { agent = true, moves_limits = true })))
  for _, each in ipairs({
    { { op = "set", at = at("B"), properties = { { name = "DEPENDS", value = "a1" } } } },
    { { op = "set", at = at("A"), properties = { { name = "DEPENDS", value = "user" } } } },
    { { op = "set", at = at("A"), properties = { { name = "DEPENDS", value = false } } } },
    { { op = "copy", at = at("A"), to = at("B"), place = "last" } },
    { { op = "delete", at = at("A") } },
    { text = { hunks = { { old = ":DEPENDS: gone", new = ":DEPENDS: user" } } } },
    { text = { hunks = { { old = ":DEPENDS: gone\n", new = "" } } } },
    { text = { hunks = { { old = "* TODO B", new = "* TODO B\n" .. table.concat(step("C", "a1", "c1"), "\n") } } } },
    { { op = "delete", at = at("A") }, { op = "insert", at = at("B"), place = "after", lines = step("A", "user", "a2") } },
  }) do T.eq({ each, "protected" }, { each, (run(own, each, agent)) }) end
  for _, name in ipairs({ "TOOLS", "MODEL", "BUDGET", "CHECK", "AUTOSTART" }) do
    local lines = step("C", "a1", "c1")
    table.insert(lines, 5, (":%s: read"):format(name))
    T.eq({ name, "protected" }, { name, (insert(lines)) })
    T.eq({ name, "protected" }, { name, (insert(vim.list_extend(step("X", "a1", "x1"), lines))) })
  end
end)

T.test("an agent's new DEPENDS must lead to headings of the file and must not close a circle", function()
  local own = "* TODO A\n:PROPERTIES:\n:ID: a1\n:DEPENDS: later\n:END:\n* TODO B\n:PROPERTIES:\n:DEPENDS: gone\n:END:"
  local function insert(words, id, more)
    local lines = { "* TODO C", ":PROPERTIES:", ":ID: " .. id, ":DEPENDS: " .. words, ":END:" }
    local reason, problem = run(own, { { op = "insert", at = { preamble = true }, place = "last", lines = vim.list_extend(lines, more or {}) } }, { agent = true })
    return { reason, type(problem) == "table" and problem.message or nil }
  end
  T.eq({ "invalid", 'DEPENDS of "C": no heading in this file has the ID "nobody"' }, insert("a1 nobody", "c1"))
  T.eq({ "invalid", 'DEPENDS of "C": the headings wait for each other in a circle: "C" after "A" after "C"' }, insert("a1", "later"))
  T.eq({ "invalid", 'DEPENDS of "C": the headings wait for each other in a circle: "C" after "D" after "C"' },
    insert("d1", "c1", { "* TODO D", ":PROPERTIES:", ":ID: d1", ":DEPENDS: c1", ":END:" }))
  T.eq({ "invalid", 'DEPENDS of "D": DEPENDS is empty. Write previous, user or the ID of a heading' },
    insert("a1", "c1", { "* TODO D", ":PROPERTIES:", ":DEPENDS:", ":END:" }))
  T.eq(true, insert("a1", "c1")[1]:find("\n* TODO C\n", 1, true) ~= nil)
end)

T.test("an agent cannot change the limits that a heading inherits", function()
  local text = "* P\n:PROPERTIES:\n:TOOLS: read\n:DEPENDS: z\n:END:\n** C\n** D\n:PROPERTIES:\n:TOOLS+: bash\n:END:\n* Q\n:PROPERTIES:\n:MODEL: big\n:END:\n* R\n** S"
  local function reason(request, more) return (run(text, request, more or { agent = true })) end
  local C, D = at("P", "C"), at("P", "D")
  for _, request in ipairs({
    { { op = "shift", at = C, delta = -1 } }, { { op = "move", at = C, to = at("Q"), place = "last" } }, { { op = "move", at = D, to = at("R"), place = "last" } },
    { { op = "move", at = at("R"), to = at("P"), place = "last" } }, { text = { hunks = { { old = "** C", new = "* C" } } } },
    { text = { hunks = { { old = "** C", new = "* N\n** C" } } } }, { text = { hunks = { { old = ":TOOLS+: bash", new = ":TOOLS: bash" } } } },
    { text = { hunks = { { old = ":TOOLS: read", new = ":TOOLS+: read" } } } },
  }) do T.eq({ request, "protected" }, { request, reason(request) }) end
  for _, request in ipairs({
    { { op = "move", at = C, to = at("P"), place = "last" } }, { { op = "shift", at = at("R", "S"), delta = -1 } },
    { { op = "move", at = at("P"), to = at("R"), place = "last" } }, { { op = "insert", at = at("P"), place = "last", lines = { "* new" } } },
    { { op = "delete", at = C } }, { text = { hunks = { { old = "* P", new = "* Renamed" } } } }, { text = { hunks = { { old = "** C", new = "** N\n** C" } } } },
  }) do T.eq({ request, "accepted" }, { request, select(3, run(text, request, { agent = true })) and "accepted" }) end
  T.eq(true, select(3, run(text, { { op = "shift", at = C, delta = -1 } })) ~= nil)
  local own = "* P\n:PROPERTIES:\n:TOOLS: read\n:END:\n** C\n:PROPERTIES:\n:TOOLS: bash\n:END:\n* Z\n:PROPERTIES:\n:DEPENDS: x\n:END:\n** Y"
  T.eq("protected", (run(own, { { op = "shift", at = C, delta = -1 } }, { agent = true })))
  T.eq(true, select(3, run(own, { { op = "shift", at = at("Z", "Y"), delta = -1 } }, { agent = true })) ~= nil)
  T.eq("protected", (run("text", { { op = "set", at = { preamble = true }, properties = { { name = "TOOLS", value = "x" } } } }, { agent = true })))
  local states = "* NEXT A\n:PROPERTIES:\n:TOOLS: read\n:END:"
  T.eq("#+TODO: NEXT | DONE\n" .. states, (run(states, { text = { hunks = { { first = 1, last = 0, old = "", new = "#+TODO: NEXT | DONE" } } } }, { agent = true })))
end)

T.test("an agent cannot widen limits that several lines or levels give together", function()
  local function drawer(...) return ":PROPERTIES:\n" .. table.concat({ ... }, "\n") .. "\n:END:" end
  local function agent(text, request) return (run(text, request, { agent = true })) end
  local function raw(before, after) return agent(before, { text = { hunks = { { old = before, new = after } } } }) end
  local parent, own = drawer(":TOOLS: read", ":BUDGET: 1000"), drawer(":TOOLS: read edit exec", ":BUDGET: 900000")
  local text = "* P\n" .. parent .. "\n** H\n" .. own .. "\n* Q"
  T.eq("protected", agent(text, { { op = "move", at = at("P", "H"), to = at("Q"), place = "last" } }))
  T.eq("protected", agent(text, { { op = "shift", at = at("P", "H"), delta = -1, whole = true } }))
  for name, case in pairs({
    promoted = { text, (text:gsub("%*%* H", "* H")) },
    first_list = { "* H\n" .. drawer(":TOOLS: read", ":TOOLS: read exec"), "* H\n" .. drawer(":TOOLS: read exec") },
    last_list = { "* H\n" .. drawer(":TOOLS: read exec", ":TOOLS: read"), "* H\n" .. drawer(":TOOLS: read exec") },
    first_list_of_the_file = { drawer(":TOOLS: read", ":TOOLS: read exec") .. "\n* H", drawer(":TOOLS: read exec") .. "\n* H" },
    first_budget = { "* H\n" .. drawer(":BUDGET: 10", ":BUDGET: 9999"), "* H\n" .. drawer(":BUDGET: 9999") },
    joined_lists = { "* H\n" .. drawer(":TOOLS: read", ":TOOLS+: exec"), "* H\n" .. drawer(":TOOLS: read exec") },
    order_of_models = { "* H\n" .. drawer(":MODEL: a", ":MODEL: b"), "* H\n" .. drawer(":MODEL: b", ":MODEL: a") },
    name_of_a_tool = { "* H\n" .. drawer(":TOOLS: org_read"), "* H\n" .. drawer(":TOOLS: read") },
  }) do T.eq({ name, "protected" }, { name, raw(case[1], case[2]) }) end
  T.eq("* H\n" .. drawer(":X: 1", ":tools:  read"), raw("* H\n" .. drawer(":TOOLS: read", ":X: 1"), "* H\n" .. drawer(":X: 1", ":tools:  read")))
  local levels = "* P\n" .. parent .. "\n** A\n** H\n" .. own
  T.eq(true, agent(levels, { { op = "move", at = at("P", "H"), to = at("P"), place = "first" } }):find("^%* P\n.-\n%*%* H") ~= nil)
end)

T.test("emptying the top of the file leaves the first heading alone", function()
  T.eq("* A [9/9]\n* B", (run("old\n* A [9/9]\n* B", { { op = "body", at = { preamble = true }, lines = {} } })))
end)

T.test("a request with a wrong form is refused", function()
  for _, request in ipairs({
    {}, { 1 }, { { op = "fly", at = at("A") } }, { { op = "set", at = at("A"), colour = 1 } }, { { op = "delete", at = at("A"), line = 1 } },
    { { op = "copy", at = at("A") } }, { { op = "note", at = at("A") } }, { { op = "set", at = at("A"), properties = "x" } }, { { op = "set", at = at("A"), properties = { "x" } } },
    { { op = "set", at = at("A"), properties = { { value = "x" } } } }, { { op = "set", at = at("A"), properties = vim.NIL } }, { { op = "body", at = at("A") } }, { { op = "insert", at = at("A"), place = "last" } },
    { { op = "note", at = { preamble = true }, text = "x" } }, { { op = "delete", at = { preamble = true } } },
    { { op = "clock_in", at = { preamble = true } } }, { { op = "move", at = { preamble = true }, to = at("A"), place = "last" } },
    { { op = "shift", at = at("A") } }, { { op = "shift", at = { preamble = true }, delta = 1, whole = true } },
    { text = {} }, { text = { hunks = {} } }, { text = { hunks = { {} } } }, { text = { hunks = { { new = "x" } } } }, { text = { hunks = { { old = "", new = "x" } } } },
    { text = { hunks = { { old = "A", new = "x", all = true, first = 1, last = 1 } } } }, { text = { hunks = { { old = "A", new = "x" } } }, operations = {} },
  }) do T.eq({ request, "invalid" }, { request, (run("* A", request)) }) end
  T.eq("missing", (run("* A", { { op = "delete", at = at("B") } })))
end)

T.test("an agent cannot ask for text that is taken as it is", function()
  local lines = { "* A" }
  local outline = parse.outline(lines, config.for_lines(lines))
  local request = { operations = { { op = "body", at = { path = { "A" } }, lines = { "x" }, as_is = true } } }
  local new, problem = batch.apply(outline, outline.settings, request, { agent = true })
  T.eq({ nil, "as_is is not for agents" }, { new, problem.message:match("as_is is.*") })
end)

local GIVEN = "* A\n:PROPERTIES:\n:ID: a1\n:AGENT: Fix 7k2m\n:AGENT_REQUESTS: 3\n:END:\n:LOGBOOK:\nCLOCK: [2026-01-05 Mon 09:00]\n:END:\ntext\n* B\n:PROPERTIES:\n:AGENT_LAST: Old 1234\n:END:"
local START = { year = 2026, month = 1, day = 5, hour = 9, minute = 0 }

T.test("an agent cannot change what the plugin writes", function()
  local context = { agent = true, assigned = { a1 = { clock_start = START } } }
  local a, b, NAMES = { id = "a1" }, at("B"), "AGENT, AGENT_LAST, AGENT_REQUESTS, AGENT_INPUT_TOKENS, AGENT_OUTPUT_TOKENS"
  local plain = ('only the plugin and the user change %s of "%%s"'):format(NAMES)
  local identity = 'an agent cannot remove or change the ID of "A", because an agent works on it'
  local running = 'an agent cannot change the running clock of "A", because it measures the work of an agent'
  local function set(where, name, value) return { { op = "set", at = where, properties = { { name = name, value = value } } } } end
  local function text(old, new) return { text = { hunks = { { old = old, new = new } } } } end
  local of_file = ("only the plugin and the user change %s of the #+PROPERTY lines of the file"):format(NAMES)
  local cases = {
    { set(a, "AGENT", false), plain:format("A") }, { set(a, "AGENT", "Other"), plain:format("A") }, { text(":AGENT: Fix 7k2m", ":AGENT: Fix 7k2m\n:agent+: x"), plain:format("A") },
    { set(b, "AGENT", "x"), plain:format("B") }, { set(b, "AGENT_LAST", false), plain:format("B") },
    { set(a, "ID", "a2"), identity }, { set(a, "ID", false), identity },
    { text(":AGENT: Fix 7k2m\n", ""), plain:format("A") }, { text(":AGENT_REQUESTS: 3", ":AGENT_REQUESTS: 1"), plain:format("A") },
    { text(":AGENT_REQUESTS: 3", ":AGENT_REQUESTS: 3\n:agent_input_tokens: 1"), plain:format("A") },
    { text(":AGENT_LAST:", ":AGENT:"), plain:format("B") }, { text("* A\n:PROPERTIES:", "* A\n\n:PROPERTIES:"), plain:format("A") },
    { text(":ID: a1", ":ID: a2"), identity }, { text("* A\n:PROPERTIES:\n:ID: a1\n", "* A\n:PROPERTIES:\n"), identity },
    { text("CLOCK: [2026-01-05 Mon 09:00]", "CLOCK: [2026-01-05 Mon 08:00]"), running },
    { text("CLOCK: [2026-01-05 Mon 09:00]", "CLOCK: [2026-01-05 Mon 09:00]--[2026-01-05 Mon 09:30] =>  0:30"), running },
    { text("CLOCK: [2026-01-05 Mon 09:00]", "CLOCK: [2026-01-05 Mon 09:00]\nCLOCK: [2026-01-05 Mon 09:10]"), running },
    { text("* B", "* C\n:PROPERTIES:\n:AGENT: x\n:END:\n* B"), plain:format("C") },
    { { { op = "insert", at = b, place = "last", lines = { "* N", "#+PROPERTY: AGENT x" } } }, of_file }, { text("text", "#+PROPERTY: agent_requests+ 99"), of_file },
  }
  for index, case in ipairs(cases) do
    local reason, problem = run(GIVEN, case[1], context)
    T.eq({ index, "protected", case[2] }, { index, reason, type(problem) == "table" and problem.message })
  end
  local reason, problem = run(GIVEN, { { op = "delete", at = a } }, context)
  T.eq({ "running_clock", running }, { reason, problem.message })
  local bare = "x\n* A\n:PROPERTIES:\n:ID: a1\n:END:\n* B"
  T.eq(identity, select(2, run(bare, { { op = "delete", at = a } }, context)).message)
  T.eq(("only the plugin and the user change %s of the top of the file"):format(NAMES),
    select(2, run(bare, text("x\n", ":PROPERTIES:\n:AGENT: x\n:END:\n"), context)).message)
  T.eq("invalid", (run(GIVEN, { { op = "usage", at = a, requests = 1, input = 1, output = 1 } }, context)))
  T.eq("invalid", (run(GIVEN, set(a, "AGENT_REQUESTS", "1"), context)))
  local both = { { op = "set", at = a, state = "DONE" }, { op = "clock_in", at = at("B") } }
  T.eq('an agent cannot start the clock of "B". Only the user can', select(2, run(GIVEN, both, context)).message)
end)

T.test("an agent can delete a heading whose assignment has ended", function()
  local context = { agent = true, assigned = { a1 = { clock_start = START } } }
  local function heading(...) return "* B\n:PROPERTIES:\n" .. table.concat({ ... }, "\n") .. "\n:END:\n* C" end
  local function delete(text) return (run(text, { { op = "delete", at = at("B") } }, context)) end
  T.eq({ "* C", "* C" }, { delete(heading(":AGENT_LAST: Old 1234")), delete(heading(":AGENT_REQUESTS: 3")) })
  T.eq("* C", (run(heading(":AGENT_LAST: x"), { text = { hunks = { { old = heading(":AGENT_LAST: x"), new = "* C" } } } }, context)))
  for _, line in ipairs({ ":AGENT: x", ":agent+: x", ":ID: a1" }) do
    T.eq({ line, "protected" }, { line, delete(heading(":AGENT_LAST: y", line)) })
  end
  T.eq("protected", (run(heading(":AGENT_LAST: x"), { text = { hunks = { { old = ":AGENT_LAST: x", new = ":AGENT_LAST: z" } } } }, context)))
end)

T.test("an agent cannot exchange two lines of one name", function()
  local function raw(old, new)
    local before = "* A\n:PROPERTIES:\n" .. old .. "\n:END:"
    return (run(before, { text = { hunks = { { old = old, new = new } } } }, { agent = true }))
  end
  T.eq("protected", raw(":AGENT: x\n:AGENT: y", ":AGENT: y\n:AGENT: x"))
  T.eq("protected", raw(":AGENT: x\n:AGENT: y", ":AGENT: z\n:AGENT: y"))
  T.eq("protected", raw(":AGENT_REQUESTS: 1\n:AGENT_REQUESTS+: 2", ":AGENT_REQUESTS+: 2\n:AGENT_REQUESTS: 1"))
end)

T.test("an agent can still work on a heading that is given to an agent", function()
  local context = { agent = true, assigned = { a1 = { clock_start = START } } }
  local new = run(GIVEN, { { op = "set", at = { id = "a1" }, state = "DONE", title = "Aa" }, { op = "body", at = { id = "a1" }, lines = { "more" } } }, context)
  T.eq((GIVEN:gsub("%* A\n", "* DONE Aa\nCLOSED: [2026-01-05 Mon 10:00]\n"):gsub("text", "more")), new)
  new = run(GIVEN, { { op = "move", at = at("A"), to = at("B"), place = "last" } }, context)
  T.eq(true, new:find("** A\n:PROPERTIES:\n:ID: a1\n:AGENT: Fix 7k2m\n:AGENT_REQUESTS: 3\n", 1, true) ~= nil)
  new = run(GIVEN, { text = { hunks = { { old = "text\n* B", new = "other\n* Bee" } } } }, context)
  T.eq("protected", new)
  T.eq(true, vim.startswith(run(GIVEN, { text = { hunks = { { old = "text", new = "other" } } } }, context), "* A\n"))
  T.eq("* A\n:PROPERTIES:\n:AGENT: x\n:ID: a1\n:END:", (run("* A\n:PROPERTIES:\n:ID: a1\n:AGENT: x\n:END:",
    { text = { hunks = { { old = ":ID: a1\n:AGENT: x", new = ":AGENT: x\n:ID: a1" } } } }, context)))
  T.eq("* A\n:PROPERTIES:\n:AGENT_LAST: y\n:AGENT: x\n:END:", (run("* A\n:PROPERTIES:\n:AGENT: x\n:AGENT_LAST: y\n:END:",
    { text = { hunks = { { old = ":AGENT: x\n:AGENT_LAST: y", new = ":AGENT_LAST: y\n:AGENT: x" } } } }, context)))
  local other = { { op = "set", at = { id = "a1" }, properties = { { name = "ID", value = "z" } } } }
  T.eq(true, run(GIVEN:gsub("CLOCK:[^\n]*%d%]\n", ""), other, { agent = true }):find(":ID: z", 1, true) ~= nil)
  T.eq("the ID of \"A\" must stay while a clock runs there", select(2, run(GIVEN, other, { agent = true })).message)
  T.eq(true, run(GIVEN, { { op = "set", at = { id = "a1" }, properties = { { name = "AGENT", value = false } } } }):find("AGENT:", 1, true) == nil)
end)

T.test("no operation of an agent stops a running clock", function()
  local where, shifted = { id = "a1" }, "SCHEDULED: <2026-01-12 Mon +1w>"
  local repeated = GIVEN:gsub("%* A\n", "* TODO A\nSCHEDULED: <2026-01-05 Mon +1w>\n")
  local done = { { op = "set", at = where, state = "DONE" } }
  local open, closed = "\nCLOCK: [2026-01-05 Mon 09:00]\n", "\nCLOCK: [2026-01-05 Mon 09:00]--[2026-01-05 Mon 10:00] =>  1:00\n"
  local function has(text, part) return text:find(part, 1, true) ~= nil end
  for _, assigned in ipairs({ {}, { a1 = {} }, { a1 = { clock_start = START } } }) do
    local agent = { agent = true, assigned = assigned }
    local new = run(GIVEN, done, agent)
    T.eq({ true, true }, { has(new, "* DONE A\nCLOSED: "), has(new, open) })
    new = run(repeated, done, agent)
    T.eq({ true, true }, { has(new, shifted), has(new, open) })
    for op, word in pairs({ clock_in = "start", clock_out = "stop", clock_cancel = "drop" }) do
      for _, text in ipairs({ GIVEN, (GIVEN:gsub("CLOCK: [^\n]+\n", "")) }) do
        local reason, problem = run(text, { { op = op, at = where } }, agent)
        T.eq({ "protected", ('an agent cannot %s the clock of "A". Only the user can'):format(word) }, { reason, problem.message })
      end
    end
  end
  T.eq({ true, true }, { has(run(GIVEN, done), closed), has(run(GIVEN, { { op = "clock_out", at = where } }), closed) })
end)

local OPEN = "CLOCK: [2026-01-05 Mon 09:00]"

local function by_agent(text, wanted, assigned)
  local new, problem = run(text, wanted[1] and wanted or { text = { hunks = { wanted } } }, { agent = true, assigned = assigned or {} })
  return problem and problem.message or new, problem and problem.reason
end

T.test("raw text of an agent leaves the open clock lines of the user as they are", function()
  local given = "* A\n:LOGBOOK:\n" .. OPEN .. "\n:END:\ntext\n** B\nmore\n* C\n- item\n  " .. OPEN .. "\n* D\nlast"
  local function runs_in(title) return { ("the user's clock runs in \"%s\", and only the user can stop it"):format(title), "running_clock" } end
  local function starts_in(title) return { ('the change would start a clock in "%s", and only the user can start one'):format(title), "protected" } end
  for index, case in ipairs({
    { ":LOGBOOK:\n" .. OPEN, ":LOGBOOK:\n" .. OPEN .. "--[2026-01-05 Mon 09:30] =>  0:30", runs_in("A") },
    { ":LOGBOOK:\n" .. OPEN .. "\n", ":LOGBOOK:\n", runs_in("A") },
    { ":LOGBOOK:\n" .. OPEN, ":LOGBOOK:\nCLOCK: [2026-01-05 Mon 08:00]", runs_in("A") },
    { ":LOGBOOK:\n" .. OPEN, ":LOGBOOK:\n" .. OPEN .. " x", runs_in("A") },
    { ":LOGBOOK:\n" .. OPEN, ":LOGBOOK:\n" .. OPEN .. "\n" .. OPEN, runs_in("A") },
    { "* A\n:LOGBOOK:", "* A\n* New\n:LOGBOOK:", runs_in("A") },
    { ":LOGBOOK:\n" .. OPEN .. "\n:END:", "#+begin_example\n" .. OPEN .. "\n#+end_example", runs_in("A") },
    { "- item\n  " .. OPEN .. "\n* D", "- item\n* D\n" .. OPEN, runs_in("C") },
    { "* C\n- item\n  " .. OPEN .. "\n", "", runs_in("C") },
    { "last", "clock: [2026-01-05 Mon 07:00]", starts_in("D") },
    { "* D", "* New\n" .. OPEN .. "\n* D", starts_in("New") },
  }) do
    T.eq({ index, case[3] }, { index, { by_agent(given, { old = case[1], new = case[2] }) } })
  end
  T.eq({ "the user's clock runs in the text above the first heading, and only the user can stop it", "running_clock" },
    { by_agent(OPEN .. "\n* A", { old = OPEN .. "\n", new = "" }) })
  T.eq("running_clock", select(2, by_agent(OPEN .. "\n* A", { old = OPEN .. "\n", new = "* New\n" .. OPEN .. "\n" })))
  T.eq("running_clock", select(2, by_agent("* A\n" .. OPEN .. "\n* B\ntext", { old = "* A\n" .. OPEN .. "\n* B\n", new = "* B\n" .. OPEN .. "\n" })))
  T.eq({ "the change would start a clock in the text above the first heading, and only the user can start one", "protected" },
    { by_agent("x\n* A", { old = "x\n", new = OPEN .. "\n" }) })
  T.eq("string", type((run(given, { text = { hunks = { { old = ":LOGBOOK:\n" .. OPEN .. "\n", new = ":LOGBOOK:\n" } } } }))))
end)

T.test("raw text of an agent changes everything else around an open clock line", function()
  local given = "* A\n:LOGBOOK:\n" .. OPEN .. "\nCLOCK: [2026-01-04 Sun 09:00]--[2026-01-04 Sun 10:00] =>  1:00\n:END:\ntext\n* A\n" .. OPEN:gsub("09", "08") .. "\n* B\nlast"
  for index, case in ipairs({
    { "text", "other" }, { "* A\n:LOGBOOK:", "above\n* A\n:LOGBOOK:" }, { "* A\n:LOGBOOK:", "* TODO Renamed :tag:\n:LOGBOOK:" },
    { "text\n* A", "text\n* Renamed" }, { ":LOGBOOK:\n", ":LOGBOOK:\n- Note taken on [2026-01-05 Mon 09:10]\n" },
    { "last", "#+begin_example\n" .. OPEN .. "\n#+end_example" }, { "last", "#+begin_src org\n" .. OPEN .. "\n#+end_src" },
    { given, "* B\nlast\n" .. given:match("\n(%* A\n.*)\n%* B") .. "\n" .. given:match("^(.-)\n%* A") },
  }) do
    local new, reason = by_agent(given, { old = case[1], new = case[2] })
    local wanted = given:gsub(vim.pesc(case[1]), function() return case[2] end, 1)
    T.eq({ index, wanted }, { index, reason and { reason, new } or new })
  end
  local twins = "* A\n" .. OPEN .. "\n* A\n" .. OPEN:gsub("09", "08") .. "\ntext"
  local changed = twins:gsub("%* A", "* X", 1):gsub("text", "other")
  T.eq(changed, (by_agent(twins, { old = twins, new = changed })))
  local example = "* A\n#+begin_example\n" .. OPEN .. "\n#+end_example"
  T.eq("* A\n#+begin_example\n#+end_example", (by_agent(example, { old = OPEN .. "\n", new = "" })))
end)

T.test("a clock line does not go from one heading to another of the same title", function()
  local given = "* P\n** Meeting\n" .. OPEN .. "\n* Q\n** Meeting\ntext"
  T.eq({ "the user's clock runs in \"Meeting\", and only the user can stop it", "running_clock" },
    { by_agent(given, { old = given, new = "* P\n** Meeting\n* Q\n** Meeting\n" .. OPEN .. "\ntext" }) })
end)

T.test("an open clock line stays with the title and the place of its heading, also when the ID moves", function()
  local drawer, log = ":PROPERTIES:\n:ID: m1\n:END:\n", ":LOGBOOK:\n" .. OPEN .. "\n:END:\n"
  local refused = { "running_clock", "the user's clock runs in \"Mine\", and only the user can stop it" }
  local function edit(old, new)
    local text, reason = by_agent(old, { old = old, new = new })
    return reason and { reason, text } or text == new
  end
  local mine, other = "* Mine\n" .. drawer .. log, ":PROPERTIES:\n:ID: m2\n:END:\n"
  for index, case in ipairs({
    { mine .. "* Other\nx", "* Mine\n* Other\n" .. drawer .. log .. "x" }, { mine .. "* Other\nx", "* Other\n" .. drawer .. log .. "x" },
    { mine .. "* Other\nx", "* Mine\n* Other2\n" .. drawer .. log .. "x" }, { mine .. "* Other\nx", "* Mine2\n* Other2\n" .. drawer .. log .. "x" },
    { mine .. "* Other\nx", "* Mine2\n" .. log .. "* Other\n" .. drawer .. "x" }, { "* Mine\n" .. log .. "* Other\nx", "* Mine2\n* Other2\n" .. log .. "x" },
    { "* P\n** Mine\n" .. drawer .. log .. "* Q\n** Mine\nx", "* P\n** Mine\n* Q\n** Mine\n" .. drawer .. log .. "x" },
    { "* P\n** Mine\n" .. log .. "* Q\n** Mine\n* R", "* P\n** Mine\n* Q\n** Mine\n" .. log .. "* R" },
    { mine .. "* Mine\nx", "* Mine\n* Mine\n" .. drawer .. log .. "x" }, { mine .. "* Other\nx", "* Mine\n" .. log .. "* Other\n" .. drawer .. "x" },
    { "* Mine\n" .. other .. "a\n" .. mine .. "b", "* Mine\n" .. other .. log .. "a\nb" },
    { "* Mine\n" .. other .. "a\n" .. mine .. "b", "* Mine\n" .. other .. log .. "a\n** Mine\n" .. drawer .. "b" },
    { "* Mine\n" .. log .. "a\n* Mine\n" .. drawer .. "b", "* Mine\n" .. drawer .. log .. "a" }, { "* Mine\n" .. log .. "a", "* Mine\na\n** Mine\n" .. log .. "b" },
  }) do
    T.eq({ index, refused }, { index, edit(case[1], case[2]) })
  end
  for index, case in ipairs({
    { mine .. "* Other\nx", "* New\n" .. drawer .. log .. "* Other\nx" }, { mine .. "* Other\nx", "* New\n" .. drawer .. log .. "* Other2\nx" },
    { mine .. "* Other\nx", "* Other\nx\n* Mine\n" .. drawer .. log .. "y" }, { "* P\n** Mine\n" .. drawer .. log .. "* Q\nx", "* P\n* Q\nx\n** Mine\n" .. drawer .. log .. "y" },
    { "* P\n** Mine\n" .. log .. "* Q\nx", "* P2\n** Mine\n" .. log .. "* Q\nx" }, { mine .. "* Other\nx", "* First\n* New\n" .. drawer .. log .. "* Other\nx" },
    { "*" .. mine .. "b", "* Mine\n" .. other .. "*" .. mine .. "b" }, { mine .. "b", "* Mine\n" .. other .. "*" .. mine .. "b" },
  }) do
    T.eq({ index, true }, { index, edit(case[1], case[2]) })
  end
end)

T.test("the ID of a heading with an open clock line stays in the file", function()
  local drawer, log = ":PROPERTIES:\n:ID: m1\n:END:\n", ":LOGBOOK:\n" .. OPEN .. "\n:END:\n"
  local text = "* a\n" .. drawer .. log .. "x\n* a\ny"
  for index, new in ipairs({ "* a\n" .. log .. "y", "* a\n" .. log .. "x\n* a\ny", (text:gsub("m1", "m2")) }) do
    T.eq({ index, "the ID of \"a\" must stay while a clock runs there", "running_clock" }, { index, by_agent(text, { old = text, new = new }) })
  end
  for index, new in ipairs({ "* b\n" .. drawer .. log .. "x\n* a\ny", (text:gsub("\ny", "\nz")) }) do T.eq({ index, new }, { index, by_agent(text, { old = text, new = new }) }) end
end)

T.test("the operations of an agent keep an open clock line", function()
  local given = "* A\n  :LOGBOOK:\n  " .. OPEN .. "\n  :END:\n  text\n** B\n   " .. OPEN .. "\n   more\n* C"
  for index, list in ipairs({
    { { op = "set", at = at("A"), title = "New", state = "DONE", tags = { "x" } } },
    { { op = "note", at = at("A"), text = "seen" } }, { { op = "body", at = at("A"), lines = { "new" } } }, { { op = "body", at = at("A", "B"), lines = { "new" } } },
    { { op = "move", at = at("A"), to = at("C"), place = "last" } }, { { op = "shift", at = at("A", "B"), delta = -1 } },
    { { op = "insert", at = at("A"), place = "first", lines = { "* N" } } }, { { op = "delete", at = at("C") } },
  }) do
    local new, reason = by_agent(given, list)
    T.eq({ index, "nil", 2 }, { index, tostring(reason and new), select(2, new:gsub(vim.pesc(OPEN) .. "\n", "")) })
  end
  for _, op in ipairs({ "delete", "copy" }) do
    T.eq({ "the user's clock runs in \"A\", and only the user can stop it", "running_clock" },
      { by_agent(given, { { op = op, at = at("A"), to = op == "copy" and at("C") or nil, place = op == "copy" and "last" or nil } }) })
  end
end)

T.test("a state set to done with a repeater closes the clock", function()
  local text = GIVEN:gsub("%* A\n", "* TODO A\nSCHEDULED: <2026-01-05 Mon +1w>\n")
  local new = run(text, { { op = "set", at = { id = "a1" }, state = "DONE" } })
  T.eq({ true, true }, { new:find("=>  1:00", 1, true) ~= nil, new:find("* TODO A\nSCHEDULED: <2026-01-12 Mon +1w>", 1, true) ~= nil })
end)

T.test("a request closes one clock by its start with its own time, and starts another", function()
  local where, context = { id = "a1" }, { agent = true, bookkeeping = true, assigned = { a1 = { clock_start = START } } }
  local half = { year = 2026, month = 1, day = 5, hour = 9, minute = 30 }
  local close, begin = { op = "clock_out", at = where, start = START, time = half }, { op = "clock_in", at = where, beside = true }
  local new = run(GIVEN, { close, begin }, context)
  T.eq({ true, true }, { new:find("09:00]--[2026-01-05 Mon 09:30] =>  0:30", 1, true) ~= nil, new:find("CLOCK: [2026-01-05 Mon 10:00]\n", 1, true) ~= nil })
  for _, list in ipairs({ { close, close }, { begin, begin }, { close, { op = "clock_out", at = where } }, { { op = "clock_cancel", at = where }, begin } }) do
    T.eq(true, select(2, run(GIVEN, list, context)).message:find("change the clock of the same heading", 1, true) ~= nil)
  end
  local done = { op = "set", at = where, state = "DONE", keep_clocks = true }
  T.eq({ true, true }, { (run(GIVEN, { done }, context)):find("CLOCK: [2026-01-05 Mon 09:00]\n", 1, true) ~= nil,
    (run(GIVEN, { { op = "set", at = where, state = "DONE" } })):find("=>  1:00", 1, true) ~= nil })
  for _, each in ipairs({ { op = "clock_out", at = where, time = half }, begin, done }) do
    T.eq(true, select(2, run(GIVEN, { each }, { agent = true })).message:find("beside, time and keep_clocks are not for agents", 1, true) ~= nil)
  end
  T.eq(true, select(2, run(GIVEN, { { op = "clock_out", at = where, start = "9:00" } })).message:find("start is a time with year", 1, true) ~= nil)
end)

T.test("usage sets totals and only with bookkeeping", function()
  local wanted = { { op = "usage", at = { id = "a1" }, requests = 5, input = 1200, output = 9007199254740991 } }
  local context = { agent = true, bookkeeping = true, assigned = { a1 = { clock_start = START } } }
  local new = run(GIVEN, wanted, context)
  T.eq((GIVEN:gsub(":AGENT_REQUESTS: 3", ":AGENT_REQUESTS: 5\n:AGENT_INPUT_TOKENS: 1200\n:AGENT_OUTPUT_TOKENS: 9007199254740991")), new)
  T.eq(new, (run(new, wanted, context)))
  for _, value in ipairs({ -1, 1.5, "3", 2 ^ 53, 0 / 0, 1 / 0 }) do
    T.eq("invalid", (run(GIVEN, { { op = "usage", at = { id = "a1" }, requests = 1, input = value, output = 1 } }, context)))
  end
  T.eq("invalid", (run(GIVEN, { { op = "usage", at = { id = "a1" }, requests = 1, input = 1 } }, context)))
  T.eq("invalid", (run(GIVEN, wanted)))
  config.setup({ usage_properties = { "CALLS", "IN", "OUT", "MORE" } })
  new = run(GIVEN, { { op = "usage", at = at("B"), requests = 0, input = 2, output = 3 } }, context)
  config.setup()
  T.eq(true, new:find(":AGENT_LAST: Old 1234\n:CALLS: 0\n:IN: 2\n:OUT: 3\n:END:", 1, true) ~= nil)
end)

T.test("bookkeeping can write everything at the end of a run in one request", function()
  local context = { agent = true, bookkeeping = true, assigned = { a1 = { clock_start = START } } }
  local where = { id = "a1" }
  local new, results = run(GIVEN, {
    { op = "clock_out", at = where }, { op = "note", at = where, text = "stopped" }, { op = "usage", at = where, requests = 4, input = 5, output = 6 },
    { op = "set", at = where, state = "DONE", properties = { { name = "AGENT", value = false }, { name = "AGENT_LAST", value = "Fix 7k2m" } } },
  }, context)
  for _, piece in ipairs({ "* DONE A\n", "=>  1:00", "stopped", ":AGENT_REQUESTS: 4\n", ":AGENT_LAST: Fix 7k2m\n" }) do
    T.eq({ piece, true }, { piece, new:find(piece, 1, true) ~= nil })
  end
  T.eq({ "DONE", "DONE", "DONE", "DONE" }, vim.tbl_map(function(each) return each.state end, results))
  T.eq("protected", (run(GIVEN, { { op = "set", at = where, properties = { { name = "TOOLS", value = "exec" } } } }, context)))
end)

T.test("a copy and an agent's insert lose the mark of an assignment", function()
  local text = GIVEN:gsub("CLOCK: %[2026%-01%-05 Mon 09:00%]\n", "")
  local new = run(text, { { op = "copy", at = at("A"), to = at("B"), place = "after" } })
  new = run(new, { { op = "copy", at = at("B"), to = { id = "a1" }, place = "after" } })
  T.eq({ 1, 1, 1 }, { select(2, new:gsub(":AGENT:", "")), select(2, new:gsub(":AGENT_LAST:", "")), select(2, new:gsub("AGENT_REQUESTS", "")) })
  new = run("* A", { { op = "insert", at = at("A"), place = "last", lines = { "* N", ":PROPERTIES:", ":AGENT: x", ":AGENT_LAST+: y", ":K: 1", ":END:" } } }, { agent = true })
  T.eq("* A\n** N\n:PROPERTIES:\n:K: 1\n:END:", new)
end)

T.test("a result has the state of its heading", function()
  local _, results = run("* TODO A\n* B", { { op = "set", at = at("A"), title = "x" }, { op = "note", at = at("B"), text = "n" }, { op = "set", at = at("B"), state = "TODO" } })
  T.eq({ "TODO", "TODO", "TODO" }, vim.tbl_map(function(each) return each.state end, results))
  _, results = run("* A", { { op = "set", at = at("A"), title = "x" } })
  T.eq(nil, results[1].state)
end)

local FIXED = table.concat({ "* P", "** TODO A <2026-01-05 Mon 03:00 +1w>", "SCHEDULED: <2026-01-05 Mon 03:00 +1w>", ":PROPERTIES:",
  ":ID: a1", ":SEEN: <2026-01-05 Mon +1d>",
  ":END:", ":LOGBOOK:", "- Note taken on [2026-01-04 Sun 03:00] \\\\", "  old", ":END:", "text", "- [ ] box", "*** TODO B", "below",
    "** C", "side" }, "\n")

T.test("during an approved run an agent sets a heading without a repeater to DONE, also if an old CLOSED entry goes away", function()
  local once = "* TODO A\nSCHEDULED: <2026-01-05 Mon 03:00>\n:PROPERTIES:\n:ID: a1\n:END:\ntext"
  local again = "* TODO A\nCLOSED: [2026-01-01 Thu 03:00] SCHEDULED: <2026-01-05 Mon 03:00 +1w>\n:PROPERTIES:\n:ID: a1\n:END:\ntext"
  local assigned = { a1 = { is_fixed = true } }
  local done = by_agent(once, { { op = "set", at = { id = "a1" }, state = "DONE", note = "result" } }, assigned)
  T.eq({ true, true }, { done:find("CLOSED: [2026-01-05 Mon 10:00]", 1, true) ~= nil, done:find("  result", 1, true) ~= nil })
  done = by_agent(again, { { op = "set", at = { id = "a1" }, state = "DONE" } }, assigned)
  T.eq({ true, nil }, { done:find("SCHEDULED: <2026-01-12 Mon 03:00 +1w>", 1, true) ~= nil, done:find("CLOSED", 1, true) })
  for _, raw in ipairs({ { old = "* TODO A", new = "* DONE A" },
    { old = "SCHEDULED", new = "CLOSED: [2026-01-05 Mon 03:00] SCHEDULED" } }) do
    T.eq("protected", select(2, by_agent(once, raw, assigned)))
  end
end)

T.test("during an approved run an agent changes only state and notes of its heading", function()
  local assigned = { a1 = { is_fixed = true } }
  local a, b, c = { id = "a1" }, at("P", "A <2026-01-05 Mon 03:00 +1w>", "B"), at("P", "C")
  local words = 'an agent cannot change "A <2026-01-05 Mon 03:00 +1w>" or what is below it during this run. Only state and note of '
    .. 'org_update are allowed'
  for index, wanted in ipairs({
    { { op = "set", at = a, title = "New" } }, { { op = "set", at = a, tags = { "x" } } }, { { op = "set", at = a, priority = "A" } },
    { { op = "set", at = a, state = "DONE", properties = { { name = "X", value = "1" } } } },
    { { op = "set", at = a, planning = { deadline = { active = true, year = 2026, month = 2, day = 1 } } } },
    { { op = "body", at = a, lines = { "text", "- [ ] box" } } }, { { op = "box", at = a, line = 2, value = "on" } },
    { { op = "set", at = b, state = "DONE" } }, { { op = "set", at = b, title = "Other" } }, { { op = "body", at = b, lines = { "x" } } },
    { { op = "insert", at = a, place = "last", lines = { "*** New" } } }, { { op = "delete", at = b } }, { { op = "delete", at = a } },
    { { op = "move", at = c, to = b, place = "last" } }, { { op = "shift", at = a, delta = -1, whole = true } }, { { op = "delete",
      at = at("P") } },
    { old = "text", new = "other" }, { old = "  old", new = "  forged" }, { old = "below", new = "" }, { old = "SCHEDULED: <",
      new = "DEADLINE: <2026-01-06 Tue> SCHEDULED: <" },
    { old = ":ID: a1", new = ":ID: a1\n:LAST_REPEAT: [2026-01-04 Sun 03:00]" },
  }) do
    local problem, reason = by_agent(FIXED, wanted, assigned)
    local is_deleted = wanted[1] and wanted[1].op == "delete" and wanted[1].at ~= b
    T.eq({ index, "protected", is_deleted or words }, { index, reason, is_deleted or problem })
  end
  for index, wanted in ipairs({
    { { op = "set", at = a, state = "DONE", note = "result" } }, { { op = "note", at = a, text = "result" } }, { { op = "note", at = b,
      text = "result" } },
    { { op = "set", at = c, title = "Other" } }, { { op = "insert", at = at("P"), place = "last", lines = { "** New" } } },
      { old = "side", new = "other" },
  }) do
    local new, reason = by_agent(FIXED, wanted, assigned)
    T.eq({ index, true }, { index, reason == nil and new ~= FIXED })
  end
  local done = by_agent(FIXED, { { op = "set", at = a, state = "DONE", note = "result" } }, assigned)
  T.eq({ true, true }, { done:find("** TODO A <2026-01-12 Mon 03:00 +1w>\nSCHEDULED: <2026-01-12 Mon 03:00 +1w>", 1, true) ~= nil,
    done:find("  result", 1, true) ~= nil })
  T.eq(nil, select(2, by_agent(FIXED, { { op = "set", at = a, title = "New" } }, { a1 = {} })))
  T.eq(true, (run(FIXED, { { op = "set", at = a, title = "New" } }, { assigned = assigned })) ~= "protected")
  T.eq(true, (run(FIXED, { { op = "set", at = a, properties = { { name = "AGENT", value = "x" } } } }, { agent = true,
    bookkeeping = true, assigned = assigned })) ~= "protected")
end)
