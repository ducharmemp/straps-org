local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 30)
local child, test = H.child, H.test

local function run(code, ...) return child.lua("local org = require('straps-org.api') " .. code, ...) end

local FILES = { ["a.org"] = "#+filetags: :all:\n* TODO [#A] One :x:\nDEADLINE: <2026-03-10 Tue>\n:PROPERTIES:\n:Colour: red\n:END:\ntext\n** Child\n* Two", ["b.org"] = "* Box\n:PROPERTIES:\n:ID: box\n:END:" }

test("headings and files can be read", function()
  H.begin(FILES)
  local got = run([[
    local one = org.find({ path = ..., title = "One" })
    return { one.title, one.state, one.done, one.level, one.line, one.priority, one.tags, one.all_tags, one.planning, one.properties, one:property("colour"), one:body(), #one.children,
      one.children[1].parent.title, one.category, #one.file.headings, one.missing == nil, org.find("box").title, #org.files(), org.find("nothing") == nil }
  ]], H.path("a.org"))
  T.eq({ "One", "TODO", false, 1, 2, "A", { "x" }, { "all", "x" }, { deadline = "<2026-03-10 Tue>" }, { COLOUR = "red" }, "red", { "text" }, 1, "One", "a", 3, true, "Box", 2, true }, got)
  T.eq({ { "One" }, true }, run([[local list = org.search("TODO=\"TODO\"+x") local none, problem = org.search("+(")
    return { vim.tbl_map(function(each) return each.title end, list), none == nil and type(problem) == "string" }]]))
end)

test("changes save the file, keep the object current and report problems", function()
  H.begin(FILES)
  local got = run([[
    local one = org.find({ path = ..., title = "One" })
    assert(one:set({ title = "New name", state = "DONE", tags = { "y" }, priority = false, deadline = "2026-04-01", properties = { Colour = "blue" } }))
    local first = { one.title, one.state, one.done, one.tags, one.priority == nil, one.planning.deadline, one:property("COLOUR") }
    assert(one:set_body("first\nsecond"))
    local id = one:ensure_id()
    assert(id == one:ensure_id())
    local new = one:insert("* Added\nbody")
    local bad, problem = one:set({ state = "NOPE" })
    local wrong, reason = one:set({ deadline = "no date at all" })
    return { first, one:body(), new.title, new.level, bad == nil, problem, wrong == nil, reason }
  ]], H.path("a.org"))
  T.eq({ { "New name", "DONE", true, { "y" }, true, "<2026-04-01 Wed>", "blue" }, { "first", "second" }, "Added", 2, true, "the state NOPE is not defined in this file", true,
    "the due date no date at all cannot be read" }, got)
  T.eq(true, H.get("a.org"):find("* DONE New name :y:", 1, true) ~= nil and H.get("a.org"):find("** Added\nbody", 1, true) ~= nil)
  T.eq({ true, true, false }, run([[
    local two = org.find({ path = ..., title = "Two" })
    local moved = two:refile(org.find("box"))
    local child = org.find({ path = ..., title = { "New name", "Child" } })
    return { moved, child:delete(), (child:delete()) }
  ]], H.path("a.org")))
  T.eq({ true, false, false }, { H.get("b.org"):find("** Two", 1, true) ~= nil, H.get("a.org"):find("Two", 1, true) ~= nil, H.get("a.org"):find("Child", 1, true) ~= nil })
end)

test("events tell what changed, for keys and for functions", function()
  H.begin(FILES)
  run([[_G.seen = {} for _, name in ipairs({ "state", "level", "note" }) do
    org.on(name, function(data) table.insert(_G.seen, { data.kind, data.title, data.from or data.note, data.to or "", data.done or false, data.actor.kind, vim.fs.basename(data.path) }) end) end]])
  H.edit("a.org", 9)
  child.keys(",t")
  child.keys(",l")
  T.eq({ { "state", "Two", vim.NIL, "TODO", false, "user", "a.org" }, { "level", "Two", 1, 2, false, "user", "a.org" } },
    vim.tbl_map(function(each) each[3] = each[3] or vim.NIL return each end, child.lua("for _, e in ipairs(_G.seen) do e[3] = e[3] or vim.NIL end return _G.seen")))
  child.lua("_G.seen = {}")
  run("org.find('box'):add_note('why')")
  T.eq({ { "note", "Box", "why", "", false, "user", "b.org" } }, child.lua("return _G.seen"))
  T.eq(false, run("return (pcall(org.on, 'other', print))"))
end)

test("the heading at the cursor, in a file and in the agenda", function()
  H.begin(FILES)
  H.edit("a.org", 8)
  T.eq("Child", run("return org.current().title"))
  run("org.agenda({ parts = { { type = 'tasks' } } })")
  H.settle(100)
  T.eq("One", run("for row = 1, vim.api.nvim_buf_line_count(0) do vim.api.nvim_win_set_cursor(0, { row, 0 }) local here = org.current() if here then return here.title end end"))
  T.eq({ true, true }, run("local text = org.export(..., 'md') local none, problem = org.export('/nothing.org', 'md') return { text:find('One') ~= nil, none == nil and problem ~= nil }", H.path("a.org")))
end)

test("repeats, edits by text, moves and clocks send their events", function()
  H.begin({ ["a.org"] = "* TODO Rep\nSCHEDULED: <2026-03-10 Tue +1w>\n* C\n** D\n* E", ["b.org"] = "* TODO Box\n** In" })
  child.lua("require('straps-org.index').wait()")
  child.lua("for _, name in ipairs({ 'State', 'Level', 'Note' }) do pcall(vim.api.nvim_clear_autocmds, { event = 'User', pattern = 'StrapsOrg' .. name }) end")
  run([[_G.seen = {} for _, name in ipairs({ "state", "level", "clock" }) do org.on(name, function(data)
    table.insert(_G.seen, { data.kind, data.title, tostring(data.from), tostring(data.to), data.repeated or false }) end) end]])
  local function seen() return child.lua("local out = _G.seen _G.seen = {} return out") end
  run("local one = org.find({ path = ..., title = 'Rep' }) assert(one:set({ state = 'DONE' }))", H.path("a.org"))
  T.eq({ { "state", "Rep", "TODO", "DONE", true } }, seen())
  child.lua([[require("straps-org.edit").apply({ actor = { kind = "user" }, origin = "agenda", file = ..., permit = function(_, _, done) done(true) end,
    text = { hunks = { { old = "* TODO Box", new = "* DONE Box" } } } }, function(result) _G.result = result end)]], H.path("b.org"))
  T.eq({ true }, { child.lua("return _G.result.ok or vim.inspect(_G.result)") })
  T.eq({ { "state", "Box", "TODO", "DONE", false } }, seen())
  run("local a, b = ... assert(org.find({ path = a, title = 'C' }):refile(org.find({ path = b, title = { 'Box', 'In' } })))", H.path("a.org"), H.path("b.org"))
  T.eq({ { "level", "C", "1", "3", false }, { "level", "D", "2", "4", false } }, seen())
  run("local a = ... assert(org.find({ path = a, title = 'Rep' }):refile(org.find({ path = a, title = 'E' })))", H.path("a.org"))
  T.eq({ { "level", "Rep", "1", "2", false } }, seen())
  T.eq({ 1, "E" }, run([[local a, b = ... assert(org.find({ path = b, title = "Box" }):clock_in()) assert(org.find({ path = a, title = "E" }):clock_in())
    local running = require("straps-org.clock").running() return { #running, running[1].heading.title }]], H.path("a.org"), H.path("b.org")))
  T.eq(true, #seen() >= 2)
  T.eq({ true, 0 }, run("local e = org.find({ path = ..., title = 'E' }) return { e:clock_in() == nil, (e:clock_out() and 0) }", H.path("a.org")))
end)

test("a repeated task that takes another state sends one event", function()
  H.begin({ ["a.org"] = "#+todo: TODO NEXT | DONE\n* NEXT Rep\nSCHEDULED: <2026-03-10 Tue +1w>\n:PROPERTIES:\n:REPEAT_TO_STATE: TODO\n:END:" })
  child.lua("require('straps-org.index').wait()")
  child.lua("pcall(vim.api.nvim_clear_autocmds, { event = 'User', pattern = 'StrapsOrgState' })")
  run([[_G.seen = {} org.on("state", function(data) table.insert(_G.seen, { tostring(data.from), tostring(data.to), data.repeated or false }) end)]])
  run("assert(org.find({ path = ..., title = 'Rep' }):set({ state = 'DONE' }))", H.path("a.org"))
  T.eq({ { "NEXT", "DONE", true } }, child.lua("return _G.seen"))
end)

test("clocks and repeats send one event each, also for agents", function()
  H.begin({ ["a.org"] = "* TODO A\n* TODO B\n* TODO Rep\nSCHEDULED: <2026-03-10 Tue +1w>" })
  child.lua("for _, name in ipairs({ 'State', 'Clock' }) do pcall(vim.api.nvim_clear_autocmds, { event = 'User', pattern = 'StrapsOrg' .. name }) end")
  run([[_G.seen = {} for _, name in ipairs({ "state", "clock" }) do org.on(name, function(data) table.insert(_G.seen, data.kind .. " " .. data.title) end) end]])
  local function seen() return child.lua("local out = _G.seen _G.seen = {} return out") end
  local path = H.path("a.org")
  local function find(title) return ("local one = assert(org.find({ path = ..., title = '%s' })) "):format(title) end
  run(find("A") .. "assert(one:clock_in())", path)
  run(find("B") .. "assert(one:clock_in())", path)
  T.eq({ "in A", "out A", "in B" }, seen())
  run(find("B") .. "assert(one:set({ state = 'DONE' }))", path)
  T.eq({ "out B", "state B" }, seen())
  child.lua([[
    local path, index, address = ..., require("straps-org.index"), require("straps-org.address")
    local entry = index.fresh(path)
    local heading = entry.outline.headings[3]
    local at = address.of(entry.outline, heading)
    local function set(fields) return vim.tbl_extend("force", { op = "set", at = at, revisions = address.revisions(entry.outline, heading) }, fields) end
    require("straps-org.edit").apply({ actor = { kind = "user" }, origin = "agenda", file = path, permit = function(_, _, done) done(true) end,
      operations = { set({ state = "DONE" }), set({ tags = { "x" } }), set({ priority = "A" }) } }, function(result) _G.result = result end)]], path)
  T.eq({ true }, { child.lua("return _G.result.ok or _G.result.message") })
  T.eq({ "state Rep" }, seen())
  run(find("A") .. "assert(one:clock_in())", path)
  seen()
  child.lua([[
    local path, index, address = ..., require("straps-org.index"), require("straps-org.address")
    local entry = index.fresh(path)
    local heading = entry.outline.headings[1]
    local at = address.of(entry.outline, heading)
    local function set(fields) return vim.tbl_extend("force", { op = "set", at = at, revisions = address.revisions(entry.outline, heading) }, fields) end
    require("straps-org.edit").apply({ actor = { kind = "user" }, origin = "agenda", file = path, permit = function(_, _, done) done(true) end,
      operations = { set({ state = "DONE" }), set({ tags = { "x" } }) } }, function(result) _G.result = result end)]], path)
  T.eq({ "out A", "state A" }, seen())
end)

test("a clock that starts and stops in one request starts first", function()
  H.begin({ ["a.org"] = "* TODO A" })
  child.lua([[
    local path, index, address = ..., require("straps-org.index"), require("straps-org.address")
    _G.clocks = {} vim.api.nvim_create_autocmd("User", { pattern = "StrapsOrgClock", callback = function(event) table.insert(_G.clocks, event.data.kind) end })
    index.wait() local entry = index.fresh(path) local heading = entry.outline.headings[1]
    local function op(fields) return vim.tbl_extend("force", { at = address.of(entry.outline, heading), revisions = address.revisions(entry.outline, heading) }, fields) end
    require("straps-org.edit").apply({ actor = { kind = "user" }, origin = "agenda", file = path, permit = function(_, _, done) done(true) end,
      operations = { op({ op = "clock_in" }), op({ op = "set", state = "DONE" }) } }, function(result) _G.result = result end)]], H.path("a.org"))
  T.eq({ true, { "in", "out" } }, { child.lua("return _G.result.ok or _G.result.message"), child.lua("return _G.clocks") })
end)

test("the note of a stopped clock is told", function()
  H.begin({ ["a.org"] = "* A" })
  child.lua("pcall(vim.api.nvim_clear_autocmds, { event = 'User', pattern = 'StrapsOrgNote' }) _G.notes = {} require('straps-org.api').on('note', function(data) table.insert(_G.notes, data.note) end)")
  run("local one = org.find({ path = ..., title = 'A' }) assert(one:clock_in()) assert(one:clock_out('what was done')) assert(one:clock_in()) assert(one:clock_out(' '))", H.path("a.org"))
  T.eq({ "what was done" }, child.lua("return _G.notes"))
end)

test("an object that left is not used again, and unsaved files are named", function()
  H.begin({ ["a.org"] = "* Task\n* Other", ["b.org"] = "* Box" })
  T.eq({ true, true, true }, run([[local a, b = ... local one = org.find({ path = a, title = "Task" }) local ok = one:refile({ path = b })
    vim.fn.writefile({ "* Task", "* Other" }, a) local gone, why = one:delete()
    return { ok, gone == false and why:find("moved or deleted") ~= nil, vim.fn.readfile(a)[1] == "* Task" }]], H.path("a.org"), H.path("b.org")))
  T.eq({ 2, true, true, true, true }, run([[local file = org.file(...) file:insert("* New") local none, why = org.file(nil) local no, text = org.search(nil)
    local one = file.headings[1] local bad, message = one:set() local worse, other = one:set({ properties = "x" })
    return { #file.headings - 1, none == nil and why ~= nil, no == nil and text ~= nil, bad == nil and message ~= nil, worse == nil and other ~= nil }]], H.path("b.org")))
  H.edit("a.org", 2)
  child.keys("otyped<Esc>")
  T.eq({ true, true }, run([[local one, note = org.find({ path = ..., title = "Other" }):set({ state = "TODO" }) return { one ~= nil, note ~= nil and note:find("unsaved") ~= nil }]], H.path("a.org")))
end)

test("wrong values are answered with a message", function()
  H.begin(FILES)
  child.lua("require('straps-org.index').wait()")
  T.eq({ false, true, true, "a property value is one line without spaces around it", true, true, "[2026-04-01 Wed]" }, run([[
    local box = org.find("box")
    local function refused(value, problem) return value == nil and type(problem) == "string" end
    return { (pcall(function() box.state = "DONE" end)), refused(box:set({ deadline = "<2026-04-01 Wed> junk" })), refused(box:set({ deadline = 5 })),
      (select(2, box:set({ properties = { Size = 1766836800123456 } }))),
      refused(box:refile(nil)), org.find({}) == nil, box:set({ closed = "2026-04-01" }).planning.closed }]]))
end)
