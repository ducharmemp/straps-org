local T = ...
local config, counters, lists, parse = require("straps-org.config"), require("straps-org.counters"), require("straps-org.lists"), require("straps-org.parse")

local function act(text, name, row, ...)
  local lines = vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  local new, report = lists[name](parse.outline(lines, settings), settings, row, ...)
  if not new then return report.message end
  return table.concat(new, "\n"), report.row
end

T.test("a checkbox changes, with its children, parents and counters", function()
  local text = "* a [0/1] [0%]\n- [ ] x [0/2]\n  - [ ] y\n  - [ ] z"
  T.eq("* a [0/1] [0%]\n- [-] x [1/2]\n  - [X] y\n  - [ ] z", (act(text, "set_box", 2, "toggle")))
  T.eq("* a [1/1] [100%]\n- [X] x [2/2]\n  - [X] y\n  - [X] z", (act(text, "set_box", 1, "toggle")))
  T.eq("* a [0/0] [0%]\n- x [0/2]\n  - [ ] y\n  - [ ] z", (act(text, "set_box", 1, false)))
  T.eq("- [ ] a", (act("- a", "set_box", 0, "off")))
  T.eq("3. [@3] [X] a", (act("3. [@3] a", "set_box", 0, "on")))
  T.eq("- [X] ", (act("-", "set_box", 0, "on")))
  T.eq("- ", (act("- [X]", "set_box", 0, false)))
  T.eq("- a", (act("- [X] a", "set_box", 0, false)))
  T.eq("this item has no checkbox", (act("- a", "set_box", 0, "toggle")))
  T.eq("there is no list item on this line", (act("text", "set_box", 0, "on")))
end)

T.test("counters of headings count children with states, or boxes, as COOKIE_DATA says", function()
  local function refresh(text, row)
    local lines = vim.split(text, "\n", { plain = true })
    return table.concat((counters.refresh(lines, config.for_lines(lines), { row })), "\n")
  end
  local text = "* a [/] [%%]\n- [X] x\n** DONE b\n** TODO c [/]\n*** DONE d\n** e"
  text = text:gsub("%%%%", "%%")
  T.eq((text:gsub("%[/%] %[%%%]", "[1/2] [50%%]"):gsub("c %[/%]", "c [1/1]")), refresh(text, 4))
  T.eq((text:gsub("%[/%] %[%%%]", "[1/2] [50%%]")), refresh(text, 2))
  local function with(data) return "* a [9/9]\n:PROPERTIES:\n:COOKIE_DATA: " .. data .. "\n:END:\n- [X] x\n  - [ ] y\n** TODO c\n*** DONE d" end
  for data, expected in pairs({ checkbox = "[1/1]", todo = "[0/1]", ["todo recursive"] = "[1/2]", ["checkbox recursive"] = "[1/2]" }) do
    T.eq((with(data):gsub("%[9/9%]", expected)), refresh(with(data), 0))
  end
  T.eq("* a [1/2x] [2%3] [0/0]", refresh("* a [1/2x] [2%3] [1/2]", 0))
end)

T.test("items are inserted, and numbers follow", function()
  T.eq({ "1. a\n2. n\n3. b", 1 }, { act("1. a\n2. b", "insert", 0, "after", "n") })
  T.eq({ "1. n\n2. a\n3. b", 0 }, { act("1. a\n2. b", "insert", 0, "before", "n") })
  T.eq("- [ ] a\n  more\n\n- [ ] n\n\n- b", (act("- [ ] a\n  more\n\n- b", "insert", 1, "after", "n")))
  T.eq("- a\n  - n", (act("- a", "insert", 0, "child", "n")))
  T.eq("- a\n  1) x\n  2) n\n- b", (act("- a\n  1) x\n- b", "insert", 0, "child", "n")))
  T.eq("5. [@5] a\n6. n\n7. b", (act("5. [@5] a\n6. b", "insert", 0, "after", "n")))
  T.eq("the text of an item is one line", (act("- a", "insert", 0, "after", "n\nm")))
  T.eq("the place is before, after or child", (act("- a", "insert", 0, "beside", "n")))
end)

T.test("items are deleted and moved", function()
  T.eq("1. b\n2. c", (act("1. a\n   more\n\n2. b\n3. c", "delete", 1)))
  T.eq("1. a\ntext", (act("1. a\n2. b\ntext", "delete", 1)))
  T.eq("* h [0/0]", (act("* h [0/1]\n- [ ] a", "delete", 1)))
  T.eq({ "1. b\n\n2. a\n   - x", 2 }, { act("1. a\n   - x\n\n2. b", "move", 0, true) })
  T.eq({ "1. b\n\n2. a\n   - x", 0 }, { act("1. a\n   - x\n\n2. b", "move", 3, false) })
  T.eq({ "this is the last item", "this is the first item" }, { (act("- a", "move", 0, true)), (act("- a", "move", 0, false)) })
end)

T.test("items move right under the item before them, and left again", function()
  T.eq("- [X] a\n  - [X] b\n    more\n- c", (act("- [ ] a\n- [X] b\n  more\n- c", "shift", 1, true)))
  T.eq("1. a\n   1. b\n2. c", (act("1. a\n2. b\n3. c", "shift", 1, true)))
  T.eq("- a\n- b\n  more\n  - c", (act("- a\n  - b\n    more\n  - c", "shift", 1, false)))
  T.eq("- a\n- b", (act("- a\n  * b", "shift", 1, false)))
  T.eq("the first item of a list cannot move right", (act("- a", "shift", 0, true)))
  T.eq("this item is not inside another item", (act("- a", "shift", 0, false)))
  T.eq("the change would add or remove a heading", (act("- a\n  - b\n    #+begin_example\n  * x\n    #+end_example", "shift", 1, false)))
end)

T.test("bullets change for a whole list", function()
  T.eq("- b\n2. a\n3) c", (act("1. a\n- b\n9) c", "move", 0, true)))
  T.eq("1) a\n    x\n2) b\n    - c", (act("- a\n   x\n- b\n   - c", "set_bullet", 0, "1)")))
  T.eq("+ a\n+ b", (act("1. a\n2. b", "set_bullet", 1, "+")))
  T.eq("a list at the left edge cannot use *", (act("- a", "set_bullet", 0, "*")))
  T.eq("a list with descriptions cannot be numbered", (act("- a :: b", "set_bullet", 0, "1.")))
  T.eq("1. a\n2. b\n4. [@4] c\n5. d", (act("3. a\n3. b\n9. [@4] c\n9. d", "renumber", 0)))
end)

T.test("a blank line between items belongs to the item above it", function()
  T.eq({ "- [X] a\n\n- [ ] b", 0 }, { act("- [ ] a\n\n- [ ] b", "set_box", 1, "on") })
end)

T.test("tabs count to the next multiple of eight, and blank lines stay blank", function()
  T.eq("- a\n  - b\n          c\n\n          d", (act("- a\n- b\n\tc\n\n\td", "shift", 1, true)))
end)

T.test("a first child starts at number one", function()
  T.eq("4. [@4] a\n   1. n", (act("4. [@4] a", "insert", 0, "child", "n")))
end)

T.test("a partly done child makes its parent partly done", function()
  T.eq("- [-] a\n  - [-] b\n    - [X] c\n    - [ ] d", (act("- [ ] a\n  - [ ] b\n    - [ ] c\n    - [ ] d", "set_box", 2, "on")))
end)

T.test("counters round down, count in descriptions and leave parents' lists alone", function()
  T.eq("* a [66%]\n- [X] x\n- [X] y\n- [ ] z", (act("* a [0%]\n- [X] x\n- [ ] y\n- [ ] z", "set_box", 2, "on")))
  T.eq("- [1/1] x :: y\n  - [X] z", (act("- [1/2] x :: y\n  - [ ] z", "set_box", 1, "on")))
  T.eq("* a [0/1]\n- x [9/9]\n** TODO b\n- [X] c", (act("* a [0/1]\n- x [9/9]\n** TODO b\n- [ ] c", "set_box", 3, "on")))
  T.eq("* a [0/0]\n:PROPERTIES:\n:COOKIE_DATA: todo\n:END:\n- [X] c", (act("* a [0/1]\n:PROPERTIES:\n:COOKIE_DATA: todo\n:END:\n- [ ] c", "set_box", 4, "on")))
end)

T.test("a change that gives a line another meaning is refused", function()
  local function refused(line, ...) T.eq(("the change would give line %d another meaning"):format(line), (act(...))) end
  refused(1, "- [ ] [X] x", "set_box", 0, false)
  refused(1, "- [X] [@4] a", "set_box", 0, false)
  T.eq("a numbered item with :: would become a description", (act("1. a :: b", "set_bullet", 0, "-")))
  T.eq("text that follows the list would move into this item", (act("- a\n  - b\n\n  tail", "shift", 1, false)))
  T.eq("this item is not inside another item", (act("- a\n  #+begin_quote\n  - b\n  #+end_quote", "shift", 2, false)))
  refused(4, "- a\n  #+end_src\n- b\n  #+begin_src x", "move", 0, true)
  for _, text in ipairs({ "[X] z", "[@7] z", "[ ] z" }) do
    T.eq("the text starts with something that would be read as a checkbox or a counter", (act("- a", "insert", 0, "after", text)))
  end
  T.eq("- a\n- b :: c", (act("- a", "insert", 0, "after", "b :: c")))
  T.eq("the change would alter the states of headings", (act("- x\n  #+TODO: OPEN | SHUT\n* OPEN h", "delete", 0)))
end)

T.test("an item moved right joins the list inside the item before it", function()
  T.eq("- a\n - x\n - b", (act("- a\n - x\n- b", "shift", 2, true)))
  T.eq("1. a\n 1. x\n 2. b", (act("10. a\n  1. x\n11. b", "shift", 2, true)))
  T.eq("1. a\n    1. x\n    2. b\n2. c", (act("1. a\n    1. x\n2. b\n3. c", "shift", 2, true)))
end)

T.test("an item moved left takes the items below it, numbered from one", function()
  T.eq("1. a\n   1. x\n2. b\n   1. c", (act("1. a\n   1. x\n   2. b\n   3. c", "shift", 2, false)))
  T.eq("- [X] a\n  - [X] x\n- [ ] b\n  - [ ] c", (act("- [-] a\n  - [X] x\n  - [ ] b\n  - [ ] c", "shift", 2, false)))
end)

T.test("text inside blocks keeps its indentation when an item moves", function()
  T.eq("- a\n- b\n  #+begin_src python\ndef f():\n  return 1\n  #+end_src",
    (act("- a\n  - b\n    #+begin_src python\ndef f():\n  return 1\n    #+end_src", "shift", 1, false)))
  T.eq("- a\n  - b\n    #+begin_src make\n\tgcc x\n    #+end_src", (act("- a\n- b\n  #+begin_src make\n\tgcc x\n  #+end_src", "shift", 1, true)))
  T.eq("- a\n  - b\n    #+begin_src c\n      x\n\n    y\n    #+end_src", (act("- a\n- b\n  #+begin_src c\n    x\n\n  y\n  #+end_src", "shift", 1, true)))
end)

T.test("a tab after spaces counts to the same column", function()
  T.eq("- a\n  - b\n          c", (act("- a\n- b\n   \tc", "shift", 1, true)))
  T.eq("- a\n- b\n  #+begin_src c\n  x\n\n  y\n  #+end_src", (act("- a\n  - b\n    #+begin_src c\n    x\n\n    y\n    #+end_src", "shift", 1, false)))
end)

T.test("only the items around the edit are settled", function()
  T.eq("- [X] p\n  - [ ] c\n\ntext\n\n- [X] q", (act("- [X] p\n  - [ ] c\n\ntext\n\n- [ ] q", "set_box", 5, "on")))
  T.eq("- [X] p [9/9]\n  - [ ] c\n- [X] q", (act("- [X] p [9/9]\n  - [ ] c\n- [ ] q", "set_box", 2, "on")))
  T.eq("- [X] p\n  - [ ] c\n- [ ] q\n- [ ] chapter [1/3]", (act("- [X] p\n  - [ ] c\n- [ ] q", "insert", 2, "after", "chapter [1/3]")))
end)

T.test("only real counters are written", function()
  T.eq("* h =[1/2]= *[1/1]* [[a][1/2]]\n- [X] =[1/2]= a [[b][1/2]] /[1/1]/\n  - [X] c", (act("* h =[1/2]= *[0/1]* [[a][1/2]]\n- [ ] =[1/2]= a [[b][1/2]] /[0/1]/\n  - [ ] c", "set_box", 1, "on")))
  T.eq("- [X] a [[b][x [1/1] y]]\n  wrapped [1/1]\n\n  second [100%]\n  : [5/5]\n  - [X] c", (act("- [ ] a [[b][x [5/5] y]]\n  wrapped [5/5]\n\n  second [5%]\n  : [5/5]\n  - [ ] c", "set_box", 0, "on")))
  T.eq("- [X] t [1/1] :: a [1/1]\n  - [X] c", (act("- [ ] t [5/5] :: a [5/5]\n  - [ ] c", "set_box", 0, "on")))
  T.eq("- [X] =a [1/2]\n  b= c\n  - [X] d", (act("- [ ] =a [1/2]\n  b= c\n  - [ ] d", "set_box", 0, "on")))
end)

T.test("counts reach into quotes and drawers, and all levels when the heading says so", function()
  T.eq("* h [1/1]\n- [X] a [1/1]\n  #+begin_quote\n  - [X] b\n  #+end_quote", (act("* h [/]\n- [ ] a [/]\n  #+begin_quote\n  - [X] b\n  #+end_quote", "set_box", 1, "on")))
  T.eq("* h [2/2]\n- [X] a\n#+begin_quote\n- [X] b\n#+end_quote", (act("* h [/]\n- [ ] a\n#+begin_quote\n- [X] b\n#+end_quote", "set_box", 1, "on")))
  local head = "* h\n:PROPERTIES:\n:COOKIE_DATA: checkbox recursive\n:END:\n"
  T.eq(head .. "- [-] a [1/3]\n  - [-] b\n    - [X] c\n    - [ ] d", (act(head .. "- [ ] a [/]\n  - [ ] b\n    - [ ] c\n    - [ ] d", "set_box", 6, "on")))
end)

T.test("wrong requests to lists are refused", function()
  for _, row in ipairs({ "0", 0.5, -1, 9, {} }) do T.eq("the row is not a line of this file", (act("- a", "renumber", row))) end
  T.eq("the row is not a line of this file", (act("- a", "renumber", nil)))
  T.eq("the boxes below this item decide its box", (act("- [X] p\n  - [X] c", "set_box", 0, "partial")))
  T.eq("the number of an item is too large", (act("1. [@100000000000000] a\n2. b", "renumber", 0)))
  T.eq("the text of an item is one line", (act("- a", "insert", 0, "after", "n\0m")))
  T.eq("an item moves right (true) or left (false)", (act("- a", "shift", 0)))
  T.eq("box is true, false or on", (act("- a", "insert", 0, "after", "n", "x")))
  T.eq("an item moves down (true) or up (false)", (act("- a", "move", 0)))
end)

T.test("a parent switched off switches its children off, and a child gets no box of its own accord", function()
  T.eq("- [ ] p\n  - [ ] c", (act("- [X] p\n  - [X] c", "set_box", 0, "off")))
  T.eq("- [ ] p\n  - n", (act("- [ ] p", "insert", 0, "child", "n")))
  T.eq({ "- [X] p\n  - [X] b", 1 }, { act("- [-] p\n  - [X] b\n  - [ ] c", "delete", 2) })
  T.eq({ "- p\n  text", 0 }, { act("- p\n  text\n  - b", "delete", 2) })
  T.eq({ "* h\ntext", 1 }, { act("* h\ntext\n- a", "delete", 2) })
  T.eq({ "* h [9/9]\n- x", 0 }, { act("- a\n* h [9/9]\n- x", "delete", 0) })
end)

T.test("deleting an item keeps the lists and text around it together", function()
  T.eq("1. p\n   - x\n\n2. q", (act("1. p\n   - x\n\n   - y\n\n2. q", "delete", 3)))
  T.eq("- p\n\n- q", (act("- p\n\n  - y\n\n- q", "delete", 2)))
  T.eq("[fn:1] def\n\nmore", (act("[fn:1] def\n\n- a\n\nmore", "delete", 2)))
  T.eq("- p\n  para1\n\n  para2", (act("- p\n  para1\n\n  - y\n\n  para2", "delete", 3)))
  T.eq("- p\n- q", (act("- p\n- y\n- q", "delete", 1)))
end)

T.test("every item whose box changes gets new counters", function()
  T.eq("- [X] a\n  - [X] b [1/1]\n    - [X] c", (act("- [ ] a\n  - [ ] b [0/1]\n    - [ ] c", "set_box", 0, "on")))
  T.eq("- [ ] a\n  - [ ] b [0/1]\n    - [ ] c", (act("- [X] a\n  - [X] b [1/1]\n    - [X] c", "set_box", 0, "off")))
  T.eq("- [-] p [1/2]\n  - [X] a\n  - [ ] n", (act("- [X] p [1/1]\n  - [X] a", "insert", 1, "after", "n")))
end)

T.test("items below a moved item join its own list", function()
  T.eq("1. a\n2. b\n   - c\n   - d\n   - e", (act("1. a\n   - b\n     - c\n   - d\n   - e", "shift", 1, false)))
  T.eq("- a\n- b\n  1. c\n  2. d", (act("- a\n  - b\n    1. c\n  - d", "shift", 1, false)))
end)

T.test("a moved item takes the bullet of the list it joins, unless that would change a description", function()
  T.eq("- a\n- b", (act("- a\n  1. b", "shift", 1, false)))
  T.eq("- a\n  1. x\n  2. b", (act("- a\n  1. x\n- b", "shift", 2, true)))
  T.eq("- a\n  + x\n  + b :: c", (act("- a\n  + x\n- b :: c", "shift", 2, true)))
  T.eq("1. a\n- b :: c", (act("1. a\n   * b :: c", "shift", 1, false)))
  T.eq("- a\n  1. x\n  - b :: c", (act("- a\n  1. x\n- b :: c", "shift", 2, true)))
end)

T.test("text in every kind of literal block keeps its indentation", function()
  for _, pair in ipairs({ { "#+begin_example", "#+end_example" }, { "#+begin_verse", "#+end_verse" }, { "#+begin_comment", "#+end_comment" },
    { "#+begin_export html", "#+end_export" }}) do
    local function text(indent) return ("%s- b\n%s  %s\nx\n  y\n%s  %s"):format(indent, indent, pair[1], indent, pair[2]) end
    T.eq("- a\n" .. text(""), (act("- a\n" .. text("  "), "shift", 1, false)))
  end
  T.eq("- a\n  - b\n    \\begin{a}\n\tx\n    \\end{a}", (act("- a\n- b\n  \\begin{a}\n\tx\n  \\end{a}", "shift", 1, true)))
end)

T.test("the text of an item follows the width of its new bullet", function()
  T.eq("1. a\n2. b\n   text", (act("1. a\n   - b\n     text", "shift", 1, false)))
  T.eq("- a\n- b\n   text\n - c", (act("- a\n  1. b\n     text\n   - c", "shift", 1, false)))
end)

T.test("items inside a quote block can be inserted and moved", function()
  T.eq("#+begin_quote\n- a\n- n\n#+end_quote", (act("#+begin_quote\n- a\n#+end_quote", "insert", 1, "after", "n")))
  T.eq("- p\n  #+begin_quote\n  - b\n  - a\n  #+end_quote", (act("- p\n  #+begin_quote\n  - a\n  - b\n  #+end_quote", "move", 2, true)))
end)

T.test("a name or caption stays with its list", function()
  T.eq("the keyword on line 3 would belong to another element", (act("- p\n  text\n  #+caption[a b]: c\n  - t\n  | x |", "delete", 3)))
  T.eq("para\n#+caption[a b]: c\n| t |", (act("para\n- a\n#+caption[a b]: c\n| t |", "delete", 1)))
  T.eq("the keyword on line 1 would belong to another element", (act("  #+attr_html: x\n  - a\n- b", "delete", 1)))
  for _, after in ipairs({ "#+begin_src sh\nx\n#+end_src", "text", "\ntext" }) do
    T.eq("the keyword on line 1 would belong to another element", (act("#+name: n\n- a\n" .. after, "delete", 1)))
  end
  T.eq("#+name: n\n- b", (act("#+name: n\n- a\n- b", "delete", 1)))
  T.eq("#+name: n\n- b\n- a", (act("#+name: n\n- a\n- b", "move", 1, true)))
end)

T.test("two tables are not joined, two paragraphs are", function()
  T.eq("the table on line 3 would join another one", (act("| a |\n- x\n| 1 |\n#+TBLFM: $1=2", "delete", 1)))
  T.eq("a\nb", (act("a\n- x\nb", "delete", 1)))
end)

T.test("text follows its bullet when the number gets wider or narrower", function()
  local nine = {}
  for i = 1, 9 do nine[i] = i .. ". a" end
  local head = table.concat(nine, "\n")
  T.eq(head .. "\n10. n\n11. b\n    - c", (act(head .. "\n10. b\n    - c", "insert", 8, "after", "n")))
  T.eq(head .. "\n10. b\n    - c", (act(head:gsub("9%. a", "9. b\n   - c"), "insert", 0, "before", "a")))
  T.eq("- a\n  - c", (act("1. a\n   - c", "set_bullet", 0, "-")))
end)

T.test("a new item keeps the blank lines of its list", function()
  T.eq({ "- a\n\n- n\n\n- b", 2 }, { act("- a\n\n- b", "insert", 0, "after", "n") })
  T.eq({ "- n\n\n- a\n\n- b", 0 }, { act("- a\n\n- b", "insert", 0, "before", "n") })
  T.eq({ "- a\n\n- b\n\n- n\n\ntext", 4 }, { act("- a\n\n- b\n\ntext", "insert", 2, "after", "n") })
  T.eq({ "- a\n\n- n\n\n- b\n- c", 2 }, { act("- a\n\n- b\n- c", "insert", 2, "before", "n") })
  T.eq({ "- a\n- n\n- b", 1 }, { act("- a\n- b", "insert", 1, "before", "n") })
end)

T.test("a loose keyword is not given to a new item", function()
  T.eq("the keyword on line 2 would belong to another element", (act("- a\n  #+name: n\ntext", "insert", 0, "child", "x")))
end)
