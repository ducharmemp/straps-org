local T = ...
local config, draw, view = require("straps-org.config"), require("straps-org.draw"), require("straps-org.view")
local api = vim.api

local function open(text, width)
  vim.cmd("silent! only | enew!")
  if width then vim.cmd("vsplit | vertical resize " .. width) end
  api.nvim_buf_set_lines(0, 0, -1, false, vim.split(text, "\n"))
  view.attach(0)
  vim.cmd("redraw")
  draw.refresh(0)
  vim.cmd("redraw")
end

local function screen()
  vim.cmd("redraw")
  local info, out = vim.fn.getwininfo(api.nvim_get_current_win())[1], {}
  for row = info.winrow, info.winrow + info.height - 1 do
    local cells = {}
    for col = info.wincol, info.wincol + info.width - 1 do cells[#cells + 1] = vim.fn.screenstring(row, col) end
    out[#out + 1] = (table.concat(cells):gsub("%s+$", ""))
  end
  while out[#out] == "" do out[#out] = nil end
  return out
end

local function body(text, width)
  open(text, width)
  return vim.tbl_map(function(line) return (vim.fn.strcharpart(line, 5)) end, screen())
end

local function test(name, run)
  T.test(name, function()
    config.setup({ todo = { "TODO DOING WAIT | DONE CANCELLED" } })
    vim.o.lines, vim.o.columns = 30, 80
    local ok, err = xpcall(run, debug.traceback)
    vim.cmd("silent! only | stopinsert")
    if ok then T.eq({}, draw.problems(0)) end
    if not ok then error(err, 0) end
  end)
end

test("a heading is a strap with its state, counts and tags", function()
  local line = body("* TODO [#A] One :work:home:\n- [ ] a\n- [X] b")[1]
  T.eq("⟦ A One ⟧━∘━━━╪", vim.fn.strcharpart(line, 0, 15))
  T.eq(true, line:find("━ to do  1/2  work home$") ~= nil)
  T.eq("⟦ One  ━", vim.fn.strcharpart(body("* DOING One")[1], 0, 8))
  T.eq("⟦ One ⟧═", vim.fn.strcharpart(body("* TODO One\n:PROPERTIES:\n:AGENT: cinch\n:END:")[1], 0, 8))
  T.eq(true, body("* One")[1]:find("━$") ~= nil)
end)

test("levels, states and priorities look different", function()
  T.eq({ "◇ Two───", "▹ Three───", "· Four───", "∘ Task─╪──── to do  1/1", "╪ Old─── cancelled", "▹ Off─── comment" },
    body("** Two\n*** Three\n**** Four\n** TODO Task\n*** CANCELLED Old\n*** COMMENT Off"))
end)

test("a counter in the title is not repeated", function()
  T.eq(nil, body("* TODO One [1/2]\n- [ ] a")[1]:find("0/1", 1, true))
end)

test("a long title wraps and keeps its state", function()
  local lines = body("* TODO " .. ("word "):rep(20) .. "end :tag:")
  T.eq(true, #lines >= 2)
  T.eq(true, lines[#lines]:find("end :tag: ⟧ ") == nil and lines[#lines]:find("to do", 1, true) ~= nil)
end)

test("every part of a planning line is drawn", function()
  local today = os.time()
  local function day(offset, format) return os.date(format or "%Y-%m-%d", today + offset * 86400) end
  local line = body(("* TODO a\nSCHEDULED: <%s Mon 10:00-11:30 .+2w/3m --2d>"):format(day(0)), 160 > vim.o.columns and nil or 120)
  local text = table.concat(vim.list_slice(line, 2), " ")
  for _, part in ipairs({ "starts today", "10:00–11:30", "↻ every 2 weeks after it is done, at most 3 months", "⚑ 2 days before, first time only" }) do
    T.eq({ part, true }, { part, text:find(part, 1, true) ~= nil })
  end
  T.eq(true, body(("* TODO a\n  DEADLINE: <%s>"):format(day(-1)))[2]:find("was due yesterday", 1, true) ~= nil)
  T.eq(true, body(("* DONE a\nCLOSED: [%s]"):format(day(-3)))[2]:find("finished 3 days ago", 1, true) ~= nil)
  T.eq("DEADLINE: <2026-02-31 Sat>", body("* TODO a\nDEADLINE: <2026-02-31 Sat>")[2])
end)

test("property and log drawers are hidden until the cursor is inside", function()
  open("* TODO a\n:PROPERTIES:\n:ID: x\n:END:\n:LOGBOOK:\n- note\n:END:\ntext\n:OTHER:\nin\n:END:")
  local function shown() return vim.tbl_map(function(line) return vim.fn.strcharpart(line, 5) end, vim.list_slice(screen(), 2)) end
  T.eq({ "text", ":OTHER:", "in", ":END:" }, shown())
  T.eq({ 1, 4 }, { draw.hidden(0, 2) })
  T.eq({ 4, 7 }, { draw.hidden(0, 5) })
  T.eq({}, { draw.hidden(0, 7) })
  api.nvim_win_set_cursor(0, { 3, 0 })
  draw.refresh(0)
  T.eq({ ":PROPERTIES:", ":ID: x", ":END:", "text", ":OTHER:", "in", ":END:" }, shown())
  api.nvim_win_set_cursor(0, { 8, 0 })
  draw.refresh(0)
  T.eq({ "text", ":OTHER:", "in", ":END:" }, shown())
end)

test("lists, boxes and markup", function()
  T.eq({ "☐ open", "✔ done", "◐ half", "• plain", "  ◦ nested", "1. first", "2. ✔ second", "• term :: about" },
    body("- [ ] open\n- [X] done\n- [-] half\n- plain\n  + nested\n1. first\n2. [X] second\n- term :: about"))
  T.eq({ "bold it un no code verb α² x₂ → a link" },
    body("*bold* /it/ _un_ +no+ ~code~ =verb= \\alpha^2 x_{2} [[*a][a link]]"))
  T.eq({ "↗ http://x.org snake_case" }, body("http://x.org snake_case"))
  T.eq({ "two lines of", "bold text" }, body("*two lines of\nbold* text"))
end)

test("a finished item is dimmed and an open one is not", function()
  open("- [X] done\n- [ ] open")
  local function dimmed(row)
    local marks = api.nvim_buf_get_extmarks(0, draw.namespace(api.nvim_get_current_win()), { row, 0 }, { row, -1 }, { details = true })
    return vim.iter(marks):any(function(mark) return mark[4].hl_group == "StrapsOrgTitleDone" end)
  end
  T.eq({ true, false }, { dimmed(0), dimmed(1) })
end)

test("blocks", function()
  T.eq({ "lua  :results output", "  local x = 1", "", "text" }, body("#+begin_src lua :results output\nlocal x = 1\n#+end_src\ntext"))
  T.eq({ "Quote", "bold", "" }, body("#+BEGIN_QUOTE\n*bold*\n#+END_QUOTE"))
  T.eq({ "↳ output", "  one", "", "last" }, body("#+RESULTS:\n: one\n\nlast"))
  T.eq({ "#+begin_src lua", "still typed", "◇ Next───" }, body("#+begin_src lua\nstill typed\n** Next"))
  open("#+begin_src lua\nstill typed")
  local marks = api.nvim_buf_get_extmarks(0, draw.namespace(api.nvim_get_current_win()), { 1, 0 }, { 1, -1 }, { details = true })
  T.eq(true, vim.iter(marks):any(function(mark) return mark[4].line_hl_group == "StrapsOrgPanel" end))
end)

test("code has the colors of its language", function()
  open("text\n#+begin_src lua\nlocal x = 1\n#+end_src")
  local marks = api.nvim_buf_get_extmarks(0, draw.namespace(api.nvim_get_current_win()), { 2, 0 }, { 2, -1 }, { details = true })
  T.eq(true, vim.iter(marks):any(function(mark) return mark[4].hl_group == "@keyword.lua" and mark[3] == 0 and mark[4].end_col == 5 end))
end)

test("a title keyword, a caption and a rule", function()
  local lines = body("#+title: My file\n#+caption: Numbers\n| 1 |\n-----\n* TODO a\n* DONE b")
  T.eq("⟦ My file ⟧━∘━━━╪", vim.fn.strcharpart(lines[1], 0, 17))
  T.eq({ "Numbers", "┌───┐", "│ 1 │", "└───┘" }, vim.list_slice(lines, 2, 5))
  T.eq(true, lines[6]:find("^──────") ~= nil)
end)

test("a narrow window shows the source", function()
  local text = "* TODO [#A] One :work:\n:PROPERTIES:\n:ID: x\n:END:\n- [X] a\n| a |"
  open(text, 30)
  T.eq(text, table.concat(screen(), "\n"))
end)

test("the line in insert mode shows its source", function()
  open("* TODO One\n- [ ] a *b*")
  local mode = api.nvim_get_mode
  api.nvim_get_mode = function() return { mode = "i", blocking = false } end
  local ok, err = pcall(function()
    draw.refresh(0)
    T.eq(" ┏━━━* TODO One", screen()[1])
    api.nvim_win_set_cursor(0, { 2, 0 })
    draw.refresh(0)
    T.eq({ true, " ┗   - [ ] a *b*" }, { screen()[1]:find("⟦ One ⟧", 1, true) ~= nil, screen()[2] })
  end)
  api.nvim_get_mode = mode
  if not ok then error(err, 0) end
end)

test("an element that fails shows its source and the rest is drawn", function()
  local inline = require("straps-org.inline")
  local real = inline.parse
  inline.parse = function(text, ...) return text:find("poison") and error("broken") or real(text, ...) end
  local ok, lines = pcall(body, "* TODO a\n*poison*\n\n*fine*\n- [X] b")
  inline.parse = real
  T.eq({ true, "*poison*", "", "fine", "✔ b" }, { ok, unpack(lines, 2) })
  T.eq({ "paragraph" }, vim.tbl_keys(draw.problems(0)))
  inline.parse = function(text, ...) return text:find("poison") and error("broken") or real(text, ...) end
  ok, lines = pcall(body, "- [X] one\n- poison\n\n*fine*")
  inline.parse = real
  T.eq({ true, "✔ one", "• poison", "", "fine" }, { ok, unpack(lines) })
  local strap = require("straps-org.strap")
  local heading = strap.heading
  strap.heading = function() error("broken") end
  ok, lines = pcall(body, "* TODO [#A] One :work:\n*fine*")
  strap.heading = heading
  T.eq({ true, "* TODO [#A] One :work:", "fine" }, { ok, unpack(lines) })
  open("* TODO a")
end)

test("two windows on one buffer have their own layout", function()
  open("* TODO [#A] One\ntext")
  local wide = api.nvim_get_current_win()
  vim.cmd("vsplit | vertical resize 30")
  draw.refresh(0)
  draw.refresh(wide)
  vim.cmd("redraw")
  draw.refresh(0)
  T.eq("* TODO [#A] One", screen()[1])
  api.nvim_set_current_win(wide)
  T.eq(true, screen()[1]:find("⟦ A One ⟧", 1, true) ~= nil)
end)

test("scrolling and edits draw the rows that come into view", function()
  local lines = {}
  for index = 1, 300 do lines[index] = ("- [X] item %d"):format(index) end
  open(table.concat(lines, "\n"))
  vim.cmd("normal! G")
  draw.refresh(0)
  T.eq("✔ item 300", (screen()[#screen()]:gsub("^%s+", "")))
  api.nvim_buf_set_lines(0, 298, 299, false, { "- [ ] new" })
  draw.refresh(0)
  T.eq("☐ new", (screen()[#screen() - 1]:gsub("^%s+", "")))
end)

test("a long section is drawn like a short one", function()
  local lines = { "* TODO a" }
  for index = 1, 3000 do lines[#lines + 1] = index % 50 == 0 and "" or index % 7 == 0 and "- [X] item *b*" or "line *bold*" end
  vim.list_extend(lines, { "", "#+begin_example" })
  for _ = 1, 600 do lines[#lines + 1] = "*raw*" end
  vim.list_extend(lines, { "#+end_example", "*after*" })
  open(table.concat(lines, "\n"))
  local function row(line)
    api.nvim_win_set_cursor(0, { line, 0 })
    vim.cmd("normal! zz")
    draw.refresh(0)
    return (vim.fn.strcharpart(screen()[vim.fn.winline()], 5))
  end
  T.eq({ "line bold", "✔ item b", "  *raw*", "after" }, { row(1500), row(1499 - 1499 % 7 + 1), row(3400), row(#lines) })
  T.eq("example", row(3003))
end)

test("no source shows in a table with long links", function()
  local lines = body("| word 12 | [[id:1234]] | [[id:1234]] |\n| [[https://example.com/a/very/long/path/to/it][link]] | b | c |\nend", 47)
  T.eq("end", lines[#lines])
  for index = 1, #lines - 1 do
    T.eq({ lines[index], true, true }, { lines[index], lines[index]:find("^[┌│├└]") ~= nil, lines[index]:find("[┐│┤┘]$") ~= nil })
  end
  T.eq(nil, table.concat(lines):find("example", 1, true))
end)

test("a table of more than the limit shows its source", function()
  local lines = {}
  for index = 1, draw.TABLE_ROWS + 1 do lines[index] = "| " .. index .. " | *b* |" end
  T.eq("| 1 | b |", body(table.concat(lines, "\n"))[1])
  T.eq("┌─────┬───┐", body("a\n" .. table.concat(lines, "\n", 1, draw.TABLE_ROWS))[2])
end)

test("tags and states are never dropped", function()
  local boxes = "\n- [ ] a" .. ("\n- [X] b"):rep(10)
  for length = 40, 80 do
    local text = table.concat(body("* TODO " .. ("t"):rep(length) .. " :work:home:" .. boxes), " "):gsub("%s+", " ")
    T.eq({ length, true, true, true }, { length, text:find("work:? ?home") ~= nil, text:find("to do", 1, true) ~= nil, text:find("10/11", 1, true) ~= nil })
  end
  for words = 10, 34 do
    local text = table.concat(body("* DOING [#A] COMMENT " .. ("word "):rep(words) .. ":work:"), " "):gsub("%s+", " ")
    T.eq({ words, true, true }, { words, text:find("doing comment", 1, true) ~= nil, text:find("work", 1, true) ~= nil })
  end
end)

test("a heading with tags in column 77 takes two lines", function()
  local heading = ("%-60s%17s"):format("* TODO [#A] Ship the renderer [1/3]", ":work:urgent:")
  local lines = body(heading .. "\ntext")
  T.eq({ "⟦ A Ship the renderer [1/3] ⟧━", "to do  work urgent", "text" }, { vim.fn.strcharpart(lines[1], 0, 30), vim.trim(lines[2]), lines[3] })
  T.eq(true, lines[1]:find("━$") ~= nil)
  vim.cmd("normal! ggzc")
  screen()
  vim.wait(20)
  T.eq(true, screen()[1]:find("to do  work urgent$") ~= nil)
  vim.cmd("normal! zo")
  screen()
  vim.wait(20)
  T.eq("text", vim.fn.strcharpart(screen()[3], 5))
end)

test("a new line changes neither the width of the text nor the place of a strap before the next redraw", function()
  open("* TODO One\ntext")
  screen()
  local function seen() return { draw.width(0), view.strap_at(api.nvim_get_current_win(), 0).sign.col } end
  local before = seen()
  api.nvim_buf_set_lines(0, -1, -1, false, { "more" })
  T.eq(before, seen())
  T.eq(before[1], api.nvim_win_get_width(0) - 5)
end)

test("nothing is drawn again after a new line in several windows", function()
  open("* TODO [[http://example.org/path/longer][x]] one two three four five six")
  local wide, usual, count = api.nvim_get_current_win(), draw.refresh, 0
  vim.cmd("split | vsplit | vsplit")
  draw.refresh = function(...)
    count = count + 1
    if count > 50 then error("drawn too often", 0) end
    return usual(...)
  end
  local function settle(rounds)
    count = 0
    for _ = 1, rounds do
      vim.cmd("redraw")
      vim.wait(1)
    end
    return count
  end
  api.nvim_buf_set_lines(0, -1, -1, false, { "more" })
  usual(wide)
  local first, again = settle(4), settle(4)
  draw.refresh = usual
  draw.reset(wide)
  T.eq({ true, 0 }, { first <= 50, again })
end)

test("the width follows a new statuscolumn", function()
  open("* TODO One\ntext")
  screen()
  for _, column in ipairs({ "", "%l ", "" }) do
    vim.wo.statuscolumn = column
    vim.cmd("redraw")
    local info = vim.fn.getwininfo(api.nvim_get_current_win())[1]
    draw.refresh(0)
    local line = screen()[1]
    T.eq({ column, info.width - info.textoff }, { column, draw.width(0) })
    T.eq({ column, info.width - 1 }, { column, api.nvim_strwidth(line) })
    T.eq({ column, info.textoff + 1 }, { column, view.strap_at(api.nvim_get_current_win(), 0).sign.col })
  end
end)

test("a title that ends at the edge of the window takes no more rows", function()
  local link, wrong = "[[https://example.org/abcdefghijklmnop][lnk]] ", {}
  local words = "ask the printer for 漢字 two hundred "
  for width = 50, 66, 3 do
    open("intro\nNEXT", width + 5)
    for _, form in ipairs({ "* TODO " .. link, "* DOING " .. link, "** TODO " .. link, "* TODO ", "* " }) do
      for _, last in ipairs({ "x", "é", "字" }) do
        for less = 0, 25 do
          local cells = 2 * width + 1 - less - api.nvim_strwidth(form .. last)
          local text = ""
          while cells > 0 and api.nvim_strwidth(text) < cells do text = vim.fn.strcharpart(words:rep(5), 0, vim.fn.strchars(text) + 1) end
          if cells > 0 then
            local title = text:gsub(" $", "y") .. last
            api.nvim_buf_set_lines(0, 0, -1, false, { form .. title, "NEXT" })
            view.refresh(api.nvim_get_current_buf())
            local lines = vim.tbl_map(function(line) return (vim.fn.strcharpart(line, 5)) end, screen())
            local all, count = table.concat(lines):gsub("%s", ""):gsub(vim.pesc((title:gsub("%s", ""))), "")
            local has_blank = vim.list_contains(vim.tbl_map(vim.trim, lines), "")
            if count ~= 1 or has_blank or not all:find("NEXT$") then wrong[#wrong + 1] = { width, form, last, less, lines } end
          end
        end
      end
    end
  end
  T.eq({}, wrong)
end)

test("titles of every length are shown whole", function()
  for _, form in ipairs({ "* TODO %s", "* %s", "* DOING [#A] %s", "** TODO %s   :tag:" }) do
    for length = 30, 160 do
      local title = ("ask the printer for two hundred copies "):rep(5):sub(1, length):gsub(" $", "x")
      local text = table.concat(body(form:format(title)), ""):gsub("%s+", "")
      T.eq({ form, length, true }, { form, length, text:find(title:gsub("%s+", ""), 1, true) ~= nil })
      T.eq({ form, length, form:find("TODO") ~= nil }, { form, length, text:find("todo", 1, true) ~= nil })
    end
  end
end)

test("a term with a box, and marks at one place keep their order", function()
  local expected = { "☐ term :: about", "◐ key ::", "✔ ▤ a :: b", "✔ α text", "☐ ↗ http://x.org foo", "• x" }
  local source = "- [ ] term :: about\n+ [-] key ::\n- [X] [[file:x][a]] :: b\n- [X] \\alpha text\n- [ ] http://x.org foo\n- [@5] x"
  T.eq(expected, body(source))
  vim.cmd("split")
  api.nvim_buf_set_lines(0, -1, -1, false, { "more" })
  view.refresh(api.nvim_get_current_buf())
  for _, win in ipairs(api.nvim_list_wins()) do
    api.nvim_set_current_win(win)
    draw.refresh(0)
    T.eq(expected, vim.tbl_map(function(line) return (vim.fn.strcharpart(line, 5)) end, vim.list_slice(screen(), 1, 6)))
  end
end)

test("a tab in a title is drawn as a space", function()
  T.eq("⟦ one two three ⟧━", vim.fn.strcharpart(body("* TODO one\ttwo three")[1], 0, 18))
end)

test("links, trailing spaces and tabs keep the title whole", function()
  local function seen(text) return (table.concat(body(text), ""):gsub("%s+", "")) end
  for length = 20, 70 do
    local text = "* TODO Read [[https://example.org/" .. ("a"):rep(length - 20) .. "][the page]] before our meeting"
    T.eq({ length, true }, { length, seen(text):find("thepagebeforeourmeeting⟧", 1, true) ~= nil })
  end
  T.eq(true, seen("** [#A] *bold* [1/2] [1/2] [1/2] [[http://x.org/abc/def][link text]]   "):find("linktext", 1, true) ~= nil)
  T.eq("∘ B q─── to do  a", body("*** TODO [#B]\tq :a:")[1])
  T.eq("⟦ Buy milk ⟧━", vim.fn.strcharpart(body("* TODO \tBuy milk")[1], 0, 13))
end)

test("colors of the user are kept", function()
  local look = require("straps-org.look")
  look.setup()
  vim.api.nvim_set_hl(0, "StrapsOrgDim", { fg = 0xff0000 })
  look.apply()
  look.apply()
  T.eq(0xff0000, vim.api.nvim_get_hl(0, { name = "StrapsOrgDim" }).fg)
  vim.api.nvim_set_hl(0, "StrapsOrgDim", {})
  look.apply()
end)

test("colors follow the background", function()
  local look = require("straps-org.look")
  look.setup()
  vim.o.background = "dark"
  look.apply()
  vim.o.background = "light"
  vim.wait(20)
  local title, normal = api.nvim_get_hl(0, { name = "StrapsOrgTitle" }), api.nvim_get_hl(0, { name = "Normal" })
  T.eq(true, look.contrast(title.fg, normal.bg or 0xe0e2ea) > 4)
  vim.o.background = "dark"
  vim.wait(20)
end)

test("a new tab width draws again", function()
  open("* A\n\t- item")
  screen()
  vim.bo.tabstop = 4
  T.eq("• item", vim.trim(vim.fn.strcharpart(screen()[2], 5)))
end)

test("without wrap a long row shows its source", function()
  open("| a | " .. ("word "):rep(30) .. "| b |")
  vim.wo.wrap = false
  T.eq("| a | word", vim.trim(vim.fn.strcharpart(screen()[1], 5)):sub(1, 10))
end)

test("a tab where a line wraps does not show source", function()
  for length = 50, 74 do
    local line = ("w "):rep(length / 2) .. "x\ty and more words here"
    T.eq({ length, nil }, { length, table.concat(body("#+caption: " .. line .. "\n| 1 |"), "\n"):find("#+", 1, true) })
    T.eq({ length, 0 }, { length, #vim.tbl_filter(function(row) return row:find("^y and") ~= nil end, body("| " .. line .. " | z |\n| 1 | 2 |")) })
  end
end)

test("the current window does not change the measure of another", function()
  open("* TODO [[http://example.org/path/longer][x]] one two three four five six")
  local wide, before = api.nvim_get_current_win(), screen()[1]
  vim.cmd("split | vsplit | vsplit")
  api.nvim_buf_set_lines(0, -1, -1, false, { "more" })
  draw.refresh(wide)
  api.nvim_set_current_win(wide)
  screen()
  vim.wait(20)
  T.eq(before, screen()[1])
end)

test("the panel of an unclosed block reaches the end from every start", function()
  local lines = { "* a", "#+begin_src lua" }
  for index = 1, 100 do vim.list_extend(lines, { "line " .. index, "" }) end
  open(table.concat(lines, "\n"))
  api.nvim_win_set_cursor(0, { 150, 0 })
  vim.cmd("normal! zt")
  draw.reset(api.nvim_get_current_win())
  draw.refresh(0)
  local marks = api.nvim_buf_get_extmarks(0, draw.namespace(api.nvim_get_current_win()), { 149, 0 }, { 165, -1 }, { details = true })
  T.eq(17, #vim.tbl_filter(function(mark) return mark[4].line_hl_group == "StrapsOrgPanel" end, marks))
end)

test("markup in the title of the file is drawn", function()
  T.eq("⟦ A bold site α ⟧━", vim.fn.strcharpart(body("#+TITLE: A *bold* [[*x][site]] \\alpha")[1]:gsub("→ ", ""), 0, 18))
end)

test("a hidden buffer with another file type is plain when it comes back", function()
  open("* a\nb")
  local buf = api.nvim_get_current_buf()
  vim.cmd("hide enew")
  view.detach(buf)
  api.nvim_win_set_buf(0, buf)
  T.eq({ "", 0 }, { vim.wo.statuscolumn, vim.wo.conceallevel })
end)

test("many inserts by command refresh once", function()
  open(("* a\nb\n"):rep(100))
  local real, count = draw.refresh, 0
  draw.refresh = function(...) count = count + 1 return real(...) end
  vim.cmd("%normal! Ax")
  draw.refresh = real
  T.eq(true, count <= 8 or count)
  vim.wait(20)
  T.eq("x", vim.fn.strcharpart(screen()[#screen()], 5))
end)

test("text after a planning date is shown", function()
  T.eq(true, body("* TODO a\nSCHEDULED: <2099-12-30 Wed> call Bob first")[2]:find("call Bob first$") ~= nil)
  T.eq(nil, body("* TODO a\nSCHEDULED: <2099-12-30 Wed>--<2099-12-31 Thu> CLOSED: [2026-01-01 Thu]")[2]:find("[-<:]"))
end)

test("bullets stand where the source has them", function()
  open("- a\n\t- nested item\n \t- mixed")
  vim.bo.tabstop = 4
  draw.reset(api.nvim_get_current_win())
  draw.refresh(0)
  local lines = screen()
  T.eq({ "    ◦ nested item", "    ◦ mixed" }, { vim.fn.strcharpart(lines[2], 5), vim.fn.strcharpart(lines[3], 5) })
end)

test("a start number, a short caption and warnings in weeks", function()
  T.eq({ "5. five", "7) ✔ seven", "long b text  (short)" }, body("1. [@5] five\n2) [@7] [X] seven\n#+CAPTION[short]: long *b* text"))
  local planning = function(warning)
    local ahead = os.date("%Y-%m-%d", os.time() + 5 * 86400)
    return require("straps-org.decorate").planning({ { name = "deadline", date = require("straps-org.date").parse(("<%s Mon %s>"):format(ahead, warning), 0) } },
      false, require("straps-org.decorate").today())[2][2]
  end
  T.eq({ "StrapsOrgSoon", "StrapsOrgSoon", "StrapsOrgTitle", "StrapsOrgTitle" }, vim.tbl_map(planning, { "-2w", "-14d", "-1d", "" }))
end)

test("a closed heading reads like the open one", function()
  open("* TODO [#A] see [[https://example.com/x][the page]] and *bold*\ntext\n** In *q*\nx *y*\n* TODO " .. ("word "):rep(30) .. "\nz")
  local before = screen()[1]
  vim.cmd("normal! ggzc")
  T.eq(vim.fn.strcharpart(before, 5), vim.fn.strcharpart(screen()[1], 5))
  vim.cmd("normal! zo3Gzc")
  T.eq("◇ In q───", vim.fn.strcharpart(screen()[3], 5))
  vim.cmd("normal! G0zc")
  local long = screen()
  T.eq({ true, true }, { long[#long]:find("… ⟧", 1, true) ~= nil, long[#long]:find("to do$") ~= nil })
end)

test("rows that a fold reveals are drawn", function()
  open("* One\n** In *q*\nx *y*\n* Two\nc")
  vim.wo.foldlevel = 0
  api.nvim_win_set_cursor(0, { 4, 7 })
  vim.cmd("normal! x")
  draw.refresh(0)
  api.nvim_win_set_cursor(0, { 1, 0 })
  draw.refresh(0)
  vim.wait(20)
  vim.cmd("normal! zR")
  screen()
  vim.wait(20)
  T.eq({ "◇ In q───", "x y" }, { vim.fn.strcharpart(screen()[2], 5), vim.fn.strcharpart(screen()[3], 5) })
end)

test("boxes count the same in short and long sections", function()
  local facts = require("straps-org.facts")
  local parse = require("straps-org.parse")
  local sample = "- [ ] a\n  - [X] no\n  text\n- [-] b\n\n#+begin_src sh\n- [ ] no\n#+end_src\n1. [@3] [X] c\n   - [X] no\n2. [X] d\n- [X]e\ntext\n  - [X] f\n    - [X] no\n  - [ ] g\n"
  local function counted(extra)
    local lines = vim.split("* a\n" .. sample .. ("text\n"):rep(extra), "\n")
    local outline = parse.outline(lines, config.for_lines(lines))
    local info = facts.of(outline, outline.headings[1])
    return { info.done, info.total, info.marks }
  end
  T.eq(counted(0), counted(1100))
  sample = "- [ ] box\n\n\n  - [X] two\n#+begin_src x\n#+end_src\n  - [ ] three\n"
  T.eq(counted(0), counted(1100))
  sample = "- [ ] a\n\n[fn:1] text\n2. [@5] [X] item\n\n\n- [X] b\n#+begin_example\n- [ ] no\n#+end_example\n"
  T.eq(counted(0), counted(1100))
end)

test("bullets keep their depth in a long section", function()
  local lines = { "- parent" }
  for index = 1, 1100 do lines[#lines + 1] = "  - child " .. index end
  open(table.concat(lines, "\n"))
  api.nvim_win_set_cursor(0, { 600, 0 })
  vim.cmd("normal! zz")
  draw.refresh(0)
  T.eq("  ◦ child 599", vim.fn.strcharpart(screen()[vim.fn.winline()], 5))
end)

test("the rail ends above a hidden drawer", function()
  open("* TODO a\n** b\ntext\n:PROPERTIES:\n:ID: x\n:END:\n* c")
  T.eq({ " ┏━━━", " ┠─  ", " ┃   ", " ┃   " }, vim.tbl_map(function(line) return vim.fn.strcharpart(line, 0, 5) end, vim.list_slice(screen(), 1, 4)))
  open("* TODO a\n** b\n:PROPERTIES:\n:ID: x\n:END:\n* c")
  T.eq({ " ┏━━━", " ┗─  ", " ┏━━━" }, vim.tbl_map(function(line) return vim.fn.strcharpart(line, 0, 5) end, screen()))
end)

test("the rail ends at an opened drawer", function()
  open("* TODO a\ntext\n:LOGBOOK:\n- x\n:END:\n* c")
  T.eq(" ┗   text", screen()[2])
  api.nvim_win_set_cursor(0, { 4, 0 })
  draw.refresh(0)
  T.eq({ " ┃   text", " ┗   :END:" }, { screen()[2], screen()[5] })
end)

test("folds stay as they are when the buffer is shown again", function()
  open("* One\na\n* Two\nb")
  local buf = api.nvim_get_current_buf()
  vim.wo.foldlevel = 0
  vim.cmd("split")
  view.dress(0)
  T.eq(0, vim.wo.foldlevel)
  vim.cmd("only | hide enew")
  T.eq("", vim.wo.statuscolumn)
  api.nvim_win_set_buf(0, buf)
  T.eq({ 0, true }, { vim.wo.foldlevel, vim.wo.statuscolumn ~= "" })
end)

test("the rail follows the headings", function()
  open("before\n* TODO a\ntext\n** DONE b\nmore\n* c")
  local rails = vim.tbl_map(function(line) return vim.fn.strcharpart(line, 0, 5) end, screen())
  T.eq({ "     ", " ┏━━━", " ┃   ", " ╂─  ", " ┗   ", " ┏━━━" }, rails)
  vim.wo.number = true
  T.eq("3  ┃   text", screen()[3])
end)

test("a clock line shows its time and a band", function()
  local done = "CLOCK: [2026-12-23 Wed 10:00]--[2026-12-23 Wed 11:00] =>  1:00"
  T.eq({
    "  ◷ 2026-12-23 Wed 10:00 to 11:00  1:00 ━━━━",
    "  ◷ 2026-12-23 Wed 23:00 to 2026-12-24 Thu 01:00  2:00 (written 9:00) ━━…",
    "  ● 2026-12-23 Wed 10:00  running",
    "    ◷ 0:15",
    "  ◷ 2026-12-23 Wed 00:00 to 10:00  10:00 (no total) " .. ("━"):rep(20) .. "…",
  }, vim.list_slice(body("* A\n" .. done .. "\nCLOCK: [2026-12-23 Wed 23:00]--[2026-12-24 Thu 01:00] => 9:00\nCLOCK: [2026-12-23 Wed 10:00]\n"
    .. "  CLOCK: =>  0:15\nCLOCK: [2026-12-23 Wed 00:00]--[2026-12-23 Wed 10:00]", 100), 2))
  T.eq({ "  CLOCK: [2026-12-23 Wed 10:00]--[2026-12-23", "  Wed 11:00] =>  1:00" }, vim.list_slice(body("* A\n" .. done, 50), 2))
end)
