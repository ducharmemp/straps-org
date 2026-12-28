local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local make = dofile(here .. "/org.lua").start
local reader = dofile(here .. "/tutorial_reader.lua")
local OWN = "* TODO Task of the user\nSCHEDULED: <2026-01-02 Fri>\n* Garden"
local TEMPLATE = "{ capture = { t = { about = 'own', template = '* TODO own %?' } } }"
local sizes = { { 80, 24 }, { 120, 45 } }
local small = make(T, 80, 24)
local H, child, R = small, small.child, reader.start(small.child)

local function open_tutorial(answer)
  child.lua([[
    local answer = ...
    vim.fn.confirm = function(text, choices, default)
      table.insert(_G.confirmed, { text, choices, default })
      return answer == "default" and default or answer
    end
    _G.confirmed = {}
  ]], answer or 0)
  R.press(":Org tutorial<CR>")
end
local function begin(options, before)
  child.lua("vim.fn.delete(vim.fs.joinpath(vim.fn.stdpath('state'), 'straps-org', 'tutorial'), 'rf')")
  H.begin({ ["notes.org"] = OWN }, options or TEMPLATE)
  if before then child.lua(before) end
  open_tutorial()
  T.eq({}, child.lua("return _G.confirmed"))
  R.heading, R.waits = "opening", {}
  child.notices()
end
local function test(name, body) H.test(name, body) end
local function edit(name) R.press(":silent edit " .. H.path(name) .. "<CR>") end
local function user_file_is_unchanged() T.eq(OWN, H.get("notes.org")) end
local function has_line(text) return vim.tbl_contains(child.lines(), text) end

local CHECKS = {
  ["Change a state"] = function()
    for _, key in ipairs({ "t", "][", "zt" }) do assert(R.section(R.heading):find("~" .. key .. "~", 1, true), key) end
    R.shows("to do")
    R.step(1)
    R.has("* DONE Change a state\nCLOSED: [")
    R.shows("━━━ done")
    R.shows("finished today")
    R.named("t", "t")
    R.has("* TODO Change a state")
  end,
  ["Set a date"] = function()
    R.step(1) R.step(2)
    R.has("DEADLINE: <" .. os.date("%Y-%m-%d", os.time() + 3 * 86400))
    R.shows("due in 3 days")
    R.named(",d")
    R.press("tomorrow") R.press("<CR>")
    R.has("DEADLINE: <" .. os.date("%Y-%m-%d", os.time() + 86400))
  end,
  ["Look at the agenda"] = function()
    local quit = R.section(R.heading):match("~([^~]+)~ closes the agenda again")
    R.step(1)
    R.wait("the agenda", function() return H.name() == "agenda" and H.has("Look at the agenda") end)
    R.shows("Look at the agenda")
    T.eq(false, H.has("Task of the user"))
    R.press(quit)
    R.wait("the tutorial", function() return H.name() == "tutorial.org" end)
  end,
  ["Write a note from anywhere"] = function()
    child.notices()
    local drop = R.section(R.heading):match("~([^~]+)~ in the\nsmall window closes it without keeping the note")
    for number = 1, 4 do R.step(number) end
    R.has("** Notes from anywhere\n\n*** TODO Water the plants")
    T.eq({ "Org: kept in tutorial › Notes from anywhere" }, child.notices())
    R.press(",c") R.press("t") R.press("dropped") R.press("<Esc>")
    assert(drop, "the text does not name the key that drops a note")
    R.press(drop)
    T.eq({ "Org: nothing was kept" }, child.notices())
    T.eq("tutorial.org", H.name())
  end,
  ["Move a heading"] = function()
    R.step(1)
    T.eq("** TODO Buy seeds", R.here())
    R.step(2) R.step(3)
    R.has("** Kitchen\n** Garden\n\n*** TODO Buy seeds")
    T.eq("** Kitchen", R.here())
    R.step(4)
  end,
  ["Calculate a table"] = function()
    R.press("j") R.press("}") R.press("j")
    R.step(1) R.step(2)
    R.has("| paper |     4 |     3 |  12 |\n| ink   |    12 |     2 |  24 |\n#+TBLFM: $4=$2*$3")
    R.press("k") R.press("0") R.press("f4")
    R.named("cc")
    R.press("15") R.press("<CR>")
    R.named(",u")
    R.wait("the sum 45", function() return R.section(R.heading):find("| paper | +15 | +3 | +45 |") ~= nil end)
    R.step(3)
  end,
  ["See properties in columns"] = function()
    R.step(1) R.shows("Σ 1:30")
    R.step(2)
    T.eq({ "n", "p" }, R.keys(3))
    R.press("n") R.shows("Σ 2:30")
    R.press("n") R.shows("Σ 3:30")
    R.press("p") R.shows("Σ 2:30")
    R.step(4)
    R.has(":Effort: 2:00")
  end,
  ["Run a source block"] = function()
    if vim.fn.executable("bash") == 0 then return end
    for _ = 1, 2 do R.press("}") end
    R.step(1) R.step(2)
    R.shows("There are $((24 * 60)) minutes")
    R.answer(R.keys(3)[1])
    R.has("#+RESULTS:\n: There are 1440 minutes in a day")
    R.shows("There are 1440 minutes in a day")
    assert(R.here():find("^echo"), R.here())
    R.step(4)
  end,
}

for _, size in ipairs(sizes) do
  T.test(("the keys of the text lead through parts 1 and 2 at %dx%d"):format(size[1], size[2]), function()
    if size[1] ~= 80 then
      small = make(T, size[1], size[2])
      H, child, R = small, small.child, reader.start(small.child)
    end
    begin()
    R.shows("Press ]] and then zt now.")
    T.eq(1, child.lua("return vim.fn.line('w0')"))
    R.press("]]") R.press("zt")
    T.eq("* Part 1: Org basics", R.here())
    local seen = 0
    while true do
      R.next()
      local title = R.here():match("^%* TODO (.*)")
      if title and title:find("Limit an agent", 1, true) then break end
      if title then
        R.read(title)
        assert(CHECKS[title], "no check for " .. title)()
        if R.section(title):find("^%* DONE") == nil then R.finish() end
        seen = seen + 1
      end
    end
    T.eq(8, seen)
    T.eq({}, R.waits)
    user_file_is_unchanged()
    if size[1] ~= 80 then child.stop() end
  end)
end
H = make(T, 100, 40)
child, R = H.child, reader.start(H.child)

test("the skip keys go to their headings", function()
  begin()
  R.to("Part 3")
  R.press("/^[*] The end<CR>")
  T.eq("* The end", R.here())
  for _, key in ipairs({ "/^[*] The end<CR>", "/^[*] TODO <CR>" }) do assert(child.text():find("~" .. key .. "~", 1, true), key) end
  R.to("Change a state")
  R.press("t")
  R.press("gg")
  R.press("/^[*] TODO <CR>")
  T.eq("* TODO Set a date", R.here())
end)

test("the agenda of the user does not have the tutorial", function()
  begin()
  edit("notes.org")
  R.press(":Org agenda<CR>")
  R.wait("the agenda of the user", function() return H.has("Task of the user") end)
  T.eq(false, H.has("Look at the agenda"))
end)

test("a view that is opened from the agenda of the tutorial has only its headings", function()
  begin()
  R.press(":Org agenda<CR>")
  R.wait("the agenda", function() return H.has("Look at the agenda") end)
  R.press(":Org tasks<CR>")
  R.wait("the tasks", function() return H.has("Buy seeds") end)
  T.eq(false, H.has("Task of the user"))
  R.press("q")
  edit("notes.org")
  R.press(":Org tasks<CR>")
  R.wait("the tasks of the user", function() return H.has("Task of the user") end)
  T.eq(false, H.has("Buy seeds"))
end)

local function note_goes_to_the_tutorial(open)
  begin()
  R.press(":w<CR>")
  open()
  R.press("t") R.press("Water the plants") R.press("<Esc>") R.press("<C-c><C-c>")
  R.wait("the note", function()
    local saved = vim.fn.readfile(child.lua("return require('straps-org.tutorial').path()"))
    return table.concat(saved, "\n"):find("TODO Water the plants", 1, true) ~= nil
  end)
  user_file_is_unchanged()
end

local function filetype(name)
  return function() return child.lua("return vim.bo.filetype") == name end
end
local function in_another_window() return child.lua("return vim.api.nvim_buf_get_name(0) ~= require('straps-org.tutorial').file()") end
local function block(key)
  R.to("Run a source block")
  R.press("/^echo<CR>")
  R.press(key, 400)
end
local WINDOWS = {
  ["the agenda"] = function() R.press(":Org agenda<CR>", 400) end,
  ["the keys of the agenda"] = function() R.press(":Org agenda<CR>", 400) R.press("g?") end,
  ["the columns"] = function() R.to("See properties") R.press(",K") R.wait("the columns", filetype("straps-org-columns")) end,
  ["the keys of the columns"] = function() R.to("See properties") R.press(",K", 400) R.press("g?") end,
  ["another note"] = function() R.press(",c") R.press("t") R.press("First") R.press("<Esc>") end,
  ["the question before a block runs"] = function() block(",vv") R.wait("the question", R.question) R.question_is_ready() end,
}
for name, open in vim.spairs(WINDOWS) do
  test("a note from " .. name .. " of the tutorial stays in it", function()
    note_goes_to_the_tutorial(function()
      open()
      assert(in_another_window(), "no other window opened")
      R.press(":Org capture<CR>")
    end)
  end)
end

local ELSEWHERE = {
  ["the edit window of a block"] = function() block(",'") end,
  ["the output of a block"] = function()
    block("j")
    R.press("k")
    child.lua("require('straps-org.actions').run('run_text')")
    R.press("<C-w>j")
  end,
}
for name, open in vim.spairs(ELSEWHERE) do
  test("a note from " .. name .. " uses the template of the user", function()
    begin()
    open()
    assert(in_another_window(), "no other window opened")
    R.press(":Org capture<CR>") R.press("t")
    assert(child.text():find("TODO own", 1, true), child.text())
  end)
end

test("the edit window of a block opens the agenda and a note after its file is gone", function()
  begin()
  edit("notes.org")
  child.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '#+begin_src lua', 'x', '#+end_src' }) _G.user_buf = vim.api.nvim_get_current_buf()")
  R.press("gg") R.press("j") R.press(",'", 400)
  child.lua("vim.cmd('bwipeout! ' .. _G.user_buf)")
  local win = child.lua("return vim.api.nvim_get_current_win()")
  R.press(":Org agenda<CR>", 400)
  T.eq("agenda", H.name())
  child.lua("vim.api.nvim_set_current_win(...)", win)
  R.press(":Org capture t<CR>")
  assert(child.text():find("TODO own", 1, true), child.text())
end)

test("elsewhere a note uses the template of the user", function()
  begin()
  edit("notes.org")
  R.press(",c") R.press("t")
  assert(child.text():find("TODO own", 1, true), child.text())
end)

test("a note from the user's agenda is the user's, also after the agenda of the tutorial", function()
  begin()
  R.press(":Org agenda<CR>", 400) R.press("q")
  edit("notes.org")
  R.press(":Org agenda<CR>", 400) R.press("c") R.press("t")
  assert(child.text():find("TODO own", 1, true), child.text())
end)

test("a template of the user is not in the tutorial, and the message says so", function()
  begin("{ capture = { n = { about = 'own', template = '* own %?' } } }")
  R.press(":Org capture n<CR>")
  T.eq({ "Org: there is no template n in the tutorial. It has only the template t" }, child.notices())
  edit("notes.org")
  R.press(":Org capture m<CR>")
  T.eq({ "Org: there is no template m" }, child.notices())
end)

test("the first copy is saved, and the cursor is in its first line", function()
  begin()
  T.eq(child.lines(), vim.fn.readfile(child.lua("return require('straps-org.tutorial').path()")))
  T.eq(false, child.lua("return vim.bo.modified"))
  T.eq({ 1, 0 }, child.cursor())
end)

test("Start again opens the folds and goes to the first line", function()
  begin()
  R.to("The end")
  R.press("zM")
  open_tutorial(2)
  T.eq({ 1, 0 }, child.cursor())
  T.eq({}, child.lua([[
    return vim.tbl_filter(function(line) return vim.fn.foldclosed(line) ~= -1 end, vim.fn.range(1, vim.fn.line("$")))
  ]]))
end)

test("a copy that cannot be written is not replaced", function()
  for _, name in ipairs({ "", ":h" }) do
    begin()
    child.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'own words' })")
    local place = child.lua("return vim.fn.fnamemodify(require('straps-org.tutorial').path(), ...)", name == "" and ":p" or name)
    if name == ":h" then child.lua("vim.fn.delete(require('straps-org.tutorial').path())") end
    child.lua("vim.fn.setfperm(...)", place, name == "" and "r--r--r--" or "r-xr-xr-x")
    open_tutorial(2)
    local told = child.notices()
    child.lua("vim.fn.setfperm(...)", place, name == "" and "rw-r--r--" or "rwxr-xr-x")
    T.eq(1, #told)
    assert(told[1]:find("tutorial.org cannot be written, so nothing was replaced", 1, true), told[1])
    T.eq(true, has_line("own words"))
    child.lua("vim.cmd('enew! | silent! %bwipeout!')")
  end
end)

test("a new copy in a folder that cannot be made gives a message", function()
  begin()
  R.press(":w<CR>") R.press(":bwipeout<CR>")
  edit("notes.org")
  child.lua([[
    local folder = vim.fs.dirname(vim.fs.dirname(require("straps-org.tutorial").path()))
    vim.fn.delete(folder .. "/tutorial", "rf")
    vim.fn.setfperm(folder, "r-xr-xr-x")
    _G.locked = folder
  ]])
  open_tutorial()
  child.lua("vim.fn.setfperm(_G.locked, 'rwxr-xr-x')")
  local told = child.notices()
  T.eq(1, #told)
  assert(told[1]:find("tutorial.org cannot be written, so nothing was replaced", 1, true), told[1])
  T.eq("notes.org", H.name())
end)

test("Start again replaces a copy that another program changed", function()
  begin()
  child.lua([[
    local path = require("straps-org.tutorial").path()
    vim.fn.writefile({ "from elsewhere" }, path)
    vim.uv.fs_utime(path, os.time() + 5, os.time() + 5)
  ]])
  open_tutorial(2)
  T.eq(child.lines(), vim.fn.readfile(child.lua("return require('straps-org.tutorial').path()")))
  T.eq(true, has_line("* The end"))
end)

local function offered(key, typed)
  R.press(key)
  R.press(typed)
  local screen = table.concat(child.screen(), "\n")
  R.press("<Esc>")
  return { user = screen:find("Garden  notes", 1, true) ~= nil, tutorial = screen:find("Garden  tutorial", 1, true) ~= nil }
end

test("a move from the tutorial offers only its headings", function()
  begin()
  R.to("Buy seeds")
  T.eq({ user = false, tutorial = true }, offered(",r", "Garden"))
  R.press(",c") R.press("t") R.press("Note") R.press("<Esc>")
  T.eq({ user = false, tutorial = true }, offered("<C-c><C-r>", "Garden"))
end)

test("a move from another file does not offer the tutorial", function()
  begin()
  R.follow("Move a heading")
  R.step(1) R.step(2) R.step(3)
  R.has("*** TODO Buy seeds")
  T.eq({}, child.lua("return require('straps-org.refile').recent"))
  edit("notes.org")
  R.to("Task of the user")
  T.eq({ user = true, tutorial = false }, offered(",r", "Garden"))
  R.press(",c") R.press("t") R.press("Note") R.press("<Esc>")
  T.eq({ user = true, tutorial = false }, offered("<C-c><C-r>", "Garden"))
end)

test("marked headings in the agenda of the tutorial stay in it", function()
  begin()
  R.press(":Org tasks<CR>")
  R.wait("the tasks", function() return H.has("Buy seeds") end)
  for _, title in ipairs({ "Buy seeds", "Paint the wall" }) do
    child.lua("vim.fn.cursor(1, 1) assert(vim.fn.search(...) > 0)", title)
    R.press("m")
  end
  R.press(",r") R.press("Garden")
  local screen = table.concat(child.screen(), "\n")
  assert(screen:find("Move 2 headings to", 1, true), screen)
  assert(screen:find("Garden  tutorial", 1, true), screen)
  T.eq(nil, screen:find("Garden  notes", 1, true))
  R.press("<CR>", 400)
  user_file_is_unchanged()
  T.eq(false, child.text():find("Task of the user", 1, true) ~= nil)
end)

local NAMES = { "deadline", "agenda", "capture", "refile", "columns", "update", "run_block", "property",
  "agent_assign", "agent_allow", "agent_deny", "agent_stop", "agent_open", "agent_plan",
  "agent_continue", "agent_plan_end", "agent_release", "run_output" }
local function need_narrow_plan_exercises()
  for _, title in ipairs({ "Check the work of an agent", "Run a plan" }) do
    for _, line in ipairs(vim.split(R.section(title), "\n")) do
      assert(vim.fn.strdisplaywidth(line) <= 75, ("%s has a line over 75 columns: %s"):format(title, line))
    end
  end
end

local SENTENCES = {
  update = "Then ~%s~ calculates the table again",
  agent_deny = "~%s~ says no", agent_stop = "~%s~ stops an agent", agent_open = "~%s~ shows its\nsession",
}

test("each action in the text has its key at its place", function()
  begin()
  local text = child.text()
  for _, name in ipairs(NAMES) do
    local key = child.lua("return ',' .. require('straps-org.actions').by_name[...].keys[1]", name)
    assert(text:find((SENTENCES[name] or "~%s~"):format(key), 1, true), name)
  end
  T.eq(nil, text:match("{[%l_]+}"))
  need_narrow_plan_exercises()
  T.eq({}, vim.tbl_filter(function(line) return vim.fn.strdisplaywidth(line) > 78 end, child.lines()))
end)

test("the text names the prefix of the user", function()
  begin("{ prefix = '<Space>x' }")
  assert(child.text():find("press ~<Space>xd~", 1, true), child.text())
end)

test("only a prefix with <Leader> adds the form that the request shows", function()
  local note = "the request shows"
  begin()
  T.eq(nil, child.text():find(note, 1, true))
  R.press(":w<CR>") R.press(":bwipeout<CR>")
  begin("{ prefix = '<Leader>o' }", "vim.g.mapleader = ' '")
  local hint = vim.trim(child.lua("return require('straps-org.cinch').view_hint({ kind = 'permission' })[1][1]"))
  assert(child.text():find(note .. " ~" .. hint .. "~, the same key)", 1, true), child.text())
  assert(child.text():find("press ~<Space>omy~\n   (the request", 1, true), child.text())
  need_narrow_plan_exercises()
  T.eq({}, vim.tbl_filter(function(line) return vim.fn.strdisplaywidth(line) > 78 end, child.lines()))
  child.lua("vim.g.mapleader = nil")
end)

test("the default leader is shown as the character of its key", function()
  begin("{ prefix = '<Leader>o' }", "vim.g.mapleader = nil")
  T.eq(nil, child.text():find("Bslash", 1, true))
  R.follow("Set a date")
  T.eq("\\od", R.keys(1)[1])
  R.step(1) R.step(2)
  R.has("DEADLINE: <")
end)

test("another key replaces cc if the user has a mapping there", function()
  begin(TEMPLATE, [=[
    _G.own = vim.api.nvim_create_autocmd("FileType", { pattern = "org", callback = function()
      vim.keymap.set("n", "cc", "j", { buffer = true })
    end })
  ]=])
  child.lua("vim.api.nvim_del_autocmd(_G.own)")
  assert(child.text():find("press ~,be<C-o>D~, type the new one", 1, true), child.text())
  R.to("Calculate a table")
  R.press("/^| paper<CR>") R.press("f4")
  R.press(",be<C-o>D", 400) R.press("15") R.press("<CR>")
  R.wait("15", function() return R.section("Calculate a table"):find("| paper | +15 | +3 |") ~= nil end)
end)

test("a prefix that belongs to the user is replaced by a command", function()
  begin("{}", [=[
    _G.own = vim.api.nvim_create_autocmd("FileType", { pattern = "org", callback = function()
      vim.keymap.set("n", ",", "j", { buffer = true, desc = "own" })
    end })
  ]=])
  child.lua("vim.api.nvim_del_autocmd(_G.own)")
  R.follow("Set a date")
  T.eq(":Org deadline<CR>", R.keys(1)[1])
end)

test("without file types the copy is an Org file with its keys", function()
  begin("{}", "vim.cmd('filetype off')")
  local found = { child.lua("return vim.bo.filetype"), R.section("Set a date"):find("press ~,d~", 1, true) ~= nil }
  child.lua("vim.cmd('filetype plugin on')")
  T.eq({ "org", true }, found)
end)

test("without a key of the plugin the text names a key or command that works", function()
  begin("{}", [=[
    _G.own = vim.api.nvim_create_autocmd("FileType", { pattern = "org", callback = function()
      for _, key in ipairs({ "t", "][", "]]", "[[", ",d" }) do vim.keymap.set("n", key, "j", { buffer = true }) end
    end })
  ]=])
  child.lua("vim.api.nvim_del_autocmd(_G.own)")
  R.follow("Change a state")
  T.eq({ ",t" }, R.keys(1))
  R.step(1)
  R.has("* DONE Change a state")
  local places = { ["/^[*] <CR>"] = "* TODO Set a date", ["?^[*]<CR>"] = "* Part 1: Org basics", ["/^[*]<CR>"] = "* TODO Set a date" }
  for key, wanted in pairs(places) do
    assert(child.text():find("~" .. key .. "~", 1, true), key)
    R.to("Change a state")
    R.press(key)
    T.eq(wanted, R.here())
  end
  R.follow("Set a date")
  T.eq(":Org deadline<CR>", R.keys(1)[1])
  R.step(1) R.step(2)
  R.has("DEADLINE: <")
end)

test("a copy is continued or replaced", function()
  begin()
  R.follow("Change a state")
  R.press("t") R.press(":w<CR>") R.press(":bdelete<CR>")
  open_tutorial("default")
  T.eq(1, #child.lua("return _G.confirmed"))
  T.eq("&Continue it\n&Start again", child.lua("return _G.confirmed[1][2]"))
  R.has("* DONE")
  open_tutorial(0)
  R.has("* DONE")
  open_tutorial(2)
  R.has("* TODO")
  T.eq(false, child.lua("return vim.bo.modified"))
  R.press("u")
  R.has("* DONE")
end)

test("Escape at the question stays where the user is", function()
  begin()
  edit("notes.org")
  open_tutorial(0)
  T.eq("notes.org", H.name())
end)

test("the first copy cannot be undone to an empty file", function()
  begin()
  local text = child.text()
  R.press("u")
  T.eq(text, child.text())
end)

test("a copy that is only in a buffer is not replaced without a question", function()
  begin()
  child.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'own words' })")
  child.lua("vim.fn.delete(require('straps-org.tutorial').path())")
  open_tutorial("default")
  T.eq(1, #child.lua("return _G.confirmed"))
  T.eq(true, has_line("own words"))
  open_tutorial(2)
  T.eq(false, has_line("own words"))
  R.press("u")
  T.eq(true, has_line("own words"))
end)

test("a read-only copy is not replaced", function()
  for _, option in ipairs({ "vim.bo.readonly = true", "vim.bo.modifiable = false" }) do
    begin()
    child.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'own words' }) " .. option)
    open_tutorial(2)
    T.eq({ "Org: the copy of the tutorial is read-only, so nothing was replaced" }, child.notices())
    T.eq(true, has_line("own words"))
    child.lua("vim.cmd('enew | silent! %bwipeout!')")
  end
end)

test("Start again does not touch another file when the copy does not open", function()
  begin()
  R.press(":w<CR>") R.press(":bwipeout<CR>")
  edit("notes.org")
  local text = child.text()
  child.lua([[
    _G.swap = vim.api.nvim_create_autocmd("SwapExists", { callback = function() vim.v.swapchoice = "q" end })
    local path = vim.uv.fs_realpath(require("straps-org.tutorial").path())
    vim.o.swapfile, vim.o.updatecount = true, 1
    vim.o.directory = vim.fn.fnamemodify(path, ":h") .. "//"
    _G.other = vim.fn.jobstart({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "--cmd",
      "set directory=" .. vim.o.directory, path }, { pty = true })
    assert(vim.wait(3000, function() return #vim.fn.glob(vim.fn.fnamemodify(path, ":h") .. "/*.sw?", true, true) > 0 end, 20))
  ]])
  open_tutorial(2)
  T.eq(1, #child.lua("return _G.confirmed"))
  T.eq("notes.org", H.name())
  T.eq(text, child.text())
  user_file_is_unchanged()
  child.lua("vim.fn.jobstop(_G.other) vim.api.nvim_del_autocmd(_G.swap) vim.o.swapfile = false")
end)

test("Start again ends a running clock", function()
  begin()
  R.follow("Change a state")
  child.lua("require('straps-org.actions').run('clock_in')")
  R.has("CLOCK: [")
  open_tutorial(2)
  T.eq(nil, child.text():find("CLOCK: [", 1, true))
  T.eq({}, child.lua("return vim.tbl_map(function(each) return each.path end, require('straps-org.clock').running())"))
end)

test("the command is completed", function()
  begin()
  T.eq({ "tutorial" }, child.lua("return vim.fn.getcompletion('Org tut', 'cmdline')"))
end)

test("the third part can be read without Straps", function()
  begin()
  R.to("Give a heading to an agent")
  R.press(",ma")
  T.eq({ "Org: " .. child.lua("return require('straps-org.sessions').MISSING") }, child.notices())
end)

child.stop()
