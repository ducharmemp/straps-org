local T = ...
local child = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(100, 40)
local folder

local function test(name, body)
  T.test(name, function()
    local ok, err = xpcall(body, debug.traceback)
    child.lua("vim.cmd('silent! only') vim.cmd('silent! %bwipeout!')")
    if not ok then error(err, 0) end
  end)
end

local function day(offset, more)
  local now = os.date("*t")
  local text = os.date("%Y-%m-%d %a", os.time({ year = now.year, month = now.month, day = now.day + offset, hour = 12 }))
  return "<" .. text .. (more and " " .. more or "") .. ">"
end

local function put(name, lines) vim.fn.writefile(lines, folder .. "/" .. name) end
local function get(name) return vim.fn.readfile(folder .. "/" .. name) end

local function start(files, options)
  folder = vim.fn.tempname()
  vim.fn.mkdir(folder .. "/books", "p")
  for name, lines in pairs(files) do put(name, lines) end
  child.lua([[
    local folder, options = ...
    vim.cmd("cd " .. folder)
    require("straps-org").setup(vim.tbl_extend("force", { files = { folder }, notebooks = folder .. "/books", prefix = "," }, options))
    _G.ready = false
    require("straps-org.index").refresh(function() _G.ready = true end)
    vim.wait(3000, function() return _G.ready end, 1)
  ]], folder, options or vim.empty_dict())
end

local function at(text)
  for line, each in ipairs(child.lines()) do
    if each:find(text, 1, true) then
      child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 }) vim.api.nvim_exec_autocmds('CursorMoved', { buffer = 0 })", line)
      return line
    end
  end
  error("no line with " .. text .. " in\n" .. child.text(), 2)
end
local function has(text) return child.text():find(text, 1, true) ~= nil end
local function keys(...) for _, each in ipairs({ ... }) do child.keys(each) end end
local function settle() child.lua("vim.wait(60)") end

local SAMPLE = {
  ["work.org"] = { "* TODO [#A] Release", "DEADLINE: " .. day(-3), "* TODO Call", day(0, "10:00-10:30"), "* TODO Later", "SCHEDULED: " .. day(1),
    "* DONE Old", "* TODO Plain :home:" },
  ["home.org"] = { "* TODO Rent", "DEADLINE: " .. day(4) },
}

test("the agenda shows days, labels and times", function()
  start(SAMPLE)
  keys(":Org agenda 3<CR>")
  settle()
  T.eq(true, has("3 days late") and has("10:00-10:30") and has("due in 4 days") and has("today") and has("now "))
  T.eq(true, has("start") and has("Later") and not has("Plain"))
  local days = 0
  for _, line in ipairs(child.lines()) do if line:find("^ %u%l+day%s") then days = days + 1 end end
  T.eq(3, days)
end)

test("a state changed in the agenda is saved and shown", function()
  start(SAMPLE)
  keys(":Org agenda day<CR>")
  at("Release")
  keys("t")
  settle()
  T.eq("* DONE [#A] Release", get("work.org")[1])
  T.eq(false, has("3 days late"))
end)

test("dates, notes, tags and priorities work from the agenda", function()
  start(SAMPLE)
  keys(":Org tasks<CR>")
  at("Plain")
  keys(",d", "2027-05-05<CR>")
  at("Plain")
  keys(",g new<CR>")
  at("Plain")
  keys("+")
  settle()
  T.eq({}, child.notices())
  local lines = get("work.org")
  T.eq(true, lines[#lines - 1]:find("^%* TODO %[#%a%] Plain%s+:home:new:$") ~= nil)
  T.eq("DEADLINE: <2027-05-05 Wed>", lines[#lines])
end)

test("marked headings change together", function()
  start(SAMPLE)
  keys(":Org tasks<CR>")
  at("Rent")
  keys("m")
  at("Plain")
  keys("m")
  T.eq(true, has("2 marked"))
  keys(",g+both -home<CR>")
  settle()
  T.eq({ true, true }, { get("home.org")[1]:find(":both:$") ~= nil, get("work.org")[8]:find("Plain%s+:both:$") ~= nil })
  keys("t")
  settle()
  T.eq({ true, true }, { get("home.org")[1]:find("^%* DONE Rent") ~= nil, get("work.org")[8]:find("^%* DONE Plain") ~= nil })
  T.eq({}, child.notices())
end)

test("an open file with changes keeps them and is not saved", function()
  start(SAMPLE)
  child.lua("vim.cmd.edit(...) vim.api.nvim_buf_set_lines(0, -1, -1, false, { '* TODO Typed' })", folder .. "/work.org")
  keys(":Org tasks<CR>")
  at("Typed")
  keys("t")
  settle()
  T.eq(8, #get("work.org"))
  T.eq("* DONE Typed", child.lua("return vim.fn.getbufline(vim.fn.bufnr(...), 9)[1]", folder .. "/work.org"))
  T.eq(1, #child.notices())
end)

test("Enter opens the heading here and Tab in another window", function()
  start(SAMPLE)
  keys(":Org tasks<CR>")
  at("Later")
  keys("<Tab>")
  T.eq({ "* TODO Later", 2 }, { child.lua("return vim.fn.getline('.')"), child.lua("return #vim.api.nvim_list_wins()") })
  keys("<C-w>j")
  at("Rent")
  keys("<CR>")
  T.eq({ "* TODO Rent", 2 }, { child.lua("return vim.fn.getline('.')"), child.lua("return #vim.api.nvim_list_wins()") })
end)

test("moving through time and spans", function()
  start(SAMPLE)
  keys(":Org agenda day<CR>")
  local function first() return child.lines()[1] end
  local here = first()
  keys("f")
  T.eq(false, first() == here)
  keys("b")
  T.eq(here, first())
  keys("3f", ".")
  T.eq(here, first())
  keys("vm")
  T.eq(true, first():find(os.date("%B %Y"), 1, true) ~= nil)
  keys("vy")
  T.eq(true, first():find("⟦ " .. os.date("%Y") .. " ⟧", 1, true) ~= nil)
  keys("J", "2027-02-03<CR>", "vd")
  settle()
  T.eq(true, has("Wednesday 3 February 2027"))
end)

test("agenda keys work after a pause between them", function()
  local function shown(pressed, pauses)
    start({ ["a.org"] = { "* TODO one", "SCHEDULED: " .. day(0), "* TODO two", "SCHEDULED: " .. day(1), "* TODO old :ARCHIVE:", "SCHEDULED: " .. day(0),
      "* DONE did", "CLOSED: " .. day(0, "09:00"):gsub("<", "["):gsub(">", "]") } })
    keys(":Org agenda 3<CR>")
    at("two")
    settle()
    local before = { child.text(), child.cursor() }
    child.lua("vim.o.timeoutlen = ...", pauses and 20 or 1000)
    for key in pressed:gmatch(pauses and "." or ".+") do child.type(key, pauses and 80 or 30) end
    local waiting_mode = vim.rpcrequest(child.channel, "nvim_get_mode")
    local is_waiting = waiting_mode.blocking or waiting_mode.mode:find("^r") ~= nil
    if is_waiting then child.type("<Esc>") end
    child.lua("vim.o.timeoutlen = 1000")
    settle()
    local after = { child.text(), child.cursor() }
    local mode = child.lua("return vim.api.nvim_get_mode().mode")
    keys("<Esc>")
    child.lua("vim.cmd('silent! only') vim.cmd('silent! %bwipeout!')")
    return { is_waiting = is_waiting, mode = mode, after = after }, not vim.deep_equal(before, after)
  end
  for _, pressed in ipairs({ "vd", "vw", "vm", "vy", "va", "vl" }) do
    local expected, has_effect = shown(pressed, false)
    T.eq({ pressed, true }, { pressed, has_effect })
    T.eq({ pressed, expected }, { pressed, (shown(pressed, true)) })
  end
end)

test("filters, archives and finished work", function()
  start({ ["a.org"] = { "* TODO one :x:", "* TODO two :y:", "* TODO old :ARCHIVE:", "* DONE did", "CLOSED: " .. day(0, "09:00"):gsub("<", "["):gsub(">", "]") } })
  keys(":Org tasks<CR>")
  keys("/x<CR>")
  T.eq({ true, false }, { has("one"), has("two") })
  keys("/<C-u>+<CR>")
  T.eq({ "Org: there is no name after the sign" }, child.notices())
  keys("/<C-u><CR>")
  T.eq({ true, false }, { has("two"), has("old") })
  keys("va")
  T.eq(true, has("old"))
  keys(":Org agenda day<CR>")
  T.eq({ true, false }, { has("all done for today"), has("did") })
  keys("vl")
  T.eq(true, has("09:00 done"))
end)

test("views with several parts, matches and searches", function()
  start(SAMPLE, { views = { w = { about = "mine", parts = { { type = "tasks", match = "home", title = "Home first" }, { type = "agenda", span = "day" } } } } })
  keys(",a", "w")
  settle()
  T.eq({ true, true }, { has("⟦ Home first ⟧"), has("3 days late") })
  keys(':Org match PRIORITY="A"<CR>')
  T.eq({ true, false }, { has("Release"), has("Call") })
  keys(":Org search rent<CR>")
  T.eq({ true, false }, { has("Rent"), has("Call") })
  keys(":Org match a|<CR>")
  T.eq({ "Org: the expression ends too early" }, child.notices())
end)

test("the preview closes with the next move and help lists the keys", function()
  start(SAMPLE)
  keys(":Org tasks<CR>")
  at("Rent")
  local before = child.lua("return #vim.api.nvim_list_wins()")
  keys("K")
  T.eq(before + 1, child.lua("return #vim.api.nvim_list_wins()"))
  T.eq(true, table.concat(child.screen(), "\n"):find("due in 4 days  ", 1, true) ~= nil)
  keys("j")
  T.eq(before, child.lua("return #vim.api.nvim_list_wins()"))
  keys("g?")
  T.eq(true, has("earlier"))
  keys("q")
  T.eq(before, child.lua("return #vim.api.nvim_list_wins()"))
end)

test("the agenda follows changes in other windows and files", function()
  start(SAMPLE)
  keys(":Org tasks<CR>")
  child.lua("require('straps-org.actions').run_at({ path = ..., address = { path = { 'Rent' } } }, 'priority', 'A')", folder .. "/home.org")
  settle()
  T.eq(true, has("A Rent"))
  put("home.org", { "* TODO Outside" })
  keys("r")
  settle()
  T.eq({ true, false }, { has("Outside"), has("Rent") })
end)

test("the hours are in order and leave out taken ones", function()
  start({ ["a.org"] = { "* TODO call", day(0, "10:00-12:30"), "* TODO late", day(0, "19:00") } }, { agenda = { grid = { 8, 10, 12, 14, 20 } } })
  keys(":Org agenda day<CR>")
  local hours = {}
  for _, line in ipairs(child.lines()) do
    local hour = not line:find("now", 1, true) and line:match("^%s+(%d%d:%d%d)")
    if hour then hours[#hours + 1] = hour end
  end
  T.eq({ "08:00", "10:00", "14:00", "19:00", "20:00" }, hours)
  local minutes, before = os.date("%H:%M"), "00:00"
  for _, line in ipairs(child.lines()) do
    local hour = line:match("^%s+(%d%d:%d%d)")
    T.eq({ minutes, true }, { minutes, not hour or hour >= before })
    before = hour or before
  end
end)

local function heads(name) return vim.tbl_filter(function(line) return line:find("^%*") ~= nil end, get(name)) end

test("several tag changes on marked headings add up", function()
  start({ ["a.org"] = { "* TODO One :a:", "* TODO Two" } })
  keys(":Org tasks<CR>", "*", ",g+x<CR>", ",g+y -a<CR>")
  settle()
  local tags = vim.tbl_map(function(line) return line:match(":%S+:$") end, heads("a.org"))
  T.eq({ ":x:y:", ":x:y:" }, tags)
end)

test("marks follow their headings and never act unseen", function()
  start({ ["a.org"] = { "* TODO One", "* TODO Two", "* TODO Three" } })
  keys(":Org tasks<CR>")
  at("One")
  keys("m")
  at("Three")
  keys("m", ",d", "2027-01-05<CR>")
  settle()
  T.eq(true, has("2 marked"))
  at("Three")
  keys("u")
  T.eq(true, has("1 marked"))
  at("One")
  keys("t")
  settle()
  T.eq(false, has("marked"))
  at("Two")
  keys("t")
  settle()
  T.eq({ "* DONE One", "* DONE Two", "* TODO Three" }, heads("a.org"))
end)

test("a date for marked headings keeps times and repeats", function()
  start({ ["a.org"] = { "* TODO One", "DEADLINE: <2027-01-05 Tue 10:00 +1w -3d>", "* TODO Two", "DEADLINE: <2027-01-05 Tue>" } })
  keys(":Org tasks<CR>", "*", ",d", "2027-01-12<CR>")
  settle()
  T.eq({ "DEADLINE: <2027-01-12 Tue 10:00 +1w -3d>", "DEADLINE: <2027-01-12 Tue>" }, { get("a.org")[2], get("a.org")[4] })
  keys(",d", "<CR>")
  settle()
  T.eq(4, #get("a.org"))
  keys(",d", "none<CR>")
  settle()
  T.eq({ "* TODO One", "* TODO Two" }, get("a.org"))
end)

test("headings with the same title all change", function()
  start({ ["a.org"] = { "* TODO Same", "* TODO Same", "* TODO Same" } })
  keys(":Org tasks<CR>", "gg")
  at("Same")
  keys("2+")
  settle()
  T.eq("* TODO [#A] Same", get("a.org")[1])
  keys("*", "t")
  settle()
  T.eq({ "* DONE [#A] Same", "* DONE Same", "* DONE Same" }, heads("a.org"))
  T.eq({}, child.notices())
end)

test("files with special characters in their names are opened", function()
  start({ ["a b#1%.org"] = { "* TODO One" } })
  keys(":Org tasks<CR>")
  at("One")
  keys("<CR>")
  T.eq({ "* TODO One", "a b#1%.org" }, { child.lines()[1], child.lua("return vim.fs.basename(vim.api.nvim_buf_get_name(0))") })
end)

test("a file changed elsewhere is opened at the heading", function()
  start({ ["a.org"] = { "* TODO One", "* TODO Two" } })
  keys(":Org tasks<CR>")
  at("Two")
  put("a.org", { "* New", "text", "more", "* TODO One", "* TODO Two" })
  keys("<CR>")
  T.eq("* TODO Two", child.lua("return vim.fn.getline('.')"))
end)

test("the agenda works again after bdelete", function()
  start(SAMPLE)
  keys(":Org tasks<CR>", ":bdelete<CR>", ":Org tasks<CR>")
  T.eq({ "straps-org-agenda", "nofile" }, child.lua("return { vim.bo.filetype, vim.bo.buftype }"))
  at("Rent")
  keys("m")
  T.eq(true, has("1 marked"))
end)

test("going to a day leaves an entry that stays in view", function()
  start({ ["a.org"] = { "* TODO x", day(1) } })
  child.lua("require('straps-org.agenda').agenda(3)")
  at("x")
  keys(".")
  T.eq(true, child.lua("return vim.fn.getline('.')"):find("today", 1, true) ~= nil)
end)

test("q gives the window back", function()
  start(SAMPLE, { agenda = { window = "current" } })
  keys(":edit work.org<CR>", ":split<CR>", ":Org tasks<CR>", "q")
  T.eq({ 2, "* TODO [#A] Release" }, { child.lua("return #vim.api.nvim_list_wins()"), child.lines()[1] })
end)

test("a view whose name begins with a key of the menu can be chosen", function()
  start(SAMPLE, { views = { todo = { about = "mine", type = "tasks", title = "My list" } } })
  keys(",atodo")
  T.eq(true, has("My list"))
  child.lua("vim.o.timeoutlen = 20")
  keys(",at")
  child.lua("vim.wait(100)")
  T.eq(false, has("My list"))
end)

test("ranges, own warnings and the settings of a view count", function()
  start({ ["a.org"] = { "* TODO run :x:", "DEADLINE: " .. day(-2) .. "--" .. day(3), "* TODO near", "DEADLINE: " .. day(10, "-1d"), "* TODO far",
    "DEADLINE: " .. day(10) } }, { views = {
      far = { type = "tasks", without = { deadline = "far" } }, match = { type = "agenda", span = "day", match = "x" },
      without = { type = "agenda", span = "day", without = { deadline = "all" } }, outer = { filter = "x", parts = { { type = "tasks" } } } } })
  keys(":Org tasks<CR>")
  T.eq(true, has("due 3 of 6"))
  local function shown(name)
    child.lua("require('straps-org.agenda').view(...)", name)
    return { has(" run"), has(" near"), has(" far") }
  end
  T.eq({ true, false, true }, shown("far"))
  T.eq({ true, false, false }, shown("match"))
  T.eq({ false, false, false }, shown("without"))
  T.eq({ true, false, false }, shown("outer"))
end)

test("the cursor stays on its heading when rows shift", function()
  start({ ["a.org"] = { "* TODO Aaa", "DEADLINE: " .. day(2), "* TODO Bbb", "DEADLINE: " .. day(5), "* TODO Ccc", "DEADLINE: " .. day(9) } })
  keys(":Org tasks<CR>")
  at("Aaa")
  keys("m")
  at("Bbb")
  keys(",d", "none<CR>")
  settle()
  T.eq(true, child.lua("return vim.fn.getline('.')"):find("Bbb", 1, true) ~= nil)
end)

test("an archived heading leaves no mark on its namesake", function()
  start({ ["a.org"] = { "* TODO Same", "one", "* TODO Same", "two", "* TODO Other" } })
  keys(":Org tasks<CR>", "gg")
  at("Same")
  keys("m", ",$")
  settle()
  T.eq(false, has("marked"))
  T.eq({ "* TODO Same", "two", "* TODO Other" }, get("a.org"))
end)

test("a marked heading with an equal title keeps its date when the file changed", function()
  start({ ["a.org"] = { "* TODO Same", "one", "* TODO Same", "two" } })
  keys(":Org tasks<CR>")
  at("Same")
  keys("j", "m", ",d")
  put("a.org", { "* TODO Same", "zero", "* TODO Same", "one", "* TODO Same", "two" })
  child.lua("_G.ready = false require('straps-org.index').refresh(function() _G.ready = true end) vim.wait(3000, function() return _G.ready end, 1)")
  keys("2027-01-05<CR>")
  settle()
  T.eq({ "* TODO Same", "zero", "* TODO Same", "one", "* TODO Same", "DEADLINE: <2027-01-05 Tue>", "two" }, get("a.org"))
  T.eq(true, child.notices()[1]:find("gone, because the file changed", 1, true) ~= nil)
  start({ ["a.org"] = { "* TODO Same", "one", "* TODO Same", "two" } })
  keys(":Org tasks<CR>")
  at("Same")
  keys("j", "m", ",d")
  put("a.org", { "* TODO Same", "one", "* TODO Same", "two", "* TODO Same", "two" })
  child.lua("_G.ready = false require('straps-org.index').refresh(function() _G.ready = true end) vim.wait(3000, function() return _G.ready end, 1)")
  keys("2027-01-05<CR>")
  settle()
  T.eq({ "* TODO Same", "one", "* TODO Same", "two", "* TODO Same", "two" }, get("a.org"))
  T.eq(true, child.notices()[1]:find("gone, because the file changed", 1, true) ~= nil)
end)

test("a new date moves the whole range", function()
  start({ ["a.org"] = { "* TODO One", "SCHEDULED: <2027-01-05 Tue 10:00 +1w>--<2027-01-08 Fri 12:00>" } })
  keys(":Org tasks<CR>", "*", ",S", "2027-02-01<CR>")
  settle()
  T.eq("SCHEDULED: <2027-02-01 Mon 10:00 +1w>--<2027-02-04 Thu 12:00>", get("a.org")[2])
end)

test("a window that shows the file with changes is used as it is", function()
  start({ ["a.org"] = { "* TODO Aaa", "* TODO Bbb" } })
  keys(":edit a.org<CR>", "otyped<Esc>", ":Org tasks<CR>")
  at("Bbb")
  keys("<Tab>")
  T.eq({ "* TODO Bbb", "typed" }, { child.lua("return vim.fn.getline('.')"), child.lines()[2] })
  T.eq({}, child.notices())
end)

test("a refused action reads the file again", function()
  start({ ["a.org"] = { "* TODO Aaa" } })
  keys(":Org tasks<CR>")
  at("Aaa")
  put("a.org", { "* TODO [#A] Aaa" })
  keys("t")
  settle()
  T.eq({ "* TODO [#A] Aaa", 1 }, { get("a.org")[1], #child.notices() })
  at("Aaa")
  keys("t")
  settle()
  T.eq("* DONE [#A] Aaa", get("a.org")[1])
end)

test("a count works on marked headings", function()
  start({ ["a.org"] = { "* TODO [#C] One", "* TODO [#C] Two" } })
  keys(":Org tasks<CR>", "*", "2+")
  settle()
  T.eq({ "* TODO [#A] One", "* TODO [#A] Two" }, get("a.org"))
end)

test("m steps through rows of one heading in several places", function()
  start({ ["a.org"] = { "* TODO [#A] One", "* TODO [#A] Two", "* TODO Three" } }, { views = { v = { parts = {
    { type = "tasks", match = 'PRIORITY="A"', title = "High" }, { type = "tasks", title = "All" } } } } })
  child.lua("require('straps-org.agenda').view('v')")
  local last
  for line, text in ipairs(child.lines()) do if text:find("Two", 1, true) then last = line end end
  child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", last)
  keys("m", "m", "t")
  settle()
  T.eq({ "* TODO [#A] One", "* DONE [#A] Two", "* DONE Three" }, heads("a.org"))
end)

test("the cursor keeps its row when a heading has two times in one day", function()
  start({ ["a.org"] = { "* Meet", day(0, "10:00"), day(0, "14:00") } })
  keys(":Org agenda day<CR>")
  for _, time in ipairs({ "10:00", "14:00" }) do
    local found
    for line, text in ipairs(child.lines()) do if text:find(time .. ".*Meet") then found = line end end
    child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 }) require('straps-org.agenda').refresh()", found)
    T.eq({ time, true }, { time, child.lua("return vim.fn.getline('.')"):find(time, 1, true) ~= nil })
  end
end)

test("a marked child is archived with its marked parent", function()
  start({ ["a.org"] = { "* TODO A", "** TODO A1", "ab", "* TODO B" } })
  keys(":Org tasks<CR>", "*", ",$")
  settle()
  local kept = vim.tbl_filter(function(line) return line:find("^%*") ~= nil end, get("a.org_archive"))
  T.eq({ "* TODO B", "* TODO A", "** TODO A1" }, kept)
end)

test("notes of marked headings are asked in order and by name", function()
  start({ ["a.org"] = { "#+TODO: TODO | DONE(d@)", "* TODO One", "* TODO Two" } })
  child.lua("_G.asked, _G.real = {}, vim.ui.input vim.ui.input = function(o, done) table.insert(_G.asked, o.prompt) done('note ' .. #_G.asked) end")
  keys(":Org tasks<CR>", "*", "t")
  settle()
  child.lua("vim.ui.input = _G.real")
  T.eq({ 'Note for the log of "One" (empty for none): ', 'Note for the log of "Two" (empty for none): ' }, child.lua("return _G.asked"))
  local text = table.concat(get("a.org"), "\n")
  T.eq(true, text:find("One.*note 1.*Two.*note 2") ~= nil)
end)

test("ranges keep their end and one repeater", function()
  for _, each in ipairs({
    { "<2027-02-05 Fri>--<2027-02-30 Fri>", "2027-03-01", "<2027-03-01 Mon>--<2027-03-26 Fri>" },
    { "<2027-01-05 Tue>--<2027-01-07 Thu +1w>", "2027-03-01--2027-03-04", "<2027-03-01 Mon>--<2027-03-04 Thu +1w>" },
    { "<2027-01-05 Tue>--<2027-01-07 Thu +1w>", "++2w", "<2027-01-05 Tue ++2w>--<2027-01-07 Thu>" },
    { "<2027-01-05 Tue>--<2027-01-07 Thu +1w>", "2027-03-01 ++2w", "<2027-03-01 Mon ++2w>--<2027-03-03 Wed>" },
  }) do
    start({ ["a.org"] = { "* TODO a", "DEADLINE: " .. each[1] } })
    keys(":Org tasks<CR>", "*", ",d", each[2] .. "<CR>")
    settle()
    T.eq({ each[2], "DEADLINE: " .. each[3] }, { each[2], get("a.org")[2] })
  end
  child.notices()
end)

test("the first agenda ends on today, and a day heading keeps the cursor", function()
  folder = vim.fn.tempname()
  vim.fn.mkdir(folder .. "/books", "p")
  put("a.org", { "* TODO mon", day(-1), "* TODO mon2", day(-1), "* TODO now", day(0) })
  local function line() return child.lua("return vim.fn.getline('.')") end
  child.lua([[local folder = ...
    require("straps-org").setup({ files = { folder }, notebooks = folder .. "/books", prefix = ",", agenda = { start_day = "-2d" } })
    require("straps-org.agenda").agenda(5)
    vim.wait(300)]], folder)
  T.eq({ true, true }, { has("mon2"), line():find("today", 1, true) ~= nil })
  child.lua("vim.fn.search('" .. day(1):match("%-(%d%d) ") .. " %a')")
  keys("]]")
  local here = line()
  put("b.org", { "* TODO new", day(0), "* TODO new2", day(0) })
  keys("r")
  child.lua("vim.wait(200)")
  T.eq({ true, here }, { has("new2"), line() })
end)

test("after an action on a marked heading the next one is under the cursor", function()
  start({ ["a.org"] = { "* TODO A1", "* TODO B1", "* TODO C1", "* TODO D1" } })
  keys(":Org tasks<CR>")
  at("B1")
  keys("m", "k", "t")
  settle()
  T.eq({ false, true }, { has("B1"), child.lua("return vim.fn.getline('.')"):find("C1", 1, true) ~= nil })
end)

test("a new view starts at the top without folds", function()
  local lines = {}
  for number = 1, 60 do lines[number] = "* TODO task" .. number end
  start({ ["a.org"] = lines })
  child.lua("vim.go.foldmethod, vim.go.shiftwidth = 'indent', 2")
  keys(":Org agenda month<CR>", ":Org tasks<CR>")
  T.eq({ 1, 1, -1 }, child.lua("return { vim.fn.line('.'), vim.fn.line('w0'), vim.fn.foldclosed(5) }"))
  child.lua("vim.go.foldmethod, vim.go.shiftwidth = 'manual', 8")
end)

test("q goes back to an unlisted buffer", function()
  start(SAMPLE, { agenda = { window = "current" } })
  child.lua("vim.api.nvim_win_set_buf(0, vim.api.nvim_create_buf(false, true)) vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'help text' })")
  keys(":Org tasks<CR>", "q")
  T.eq({ "help text" }, child.lines())
end)

test("a typed range keeps the time, repeat and warning", function()
  start({ ["a.org"] = { "* TODO a", "DEADLINE: <2027-01-05 Tue 10:00 +1w -3d>" } })
  keys(":Org tasks<CR>", "*", ",d", "2027-02-01--2027-02-03<CR>")
  settle()
  T.eq("DEADLINE: <2027-02-01 Mon 10:00 +1w -3d>--<2027-02-03 Wed>", get("a.org")[2])
end)

test("a view can set its window, first day and log", function()
  start({ ["a.org"] = { "* past", day(-2), "* DONE did", "CLOSED: " .. day(0, "09:00"):gsub("<", "["):gsub(">", "]") } },
    { views = { v = { type = "agenda", span = 3, start_day = "-2d", log = true, window = "tab" } } })
  child.lua("require('straps-org.agenda').view('v')")
  T.eq({ true, true, 2 }, { has("past"), has("09:00 done"), child.lua("return #vim.api.nvim_list_tabpages()") })
  keys("vl")
  T.eq(false, has("09:00 done"))
  child.lua("vim.cmd('silent! tabonly')")
end)

test("completed names with a hyphen work in the filter", function()
  start({ ["my-proj.org"] = { "* TODO x" }, ["b.org"] = { "* TODO y" } })
  keys(":Org tasks<CR>", "/my<Tab><CR>")
  T.eq({ true, false }, { has(" x"), has(" y") })
  T.eq({ '+"my-proj"' }, child.lua("return require('straps-org.agenda').complete_filter('+my-p')"))
end)

test("a changed buffer does not stop the agenda", function()
  start(SAMPLE, { agenda = { window = "current" } })
  child.lua("vim.o.hidden = false")
  keys(":edit work.org<CR>", "otyped<Esc>", ":Org tasks<CR>")
  T.eq({ true, {} }, { has("Release"), child.notices() })
  child.lua("vim.o.hidden = true")
end)

test("star marks everything and then nothing", function()
  start(SAMPLE)
  keys(":Org tasks<CR>", "*")
  T.eq(true, has("5 marked"))
  keys("*")
  T.eq(false, has("marked"))
end)

test("archiving works, and a heading that is gone is refused", function()
  start(SAMPLE)
  keys(":Org tasks<CR>")
  at("Plain")
  keys(",$")
  settle()
  T.eq({ false, "* TODO Plain :home:" }, { table.concat(get("work.org"), "\n"):find("Plain", 1, true) ~= nil,
    vim.iter(get("work.org_archive")):find(function(line) return line:find("^%*") end) })
  child.notices()
  child.lua("require('straps-org.actions').run_at({ path = ..., address = { path = { 'Gone' } } }, 'next_state')", folder .. "/work.org")
  T.eq(true, child.notices()[1]:find("^Org: the heading changed meanwhile: ") ~= nil)
end)

test("long titles are cut to the window", function()
  start({ ["a.org"] = { "* TODO " .. ("word "):rep(40) } })
  keys(":Org tasks<CR>")
  T.eq({ true, true }, { has("…"), vim.fn.strdisplaywidth(child.lines()[2]) <= 100 })
end)

test("styled words keep their color in the agenda", function()
  start({ ["a.org"] = { "* TODO plain =code=" } })
  keys(":Org tasks<CR>")
  local differs = child.lua([[vim.cmd("redraw")
    local line = vim.fn.getline(2)
    local win = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
    local function attr(word) return vim.fn.screenattr(win.winrow + 1, vim.fn.strdisplaywidth(line:sub(1, line:find(word, 1, true) - 1)) + 1) end
    return attr("plain") ~= attr("code")]])
  T.eq(true, differs)
end)

test("the calendar moves by arrows and shows what is typed", function()
  child.open("* a\nDEADLINE: <2026-12-26 Sat 10:00 +1w>")
  child.lua("vim.bo.modified = false")
  child.at(1, 2)
  keys(",d", "<Right>", "<Down>", "<S-Right>")
  local shown = table.concat(child.screen(), "\n")
  T.eq({ true, true }, { shown:find("February 2027", 1, true) ~= nil, shown:find("Due 2027-02-03 Wed 10:00 +1w", 1, true) ~= nil })
  keys("<CR>")
  T.eq("DEADLINE: <2027-02-03 Wed 10:00 +1w>", child.lines()[2])
  keys(",d", "<Esc>")
  T.eq({ "DEADLINE: <2027-02-03 Wed 10:00 +1w>", 1, "n" },
    { child.lines()[2], child.lua("return #vim.api.nvim_list_wins()"), child.lua("return vim.api.nvim_get_mode().mode") })
end)

test("the calendar gives the cursor back where it was", function()
  child.open("* heading\ntext")
  child.at(1, 5)
  keys(",d", "<Esc>")
  T.eq({ 1, 5 }, child.lua("return vim.api.nvim_win_get_cursor(0)"))
end)

local OLD = "DEADLINE: <2027-01-05 Tue 10:00>"

local function with_old_date()
  child.open("* TODO One\n" .. OLD .. "\nend")
  child.at(1, 7)
end

local function has_answer(typed, wanted)
  settle()
  T.eq({ typed, wanted, 1 }, { typed, child.lines()[2], child.lua("return #vim.api.nvim_list_wins()") })
end

local ANSWERS = {
  ["<CR>"] = OLD,
  ["<Esc>"] = OLD,
  ["5 jan 2028<CR>"] = "DEADLINE: <2028-01-05 Wed>",
  ["8:00<CR>"] = "DEADLINE: <2027-01-05 Tue 08:00>",
  ["+1d<CR>"] = "DEADLINE: " .. day(1),
  ["<C-u>+1d<CR>"] = "DEADLINE: " .. day(1),
  [" <CR>"] = OLD,
  ["f<BS><CR>"] = OLD,
  ["fri<C-w><CR>"] = OLD,
  ["f<BS>8:00<CR>"] = "DEADLINE: <2027-01-05 Tue 08:00>",
  ["f<BS><BS>5<CR>"] = "DEADLINE: <2027-01-05 Tue 10:05>",
  ["<C-r>a<CR>"] = "DEADLINE: <2029-03-03 Sat>",
  ["<C-r><Esc>5 jan 2028<CR>"] = "DEADLINE: <2028-01-05 Wed>",
  ["<C-r><C-o>a<CR>"] = "DEADLINE: <2029-03-03 Sat>",
  ['<C-\\><C-o>"agP<CR>'] = "DEADLINE: <2029-03-03 Sat>",
  ["<Left><CR>"] = "DEADLINE: <2027-01-04 Mon 10:00>",
  ["<Home><Del><Del>19<CR>"] = "DEADLINE: <1927-01-05 Wed 10:00>",
  ["<End><BS>5<CR>"] = "DEADLINE: <2027-01-05 Tue 10:05>",
  ["<BS>5<CR>"] = "DEADLINE: <2027-01-05 Tue 10:05>",
  ["<C-BS>5<CR>"] = "DEADLINE: <2027-01-05 Tue 10:05>",
  ["<C-w>30<CR>"] = "DEADLINE: <2027-01-05 Tue 10:30>",
  ["<C-o>0<Del><Del>19<CR>"] = "DEADLINE: <1927-01-05 Wed 10:00>",
  ["<C-Left><Del><Del>30<CR>"] = "DEADLINE: <2027-01-05 Tue 10:30>",
  ["<C-Right> +1w<CR>"] = "DEADLINE: <2027-01-05 Tue 10:00 +1w>",
  ["<C-End> +1w<CR>"] = "DEADLINE: <2027-01-05 Tue 10:00 +1w>",
  ["<S-End> +1w<CR>"] = "DEADLINE: <2027-01-05 Tue 10:00 +1w>",
  ["<C-Home>tue <CR>"] = OLD,
  ["<S-Home>tue <CR>"] = OLD,
}

local REMOVED = { "<C-u><CR>", "fri<C-u><CR>", "f<BS><C-u><CR>", "<End><C-u><CR>", "<End>" .. ("<C-w>"):rep(12) .. "<CR>",
  "<Right>" .. ("<C-w>"):rep(12) .. "<CR>" }

test("typing replaces the old date, and a key that moves or edits keeps it", function()
  child.lua("vim.fn.setreg('a', '2029-03-03')")
  for typed, wanted in pairs(ANSWERS) do
    with_old_date()
    keys(",d", typed)
    has_answer(typed, wanted)
  end
end)

test("<C-u>, or erasing the written date, removes it", function()
  for _, typed in ipairs(REMOVED) do
    with_old_date()
    keys(",d", typed)
    has_answer(typed, "end")
  end
end)

test("a macro gets the same dates as typed keys", function()
  child.lua("vim.fn.setreg('a', '2029-03-03')")
  local answers = vim.tbl_extend("force", {}, ANSWERS)
  for _, typed in ipairs(REMOVED) do answers[typed] = "end" end
  for typed, wanted in pairs(answers) do
    with_old_date()
    child.lua("vim.fn.setreg('q', vim.keycode(...))", ",d" .. typed)
    keys("@q")
    has_answer(typed, wanted)
  end
end)

test("pasted text replaces the old date, and a click keeps it", function()
  with_old_date()
  keys(",d")
  child.lua("vim.api.nvim_paste('2029-03-03', true, -1)")
  keys("<CR>")
  has_answer("paste", "DEADLINE: <2029-03-03 Sat>")
  with_old_date()
  keys(",d")
  child.lua("local at = vim.api.nvim_win_get_position(0) vim.api.nvim_input_mouse('left', 'press', '', 0, at[1], at[2] + 30)")
  child.settle()
  keys(" +1w<CR>")
  has_answer("click", "DEADLINE: <2027-01-05 Tue 10:00 +1w>")
end)

test("completion replaces the old date, and the calendar follows while its menu is open", function()
  local function open_completion(typed)
    child.open("* TODO One\n" .. OLD .. "\ntomorrow tomorrows")
    child.at(1, 7)
    child.lua("_G.complete = vim.o.complete vim.o.complete = '.,w'")
    keys(",d", typed)
    child.lua("vim.o.complete = _G.complete")
  end
  open_completion("tomo<C-n>")
  local shown = child.lua([[
    local text = {}
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      vim.list_extend(text, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false))
    end
    return { vim.fn.pumvisible(), vim.api.nvim_get_current_line(), table.concat(text, "\n"),
      #vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace("straps-org-calendar"), 0, -1, {}) }
  ]])
  T.eq({ 1, "tomorrow", true, 0 }, { shown[1], shown[2], shown[3]:find("Due " .. day(1):sub(2, -2), 1, true) ~= nil, shown[4] })
  keys("<CR>")
  has_answer("tomo<C-n><CR>", "DEADLINE: " .. day(1))
  open_completion("<C-n><C-e><CR>")
  has_answer("<C-n><C-e><CR>", OLD)
end)

test("a key that the user mapped to a movement keeps the old date", function()
  child.lua("vim.keymap.set('i', '<C-b>', '<Home>')")
  with_old_date()
  keys(",d", "<C-b><Del><Del>19<CR>")
  child.lua("vim.keymap.del('i', '<C-b>')")
  has_answer("<C-b>", "DEADLINE: <1927-01-05 Wed 10:00>")
end)

test("the old date is drawn as chosen while the line is blank, and the calendar follows", function()
  local function drawn()
    local shown = child.lua([[
      local mark = vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })[1]
      return { mark and mark[4].virt_text[1] or "", vim.api.nvim_get_current_line() }
    ]])
    return { shown[1], shown[2], table.concat(child.screen(), "\n"):match("Due:? (.-)%s*\n") }
  end
  local chosen = { { "2027-01-05 Tue 10:00", "StrapsOrgChosen" }, "", "2027-01-05 Tue 10:00" }
  with_old_date()
  keys(",d")
  T.eq(chosen, drawn())
  keys("5 jan 2028")
  T.eq({ "", "5 jan 2028", "2028-01-05 Wed" }, drawn())
  keys(("<BS>"):rep(10))
  T.eq(chosen, drawn())
  keys(" ")
  T.eq({ chosen[1], " ", chosen[3] }, drawn())
  keys("<Esc>")
  settle()
  keys(",d", "<End>")
  T.eq({ "", "2027-01-05 Tue 10:00", "2027-01-05 Tue 10:00" }, drawn())
  keys("<Esc>")
  settle()
  keys(",d", "<C-u>")
  T.eq({ { "fri 10:00, +3d, 5 jan +1w, or arrows", "StrapsOrgDim" }, "", "no date" }, drawn())
  keys("<Esc>")
  settle()
end)

test("the calendar stops listening to keys when it closes", function()
  with_old_date()
  child.lua([[
    _G.on_key, _G.listening = vim.on_key, {}
    vim.on_key = function(listener, id, options)
      local is_calendar = debug.getinfo(2, "S").source:find("calendar.lua", 1, true)
      id = _G.on_key(listener, id, options)
      if is_calendar then _G.listening[id] = listener end
      return id
    end
  ]])
  local function count() return child.lua("return vim.tbl_count(_G.listening)") end
  keys(",d")
  local opened = count()
  keys("<Esc>")
  settle()
  local closed = count()
  child.lua("vim.on_key = _G.on_key")
  T.eq({ 1, 0 }, { opened, closed })
end)

test("the start date is replaced too, also when the user has another vim.ui.input", function()
  child.open("* TODO One\nSCHEDULED: <2027-01-05 Tue>")
  child.at(1, 7)
  child.lua("_G.real, _G.asked = vim.ui.input, 0 vim.ui.input = function(_, done) _G.asked = _G.asked + 1 done(nil) end")
  keys(",S", "5 jan 2028<CR>")
  child.lua("vim.ui.input = _G.real")
  has_answer(",S", "SCHEDULED: <2028-01-05 Wed>")
  T.eq(0, child.lua("return _G.asked"))
end)

test("rows gives the lines of a view without a window", function()
  start(SAMPLE)
  child.lua("require('straps-org.agenda').agenda('week')")
  settle()
  local out = child.lua([=[
    local agenda, before = require("straps-org.agenda"), { #vim.api.nvim_list_wins(), #vim.api.nvim_list_bufs() }
    local win = vim.fn.win_findbuf(vim.fn.bufnr("org://agenda"))[1]
    local width = math.max(30, vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff)
    local function text(rows)
      return table.concat(vim.tbl_map(function(row)
        return (table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row.chunks)):gsub("%s+$", ""))
      end, rows), "\n")
    end
    local view = { parts = { { type = "agenda" }, { type = "tasks" } }, span = "week" }
    local rows = agenda.rows(view, width)
    local shown = table.concat(vim.tbl_map(function(line) return (line:gsub("%s+$", "")) end,
      vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)), "\n")
    local alone = text(agenda.rows({ parts = { { type = "agenda" } }, span = "week" }, width))
    return { shown:find(alone, 1, true) ~= nil, #text(rows) > #alone, vim.deep_equal(before, { #vim.api.nvim_list_wins(), #vim.api.nvim_list_bufs() }),
      vim.tbl_count(view), text(agenda.rows({ parts = { { type = "agents" } } }, 80)) }
  ]=])
  T.eq({ true, true, true, 2, "no agent is at work" }, { out[1], out[2], out[3], out[4], out[5]:match("no agent.*") })
end)

test("the part for agents is drawn by its own module", function()
  start(SAMPLE)
  T.eq({ { "agents", 77, { "belt", "item_row", "keyed", "note_time", "options_of" }, true, true }, { "a", "b" } }, child.lua([=[
    local usual, given = package.loaded["straps-org.lanes"], nil
    package.loaded["straps-org.lanes"] = { part = function(view, part, width, add, kit)
      given = { part.type, width, vim.fn.sort(vim.tbl_keys(kit)), type(view.marks) == "table", type(view.day) == "number" }
      add({ chunks = { { "a" } } })
      add({ chunks = { { "b" } } })
    end }
    local rows = require("straps-org.agenda").rows({ parts = { { type = "agents" } } }, 77)
    package.loaded["straps-org.lanes"] = usual
    return { given, vim.tbl_map(function(row) return row.chunks[1][1] end, rows) }
  ]=]))
end)

test("the agenda shows what ran without you until you remove or open it", function()
  start({ ["work.org"] = { "* TODO Update", ":PROPERTIES:", ":ID: update", ":END:", "* TODO Other" } })
  child.lua([[
    local results = require("straps-org.results")
    _G.removed = 0
    assert(results.add({ at = 1, id = "update", title = "Update", result = "done", tokens = 70, refused = 1, unanswered = 2, texts = {} }))
    assert(results.add({ at = 2, id = "gone", title = "Gone", result = "not started", texts = { "its folder is not there" } }))
    assert(results.add({ at = 3, id = "other", title = "Other", result = "stopped", texts = {}, note = "Five\nlines" }))
  ]])
  keys(":Org agenda day<CR>")
  settle()
  T.eq(true, has("Ran without you") and has("done  70 tokens, 1 refused call, 2 unanswered questions") and has("its folder is not there")
    and has("Its note was not written. Y copies it: Five lines"))
  child.lua("require('straps-org.agenda').commands.agents()")
  settle()
  T.eq({ true, true }, { has("no agent is at work"), has("Ran without you") })
  child.lua("require('straps-org.agenda').commands.tasks('')")
  settle()
  T.eq(false, has("Ran without you"))
  keys(":Org agenda day<CR>")
  settle()
  at("Y copies it")
  keys("Y")
  T.eq("Five\nlines", child.lua("return vim.fn.getreg('\"')"))
  at("its folder is not there")
  keys("<CR>")
  settle()
  T.eq(true, has("Gone"))
  keys(":vsplit<CR>:enew<CR><C-w>p")
  at("its folder is not there")
  keys("<Tab>")
  settle()
  T.eq(true, child.lua("return vim.api.nvim_get_current_line():find('its folder is not there', 1, true) ~= nil"))
  keys("<C-w>p:close<CR>")
  keys("x")
  settle()
  T.eq(false, has("Gone"))
  keys(":vsplit<CR>:enew<CR><C-w>p")
  at("70 tokens")
  child.lua("_G.from = vim.api.nvim_get_current_win()")
  keys("<Tab>")
  settle()
  T.eq({ true, "* TODO Update" }, { child.lua("return vim.api.nvim_get_current_win() ~= from"),
    child.lua("return vim.api.nvim_get_current_line()") })
  child.lua([[
    assert(require("straps-org.results").add({ at = 1, id = "update", title = "Update", result = "done", tokens = 70, texts = {} }))
  ]])
  keys("<C-w>p<C-w>o")
  keys(":Org agenda day<CR>")
  settle()
  at("70 tokens")
  keys("<CR>")
  settle()
  T.eq({ "* TODO Update", 1 }, { child.lua("return vim.api.nvim_get_current_line()"),
    child.lua("return #require('straps-org.results').list()") })
  child.lua("for _, each in ipairs(require('straps-org.results').list()) do require('straps-org.results').remove(each) end")
end)

test("no line is wider than the window at any width", function()
  start(SAMPLE)
  for _, width in ipairs({ 100, 70, 50, 36 }) do
    child.lua("vim.cmd('silent! only | enew | botright vsplit | vertical resize ' .. ...) require('straps-org.agenda').agenda('week')", width)
    settle()
    local widest = child.lua([[local out, win = 0, vim.fn.win_findbuf(vim.fn.bufnr("org://agenda"))[1]
      for _, line in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)) do out = math.max(out, vim.fn.strdisplaywidth(line)) end
      return out - vim.api.nvim_win_get_width(win)]])
    T.eq({ width, true }, { width, widest <= 0 or widest })
  end
end)

test("a done heading names its last agent if there is room", function()
  local function row(title, width)
    child.lua("vim.o.columns = ...", width)
    start({ ["a.org"] = { "* DONE " .. title, ":PROPERTIES:", ":AGENT_LAST: Rent 3nhf", ":END:" } })
    keys(":Org search Rent<CR>")
    return vim.iter(child.lines()):find(function(line) return line:find("Rent", 1, true) and line:find("done", 1, true) end)
  end
  T.eq(true, row("Rent", 100):find("last agent 3nhf", 1, true) ~= nil)
  T.eq(nil, row("Rent " .. ("word "):rep(12), 80):find("last agent", 1, true))
  local function with_steps(width)
    child.lua("vim.o.columns = ...", width)
    start({ ["a.org"] = { "* DONE Rent", ":PROPERTIES:", ":AGENT_LAST: Rent 3nhf", ":END:", "** DONE a", "** DONE b", "** DONE c", "** DONE d" } })
    keys(":Org search Rent<CR>")
    local line = vim.iter(child.lines()):find(function(each) return each:find("Rent", 1, true) and each:find("done", 1, true) end)
    return { select(2, line:gsub("╪", "")), line:find("last agent", 1, true) ~= nil }
  end
  local seen = {}
  for width = 45, 90 do
    local found = with_steps(width)
    if found[2] then T.eq({ width, 5 }, { width, found[1] }) end
    seen[tostring(found[2])] = true
  end
  T.eq({ ["true"] = true, ["false"] = true }, seen)
end)

child.stop()
