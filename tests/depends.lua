local T = ...
local config, parse, address = require("straps-org.config"), require("straps-org.parse"), require("straps-org.address")
local depends = require("straps-org.depends")

local function open(text)
  local lines = vim.split(text, "\n", { plain = true })
  return parse.outline(lines, config.for_lines(lines))
end

local function heading(stars, state, title, given, id)
  local out = { ("%s %s%s"):format(stars, state and state .. " " or "", title) }
  if given or id then
    out[2] = ":PROPERTIES:"
    if id then out[#out + 1] = ":ID: " .. id end
    for _, line in ipairs(type(given) == "table" and given or given and { ":DEPENDS: " .. given } or {}) do out[#out + 1] = line end
    out[#out + 1] = ":END:"
  end
  return table.concat(out, "\n")
end

local function text(...) return table.concat({ ... }, "\n") end
local function titles(list) return vim.tbl_map(address.title, list) end
local function at(outline, title) return vim.iter(outline.headings):find(function(each) return address.title(each) == title end) end
local function names(outline, title) return titles(depends.link(outline, at(outline, title)).names) end
local function problems(outline, finished)
  return vim.tbl_map(function(each) return ("%d %s"):format(each.line, each.text) end, depends.problems(outline, finished and function(_, word) return finished[word] end))
end

T.test("previous is the nearest earlier heading with a state, on the same level below the same parent", function()
  local o = open(text(heading("*", "TODO", "a"), heading("**", "TODO", "a1"), heading("*", nil, "text"), heading("*", "TODO", "b", "previous"),
    heading("**", "TODO", "b1", "previous"), heading("***", "TODO", "deep"), heading("**", "TODO", "b2", "previous")))
  T.eq({ { "a" }, {}, { "b1" } }, { names(o, "b"), names(o, "b1"), names(o, "b2") })
  T.eq({ "10 previous, but no heading with a state comes before it on the same level below the same parent" }, problems(o))
end)

T.test("an earlier heading on a deeper level is not the previous one", function()
  local o = open(text(heading("*", "TODO", "top"), heading("**", "TODO", "a"), heading("***", "TODO", "a1"), heading("*", "TODO", "other"),
    heading("***", "TODO", "deep"), heading("**", "TODO", "b", "previous")))
  T.eq({ "8 previous, but no heading with a state comes before it on the same level below the same parent" }, problems(o))
end)

T.test("an ID names the heading of this file, words are parted by spaces or commas, and DEPENDS+ adds", function()
  local o = open(text(heading("*", "TODO", "a", nil, "x1"), heading("*", "TODO", "b", nil, "x2"),
    heading("*", "TODO", "c", { ":DEPENDS: x1,x1 , user", ":DEPENDS+: x2 previous" })))
  T.eq({ "a", "b" }, names(o, "c"))
  T.eq({ true, {} }, { depends.link(o, at(o, "c")).user, problems(o) })
end)

T.test("previous and user win over an ID with that text", function()
  local o = open(text(heading("*", "TODO", "a", nil, "previous"), heading("*", "TODO", "b", nil, "user"), heading("*", "TODO", "c", "previous user")))
  T.eq({ { "b" }, true, {} }, { names(o, "c"), depends.link(o, at(o, "c")).user, problems(o) })
end)

T.test("the headings below do not inherit it", function()
  local o = open(text(heading("*", "TODO", "a"), heading("*", "TODO", "b", "previous"), heading("**", "TODO", "b1")))
  T.eq(nil, depends.link(o, at(o, "b1")))
  T.eq({ "a", "b" }, titles(depends.set(o, at(o, "b"))))
end)

T.test("wrong words are named with their lines, but not at a heading that is done", function()
  local o = open(text(":PROPERTIES:", ":ID: top", ":END:", heading("*", "TODO", "a", "nobody", "x1"), heading("*", "TODO", "b", "twice"),
    heading("*", "TODO", "c", nil, "twice"), heading("*", "TODO", "d", nil, "twice"), heading("*", "DONE", "e", "nobody"),
    heading("*", nil, "f", "top gone")))
  T.eq({ '7 no heading in this file has the ID "nobody"', '17 its ID is also at line 13. Delete it at one of them',
    '27 "top" is the ID of the file, and not of a heading', '27 no heading in this file has the ID "gone"' }, problems(o))
  T.eq({ '17 its ID is also at line 13. Delete it at one of them', '27 "top" is the ID of the file, and not of a heading',
    '27 no heading in this file has the ID "gone"' }, problems(o, { nobody = true }))
  local first = open(heading("*", "TODO", "a", "previous"))
  T.eq({ 1, 0 }, { #problems(first), #problems(first, { previous = true }) })
end)

T.test("an ID that stands twice is named once, however many lines name it", function()
  local o = open(text(heading("*", "TODO", "a", nil, "twice"), heading("*", "TODO", "b", nil, "twice"), heading("*", "TODO", "c", "twice"),
    heading("*", "TODO", "d", "twice"), heading("*", "TODO", "e", "twice")))
  T.eq({ '5 its ID is also at line 1. Delete it at one of them' }, problems(o))
end)

T.test("a #+PROPERTY line cannot give CHECK", function()
  for _, line in ipairs({ "#+PROPERTY: CHECK tests", "#+PROPERTY: CHECK+ tests", "#+PROPERTY: check" }) do
    T.eq({ "0 a #+PROPERTY line cannot give CHECK. Write it at the heading" }, problems(open(text(line, heading("*", "TODO", "a")))))
  end
end)

T.test("a #+PROPERTY line cannot give DEPENDS", function()
  for _, line in ipairs({ "#+PROPERTY: DEPENDS previous", "#+PROPERTY: DEPENDS+ previous", "#+PROPERTY: depends" }) do
    T.eq({ "0 a #+PROPERTY line cannot give DEPENDS. Write it at the heading" }, problems(open(text(line, heading("*", "TODO", "a")))))
  end
end)

T.test("a circle is named, and a heading that is done opens it", function()
  local function circle(state)
    return open(text(heading("*", state, "a", "x3", "x1"), heading("*", "TODO", "b", "x1", "x2"), heading("*", "TODO", "c", "x2", "x3")))
  end
  local o = circle("TODO")
  T.eq({ '4 the headings wait for each other in a circle: "a" after "c" after "b" after "a"' }, problems(o))
  T.eq(nil, depends.order(o, o.headings))
  o = circle("DONE")
  T.eq({ {}, { "a", "b", "c" } }, { problems(o), titles(depends.order(o, o.headings)) })
  local own = open(heading("*", "TODO", "a", "x1", "x1"))
  T.eq({ '4 the headings wait for each other in a circle: "a" after "a"' }, problems(own))
end)

T.test("the problem of one heading leaves out those of others, and a heading that is done does not open its circle", function()
  local o = open(text(heading("*", "TODO", "a", "nobody", "x1"), heading("*", "TODO", "b", "x1", "x2"), heading("*", "DONE", "c", "x4", "x3"),
    heading("*", "TODO", "d", "x3", "x4"), heading("*", "TODO", "e", "twice"), heading("*", nil, "f", nil, "twice"), heading("*", nil, "g", nil, "twice")))
  local found = {}
  for _, each in ipairs(o.headings) do found[address.title(each)] = depends.problem_of(o, each) end
  T.eq({ a = 'no heading in this file has the ID "nobody"',
    c = 'the headings wait for each other in a circle: "c" after "d" after "c"',
    d = 'the headings wait for each other in a circle: "d" after "c" after "d"',
    e = 'more than one heading in this file has the ID "twice"' }, found)
end)

local function with_ids(new, given, ids_of_file)
  local lines = vim.split(new, "\n", { plain = true })
  local out, made = depends.with_ids(lines, config.for_lines(lines), given or {}, ids_of_file or {})
  return out and table.concat(out, "\n"), made
end

T.test("step: names in new text become IDs, and every other word stays", function()
  local new = text(heading("*", "TODO", "a", nil, "step:one"), heading("*", "TODO", "b", { ":DEPENDS: step:one, user", ":DEPENDS+: step:old x9 step:real" }),
    "#+begin_example", ":DEPENDS: step:nobody", "#+end_example", "step:one")
  local out, made = with_ids(new, { old = "o-1" }, { ["step:real"] = {} })
  T.eq({ "one" }, vim.tbl_keys(made))
  T.eq(36, #made.one)
  T.eq((new:gsub(":ID: step:one", ":ID: " .. made.one):gsub("DEPENDS: step:one", "DEPENDS: " .. made.one):gsub("step:old", "o-1")), out)
end)

T.test("a heading inside an example block keeps its step: names", function()
  local example = text("#+begin_example", heading("*", "TODO", "x", "step:nobody", "step:foo"), "#+end_example")
  local alone = heading("*", "TODO", "a") .. "\n" .. example
  T.eq({ alone, {} }, { with_ids(alone) })
  local both = heading("*", "TODO", "a", nil, "step:foo") .. "\n" .. example .. "\n" .. heading("*", "TODO", "b", "step:foo")
  local out, made = with_ids(both)
  T.eq(heading("*", "TODO", "a", nil, made.foo) .. "\n" .. example .. "\n" .. heading("*", "TODO", "b", made.foo), out)
end)

T.test("step: names that lead nowhere are refused", function()
  for _, each in ipairs({
    { heading("*", "TODO", "a", "step:b"), {}, "DEPENDS has step:b, and no heading has this name" },
    { heading("*", "TODO", "a", "step:"), {}, '"step:" is no name. A name after step: holds only letters, digits, _ and -' },
    { heading("*", "TODO", "a", "step:b.c"), {}, '"step:b.c" is no name. A name after step: holds only letters, digits, _ and -' },
    { heading("*", "TODO", "a", nil, "step:b.c"), {}, '"step:b.c" is no name. A name after step: holds only letters, digits, _ and -' },
    { heading("*", "TODO", "a", nil, "step:real"), {}, "step:real is the ID of an existing heading. Choose another name" },
    { heading("*", "TODO", "a", "step:real"), { real = "x" }, "step:real is the ID of an existing heading. Choose another name" },
    { text(heading("*", "TODO", "a", nil, "step:b"), heading("*", "TODO", "c", nil, "step:b")), {}, "step:b names two headings" },
    { heading("*", "TODO", "a", nil, "step:b"), { b = "x" }, "step:b names two headings" },
    { heading("*", "TODO", "a", "previous"), { b = "x" }, "steps names b, and no DEPENDS has step:b" },
    { "* TODO a\ntext\n:PROPERTIES:\n:DEPENDS: step:b\n:END:", { b = "x" },
      'the line ":DEPENDS: step:b" does not count. ID and DEPENDS go in the drawer directly below the heading' },
  }) do
    local out, problem = with_ids(each[1], each[2], { ["step:real"] = {} })
    T.eq({ each[1], false, each[3] }, { each[1], out or false, problem })
  end
end)

local TWO = text(heading("*", nil, "Work"), heading("**", "TODO", "a"), heading("**", "TODO", "b", "previous"), heading("**", "TODO", "alone"),
  heading("*", nil, "Home"), heading("**", "TODO", "c"), heading("**", "DONE", "d", "previous"), heading("**", "TODO", "e", "previous"))

T.test("the set is what is connected with the heading, or else what is below it", function()
  local o = open(TWO)
  T.eq({ { "a", "b" }, { "a", "b" }, { "c", "d", "e" }, { "a", "b" }, {}, { "a", "b", "c", "d", "e" } },
    { titles(depends.set(o, at(o, "a"))), titles(depends.set(o, at(o, "b"))), titles(depends.set(o, at(o, "d"))),
      titles(depends.set(o, at(o, "Work"))), titles(depends.set(o, at(o, "alone"))), titles(depends.set(o, nil)) })
end)

T.test("each heading comes after what it depends on, and the file gives the rest of the order", function()
  local o = open(text(heading("*", "TODO", "a", "x4"), heading("*", "TODO", "b"), heading("*", "TODO", "c", "previous"),
    heading("*", "TODO", "d", nil, "x4")))
  T.eq({ "b", "c", "d", "a" }, titles(depends.order(o, o.headings)))
  T.eq({ "a", "b", "c", "d" }, titles(depends.order(o, o.headings, at(o, "a"))))
end)

T.test("random plans have the order of a second, simple rule", function()
  math.randomseed(20261227)
  local counts = { circle = 0, ordered = 0, moved = 0 }
  for _ = 1, 1500 do
    local size, parts, wanted = math.random(1, 9), {}, {}
    for index = 1, size do
      local words = {}
      wanted[index] = {}
      for _ = 1, math.random(0, 2) do
        local other = math.random(1, 6) == 1 and math.random(1, size) or math.random(1, math.max(1, index - 1))
        if other ~= index then words[#words + 1], wanted[index][other] = "x" .. other, true end
      end
      if math.random(1, 3) == 1 and index > 1 then words[#words + 1], wanted[index][index - 1] = "previous", true end
      local done = math.random(1, 5) == 1
      if done then wanted[index] = {} end
      parts[index] = heading("*", done and "DONE" or "TODO", "t" .. index, #words > 0 and table.concat(words, " ") or nil, "x" .. index)
    end
    local expected, taken, is_stuck = {}, {}, false
    while #expected < size and not is_stuck do
      is_stuck = true
      for index = 1, size do
        local waits = vim.iter(pairs(wanted[index])):any(function(other) return not taken[other] end)
        if not taken[index] and not waits then
          taken[index], expected[#expected + 1], is_stuck = true, "t" .. index, false
          break
        end
      end
    end
    local o = open(table.concat(parts, "\n"))
    local got = depends.order(o, o.headings)
    T.eq(is_stuck and "circle" or expected, got and titles(got) or "circle")
    T.eq(is_stuck, vim.iter(depends.problems(o)):any(function(each) return each.text:find("circle") ~= nil end))
    counts[is_stuck and "circle" or "ordered"] = counts[is_stuck and "circle" or "ordered"] + 1
    if got and not vim.deep_equal(titles(got), titles(o.headings)) then counts.moved = counts.moved + 1 end
  end
  T.eq(true, counts.circle > 50 and counts.ordered > 500 and counts.moved > 50)
end)
