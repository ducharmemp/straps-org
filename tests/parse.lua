local T = ...
local config, parse = require("straps-org.config"), require("straps-org.parse")

local function outline(text)
  local lines = vim.split(text, "\n", { plain = true })
  return parse.outline(lines, config.for_lines(lines))
end
local function kinds(nodes) return vim.tbl_map(function(node) return ("%s %d-%d"):format(node.type, node.row, node.end_row) end, nodes) end

T.test("a caption with a space in its brackets is a keyword of the next element", function()
  local e = parse.section(outline("text\n#+caption[a b]: c\n| a |")).elements
  T.eq({ "paragraph", 1, "table", 1 }, { e[1].type, e[1].end_row, e[2].type, e[2].affiliated_row })
  e = parse.section(outline("#+begin_quote\nx\n#+caption[a b]: c\n#+end_quote")).elements
  T.eq({ "keyword", "caption" }, { e[1].children[2].type, e[1].children[2].name })
  e = parse.section(outline("x\n#+caption[a b]: c")).elements
  T.eq({ "paragraph", "paragraph", 2 }, { e[1].type, e[2].type, #e })
  T.eq(1, #parse.section(outline("x\n#+name[a b]: c")).elements)
end)

T.test("levels, parents and exclusive ends", function()
  local o = outline("top\n* A\na\n*** B\n** C\nc\n* D")
  T.eq({ { 1, 1, 3, 6 }, { 3, 3, 4, 4 }, { 2, 4, 6, 6 }, { 1, 6, 7, 7 } },
    vim.tbl_map(function(h) return { h.level, h.row, h.section_end, h.subtree_end } end, o.headings))
  T.eq({ o.headings[2], o.headings[3] }, o.headings[1].children)
  T.eq(o.headings[1], o.headings[3].parent)
  T.eq(1, o.preamble.section_end)
  T.eq(nil, parse.at(o, 0))
  T.eq({ "A", "A", "B", "C", "C", "D" }, vim.tbl_map(function(row) return parse.at(o, row).title end, { 1, 2, 3, 4, 5, 6 }))
end)

T.test("heading fields", function()
  local h = outline("* TODO [#A] COMMENT Fix it  :a:b_c:").headings[1]
  T.eq({ "TODO", false, "A", true, "Fix it", { "a", "b_c" } }, { h.state, h.done, h.priority, h.commented, h.title, h.tags })
  h = outline("* TODOS [#A2] x :no tag:").headings[1]
  T.eq({ title = "TODOS [#A2] x :no tag:", tags = {} }, { state = h.state, priority = h.priority, title = h.title, tags = h.tags })
end)

T.test("priority values", function()
  local o = outline("* [#A2] x\n* [#a] x\n* [#64] x\n* [#65] x\n* [#7] x")
  T.eq({ "[#A2] x", "a", "64", "[#65] x", "7" }, vim.tbl_map(function(h) return h.priority or h.title end, o.headings))
end)

T.test("a priority inside a title stays in the title, unlike Emacs", function()
  local h = outline("* Compare [#A] with it").headings[1]
  T.eq({ title = "Compare [#A] with it" }, { priority = h.priority, title = h.title })
end)

T.test("body starts after planning and properties", function()
  local o = outline("* A\nSCHEDULED: <2026-01-05 Mon>\n:PROPERTIES:\n:ID: x\n:END:\nbody\n* B\n\n:PROPERTIES:\n:ID: y\n:END:")
  T.eq({ 5, 7 }, { o.headings[1].body_row, o.headings[2].body_row })
  local section = parse.section(o, o.headings[1])
  T.eq({ 5, "x", 2, 5 }, { section.planning.scheduled.day, parse.property(section, "id"), section.properties_row, section.properties_end })
  T.eq({ "drawer 8-11" }, kinds(parse.section(o, o.headings[2]).elements))
end)

T.test("appended properties join, and names ignore case", function()
  local o = outline("* A\n:PROPERTIES:\n:Args: a\n:args+: b\n:ARGS+: c\n:END:")
  T.eq("a b c", parse.property(parse.section(o, o.headings[1]), "ARGS"))
end)

T.test("file properties after comments", function()
  T.eq("f", parse.property(parse.section(outline("# c\n\n:PROPERTIES:\n:ID: f\n:END:\ntext")), "ID"))
  T.eq(nil, parse.property(parse.section(outline("text\n:PROPERTIES:\n:ID: f\n:END:")), "ID"))
end)

T.test("a heading ends a block", function()
  local o = outline("#+begin_example\n* A\n#+end_example")
  T.eq({ "paragraph 0-1" }, kinds(parse.section(o).elements))
  T.eq({ "paragraph 2-3" }, kinds(parse.section(o, o.headings[1]).elements))
end)

T.test("nested lists, boxes, counters and tags", function()
  local top = parse.section(outline("- [X] a\n  more\n  1. [@4] [-] b\n- t :: c\n\nend")).elements
  T.eq({ "list 0-4", "paragraph 5-6" }, kinds(top))
  local first, second = unpack(top[1].children)
  T.eq({ "on", "paragraph 0-2", "list 2-3" }, { first.checkbox, unpack(kinds(first.children)) })
  local inner = first.children[2].children[1]
  T.eq({ 4, "partial", "t", 7 }, { inner.counter, inner.checkbox, second.tag, second.content })
end)

T.test("affiliated keywords belong to the next element", function()
  local e = parse.section(outline("#+name: n\n#+caption: c\n| a |\n#+TBLFM: $1=2\n#+name: alone")).elements
  T.eq({ "table 2-4", "keyword 4-5" }, kinds(e))
  T.eq(0, e[1].affiliated_row)
end)

T.test("source lines are not parsed as Org", function()
  local e = parse.section(outline("#+begin_src sh\n- x\n| y\n#+END_SRC\n:NOTES:\n- z\n:END:")).elements
  T.eq({ "src 0-4", "drawer 4-7" }, kinds(e))
  T.eq(nil, e[1].children)
  T.eq({ "list 5-6" }, kinds(e[2].children))
end)

T.test("columns point at each part of a heading", function()
  local line = "**  TODO  [#B] COMMENT  Fix  it \t :a:b: "
  local h = outline(line).headings[1]
  local parts = {}
  for name, span in pairs(h.columns) do parts[name] = line:sub(span[1] + 1, span[2]) end
  T.eq({ state = "TODO", priority = "[#B]", comment = "COMMENT", title = "Fix  it", tags = ":a:b:" }, parts)
  T.eq({ { 7, 7 }, "" }, { outline("* TODO ").headings[1].columns.title, outline("* TODO ").headings[1].title })
  T.eq({ "", { "t" } }, { outline("* :t:").headings[1].title, outline("* :t:").headings[1].tags })
end)

T.test("property values, their columns and whether a base exists", function()
  local function read(...)
    local o = outline("* A\n:PROPERTIES:\n" .. table.concat({ ... }, "\n") .. "\n:END:")
    return parse.section(o, o.headings[1])
  end
  T.eq({ "1", false }, { parse.property(read(":a+: 1"), "a") })
  T.eq({ "2 1", true }, { parse.property(read(":a+: 1", ":a: 2"), "a") })
  T.eq({ "2", true }, { parse.property(read(":a: 1", ":a: 2"), "a") })
  T.eq({ nil, false }, { parse.property(read(":b: 1"), "a") })
  local value = read("  :a:   one two  ").properties[1]
  T.eq({ "one two", 2, 8, 15 }, { value.value, value.row, value.first, value.last })
end)

T.test("planning lines", function()
  local function read(line)
    local o = outline("* A\n" .. line .. "\n:PROPERTIES:\n:ID: x\n:END:")
    local section = parse.section(o, o.headings[1])
    return section.planning, parse.property(section, "ID"), section.planning_row
  end
  local planning, id, row = read("DEADLINE: <2026-01-06 Tue> CLOSED: [2026-01-07 Wed 10:00]SCHEDULED: <2026-01-05 Mon>")
  T.eq({ 5, 6, 7, "x", 1 }, { planning.scheduled.day, planning.deadline.day, planning.closed.day, id, row })
  planning, id = read("CLOSED: [2026-01-07 Wed]")
  T.eq({ 7, "x" }, { planning.closed.day, id })
  planning, id = read("scheduled: <2026-01-05 Mon>")
  T.eq({ {}, "x" }, { planning, id })
  T.eq({}, (read("SCHEDULED: soon <2026-01-05 Mon>")))
end)

T.test("clock lines", function()
  T.eq({ "clock 0-1", "clock 1-2", "clock 2-3", "clock 3-4", "paragraph 4-5" }, kinds(parse.section(outline(table.concat({
    "CLOCK: [2026-01-05 Mon 10:00]", "CLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00]", "CLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00] =>  1:00",
    "  CLOCK: =>  1:00", "CLOCK: later",
  }, "\n"))).elements))
end)

T.test("two blank lines end a list and a footnote, and ends leave out blank lines", function()
  T.eq({ "list 0-1", "paragraph 3-4" }, kinds(parse.section(outline("- a\n\n\n  b")).elements))
  T.eq({ "footnote 0-3", "paragraph 5-6" }, kinds(parse.section(outline("[fn:1] a\n\nb\n\n\nc\n")).elements))
end)

T.test("tabs indent to the next multiple of eight, and lists know their kind", function()
  local top = parse.section(outline("- a\n        - b\n\t- c\n- [ ] d")).elements[1]
  T.eq({ 2, "off", false }, { #top.children, top.children[2].checkbox, top.ordered })
  T.eq({ "paragraph 0-1", "list 1-3" }, kinds(top.children[1].children))
  T.eq(2, #top.children[1].children[2].children)
  T.eq({ true, 3 }, { parse.section(outline("1. a")).elements[1].ordered, parse.section(outline("- [@c] a")).elements[1].children[1].counter })
end)

T.test("an item ends before the blank line that follows it", function()
  T.eq({ "item 0-1", "item 2-3" }, kinds(parse.section(outline("- a\n\n- b")).elements[1].children))
end)

T.test("tags need a space before them", function() T.eq({ ":x:", {} }, { outline("* TODO [#A]:x:").headings[1].title, outline("* TODO [#A]:x:").headings[1].tags }) end)

T.test("every planning keyword on the line is listed with its columns", function()
  local line = "  SCHEDULED: <2026-01-05 Mon> SCHEDULED: soon  CLOSED: <%%(diary-float t 4 2)> "
  local o = outline("* A\n" .. line)
  local section = parse.section(o, o.headings[1])
  T.eq(5, section.planning.scheduled.day)
  T.eq({
    { "scheduled", "SCHEDULED:", "<2026-01-05 Mon>", true }, { "scheduled", "SCHEDULED:", "soon", false },
    { "closed", "CLOSED:", "<%%(diary-float t 4 2)>", false },
  }, vim.tbl_map(function(entry)
    return { entry.name, line:sub(entry.first + 1, entry.last), line:sub(entry.value_first + 1, entry.value_last), entry.date ~= nil }
  end, section.planning_entries))
end)

T.test("columns of the parts of an item, and counters that are only text", function()
  local function item(line) return parse.section(outline(line)).elements[1].children[1] end
  local line = "\t10)  [@start:4]  [X]  a b  ::  text"
  local parts = {}
  for name, span in pairs(item(line).columns) do parts[name] = line:sub(span[1] + 1, span[2]) end
  T.eq({ bullet = "10)", counter = "[@start:4]", checkbox = "[X]" }, parts)
  line = "  - [ ]  a b  ::  text"
  local tagged = item(line)
  T.eq({ "-", "[ ]", "a b", "text" }, {
    line:sub(tagged.columns.bullet[1] + 1, tagged.columns.bullet[2]), line:sub(tagged.columns.checkbox[1] + 1, tagged.columns.checkbox[2]),
    line:sub(tagged.columns.tag[1] + 1, tagged.columns.tag[2]), line:sub(tagged.content + 1),
  })
  for _, text in ipairs({ "[@abc]", "[@12a]", "[@star2]", "[@]" }) do
    T.eq({ counter = nil, content = 2 }, { counter = item("- " .. text .. " x").counter, content = item("- " .. text .. " x").content })
  end
  T.eq({ 4, 3 }, { item("- [@start:4] x").counter, item("- [@start:C] x").counter })
end)

T.test("names of blocks, drawers and footnotes, and heading numbers", function()
  local o = outline("#+BEGIN_Note\n#+end_note\n:Log-1:\n:END:\n[fn:a_b] x\n\n\n#+begin: clocktable :x 1\n#+end:\n* A\n** B")
  T.eq({ "note", "Log-1", "a_b", "clocktable" }, vim.tbl_map(function(e) return e.name end, parse.section(o).elements))
  T.eq({ 1, 2 }, { o.headings[1].index, o.headings[2].index })
end)

T.test("nesting beyond the limit becomes text", function()
  local lines = {}
  for i = 1, 3000 do lines[i] = (" "):rep(i) .. "- x" end
  local node, depth = { children = parse.section(outline(table.concat(lines, "\n"))).elements }, 0
  while node.children and #node.children > 0 do node, depth = node.children[#node.children], depth + 1 end
  T.eq({ "paragraph", true, true }, { node.type, node.too_deep, depth < 1000 })
end)

T.test("a planning keyword inside a date is part of the date", function()
  local o = outline("* A\nSCHEDULED: <2026-01-05 DEADLINE: x> y CLOSED: [2026-01-06]")
  local entries = parse.section(o, o.headings[1]).planning_entries
  T.eq({ { "scheduled", 11, 37 }, { "closed", 46, 58 } }, vim.tbl_map(function(entry) return { entry.name, entry.value_first, entry.value_last } end, entries))
end)

T.test("capital letters in LaTeX environments and counters", function()
  T.eq({ { "paragraph", 0, 1 }, { "latex", 1, 4 } }, vim.tbl_map(function(e) return { e.type, e.row, e.end_row } end, parse.section(outline("p\n\\BEGIN{a}\nx\n\\end{a}")).elements))
  local function item(line) return parse.section(outline(line)).elements[1].children[1] end
  T.eq({ 3, "on", 3 }, { item("- [@START:3] [X] x").counter, item("- [@START:3] [X] x").checkbox, item("- [@Start:c] x").counter })
end)
