local T = ...
local config, parse, structure = require("straps-org.config"), require("straps-org.parse"), require("straps-org.structure")

local function open(text)
  local lines = vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  local o = parse.outline(lines, settings)
  return o, settings, o.headings
end
local function result(new, report)
  if not new then return report.reason .. ": " .. report.message end
  return table.concat(new, "\n"), report
end
local function body(text, new, number)
  local o, settings, h = open(text)
  return result(structure.set_body(o, settings, number ~= 0 and h[number or 1] or nil, vim.split(new, "\n", { plain = true })))
end

T.test("a body is replaced between its drawer and the blank lines before the next heading", function()
  T.eq("* a\nSCHEDULED: <2026-01-05 Mon>\n:PROPERTIES:\n:A: 1\n:END:\nnew\n\n** b", (body("* a\nSCHEDULED: <2026-01-05 Mon>\n:PROPERTIES:\n:A: 1\n:END:\nold\nold\n\n** b", "new\n\n")))
  T.eq("* a\nnew\n\n* b", (body("* a\n\n* b", "new")))
  T.eq("* a\n* b", (body("* a\nold\n* b", "")))
  T.eq("new\n* b", (body("old\n* b", "new", 0)))
end)

T.test("clock lines are carried over and incoming ones are dropped", function()
  local clock = "CLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00] =>  1:00"
  local text = "* a\nold\n:LOGBOOK:\n" .. clock .. "\n:END:\nend"
  T.eq({ "old", "end" }, structure.body(open(text), select(3, open(text))[1]))
  T.eq("* a\n:LOGBOOK:\n" .. clock .. "\n:END:\nnew", (body(text, "new")))
  local new, report = body(text, "CLOCK: [2026-02-01 Sun 10:00]\nnew")
  T.eq({ "* a\n:LOGBOOK:\n" .. clock .. "\n:END:\nnew", 1, 1 }, { new, report.dropped, report.carried })
  T.eq("* a\nnew\n:logbook:\n" .. clock .. "\n- note\n:END:", (body(text, "new\n:logbook:\n- note\n:END:")))
  T.eq({ ":LOGBOOK:", "#+name: n", ":END:" }, structure.body(open("* a\n:LOGBOOK:\n#+name: n\n" .. clock .. "\n:END:"), select(3, open("* a\n:LOGBOOK:\n#+name: n\n" .. clock .. "\n:END:"))[1]))
  T.eq("* a\nx\n:LOGBOOK:\n" .. clock .. "\n- note\n:END:", (body(text, clock .. "\nx\n:LOGBOOK:\n- note\n:END:")))
  T.eq("* a\n:LOGBOOK:\n" .. clock .. "\n:END:", (body("* a\n" .. clock .. "\nold", "")))
  T.eq("* a\n:LOGBOOK:\n" .. clock .. "\n:END:\n#+begin_example\n" .. clock .. "\n#+end_example", (body(text, "#+begin_example\n" .. clock .. "\n#+end_example")))
end)

T.test("special lines inside literal blocks get a comma", function()
  local new, report = body("* a", "#+begin_src org\n* x\n,* y\n  #+z\n#+end_src\n#+begin_quote\n#+caption: c\n#+end_quote")
  T.eq({ "* a\n#+begin_src org\n,* x\n,* y\n  ,#+z\n#+end_src\n#+begin_quote\n#+caption: c\n#+end_quote", 2 }, { new, report.escaped })
end)

T.test("a body that would change the heading is refused", function()
  T.eq("invalid: the text has a heading line; insert it as a heading, or indent the line", (body("* a", "x\n* b")))
  T.eq("invalid: the text has a heading line; insert it as a heading, or indent the line", (body("* a", "#+begin_quote\n* b\n#+end_quote")))
  T.eq("invalid: the text would become the heading's planning line", (body("* a", "SCHEDULED: <2026-01-05 Mon>")))
  T.eq("invalid: the text would become a property drawer", (body("* a", ":PROPERTIES:\n:A: 1\n:END:")))
  T.eq("* a\nDEADLINE: <2026-01-05 Mon>\nSCHEDULED: <2026-01-05 Mon>", (body("* a\nDEADLINE: <2026-01-05 Mon>", "SCHEDULED: <2026-01-05 Mon>")))
  T.eq("invalid: each line is text without a line break or a NUL byte", (function() local o, s, h = open("* a") return (result(structure.set_body(o, s, h[1], { "a\nb" }))) end)())
end)

local FILE = "top\n* a\nA\n** a1\n** a2\nA2\n* b\nB\n* c"
local function act(name, number, ...)
  local o, settings, h = open(FILE)
  local args = { ... }
  if type(args[1]) == "number" and (name == "move" or name == "copy") then args[1] = h[args[1]] or false end
  if args[1] == false then return result(structure[name](o, settings, h[number], nil, unpack(args, 2))) end
  return result(structure[name](o, settings, h[number], unpack(args)))
end

T.test("subtrees are inserted at the level of their place", function()
  T.eq("top\n* a\nA\n** a1\n** a2\nA2\n*** n\n**** m\n* b\nB\n* c", (act("insert", 3, "last", { "* n", "** m" })))
  T.eq("top\n* a\nA\n** n\nN\n** a1\n** a2\nA2\n* b\nB\n* c", (act("insert", 1, "first", { "*** n", "N" })))
  T.eq("top\n* a\nA\n** a1\n** a2\nA2\n* n\n* b\nB\n* c", (act("insert", 4, "before", { "** n" })))
  T.eq("top\n* a\nA\n** a1\n** a2\nA2\n* n\n* b\nB\n* c", (act("insert", 1, "after", { "** n" })))
  T.eq("top\n* n\n* a\nA\n** a1\n** a2\nA2\n* b\nB\n* c", (act("insert", 9, "first", { "** n" })))
  T.eq(FILE .. "\n* n", (act("insert", 9, "last", { "** n" })))
  T.eq("invalid: the text must start with a heading", (act("insert", 1, "after", { "n" })))
  T.eq("invalid: a later heading is above the first one", (act("insert", 3, "after", { "** n", "* m" })))
  T.eq("invalid: a heading cannot go above the top level", (act("insert", 1, "after", { "*** n", "* m" })))
  T.eq("invalid: this place needs a heading", (act("insert", 9, "after", { "* n" })))
  T.eq("invalid: the place is before, after, first or last", (act("insert", 1, "beside", { "* n" })))
end)

T.test("an inserted heading keeps Org text inside its code blocks", function()
  local new, report = act("insert", 5, "last", { "* n", "#+begin_src org", "* x", "#+begin_src lua", "#+end_src", "#+title: q", "#+end_src", "* m", "#+begin_example" })
  T.eq({ FILE .. "\n** n\n#+begin_src org\n,* x\n,#+begin_src lua\n,#+end_src\n,#+title: q\n#+end_src\n** m\n#+begin_example", 4 }, { new, report.escaped })
  T.eq(FILE .. "\n** n\n#+begin_src x\n** m\n#+begin_src y\n#+end_src", (act("insert", 5, "last", { "* n", "#+begin_src x", "* m", "#+begin_src y", "#+end_src" })))
end)

T.test("only a complete end line closes a block", function()
  T.eq("* a\n#+begin_src x\n,* y\n,#+end_src z\n#+end_src", (body("* a", "#+begin_src x\n* y\n#+end_src z\n#+end_src")))
end)

T.test("the first place does not take existing headings as children", function()
  local function first(text, name, number, target)
    local o, settings, h = open(text)
    if name == "insert" then return (result(structure.insert(o, settings, h[target], "first", { "* n" }))) end
    return (result(structure[name](o, settings, h[number], h[target], "first")))
  end
  T.eq("* a\n*** n\n*** c\n* b", first("* a\n*** c\n* b", "insert", nil, 1))
  T.eq("* a\n*** b\n*** c", first("* a\n*** c\n* b", "move", 3, 1))
  T.eq("** n\n** c\n* b", first("** c\n* b", "insert"))
  T.eq("* a\n** c\n* b", first("* a\n*** c\n* b", "move", 2, 1))
  T.eq("* c\n* b", first("** c\n* b", "move", 1))
end)

T.test("changes that alter the states of other headings are refused", function()
  local function try(text, run)
    local o, settings, h = open(text)
    return result(run(o, settings, h))
  end
  local text = "* TODO a\n* DONE b"
  T.eq("invalid: the change would alter the states of other headings", (try(text, function(o, s, h) return structure.insert(o, s, h[1], "after", { "* n", "#+TODO: OPEN | SHUT" }) end)))
  T.eq("invalid: the text would change the states of other headings", (try(text, function(o, s, h) return structure.set_body(o, s, h[2], { "#+TODO: OPEN | SHUT" }) end)))
  T.eq("invalid: the change would alter the states of other headings", (try("* WAIT a\n* c\n#+TODO: TODO WAIT | DONE", function(o, s, h) return structure.delete(o, s, h[2]) end)))
  T.eq("invalid: the change would alter the states of other headings", (try(text, function(o, s, h) return structure.insert(o, s, h[1], "after", { "* n", "#+TODO: DONE | TODO" }) end)))
  T.eq("* TODO a\n* DONE b\n* n\n#+TODO: TODO | DONE", (try(text, function(o, s, h) return structure.insert(o, s, h[2], "after", { "* n", "#+TODO: TODO | DONE" }) end)))
  local new, report = try(text, function(o, s) return structure.set_body(o, s, nil, { "#+TODO: OPEN | TODO" }) end)
  T.eq({ "#+TODO: OPEN | TODO\n" .. text, { 1, 2 } }, { new, report.affected })
end)

T.test("operations on headings refuse the top of the file", function()
  local o, settings = open(FILE)
  for _, name in ipairs({ "delete", "copy", "move", "shift" }) do T.eq({ name, "invalid: this change needs a heading" }, { name, (result(structure[name](o, settings, nil, 1, true))) }) end
end)

T.test("clock lines at the top of a file stay below its first comments", function()
  T.eq("# c\n:LOGBOOK:\nCLOCK: [2026-01-05 Mon 10:00]\n:END:\nx", (body("# c\nCLOCK: [2026-01-05 Mon 10:00]", "# c\nx", 0)))
end)

T.test("subtrees are deleted, copied and moved", function()
  T.eq("top\n* b\nB\n* c", (act("delete", 1)))
  T.eq("top\n* a\nA\n** a1\n** a2\nA2\n* b\nB\n** a2\nA2\n* c", (act("copy", 3, 4, "last")))
  local new, report = act("move", 1, 4, "last")
  T.eq({ "top\n* b\nB\n** a\nA\n*** a1\n*** a2\nA2\n* c", 3 }, { new, report.row })
  new, report = act("move", 4, 1, "before")
  T.eq({ "top\n* b\nB\n* a\nA\n** a1\n** a2\nA2\n* c", 1 }, { new, report.row })
  new, report = act("move", 2, 3, "after")
  T.eq({ "top\n* a\nA\n** a2\nA2\n** a1\n* b\nB\n* c", 5 }, { new, report.row })
  T.eq({ FILE, FILE }, { (act("move", 2, 3, "before")), (act("move", 3, 1, "last")) })
  T.eq("top\n* a\nA\n** a1\n* a2\nA2\n* b\nB\n* c", (act("move", 3, 1, "after")))
  T.eq("top\n* a\nA\n** a1\n* b\nB\n* c\n* a2\nA2", (act("move", 3, false, "last")))
  T.eq({ "overlap: a heading cannot move into itself", "overlap: a heading cannot move into itself" }, { (act("move", 1, 2, "after")), (act("move", 1, 1, "last")) })
end)

T.test("levels change for one heading or a subtree", function()
  T.eq("top\n** a\nA\n*** a1\n*** a2\nA2\n* b\nB\n* c", (act("shift", 1, 1, true)))
  T.eq("top\n** a\nA\n** a1\n** a2\nA2\n* b\nB\n* c", (act("shift", 1, 1, false)))
  T.eq("invalid: a heading cannot go above the top level", (act("shift", 1, -1, true)))
  T.eq("invalid: the level changes by a whole number", (act("shift", 1, 0.5, true)))
end)

T.test("a heading that is not in the text is refused", function()
  local o, settings, h = open(FILE)
  local _, _, other = open(FILE)
  local foreign = "invalid: the heading does not belong to this text"
  for _, wrong in ipairs({ 1, "x", {}, other[1] }) do
    T.eq(foreign, (result(structure.delete(o, settings, wrong))))
    T.eq(foreign, (result(structure.set_body(o, settings, wrong, {}))))
    T.eq(foreign, (result(structure.move(o, settings, h[1], wrong, "after"))))
    T.eq(foreign, (result(structure.shift(o, settings, wrong, 1))))
  end
  T.eq("invalid: a heading cannot go below level 1000", (result(structure.shift(o, settings, h[1], 5e8))))
end)

T.test("a block that opens twice and closes once ends at the closing line", function()
  T.eq("* a\n#+begin_example\n,#+begin_src x\n,#+begin_example\n,#+end_src\n,#+name: n\n#+end_example",
    (body("* a", "#+begin_example\n#+begin_src x\n#+begin_example\n#+end_src\n#+name: n\n#+end_example")))
end)

T.test("only the names of literal blocks add commas", function()
  T.eq("* a\n#+begin_src-x\n#+title: t\n#+end_src", (body("* a", "#+begin_src-x\n#+title: t\n#+end_src")))
  T.eq("* a\n#+begin_src-x\n#+title: t\n#+end_src-x", (body("* a", "#+begin_src-x\n#+title: t\n#+end_src-x")))
end)

T.test("escaping goes on until no line changes", function()
  T.eq("* a\n#+begin_src x\n,#+begin_src y\n,** s\n#+end_src", (body("* a", "#+begin_src x\n#+begin_src y\n** s\n#+end_src")))
end)

T.test("headings and directives are escaped in every literal block", function()
  for _, name in ipairs({ "src", "example", "export", "comment" }) do
    T.eq(("* a\n#+begin_%s\n,* b\n,#+title: t\n#+end_%s"):format(name, name), (body("* a", ("#+begin_%s\n* b\n#+title: t\n#+end_%s"):format(name, name))))
  end
end)

T.test("whole is true or false", function()
  local o, settings, h = open(FILE)
  T.eq("invalid: whole is true or false", (result(structure.shift(o, settings, h[1], 1, "no"))))
end)

T.test("a new text keeps the name of a drawer that holds only clocks", function()
  local clock = "CLOCK: [2026-01-05 Mon 10:00]"
  T.eq("* a\n:CLOCKING:\n" .. clock .. "\n:END:\nnew", (body("* a\n:CLOCKING:\n" .. clock .. "\n:END:\nold", "new")))
end)
