local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 80, 24)
local child, test = H.child, H.test

local function begin(text, line, col, options)
  H.begin({ ["a.org"] = text }, options)
  H.edit("a.org", line, col)
end

local function tick() return child.lua("return vim.api.nvim_buf_get_changedtick(0)") end
local function undos() return child.lua("return vim.fn.undotree().seq_last") end
local function is(wanted) T.eq(wanted, child.text()) end
local function told(...) T.eq({ ... }, child.notices()) end

local SUM = "* A\n| a | b | c |\n|---+---+---|\n| 1 | 2 |   |\n| 3 | 4 |   |\n#+TBLFM: $3=$1+$2\ntext"
local DONE = "* A\n| a | b | c |\n|---+---+---|\n| 1 | 2 | 3 |\n| 3 | 4 | 7 |\n#+TBLFM: $3=$1+$2\ntext"

test("the update key calculates in one undo step and writes nothing without a change", function()
  begin(SUM, 4, 6)
  child.keys(",u")
  is(DONE)
  told()
  T.eq({ 4, 6 }, child.cursor())
  local before = tick()
  child.keys(",u")
  child.keys(",bu")
  child.keys(",U")
  child.keys(",ba")
  T.eq(before, tick())
  child.notices()
  child.keys("u")
  is(SUM)
  child.at(6, 3)
  child.keys(",u")
  is(DONE)
  T.eq({ 6, 3 }, child.cursor())
end)

test("a refused formula leaves the text, the change tick and the undo list", function()
  for _, formula in ipairs({ "$3='(+ 1 2)", "$3=$9", "$3=1::$3=2", "$3=$1;%s%s", "$3=(", "$3=rm($1)", "$3=remote(b,@1$1)", "$3" }) do
    begin("| 1 | 2 |   |\n#+TBLFM: " .. formula, 1)
    local before, count = tick(), undos()
    for _, key in ipairs({ ",u", ",bu", ",U" }) do child.keys(key) end
    T.eq({ before, count }, { tick(), undos() })
    T.eq(3, #child.notices())
  end
end)

test("opening, drawing, moving and saving calculate nothing and do not load the modules", function()
  child.lua("package.loaded['straps-org.calculate'], package.loaded['straps-org.tblfm'] = nil, nil")
  begin(SUM, 1)
  child.keys("jjjjkl:write<CR>")
  is(SUM)
  T.eq(SUM, H.get("a.org"))
  local function loaded() return child.lua("return package.loaded['straps-org.calculate'] ~= nil or package.loaded['straps-org.tblfm'] ~= nil") end
  T.eq(false, loaded())
  child.at(4)
  child.keys(",u")
  T.eq(true, loaded())
end)

test("the chosen formula line is applied", function()
  begin("| 1 |   |\n#+TBLFM: $2=$1+1\n#+TBLFM: $2=$1+5", 3)
  child.keys(",u")
  T.eq("| 1 | 6 |", child.lines()[1])
  child.at(1)
  child.keys(",u")
  T.eq("| 1 | 2 |", child.lines()[1])
end)

test("a formula typed in a cell is stored and calculated", function()
  begin("| 1 |   |\n| 3 |   |\ntext", 1, 6)
  child.keys("i=$1*2<Esc>")
  is("| 1 | 2 |\n| 3 | 6 |\n#+TBLFM: $2=$1*2\ntext")
  T.eq({ 1, 6 }, child.cursor())
  child.at(2, 6)
  child.keys("cc:=A1+B1<Esc>")
  is("| 1 | 2 |\n| 3 | 3 |\n#+TBLFM: $2=$1*2::@2$2=@1$1+@1$2\ntext")
  child.keys("u")
  is("| 1 | 2 |\n| 3 | 6 |\n#+TBLFM: $2=$1*2\ntext")
  child.keys("u")
  is("| 1 |   |\n| 3 |   |\ntext")
  child.at(1, 6)
  child.keys("i=code=<Esc>")
  T.eq("| 1 | =code= |", child.lines()[1])
  told("Org: 1 cell that was not empty was replaced. u takes it back")
  child.keys("cc=$7<Esc>")
  T.eq("| 1 | =code= |", child.lines()[1])
  told("Org: $2=$7: $7: the table has 2 columns")
  T.eq("=$7", child.lua("return vim.fn.getreg('\"')"))
end)

test("the formula key changes, adds and removes a formula", function()
  begin(SUM, 4, 10)
  H.answer("$1*$2")
  child.keys(",bf")
  T.eq({ "$3 = " }, H.asked())
  T.eq("#+TBLFM: $3=$1*$2", child.lines()[6])
  T.eq("| 3 | 4 | 12 |", child.lines()[5])
  H.answer(":=7")
  child.keys(",bf")
  T.eq("#+TBLFM: $3=$1*$2::@2$3=7", child.lines()[6])
  H.answer("8")
  child.keys(",bf")
  T.eq({ "@2$3 = " }, H.asked())
  T.eq("#+TBLFM: $3=$1*$2::@2$3=8", child.lines()[6])
  H.answer("")
  child.keys(",bf")
  H.answer("")
  child.keys(",bf")
  T.eq("text", child.lines()[6])
  child.keys("u")
  child.at(6)
  H.answer("$3=$2-$1")
  child.keys(",bf")
  T.eq({ "Formulas: " }, H.asked())
  T.eq("| 3 | 4 | 1 |", child.lines()[5])
  T.eq(4, #child.notices())
end)

test("the formula of a field comes before the one of its column", function()
  begin("| 1 | 2 |\n| 1 | 2 |\n#+TBLFM: @1$2=1::$2=5", 1, 6)
  H.answer(nil)
  child.keys(",bf")
  child.at(2, 6)
  child.keys(",bf")
  T.eq({ "@1$2 = ", "$2 = " }, H.asked())
end)

test("the formula key marks the used cells while it asks", function()
  begin(SUM, 4, 10)
  child.lua([[
    vim.ui.input = function(options, done)
      local ns = vim.api.nvim_create_namespace("straps-org-formulas")
      _G.default = options.default
      _G.marks = vim.tbl_map(function(mark)
        return { mark[2], vim.trim(mark[4].virt_text[1][1]), mark[4].virt_text_win_col }
      end, vim.tbl_filter(function(mark) return vim.trim(mark[4].virt_text[1][1]) ~= "" end, vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })))
      table.sort(_G.marks, function(a, b) return a[3] < b[3] end)
      done()
      _G.left = #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
    end
  ]])
  child.keys(",bf")
  T.eq("$1+$2", child.lua("return _G.default"))
  T.eq({ { 3, "1" }, { 3, "2" } }, vim.tbl_map(function(mark) return { mark[1], mark[2] } end, child.lua("return _G.marks")))
  local screen = child.screen()
  local drawn = vim.iter(screen):find(function(line) return line:find("│ 1 │", 1, true) end)
  for _, mark in ipairs(child.lua("return _G.marks")) do T.eq(mark[2], vim.fn.strcharpart(drawn:match("│.*"), mark[3], 1)) end
  T.eq(0, child.lua("return _G.left"))
  is(SUM)
end)

test("the coordinates are shown until the next change", function()
  begin(SUM, 4)
  child.keys(",bg")
  T.eq(true, H.shown("$1  $2  $3") and H.shown("│ @3"))
  child.keys(",bg")
  T.eq(false, H.shown("$1  $2") or H.shown("@3"))
  child.keys(",bg")
  child.at(7)
  child.keys("x")
  child.settle()
  T.eq(false, H.shown("$1  $2") or H.shown("@3"))
  is((SUM:gsub("text$", "ext")))
end)

test("rows and columns move with their formulas in one undo step", function()
  local text = "| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n| 7 | 8 | 9 |\n#+TBLFM: @2$3=@1$1+@3$2\n#+TBLFM: $1=$2"
  for _, case in ipairs({
    { ",bi", "@2$4=@1$1+@3$3", "$1=$3" }, { ",bx", "@2$2=$INVALID+@3$1", nil }, { ",bl", "@2$3=@1$2+@3$1", "$2=$1" },
    { "o<Esc>", "@3$3=@1$1+@4$2", "$1=$2" }, { ",bd", "@1$3=$INVALID+@2$2", "$1=$2" }, { ",bS", "@2$3=@1$1+@3$2", "$1=$2" },
    { ",b-", "@2$3=@1$1+@3$2", "$1=$2" }, { ",j", "@1$3=@2$1+@3$2", "$1=$2" },
  }) do
    begin(text, 1, 2)
    child.keys(case[1])
    local found = vim.tbl_filter(function(line) return line:find("^#") ~= nil end, child.lines())
    T.eq({ case[1], "#+TBLFM: " .. case[2], case[3] and "#+TBLFM: " .. case[3] or nil }, { case[1], unpack(found) })
    child.keys("<Esc>u")
    is(text)
  end
end)

local MARKED = "|   | a | b |\n| # | 1 | 0 |\n| # | 5 | 0 |\n|   | <2026-12-27 Sun> | 0 |\n#+TBLFM: $3=$2+1"

test("a changed cell of a row marked with # calculates that row in the same undo step", function()
  for _, case in ipairs({ { "cc4<Esc>", "4", "5" }, { "x", "", "1" }, { "<C-a>", "2", "3" }, { "2<C-x>", "-1", "0" } }) do
    begin(MARKED, 2, 6)
    child.keys(case[1])
    local lines = child.lines()
    T.eq({ case[1], "#", case[2], case[3] }, { case[1], unpack(vim.split(lines[2]:gsub("[| ]+$", ""):gsub("^| ", ""), "%s*|%s*")) })
    T.eq(true, lines[3]:find("|%s+0 |$") ~= nil)
    child.keys("u")
    is(MARKED)
  end
  begin(MARKED, 2, 6)
  child.keys("cc4<Esc>")
  child.at(3, 6)
  child.keys("x")
  child.at(3, 6)
  T.eq(true, child.lines()[3]:find("|%s+1 |$") ~= nil)
  begin(MARKED:gsub("|   | <", "| # | <"), 4, 8)
  child.keys("<S-Up>")
  T.eq(true, child.lines()[4]:find("2026-12-28 Mon> | [2026-12-29 Tue] |", 1, true) ~= nil)
  begin("| # | on <2026-12-27 Sun> |  |\n#+TBLFM: $3=\"$2\"", 1, 6)
  child.keys("<C-a>")
  T.eq("| # | on <2026-12-28 Mon> | on <2026-12-28 Mon> |", child.lines()[1])
  begin(MARKED, 4, 8)
  child.keys("<S-Up>")
  T.eq(true, child.lines()[4]:find("|%s+0 |$") ~= nil)
end)

test("the mark of a row goes round", function()
  begin("| a | 1 |\n| b | 2 |\n#+TBLFM: $2=$1", 2, 2)
  child.keys(",bm")
  is("|   | a | 1 |\n| # | b | 2 |\n#+TBLFM: $3=$2")
  for _, mark in ipairs({ "*", "!", "^", "_", "$", "/", " ", "#" }) do
    child.keys(",bm")
    T.eq("| " .. mark .. " | b | 2 |", child.lines()[2])
  end
end)

test("names, properties, constants and other tables", function()
  H.begin({
    ["a.org"] = "#+CONSTANTS: rate=3 far=1\n#+CONSTANTS: far=8\n#+PROPERTY: Deep 40\n* A\n:PROPERTIES:\n:Tax: 20\n:END:\n** B\n| 1 |  |  |  |  |  |  |\n"
      .. "#+TBLFM: $2=$rate*2::$3=$far::$4=$PROP_Tax::$5=$pi2::$6=remote(prices,@2$1)+remote(far-id,@1$2)::$7=$PROP_Deep\n* C\n#+NAME: prices\n#+CAPTION: x\n| 4 |\n| 6 |",
    ["b.org"] = "* X\n:PROPERTIES:\n:ID: far-id\n:END:\ntext\n| 1 | 100 |\n* Y\n| 3 |",
  }, "{ formulas = { constants = { pi2 = 6.28, rate = 99 } } }")
  H.edit("a.org", 9)
  child.keys(",u")
  told()
  T.eq("| 1 | 6 | 8 | 20 | 6.28 | 106 | 40 |", child.lines()[9])
end)

test("a unit for durations", function()
  begin("| 1:30 |  |\n#+TBLFM: $2=$1;t", 1, 0, "{ formulas = { duration = 'minutes' } }")
  child.keys(",u")
  T.eq("| 1:30 | 90.00 |", child.lines()[1])
  for _, options in ipairs({ "{ duration = 'weeks' }", "{ constants = { ['a b'] = 1 } }", "{ constants = { a = {} } }", "{ other = 1 }" }) do
    T.eq(false, child.lua("return (pcall(require('straps-org').setup, { notebooks = '/nonexistent', formulas = " .. options .. " }))"))
  end
end)

test("one key updates every table and block of the file", function()
  begin("* A\nCLOCK: => 1:00\n| 1 |  |\n#+TBLFM: $2=$1+1\n#+BEGIN: clocktable :scope file\n#+TBLFM: @2$1=Sum\n#+END:\n* B\n| 5 |  |\n#+TBLFM: $2=$1+1\n"
    .. "| 5 |  |\n\n| 6 |  |\n#+TBLFM: $2=$9\n#+begin_src org\n| 1 |  |\n#+TBLFM: $2=1\n#+end_src", 1)
  local before = child.text()
  child.keys(",U")
  local text = child.text()
  T.eq(true, H.has("| 1 | 2 |") and H.has("| 5 | 6 |\n#+TBLFM") and H.has("| Sum") and H.has("| 5 |  |\n\n| 6 |  |") and H.has("| 1 |  |\n#+TBLFM: $2=1"))
  local lines = child.lines()
  local wrong
  for row, line in ipairs(lines) do if line:find("$9", 1, true) then wrong = row - 1 end end
  told(("Org: worked out 2 tables and 1 block. line %d: $2=$9: $9: the table has 2 columns"):format(wrong))
  T.eq(true, text ~= before)
  child.keys("u")
  is(before)
end)

test("text with code at its start stays text, and a single = in a formula is refused", function()
  local text = "| cmd | what   |\n| ls  | =ls=   |\n| rm  | remove |"
  for _, each in ipairs({ { 3, "cc=rm= deletes<Esc>", "=rm= deletes" }, { 2, "A lists<Esc>", "=ls= lists" },
    { 3, "cc=ls -l= lists files<Esc>", "=ls -l= lists files" }, { 3, "cc=a != b=, text<Esc>", "=a != b=, text" }, { 3, "cc:=x= y<Esc>", ":=x= y" } }) do
    begin(text, each[1], 8)
    child.keys(each[2])
    T.eq(3, #child.lines())
    T.eq("| " .. (each[1] == 2 and "ls" or "rm") .. "  | " .. each[3] .. " |", child.lines()[each[1]])
    told()
  end
  for _, each in ipairs({ "=1=1", "=if($1=6,1,0)", "=$1 = 2" }) do
    begin(text, 3, 8)
    child.keys("cc" .. each .. "<Esc>")
    is(text)
    told("Org: a comparison is written with ==, not with a single =")
    T.eq(each, child.lua("return vim.fn.getreg('\"')"))
  end
  for _, each in ipairs({ "$1==6", "$1 == 6", "$1== 6", "$1>= 6", "$1 != 5" }) do
    begin("| 6 |   |", 1, 6)
    child.keys("cc=" .. each .. "<Esc>")
    is("| 6 | 1 |\n#+TBLFM: $2=" .. each)
  end
  begin("| 6 |   |\n#+TBLFM: $2=if($1=6,1,0)", 1)
  child.keys(",u")
  T.eq("| 6 | 1 |", child.lines()[1])
  told()
  child.at(1, 6)
  H.answer("$1=7")
  child.keys(",bf")
  told("Org: a comparison is written with ==, not with a single =")
  T.eq("#+TBLFM: $2=if($1=6,1,0)", child.lines()[2])
  H.answer('if("$1"=="a=b", 1, 2);=%d')
  child.keys(",bf")
  T.eq("| 6 | =2 |", child.lines()[1])
end)

test("a formula that replaces text says so once", function()
  begin("| 5 | b |\n| 1 |   |\n| 2 | 4 |", 2, 6)
  child.keys("cc=$1*2<Esc>")
  is("| 5 | 10 |\n| 1 |  2 |\n| 2 |  4 |\n#+TBLFM: $2=$1*2")
  told("Org: 1 cell that was not empty was replaced. u takes it back")
  H.answer("$1*3")
  child.keys(",bf")
  told("Org: 3 cells that were not empty were replaced. u takes them back")
  child.at(4)
  H.answer("$2=7")
  child.keys(",bf")
  told("Org: 3 cells that were not empty were replaced. u takes them back")
end)

test("a refused formula line after a cell edit gives its message, and the next cell opens", function()
  begin("| # | 1 | 0 |\n#+TBLFM: $3=$9", 1, 6)
  child.keys("cc7<Tab>5<Esc>")
  T.eq("| # | 7 | 05 |", child.lines()[1])
  told("Org: $3=$9: $9: the table has 3 columns", "Org: $3=$9: $9: the table has 3 columns")
end)

test("a formula refused after the formula key goes to the unnamed register", function()
  begin("| 1 | 2 |", 1, 6)
  H.answer("$1*2+rm(2)")
  child.keys(",bf")
  is("| 1 | 2 |")
  T.eq(1, #child.notices())
  T.eq("$1*2+rm(2)", child.lua("return vim.fn.getreg('\"')"))
end)

local function ask_later()
  child.lua("vim.ui.input = function(_, done) _G.later = done end")
end

test("an answer that comes after a change or after the window is gone", function()
  begin("| 1 | 2 |\ntext", 1, 6)
  ask_later()
  child.keys(",bf")
  child.lua("vim.api.nvim_buf_set_lines(0, 1, 2, false, { 'other' }) _G.later('$1+7')")
  is("| 1 | 2 |\nother")
  told("Org: the text changed meanwhile, so nothing was stored. Your formula is in the unnamed register")
  T.eq("$1+7", child.lua("return vim.fn.getreg('\"')"))
  child.lua("vim.cmd('split')")
  child.keys(",bf")
  child.lua("vim.cmd('close') _G.later('$1+7')")
  T.eq("| 1 | 8 |", child.lines()[1])
  told("Org: 1 cell that was not empty was replaced. u takes it back")
end)

test("a formula line needs text, and the other formulas keep their spacing", function()
  begin("| 1 | 2 |  |  |\n#+TBLFM: $2 = $1 + 1 :: $3=5", 2)
  H.answer("")
  child.keys(",bf")
  told("Org: the line needs a formula. Delete the line with dd")
  child.at(1, 10)
  H.answer("6")
  child.keys(",bf")
  T.eq("#+TBLFM: $2 = $1 + 1 :: $3=6", child.lines()[2])
  child.at(1, 13)
  H.answer("8")
  child.keys(",bf")
  T.eq("#+TBLFM: $2 = $1 + 1 :: $3=6::$4=8", child.lines()[2])
  child.at(1, 6)
  H.answer("")
  child.keys(",bf")
  T.eq("#+TBLFM: $3=6::$4=8", child.lines()[2])
end)

test("an empty first formula line keeps the lines below from taking effect", function()
  begin("| # | 1 | 2 |\n| # | 4 | 5 |\n#+TBLFM: @2$3=7\n#+TBLFM: $3=$2*99", 2, 10)
  H.answer("")
  child.keys(",bf")
  is("| # | 1 | 2 |\n| # | 4 | 5 |\n#+TBLFM:\n#+TBLFM: $3=$2*99")
  child.at(1, 6)
  child.keys("cc3<Esc>")
  T.eq("| # | 3 | 2 |", child.lines()[1])
  child.keys(",U")
  told("Org: the file has no table with formulas and no block")
  child.keys(",u")
  told("Org: the line has no formula")
  child.keys("u,bd")
  begin("| # | 1 | 2 |\n| # | 4 | 5 |\n#+TBLFM: @2$3=7\n#+TBLFM: $3=$2*99", 2, 10)
  child.keys(",bd")
  is("| # | 1 | 2 |\n#+TBLFM:\n#+TBLFM: $3=$2*99")
end)

test("a changed title is not calculated", function()
  begin("| # | item | sum |\n|---+------+-----|\n|   | 2    | 3   |\n#+TBLFM: $3=$2+1", 1, 6)
  child.keys("ccthing<Esc>")
  T.eq("| # | thing | sum |", child.lines()[1])
end)

test("a table with a formula line above the limit keeps its rows and columns", function()
  local text = "| 1 | 2 |\n| 3 | 4 |\n#+TBLFM: $2=" .. ("1+"):rep(10000) .. "1"
  begin(text, 1, 2)
  child.keys(",bd")
  is(text)
  told("Org: a formula line is longer than 20000 characters, so the table keeps its rows and columns")
end)

test("every date key calculates a row marked with #", function()
  local text = "| # | <2026-12-27 Sun> |  |\n| # | <2026-12-27 Sun> |  |\n#+TBLFM: $3=$2+1"
  begin(text, 1, 8)
  child.keys("vj<C-a>")
  T.eq({ true, true }, vim.tbl_map(function(line) return line:find("2026-12-28 Mon> | [2026-12-29 Tue] |", 1, true) ~= nil end,
    vim.list_slice(child.lines(), 1, 2)))
  child.at(1, 8)
  child.keys(".")
  T.eq(true, child.lines()[2]:find("2026-12-29 Tue> | [2026-12-30 Wed] |", 1, true) ~= nil)
  T.eq({ 1, 8 }, child.cursor())
  begin(text, 1, 8)
  child.keys(",i~")
  T.eq(true, child.lines()[1]:find("[2026-12-27 Sun] | [2026-12-28 Mon] |", 1, true) ~= nil)
  begin(text, 1, 8)
  child.lua("require('straps-org.calendar').ask = function(_, done) done('2026-12-30') end")
  child.keys(",i.")
  T.eq(true, child.lines()[1]:find("2026-12-30 Wed> | [2026-12-31 Thu] |", 1, true) ~= nil)
  child.keys("u")
  is(text)
end)

test("a date that arrives while another window or buffer is current calculates its own row", function()
  local text = "| # | <2026-12-27 Sun> |  |\n#+TBLFM: $3=$2+1"
  local done = "2026-12-30 Wed> | [2026-12-31 Thu] |"
  for _, away in ipairs({ "vim.cmd('new')", "vim.cmd('enew')", "vim.cmd('split') vim.cmd('enew') vim.cmd('wincmd p') vim.cmd('enew')" }) do
    begin(text, 1, 8)
    child.lua("_G.file = vim.api.nvim_get_current_buf() require('straps-org.calendar').ask = function(_, done) _G.answer = done end")
    child.keys(",i.")
    child.lua(away .. " vim.api.nvim_buf_set_lines(0, 0, -1, false, { '| # | 1 |', '#+TBLFM: $2=5' })")
    child.lua("_G.answer('2026-12-30')")
    local here, there = child.text(), child.lua("return vim.api.nvim_buf_get_lines(_G.file, 0, 1, false)[1]")
    T.eq({ away, true, "| # | 1 |\n#+TBLFM: $2=5" }, { away, there:find(done, 1, true) ~= nil or there, here })
    child.lua("vim.cmd('silent! only!')")
  end
end)

test("the message of a slow table names the whole limit", function()
  begin(("| 1 | |\n"):rep(20) .. "#+TBLFM: $2=" .. ("$1^0.123+"):rep(200) .. "1", 1, 2)
  child.lua("local tool = require('straps-org.tblfm') _G.run, tool.SECONDS = tool.calculate, 0.3 "
    .. "tool.calculate = function(rows, line, source, options) options.seconds = 0 return _G.run(rows, line, source, options) end")
  child.keys(",U")
  T.eq(true, (child.notices()[1] or ""):find("the formulas need more than 0.3 seconds, so nothing was changed", 1, true) ~= nil)
  child.lua("local tool = require('straps-org.tblfm') tool.calculate, tool.SECONDS = _G.run, 0.8")
end)

test("a repeated cell edit calculates, and a stored formula is not repeated", function()
  begin(MARKED, 2, 6)
  child.keys("cc4<Esc>")
  child.at(3, 6)
  child.keys(".")
  T.eq("|#|4|5|", (child.lines()[3]:gsub(" ", "")))
  begin("| 1 |   |\n| 2 |   |", 1, 2)
  child.keys("cc8<Esc>")
  child.at(1, 6)
  child.keys("cc=$1*2<Esc>")
  local before = child.text()
  child.at(2, 2)
  child.keys(".")
  is(before)
end)

test("a buffer that cannot be changed is not calculated", function()
  begin(SUM, 4)
  child.lua("vim.bo.modifiable = false")
  for _, key in ipairs({ ",u", ",bu", ",U", ",bf" }) do
    child.keys(key)
    told("Org: the buffer cannot be changed")
  end
  child.lua("vim.bo.modifiable = true")
  is(SUM)
end)

test("the cursor stays in its field after a calculation that moves it", function()
  begin("| 1 | 2 | 3 |\n#+TBLFM: $1=123456", 1, 10)
  child.keys(",u")
  T.eq("| 123456 | 2 | 3 |", child.lines()[1])
  T.eq({ 1, 15 }, child.cursor())
end)

test("a refused formula in a clock table leaves the new table and says why", function()
  begin("* A\nCLOCK: => 1:00\n#+BEGIN: clocktable :scope file\n#+TBLFM: $2=$9\n#+END:", 3)
  child.keys(",u")
  T.eq(true, H.has("| A") and H.has("1:00") and H.has("#+TBLFM: $2=$9\n#+END:"))
  told("Org: $2=$9: $9: the table has 2 columns")
end)

test("a formula in a clock table also converts its total row", function()
  begin("* A\nCLOCK: => 1:30\n* B\nCLOCK: => 2:15\n#+BEGIN: clocktable :scope file\n#+TBLFM: $3=$2;t\n#+END:", 5)
  child.keys(",u")
  local rows = {}
  for _, line in ipairs(child.lines()) do
    if line:find("%d:%d%d.*|") then rows[#rows + 1] = line:gsub(" +", " ") end
  end
  T.eq({ "| *Total time* | *3:45* | 3.75 |", "| A | 1:30 | 1.50 |", "| B | 2:15 | 2.25 |" }, rows)
end)

test("updating a file with many tables is one step with one limit", function()
  local text = {}
  for index = 1, 2000 do vim.list_extend(text, { "| " .. index .. " |  |", "#+TBLFM: $2=$1+1", "" }) end
  begin(table.concat(text, "\n"), 4)
  local time = child.lua([[
    local started = vim.uv.hrtime()
    require("straps-org.actions").run("update_all")
    return (vim.uv.hrtime() - started) / 1e9
  ]])
  if vim.env.SHOW then print("U in 2,000 tables", time) end
  assert(time < 1.5, time)
  T.eq("| 2000 | 2001 |", child.lines()[5998])
  told("Org: worked out 2000 tables")
  child.keys("u")
  T.eq(text, vim.list_extend(child.lines(), { "" }, #child.lines() - #text + 1) and child.lines())
  child.lua("require('straps-org.tblfm').SECONDS = 0.02")
  child.keys(",U")
  local notice = child.notices()[1]
  T.eq(true, notice:find("^Org: worked out %d+ tables? and stopped after 0.02 seconds%. Use u in the other tables and blocks") ~= nil)
  T.eq("| 2000 |  |", child.lines()[5998])
  child.lua("require('straps-org.tblfm').SECONDS = 0")
  begin("CLOCK: => 1:00\n#+BEGIN: clocktable :scope file\n#+END:\n| 1 |  |\n#+TBLFM: $2=$1+1", 1)
  local before = child.text()
  child.keys(",U")
  is(before)
  told("Org: worked out nothing and stopped after 0 seconds. Use u in the other tables and blocks")
  child.lua("require('straps-org.tblfm').SECONDS = 1")
end)

test("a later table reads the new values of an earlier one, and undo returns to the first table", function()
  begin("* A\n#+NAME: one\n| 1 |  |\n#+TBLFM: $2=$1+1\n\n|  |\n#+TBLFM: $1=remote(one,@1$2)*10\ntext", 8, 2)
  local before = child.text()
  child.keys(",U")
  told("Org: worked out 2 tables")
  T.eq({ "| 1 | 2 |", "| 20 |" }, { child.lines()[3], child.lines()[6] })
  T.eq({ 8, 2 }, child.cursor())
  child.keys("u")
  is(before)
end)

test("a key in a table of a long file takes at most 10 ms", function()
  local text = {}
  for index = 1, 4000 do vim.list_extend(text, { "* Heading " .. index, "text", "| 1 | 2 |", "#+TBLFM: $2=$1+1", "" }) end
  begin(table.concat(text, "\n"), 10003, 2)
  child.lua([[
    function _G.timed(key)
      local best = math.huge
      for _ = 1, 9 do
        local started = vim.uv.hrtime()
        vim.api.nvim_feedkeys(vim.keycode(key), "xt", false)
        vim.cmd("redraw")
        best = math.min(best, (vim.uv.hrtime() - started) / 1e6)
      end
      return best
    end
  ]])
  for _, key in ipairs({ "j", "k", "l", "h" }) do
    local time = child.lua("return timed(...)", key)
    if vim.env.SHOW then print(key, time) end
    assert(time < 10, key .. " " .. time)
  end
end)
