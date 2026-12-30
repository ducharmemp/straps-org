local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 30)
local child, test = H.child, H.test

local FILES = {
  ["a.org"] = "* TODO First\n:PROPERTIES:\n:CUSTOM_ID: one\n:END:\nsee [[file:b.org::*Box \\[1\\]][the box]] and [[*Second]] and [[Second][x]]\n#+name: tbl\n| a |\n** Second :t:\ntext[fn:n] <2020-01-01 Wed>\n[[tbl]] [[#one]]\n[fn:n] The note.",
  ["b.org"] = "* Box [1]\nin the box [[file:a.org::*Second][back]]\n* Other",
}

local function ask(method, row, col, more)
  return child.lua([[
    local method, row, col, more = ...
    local params = vim.tbl_extend("force", { textDocument = { uri = require("straps-org.uri").from_buf(0) }, position = { line = row, character = col } }, more or {})
    local client = vim.lsp.get_clients({ bufnr = 0, name = "straps-org" })[1]
    local answer = client:request_sync(method, params, 2000, 0)
    return { answer.result, answer.err and answer.err.message or false }
  ]], method, row or 0, col or 0, more or vim.empty_dict())
end

local function begin(files, options)
  H.begin(files or FILES, options)
  H.edit("a.org")
  child.lua("require('straps-org.index').wait()")
end

local function place(found) return { vim.fs.basename(found.uri), found.range.start.line } end

test("symbols", function()
  begin()
  local found = ask("textDocument/documentSymbol")[1]
  T.eq({ 1, "First", "TODO", { "Second", "tbl" }, 10 }, { #found, found[1].name, found[1].detail, vim.tbl_map(function(each) return each.name end, found[1].children), found[1].range["end"].line })
  T.eq({ { "Box [1]", "b.org" } }, vim.tbl_map(function(each) return { each.name, each.containerName } end, ask("workspace/symbol", 0, 0, { query = "box" })[1]))
end)

test("definitions and references", function()
  begin()
  T.eq({ "b.org", 0 }, place(ask("textDocument/definition", 4, 8)[1]))
  T.eq({ "a.org", 10 }, place(ask("textDocument/definition", 8, 6)[1]))
  T.eq({ "a.org", 5 }, place(ask("textDocument/definition", 9, 3)[1]))
  T.eq({ "a.org", 0 }, place(ask("textDocument/definition", 9, 11)[1]))
  local found = vim.tbl_map(place, ask("textDocument/references", 7, 4, { context = { includeDeclaration = true } })[1])
  T.eq({ { "a.org", 7 }, { "a.org", 4 }, { "a.org", 4 }, { "b.org", 1 } }, found)
  T.eq(2, #ask("textDocument/references", 8, 6)[1])
  T.eq({ { "a.org", 9 } }, vim.tbl_map(place, ask("textDocument/references", 5, 3)[1]))
  T.eq(0, ask("textDocument/references", 5, 3)[1][1].range.start.character)
end)

test("hover", function()
  begin()
  T.eq(true, ask("textDocument/hover", 4, 8)[1].contents.value:find("in the box", 1, true) ~= nil)
  T.eq(true, ask("textDocument/hover", 8, 14)[1].contents.value:find("days ago", 1, true) ~= nil)
  T.eq(true, ask("textDocument/hover", 8, 6)[1].contents.value:find("The note.", 1, true) ~= nil)
  T.eq(true, ask("textDocument/hover", 7, 4)[1].contents.value:find("**Links to it** 3", 1, true) ~= nil)
end)

test("a heading gets a new name and its links follow", function()
  begin()
  child.lua("vim.api.nvim_win_set_cursor(0, { 8, 4 }) vim.lsp.buf.rename('New [x] name')")
  H.settle(300)
  T.eq({ "** New [x] name :t:", "see [[file:b.org::*Box \\[1\\]][the box]] and [[*New \\[x\\] name]] and [[New \\[x\\] name][x]]" }, { child.lines()[8], child.lines()[5] })
  T.eq("in the box [[file:a.org::*New \\[x\\] name][back]]", child.lua("return vim.api.nvim_buf_get_lines(vim.fn.bufnr('b.org'), 1, 2, false)[1]"))
  T.eq({ "a.org", 7 }, place(ask("textDocument/definition", 4, 47)[1]))
end)

test("custom IDs and names are renamed, other places are not", function()
  begin()
  child.lua("vim.api.nvim_win_set_cursor(0, { 3, 14 }) vim.lsp.buf.rename('two')")
  H.settle(200)
  child.lua("vim.api.nvim_win_set_cursor(0, { 6, 9 }) vim.lsp.buf.rename('grid')")
  H.settle(200)
  T.eq({ ":CUSTOM_ID: two", "#+name: grid", "[[grid]] [[#two]]" }, { child.lines()[3], child.lines()[6], child.lines()[10] })
  T.eq("only a heading, a name and a CUSTOM_ID can be renamed", ask("textDocument/rename", 8, 1, { newName = "x" })[2])
  T.eq("this name cannot be used", ask("textDocument/rename", 2, 1, { newName = "x y" })[2])
end)

test("other links to the renamed heading, and links over two lines, stay", function()
  begin({ ["a.org"] = "* One\n:PROPERTIES:\n:CUSTOM_ID: c\n:ID: i\n:END:\n[[#c]] [[id:i]] [[*Two]] [[*One][a\nb]] [[*One]]\n* Two" })
  child.lua("vim.api.nvim_win_set_cursor(0, { 1, 3 }) vim.lsp.buf.rename('Uno')")
  H.settle(300)
  T.eq({ "* Uno", "[[#c]] [[id:i]] [[*Two]] [[*One][a", "b]] [[*Uno]]" }, { child.lines()[1], child.lines()[6], child.lines()[7] })
  T.eq({ "Org: 1 link still leads to the old name and could not be changed" }, child.notices())
end)

test("completion, and the option that turns the server off", function()
  begin()
  child.keys("Go\\alph<Esc>")
  T.eq("\\alpha", ask("textDocument/completion", 11, 5)[1].items[1].textEdit.newText)
  begin(nil, "{ server = false }")
  T.eq(0, child.lua("return #vim.lsp.get_clients({ bufnr = 0 })"))
end)

local function rename(text, row, col, name, other)
  begin({ ["a.org"] = text, ["b.org"] = other or "* Other" })
  local answer = ask("textDocument/rename", row, col, { newName = name })
  if answer[2] then return answer[2] end
  child.lua("vim.lsp.util.apply_workspace_edit(..., 'utf-8')", answer[1])
  return child.text(), child.lua("local b = vim.fn.bufnr('b.org') return b > 0 and table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\\n') or ''"),
    child.notices()
end

test("a new name keeps odd links alive", function()
  T.eq("* New\n[[*New]] [[New][x]] [[file:a.org::*New][d]]", (rename("* A :: B\n[[*A :: B]] [[A :: B][x]] [[file:a.org::*A :: B][d]]", 0, 3, "New")))
  for name, link in pairs({ ["help: usage"] = "*help: usage", ["/abs/x"] = "*/abs/x", ["12"] = "*12", plain = "plain" }) do
    T.eq(("* %s\n[[%s][x]] [[*%s]]"):format(name, link, name), (rename("* A\n[[A][x]] [[*A]]", 0, 3, name)))
  end
  T.eq("* New <<spot>>\n[[spot]] [[*New <<spot>>]]", (rename("* A <<spot>>\n[[spot]] [[*A <<spot>>]]", 0, 2, "New <<spot>>")))
  T.eq("* New\n:PROPERTIES:\n:ID: p\n:END:\n[[id:p]]", (rename("* A\n:PROPERTIES:\n:ID: p\n:END:\n[[id:p]]", 0, 2, "New")))
  local text, _, notices = rename("* A\n| [[*A][x]] | 2 |", 0, 2, "N | M")
  T.eq({ "* N | M\n| [[*A][x]] | 2 |", 1 }, { text, #notices })
  local _, other, told = rename("* A", 0, 2, "New", "#+link: o file:a.org::*%s\n[[o:A][d]]")
  T.eq({ true, 1 }, { other == "" or other:find("[[o:A][d]]", 1, true) ~= nil, #told })
end)

test("names that change more than the name are refused", function()
  for _, name in ipairs({ "TODO x", "x :tag:", "[#A] x", "COMMENT y" }) do
    T.eq({ name, "this name would also change the state, the priority, the tags or the comment mark" }, { name, (rename("* A\n[[*A]]", 0, 2, name)) })
  end
  T.eq('"A" is taken, so links would lead to the wrong place', (rename("* A\n* B\n[[*B]]", 1, 2, "A")))
  T.eq('"A" is taken, so links would lead to the wrong place', (rename("* B\n* A\n[[*A]]", 0, 2, "A")))
  T.eq("* A\n* A\n", (rename("* A\n* B\n", 1, 2, "A")))
  T.eq('"one" is taken, so links would lead to the wrong place',
    (rename("* A\n:PROPERTIES:\n:CUSTOM_ID: one\n:END:\n* B\n:PROPERTIES:\n:CUSTOM_ID: two\n:END:", 6, 14, "one")))
end)

test("a name that reads as another link, and words that hold the old name", function()
  T.eq("this name cannot be used", (rename("#+name: a\n| 1 |", 0, 9, "*b")))
  T.eq("#+name: b\n| 1 |\ncall_ab() call_a_b call_b(1)", (rename("#+name: a\n| 1 |\ncall_ab() call_a_b call_a(1)", 0, 9, "b")))
end)

test("the uses of a named block follow", function()
  local text = "#+name: %s\n#+begin_src sh\nx\n#+end_src\n#+begin_src sh :noweb yes\n<<%s>> <<%s>>\n#+end_src\n#+call: %s()\nsee call_%s() [[%s]]"
  local function with(name) return (text:gsub("%%s", name)) end
  T.eq(with("init"), (rename(with("setup"), 0, 9, "init")))
end)

test("a new name never takes over another place", function()
  local taken = "is taken, so links would lead to the wrong place"
  local function gives(text, row, new) return (rename(text, row, row == 0 and text:find("^#") and 9 or 2, new)) end
  T.eq("* B\n[[*B]]\n* C\n<<B>>", gives("* A\n[[A]]\n* C\n<<B>>", 0, "B"))
  T.eq("* B\n[[*B]]\n* C\n#+name: B\n| x |", gives("* A\n[[A]]\n* C\n#+name: B\n| x |", 0, "B"))
  T.eq(true, gives("#+name: A\n| 1 |\n[[A]]\n<<B>>", 0, "B"):find(taken, 1, true) ~= nil)
  T.eq(true, gives("#+name: A\n| 1 |\n\n[[B]]\n* B", 0, "B"):find(taken, 1, true) ~= nil)
  T.eq("#+link: gh https://x/\n* gh\n[[*gh]]", gives("#+link: gh https://x/\n* A\n[[A]]", 1, "gh"))
end)

test("every use of a name follows, and other words stay", function()
  T.eq("#+name: newt\n| 1 |\n\n#+begin_src lua :var data=newt x=tbl2\nx=tbl\n#+end_src\n#+call: f(x=newt)\n#+tblfm: $1=remote(newt,@1$1)\n[[newt]] recall_tbl() call_newt()",
    (rename("#+name: tbl\n| 1 |\n\n#+begin_src lua :var data=tbl x=tbl2\nx=tbl\n#+end_src\n#+call: f(x=tbl)\n#+tblfm: $1=remote(tbl,@1$1)\n[[tbl]] recall_tbl() call_tbl()", 0, 9, "newt")))
  T.eq("#+name: new\n#+begin_src lua :noweb yes\n<<new()>> <<new>> <<older>>\n#+end_src", (rename("#+name: old\n#+begin_src lua :noweb yes\n<<old()>> <<old>> <<older>>\n#+end_src", 0, 9, "new")))
end)

test("a rename leaves code, literal text and other words alone", function()
  local text = "#+name: tab\n| 1 |\n\n#+begin_src python :post tab(x=1) :var a=\"k=tab\" b = tab :cmdline --m=tab :var c=f(tab) d=tabé\ny = call_tab(2) <<tab>>\n#+end_src\n"
    .. "#+begin_example\n#+call: tab()\n#+end_example\n=call_tab()= call_f(x=tab) src_sh[:var x=tab]{tab}"
  T.eq("#+name: neu\n| 1 |\n\n#+begin_src python :post neu(x=1) :var a=\"k=tab\" b = neu :cmdline --m=tab :var c=f(neu) d=tabé\ny = call_tab(2) <<tab>>\n#+end_src\n"
    .. "#+begin_example\n#+call: tab()\n#+end_example\n=call_tab()= call_f(x=neu) src_sh[:var x=neu]{tab}", (rename(text, 0, 9, "neu")))
  T.eq("#+name: k\n| 1 |\n\n#+name: z\n| 2 |\n\n#+call: k()", (rename("#+name: k\n| 1 |\n\n#+name: k\n| 2 |\n\n#+call: k()", 3, 9, "z")))
  T.eq("only a heading, a name and a CUSTOM_ID can be renamed", (rename("#+begin_example\n#+name: k\n#+end_example", 1, 9, "z")))
  local _, _, notices = rename("* A\n* B see [[*A]]\n[[*B see \\[\\[*A\\]\\]]]", 0, 2, "New")
  T.eq({ "Org: 1 link still leads to the old name and could not be changed" }, notices)
end)

test("includes, results and odd names are followed or counted", function()
  local here, there = rename("* A\n#+include: \"::*A\"", 0, 2, "New", "#+include: \"a.org::*A\" :minlevel 2\n#+begin_example\n#+include: \"a.org::*A\"\n#+end_example")
  T.eq({ "* New\n#+include: \"::*A\"", "#+include: \"a.org::*New\" :minlevel 2\n#+begin_example\n#+include: \"a.org::*A\"\n#+end_example" }, { here, there })
  T.eq("#+name: g\n#+begin_src c\n#+end_src\n\n#+RESULTS: g\n: 1", (rename("#+name: f\n#+begin_src c\n#+end_src\n\n#+RESULTS: f\n: 1", 0, 9, "g")))
  T.eq("#+name: y", (rename("#+name: x", 0, 9, "y")))
  local text, _, notices = rename("#+name: t\n| 1 |\n\n#+call: t()\n[[t]]", 0, 9, "my table")
  T.eq({ "#+name: my table\n| 1 |\n\n#+call: t()\n[[my table]]", 1 }, { text, #notices })
  T.eq("#+name: n\n| 1 |\n\n#+begin_src c :post f(d=*this*, x=n) :var x='(t b)\n#+end_src\n: call_t()\n# call_t()\n\n=a\ncall_t()= call_n()\n#+tblfm: $1=remote( n, @1$1)",
    (rename("#+name: t\n| 1 |\n\n#+begin_src c :post f(d=*this*, x=t) :var x='(t b)\n#+end_src\n: call_t()\n# call_t()\n\n=a\ncall_t()= call_t()\n#+tblfm: $1=remote( t, @1$1)", 0, 9, "n")))
end)

test("a rename reads files again that another program changed", function()
  begin({ ["a.org"] = "* Setup\n#+name: tab\n| 1 |", ["b.org"] = "#+title: Handbook\n#+include: \"a.org::*Setup\"" })
  child.lua("require('straps-org.index').wait()")
  local changed = "#+title: Handbook\nThe first chapter explains how to install the program.\n#+include: \"a.org::*Setup\""
  child.lua("local path, text = ... vim.fn.writefile(vim.split(text, '\\n'), path)", H.path("b.org"), changed)
  local answer = ask("textDocument/rename", 0, 3, { newName = "Installation" })
  child.lua("vim.lsp.util.apply_workspace_edit(..., 'utf-8') vim.cmd('silent wall')", answer[1])
  T.eq((changed:gsub("Setup", "Installation")), vim.trim(H.get("b.org")))
end)

test("a rename never leads an include to another heading, and counts what it cannot change", function()
  T.eq(true, rename("* B\n* A", 1, 2, "B", "#+include: \"a.org::*A\""):find('"B" is taken', 1, true) ~= nil)
  T.eq(true, rename("* A\n* B", 0, 2, "B", "#+include: \"a.org::*B\""):find('"B" is taken', 1, true) ~= nil)
  local _, _, notices = rename("#+name: t\n| 1 |", 0, 9, "n", "#+begin_src c :var x=a.org:t\n#+end_src")
  T.eq(1, #notices)
  T.eq("#+name: n\n| 1 |\n\ncall_f[:results raw](x=n) (see src_sh[:var x=n]{y})\n#+call: f[:session a](x=n)",
    (rename("#+name: t\n| 1 |\n\ncall_f[:results raw](x=t) (see src_sh[:var x=t]{y})\n#+call: f[:session a](x=t)", 0, 9, "n")))
  _, _, notices = rename("* A\n:PROPERTIES:\n:CUSTOM_ID: 1\n:END:\n#+call: f(x=1)", 2, 14, "two")
  T.eq(0, #notices)
  T.eq("* B\n* B", (rename("* A\n* B", 0, 2, "B", "#+begin_example\n#+include: \"a.org::*B\"\n#+end_example")))
  T.eq("#+name: Tab\n| 1 |", (rename("#+name: tab\n| 1 |", 0, 9, "Tab")))
  begin({ ["a.org"] = "* A", ["b.org"] = "[[file:a.org::*A]]" })
  child.lua("local buf = vim.fn.bufadd(...) vim.fn.bufload(buf) vim.bo[buf].modifiable = false", H.path("b.org"))
  local answer = ask("textDocument/rename", 0, 2, { newName = "New" })
  T.eq({ 1, 1 }, { vim.tbl_count(answer[1].changes), #child.notices() })
end)

test("a rename reads the files first if nothing has read them", function()
  H.begin(FILES)
  H.edit("a.org")
  child.lua("require('straps-org.config').generation = function() return -1 end")
  T.eq(false, child.lua("return require('straps-org.index').status().complete"))
  local answer = ask("textDocument/rename", 0, 8, { newName = "New" })
  T.eq({ false, "table" }, { answer[2], type(answer[1]) })
end)

test("no rename while files are still read", function()
  begin({ ["a.org"] = "* A\n[[*A]]" })
  child.lua("local index = require('straps-org.index') _G.wait = index.wait index.wait = function() return false end")
  local answer = ask("textDocument/rename", 0, 2, { newName = "B" })
  child.lua("require('straps-org.index').wait = _G.wait")
  T.eq("not all Org files are read yet. Try again in a moment", answer[2])
end)

test("references of targets and files", function()
  begin({ ["a.org"] = "* H\ntext <<t3>> x <<t4>>\n[[t3]] [[t4]] [[t4]] [[*H]]\n[[file:b.org]]", ["b.org"] = "* Top" })
  child.lua("require('straps-org.index').wait()")
  local function count(row, col) return #ask("textDocument/references", row, col)[1] end
  T.eq({ 1, 2, 1, 1 }, { count(1, 8), count(1, 18), count(0, 2), count(3, 4) })
end)

test("a file that changed on disk is read again before its links change", function()
  begin({ ["a.org"] = "* Aaa", ["b.org"] = "[[file:a.org::*Aaa][d]]" })
  H.put("b.org", "inserted text of some length here\n[[file:a.org::*Aaa][d]]")
  child.lua("vim.api.nvim_win_set_cursor(0, { 1, 3 }) vim.lsp.buf.rename('New')")
  H.settle(300)
  T.eq({ "inserted text of some length here", "[[file:a.org::*New][d]]" }, child.lua("return vim.api.nvim_buf_get_lines(vim.fn.bufnr('b.org'), 0, -1, false)"))
end)

test("the uses in a file that needs a confirmation change with the name", function()
  begin({ ["nvim/a.org"] = "* Old\n[[*Old]]\n#+include: \"a.org::*Old\"", ["b.org"] = "[[file:nvim/a.org::*Old]]", ["nvim/c.org"] = "[[file:a.org::*Old]]" })
  H.edit("nvim/a.org")
  child.lua("vim.env.XDG_CONFIG_HOME = ... require('straps-org.index').wait()", H.folder)
  child.notices()
  local answer = ask("textDocument/rename", 0, 3, { newName = "New" })
  child.lua("vim.lsp.util.apply_workspace_edit(..., 'utf-8')", answer[1])
  T.eq({ "* New\n[[*New]]\n#+include: \"a.org::*New\"", { "Org: 1 link still leads to the old name and could not be changed" }, 2 },
    { child.text(), child.notices(), vim.tbl_count(answer[1].changes) })
end)

test("uses of a CUSTOM_ID are counted", function()
  local _, _, notices = rename("* A\n:PROPERTIES:\n:CUSTOM_ID: one\n:END:\n#+call: f(x=one)\n#+begin_src sh :var d=one\n#+end_src", 2, 14, "two")
  T.eq({ "Org: 2 links still lead to the old name and could not be changed" }, notices)
end)

test("only values that lead to the renamed CUSTOM_ID are counted", function()
  local function count(text, row, new) local _, _, notices = rename(text, row, 14, new) return notices end
  local head = "* A\n:PROPERTIES:\n:CUSTOM_ID: one\n:END:\n"
  local message = { "Org: 1 link still leads to the old name and could not be changed" }
  T.eq(message, count(head .. "#+results: one\n#+call: one()\ntext call_one() and src_sh[:var x=one]{a}", 2, "two"))
  T.eq({}, count(head .. "| 1 |\n#+tblfm: $1=remote(one,@1$1)", 2, "two"))
  T.eq({}, count(head .. "#+call: f(x=one)", 2, "one"))
  T.eq({}, count(head .. "* B\n:PROPERTIES:\n:CUSTOM_ID: one\n:END:\n#+call: f(x=one)", 6, "two"))
  T.eq({}, count(head .. "#+name: one\n| 1 |\n\n#+call: f(x=one)", 2, "two"))
end)
