local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local H = dofile(here .. "/org.lua").start(T, 105, 45)
local stub = dofile(here .. "/agents_stub.lua")
local child, test = H.child, H.test
local OPTIONS = "{ todo = { 'TODO DOING REVIEW | DONE' }, motion = false }"
local LIMIT_MS = 10

local function settle()
  child.lua("vim.cmd('redraw') vim.wait(20) vim.cmd('redraw') vim.wait(20)")
end

local function begin(files, live)
  child.lua("vim.o.columns, vim.o.lines, vim.o.background, vim.o.ambiwidth = 105, 45, 'dark', 'single'")
  H.begin(files or stub.files, OPTIONS)
  stub.load(child, live)
end

local function open(name, line)
  H.edit(name or "work.org", line)
  settle()
end

local function one(phase, more, extra)
  begin({ ["work.org"] = vim.iter({ "* DOING Fix it", ":PROPERTIES:", ":ID: x", ":AGENT: Fix it 7k2m", ":END:", extra or {} }):flatten():totable() },
    ("{ x = vim.tbl_extend('force', { session = 101, phase = %q, usage = { requests = 1, input = 1500, output = 500 }, complete = true }, %s) }")
      :format(phase, more or "{}"))
  open()
end

local function row_with(text)
  for index, line in ipairs(child.screen()) do if line:find(text, 1, true) then return line, index end end
end

local function parts(line, wanted)
  for _, each in ipairs(wanted) do T.eq({ each, true }, { each, line ~= nil and line:find(each, 1, true) ~= nil or line }) end
end

local function seen(session, id, text)
  return child.lua("return { require('straps-org.screen').is_seen(...) }", session, id, text)
end

local function age(ms) child.lua("local start = vim.uv.hrtime() while vim.uv.hrtime() - start < ... * 1e6 do vim.wait(5) end", ms) end

local function quick() child.lua("require('straps-org.screen').SEEN_AFTER = 0") end

local function no_problems() T.eq({}, child.lua("return require('straps-org.draw').problems(vim.fn.bufnr('work.org'))")) end

local function permission(text, more)
  return ("{ request = vim.tbl_extend('force', { kind = 'permission', id = 7, title = 'Run a command', text = %q, answerable = true }, %s) }")
    :format(text, more or "{}")
end

local function lanes(more)
  child.lua("require('straps-org.agenda').open(vim.tbl_extend('force', { parts = { { type = 'agents' } }, window = 'only' }, ...))", more or vim.empty_dict())
  settle()
end

local function at(text)
  for line, each in ipairs(child.lines()) do
    if each:find(text, 1, true) then
      child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", line)
      return line
    end
  end
  error("no line with " .. text .. "\n" .. child.text(), 2)
end

test("each phase has its pose, its words and its numbers", function()
  begin()
  open()
  parts(row_with("Parser and edits"), { "⟦ Parser and edits  ═", "⟦•╸•⟧╱▀", "doing  1/3  at work 38m  ≥118k", "∘∘●∘∘ of 200k" })
  parts(row_with("Check the packaged"), { "build ⟧", "⟦>╸<⟧╯", "needs you  12k  7k2m" })
  parts(row_with("Read the log"), { "● Read the log", "⟦•╸•══⟧", "at work 12s  720" })
  parts(row_with("Split the module"), { "⟧═╪═══╪═", "⟦•╹•⟧", "review  2/2  finished  42k" })
  parts(row_with("Write the notes"), { "⟦^╹^⟧", "done  3.2k" })
  parts(row_with("Fetch the pages"), { "pages ⟧", "⟦°╹°⟧!", "doing  failed  ≥900" })
  parts(row_with("Sort the list"), { "⟦-╸-⟧", "stopped  ≥9.4k" })
  parts(row_with("Old work"), { "⟦ Old work  ═", "⟦-╻-⟧ z", "not in this Neovim  41k" })
  T.eq(nil, row_with("Your own heading"):find("•", 1, true))
  T.eq(nil, row_with("Write the notes"):find("finished", 1, true))
  no_problems()
end)

test("only headings with AGENT and ID are asked for", function()
  begin({ ["work.org"] = { "* One", ":PROPERTIES:", ":ID: one", ":END:", "* Two", ":PROPERTIES:", ":AGENT: a", ":END:", "* Three", ":PROPERTIES:",
    ":ID: three", ":AGENT: b", ":END:" } }, "{}")
  open()
  T.eq({ "three" }, child.lua("local out = vim.fn.uniq(vim.fn.sort(_G.asked_for)) return out"))
  T.eq({ true, true, false }, { row_with("Two"):find("not in this Neovim", 1, true) ~= nil, row_with("Three"):find("not in this Neovim", 1, true) ~= nil,
    row_with("One"):find("not in", 1, true) ~= nil })
end)

test("only the drawer of the heading itself makes it an agent's", function()
  begin({ ["work.org"] = { "#+PROPERTY: AGENT forged", "#+PROPERTY: ID run", "* DOING Parent", ":PROPERTIES:", ":ID: run", ":AGENT: Parent 7k2m", ":END:",
    "** DOING Child", "* DOING Other", ":PROPERTIES:", ":AGENT_LAST: old", ":END:" } })
  open()
  T.eq(true, row_with("Parent"):find("at work", 1, true) ~= nil)
  for _, title in ipairs({ "Child", "Other" }) do
    T.eq({ title, false, false }, { title, row_with(title):find("═", 6, true) ~= nil, row_with(title):find("not in", 1, true) ~= nil })
  end
  T.eq({ true, false, false }, child.lua([=[local text = {}
    for _, row in ipairs(require("straps-org.agenda").rows({ parts = { { type = "agents" } } }, 90)) do
      for _, chunk in ipairs(row.chunks) do text[#text + 1] = chunk[1] end
    end
    text = table.concat(text)
    return { text:find("Parent", 1, true) ~= nil, text:find("Child", 1, true) ~= nil, text:find("Other", 1, true) ~= nil }]=]))
end)

test("the pose shows the kind of the running tool", function()
  for kind, pose in pairs({ read = "⟦•╸•⟧▤", net = "⟦•╸•⟧▤", edit = "⟦•╸•⟧╱▀", delete = "⟦•╸•⟧╱▀", exec = "⟦•╺•⟧◜", spawn = "⟦•╹•⟧╯", other = "⟦•╸•══⟧" }) do
    one("running")
    child.lua("_G.work[101] = ... _G.say('x', _G.live.x)", kind)
    settle()
    T.eq({ kind, true }, { kind, row_with("Fix it"):find(pose, 1, true) ~= nil })
  end
  child.lua("require('straps-org.sessions').work = nil _G.say('x', _G.live.x)")
  settle()
  parts(row_with("Fix it"), { "⟦•╸•══⟧" })
end)

test("running children are small buckles in their own colors", function()
  one("running")
  child.lua("_G.kids[101] = 2 _G.say('x', _G.live.x)")
  settle()
  local line, row = row_with("Fix it")
  parts(line, { " (•)(•)═" })
  local first = vim.fn.strchars(line:sub(1, line:find("(•)", 1, true) - 1)) + 1
  T.eq(true, child.lua("local row, col = ... return vim.fn.screenattr(row, col) ~= vim.fn.screenattr(row, col + 3)", row, first))
  child.lua("_G.kids[101] = 9 _G.say('x', _G.live.x)")
  settle()
  parts(row_with("Fix it"), { " (•)(•)(•)(•)+5═" })
end)

test("the belt gauge shows the spent part of the budget", function()
  for spent, expected in pairs({ [0] = "●∘∘∘∘ of 1.0k", [399] = "∘●∘∘∘", [600] = "∘∘∘●∘", [800] = "∘∘∘∘●", [1000] = "∘∘∘∘●", [4000] = "∘∘∘∘●" }) do
    one("running")
    child.lua([[local limits = require("straps-org.limits")
      limits.set(101, { budget = 1000 }) limits.spend(101, ...) _G.say("x", _G.live.x)]], spent)
    settle()
    T.eq({ spent, true }, { spent, row_with("Fix it"):find(expected, 1, true) ~= nil })
    local group = spent >= 1000 and "StrapsOrgLate" or spent >= 800 and "StrapsOrgSoon" or "StrapsOrgCinch1"
    T.eq({ spent, group }, { spent, child.lua([[return require("straps-org.cinch").gauge({ budget = 1000, spent = ... })[2][2] ]], spent) })
  end
end)

test("a request is shown as a tug of war and reported as whole", function()
  one("waiting", permission("make test\n  echo ü"), { "Body text" })
  local _, at = row_with("⟦ Fix it")
  local screen = child.screen()
  parts(screen[at + 1], { "◆ Run a command" })
  parts(screen[at + 2], { "│ make test" })
  parts(screen[at + 3], { "│   echo ü" })
  parts(screen[at + 4], { "⟦ you ⟧━", "◆═", "═⟦ 7k2m ⟧  ,my allow  ,mn deny" })
  parts(screen[at + 5], { "Body text" })
  child.lua("require('straps-org.screen').SEEN_AFTER = 500")
  child.lua("_G.live.x.request.id = 70 _G.say('x', _G.live.x)")
  settle()
  local text = "make test\n  echo ü"
  T.eq({ false, false }, seen(101, 70, text))
  age(520)
  T.eq({ true, true }, seen(101, 70, text))
  T.eq({ { false, false }, { false, false }, { false, false } }, { seen(101, 71, text), seen(102, 70, text), seen(101, 70, text .. " ") })
  T.eq({ true, true }, child.lua("return { _G.is_seen(101, 70, ...) }", text))
end)

test("a request that is not shown in full is not whole", function()
  local long = table.concat(vim.fn["repeat"]({ "line" }, 9), "\n")
  for name, each in pairs({
    long = { long }, wide = { ("x"):rep(900) }, tab = { "a\tb" }, hidden = { "rm a\226\128\174b" }, control = { "a\27[2Jb" },
    edit = { "Edit\npath: a.lua\n@@ -1 +1 @@\n-a\n+b" }, file = { "diff", "{ answerable = false }" }, title = { "ok 1", "{ title = ('t'):rep(200) }" }, strange = { "ok 2", "{ title = 'a\\226\\128\\139b' }" },
  }) do
    one("waiting", permission(each[1], each[2]))
    quick()
    T.eq({ name, { false, true } }, { name, seen(101, 7, each[1]) })
    T.eq({ name, true, true, false }, { name, H.shown("⟧  ,my review"), H.shown("deny"), H.shown("allow") })
  end
  one("waiting", permission("a\226\128\174b"))
  T.eq(true, H.shown("a<202e>b"))
  one("waiting", permission("secret diff", "{ answerable = false }"))
  T.eq(false, H.shown("secret"))
  one("waiting", permission(long))
  T.eq(true, H.shown("… the text goes on"))
end)

test("the request of a child belongs to the child", function()
  one("waiting", permission("make test", "{ session = 555 }"))
  quick()
  T.eq({ { true, true }, { false, false } }, { seen(555, 7, "make test"), seen(101, 7, "make test") })
end)

test("a question is answered in the session", function()
  one("waiting", "{ request = { kind = 'question', title = 'The agent waits for an answer', text = '', answerable = false } }")
  T.eq({ true, true }, { H.shown("◆ The agent waits for an answer"), H.shown("answer in the session") })
end)

test("only a request whose rows all stand on the screen is seen", function()
  local filler = vim.fn["repeat"]({ "text" }, 60)
  local files = { ["work.org"] = vim.iter({ "* Top", filler, "* DOING Fix it", ":PROPERTIES:", ":ID: x", ":AGENT: Fix it 7k2m", ":END:", filler }):flatten()
    :totable() }
  begin(files, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo") .. ") }")
  open()
  quick()
  local function at_top(topline)
    child.lua("vim.fn.winrestview({ topline = ..., lnum = ..., col = 0 }) vim.api.nvim_exec_autocmds('WinScrolled', {}) vim.cmd('redraw')", topline)
    settle()
    return seen(101, 7, "one\ntwo")
  end
  T.eq({ { false, false }, { true, true }, { true, true }, { false, true }, { false, true }, { false, false } },
    { at_top(1), at_top(30), at_top(23), at_top(22), at_top(20), at_top(67) })
  open("work.org", 62)
  child.keys("ztzc")
  settle()
  T.eq({ { false, false }, true }, { seen(101, 7, "one\ntwo"), H.shown("needs you") })
  child.keys("zo")
  settle()
  T.eq({ true, true }, seen(101, 7, "one\ntwo"))
end)

test("a window or a menu over any row of a request makes it unseen", function()
  local text = ("word "):rep(16)
  one("waiting", permission(text), { "a", "b", "c", "d" })
  quick()
  local _, at_row = row_with("⟦ Fix it")
  local function under(row, column, border)
    child.lua([=[local row, col, border = ...
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "####" })
      _G.over = vim.api.nvim_open_win(buf, false,
        { relative = "editor", row = row, col = col, width = 4, height = 1, border = border, style = "minimal" })]=], row, column, border)
    local at_once = seen(101, 7, text)
    settle()
    local later = seen(101, 7, text)
    child.lua("vim.api.nvim_win_close(_G.over, true)")
    settle()
    return { at_once[1], later[1], seen(101, 7, text)[1] }
  end
  local covered, free = { false, false, true }, { true, true, true }
  T.eq({ covered, covered, covered, covered }, { under(at_row, 9, "none"), under(at_row + 1, 9, "none"), under(at_row + 2, 20, "none"),
    under(at_row + 2, 60, "single") })
  T.eq({ free, free, free }, { under(at_row, 60, "none"), under(at_row + 3, 60, "none"), under(30, 60, "single") })
  child.keys("GA<F9>")
  child.lua("vim.keymap.set('i', '<F9>', function() vim.fn.complete(1, { 'one', 'two' }) end)")
  child.keys("<F9>")
  settle()
  T.eq({ 1, false }, { child.lua("return vim.fn.pumvisible()"), seen(101, 7, text)[1] })
  child.keys("<Esc>")
end)

test("only the time on the screen without a gap counts", function()
  one("waiting", permission("make test"))
  local _, at_row = row_with("⟦ Fix it")
  child.lua("require('straps-org.screen').SEEN_AFTER = 400")
  child.lua("_G.live.x.request.id = 8 _G.say('x', _G.live.x)")
  settle()
  child.lua([=[local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "####" })
    _G.over = vim.api.nvim_open_win(buf, false, { relative = "editor", row = ..., col = 9, width = 4, height = 1, style = "minimal" })]=], at_row)
  settle()
  age(420)
  child.lua("vim.api.nvim_win_close(_G.over, true)")
  settle()
  T.eq({ false, false }, seen(101, 8, "make test"))
  age(420)
  T.eq({ true, true }, seen(101, 8, "make test"))
  child.lua("_G.live.x.request.id = 9 _G.say('x', _G.live.x)")
  settle()
  child.lua([=[local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "####" })
    _G.over = vim.api.nvim_open_win(buf, false, { relative = "editor", row = ..., col = 9, width = 4, height = 1, style = "minimal" })]=], at_row + 1)
  age(420)
  child.lua("vim.api.nvim_win_close(_G.over, true)")
  settle()
  T.eq({ false, true }, seen(101, 9, "make test"))
  child.lua("_G.live.x.request.id = 8 _G.say('x', _G.live.x)")
  settle()
  age(420)
  T.eq({ true, true }, seen(101, 8, "make test"))
  child.lua([=[_G.over = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false,
    { relative = "editor", row = 0, col = 0, width = 90, height = 9, style = "minimal" })]=])
  settle()
  T.eq({ false, false }, seen(101, 8, "make test"))
  child.lua("vim.api.nvim_win_close(_G.over, true) vim.cmd('redraw')")
  T.eq({ true, true }, seen(101, 8, "make test"))
end)

test("a request that comes back to the screen is seen after the same time again", function()
  local away = {
    tab = { "vim.cmd('tabnew')", "vim.cmd('tabclose')" },
    tab_next = { "vim.cmd('tabnew')", "vim.cmd('tabprevious')" },
    buffer = { "vim.o.hidden = true vim.cmd('enew')", "vim.cmd('buffer ' .. _G.own)" },
    scroll = { "vim.fn.winrestview({ topline = 40, lnum = 40 })", "vim.fn.winrestview({ topline = 1, lnum = 1 })" },
    fold = { "vim.cmd('normal! ggzc')", "vim.cmd('normal! ggzo')" },
    window = { "vim.cmd('split | enew | only')", "vim.cmd('buffer ' .. _G.own)" },
    hidden = { "vim.cmd('botright new | wincmd _') vim.o.winminheight = 0 vim.cmd('1resize 0')", "vim.cmd('only!') vim.cmd('buffer ' .. _G.own)" },
  }
  for name, each in pairs(away) do
    one("waiting", permission("make test"), vim.fn["repeat"]({ "text" }, 60))
    child.lua("require('straps-org.screen').SEEN_AFTER = 200 _G.own = vim.api.nvim_get_current_buf()")
    age(240)
    T.eq({ name, { true, true } }, { name, seen(101, 7, "make test") })
    child.lua(each[1])
    settle()
    age(60)
    T.eq({ name, { false, false } }, { name, seen(101, 7, "make test") })
    child.lua(each[2] .. " vim.cmd('redraw') vim.wait(10)")
    if name:find("tab") then
      T.eq({ name, { false, false } }, { name, seen(101, 7, "make test") })
      age(260)
      child.lua("vim.cmd('tabnew | redraw') vim.wait(60) vim.cmd('tabfirst | redraw') vim.wait(10)")
      T.eq({ name, { false, false } }, { name, seen(101, 7, "make test") })
    end
    settle()
    age(260)
    T.eq({ name, { true, true }, true }, { name, seen(101, 7, "make test"), H.shown("allow") })
    child.lua("vim.cmd('silent! tabonly! | silent! only!')")
  end
end)

test("the time behind a message does not count", function()
  local function press(keys) vim.rpcrequest(child.channel, "nvim_input", keys) end
  for _, height in ipairs({ 1, 0 }) do
    one("waiting", permission("make test"), { "a", "b" })
    child.lua("require('straps-org.screen').SEEN_AFTER = 400 vim.o.more = false vim.o.cmdheight = ...", height)
    settle()
    child.lua("_G.live.x.request.id = 20 _G.say('x', _G.live.x) vim.cmd('redraw') vim.wait(20)")
    press(":for i in range(60)|echo i|endfor<CR>")
    vim.wait(600)
    T.eq({ height, "r" }, { height, vim.rpcrequest(child.channel, "nvim_get_mode").mode:sub(1, 1) })
    press("<CR>")
    vim.wait(30)
    T.eq({ height, { false, false } }, { height, seen(101, 20, "make test") })
    settle()
    age(420)
    T.eq({ height, { true, true } }, { height, seen(101, 20, "make test") })
    child.lua("vim.o.more, vim.o.cmdheight = true, 1")
  end
end)

test("the screen is looked at only until the request was seen", function()
  one("waiting", permission("make test"), vim.fn["repeat"]({ "text" }, 60))
  child.lua("require('straps-org.screen').SEEN_AFTER = 200 _G.live.x.request.id = 30 _G.say('x', _G.live.x)")
  settle()
  local function looks() return child.lua("return require('straps-org.screen').is_watching()") end
  T.eq(true, looks())
  age(320)
  T.eq(false, looks())
  child.lua("_G.live.x.request.id = 31 _G.say('x', _G.live.x)")
  settle()
  T.eq(true, looks())
  child.lua("vim.fn.winrestview({ topline = 40, lnum = 40 })")
  settle()
  age(100)
  T.eq(false, looks())
  one("running")
  T.eq(false, looks())
end)

test("only the rows below its own heading belong to a request", function()
  local function heading(id, title) return { "* DOING " .. title, ":PROPERTIES:", ":ID: " .. id, ":AGENT: " .. title .. " 7k2m", ":END:" } end
  local same = permission("make test")
  local live = "{ a = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. same .. "), b = vim.tbl_extend('force', { session = 102, phase = 'waiting' }, "
    .. permission("make test", "{ id = 8 }") .. ") }"
  local filler = vim.fn["repeat"]({ "text" }, 8)
  for _, order in ipairs({ { "b", "a" }, { "a", "b" } }) do
    local first, last = heading(order[1], order[1]), heading(order[2], order[2])
    begin({ ["work.org"] = vim.iter({ first, filler, last, vim.fn["repeat"]({ "text" }, 60) }):flatten():totable() }, live)
    open()
    quick()
    local numbers = { a = { 101, 7 }, b = { 102, 8 } }
    local known = {}
    for lines = 12, 20 do
      child.lua("vim.o.scrolloff, vim.o.lines = 0, ... vim.fn.winrestview({ topline = 1, lnum = 1 })", lines)
      settle()
      local titles, allows = 0, 0
      for _, line in ipairs(child.screen()) do
        titles, allows = titles + (line:find("◆ Run", 1, true) and 1 or 0), allows + (line:find("allow", 1, true) and 1 or 0)
      end
      T.eq({ lines, true, true }, { lines, titles >= 1, allows >= 1 })
      T.eq({ lines, true, true }, { lines, unpack(seen(numbers[order[1]][1], numbers[order[1]][2], "make test")) })
      T.eq({ lines, allows == 2, titles == 2 }, { lines, unpack(seen(numbers[order[2]][1], numbers[order[2]][2], "make test")) })
      known[titles .. allows] = true
    end
    T.eq({ ["11"] = true, ["21"] = true, ["22"] = true }, known)
    child.lua([=[local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "####" })
      _G.over = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 1, col = 9, width = 4, height = 1, style = "minimal" })]=])
    settle()
    T.eq({ { false, false }, { true, true } }, { seen(numbers[order[1]][1], numbers[order[1]][2], "make test"),
      seen(numbers[order[2]][1], numbers[order[2]][2], "make test") })
    child.lua("vim.api.nvim_win_close(_G.over, true) vim.fn.winrestview({ topline = 14, lnum = 20 })")
    settle()
    child.keys("<C-e>")
    settle()
    T.eq({ { false, false }, { true, true }, false }, { seen(numbers[order[1]][1], numbers[order[1]][2], "make test"),
      seen(numbers[order[2]][1], numbers[order[2]][2], "make test"), H.shown("⟦ " .. order[2] .. " ⟧") })
  end
end)

test("the same rows in the text or in another window do not count", function()
  one("waiting", permission("make test"), vim.fn["repeat"]({ "text" }, 60))
  quick()
  local rows = vim.list_slice(child.screen(), 2, 4)
  T.eq({ true, true }, seen(101, 7, "make test"))
  child.lua([=[local rows = ...
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, rows)
    vim.cmd("topleft split") vim.api.nvim_win_set_buf(0, buf) vim.wo.number, vim.wo.signcolumn = false, "no" vim.cmd("resize 43 | wincmd j")]=], rows)
  settle()
  T.eq({ true, { false, false } }, { H.shown("allow"), seen(101, 7, "make test") })
end)

test("a request keeps its place when lines above it come and go", function()
  one("waiting", permission("make test"), { "a", "b" })
  child.lua("require('straps-org.screen').SEEN_AFTER = 100")
  for _, code in ipairs({ "vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'new', '* Other' })", "vim.api.nvim_buf_set_lines(0, 0, 1, false, {})" }) do
    child.lua(code)
    settle()
    age(160)
    T.eq({ code, { true, true } }, { code, seen(101, 7, "make test") })
  end
end)

test("one of two windows of the same width is enough, above or below", function()
  one("waiting", permission("make test"), vim.fn["repeat"]({ "text" }, 60))
  quick()
  child.lua("vim.cmd('split')")
  for _, which in ipairs({ 1, 2 }) do
    child.lua("vim.cmd(... .. 'resize 3') _G.live.x.request.id = 50 + ... _G.say('x', _G.live.x)", which)
    settle()
    local count = 0
    for _, line in ipairs(child.screen()) do count = count + (line:find("◆ Run", 1, true) and 1 or 0) - (line:find("allow", 1, true) and 1 or 0) end
    T.eq({ which, 1, { true, true } }, { which, count, seen(101, 50 + which, "make test") })
  end
end)

test("a buffer that lost the heading before it was drawn again has no request", function()
  one("waiting", permission("make test"), { "a" })
  quick()
  child.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, vim.fn['repeat']({ 'text' }, 5))")
  settle()
  T.eq({ { true, true }, { false, false } }, { seen(101, 7, "make test"),
    child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, {}) return { require('straps-org.screen').is_seen(101, 7, 'make test') }") })
end)

test("a request below a heading that left the window still counts", function()
  one("waiting", permission("make test"), vim.fn["repeat"]({ "text" }, 60))
  quick()
  local found = {}
  for step = 1, 5 do
    child.keys("<C-e>")
    settle()
    found[step] = seen(101, 7, "make test")
    T.eq({ step, H.shown("◆ Run a command") and H.shown("allow") }, { step, found[step][1] })
  end
  T.eq({ true, false }, { found[1][1], found[5][2] })
end)

test("a request in a floating window counts with every border", function()
  for index, border in ipairs({ "none", "single", "rounded", "shadow", { "", "", "", "", "", "", "", "│" }, { "", "─", "", "", "", "", "", "" },
    { { "┌", "Normal" }, { "─", "Normal" }, "", "", "", "", "", { "│", "Normal" } },
    { "", { "─", "Normal" }, "", "", "", "", "", { "", "Normal" } } }) do
    for _, bar in ipairs({ "", "bar" }) do
      one("waiting", permission("make test"), { "a", "b" })
      quick()
      child.lua([=[local border, bar = ...
        local buf = vim.api.nvim_get_current_buf()
        vim.cmd("enew")
        vim.api.nvim_open_win(buf, true, { relative = "editor", row = 5, col = 5, width = 85, height = bar == "" and 4 or 5, border = border })
        vim.wo.winbar = bar
        require("straps-org.draw").refresh(0)]=], border, bar)
      settle()
      T.eq({ index, bar, true, { true, true } }, { index, bar, H.shown("allow"), seen(101, 7, "make test") })
      child.lua("vim.cmd('fclose!')")
    end
  end
end)

test("virtual lines of others that push the request out of the window make it unseen", function()
  local known = {}
  for count = 0, 12 do
    one("running", "{}", { "a", "b" })
    child.lua([=[vim.o.lines = 16
      local lines = {}
      for index = 1, select(1, ...) do lines[index] = { { "other" } } end
      vim.api.nvim_buf_set_extmark(0, vim.api.nvim_create_namespace("other"), 0, 0, { virt_lines = #lines > 0 and lines or nil })
      _G.live.x.phase, _G.live.x.request = "waiting", { kind = "permission", id = 7, title = "Run a command", text = "rm -rf /home", answerable = true }
      _G.say("x", _G.live.x)]=], count)
    settle()
    quick()
    local whole = seen(101, 7, "rm -rf /home")[1]
    known[whole] = true
    T.eq({ count, H.shown("allow") }, { count, whole })
  end
  T.eq({ [true] = true, [false] = true }, known)
end)

test("a request that takes the place of another is not seen before it was on the screen", function()
  one("waiting", permission("echo a"))
  child.lua("require('straps-org.screen').SEEN_AFTER = 200")
  age(220)
  T.eq({ true, true }, seen(101, 7, "echo a"))
  local found = child.lua([=[local screen = require("straps-org.screen")
    _G.live.x.request = vim.tbl_extend("force", _G.live.x.request, { id = 8, text = "echo b" })
    _G.say("x", _G.live.x)
    local out = { screen.is_seen(101, 8, "echo b") }
    vim.cmd("redraw")
    vim.list_extend(out, { screen.is_seen(101, 8, "echo b") })
    require("straps-org.view").refresh(0)
    vim.list_extend(out, { screen.is_seen(101, 8, "echo b") })
    return out]=])
  T.eq({ false, false, false, false, false, false }, found)
  settle()
  T.eq({ false, false }, seen(101, 8, "echo b"))
  age(220)
  T.eq({ { true, true }, { false, false } }, { seen(101, 8, "echo b"), seen(101, 7, "echo a") })
end)

test("every width shows the whole request or says review", function()
  local text = ("rm -rf /tmp/abcdefg/ "):rep(6)
  local known = {}
  for _, each in ipairs({ { "single", text, "Run a command" }, { "double", text, "Run a command" }, { "single", "rm -rf /home", "Shell" },
    { "double", "rm -rf /home", "Shell" }, { "single", "漢字 é", "漢" } }) do
    one("waiting", permission(each[2], ("{ title = %q }"):format(each[3])))
    quick()
    child.lua("vim.o.laststatus = 0 vim.cmd('vsplit') vim.opt_local.winwidth = 1 vim.o.winminwidth = 1 vim.cmd('set fillchars=vert:\\\\|') pcall(vim.cmd, 'set ambiwidth=' .. ...)", each[1])
    T.eq(each[1], child.lua("return vim.o.ambiwidth"))
    for _, width in ipairs({ 100, 80, 60, 45, 30, 20, 16, 12, 9, 7, 6, 4 }) do
      child.lua("vim.cmd('silent! wincmd t') vim.cmd('silent! only') vim.cmd('rightbelow vsplit | enew | wincmd p') vim.cmd('vertical resize ' .. ...)", width)
      settle()
      local whole = seen(101, 7, each[2])[1]
      local says = child.lua([=[local text = ""
        local win = vim.api.nvim_get_current_win()
        local info = vim.fn.getwininfo(win)[1]
        for row = 1, info.height do
          for col = info.textoff + 1, info.width do text = text .. vim.fn.screenstring(info.winrow + row - 1, info.wincol + col - 1) end
        end
        text = text:gsub("[│↪ ]", ""):gsub("|", "")
        return { text:find((... ):gsub(" ", ""), 1, true) ~= nil, text:find("allow", 1, true) ~= nil }]=], each[2])
      known[whole] = true
      T.eq({ each[1], each[3], width, true }, { each[1], each[3], width, width < 100 or whole })
      T.eq({ each[1], each[3], width, true, whole }, { each[1], each[3], width, not whole or says[1], says[2] })
    end
    child.lua("vim.o.ambiwidth = 'single'")
  end
  T.eq({ [true] = true, [false] = true }, known)
end)

test("a window that scrolls sideways says what the key does", function()
  one("waiting", permission("make test"), { ("long "):rep(60) })
  quick()
  child.lua("vim.wo.wrap = false vim.api.nvim_win_set_cursor(0, { 6, 250 })")
  settle()
  T.eq(true, child.lua("return vim.fn.winsaveview().leftcol > 0"))
  T.eq(seen(101, 7, "make test")[1], H.shown("allow"))
end)

test("characters without a sign are numbers, and letters of all scripts are shown", function()
  local cinch = require("straps-org.cinch")
  local hidden = { 0x00AD, 0x034F, 0x061C, 0x115F, 0x1160, 0x17B4, 0x180B, 0x180E, 0x200B, 0x200C, 0x200D, 0x200E, 0x2028, 0x202E, 0x2060, 0x2066, 0x206F,
    0x2800, 0x3164, 0xFE00, 0xFE0F, 0xFEFF, 0xFFA0, 0xFFF9, 0x1D173, 0xE0001, 0xE0041, 0xE0100, 0xE01EF, 0xA0, 0x2003, 0x3000, 0x07, 0x7F, 0x85, 0xE000 }
  for _, code in ipairs(hidden) do
    local text = "a" .. vim.fn.nr2char(code, true) .. "b"
    T.eq({ ("a<%04x>b"):format(code), false }, { cinch.written(text) })
  end
  for _, code in ipairs({ 0x600, 0x6DD, 0x70F, 0x890, 0x110BD, 0xFFFE, 0xFFFF, 0x1FFFE, 0xF0000, 0x10FFFF, 0x1BCA0, 0x13430, 0x1D17A, 0x2065, 0xFFF0 }) do
    T.eq({ ("a<%04x>b"):format(code), false }, { cinch.written("a" .. vim.fn.nr2char(code, true) .. "b") })
  end
  for _, text in ipairs({ "नमस्ते", "สวัสดี ก้", "שָׁלוֹם", "مَرْحَبًا", "தமிழ்", "မြန်မာ", "ខ្មែរ", "አማርኛ", "Tiếng Việt", "e\204\130\204\131", "\225\132\146\225\133\161\225\134\171",
    "❤️", "👩‍💻", "👨‍👩‍👧‍👦", "🇳🇱", "👍🏽", "1️⃣", "©️", "🏳️‍🌈", "🏴󠁧󠁢󠁥󠁮󠁧󠁿" }) do
    T.eq({ text, true }, { cinch.written(text) })
  end
  local wide, joined, tone = "\239\184\143", "\226\128\141", "\240\159\143\189"
  for text, wanted in pairs({ ["a" .. wide] = "a<fe0f>", ["1" .. wide .. "2"] = "1<fe0f>2", ["🚀" .. wide .. wide] = "🚀" .. wide .. "<fe0f>",
    ["a" .. joined .. "b"] = "a<200d>b", ["🚀" .. joined .. "b"] = "🚀<200d>b", ["🚀" .. joined .. joined .. "🚀"] = "🚀<200d><200d>🚀",
    ["a" .. tone] = "a<1f3fd>", ["🏴\243\160\129\167\243\160\129\162"] = "🏴<e0067><e0062>", [wide] = "<fe0f>",
    ["क\224\165\141\224\165\141"] = "क\224\165\141<094d>", ["\224\165\141"] = "<094d>" }) do
    T.eq({ wanted, false }, { cinch.written(text) })
  end
end)

test("a cell shows no more marks than Neovim keeps", function()
  local cinch = require("straps-org.cinch")
  local marks = {}
  for code = 0x300, 0x311 do marks[#marks + 1] = vim.fn.nr2char(code, true) end
  local shown, is_same = cinch.written("a" .. table.concat(marks) .. "b")
  T.eq({ "a" .. table.concat(marks, "", 1, 15) .. "<030f><0310><0311>b", false }, { shown, is_same })
  child.lua("vim.cmd('enew!') vim.api.nvim_buf_set_lines(0, 0, -1, false, { ... })", (shown))
  T.eq("a" .. table.concat(marks, "", 1, 15), child.lua("vim.cmd('redraw') local at = vim.fn.screenpos(0, 1, 1) return vim.fn.screenstring(at.row, at.col)"))
end)

test("a request with text from right to left is readable, and its key opens the review", function()
  for _, text in ipairs({ "echo שלום", "echo مرحبا" }) do
    one("waiting", permission(text))
    child.lua("vim.o.arabicshape = false")
    quick()
    T.eq({ text, { false, true }, true, true }, { text, seen(101, 7, text), H.shown(text), H.shown("⟧  ,my review") })
  end
  one("waiting", permission("echo ok", "{ title = 'שלום' }"))
  quick()
  T.eq({ { false, true }, true }, { seen(101, 7, "echo ok"), H.shown("review") })
  one("waiting", permission("echo नमस्ते สวัสดี ❤️"))
  quick()
  T.eq({ { true, true }, true, true }, { seen(101, 7, "echo नमस्ते สวัสดี ❤️"), H.shown("echo नमस्ते สวัสดี ❤️"), H.shown("allow") })
end)

test("characters that are damaged or have no letter before them are numbers", function()
  local cinch = require("straps-org.cinch")
  for _, text in ipairs({ "plain ~!@#", "ü é ß", "e\204\129x", "Привет", "日本語。", "한글", "→ ✓ ═ ⟦⟧", "🚀" }) do
    T.eq({ text, true }, { cinch.written(text) })
  end
  T.eq({ "e\204\129<0301>x", false }, { cinch.written("e\204\129\204\129x") })
  T.eq({ "<0301>", false }, { cinch.written("\204\129") })
  T.eq({ " <0301>", false }, { cinch.written(" \204\129") })
  T.eq({ "a<ff><fe>b", false }, { cinch.written("a\255\254b") })
  T.eq({ "a<c0><af>", false }, { cinch.written("a\192\175") })
  T.eq(false, select(2, cinch.written(("a"):rep(9000))))
end)

test("a request differs from text that imitates it", function()
  local fake = { "◆ Run a command", "│ make test", "⟦ you ⟧━━◆══⟦ 7k2m ⟧  allow  deny" }
  one("waiting", permission("make " .. ("test "):rep(40)), fake)
  local _, at_row = row_with("⟦ Fix it")
  local colors = child.lua([=[local first, last, out = ..., select(2, ...), {}
    for row = first, last do
      local own = {}
      for _, col in ipairs({ 3, 20, 60, 104 }) do own[tostring(vim.fn.synIDattr(vim.fn.synIDtrans(1), "bg")) .. vim.fn.screenattr(row, col)] = true end
      out[#out + 1] = own
    end
    return out]=], at_row + 1, at_row + 7)
  T.eq(7, #colors)
  local screen, rows = child.screen(), 0
  for row = at_row + 2, at_row + 7 do
    if screen[row]:find("deny", 1, true) then break end
    rows = rows + 1
    T.eq({ row, true }, { row, screen[row]:find("│", 1, true) ~= nil or screen[row] })
  end
  T.eq(true, rows >= 3)
  local groups = child.lua([=[local draw, out = require("straps-org.draw"), {}
    local marks = vim.api.nvim_buf_get_extmarks(0, draw.namespace(vim.api.nvim_get_current_win()), 0, -1, { details = true })
    for _, mark in ipairs(marks) do
      for _, line in ipairs(mark[4].virt_lines or {}) do
        local size = 0
        for _, chunk in ipairs(line) do
          size = size + vim.api.nvim_strwidth(chunk[1])
          if not vim.tbl_contains(vim.iter({ chunk[2] }):flatten():totable(), "StrapsOrgAsk") then out[#out + 1] = chunk[1] end
        end
        if size ~= draw.width(0) then out[#out + 1] = size end
      end
    end
    local used = vim.tbl_filter(function(mark) return vim.inspect(mark[4].hl_group or ""):find("Ask") end, marks)
    return { out, #used, vim.api.nvim_get_hl(0, { name = "StrapsOrgAsk" }).bg ~= vim.api.nvim_get_hl(0, { name = "Normal" }).bg }]=])
  T.eq({ {}, 0, true }, groups)
end)

test("a name cannot imitate a phase, a request or widen the row", function()
  for name, wanted in pairs({ ["finished  1.2M"] = "“finished  1.2M”", ["x ⟧  allow  deny"] = "“x ⟧  allow  deny”", ["a\tb\tc"] = "“a<0009>b<0009>c”",
    ["quote” finished"] = "“quote' finished”", [("long"):rep(30)] = "“longlonglonglongl…”" }) do
    begin({ ["work.org"] = { "* DOING Fix it", ":PROPERTIES:", ":ID: x", ":AGENT: " .. name, ":END:", "* DOING No", ":PROPERTIES:", ":AGENT: " .. name, ":END:" } }, "{}")
    open()
    T.eq({ name, true }, { name, row_with("Fix it"):find(wanted, 1, true) ~= nil or row_with("Fix it") })
    for _, line in ipairs(child.screen()) do T.eq({ name, true }, { name, vim.fn.strdisplaywidth(line) <= 105 }) end
    child.keys("zM")
    settle()
    T.eq({ name, true }, { name, row_with("⟦ No"):find(wanted, 1, true) ~= nil or row_with("⟦ No") })
  end
end)

test("the strap has the asked width, and stitches go before children and the name", function()
  local cinch, strap = require("straps-org.cinch"), require("straps-org.strap")
  local function text(chunks) return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks)) end
  for _, level in ipairs({ 1, 2 }) do
    for _, marks in ipairs({ {}, { "done", "open", "open" }, vim.fn["repeat"]({ "open" }, 30) }) do
      local facts = { level = level, marks = marks, agent = "a", look = "running", now = { phase = "running", children = 3, tokens = 0 } }
      for room = 0, 60 do
        local width = strap.width_of(strap.line(facts, 0, room, 60))
        T.eq({ level, #marks, room, true }, { level, #marks, room, level == 1 and width == room or level == 2 and width <= room })
      end
    end
  end
  local facts = { level = 1, title = "t", marks = { "done", "open", "open" }, total = 0, tags = {}, agent = "Somebody", look = "running", word = "doing",
    now = { phase = "running", children = 3, tokens = 0 } }
  local line = text(strap.line(facts, 0, 28, 60))
  T.eq({ true, false, true }, { line:find("╪.*∘.*∘") ~= nil, line:find("(•)", 1, true) ~= nil, line:find("⟦•╸•══⟧", 1, true) ~= nil })
  T.eq({ nil, true }, { text(strap.agent(facts, 30)):find("Somebody", 1, true), text(strap.agent(facts, 60)):find("Somebody", 1, true) ~= nil })
  T.eq("StrapsOrgFaint", cinch.figure({ phase = "away", children = 0 }, "running", 20)[1][2])
end)

test("the rail of a heading above the window follows its agent", function()
  one("running", "{}", vim.fn["repeat"]({ "text" }, 90))
  child.lua("vim.fn.winrestview({ topline = 40, lnum = 40, col = 0 }) vim.api.nvim_exec_autocmds('WinScrolled', {})")
  settle()
  local before = child.lua("return vim.fn.screenattr(5, 2)")
  child.lua("_G.say('x', nil)")
  settle()
  T.eq(true, child.lua("return vim.fn.screenattr(5, 2)") ~= before)
end)

test("the first line of the text is not repeated below an equal title", function()
  one("waiting", permission("Run a command\nmake test"))
  quick()
  T.eq({ false, true, { true, true } }, { H.shown("│ Run a command"), H.shown("│ make test"), seen(101, 7, "Run a command\nmake test") })
end)

test("one of two windows that shows the whole request is enough", function()
  one("waiting", permission(("word "):rep(60)))
  child.lua("vim.cmd('vsplit | vertical resize 30')")
  settle()
  quick()
  T.eq({ true, true }, seen(101, 7, ("word "):rep(60)))
  child.lua("vim.cmd('only')")
  child.lua("vim.o.columns = 30")
  settle()
  T.eq({ false, true }, seen(101, 7, ("word "):rep(60)))
end)

test("one heading of several with the same ID is live", function()
  local serial = 0
  local function drawer(name) return { ":PROPERTIES:", ":ID: same" .. serial, ":AGENT: " .. name, ":END:" } end
  local function case(files, record)
    local all = {}
    serial = serial + 1
    for name, list in pairs(files) do
      all[name] = {}
      for index, agent in ipairs(list) do vim.list_extend(all[name], { "* DOING Head " .. index }) vim.list_extend(all[name], drawer(agent)) end
    end
    begin(all, "{ same" .. serial .. " = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("make test") .. ") }")
    child.lua("require('straps-org.records').change(101, { name = 'Fix 7k2m', file = vim.fn.getcwd() .. '/' .. ... })", record)
    local out = {}
    for _, name in ipairs(vim.fn.sort(vim.tbl_keys(files))) do
      open(name)
      for index = 1, #files[name] do
        local line, row = row_with("Head " .. index)
        local below = child.screen()[row + 1] or ""
        out[#out + 1] = line:find("needs you", 1, true) and below:find("◆ Run", 1, true) and "live" or
          line:find("copy", 1, true) and not below:find("◆", 1, true) and "copy" or line .. below
      end
    end
    return out
  end
  T.eq({ "live", "copy" }, case({ ["a.org"] = { "Fix 7k2m", "Someone else 9999" } }, "a.org"))
  T.eq({ "copy", "live" }, case({ ["a.org"] = { "Someone else 9999", "Fix 7k2m" } }, "a.org"))
  T.eq({ "copy", "copy" }, case({ ["a.org"] = { "Fix 7k2m", "Fix 7k2m" } }, "a.org"))
  T.eq({ "copy", "copy" }, case({ ["a.org"] = { "b", "c" } }, "a.org"))
  T.eq({ "copy", "live" }, case({ ["a.org"] = { "Fix 7k2m" }, ["b.org"] = { "Fix 7k2m" } }, "b.org"))
  T.eq({ "live" }, case({ ["a.org"] = { "renamed" } }, "a.org"))
  T.eq({ "live", "copy" }, case({ ["a.org"] = { "renamed" }, ["b.org"] = { "Fix 7k2m" } }, "a.org"))
  T.eq({ "live", "copy" }, case({ ["a.org"] = { "Fix 7k2m" }, ["b.org"] = { "other" } }, "gone.org"))
  T.eq({ "copy", "copy" }, case({ ["a.org"] = { "Fix 7k2m" }, ["b.org"] = { "Fix 7k2m" } }, "gone.org"))
  lanes()
  T.eq(true, H.has("Fix 7k2m  several headings have its ID"))
end)

test("the phase and the count below are the last parts that a closed heading drops", function()
  local lines, live = {}, {}
  local titles = { "Short :alpha:beta:gamma:delta:", ("見出し "):rep(6) .. ":alpha:beta:", "Repair the parser and the printer of the tables :work:home:urgent:" }
  local words = { running = "at work 2h05", waiting = "needs you", finished = "finished", failed = "failed", stopped = "stopped" }
  local wanted = {}
  for index, title in ipairs(titles) do
    for _, phase in ipairs({ "running", "waiting", "finished", "failed", "stopped" }) do
      local id = phase .. index
      vim.list_extend(lines, { "* DOING " .. title, ":PROPERTIES:", ":ID: " .. id, ":AGENT: Agent number seven 7k2m", ":EFFORT: 2:30", ":END:", "- [X] a", "- [ ] b",
        "** TODO Child", ":PROPERTIES:", ":ID: c" .. id, ":AGENT: c 1111", ":END:" })
      live[#live + 1] = ("%s = { session = %d, phase = %q, seconds = 7500, usage = { input = 123456 }, complete = false }"):format(id, 200 + #live, phase)
      live[#live + 1] = ("c%s = { session = %d, phase = 'waiting' }"):format(id, 200 + #live)
      wanted[#wanted + 1] = words[phase]
    end
  end
  begin({ ["work.org"] = lines }, "{ " .. table.concat(live, ", ") .. " }")
  open()
  child.keys("zMgg")
  for _, width in ipairs({ 40, 41, 43, 46, 50, 55, 60, 65, 80, 104 }) do
    child.lua("vim.o.columns = ...", width)
    settle()
    local screen = child.screen()
    for index, word in ipairs(wanted) do
      T.eq({ width, index, true, true }, { width, index, screen[index]:find(word, 1, true) ~= nil or screen[index], screen[index]:find("◆ ?1") ~= nil or screen[index] })
      local rest = screen[index]
      for _, each in ipairs({ "alpha beta gamma delta", "alpha beta", "work home urgent" }) do rest = rest:gsub(each, "") end
      for _, part in ipairs({ "alpha", "work ", "gamma", "be low" }) do
        if part ~= "work " then T.eq({ width, index, nil }, { width, index, (rest:find(part, 1, true)) }) end
      end
    end
  end
  for _, width in ipairs({ 30, 22, 16, 12 }) do
    child.lua("vim.o.columns = ...", width)
    settle()
    for index, line in ipairs(vim.list_slice(child.screen(), 1, #wanted)) do
      local sign = ({ [words.running] = "●", [words.failed] = "╳" })[wanted[index]]
      if width == 22 and sign then
        T.eq({ index, true }, { index, line:find(sign, 1, true) ~= nil or line:find(wanted[index], 1, true) ~= nil or line })
      end
      local cut_word = line:find("at wor", 1, true) and not line:find(wanted[index], 1, true) or line:find("need", 1, true) and not line:find("needs you", 1, true)
      T.eq({ width, index, false }, { width, index, cut_word or false })
    end
  end
end)

test("the time of a running agent goes on without an event", function()
  begin({ ["work.org"] = { "* DOING Fix it", ":PROPERTIES:", ":ID: x", ":AGENT: Fix it 7k2m", ":END:", "text" } },
    "{ x = { session = 101, phase = 'running', seconds = 60 } }")
  child.lua("local draw = require('straps-org.draw') draw.MINUTE = 60 draw.next_step()")
  open()
  local function keeps() return child.lua("return require('straps-org.draw').keeps_time()") end
  T.eq(true, keeps())
  child.lua("_G.live.x.seconds = 7500 vim.wait(150)")
  parts(row_with("Fix it"), { "at work 2h05" })
  child.keys("zM")
  settle()
  child.lua("_G.live.x.seconds = 10920 vim.wait(150)")
  parts(row_with("Fix it"), { "at work 3h02" })
  child.lua("_G.live.x.phase = 'finished' _G.say('x', _G.live.x)")
  settle()
  T.eq(false, keeps())
  child.keys("zR")
  child.lua("_G.live.x.phase = 'running' _G.say('x', _G.live.x)")
  settle()
  T.eq(true, keeps())
  child.lua("vim.cmd('enew') vim.wait(200)")
  T.eq(false, keeps())
  child.lua("require('straps-org.draw').MINUTE = 60000 vim.cmd('buffer work.org') _G.say('x', _G.live.x)")
  settle()
  T.eq(true, keeps())
  child.lua("_G.live.x.phase = 'stopped' _G.say('x', _G.live.x)")
  settle()
  T.eq(false, keeps())
end)

test("an incomplete total of nothing, an error of an agent, and a narrow open heading", function()
  one("failed", "{ complete = false, usage = { input = 0, output = 0 } }")
  parts(row_with("Fix it"), { "≥0" })
  one("finished", "{ usage = { input = 0, output = 0 } }")
  T.eq(nil, row_with("Fix it"):find("≥", 1, true))
  one("running", "{}", { "text" })
  child.lua("_G.old_of = require('straps-org.agents').of require('straps-org.agents').of = function() error('broken') end _G.say('x', _G.live.x)")
  settle()
  parts(row_with("Fix it"), { "state unknown" })
  child.keys("zM")
  settle()
  parts(row_with("Fix it"), { "⟦ Fix it", "state unknown" })
  child.lua("require('straps-org.agents').of = _G.old_of")
  one("running", "{ seconds = 120 }", { "text" })
  child.lua("vim.o.columns = 36")
  settle()
  T.eq(true, H.shown("at work 2m"))
end)

test("a closed heading tells what waits and works below it", function()
  begin()
  open("work.org", 1)
  child.keys("zM")
  settle()
  parts(row_with("Check the packaged"), { "needs you", "● 1 below" })
  child.lua("_G.live.sub.phase = 'waiting' _G.say('sub', _G.live.sub)")
  settle()
  parts(row_with("Check the packaged"), { "◆ 1 below" })
  T.eq(nil, row_with("Parser and edits"):find("below", 1, true))
  child.lua("vim.o.columns = 38")
  settle()
  parts(row_with("⟦ Che"), { "needs you ◆1" })
  T.eq(nil, row_with("⟦ Che"):find("below", 1, true))
end)

test("an event draws the rows of its heading only", function()
  begin()
  open()
  child.lua("_G.asked_for = {} _G.live.run.phase = 'finished' _G.say('run', _G.live.run)")
  settle()
  T.eq({ { "run" }, true }, { child.lua("return vim.fn.uniq(vim.fn.sort(_G.asked_for))"),
    row_with("Parser and edits"):find("edits ⟧", 1, true) ~= nil })
  child.lua("_G.asked_for = {} _G.say('nowhere', nil)")
  settle()
  T.eq({}, child.lua("return _G.asked_for"))
  child.lua("_G.say('run', nil)")
  settle()
  parts(row_with("Parser and edits"), { "not in this Neovim" })
end)

test("drawing changes no text, no cursor and no window", function()
  begin()
  open("work.org", 9, 3)
  local state = [[return { vim.api.nvim_buf_get_changedtick(0), vim.bo.modified, vim.api.nvim_win_get_cursor(0), vim.api.nvim_get_current_win(),
    #vim.api.nvim_list_wins(), vim.api.nvim_get_mode().mode, vim.fn.winsaveview().topline }]]
  child.keys("i")
  local before = child.lua(state)
  child.lua("for _, id in ipairs({ 'run', 'ask', 'sub', 'done', 'away' }) do _G.say(id, _G.live[id]) end _G.say('ask', nil)")
  settle()
  T.eq({ before, "i" }, { child.lua(state), before[6] })
  no_problems()
end)

test("every width shows the state and the phase", function()
  begin({ ["work.org"] = { "* DOING " .. ("長い見出し "):rep(9) .. "end :tag:", ":PROPERTIES:", ":ID: x", ":AGENT: 日本語の名前がとても長いエージェント 7k2m", ":END:",
    "- [ ] a", "** TODO Short", ":PROPERTIES:", ":ID: y", ":AGENT: b", ":END:" } },
    "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting', usage = { input = 2000 } }, " .. permission(("漢字"):rep(80)) .. [[),
      y = { session = 102, phase = 'running', seconds = 70, usage = { input = 5 }, complete = false } }]])
  open()
  for _, width in ipairs({ 105, 90, 75, 64, 58, 52, 47, 45, 43, 38, 30 }) do
    child.lua("vim.o.columns = ...", width)
    settle()
    local text = table.concat(child.screen(), "\n")
    if width >= 45 then
      T.eq({ width, true, true }, { width, text:find("needs you", 1, true) ~= nil, text:find("at work 1m", 1, true) ~= nil })
      T.eq({ width, true }, { width, vim.fn.substitute(text, "[ \n║╠╚═╔]", "", "g"):find("end⟧", 1, true) ~= nil or text })
    end
    T.eq({ width, true }, { width, text:find("◆ Run a command", 1, true) ~= nil })
    local widest = child.lua([[local out = 0
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, require("straps-org.draw").namespace(vim.api.nvim_get_current_win()), 0, -1, { details = true })) do
        for _, line in ipairs(mark[4].virt_lines or {}) do
          local size = 0
          for _, chunk in ipairs(line) do size = size + vim.api.nvim_strwidth(chunk[1]) end
          out = math.max(out, size)
        end
      end
      return out - require("straps-org.draw").width(0)]])
    T.eq({ width, true }, { width, widest <= 0 or widest })
    no_problems()
  end
end)

test("no row of an agenda with agents is wider than the window", function()
  begin()
  for width = 38, 60 do
    T.eq({ width, {} }, { width, child.lua([=[local width, out = ..., {}
      for _, row in ipairs(require("straps-org.agenda").rows({ parts = { { type = "tasks" } } }, width)) do
        local size = require("straps-org.strap").width_of(row.chunks)
        if size > width then out[#out + 1] = size .. " " .. row.chunks[2][1] end
      end
      return out]=], width) })
  end
end)

test("the colors are readable on dark and light", function()
  for _, background in ipairs({ "dark", "light" }) do
    begin()
    child.lua("vim.o.background = ...", background)
    open()
    local weak = child.lua([=[
      local look, groups, out = require("straps-org.look"), {}, {}
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, require("straps-org.draw").namespace(vim.api.nvim_get_current_win()), 0, -1, { details = true })) do
        for _, line in ipairs(vim.list_extend({ mark[4].virt_text or {} }, mark[4].virt_lines or {})) do
          for _, chunk in ipairs(line) do if chunk[2] then groups[table.concat(vim.iter({ chunk[2] }):flatten():totable(), " ")] = true end end
        end
      end
      local normal = vim.o.background == "dark" and 0x14161b or 0xe0e2ea
      for name in pairs(groups) do
        local group = {}
        for each in name:gmatch("%S+") do group = vim.tbl_extend("force", group, vim.api.nvim_get_hl(0, { name = each, link = false })) end
        if name ~= "StrapsOrgAsk" and not group.fg or group.fg and look.contrast(group.fg, group.bg or normal) < 2.5 then out[#out + 1] = name end
      end
      return { vim.tbl_count(groups) > 10, out }]=])
    T.eq({ background, { true, {} } }, { background, weak })
  end
end)

test("the lanes hold every agent once, in order", function()
  begin()
  lanes()
  local found = {}
  for _, line in ipairs(child.lines()) do
    found[#found + 1] = line:match("^ (%u.-)  %d+ ─")
    for _, title in ipairs({ "Parser", "Check", "Read", "Choose", "Split", "Write", "Fetch", "Sort", "Old work", "Your own" }) do
      if line:find(title, 1, true) then found[#found + 1] = title end
    end
  end
  T.eq({ "Needs you", "Check", "Choose", "At work", "Parser", "Read", "Finished today", "Split", "Sort", "Fetch", "Finished before today", "Write",
    "Not in this Neovim", "Old work" }, found)
  parts(child.lines()[1], { "⟦ Agents ⟧", "◆━━━◆━━━●━━━●━━━╪━━━╪━━━╳━━━╪━━━∘", "2 need you  2 at work" })
  parts(child.lines()[at("Run a shell")], { "⟦ you ⟧━", "⟦ 7k2m ⟧  Run a shell command" })
  parts(child.lines()[at("Parser")], { "at work 38m", "⟦•╸•⟧╱▀", "doing  1/3", "≥118k", "∘∘●∘∘ of 200k" })
  parts(child.lines()[at("Fetch")], { "failed 00:01", "⟦°╹°⟧!" })
  parts(child.lines()[at("Write")], { os.date("%d %b", child.lua("return _G.ended_at.ended")), "3.2k" })
end)

test("a row opens its heading, and the keys of the agenda work on it", function()
  begin()
  open()
  lanes()
  local buf = child.lua("return vim.api.nvim_get_current_buf()")
  for text, title in pairs({ ["Read the log"] = "** TODO Read the log", ["Run a shell"] = "* DOING Check the packaged build", ["Old work"] = "* DOING Old work" }) do
    child.lua("vim.api.nvim_set_current_buf(...)", buf)
    at(text)
    child.keys("<CR>")
    T.eq(title, child.lua("return vim.api.nvim_get_current_line()"))
  end
  child.lua("vim.api.nvim_set_current_buf(...)", buf)
  at("Sort the list")
  child.lua("require('straps-org.agenda').act('priority_up')")
  settle()
  T.eq(true, child.lua("return table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr('work.org'), 0, -1, false), '\\n')"):find("* TODO [#", 1, true) ~= nil)
end)

test("the lanes follow the agents and keep the cursor", function()
  begin()
  lanes()
  local line = at("Run a shell")
  child.lua("_G.say('run', _G.live.run)")
  settle()
  T.eq(line, child.lua("return vim.api.nvim_win_get_cursor(0)[1]"))
  at("Read the log")
  child.lua("_G.live.sub.phase = 'waiting' _G.live.sub.request = { kind = 'question', title = 'Which one?' } _G.say('sub', _G.live.sub)")
  settle()
  T.eq({ true, true }, { child.lines()[1]:find("3 need you  1 at work", 1, true) ~= nil,
    child.lua("return vim.api.nvim_get_current_line()"):find("Read the log", 1, true) ~= nil })
  T.eq(true, H.has("Which one?"))
end)

test("the cursor stays on the title of its lane", function()
  begin()
  lanes()
  at("At work")
  child.lua("_G.live.sub.phase = 'waiting' _G.live.sub.request = { kind = 'question', title = 'Which one?' } _G.say('sub', _G.live.sub)")
  settle()
  T.eq(true, child.lua("return vim.api.nvim_get_current_line()"):find("^ At work") ~= nil)
end)

local GONE = { ["work.org"] = { "* DOING Twice", ":PROPERTIES:", ":ID: two", ":AGENT: Twice 7k2m", ":END:", "* DOING Twice", ":PROPERTIES:", ":ID: two",
  ":AGENT: Twice 7k2m", ":END:", "* DOING Here", ":PROPERTIES:", ":ID: here", ":AGENT: Here 7k2m", ":END:" } }

local function catch_actions()
  child.lua([=[_G.acted = {}
    local screen = require("straps-org.screen")
    for name, action in pairs(require("straps-org.actions").by_name) do
      if name:find("^agent_") then
        action.run = function(ctx) table.insert(_G.acted, { name, ctx.session or "heading", ctx.on_heading == true }) end
      end
    end]=])
end

test("a row without a heading stops, opens and answers through its record", function()
  begin(GONE, [[{ lost = { session = 301, phase = 'running', seconds = 5 }, two = { session = 302, phase = 'waiting',
    request = { kind = 'permission', id = 1, title = 'Run', text = 'x', answerable = true } }, here = { session = 303, phase = 'running', seconds = 90 } }]])
  lanes()
  catch_actions()
  for text, session in pairs({ ["its heading is gone"] = 301, ["several headings have"] = 302, ["◆══"] = 302 }) do
    at(text)
    for _, name in ipairs({ "agent_stop", "agent_open", "agent_allow", "agent_deny" }) do
      child.lua("_G.acted = {} require('straps-org.agenda').act(...)", name)
      T.eq({ text, { { name, session, false } } }, { text, child.lua("return _G.acted") })
    end
    child.lua("_G.acted = {}")
    child.keys("<CR>")
    T.eq({ text, { { "agent_open", session, false } } }, { text, child.lua("return _G.acted") })
    child.notices()
    child.lua("_G.acted = {} require('straps-org.agenda').act('agent_assign')")
    T.eq({ {}, true }, { child.lua("return _G.acted"), table.concat(child.notices()):find("no heading on this line", 1, true) ~= nil })
  end
  at("Here")
  child.lua("_G.acted = {} require('straps-org.agenda').act('agent_stop')")
  T.eq({ { "agent_stop", "heading", true } }, child.lua("return _G.acted"))
end)

test("the cursor stays on a row without a heading", function()
  begin(GONE, "{ lost = { session = 301, phase = 'running', seconds = 5 }, two = { session = 302, phase = 'waiting', "
    .. "request = { kind = 'question', title = 'Which?' } }, here = { session = 303, phase = 'running', seconds = 90 } }")
  lanes()
  local before = at("its heading is gone")
  child.lua("_G.live.here.phase, _G.live.here.request = 'waiting', { kind = 'question', title = 'What?' } _G.say('here', _G.live.here)")
  settle()
  local line = child.lua("return { vim.api.nvim_get_current_line(), vim.api.nvim_win_get_cursor(0)[1] }")
  T.eq({ true, true }, { line[1]:find("its heading is gone", 1, true) ~= nil, line[2] > before })
end)

test("a heading in a file that is not read yet is not called gone", function()
  begin(GONE, "{ lost = { session = 301, phase = 'running' } }")
  child.lua([=[
    local index = require("straps-org.index")
    _G.old_status = index.status
    index.status = function() return vim.tbl_extend("force", _G.old_status(), { complete = false }) end
  ]=])
  lanes()
  local got = { H.has("its heading is gone"), H.has("its file is not read yet") }
  child.lua("require('straps-org.index').status = _G.old_status")
  T.eq({ false, true }, got)
end)

test("a filter hides the rows without a heading", function()
  begin(GONE, "{ lost = { session = 301, phase = 'running' } }")
  lanes()
  T.eq(true, H.has("its heading is gone"))
  lanes({ filter = "+nothing" })
  T.eq(false, H.has("its heading is gone"))
end)

test("an action for the agent takes the row of the cursor and leaves the marks", function()
  begin()
  lanes()
  catch_actions()
  local actions = child.lua("return vim.tbl_filter(function(name) return name:find('^agent_') ~= nil end, require('straps-org.actions').ELSEWHERE)")
  T.eq(7, #actions)
  at("Sort the list")
  child.keys("m")
  at("Fetch the pages")
  child.keys("m")
  T.eq(true, H.has("2 marked"))
  for _, name in ipairs(actions) do
    at("Parser")
    child.lua([=[_G.acted = {}
      local action = require("straps-org.actions").by_name[...]
      action.run = function(ctx) table.insert(_G.acted, ctx.state.outline.lines[ctx.row + 1]) end
      require("straps-org.agenda").act(...)]=], name)
    T.eq({ name, { "* DOING Parser and edits" }, true }, { name, child.lua("return _G.acted"), H.has("2 marked") })
  end
end)

test("an error of an agent leaves the lanes", function()
  begin()
  child.lua("_G.old_of = require('straps-org.agents').of require('straps-org.agents').of = function(id) if id == 'run' then error('broken') end return _G.old_of(id) end")
  lanes()
  T.eq({ true, true, true }, { H.has("Parser and edits"), H.has("Check the packaged build"), H.has("Read the log") })
  child.lua("require('straps-org.agents').of = _G.old_of")
end)

test("the keys for all agents work in the agenda", function()
  begin()
  for _, wait in ipairs({ 0, 150 }) do
    lanes({ parts = { { type = "tasks" } } })
    T.eq(false, H.has("⟦ Agents ⟧"))
    if wait == 0 then child.keys(",ml") else
      for _, key in ipairs({ ",", "m", "l" }) do
        child.keys(key)
        vim.wait(wait)
      end
    end
    settle()
    T.eq({ wait, true, {} }, { wait, H.has("⟦ Agents ⟧"), child.notices() })
  end
  lanes({ parts = { { type = "tasks" } } })
  child.keys(",")
  child.keys("m")
  vim.wait(350)
  T.eq(true, table.concat(child.screen(), "\n"):find("l%s+[^\n]*agents") ~= nil)
  child.keys("<Esc>")
end)

test("the agents view shows the key at a request, and an answer from there opens the review", function()
  one("waiting", permission("make test"))
  quick()
  T.eq({ true, true }, seen(101, 7, "make test"))
  child.lua("vim.cmd('botright split')")
  lanes({ window = "current" })
  parts(child.lines()[at("⟦ you ⟧")], { "Run a command  ,my review" })
  T.eq({ true, true }, seen(101, 7, "make test"))
  child.lua([=[for _, name in ipairs({ "agent_allow", "agent_deny" }) do
    require("straps-org.actions").by_name[name].run = function() _G.answer = { require("straps-org.screen").is_seen(101, 7, "make test") } end end]=])
  for _, name in ipairs({ "agent_allow", "agent_deny" }) do
    child.lua("_G.answer = nil require('straps-org.agenda').act(...)", name)
    T.eq({ name, { false, false } }, { name, child.lua("return _G.answer") })
  end
  T.eq({ true, true }, seen(101, 7, "make test"))
  child.lua("require('straps-org.actions').by_name.agent_allow.run = function() error('broken') end require('straps-org.agenda').act('agent_allow')")
  T.eq({ true, true }, seen(101, 7, "make test"))
  child.notices()
  child.lua("vim.cmd('only')")
  one("waiting", "{ request = { kind = 'question', title = 'Which one?', text = '', answerable = false } }")
  lanes()
  parts(child.lines()[at("⟦ you ⟧")], { "Which one?  ,mo answer" })
end)

test("a release at the end of the run is shown at the heading, in its fold and in the lanes", function()
  local function count()
    local out = 0
    for _, line in ipairs(child.screen()) do out = out + (line:find("released at the end", 1, true) and 1 or 0) end
    return out
  end
  for phase, wanted in pairs({ running = 1, waiting = 1, finished = 0, stopped = 0 }) do
    one(phase, "{ leaves = true }", { "text" })
    T.eq({ phase, wanted }, { phase, count() })
    child.keys("zM")
    settle()
    T.eq({ phase, wanted }, { phase, count() })
    lanes()
    child.lua("vim.cmd('only')")
    T.eq({ phase, wanted }, { phase, count() })
  end
  one("running")
  T.eq(0, count())
  begin(GONE, "{ lost = { session = 301, phase = 'running', leaves = true } }")
  lanes()
  T.eq(1, count())
end)

test("a long title shows only the four characters of its agent", function()
  local cinch = require("straps-org.cinch")
  local title = "Write the notes for the release of the next version and send them"
  local short = vim.trim(vim.fn.strcharpart(title, 0, 40))
  T.eq("7k2m", cinch.short_name(short .. " 7k2m", title))
  T.eq("7k2m", cinch.short_name(title .. " 7k2m", title))
  T.eq("“Write the no… 7k2m”", cinch.short_name(short .. " 7k2m", "Another title"))
  T.eq("“Write 7k2m”", cinch.short_name("Write 7k2m", title))
  T.eq("“日本語の見出… 7k2m”", cinch.short_name(("日本語の見出し"):rep(3) .. " 7k2m", "x"))
  T.eq("“longlonglonglongl…”", cinch.short_name(("long"):rep(30), title))
end)

test("the first minute of a run is drawn every few seconds", function()
  T.eq({ 5000, 5000, 60000, 1000, 30000, 60000 }, child.lua([=[local draw, out = require("straps-org.draw"), {}
    for index, seconds in ipairs({ 0, 59, 60, 119, 3630, false }) do out[index] = draw.wait_for(seconds or nil) end
    return out]=]))
  one("running", "{ seconds = 0 }", { "text" })
  child.lua("local draw = require('straps-org.draw') draw.FIRST_STEP = 60 draw.next_step()")
  settle()
  child.lua("_G.live.x.seconds = 14 vim.wait(150)")
  parts(row_with("Fix it"), { "at work 14s" })
  child.lua("vim.cmd('botright split')")
  lanes({ window = "current" })
  child.lua("_G.live.x.seconds = 23 vim.wait(150)")
  local count = 0
  for _, line in ipairs(child.screen()) do count = count + (line:find("at work 23s", 1, true) and 1 or 0) end
  T.eq(3, count)
  child.lua("vim.cmd('only') require('straps-org.draw').FIRST_STEP = 5000")
end)

test("a strap has the width asked for and keeps the figure whole, also with wide lines", function()
  for _, ambiwidth in ipairs({ "single", "double" }) do
    child.lua("vim.o.listchars, vim.o.fillchars = 'tab:> ', 'vert:|,fold:-' vim.o.ambiwidth = ...", ambiwidth)
    local wrong = child.lua([=[local strap, out = require("straps-org.strap"), {}
      local figure = { { "(", "Normal" }, { "•", "Normal" }, { "•", "Normal" }, { "•", "Normal" }, { "╱", "Normal" }, { "▀", "Normal" }, { ")", "Normal" } }
      for _, char in ipairs({ "═", "╌", "━" }) do
        for width = -1, 40 do
          local chunks, text = strap.band("Cinch", char, 0, width, 80, width % 2 == 0 and { "done", "done", "done" } or {}, figure), ""
          for _, chunk in ipairs(chunks) do text = text .. chunk[1] end
          if strap.width_of(chunks) ~= math.max(0, width) then out[#out + 1] = { char, width, strap.width_of(chunks) } end
          if width >= 24 and not text:find("(•••╱▀)", 1, true) then out[#out + 1] = { char, width, text } end
        end
      end
      return out]=])
    T.eq({ ambiwidth, {} }, { ambiwidth, wrong })
  end
  child.lua("vim.o.ambiwidth = 'single'")
end)

test("an agent that starts later brings the next drawing forward", function()
  begin({ ["work.org"] = { "* DOING Old", ":PROPERTIES:", ":ID: old", ":AGENT: Old 7k2m", ":END:", "* DOING New", ":PROPERTIES:", ":ID: new",
    ":AGENT: New 7k2m", ":END:" } }, "{ old = { session = 301, phase = 'running', seconds = 3600 }, new = { session = 302, phase = 'finished' } }")
  open()
  child.lua("require('straps-org.draw').FIRST_STEP = 60 _G.live.new.phase, _G.live.new.seconds = 'running', 0 _G.say('new', _G.live.new)")
  settle()
  child.lua("_G.live.new.seconds = 17 vim.wait(200)")
  parts(row_with("New"), { "at work 17s" })
  child.lua("require('straps-org.draw').FIRST_STEP = 5000")
end)

local function agent_heading(title, id) return { "* DOING " .. title, ":PROPERTIES:", ":ID: " .. id, ":AGENT: " .. title .. " 7k2m", ":END:" } end

local function crew(live)
  local lines = {}
  for _, name in ipairs({ "one", "two", "three" }) do vim.list_extend(lines, agent_heading(name:upper(), name)) end
  begin({ ["work.org"] = lines }, live)
  lanes()
  child.lua([=[_G.acted = {}
    _G.leave = function(id, session)
      _G.live[id] = nil
      require("straps-org.records").close(session)
      _G.say(id, nil)
    end
    require("straps-org.actions").by_name.agent_stop.run = function(ctx)
      table.insert(_G.acted, ctx.session or "heading")
      for id, now in pairs(vim.deepcopy(_G.live)) do if now.session == ctx.session then _G.leave(id, now.session) end end
    end]=])
end

local GONE_CREW = "{ lost = { session = 301, phase = 'running', seconds = 9 }, gone = { session = 302, phase = 'running', seconds = 8 }, "
  .. "one = { session = 303, phase = 'waiting', request = { kind = 'question', title = 'What?' } } }"

test("a key pressed twice on a row that disappears acts on one agent", function()
  for _, redraws in ipairs({ false, true }) do
    crew(GONE_CREW)
    child.keys("gg")
    at("its heading is gone")
    if redraws then
      child.keys(",ms")
      settle()
      T.eq(" At work  1", child.lua("return vim.api.nvim_get_current_line()"):sub(1, 11))
      child.keys(",ms")
    else
      child.keys(",ms,ms")
    end
    settle()
    local acted = child.lua("return _G.acted")
    T.eq({ redraws, "number", { acted[1] } }, { redraws, type(acted[1]), vim.fn.uniq(vim.deepcopy(acted)) })
    T.eq({ redraws, " At work  1" }, { redraws, child.lua("return vim.api.nvim_get_current_line()"):sub(1, 11) })
    child.notices()
    for _, name in ipairs({ "agent_stop", "agent_open", "agent_allow", "agent_deny", "agent_release", "next_state", "archive", "clock_out" }) do
      child.lua("require('straps-org.agenda').act(...)", name)
      local needed = name:find("^agent_[soad]") and "agent" or "heading"
      T.eq({ name, true }, { name, table.concat(child.notices()):find("no " .. needed .. " on this line", 1, true) ~= nil })
    end
    child.keys("<CR>")
    T.eq(true, table.concat(child.notices()):find("no heading on this line", 1, true) ~= nil)
    T.eq(acted, child.lua("return _G.acted"))
  end
end)

test("the cursor goes to a title when its row disappears", function()
  local function current_line() return child.lua("return vim.api.nvim_get_current_line()") end
  local two = "{ one = { session = 303, phase = 'waiting', request = { kind = 'question', title = 'What?' } }, "
    .. "two = { session = 304, phase = 'running', seconds = 9 } }"
  local function drop(id, session)
    child.lua([=[local id, session = ...
      local lines = vim.fn.readfile(_G.crew_file)
      for index = #lines, 1, -1 do if lines[index]:find(":ID: " .. id, 1, true) then table.remove(lines, index + 1) end end
      vim.fn.writefile(lines, _G.crew_file)
      require("straps-org.index").refresh()
      vim.wait(300)
      _G.leave(id, session)]=], id, session)
    settle()
  end
  for _, case in ipairs({ { "TWO", "two", 304, " Needs you" }, { "ONE", "one", 303, " At work" }, { "What?", "one", 303, " At work" } }) do
    crew(two)
    child.lua("_G.crew_file = require('straps-org.index').entries()[1].path")
    at(case[1])
    drop(case[2], case[3])
    T.eq({ case[1], case[4] }, { case[1], current_line():sub(1, #case[4]) })
  end
  crew(two)
  at("TWO")
  child.lua("_G.live.two = { session = 304, phase = 'finished' } _G.say('two', _G.live.two)")
  settle()
  T.eq(true, current_line():find("TWO", 1, true) ~= nil)
  crew(two)
  at("What?")
  child.lua("_G.live.one = { session = 303, phase = 'running', seconds = 1 } _G.say('one', _G.live.one)")
  settle()
  T.eq(true, current_line():find("ONE", 1, true) ~= nil)
  crew(two)
  at("TWO")
  child.keys("//ONE/<CR>")
  settle()
  T.eq({ false, " Needs you" }, { H.has("TWO"), current_line():sub(1, 10) })
  child.keys("/<C-u>+nothing<CR>")
  settle()
  T.eq(true, current_line():find("⟦ Agents ⟧", 1, true) ~= nil)
end)

test("the cursor does not go to another agent with the same title, nor to an agent from a title", function()
  begin({ ["work.org"] = vim.list_extend(agent_heading("Same", "one"), agent_heading("Same", "two")) },
    "{ one = { session = 303, phase = 'running', seconds = 9 }, two = { session = 304, phase = 'running', seconds = 8 } }")
  lanes()
  child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", at("Same"))
  child.lua("_G.live.one = nil require('straps-org.records').close(303)")
  settle()
  T.eq(true, child.lua("return vim.api.nvim_get_current_line()"):find("Same", 1, true) ~= nil)
  child.lua([=[local path = require("straps-org.index").entries()[1].path
    vim.fn.writefile(vim.list_slice(vim.fn.readfile(path), 6), path)
    require("straps-org.index").refresh()
    vim.wait(300)]=])
  settle()
  T.eq(" At work  1", child.lua("return vim.api.nvim_get_current_line()"):sub(1, 11))
  child.lua("_G.live.two = nil require('straps-org.records').close(304)")
  settle()
  T.eq(true, child.lua("return vim.api.nvim_get_current_line()"):find("^ Not in this Neovim") ~= nil or child.lua("return vim.api.nvim_get_current_line()"))
end)

test("the cursor goes from an answered request to the row of its agent", function()
  begin(GONE, "{ lost = { session = 301, phase = 'waiting', request = { kind = 'question', title = 'Which?' } }, "
    .. "here = { session = 303, phase = 'waiting', request = { kind = 'question', title = 'What?' } } }")
  lanes({ parts = { { type = "agents" }, { type = "tasks" } } })
  for id, texts in pairs({ lost = { "Which?", "its heading is gone" }, here = { "What?", "  at work" } }) do
    at(texts[1])
    child.lua("local id = ... _G.live[id].phase, _G.live[id].request = 'running', nil _G.live[id].seconds = 5 _G.say(id, _G.live[id])", id)
    settle()
    T.eq({ id, true }, { id, child.lua("return vim.api.nvim_get_current_line()"):find(texts[2], 1, true) ~= nil })
    local line = child.lua("return vim.api.nvim_win_get_cursor(0)[1]")
    T.eq({ id, true }, { id, line < at("⟦ Tasks ⟧") })
  end
end)

test("the title and the empty view hold the cursor when agents appear", function()
  begin({ ["work.org"] = { "* TODO Fix" } }, "{}")
  for _, text in ipairs({ "⟦ Agents ⟧", "no agent is at work" }) do
    child.lua("for _, record in ipairs(require('straps-org.records').all()) do require('straps-org.records').close(record.session) end")
    lanes()
    at(text)
    child.notices()
    child.keys(",ms")
    T.eq({ text, true }, { text, table.concat(child.notices()):find("no agent on this line", 1, true) ~= nil })
    child.lua([=[_G.live = { lost = { session = 390 + #..., phase = "running", seconds = 1 } }
      require("straps-org.records").open({ session = 390 + #..., id = "lost", name = "Lost 7k2m", file = vim.fn.getcwd() .. "/x.org", phase = "running" })
      _G.say("lost", _G.live.lost)]=], text)
    settle()
    T.eq({ text, true }, { text, H.has("its heading is gone") })
    T.eq({ text, true }, { text, child.lua("return vim.api.nvim_get_current_line()"):find("⟦ Agents ⟧", 1, true) ~= nil })
  end
end)

local function fast_steps()
  child.lua([=[local draw = require("straps-org.draw")
    draw.FIRST_STEP, _G.steps, _G.old_step = 60, 0, _G.old_step or draw.next_step
    draw.next_step = function() _G.steps = _G.steps + 1 return _G.old_step() end]=])
end

local function slow_steps() child.lua("local draw = require('straps-org.draw') draw.FIRST_STEP, draw.next_step = 5000, _G.old_step or draw.next_step") end

test("the time goes on when the heading comes back into the window", function()
  local ways = {
    enew = { "vim.cmd('enew')", "vim.cmd('buffer ' .. _G.org)" },
    edit = { "vim.cmd('edit ' .. vim.fn.tempname() .. '.org')", "vim.cmd('buffer ' .. _G.org)" },
    alternate = { "vim.cmd('edit ' .. vim.fn.tempname())", "vim.api.nvim_input('<C-^>')" },
    split = { "vim.cmd('split | enew | only')", "vim.cmd('sbuffer ' .. _G.org)" },
    tab = { "vim.cmd('tabnew')", "vim.cmd('tabclose')" },
    ["other tab"] = { "vim.cmd('tabnew')", "vim.cmd('tabnew | buffer ' .. _G.org)" },
  }
  for name, way in pairs(ways) do
    for _, has_event in ipairs({ false, true }) do
      one("running", "{ seconds = 1 }", { "text" })
      child.lua("_G.org = vim.api.nvim_get_current_buf()")
      fast_steps()
      child.lua("require('straps-org.draw').next_step()")
      child.lua(way[1])
      child.lua("vim.wait(200)")
      T.eq({ name, false }, { name, child.lua("return require('straps-org.draw').keeps_time()") })
      local steps = child.lua("return _G.steps")
      if has_event then child.lua("_G.say('x', _G.live.x)") end
      child.lua("vim.wait(200)")
      T.eq({ name, steps }, { name, child.lua("return _G.steps") })
      child.lua("_G.live.x.seconds = 7")
      child.lua(way[2])
      child.lua("vim.wait(100)")
      parts(row_with("Fix it"), { "at work 7s" })
      child.lua("_G.live.x.seconds = 9 vim.wait(200)")
      T.eq({ name, has_event, true }, { name, has_event, (row_with("Fix it") or ""):find("at work 9s", 1, true) ~= nil })
      child.lua("vim.cmd('silent! tabonly')")
      slow_steps()
    end
  end
end)

local function rests_and_goes_on()
  begin(GONE, "{ lost = { session = 301, phase = 'running', seconds = 1 } }")
  local function shown() return table.concat(child.screen(), "\n") end
  lanes()
  child.lua([=[_G.renders = 0
    require("straps-org.draw").FIRST_STEP = 60
    _G.old_all = _G.old_all or require("straps-org.records").all
    require("straps-org.records").all = function() _G.renders = _G.renders + 1 return _G.old_all() end
    require("straps-org.agenda").refresh()
    vim.wait(300)]=])
  T.eq(true, child.lua("return _G.renders") > 3)
  child.lua("vim.cmd('tabnew') vim.wait(150) _G.renders = 0 vim.wait(300)")
  T.eq(0, child.lua("return _G.renders"))
  child.lua("_G.live.lost.seconds = 23 vim.cmd('tabclose') vim.wait(200)")
  T.eq(true, H.has("at work 23s"))
  child.lua("_G.live.lost.seconds = 24 vim.wait(200)")
  T.eq(true, shown():find("at work 24s", 1, true) ~= nil)
  child.lua("vim.cmd('botright split | enew | tabnew') vim.wait(200) _G.live.lost.seconds = 31 vim.cmd('tabclose') vim.wait(200)")
  T.eq(true, shown():find("at work 31s", 1, true) ~= nil)
  child.lua("require('straps-org.draw').FIRST_STEP = 5000 require('straps-org.agenda').refresh()")
  child.lua("vim.cmd('tabnew') vim.wait(50) _G.live.lost.seconds = 45 _G.say('lost', _G.live.lost) vim.wait(50) vim.cmd('tabclose') vim.wait(100)")
  T.eq(true, shown():find("at work 45s", 1, true) ~= nil)
end

test("the agents view rests in another tab and goes on at the return", function()
  local ok, err = pcall(rests_and_goes_on)
  child.lua("require('straps-org.records').all = _G.old_all or require('straps-org.records').all require('straps-org.draw').FIRST_STEP = 5000")
  if not ok then error(err, 0) end
end)

test("no timer draws while a question waits", function()
  one("running", "{ seconds = 1 }", { "text" })
  local drawn = child.lua([=[local draw, count, old, mode = require("straps-org.draw"), 0, vim.cmd, vim.api.nvim_get_mode
    vim.cmd = setmetatable({}, { __index = old, __call = function(_, text) if text == "redraw" then count = count + 1 end return old(text) end })
    draw.next_step()
    local free = count
    vim.api.nvim_get_mode = function() return { mode = "r?", blocking = false } end
    draw.next_step()
    vim.cmd, vim.api.nvim_get_mode = old, mode
    return { free, count }]=])
  T.eq({ 1, 1 }, drawn)
end)

test("a longer time never makes a heading wrap", function()
  for width = 40, 100 do
    local title = "Write the chapter about the parser"
    local lines = agent_heading(width % 3 == 0 and title .. " and the tables of all the books" or title, "x")
    lines[1] = lines[1] .. (width % 2 == 0 and "  :work:" or "")
    begin({ ["work.org"] = lines }, "{ x = { session = 101, phase = 'running', seconds = 9 } }")
    open()
    child.lua("vim.o.columns = ...", width)
    settle()
    local rows
    for _, seconds in ipairs({ 9, 10, 59, 60, 3540, 3600, 80000 }) do
      child.lua("_G.live.x.seconds = ... _G.say('x', _G.live.x)", seconds)
      settle()
      local now = child.lua("return vim.api.nvim_win_text_height(0, { start_row = 0, end_row = 0 }).all")
      rows = rows or now
      T.eq({ width, seconds, rows }, { width, seconds, now })
    end
  end
end)

local ROWS_OF_REQUEST = { "◆ Run", "│ one", "│ two", "⟦ you ⟧" }

local function stands_whole(heading)
  local screen, at = child.screen(), nil
  for index, line in ipairs(screen) do if not at and line:find(heading, 1, true) then at = index end end
  if not at then return "no heading" end
  while screen[at + 1] and not screen[at + 1]:find(ROWS_OF_REQUEST[1], 1, true) do at = at + 1 end
  for index, text in ipairs(ROWS_OF_REQUEST) do if not (screen[at + index] or ""):find(text, 1, true) then return "no " .. text end end
  return true
end

test("a request stands whole below its heading, whatever comes before and after it", function()
  local live = "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo", "{ title = 'Run' }") .. ") }"
  local drawer = { ":PROPERTIES:", ":ID: x", ":AGENT: Fix it 7k2m", ":END:" }
  local cases = {
    ["last in the file"] = { {}, {} },
    ["before a heading"] = { {}, { "* Next", "text" } },
    ["before a closed heading"] = { {}, { "* Next", "text" }, "vim.cmd('normal! Gzcgg')" },
    ["before a table"] = { {}, { "| a | b |", "| c | d |" } },
    ["before a logbook"] = { {}, { ":LOGBOOK:", "- Note", ":END:", "text" } },
    ["after a planning line"] = { { "SCHEDULED: <2026-01-02 Fri 10:00 +1w> DEADLINE: <2026-02-03 Tue 11:00>" }, { "text" } },
  }
  for name, case in pairs(cases) do
    for _, width in ipairs({ 105, 50, 38 }) do
      begin({ ["work.org"] = vim.iter({ "* DOING Fix it", case[1], drawer, case[2] }):flatten():totable() }, live)
      child.lua("vim.o.columns = ...", width)
      open()
      quick()
      child.lua(case[3] or "")
      settle()
      T.eq({ name, width, true, { true, true } }, { name, width, stands_whole("Fix it"), seen(101, 7, "one\ntwo") })
      T.eq({ name, width, width == 38 }, { name, width, H.shown(":AGENT:") })
      child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", #case[1] + 3)
      settle()
      T.eq({ name, width, true, true, { true, true } }, { name, width, H.shown(":AGENT:"), stands_whole("Fix it"), seen(101, 7, "one\ntwo") })
    end
  end
end)

test("a closed heading above hides the request of a heading below it", function()
  begin({ ["work.org"] = { "* Top", "** DOING Fix it", ":PROPERTIES:", ":ID: x", ":AGENT: Fix it 7k2m", ":END:", "* Next" } },
    "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo") .. ") }")
  open()
  quick()
  T.eq({ true, { true, true } }, { H.shown("◆ Run"), seen(101, 7, "one\ntwo") })
  child.keys("ggzc")
  settle()
  T.eq({ false, true, { false, false } }, { H.shown("◆ Run"), H.shown("Next"), seen(101, 7, "one\ntwo") })
  child.keys("zo")
  settle()
  T.eq({ true, { true, true } }, { H.shown("◆ Run"), seen(101, 7, "one\ntwo") })
end)

test("a narrow window shows the lower corner at the last line of the drawer wherever the cursor is", function()
  begin({ ["work.org"] = { "* DOING Fix it", ":PROPERTIES:", ":ID: x", ":AGENT: Fix it 7k2m", ":END:", "* Next" } },
    "{ x = { session = 101, phase = 'running', seconds = 5 } }")
  child.lua("vim.o.columns = 44")
  open()
  quick()
  for _, row in ipairs({ 1, 3, 6, 5 }) do
    child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", row)
    settle()
    T.eq({ row, true, 1 }, { row, H.shown("╚   :END:"), select(2, table.concat(child.screen(), "\n"):gsub("╚", "")) })
  end
end)

test("a new time of an agent moves no line and stands in its place in every window", function()
  local forms = {
    ["one row"] = { 100, "Agent" }, closed = { 100, "Agent", "vim.cmd('normal! zM')" }, narrow = { 36, "Agent" },
    ["two rows"] = { 100, "Agent " .. ("word "):rep(16) .. "end" }, ["three rows"] = { 60, "Agent " .. ("word "):rep(22) .. "end" },
  }
  for name, form in pairs(forms) do
    local lines, live = {}, {}
    for index = 1, 30 do
      local id = "a" .. index
      vim.list_extend(lines, index % 3 ~= 0 and { "* TODO Next", "text", "text" } or agent_heading(form[2], id))
      if index % 3 == 0 then live[#live + 1] = ("%s = { session = %d, phase = 'running', seconds = 5 }"):format(id, 200 + index) end
    end
    begin({ ["work.org"] = lines }, "{ " .. table.concat(live, ", ") .. " }")
    child.lua("vim.o.scrolloff, vim.o.columns, vim.o.lines = 10, ..., 40", form[1])
    open()
    quick()
    child.lua("vim.cmd('silent! only | split | split | resize 8') " .. (form[3] or ""))
    for step, seconds in ipairs({ 6, 12, 75, 3700, 9, 200, 59, 61, 36000, 7 }) do
      for _ = 1, 3 do
        child.keys((40 + step) .. "Gzz" .. ({ "<C-e>", "3<C-e>", "<C-y>", "2<C-y>" })[step % 4 + 1])
        child.keys("<C-w>w")
      end
      settle()
      local function views() return child.lua("return vim.tbl_map(function(win) return vim.fn.line('w0', win) end, vim.api.nvim_tabpage_list_wins(0))") end
      local before = views()
      child.lua("for _, now in pairs(_G.live) do now.seconds = ... end require('straps-org.draw').next_step()", seconds)
      settle()
      T.eq({ name, step, before }, { name, step, views() })
      local shown, at_work = child.screen(), 0
      child.lua("vim.cmd('redraw!')")
      T.eq({ name, step, child.screen() }, { name, step, shown })
      local wanted = "at work " .. require("straps-org.cinch").duration(seconds)
      for _, line in ipairs(shown) do
        local at = select(2, line:find("at work ", 1, true))
        if at then
          at_work = at_work + 1
          T.eq({ name, wanted }, { name, "at work " .. line:sub(at + 1):match("^%w+") })
          if name == "narrow" then T.eq(wanted, vim.trim(line)) end
        end
      end
      T.eq({ name, step, true }, { name, step, at_work > 0 })
    end
  end
  child.lua("vim.o.scrolloff = 0")
end)

test("a new time in the agents view moves no line, and a new state is written into the text", function()
  local lines, live = {}, {}
  for index = 1, 30 do
    vim.list_extend(lines, agent_heading("Agent " .. index, "a" .. index))
    live[index] = ("a%d = { session = %d, phase = 'running', seconds = 5 }"):format(index, 200 + index)
  end
  begin({ ["work.org"] = lines }, "{ " .. table.concat(live, ", ") .. " }")
  lanes()
  child.lua("vim.o.scrolloff, vim.o.columns, vim.o.lines = 10, 100, 40")
  child.lua("vim.cmd('silent! only | split | resize 8')")
  settle()
  local rows = child.lua("return vim.fn.line('$')")
  for step, seconds in ipairs({ 6, 12, 75, 3700, 9, 200, 59, 61, 36000, 7 }) do
    child.keys((rows - 3 - step % 4) .. "Gzz" .. ({ "<C-e>", "3<C-e>" })[step % 2 + 1])
    settle()
    local function top() return child.lua("return { vim.fn.line('w0'), vim.fn.line('.') }") end
    local before = top()
    child.lua("for _, now in pairs(_G.live) do now.seconds = ... end require('straps-org.agenda').next_step()", seconds)
    settle()
    T.eq({ step, before }, { step, top() })
    local shown, at_work = child.screen(), 0
    child.lua("vim.cmd('redraw!')")
    T.eq({ step, child.screen() }, { step, shown })
    for _, line in ipairs(shown) do
      if line:find("● Agent", 1, true) then
        at_work = at_work + 1
        T.eq({ step, "at work " .. require("straps-org.cinch").duration(seconds) }, { step, line:match("at work %w+") })
      end
    end
    T.eq({ step, true }, { step, at_work > 0 })
  end
  child.lua("_G.live.a30.phase = 'failed' require('straps-org.agenda').next_step()")
  settle()
  local text = table.concat(child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "\n")
  T.eq({ true, false }, { text:find("failed", 1, true) ~= nil, text:find("at work 36000", 1, true) ~= nil })
  child.lua("vim.o.scrolloff = 0")
end)

test("more tokens and a new time give the same screen as a new drawing", function()
  for _, case in ipairs({ { 100, 40, 80, 4 }, { 60, 60, 110, 5 }, { 36, 5, 40, 7 } }) do
    for size = case[2], case[3], case[4] do
      one("running", "{ seconds = 5, usage = { requests = 1, input = 5, output = 0 } }", { "text" })
      child.lua([[local width, text = ... vim.o.lines, vim.o.columns = 30, width vim.api.nvim_buf_set_lines(0, 0, 1, false, { "before", "before", "* DOING " .. text })]],
        case[1], ("word "):rep(math.ceil(size / 5)):sub(1, size - 1) .. "x")
      settle()
      for _, height in ipairs({ 20, 3, 4 }) do
        child.lua("vim.cmd('silent! only | split | resize ' .. ...)", height)
        settle()
        for step, usage in ipairs({ { 1234567, 75 }, { 5, 6 }, { 12345, 3700 } }) do
          child.lua("_G.live.x.usage.input, _G.live.x.seconds = ... _G.say('x', _G.live.x)", usage[1], usage[2])
          settle()
          local shown = child.screen()
          child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do local draw = require('straps-org.draw') draw.reset(win) draw.refresh(win) end vim.cmd('redraw!')")
          settle()
          T.eq({ case[1], size, height, step, child.screen() }, { case[1], size, height, step, shown })
        end
      end
      child.lua("vim.cmd('silent! only')")
    end
  end
end)

local function indented(pad, trail, after)
  local lines = agent_heading("Fix it", "x")
  for index = 2, #lines do if lines[index]:find("^:") then lines[index] = pad .. lines[index] .. (lines[index]:find(":END:") and trail or "") end end
  vim.list_extend(lines, after or { "after", "* Next" })
  begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo") .. ") }")
  open()
  quick()
end

local function rows_of_request()
  local out, shown = {}, child.screen()
  for index, line in ipairs(shown) do
    if line:find("◆ Run", 1, true) then
      for count = 0, 4 do out[count + 1] = shown[index + count] or "" end
    end
  end
  return out, shown
end

test("the rows of a request stand below each other whatever indents a wrapped line", function()
  local cases = {}
  for _, pad in ipairs({ "", "  ", "\t", "   \t", "\t\t\t" }) do
    for _, option in ipairs({ "", "breakindentopt=shift:4", "breakindentopt=column:9", "breakindentopt=shift:-1", "breakindentopt=shift:9,min:65",
      "list listchars=eol:$", "list listchars=eol:$,tab:>-", "nobreakindent" }) do cases[#cases + 1] = { pad, option } end
  end
  for _, case in ipairs(cases) do
    for _, trail in ipairs({ "", (" "):rep(150) }) do
      indented(case[1], trail)
      child.lua("vim.o.columns = 90 if ... ~= '' then vim.cmd('setlocal ' .. ...) end", case[2])
      settle()
      for _, key in ipairs({ "gg", "/END<CR>" }) do
        child.keys(key)
        settle()
        local name, rows, shown = { case[1], case[2], #trail, key }, rows_of_request()
        T.eq({ name, { true, true } }, { name, seen(101, 7, "one\ntwo") })
        local at = {}
        for index, sign in ipairs({ "◆ Run", "│ one", "│ two", "⟦ you" }) do
          local from = (rows[index] or ""):find(sign, 1, true)
          at[index] = from and vim.fn.strdisplaywidth(rows[index]:sub(1, from - 1)) or index
        end
        T.eq({ name, at[1], at[1], at[1], at[1] }, { name, unpack(at) })
        T.eq({ name, true, false }, { name, rows[4]:find("deny", 1, true) ~= nil, rows[5]:gsub("[%s║╚]", "") == "$" })
        T.eq({ name, 1 }, { name, #vim.tbl_filter(function(line) return line:find("╚", 1, true) ~= nil end, shown) })
      end
    end
  end
  no_problems()
end)

test("a new option for wrapped lines lays the rows of a request again", function()
  indented("", "")
  child.lua("vim.cmd('setlocal breakindentopt=shift:4')")
  settle()
  T.eq({ true, true }, seen(101, 7, "one\ntwo"))
  child.lua("vim.cmd('setlocal list listchars=eol:$')")
  settle()
  local rows = rows_of_request()
  T.eq({ true, false }, { rows[4]:find("$", 1, true) ~= nil, rows[5]:gsub("[%s║╚]", "") == "$" })
end)

test("a very wide indentation leaves twenty columns for the rows of a request", function()
  indented("", "")
  child.lua("vim.cmd('setlocal breakindentopt=shift:99')")
  settle()
  local rows, at = rows_of_request(), {}
  for index, sign in ipairs({ "◆ Run", "│ one", "│ two", "⟦" }) do
    at[index] = vim.fn.strdisplaywidth(rows[index]:sub(1, (rows[index]:find(sign, 1, true) or 1) - 1))
  end
  local left = child.lua("return vim.o.columns - 20")
  T.eq({ { left, left, left, left }, { false, true } }, { at, seen(101, 7, "one\ntwo") })
end)

test("the lower corner stands at the last row of a request below a drawer line with many blanks", function()
  for _, trail in ipairs({ "", (" "):rep(150) }) do
    indented("  ", trail, { "* Next" })
    for _, key in ipairs({ "gg", "/END<CR>" }) do
      child.keys(key)
      settle()
      local corners = vim.tbl_filter(function(line) return line:find("╚", 1, true) ~= nil end, child.screen())
      T.eq({ #trail, key, 1, true }, { #trail, key, #corners, corners[1]:find("deny", 1, true) ~= nil })
    end
  end
end)

test("the border of a table above an indented drawer stands below the table", function()
  indented("", "", { "| a | b |", "| 1 | 2 |", "  :LOGBOOK:", "  - Note", "  :END:", "after" })
  local top, bottom = row_with("┌───┬───┐"), row_with("└───┴───┘")
  T.eq({ true, vim.fn.strdisplaywidth(top) }, { bottom ~= nil, vim.fn.strdisplaywidth(bottom) })
end)

test("a request is not drawn while a closed fold holds its heading", function()
  local lines = vim.list_extend(agent_heading("One", "a"), agent_heading("Two", "x"))
  table.insert(lines, "after")
  begin({ ["work.org"] = lines }, "{ a = { session = 102, phase = 'running', seconds = 5 }, " ..
    "x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one") .. ") }")
  open()
  quick()
  T.eq({ true, { true, true } }, { row_with("◆ Run") ~= nil, seen(101, 7, "one") })
  local two = at("* DOING Two")
  child.lua("vim.wo.foldmethod = 'manual' vim.cmd('normal! zE') vim.cmd('1,' .. ... .. 'fold') vim.cmd('normal! gg')", two)
  settle()
  T.eq({ two, -1 }, { child.lua("return vim.fn.foldclosedend(1)"), child.lua("return vim.fn.foldclosed(...)", two + 1) })
  T.eq({ false, { false, false } }, { row_with("◆ Run") ~= nil, seen(101, 7, "one") })
  child.keys("zo")
  settle()
  T.eq({ true, { true, true } }, { row_with("◆ Run") ~= nil, seen(101, 7, "one") })
end)

test("a request that ends far above the window leaves no rows below a planning line", function()
  for _, planning in ipairs({ { "SCHEDULED: <2026-01-02 Fri>" }, {} }) do
    local lines = vim.list_extend({ "* DOING Fix it" }, planning)
    vim.list_extend(lines, { ":PROPERTIES:", ":ID: x", ":AGENT: Fix it 7k2m" })
    for index = 1, 30 do lines[#lines + 1] = (":P%d: v"):format(index) end
    lines[#lines + 1] = ":END:"
    local last = #lines
    for index = 1, 60 do lines[#lines + 1] = "text " .. index end
    begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one") .. ") }")
    open("work.org", last)
    quick()
    child.keys("zt")
    settle()
    T.eq({ #planning, true }, { #planning, row_with("◆ Run a command") ~= nil })
    child.lua("_G.live.x.request = { kind = 'permission', id = 8, title = 'Second', text = 'two', answerable = true } _G.say('x', _G.live.x)")
    settle()
    T.eq({ #planning, true, { true, true } }, { #planning, row_with("◆ Second") ~= nil, seen(101, 8, "two") })
    child.lua("_G.live.x.request, _G.live.x.phase = nil, 'running' _G.say('x', _G.live.x)")
    settle()
    T.eq({ #planning, false }, { #planning, row_with("⟦ you ⟧") ~= nil })
  end
end)

test("a refresh asks Neovim once for a new drawing, however many agents wait", function()
  local lines, live = {}, {}
  for index = 1, 12 do
    vim.list_extend(lines, agent_heading("Agent " .. index, "a" .. index))
    live[index] = ("a%d = vim.tbl_extend('force', { session = %d, phase = %q, seconds = 5 }, %s)"):format(index, 200 + index,
      index % 2 == 0 and "waiting" or "running", index % 2 == 0 and permission("one") or "{}")
  end
  begin({ ["work.org"] = lines }, "{ " .. table.concat(live, ", ") .. " }")
  open()
  child.lua([=[_G.calls, _G.old_redraw = 0, _G.old_redraw or vim.api.nvim__redraw
    vim.api.nvim__redraw = function(options) if options.range then _G.calls = _G.calls + 1 end return _G.old_redraw(options) end]=])
  local counts = child.lua([=[local draw, out = require("straps-org.draw"), {}
    draw.reset(vim.api.nvim_get_current_win()) draw.refresh(0) out[1] = _G.calls
    for _, now in pairs(_G.live) do now.seconds = 9 end
    _G.calls = 0 draw.next_step() out[2] = _G.calls
    _G.calls = 0 draw.refresh(0) out[3] = _G.calls
    vim.api.nvim__redraw = _G.old_redraw
    return out]=])
  T.eq({ 1, 1, 0 }, counts)
  settle()
  T.eq({ true, true }, { row_with("at work 9s") ~= nil, row_with("◆ Run") ~= nil })
end)

test("a gauge that changes only its color is drawn again in the agents view", function()
  begin({ ["work.org"] = agent_heading("Agent", "x") },
    "{ x = { session = 101, phase = 'running', seconds = 5, usage = { requests = 1, input = 5, output = 5 } } }")
  child.lua("require('straps-org.limits').spend(101, 80000)")
  lanes()
  local function color()
    return child.lua([=[for row = 1, vim.o.lines do
      for col = 1, vim.o.columns do
        if vim.fn.screenstring(row, col) == "∘" and vim.fn.screenstring(row, col + 1) == "●" then
          return vim.api.nvim__inspect_cell(1, row - 1, col)[2].foreground
        end
      end
    end]=])
  end
  local before = color()
  child.lua("require('straps-org.limits').spend(101, 2000) require('straps-org.agenda').next_step()")
  settle()
  T.eq({ true, child.lua("return vim.api.nvim_get_hl(0, { name = 'StrapsOrgLate', link = false }).fg") }, { before ~= nil and before ~= color(), color() })
end)

test("a step of the time in the agenda writes a new state into the text", function()
  begin({ ["work.org"] = agent_heading("Agent", "x") }, "{ x = { session = 201, phase = 'running', seconds = 5 } }")
  lanes({ parts = { { type = "tasks" } } })
  child.lua("_G.live.x.seconds = 8 require('straps-org.agenda').next_step()")
  settle()
  T.eq({ false, true }, { H.has("at work 8s"), table.concat(child.screen(), "\n"):find("at work 8s", 1, true) ~= nil })
  child.lua("_G.live.x.phase = 'stopped' require('straps-org.agenda').next_step()")
  settle()
  T.eq({ true, false }, { H.has("stopped"), H.has("at work") })
end)

test("a new time of an agent below a low window leaves the lines of the window where they are", function()
  local lines = {}
  for index = 1, 12 do vim.list_extend(lines, index % 2 == 0 and { "* TODO Next", "text", "text" } or agent_heading("Agent", "a" .. index)) end
  local live = {}
  for index = 1, 11, 2 do live[#live + 1] = ("a%d = { session = %d, phase = 'running', seconds = 5 }"):format(index, 200 + index) end
  begin({ ["work.org"] = lines }, "{ " .. table.concat(live, ", ") .. " }")
  child.lua("vim.o.scrolloff = 10")
  open()
  quick()
  child.lua("vim.cmd('split | resize 8')")
  for step = 1, 40 do
    child.lua("local row, key = ... vim.api.nvim_win_set_cursor(0, { row, 0 }) vim.cmd('normal! ' .. key)", step % 20 + 12, ({ "\5", "3\5", "\25", "2\25" })[step % 4 + 1])
    settle()
    local top = child.lua("return vim.fn.line('w0')")
    child.lua("_G.live.a11.seconds = ... _G.say('a11', _G.live.a11)", step + 5)
    settle()
    T.eq({ step, top }, { step, child.lua("return vim.fn.line('w0')") })
  end
  child.lua("vim.o.scrolloff = 0")
end)

test("a request that is cut by the lower edge of a window follows its agent", function()
  one("waiting", permission("one\ntwo\nthree\nfour"), { "text" })
  child.lua("vim.cmd('split') vim.fn.winrestview({ topline = 3, lnum = 3 }) vim.cmd('resize 6')")
  for _, name in ipairs({ "First", "Second", "Third" }) do
    child.lua("_G.live.x.request.title = ... _G.say('x', _G.live.x)", name)
    settle()
    local line = child.screen()[4]
    T.eq({ name, true }, { name, line:find("◆ " .. name, 1, true) ~= nil or line })
  end
end)

local function row_of(text)
  for index, line in ipairs(child.screen()) do if line:find(text, 1, true) then return index end end
end

test("the rail of a whole subtree takes the colour of the new phase of its agent", function()
  one("running", nil, { "text", "** Child", "child text", "*** Below", "more text" })
  local function colours()
    return child.lua("return vim.tbl_map(function(row) return vim.fn.screenattr(row, 2) end, { ... })", row_of("Child"), row_of("child text"), row_of("Below"), row_of("more text"))
  end
  local before = colours()
  child.lua("_G.live.x.phase = 'away' _G.say('x', _G.live.x)")
  settle()
  local after = colours()
  child.lua("vim.cmd('redraw!')")
  T.eq(colours(), after)
  for index, colour in ipairs(after) do T.eq({ index, true }, { index, colour ~= before[index] }) end
end)

test("a request follows its agent when the drawer has a planning line above it", function()
  begin({ ["work.org"] = { "* DOING Fix it", "SCHEDULED: <2026-01-02 Fri>", ":PROPERTIES:", ":ID: x", ":AGENT: Fix it 7k2m", ":END:", "text" } },
    "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one") .. ") }")
  open()
  quick()
  for _, title in ipairs({ "First", "Second" }) do
    child.lua("_G.live.x.request.title = ... _G.say('x', _G.live.x)", title)
    settle()
    T.eq({ title, true }, { title, H.shown("◆ " .. title) })
  end
  child.lua("_G.live.x.phase, _G.live.x.request = 'running', nil _G.say('x', _G.live.x)")
  settle()
  T.eq({ false, false }, { H.shown("◆ Second"), H.shown("⟦ you ⟧") })
end)

test("a request stays below the drawer while the cursor is in it and while its last line changes", function()
  one("waiting", permission("one\ntwo"), { "text" })
  quick()
  local wanted = { ["1"] = false, ["3"] = true, ["5"] = true, ["6"] = false }
  for _, row in ipairs({ 1, 5, 6, 3, 1, 5, 3, 6 }) do
    child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", row)
    settle()
    local first, answer = row_of("◆ Run"), row_of("⟦ you ⟧")
    T.eq({ row, wanted[tostring(row)], 3, { true, true } }, { row, H.shown("   :END:"), answer - first, seen(101, 7, "one\ntwo") })
    T.eq({ row, answer + 1 }, { row, row_of(" text") })
  end
  child.lua("vim.api.nvim_win_set_cursor(0, { 5, 0 })")
  child.keys("i")
  settle()
  T.eq({ true, true }, { H.shown("   :END:"), seen(101, 7, "one\ntwo")[1] })
  child.keys("<Esc>j")
  settle()
  T.eq({ false, true }, { H.shown("   :END:"), seen(101, 7, "one\ntwo")[1] })
end)

test("the rail ends at the last row of a request at the end of the file", function()
  one("waiting", permission("one\ntwo"))
  quick()
  for _, row in ipairs({ 1, 3 }) do
    child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", row)
    settle()
    local corners = {}
    for index, line in ipairs(child.screen()) do if line:find("╚", 1, true) then corners[#corners + 1] = index end end
    T.eq({ row, { row_of("⟦ you ⟧") } }, { row, corners })
  end
end)

test("a request stands whole with 'nowrap' and with 'showbreak'", function()
  for _, option in ipairs({ "nowrap", "showbreak=>>" }) do
    for _, width in ipairs({ 100, 38 }) do
      one("waiting", permission("one\ntwo"), { "text" })
      child.lua("vim.o.columns = ...", width)
      quick()
      child.lua("vim.cmd('setlocal ' .. ...)", option)
      settle()
      T.eq({ option, width, true, { true, true } }, { option, width, stands_whole("Fix it"), seen(101, 7, "one\ntwo") })
      child.lua("vim.cmd('setlocal wrap showbreak=')")
    end
  end
end)

test("no row is empty below the answers of a request in any narrow window", function()
  one("waiting", permission("one"), { "text" })
  for width = 24, 39 do
    child.lua("vim.o.columns = ...", width)
    settle()
    local drawer = row_of(":PROPERTIES:")
    T.eq({ width, true }, { width, drawer and vim.trim(child.screen()[drawer - 1]) ~= "" })
  end
end)

test("a request that is cut by the lower edge shows its new title when the drawer is open", function()
  local lines = {}
  for index = 1, 30 do lines[index] = "before" end
  vim.list_extend(lines, agent_heading("Fix it", "x"))
  lines[#lines + 1] = "* Next"
  for _ = 1, 30 do lines[#lines + 1] = "after" end
  begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission(("row\n"):rep(6)) .. ") }")
  open()
  quick()
  child.lua("vim.cmd('split')")
  for top = 10, 30 do
    child.lua("for _ = 1, 2 do vim.fn.winrestview({ topline = ..., lnum = 32, col = 0 }) vim.cmd('redraw! | wincmd w') end", top)
    settle()
    for _, title in ipairs({ "First", "Second" }) do
      child.lua("_G.live.x.request.title = ... _G.say('x', _G.live.x)", title)
      settle()
      local shown = child.screen()
      child.lua("vim.cmd('redraw!')")
      T.eq({ top, title, child.screen() }, { top, title, shown })
    end
  end
end)

test("an agent that goes on shows its time at a heading that the lower edge of narrow windows cuts", function()
  local lines = {}
  for index = 1, 12 do lines[index] = "before" end
  vim.list_extend(lines, agent_heading("Fix it", "x"))
  vim.list_extend(lines, { "* Next", "text", "text", "text", "text", "text", "text", "text" })
  begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'running', seconds = 5 }, {}) }")
  child.lua("vim.o.columns, vim.o.lines = 36, 30")
  open()
  child.lua("vim.cmd('silent! only | split | split')")
  for height = 3, 8 do
    child.lua("for _ = 1, 3 do vim.cmd('resize ' .. ...) vim.fn.winrestview({ topline = 11, lnum = 11 }) vim.cmd('redraw | wincmd w') end", height)
    settle()
    for step, phase in ipairs({ "waiting", "running", "waiting", "running" }) do
      child.lua("local step, phase = ... _G.live.x.seconds, _G.live.x.phase = step + 5, phase " ..
        "_G.live.x.request = phase == 'waiting' and { kind = 'permission', id = step, title = 'Run', text = 'one\\ntwo', answerable = true } or nil " ..
        "_G.say('x', _G.live.x)", step, phase)
      settle()
      local shown = child.screen()
      child.lua("vim.cmd('redraw!')")
      T.eq({ height, step, child.screen() }, { height, step, shown })
    end
  end
  child.lua("vim.cmd('silent! only')")
end)

test("a heading that opens in a low narrow window shows the word of its agent", function()
  begin({ ["work.org"] = vim.iter({ "before", "before", "before", agent_heading("Fix it", "x"), "text" }):flatten():totable() },
    "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo\nthree\nfour") .. ") }")
  child.lua("vim.o.columns = 34")
  open()
  quick()
  child.lua("vim.cmd('normal! 4Gzcgg') vim.cmd('split | resize 7')")
  settle()
  T.eq({ true, true }, { child.screen()[4]:find("⟦ Fix it", 1, true) ~= nil, child.screen()[5]:find("◆", 1, true) == nil })
  child.keys("zR")
  settle()
  T.eq(true, child.screen()[5]:find("needs you", 1, true) ~= nil or child.screen()[5])
end)

test("the screen shows each line once and in order after every event", function()
  local lines, live, count = {}, {}, 0
  local function token() count = count + 1 return ("t%d."):format(count) end
  for index = 1, 8 do
    local id = "a" .. index
    local heading = agent_heading("Agent", id)
    heading[1] = "* DOING " .. token() .. " Agent"
    vim.list_extend(lines, heading)
    live[index] = ("%s = { session = %d, phase = 'running', seconds = 5 }"):format(id, 200 + index)
    for row = 1, index * 3 % 6 do lines[#lines + 1] = token() .. (" word"):rep(row == 3 and 40 or 2) end
  end
  for _ = 1, 30 do lines[#lines + 1] = token() .. " end" end
  local seed = 12
  local function random(most)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return math.floor(seed / 65536) % most + 1
  end
  local keys = { "j", "k", "<C-e>", "<C-y>", "Ax<Esc>", "Ax", "<Esc>", "zt", "zz", "zb", "2<C-e>", "3<C-y>", "<C-d>", "<C-u>" }
  local requests = 0
  for try, case in ipairs({ { 10, 18 }, { 0, 18 }, { 10, 30 }, { 10, 45 }, { 0, 30 }, { 10, 14 }, { 5, 18 }, { 999, 24 } }) do
    begin({ ["work.org"] = lines }, "{ " .. table.concat(live, ", ") .. " }")
    child.lua("vim.o.scrolloff, vim.o.lines, vim.o.columns = ..., 90", case[1], case[2])
    child.lua("vim.o.lines, vim.o.columns = ..., 90", case[2])
    open("work.org", 30)
    for step = 1, 40 do
      local key, id = keys[random(#keys)], "a" .. random(8)
      if random(3) > 1 then
        local last = child.lua("return vim.fn.line('w$')")
        for row = last + 1, 1, -1 do
          local shown = (child.lua("return vim.fn.getline(...)", row)):match("^:ID: (a%d)")
          if shown then id = shown break end
        end
      end
      if random(2) == 1 then child.keys(key) else
        local size = random(6) - 1
        local request = size > 0 and ("{ kind = 'permission', id = %d, title = 'Run', text = %q, answerable = true }"):format(step, ("row\n"):rep(size - 1) .. "end")
        child.lua(("_G.live[...].phase, _G.live[...].request = %s _G.say(..., _G.live[...])"):format(request and "'waiting', " .. request or "'running', nil"), id)
      end
      settle()
      local height, top = unpack(child.lua("return { vim.api.nvim_win_get_height(0), vim.fn.line('w0') }"))
      local shown = vim.list_slice(child.screen(), 1, height)
      child.lua("vim.cmd('redraw!')")
      T.eq({ try, step, vim.list_slice(child.screen(), 1, height) }, { try, step, shown })
      local expected, last = nil, nil
      for row = top, #lines do
        expected = tonumber(lines[row]:match("t(%d+)%."))
        if expected then break end
      end
      for row, text in ipairs(shown) do
        local found = tonumber(text:match("t(%d+)%."))
        if found then
          T.eq({ try, step, row, expected }, { try, step, row, found })
          expected = expected + 1
        end
        local part = text:find("◆ Run", 1, true) and 1 or text:find("│ row", 1, true) and 2 or text:find("│ end", 1, true) and 3 or text:find("⟦ you ⟧", 1, true) and 4
        if part == 1 then requests = requests + 1 end
        local is_right = not last and (not part or part == 1 or row == 1) or last == 1 and (part == 2 or part == 3) or last == 2 and (part == 2 or part == 3)
          or last == 3 and part == 4 or last == 4 and (not part or part == 1)
        T.eq({ try, step, row, true }, { try, step, row, is_right or text })
        T.eq({ try, step, row, false }, { try, step, row, row < #shown and text:gsub("[╔═╚║ ]", "") == "" })
        last = part or nil
      end
    end
    child.keys("<Esc>")
    child.lua("vim.o.scrolloff = 0")
  end
  T.eq(true, requests > 100 or requests)
end)

test("a longer time adds no row to a heading whose line wraps in the file", function()
  for link, first in pairs({ [""] = 82, ["[[https://example.org/a/long/address/of/a/page][page]] "] = 65 }) do
    for size = first, first + 9 do
      local lines = agent_heading(link .. ("title "):rep(20):sub(1, size - 1) .. "x", "x")
      begin({ ["work.org"] = vim.list_extend(lines, { "text" }) }, "{ x = { session = 101, phase = 'running', seconds = 9 } }")
      open("work.org", 6)
      child.lua("vim.o.columns = 60")
      settle()
      local rows
      for _, seconds in ipairs({ 9, 10, 80000 }) do
        child.lua("_G.live.x.seconds = ... _G.say('x', _G.live.x)", seconds)
        settle()
        local now = child.lua("return vim.api.nvim_win_text_height(0, { start_row = 0, end_row = 0 }).all")
        rows = rows or now
        T.eq({ size, link, seconds, rows }, { size, link, seconds, now })
      end
    end
  end
end)

test("a title row leaves the keys for the clock", function()
  begin()
  child.lua("_G.clocked = {} local actions = require('straps-org.actions') _G.old_run_at = actions.run_at actions.run_at = function(place, name) table.insert(_G.clocked, name) end")
  child.lua("_G.old_running = require('straps-org.clock').running require('straps-org.clock').running = function() return { { path = 'x' } } end")
  lanes()
  for _, text in ipairs({ "⟦ Agents ⟧", "At work" }) do
    at(text)
    child.keys("O")
    child.keys("X")
    for _, key in ipairs({ ",", "w", "o", ",", "w", "q" }) do child.keys(key) end
    T.eq({ "clock_out", "clock_cancel", "clock_out", "clock_cancel" }, child.lua("local out = _G.clocked _G.clocked = {} return out"))
    T.eq({}, child.notices())
    child.keys("I")
    T.eq(true, table.concat(child.notices()):find("no heading on this line", 1, true) ~= nil)
  end
  child.lua("require('straps-org.clock').running = _G.old_running require('straps-org.actions').run_at = _G.old_run_at")
end)

test("a gone heading names its reason first, and every cut has its sign", function()
  local long = "Gather the numbers of all three reports 7k2m"
  begin(GONE, "{ lost = { session = 301, phase = 'running', seconds = 700, leaves = true }, two = { session = 302, phase = 'running', leaves = true } }")
  child.lua("for _, record in ipairs(require('straps-org.records').all()) do record.name = ... end", long)
  for width = 38, 120 do
    child.lua("vim.o.columns = ...", width)
    lanes()
    local count = 0
    for _, line in ipairs(child.lines()) do
      if line:find("Gather", 1, true) then
        count = count + 1
        local copies = line:find("ID", 1, true) ~= nil
        local reason = copies and { "several headings have its ID", "ID doubled" } or { "its heading is gone", "no heading" }
        local has_reason = line:find(reason[1], 1, true) or line:find(reason[2], 1, true) or copies and line:find("its ID[^…]*…")
        T.eq({ width, line, true, true, true }, { width, line, has_reason ~= nil and has_reason ~= false, vim.fn.strdisplaywidth(line) <= width - 0,
          line:find("released at the end$") ~= nil or line:find("↗$") ~= nil })
        T.eq({ width, line, true }, { width, line, line:find(long, 1, true) ~= nil or line:find("Gather[^…]*…") ~= nil })
      end
    end
    T.eq({ width, 2 }, { width, count })
  end
  local long_title = GONE["work.org"][#GONE["work.org"] - 4]
  T.eq("* DOING Here", long_title)
  local boxes = vim.list_extend(vim.deepcopy(GONE["work.org"]), { "- [ ] a", "- [X] b" })
  boxes[#boxes - 6] = "* DOING Here is a heading with a long title"
  begin({ ["work.org"] = boxes }, "{ here = { session = 303, phase = 'running', seconds = 2300, leaves = true } }")
  for _, width in ipairs({ 38, 44, 60 }) do
    child.lua("vim.o.columns = ...", width)
    lanes()
    local line = child.lines()[at("Here")]
    T.eq({ width, line, true }, { width, line, line:find("↗", 1, true) ~= nil or line:find("released at the end", 1, true) ~= nil })
  end
end)

test("the cursor of a second window of the agents view follows its item", function()
  begin()
  lanes()
  at("Sort the list")
  child.lua("vim.cmd('split')")
  at("Parser and edits")
  child.lua("vim.cmd('wincmd p')")
  at("Sort the list")
  child.lua("_G.live.sub.phase = 'waiting' _G.live.sub.request = { kind = 'question', title = 'Which?' } _G.say('sub', _G.live.sub)")
  settle()
  local lines = child.lua([=[local out = {}
    for _, win in ipairs(vim.fn.win_findbuf(vim.api.nvim_get_current_buf())) do
      out[#out + 1] = vim.api.nvim_win_call(win, vim.api.nvim_get_current_line):find("Sort the list", 1, true) and "sort"
        or vim.api.nvim_win_call(win, vim.api.nvim_get_current_line):find("Parser and edits", 1, true) and "parser" or "other"
    end
    table.sort(out)
    return out]=])
  T.eq({ "parser", "sort" }, lines)
end)

test("stopping with marks names the one agent that was stopped", function()
  begin()
  lanes()
  catch_actions()
  at("Parser and edits")
  child.keys(",ms")
  T.eq(nil, table.concat(child.notices()):find("marked", 1, true))
  at("Sort the list")
  child.keys("m")
  at("Parser and edits")
  child.keys(",ms")
  T.eq(true, table.concat(child.notices()):find("only the agent under the cursor was stopped", 1, true) ~= nil)
  child.lua("require('straps-org.actions').by_name.agent_stop.run = function() require('straps-org.agenda') error('broken') end")
  child.keys(",ms")
  T.eq(nil, table.concat(child.notices()):find("under the cursor", 1, true))
end)

test("the menu shows its groups on a small screen", function()
  one("running")
  for _, size in ipairs({ { 80, 24 }, { 80, 16 }, { 60, 24 }, { 105, 45 }, { 40, 12 } }) do
    child.lua("vim.o.columns, vim.o.lines = ...", size[1], size[2])
    child.keys(",")
    vim.wait(350)
    local text = table.concat(child.screen(), "\n")
    local missing = {}
    for _, group in ipairs({ "table", "insert", "agent", "code", "work clock" }) do
      if not text:find("%w%s+" .. group .. " …") and #vim.tbl_filter(function(each) return each == group end, { "table", "code" }) == 0 then
        missing[#missing + 1] = group
      end
    end
    T.eq({ size, {} }, { size, missing })
    local all = #child.lua("local seen = {} for _, action in ipairs(require('straps-org.actions').list) do for _, keys in ipairs(action.keys) do "
      .. "seen[keys:match('^<[^>]+>') or keys:sub(1, 1)] = true end end return vim.tbl_keys(seen)")
    local win = child.lua([=[for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(win).zindex == 90 then
        local buf = vim.api.nvim_win_get_buf(win)
        local ns, count = vim.api.nvim_create_namespace("straps-org-menu"), 0
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
          for _, chunk in ipairs(mark[4].virt_text) do if chunk[2] == "StrapsOrgSoon" and chunk[1]:find("%S") then count = count + 1 end end
        end
        return { vim.api.nvim_win_get_height(win) >= vim.api.nvim_buf_line_count(buf), count }
      end
    end]=])
    local left = tonumber(text:match("(%d+) more keys need") or 0)
    T.eq({ size, true, all }, { size, win[1], win[2] + left })
    if size[1] == 80 and size[2] == 24 then T.eq(0, left) end
    child.keys("<Esc>")
  end
  child.lua("vim.o.columns, vim.o.lines = 105, 45")
end)

test("a buffer without agents does no work for agents at a key press", function()
  begin({ ["work.org"] = { "* TODO One", ":PROPERTIES:", ":ID: one", ":END:", "text", "** DONE Two", "* Three" } }, "{}")
  open()
  child.lua([=[_G.work = {}
    for name, functions in pairs({ cinch = { "live", "is_place", "below", "request" }, address = { "ids", "holders", "title" },
      agents = { "of" }, draw = { "path", "keep_time" }, records = { "all", "of_id" } }) do
      local module = require("straps-org." .. name)
      for _, each in ipairs(functions) do
        local old = module[each]
        module[each] = function(...) table.insert(_G.work, name .. "." .. each) return old(...) end
      end
    end]=])
  child.lua("vim.api.nvim_win_set_cursor(0, { 5, 0 }) vim.cmd('redraw') _G.work = {}")
  child.keys("A")
  child.keys("x")
  child.keys("y<CR>z")
  child.lua("vim.cmd('redraw')")
  T.eq({}, child.lua("return _G.work"))
  T.eq({ "textxy", "z" }, child.lua("return vim.api.nvim_buf_get_lines(0, 4, 6, false)"))
  child.keys("<Esc>")
end)

test("typing below an agent does not read the IDs of the file again", function()
  one("running", "{ seconds = 5 }", { "text", "more" })
  child.lua([=[_G.scans = 0
    local address = require("straps-org.address")
    _G.old_ids = address.ids
    address.ids = function(...) _G.scans = _G.scans + 1 return _G.old_ids(...) end
    vim.api.nvim_win_set_cursor(0, { vim.fn.line("$"), 0 })]=])
  child.keys("A")
  for _, key in ipairs({ "x", "<CR>", "y", "<BS>", "<BS>" }) do child.keys(key) end
  parts(row_with("Fix it"), { "at work 5s" })
  T.eq(0, child.lua("return _G.scans"))
  child.keys("<Esc>")
  child.lua("require('straps-org.address').ids = _G.old_ids")
end)

test("with wide lines every heading keeps its phase and no row of the lanes is cut", function()
  begin()
  child.lua("vim.o.listchars, vim.o.fillchars = 'tab:> ', 'vert:|,fold:-' vim.o.ambiwidth = 'double'")
  open()
  local headings = { ["Parser and"] = "at work 38m", ["Check the"] = "needs you", ["Read the"] = "at work 12s", ["Choose a"] = "needs you",
    ["Split the"] = "finished", ["Write the"] = "done", ["Fetch the"] = "failed", ["Sort the"] = "stopped", ["Old work"] = "not in this Neovim" }
  for _, width in ipairs({ 105, 90, 81, 80 }) do
    child.lua("vim.o.columns = ...", width)
    child.keys("zR")
    settle()
    for heading, word in pairs(headings) do
      T.eq({ width, heading, true }, { width, heading, (row_with(heading) or ""):find(word, 1, true) ~= nil })
    end
    T.eq({ width, {} }, { width, child.lua([=[local agenda, strap, out = require("straps-org.agenda"), require("straps-org.strap"), {}
      for _, kind in ipairs({ "agents", "tasks" }) do
        for _, row in ipairs(agenda.rows({ parts = { { type = kind } } }, ...)) do
          if strap.width_of(row.chunks) > ... then out[#out + 1] = row.chunks end
        end
      end
      return out]=], width) })
  end
  child.lua("vim.o.ambiwidth, vim.o.columns = 'single', 105")
end)

test("an agenda without lanes follows its own agents only", function()
  begin()
  lanes({ parts = { { type = "tasks" } } })
  parts(child.lines()[at("Parser")], { "at work 38m" })
  child.lua("_G.live.run.seconds = 3700 _G.say('run', _G.live.run)")
  settle()
  parts(child.lines()[at("Parser")], { "at work 1h01" })
  child.lua("_G.asked_for = {} _G.say('nowhere', nil)")
  settle()
  T.eq({}, child.lua("return _G.asked_for"))
end)

test("lanes without agents, with a deleted heading, an archive and a filter", function()
  begin({ ["work.org"] = { "* TODO Mine" } }, "{}")
  lanes()
  T.eq({ true, true }, { H.has("⟦-╻-⟧ zzz  no agent is at work"), not H.has("Mine") })
  lanes({ parts = { { type = "agents", hide_empty = true }, { type = "tasks" } } })
  T.eq(false, H.has("Agents"))
  begin({ ["work.org"] = { "* Kept", "* Stored :ARCHIVE:", ":PROPERTIES:", ":AGENT: a", ":END:" }, ["b.org"] = { "* Other :b:", ":PROPERTIES:", ":AGENT: b",
    ":END:", "CLOCK: [2026-01-02 Fri 10:00]" } }, "{ lost = { session = 101, phase = 'finished' } }")
  lanes()
  T.eq({ true, true, false, true }, { H.has("lost 7k2m  its heading is gone"), H.has("Other"), H.has("Stored"), H.has("clock is open") })
  lanes({ parts = { { type = "agents", files = { H.path("work.org") } } } })
  T.eq({ false, false }, { H.has("Other"), H.has("lost") })
  begin({ ["work.org"] = { "* One" }, ["b.org"] = { "* Two", ":PROPERTIES:", ":ID: two", ":AGENT: b", ":END:" } }, "{ two = { session = 101, phase = 'running' } }")
  lanes({ parts = { { type = "agents", files = { H.path("work.org") } } } })
  T.eq(false, H.has("Two"))
  lanes()
  T.eq(true, H.has("● Two"))
  begin({ ["work.org"] = { "* Kept" }, ["b.org"] = { "* Other :b:", ":PROPERTIES:", ":AGENT: b", ":END:" } }, "{}")
  lanes({ filter = "+c" })
  T.eq(false, H.has("Other"))
  lanes({ filter = "+b" })
  T.eq(true, H.has("Other"))
end)

test("no lane row is wider than the window", function()
  begin()
  for _, width in ipairs({ 104, 90, 71, 69, 60, 50, 43, 38 }) do
    local wide = child.lua([[local width, out = ..., {}
      for _, row in ipairs(require("straps-org.agenda").rows({ parts = { { type = "agents" } } }, width)) do
        local size = require("straps-org.strap").width_of(row.chunks)
        if size > width then out[#out + 1] = size .. " " .. row.chunks[2][1] end
      end
      return out]], width)
    T.eq({ width, {} }, { width, wide })
  end
end)

test("fifty agents in 8,000 lines stay below 10 ms", function()
  local lines, live = {}, {}
  for index = 1, 800 do
    local agent = index % 16 == 1
    lines[#lines + 1] = ("*"):rep(index % 3 + 1) .. " DOING Heading number " .. index .. " :work:"
    vim.list_extend(lines, agent and { ":PROPERTIES:", ":ID: h" .. index, ":AGENT: Heading 7k2m", ":END:" } or { "a", "- [ ] b", "*c*", "d" })
    for row = 1, 5 do lines[#lines + 1] = "Some *ordinary* text in line " .. row end
    if agent then
      live[#live + 1] = ("h%d = vim.tbl_extend('force', { session = %d, phase = %q, usage = { input = 5000 } }, %s)"):format(index, 1000 + index,
        index % 32 == 1 and "waiting" or "running", permission("make test"))
    end
  end
  T.eq({ 8000, 50 }, { #lines, #live })
  begin({ ["work.org"] = lines }, "{ " .. table.concat(live, ", ") .. " }")
  open("work.org", 4005)
  local taken = child.lua([[
    local view, times, buf = require("straps-org.view"), {}, vim.api.nvim_get_current_buf()
    vim.cmd("normal! zz")
    local ids = vim.tbl_keys(_G.live)
    local function measure(name, body)
      local best
      for _ = 1, 3 do
        local list = {}
        for index = 1, 21 do
          local start = os.clock()
          body(index)
          list[index] = (os.clock() - start) * 1e3
        end
        table.sort(list)
        best = math.min(best or list[11], list[11])
      end
      times[name] = best
    end
    local draw = require("straps-org.draw")
    measure("event", function() draw.touch(buf, "h401") view.refresh(buf) end)
    measure("all", function() for _, id in ipairs(ids) do draw.touch(buf, id) end view.refresh(buf) end)
    measure("type", function() vim.api.nvim_buf_set_text(0, 4007, 0, 4007, 0, { "x" }) view.refresh(buf) end)
    measure("typed_event", function()
      vim.api.nvim_buf_set_text(0, 4007, 0, 4007, 0, { "x" })
      draw.touch(buf, "h401")
      view.refresh(buf)
    end)
    _G.asked_for = {}
    for _, id in ipairs(ids) do draw.touch(buf, id) end
    view.refresh(buf)
    times.drawn = -#_G.asked_for
    require("straps-org.agenda").rows({ parts = { { type = "agents" } } }, 100)
    local start = os.clock()
    require("straps-org.agenda").rows({ parts = { { type = "agents" } } }, 100)
    _G.lanes_ms = (os.clock() - start) * 1e3
    return times]])
  no_problems()
  if vim.env.SHOW_TIMES then io.stdout:write(vim.inspect(taken), child.lua("return _G.lanes_ms"), "\n") end
  T.eq(true, taken.drawn < 0)
  for name, ms in pairs(taken) do T.eq({ name, true }, { name, ms <= LIMIT_MS or ms }) end
end)

local function columns_of_request()
  local rows, at = rows_of_request(), {}
  for index, sign in ipairs({ "◆ Run", "│ one", "│ two", "⟦ you" }) do
    local from = (rows[index] or ""):find(sign, 1, true)
    at[index] = from and vim.fn.strdisplaywidth(rows[index]:sub(1, from - 1)) or "no " .. sign
  end
  return at
end

test("the rows of a request stand below each other after many tabs", function()
  for _, options in ipairs({ "list listchars=tab:>-", "nolist", "list listchars=trail:." }) do
    for _, pad in ipairs({ "", "  ", "   ", "\t" }) do
      for _, case in ipairs({ { 9, 70 }, { 10, 77 }, { 10, 82 }, { 12, 60 }, { 14, 60 }, { 26, 60 }, { 27, 63 } }) do
        indented(pad, ("\t"):rep(case[1]))
        child.lua("vim.o.columns = ... vim.cmd('setlocal ' .. select(2, ...))", case[2], options)
        settle()
        for _, key in ipairs({ "gg", "/END<CR>" }) do
          child.keys(key)
          settle()
          local name, at = { options, pad, case, key }, columns_of_request()
          T.eq({ name, at[1], at[1], at[1], at[1], { true, true } }, { name, at[1], at[2], at[3], at[4], seen(101, 7, "one\ntwo") })
        end
      end
    end
  end
end)

test("the rows of a request stand below each other with 'vartabstop'", function()
  for _, stops in ipairs({ "2,6", "3", "20,4", "0" }) do
    indented("\t\t", "\t")
    child.lua("vim.cmd('setlocal vartabstop=' .. ...)", stops)
    settle()
    local at = columns_of_request()
    T.eq({ stops, at[1], at[1], at[1], at[1], { true, true } }, { stops, at[1], at[2], at[3], at[4], seen(101, 7, "one\ntwo") })
  end
end)

test("the screen is right as soon as an option for the text changes", function()
  local missed = {}
  for _, option in ipairs({ "nowrap", "nolinebreak", "nobreakindent", "breakindentopt=shift:4", "showbreak=>>", "list", "listchars=trail:.", "tabstop=3",
    "vartabstop=2,6" }) do
    local lines = { "* TODO A " .. ("*long* "):rep(20), "SCHEDULED: <2026-01-02 Fri 10:00 +1w> DEADLINE: <2026-01-03 Sat 11:00 ++2m>" }
    for _, line in ipairs(agent_heading("Fix it", "x")) do lines[#lines + 1] = line:find("^:") and "\t" .. line or line end
    vim.list_extend(lines, { "after", "\t| a | b |", "\t| 1 | 2 |" })
    begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo") .. ") }")
    open()
    child.lua([[
      vim.o.columns = 60
      if (...):find("^listchars") then vim.cmd("setlocal list listchars=tab:>-") end
      if ... == "list" then vim.cmd("setlocal listchars=trail:.") end
      vim.keymap.set("n", "Q", "<Cmd>setlocal " .. ... .. "<CR>")
    ]], option)
    settle()
    local first, later = unpack(child.lua([[
      local function screen()
        vim.cmd("redraw!")
        local out = {}
        for row = 1, vim.o.lines - 1 do
          local cells = {}
          for column = 1, vim.o.columns do cells[column] = vim.fn.screenstring(row, column) end
          out[row] = table.concat(cells)
        end
        return out
      end
      vim.api.nvim_feedkeys("Q", "x", false)
      local first, draw = screen(), require("straps-org.draw")
      draw.reset(vim.api.nvim_get_current_win())
      draw.refresh(0)
      return { first, screen() }
    ]]))
    if not vim.deep_equal(first, later) then missed[#missed + 1] = option end
    child.lua("vim.cmd('setlocal wrap linebreak breakindent showbreak= nolist tabstop=8 vartabstop= | silent! nunmap Q')")
  end
  T.eq({}, missed)
end)

test("the first frame after a fold opens shows the request", function()
  begin({ ["work.org"] = vim.list_extend({ "* Top", "t" }, vim.tbl_map(function(line) return (line:gsub("^%*", "**")) end, agent_heading("Fix it", "x"))) },
    "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo") .. ") }")
  open()
  for _, row in ipairs({ 1, 3 }) do
    child.keys(row .. "Gzc")
    settle()
    T.eq({ row, false }, { row, row_of("◆ Run") ~= nil })
    local first = child.lua([[
      vim.cmd("normal! zo")
      vim.cmd("redraw")
      local out = {}
      for line = 1, 12 do
        local cells = {}
        for column = 1, vim.o.columns do cells[column] = vim.fn.screenstring(line, column) end
        out[line] = table.concat(cells)
      end
      return table.concat(out, "\n")
    ]])
    T.eq({ row, true }, { row, first:find("◆ Run.*│ one.*│ two.*⟦ you") ~= nil or first })
  end
end)

test("an indented drawer below a long planning line shows its request whole", function()
  local lines = agent_heading("Fix it", "x")
  for index = 2, #lines do lines[index] = "    " .. lines[index] end
  table.insert(lines, 2, "SCHEDULED: <2026-01-02 Fri 10:00 +1w> DEADLINE: <2026-01-03 Sat 11:00 ++2m> CLOSED: [2026-01-01 Thu 09:00]")
  vim.list_extend(lines, { "after", "* Next", "x" })
  begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo") .. ") }")
  child.lua("vim.o.columns = 45")
  open()
  quick()
  settle()
  T.eq({ true, true }, seen(101, 7, "one\ntwo"))
end)

test("a request that is partly scrolled out tells how many rows are missing", function()
  local text = "l1\nl2\nl3\nl4\nl5"
  for _, pad in ipairs({ "", "  ", "planned" }) do
    for _, height in ipairs({ 4, 6, 8 }) do
      local lines = agent_heading("Fix it", "x")
      local is_planned = pad == "planned"
      for index = 2, #lines do lines[index] = (is_planned and "" or pad) .. lines[index] end
      if is_planned then
        table.insert(lines, 2, "SCHEDULED: <2026-01-02 Fri 10:00 +1w> DEADLINE: <2026-01-03 Sat 11:00 ++2m> CLOSED: [2026-01-01 Thu 09:00]")
      end
      vim.list_extend(lines, { "after", "* Next" })
      for index = 1, 30 do lines[#lines + 1] = "tail " .. index end
      begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission(text) .. ") }")
      open()
      quick()
      child.lua("vim.o.columns = ...", is_planned and 45 or 105)
      child.lua("vim.o.scrolloff = 10 vim.cmd('setlocal smoothscroll | split | resize ' .. ...)", height)
      child.keys("gg")
      child.keys("/END<CR>")
      settle()
      local told = 0
      for step = 1, 12 do
        child.keys(step < 8 and "<C-e>" or "<C-y>")
        settle()
        local shown = vim.list_slice(child.screen(), 1, height)
        local all, rows = table.concat(shown, "\n"), 0
        for index = 1, 5 do rows = rows + (all:find("│ l" .. index, 1, true) and 1 or 0) end
        local missing = tonumber(all:match("… (%d+) rows? of the request"))
        if missing then
          told = told + 1
          T.eq({ pad, height, step, 1 }, { pad, height, step, select(2, all:gsub("of the request", "")) })
          local function column(sign) return vim.fn.strdisplaywidth(all:match("([^\n]*)" .. sign) or "") end
          if rows > 0 then T.eq({ pad, height, step, column("│ l") }, { pad, height, step, column("│ …") }) end
          T.eq({ pad, height, step, all:find("⟦ you", 1, true) and 6 - rows or math.max(7, missing) }, { pad, height, step, missing })
          T.eq({ pad, height, step, false }, { pad, height, step, all:find("◆ Run", 1, true) ~= nil })
        elseif all:find("allow", 1, true) and rows < 5 then
          error(("%d rows of 5 without a word, step %d\n%s"):format(rows, step, all))
        end
      end
      T.eq({ pad, height, true }, { pad, height, told > 0 })
      child.lua("vim.o.scrolloff = 0 vim.cmd('silent! only')")
    end
  end
  no_problems()
end)

test("a request counts as seen when the window begins with a hidden drawer above a table", function()
  local lines = { "* Up", ":PROPERTIES:", ":ID: u", ":END:", "| a | b |", "| 1 | 2 |", "text" }
  vim.list_extend(lines, agent_heading("Fix it", "x"))
  for index = 1, 60 do lines[#lines + 1] = "tail " .. index end
  begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo") .. ") }")
  open()
  quick()
  child.lua("vim.o.columns, vim.o.scrolloff = 60, 10")
  for start = 34, 37 do
    child.lua("vim.fn.winrestview({ lnum = ..., topline = ... })", start)
    child.keys("<C-u>")
    settle()
    T.eq({ start, true, { true, true } }, { start, row_of("⟦ you ⟧") ~= nil, seen(101, 7, "one\ntwo") })
  end
  child.lua("vim.o.scrolloff = 0")
end)

test("each window on one file shows all rows of a request after many tabs", function()
  for _, case in ipairs({ { 60, 14, "one" }, { 60, 21, "one\ntwo" }, { 62, 15, "one" } }) do
    local lines = agent_heading("Fix it", "x")
    lines[#lines] = lines[#lines] .. ("\t"):rep(case[2])
    lines[#lines + 1] = "text"
    begin({ ["work.org"] = lines }, "{ x = { session = 101, phase = 'running', seconds = 5 } }")
    open()
    child.lua("vim.o.columns = ... vim.cmd('split')", case[1])
    settle()
    child.lua("_G.live.x = { session = 101, phase = 'waiting', request = { kind = 'permission', id = 7, title = 'Run', text = ..., answerable = true } } _G.say('x', _G.live.x)", case[3])
    settle()
    for _, row in ipairs(vim.split(case[3], "\n")) do
      local _, count = table.concat(child.screen(), "\n"):gsub("│ " .. row, "")
      T.eq({ case, row, 2 }, { case, row, count })
    end
    child.lua("vim.cmd('silent! only')")
  end
end)

test("a long line that is partly scrolled out says nothing about a request below it", function()
  local lines = { "long " .. ("word "):rep(150) }
  vim.list_extend(lines, agent_heading("Fix it", "x"))
  for index = 1, 60 do lines[#lines + 1] = "tail " .. index end
  begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo\nthree") .. ") }")
  open()
  quick()
  child.lua("vim.o.columns = 60 vim.cmd('setlocal smoothscroll')")
  for step = 1, 8 do
    child.keys("<C-e>")
    settle()
    T.eq({ step, true, false, { true, true } }, { step, child.lua("return vim.fn.winsaveview().skipcol > 0"), H.shown("of the request"), seen(101, 7, "one\ntwo\nthree") })
  end
end)

test("a request counts as seen below a table whose upper border is scrolled out, also after a scroll to the right", function()
  local lines = { "| a | b |", "| 1 | 2 |", "long " .. ("word "):rep(40) }
  vim.list_extend(lines, agent_heading("Fix it", "x"))
  for index = 1, 60 do lines[#lines + 1] = "tail " .. index end
  begin({ ["work.org"] = lines }, "{ x = vim.tbl_extend('force', { session = 101, phase = 'waiting' }, " .. permission("one\ntwo") .. ") }")
  open()
  quick()
  child.lua("vim.cmd('setlocal nowrap') vim.fn.winrestview({ lnum = 3, col = 20, topline = 1, topfill = 0, leftcol = 6 })")
  settle()
  local view = child.lua("local view = vim.fn.winsaveview() return { view.topline, view.topfill, view.leftcol, vim.fn.screenpos(0, 4, 1).row }")
  T.eq({ { 1, 0, 6, 0 }, { true, true } }, { view, seen(101, 7, "one\ntwo") })
end)
