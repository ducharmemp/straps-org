local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 30)
local child, test = H.child, H.test

local FILE = [[
#+TODO: TODO WAIT | DONE
* TODO A
* TODO B :b:
DEADLINE: <2026-12-30 Wed>
:PROPERTIES:
:Effort: 2:00
:Cost: 1
:END:
- [ ] one
- [ ] two
* TODO C :c:
DEADLINE: <2026-12-31 Thu>
* Goal]]

local GONE = 'Org: the heading changed meanwhile: there is no heading "B"'
local CHANGED = 'Org: the heading "B" changed meanwhile, so nothing was written'
local MOVED = "Org: the cursor is at another place now, so nothing was written"

local CHANGES = {
  delete = "vim.api.nvim_buf_set_lines(b, 2, 10, true, {})",
  above = "vim.api.nvim_buf_set_lines(b, 1, 1, true, { '* TODO New', 'text' })",
  value = "vim.api.nvim_buf_set_lines(b, 2, 7, true, { '* WAIT [#A] B :b:n:', 'DEADLINE: <2027-02-02 Tue>', ':PROPERTIES:', ':Effort: 9:00', ':Cost: 500' })",
  item = "vim.api.nvim_buf_set_lines(b, 8, 9, true, {})",
  body = "vim.api.nvim_buf_set_lines(b, 10, 10, true, { 'more' })",
  cursor = "vim.api.nvim_win_set_cursor(0, { 11, 0 })",
  window = "vim.cmd('enew')",
  none = "",
}

local function begin(line, more)
  H.begin(vim.tbl_extend("force", { ["a.org"] = vim.split(FILE, "\n") }, more or {}), "{ clock = { note = true } }")
  H.edit("a.org", line or 3)
  child.lua([[
    _G.b, _G.answer, _G.changed = vim.api.nvim_get_current_buf(), nil, nil
    vim.ui.input = function(options, done) _G.asked_with, _G.answer = options, done end
    vim.ui.select = function(list, _, done) _G.list, _G.answer = list, done end
    function _G.change(code)
      local b = _G.b
      loadstring("local b = ... " .. code)(b)
      _G.changed = vim.api.nvim_buf_get_lines(b, 0, -1, false)
      if #vim.fn.win_findbuf(b) == 0 or vim.bo.filetype == "straps-org-agenda" then require("straps-org.agenda").refresh() end
    end]])
  child.notices()
end

local function change(name) child.lua("_G.change(...)", CHANGES[name]) end
local function answer(text) child.lua("_G.answer(...)", text) end

local function prompt(key)
  child.keys(key)
  H.settle()
  if key == ",p" then child.lua("_G.answer(_G.list[1])") end
end

local function in_menu(name, key)
  child.lua("local code = ... vim.defer_fn(function() _G.change(code) end, 60)", CHANGES[name])
  child.keys(",")
  vim.wait(450)
  child.keys(key)
  H.settle()
end

local function file() return child.lua("return vim.api.nvim_buf_get_lines(_G.b, 0, -1, false)") end

local function unchanged(message)
  T.eq(child.lua("return _G.changed"), file())
  T.eq({ message }, child.notices())
end

local function changed(row, text)
  local wanted = child.lua("return _G.changed")
  wanted[row] = text
  T.eq(wanted, file())
end

local function agenda(title)
  child.lua("vim.cmd('silent write')")
  child.keys(":Org tasks<CR>")
  H.settle(150)
  child.lua("vim.fn.search(' ' .. ... .. ' ')", title)
  child.notices()
end

test("the menu works on the heading where it was opened", function()
  for name, message in pairs({ delete = GONE, value = CHANGED, cursor = MOVED, window = MOVED }) do
    for _, key in ipairs({ "t", "+", "A", "X" }) do
      begin()
      child.lua("vim.fn.setreg('\"', 'before')")
      in_menu(name, key)
      unchanged(message)
      T.eq("before", child.lua("return vim.fn.getreg('\"')"))
    end
  end
  begin()
  in_menu("above", "t")
  changed(5, "* WAIT B :b:")
  begin()
  in_menu("body", "t")
  changed(3, "* WAIT B :b:")
end)

test("the menu works on the line where it was opened", function()
  begin(9)
  in_menu("item", "x")
  unchanged(CHANGED)
  begin(9)
  in_menu("body", "x")
  changed(9, "- [X] one")
  begin(9)
  in_menu("above", "x")
  changed(11, "- [X] one")
  begin(9)
  in_menu("item", "D")
  T.eq({}, child.notices())
  T.eq(true, H.shown("Go to"))
  child.keys("<Esc>")
  child.keys("<Esc>")
  begin(1)
  in_menu("above", "it")
  T.eq({}, child.notices())
  T.eq(false, vim.deep_equal(child.lua("return _G.changed"), file()))
  child.keys("<Esc>")
  begin(1)
  child.lua("vim.defer_fn(function() _G.change([[vim.api.nvim_buf_set_lines(b, 0, 1, true, { 'other' })]]) end, 60)")
  child.keys(",")
  vim.wait(450)
  child.keys("it")
  unchanged("Org: the text before the first heading changed meanwhile, so nothing was written")
end)

test("the menu does nothing when the cursor went to another line, heading or file", function()
  local text = { "* One", "** Twin", "same", "same", "* Two", "** Twin", "same" }
  local function go(line, code, key)
    H.begin({ ["a.org"] = text, ["b.org"] = text })
    H.edit("a.org", line)
    child.lua("local code = ... _G.b = vim.api.nvim_get_current_buf() vim.defer_fn(function() loadstring(code)() end, 60)", code)
    child.keys(",")
    vim.wait(450)
    child.keys(key)
    H.settle()
    T.eq({ code, { MOVED } }, { code, child.notices() })
  end
  local above = "vim.api.nvim_buf_set_lines(0, 0, 0, true, { 'top' }) "
  for _, each in ipairs({ { 3, "vim.api.nvim_win_set_cursor(0, { 4, 0 })" }, { 2, "vim.api.nvim_win_set_cursor(0, { 6, 0 })" },
    { 2, above .. "vim.api.nvim_win_set_cursor(0, { 7, 0 })" }, { 3, above .. "vim.api.nvim_win_set_cursor(0, { 3, 0 })" } }) do
    go(each[1], each[2], "t")
    T.eq(text, vim.list_slice(file(), #file() - 6))
  end
  go(1, "vim.cmd('edit b.org') vim.bo.filetype = 'org'", "t")
  T.eq({ text, text }, { file(), child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)") })
end)

test("an answer for a file that was closed says so", function()
  begin()
  child.keys(",s")
  child.lua("vim.cmd('bwipeout!')")
  answer("DONE")
  H.settle()
  T.eq({ "Org: the buffer is gone" }, child.notices())
end)

test("the menu of the agenda works on the heading where it was opened", function()
  for name, message in pairs({ delete = GONE, value = CHANGED }) do
    for _, key in ipairs({ "t", "+", "A", "s" }) do
      begin()
      agenda("B")
      in_menu(name, key)
      unchanged(message)
      T.eq(false, child.lua("return _G.answer ~= nil"))
    end
  end
  begin()
  agenda("B")
  in_menu("above", "t")
  changed(5, "* WAIT B :b:")
end)

test("the list of agents opens from the menu of the agenda whatever happened to the heading", function()
  begin()
  agenda("B")
  in_menu("delete", "ml")
  T.eq({}, child.notices())
  T.eq(true, H.shown("Agents"))
end)

test("the menu of the agenda leaves out a marked heading that changed", function()
  begin()
  agenda("B")
  child.keys("m")
  child.lua("vim.fn.search(' C ')")
  in_menu("delete", "t")
  T.eq(child.lua("return _G.changed"), file())
  T.eq({ GONE, "Org: 1 mark is gone, because the file changed" }, child.notices())
  begin()
  agenda("B")
  child.keys("m")
  child.lua("vim.fn.search(' C ')")
  child.keys("m")
  in_menu("value", "t")
  changed(11, "* WAIT C :c:")
  T.eq(CHANGED, child.notices()[1])
  H.settle()
  T.eq(true, H.shown("2 marked"))
end)

local REPLACE = { { ",s", "DONE" }, { ",,", "C" }, { ",p", "Cost 2" }, { ",we", "3:00" } }

test("an answer writes nothing if its heading changed while the question was open", function()
  for _, place in ipairs({ "file", "agenda" }) do
    for name, message in pairs({ delete = GONE, value = CHANGED }) do
      for _, each in ipairs(REPLACE) do
        begin()
        if place == "agenda" then agenda("B") end
        prompt(each[1])
        change(name)
        answer(each[2])
        unchanged(message)
      end
    end
  end
  for _, each in ipairs(REPLACE) do
    begin()
    prompt(each[1])
    change("above")
    answer(each[2])
    T.eq({}, child.notices())
    local text, before = file(), child.lua("return _G.changed")
    T.eq(vim.list_slice(before, 1, 4), vim.list_slice(text, 1, 4))
    T.eq(vim.list_slice(before, 13), vim.list_slice(text, 13))
    T.eq(false, vim.deep_equal(before, text))
  end
end)

test("a note and tags are added to the heading as it is now", function()
  for _, place in ipairs({ "file", "agenda" }) do
    begin()
    if place == "agenda" then agenda("B") end
    child.keys(",n")
    H.settle()
    change("value")
    answer("said")
    T.eq(1, select(2, table.concat(file(), "\n"):gsub("B :b:n:.-\n  said\n:END:\n%- %[ %] one", "")))
    begin()
    if place == "agenda" then agenda("B") end
    child.keys(",g")
    H.settle()
    change("value")
    answer("b mine")
    changed(3, "* WAIT [#A] B :b:mine:n:")
    begin()
    agenda("B")
    child.keys("m")
    child.keys(",g")
    H.settle()
    change("value")
    answer("+mine")
    H.settle()
    changed(3, "* WAIT [#A] B :b:n:mine:")
    for _, keys in ipairs({ ",n", ",g" }) do
      begin()
      if place == "agenda" then agenda("B") end
      child.keys(keys)
      H.settle()
      change("delete")
      answer("x")
      unchanged(GONE)
    end
  end
end)

test("a date that was typed in full does not replace one that is newer", function()
  for text, wanted in pairs({ ["2028-01-01"] = false, ["8:00"] = "DEADLINE: <2027-02-02 Tue 08:00>", [""] = false }) do
    begin()
    child.keys(",d")
    change("value")
    child.keys("<C-u>" .. text .. "<CR>")
    H.settle()
    if wanted then changed(4, wanted) else unchanged("Org: the date changed meanwhile, so nothing was written") end
  end
  begin()
  child.keys(",d")
  child.lua("_G.change([[vim.api.nvim_buf_set_lines(b, 2, 3, true, { '* WAIT B' })]])")
  child.keys("<C-u>2028-01-01<CR>")
  H.settle()
  changed(4, "DEADLINE: <2028-01-01 Sat>")
end)

test("one answer for several headings leaves out those that changed", function()
  for _, each in ipairs({ { ",s", "DONE" }, { ",,", "C" }, { ",p", "Cost 2" } }) do
    begin()
    agenda("B")
    child.keys("*")
    child.keys(each[1])
    H.settle()
    change("value")
    answer(each[2])
    local before, text = child.lua("return _G.changed"), file()
    local row = vim.fn.index(text, before[3]) + 1
    T.eq(vim.list_slice(before, 3, 10), vim.list_slice(text, row, row + 7))
    T.eq(false, vim.deep_equal(before, text))
    T.eq(CHANGED, child.notices()[1])
  end
  begin()
  agenda("B")
  child.keys("m")
  child.keys(",d")
  change("value")
  child.keys("2028-01-01<CR>")
  H.settle()
  unchanged(CHANGED)
end)

test("a question about the text of a block does not lead to another block", function()
  local rest = "* B\n#+begin_src c\nsame\n#+end_src"
  for choice = 1, 2 do
    H.begin({ ["a.org"] = "* A\n#+begin_src c\nsame\n#+end_src\n" .. rest })
    H.edit("a.org", 3)
    child.keys(",'")
    child.keys("ccFOR_A<Esc><C-w>p")
    child.lua([[
      local choice = ...
      vim.api.nvim_buf_set_lines(0, 0, 4, true, {})
      _G.asked, _G.old_confirm = 0, _G.old_confirm or vim.fn.confirm
      vim.fn.confirm = function()
        _G.asked = _G.asked + 1
        if _G.asked == 1 then vim.api.nvim_buf_set_lines(vim.fn.bufnr("a.org"), 0, 0, true, { "* New", "text", "more" }) end
        return choice
      end]], choice)
    child.notices()
    child.at(3)
    child.keys(",'")
    child.lua("vim.fn.confirm = _G.old_confirm")
    T.eq({}, child.notices())
    T.eq({ 1, choice == 1 and "FOR_A" or "same" }, { child.lua("return _G.asked"), child.text() })
    child.keys("cckept<Esc>")
    child.keys(":w<CR>")
    T.eq("* New\ntext\nmore\n* B\n#+begin_src c\nkept\n#+end_src", table.concat(child.lua("return vim.api.nvim_buf_get_lines(vim.fn.bufnr('a.org$'), 0, -1, false)"), "\n"))
    child.lua("vim.cmd('silent! only | %bwipeout!')")
  end
end)

test("neither question about a changed block leads to another place", function()
  for nth = 1, 2 do
    for choice = 1, 2 do
      H.begin({ ["a.org"] = "* A\n#+name: n\n#+begin_src c\nold\n#+end_src" })
      H.edit("a.org", 4)
      child.keys(",'")
      child.keys("ccTYPED<Esc><C-w>p")
      child.lua([[
        local nth, choice = ...
        vim.api.nvim_buf_set_lines(0, 0, -1, true, { "" })
        vim.api.nvim_buf_set_lines(0, 0, -1, true, { "* A", "#+name: n", "#+begin_src c", "pulled", "#+end_src" })
        _G.asked, _G.old_confirm = 0, _G.old_confirm or vim.fn.confirm
        vim.fn.confirm = function()
          _G.asked = _G.asked + 1
          if _G.asked == nth then vim.api.nvim_buf_set_lines(vim.fn.bufnr("a.org"), 0, 0, true, { "* New", "text", "more" }) end
          return _G.asked == nth and choice or 1
        end]], nth, choice)
      child.notices()
      child.at(4)
      child.keys(",'")
      child.lua("vim.fn.confirm = _G.old_confirm")
      T.eq({}, child.notices())
      T.eq({ nth == 1 and choice == 2 and 1 or 2, choice == 2 and "pulled" or "TYPED" }, { child.lua("return _G.asked"), child.text() })
      child.keys("cckept<Esc>")
      child.keys(":w<CR>")
      T.eq("* New\ntext\nmore\n* A\n#+name: n\n#+begin_src c\nkept\n#+end_src", table.concat(child.lua("return vim.api.nvim_buf_get_lines(vim.fn.bufnr('a.org$'), 0, -1, false)"), "\n"))
      child.lua("vim.cmd('silent! only | %bwipeout!')")
    end
  end
end)

test("the note of a clock goes to its heading as it is now", function()
  begin()
  child.keys(",wi")
  H.settle()
  child.notices()
  child.keys(",wo")
  H.settle()
  child.lua("_G.change([[vim.api.nvim_buf_set_lines(b, 2, 3, true, { '* WAIT [#A] B :b:n:' }) vim.api.nvim_buf_set_lines(b, 1, 1, true, { '* TODO New' })]])")
  answer("did it")
  H.settle()
  local text = table.concat(file(), "\n")
  T.eq({ true, false }, { text:find("* WAIT %[#A%] B :b:n:.-CLOCK: %b[]%-%-%b[] =>  0:00.-did it.-%* TODO C") ~= nil, text:find("CLOCK: %b[]\n") ~= nil })
  T.eq({}, vim.tbl_filter(function(said) return said:find("changed meanwhile") ~= nil end, child.notices()))
end)

test("a new table goes only to the place where it was asked for", function()
  local text = { "* A", "a", "* B", "b", "* C", "c" }
  for code, message in pairs({ ["vim.api.nvim_buf_set_lines(b, 2, 4, true, {})"] = GONE,
    ["vim.api.nvim_buf_set_lines(b, 2, 4, true, {}) vim.api.nvim_buf_set_lines(b, 4, 4, true, { '* B', 'b' })"] = "Org: the place of the table is gone, so nothing was written" }) do
    begin(4, { ["a.org"] = text })
    child.keys(",bn")
    child.lua("_G.change(...)", code)
    answer("1x1")
    H.settle()
    unchanged(message)
  end
  begin(4, { ["a.org"] = text })
  child.keys(",bn")
  child.lua("_G.change(...)", "vim.api.nvim_buf_set_lines(b, 0, 0, true, { 'top' })")
  answer("1x1")
  H.settle()
  T.eq({ "b", "|   |" }, vim.list_slice(file(), 5, 6))
end)

test("a note for the log of a closed file says so", function()
  begin(2, { ["a.org"] = { "#+TODO: TODO | DONE(d@)", "* TODO B" } })
  child.keys(",t")
  H.settle()
  child.lua("vim.cmd('bwipeout!')")
  answer("why")
  H.settle()
  T.eq({ "Org: the buffer is gone" }, child.notices())
end)

test("the export writes the heading where its menu was opened", function()
  begin(4, { ["e.org"] = { "* Same", "first", "* Other", "* Same", "second" } })
  H.edit("e.org", 4)
  child.lua("_G.b = vim.api.nvim_get_current_buf()")
  child.lua("vim.defer_fn(function() vim.api.nvim_buf_set_lines(_G.b, 0, 3, true, {}) end, 60)")
  child.keys(",E")
  vim.wait(500)
  child.keys("m")
  H.settle(300)
  local function written(...)
    local text = H.get("e.md")
    vim.fn.delete(H.path("e.md"))
    return vim.tbl_map(function(word) return text:find(word, 1, true) ~= nil end, { ... })
  end
  T.eq({ true, false }, written("second", "first"))
  child.notices()
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, true, { '* Same', '11', '* Same', '22', '* Same', '33' })")
  child.at(3, 0)
  child.lua("_G.b = vim.api.nvim_get_current_buf() vim.defer_fn(function() vim.api.nvim_buf_set_lines(_G.b, 0, 2, true, {}) end, 60)")
  child.keys(",E")
  vim.wait(500)
  child.keys("m")
  H.settle(300)
  T.eq({ false, true, false }, written("11", "22", "33"))
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, true, { '* Same', 'one', '* Same', ':PROPERTIES:', ':ID: q', ':END:', 'two' })")
  child.at(3, 0)
  child.lua("_G.b = vim.api.nvim_get_current_buf() vim.defer_fn(function() vim.api.nvim_buf_set_lines(_G.b, 0, 0, true, { '* Same', 'new' }) end, 60)")
  child.keys(",E")
  vim.wait(500)
  child.keys("m")
  H.settle(300)
  T.eq({ true, false }, { H.get("e.md"):find("two", 1, true) ~= nil, H.get("e.md"):find("one", 1, true) ~= nil })
  vim.fn.delete(H.path("e.md"))
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, true, { '* One', '1', '* Two', '2' })")
  child.at(3, 0)
  child.lua("_G.b = vim.api.nvim_get_current_buf() vim.defer_fn(function() vim.api.nvim_buf_set_lines(_G.b, 1, 3, true, { 'more', '* TODO Two' }) end, 60)")
  child.keys(",E")
  vim.wait(500)
  child.keys("m")
  H.settle(300)
  T.eq({ true, false }, { H.get("e.md"):find("Two", 1, true) ~= nil, H.get("e.md"):find("One", 1, true) ~= nil })
end)

local function open(text, line)
  H.begin({ ["a.org"] = text }, "{ clock = { note = true } }")
  H.edit("a.org", line)
  child.lua([[
    _G.b, _G.answer = vim.api.nvim_get_current_buf(), nil
    vim.ui.input = function(_, done) _G.answer = done end
    vim.ui.select = function(list, _, done) _G.list, _G.answer = list, done end]])
  child.notices()
end

local function run(code) child.lua("local b = _G.b loadstring('local b = ... ' .. ...)(b) _G.changed = vim.api.nvim_buf_get_lines(b, 0, -1, false)", code) end

local function during_menu(prefix, code, key)
  child.lua("local code = ... vim.defer_fn(function() loadstring('local b = ... ' .. code)(_G.b) end, 60)", code)
  child.keys(prefix)
  vim.wait(450)
  child.keys(key)
  H.settle(150)
end

local function marks_left()
  return child.lua("return #vim.api.nvim_buf_get_extmarks(_G.b, vim.api.nvim_create_namespace('straps-org-marks'), 0, -1, {})")
end

local function lost(title) return ('Org: the heading "%s" changed meanwhile, so nothing was written'):format(title) end

test("an answer does not go to another heading that has the title of a deleted one", function()
  local cases = { { "* Plan\ntext\n** Plan", "vim.api.nvim_buf_set_lines(b, 0, 2, true, {})" },
    { "* Plan\n* Other\n* End", "vim.api.nvim_buf_set_lines(b, 0, 1, true, {}) vim.api.nvim_buf_set_lines(b, 0, 1, true, { '* Plan' })" },
    { "* Plan\ntext\n* Plan\ntext", "vim.api.nvim_buf_set_lines(b, 0, 2, true, {})" } }
  for _, case in ipairs(cases) do
    for _, each in ipairs({ { ",g", "home" }, { ",n", "said" }, { ",s", "TODO" }, { ",bn", "1x1" }, { ",we", "2:00" } }) do
      open(case[1], 1)
      child.keys(each[1])
      run(case[2])
      answer(each[2])
      H.settle()
      unchanged(lost("Plan"))
      T.eq(0, marks_left())
    end
    open(case[1], 1)
    child.keys(",d")
    run(case[2])
    child.keys("2028-01-01<CR>")
    H.settle()
    unchanged(lost("Plan"))
    open(case[1] .. "\n* Goal", 1)
    child.keys(",r")
    H.settle(150)
    run(case[2])
    child.keys("Goal<CR>")
    H.settle(150)
    unchanged(lost("Plan"))
  end
  for _, keys in ipairs({ ",g", ",n" }) do
    open("* TODO Plan\ntext\n** Plan", 1)
    agenda("Plan")
    child.keys(keys)
    H.settle()
    run("vim.api.nvim_buf_set_lines(b, 0, 2, true, {})")
    answer("home")
    H.settle()
    unchanged(lost("Plan"))
  end
end)

test("the note of a clock does not stop the clock of another heading with the same title", function()
  open("* Plan\n:LOGBOOK:\nCLOCK: [2026-01-05 Mon 10:00]\n:END:\n** Plan\n:LOGBOOK:\nCLOCK: [2026-01-05 Mon 11:00]\n:END:", 1)
  child.keys(",wo")
  H.settle()
  run("vim.api.nvim_buf_set_lines(b, 0, 4, true, {})")
  answer("did it")
  H.settle()
  unchanged(lost("Plan"))
end)

test("the menu finds its heading when only a counter, another line or a parent changed", function()
  open("* TODO P [0/2]\n** TODO x\n** TODO y", 1)
  during_menu(",", "vim.api.nvim_buf_set_lines(b, 0, 2, true, { '* TODO P [1/2]', '** DONE x' })", "t")
  T.eq({ { "* DONE P [1/2]", {} } }, { { file()[1], child.notices() } })
  local twins = "* TODO Twin\nx\n* TODO Twin\ny\n* Z"
  for _, code in ipairs({ "vim.api.nvim_buf_set_lines(b, -1, -1, true, { 'more' })",
    "vim.api.nvim_buf_set_lines(b, 2, 3, true, { '* TODO Twin [1/1]' })" }) do
    open(twins, 3)
    during_menu(",", code, "t")
    T.eq({ "* TODO Twin", {} }, { file()[1], child.notices() })
    T.eq("* DONE Twin", file()[3]:sub(1, 11))
    open(twins, 3)
    child.keys(",s")
    run(code)
    answer("DONE")
    T.eq({ "* TODO Twin", "* DONE Twin" }, { file()[1], file()[3]:sub(1, 11) })
  end
  open(twins, 4)
  child.keys(",bn")
  run("vim.api.nvim_buf_set_lines(b, -1, -1, true, { 'more' })")
  answer("1x1")
  T.eq({ "y", "|   |" }, vim.list_slice(file(), 4, 5))
  open("* P\n** TODO A", 2)
  during_menu(",", "vim.api.nvim_buf_set_lines(b, 0, 1, true, { '* Q' })", "t")
  T.eq({ { "* Q", "** DONE A" }, {} }, { vim.list_slice(file(), 1, 2), child.notices() })
end)

test("an answer stays with its heading when titles are typed, exchanged or taken back", function()
  local function names(first, second)
    return ("local function name(row, text) vim.api.nvim_buf_set_text(b, row, 0, row, -1, { text }) end name(0, '* %s') name(2, '* %s')"):format(first, second)
  end
  open("* A\nx\n* B\ny", 1)
  child.keys(",g")
  run(names("B", "A"))
  answer("home")
  changed(1, "* B :home:")
  open("* A\nx\n* B\ny", 1)
  child.keys(",g")
  run("vim.api.nvim_buf_set_lines(b, 0, 1, true, { '* B' }) vim.api.nvim_buf_set_lines(b, 2, 3, true, { '* A' })")
  answer("home")
  unchanged(lost("A"))
  open("* A\n* B", 1)
  child.keys(",g")
  run("vim.api.nvim_buf_set_lines(b, 0, 1, true, { '* B' }) vim.api.nvim_buf_set_lines(b, 1, 2, true, { '* A' })")
  answer("home")
  unchanged(lost("A"))
  open("* A\n* A\ntext", 1)
  child.keys(",g")
  run("vim.api.nvim_buf_set_lines(b, 0, 0, true, { '* A', 'other' })")
  answer("home")
  changed(3, "* A :home:")
  open("* A\nx\n* B\nx", 1)
  child.keys(",g")
  run("vim.api.nvim_buf_set_lines(b, 0, 1, true, { '* B' }) vim.api.nvim_buf_set_lines(b, 2, 3, true, { '* A' })")
  answer("home")
  unchanged(lost("A"))
  open("* A\n* A\ny", 1)
  child.keys(",g")
  run("vim.api.nvim_buf_set_lines(b, 0, 3, true, { '* A', 'y' })")
  answer("home")
  unchanged(lost("A"))
  open("* A\nx\n* B", 3)
  child.keys(",g")
  run("vim.cmd('2join')")
  answer("home")
  unchanged('Org: the heading changed meanwhile: there is no heading "B"')
  open("* A\n* A\ntext", 1)
  child.keys(",g")
  run("vim.cmd('1delete') vim.cmd('silent undo')")
  answer("home")
  changed(1, "* A :home:")
  open("* A\nx\n* B\ny", 1)
  child.keys(",g")
  run("vim.cmd('1,2delete') vim.cmd('$put')")
  answer("home")
  changed(3, "* A :home:")
end)

test("the menu asks for a note after the state changed, and leaves a check box that changed", function()
  open("* TODO A\ntext", 1)
  during_menu(",", "vim.api.nvim_buf_set_lines(b, 0, 1, true, { '* DONE A', 'CLOSED: [2026-12-28 Mon]' })", "n")
  T.eq({ {}, true }, { child.notices(), child.lua("return _G.answer ~= nil") })
  answer(nil)
  open("* A\n- [ ] one", 2)
  during_menu(",", "vim.api.nvim_buf_set_text(b, 1, 3, 1, 4, { 'X' })", "x")
  T.eq({ { "* A", "- [X] one" }, { lost("A") } }, { file(), child.notices() })
end)

test("only the value that the answer replaces must be the one that was shown", function()
  local text = "#+TODO: TODO WAIT DONE\n* TODO A\nDEADLINE: <2026-12-30 Wed>\n:PROPERTIES:\n:Cost: 1\n:Size: 2\n:END:"
  local other = "vim.api.nvim_buf_set_lines(b, 5, 6, true, { ':Size: 3' })"
  local typed = "vim.api.nvim_buf_set_text(b, 1, 2, 1, 6, { 'WAIT' })"
  for _, each in ipairs({ { ",s", other, "DONE", "* DONE A" }, { ",s", typed, "DONE" }, { ",p", other, "Cost 5", ":Cost: 5" },
    { ",p", other, "size 5" }, { ",,", typed, "B", "* WAIT [#B] A" }, { ",we", other, "2:00", ":EFFORT: 2:00" },
    { ",we", "vim.api.nvim_buf_set_lines(b, 5, 5, true, { ':EFFORT: 9:00' })", "3:00" } }) do
    open(text, 2)
    prompt(each[1])
    run(each[2])
    answer(each[3])
    H.settle()
    if each[4] then
      T.eq({ each, {} }, { each, child.notices() })
      T.eq({ each[3], true }, { each[3], vim.list_contains(file(), each[4]) })
    else
      unchanged(lost("A"))
    end
  end
end)

test("a date is compared by its value and not by its column", function()
  local beside = "vim.api.nvim_buf_set_lines(b, 1, 2, true, { 'SCHEDULED: <2026-12-28 Mon> DEADLINE: <2026-12-30 Wed>' })"
  for _, place in ipairs({ "file", "agenda" }) do
    for typed, wanted in pairs({ ["2028-01-01"] = "SCHEDULED: <2026-12-28 Mon> DEADLINE: <2028-01-01 Sat>", [""] = "SCHEDULED: <2026-12-28 Mon>" }) do
      open("* TODO B\nDEADLINE: <2026-12-30 Wed>", 1)
      if place == "agenda" then agenda("B") end
      child.keys(",d")
      H.settle()
      run(beside)
      child.keys("<C-u>" .. typed .. "<CR>")
      H.settle()
      changed(2, wanted)
    end
  end
end)

test("actions for the whole file work when the heading is gone, but only in their file", function()
  local gone = "vim.api.nvim_buf_set_lines(b, 1, 2, true, {})"
  open("* A\n* B", 2)
  during_menu(",e", gone, "m")
  T.eq({ true, false }, { H.get("a.md"):find("A", 1, true) ~= nil, H.get("a.md"):find("B", 1, true) ~= nil })
  vim.fn.delete(H.path("a.md"))
  open("* A\n* B", 2)
  child.lua("vim.defer_fn(function() vim.api.nvim_buf_set_lines(_G.b, 1, 2, true, {}) end, 60)")
  child.keys(",")
  vim.wait(450)
  child.keys("e")
  child.keys("m")
  H.settle(300)
  T.eq(1, vim.fn.filereadable(H.path("a.md")))
  open("* A\n* B", 2)
  during_menu(",", gone, "vk")
  T.eq({ "Org: no block of this file runs" }, child.notices())
  open("* A\n* B", 2)
  during_menu(",", "vim.cmd('enew!')", "vk")
  T.eq({ "Org: another file is shown now, so nothing was done" }, child.notices())
  for _, keys in ipairs({ ",e", ",E" }) do
    open("* A\n* B", 2)
    during_menu(keys, "vim.cmd('bwipeout! ' .. b)", "m")
    T.eq({ "Org: the buffer is gone" }, child.notices())
  end
end)

test("a link and a date are written after a change of another line, and not after one of their line", function()
  local above, line = "vim.api.nvim_buf_set_lines(b, 0, 0, true, { '* New' })", "vim.api.nvim_buf_set_lines(b, 1, 2, true, { 'one 2 three' })"
  local text, typed = "* A\none two three", "vim.api.nvim_buf_set_text(b, 1, 4, 1, 7, { '2' })"
  for _, code in ipairs({ above, line, typed }) do
    open(text, 2)
    child.keys("w,il")
    H.settle(150)
    child.keys("https://x.y<CR>")
    H.settle()
    run(code)
    answer("txt")
    if code == above then changed(3, "one [[https://x.y][txt]]two three") else unchanged("Org: the line changed meanwhile, so no link was written") end
    open(text, 2)
    child.keys("wviw,il")
    H.settle(150)
    run(code)
    child.keys("https://x.y<CR>")
    H.settle()
    if code == above then changed(3, "one [[https://x.y][two]] three") else unchanged("Org: the line changed meanwhile, so no link was written") end
    open(text, 2)
    child.keys("w,i.")
    H.settle()
    run(code)
    child.keys("<C-u>2028-01-01<CR>")
    H.settle()
    if code == above then
      T.eq(1, select(2, file()[3]:gsub("<2028%-01%-01 Sat>", "")))
    else
      unchanged("Org: the line changed meanwhile, so nothing was written")
    end
    T.eq(0, marks_left())
  end
  open("* A\nsee [[https://x.y][old\nname]] here", 2)
  child.keys("fh,il")
  H.settle(150)
  child.keys("<CR>")
  H.settle()
  run(above)
  answer("new")
  T.eq({ "* New", "* A", "see [[https://x.y][new]] here" }, file())
end)

test("after a reload the heading is found by its ID or by its path and text", function()
  local function reload(text, how)
    child.lua([[
      local text, how = ...
      vim.fn.writefile(vim.split(text, "\n"), vim.api.nvim_buf_get_name(_G.b))
      if how == "edit" then vim.cmd("silent edit!") else
        vim.o.autoread = true
        vim.uv.fs_utime(vim.api.nvim_buf_get_name(_G.b), 5, 5)
        vim.cmd("silent checktime")
      end
      _G.changed = vim.api.nvim_buf_get_lines(_G.b, 0, -1, false)]], text, how)
  end
  for _, how in ipairs({ "edit", "checktime" }) do
    for _, each in ipairs({ { "* B\ny\n* A\nx", 3 }, { "* B\nx\n* A\ny" }, { "* A\nx\n* A\nx" }, { "* A\ny\n* A\nx", 3 }, { "* C\nx" } }) do
      open("* A\nx\n* B\ny", 1)
      child.keys(",g")
      reload(each[1], how)
      child.notices()
      answer("home")
      if each[2] then changed(each[2], "* A :home:") else
        unchanged(each[1] == "* C\nx" and 'Org: the heading changed meanwhile: there is no heading "A"' or lost("A"))
      end
    end
    open("* A\n:PROPERTIES:\n:ID: q\n:END:", 1)
    child.keys(",g")
    reload("* A\n* New\n:PROPERTIES:\n:ID: q\n:END:\nmore", how)
    child.notices()
    answer("home")
    changed(2, "* New :home:")
  end
end)

test("an answer from the agenda for a file without a buffer finds the same heading or none", function()
  for _, each in ipairs({ { "* TODO A\nz\n* TODO A\nx", 3 }, { "* TODO A\ny" }, { "* TODO A\nx\n* TODO A\nx" } }) do
    open("* TODO A\nx", 1)
    agenda("A")
    child.lua("vim.cmd('bwipeout! ' .. _G.b)")
    child.keys(",g")
    H.settle()
    H.put("a.org", vim.split(each[1], "\n"))
    answer("home")
    H.settle(150)
    local wanted = vim.split(each[1], "\n")
    if each[2] then wanted[each[2]] = "* TODO A :home:" end
    T.eq(table.concat(wanted, "\n"), (H.get("a.org"):gsub("\n$", "")))
    T.eq(each[2] and {} or { lost("A") }, child.notices())
  end
end)

test("an edit of the plugin leaves the question at its heading", function()
  open("* Twin\nz\ny\n* Twin", 1)
  child.keys(",g")
  child.lua([[
    require("straps-org.edit").apply({ actor = { kind = "user" }, origin = "agenda", file = vim.api.nvim_buf_get_name(_G.b),
      operations = { { op = "insert", at = { preamble = true }, place = "first", lines = { "* Twin", "z", "x" } } } }, function() end)
    _G.changed = vim.api.nvim_buf_get_lines(_G.b, 0, -1, false)]])
  T.eq({ "* Twin", "z", "x", "* Twin", "z", "y", "* Twin" }, file())
  answer("home")
  changed(4, "* Twin :home:")
  open("* TODO Twin\n* TODO Twin", 2)
  child.keys(",n")
  child.lua("vim.api.nvim_win_set_cursor(0, { 2, 0 }) require('straps-org.actions').run('state', 'DONE')")
  answer("said")
  T.eq({ "* TODO Twin", "* DONE Twin" }, vim.list_slice(file(), 1, 2))
  T.eq(true, vim.list_contains(file(), "  said"))
end)

test("an edit of the plugin moves the question exactly, also between headings with one title", function()
  local text = "#+ARCHIVE: ::* Old\n* TODO B\nx\n* TODO B\ny\n* TODO B\ny\n* Old"
  local function at(row)
    return ([[{ path = { "%s" }, line = %d, revision = file }]]):format(row == 8 and "Old" or "B", row)
  end
  local function hunk(first, last, ...) return { first = first, last = last, new = table.concat({ ... }, "\n") } end
  local function apply(request)
    child.lua([[
      local address, parse = require("straps-org.address"), require("straps-org.parse")
      local config, name = require("straps-org.config"), vim.api.nvim_buf_get_name(_G.b)
      local lines = vim.api.nvim_buf_get_lines(_G.b, 0, -1, false)
      local file = address.revision(parse.outline(lines, config.for_lines(lines, name)), nil, "file")
      local request = loadstring("local file = ... return " .. (...))(file)
      if request.text then request.text.baseline = table.concat(lines, "\n") end
      request = vim.tbl_extend("force", { actor = { kind = "user" }, origin = "buffer", file = name }, request)
      _G.result = nil
      require("straps-org.edit").apply(request, function(result) _G.result = result end)
      _G.changed = vim.api.nvim_buf_get_lines(_G.b, 0, -1, false)]], request)
  end
  local function operation(fields) return ("{ operations = { { %s } } }"):format(fields) end
  local cases = {
    { operation("op = 'set', at = " .. at(6) .. ", properties = { { name = 'K', value = '1' } }"), 6 },
    { operation("op = 'set', at = " .. at(4) .. ", state = 'DONE'"), 7 },
    { operation("op = 'clock_in', at = " .. at(4)), 9 },
    { operation("op = 'clock_in', at = " .. at(6)), 6 },
    { "{ bookkeeping = true, operations = { { op = 'usage', at = " .. at(4) .. ", requests = 1, input = 2, output = 3 } } }", 11 },
    { operation("op = 'insert', at = " .. at(6) .. ", place = 'before', lines = { '* TODO B', 'y' }"), 8 },
    { operation("op = 'insert', at = " .. at(6) .. ", place = 'after', lines = { '* TODO B', 'y' }"), 6 },
    { operation("op = 'delete', at = " .. at(4)), 4 },
    { operation("op = 'delete', at = " .. at(6)) },
    { operation("op = 'move', at = " .. at(6) .. ", to = " .. at(2) .. ", place = 'before'"), 2 },
    { operation("op = 'move', at = " .. at(2) .. ", to = " .. at(6) .. ", place = 'after'"), 4 },
    { "{ transfer = { op = 'refile', file = name, at = " .. at(4) .. ", to = " .. at(8) .. " } }", 4 },
    { "{ transfer = { op = 'refile', file = name, at = " .. at(6) .. ", to = " .. at(8) .. " } }", 7, "** TODO B :home:" },
    { "{ transfer = { op = 'archive', at = " .. at(4) .. " } }", 4 },
    { "{ transfer = { op = 'archive', at = " .. at(6) .. " } }", 7, "** TODO B :home:" },
    { ("{ text = { hunks = { %s } } }"):format(vim.inspect(hunk(7, 7, "other", "more"))), 6 },
    { ("{ text = { hunks = { %s, %s } } }"):format(vim.inspect(hunk(3, 3)), vim.inspect(hunk(6, 5, "* TODO B", "y"))), 7 },
    { ("{ text = { hunks = { %s } } }"):format(vim.inspect(hunk(6, 6, "* DONE B"))), 6, "* DONE B :home:" },
    { ("{ text = { hunks = { %s } } }"):format(vim.inspect(hunk(4, 7, "* TODO B", "n", "* TODO B", "y"))) },
    { ("{ text = { hunks = { %s } } }"):format(vim.inspect(hunk(4, 7, "* TODO B", "n", "* TODO B", "m"))) },
    { "{ text = { hunks = { { old = 'x\\n* TODO B', new = 'x\\nz\\n* TODO B' } } } }", 7 },
    { "{ text = { hunks = { { old = 'x\\n* TODO B\\ny\\n', new = 'x\\n* TODO B\\ny\\n* TODO Z ' } } } }" },
    { "{ text = { hunks = { { old = 'x\\n* TODO', new = '* TODO B\\ny\\n* DONE' }, "
      .. "{ old = ' B\\ny\\n* TODO B', new = '\\n* TODO B\\ny\\n* TODO B' } } } }", line = 4 },
  }
  for number, case in ipairs(cases) do
    open(text, case.line or 6)
    child.keys(",g")
    apply((case[1]:gsub("file = name", function() return "file = vim.api.nvim_buf_get_name(_G.b)" end)))
    T.eq({ number, "nil" }, { number, child.lua("return tostring(_G.result.message)") })
    local wanted = child.lua("return _G.changed")
    child.notices()
    answer("home")
    if case[2] then wanted[case[2]] = case[3] or "* TODO B :home:" end
    T.eq({ number, wanted, case[2] and {} or { lost("B") } }, { number, file(), child.notices() })
  end
end)

test("an edit that is taken back or repeated leaves the question at its heading", function()
  local function heading_after(code, number, may_differ)
    open("* B\nx\n* B\ny\n* B\ny", 5)
    return child.lua([[
      local parse, config, marks = require("straps-org.parse"), require("straps-org.config"), require("straps-org.marks")
      local function outline()
        local lines = vim.api.nvim_buf_get_lines(_G.b, 0, -1, false)
        return parse.outline(lines, config.for_lines(lines, "/x/a.org"))
      end
      local before = outline()
      local code, number, may_differ = ...
      local held, line = marks.heading(_G.b, before, before.headings[number]), marks.lines(_G.b, 3, 3)
      loadstring("local b, save = ... " .. code)(_G.b, require("straps-org.save"))
      _G.line = line.find() or "none"
      line.drop()
      local found = held.find(outline(), may_differ)
      held.drop()
      return { found and found.row or "none", vim.api.nvim_buf_line_count(_G.b) }]], code, number or 3, may_differ == true)
  end
  local new = "{ '* B', 'y', '* B', 'y' }"
  T.eq({ 2, 4 }, heading_after("assert(save.change(b, " .. new .. ", { save = false, rows = { [2] = 0, [4] = 2 } }))"))
  T.eq({ "none", 4 }, heading_after("assert(save.change(b, " .. new .. ", { save = false, rows = { [2] = 2 } }))"))
  T.eq({ "none", 4 }, heading_after("assert(save.change(b, " .. new .. ", { save = false }))"))
  T.eq({ "none", 6 }, heading_after([[assert(save.change(b, { "* B", "x", "* B", "y", "* B", "z" }, { save = false }))]]))
  T.eq({ "none", 4 }, heading_after("save.as_one_step(b, function() vim.api.nvim_buf_set_lines(b, 2, 4, true, {}) end)", 2))
  T.eq({ 0, 6 }, heading_after([[save.as_one_step(b, function()
    assert(save.change(b, { "* B", "y", "* B", "x", "* B", "y" }, { save = false, rows = { [0] = 2, [2] = 4, [4] = 0 } }))
  end)]]))
  T.eq({ 5, 7 }, heading_after([[
    vim.cmd("silent write")
    vim.api.nvim_buf_attach(b, false, { on_lines = function()
      vim.o.write = false
      return true
    end })
    local ok = save.change(b, { "* B", "y", "* B", "x", "* B", "y" }, { rows = { [0] = 2, [2] = 4 } })
    vim.o.write = true
    vim.api.nvim_buf_set_lines(b, 0, 0, true, { "* New" })
    assert(not ok)]]))
  T.eq({ 5, 7 }, heading_after([[
    vim.api.nvim_buf_set_lines(b, 4, 6, true, { "* B", "z" })
    assert(save.change(b, { "* B", "x", "* B", "new", "y", "* B", "z" }, { save = false, rows = { [0] = 0, [2] = 2, [4] = 5 } }))]],
    3, true))
  local other = [[
    local here = vim.api.nvim_buf_get_name(b)
    local there = here:gsub("a%.org$", "other.org")
    vim.fn.writefile({ "* B", "y" }, there)
    vim.cmd("silent write | silent split " .. there)
    local parse, address = require("straps-org.parse"), require("straps-org.address")
    local function move(from, row, to, op)
      local lines = vim.api.nvim_buf_get_lines(vim.fn.bufnr(from), 0, -1, false)
      local outline = parse.outline(lines, require("straps-org.config").for_lines(lines, from))
      local at = { path = { "B" }, line = row + 1, revision = address.revision(outline, nil, "file") }
      local transfer = { op = "refile", at = at, file = to, place = "first" }
      if op then transfer = { op = op, at = at } end
      local request = { actor = { kind = "user" }, origin = "buffer", file = from, transfer = transfer }
      require("straps-org.edit").apply(request, function(result) assert(result.ok, vim.inspect(result)) end)
    end
  ]]
  T.eq({ 2, 4 }, heading_after(other .. "move(here, 2, there)"))
  T.eq({ 6, 8 }, heading_after(other .. "move(there, 0, here)"))
  T.eq({ 2, 8 }, heading_after(other .. "move(there, 0, here)", 1))
  T.eq({ 7, 9 }, heading_after(other .. [[
    vim.api.nvim_buf_set_lines(vim.fn.bufnr(there), 0, -1, true, { "* B", "** B", "y" })
    move(there, 0, here)]]))
  T.eq({ 8, 10 }, heading_after(other .. [[
    vim.api.nvim_buf_set_lines(b, 0, 2, true, { "#+ARCHIVE: ::datetree/", "* B", "x", "* 2999" })
    move(here, 1, nil, "archive")
    local count = vim.api.nvim_buf_line_count(b)
    vim.api.nvim_buf_set_lines(b, 0, count - 10, true, {})]]))
  T.eq({ 4, 7 }, heading_after(other .. [[
    vim.api.nvim_buf_set_lines(vim.fn.bufnr(there), 0, -1, true, { "#+ARCHIVE: " .. here .. "::* Old", "* B", "** B", "y" })
    move(there, 1, nil, "archive")
    vim.api.nvim_buf_set_lines(b, 7, -1, true, {})]]))
  local function line_after(code)
    heading_after(code, 2)
    return child.lua("return _G.line")
  end
  T.eq(1, line_after("assert(save.change(b, { '* B', 'y' }, { save = false, rows = { [2] = 0 } }))"))
  T.eq(3, line_after([[save.as_one_step(b, function()
    vim.api.nvim_buf_set_lines(b, 4, 6, true, {})
    vim.api.nvim_buf_set_lines(b, 0, 0, true, { "* B", "y" })
    vim.api.nvim_buf_set_lines(b, 2, 4, true, {})
  end)]]))
  T.eq({ 5, 7 }, heading_after("local back = save.checkpoint(b) assert(save.change(b, " .. new
    .. ", { save = false, rows = { [2] = 2 } })) back() vim.api.nvim_buf_set_lines(b, 0, 0, true, { '* New' })"))
  T.eq({ 4, 6 }, heading_after([[
    local put, count = vim.api.nvim_buf_set_lines, 0
    vim.api.nvim_buf_set_lines = function(...)
      count = count + 1
      if count == 2 then error("stopped") end
      return put(...)
    end
    local ok = save.change(b, { "* B", "y", "* C", "z", "* C" }, { save = false, rows = { [2] = 0 } })
    vim.api.nvim_buf_set_lines = put
    assert(not ok and count >= 2)]]))
  T.eq({ 2, 4 }, heading_after([[save.as_one_step(b, function()
    vim.api.nvim_buf_set_lines(b, 2, 4, true, {})
    vim.api.nvim_buf_set_lines(b, 1, 1, true, { "z" })
    vim.api.nvim_buf_set_lines(b, 1, 2, true, {})
  end)]]))
  T.eq({ "none", 4 }, heading_after([[save.as_one_step(b, function()
    vim.api.nvim_buf_set_lines(b, 4, 6, true, {})
  end) vim.api.nvim_buf_set_lines(b, 2, 4, true, { "* B", "z" })]]))
end)

test("a link at the start of a heading line goes behind the stars", function()
  for _, each in ipairs({
    { "** TODO [#A] Buy it :t:", "https://one.y", "** TODO [#A] [[https://one.y][txt]]Buy it :t:" },
    { "* Buy", "https://two.y", "* [[https://two.y][txt]]Buy" },
    { "*bold* text", "https://six.y", "[[https://six.y][txt]]*bold* text" },
    { "* TODO", "https://red.y", "* TODO [[https://red.y][txt]]" },
    { "** TODO [#A] :t:", "https://tan.y", "** TODO [#A] [[https://tan.y][txt]] :t:" },
    { "* ", "https://sky.y", "* [[https://sky.y][txt]]" },
    { "* :t:", "https://ash.y", "* [[https://ash.y][txt]] :t:" },
  }) do
    open("* A\n" .. each[1], 2)
    child.keys("0,il")
    H.settle(150)
    child.keys(each[2] .. "<CR>")
    H.settle()
    run("")
    answer("txt")
    changed(2, each[3])
  end
end)

test("a heading is moved below the one that was chosen, or stays", function()
  local function move(text, line, row, code, wanted, message)
    open(text, line)
    child.lua([[
      local pick, row = require("straps-org.pick"), ...
      _G.old_pick = _G.old_pick or pick.open
      pick.open = function(options, on_choice)
        _G.choose = function()
          pick.open = _G.old_pick
          on_choice(vim.iter(options.items):find(function(item) 
            return item.heading and item.path == vim.api.nvim_buf_get_name(_G.b) and item.heading.row == row - 1
          end))
        end
      end]], row)
    child.keys(",r")
    H.settle(150)
    run(code)
    child.lua("_G.choose()")
    H.settle()
    T.eq({ message }, child.notices())
    T.eq(wanted, table.concat(file(), "\n"))
  end
  local gone, twins = "vim.api.nvim_buf_set_lines(b, 2, 4, true, {})", "* A\nx\n* Goal\none\n* Goal\ntwo"
  local stays = [[Org: "Goal" changed meanwhile: the file changed since the address of "Goal" was made]]
  move(twins, 1, 3, gone, "* A\nx\n* Goal\ntwo", stays)
  move(twins, 1, 5, gone, "* A\nx\n* Goal\ntwo", stays)
  move(twins, 1, 5, "", "* Goal\none\n* Goal\ntwo\n** A\nx", 'Org: "A" moved to Goal')
  move("* Goal\none\n** Goal\ntwo\n* A\nx", 5, 1, "vim.api.nvim_buf_set_lines(b, 0, 2, true, {})", "** Goal\ntwo\n* A\nx",
    'Org: "Goal" changed meanwhile: a heading of another level has this name now')
  move("* A\nx\n* Goal\none", 1, 3, "vim.api.nvim_buf_set_lines(b, 3, 4, true, { 'more' })", "* Goal\nmore\n** A\nx", 'Org: "A" moved to Goal')
end)

test("a heading that the plugin cuts does not take the question of its neighbour", function()
  open("* TODO B\n* TODO B\nz", 2)
  child.keys(",g")
  child.lua("vim.api.nvim_win_set_cursor(0, { 1, 0 }) require('straps-org.actions').run('cut')")
  answer("home")
  T.eq({ "* TODO B :home:", "z" }, file())
  open("* TODO B\n* TODO B\nz", 1)
  child.keys(",g")
  child.lua("vim.api.nvim_win_set_cursor(0, { 1, 0 }) require('straps-org.actions').run('cut')")
  answer("home")
  T.eq({ "* TODO B", "z" }, file())
end)

test("the note of a clock and a new table keep their place when the heading line was replaced", function()
  open("* TODO A\n:LOGBOOK:\nCLOCK: [2026-01-05 Mon 10:00]\n:END:", 1)
  child.keys(",wo")
  H.settle()
  run("vim.api.nvim_buf_set_lines(b, 0, 1, true, { '* DONE A', 'CLOSED: [2026-12-28 Mon]' })")
  answer("did it")
  H.settle()
  T.eq(1, select(2, table.concat(file(), "\n"):gsub("did it", "")))
  open("* A\nx", 2)
  child.keys(",bn")
  run("vim.api.nvim_buf_set_lines(b, 0, 1, true, { '* B' })")
  answer("1x1")
  T.eq({ "* B", "x", "|   |" }, vim.list_slice(file(), 1, 3))
end)

test("a new table does not go below a heading that took the place of the text above", function()
  open("a\nb\n* H\nx", 1)
  child.keys(",bn")
  run("vim.api.nvim_buf_set_lines(b, 0, 2, true, {})")
  answer("1x1")
  unchanged("Org: the place of the table is gone, so nothing was written")
end)

test("a new table finds its line again after a reload", function()
  local id = "\n:PROPERTIES:\n:ID: q\n:END:\n"
  for _, how in ipairs({ "edit!", "checktime" }) do
    for _, each in ipairs({
      { 1, "* New\nz\n* A\none\ntwo\n* B", "* New\nz\n* A\n|   |\n|---|\none\ntwo\n* B" },
      { 2, "* New\nz\n* A\none\ntwo\n* B", "* New\nz\n* A\none\n|   |\n|---|\ntwo\n* B" },
      { 3, "* New\nz\n* A\none\n* B\ntwo" },
      { 3, "* New\nz\n* A\none\n* B\ntwo\n* A\none\ntwo", "* New\nz\n* A\none\n* B\ntwo\n* A\none\ntwo\n|   |\n|---|" },
      { 1, "* New" .. id .. "one", "* New" .. id .. "|   |\n|---|\none", "* A" .. id .. "one" },
      { 6, "* A" .. id .. "* B\ntwo", nil, "* A" .. id .. "one\ntwo" },
      { 6, "* New\n* A" .. id .. "one\nother", nil, "* A" .. id .. "one\ntwo" },
      { 1, "* H\nx", nil, "a\n\n* H\nx" },
      { 1, "", nil, "a" },
      { 2, "z\na\nb\n* H", "z\na\nb\n|   |\n|---|\n* H", "a\nb\n* H" },
      { 2, "z\na\nb\nnew\n* H", nil, "a\nb\n* H" },
      { 2, "z\nb\n* H", nil, "a\nb\n* H" },
      { 2, "a\nb\nc\na\nb\nc\n* H", nil, "a\nb\nc\n* H" },
      { 2, "* H\na\nb\nc", nil, "a\nb\nc\n* H" },
    }) do
      open(each[4] or "* A\none\ntwo\n* B", each[1])
      child.keys(",bn")
      child.lua([[
        vim.fn.writefile(vim.split(select(1, ...), "\n"), vim.api.nvim_buf_get_name(_G.b))
        vim.o.autoread = true
        vim.uv.fs_utime(vim.api.nvim_buf_get_name(_G.b), 5, 5)
        vim.cmd("silent " .. select(2, ...))]], each[2], how)
      child.notices()
      answer("1x1")
      T.eq({ each[1], each[3] or each[2] }, { each[1], table.concat(file(), "\n") })
      T.eq(each[3] and 0 or 1, #child.notices())
    end
  end
end)

test("a block that changes during the question is not opened", function()
  open("* A\n#+name: n\n#+begin_src c\nold\n#+end_src", 4)
  child.keys(",'")
  child.keys("ccTYPED<Esc><C-w>p")
  child.lua([[
    vim.api.nvim_buf_set_lines(0, 3, 4, true, { "pulled" })
    _G.old_confirm = _G.old_confirm or vim.fn.confirm
    vim.fn.confirm = function()
      vim.api.nvim_buf_set_text(_G.b, 3, 0, 3, 6, { "again" })
      return 1
    end]])
  child.notices()
  child.keys(",'")
  child.lua("vim.fn.confirm = _G.old_confirm")
  T.eq({ { "Org: the block changed in the Org file during the question, so it was not opened" }, true },
    { child.notices(), child.lua("return vim.api.nvim_get_current_buf() == _G.b") })
  child.lua("vim.cmd('silent! only | %bwipeout!')")
end)

test("the note for the log goes to the heading that was finished", function()
  open("#+TODO: TODO | DONE(d@)\n* TODO Plan\ntext\n** Plan", 2)
  child.keys(",t")
  H.settle()
  run("vim.api.nvim_buf_set_lines(b, 1, 4, true, {})")
  answer("why")
  H.settle()
  unchanged(lost("Plan"))
end)

test("a menu that is left keeps no marks, and opens fast in a long file", function()
  open("* A\n- [ ] x", 2)
  for _, keys in ipairs({ ",", ",E" }) do
    child.keys(keys)
    child.keys("<Esc>")
    T.eq({ keys, 0 }, { keys, marks_left() })
  end
  child.keys(",s")
  answer(nil)
  T.eq(0, marks_left())
  local least = child.lua([[
    local lines = { "* A" }
    for index = 2, 20000 do lines[index] = "- text of an item " .. index end
    vim.api.nvim_buf_set_lines(0, 0, -1, true, lines)
    vim.api.nvim_win_set_cursor(0, { 9001, 0 })
    require("straps-org.draw").parsed(0)
    local least = math.huge
    for _ = 1, 5 do
      local from = vim.uv.hrtime()
      local held = require("straps-org.actions").hold_here()
      least = math.min(least, (vim.uv.hrtime() - from) / 1e6)
      held(nil)
    end
    return least]])
  T.eq(true, least < 10)
end)

test("the message about lost marks waits, and a refusal of the agenda comes at once", function()
  begin()
  agenda("B")
  child.keys("m")
  T.eq({ "show", 1 }, child.kind("1 mark is gone", function() change("delete") end))
  T.eq({ "answer", 1 }, child.kind("this view has no days", function() child.keys("f") end))
end)

test("one message tells about a limit that was set at several headings", function()
  begin()
  agenda("B")
  child.keys("*")
  child.keys(",p")
  H.settle()
  child.lua([[
    local sessions = require("straps-org.sessions")
    _G.category = sessions.tool_category
    sessions.tool_category = function() return "read" end]])
  T.eq(true, child.lua("return _G.asked_with.completion"):find("customlist", 1, true) ~= nil)
  answer("BUDGET nonsense")
  H.settle()
  local count = select(2, table.concat(file(), "\n"):gsub(":BUDGET: nonsense", ""))
  T.eq({ true, { ("Org: BUDGET written at %d headings, and %d of them have a problem with their limits"):format(count, count) } }, { count > 1, child.notices() })
  child.keys(",p")
  H.settle()
  answer("BUDGET")
  H.settle()
  T.eq({ ("Org: BUDGET removed at %d headings"):format(count) }, child.notices())
  child.keys(",p")
  H.settle()
  answer("BUDGET")
  H.settle()
  T.eq({}, child.notices())
  child.lua("require('straps-org.sessions').tool_category = _G.category")
  child.keys(",p")
  H.settle()
  answer("BUDGET 5")
  H.settle()
  T.eq({ "Org: BUDGET was written and not checked, because Straps is missing or not set up" }, child.notices())
end)

test("marked headings with the same title and no ID get a property without a message", function()
  open("* TODO Same\n* TODO Same", 1)
  child.keys(":Org tasks<CR>")
  H.settle()
  child.keys("*")
  child.keys(",p")
  H.settle()
  answer("Cost 5")
  H.settle()
  T.eq({ 2, {} }, { select(2, table.concat(file(), "\n"):gsub(":Cost: 5", "")), child.notices() })
  child.keys(",p")
  H.settle()
  answer("BUDGET 5")
  H.settle()
  T.eq({ "Org: BUDGET was written and not checked, because Straps is missing or not set up" }, child.notices())
end)

test("a limit that could not be written is not counted", function()
  child.lua("local sessions = require('straps-org.sessions') _G.category = sessions.tool_category sessions.tool_category = function() return 'read' end")
  local function told(text, key, value)
    open(text, 1)
    child.keys(":Org tasks<CR>")
    H.settle()
    child.notices()
    child.lua("vim.fn.search(' One')")
    child.keys(key)
    child.keys(",p")
    H.settle()
    answer(value)
    H.settle()
    return child.notices()
  end
  local ok, problem = xpcall(function()
    T.eq({ "Org: Budget now: 5 tokens" }, told("* TODO One", "m", "BUDGET 5"))
    local two = "* TODO One\n:PROPERTIES:\n:TOOLS+: read\n:END:\n* TODO Two\n:PROPERTIES:\n:TOOLS+: read\n:END:"
    local found = told(two, "*", "TOOLS+ read")
    T.eq({ 2, nil }, { #found, table.concat(found):find("written at", 1, true) })
  end, debug.traceback)
  child.lua("require('straps-org.sessions').tool_category = _G.category")
  if not ok then error(problem, 0) end
end)
