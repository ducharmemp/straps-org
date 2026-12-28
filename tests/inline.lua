local T = ...
local inline = require("straps-org.inline")

local function show(text)
  local function walk(nodes)
    return vim.tbl_map(function(node)
      local out = node.type .. " " .. text:sub(node.first + 1, node.last)
      return node.children and #node.children > 0 and { out, walk(node.children) } or out
    end, nodes)
  end
  return walk(inline.parse(text))
end
local function one(text) return inline.parse(text)[1] end

T.test("emphasis needs the right neighbours", function()
  T.eq({ "bold *a b*", "code ~x*y~", "strike +c+" }, show("*a b* ~x*y~ +c+."))
  T.eq({}, show("2*3*4 * a* a*b *c"))
  T.eq({ { "italic /a *b* c/", { "bold *b*" } } }, show("/a *b* c/"))
  T.eq({ "verbatim =*b*=" }, show("=*b*="))
  T.eq({ "bold *a\nb*" }, show("*a\nb*"))
end)

T.test("inner columns leave out the marks", function()
  local node = one("é *bold*")
  T.eq({ 3, 9, 4, 8 }, { node.first, node.last, node.inner_first, node.inner_last })
  node = one("[[a][bc]]")
  T.eq({ 0, 9, 5, 7 }, { node.first, node.last, node.inner_first, node.inner_last })
end)

T.test("links by form and kind", function()
  local function kind(text)
    local node = one(text)
    return { node.format, node.link_type, node.path }
  end
  T.eq({ "bracket", "https", "//a.b/c d" }, kind("[[https://a.b/c d][x]]"))
  T.eq({ "bracket", "heading", "Head" }, kind("[[*Head]]"))
  T.eq({ "bracket", "custom-id", "id" }, kind("[[#id]]"))
  T.eq({ "bracket", "file", "./a.org" }, kind("[[./a.org]]"))
  T.eq({ "bracket", "coderef", "ref" }, kind("[[(ref)]]"))
  T.eq({ "bracket", "fuzzy", "a[1]" }, kind("[[a\\[1\\]]]"))
  T.eq({ "angle", "https", "//a b" }, kind("<https://a b>"))
  T.eq({ "plain", "https", "//a.b/c_(d)" }, kind("(https://a.b/c_(d))."))
  T.eq({}, show("xhttps://a.b unknown:thing"))
end)

T.test("backslashes in a link count only before a bracket or its end", function()
  T.eq({ "a \\\\ b", "a\\\\b.org", "a]b", "a\\" }, vim.tbl_map(function(text) return one(text).raw_link end, {
    "[[a \\\\ b]]", "[[a\\\\b.org]]", "[[a\\]b]]", "[[a\\\\]]",
  }))
end)

T.test("a link inside a link description stays text", function() T.eq({ { "link [[a][*b* https://c.d]]", { "bold *b*" } } }, show("[[a][*b* https://c.d]]")) end)

T.test("footnotes, cookies, targets and dates", function()
  T.eq({ "footnote [fn:1]", "cookie [1/3]", "cookie [%]", "target <<t>>", "radio <<<r>>>", "timestamp <2026-01-05 Mon>--<2026-01-06 Tue>" },
    show("[fn:1] [1/3] [%] <<t>> <<<r>>> <2026-01-05 Mon>--<2026-01-06 Tue>"))
  T.eq({ { "footnote [fn::a [b] *c*]", { "bold *c*" } } }, show("[fn::a [b] *c*]"))
  T.eq({ "name", nil }, { one("[fn:name:x]").label, one("[fn::x]").label })
  T.eq(6, one("<2026-01-06 Tue>").date.day)
end)

T.test("symbols, commands and formulas", function()
  T.eq({ "α", "½" }, { one("\\alpha{}").symbol, one("\\frac12").symbol })
  T.eq({ "entity \\alpha", "command \\foo[a]{b}", "latex \\(x\\)", "latex $y$" }, show("\\alpha[x] \\foo[a]{b} \\(x\\) $y$"))
  T.eq({}, show("costs $5 or $6"))
end)

T.test("sub and superscript", function()
  T.eq({ "subscript _1", "superscript ^{a b}", "subscript _(c)" }, show("x_1 x^{a b} x_(c)"))
  T.eq({ "underline _u_" }, show("(_u_)"))
end)

T.test("macros, snippets, code and calls", function()
  T.eq({ "macro {{{m(a, b)}}}", "snippet @@html:<b>@@", "source src_sh[:x 1]{echo {a}}", "call call_f[a](b)[c]", "break \\\\" },
    show("{{{m(a, b)}}} @@html:<b>@@ src_sh[:x 1]{echo {a}} call_f[a](b)[c] \\\\"))
  local node = one("src_sh[:x 1]{echo}")
  T.eq({ "sh", ":x 1", "echo" }, { node.language, node.headers, node.value })
  T.eq({ "m", "a, b" }, { one("{{{m(a, b)}}}").name, one("{{{m(a, b)}}}").args })
end)

T.test("an unclosed bracket does not hide a later pair", function() T.eq({ "call call_f(x)", "footnote [fn::b]" }, show("call_f(x)[ [fn::b]")) end)

T.test("marks and formulas that do not close, and the end of a web address", function()
  T.eq({}, show("*a*b $ a$ $a $"))
  T.eq({ "link https://a.b/c" }, show("https://a.b/c, x"))
  T.eq({ true, false }, { one("x_{a}").braces, one("x_(a)").braces })
end)

T.test("spaces, quotes and letters outside ASCII", function()
  T.eq({ "bold *b*" }, show("a\226\128\139*b*\226\128\139c"))
  T.eq({ "bold *b*" }, show("*b*\194\160x"))
  T.eq({ "link https://a.b/c" }, show("“https://a.b/c”"))
  T.eq({ "link https://a.b/c" }, show("日https://a.b/c。"))
  T.eq({ "link https://a.b/ü" }, show("https://a.b/ü…"))
  T.eq({}, show("éhttps://a.b file:é é*b*"))
  T.eq({ "latex $a$", "subscript _é", "entity \\alpha" }, show("$a$” x_é” \\alpha”"))
end)

T.test("a title has no line break and a cell has no code", function()
  T.eq({ 1, 0 }, { #inline.parse("a\\\\"), #inline.parse("a\\\\", "title") })
  T.eq({ "subscript" }, vim.tbl_map(function(node) return node.type end, inline.parse("src_a{b} [1/2]", "cell")))
  T.eq(false, (pcall(inline.parse, "a", "other")))
end)

T.test("what a radio target can hold, and its columns", function()
  local text = "<<<a *b* https://c.d [1/2] [fn:1]>>>"
  T.eq({ { "radio " .. text, { "bold *b*" } } }, show(text))
  local node = one("<<<abc>>>")
  T.eq({ 3, 6, "abc" }, { node.inner_first, node.inner_last, node.name })
end)

T.test("values of the smaller objects", function()
  T.eq({ "1/3", "t", "html", "<b>", "f", "1", "https://a b" }, {
    one("[1/3]").value, one("<<t>>").name, one("@@html:<b>@@").backend, one("@@html:<b>@@").value, one("call_f(x)").name, one("[fn:1]").label,
    one("[[https://a\n  b]]").raw_link,
  })
  T.eq({ 3, 9, 3 }, { one("x_{ab} y").inner_first, one("a <2026-01-05 Mon>").date.first + 7, one("a x_b").first })
  T.eq({ 4, 5 }, { one("a x_b").inner_first, one("a x_b").inner_last })
end)

T.test("spaces written as a symbol, the first of two meanings, and a soft hyphen", function()
  T.eq({ "°", "⊃", "\194\173", 2 }, { one("\\deg").symbol, one("\\sup").symbol, one("\\shy").symbol, vim.fn.strchars(one("a\\_  b").symbol) })
end)

T.test("symbols keep their LaTeX meaning, and LaTeX commands with an argument are not symbols", function()
  T.eq({ "~", "∘", "✓", "*", "•", "≤", "⊙", "sin", "\194\160" }, vim.tbl_map(function(name) return one("\\" .. name).symbol end, {
    "tilde", "circ", "check", "ast", "bullet", "leq", "odot", "sin", "nbsp",
  }))
  T.eq({ "command \\hat{x}", "command \\part{x}", "command \\hspace{x}", "command \\c{x}" }, show("\\hat{x} \\part{x} \\hspace{x} \\c{x}"))
end)

T.test("offsets become rows and columns", function()
  local at = inline.positions("ab\n\ncd")
  T.eq({ { 0, 0 }, { 0, 2 }, { 1, 0 }, { 2, 0 }, { 2, 2 } }, { { at(0) }, { at(2) }, { at(3) }, { at(4) }, { at(6) } })
end)

T.test("nesting beyond the limit stops without an error", function() T.eq(1, #inline.parse(("x_{"):rep(20000) .. ("}"):rep(20000))) end)

T.test("no subscript after a space of any kind", function() T.eq({}, show("a _b a\194\160_b")) end)

T.test("a tilde alone is a file", function() T.eq({ "file", "file", "fuzzy" }, { one("[[~]]").link_type, one("[[~/a]]").link_type, one("[[~a]]").link_type }) end)

T.test("a citation is one object with its keys", function()
  local inline = require("straps-org.inline")
  local nodes = inline.parse("a [cite/t:see @a p. 1; *b* @b-c [x]] *c*")
  T.eq({ "citation", "t", { "a", "b-c" }, 2, 36, "bold" }, { nodes[1].type, nodes[1].style, nodes[1].keys, nodes[1].first, nodes[1].last, nodes[2].type })
  T.eq(nil, nodes[1].children)
  T.eq("citation", inline.parse("[cite:@k]", "cell")[1].type)
  T.eq(2, #inline.parse("[cite: a] [cite:@k] [cite: b] [cite:@l]"))
  T.eq({ {}, {} }, { inline.parse("[cite: no key]"), inline.parse("[CITE:@k]") })
end)
