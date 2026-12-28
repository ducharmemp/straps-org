local T = ...
local capture, config, datetree = require("straps-org.capture"), require("straps-org.config"), require("straps-org.datetree")
local parse, templates, transfer = require("straps-org.parse"), require("straps-org.templates"), require("straps-org.transfer")
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T)
local child, test = H.child, H.test

local DAY = { year = 2026, month = 12, day = 26, hour = 9, minute = 5 }

local function outline(text)
  local lines = text == "" and {} or vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  return parse.outline(lines, settings), settings
end

local function placed(text, target, entry, empty)
  local tree, settings = outline(text)
  local ok, operation = pcall(capture.operation, tree, settings, target, vim.split(entry, "\n"), empty)
  if not ok then return type(operation) == "table" and operation.message or error(operation) end
  local out, problem = require("straps-org.batch").apply(tree, settings, { operations = { operation } }, {})
  return out and table.concat(out.lines, "\n") or problem.message
end

T.test("a template is split at its codes", function()
  local function kinds(text)
    return vim.tbl_map(function(token) return token.kind and token.kind .. ":" .. tostring(token.letter or token.code or token.format or token.path
      or token.number or "") or token.text end, templates.tokens(text))
  end
  T.eq({ "* ", "cursor:", " ", "simple:U", "x" }, kinds("* %? %Ux"))
  T.eq({ "lua:f(1, (2))", "format:%Y %A", "file:a b", "answer:2" }, kinds("%(f(1, (2)))%<%Y %A>%[a b]%\\2"))
  T.eq({ "ask:", "ask:T", "ask:t", "ask:p" }, kinds("%^{A|b|c}%^{When}T%^t%^{Effort}p"))
  T.eq({ "100", "%", " a%", "?", "%", "z" }, kinds("100% a\\%?%z"))
end)

T.test("text from outside is never read as a code", function()
  vim.fn.setreg('"', "%(error('ran')) %U")
  T.eq({ "%(error('ran')) %U|3", 0 }, { capture.expand("%?%c|%(1 + 2)", { now = DAY, origin = {} }) })
  T.eq("1766836800123456 0.5 -3", (capture.expand("%(1766836800123456) %(1 / 2) %(-3)", { now = DAY, origin = {} })))
  T.eq("- a\n- b", (capture.expand("- %i", { now = DAY, origin = { selection = "a\nb" } })))
  T.eq("[2026-12-26 Sat] <2026-12-26 Sat 09:05> 2026-W52 Saturday", (capture.expand("%u %T %<%G-W%V %A>", { now = DAY, origin = {} })))
end)

T.test("a date tree finds its place", function()
  local function put(text, tree, entry) return placed(text, { tree = tree or {}, day = DAY }, entry or "* N") end
  local full = "* 2026\n** 2026-12 December\n*** 2026-12-26 Saturday\n**** N"
  T.eq(full, put(""))
  T.eq("* 2025\n" .. full .. "\n* 2027", put("* 2025\n* 2027"))
  T.eq("* 2026\n** 2026-11 November\n** 2026-12 December\n*** 2026-12-25 Friday\n*** 2026-12-26 Saturday\n**** N\n*** 2026-12-27 Sunday",
    put("* 2026\n** 2026-11 November\n** 2026-12 December\n*** 2026-12-25 Friday\n*** 2026-12-27 Sunday"))
  T.eq("* 2026\n** 2026-12\n*** 2026-12-26\n**** old\n**** N", put("* 2026\n** 2026-12\n*** 2026-12-26\n**** old"))
  T.eq("* 2027\n" .. full:gsub("N$", "N") .. "\n* 2025", put("* 2027\n* 2025", { reversed = true }))
  T.eq("* 2026\n** 2026-W52\n*** 2026-12-26 Saturday\n**** N", put("", { kind = "week" }))
  T.eq("* 2026\n** 2026-12 December\n*** N\nx", put("", { kind = "month" }, "** N\nx"))
  T.eq("* 26\n** Dec\n- x", put("", { kind = { "%y", "%b" } }, "- x"))
end)

T.test("the first later date marks the place", function()
  T.eq("* 2025\n* 2026\n** 2026-12 December\n*** N\n* 2027\n* 2028", placed("* 2025\n* 2027\n* 2028", { tree = { kind = "month" }, day = DAY }, "* N"))
  T.eq("* 2025\n* Notes\n* 2026\n** 2026-12 December\n*** N", placed("* 2025\n* Notes", { tree = { kind = "month" }, day = DAY }, "* N"))
end)

T.test("a date tree stands below its heading", function()
  local function put(text) return placed(text, { heading = { "Log" }, tree = { kind = "month" }, day = DAY }, "* N") end
  T.eq("* A\n* Log\n** 2026\n*** 2026-12 December\n**** N\n* B", put("* A\n* Log\n* B"))
  T.eq("* A\n* Log\n** 2026\n*** 2026-12 December\n**** N", put("* A"))
end)

T.test("an entry or a line takes its place below a heading", function()
  local text = "* A\n- one\n- two\n\nend\n** B\n* C"
  T.eq("* A\n- one\n- two\n\nend\n** B\n** N\n* C", placed(text, { heading = { "A" } }, "* N"))
  T.eq("* A\n- one\n- two\n\nend\n** N\n** B\n* C", placed(text, { heading = { "A" }, place = "first" }, "* N"))
  T.eq("* A\n- one\n- two\n- new\n\nend\n** B\n* C", placed(text, { heading = { "A" } }, "- new"))
  T.eq("* A\n- new\n- one\n- two\n\nend\n** B\n* C", placed(text, { heading = { "A" }, place = "first" }, "- new"))
  T.eq("* A\n- one\n- two\n\nend\nmore\n** B\n* C", placed(text, { heading = { "A" } }, "more"))
  T.eq("* A\n- one\n- two\n\nend\n** B\n*** D\ntext\n* C", placed(text, { heading = { "A", "B", "D" } }, "text"))
  T.eq("| a |\n|---|\n| 1 |\n| 2 |\nx", placed("| a |\n|---|\n| 1 |\nx", {}, "| 2 |"))
  T.eq("| a |\n|---|\n| 2 |\n| 1 |", placed("| a |\n|---|\n| 1 |", { place = "first" }, "| 2 |"))
  T.eq("* A\n\n* N\n\n\n* C", placed("* A\n* C", { titles = { "A" }, address = { path = { "A" } } }, "* N", { before = 1, after = 2 }):gsub("%*%* N", "* N"))
end)

T.test("a pattern names the place", function()
  T.eq("* A\nx\nhere\nnew\ny", placed("* A\nx\nhere\ny", { after = "^here$" }, "new"))
  T.eq("* A\nhere\n** N\n** B", placed("* A\nhere\n** B", { after = "^here$" }, "* N"))
  T.eq("* here\n** B\n** N", placed("* here\n** B", { after = "here" }, "* N"))
  T.eq("* here\nnew\nx", placed("* here\nx", { after = "here" }, "new"))
  T.eq('no line matches "z"', placed("* A", { after = "z" }, "* N"))
end)

T.test("templates are checked", function()
  local function problem(capture_options)
    local ok, err = pcall(templates.check, capture_options)
    return ok or err:gsub("^straps%-org: ", "")
  end
  T.eq(true, problem({ e = "events", er = { about = "x", template = { "* a", "b" }, datetree = { kind = "week", reversed = true } } }))
  T.eq("capture.e needs a template, or templates with keys that start with e", problem({ e = "events" }))
  T.eq("capture.a: unknown field target", problem({ a = { about = "x", template = "", target = "x" } }))
  T.eq("capture.a has after, so it cannot have heading or datetree", problem({ a = { about = "x", template = "", after = "x", heading = "x" } }))
  T.eq("capture.a.datetree.kind must be day, week, month or a list of date formats", problem({ a = { about = "x", template = "", datetree = { kind = "x" } } }))
end)

T.test("an archive goes into a date tree by its closing date", function()
  local function archived(text, setting, at)
    local tree, settings = outline(text)
    settings.archive = setting
    local now = { year = 2026, month = 12, day = 26, hour = 9, minute = 5 }
    local empty, empty_settings = outline("")
    local run = setting:find("^::") and function(...) return transfer.within(...) end or function(from, ...)
      return transfer.between(from, { outline = empty, settings = empty_settings, path = "/x/b.org" }, ...)
    end
    local out, problem = run({ outline = tree, settings = settings, path = "/x/a.org" }, { op = "archive", at = { path = { at or "One" } } }, { now = now })
    if not out then return problem.message end
    return (table.concat(out.destination or out.source, "\n"):gsub("\n:PROPERTIES:.-:END:", ""))
  end
  local one = "* DONE One\nCLOSED: [2026-11-03 Tue 10:00]"
  T.eq("* 2026\n** 2026-11 November\n*** 2026-11-03 Tuesday\n**** DONE One\nCLOSED: [2026-11-03 Tue 10:00]", archived(one, "%s_archive::datetree/"))
  T.eq("* 2026\n** 2026-12 December\n*** 2026-12-26 Saturday\n**** Two", archived("* Two", "%s_archive::datetree/", "Two"))
  T.eq("* 2026\n** 2026-11 November\n*** 2026-11-03 Tuesday\n**** Done\n***** DONE One\nCLOSED: [2026-11-03 Tue 10:00]",
    archived(one, "%s_archive::datetree/* Done"))
  T.eq("* 2026\n** 2026-11 November\n*** 2026-11-03 Tuesday\n**** DONE One\nCLOSED: [2026-11-03 Tue 10:00]\n* 2027\n* x",
    archived("* 2027\n" .. one .. "\n* x", "::datetree/"))
end)

local FILES = { ["inbox.org"] = "#+TODO: OPEN BUSY | OVER\n* Tasks\n** OPEN old", ["work.org"] = "* Alpha\n* Beta" }
local OPTIONS = [[{ capture = {
  t = { about = "task", template = "* OPEN %?\n  %u", file = vim.fn.getcwd() .. "/inbox.org", heading = "Tasks" },
  e = "events",
  em = { about = "meeting", template = "* %^{Who|Ann} and %^{Where||Office|Home} %\\1%?", file = "sub/new/meet.org" },
  i = { about = "at once", template = "- %a", file = "work.org", heading = "Beta", immediate = true },
  c = { about = "clocked", template = "* Under\n%?", clock = true },
  p = { about = "with property", template = "* P %^{Effort|1:00}p%^g%?", file = "work.org" },
} }]]

test("a task is written in a window and kept", function()
  H.begin(FILES, OPTIONS)
  H.edit("work.org", 2)
  child.keys(",ct")
  H.settle()
  T.eq(true, H.shown("⟦ task ⟧") and H.shown("inbox › Tasks") and H.shown("C-c C-c"))
  T.eq({ 1, 7 }, child.cursor())
  child.keys("buy milk<Esc>")
  child.keys("t")
  T.eq("* BUSY buy milk", child.lines()[1])
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq({ "#+TODO: OPEN BUSY | OVER\n* Tasks\n** OPEN old\n** BUSY buy milk\n  " .. os.date("[%Y-%m-%d %a]"), "work.org", 1 },
    { H.get("inbox.org"), H.name(), child.lua("return #vim.api.nvim_list_wins()") })
  child.keys(",C")
  T.eq({ "inbox.org", 4 }, { H.name(), child.cursor()[1] })
end)

test("a group of templates, questions and a new file", function()
  H.begin(FILES, OPTIONS)
  H.answer("Bob", "Home")
  child.keys(",ce")
  child.keys("m")
  H.settle()
  T.eq({ "* Bob and Home Bob", { "Who: ", "Office,Home" } }, { child.lines()[1], H.asked() })
  child.keys("<Esc>:w<CR>")
  H.settle()
  T.eq({ "* Bob and Home Bob", 1 }, { H.get("sub/new/meet.org"), child.lua("return #vim.api.nvim_list_wins()") })
  H.answer("Bob")
  child.keys(":Org capture em<CR>")
  H.settle()
  T.eq(true, vim.tbl_contains(child.notices(), "Org: nothing was kept"))
end)

test("a line is kept at once with a link to where it came from", function()
  H.begin(FILES, OPTIONS)
  H.edit("inbox.org", 3)
  child.keys(":Org capture i<CR>")
  H.settle()
  T.eq("* Alpha\n* Beta\n- [[file:inbox.org::*old][old]]", H.get("work.org"))
  T.eq({ "inbox.org", 1 }, { H.name(), child.lua("return #vim.api.nvim_list_wins()") })
end)

test("a note is dropped, or kept below a chosen heading", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("x<C-c><C-k>")
  H.settle()
  T.eq({ FILES["inbox.org"], 1, "n" }, { H.get("inbox.org"), child.lua("return #vim.api.nvim_list_wins()"), child.lua("return vim.api.nvim_get_mode().mode") })
  child.keys(",ct")
  H.settle()
  child.keys("moved<C-c><C-r>")
  H.settle()
  child.keys("alpha")
  H.settle()
  child.keys("<CR>")
  H.settle()
  T.eq({ FILES["inbox.org"], "* Alpha\n** OPEN moved\n  " .. os.date("[%Y-%m-%d %a]") .. "\n* Beta" }, { H.get("inbox.org"), H.get("work.org") })
end)

test("a note goes below the running task", function()
  H.begin({ ["work.org"] = "* Alpha\nCLOCK: " .. os.date("[%Y-%m-%d %a %H:%M]") .. "\n* Beta" }, OPTIONS)
  child.keys(",cc")
  H.settle()
  child.keys("text<C-c><C-c>")
  H.settle()
  T.eq("* Alpha\nCLOCK: X\n** Under\ntext\n* Beta", (H.get("work.org"):gsub("%[[^%]]+%]", "X")))
  child.keys(",wo")
  child.notices()
  child.keys(",cc")
  T.eq({ "Org: no clock is running, and the template writes below the running task" }, child.notices())
end)

test("the cursor stays at its place below the properties", function()
  H.begin(FILES, [[{ capture = { p = { about = "p", template = "* P %^{a}p\nx %?y", file = "work.org" } } }]])
  H.answer("1")
  child.keys(",cp")
  H.settle()
  child.keys("Z")
  T.eq({ "* P ", ":PROPERTIES:", ":a: 1", ":END:", "x Zy" }, child.lines())
end)

test("a property needs a heading", function()
  H.begin(FILES, [[{ capture = { l = { about = "l", template = "- %^{a}p", file = "work.org" } } }]])
  H.answer("1")
  child.keys(",cl")
  H.settle()
  T.eq({ "Org: the template asks for a property but does not start with a heading" }, child.notices())
end)

test("a template that fails says so", function()
  H.begin(FILES, [[{ capture = { a = { about = "a", template = "%(nothing.x)" }, b = { about = "b", template = "", file = function() error("bad", 0) end },
    c = { about = "c", template = function() return 1 end } } }]])
  for _, key in ipairs({ "a", "b", "c" }) do child.keys(",c" .. key) end
  local notices = child.notices()
  T.eq(true, notices[1]:find("^Org: %%%(nothing.x%): ") ~= nil)
  T.eq({ "Org: a function of the template failed: bad", "Org: the function template did not return text" }, vim.list_slice(notices, 2))
end)

test("properties and tags are asked for", function()
  H.begin(FILES, OPTIONS)
  H.answer("2:00", "home fun")
  child.keys(",cp")
  H.settle()
  T.eq({ "* P :home:fun:", ":PROPERTIES:", ":Effort: 2:00", ":END:" }, child.lines())
end)

test("a note stays open when its file cannot take it", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("safe")
  vim.uv.fs_chmod(H.path("inbox.org"), 256)
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq({ true, FILES["inbox.org"] }, { H.has("* OPEN safe"), H.get("inbox.org") })
  vim.uv.fs_chmod(H.path("inbox.org"), 420)
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq(true, H.get("inbox.org"):find("OPEN safe", 1, true) ~= nil)
end)

test("a day is asked for, the clock starts and the note is opened", function()
  H.begin(FILES, [[{ capture = { d = { about = "d", template = "\n\n* %? %^{x}p\n", file = "log.org", datetree = { pick = true }, clock_in = true, jump = true, empty_lines = 1 } } }]])
  H.answer("1")
  child.keys(",cd")
  child.keys("2026-03-04<CR>")
  H.settle()
  child.keys("day<C-c><C-c>")
  H.settle()
  T.eq({ "log.org", 4 }, { H.name(), child.cursor()[1] })
  T.eq("* 2026\n** 2026-03 March\n*** 2026-03-04 Wednesday\n**** day \n:PROPERTIES:\n:x: 1\n:END:\n:LOGBOOK:\nCLOCK: X\n:END:", (H.get("log.org"):gsub("%[[^%]]+%]", "X")))
end)

test("an empty note and a protected file are not written", function()
  H.begin(FILES, [[{ capture = { e = { about = "e", template = "", file = "work.org" }, p = { about = "p", template = "* p", file = ".git/p.org", immediate = true } } }]])
  child.keys(",ce")
  H.settle()
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq({ { "Org: nothing was written, so nothing is kept" }, FILES["work.org"], 1 }, { child.notices(), H.get("work.org"), child.lua("return #vim.api.nvim_list_wins()") })
  child.lua("vim.fn.confirm = function(text) _G.question = text return 2 end")
  child.keys(",cp")
  H.settle()
  T.eq({ true, 0 }, { (child.lua("return _G.question") or ""):find("is protected", 1, true) ~= nil, vim.fn.filereadable(H.path(".git/p.org")) })
end)

test("the agenda captures for the day under the cursor", function()
  H.begin(FILES, OPTIONS)
  child.keys(":Org agenda 3<CR>")
  local wanted = os.date("[%Y-%m-%d %a]", os.time() + 86400)
  child.keys("]]")
  child.keys("ct")
  H.settle()
  T.eq("  " .. wanted, child.lines()[2])
end)

T.test("a note keeps its source block, its own dates and the headings that stand", function()
  T.eq("* 2026\n** 2026-12 December\n*** 2026-12-26 Saturday\n**** N\n#+begin_src x\n,* a\n,** b\n#+end_src\n***** in",
    placed("", { tree = {}, day = DAY }, "* N\n#+begin_src x\n* a\n** b\n#+end_src\n** in"))
  T.eq("* December 25\n* December 26\n** N", placed("* December 25", { tree = { kind = { "%B %d" } }, day = DAY }, "* N"))
  T.eq("* 3 ideas\n* 2026\n** 2026-12 December\n*** N", placed("* 3 ideas", { tree = { kind = "month" }, day = DAY }, "* N"))
  for _, title in ipairs({ "TODO list", "list [0/0]", "list :w:" }) do T.eq("* TODO list [0/0] :w:\n** N", placed("* TODO list [0/0] :w:", { heading = { title } }, "* N")) end
end)

T.test("a list item follows its list", function()
  T.eq("* A\n1. a\n2. b\n3. new", placed("* A\n1. a\n2. b", { heading = { "A" } }, "1. new"))
  T.eq("* A\n1. new\n2. a", placed("* A\n1. a", { heading = { "A" }, place = "first" }, "1. new"))
  T.eq("* A\n  - a\n  - new\n    more", placed("* A\n  - a", { heading = { "A" } }, "- new\n  more"))
  T.eq("* A\n- a\n\nend\nDone. Next", placed("* A\n- a\n\nend", { heading = { "A" } }, "Done. Next"))
end)

test("every way to write and close keeps the note", function()
  for _, keys in ipairs({ ":wq<CR>", ":x<CR>", "ZZ", ":up|q<CR>", ":w!<CR>:q<CR>", ":w<CR>" }) do
    H.begin(FILES, OPTIONS)
    child.keys(",ct")
    H.settle()
    child.keys("mine<Esc>")
    child.keys(keys)
    H.settle()
    T.eq({ keys, 1, 1 }, { keys, select(2, H.get("inbox.org"):gsub("OPEN mine", "")), child.lua("return #vim.api.nvim_list_wins()") })
  end
end)

test("a write that fails keeps the note open", function()
  H.begin(FILES, OPTIONS)
  vim.uv.fs_chmod(H.path("inbox.org"), 256)
  child.keys(",ct")
  H.settle()
  child.keys("mine<Esc>")
  for _, keys in ipairs({ ":w<CR>", ":q<CR>", ":wq<CR>" }) do
    child.keys(keys)
    H.settle()
    T.eq({ keys, true }, { keys, H.has("* OPEN mine") })
  end
  vim.uv.fs_chmod(H.path("inbox.org"), 420)
end)

test("a template that was not touched stays when its write fails", function()
  H.begin(FILES, [[{ capture = { p = { about = "p", template = "* plain", file = "inbox.org" } } }]])
  vim.uv.fs_chmod(H.path("inbox.org"), 256)
  child.keys(",cp")
  H.settle()
  child.keys(":wq<CR>")
  H.settle()
  T.eq(true, H.has("* plain"))
  vim.uv.fs_chmod(H.path("inbox.org"), 420)
end)

test("an immediate note that cannot be written opens in the window", function()
  H.begin(FILES, [[{ capture = { i = { about = "i", template = "* %^{A} x", file = "work.org", immediate = true } } }]])
  vim.uv.fs_chmod(H.path("work.org"), 256)
  H.answer("typed")
  child.keys(",ci")
  H.settle()
  T.eq({ "* typed x" }, child.lines())
  vim.uv.fs_chmod(H.path("work.org"), 420)
end)

test("the note stays when its link is followed, and says when it is closed", function()
  H.begin(FILES, [[{ capture = { a = { about = "a", template = "* x %a", file = "sub/deep.org" } } }]])
  H.edit("work.org", 2)
  child.keys(",ca")
  H.settle()
  T.eq({ "* x [[file:" .. (H.path("work.org"):gsub("^" .. vim.pesc(vim.env.HOME), "~")) .. "::*Beta][Beta]]" }, child.lines())
  child.keys(":Org archive<CR>")
  T.eq({ "Org: keep the note first, then archive it" }, child.notices())
  child.lua("vim.api.nvim_set_current_line('* x [[file:../inbox.org::*Tasks][t]]')")
  child.at(1, 8)
  child.keys(":Org open<CR>")
  H.settle()
  T.eq({ "inbox.org", 2, "" }, { H.name(), child.lua("return #vim.api.nvim_list_wins()"), child.lua("return vim.api.nvim_win_get_config(0).relative") })
  child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_config(win).relative ~= '' then vim.api.nvim_set_current_win(win) end end")
  child.notices()
  child.keys(":q!<CR>")
  T.eq({ "Org: nothing was kept" }, child.notices())
end)

test("a capture out of a capture makes no link to the temporary file", function()
  H.begin(FILES, [[{ capture = { a = { about = "a", template = "* first %a%?", file = "work.org" } } }]])
  child.keys(",ca")
  H.settle()
  child.keys("<Esc>")
  child.keys(":Org capture a<CR>")
  H.settle()
  T.eq({ "* first [[file:work.org][work]]" }, child.lines())
end)

test("a clock line without a heading is refused", function()
  H.begin(FILES, [[{ capture = { c = { about = "c", template = "CLOCK: [2026-12-26 Sat 10:00]--[2026-12-26 Sat 11:00] =>  1:00", file = "work.org", heading = "Beta" } } }]])
  child.keys(",cc")
  H.settle()
  child.keys("<C-c><C-c>")
  T.eq({ { "Org: a CLOCK line or a log needs a heading. Start with a heading" }, true }, { child.notices(), H.has("CLOCK:") })
end)

test("a property joins the drawer and stands behind the planning line", function()
  H.begin(FILES, [[{ capture = { p = { about = "p", template = "* N %^{Effort}p\nSCHEDULED: <2026-12-26 Sat>\nx", file = "work.org" },
    d = { about = "d", template = "* N %^{Effort}p\n:PROPERTIES:\n:A: 1\n:END:", file = "work.org" } } }]])
  H.answer("1:00", "2:00")
  child.keys(",cp")
  H.settle()
  T.eq({ "* N ", "SCHEDULED: <2026-12-26 Sat>", ":PROPERTIES:", ":Effort: 1:00", ":END:", "x" }, child.lines())
  child.keys(":q!<CR>")
  child.keys(",cd")
  H.settle()
  T.eq({ "* N ", ":PROPERTIES:", ":Effort: 2:00", ":A: 1", ":END:" }, child.lines())
end)

test("a target that another program changed is read again", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("new<Esc>")
  H.put("inbox.org", "#+TODO: OPEN BUSY | OVER\n* First\n* Tasks\n** OPEN other")
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq(true, H.get("inbox.org"):find("* First\n* Tasks\n** OPEN other\n** OPEN new\n", 1, true) ~= nil)
end)

test("the note goes below the clock that ran, also when the file changes", function()
  local at = os.date("[%Y-%m-%d %a %H:%M]")
  H.begin({ ["work.org"] = "* Meeting\nx\n* Meeting\nCLOCK: " .. at }, OPTIONS)
  child.keys(",cc")
  H.settle()
  child.keys("text<Esc>")
  H.put("work.org", "* Meeting\nadded\n* Meeting\nx\n* Meeting\nCLOCK: " .. at)
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq("* Meeting\nadded\n* Meeting\nx\n* Meeting\nCLOCK: " .. at .. "\n** Under\ntext", H.get("work.org"))
end)

test("the note does not go below another heading with the path of the clock", function()
  local at = os.date("[%Y-%m-%d %a %H:%M]")
  local clock, id, gone = "CLOCK: " .. at, "\n:PROPERTIES:\n:ID: q\n:END:\n", 'Org: the heading "Meeting" changed meanwhile, so nothing was written'
  for _, each in ipairs({
    { "* Meeting\n" .. clock, "* Meeting\nother", nil, gone },
    { "* Meeting\n" .. clock, "* Meeting\nother\nCLOCK: [2026-01-05 Mon 10:00]\n* Meeting\nmore\n" .. clock .. "--" .. at .. " =>  0:00", "\n** Under\ntext" },
    { "* Meeting\n" .. clock, "* Meeting\nmore\n" .. clock .. "\n* Meeting\nother\n" .. clock, nil, gone },
    { "* Meeting\nCLOCK: [2026-01-05 Mon 10:00]", "* Meeting\n" .. clock, "\n** Under\ntext" },
    { "* Meeting\n" .. clock, "* Meeting\nother\nCLOCK: [2026-01-05 Mon 10:00]", nil, gone },
    { "* Meeting" .. id .. clock, "* Meeting\n" .. clock .. "\n* Other" .. id .. "x", "\n** Under\ntext" },
    { "* Meeting\n" .. clock, "* Other\n" .. clock, nil, 'Org: the heading changed meanwhile: there is no heading "Meeting"' },
  }) do
    H.begin({ ["work.org"] = each[1] }, OPTIONS)
    child.keys(",cc")
    H.settle()
    child.keys("text<Esc>")
    child.notices()
    H.put("work.org", each[2])
    child.keys("<C-c><C-c>")
    H.settle()
    T.eq({ each[2] .. (each[3] or ""), { each[4] or "Org: kept in work › Meeting" } }, { H.get("work.org"), child.notices() })
    child.lua("vim.bo.modified = false vim.cmd('silent! only! | silent! %bwipeout!')")
  end
end)

test("a note stays open when the chosen heading is gone", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("mine<Esc>")
  child.lua([[
    local refile = require("straps-org.refile")
    _G.old_choose = refile.choose
    refile.choose = function(_, _, chosen) _G.chosen = chosen end
    require("straps-org.capture").move()
    refile.choose = _G.old_choose]])
  child.notices()
  child.lua([[_G.chosen({ path = ..., address = { path = { "Gone" } }, level = 1, titles = { "Gone" }, name = "Gone" })]], H.path("work.org"))
  T.eq({ { 'Org: "Gone" changed meanwhile: there is no heading "Gone"' }, "* Alpha\n* Beta", true },
    { child.notices(), H.get("work.org"), child.lua("return vim.b.straps_org_capture ~= nil") })
end)

test("the last note is found again among equal titles", function()
  H.begin(FILES, [[{ capture = { n = { about = "n", template = "* note", file = "work.org", clock_in = true, jump = true, immediate = true },
    s = { about = "s", template = "- same", file = "list.org", immediate = true } } }]])
  child.lua("_G.lines = {} vim.api.nvim_create_autocmd('User', { pattern = 'StrapsOrgCaptured', callback = function(event) table.insert(_G.lines, event.data.line) end })")
  child.keys(",cn")
  H.settle(120)
  child.keys(",cn")
  H.settle(120)
  local last = #child.lines() - 3
  T.eq({ "work.org", last, "* note" }, { H.name(), child.cursor()[1], child.lines()[last] })
  child.at(1)
  child.keys("Onew<Esc>")
  child.keys(",C")
  T.eq(last + 1, child.cursor()[1])
  child.keys(":w<CR>,cs")
  H.settle()
  child.keys(",cs")
  H.settle()
  T.eq({ 1, 2 }, vim.list_slice(child.lua("return _G.lines"), 3))
end)

test("replace mode ends, undo keeps the template, and a default takes a date", function()
  H.begin(FILES, [[{ capture = { q = { about = "q", template = "* %^{When|%u}", file = "work.org" } } }]])
  child.lua("vim.ui.input = function(options, done) done(options.default) end")
  child.keys(",cq")
  H.settle()
  T.eq({ "* " .. os.date("[%Y-%m-%d %a]") }, child.lines())
  child.keys("u")
  T.eq({ "* " .. os.date("[%Y-%m-%d %a]") }, child.lines())
  child.keys("Rx")
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq("n", child.lua("return vim.api.nvim_get_mode().mode"))
end)

test("a wrong target is named before the questions", function()
  H.begin(FILES, [[{ capture = { d = { about = "d", template = "%^{x}", file = "." }, e = { about = "e", template = "%^{x}", file = function() return "" end },
    h = { about = "h", template = "%^{x}", file = "work.org", heading = function() return 3 end } } }]])
  H.answer()
  for _, key in ipairs({ "d", "e", "h" }) do child.keys(",c" .. key) end
  local notices = child.notices()
  T.eq({ true, "Org: the template gives an empty file name", "Org: the function heading of the template did not return a title or titles", 0 },
    { notices[1]:find("is a directory. The template needs a file", 1, true) ~= nil, notices[2], notices[3], #H.asked() })
end)

test("the list for another target opens ready to type", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("moved")
  child.keys("<C-c><C-r>")
  H.settle()
  T.eq("i", child.lua("return vim.api.nvim_get_mode().mode"))
  child.keys("beta<CR>")
  H.settle()
  T.eq({ true, "n", 1 }, { H.get("work.org"):find("* Beta\n** OPEN moved", 1, true) ~= nil, child.lua("return vim.api.nvim_get_mode().mode"),
    child.lua("return #vim.api.nvim_list_wins()") })
end)

test("hiding, leaving and closing the tab never lose a note", function()
  for _, hidden in ipairs({ "set hidden", "set nohidden" }) do
    for _, keys in ipairs({ ":hide<CR>", ":q<CR>", ":e work.org<CR>", ":tabnew<CR>:tabprevious<CR>:tabclose<CR>", ":silent! qa<CR>", "<C-w>c" }) do
      H.begin(FILES, OPTIONS)
      child.lua("vim.cmd(...)", hidden)
      child.keys(",ct")
      H.settle()
      child.keys("mine<Esc>")
      child.keys(keys)
      H.settle(120)
      T.eq({ hidden, keys, true }, { hidden, keys, H.has("* OPEN mine") })
      if keys == ":e work.org<CR>" then T.eq({ 2, true }, { child.lua("return #vim.api.nvim_list_wins()"), child.lua("return vim.b.straps_org_capture") }) end
      child.lua("vim.cmd('silent! tabonly') for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.b[vim.api.nvim_win_get_buf(win)].straps_org_capture then vim.api.nvim_set_current_win(win) end end")
      child.keys("<C-c><C-c>")
      H.settle()
      T.eq({ hidden, keys, 1 }, { hidden, keys, select(2, H.get("inbox.org"):gsub("OPEN mine", "")) })
    end
  end
end)

test("answers count as typed text", function()
  H.begin(FILES, [[{ capture = { a = { about = "a", template = "* %^{What}", file = "work.org" } } }]])
  H.answer("typed")
  child.keys(",ca")
  H.settle()
  child.keys(":q<CR>")
  H.settle(120)
  T.eq(true, H.has("* typed"))
end)

test("a write with a name or lines writes nothing", function()
  for _, keys in ipairs({ ":w other.org<CR>", ":w! other.org<CR>", ":1w! x.org<CR>", ":1w!<CR>", ":saveas other.org<CR>" }) do
    H.begin(FILES, OPTIONS)
    child.keys(",ct")
    H.settle()
    child.keys("mine<CR>two<Esc>")
    child.notices()
    child.keys(keys)
    H.settle()
    T.eq({ keys, { "Org: nothing was written. A plain :w keeps the note" } }, { keys, child.notices() })
    T.eq({ keys, true, true, true }, { keys, not H.get("inbox.org"):find("mine"), H.has("* OPEN mine"), not vim.uv.fs_stat(H.path("other.org")) })
    child.keys("<C-c><C-c>")
    H.settle()
    T.eq({ keys, true }, { keys, H.get("inbox.org"):find("mine") ~= nil })
  end
end)

test("text with a heading below, dates or properties needs a heading, and the message is short", function()
  for _, text in ipairs({ "intro\\n* Head", "SCHEDULED: <2026-12-26 Sat>\\nx", ":PROPERTIES:\\n:A: 1\\n:END:" }) do
    H.begin(FILES, ([[{ capture = { d = { about = "d", template = "%s", file = "work.org", datetree = {}, immediate = true } } }]]):format(text))
    child.keys(",cd")
    H.settle()
    T.eq({ text, FILES["work.org"], true }, { text, H.get("work.org"), vim.fn.strdisplaywidth(child.notices()[1]) < 80 })
    child.keys("<C-c><C-k>")
    child.notices()
  end
end)

test("the cursor of the window before stays, and old lines stay", function()
  H.begin({ ["work.org"] = "* Alpha\n#+begin_example\n#+title: x\n#+end_example\nsome text here" },
    [[{ capture = { n = { about = "n", template = "new%?", file = "work.org", heading = "Alpha" } } }]])
  H.edit("work.org", 5, 8)
  child.keys(",cn")
  H.settle()
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq({ { 5, 8 }, "* Alpha\n#+begin_example\n#+title: x\n#+end_example\nsome text here\nnew" }, { child.cursor(), child.text() })
end)

T.test("empty lines do not part items and rows, and levels never rise above the first", function()
  local outline = parse.outline(vim.split("* A\n- one\n- two\n\nend", "\n"), config.for_lines({}))
  local made = capture.operation(outline, config.for_lines({}), { heading = { "A" } }, { "- new" }, { before = 1 })
  T.eq({ "- one", "- two", "- new", "", "end" }, made.lines)
  outline = parse.outline(vim.split("* A\n1. one\n2. two", "\n"), config.for_lines({}))
  made = capture.operation(outline, config.for_lines({}), { after = "one" }, { "1. new" })
  T.eq({ "1. one", "2. new", "3. two" }, made.lines)
end)

T.test("a later heading of a note never rises above the first", function()
  T.eq("* 2026\n** 2026-12 December\n*** 2026-12-26 Saturday\n**** A\n***** B", placed("", { tree = {}, day = DAY }, "** A\n*** B"))
end)

test("a note with a second heading above the first keeps both together, and no clock starts in the note", function()
  H.begin(FILES, [[{ capture = { l = { about = "l", template = "** A%?\n* B", file = "work.org", heading = "Beta" } } }]])
  child.keys(",cl")
  H.settle()
  child.keys("<Esc>,wi")
  T.eq({ "Org: keep the note first, then start its clock" }, child.notices())
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq("* Alpha\n* Beta\n** A\n** B", H.get("work.org"))
end)

test("a note is written once when the save was damaged", function()
  H.begin(FILES, OPTIONS)
  H.edit("inbox.org")
  child.lua([[
    local edit = require("straps-org.edit")
    local apply = edit.apply
    edit.apply = function(request, done)
      apply(request, function(result)
        edit.apply = apply
        done({ ok = false, message = "the file holds other bytes", kept = result })
      end)
    end
  ]])
  child.keys(",ct")
  H.settle()
  child.keys("mine")
  child.keys("<C-c><C-c>")
  H.settle()
  T.eq({ { "Org: the file holds other bytes" }, 1, 1 },
    { child.notices(), select(2, child.text():gsub("OPEN mine", "")), child.lua("return #vim.api.nvim_list_wins()") })
end)

test("a note stays while its text is only in a buffer that was not saved", function()
  H.begin(FILES, OPTIONS)
  H.edit("inbox.org")
  child.lua("vim.bo.binary = true")
  child.keys(":vsplit work.org<CR>,ct")
  H.settle()
  child.keys("mine<Esc>")
  child.keys(":wqa<CR>")
  H.settle(120)
  T.eq({ true, true }, { child.lua("return vim.bo[vim.fn.bufnr('inbox.org')].modified"),
    child.lua("return table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr('inbox.org'), 0, -1, false), '\\n')"):find("OPEN mine", 1, true) ~= nil })
end)

test("a note that something closes comes back, three times at most", function()
  for name, code in vim.spairs({
    direct = "vim.api.nvim_create_autocmd('WinLeave', { group = G, callback = function() if vim.b.straps_org_capture then local w = vim.api.nvim_get_current_win() vim.cmd('noautocmd wincmd p') vim.api.nvim_win_close(w, true) end end })",
    scheduled = "vim.api.nvim_create_autocmd('WinEnter', { group = G, callback = function() vim.schedule(function() for _, w in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_config(w).relative ~= '' then vim.api.nvim_win_close(w, true) end end end) end })",
  }) do
    H.begin(FILES, OPTIONS)
    child.keys(",ct")
    H.settle()
    child.keys("mine<Esc>")
    child.notices()
    child.lua("G = vim.api.nvim_create_augroup('Closer', {}) " .. code)
    child.keys(name == "direct" and ":noautocmd close<CR>" or "<C-w>p")
    H.settle(200)
    if name == "direct" then
      T.eq({ name, true }, { name, H.has("* OPEN mine") })
    else
      T.eq({ name, true }, { name, vim.iter(child.notices()):any(function(each) return each:find("again and again", 1, true) ~= nil end) })
    end
    child.lua("vim.api.nvim_del_augroup_by_name('Closer')")
    if name == "scheduled" then child.lua("for _, b in ipairs(vim.api.nvim_list_bufs()) do if vim.b[b].straps_org_capture then vim.cmd('sbuffer ' .. b) end end") end
    child.keys("<C-c><C-c>")
    H.settle()
    T.eq({ name, 1 }, { name, select(2, H.get("inbox.org"):gsub("OPEN mine", "")) })
  end
end)

test("a listener that saves everything does not keep the note again", function()
  for _, keys in ipairs({ "<C-c><C-c>", ":w<CR>" }) do
    H.begin(FILES, OPTIONS)
    child.lua("vim.api.nvim_create_autocmd('User', { group = vim.api.nvim_create_augroup('Saver', {}), pattern = { 'StrapsOrgCaptured', 'StrapsOrgChanged' }, nested = true, callback = function() vim.cmd('silent! wall') end })")
    child.keys(",ct")
    H.settle()
    child.keys("mine<Esc>")
    child.keys(keys)
    H.settle()
    child.lua("vim.api.nvim_del_augroup_by_name('Saver')")
    T.eq({ keys, 1 }, { keys, select(2, H.get("inbox.org"):gsub("OPEN mine", "")) })
  end
end)

test("saving while the note is typed does not close it, and keys in a mapping go to the note", function()
  H.begin(FILES, OPTIONS)
  H.edit("work.org", 1)
  child.lua("vim.keymap.set('n', 'gz', ',ctadd<Esc>', { remap = true })")
  child.keys("gz")
  H.settle()
  T.eq({ true, false }, { H.has("* OPEN add"), child.lua("return vim.bo[vim.fn.bufnr('work.org')].modified") })
  child.keys("A more")
  child.lua("vim.cmd('silent! wall')")
  child.keys(" typed<Esc>")
  T.eq(true, H.has("* OPEN add more typed"))
  child.lua("vim.keymap.set('n', 'gy', ':w<CR>olost<Esc>', { remap = true })")
  child.keys("gy")
  H.settle()
  T.eq({ 1, false }, { select(2, H.get("inbox.org"):gsub("OPEN add more typed", "")), H.get("inbox.org"):find("lost", 1, true) ~= nil })
end)

test("reading the note's file again drops the note and closes its window", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("mine<Esc>:e!<CR>")
  H.settle()
  T.eq({ 1, { "Org: nothing was kept" } }, { child.lua("return #vim.api.nvim_list_wins()"), child.notices() })
end)

test("a write while the target list is open does not keep the note", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("mine<Esc>")
  child.lua("local r = require('straps-org.refile') r.choose = function(_, _, chosen, cancelled) _G.chosen, _G.cancelled = chosen, cancelled end")
  child.lua("require('straps-org.capture').move()")
  child.lua("vim.cmd('silent! wall')")
  H.settle()
  T.eq({ false, true }, { H.get("inbox.org"):find("OPEN mine", 1, true) ~= nil, child.lua("return vim.b.straps_org_capture ~= nil") })
  child.lua("_G.cancelled()")
  child.keys(":w<CR>")
  H.settle()
  T.eq(1, select(2, H.get("inbox.org"):gsub("OPEN mine", "")))
end)

test("a note kept from Insert mode leaves Normal mode behind", function()
  for _, keys in ipairs({ "<C-o>:w<CR>", "<C-o>:wq<CR>", "<C-o>:x<CR>", "<C-o>ZZ", "<C-o>:wincmd p | wall<CR>", "<C-o>:wall<CR>", "<C-o>:stopinsert | wq<CR>" }) do
    H.begin(FILES, OPTIONS)
    H.edit("work.org", 1)
    child.keys(",ct")
    H.settle()
    child.keys("mine" .. keys)
    H.settle(100)
    T.eq({ keys, "n", 1, 1 }, { keys, child.lua("return vim.api.nvim_get_mode().mode"), child.lua("return #vim.api.nvim_list_wins()"),
      select(2, H.get("inbox.org"):gsub("OPEN mine", "")) })
  end
end)

local WINDOWS_AND_MODE = "return { #vim.api.nvim_list_wins(), vim.api.nvim_get_mode().mode }"

test("the keys of a note work after a pause between them", function()
  for _, leave in ipairs({ "", "<Esc>" }) do
    for second, kept in pairs({ ["<C-k>"] = 0, ["<C-c>"] = 1 }) do
      H.begin(FILES, OPTIONS)
      H.edit("work.org", 1)
      H.map("n", "<C-k>", "<C-w><C-k>")
      child.keys(",ct")
      H.settle()
      child.keys("mine" .. leave)
      H.keys_after_timeout("<C-c>", second)
      H.settle()
      T.eq({ leave, second, { 1, "n" }, kept }, { leave, second, child.lua(WINDOWS_AND_MODE), select(2, H.get("inbox.org"):gsub("OPEN mine", "")) })
    end
    H.begin(FILES, OPTIONS)
    child.keys(",ct")
    H.settle()
    child.lua("local r = require('straps-org.refile') _G.chooses, _G.old_choose = 0, r.choose r.choose = function() _G.chooses = _G.chooses + 1 end")
    child.keys("mine" .. leave)
    H.keys_after_timeout("<C-c>", "<C-r>")
    local chooses = child.lua("require('straps-org.refile').choose = _G.old_choose return _G.chooses")
    child.lua("require('straps-org.capture').cancel()")
    H.settle()
    T.eq({ leave, 1 }, { leave, chooses })
  end
end)

test("a scroll during the pause does not end the keys of a note", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("mine")
  H.keys_after_timeout("<C-c>", "<ScrollWheelDown>", "<C-k>")
  H.settle()
  T.eq({ 1, "n" }, child.lua(WINDOWS_AND_MODE))
end)

test("a key that does not follow C-c in a note does its usual work in Normal mode", function()
  H.begin(FILES, OPTIONS)
  child.keys(",ct")
  H.settle()
  child.keys("mine")
  H.keys_after_timeout("<C-c>", "<Esc>")
  T.eq({ { 2, "n" }, "* OPEN mine" }, { child.lua(WINDOWS_AND_MODE), child.lines()[1] })
  child.keys("A more")
  H.keys_after_timeout("<C-c>", "d", "d")
  T.eq({ { 2, "n" }, false }, { child.lua(WINDOWS_AND_MODE), H.has("mine") })
  child.keys("ccsecond")
  child.keys("<C-c>:w<CR>")
  H.settle()
  T.eq({ { 1, "n" }, true }, { child.lua(WINDOWS_AND_MODE), H.get("inbox.org"):find("second", 1, true) ~= nil })
end)
