local T = ...
local format = require("straps-org.format")
local config, parse = require("straps-org.config"), require("straps-org.parse")
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 30)
local child, test = H.child, H.test

local function formatted(text, keys, width)
  H.begin({ ["a.org"] = text })
  H.edit("a.org")
  child.lua("vim.bo.textwidth = ...", width or 20)
  child.keys(keys or "gggqG")
  return child.text()
end

test("paragraphs and items are filled", function()
  T.eq("* A heading that is longer than that\none two three four\nfive six\n\nnext", formatted("* A heading that is longer than that\none two three four five\nsix\n\nnext"))
  T.eq("- [ ] one two three\n      four five\n  1. nested item\n     goes on here", formatted("- [ ] one two three four\n  five\n  1. nested item goes on here"))
  T.eq("#+begin_quote\none two three four\nfive\n#+end_quote", formatted("#+begin_quote\none two three four five\n#+end_quote"))
  T.eq("one\\\\\ntwo three four five\nsix", formatted("one\\\\\ntwo three four five six"))
end)

test("lines of a verse stay", function()
  local verse = "#+begin_verse\none two three four five six\nseven\n#+end_verse"
  T.eq(verse, formatted(verse))
end)

test("a paragraph that would become something else stays", function()
  child.lua([[
    local format = require("straps-org.format")
    _G.fill = format.fill
    format.fill = function() return { "* now a heading" } end
  ]])
  local text = formatted("one two three four five six seven")
  child.lua("require('straps-org.format').fill = _G.fill")
  T.eq("one two three four five six seven", text)
end)

test("links, dates and code stay on one line, and no line becomes something else", function()
  T.eq("see\n[[https://a.b/c][the long name of it]]\nand <2026-01-01 Thu>\n=a b c d= end", formatted("see [[https://a.b/c][the long name of it]] and <2026-01-01 Thu> =a b c d= end"))
  T.eq("aaaa bbbb cccc dddd -\neeee ffff gggg hhhh\niiii 1. jjjj", formatted("aaaa bbbb cccc dddd - eeee ffff gggg hhhh iiii 1. jjjj"))
  local words = { "-", "+", "*", "1.", "a)", "#+x:", "| a", ":a:", "[fn:1]", "#", "\\[", "word", "[[a b][c d]]", "SCHEDULED:", "CLOCK:", "=a b=", "-----", "\\begin{a}", "$$", "é" }
  math.randomseed(7)
  for _ = 1, 400 do
    local text = { "start" }
    for _ = 1, 14 do text[#text + 1] = words[math.random(#words)] end
    local line = table.concat(text, " ")
    local filled = format.fill(line, 24, "", "")
    local outline = parse.outline(filled, config.for_lines(filled))
    T.eq({ line, 1, "paragraph" }, { table.concat(filled, " "), #parse.section(outline, nil).elements, parse.section(outline, nil).elements[1].type })
  end
end)

test("tables are aligned, clock totals counted, code is left alone", function()
  local code = "#+begin_src lua\nlocal a = 1 + 2 + 3 + 4 + 5 + 6\nb\n#+end_src\n: fixed width text that is long"
  T.eq(code, formatted(code))
  T.eq("| a   | b |\n|-----+---|\n| ccc | d |", formatted("|a|b|\n|-\n|ccc|d|"))
  T.eq("* A\nCLOCK: [2026-01-01 Thu 10:00]--[2026-01-01 Thu 11:30] =>  1:30", formatted("* A\nCLOCK: [2026-01-01 Thu 10:00]--[2026-01-01 Thu 11:30] =>  0:10"))
end)

test("one paragraph, one undo, and typing past the width", function()
  T.eq("one two\nthree\n\nfour five six", formatted("one two three\n\nfour five six", "gqap", 10))
  child.keys("u")
  T.eq("one two three\n\nfour five six", child.text())
  T.eq("one two\nthree", formatted("one", "A two three<Esc>", 10))
end)

test("forced breaks, drawers and descriptions", function()
  T.eq("aaaa bbbb cccc\nddd\\\\ eeee ffff", formatted("aaaa bbbb cccc ddd\\\\ eeee ffff"))
  local drawer = "* A\n:LOGBOOK:\n- Note taken on [2026-01-01 Thu 10:00] \\\\\n  one two three four five six\n:END:"
  T.eq(drawer, formatted(drawer))
  T.eq("- aaaa bbbb cccc :: desc\n  here is long", formatted("- aaaa bbbb cccc :: desc here is long"))
end)

test("many paragraphs at once", function()
  local before, after = {}, {}
  for index = 1, 200 do
    vim.list_extend(before, { "word " .. index .. " and more", "" })
    vim.list_extend(after, { "word " .. index .. " and", "more", "" })
  end
  T.eq(table.concat(after, "\n"), formatted(table.concat(before, "\n"), nil, 12))
end)

test("dates, links and code stay whole at every depth, with their spaces", function()
  T.eq("*see you on\n<2026-01-01 Thu 10:00> there*", formatted("*see you on <2026-01-01 Thu 10:00> there*", "gqq", 30))
  T.eq("/see\n[[file:my file.org][the long text]]\nnow/", formatted("/see [[file:my file.org][the long text]] now/", "gqq", 14))
  local odd = "a =x  y= [[file:a  b.org][t  u]] ~c   d~ {{{m(a,  b)}}}"
  T.eq(odd, formatted(odd:gsub("^a ", "a   "), "gqq", 80))
  T.eq({ "one\ntwo\nthree", { 3, 0 } }, { formatted("one two three", "gqq", 5), child.cursor() })
end)

test("gw formats like gq and stays in place", function()
  T.eq("one two\nthree\n** B\n| a |", formatted("one two three\n** B\n|a|", "ggwgwG", 10))
  T.eq({ 1, 4 }, child.cursor())
  T.eq("one two\nthree\n\nfour five six", formatted("one two three\n\nfour five six", "gww", 10))
  T.eq("one two\nthree", formatted("one two three", "gwgw", 10))
  formatted("one two three\n\nfour five six\nx", "gwap", 10)
  child.keys("G.")
  T.eq({ "one two\nthree\n\nfour five\nsix x", 3 }, { child.text(), child.cursor()[1] })
end)

test("typing past the width breaks text only", function()
  for _, line in ipairs({ "* A heading", "#+title: one", ": fixed" }) do
    local text = formatted(line, "A bbbb cccc dddd<Esc>", 12)
    T.eq(line .. " bbbb cccc dddd", text)
  end
  T.eq("#+begin_src c\nint a b c d e f\n#+end_src", formatted("#+begin_src c\nint\n#+end_src", "jA a b c d e f<Esc>", 8))
  T.eq("- one two\n  three four", formatted("- one", "A two three four<Esc>", 12))
  T.eq("see\n[[a b c d][e f]]\nx", formatted("see [[a b c d][e f]]", "A x<Esc>", 12))
  local text = formatted("one two six", "wiaa bb cc <Esc>", 11)
  T.eq("one aa bb\ncc two six", text)
  T.eq({ 2, 2 }, child.cursor())
end)
