local T = ...
local config, links, parse = require("straps-org.config"), require("straps-org.links"), require("straps-org.parse")

local function outline(text)
  local lines = vim.split(text, "\n", { plain = true })
  return parse.outline(lines, config.for_lines(lines))
end
local function found(text)
  return vim.tbl_map(function(link)
    return { link.type, link.path, link.row, link.column, link.heading and link.heading.row or false, link.description }
  end, links.read(outline(text)).links)
end

T.test("links are found with their place in every kind of text", function()
  T.eq({
    { "https", "//a.b", 0, 5, false }, { "id", "x", 1, 7, 1, "x *y*" }, { "file", "a.org", 2, 9, 1 }, { "fuzzy", "tag", 3, 2, 1 },
    { "fuzzy", "in item", 3, 13, 1 }, { "heading", "A b", 4, 2, 1 }, { "https", "//c.d", 5, 8, 1 }, { "id", "y", 6, 2, 1 },
    { "id", "z", 6, 13, 1 }, { "https", "//verse", 8, 1, 1 }, { "fuzzy", "q", 11, 0, 1 }, { "fuzzy", "n", 13, 7, 1 },
    { "fuzzy", "b", 14, 1, 1 },
  }, found(table.concat({
    "text https://a.b", "* TODO [[id:x][x *y*]]", "- [ ] é [[file:a.org]]", "- [[tag]] :: [[in item]]", "  [[*A", "  b]] a <https://c.d>",
    "| [[id:y]] | [[id:z]] |", "#+begin_verse", " https://verse", "#+end_verse", "#+begin_quote", "[[q]]", "#+end_quote", "[fn:1] [[n]]", "*[[b]]*",
  }, "\n")))
end)

T.test("a caption holds links and targets", function()
  local tree = outline("#+CAPTION: [[a]]\n#+caption[<<no>> x]: <<T>> [[b]]\n| x |\n#+CAPTION: [[lost]]\n")
  T.eq({ { "a", 0, 11 }, { "b", 1, 27 } }, vim.tbl_map(function(link) return { link.path, link.row, link.column } end, links.read(tree).links))
  T.eq({ 1, nil }, { links.find(tree, "t").row, links.find(tree, "no") })
end)

T.test("text that holds no links gives none", function()
  T.eq({}, found(table.concat({
    "#+begin_src sh", "[[a]] https://a.b", "#+end_src", "# [[a]]", ": [[a]]", "=[[a]]=", "* A", "SCHEDULED: <2026-01-05 Mon>", ":PROPERTIES:",
    ":LINK: [[a]]", ":END:", "CLOCK: [2026-01-05 Mon 10:00]", "#+KEY: [[a]]", "#+begin_example", "[[a]]", "#+end_example",
  }, "\n")))
end)

local TEXT = [==[
* TODO [#A] Alpha  Beta [1/2] :tag:
* alpha beta
:PROPERTIES:
:CUSTOM_ID: Cust
:END:
some <<Target One>> here
** COMMENT Hidden
#+NAME: tbl
| a |
* Target One
* tbl
* Gamma
<<gamma>> and <<<radio x>>>
# <<incomment>>
#+begin_example
<<inexample>>
#+end_example
=<<inverb>>=
* cust
* [[https://a.b][Linked]] title
* Multi
#+name: Second
text
* 50% [50%]
* Dup
* Dup
* Has <<intitle>> it
* TODO
* a/b *bold*
:PROPERTIES:
:custom_id: other
:END:
#+CAPTION: x
#+NAME: capt
text
#+NAME: lonely

* Radio radio x
* éCOLE
* :only:tags
* Star *x]==]

T.test("a search finds the same place as Emacs", function()
  local tree = outline(TEXT)
  for search, line in pairs({
    ["Alpha Beta"] = 1, ["*ALPHA BETA"] = 1, ["*Alpha Beta [1/2]"] = 0, ["* Alpha   Beta"] = 1, ["#Cust"] = 2, ["#CUST"] = 2, ["Target One"] = 6,
    ["target  one"] = 6, ["*Target One"] = 10, ["TBL"] = 8, ["*tbl"] = 11, ["Gamma"] = 13, ["*Gamma"] = 12, ["Hidden"] = 7, ["*COMMENT Hidden"] = 0,
    ["radio x"] = 0, ["incomment"] = 0, ["inexample"] = 0, ["inverb"] = 0, ["*[[https://a.b][Linked]] title"] = 20, ["*Linked title"] = 0,
    ["second"] = 22, ["*50%"] = 24, ["Dup"] = 25, ["intitle"] = 27, ["*Has <<intitle>> it"] = 27, ["*Has it"] = 0, ["*TODO"] = 0, ["TODO"] = 0,
    ["*a/b *bold*"] = 29, ["#other"] = 29, ["capt"] = 34, ["lonely"] = 0, ["*ÉCOLE"] = 39, ["*Star *x"] = 41, ["Alpha"] = 0, ["some"] = 0,
    [""] = 0, ["*"] = 28, ["12"] = 0,
  }) do
    local place = links.find(tree, search)
    T.eq({ search, line }, { search, place and place.row + 1 or 0 })
  end
  local top = outline(":PROPERTIES:\n:CUSTOM_ID: Top  one\n:END:\n* A")
  T.eq({ 0, nil }, { links.find(top, "#top  ONE").row, links.find(top, "#top one") })
  local near = outline("* A\n<<t>>\n* B\nx\n* C\n<<u>>")
  local function in_b(search) return links.find(near, search, near.headings[2]) == nil end
  T.eq({ true, true, true }, { in_b("t"), in_b("u"), in_b("*C") })
  T.eq(1, #links.read(outline("file::*A")).links)
  T.eq({ 25, nil }, { links.find(tree, "Dup", tree.headings[12]).row, links.find(tree, "Dup", tree.headings[1]) })
end)

T.test("the links of an outline are read once", function()
  local tree = outline("[[a]]")
  T.eq(true, rawequal(links.read(tree), links.read(tree)))
end)

T.test("a link says what it leads to", function()
  local function to(type, path) return links.destination({ type = type, path = path }) end
  T.eq({
    { id = "x" }, { id = "x", search = "*A::b" }, { file = "a.org" }, { file = "a.org", line = 12 }, { file = "a.org", search = "#c" }, { search = "*A" },
    { file = "a", search = "" }, { search = "*T" }, { search = "#c" }, { search = "f" },
  }, {
    to("id", "x"), to("id", "x::*A::b"), to("file", "a.org"), to("file+sys", "a.org::12"), to("file", "a.org::#c"), to("file", "::*A"),
    to("file", "a::"), to("heading", "T"), to("custom-id", "c"), to("fuzzy", "f"),
  })
  T.eq({}, { to("https", "//a::b"), to("shell", "ls") })
  T.eq({ search = "(x)" }, to("coderef", "x"))
end)

T.test("plain text keeps brackets that hold no link", function()
  T.eq({ "b[[]]*a", "one two", "x y", "[[open", "a b c" }, vim.tbl_map(links.plain, { "b[[]]*a", "[[u][one]] two", "[[x]] y", "[[open", "a [[u][b]] c" }))
end)
