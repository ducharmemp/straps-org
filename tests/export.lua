local T = ...
local export, config = require("straps-org.export"), require("straps-org.config")
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 40)
local child, test = H.child, H.test
local folder = vim.fn.tempname()
vim.fn.mkdir(folder, "p")
local real_confirm, real_uis = vim.fn.confirm, vim.api.nvim_list_uis
local function is_trust(question) return question:find("LaTeX will process the text of", 1, true) ~= nil end
vim.fn.confirm = function(question) return is_trust(question) and 1 or error("a question too many: " .. question) end
vim.api.nvim_list_uis = function() return { {} } end

local function setup(options)
  config.setup(vim.tbl_extend("force", { files = { folder }, notebooks = folder .. "/books", notes = folder .. "/notes.org" }, options or {}))
end

local function made(format, text, name)
  local out, doc = export.text(vim.split(text, "\n", { plain = true }), folder .. "/" .. (name or "a.org"), format)
  return out, doc
end

local function body(text)
  local html = made("html", "#+options: toc:nil num:nil title:nil author:nil date:nil\n" .. text)
  return vim.trim(html:match("<main>(.-)</main>") or html:match("<body[^>]*>(.*)</body>"))
end

local function has(text, ...)
  for _, part in ipairs({ ... }) do if not text:find(part, 1, true) then error(("%s\n--- is not in ---\n%s"):format(part, text), 2) end end
end

local function lacks(text, ...)
  for _, part in ipairs({ ... }) do if text:find(part, 1, true) then error(("%s\n--- is in ---\n%s"):format(part, text), 2) end end
end

local function put(name, text) vim.fn.writefile(vim.split(text, "\n", { plain = true }), folder .. "/" .. name) end

local function refused(run)
  local ok, problem = pcall(run)
  T.eq({ false, "table" }, { ok, type(problem) })
  return problem.message
end

T.test("HTML escapes every text and refuses links that run code", function()
  setup()
  local bad = '<script>alert(1)</script>'
  local html = made("html", table.concat({ "#+title: " .. bad, "#+author: " .. bad, "* " .. bad .. " :t:", bad .. ' "q" & =' .. bad .. "= ~" .. bad .. "~",
    "[[https://a.b/\"onclick=x][" .. bad .. "]] [[javascript:alert(1)][go]] [[data:text/html,x][d]]", "| " .. bad .. " |", "#+begin_src " .. bad, bad, "#+end_src",
    ": " .. bad, "#+caption: " .. bad, "[[file:x.png]]", "#+begin_example", bad, "#+end_example", "- " .. bad .. " :: " .. bad, "a[fn:1]", "", "[fn:1] " .. bad }, "\n"))
  lacks(html, "<script", 'href="javascript', 'href="data', '"onclick=x"')
  has(html, "&lt;script&gt;")
end)

T.test("HTML of the common elements", function()
  setup()
  has(body("*b* /i/ _u_ +s+ =v= ~c~ a^2 b_{x}"), "<strong>b</strong>", "<em>i</em>", "<code>c</code>", "<sup>2</sup>", "<sub>x</sub>")
  has(body("- [X] a\n- [ ] b\n  1. c"), "<ul", "<ol", "a", "b", "c")
  has(body("| a | b |\n|---+---|\n| 1 | 2 |"), "<th", "<td", "1")
  has(made("html", "text[fn:1] and [fn::in it]\n\n[fn:1] The *note*."), "The <strong>note</strong>", "in it")
  has(body("#+begin_quote\nq\n#+end_quote\n#+begin_verse\n a\n#+end_verse\n-----"), "<blockquote", "<hr")
  has(body("a -- b --- c ... \\alpha"), "–", "—", "…", "α")
  has(body("* One\n:PROPERTIES:\n:CUSTOM_ID: here\n:END:\n[[#here][there]] [[*One]]"), 'id="here"', 'href="#here"')
end)

T.test("options choose what is written", function()
  setup()
  local text = "* TODO [#A] One :x:\nSCHEDULED: <2026-01-01 Thu>\n:NOTE:\nin drawer\n:END:\na -- b\n* COMMENT hidden\n* Gone :noexport:\n* DONE Two"
  local usual = made("md", text)
  has(usual, "One", "TODO", "in drawer", "–", "Two")
  lacks(usual, "hidden", "Gone", "2026-01-01")
  local other = made("md", "#+options: todo:nil tags:nil d:nil -:nil p:t pri:t\n" .. text)
  has(other, "a -- b", "2026-01-01", "A")
  lacks(other, "TODO", "in drawer")
  lacks(made("md", "#+options: tasks:todo\n" .. text), "Two")
  local chosen = made("md", "#+select_tags: x\n" .. text)
  has(chosen, "One")
  lacks(chosen, "Two")
  setup({ export = { options = { todo = false }, author = "Someone" } })
  lacks(made("md", text), "TODO")
  has(made("md", "#+options: todo:t\n" .. text), "TODO", "Someone")
end)

T.test("includes, macros and their limits", function()
  setup()
  put("part.org", "* Part\nin the part\n* Other\nno")
  put("code.lua", "one\ntwo\nthree")
  put("loop.org", "#+include: loop.org")
  local text = made("md", '* A\n#+include: "part.org::*Part" :minlevel 2\n#+include: code.lua src lua :lines 2-3\n#+macro: hi Hello $1, $2\n{{{hi(you\\, there,x)}}} {{{input-file}}}')
  has(text, "in the part", "```lua\ntwo\n```", "Hello you, there, x a.org")
  lacks(text, "Other", "three")
  has(refused(function() made("md", "#+include: loop.org") end), "include each other")
  has(refused(function() made("md", "#+include: missing.org") end), "missing.org")
  has(refused(function() made("md", "#+macro: e (eval (delete-file \"x\"))\n{{{e}}}") end), "not run")
  local laughs = { "#+macro: a0 haha" }
  for level = 1, 40 do laughs[#laughs + 1] = ("#+macro: a%d {{{a%d}}}{{{a%d}}}"):format(level, level - 1, level - 1) end
  laughs[#laughs + 1] = "{{{a40}}}"
  local started = vim.uv.hrtime()
  pcall(made, "md", table.concat(laughs, "\n"))
  T.eq(true, (vim.uv.hrtime() - started) / 1e9 < 2)
end)

T.test("Markdown and plain text", function()
  setup()
  local text = "#+title: T\n#+options: toc:nil num:nil\n* One\n*b* =c= [[https://a.b][l]] 1*2_3\n- [ ] x\n| a | b |\n|---+---|\n| 1|2 | 3 |\n#+begin_src lua\nx = 1\n#+end_src"
  local md = made("md", text)
  has(md, "# One", "**b**", "`c`", "[l](https://a.b)", "- [ ] x", "```lua\nx = 1\n```", "| a")
  local plain = made("txt", text)
  has(plain, "One", "x = 1", "https://a.b")
  lacks(plain, "[[", "#+")
end)

local function run_pandoc(name, text)
  put(name .. ".org", text)
  local target, problem
  export.file({ lines = vim.split(text, "\n", { plain = true }), path = folder .. "/" .. name .. ".org", format = "docx" },
    function(...) target, problem = ... end)
  vim.wait(20000, function() return target or problem end)
  T.eq(nil, problem)
  return target
end

local function answering(answers, run)
  local real, asked = vim.fn.confirm, {}
  vim.fn.confirm = function(question, _, default)
    if is_trust(question) then return 1 end
    asked[#asked + 1] = question
    if question:find("LaTeX", 1, true) then T.eq(3, default) end
    return table.remove(answers, 1) or error("a question too many: " .. question)
  end
  local ok, problem = pcall(run)
  vim.fn.confirm = real
  if not ok then error(problem, 0) end
  return asked
end

local function program(...)
  local path = vim.fn.tempname()
  vim.fn.writefile({ "#!/bin/sh", ... }, path)
  vim.fn.setfperm(path, "rwxr-xr-x")
  return path
end

local function pdflatex(...)
  local path = vim.fn.tempname() .. "/pdflatex"
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  assert(vim.uv.fs_rename(program(...), path))
  return path
end

T.test("a PDF asks once per file whether the user trusts it", function()
  setup({ export = { pandoc = program("exit 7"), latex = pdflatex("exit 7") } })
  local trust = require("straps-org.trust")
  T.eq(vim.fn.stdpath("state") .. "/straps-org/trusted.json", trust.place())
  local here = folder .. "/trust"
  vim.fn.mkdir(here, "p")
  local top = vim.uv.fs_realpath(here)
  local function write(name, text) vim.fn.writefile(vim.split(text, "\n"), here .. "/" .. name) end
  local function stored() return vim.json.decode(table.concat(vim.fn.readfile(trust.place()), "\n")).files end
  local function export_of(name, answers, format)
    local path, before, asked, target, problem, doc = name == "" and "" or here .. "/" .. name, vim.fn.confirm, {}, nil, nil, nil
    vim.fn.confirm = function(question, choices, default)
      asked[#asked + 1] = question
      if is_trust(question) then T.eq({ "&Make the PDF\n&Cancel", 2 }, { choices, default }) end
      local answer = table.remove(answers, 1) or error("a question too many: " .. question)
      return type(answer) == "function" and answer() or answer
    end
    local lines = vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or { "* A" }
    local ok, trouble = pcall(export.file, { lines = lines, path = path, format = format or "pdf" }, function(...) target, problem, doc = ... end)
    if ok then vim.wait(5000, function() return target or problem end, 5) end
    vim.fn.confirm = before
    T.eq(0, #answers)
    if not ok then problem = trouble.message end
    return asked, problem, doc
  end
  local function started(name, count, ...)
    local asked, problem, doc = export_of(name, { ... })
    has(problem, "code 7")
    T.eq({ name, count }, { name, #asked })
    return asked, doc
  end
  local function trusted_now(name) return vim.list_contains(stored(), top .. "/" .. name) end

  vim.fn.delete(trust.place())
  write("a.org", "* A")
  for _, answer in ipairs({ 2, 0 }) do
    local asked, problem = export_of("a.org", { answer })
    T.eq({ 1, "nothing was written", nil }, { #asked, problem, (vim.uv.fs_stat(trust.place())) })
  end
  for _, format in ipairs({ "tex", "docx", "html", "md", "txt" }) do T.eq({ format, 0 }, { format, #export_of("a.org", {}, format) }) end
  local asked = started("a.org", 1, 1)
  has(asked[1], "the text of this file:\n\n" .. top .. "/a.org\n\n", "from somebody else could contain text that makes LaTeX read files that you can read")
  T.eq({ { top .. "/a.org" }, 384 }, { stored(), bit.band(vim.uv.fs_stat(trust.place()).mode, 511) })
  T.eq({ trust.place() }, vim.fn.glob(vim.fs.dirname(trust.place()) .. "/*", true, true))
  started("a.org", 0)
  write("a.org", "* Changed")
  started("a.org", 0)
  local out = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "--cmd", "set rtp^=" .. vim.fn.fnameescape(vim.o.runtimepath:match("^[^,]+")), "+lua io.stdout:write(#require('straps-org.trust').missing({ '" .. top .. "/a.org', '/other' }))", "+qa" }):wait()
  T.eq("1", out.stdout)

  vim.uv.fs_symlink(here .. "/a.org", here .. "/link.org")
  started("link.org", 0)
  vim.uv.fs_rename(here .. "/a.org", here .. "/b.org")
  vim.uv.fs_unlink(here .. "/link.org")
  started("b.org", 1, 1)

  write("b.org", "#+include: \"part.org\"\n#+include: \"part.org\"\n#+setupfile: set.org\n#+setupfile: gone.org\n* B")
  write("part.org", "#+include: \"deep.txt\" src c\npart")
  write("deep.txt", "deep")
  write("set.org", "#+setupfile: under.org\n#+title: T")
  write("under.org", "#+author: U")
  local before = stored()
  T.eq("nothing was written", select(2, export_of("b.org", { 2 })))
  T.eq(before, stored())
  asked = started("b.org", 1, 1)
  has(asked[1], ("the text of these files:\n\n%s/part.org\n%s/deep.txt\n%s/set.org\n%s/under.org\n\n"):format(top, top, top, top))
  started("b.org", 0)
  write("more.org", "more")
  write("part.org", "#+include: \"more.org\"")
  asked = started("b.org", 1, 1)
  has(asked[1], "the text of this file:\n\n" .. top .. "/more.org\n\n")
  started("b.org", 0)

  write("c.org", "* C")
  started("c.org", 1, function()
    T.eq(nil, trust.add({ "/of/the/other" }))
    return 1
  end)
  T.eq({ true, true, true }, { trusted_now("c.org"), trusted_now("b.org"), vim.list_contains(stored(), "/of/the/other") })

  for _ = 1, 2 do has(started("new.org", 1, 1)[1], top .. "/new.org\n") end
  for _ = 1, 2 do has(export_of("", { 2 })[1], "text without a file") end
  T.eq(false, trusted_now("new.org"))
  write("odd\n\226\128\174.org", "x")
  has(export_of("odd\n\226\128\174.org", { 2 })[1], "odd^@<202e>.org")

  vim.api.nvim_list_uis = function() return {} end
  write("d.org", "* D")
  local answered, problem = export_of("d.org", {})
  T.eq({ 0, "a PDF needs your answer to a question first, and there is no window to ask it in, so nothing was written. Make the PDF once in a Neovim with a window" }, { #answered, problem })
  started("c.org", 0)
  vim.api.nvim_list_uis = function() return { {} } end

  for _, bytes in ipairs({ "{", "[]", '{"files":{"a":"b"}}', '{"files":["' .. top .. '/c.org",1]}', "" }) do
    vim.fn.writefile({ bytes }, trust.place(), "b")
    asked, problem = export_of("c.org", { 2 })
    has(asked[1], "cannot be read, so no file is trusted")
    T.eq(bytes, table.concat(vim.fn.readfile(trust.place(), "b"), "\n"))
  end
  local function beside() return vim.fn.glob(vim.fs.dirname(trust.place()) .. "/*", true, true) end
  local kept = {}
  for at, bytes in ipairs({ "{", "[]" }) do
    vim.fn.writefile({ bytes }, trust.place(), "b")
    local doc = select(2, started("c.org", 1, 1))
    local name = doc.problems[1]:match("^the list of trusted files could not be read, so it is kept as (.-/trusted%.json%.broken%-[%d-]+) and a new list is started$")
    T.eq({ 1, bytes }, { #doc.problems, table.concat(vim.fn.readfile(name, "b"), "\n") })
    kept[name] = true
    T.eq({ at, { top .. "/c.org" } }, { vim.tbl_count(kept), stored() })
    started("c.org", 0)
  end
  for name in pairs(kept) do vim.fn.delete(name) end
  T.eq({ trust.place() }, beside())
  local where = vim.fs.dirname(trust.place())
  T.eq(448, bit.band(vim.uv.fs_stat(where).mode, 511))
  write("e.org", "* E")
  vim.uv.fs_chmod(where, 320)
  local ENDS = ("the list of trusted files %s cannot be %%s, so your answer counts only until Neovim ends"):format(trust.place())
  T.eq({ ENDS:format("written") }, select(2, started("e.org", 1, 1)).problems)
  T.eq({}, select(2, started("e.org", 0)).problems)
  T.eq({ { top .. "/c.org" }, { trust.place() } }, { stored(), beside() })
  vim.uv.fs_chmod(trust.place(), 0)
  write("f.org", "* F")
  T.eq({ ENDS:format("read or renamed") }, select(2, started("f.org", 1, 1)).problems)
  T.eq({}, select(2, started("f.org", 0)).problems)
  vim.uv.fs_chmod(where, 448)
  vim.uv.fs_chmod(trust.place(), 384)
  vim.fn.delete(trust.place())
  vim.fn.mkdir(top .. "/folder.org")
  started("folder.org", 1, 1)
  started("folder.org", 1, 1)
  T.eq(nil, vim.uv.fs_stat(trust.place()))

  write("own.org", "* A\n#+latex: \\mbox{x}")
  asked = started("own.org", 2, 1, 1)
  T.eq({ true, false }, { is_trust(asked[1]), is_trust(asked[2]) })
  has(asked[2], "holds its own LaTeX code")
  write("own.org", "* A\n#+latex: \\mbox{y}")
  T.eq({ 1, "nothing was written" }, { #export_of("own.org", { 3 }), select(2, export_of("own.org", { 3 })) })
  vim.fn.delete(trust.place())
end)

local function latex_with(path, text)
  local place, result = vim.fn.tempname(), nil
  vim.fn.mkdir(place, "p")
  vim.fn.writefile({}, place .. "/foreign.cls")
  require("straps-org.latex").make({ program = path, folder = place, text = text or "T", images = {} }, function(made) result = made end)
  vim.wait(8000, function() return result end, 10)
  return result, place
end

T.test("a half done item keeps its mark, and wide parts print whole", function()
  local html = made("html", "- [-] half\n- [ ] open")
  has(html, '<li class="box">[-] half</li>', '<input type="checkbox" disabled> open', ".wide { overflow: visible; }", "h5, h6 { break-after: avoid; }")
  has(made("md", "- [-] half\n- [ ] open"), "- [-] half", "- [ ] open")
end)

T.test("LaTeX gets no search paths of the user and makes no fonts, and its first message is shown", function()
  local before = vim.env.TEXINPUTS
  vim.env.TEXINPUTS = "/mine//:"
  local result = latex_with(program('echo "This is pdfTeX"', 'echo "[$TEXINPUTS] $MKTEXTFM$MKTEXPK$MKTEXMF$MKTEXTEX $openin_any$openout_any [$HOME] $*"', "exit 1"))
  vim.env.TEXINPUTS = before
  T.eq(("LaTeX made no PDF: [] 0000 pp [%s] -no-shell-escape -interaction=batchmode -file-line-error made.tex"):format(vim.env.HOME), result.problem)
end)

T.test("each pass gets the prepared text, and a first pass starts without files of others", function()
  local seen = vim.fn.tempname()
  local result = latex_with(program("cat made.tex >> " .. seen, "ls foreign.cls article.cls made.aux >> " .. seen .. " 2>/dev/null",
    "echo changed > made.tex", "touch article.cls made.aux",
    "echo '! ignored error: Infinite glue shrinkage found in box being split [1' > made.log", "printf '%%PDF-1 %%%%EOF' > made.pdf"), "TEXT\n")
  T.eq({ { "TEXT", "TEXT", "article.cls", "made.aux" }, "%PDF-1 %%EOF", {} }, { vim.fn.readfile(seen), result.bytes, result.found })
end)

local function child_ends(place)
  local child = tonumber(vim.fn.readfile(place .. "/child")[1])
  return vim.wait(2000, function() return not vim.uv.kill(child, 0) end, 10)
end

T.test("a LaTeX that hangs, writes without end or crashes is ended with its children", function()
  local limits = require("straps-org.latex").limits
  local before = vim.deepcopy(limits)
  limits.seconds, limits.bytes = 1, 100000
  local started = vim.uv.hrtime()
  local result, place = latex_with(program("sleep 30 &", "echo $! > child", "sleep 30"))
  local took = (vim.uv.hrtime() - started) / 1e9
  local filled = latex_with(program("head -c 200000 /dev/zero > big", "sleep 30"))
  limits.seconds, limits.bytes = before.seconds, before.bytes
  T.eq({ "the export did not finish in 1 seconds", true, true }, { result.problem, took < 4, child_ends(place) })
  T.eq("LaTeX wrote too much, so it was stopped", filled.problem)
  T.eq("LaTeX was ended by the signal 9", latex_with(program("kill -9 $$")).problem)
  result, place = latex_with(program("sleep 30 &", "echo $! > child", "exit 1"))
  T.eq(true, child_ends(place))
end)

T.test("a pandoc that is killed leaves the old file", function()
  setup({ export = { pandoc = program('for last; do :; done', "echo part > $last", "kill -9 $$") } })
  put("kept.docx", "old")
  local target, problem
  answering({ 1 }, function()
    export.file({ lines = { "a" }, path = folder .. "/kept.org", format = "docx" }, function(...) target, problem = ... end)
  end)
  vim.wait(5000, function() return target or problem end, 10)
  T.eq({ nil, true, "old" }, { target, problem:find("was ended by the signal 9", 1, true) ~= nil, vim.fn.readfile(folder .. "/kept.docx")[1] })
end)

local function pdf_of(name, text)
  local target, problem, doc
  export.file({ lines = vim.split(text, "\n", { plain = true }), path = folder .. "/" .. name .. ".org", format = "pdf" },
    function(...) target, problem, doc = ... end)
  vim.wait(30000, function() return target or problem end, 10)
  return target, problem, doc and doc.problems
end

T.test("a missing program is named, and only programs that keep files apart are taken", function()
  setup({ export = { pandoc = "/none/pandoc", latex = "/none/pdflatex" } })
  local ok, problem = pcall(pdf_of, "m", "a")
  T.eq(false, ok)
  has(problem.message, "PDF needs pandoc and pdflatex", "https://pandoc.org/installing.html", "https://www.latex-project.org/get/",
    "the option export.pandoc names /none/pandoc, which is not a program, the option export.latex names /none/pdflatex")
  T.eq({ "the option export.pandoc names /none/pandoc, which is not a program", nil }, { export.programs()[1].wrong, nil })
  local seen = {}
  for _, each in ipairs(export.formats()) do seen[each.name] = each.about .. (each.missing and " !" or "") end
  has(seen.pdf, "needs pandoc and pdflatex !")
  has(seen.docx, "needs pandoc !")
  lacks(seen.html, "needs")
  T.eq({ false, false }, { (pcall(setup, { export = { latex = "lualatex" } })), (pcall(setup, { export = { pandoc = "" } })) })
end)

T.test("an old pandoc is named", function()
  local old = vim.fn.tempname()
  vim.fn.writefile({ "#!/bin/sh", "echo 'Unknown option --sandbox.' >&2", "exit 6" }, old)
  vim.fn.setfperm(old, "rwxr-xr-x")
  setup({ export = { pandoc = old } })
  local problem
  export.file({ lines = { "a" }, path = folder .. "/old.org", format = "docx" }, function(_, why) problem = why end)
  vim.wait(5000, function() return problem end, 10)
  has(problem, "too old", "--sandbox")
  has(export.programs()[1].trouble, "too old")
end)

local ASKING = {
  "\\input{x}", "\\begin{pdfobj}x\\end{pdfobj}", "\\csname input\\endcsname x", "\\^^69nput x", "a^^5cinput x", "a % b", "#1", "\\def\\a{x}", "\\let\\a\\b", "\\gdef\\a{x}",
  "\\newcommand{\\a}{x}", "\\renewcommand\\frac{x}", "\\catcode96=0", "\\font\\q=cmr10", "\\openin5=x", "\\newread\\r", "\\immediate\\openout5=x", "\\write16{x}", "\\special{x}",
  "\\pdfannot{x}", "\\pdfpageattr{x}", "\\pdfliteral{x}", "\\pdfximage{x}", "\\includegraphics{x}", "\\text{\\input x}", "\\mbox{\\openin5=x}",
  "\\operatorname{\\input x}", "\\begin{array}{>{\\input x}l}x\\end{array}", "\\begin{filecontents}x\\end{filecontents}", "\\begin{verbatim}x\\end{verbatim}",
  "\\begin {pdfobj}x", "\\begin%\n{pdfobj}", "\\begin\\input", "\\end{input}", "\\@input x", "\\expandafter\\a", "\\scantokens{x}", "\\loop x\\repeat",
  "\\uppercase{x}", "\\lowercase{x}", "\\usepackage{x}", "\\color{\\input}", "\\char92", "\\message{x}", "\\typeout{x}", "\\url{x}", "\\href{x}{y}", "\\copy0", "\\divide2",
  "\\begin{align}\\begin{pdfobj}\\end{align}", "\\usefont{T1}{x}{m}{n}", "\\DeclareMathOperator{\\a}{x}", "\\nosuch", "\\the\\x", "\\ifx ab", "a\1b", "\\é",
}

T.test("only known commands and environments make a harmless formula", function()
  local is_known = require("straps-org.formula").is_known
  for _, text in ipairs(ASKING) do T.eq({ text, false }, { text, is_known(text) }) end
  for _, text in ipairs({ "", "a+b", "\\alpha_1^{2}", "\\\\[2pt]", "\\{x\\}\\,\\;\\!\\:\\ \\|\\%\\#\\&\\$\\_", "\\begin{align*}a\\end{align*}", "\\color{red!50}x", "α ≤ é",
    "\\begin{array}{c|c@{\\quad}r}\\hline\\end{array}", "\\left.\\frac ab\\right|_0", "\\sin\n\\cos" }) do T.eq({ text, true }, { text, is_known(text) }) end
end)

local function as_pdf(text)
  local doc = export.read(vim.split(text, "\n", { plain = true }), folder .. "/direct.org")
  doc.broken = {}
  export.place(doc, folder .. "/direct.pdf")
  return require("straps-org.document").write(doc, require("straps-org.pandoc").for_format("pdf", doc)), doc
end

T.test("long code lines are cut, use up their text and keep all of it", function()
  setup()
  local real, rounds = vim.fn.strcharpart, 0
  vim.fn.strcharpart = function(...)
    rounds = rounds + 1
    if rounds > 3000 then error("the cutting does not end", 0) end
    return real(...)
  end
  local ok, trouble = pcall(function()
    local back = require("straps-org.pandoc").for_format("pdf", { broken = {}, lines = {}, options = {} })
    local function check(line, name)
      rounds = 0
      local made = vim.split(back.code("x", { line }, {}), "\n")
      table.remove(made)
      table.remove(made, 1)
      for _, each in ipairs(made) do T.eq({ name, each, true }, { name, each, vim.fn.strdisplaywidth(each) <= 62 }) end
      T.eq({ name, (line:gsub("%s", "")) }, { name, (table.concat(made):gsub("↪", ""):gsub("%s", "")) })
    end
    for _, word in ipairs({ ("x"):rep(150), 'url = "https://example.org/' .. ("y"):rep(60) .. '", 1; two ' .. ("é漢"):rep(40), "short" }) do
      for indent = 0, 80 do check((" "):rep(indent) .. word, "spaces " .. indent) end
      for indent = 0, 25 do check(("\t"):rep(indent) .. word .. "\tx", "tabs " .. indent) end
    end
    check("e\204\129" .. ("e\204\129"):rep(100), "accents")
    check("", "empty")
  end)
  vim.fn.strcharpart = real
  if not ok then error(trouble, 0) end
end)

T.test("text, images and code for a PDF", function()
  setup()
  put("good.png", "\137PNG\r\n\26\n")
  local text, doc = as_pdf("#+attr_latex: :width 5cm\n[[file:good.png]]\n\n#+attr_latex: :width .5\\textwidth :height 2 cm\n[[file:good.png]]\n\n"
    .. "#+caption: CAPT\n[[https://a.b/x.png]]\n\n\\TeX x\\_ y C:\\TeX\\bin \\d+ \\zz\n#+begin_src c\n\\newcommand{\\zz}{x}\n#+end_src")
  has(text, "{width=5cm}", "{width=50% height=2cm}", "`\\TeX{}`{=latex} x\226\128\130y C:\\\\TeX\\\\bin \\\\d", " \\\\zz\n")
  T.eq({ 1, {} }, { select(2, text:gsub("CAPT", "")), doc.own_code })
  text, doc = as_pdf("#+latex_header: \\def\\zz{x}\na \\zz and \\pause b")
  has(text, "`\\zz`{=latex} and \\\\pause b")
  doc = export.read({ "\\begin{equation}", "\\input{x}", "\\end{equation}", "and $\\input{y}$", "- [-] half" }, folder .. "/left.org")
  doc.broken, doc.leaves_code = {}, true
  export.place(doc, folder .. "/left.pdf")
  text = require("straps-org.document").write(doc, require("straps-org.pandoc").for_format("pdf", doc))
  T.eq({ 2, 0 }, { #doc.own_code, #doc.formulas })
  has(text, "```\n\\begin{equation}\n\\input{x}", "and \\$\\\\input\\{y}\\$")
  T.eq(1, select(2, text:gsub("%[%-%]", "")))
  local back = require("straps-org.pandoc").for_format("pdf", { broken = {}, lines = {}, options = {}, has_columns = true })
  for _, line in ipairs(vim.split(back.code("x", { ("word "):rep(30) }, {}), "\n")) do T.eq(true, vim.fn.strdisplaywidth(line) <= 32) end
  T.eq(false, back.code("x", { (" "):rep(80) .. "x" }, {}):find("\n%s*\n") ~= nil)
end)

T.test("an error in the output of LaTeX is reported", function()
  local real = vim.split
  local path = program("exit 0")
  vim.split = function() error("odd", 0) end
  local ok, result = pcall(latex_with, path)
  vim.split = real
  T.eq({ true, "the output of LaTeX cannot be read: odd" }, { ok, result.problem })
end)

T.test("a table keeps its wrapped columns when one word is long", function()
  setup()
  local sentence = ("some words "):rep(12)
  local text, doc = as_pdf("| " .. sentence .. " | " .. ("a"):rep(100) .. " |\n\n| x | $" .. ("\\alpha"):rep(9) .. "$ |")
  T.eq({ 1, 2 }, { #doc.tables, #doc.tables[1].parts })
  T.eq({ true, true }, { doc.tables[1].parts[1] > 0.3, doc.tables[1].parts[1] + doc.tables[1].parts[2] < 1.01 })
  has(text, "aaaaaaaa\226\128\139aaaaaaaa", "\\begingroup\n%straps-org-table:1")
  text, doc = as_pdf("| " .. sentence .. " | [[https://a.b/" .. ("a"):rep(100) .. "][" .. ("b"):rep(90) .. "]] |")
  lacks(text, "a\226\128\139a")
  T.eq(true, doc.tables[1].parts[2] <= 0.75)
end)

T.test("a log with odd numbers, a long log and a wrong start line give a message", function()
  local function with_log(...) return latex_with(program("printf '%PDF-1 %%%%EOF' > made.pdf", ...)) end
  local odd = with_log("echo 'straps-org-missing:99999999999999999999' > made.log", "echo 'straps-org-missing:1114112' >> made.log",
    "echo 'Overfull \\hbox (1.2.3pt too wide) in paragraph at lines 1--2' >> made.log", "echo 'Overfull \\hbox (4.0pt too wide) in paragraph at lines 11--12' >> made.log",
    "echo 'Overfull \\hbox (4.1pt too wide) in paragraph at lines 4--5' >> made.log",
    "echo 'Overfull \\vbox (9.0pt too high) detected at line 7' >> made.log")
  T.eq({ { kind = "line", first = 4, last = 5 }, { kind = "slide", first = 7, last = 7 } }, odd.found)
  local long = with_log("yes '! same' | head -n 150000 > made.log", "i=0; while [ $i -lt 90 ]; do echo \"! error $i\" >> made.log; i=$((i+1)); done",
    "yes '! same' | head -n 150000 >> made.log", "echo >> made.log", "echo '! last' >> made.log")
  T.eq({ "LaTeX: same", "LaTeX: last", 2, true }, { long.found[1].text, long.found[2].text, #long.found, #long.log < 1100000 })
  local many = with_log("i=0; while [ $i -lt 90 ]; do echo \"! error $i\" >> made.log; i=$((i+1)); done")
  local parts = with_log(unpack(vim.split("cat > made.log <<'END'\n(./made.tex\n(./made.toc\nOverfull \\hbox (99.0pt too wide) in paragraph at lines 2--2\n[]\\T1/lmr/m/n/10 (-20) Long (title\n []\n\n)\n"
    .. "Overfull \\hbox (99.0pt too wide) in paragraph at lines 3--4\n[]\\T1/lmr/m/n/10 (-20) Text\n []\n\n./made.toc:7: Bad.\n./made.tex:8: Bad.\nl.8 a\n./made.tex:9: Bad.\nl.9 b\nEND", "\n")))
  T.eq({ { kind = "line", shown = "Long (title" }, { kind = "line", first = 3, last = 4, shown = "Text" }, { text = "LaTeX: Bad" },
    { text = "LaTeX: Bad", first = 8, last = 8, context = "a" }, { text = "LaTeX: Bad", first = 9, last = 9, context = "b" } }, parts.found)
  has(require("straps-org.latex").prepared("\\begin{document}", { "\\mathscr{L}" }), "{mathrsfs.sty}", "\\providecommand\\mathscr{\\mathcal}")
  T.eq({ 41, "LaTeX names 50 more problems, which are not listed" }, { #many.found, many.found[41].text })
  local path = program("exit 0")
  vim.fn.writefile({ "#!/none/python3", "" }, path)
  T.eq(vim.fs.basename(path) .. " cannot be started: its first line names the program /none/python3, and there is no such program", latex_with(path).problem)
  setup({ export = { pandoc = path } })
  local problem
  answering({ 1 }, function()
    export.file({ lines = { "a" }, path = folder .. "/start.org", format = "docx" }, function(_, trouble) problem = trouble end)
  end)
  has(problem, "names the program /none/python3")
  has(export.programs()[1].trouble, "names the program /none/python3")
end)

T.test("a program that uses up its computing time gets a signal that LaTeX's message explains", function()
  local command = require("straps-org.latex").limited({ "/bin/sh", "-c", "while :; do :; done" }, 1)
  T.eq(24, vim.system(command):wait(20000).signal)
  has(latex_with(program("kill -24 $$")).problem, "used up its computing time")
end)

T.test("a program gets a limit of the operating system, and an export one limit for all attempts", function()
  local result = latex_with(program("ulimit -t; ulimit -f"))
  T.eq({ true, true }, { tonumber(result.problem:match("PDF: (%d+)$")) <= 120, tonumber(result.problem:match("PDF: (%d+)$")) > 100 })
  local latex, made = require("straps-org.latex"), nil
  latex.make({ program = program("exit 0"), folder = vim.fn.tempname(), text = "", images = {}, deadline = vim.uv.now() - 1 }, function(each) made = each end)
  T.eq(true, vim.wait(2000, function() return made end, 10))
  T.eq({ nil, true }, { made.bytes, made.is_stopped })
end)

T.test("a place is found in divided words, in a part of a file, and only in the formula that LaTeX names", function()
  setup()
  local doc = export.read({ "* Top", "| averylongwordhere |", "some words $x$ here", "\\[ x \\]" }, folder .. "/place.org")
  local function at(text, each) return (require("straps-org.place").finder(doc, text)(each)) end
  T.eq(' (under the heading "Top": "| averylongwordhere |")', at("averylon\\hspace{0pt}gwordhere \\\\", { first = 1, last = 1 }))
  T.eq(' (under the heading "Top": "some words $x$ here")', at("some words \\(x\\) here", { first = 1, last = 1 }))
  T.eq("", at("", { first = 1, last = 1 }))
  doc.first = doc.outline.headings[1]
  T.eq(' (under the heading "Top")', at("", { first = 1, last = 1 }))
end)

local has_both = vim.fn.executable("pandoc") == 1 and vim.fn.executable("pdflatex") == 1

if not has_both then print("pandoc or pdflatex is missing: the tests that make a PDF are left out") end

if has_both then
  local QUESTION = "This file holds its own LaTeX code. It can read files that you can read, and put them in the PDF."

  local function watched(run)
    local latex, jobs = require("straps-org.latex"), {}
    local make = latex.make
    latex.make = function(job, done)
      jobs[#jobs + 1] = job
      return make(job, done)
    end
    local ok, problem = pcall(run)
    latex.make = make
    if not ok then error(problem, 0) end
    return jobs
  end

  local function put_image(name)
    local image = assert(io.open(folder .. "/" .. name, "wb"))
    image:write(vim.base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"))
    image:close()
  end

  local QUIET = {
    "$\\frac{1}{2}+\\sqrt[3]{x}$ \\(\\sum_{i=1}^{n} i^2 = \\int_0^\\infty e^{-x}\\,dx\\) $\\left\\{ x \\in \\mathbb{R} \\mid x \\geq 0 \\right\\}$",
    "$\\hat{x}\\bar{y}\\vec{z}\\dot{a}\\ddot{b}\\tilde{c}\\widehat{abc}\\overline{ab}\\underbrace{a+b}_{\\text{two words}}$ $\\operatorname{rank} A$",
    "$\\mathcal{L}\\mathfrak{g}\\mathbf{v}\\mathrm{d}x\\mathsf{T}\\boldsymbol{\\beta}$ $a\\quad b\\;c\\!d\\:e\\qquad f$ $\\lim_{x\\to 0}\\sin x$ $50\\%$",
    "$A \\xrightarrow[below]{above} B \\hookrightarrow C \\Longleftrightarrow D \\mapsto E$ $\\binom{n}{k}\\pmod{p}$ $\\bigl(\\Big[ x \\Big]\\bigr)$",
    "\\begin{equation*}\nA = \\begin{pmatrix} 1 & 2 \\\\ 3 & 4 \\end{pmatrix} \\begin{bmatrix} a & \\cdots \\\\ \\vdots & \\ddots \\end{bmatrix}\n\\end{equation*}",
    "\\begin{equation}\nf(x) = \\begin{cases} 1 & \\text{if $x > 0$} \\\\ 0 & \\text{otherwise} \\end{cases}\n\\end{equation}",
    "\\begin{gather*}\na \\tag{*} \\\\ \\textcolor{red}{b} \\notag\n\\end{gather*}", "\\begin{multline}\na + b \\\\ + c\n\\end{multline}",
    "\\begin{subequations}\n\\begin{alignat}{2}\na &= b & c &= d \\\\\ne &= f & g &= h\n\\end{alignat}\n\\end{subequations}",
    "\\begin{equation}\n\\begin{aligned} a &\\leqslant b \\\\ &\\ne \\varnothing \\end{aligned}\n\\end{equation}", "\\begin{array}{l|r}\na & b \\\\ \\hline c & d\n\\end{array}",
    "$a \\coloneqq \\bm{b} \\mathscr{L} 90\\degree \\Alpha \\euro \\cent \\Box \\Join \\hdots$ $x \\lt y \\buildrel a \\over = \\lefteqn{b}$", "\\begin{flalign}\na &= \\overset{!}{=} b \\label{lab}\n\\end{flalign}", "\\begin{eqnarray}\na & = & b\n\\end{eqnarray}", "a\\_ b\\_   c", "$$\\iint_D \\nabla \\cdot \\mathbf{F}\\, dA$$",
  }

  T.test("a PDF is made, and unknown signs and commands are named", function()
    setup()
    local target, problem, problems
    local asked = answering({ 1, 1 }, function()
      target, problem, problems = pdf_of("pdf", "#+latex_class: report\n#+latex_header: \\newcommand{\\zz}{Z}\n* A ≤ α 漢\n#+latex: \\zz\n[[file:none.png]]")
      T.eq({ nil, "%PDF" }, { problem, table.concat(vim.fn.readfile(target, "b"), "\n"):sub(1, 4) })
      table.sort(problems)
      T.eq({ "LaTeX has no sign for 漢, so ? stands there. The html export shows them", "the image none.png is left out: there is no such file" }, problems)
      _, _, problems = pdf_of("cmd", "a\n#+latex: \\nosuch")
      T.eq({ 'LaTeX does not know \\nosuch ("#+latex: \\nosuch")' }, problems)
    end)
    T.eq({ QUESTION, QUESTION }, asked)
    target, problem = pdf_of("class", "#+latex_class: org-article\na")
    T.eq({ nil, "the LaTeX class org-article is not installed" }, { target, problem })
  end)

  T.test("signs, captions, commands, wide parts and damaged images", function()
    setup()
    put("bad.png", "text")
    put_image("good.png")
    local wide, cells = {}, {}
    for at = 1, 14 do wide[at], cells[at] = "col" .. at, "v" .. at end
    local long = ("word "):rep(30)
    local problem, problems, target
    local jobs = watched(function()
      target, problem, problems = pdf_of("many", table.concat({ "#+options: toc:t", "_under_ +strike+ \\LaTeX{} \\textbf{bold}  \\ref{eq} C:\\dir\\new", "\\newpage", "\\ref{gone}", "* Signs x→y² and $a→b×c$ é",
        "$a → b × c é$ é → Καλημέρα", "#+name: eq", "\\begin{equation}", "x ± y", "\\end{equation}", "", "#+caption: The /caption/", "[[file:good.png]]", "",
        "[[file:bad.png]]", "", "- [-] half", "", "#+begin_src sh", "├── src", "echo " .. long, "#+end_src", "",
        "| " .. table.concat(wide, " | ") .. " |", "| " .. table.concat(cells, " | ") .. " |", "", "| a | " .. long .. " |", "", "| " .. ("averylongword | "):rep(30) }, "\n"))
    end)
    T.eq({ folder .. "/many.pdf", nil, { "the image bad.png is left out: the file is damaged", "the LaTeX reference gone leads nowhere",
      'a table is too wide for its place on the page (under the heading "Signs x→y² and $a→b×c$ é": "| averylongword | averylongword | averyl…")' } }, { target, problem, problems })
    has(jobs[1].text, "\\ifmmode\\rightarrow \\else", "\\ifmmode\\text{", "\\ifmmode\\pm \\else", "\\acute{\\varepsilon}", "\\usepackage[normalem]{ulem}", "\\figurename~\\thefigure", "\\emph{caption}}",
      "\\LaTeX{} \\textbf{bold}", "\\newpage", "\\begin{equation}\\label{eq}", "C:\\textbackslash dir\\textbackslash new", "{[}-{]} half", "↪", "\\strapsorgline{0}{1}{1}{1}",
      "\\begingroup\\scriptsize", "\\raggedright\\arraybackslash}p{(\\linewidth - 2\\tabcolsep)")
    lacks(jobs[1].text, "\\{\\#", "\\usepackage{soul}\n")
    for line in jobs[1].text:match("\\begin{Highlighting}.-\\end{Highlighting}"):gsub("\\%a+", ""):gmatch("[^\n]+") do
      T.eq({ line, true }, { line, vim.fn.strdisplaywidth(line) < 85 })
    end
  end)

  T.test("known formulas make a PDF without a question or a complaint", function()
    setup()
    local lines = { "\\begin{align}", "a &= b", "- c", "+ d", "\\end{align}", "" }
    for _, text in ipairs(QUIET) do vim.list_extend(lines, { text, "" }) end
    answering({}, function()
      local target, problem, problems = pdf_of("known", table.concat(lines, "\n"))
      T.eq({ folder .. "/known.pdf", nil, {} }, { target, problem, problems })
    end)
  end)

  T.test("a language or an image that fails is left out without a second reading", function()
    setup()
    put_image("good.png")
    put("part.org", "first text")
    local latex, pandoc, count, texts = require("straps-org.latex"), require("straps-org.pandoc"), 0, {}
    local make = latex.make
    latex.make = function(job, done)
      count, texts[#texts + 1] = count + 1, job.text
      put("part.org", "#+latex: \\immediate\\write18{ls}")
      local name = next(job.images)
      done({ bytes = not name and "%PDF" or nil, log = name and "!pdfTeX error: x (file ./" .. name .. "): bad" or "", found = {} })
    end
    local own = "#+latex_header: \\def\\x{}\n[[file:good.png]]\n#+include: part.org"
    local target
    local ok, trouble = pcall(answering, { 1 }, function() target = pdf_of("once", own) end)
    latex.make = make
    T.eq({ true, folder .. "/once.pdf", 2 }, { ok or trouble, target, count })
    has(texts[2], "first text")
    lacks(texts[2], "write18", "includegraphics{")
  end)

  T.test("an error inside the export is reported, and changed code stops it", function()
    setup()
    put_image("good.png")
    local latex, pandoc = require("straps-org.latex"), require("straps-org.pandoc")
    local make, for_format, count = latex.make, pandoc.for_format, 0
    latex.make = function(_, done) done({}) end
    local ok, target, problem = pcall(pdf_of, "odd", "a")
    latex.make = function(job, done) done({ log = "pdfTeX error: " .. next(job.images), found = {} }) end
    pandoc.for_format = function(extension, doc)
      count = count + 1
      doc.own_code[#doc.own_code + 1] = "code " .. count
      return for_format(extension, doc)
    end
    local changed
    local is_fine, trouble = pcall(answering, { 1 }, function() _, changed = pdf_of("changed", "[[file:good.png]]") end)
    latex.make, pandoc.for_format = make, for_format
    T.eq({ true, nil, true }, { ok, target, (problem or ""):find("the export failed: ", 1, true) ~= nil })
    T.eq({ true, "the file's own LaTeX code changed during the export, so nothing was written" }, { is_fine or trouble, changed })
  end)

  T.test("slides are made from headings", function()
    setup()
    local jobs = watched(function()
      answering({ 1 }, function()
        local target, problem, problems = pdf_of("slides", "#+latex_class: beamer\nbefore\n* Part\n** One\ntext _u_ \\pause more\n| a | b |\n** Own\n"
          .. "#+begin_export latex\n\\begin{frame}{Hand}\nx\n\\end{frame}\n#+end_export\n** Full\n" .. ("- item\n"):rep(30))
        T.eq({ folder .. "/slides.pdf", nil, { 'a slide holds more than fits on it (under the heading "Full")' } }, { target, problem, problems })
      end)
    end)
    has(jobs[1].text, "\\section{Part}", "{One}\n", "\\pause", "\\begin{frame}{Hand}", "{Full}\n")
    lacks(jobs[1].text, "{Own}\n\\protect", "straps-org-frame", "\\subsection{")
  end)

  T.test("LaTeX of the file itself runs after a question only", function()
    setup()
    local outside = vim.fn.tempname()
    vim.fn.writefile({ "SECRET" }, outside)
    local text = ("a\n#+latex: \\pdfcompresslevel=0 \\immediate\\pdfobj stream file {%s}\\pdfrefobj\\pdflastobj"):format(outside)
    local function holds(target) return table.concat(vim.fn.readfile(target, "b"), "\n"):find("SECRET", 1, true) ~= nil end
    T.eq({ QUESTION }, answering({ 3 }, function() has(refused(function() pdf_of("own", text) end), "nothing was written") end))
    T.eq(0, vim.fn.filereadable(folder .. "/own.pdf"))
    local target, problems
    answering({ 2 }, function() target, _, problems = pdf_of("own", text) end)
    answering({ 2 }, function()
      local jobs = watched(function() pdf_of("headed", "#+latex_header: \\def\\headed{}\na") end)
      lacks(jobs[1].text, "headed{}")
    end)
    T.eq({ false, 1 }, { holds(target), #problems })
    has(problems[1], "the file's own LaTeX code is not run, also in later exports until Neovim ends: \\pdfcompresslevel=0")
    answering({}, function() T.eq(false, holds((pdf_of("own", text)))) end)
    text = text .. " \\relax"
    answering({ 1 }, function() T.eq(true, holds((pdf_of("own", text)))) end)
    answering({}, function() T.eq(true, holds((pdf_of("own", text .. "\nmore")))) end)
    T.eq(1, #answering({ 3 }, function() refused(function() pdf_of("own", text .. "\n$\\openin$") end) end))
    answering({}, function() T.eq(true, holds((pdf_of("own", text .. "\n$\\alpha + \\frac{1}{2}$")))) end)
    for _, own in ipairs({ "#+latex_header: x", "#+latex_class_options: [\\foo]", "#+latex_class: beamer", "#+begin_export latex\nx\n#+end_export", "@@latex:x@@",
      "\\begin{verbatim}\nx\n\\end{verbatim}", "\\input{x}", "\\textbf{\\input}", "#+latex_header: \\def\\zz{x}\n\\zz", "\\textbf{a^^5cinput}", "\\vspace{\\foo}", "{{{m}}}\n#+macro: m \\foo{x}" }) do
      T.eq({ own, 1 }, { own, #answering({ 3 }, function() refused(function() pdf_of("asks", own .. "\n") end) end) })
    end
    answering({}, function()
      T.eq({ 'the command \\bfoo is printed as typed ("\\TeX \\emph{x} \\vspace*{1cm} \\label{a} \\r…")',
        "a \\ref leads to a place without a number, so it prints nothing" }, select(3, pdf_of("quiet", "#+latex_class: article\n#+latex_class_options: [a4paper,12pt]\n\\TeX \\emph{x} \\vspace*{1cm} \\label{a} \\ref{a} D:\\foo \\d+ \\w[a] \\bfoo\\b")))
    end)
  end)

  T.test("each wide part, high part and unknown command is named with its place in the file", function()
    setup()
    local sum, _, problems = "a_{1}" .. (" + a_{2}"):rep(60), nil, nil
    local function named(text)
      answering({ 1 }, function() _, _, problems = pdf_of("places", text) end)
      table.sort(problems)
      return problems
    end
    T.eq({ 'a formula is too wide for its place on the page (under the heading "First": "a_{1} + a_{2} + a_{2} + a_{2} + a_{2} +…")',
      'a formula is too wide for its place on the page (under the heading "Second": "\\begin{align} x &= a_{1} + a_{2} + a_{2}…")',
      'a formula is too wide for its place on the page (under the heading "Second": "\\begin{equation} y = a_{1} + a_{2} + a_{…")' },
      named("* First\ntext\n\\[\n" .. sum .. "\n\\]\n* Second\n\\begin{align}\nx &= " .. sum .. "\n\\end{align}\n\n\\begin{equation}\ny = " .. sum
        .. "\n\\end{equation}"))
    local long, other = ("abcdefghij"):rep(12), ("nopqrstuvw"):rep(30)
    T.eq({ 'a line is too wide for its place on the page ("#+author: ' .. ("Some Name "):rep(3):sub(1, -2) .. '…")',
      'a line is too wide for its place on the page (in the heading "Head ' .. long:sub(1, 35) .. '…")',
      'a line is too wide for its place on the page (under the heading "Notes": "[fn:1] Note ' .. other:sub(1, 28) .. '…")' },
      named("#+author: " .. ("Some Name "):rep(20) .. "\n#+options: toc:t\n* Head " .. long .. "\ntext[fn:1]\n\nEnd.\n* Notes\n[fn:1] Note " .. other))
    T.eq({ 'LaTeX does not know \\one (under the heading "A": "\\one &= \\two")', 'LaTeX does not know \\two (under the heading "A": "\\one &= \\two")' },
      named("* A\n\\begin{align}\n\\one &= \\two\n\\end{align}\n* B\n$\\one$"))
    T.eq({ 'a formula is too wide for its place on the page (under the heading "One": "\\begin{equation} ' .. sum:sub(1, 23) .. '…")',
      'a formula is too wide for its place on the page (under the heading "Two": "\\begin{equation} ' .. sum:sub(1, 23) .. '…")' },
      named(("* One\n#+name: eq\n\\begin{equation}\n%s\n\\end{equation}\n"):format(sum) .. ("* Two\n\\begin{equation}\n%s\n\\end{equation}"):format(sum)))
    T.eq({ 'LaTeX: Double subscript (under the heading "B": "x_y_z")' }, named("* A\n$x_y$ and $x_z$\n* B\nwith $x_y$ and $x_y_z$ here"))
    T.eq({ "a \\[ stands alone, so Org prints it as typed. Put \\begin{equation*} and \\end{equation*} around the formula instead",
      'a formula is higher than the page, so its end is missing (under the heading "Tall": "\\begin{pmatrix} 0' .. (" \\\\ 0"):rep(4) .. ' \\\\…")' },
      named("* Tall\n\\[\n\\begin{pmatrix}\n0" .. (" \\\\\n0"):rep(90) .. "\n\\end{pmatrix}\n\\]"))
    T.eq({ 'a formula is too wide for its place on the page (under the heading "Slide": "' .. sum:sub(1, 39) .. '…")' },
      named("#+latex_class: beamer\n* Slide\nThe formula $a$ is\n\\[\n" .. sum .. "\n\\]\n* Next\nx"))
    T.eq({ 'a list or a quote has more levels than LaTeX allows, so its place on the page is wrong (under the heading "L": "- level5")' },
      named("* L\n- level1\n  - level2\n    - level3\n      - level4\n        - level5\n          - level6"))
  end)

  T.test("a table cell longer than a page keeps all its words", function()
    setup()
    local words = {}
    for at = 1, 700 do words[at] = "word" .. at end
    local target, problems, _
    answering({}, function() target, _, problems = pdf_of("cell", "| 2024 | Topic | " .. table.concat(words, " ") .. " |\n| next | x | y |") end)
    T.eq({}, problems)
    if vim.fn.executable("pdftotext") == 1 then
      local text = vim.fn.system({ "pdftotext", "-layout", target, "-" })
      for _, word in ipairs({ "word1 ", "word350", "word699", "word700", "next" }) do has(text .. " ", word) end
    end
    answering({}, function() _, _, problems = pdf_of("cell2", "| a | *" .. table.concat(words, " ") .. "* |") end)
    T.eq({ 'a table cell is higher than the page, so its end is missing ("word1 word2 word3 word4 word5 word6 word…")' },
      { problems[1] })
  end)

  T.test("links to figures, tables and equations print numbers, and a second use of a note prints no second text", function()
    setup()
    put_image("good.png")
    local text = "See [[fig:a]], [[tab:a]], [[eq:a]], [[eq:s]], [[tab:a][my table]] and [[Head]].\n\n#+caption: One\n#+name: fig:a\n[[./good.png]]\n\n"
      .. "#+caption: Two\n| x |\n\n#+name: tab:a\n| a |\n\n#+name: eq:a\n\\begin{equation}\na\n\\end{equation}\n\n#+name: eq:s\n"
      .. "\\begin{equation*}\nb\n\\end{equation*}\n\n* Head\none[fn:1] two[fn:1]\n\n[fn:1] The note."
    local jobs = watched(function() answering({}, function() T.eq({}, select(3, pdf_of("numbers", text))) end) end)
    has(jobs[1].text, "See \\ref{fig:a}, \\ref{tab:a}, \\ref{eq:a}, \\hyperref[eq-s]{eq:s},", "\\hyperref[tab-a]{my table} and \\hyperref[head]{Head}",
      "\\tablename~\\thetable: \\fi{}Two", "\\tablename~\\thetable\\label{tab:a}\\fi{}", "one\\strapsorgmark{1} two\\strapsorgmark{1}",
      "\\begin{strapsorgnote}\n\n\\strapsorglabel{1}The note.\n\n\\end{strapsorgnote}")
    T.eq({ 1, 2 }, { select(2, jobs[1].text:gsub("The note%.", "")), select(2, jobs[1].text:gsub("\\tablename", "")) })
    jobs = watched(function() answering({}, function() pdf_of("heads", "| a | |\n|---+---|\n| 1 | 2 |\n\ntext\n\n| c | d |") end) end)
    has(jobs[1].text, "a & \\\\\n\\midrule")
    T.eq({ 1, 0 }, { select(2, jobs[1].text:gsub("\\midrule", "")), select(2, jobs[1].text:gsub("\\tablename", "")) })
    lacks(jobs[1].text, "\2", "\3", "\\begin{equation*}\\label")
  end)

  T.test("patterns stay text, accents and web addresses do not ask, and slides have no numbers", function()
    setup()
    local jobs = watched(function()
      answering({}, function()
        T.eq({}, select(3, pdf_of("patterns", "(\\d{3})-(\\d{4}) \\w{2,} \\p{L} \\x{41} \\u{1F600} \\b{wb}\n\n\\v{c} \\H{o} \\t{oo} \\u{\\i}\n\n"
          .. "\\url{https://a.b/c_d%20e} \\href{https://a.b/x}{the page}\n\n\\begin{align}\na &= b % because $\n\\end{align}\n\n$\\alpha% x\n b$ $50%$")))
      end)
      answering({ 1 }, function() pdf_of("deep", "#+latex_class: beamer\n#+options: H:1\n* One\n** Two\n*** Three\nx") end)
      answering({ 1 }, function() pdf_of("empty", "#+latex_class: beamer\n* One\n#+begin_export latex\n\\begin{frame}{Hand}\nx\n\\end{frame}\n#+end_export\n** Two\nx") end)
    end)
    has(jobs[1].text, "\\textbackslash d\\{3\\}", "\\textbackslash w\\{2,\\}", "\\textbackslash p\\{L\\}", "\\textbackslash x\\{41\\}",
      "\\textbackslash u\\{1F600\\}", "\\textbackslash b\\{wb\\}", "\\v{c} \\H{o} \\t{oo} \\u{\\i}", "\\url{https://a.b/c_d\\%20e}",
      "\\href{https://a.b/x}{the page}", "a &= b \\end{align}", "\\(\\alpha b\\) \\(50\\%\\)")
    lacks(jobs[2].text, "1.1")
    has(watched(function() answering({ 1 }, function()
      T.eq({}, select(3, pdf_of("defined", "#+latex_header: \\newcommand{\\R}[1]{x}\n\\R{x}\n\n#+latex: \\vbox to 10pt{\\vskip 100pt}")))
    end) end)[1].text, "\n\\R{x}\n")
    lacks(vim.iter(jobs):last().text, "{One}\n\\end{frame}")
    for _, own in ipairs({ "\\url{file:///etc/passwd}", "\\href{https://a.b}{\\foo}", "#+latex_header: \\newcommand{\\R}[1]{x}\n\\R{x}" }) do
      T.eq({ own, 1 }, { own, #answering({ 3 }, function() refused(function() pdf_of("asks", own) end) end) })
    end
  end)

  T.test("a formula with uneven braces is printed as typed and named", function()
    setup()
    local jobs = watched(function()
      answering({}, function()
        local target, problem, problems = pdf_of("braces", "* H\nA $\\frac{a$ b \\(\\left\\{ x \\right.\\).\n* I $\\mathbf{x$\n\\begin{align}\nx &= }1{\n\\end{align}")
        table.sort(problems)
        T.eq({ folder .. "/braces.pdf", nil, { 'a formula has a { or a } too many, so it is printed as typed (in the heading "I $\\mathbf{x$")',
          'a formula has a { or a } too many, so it is printed as typed (under the heading "H": "$\\frac{a$")',
          'a formula has a { or a } too many, so it is printed as typed (under the heading "I $\\mathbf{x$": "\\begin{align} x &= }1{ \\end{align}")' } },
          { target, problem, problems })
      end)
    end)
    has(jobs[1].text, "\\$\\textbackslash frac\\{a\\$", "\\(\\left\\{ x \\right.\\)", "\\begin{verbatim}")
  end)

  local function counted(text)
    local out = {}
    for word in text:gmatch("%a%d%d%d%dq") do out[word] = (out[word] or 0) + 1 end
    return out
  end

  local function check_words(name, make)
    local number = 0
    local function w()
      number = number + 1
      return ("w%04dq"):format(number)
    end
    local text = make(w)
    local target, problem, problems
    answering({ 1 }, function() target, problem, problems = pdf_of(name, text) end)
    T.eq({ name, nil, {} }, { name, problem, problems })
    local printed = vim.fn.system({ "pdftotext", "-raw", target, "-" }):gsub("%-\n", "\n"):gsub("↪%s*", "")
    printed = printed:gsub("(%a%d*)\n(%d*q)", "%1%2")
    local wanted, found, wrong = counted(text), counted(printed), {}
    for word, count in pairs(wanted) do if (found[word] or 0) ~= count then wrong[#wrong + 1] = word .. " " .. (found[word] or 0) end end
    table.sort(wrong)
    T.eq({ name, {} }, { name, vim.list_slice(wrong, 1, 10) })
    T.eq({ name, nil }, { name, printed:gsub("%a%d%d%d%dq", ""):match("[^\n]*[~^*_\\{}%[%]$#=/+|][^\n]*") })
  end

  local NOTE_HOLDS = {
    { "paragraph", function(n) return n() .. " " .. n() end },
    { "paragraphs", function(n) return n() .. "\n\n" .. n() .. "\n\n" .. n() end },
    { "list", function(n) return n() .. "\n- " .. n() .. "\n  1. " .. n() .. "\n- " .. n() end },
    { "table", function(n) return n() .. "\n| " .. n() .. " | " .. n() .. " |\n|---+---|\n| " .. n() .. " | " .. n() .. " |" end },
    { "captioned", function(n) return n() .. "\n#+caption: " .. n() .. "\n| " .. n() .. " | " .. n() .. " |" end },
    { "image", function(n) return n() .. "\n\n#+caption: " .. n() .. "\n[[./good.png]]\n" .. n() end },
    { "code", function(n) return n() .. "\n#+begin_src lua\n" .. n() .. " = 1\n\n  " .. n() .. " = { 2 }\n#+end_src\n: " .. n() end },
    { "formula", function(n) return n() .. " $\\frac{\\text{" .. n() .. "}}{2}$\n\\begin{align*}\na &= \\text{" .. n() .. "}\n\\end{align*}" end },
    { "signs", function(n) return n() .. " → \\alpha ✓\n\n" .. n() .. " ≤ β" end },
    { "underline", function(n) return "_" .. n() .. "_ +" .. n() .. "+\n\n_" .. n() .. "_" end },
    { "note", function(n, note) return n() .. note(n() .. "\n\n" .. n() .. note(n())) .. " " .. n() end },
  }
  local MARK_PLACES = {
    { "text", function(w, mark) return w() .. mark .. " " .. w() .. mark end },
    { "heading", function(w, mark) return "* " .. w() .. mark .. "\n" .. w() end },
    { "title", function(w, mark) return "#+title: " .. w() .. mark .. "\n" .. w() end },
    { "author", function(w, mark) return "#+author: " .. w() .. mark .. "\n" .. w() end },
    { "header", function(w, mark) return "| " .. w() .. " | " .. w() .. mark .. " |\n|---+---|\n| a | " .. ("ab "):rep(80) .. " |" end },
    { "cell", function(w, mark) return "| " .. w() .. " | " .. w() .. mark .. " |" end },
    { "long", function(w, mark) return "| " .. w() .. " | " .. ("ab "):rep(600) .. w() .. mark .. (" ab"):rep(300) .. " |" end },
    { "caption", function(w, mark) return "#+caption: " .. w() .. mark .. "\n| " .. w() .. " |\n\n#+caption: " .. w() .. mark .. "\n[[./good.png]]" end },
    { "image caption", function(w, mark) return "#+caption: " .. w() .. mark .. "\n[[./good.png]]" end },
    { "term", function(w, mark) return "- " .. w() .. mark .. " :: " .. w() .. "\n- " .. w() .. " :: " .. w() end },
    { "quote", function(w, mark) return "#+begin_quote\n" .. w() .. mark .. "\n\n" .. w() .. "\n#+end_quote" end },
    { "inside", function(w, mark, note) return w() .. note(w() .. mark) end },
    { "slide", function(w, mark) return "* " .. w() .. "\n" .. w() .. mark .. "\n- " .. w() end, true },
    { "slide title", function(w, mark) return "* " .. w() .. mark .. "\n" .. w() end, true },
    { "column", function(w, mark) return "* " .. w() .. "\n** a :BMCOL:\n" .. w() .. mark .. "\n** b :BMCOL:\n" .. w() end, true },
  }

  local function file_with_notes(held, places)
    local count, labels, notes = 0, 0, {}
    local function next_word(letter)
      return function()
        count = count + 1
        return ("%s%04dq"):format(letter, count)
      end
    end
    local function note(text)
      labels = labels + 1
      local at = labels
      notes[at] = ("[fn:%d] "):format(at) .. text
      return ("[fn:%d]"):format(at)
    end
    local parts, is_slides = {}, places[1][3]
    for _, place in ipairs(places) do parts[#parts + 1] = place[2](next_word("w"), note(held[2](next_word("n"), note)), note) end
    return "#+options: toc:nil H:1\n" .. (is_slides and "#+latex_class: beamer\n" or "") .. table.concat(parts, "\n\n") .. "\n* Last\n\n"
      .. table.concat(notes, "\n\n\n") .. "\n"
  end

  local INSIDE = { docx = { "word/document.xml", "word/footnotes.xml" }, odt = { "content.xml", "Formula-*/content.xml" }, epub = { "EPUB/text/*.xhtml" } }

  local function words_in(target, format)
    if format == "rst" then return table.concat(vim.fn.readfile(target), "\n") end
    if format ~= "pdf" then return vim.fn.system(vim.list_extend({ "unzip", "-p", target }, INSIDE[format])) end
    return (vim.fn.system({ "pdftotext", "-raw", target, "-" }):gsub("(%a%d*)%-?\n(%d*q)", "%1%2"))
  end

  local function note_problems(held, places, formats)
    local out, text = {}, file_with_notes(held, places)
    local name = held[1] .. "-" .. (#places == 1 and places[1][1] or places[1][3] and "slides" or "all"):gsub(" ", "-")
    put(name .. ".org", text)
    for _, format in ipairs(formats) do
      local target, problem, doc
      answering({ 1 }, function()
        export.file({ lines = vim.split(text, "\n", { plain = true }), path = folder .. "/" .. name .. ".org", format = format },
          function(...) target, problem, doc = ... end)
        vim.wait(60000, function() return target or problem end, 10)
      end)
      local function add(what) out[#out + 1] = name .. "." .. format .. ": " .. what end
      if not target then
        add(problem or "no answer")
      else
        for _, each in ipairs(doc.problems) do add(each) end
        if words_in(target, format):find("open note", 1, true) then add("markers") end
        if format == "pdf" and words_in(target, format):find("Footnotes", 1, true) then add("the notes are not at the foot") end
        local found = counted(words_in(target, format))
        for word in pairs(counted(text)) do
          local is_exact = format == "pdf" or word:sub(1, 1) == "n" and held[1] ~= "image" and held[1] ~= "formula"
          if (found[word] or 0) == 0 or is_exact and found[word] > 1 then add(word .. " " .. (found[word] or 0)) end
        end
        if format == "rst" then
          local rst = words_in(target, "rst")
          for number in rst:gmatch("%[(%d+)%]_") do
            if not rst:find("\n.. [" .. number .. "]\n   ", 1, true) then add("no text for the mark " .. number) end
          end
        end
        if format == "pdf" then
          local shown = words_in(target, format):match("[^\n]*[~^*_\\%[%]$@|][^\n]*")
          if shown then add(shown) end
        end
      end
    end
    return out
  end

  if vim.fn.executable("pdftotext") == 1 and vim.fn.executable("unzip") == 1 then
    T.test("every footnote prints once, whatever it holds and wherever its mark stands", function()
      setup()
      put_image("good.png")
      local whole, wrong = vim.env.STRAPS_ORG_ALL_NOTES ~= nil, {}
      local pages = vim.tbl_filter(function(place) return not place[3] end, MARK_PLACES)
      local slides = vim.tbl_filter(function(place) return place[3] end, MARK_PLACES)
      local formats = { "pdf", "docx", "odt", "rst", "epub" }
      for at, held in ipairs(NOTE_HOLDS) do
        if whole then
          for _, place in ipairs(MARK_PLACES) do vim.list_extend(wrong, note_problems(held, { place }, formats)) end
        end
        if whole or at % 2 == 1 then
          vim.list_extend(wrong, note_problems(held, pages, formats))
          vim.list_extend(wrong, note_problems(held, slides, { "pdf" }))
        else
          vim.list_extend(wrong, note_problems(held, { pages[at] }, { "pdf", formats[2 + at / 2 % 4] or "docx" }))
        end
      end
      T.eq({}, wrong)
    end)
  end

  if vim.fn.executable("pdftotext") == 1 then
    T.test("no word of a file is lost, doubled or printed with its marks", function()
      setup()
      put_image("good.png")
      local zero = "\226\128\139"
      local marks = { "*%s*", "/%s/", "_%s_", "+%s+", "=%s=", "~%s~", "x_{%s}", "x^{%s}", "*/%s/*", "[[https://a.b][%s]]", "/a *%s* b/" }
      check_words("marks", function(w)
        local out = { "#+options: toc:nil", "#+title: " .. w(), "#+author: " .. w() }
        for _, first in ipairs(marks) do
          for _, second in ipairs(marks) do out[#out + 1] = w() .. " " .. first:format(w()) .. zero .. second:format(w()) .. " " .. w() end
          out[#out + 1] = ""
        end
        for _, joined in ipairs({ "%s_%s_%s", "%s_%s_%s_%s", "%s^%s^%s", "%s_%s^%s_%s", "%s_{%s}_{%s}^{%s}^{%s}", "%s_{%s %s}_{%s}" }) do
          local text = joined:gsub("%%s", w)
          vim.list_extend(out, { text, "", "- " .. joined:gsub("%%s", w), "", "| " .. joined:gsub("%%s", w) .. " | " .. joined:gsub("%%s", w) .. " |", "",
            "* " .. joined:gsub("%%s", w) .. "[fn::" .. joined:gsub("%%s", w) .. "]", "" })
        end
        return table.concat(out, "\n")
      end)
      check_words("cells", function(w)
        local out = { "#+options: toc:nil" }
        for row = 1, 4 do
          local cell = {}
          for at = 1, 120 do
            local kind = marks[at % (#marks + 4) + 1]
            cell[at] = kind and kind:format(w() .. " " .. w()):gsub("x([_^])", w() .. "%1") or at % 15 == 12 and w() .. "[fn::" .. w() .. "]"
              or at % 15 == 13 and "$x_1^2$" or w()
          end
          vim.list_extend(out, { "| " .. w() .. " | " .. table.concat(cell, " ") .. " | " .. w() .. " |", "" })
        end
        return table.concat(out, "\n")
      end)
      check_words("parts", function(w)
        local note = "[fn:%d] " .. w() .. "\n\n" .. w() .. "\n- " .. w() .. "\n  - " .. w() .. "\n\n#+begin_src lua\n" .. w() .. "\n" .. w() .. "\n#+end_src\n"
        local notes = {}
        for at = 1, 4 do notes[at] = note:gsub("%%d", at):gsub("w%d+q", w) end
        return "#+options: toc:nil\n#+title: " .. w() .. "[fn:1]\n#+author: " .. w() .. "[fn:2]\n* " .. w() .. "[fn:3]\n" .. w() .. "\n#+begin_center\n" .. w()
          .. " " .. w() .. "\n#+end_center\n#+begin_quote\n" .. w() .. "\n\n" .. w() .. "\n#+end_quote\n#+begin_verse\n" .. w() .. "\n  " .. w()
          .. "\n#+end_verse\n#+begin_example\n" .. w() .. "\n#+end_example\n: " .. w() .. "\n\n- " .. w() .. " :: " .. w() .. "\n- " .. w() .. " :: " .. w()
          .. "\n\n1. " .. w() .. "\n2. [@7] " .. w() .. "\n   1. " .. w() .. "\n   2. [@5] " .. w() .. "\n8. " .. w() .. "\n\n#+caption: " .. w() .. "[fn:4]\n#+name: t\n| "
          .. w() .. " | " .. w() .. " |\n|---+---|\n| " .. w() .. " | " .. w() .. " |\n\n#+caption: " .. w() .. "\n[[./good.png]]\n\n** " .. w() .. "\n*** " .. w()
          .. "\n**** " .. w() .. "\n***** " .. w() .. "\n" .. w() .. "\n" .. table.concat(notes, "\n")
      end)
      check_words("deck", function(w)
        return "#+latex_class: beamer\n#+options: toc:nil H:1\n#+title: " .. w() .. "[fn:1]\n* " .. w() .. "[fn:2]\n" .. w() .. "_" .. w() .. "_" .. w() .. "\n- " .. w()
          .. "\n- " .. w() .. "\n* " .. w() .. " :B_columns:\n" .. w() .. "\n** Left :BMCOL:\n:PROPERTIES:\n:BEAMER_col: 0.4\n:END:\n" .. w() .. "\n** Right :BMCOL:\n" .. w()
          .. "\n: " .. w() .. "\n* " .. w() .. "\n#+begin_export beamer\n" .. w() .. "\n#+end_export\n#+beamer: " .. w() .. "\n@@beamer:" .. w() .. "@@\n** Speech\n"
          .. ":PROPERTIES:\n:BEAMER_env: note\n:END:\nhidden words\n: hidden code\n\n[fn:1] " .. w() .. "\n\n" .. w() .. "\n\n[fn:2] " .. w() .. "\n- " .. w() .. "\n"
      end)
    end)
  end

  T.test("slides keep notes away, print columns and have no empty contents", function()
    setup()
    local jobs = watched(function()
      answering({ 1, 1, 1 }, function()
        T.eq({}, select(3, pdf_of("talk", "#+latex_class: beamer\n* One :B_note:\nsecret\n: code\n* Two :B_frame:x:\n** L\n:PROPERTIES:\n:BEAMER_col: 0.3\n:END:\nleft\n"
          .. "** R\n:PROPERTIES:\n:BEAMER_env: column\n:END:\nright\n#+options: H:1")))
        T.eq({}, select(3, pdf_of("sides", "#+latex_class: beamer\n#+options: H:3\n* Part\n** L :BMCOL:\nx\n** R :BMCOL:\ny\n* Other\nx\n** Two\n*** L :BMCOL:\nx\n*** R :BMCOL:\ny")))
        T.eq({}, select(3, pdf_of("contents", "#+latex_class: beamer\n#+options: H:2\n* Part\n** One\nx")))
      end)
    end)
    local sides = vim.iter(jobs):find(function(job) return job.text and job.text:find("pdftitle={sides}", 1, true) end)
    has(sides.text, "\\begin{frame}{Part}", "\\begin{frame}{Two}", "\\begin{column}{0.5\\linewidth}")
    has(jobs[1].text, "\\note{", "secret\n\n\\texttt{code}", "\\begin{column}{0.3\\linewidth}", "\\begin{column}{0.7\\linewidth}", "left", "right")
    lacks(jobs[1].text, "\\tableofcontents", "B\\_", "straps-org-open", "\\begin{frame}{One", "\\begin{frame}[fragile]\n\\note", "\\textbf{L}")
    has(jobs[#jobs].text, "\\frametitle{\\contentsname}", "\\tableofcontents")
  end)

  T.test("a reference to a heading prints its number, and one without a number is named", function()
    setup()
    local text = "* Intro\n:PROPERTIES:\n:CUSTOM_ID: sec:a\n:END:\nin \\ref{sec:a}, \\ref{sec:b} and $\\ref{sec:c}$ [[#sec:b]]\n* With $\\alpha$ and *bold*\n"
      .. ":PROPERTIES:\n:CUSTOM_ID: sec:b\n:END:\nx\n** Low\n\\label{sec:c}\nx"
    local target
    answering({}, function()
      local problems
      target, _, problems = pdf_of("refs", text)
      T.eq({}, problems)
      T.eq({ 'a \\ref leads to a place without a number, so it prints nothing (under the heading "Intro")',
        'a \\ref leads to a place without a number, so it prints nothing (under the heading "Low")',
        'a \\ref leads to a place without a number, so it prints nothing (under the heading "With $\\alpha$ and *bold*")' },
        (function()
          local _, _, named = pdf_of("nonumbers", "#+options: num:nil\n" .. text)
          table.sort(named)
          return named
        end)())
      _, _, problems = pdf_of("appendix", "* A\n#+begin_example\n\\appendix\n#+end_example\n* B\nx \\ref{z}\n\n\\appendix\n* C\nx\n** D\n\\label{z} \\medskip \\today")
      T.eq({}, problems)
      T.eq({}, select(3, pdf_of("deep", "#+options: H:1 toc:nil\n* A\nx \\ref{d} y\n** D\n\\label{d}\nz")))
    end)
    if vim.fn.executable("pdftotext") == 1 then
      has(vim.fn.system({ "pdftotext", folder .. "/deep.pdf", "-" }), "x 1.1 y")
      has(vim.fn.system({ "pdftotext", target, "-" }), "in 1, 2 and 2.1 With α and bold")
      has((vim.fn.system({ "pdftotext", folder .. "/appendix.pdf", "-" }):gsub("%s+", " ")), "x A.1", "A.1 D", "2 B")
    end
  end)

  T.test("every kind of numbered equation, odd names, lists of figures and counters", function()
    setup()
    put_image("good.png")
    local text = {}
    for name, body in vim.spairs({ flalign = "a &= b", alignat = "{2}\na &= b", subequations = "\\begin{align}\na &= b\n\\end{align}",
      align = "a &= \\begin{matrix} 1 \\\\ 2 \\nonumber \\end{matrix} \\nonumber \\\\\nb &= c", gather = "a \\notag \\\\ b \\notag" }) do
      vim.list_extend(text, { "#+name: eq " .. name, "\\begin{" .. name .. "}" .. (body:sub(1, 1) == "{" and "" or "\n") .. body, "\\end{" .. name .. "}", "", "[[eq " .. name .. "]]", "" })
    end
    vim.list_extend(text, { "#+name: ü%", "\\[ y = 5 \\]", "", "[[ü%]]", "", "#+caption: Pic *b*[fn:9]", "[[./good.png]]", "", "[fn:9] n", "", "", "\\listoffigures", "", "1. a", "5. [@5] b" })
    local jobs = watched(function() answering({}, function() T.eq({}, select(3, pdf_of("kinds", table.concat(text, "\n")))) end) end)
    has(jobs[1].text, "\\begin{flalign}\\label{eq flalign}", "\\begin{alignat}{2}\\label{eq alignat}", "\\begin{subequations}\\label{eq subequations}",
      "\\nonumber \\\\\\label{eq align}\nb", "\\ref{eq flalign}", "\\ref{eq alignat}", "\\ref{eq subequations}", "\\ref{eq align}", "\\hyperref[eq-gather]{eq gather}",
      "\\begin{equation}\\label{straps-org-", "\\ref{straps-org-", "\\addcontentsline{lof}{figure}", "alt={Pic b}", "\\setcounter{enumi}{4}")
    lacks(jobs[1].text, "\\label{eq gather}")
    T.eq(1, select(2, jobs[1].text:gsub("\\strapsorgmark{1}", "")))
    answering({}, function()
      T.eq({}, select(3, pdf_of("signs", "Done \\qed\n* H :B_x:BMCOL:kept:\nx")))
      T.eq({ "a $$ stands alone, so Org prints it as typed. Put \\begin{equation*} and \\end{equation*} around the formula instead" },
        select(3, pdf_of("dollars", "$$\n\\begin{bmatrix} 1 \\end{bmatrix}\n$$")))
    end)
    if vim.fn.executable("pdftotext") == 1 then
      local printed = vim.fn.system({ "pdftotext", folder .. "/signs.pdf", "-" })
      has(printed, "kept")
      lacks(printed, "BMCOL", "B_x")
    end
  end)

  T.test("the LaTeX file has the same preparation as the PDF", function()
    setup()
    put("tex.org", "x")
    local target, problem
    local text = "\\alpha +gone+ [[#a]]\n\n| a | " .. ("word "):rep(2000) .. " |\n\n#+caption: C\n| b |\n\n* Head[fn:1] and[fn:2]\n[fn:1] One.\n\nTwo.\n\n[fn:2] [[./good.png]]"
    put_image("good.png")
    export.file({ lines = vim.split(text, "\n", { plain = true }), path = folder .. "/tex.org", format = "tex" }, function(...) target, problem = ... end)
    vim.wait(20000, function() return target or problem end, 10)
    T.eq(nil, problem)
    local made_text = table.concat(vim.fn.readfile(target), "\n")
    has(made_text, "u8:\\detokenize{α}", "{ulem.sty}", "\\raggedright\\arraybackslash}p{", "\\newcommand\\strapsorgroom", "\\strapsorgroom{",
      "\\strapsorglabel{1}One.\n\nTwo.\n\n\\end{strapsorgnote}", "Head\\strapsorgmark{1}\nand\\strapsorgmark{2}}", "\\section[Head and]{", "\\strapsorglabel{2}\n\n\\pandocbounded")
    lacks(made_text, "\\footnote{", "\\usepackage{soul}\n")
    T.eq(true, select(2, made_text:gsub(" \\\\\n", "")) > 3)
  end)

  T.test("code that looks like the plugin's own marks stays code", function()
    setup()
    local jobs = watched(function()
      answering({}, function()
        T.eq({}, select(3, pdf_of("marks", "#+title: T[fn:1]\n#+begin_example\n%straps-org-title\n\\typeout{HOLE}\n%straps-org-title-end\n#+end_example\n"
          .. "#+begin_src {=strapsorg}\nopen note 1\n\n\\typeout{HOLE}\n#+end_src\n: ```{=strapsorg}\n: open notes\n\n[fn:1] a\n\nb")))
      end)
    end)
    has(jobs[1].text, "%straps-org-title\n\\typeout{HOLE}\n%straps-org-title-end\n\\end{verbatim}", "\\NormalTok{open note 1}",
      "```{=strapsorg}\nopen notes\n\\end{verbatim}", "\\strapsorgtitletrue\n\n\\begin{strapsorgnote}")
  end)

  if vim.fn.executable("pdftotext") == 1 then
    T.test("a caption is on the page where its table starts", function()
      setup()
      local text = { "#+options: toc:nil" }
      for at = 1, 40 do
        for _ = 1, 3 + at % 5 do vim.list_extend(text, { "Line.", "" }) end
        vim.list_extend(text, { "#+caption: cap" .. at .. "q", "| cell" .. at .. "q | b |", "|---+---|", "| c | " .. ("d "):rep(at % 3 == 0 and 300 or 1) .. " |", "| e | f |", "" })
      end
      local target
      answering({}, function() target = pdf_of("captions", table.concat(text, "\n")) end)
      local wrong = {}
      for _, page in ipairs(vim.split(vim.fn.system({ "pdftotext", target, "-" }), "\f")) do
        for number in page:gmatch("cap(%d+)q") do if not page:find("cell" .. number .. "q", 1, true) then wrong[#wrong + 1] = number end end
      end
      T.eq({}, wrong)
    end)
  end

  T.test("neighbouring marks stay apart in Word, reStructuredText and EPUB files", function()
    setup()
    for _, format in ipairs({ "docx", "rst", "epub" }) do
      put("near.org", "x")
      local target, problem
      export.file({ lines = { "a_b_c x^1^2 =d=_{e} my_long_name", "", "=f=" }, path = folder .. "/near.org", format = format }, function(...) target, problem = ... end)
      vim.wait(20000, function() return target or problem end, 10)
      T.eq(nil, problem)
      local html = vim.fn.system({ "pandoc", "-f", format, "-t", "html", target }):gsub("</sub><sub>", ""):gsub("</sup><sup>", "")
      has(html, "a<sub>bc</sub>", "x<sup>12</sup>", "my<sub>longname</sub>", "<sub>e</sub>", "<code>f</code>")
      lacks(html, "~~", "^^", "<del>", "straps-org-")
    end
  end)

  local function printed(name) return vim.fn.system({ "pdftotext", "-layout", folder .. "/" .. name .. ".pdf", "-" }) end

  T.test("a caption belongs to the image that starts the paragraph, and the text after it is its own paragraph", function()
    setup()
    put_image("good.png")
    local text = "#+options: toc:nil title:nil\n#+caption: Cap words\n#+name: fig:c\n[[./good.png]]\nText after. See [[fig:c]] and \\ref{fig:c}.\n\nx [[./good.png]] y"
    local jobs = watched(function() answering({}, function() T.eq({}, select(3, pdf_of("caption", text))) end) end)
    has((jobs[1].text:gsub("%s+", " ")), "\\nopagebreak \\emph{", "\\label{fig:c}: \\fi{}Cap words} Text after. See \\ref{fig:c} and \\ref{fig:c}.")
    jobs = watched(function() answering({}, function() pdf_of("noted-caption", "#+caption: Pic[fn:1][fn:2] words\n[[./good.png]]\n\n[fn:1] n\n[fn:2] m") end) end)
    has((jobs[1].text:gsub("%s+", " ")), "alt={Pic words}", "Pic\\strapsorgmark{1}\\strapsorgmark[,]{2} words")
    has(body(text), "<figcaption>Cap words</figcaption></figure>\n<p>Text after. See")
    local start = made("md", text):find("Cap words", 1, true)
    has(made("md", text):sub(start), ")\n\nText after.")
    T.eq(1, select(2, body(text):gsub("<figure", "")))
    lacks(body("#+attr_html: :width 5\n[[./good.png]] beside"), "<figure")
  end)

  T.test("captions of code have a number in the language of the file, and links print it", function()
    setup()
    local text = "#+language: %s\n#+options: toc:nil\n#+caption: Setup\n#+name: lst:x\n#+begin_src lua\nx = 1\n#+end_src\n\n"
      .. "#+name: lst:y\n#+caption: Second[fn:1]\n#+begin_example\ny\n#+end_example\n\nSee [[lst:x]], [[lst:y]].\n[fn:1] note"
    local jobs = watched(function() answering({}, function() T.eq({}, select(3, pdf_of("listing", text:format("en")))) end) end)
    has((jobs[1].text:gsub("%s+", " ")), "\\newcounter{strapsorglisting}", "\\label{lst:x}Listing", "See \\ref{lst:x}, \\ref{lst:y}.")
    jobs = watched(function() answering({}, function() pdf_of("listing-fr", text:format("fr")) end) end)
    has(jobs[1].text, "Programme\n\\thestrapsorglisting{}")
    if vim.fn.executable("pdftotext") == 1 then has(printed("listing"), "Listing 1: Setup", "Listing 2: Second1", "See 1, 2.") end
  end)

  T.test("slides use themes, blocks, nested columns and ignored headings", function()
    setup()
    local jobs = watched(function()
      answering({ 1, 1, 1, 1 }, function()
        T.eq({ "the slide block odd is not known here, so its title is printed as a list item", "the slide theme \\input{x} is not a name, so it is not used" },
          vim.fn.sort(select(3, pdf_of("themes", "#+latex_class: beamer\n#+beamer_theme: Madrid\n#+beamer_color_theme: crane\n#+beamer_font_theme: serif\n"
          .. "#+beamer_inner_theme: rounded [shadow=true]\n#+beamer_outer_theme: \\input{x}\n#+beamer_header: \\setbeamercovered{transparent}\n#+options: H:1\n"
          .. "* S\n** Bold *b* :B_alertblock:\nin\n** Euler :B_theorem:\nt\n** :B_proof:\np\n** Q :B_quote:\nq\n** Away :B_ignoreheading:\nkept\n** O :B_odd:\no"))))
        T.eq({}, select(3, pdf_of("nested", "#+latex_class: beamer\n#+options: H:1\n* S\n** a :BMCOL:\nx\n*** b :BMCOL:\ny\n*** c :BMCOL:\nz\n** d :BMCOL:B_block:\nv")))
        T.eq({}, select(3, pdf_of("speak", "#+latex_class: beamer\n#+options: H:1 toc:nil\n* N :B_note:\nsecret\n* First\nx\n#+begin_notes\nspoken\n#+end_notes")))
        T.eq({}, select(3, pdf_of("article", "#+beamer_theme: Madrid\n#+beamer_header: \\input{x}\nx")))
      end)
    end)
    local function made_for(name)
      return vim.iter(jobs):find(function(job) return job.text:find("pdftitle={" .. name .. "}", 1, true) end).text
    end
    has(made_for("themes"), "\\usetheme{Madrid}", "\\usecolortheme{crane}", "\\usefonttheme{serif}", "\\useinnertheme[shadow=true]{rounded}",
      "\\setbeamercovered{transparent}", "\\begin{alertblock}{Bold \\textbf{b}}\n\nin\n\n\\end{alertblock}", "\\begin{theorem}[{Euler}]", "\\begin{proof}\n",
      "\\begin{quote}\n\nq", "kept", "\\textbf{O}")
    lacks(made_for("themes"), "outertheme", "Away", "\\input{x}")
    T.eq(2, select(2, made_for("nested"):gsub("\\begin{columns}", "")))
    has(made_for("nested"), "\\begin{block}{d}")
    lacks(made_for("nested"), "\\textbf{d}")
    lacks(made_for("speak"), "\\begin{frame}\n\\note", "\\textbf{notes}")
    has(made_for("speak"), "\\note{spoken}")
    lacks(made_for("article"), "Madrid", "\\input{x}")
  end)

  T.test("raw appendix commands, citations, theorems and rule lines in tables", function()
    setup()
    answering({ 1, 2 }, function()
      pdf_of("rawappendix", "#+options: toc:nil\n* A\nx\n#+latex: \\appendix\n* Extra\n:PROPERTIES:\n:UNNUMBERED: t\n:END:\n* B\n** C")
      pdf_of("leftappendix", "#+options: toc:nil\n* A\nx\n#+latex: \\appendix %\n* B")
    end)
    local text = "[cite/t:see *all* @smith2020 chapter 4; @doe_99 p. 12; and more]"
    has(body(text), "[see <strong>all</strong> smith2020 chapter 4; doe_99 p. 12; and more]")
    T.eq("[see *all* smith2020 chapter 4; doe_99 p. 12; and more]", vim.trim((made("txt", "#+options: title:nil author:nil date:nil toc:nil\n" .. text))))
    has(made("md", text), "\\[see **all**")
    has(body("#+begin_abstract\nx\n#+end_abstract\n#+begin_odd\ny\n#+end_odd"), ">Abstract</p>", ">odd</p>")
    local jobs = watched(function()
      answering({ 1 }, function()
        T.eq({}, select(3, pdf_of("theorem", "#+language: de\n#+begin_abstract\nshort\n#+end_abstract\n#+name: thm\n#+attr_latex: :options [Euler]\n#+begin_theorem\nt\n#+end_theorem\n"
          .. "#+begin_proof\np\n#+end_proof\n[[thm]] [cite:see @smith2020 chapter 4; @doe_99 p. 12]\n\n| a | b |\n|---+---|\n| 1 | 2 |\n|---+---|\n| 3 | 4 |\n* H")))
        T.eq({}, select(3, pdf_of("own", "#+latex_header: \\newtheorem{Claim}{Claim}\n#+begin_Claim\nc\n#+end_Claim\n* H")))
      end)
    end)
    has(jobs[1].text, "\\newtheorem{theorem}{Satz}", "\\begin{theorem}[Euler]\\label{thm}", "\\begin{proof}", "\\ref{thm}", "\\midrule\\noalign{} 3 & 4")
    has(jobs[1].text, "{[}see smith2020 chapter 4; doe\\_99 p. 12{]}")
    T.eq(true, jobs[1].text:find("\\begin{abstract}", 1, true) < jobs[1].text:find("\n\\tableofcontents", 1, true))
    T.eq(2, select(2, jobs[1].text:gsub("\\midrule", "")))
    has(jobs[#jobs].text, "\\begin{Claim}\n\nc\n\n\\end{Claim}")
    T.eq(0, #answering({}, function() pdf_of("quiet-theorem", "#+begin_theorem\nt\n#+end_theorem") end))
    T.eq(1, #answering({ 2 }, function() pdf_of("asked", "#+attr_latex: :options [\\input{x}]\n#+begin_theorem\nt\n#+end_theorem") end))
    if vim.fn.executable("pdftotext") == 1 then
      local lines = "\n" .. printed("rawappendix"):gsub("[ \f]+", "")
      has(lines, "\n1A\n", "\nExtra\n", "\nAB\n", "\nA.1C\n")
      has("\n" .. printed("leftappendix"):gsub("[ \f]+", ""), "\n2B\n")
    end
  end)

  T.test("footnotes have the same numbers everywhere, and a heading stays with its table", function()
    setup()
    if vim.fn.executable("pdftotext") == 0 then return end
    local text = "#+title: T[fn:1]\n#+latex_class: %s\n* H[fn:2]\nx[fn:3] y[fn:3] z[fn:1]\n\n[fn:1] one[fn:4]\n[fn:2] two\n[fn:3] three\n[fn:4] four[fn:2]"
    answering({}, function() for _, class in ipairs({ "article", "report" }) do pdf_of("same-" .. class, text:format(class)) end end)
    for _, class in ipairs({ "article", "report" }) do
      has(printed("same-" .. class), "x4 y4 z1", "1 one2", "2 four3", "3 two", "4 three")
      T.eq(1, select(2, printed("same-" .. class):gsub("three", "")))
    end
    has(vim.fn.split(printed("same-report"), "\f")[1], "one", "four")
    answering({ 1 }, function()
      T.eq({}, select(3, pdf_of("mixed", "#+options: toc:nil\n#+title: T[fn:1]\na\\footnote{raw words} b[fn:2]\n#+latex: \\begin{minipage}{5cm}\nc[fn:3]\n"
        .. "#+latex: \\end{minipage}\nd[fn:4]\n\n[fn:1] one\n[fn:2] two\n: code\n[fn:3] three\n[fn:4] four")))
    end)
    put_image("good.png")
    local jobs = watched(function()
      answering({ 1 }, function()
        T.eq({}, select(3, pdf_of("wide-note", "x[fn:1]\n\n[fn:1] First.\n\n#+attr_latex: :width \\linewidth\n[[./good.png]]")))
        pdf_of("chain", "#+options: toc:nil\n* Aa\n** Bb\n#+name: t\n| a |\n\n\\ref{t}")
      end)
    end)
    T.eq(true, jobs[#jobs].text:find("\\strapsorgroom{%d+}\n\n\\strapsorgnumber{\\protect\\strapsorgnonumber{aa}}\n\n\\section") ~= nil)
    has(printed("mixed"), "a2 b3", "c4", "d5", "1 one", "2 raw words", "3 two", "4 three", "5 four")
    local lines = { "#+options: toc:nil num:nil", "#+name: eq", "\\begin{equation}", "a", "\\end{equation}", "\\ref{eq}", "" }
    for at = 1, 40 do
      for _ = 1, 4 + at * 7 % 11 do vim.list_extend(lines, { "Line.", "" }) end
      local named = ({ "#+caption: c", "#+name: n" .. at, "" })[1 + at % 3]
      vim.list_extend(lines, { "* head" .. at .. "q", at % 2 == 0 and "** head" .. at .. "q" or "", named, "| cell" .. at .. "q | b |", "|---+---|", "| c | d |", "" })
    end
    answering({}, function() pdf_of("together", table.concat(lines, "\n")) end)
    local wrong = {}
    for _, page in ipairs(vim.split(printed("together"), "\f")) do
      for number in page:gmatch("head(%d+)q") do if not page:find("cell" .. number .. "q", 1, true) then wrong[#wrong + 1] = number end end
    end
    T.eq({}, wrong)
    lines = { "#+options: toc:nil num:nil" }
    for at = 1, 40 do
      for _ = 1, 8 + at % 9 do vim.list_extend(lines, { "Line.", "" }) end
      vim.list_extend(lines, { ("* head%dq[fn:%d]"):format(at, at), ("cell%dq words"):format(at), "" })
    end
    for at = 1, 40 do vim.list_extend(lines, { ("[fn:%d] note%dq"):format(at, at), at % 5 == 0 and "| a | b |" or "", "", "" }) end
    answering({}, function() T.eq({}, select(3, pdf_of("noted", table.concat(lines, "\n")))) end)
    for _, page in ipairs(vim.split(printed("noted"), "\f")) do
      for number in page:gmatch("head(%d+)q") do
        if not page:find("cell" .. number .. "q", 1, true) or not page:find("note" .. number .. "q", 1, true) then wrong[#wrong + 1] = number end
      end
    end
    T.eq({}, wrong)
  end)

  T.test("notes of speaker notes stay there, a section's note is on the next slide, and a note without a mark prints at the end", function()
    setup()
    local jobs = watched(function()
      answering({ 1 }, function()
        T.eq({}, select(3, pdf_of("speaker", "#+latex_class: beamer\n#+options: H:2 toc:t\n* Part[fn:1]\n** One\nx\n*** Say :B_note:\ny[fn:2]\n\n"
          .. "[fn:1] part words\n[fn:2] spoken words[fn:3]\n: spoken code\n[fn:3] inner words")))
      end)
    end)
    has((jobs[1].text:gsub("%s+", " ")), "\\begin{frame}[fragile]{One} \\protect\\phantomsection\\label{one} \\begin{strapsorgnote} \\strapsorglabel{1}part words",
      "y\\textsuperscript{2} \\textsuperscript{2} spoken words\\textsuperscript{3} \\texttt{spoken\\ code} \\textsuperscript{3} inner words}")
    if vim.fn.executable("pdftotext") == 1 then
      local pages = vim.split(printed("speaker"), "\f")
      T.eq({ 5, nil }, { #pages, pages[2]:match("%d") })
    end
    local filter = vim.api.nvim_get_runtime_file("lua/straps-org/pandoc_filter.lua", false)[1]
    for format, wanted in pairs({ latex = "\\section*{Endings}", odt = "", plain = "Endings\n\n¹ alone" }) do
      local out = vim.fn.system({ "pandoc", "--from", require("straps-org.pandoc").reader, "--to", format, "--lua-filter", filter, "--output", "-" },
        "```{=strapsorg}\nopen note title\n```\n\nEndings\n\n```{=strapsorg}\nclose\n```\n\n```{=strapsorg}\nopen note 1\n```\n\nalone\n\n```{=strapsorg}\nclose\n```\n")
      has(out, wanted)
      if format ~= "odt" then has(out, "alone") end
    end
  end)

  local function lines_on_pages(name)
    local out = {}
    for page in printed(name):gmatch("([^\f]*)\f") do out[#out + 1] = select(2, page:gsub("[^\n]*%a[^\n]*", "")) end
    return out
  end

  T.test("no page before the last is almost empty in a file with 40 tables and images", function()
    setup()
    if vim.fn.executable("pdftotext") == 0 then return end
    put_image("good.png")
    for name, with_images in pairs({ rooms = true, ["rooms-of-tables"] = false }) do
      local lines = { "#+options: toc:nil" }
      for at = 1, 40 do
        vim.list_extend(lines, { ("Paragraph %d with words. "):format(at):rep(12), "" })
        if with_images then vim.list_extend(lines, { "#+caption: figure", "#+attr_latex: :width 5cm :height 4cm", "[[./good.png]]", "", "#+caption: table" }) end
        vim.list_extend(lines, { "| a | b |", "|---+---|", "| c | d |", "| e | f |", "" })
      end
      answering({}, function() T.eq({}, select(3, pdf_of(name, table.concat(lines, "\n")))) end)
      local counts = lines_on_pages(name)
      T.eq(true, #counts > 5)
      for at = 1, #counts - 1 do T.eq({ at, true }, { at, counts[at] > 10 }) end
    end
  end)

  T.test("header lines find the packages that Emacs loads first, and may load them again with options", function()
    setup()
    local function header(lines) return "#+latex_header: " .. table.concat(lines, "\n#+latex_header: ") .. "\n#+options: toc:nil\n#+date: \\today\n[[https://a.b][l]] _u_ $x$" end
    local good = header({ "\\hypersetup{colorlinks=true}", "\\graphicspath{{./img/}}", "\\urlstyle{same}", "\\normalem", "\\begingroup\\sbox0{\\begin{sideways}x\\end{sideways}}\\endgroup",
      "\\newcommand\\mine{blue}", "\\usepackage[linkcolor=\\mine]{hyperref}", "\\usepackage[colorlinks=true,linkcolor=blue]{hyperref}", "\\usepackage[final]{graphicx}", "\\usepackage[dvipsnames]{xcolor}",
      "\\usepackage[T1]{fontenc}", "\\usepackage[fleqn]{amsmath}", "\\usepackage[normalem]{ulem}", "% \\usepackage[french]{babel}" })
    local jobs = watched(function()
      T.eq(1, #answering({ 1 }, function() T.eq({}, select(3, pdf_of("header", good))) end))
      T.eq(1, #answering({ 2 }, function() pdf_of("no-header", "#+latex_header: % other\n" .. good) end))
      T.eq(0, #answering({}, function() pdf_of("bare", "x") end))
    end)
    local text = jobs[1].text
    answering({ 1 }, function()
      T.eq({}, select(3, pdf_of("few-lines", "#+latex_header: \\graphicspath{{./img/}}\n#+latex_header: \\normalem\nx")))
    end)
    has(text, "\\hypersetup{linkcolor=\\mine}", "\\PassOptionsToPackage{dvipsnames}{xcolor}", "\\hypersetup{colorlinks=true,linkcolor=blue}")
    lacks(text, "Package{french}", "}{fontenc}\n\\Pass")
    local function at(part) return (text:find(part, 1, true)) end
    T.eq(true, at("\\PassOptionsToPackage{final}") < at("\\documentclass"))
    T.eq(true, at("hidelinks") < at("{\\usepackage{wrapfig}}") and at("{\\usepackage{wrapfig}}") < at("\\hypersetup{colorlinks=true}"))
    T.eq(true, at("\\hypersetup{colorlinks=true}") < at("\\title{"))
    for index = 2, #jobs do lacks(jobs[index].text, "wrapfig", "colorlinks", "dvipsnames") end
  end)

  T.test("the language of the babel line counts when the file names none", function()
    setup()
    local jobs = watched(function()
      answering({ 1, 1, 1, 1 }, function()
        local rest = "\n#+options: toc:nil\n#+caption: c\n#+begin_example\nx\n#+end_example"
        T.eq({}, select(3, pdf_of("babel", "#+latex_header: \\usepackage[ngerman]{babel}" .. rest)))
        T.eq({}, select(3, pdf_of("babel-main", "#+latex_header: \\usepackage[main=ngerman,english]{babel}" .. rest)))
        T.eq({}, select(3, pdf_of("babel-named", "#+language: en\n#+latex_header: \\usepackage[english,ngerman]{babel}" .. rest)))
        pdf_of("babel-other", "#+latex_header: \\usepackage[esperanto]{babel}" .. rest)
      end)
    end)
    has(jobs[1].text, "\n  ngerman,\n", "\\PassOptionsToPackage{ngerman}{babel}", "pdflang={de}")
    has(jobs[2].text, "pdflang={de}")
    for at = 3, 4 do has(jobs[at].text, "pdflang={en}") end
  end)

  T.test("notes that stand next to each other have a comma between their marks", function()
    setup()
    local text = "#+options: toc:nil\nx[fn:1][fn:2] *b[fn:3]*[fn:1] y[fn:2] [fn:3]\n* H[fn:1][fn:4]\nz\n\n[fn:1] one\n[fn:2] two\n[fn:3] three\n[fn:4] four"
    local jobs = watched(function() answering({}, function() pdf_of("adjacent", text) end) end)
    has((jobs[1].text:gsub("%s+", " ")), "x\\strapsorgmark{1}\\strapsorgmark[,]{2} \\textbf{b\\strapsorgmark{3}}\\strapsorgmark[,]{1}", "y\\strapsorgmark{2} \\strapsorgmark{3}",
      "H\\strapsorgmark{1}\\strapsorgmark[,]{4}")
    if vim.fn.executable("pdftotext") == 1 then has(printed("adjacent"), "x1,2 b3,1 y2 3", "H1,4") end
    has(body(text), '1</a></sup><sup>,</sup><sup><a id="note-of-2"', '3</a></sup></strong><sup>,</sup><sup>', '2</a></sup> <sup><a')
    has(made("md", text), "x[^1][^2]")
    lacks(body("| a[fn:1] | [fn:1] |\n\nx[fn:1]\\alpha{}[fn:1]\n\n[fn:1] one"), "<sup>,</sup>")
    local function inside(name, format)
      local target
      put(name .. ".org", text)
      export.file({ lines = vim.split(text, "\n"), path = folder .. "/" .. name .. ".org", format = format }, function(made_file) target = made_file end)
      vim.wait(20000, function() return target end, 10)
      return target
    end
    local rst = table.concat(vim.fn.readfile(inside("adjacent", "rst")), "\n")
    has(rst, "x\\ [1]_\\ [2]_")
    if vim.fn.executable("unzip") == 1 then
      local word = vim.fn.system({ "unzip", "-p", inside("adjacent", "docx"), "word/document.xml" })
      T.eq(2, select(2, word:gsub('>,</w:t></w:r><w:r>', "")))
      has(word, ">,1<")
      has(vim.fn.system({ "unzip", "-p", inside("adjacent", "epub"), "EPUB/text/ch001.xhtml" }), "</a><sup>,</sup><a", "<sup>,1</sup>")
      has(vim.fn.system({ "unzip", "-p", inside("adjacent", "odt"), "content.xml" }), ">,<")
    end
  end)

  T.test("overlays of lists and options of slides work, and other settings are named", function()
    setup()
    local jobs = watched(function()
      answering({ 1, 1 }, function()
        local lines = { "#+latex_class: beamer", "#+options: H:1 toc:nil", "* Long", ":PROPERTIES:", ":BEAMER_OPT: allowframebreaks,label=long,label,odd=\\x", ":BEAMER_ACT: <2->", ":END:" }
        for at = 1, 30 do lines[#lines + 1] = "- item" .. at .. "q" end
        vim.list_extend(lines, { "* Steps", "#+attr_beamer: :overlay <+->", "- one", "- two", "", "#+attr_beamer: :overlay +-", "1. three", "5. [@5] five", "",
          "#+attr_beamer: :overlay \\x", "- bad", "", "** B :B_block:", ":PROPERTIES:", ":BEAMER_OPT: plain", ":END:", "in" })
        T.eq({ "the setting :BEAMER_ACT: <2-> has no effect", "the setting :BEAMER_OPT: label has no effect", "the setting :BEAMER_OPT: odd=\\x has no effect", "the setting :BEAMER_OPT: plain has no effect",
          "the setting :overlay \\x has no effect on this kind of element: list" }, vim.fn.sort(select(3, pdf_of("steps", table.concat(lines, "\n")))))
        T.eq({ "the setting :BEAMER_OPT: plain has no effect", "the setting :BEAMER_OPT: squeeze has no effect" }, vim.fn.sort(select(3, pdf_of("above",
          "#+latex_class: beamer\n#+options: H:2 toc:nil\n* Part\n:PROPERTIES:\n:BEAMER_OPT: plain\n:END:\n** Slide\nx\n** Z :B_ignoreheading:\n:PROPERTIES:\n:BEAMER_OPT: squeeze\n:END:\nz"))))
      end)
    end)
    has(jobs[1].text, "\\begin{frame}[allowframebreaks,label=long]{Long}", "\\begin{itemize}[<+->]", "\\begin{enumerate}[<+->]")
    lacks(jobs[1].text, "straps-org-overlay", "odd=")
    T.eq(1, select(2, jobs[1].text:gsub("\\begin{itemize}%[", "")))
    T.eq(2, select(2, jobs[1].text:gsub("\\begin{enumerate}%[", "")))
    if vim.fn.executable("pdftotext") == 1 then has(printed("steps"), "item1q", "item17q", "item30q") end
  end)

  T.test("settings without effect are named once, and false messages are gone", function()
    setup()
    put_image("good.png")
    local text = "#+options: toc:nil\nA[fn:x: Named.] b[fn:x] c[fn:none] d[fn:none]\n\n#+toc: tables\n\n#+begin_src c -n\nint a;\n#+end_src\n\n#+attr_latex: :scale 0.3 :placement [H] :center nil\n"
      .. "[[./good.png]]\n\n#+attr_latex: :scale 0.3 :center t :height 0.3\\textheight\n[[./good.png]]\n\n#+attr_latex: :environment longtable :align lr\n| a |\n\n#+attr_latex: :options {5cm}\n#+begin_minipage\nin\n#+end_minipage"
    answering({}, function()
      T.eq({ "#+toc: tables has no effect", "the footnote none has no text", "the setting -n has no effect: only html exports number the lines of code",
        "the setting :align lr has no effect on this kind of element: table", "the setting :center t has no effect on this kind of element: image",
        "the setting :height 0.3\\textheight has no effect on this kind of element: image", "the setting :options {5cm} has no effect on this kind of element: minipage",
        "the setting :scale 0.3 has no effect on this kind of element: image" }, vim.fn.sort(select(3, pdf_of("settings", text))))
      local notes = { "#+options: toc:nil", "" }
      for at = 1, 60 do notes[2] = notes[2] .. ("word%d[fn:%d] "):format(at, at) end
      for at = 1, 60 do vim.list_extend(notes, { "", "[fn:" .. at .. "] Short note words." }) end
      T.eq({}, select(3, pdf_of("many-notes", table.concat(notes, "\n"))))
    end)
    T.eq({ "#+toc: tables has no effect", "the footnote none has no text" }, vim.fn.sort(select(2, made("html", text)).problems))
    for _, format in ipairs({ "html", "md", "txt" }) do lacks(made(format, "#+begin_minipage\nin\n#+end_minipage"), "name\">minipage", "minipage**", "[minipage]") end
  end)

  T.test("a linked image keeps its caption and width, and a row of column marks is not printed", function()
    setup()
    put_image("good.png")
    local text = "#+attr_latex: :width 5cm\n#+attr_html: :width 50\n#+caption: Linked words\n#+name: pic\n[[https://a.b][file:good.png]]\nAfter [[pic]]."
    local jobs = watched(function() answering({}, function() T.eq({}, select(3, pdf_of("linked", text))) end) end)
    has((jobs[1].text:gsub("%s+", " ")), "\\href{https://a.b}{", "width=5cm", ": \\fi{}Linked words} After \\ref{pic}.")
    has(body(text), '<figure id="pic"><a href="https://a.b"><img src="good.png" alt="Linked words" width="50"></a><figcaption>Linked words</figcaption></figure>')
    lacks(body("[[https://a.b][file:good.png]]"), "<figure")
    local marked = "| Name | N |\n|---+---|\n| / | < |\n| Apple | 1 |"
    for _, format in ipairs({ "html", "md", "txt" }) do
      lacks(made(format, marked), "| /", "&lt;", ">/<")
      has(made(format, marked), "Apple", "Name")
    end
  end)

  T.test("LaTeX counts the headings, and the lines of the user count", function()
    setup()
    local words = ("word "):rep(300)
    local body = "\n* First\n" .. words:rep(4) .. "\n** Sub\n#+begin_lemma\naa\n#+end_lemma\n\\begin{equation}\na=b\n\\end{equation}\n*** Low\n* Plain\n:PROPERTIES:\n:UNNUMBERED: t\n:END:\n"
      .. words:rep(4) .. "\n** Inner\nx\n* Hidden\n:PROPERTIES:\n:UNNUMBERED: notoc\n:END:\nx\n* Last\n#+caption: Cap\n| a |\n\\appendix\n* Extra\nx"
    local function made_with(name, lines)
      answering({ 1 }, function() T.eq({}, select(3, pdf_of(name, lines .. body))) end)
      return (printed(name):gsub("[ \t]+", " "))
    end
    local lemma = "#+latex_header: \\usepackage{amsthm}\n#+latex_header: \\newtheorem{lemma}{Lemma}[section]\n"
    local plain = "\\newtheorem{lemma}{Lemma}\n"
    local jobs = watched(function()
      local out = made_with("counted", lemma .. "#+latex_header: \\numberwithin{equation}{section}")
      has(out, "Lemma 1.1", "(1.1)", "1 First", "1.1 Sub", "1.1.1 Low", "2 Last", "A Extra", "Plain", "Inner", "Hidden")
      lacks(out, "0.1", "2 Plain", "3 Hidden", "1 1 First")
    end)
    has(jobs[1].text, "\\section*{Plain}", "\\addcontentsline{toc}{section}{Plain}", "\\subsection*{Inner}", "\\section*{Hidden}", "\\section{First}")
    lacks(jobs[1].text, "\\addcontentsline{toc}{section}{Hidden}", "\\section{1 First}")
    local out = made_with("roman", lemma .. "#+latex_header: \\renewcommand{\\thesection}{\\Roman{section}}\n#+latex_header: \\setcounter{tocdepth}{1}")
    has(out, "I First", "II Last", "I.1 Sub")
    T.eq(1, select(2, out:gsub("I%.1 Sub", "")))
    out = made_with("two", lemma .. "#+latex_header: \\setcounter{secnumdepth}{1}")
    has(out, "1 First", "Sub")
    lacks(out, "1.1 Sub")
    out = made_with("limited", "#+options: num:1\n#+latex_header: " .. plain)
    has(out, "1 First")
    lacks(out, "1.1 Sub")
    out = made_with("none", "#+options: num:nil\n#+latex_header: " .. plain)
    lacks(out, "1 First", "A Extra")
    out = made_with("article-heads", "#+latex_header: \\pagestyle{headings}\n#+latex_header: " .. plain)
    has(out, "1 FIRST", "PLAIN")
    lacks(out, "2 PLAIN", "1 PLAIN")
    out = made_with("report", "#+latex_class: report\n#+latex_header: \\pagestyle{headings}\n#+latex_header: " .. plain)
    has(out, "1 FIRST", "PLAIN", "Table 1: Cap", "(1)")
    lacks(out, "CHAPTER", "Chapter", "2 PLAIN", "Table 2.1")
    out = made_with("report-limited", "#+latex_class: report\n#+options: num:1\n#+latex_header: " .. plain)
    has(out, "1 First")
    lacks(out, "1.1 Sub")
    for _, language in ipairs({ "es", "hu" }) do
      out = made_with("points-" .. language, "#+latex_class: report\n#+language: " .. language .. "\n#+latex_header: " .. plain)
      has(out, "1 First", "1.1 Sub", "A Extra")
      lacks(out, "1. First", "1.1. Sub", "A. Extra", "fejezet")
    end
    out = made_with("koma", "#+latex_class: scrreprt\n#+latex_header: " .. plain .. "#+caption: Before\n| b |\n")
    has(out, "Table 1: Before", "Table 2: Cap", "1.1 Sub", "A Extra")
  end)

  T.test("AUTO, utf8x, own words, own footnote signs and the title of the contents", function()
    setup()
    local jobs = watched(function()
      answering({ 1, 1, 1, 1, 1 }, function()
        T.eq({}, select(3, pdf_of("auto", "#+language: de\n#+latex_header: \\usepackage[AUTO]{babel}\n#+latex_header: \\usepackage[AUTO]{inputenc}\n* Käse\nx")))
        T.eq({}, select(3, pdf_of("hungarian", "#+latex_header: \\usepackage[hungarian]{babel}\n* Fej\nx")))
        T.eq({}, select(3, pdf_of("utf8x", "#+latex_header: \\usepackage[utf8x]{inputenc}\n* Käse\nx")))
        T.eq({}, select(3, pdf_of("words", "#+latex_header: \\renewcommand{\\contentsname}{Overview}\n#+latex_header: \\renewcommand{\\figurename}{Pict}\n"
          .. "#+latex_header: \\renewcommand{\\tablename}{Grid}\n#+latex_header: \\renewcommand{\\thefootnote}{\\fnsymbol{footnote}}\n* H\n#+caption: C\n| a[fn:1] |\n\n[fn:1] Note.")))
      end)
    end)
    answering({ 1 }, function()
      T.eq({ "the LaTeX package no-such-thing is not installed" }, select(3, pdf_of("missing", "#+latex_header: \\usepackage{no-such-thing}\nx")))
    end)
    has(jobs[1].text, "\\usepackage[ngerman]{babel}", "\\usepackage[utf8]{inputenc}")
    has(printed("auto"), "Inhaltsverzeichnis", "Käse")
    has(printed("hungarian"), "1 Fej")
    has(printed("utf8x"), "Käse", "Contents")
    has(printed("words"), "Overview", "Grid 1: C", "∗")
    lacks(printed("words"), "Contents", "Table 1")
    for _, format in ipairs({ "docx", "epub" }) do
      local target
      export.file({ lines = { "#+language: sv", "* One", "x" }, path = folder .. "/title.org", format = format }, function(made_file) target = made_file end)
      vim.wait(20000, function() return target end, 10)
      has(vim.fn.system({ "unzip", "-p", target, format == "docx" and "word/document.xml" or "EPUB/nav.xhtml" }), "Innehåll")
    end
  end)

  T.test("a slide in steps loses no text, and one part has no number", function()
    setup()
    local slides = "#+latex_class: beamer\n#+options: H:1 toc:nil\n* Long *b*[fn:1]\n:PROPERTIES:\n:BEAMER_OPT: allowframebreaks,t\n:END:\n#+attr_beamer: :overlay <+->\n- wone\n- wtwo\n- wthree\n"
      .. "* Paused\n:PROPERTIES:\n:BEAMER_OPT: allowframebreaks\n:END:\npone\n\\pause\nptwo\n* Code\n:PROPERTIES:\n:BEAMER_OPT: allowframebreaks\n:END:\n: \\pause\n"
      .. "* Nest\n:PROPERTIES:\n:BEAMER_OPT: containsverbatim\n:END:\n- outer\n  #+attr_beamer: :overlay <2->\n  - in a\n  - in b\n\n[fn:1] Note."
    local rest = ", and LaTeX could lose some of its text"
    local jobs = watched(function()
      answering({ 1 }, function()
        T.eq({ "the setting :BEAMER_OPT: allowframebreaks is left out, because the slide Long b holds \\begin{itemize}[<+->]" .. rest,
          "the setting :BEAMER_OPT: allowframebreaks is left out, because the slide Paused holds \\pause" .. rest },
          vim.fn.sort(select(3, pdf_of("steps", slides))))
      end)
    end)
    has(jobs[1].text, "\\begin{frame}[t]{Long", "\\begin{frame}{Paused}", "allowframebreaks]{Code}", "\\begin{itemize}[<2->]")
    has(printed("steps"), "wone", "wtwo", "wthree", "pone", "ptwo")
    lacks(printed("steps"), "Code I")
    answering({ 1 }, function() pdf_of("broken", "#+latex_class: beamer\n#+options: H:1 toc:nil\n* Many\n:PROPERTIES:\n:BEAMER_OPT: allowframebreaks\n:END:\n" .. ("- item\n"):rep(40)) end)
    has(printed("broken"), "Many II", "Many III")
    lacks(printed("broken"), "Many I ")
  end)

  T.test("only tables of Org without a caption are not counted, and capt-of is loaded only once", function()
    setup()
    local tool = vim.fn.exepath
    local old = program('n=$#', 'while [ $n -gt 0 ]; do a=$1; shift; case "$a" in *pandoc_filter.lua)',
      "{ echo 'pandoc.write = function() return \"\" end'; '" .. tool("cat") .. "' \"$a\"; } > filter.lua; a=filter.lua;; esac",
      'set -- "$@" "$a"; n=$((n - 1)); done', '"' .. tool("pandoc") .. '" "$@" || exit 1', 'for file; do :; done',
      "'" .. tool("sed") .. [[' -i -e '/% do not increment counter/d' -e '/newcounter{none} % for/d' -e '/^\\end{longtable}$/{n;/^}$/d}' "$file"]])
    local typed = "\\begin{longtable}[]{@{}ll@{}}\n%s\na & b \\\\\n\\end{longtable}"
    local text = "#+options: toc:nil\n#+caption: Before\n| b |\n\n| plain |\n\n#+begin_export latex\n" .. typed:format("\\caption{Pasted}\\tabularnewline")
      .. "\n#+end_export\n\n#+begin_example\n" .. typed:format("x") .. "\n#+end_example\n\n#+caption: After\n| d |"
    for name, pandoc in pairs({ ["counted-new"] = tool("pandoc"), ["counted-old"] = old }) do
      setup({ export = { pandoc = pandoc } })
      local jobs = watched(function() answering({ 1 }, function() T.eq({ name, {} }, { name, (select(3, pdf_of(name, text))) }) end) end)
      local out = printed(name)
      has(out, "Table 1: Before", "Table 2: Pasted", "Table 3: After")
      lacks(out, "LTcaptype")
      local target, problem
      export.file({ lines = vim.split(text, "\n"), path = folder .. "/" .. name .. ".org", format = "tex" }, function(...) target, problem = ... end)
      vim.wait(30000, function() return target or problem end, 10)
      T.eq(nil, problem)
      for _, tex in ipairs({ jobs[1].text, table.concat(vim.fn.readfile(target), "\n") }) do
        has(tex, "\\begin{verbatim}\n" .. typed:format("x") .. "\n\\end{verbatim}")
        lacks(tex, "none}\n\n" .. typed:format("\\caption{Pasted}"))
      end
    end
    setup()
    local given = folder .. "/with-capt-of"
    vim.fn.mkdir(given, "p")
    vim.fn.writefile({ "\\ProvidesPackage{capt-of}", "\\newcommand\\captionof[1]{\\def\\@captype{#1}\\caption}" }, given .. "/capt-of.sty")
    local real = vim.fn.exepath("pdflatex")
    vim.fn.writefile({ "#!/bin/sh", "TEXINPUTS=.:" .. given .. ": export TEXINPUTS", "exec " .. real .. ' "$@"' }, given .. "/pdflatex")
    vim.uv.fs_chmod(given .. "/pdflatex", 493)
    setup({ export = { latex = given .. "/pdflatex" } })
    for _, class in ipairs({ "article", "scrartcl", "scrbook", "memoir" }) do
      for _, line in ipairs({ "\\newcommand{\\zz}{}", "\\usepackage{capt-of}" }) do
        local text = "#+latex_class: " .. class .. "\n#+latex_header: " .. line .. "\n* A\nx\n#+latex: \\begin{minipage}{5cm}\\captionof{table}{Own}\\end{minipage}"
        answering({ 1 }, function() T.eq({ class, {} }, { class, (select(3, pdf_of("capt-" .. class, text))) }) end)
        has(printed("capt-" .. class), "Own")
      end
    end
  end)

  T.test("slides can hold a list of the headings", function()
    setup()
    local text = "#+latex_class: beamer\n#+options: H:2 toc:nil\n* Outline\n** Plan\n#+toc: headlines 1\n* Alpha\n** Beta\nx\n* Gamma\n** Delta\ny"
    local jobs = watched(function() answering({ 1 }, function() T.eq({}, select(3, pdf_of("outline", text))) end) end)
    local target, problem
    answering({ 1 }, function()
      export.file({ lines = vim.split(text, "\n"), path = folder .. "/outline-tex.org", format = "tex" }, function(...) target, problem = ... end)
      vim.wait(30000, function() return target or problem end, 10)
    end)
    T.eq(nil, problem)
    local tex = table.concat(vim.fn.readfile(target), "\n")
    for _, out in ipairs({ jobs[1].text, tex }) do
      local plan = out:match("\\begin{frame}{Plan}(.-)\\end{frame}")
      has(plan, "\\hyperlink{outline}{1 Outline}", "\\hyperlink{alpha}{2 Alpha}", "\\hyperlink{gamma}{3 Gamma}")
      lacks(plan, "Beta", "Delta")
    end
    has(printed("outline"):gsub("%s+", " "), "1 Outline", "2 Alpha", "3 Gamma")
  end)

  T.test("links to headings above the slides lead to their first slide", function()
    setup()
    local text = "#+latex_class: beamer\n#+options: H:3 toc:nil\n* Outline\n** Low\n*** Plan\n#+toc: headlines 2\n[[Beta]]\n* Alpha with a title that is so long that pandoc writes it on two lines of text\n:PROPERTIES:\n:CUSTOM_ID: alpha\n:END:\n"
      .. "** Beta\n*** First\n#+attr_beamer: :overlay <+->\n- x\n- y\n*** Second\n#+begin_example\n\\strapsorgabove[1]{typed}}\nz\n#+end_example\n"
      .. "* Größe\nwords\n** Delta\n*** Third\ny"
    for _, line in ipairs({ "", "#+latex_header: \\AtBeginSection{}\\AtBeginSubsection{}\n" }) do
      local logs, latex = {}, require("straps-org.latex")
      local jobs = watched(function()
        local make = latex.make
        latex.make = function(job, done) return make(job, function(result) logs[#logs + 1] = result.log done(result) end) end
        answering({ 1 }, function() T.eq({}, select(3, pdf_of("above", line .. text))) end)
      end)
      T.eq(1, #jobs)
      lacks(logs[1], "does not exist", "same identifier")
      has(jobs[1].text, "\\begin{verbatim}\n\\strapsorgabove[1]{typed}}\nz\n\\end{verbatim}")
      local places = {}
      for page, name in vim.fn.system({ "pdfinfo", "-dests", folder .. "/above.pdf" }):gmatch("(%d+) %[[^\n]-%] \"([^\"]+)\"") do places[name] = tonumber(page) end
      T.eq(line == "" and { 2, 3, 5, 6, 10, 12 } or { 2, 2, 3, 3, 6, 7 },
        { places.outline, places.low, places.alpha, places.beta, places.gruf6udfe, places.delta })
    end
  end)

  T.test("a heading above the slides with only notes makes no slide", function()
    setup()
    local notes = "#+begin_notes\n%s\n#+end_notes\n"
    local text = "#+latex_class: beamer\n#+options: H:2 toc:nil\n#+latex_header: \\AtBeginSection{}\n* Only\n" .. notes:format("one\n\n- two")
      .. "* Env\n** N :B_note:\n:PROPERTIES:\n:BEAMER_env: note\n:END:\nthree\n* Words\nfour\n" .. notes:format("five") .. "-----\n* Last\n** Slide\nsix"
    local jobs = watched(function() answering({ 1 }, function() T.eq({}, select(3, pdf_of("notes-only", text))) end) end)
    has(jobs[1].text, "\\label{only}\n\n\\note{one\n\n\\begin{itemize}\n\\tightlist\n\\item\n  two\n\\end{itemize}}\n\n\\mode<all>{\\strapsorgabove{env}}\n",
      "\\label{env}\n\n\\note{\\textbf{N}\n\nthree}\n\n\\mode<all>{\\strapsorgabove{words}}\n",
      "\\begin{frame}{Words}\nfour\n\n\\note{five}\n\\end{frame}\n\n\\begin{frame}\n\\end{frame}\n\n\\mode<all>{\\strapsorgabove{last}}\n")
    lacks(printed("notes-only"), "Only", "Env")
  end)

  T.test("a note heading that holds slides keeps the link to the next heading", function()
    setup()
    local text = "#+latex_class: beamer\n#+options: H:2 toc:nil\n* Part\n:PROPERTIES:\n:BEAMER_env: note\n:END:\n** Slide\ntext\n* Next\n** Two\n[[Next]]"
    local jobs = watched(function() answering({ 1 }, function() T.eq({}, select(3, pdf_of("note-slides", text))) end) end)
    has(jobs[1].text, "\n\\mode<all>{\\strapsorgabove{next}}\n\n\\section{Next}")
    lacks(jobs[1].text, "]{next}")
  end)

  T.test("only slides of plain parts are broken into several", function()
    setup()
    put_image("good.png")
    local function slide(name, body, option)
      return "* " .. name .. "\n:PROPERTIES:\n:BEAMER_OPT: " .. (option or "allowframebreaks") .. "\n:END:\n" .. body .. "\n"
    end
    local plain = { "Words *b* /i/ _u_ =c= +s+ a_{1} < > \\alpha \\LaTeX [[https://x.y][link]] \\(a<b\\)[fn:1]\n#+begin_quote\nq\n#+end_quote",
      "- a\n  1. b\n- [ ] c\n\n\\[ x \\]\n\\begin{align}\na &= b\n\\end{align}\n- t :: d", "#+caption: C\n| a |\n\n| a | " .. ("long "):rep(40) .. " |",
      "#+begin_src c\nint a; // \\pause <2->\n#+end_src\n: \\only<2>{x}\n: \\mine" }
    vim.list_extend(plain, { "a\n#+latex: \\framebreak\nb\n#+latex: \\footnotesize \\bigskip\n#+latex: \\vspace{1em} % \\pause\nc\n#+latex: \\framebreak[2]",
      "<<spot>> [[spot]] [[*Last]] \\( \\R \\) \\( \\hatted{x} \\) \\( \\never \\likewise \\paired{a}{b} \\) /a/ bc \\( \\again \\) a^{b} \\(\\textcolor{red}{x}\\)", "\\words{x}\n#+latex: \\words{y}\n#+latex: \\size" })
    local other = { { "[[./good.png]]", "\\includegraphics" }, { "\\[ x \\pause y \\]", "\\pause" }, { "#+latex: \\textbf{\\bigskip}", "\\textbf{\\bigskip}" },
      { "a\n#+latex: \\mine\nb", "\\mine" }, { "\\mine{}", "\\mine" }, { "\\( \\minetoo \\)", "\\minetoo" }, { "\\[ x \\invisible{y} \\]", "\\invisible" },
      { "\\( a \\sim b \\)", "\\sim" }, { "\\( \\mathbf<2>{x} \\)", "\\mathbf" }, { "\\( \\through \\)", "\\through" }, { "\\( \\longer \\)", "\\longer" },
      { "\\( \\copied \\)", "\\copied" }, { "\\( \\angled \\)", "\\angled" }, { "\\parts{}", "\\parts" },
      { "\\( \\twice \\)", "\\twice" }, { "\\( \\delim. \\)", "\\delim" }, { "\\( \\inmost \\)", "\\inmost" }, { "\\( \\braced \\)", "\\braced" }, { "\\( \\coded \\)", "\\coded" },
      { "#+attr_beamer: :overlay <+->\n- a\n- b", "\\begin{itemize}[<+->]" }, { "#+latex: \\begin{block}{T}<2->\nx\n#+latex: \\end{block}", "\\begin{block}" },
      { "#+latex: \\onslide+<2->{\na\n#+latex: }", "\\onslide" }, { "#+latex: \\onslide*<2>{\na\n#+latex: }", "\\onslide" },
      { "** In :B_exampleblock:\nx", "\\begin{exampleblock}" }, { "#+latex: {\\small x}", "{\\small x}" }, { "#+latex: \\small x", "\\small x" }, { "#+latex: \\emph{a} b", "\\emph{a} b" },
      { "#+latex: \\textbf<2>{x}", "\\textbf<2>" } }
    local header = [[
\newcommand{\mine}{\pause}
\newcommand{\minetoo}{\pause}
\renewcommand{\textsuperscript}[1]{#1}
\renewcommand{\sim}{\pause}
\newcommand{\R}{\mathbb{R}}
\newcommand{\hatted}[1]{\R\hat{#1}}
\newcommand{\again}{\R}
\newcommand{\words}[1]{\emph{#1}}
\newcommand{\size}{\small}
\newcommand{\through}{\minetoo}
\newcommand{\longer}[1][x]{%
  a \{ \relax}
\let\copied=\pause
\newcommand{\angled}{\mathbf<2>{x}}
\newcommand{\parts}{\begin{columns}\end{columns}}
\newcommand{\twice}{\pause}
\renewcommand{\twice}{x}
\let\likewise=\alpha
\def\delim.{\pause}
\def\paired#1#2{\mathbf{#1#2}}
\makeatletter\newcommand{\inmost}{\@empty}\makeatother
\newcommand{\braced}{\} \pause}
\newcommand{\coded}{^^5cpause}
\def\never{\never}
\def\never{x}]]
    local lines = { "#+latex_class: beamer\n#+options: H:1 toc:nil\n#+latex_header: " .. (vim.trim(header):gsub("\n", "\n#+latex_header: ")) }
    for at, body in ipairs(plain) do lines[#lines + 1] = slide("Plain" .. at, body) end
    for at, each in ipairs(other) do lines[#lines + 1] = slide("Other" .. at .. "x", each[1]) end
    lines[#lines + 1] = "* Last\nx\n"
    lines[#lines + 1] = slide("Value", "valone\n\\pause\nvaltwo", "t,allowframebreaks=0.9,b")
    local problems
    local jobs = watched(function()
      answering({ 1 }, function() problems = select(3, pdf_of("plain-parts", table.concat(lines, "\n") .. "\n[fn:1] Note.")) end)
    end)
    local text = table.concat(problems, "\n")
    for at in ipairs(plain) do has(jobs[1].text, "allowframebreaks]{Plain" .. at .. "}") end
    for at, each in ipairs(other) do
      has(text .. "\n", "the slide Other" .. at .. "x holds " .. each[2] .. ", and LaTeX could lose some of its text\n")
      lacks(jobs[1].text, "allowframebreaks]{Other" .. at .. "x}")
    end
    lacks(text, "the slide Plain")
    has(jobs[1].text, "\\begin{frame}[t,b]{Value}")
    has(printed("plain-parts"), "valone", "valtwo")
    for _, sign in ipairs({ "\\value{beamerpauses}", "." }) do
      local doc = { defined = {}, own_raw = {}, problems = {} }
      has(require("straps-org.pandoc").with_frames("\\begin{frame}[allowframebreaks]{X}\na\\footnote<" .. sign .. "->[frame]{n}\n\\end{frame}", doc, ""), "allowframebreaks")
      T.eq({}, doc.problems)
    end
  end)

  T.test("chapters before and after the main part, deep headings and lists of headings have LaTeX's numbers", function()
    setup()
    put_image("good.png")
    local function numbers(name, text)
      answering({ 1 }, function() T.eq({}, select(3, pdf_of(name, text))) end)
      return (printed(name):gsub("%f[%s][. ]+%f[%s]", " "):gsub("[ \t]+", " "))
    end
    local filler = ("word "):rep(1200)
    local body = "#+options: toc:nil\n\\frontmatter\n* Preface\n" .. filler .. "\n\\mainmatter\n#+toc: headlines 2\n* Alpha\n#+toc: headlines 1 local\n** Beta\n#+toc: headlines 1 local\n*** Gamma\n**** Delta\n"
      .. "\\label{d} see \\ref{d}.\n***** Eps\n**** Zeta\n*** Eta\n**** Theta\n* Iota\n#+toc: headlines 1 local\n** Kappa\n\\appendix\n* Lam\n** Mu\n*** Nu\n**** Xi\n\\backmatter\n* Omega\n" .. filler
    for _, class in ipairs({ "book", "scrbook", "memoir" }) do
      local out = numbers("front-" .. class, "#+latex_class: " .. class .. "\n" .. body)
      has(out, "1 Alpha", "1.1 Beta", "1.1.1 Gamma", "1.1.1.1 Delta", "see 1.1.1.1.", "1.1.1.1.1 Eps", "1.1.1.2 Zeta", "1.1.2.1 Theta", "2 Iota", "A Lam", "A.1.1.1 Xi")
      lacks(out:lower(), "0 preface", "a omega", "1 preface", "b omega")
      lacks(out, "\\", "Chapter 1")
      T.eq({ 3, 3, 2 }, { select(2, out:gsub("1%.1 Beta", "")), select(2, out:gsub("2%.1 Kappa", "")), select(2, out:gsub("1%.1%.1 Gamma", "")) })
    end
    local out = numbers("roman-deep", "#+options: toc:nil\n#+latex_header: \\renewcommand{\\thesection}{\\Roman{section}}\n#+latex_header: \\setcounter{section}{4}\n"
      .. "#+toc: headlines 1\n* Aa\n** Bb\n*** Cc\n**** Dd")
    has(out, "V.1.1.1 Dd")
    T.eq(2, select(2, out:gsub("V Aa", "")))
    out = numbers("limited-deep", "#+options: toc:nil\n#+latex_header: \\setcounter{secnumdepth}{2}\n* Aa\n** Bb\n*** Cc\n**** Dd")
    has(out, "1.1 Bb", "Dd")
    lacks(out, "1.1.1")
    out = numbers("seven", "#+options: toc:nil H:7\n#+latex_class: report\n* Aa\n** Bb\n*** Cc\n**** Dd\n***** Ee\n****** Ff\n******* Gg\n******* Hh")
    has(out, "1.1.1.1.1.1 Ff", "1.1.1.1.1.1.1 Gg", "1.1.1.1.1.1.2 Hh")
    out = numbers("no-levels", "#+options: toc:nil H:0\n* Aa\n** Bb\n* Cc")
    has(out, "1 Aa", "1.1 Bb", "2 Cc")
    out = numbers("memoir-none", "#+latex_class: memoir\n#+options: toc:nil num:nil\n* Aa\n** Bb\n#+caption: Cap\n| a |")
    lacks(out, "1 Aa", "1.1 Bb")
    has(out, "Table 1: Cap")
    has(numbers("memoir-own", "#+latex_class: memoir\n#+options: toc:nil\n#+latex_header: \\setcounter{secnumdepth}{0}\n* Aa\n** Bb\n"), "1 Aa", "\nBb")
    local image = numbers("head-image", "#+latex_class: scrbook\n#+options: toc:nil\n* Logo [[./good.png]] here\n:PROPERTIES:\n:UNNUMBERED: t\n:END:\n" .. filler)
    T.eq(true, select(2, image:gsub("Logo here", "")) > 0)
    for _, line in ipairs({ "\\captionsetup{labelfont=bf}", "\\usepackage[labelfont=bf]{caption}", "\\setkomafont{captionlabel}{\\bfseries}" }) do
      local class = line:find("koma") and "#+latex_class: scrartcl\n" or ""
      if line:find("^\\captionsetup") then line = "\\usepackage{caption}\n#+latex_header: " .. line end
      answering({ 1 }, function()
        T.eq({ "the settings for captions (\\captionsetup, the package caption, \\setkomafont) have no effect on the captions of #+caption" },
          select(3, pdf_of("captions", class .. "#+latex_header: " .. line .. "\n#+caption: Cap\n| a |")))
        T.eq({}, select(3, pdf_of("no-captions", class .. "#+latex_header: " .. line .. "\n| a |")))
      end)
    end
    answering({ 1, 1, 1 }, function()
      for _, line in ipairs({ "\\usepackage{caption}", "\\usepackage[ ]{caption}", "% \\captionsetup{labelfont=bf}" }) do
        T.eq({}, select(3, pdf_of("captions", "#+latex_header: " .. line .. "\n#+caption: Cap\n| a |")))
      end
    end)
    answering({}, function()
      T.eq({ 'the command \\frontmatter is printed as typed (under the heading "A": "\\frontmatter")' }, select(3, pdf_of("no-front", "* A\n\\frontmatter")))
    end)
    numbers("dutch", "#+latex_class: boek\n* Aa\n** Bb")
    has(printed("dutch"):gsub("[ \t]+", " "), "1 Aa", "1.1 Bb")
    has(made("txt", "| / |\n| /etc |\n| / |"), "/", "/etc")
    T.eq(3, select(2, made("html", "| / |\n| /etc |\n| / |"):gsub("<td[^>]*>/", "")))
  end)

  T.test("a row that starts with a slash stays when it holds text", function()
    setup()
    local tables = { "| Path | Use |\n|---+---|\n| / | rootq |\n| /etc | configq |\n| / | 5q |\n| / | < 7q |", "| | Useq |\n|---+---|\n| / | rootq |\n| # | configq |" }
    for at, text in ipairs(tables) do
      for _, format in ipairs({ "html", "md", "txt" }) do
        local out = made(format, text)
        has(out, "rootq", "configq", "Use")
        T.eq(true, out:find("/%s*[|<\n ]") ~= nil)
      end
      for _, format in ipairs({ "pdf", "tex", "docx", "odt", "rst", "epub" }) do
        local target
        export.file({ lines = vim.split("#+options: toc:nil\n" .. text, "\n"), path = folder .. "/slash" .. at .. ".org", format = format },
          function(made_file) target = made_file end)
        vim.wait(20000, function() return target end, 10)
        local inside = { docx = "word/document.xml", odt = "content.xml", epub = "EPUB/text/ch001.xhtml" }
        local out = format == "pdf" and vim.fn.system({ "pdftotext", target, "-" }) or inside[format]
          and vim.fn.system({ "unzip", "-p", target, inside[format] }) or table.concat(vim.fn.readfile(target), "\n")
        has(out, "rootq", "configq")
        if at == 1 then has(out, "5q", "7q") end
      end
    end
    for _, mark in ipairs({ "| / | < | > |", "| / | <> | |", "| / | <5> | <r3> |" }) do
      local out = made("txt", "| Name | N | M |\n|---+---+---|\n" .. mark .. "\n| Apple | 1 | 2 |")
      lacks(out, "/", "<", ">")
      has(out, "Apple")
      lacks(made("txt", "| | N | M |\n|---+---+---|\n" .. mark .. "\n| # | 1 | 2 |"), "/", "<", "#")
    end
  end)

  T.test("a title note is not part of the name of a web book, and the contents have a title in the language", function()
    setup()
    if vim.fn.executable("unzip") == 0 then return end
    local text = "#+title: Tides[fn:1]\n#+language: sv\n* One\nx\n\n[fn:1] note"
    local targets = {}
    for _, format in ipairs({ "epub", "odt" }) do
      export.file({ lines = vim.split(text, "\n"), path = folder .. "/named.org", format = format }, function(target) targets[format] = target end)
      vim.wait(20000, function() return targets[format] end, 10)
    end
    has(vim.fn.system({ "unzip", "-p", targets.epub, "EPUB/content.opf" }), ">Tides</dc:title>")
    has(vim.fn.system({ "unzip", "-p", targets.epub, "EPUB/text/title_page.xhtml" }), "Tides<sup>1</sup>")
    has(vim.fn.system({ "unzip", "-p", targets.odt, "content.xml" }), ">Innehåll<")
    has(made("txt", text), "Innehåll\n")
    has(made("txt", "#+options: toc:nil\n#+language: sv\n#+toc: headlines 1\n* One"), "Innehåll\n")
  end)

  T.test("marks and formulas inside other marks are apart in reStructuredText", function()
    setup()
    put("inner.org", "x")
    local target, problem
    export.file({ lines = { "#+caption: The =tool= $x$ note[fn:1]", "| a |", "", "- =-v= :: text /it *b* c/", "", "[fn:1] n" }, path = folder .. "/inner.org", format = "rst" },
      function(...) target, problem = ... end)
    vim.wait(20000, function() return target or problem end, 10)
    local text = table.concat(vim.fn.readfile(target), "\n")
    has(text, "*The* ``tool`` :math:`x` *note*", "- ``-v``: text *it* **b** *c*", "\n.. [1]\n   n")
  end)

  T.test("a language without files and an image that LaTeX refuses give a PDF without them", function()
    setup()
    put_image("good.png")
    local latex, texts = require("straps-org.latex"), {}
    local make = latex.make
    latex.make = function(job, done)
      texts[#texts + 1] = job.text
      local name = next(job.images)
      local log = name and "!pdfTeX error: pdflatex (file ./" .. name .. "): libpng: bad" or #texts == 2 and "! Package babel Error: Unknown option" or ""
      done({ bytes = log == "" and "%PDF" or nil, problem = log ~= "" and log or nil, log = log, found = {} })
    end
    local target, problem, problems = pdf_of("greek", "#+language: el\n[[file:good.png]]")
    latex.make = make
    table.sort(problems)
    T.eq({ folder .. "/greek.pdf", nil, 3, { "LaTeX here cannot use the language el, so words are divided as in English",
      "the image good.png is left out: the file is damaged" } }, { target, problem, #texts, problems })
    has(texts[2], "greek,")
    lacks(texts[3], "greek,", "includegraphics{")
  end)
end

if vim.fn.executable("pandoc") == 1 then
  T.test("Word files hold the title once, images, notes and raised text", function()
    setup()
    local image = io.open(folder .. "/pic.png", "wb")
    image:write(vim.base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"))
    image:close()
    local target = run_pandoc("word", "#+title: My title\n* One {x} ~k~\nH_{2}O x^2 _under_ a~b text[fn:1] [[file:pic.png]] [[https://a.invalid/p.png]]\n<<spot>> [[spot]]\n\n[fn:1] The note.")
    local native = vim.system({ "pandoc", "-s", "-f", "docx", "-t", "native", target }):wait().stdout
    has(native, 'Subscript [ Str "2" ]', 'Superscript [ Str "2" ]', 'Underline [ Str "under" ]', "Image", "Note [", '"a~b"', '"{x}"', '"https://a.invalid/p.png"')
    T.eq(1, select(2, native:gsub('Str "title"', "")))
  end)
end

if vim.fn.executable("pandoc") == 1 then
  T.test("a formula reaches other formats as a formula only", function()
    setup()
    local fence = "```"
    local lines = { "#+options: toc:9", "\\begin{align}", "a &= b", "- c", "+ d", "\\end{align}", "", "\\begin{equation*}", fence .. "{=openxml}", "<w:p/>RAWXML", fence,
      fence .. "{=rst}", ".. include:: /etc/hostname", fence, "\\end{equation*}", "", "in \\(x `<b>y</b>`{=html} `z`\\) line", "", ".. include:: /etc/hostname", "",
      "end" }
    lines = vim.list_extend({ "* Kept", ":PROPERTIES:", ":CUSTOM_ID: straps-org-lang", ":END:" }, lines)
    local made, count = {}, 0
    for _, format in ipairs({ "docx", "rst", "tex", "epub" }) do
      export.file({ lines = lines, path = folder .. "/formula.org", format = format }, function(path, problem) made[format], count = path or problem, count + 1 end)
    end
    vim.wait(30000, function() return count == 4 end, 10)
    local function read(format, to) return vim.system({ "pandoc", "-f", format, "-t", to, made[format] }):wait().stdout end
    local word = read("docx", "native")
    has(word, "DisplayMath", "b - c + d", "RAWXML", 'Str "Kept"')
    lacks(word, "BulletList")
    local rst = table.concat(vim.fn.readfile(made.rst), "\n")
    has("\n" .. rst, ":math:`x '<b>y</b>'{=html} 'z'`", "   a &= b\n   - c", "\n\\.. include:: /etc/hostname", "Kept")
    lacks("\n" .. rst, "\n.. include::", "\nx\n")
    has(table.concat(vim.fn.readfile(made.tex), "\n"), "\\begin{align}\na &= b\n- c\n+ d\n\\end{align}", "\\setcounter{tocdepth}{6}", "{Kept}\\label{straps-org-lang}")
    lacks(read("epub", "native"), "Strong", "BulletList")
  end)

  T.test("pandoc cannot fetch or read files, and other images are named", function()
    setup()
    local outside = vim.fn.tempname()
    vim.fn.mkdir(outside, "p")
    vim.fn.writefile({ "OUTSIDE-SECRET" }, outside .. "/s.png")
    vim.uv.fs_symlink(outside .. "/s.png", folder .. "/link.png")
    local command
    local real = vim.system
    vim.system = function(words, options, done)
      command = words
      return real(words, options, done)
    end
    local text = ("[[file:%s/s.png]]\n\n[[file:link.png]]\n\n[[file:none.png]]\n\n[[file:file\\:///%s/s.png?x.png]]\n\n#+begin_![r](%s/s.png)\nx\n#+end_![r](%s/s.png)"):format(outside, outside, outside, outside)
    local target, doc
    put("out.org", text)
    export.file({ lines = vim.split(text, "\n"), path = folder .. "/out.org", format = "docx" }, function(path, _, read) target, doc = path or false, read end)
    vim.wait(20000, function() return target ~= nil end)
    vim.system = real
    T.eq(true, vim.tbl_contains(command, "--sandbox"))
    T.eq(4, #doc.problems)
    has(table.concat(doc.problems, "\n"), "link.png is left out: outside", "none.png is left out: there is no such file")
    local media = vim.fn.tempname()
    vim.system({ "pandoc", "-f", "docx", "-t", "plain", "--extract-media", media, target }):wait()
    T.eq(0, #vim.fn.globpath(media, "**/*.*", false, true))
  end)
end

T.test("text of the file cannot become Markdown of its own", function()
  local picture = "![r](http://h.invalid/p.png)"
  for name, text in pairs({ math = "a \\(a$ " .. picture .. " $b\\) z", block = "\\begin{align}\n$$\n\n" .. picture .. "\n\n$$\n\\end{align}",
    special = "#+begin_" .. picture .. "\nx\n#+end_" .. picture, email = "#+options: email:t\n#+email: " .. picture .. "\ntext",
    state = "#+todo: " .. picture .. "z | DONE\n* " .. picture .. "z head", target = "[[file:a> ) !\\[r\\](http://h.invalid/p.png)][q]]",
    entity = "[[file:&#104;ttp://h.invalid/p.png]]" }) do
    local md = made("md", text)
    if vim.fn.executable("pandoc") == 1 then
      local native = vim.system({ "pandoc", "-f", "gfm+tex_math_dollars", "-t", "json" }, { stdin = md }):wait().stdout
      local fetched = {}
      local function visit(node)
        if type(node) ~= "table" then return end
        if node.t == "Image" and node.c[3][1]:find("^http") then fetched[#fetched + 1] = node.c[3][1] end
        for _, each in pairs(node) do visit(each) end
      end
      visit(vim.json.decode(native))
      T.eq({ name, {} }, { name, fetched })
    end
  end
  has(made("md", "\\begin{align}\nx &= \\text{$y$}\n\\end{align}"), "\\text{$y$}")
  lacks(made("md", "#+begin_src c\n`\r`\r`\nx\n#+end_src"), "\r")
end)

T.test("hidden results stay hidden wherever they stand", function()
  local far = "#+name: X\n#+begin_src sh :exports none\nHID\n#+end_src\n\npara\n\n#+RESULTS: x\n: RES"
  lacks(body(far), "HID", "RES")
  has(body(far:gsub("none", "both")), "HID", "RES")
  lacks(body("a src_sh[:exports none]{x} {{{results(=INL=)}}} b"), "INL")
  has(body("a src_sh[:exports results]{x} {{{results(=INL=)}}} b"), "INL")
  local calendar = made("ics", "* E\n<2026-01-05 Mon>\n#+begin_src sh :exports none\nHID\n#+end_src\n#+begin_src sh\nSEEN\n#+end_src")
  lacks(calendar, "HID", "exports")
  has(calendar, "SEEN")
end)

T.test("a block that a heading ends is no block, and a link to an anchor is no image", function()
  put("inc.org", "INCLUDED")
  has(body("#+begin_example\n* H\n#+include: inc.org\n#+end_example"), "INCLUDED")
  lacks(body("#+begin_example\n#+include: inc.org\n#+end_example"), "INCLUDED")
  lacks(body("[[#p.png]]\n* P\n:PROPERTIES:\n:CUSTOM_ID: p.png\n:END:"), "<img")
end)

T.test("a pandoc that makes nothing leaves the file alone", function()
  setup()
  local bin, before = vim.fn.tempname(), vim.env.PATH
  vim.fn.mkdir(bin, "p")
  vim.fn.writefile({ "#!/bin/sh", "exit 0" }, bin .. "/pandoc")
  vim.fn.setfperm(bin .. "/pandoc", "rwxr-xr-x")
  vim.env.PATH = bin .. ":" .. before
  local target, problem
  export.file({ lines = { "a" }, path = folder .. "/none.org", format = "docx" }, function(...) target, problem = ... end)
  vim.wait(5000, function() return target or problem end)
  vim.env.PATH = before
  T.eq({ "pandoc made no file", 0 }, { problem, vim.fn.filereadable(folder .. "/none.docx") })
end)

if vim.fn.executable("pandoc") == 1 then
  T.test("pandoc fetches nothing, gets its own raw blocks and keeps ids and levels", function()
    setup()
    put("secret.txt", "secret")
    local seen
    local real = vim.system
    vim.system = function(command, options, done)
      seen = options.stdin
      return real(command, options, done)
    end
    run_pandoc("raw", "#+md: ![r](http://127.0.0.1:9/x.png)\n#+begin_export md\n![s](secret.txt)\n#+end_export\n#+begin_src {=html}\n<img src=\"http://127.0.0.1:9/y.png\">\n#+end_src\n[[https://127.0.0.1:9/z.png]]\n#+begin_export latex\n\\foo\n#+end_export")
    vim.system = real
    lacks(seen, "secret", "![", "{=", "\\foo")
    local function as_tex(name, text)
      put(name .. ".org", text)
      local target
      export.file({ lines = vim.split(text, "\n"), path = folder .. "/" .. name .. ".org", format = "tex" }, function(path) target = path or false end)
      vim.wait(20000, function() return target ~= nil end)
      return table.concat(vim.fn.readfile(target), "\n")
    end
    local tex = as_tex("t", "#+title: Rep {{{v}}} *b*[fn:1]\n#+author: true\n#+macro: v 1.2\n#+latex: \\foo\n* One\n:PROPERTIES:\n:CUSTOM_ID: a/1\n:END:\n@@latex:\\bar@@ $x$ 5$/kg :smile:\n#+begin_export latex\n\\baz\n#+end_export\n[[#a/1][go]]\n\n[fn:1] note")
    has(tex, "\\foo", "\\bar", "\\baz", "\\section{", "\\label{a-1}", "\\hyperref[a-1]", "Rep 1.2 \\textbf{b}", "\\author{true}", "5\\$/kg :smile:", "note")
  end)
end

T.test("text is neither lost nor doubled", function()
  setup()
  has(body("#+begin_export html\n<b>raw</b>\n#+end_export"), "<b>raw</b>")
  has(made("md", "#+begin_export md\nraw one\n#+end_export"), "raw one")
  has(body("- p\n\n  2026 was a year"), "<p>p</p>", "<p>2026 was a year</p>")
  has(body("- one\n- two"), "<li>one</li>")
  has(made("md", "- p\n\n  2026 was\n  #+begin_src lua\n  a\n\n  -- b\n  #+end_src"), "- p\n\n  2026 was", "a\n\n  -- b")
  has(made("md", "- p\n  - q"), "- p\n  - q")
  has(made("txt", "- p\n\n  2026"), "- p\n\n  2026")
  has(body("- a\n- d :: e"), "a", "<strong>d</strong>: e")
  put("sub.org", "note of the sub[fn:1] [[file:pic.png]]\n\n[fn:1] sub note")
  vim.fn.mkdir(folder .. "/deep", "p")
  put("deep/s.org", "[[file:pic.png]] [[file:/x/y.png]]")
  local text = made("html", "x[fn:1]\n\n#+include: sub.org\n#+include: deep/s.org\n\n[fn:1] own note")
  has(text, "own note", "sub note", 'src="pic.png"', 'src="deep/pic.png"', 'src="/x/y.png"')
  has(made("md", "src_python{1+1} {{{results(=2=)}}}"), "`2`")
end)

T.test("setup files, odd options and lists of names", function()
  setup()
  put("setup.org", "#+macro: sm SETUPMACRO\n#+author: Setup\n#+title: From setup\n#+options: todo:nil H:nil")
  local text = made("md", "#+setupfile: setup.org\n#+title: Own\n#+macro: own OWNMACRO\n* TODO A\n{{{sm}}} {{{own}}}")
  has(text, "SETUPMACRO OWNMACRO", "Setup", "# Own")
  lacks(text, "TODO", "From setup")
  local tasks = made("md", '#+options: tasks:("TODO") d:(not "KEEP")\n* TODO A\n* DONE B\n* C\n:KEEP:\nkept\n:END:\n:OTHER:\nother\n:END:')
  has(tasks, "A", "C", "other")
  lacks(tasks, "B", "kept")
  lacks(body("* A\n#+begin_comment\nx\n#+end_comment\n* Footnotes\n[fn:1] n"), "Footnotes")
  local _, commented = made("md", "#+begin_comment\nx\n#+end_comment")
  T.eq({}, commented.problems)
  local marked = body("| / | <  | > |\n| # | a | b |\n|   | c | d |")
  has(marked, "<td>a</td><td>b</td>")
  lacks(marked, "&lt;", "#<")
end)

T.test("contents, quotes, numbers of lines and ids", function()
  setup()
  local html = made("html", "* Two {{{n}}}\n* H [fn:: a [b] c]\n* <<spot>>S\n* Off\n:PROPERTIES:\n:UNNUMBERED: notoc\n:END:")
  local nav = html:match("<nav>.-</nav>")
  has(nav, "Two 1", ">H</a>")
  has(html, "Two 1</h2>")
  lacks(nav, "c]", "spot\"", "Off")
  has(body('#+options: \':t\n"*b*" and *"c"* (\'d\')'), "“<strong>b</strong>”", "<strong>“c”</strong>", "(‘d’)")
  local ids = body("* Results\n* Note 1\n<<results>> [[results]] a[fn:: n]")
  has(ids, 'id="results"', '<span id="results-2">', 'href="#results-2"')
  T.eq(1, select(2, made("html", "#+options: toc:nil\n* Note 1\na[fn:: n]"):gsub('id="note%-1"', "")))
  has(body("#+begin_src c -n 5\na\nb\n#+end_src\n#+begin_src c +n\nc\n#+end_src"), 'data-n="6"', 'data-n="7"')
  has(body("#+caption: a & b\n[[file:x.png]]"), 'alt="a &amp; b"')
  has(made("md", "&lt;"), "\\&lt;")
  lacks(body("[[file:javascript:alert(1)][x]]"), 'href="javascript')
  has(body("$x$ and $$y$$\n\n\\begin{align}\na\n\\end{align}"), "\\(x\\)", "\\[y\\]", '<div class="math">')
end)

T.test("links lead to a place that the file has", function()
  setup()
  local html, doc = made("html", "[[gone]] [[tab]] [[lst]] [[hid]]\n#+name: lst\n- a\n#+name: tab\n| a |\n#+name: hid\n#+begin_src c :exports none\nx\n#+end_src\n* X :noexport:\n<<gone>>")
  has(html, '<ul id="lst">', 'href="#lst"', 'href="#tab"')
  lacks(html, 'href="#gone"', 'href="#hid"')
  T.eq({ "the link gone leads nowhere", "the link hid leads nowhere" }, doc.problems)
  has(made("md", "#+options: H:1\n[[tab]] [[*Low]]\n#+name: tab\n| a |\n* T\n** Low"), '<a id="tab"></a>\n\n|', '<a id="low"></a>**')
  has(body("#+begin_src c -n -r\na (ref:x)\nb (ref:y)\n#+end_src\n[[(y)]]"), '<span id="code-y">', '<a href="#code-y">2</a>')
  put("other.org", "* Alpha\n:PROPERTIES:\n:CUSTOM_ID: al pha\n:END:")
  config.setup({ files = { folder }, notebooks = folder .. "/books", notes = folder .. "/notes.org" })
  require("straps-org.index").wait()
  has(body("[[file:other.org::*Alpha][x]]"), 'href="other.html#al-pha"')
  has(body("[[file:~/x.txt][x]] [[//e.com/x.js][y]]"), 'href="' .. vim.env.HOME .. '/x.txt"', 'href="/e.com/x.js"')
  local ids = { "* A" }
  for at = 1, 3000 do vim.list_extend(ids, { "* Same", ":PROPERTIES:", ":ID: i" .. at, ":END:", "[[id:i" .. at .. "]]" }) end
  local started = vim.uv.hrtime()
  body(table.concat(ids, "\n"))
  T.eq(true, (vim.uv.hrtime() - started) / 1e9 < 1.5)
end)

T.test("id links work beside headings without an ID", function()
  local html = made("html", "* A\n* B\n:PROPERTIES:\n:ID: x-1\n:END:\n* C\n[[id:x-1][go]]")
  has(html, 'id="x-1"', 'href="#x-1">go')
end)

T.test("included parts keep notes, links, code and lists", function()
  setup()
  vim.fn.mkdir(folder .. "/deep", "p")
  put("deep/i.org", "[[https://a.b][file:pic.png]] =see file:conf.txt [fn:a: v]= [fn:a: inline sub] [[./q.org]]")
  local html = made("html", "x[fn:a]\n\n- one\n  #+include: deep/i.org\n- two\n\n[fn:a] main a")
  has(html, "main a", "inline sub", 'src="deep/pic.png"', "see file:conf.txt [fn:a: v]<", 'href="deep/q.html"')
  has(html, "</li>\n<li>two</li>")
end)

T.test("Markdown keeps plain text plain", function()
  setup()
  has(made("md", "a\n=="), "a\n\\==")
  has(made("md", "A | B\n-|-"), "\n\\-|-")
  has(made("md", "$5/kg or 6$/kg :smile: 10:30:15"), "\\$5/kg or 6\\$/kg \\:smile: 10:30:15")
  has(made("md", "1. a\n\n\n1. b"), "1. a\n\n1) b")
  has(made("md", "- a\n\n\n- b"), "- a\n\n* b")
  has(made("md", "* B [[https://q.r][lk]]"), "- [1 B lk](#b-lk)")
  local part = made("md", "#+options: toc:nil\n* A\n#+toc: headlines 1 local\n** A1\n*** A11\n* B")
  has(part, "- [1.1 A1](#a1)")
  lacks(part, "](#a11)", "](#b)")
  has(made("md", "#+title: T[fn:1]\n\n[fn:1] title note"), "# T[^1]", "title note")
end)

T.test("exports that would not end are stopped", function()
  setup()
  local macros = { "#+macro: a0 x" }
  for level = 1, 9 do macros[#macros + 1] = ("#+macro: a%d %s"):format(level, ("{{{a" .. level - 1 .. "}}}"):rep(10)) end
  has(refused(function() made("md", table.concat(macros, "\n") .. "\n{{{a9}}}") end), "too much text")
  put("i0.org", "")
  for level = 1, 9 do put(("i%d.org"):format(level), (("#+include: i%d.org\n"):format(level - 1)):rep(10)) end
  has(refused(function() made("md", "#+include: i9.org") end), "files are included")
  vim.fn.system({ "mkfifo", folder .. "/pipe.org" })
  has(refused(function() made("md", "#+include: pipe.org") end), "cannot be read")
  local many = { "* A" }
  for at = 1, 2000 do vim.list_extend(many, { "#+begin_src c", "x" .. at, "#+end_src" }) end
  local started = vim.uv.hrtime()
  made("md", table.concat(many, "\n"))
  T.eq(true, (vim.uv.hrtime() - started) / 1e9 < 2)
end)

T.test("dates in the calendar follow the standard, and private text stays out", function()
  setup()
  local function todo(text) return made("ics", "* TODO A\n" .. text) end
  local late = todo("SCHEDULED: <2026-01-09 Fri> DEADLINE: <2026-01-05 Mon 10:00>")
  has(late, "DUE:20260105T100000")
  lacks(late, "DTSTART")
  has(todo("SCHEDULED: <2026-01-01 Thu 09:00> DEADLINE: <2026-01-05 Mon>"), "DTSTART:20260101T090000", "DUE:20260105T235900")
  has(todo("DEADLINE: <2026-01-05 Mon +1w>"), "DTSTART;VALUE=DATE:20260105", "DURATION:P1D", "RRULE:FREQ=WEEKLY")
  has(todo("SCHEDULED: <2026-01-05 Mon +1w> DEADLINE: <2026-01-05 Mon +1w>"), "DTSTART;VALUE=DATE:20260105", "RRULE")
  local both = todo("SCHEDULED: <2026-01-02 Fri> DEADLINE: <2026-01-05 Mon +1w>")
  has(both, "DTSTART;VALUE=DATE:20260105", "RRULE:FREQ=WEEKLY")
  has(made("ics", "* A\n<2026-01-01 Thu 10:00>--<2026-01-03 Sat>"), "DTEND:20260103T100000")
  has(made("ics", "* A\n<2026-01-03 Sat>--<2026-01-01 Thu>"), "DTEND;VALUE=DATE:20260104")
  lacks(made("ics", "* A\n<2026-01-03 Sat 10:00-10:00>"), "DTEND")
  local text = made("ics", "* A\n:PROPERTIES:\n:WHEN: <2026-01-07 Wed>\n:END:\n:LOGBOOK:\n- secret\n:END:\nopen text <2026-01-08 Thu>\n:LOGBOOK:\n- secret\n:END:\n* B :ARCHIVE:\n<2026-01-09 Fri>")
  has(text, "open text", "20260108")
  lacks(text, "secret", "20260107", "SUMMARY:B")
  local own = made("ics", "* A <2026-01-02 Fri> b\n:PROPERTIES:\n:SECRET: pw\n:END:\nbody\n# private\n#+begin_comment\nprivate\n#+end_comment")
  has(own, "DTSTART;VALUE=DATE:20260102", "SUMMARY:A b\r\n", "DESCRIPTION:body\r\n")
end)

T.test("a link that leads nowhere is reported", function()
  setup()
  local _, doc = made("html", "[[*Nothing]] [[#no]] a[fn:gone]")
  T.eq(3, #vim.fn.uniq(vim.fn.sort(doc.problems)))
end)

T.test("calendar files", function()
  setup()
  local text = made("ics", "* TODO [#A] Pay, now; \\ :a:\nDEADLINE: <2026-12-28 Mon 10:00> SCHEDULED: <2026-12-26 Sat +2w>\n* Trip\n<2026-12-30 Wed>--<2027-01-02 Sat>\n"
    .. "* Call\n<2026-12-30 Wed 23:00-00:30>\n* DONE old\nDEADLINE: <2026-01-01 Thu>\n* Gone :noexport:\n<2026-03-03 Tue>\n* " .. ("é"):rep(80) .. "\n[2026-01-01 Thu]\n<2026-01-05 Mon +1y>")
  has(text, "BEGIN:VCALENDAR\r\n", "DUE:20261228T100000\r\n", "DTSTART:20261226T000000\r\n", "RRULE:FREQ=WEEKLY;INTERVAL=2\r\n", "SUMMARY:Pay\\, now\\; \\\\\r\n", "PRIORITY:1\r\n",
    "DTSTART;VALUE=DATE:20261230\r\nDTEND;VALUE=DATE:20270103\r\n", "DTSTART:20261230T230000\r\nDTEND:20261231T003000\r\n", "FREQ=YEARLY;INTERVAL=1", "END:VCALENDAR\r\n")
  has(text, "DTSTART;VALUE=DATE:20260105\r\nDTEND;VALUE=DATE:20260106\r\n")
  lacks(text, "old", "20260303")
  T.eq(4, select(2, text:gsub("BEGIN:V[ET]", "")))
  for line in text:gmatch("(.-)\r\n") do T.eq({ line, true, true }, { line, #line <= 75, vim.str_utfindex(line, "utf-32") ~= nil and not line:find("^ ?[\128-\191]") }) end
  has(text:gsub("\r\n ", ""), "SUMMARY:" .. ("é"):rep(80))
end)

test("without the programs a PDF becomes a page to print", function()
  H.begin({ ["a.org"] = "* One\nfirst text" }, "{ export = { pandoc = '/none/pandoc' } }")
  H.edit("a.org", 1)
  child.lua("_G.asked, _G.opened = {}, {} vim.fn.confirm = function(text) table.insert(_G.asked, text) return 1 end vim.ui.open = function(path) table.insert(_G.opened, path) return {} end")
  child.keys(",ep")
  H.settle()
  has(H.get("a.html"), "first text")
  T.eq({ 1, { H.path("a.html") } }, { child.lua("return #_G.asked"), child.lua("return _G.opened") })
  child.notices()
  child.keys(",ed")
  has(child.notices()[1], "Word needs pandoc", "https://pandoc.org/installing.html")
end)

test("only the answer of the user makes a PDF", function()
  H.begin({ ["a.org"] = "* One\ntext" }, ("{ export = { pandoc = %q, latex = %q } }"):format(program("exit 7"), pdflatex("exit 7")))
  H.edit("a.org", 1)
  child.lua("vim.fn.confirm = nil _G.asked = {} _G.real = vim.fn.confirm vim.fn.confirm = function(...) table.insert(_G.asked, (...)) return _G.real(...) end")
  for at, key in ipairs({ "<Esc>", "<CR>", "c" }) do
    child.keys(",ep" .. key)
    H.settle()
    T.eq(at, child.lua("return #_G.asked"))
    has(child.notices()[1], "nothing was written")
  end
  has(child.lua("return _G.asked[1]"), "LaTeX will process the text of this file:\n\n" .. H.path("a.org") .. "\n")
  child.keys(",epm")
  H.settle(500)
  has(child.notices()[1], "code 7")
  T.eq(4, child.lua("return #_G.asked"))
  child.keys(",ep")
  H.settle(500)
  has(child.notices()[1], "code 7")
  T.eq(4, child.lua("vim.fn.confirm = _G.real return #_G.asked"))
  child.keys(":enew<CR>")
  child.lua("vim.bo.filetype = 'org' require('straps-org.view').attach(0)")
  child.keys(",ep")
  H.settle()
  has(child.notices()[1], "save the file first")
end)

local function headless_exports()
  local here = vim.fn.tempname()
  vim.fn.mkdir(here, "p")
  vim.fn.writefile({ "* A", "x" }, here .. "/a.org")
  local options = "{ files = { '" .. here .. "' }, notebooks = '" .. here .. "/b', exporters = { u = { name = 'up', about = 'up', run = function() return 'X', 'up' end } } }"
  local function code_of(...)
    return vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "--cmd", "set noswapfile rtp^=" .. vim.fn.fnameescape(vim.o.runtimepath:match("^[^,]+")),
      "+runtime plugin/straps-org.lua", "+lua require('straps-org').setup(" .. options .. ")", here .. "/a.org", "+set filetype=org", ... }):wait(20000)
  end
  return here, code_of
end

test("a headless export that writes nothing ends with a code", function()
  local here, code_of = headless_exports()
  T.eq({ 0, 0 }, { code_of("+Org export html", "+qa").code, code_of("+qa").code })
  T.eq({ 0, 0, 1 }, { code_of("+Org export up", "+qa").code, code_of("+Org export html buffer", "+qa").code,
    code_of("+Org export html", "+Org export nothing", "+qa").code })
  local unnamed = code_of("+Org export", "+qa")
  has(unnamed.stderr, "there is no window to choose a format in, so name it, as in :Org export html. The formats are docx, html, ics,")
  T.eq(1, unnamed.code)
  vim.fn.delete(here .. "/a.html")
  vim.fn.mkdir(here .. "/a.html")
  T.eq({ 1, 0 }, { code_of("+Org export html", "+qa").code,
    code_of("+Org export html", "+call delete('" .. here .. "/a.html', 'd')", "+Org export html", "+qa").code })
end)

test("a headless export that writes nothing ends with a code, with pandoc and pdflatex", function()
  if not has_both then T.leave_out("pandoc or pdflatex is missing") end
  local here, code_of = headless_exports()
  local WAIT = "+lua vim.wait(20000, function() return vim.uv.fs_stat('" .. here .. "/a.tex') end, 20) vim.wait(50)"
  local out = code_of("+Org export pdf", "+qa")
  has(out.stderr, "Make the PDF once in a Neovim with a window")
  T.eq({ 1, 1, 0 }, { out.code, code_of("+Org export docx", "+qa").code, code_of("+Org export tex", WAIT, "+qa").code })
  local LATER = "+lua for _, name in ipairs({ 'VimLeavePre', 'VimLeave' }) do vim.api.nvim_create_autocmd(name, "
    .. "{ callback = function() io.stderr:write('<' .. name .. '>') end }) end"
  local ENDED = "Neovim ended before the export finished, so nothing was written"
  local failed = code_of("+Org export pdf", LATER, "+qa")
  has(failed.stderr, "<VimLeavePre>", "<VimLeave>")
  lacks(failed.stderr, ENDED)
  local early = code_of("+Org export docx", "+qa")
  has(early.stderr, ENDED)
  local waited = code_of("+Org export docx", "+lua vim.api.nvim_create_autocmd('VimLeave', { callback = function() "
    .. "vim.wait(6000, function() return vim.uv.fs_stat('" .. here .. "/a.docx') end, 20) vim.wait(100) end })", "+qa")
  lacks(waited.stderr, ENDED)
  has(waited.stderr, "a.docx")
  T.eq({ 0, 1, 1, 3 }, { waited.code, failed.code, early.code, code_of("+Org export pdf", "+cq 3").code })
  local without = code_of("+lua require('straps-org.config').options().export.latex = '/none/pdflatex'", "+Org export pdf", "+qa")
  has(without.stderr, "PDF needs pdflatex")
  lacks(without.stderr, "Write a web page instead")
  T.eq(1, without.code)
  local refused = code_of("+lua require('straps-org.config').options().export.pandoc = '" .. vim.fn.exepath("false") .. "'", "+Org export rst",
    "+lua vim.wait(1000)", "+qa")
  lacks(refused.stderr, ENDED)
  T.eq(1, refused.code)
end)

test("the export menu writes files, asks before it replaces, and takes one heading", function()
  H.begin({ ["a.org"] = "* One\nfirst text\n* Two\nsecond text", ["a.html"] = "mine" })
  H.edit("a.org", 3)
  child.lua("vim.fn.confirm = function() return 2 end")
  child.keys(",e")
  H.settle()
  H.settle(400)
  T.eq(true, table.concat(child.screen(), "\n"):find("calendar", 1, true) ~= nil)
  child.keys("h")
  H.settle()
  T.eq({ "mine", 1 }, { vim.trim(H.get("a.html")), #child.notices() })
  child.lua("vim.fn.confirm = function() return 1 end")
  child.keys(",eh")
  H.settle()
  has(H.get("a.html"), "first text", "second text")
  child.keys("yyp")
  child.keys(",eh")
  H.settle()
  child.lua("vim.fn.confirm = function() _G.confirmed = (_G.confirmed or 0) + 1 return 1 end")
  child.keys(",eh")
  H.settle()
  T.eq(0, child.lua("return _G.confirmed or 0"))
  child.notices()
  child.lua("vim.cmd('undo')")
  child.keys(",Em")
  H.settle()
  has(H.get("a.md"), "second text")
  lacks(H.get("a.md"), "first text")
  T.eq(1, #child.notices())
end)

test("another source asks before it replaces an export, and links follow the folder", function()
  H.begin({ ["p.org"] = "#+export_file_name: index\n* P\n[[file:pic.png]]", ["q.org"] = "#+export_file_name: index\n* Q" })
  child.lua("_G.asked = 0 vim.fn.confirm = function() _G.asked = _G.asked + 1 return 1 end")
  local function export_of(name, keys, asked)
    H.edit(name, 2)
    child.keys(keys)
    H.settle()
    T.eq({ name, keys, asked }, { name, keys, child.lua("return _G.asked") })
  end
  export_of("p.org", ",eh", 0)
  export_of("p.org", ",eh", 0)
  export_of("q.org", ",eh", 1)
  child.lua("require('straps-org.config').options().export.folder = 'out'")
  export_of("p.org", ",eh", 1)
  has(H.get("out/index.html"), 'src="../pic.png"')
end)

test("one message names every problem of an export", function()
  local function text_with(count)
    local lines = { "* A" }
    for at = 1, count do lines[at + 1] = ("[[gone%d]]"):format(at) end
    return table.concat(lines, "\n")
  end
  H.begin({ ["five.org"] = text_with(5), ["seven.org"] = text_with(7) })
  local function told_for(name, count)
    H.edit(name, 2)
    child.notices()
    T.eq({ "answer", 1 }, child.kind("gone" .. count, function() child.keys(",eh") end))
    local told = child.notices()
    T.eq(1, #told)
    for at = 1, count do has(told[1], ("the link gone%d leads nowhere"):format(at)) end
    lacks(told[1], ":messages")
    return told[1]
  end
  lacks(told_for("five.org", 5), "\n")
  has(told_for("seven.org", 7), "seven.html. 7 problems:\n")
  child.lua([=[
    _G.usual_file = require("straps-org.export").file
    require("straps-org.export").file = function(job, done)
      return usual_file(job, function(...)
        local given = { ... }
        vim.defer_fn(function() done(unpack(given, 1, 3)) end, 50)
      end)
    end
  ]=])
  child.notices()
  T.eq({ "show", 1 }, child.kind("gone7", function() child.keys(",eh") end))
  child.lua("require('straps-org.export').file = usual_file")
end)

test("own exporters and the file name of the document", function()
  H.begin({ ["a.org"] = "#+export_file_name: out/named\n* One\ntext" },
    [[{ exporters = { z = { about = "words", name = "words", run = function(doc, as) return as.markdown():upper(), "up" end } } }]])
  H.edit("a.org", 2)
  child.keys(",ez")
  H.settle()
  has(H.get("out/named.up"), "ONE", "TEXT")
  child.keys(",et")
  H.settle()
  has(H.get("out/named.txt"), "text")
end)

vim.fn.confirm, vim.api.nvim_list_uis = real_confirm, real_uis
