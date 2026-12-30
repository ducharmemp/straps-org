local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local H = dofile(here .. "/org.lua").start(T, 100, 30)
local stub = dofile(here .. "/agents_stub.lua")
local child, test = H.child, H.test

local function waits_for_key()
  local mode = vim.rpcrequest(child.channel, "nvim_get_mode")
  return mode.blocking or mode.mode:find("^r") ~= nil
end

local TODO = "todo = { 'TODO | DONE', 'ASKED | CANCELLED ANSWERED', 'DOING | FINISHED' }"
local TODAY = os.date("%Y-%m-%d %a")

local WATCH = [[
  _G.motion = require("straps-org.motion")
  _G.shots, _G.wrong, _G.is_watched, _G.known = {}, {}, false, {}
  function _G.floats()
    local out = {}
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.w[win].straps_eyecandy_overlay and not vim.api.nvim_win_get_config(win).hide then out[#out + 1] = win end
    end
    return out
  end
  function _G.line_at(row)
    local cells = {}
    for col = 1, vim.o.columns do cells[col] = vim.fn.screenstring(row, col) end
    return (table.concat(cells):gsub("%s+$", ""))
  end
  function _G.rows() local out = {} for row = 1, vim.o.lines - vim.o.cmdheight do out[row] = line_at(row) end return out end
  vim.api.nvim_set_decoration_provider(vim.api.nvim_create_namespace("recorder"), { on_end = function()
    if not is_watched then return end
    local list, before = floats(), known
    _G.known = {}
    for _, win in ipairs(list) do
      local at = vim.api.nvim_win_get_config(win)
      local row = (type(at.row) == "table" and at.row[false] or at.row) + 1
      known[win] = true
      if before[win] and at.height == 1 and not line_at(row):find("Target", 1, true) then wrong[#wrong + 1] = row .. ": " .. line_at(row) end
    end
    shots[#shots + 1] = { vim.uv.hrtime() / 1e6, #list }
  end })
  function _G.watch(run)
    _G.shots, _G.wrong, _G.is_watched, _G.frames = {}, {}, true, {}
    local began, timer = vim.uv.hrtime() / 1e6, vim.uv.new_timer()
    _G.began = began
    timer:start(0, 10, vim.schedule_wrap(function()
      if timer:is_closing() then return end
      if vim.uv.hrtime() / 1e6 - began > 1300 then return timer:close() end
      if _G.keeps then _G.frames[#_G.frames + 1] = { vim.uv.hrtime() / 1e6 - began, #floats(), rows() } end
    end))
  end
  function _G.last_shown() local out = 0 for _, shot in ipairs(shots) do if shot[2] > 0 then out = shot[1] - began end end return out end
]]

local function begin(files, options)
  child.lua("vim.o.columns, vim.o.lines, vim.o.background, vim.o.ambiwidth, vim.o.scrolloff = 100, 30, 'dark', 'single', 0")
  H.begin(files, ("{ %s, %s }"):format(TODO, options or "motion = true"))
  child.lua(WATCH)
  child.lua("local records = require('straps-org.records') for _, each in ipairs(records.all()) do records.close(each.session) end")
end

local function settle() child.lua("vim.cmd('redraw') vim.wait(40) vim.cmd('redraw')") end

local function open(name, line, col)
  H.edit(name or "work.org", line, col)
  settle()
end

local function rest(limit)
  local count = 0
  vim.wait(limit, function()
    count = child.lua("return #floats() == 0 and not motion.is_moving()") and count + 1 or 0
    return count == 3
  end, 30)
end

local function figures(count)
  vim.wait(3000, function() return child.lua("return #floats()") == count end, 20)
  T.eq(count, child.lua("return #floats()"))
end

local function play(keys, wait)
  child.lua("_G.keeps = true watch() vim.api.nvim_input(...)", keys)
  if wait then
    vim.wait(wait)
  else
    vim.wait(180)
    rest(920)
  end
  child.lua("_G.keeps = false")
  local out = {}
  for _, each in ipairs(child.lua("return frames")) do if each[2] > 0 then out[#out + 1] = each end end
  return out
end

local function wrong() T.eq({}, child.lua("return wrong")) end
local function quiet()
  T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
  wrong()
end

local function with(frames, text)
  return vim.iter(frames):any(function(each) return table.concat(each[3], "\n"):find(text, 1, true) ~= nil end)
end

local function seen() return child.lua([[
  local view = vim.fn.winsaveview()
  return { view = view, win = vim.api.nvim_get_current_win(), jumps = #vim.fn.getjumplist()[1], mode = vim.api.nvim_get_mode().mode }
]]) end

local LEVELS = { "* TODO Target", "* TODO Parent", "** DONE First", "** TODO Target child" }

test("done pulls a strap tight and changes nothing else", function()
  begin({ ["work.org"] = LEVELS })
  open(nil, 1)
  local before = seen()
  local frames = play(",t")
  T.eq(true, with(frames, "⟦═ "))
  T.eq(true, with(frames, "⟦═══⟧"))
  T.eq(before, seen())
  T.eq("* DONE Target", child.lines()[1]:sub(1, 13))
  T.eq(false, table.concat(child.screen(), "\n"):find("⟦═══⟧", 1, true) ~= nil)
  T.eq(true, child.lua("return last_shown()") < 1000)
  quiet()
end)

test("an effect sends no event of a window or a buffer", function()
  begin({ ["work.org"] = LEVELS })
  open(nil, 1)
  child.lua([=[
    _G.events, _G.own = {}, vim.api.nvim_get_current_buf()
    local function is_the_change(event)
      return event.event == "OptionSet" and event.match == "modified" and vim.api.nvim_get_current_buf() == own
    end
    _G.spy = vim.api.nvim_create_autocmd({ "BufNew", "BufAdd", "BufUnload", "BufDelete", "BufWipeout", "BufHidden", "WinNew", "WinClosed", "WinEnter",
      "OptionSet", "WinResized", "WinScrolled" }, { callback = function(event)
        if event.match ~= "undolevels" and not is_the_change(event) then events[#events + 1] = event.event .. " " .. event.match end
      end })
  ]=])
  T.eq(true, #play(",t") > 0)
  T.eq({}, child.lua("vim.api.nvim_del_autocmd(spy) return events"))
end)

test("the last frame is the drawing", function()
  begin({ ["work.org"] = LEVELS })
  open(nil, 1)
  local frames = play(",t")
  child.lua("motion.setup() vim.cmd('redraw!')")
  T.eq(child.screen()[1], frames[#frames][3][1])
end)

test("a level 2 task has a short form, and its parent follows within a second", function()
  begin({ ["work.org"] = LEVELS })
  open(nil, 4)
  local frames = play(",t")
  T.eq(true, with(frames, "◌ Target child"))
  T.eq({ 2, 2 }, { frames[1][2], frames[#frames][2] })
  T.eq(false, with(frames, "⟦═══⟧"))

  local last = child.lua("return last_shown()")
  T.eq(true, last > 700 and last < 1000)
end)

test("a parent with an open child, or with dropped children only, shows nothing", function()
  begin({ ["work.org"] = { "* TODO Parent", "** TODO Target", "** TODO Second", "* TODO Other", "** ASKED Target too" } })
  open(nil, 2)
  play(",t")
  T.eq(true, child.lua("return last_shown()") < 600)
  child.at(6)
  local frames = play(",t")
  T.eq("** CANCELLED Target too", child.lines()[6]:sub(1, 23))
  T.eq({}, frames)
end)

test("a dropped child closes a parent that has a finished one", function()
  begin({ ["work.org"] = { "* TODO Target parent", "** DONE One", "** ASKED Two" } })
  open(nil, 3)
  T.eq(true, #play(",t") > 0)
end)

test("cancelled is no success, and cancelled to done is one", function()
  begin({ ["work.org"] = { "* ASKED Target" } })
  open(nil, 1)
  T.eq({}, play(",t"))
  T.eq("* CANCELLED Target", child.lines()[1])
  T.eq(true, #play(",t") > 0)
  T.eq("* ANSWERED Target", child.lines()[1])
end)

test("a repeated task comes back", function()
  begin({ ["work.org"] = { "* TODO Target", "SCHEDULED: <" .. TODAY .. " +1d>" } })
  open(nil, 1)
  local frames = play(",t")
  T.eq("* TODO Target", child.lines()[1])
  T.eq(true, #frames > 0)
  T.eq(false, with(frames, "⟦═══⟧"))
  quiet()
end)

test("wrapped, folded, numbered and narrow headings", function()
  local long = "Target " .. ("word "):rep(22) .. "end"
  begin({ ["work.org"] = { "* TODO " .. long, "* TODO Target " .. ("─"):rep(12), "Text", "* TODO Target " .. ("word "):rep(60) } })
  open(nil, 1)
  child.lua("vim.wo.number, vim.wo.winbar = true, 'bar'")
  settle()
  local two = child.lua("return require('straps-org.view').strap_at(vim.api.nvim_get_current_win(), 0)")
  T.eq(1, two.strap.row - two.sign.row)
  T.eq("strap", child.lua([[local part = require("straps-org.view").strap_at(vim.api.nvim_get_current_win(), 0).strap
    for index, cell in ipairs(part.cells) do if vim.fn.screenstring(part.row, part.col + index - 1) ~= cell[1] then return "wrong" end end
    return "strap"]]))
  T.eq(true, #play(",t") > 0)
  child.at(3)
  local dashed = child.lua("return require('straps-org.view').strap_at(vim.api.nvim_get_current_win(), 2)")
  T.eq(false, dashed.strap.width == 12)
  child.keys("zc")
  settle()
  T.eq(true, child.lua("return require('straps-org.view').strap_at(vim.api.nvim_get_current_win(), 2).strap ~= nil"))
  T.eq(true, #play(",t") > 0)
  T.eq({ true, true }, child.lua("local parts = require('straps-org.view').strap_at(vim.api.nvim_get_current_win(), 5) return { parts.sign ~= nil, parts.strap == nil }"))
  child.lua("vim.cmd('vsplit') vim.cmd('vertical resize 30')")
  settle()
  T.eq(vim.NIL, child.lua("return require('straps-org.view').strap_at(vim.api.nvim_get_current_win(), 0)") or vim.NIL)
end)

test("the drawn cells lie where the parts say", function()
  math.randomseed(7)
  for _ = 1, 25 do
    local lines, words = {}, { "a", "Target", "long title here", ("w"):rep(30), "─────", "[[https://example.org][link]]", "日本" }
    for index = 1, 8 do
      local title = {}
      for each = 1, math.random(1, 6) do title[each] = words[math.random(#words)] end
      lines[index] = ("%s %s%s"):format(("*"):rep(math.random(1, 3)), ({ "TODO ", "DONE ", "" })[math.random(3)], table.concat(title, " "))
      if math.random(3) == 1 then lines[index] = lines[index] .. "\n- [X] one\n- [ ] two" end
    end
    begin({ ["work.org"] = table.concat(lines, "\n") })
    open(nil, 1)
    child.lua("vim.wo.number = ...", math.random(2) == 1)
    child.lua("vim.o.columns = ...", math.random(50, 100))
    if math.random(2) == 1 then child.keys("zM") end
    settle()
    T.eq({}, child.lua([[
      local out, view, last = {}, require("straps-org.view"), 0
      vim.cmd("redraw")
      for row = 0, vim.api.nvim_buf_line_count(0) - 1 do
        local parts = view.strap_at(vim.api.nvim_get_current_win(), row)
        for _, name in ipairs({ "sign", "strap" }) do
          local part = parts and parts[name]
          for index, cell in ipairs(part and part.cells or {}) do
            local shown = vim.fn.screenstring(part.row, part.col + index - 1)
            if shown ~= cell[1] then out[#out + 1] = ("%d %s %d: %s for %s"):format(row, name, index, shown, cell[1]) break end
          end
        end
      end
      return out
    ]]))
  end
end)

for name, keys in pairs({
  ["a mapping that scrolls and redraws"] = "Q", ["incsearch"] = "/line 90", ["a fold above"] = "2Gzf5j", ["scrolling"] = "<C-e>",
  ["a deleted letter"] = "x", ["insert mode"] = "i", ["a closed fold"] = "zc", ["a macro"] = "@a", ["another line above"] = "ggOnew",
  ["a new size"] = "<Cmd>set columns=80<CR>", ["a split"] = "<C-w>s", ["undo"] = "u",
}) do
  test("no frame at a wrong place: " .. name, function()
    local lines = {}
    for index = 1, 100 do lines[index] = "line " .. index end
    table.insert(lines, 11, "* TODO Target")
    for _, key in ipairs({ false, true }) do
      begin({ ["work.org"] = lines })
      open(nil, 11)
      child.lua([[vim.o.incsearch, vim.wo.foldmethod = true, ... and "manual" or vim.wo.foldmethod
        vim.keymap.set("n", "Q", function() vim.cmd("normal! 5\5") vim.cmd("redraw") end)
        vim.fn.setreg("a", "5\5x5\5x")]], keys:find("zf") ~= nil)
      child.lua("watch() vim.api.nvim_input(',t')")
      vim.wait(key and 60 or 250)
      T.eq(true, child.lua("return #floats()") > 0)
      child.lua("vim.api.nvim_input(...)", keys)
      vim.wait(200)
      wrong()
      child.keys("<Esc>")
      rest(500)
      quiet()
    end
  end)
end

test("a change in a buffer that is not current ends the effect", function()
  begin({ ["work.org"] = { "Text", "* TODO Target", "Text" } })
  open(nil, 2)
  child.lua("watch() vim.api.nvim_input(',t')")
  vim.wait(150)
  child.lua("_G.org = vim.api.nvim_get_current_buf() vim.cmd('new') vim.wait(1)")
  child.lua("vim.schedule(function() vim.api.nvim_buf_set_lines(org, 0, 0, false, { 'a', 'b' }) end)")
  rest(500)
  quiet()
end)

test("interruptions leave no window behind", function()
  for _, code in ipairs({ "vim.api.nvim_exec_autocmds('FocusLost', {})", "vim.api.nvim_exec_autocmds('VimSuspend', {})", "vim.cmd('tabnew')",
    "vim.cmd('only')", "vim.cmd('split')", "vim.cmd('bwipeout!')", "vim.cmd('silent! close')" }) do
    begin({ ["work.org"] = { "* TODO Target" } })
    open(nil, 1)
    child.lua("watch() vim.api.nvim_input(',t')")
    vim.wait(120)
    child.lua(code)
    vim.wait(30)
    if code:find("Focus") or code:find("Suspend") or code:find("tabnew") then
      T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
    end
    rest(600)
    T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
    child.lua("vim.cmd('silent! tabonly | silent! only')")
  end
end)

test("nothing starts while the focus is away", function()
  begin({ ["work.org"] = { "* TODO Target" } })
  open(nil, 1)
  child.lua("vim.api.nvim_exec_autocmds('FocusLost', {})")
  T.eq({}, play(",t"))
  child.keys(",T")
  child.lua("vim.api.nvim_exec_autocmds('FocusGained', {})")
  T.eq(true, #play(",t") > 0)
end)

test("motion = false, ambiwidth and eyecandy switch it off", function()
  begin({ ["work.org"] = { "* TODO Target" } }, "motion = false")
  open(nil, 1)
  T.eq({}, play(",t"))
  T.eq({ 0, false }, child.lua("return { #vim.api.nvim_get_autocmds({ group = 'StrapsOrgMotion' }), motion.is_moving() }"))
  begin({ ["work.org"] = { "* TODO Target" } })
  open(nil, 1)
  child.lua("vim.o.ambiwidth = 'double'")
  T.eq({}, play(",t"))
  child.lua("vim.o.ambiwidth = 'single'")
  begin({ ["work.org"] = { "* TODO Target" } })
  open(nil, 1)
  child.lua("package.loaded['straps_eyecandy.config'] = { values = { animate = false } }")
  local frames = play(",t")
  child.lua("package.loaded['straps_eyecandy.config'] = nil")
  T.eq({}, frames)
end)

test("a bulk change plays three effects, parents first", function()
  local lines = {}
  for index = 1, 6 do vim.list_extend(lines, { "* TODO Target parent " .. index, "** TODO Target " .. index }) end
  begin({ ["work.org"] = lines })
  open(nil, 1)
  child.lua("motion.MOST_SEEN = 0 watch() _G.keeps = true")
  child.lua([[
    local path = vim.api.nvim_buf_get_name(0)
    for index = 1, 6 do vim.api.nvim_buf_set_lines(0, 2 * index - 1, 2 * index, false, { "** DONE Target " .. index }) end
    for index = 1, 6 do
      vim.api.nvim_exec_autocmds("User", { pattern = "StrapsOrgState", data = { path = path, buf = vim.api.nvim_get_current_buf(),
        line = 2 * index, from = "TODO", to = "DONE", was_done = false, done = true } })
    end]])
  vim.wait(1200)
  local most, first = 0, nil
  for _, each in ipairs(child.lua("return frames")) do
    most = math.max(most, each[2])
    first = first or each[2] > 0 and each[1] or nil
  end
  T.eq({ 6, true }, { most, first > 400 })
  quiet()
end)

test("the current window plays, otherwise the first that shows the heading", function()
  begin({ ["work.org"] = { "* TODO Target" } })
  open(nil, 1)
  child.lua([=[
    vim.cmd("belowright split")
    _G.played = {}
    local open = vim.api.nvim_open_win
    vim.api.nvim_open_win = function(buf, enter, config) played[#played + 1] = config.row return open(buf, enter, config) end
  ]=])
  settle()
  local frames = play(",t")
  T.eq({ 2, true }, { frames[1][2], child.lua("return played[1]") > 5 })
  T.eq({ true, true }, { frames[1][3][1]:find("Target") ~= nil, frames[1][3][16]:find("Target") ~= nil })
end)

local function agents(live, more)
  local lines = { "* DOING Target", ":PROPERTIES:", ":ID: x", ":AGENT: Target 7k2m", ":END:", "Text" }
  for index = 1, more or 0 do lines[#lines + 1] = "line " .. index end
  begin({ ["work.org"] = lines })
  stub.load(child, live)
  child.lua("motion.setup()")
  open()
end
local RUNNING = [[{ x = { session = 101, phase = "running", seconds = 12, usage = { requests = 1, input = 700, output = 20 }, complete = true } }]]

test("a working figure moves, follows the tool and stops with the run", function()
  agents(RUNNING)
  child.lua("kids = {} say('x', live.x)")
  figures(1)
  local frames = play("<Ignore>", 1300)
  T.eq({ true, true }, { with(frames, "⟦•╸•⟧╱▀"), with(frames, "⟦•╸•⟧╲▄") })
  wrong()
  child.lua("work[101] = 'exec' require('straps-org.records').change(101, { phase = 'running' })")
  frames = play("<Ignore>", 1300)
  T.eq({ true, true }, { with(frames, "⟦•╺•⟧◝"), with({ frames[#frames] }, "╲▄") == false })
  child.lua("live.x.phase = 'finished' require('straps-org.records').change(101, { phase = 'finished' })")
  rest(700)
  quiet()
end)

test("a figure hides while the window scrolls and comes back", function()
  agents(RUNNING, 80)
  child.lua("motion.setup() require('straps-org.records').change(101, { phase = 'running' })")
  figures(1)
  child.lua("watch()")
  for _ = 1, 4 do
    child.lua("vim.api.nvim_input('<C-e>')")
    vim.wait(40)
    child.lua("vim.api.nvim_input('<C-y>') require('straps-org.records').change(101, { phase = 'running' })")
    vim.wait(50)
    T.eq(0, child.lua("return #floats()"))
  end
  T.eq(0, child.lua("return #floats()"))
  vim.wait(220)
  T.eq(1, child.lua("return #floats()"))
  wrong()
end)

test("a failure shows once, usage updates show nothing", function()
  agents(RUNNING)
  child.lua("for _ = 1, 20 do require('straps-org.records').change(101, { has_ended = false }) end")
  vim.wait(80)
  T.eq(true, child.lua("return #floats()") <= 1)
  child.lua("live.x.phase = 'failed' require('straps-org.records').change(101, { phase = 'failed' }) _G.keeps = true watch()")
  vim.wait(900)
  local frames = vim.tbl_filter(function(each) return each[2] > 0 end, child.lua("return frames"))
  T.eq(true, with(frames, "⟧!  "))
  quiet()
end)

test("an assignment lets Cinch walk in, one that is taken back does not", function()
  agents("{}")
  child.lua([[live.x = { session = 101, phase = "running", seconds = 0, usage = { requests = 0, input = 0, output = 0 }, complete = true }
    records = require("straps-org.records")
    records.open({ session = 101, id = "x", name = "Target 7k2m", file = vim.api.nvim_buf_get_name(0), phase = "running" })
    records.undo(101)
    _G.keeps = true watch()]])
  vim.wait(400)
  T.eq(false, vim.iter(child.lua("return frames")):any(function(each) return each[2] > 0 end))
  child.lua([[records.open({ session = 101, id = "x", name = "Target 7k2m", file = vim.api.nvim_buf_get_name(0), phase = "running" }) watch()]])
  vim.wait(1200)
  local places = {}
  for _, each in ipairs(child.lua("return frames")) do
    local at = each[2] == 2 and each[3][1]:find("⟦•╸", 1, true)
    if at then places[at] = true end
  end
  T.eq(true, vim.tbl_count(places) > 5)
end)

test("agenda rows show the sign, and a tool call does not end it", function()
  begin({ ["work.org"] = { "* TODO Target", "SCHEDULED: <" .. TODAY .. ">", "* DOING Work", "SCHEDULED: <" .. TODAY .. ">", ":PROPERTIES:",
    ":ID: x", ":AGENT: Work 7k2m", ":END:" } })
  stub.load(child, RUNNING)
  child.lua("motion.setup() require('straps-org.agenda').open({ window = 'only', span = 'day', parts = { { type = 'agenda' } } })")
  vim.wait(300)
  for line, each in ipairs(child.lines()) do if each:find("Target", 1, true) then child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", line) end end
  T.eq({}, child.lua([[
    local out, agenda = {}, require("straps-org.agenda")
    motion.stop()
    vim.cmd("redraw")
    for line = 1, vim.api.nvim_buf_line_count(0) do
      local parts = agenda.strap_at(vim.api.nvim_get_current_win(), line - 1)
      for _, name in ipairs({ "sign", "strap" }) do
        local part = parts and parts[name]
        for index, cell in ipairs(part and part.cells or {}) do
          if vim.fn.screenstring(part.row, part.col + index - 1) ~= cell[1] then out[#out + 1] = line .. name end
        end
      end
    end
    return out
  ]]))
  child.lua([[_G.keeps = true watch() vim.api.nvim_input("t")
    vim.defer_fn(function() say("x", live.x) end, 200) vim.defer_fn(function() say("x", live.x) end, 260)]])
  vim.wait(1100)
  local marked = vim.tbl_filter(function(each) return each[2] > 1 end, child.lua("return frames"))
  T.eq(true, #marked > 0 and marked[#marked][1] - marked[1][1] > 300)
end)

test("a request ends an effect on its rows and is seen in time", function()
  agents([[{ x = { session = 101, phase = "waiting", seconds = 12, usage = { requests = 1, input = 700, output = 20 }, complete = true,
    request = { kind = "permission", id = 7, title = "Run", text = "ls", answerable = true } } }]])
  vim.wait(700)
  T.eq(true, child.lua([[local screen = require("straps-org.screen")
    local row = require("straps-org.view").strap_at(vim.api.nvim_get_current_win(), 0).sign.row
    return screen.has_request(row + 1, row + 4) and not screen.has_request(row, row)]]))
  T.eq({ true, true }, child.lua("return { is_seen(101, 7, 'ls') }"))
  begin({ ["work.org"] = { "* TODO Target" } })
  open(nil, 1)
  child.lua("watch() vim.api.nvim_input(',t')")
  vim.wait(150)
  T.eq(2, child.lua("return #floats()"))
  child.lua("local screen = require('straps-org.screen') _G.has_request = screen.has_request screen.has_request = function() return true end")
  vim.wait(80)
  T.eq(0, child.lua("return #floats()"))
  vim.wait(300)
  local frames = play(",T")
  child.lua("require('straps-org.screen').has_request = has_request")
  T.eq({}, frames)
end)

test("one timer, twice a second while an agent works", function()
  agents(RUNNING)
  child.lua("motion.setup() require('straps-org.records').change(101, { phase = 'running' })")
  vim.wait(600)
  local function timers(time)
    child.lua([=[
      _G.late, _G.new_timer = {}, vim.uv.new_timer
      vim.uv.new_timer = function() late[#late + 1] = math.floor(vim.uv.hrtime() / 1e6 % 500 / 400) return new_timer() end
    ]=])
    vim.wait(time)
    return child.lua("vim.uv.new_timer = new_timer return late")
  end
  local count = #timers(1000)
  T.eq({ true, count }, { count >= 1 and count <= 4, count })
  T.eq({ 0, 0, 0, 0 }, vim.list_slice(timers(2250), 1, 4))
  child.keys("zc")
  figures(1)
  T.eq({ 1, true }, child.lua("return { #floats(), motion.is_moving() }"))
  child.lua("vim.cmd('enew') vim.wait(100)")
  rest(1100)
  T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
  child.lua("vim.cmd('buffer #')")
  figures(1)
  T.eq({ 1, true }, child.lua("return { #floats(), motion.is_moving() }"))
  child.lua("vim.cmd('tabnew')")
  rest(1100)
  T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
end)

test("the keys arrive in order and the text stays", function()
  local lines = { "* TODO Target" }
  for index = 1, 60 do lines[#lines + 1] = "line " .. index end
  begin({ ["work.org"] = lines })
  open(nil, 1)
  child.lua("vim.api.nvim_input(',t') vim.wait(80)")
  child.lua("vim.api.nvim_input('jA' .. (...))", (" abcdefghi"):rep(20))
  vim.wait(900)
  child.keys("<Esc>")
  T.eq(true, child.text():find((" abcdefghi"):rep(20), 1, true) ~= nil)
  quiet()
end)

test("eight thousand lines and six working agents cost a key less than a millisecond", function()
  local lines, live = {}, {}
  for index = 1, 6 do
    vim.list_extend(lines, { "* DOING Target " .. index, ":PROPERTIES:", ":ID: a" .. index, (":AGENT: Target %d 7k2m"):format(index), ":END:", "Text" })
    live[index] = ("a%d = { session = %d, phase = 'running', seconds = 700, usage = { requests = 1, input = 1, output = 1 }, complete = true }")
      :format(index, 200 + index)
  end
  for index = #lines, 8000 do lines[index + 1] = "line " .. index end
  local function median(motion)
    begin({ ["work.org"] = lines }, "motion = " .. tostring(motion))
    stub.load(child, "{ " .. table.concat(live, ", ") .. " }")
    child.lua("motion.setup()")
    open()
    figures(motion and 6 or 0)
    return child.lua([[
      local times = {}
      for index = 1, 200 do
        local began = vim.uv.hrtime()
        vim.api.nvim_feedkeys(index % 40 < 20 and "j" or "k", "xt", false)
        vim.cmd("redraw")
        times[index] = (vim.uv.hrtime() - began) / 1e6
        if index % 10 == 0 then vim.wait(1) end
      end
      table.sort(times)
      return times[100]
    ]])
  end
  local without, with_motion = median(false), median(true)
  if vim.env.TIMES then io.stdout:write(("median key: %.2f ms without, %.2f ms with\n"):format(without, with_motion)) end
  T.eq({ true, with_motion }, { with_motion - without < 1, with_motion })
end)

local EYECANDY = vim.fs.joinpath(vim.fs.dirname(vim.env.STRAPS or "/nowhere/x"), "straps-eyecandy")

test("the rope reaches the session's window", function()
  agents("{}")
  child.lua([[
    package.loaded["straps_eyecandy.config"] = { values = { animate = true, rope = true } }
    package.loaded["straps_eyecandy.rope"] = { cells = function(from, to, t, group, width, height)
      _G.rope = { from, to, t, width, height }
      return { [to.row] = { [to.col] = { "R", group } } }
    end }
    _G.org = vim.api.nvim_get_current_win()
    vim.cmd("botright vsplit | enew")
    _G.session = vim.api.nvim_get_current_buf()
    local info = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
    _G.goal = { info.winrow - 1, info.wincol + info.textoff - 1 }
    vim.api.nvim_set_current_win(org)
    vim.cmd("redraw")
    live.x = { session = session, phase = "running", seconds = 0, usage = { requests = 0, input = 0, output = 0 }, complete = true }
    require("straps-org.records").open({ session = session, id = "x", name = "Target 7k2m", file = vim.api.nvim_buf_get_name(0), phase = "running" })
  ]])
  vim.wait(400)
  local found = child.lua([[
    local win = floats()[1]
    local at = vim.api.nvim_win_get_config(win)
    local row, col = type(at.row) == "table" and at.row[false] or at.row, type(at.col) == "table" and at.col[false] or at.col
    return { row + rope[2].row, col + rope[2].col, vim.wo[win].winblend, rope[3] <= 1500 }
  ]])
  local goal = child.lua("return goal")
  T.eq({ goal[1], goal[2], 100, true }, found)
  vim.wait(900)
  child.lua("package.loaded['straps_eyecandy.config'], package.loaded['straps_eyecandy.rope'] = nil, nil")
  T.eq(true, child.lua("return #floats()") <= 1)
end)

test("the popup menu and the command-line window end in no error and leave no window", function()
  for _, keys in ipairs({ "o<C-n>", "q:" }) do
    begin({ ["work.org"] = { "* TODO Target", "Targets Target" } })
    open(nil, 1)
    child.lua("vim.o.complete = '.' vim.v.errmsg = '' watch() vim.api.nvim_input(',t')")
    vim.wait(120)
    T.eq(true, child.lua("return #floats() > 0"))
    child.lua("vim.api.nvim_input(...)", keys)
    vim.wait(100)
    T.eq(true, child.lua("return vim.fn.pumvisible() == 1 or vim.fn.getcmdwintype() ~= ''"))
    rest(800)
    T.eq({ 0, false, "" }, child.lua("return { #floats(), motion.is_moving(), vim.v.errmsg }"))
    child.lua("vim.api.nvim_input(...)", keys == "q:" and "<C-c><C-c>" or "<Esc>")
    vim.wait(100)
    T.eq(0, child.lua("return #floats()"))
  end
end)

test("the effect lies on its row with scrolloff 10", function()
  local lines = {}
  for index = 1, 60 do lines[index] = "line " .. index end
  lines[40] = "* TODO Target"
  begin({ ["work.org"] = lines })
  child.lua("vim.o.scrolloff = 10")
  open(nil, 40)
  T.eq(true, #play(",t") > 0)
  quiet()
end)

local HOLED = { "* TODO Target one", "Text of one", "* TODO Second", "Text of two", "* TODO Third", "Text of three", "line 7", "line 8" }

local HOLE = [[
  function _G.holes()
    local out = {}
    for _, win in ipairs(floats()) do
      local at = vim.api.nvim_win_get_config(win)
      if at.zindex == 6 then
        local row = type(at.row) == "table" and at.row[false] or at.row
        out[#out + 1] = { row + 1, at.height, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, 1, false)[1] }
      end
    end
    return out
  end
]]

local function holed(lines, line, options)
  begin({ ["work.org"] = lines or HOLED }, options)
  child.lua(HOLE)
  open(nil, line or 1)
end

local function first_hole(keys, wait)
  child.lua("vim.api.nvim_input(...)", keys)
  vim.wait(wait or 90)
  return child.lua("return holes()")
end

local function no_hole()
  rest(600)
  T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
  T.eq({}, child.lua("return vim.fn.getmatches()"))
end

test("an archived heading falls into a hole at its place", function()
  holed(nil, 3)
  local before = seen()
  child.lua("_G.wins, _G.bufs, _G.done_at = #vim.api.nvim_list_wins(), #vim.api.nvim_list_bufs(), nil")
  local found = first_hole(",$")
  T.eq({ 1, 3, 2 }, { #found, found[1][1], found[1][2] })
  T.eq({ true, false }, { found[1][3]:find("⟦ Second ⟧", 1, true) ~= nil, child.text():find("Second", 1, true) ~= nil })
  T.eq({ before.win, before.mode }, { seen().win, seen().mode })
  no_hole()
  T.eq({ true, true }, child.lua("return { #vim.api.nvim_list_wins() <= wins + 1, #vim.api.nvim_list_bufs() <= bufs + 2 }"))
  T.eq({ "* TODO Target one", "Text of one", "* TODO Third" }, vim.list_slice(child.lines(), 1, 3))
end)

test("the command opens the same hole", function()
  holed(nil, 3)
  T.eq(3, (first_hole(":Org archive<CR>")[1] or {})[1])
  no_hole()
end)

test("the hole is over within half a second", function()
  holed(nil, 3)
  child.lua([[
    _G.took = nil
    local began, timer = nil, vim.uv.new_timer()
    vim.api.nvim_create_autocmd("User", { once = true, pattern = "StrapsOrgChanged", callback = function() began = vim.uv.hrtime() end })
    local had = false
    timer:start(0, 2, vim.schedule_wrap(function()
      if timer:is_closing() then return end
      local now = #floats() > 0
      if had and not now then took = (vim.uv.hrtime() - began) / 1e6 timer:close() end
      had = now
    end))
  ]])
  first_hole(",$", 900)
  local took = child.lua("return took")
  T.eq({ true, took }, { took ~= vim.NIL and took > 350 and took <= 500, took })
end)

test("a key, a change, a scroll, a window or another tab shows the headings at once", function()
  for _, code in ipairs({ "vim.api.nvim_input('j')", "vim.api.nvim_input('ix')", "vim.api.nvim_input('u')", "vim.api.nvim_buf_set_lines(0, -1, -1, false, { 'x' })",
    "vim.cmd('normal! \5')", "vim.cmd('split')", "vim.cmd('tabnew')", "vim.o.columns = 90", "vim.api.nvim_exec_autocmds('FocusLost', {})" }) do
    local lines = vim.list_slice(HOLED)
    for index = 9, 60 do lines[index] = "line " .. index end
    holed(lines, 3)
    T.eq({ code, 1 }, { code, #first_hole(",$") })
    child.lua(code)
    child.lua("vim.cmd('redraw')")
    T.eq({ code, 0 }, { code, child.lua("return #holes()") })
    vim.wait(60)
    T.eq({ code, 0 }, { code, child.lua("return #holes()") })
    child.lua("vim.api.nvim_input('<Esc>')")
    vim.wait(20)
    child.lua("vim.cmd('silent! tabonly | silent! only') vim.api.nvim_exec_autocmds('FocusGained', {})")
    no_hole()
  end
end)

test("the hole covers the rows of the heading, at most eight, and none below the window", function()
  local lines = { "* TODO Target" }
  for index = 2, 20 do lines[index] = "line " .. index end
  lines[21] = "* TODO Next"
  holed(lines, 1)
  T.eq({ 1, 8 }, vim.list_slice(first_hole(",$")[1], 1, 2))
  no_hole()
  holed(lines, 1)
  child.keys("zc")
  settle()
  T.eq({ 1, 1 }, vim.list_slice(first_hole(",$")[1], 1, 2))
  no_hole()
  holed(nil, 5)
  child.lua("vim.cmd('botright split') vim.cmd('wincmd k') vim.cmd('resize 3') vim.cmd('normal! zt')")
  settle()
  T.eq({ 1, 3 }, vim.list_slice(first_hole(",$")[1], 1, 2))
  no_hole()
end)

local ARCHIVE = [[
  package.loaded["straps.protected_paths"] = { match = function() end }
  function _G.archive(actor, ...)
    local edit, path = require("straps-org.edit"), vim.uv.fs_realpath(vim.fn.getcwd() .. "/work.org")
    local out = {}
    for _, title in ipairs({ ... }) do
      local at = { path = type(title) == "table" and title or { title } }
      local outline = require("straps-org.index").fresh(path).outline
      local _, heading = require("straps-org.address").find(outline, at)
      local revisions = require("straps-org.address").revisions(outline, heading)
      edit.apply({ actor = actor == "agent" and { kind = "agent", session = 101 } or { kind = "user" }, origin = actor ~= "agent" and "agenda" or nil,
        file = path, transfer = { op = "archive", at = at, revisions = revisions } }, function(result) out[#out + 1] = result.ok or result.message end)
    end
    return out
  end
]]

test("an agent's archive shows a hole, one outside the screen does not", function()
  holed(nil, 6)
  child.lua(ARCHIVE)
  T.eq({ true }, child.lua("return archive('agent', 'Second')"))
  vim.wait(90)
  T.eq(3, (child.lua("return holes()")[1] or {})[1])
  no_hole()
  local lines = { "* TODO Second" }
  for index = 2, 90 do lines[index] = "* TODO line " .. index end
  holed(lines, 80)
  child.lua(ARCHIVE)
  T.eq({ true }, child.lua("return archive('agent', 'Second')"))
  vim.wait(90)
  T.eq({}, child.lua("return holes()"))
  no_hole()
  holed({ "* TODO Top", "** TODO Second", "Text", "* TODO Third" }, 1)
  child.keys("zc")
  settle()
  child.lua(ARCHIVE)
  T.eq({ true }, child.lua("return archive('agent', { 'Top', 'Second' })"))
  vim.wait(90)
  T.eq({}, child.lua("return holes()"))
  no_hole()
end)

test("a refused archive, an undo and an archive over a request show no hole", function()
  holed(nil, 3)
  child.lua(ARCHIVE)
  child.lua("local transfer = require('straps-org.transfer') _G.between = transfer.between transfer.between = function() return nil, { reason = 'x', message = 'no' } end")
  local answer = child.lua("return archive('user', 'Second')")
  child.lua("require('straps-org.transfer').between = between")
  T.eq({ "no" }, answer)
  vim.wait(90)
  T.eq({}, child.lua("return holes()"))
  holed(nil, 3)
  child.keys(",$")
  no_hole()
  T.eq({}, first_hole("u"))
  T.eq(true, child.text():find("Second", 1, true) ~= nil)
  holed(nil, 3)
  child.lua("local screen = require('straps-org.screen') _G.has_request = screen.has_request screen.has_request = function(top, bottom) return top <= 4 and bottom >= 4 end")
  local found = first_hole(",$")
  child.lua("require('straps-org.screen').has_request = has_request")
  T.eq({}, found)
  no_hole()
end)

test("a request that appears ends the hole", function()
  holed(nil, 3)
  T.eq(1, #first_hole(",$"))
  child.lua("local screen = require('straps-org.screen') _G.has_request = screen.has_request screen.has_request = function() return true end")
  vim.wait(80)
  local found = child.lua("return holes()")
  child.lua("require('straps-org.screen').has_request = has_request")
  T.eq({}, found)
end)

test("no hole covers the line that the user types in", function()
  holed(nil, 5)
  child.lua(ARCHIVE)
  child.lua("vim.api.nvim_input('A')")
  vim.wait(40)
  T.eq({ true }, child.lua("return archive('user', 'Second')"))
  vim.wait(90)
  T.eq({ "i", {} }, { child.lua("return vim.api.nvim_get_mode().mode"), child.lua("return holes()") })
  child.lua("vim.api.nvim_input('<Esc>')")
  no_hole()
end)

test("several archived headings show one hole, at the first", function()
  for _, order in ipairs({ "'Third', 'Second', 'Target one'", "'Third', 'Second'", "'Second', 'Third'" }) do
    holed(nil, 7)
    child.lua(ARCHIVE)
    child.lua("archive('user', " .. order .. ")")
    vim.wait(90)
    local found = child.lua("return holes()")
    T.eq({ order, 1, order:find("Target") and 1 or 3 }, { order, #found, found[1] and found[1][1] })
    T.eq(true, found[1][3]:find(order:find("Target") and "Target one" or "Second", 1, true) ~= nil)
    no_hole()
  end
end)

local PLANNED = { "* TODO Target one", "SCHEDULED: <" .. TODAY .. ">", "* TODO Second", "SCHEDULED: <" .. TODAY .. ">", "* TODO Third", "SCHEDULED: <" .. TODAY .. ">" }

local function agenda_row(text)
  for line, each in ipairs(child.lines()) do if each:find(text, 1, true) then return line end end
end

local function planned()
  holed(PLANNED, 1)
  child.lua("require('straps-org.agenda').open({ window = 'only', span = 'day', parts = { { type = 'agenda' } } }) vim.cmd('only') vim.wait(200)")
  settle()
end

test("an archive from the agenda opens the hole on the row, and marked rows share one", function()
  planned()
  local row = agenda_row("Second")
  child.at(row)
  settle()
  local found = first_hole(",$", 120)
  T.eq({ row, 1, true }, { (found[1] or {})[1], (found[1] or {})[2], ((found[1] or {})[3] or ""):find("Second", 1, true) ~= nil })
  no_hole()
  T.eq(nil, agenda_row("Second"))
  planned()
  row = agenda_row("Second")
  for _, title in ipairs({ "Second", "Third" }) do
    child.at(agenda_row(title))
    child.keys("m")
  end
  settle()
  row = agenda_row("Second")
  found = first_hole(",$", 130)
  T.eq({ 1, row, true }, { #found, (found[1] or {})[1], ((found[1] or {})[3] or ""):find("Second", 1, true) ~= nil })
  no_hole()
  T.eq({ nil, true }, { agenda_row("Third"), agenda_row("Target one") ~= nil })
  planned()
  row = agenda_row("Second")
  child.lua(ARCHIVE)
  child.lua("archive('user', 'Second', 'Third')")
  vim.wait(120)
  found = child.lua("return holes()")
  T.eq({ 1, row }, { #found, (found[1] or {})[1] })
  no_hole()
end)

test("the hole waits until the agenda is written again", function()
  planned()
  child.at(agenda_row("Second"))
  settle()
  child.lua([=[
    local agenda = require("straps-org.agenda")
    _G.refresh = agenda.refresh
    agenda.refresh = function() vim.defer_fn(refresh, 70) end
  ]=])
  local found = first_hole(",$", 190)
  child.lua("require('straps-org.agenda').refresh = refresh")
  T.eq(1, #found)
  no_hole()
end)

test("motion = false opens no hole and reads no screen", function()
  holed(nil, 3, "motion = false")
  child.lua("_G.reads = 0 local real = require('straps-org.hole').text require('straps-org.hole').text = function(...) reads = reads + 1 return real(...) end")
  T.eq({}, first_hole(",$"))
  T.eq({ 0, false }, child.lua("return { reads, motion.is_moving() }"))
  T.eq(nil, child.text():find("Second", 1, true))
  holed(nil, 3)
  child.lua("vim.api.nvim_exec_autocmds('FocusLost', {})")
  T.eq({}, first_hole(",$"))
  T.eq({ 0, false }, child.lua("return { reads, motion.is_moving() }"))
  child.lua("vim.api.nvim_exec_autocmds('FocusGained', {})")
  holed(nil, 3)
  T.eq({ 1, 1 }, { #first_hole(",$"), child.lua("return reads") })
end)

local function broken(options, lines)
  lines = lines or { "* DOING Target", ":PROPERTIES:", ":ID: x", ":AGENT: Target 7k2m", ":END:", "Text" }
  begin({ ["work.org"] = lines }, options)
  child.lua("require('straps-org.mend').clear()")
  stub.load(child, RUNNING)
  child.lua("kids, work = {}, {} motion.setup()")
  open()
  child.lua("live.x.phase = 'failed' require('straps-org.records').change(101, { phase = 'failed' })")
  vim.wait(60)
  rest(700)
  child.lua("vim.cmd('redraw')")
end

local LEVEL2 = { "* TODO Parent", "** DOING Target", ":PROPERTIES:", ":ID: x", ":AGENT: Target 7k2m", ":END:", "Text", "** TODO Other" }

test("the user finishes a heading after its run failed: Cinch sews it", function()
  broken()
  T.eq({ true, false }, { child.screen()[1]:find("failed", 1, true) ~= nil, child.screen()[1]:find("╫", 1, true) ~= nil })
  local frames = play(",t")
  T.eq({ true, true, true, true }, { with(frames, "⟦•╸•⟧╱ ╳"), with(frames, "╳╲"), with(frames, "╫╲"), with(frames, "⟦^╹^⟧╯═╫") })
  T.eq({ true, true, false }, { child.screen()[1]:find("╫ finished", 1, true) ~= nil, child.screen()[1]:find("⟦^╹^⟧═", 1, true) ~= nil,
    child.screen()[1]:find("failed", 1, true) ~= nil })
  T.eq({ nil, nil }, { child.text():find("╫", 1, true), child.text():find("╳", 1, true) })
  quiet()
  child.lua("require('straps-org.records').change(101, { has_ended = false })")
  child.keys("zc")
  settle()
  T.eq(true, child.screen()[1]:find("╫ finished", 1, true) ~= nil)
end)

test("a repeated task forgets its failure", function()
  broken(nil, { "* DOING Target", "SCHEDULED: <" .. TODAY .. " +1d>", ":PROPERTIES:", ":ID: x", ":AGENT: Target 7k2m", ":END:", "Text" })
  local frames = play(",t")
  T.eq({ true, false }, { #frames > 0, with(frames, "╫") })
  child.lua("vim.api.nvim_buf_set_lines(0, 1, 2, false, {})")
  settle()
  T.eq(nil, child.text():find("+1d", 1, true))
  frames = play(",t")
  T.eq(false, with(frames, "╫"))
end)

test("the sign and the parent's stitch show the seam at level 2, also with motion = false", function()
  for _, motion in ipairs({ "true", "false" }) do
    broken("motion = " .. motion, LEVEL2)
    child.at(2)
    T.eq({ motion, true, false }, { motion, child.screen()[2]:find("╳ Target", 1, true) ~= nil, child.screen()[1]:find("╫", 1, true) ~= nil })
    local frames = play(",t")
    T.eq({ motion, motion == "true", motion == "true" }, { motion, #frames > 0, with(frames, "╱ Target") })
    T.eq({ motion, true, true }, { motion, child.screen()[2]:find("╫ Target", 1, true) ~= nil, child.screen()[1]:find("⟧━╫━━━∘", 1, true) ~= nil })
    T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
    child.lua("vim.api.nvim_input(',T')")
    vim.wait(700)
    T.eq({ motion, true, false }, { motion, child.screen()[2]:find("╳ Target", 1, true) ~= nil, child.screen()[1]:find("╫", 1, true) ~= nil })
  end
end)

test("a later run that finishes the heading is sewn at its end, a new failure tears it again", function()
  broken(nil, LEVEL2)
  child.at(2)
  child.lua("live.x.phase = 'running' require('straps-org.records').change(101, { phase = 'running' })")
  vim.wait(100)
  local frames = play(",t")
  T.eq({ false, false }, { with(frames, "╱ Target"), child.screen()[2]:find("╫ Target", 1, true) ~= nil })
  child.lua("_G.keeps = true watch() live.x.phase = 'finished' require('straps-org.records').change(101, { phase = 'finished' })")
  vim.wait(900)
  child.lua("_G.keeps = false")
  frames = vim.tbl_filter(function(each) return each[2] > 0 end, child.lua("return frames"))
  T.eq({ true, true }, { with(frames, "╱ Target"), child.screen()[2]:find("╫ Target", 1, true) ~= nil })
  child.lua("_G.keeps = true watch() live.x.phase = 'running' require('straps-org.records').change(101, { phase = 'running' }) vim.wait(50)"
    .. " live.x.phase = 'finished' require('straps-org.records').change(101, { phase = 'finished' })")
  vim.wait(700)
  child.lua("_G.keeps = false")
  T.eq(false, with(child.lua("return frames"), "╱ Target"))
  child.lua("live.x.phase = 'failed' require('straps-org.records').change(101, { phase = 'failed' })")
  vim.wait(700)
  T.eq({ true, false }, { child.screen()[2]:find("╳ Target", 1, true) ~= nil, child.screen()[1]:find("╫", 1, true) ~= nil })
end)

test("a parent shows the seam of a child that is outside its window", function()
  local lines = { "* TODO Parent" }
  for index = 1, 70 do lines[#lines + 1] = "Text " .. index end
  vim.list_extend(lines, { "** DOING Target", ":PROPERTIES:", ":ID: x", ":AGENT: Target 7k2m", ":END:", "Text" })
  broken("motion = false", lines)
  child.lua("vim.cmd('split') vim.cmd('normal! gg') vim.cmd('wincmd j')")
  child.at(72)
  settle()
  T.eq(nil, child.screen()[1]:find("╫", 1, true))
  child.lua("vim.cmd('Org next_state')")
  settle()
  local shown = child.screen()[1]
  child.lua("vim.cmd('only')")
  T.eq({ shown, true }, { shown, shown:find("⟧━╫━━━", 1, true) ~= nil })
end)

test("done without a failure, and a dropped heading, show no seam", function()
  agents(RUNNING)
  child.lua("require('straps-org.mend').clear() live.x.phase = 'finished' require('straps-org.records').change(101, { phase = 'finished' })")
  vim.wait(100)
  local frames = play(",t")
  T.eq({ true, false, nil }, { #frames > 0, with(frames, "╳"), child.screen()[1]:find("╫", 1, true) })
  broken(nil, { "* ASKED Target", ":PROPERTIES:", ":ID: x", ":AGENT: Target 7k2m", ":END:", "Text" })
  frames = play(",t")
  T.eq({ "* CANCELLED Target", false, nil }, { child.lines()[1], with(frames, "╫"), child.screen()[1]:find("╫", 1, true) })
end)

test("the seam in the agenda", function()
  local lines = { "* DOING Target", "SCHEDULED: <" .. TODAY .. ">", ":PROPERTIES:", ":ID: x", ":AGENT: Target 7k2m", ":END:", "Text" }
  broken(nil, lines)
  child.lua("require('straps-org.agenda').open({ window = 'only', span = 'day', parts = { { type = 'agenda' } } }) vim.cmd('only') vim.wait(200)")
  local row = agenda_row("Target")
  child.at(row)
  settle()
  T.eq(true, child.lines()[row]:find("╳ Target", 1, true) ~= nil)
  local frames = play("t")
  T.eq({ true, true }, { with(frames, "╱ Target"), child.lines()[row]:find("╫ Target", 1, true) ~= nil })
end)

local LAYER = [[
  function _G.lit()
    local out = {}
    for _, win in ipairs(floats()) do
      local at = vim.api.nvim_win_get_config(win)
      out[#out + 1] = (type(at.row) == "table" and at.row[false] or at.row) + 1
    end
    table.sort(out)
    return out
  end
  function _G.watch_lit()
    local lit_before = {}
    _G.seen_rows = {}
    vim.api.nvim_set_decoration_provider(vim.api.nvim_create_namespace("lit"), { on_end = function()
      local now = {}
      for _, row in ipairs(lit()) do
        now[row] = true
        if lit_before[row] then seen_rows[line_at(row):match("%u%l+") or "?"] = true end
      end
      lit_before = now
    end })
  end
]]

local function working_agents(count, more, options)
  local lines, live = {}, {}
  for index = 1, count do
    vim.list_extend(lines, { "* DOING Target " .. index, ":PROPERTIES:", ":ID: a" .. index, (":AGENT: Target %d 7k2m"):format(index), ":END:", "Text" })
    live[index] = ("a%d = { session = %d, phase = 'running', seconds = 700, usage = { requests = 1, input = 1, output = 1 }, complete = true }")
      :format(index, 200 + index)
  end
  for index = 1, more or 0 do lines[#lines + 1] = "line " .. index end
  begin({ ["work.org"] = lines }, options)
  child.lua(LAYER)
  stub.load(child, "{ " .. table.concat(live, ", ") .. " }")
  child.lua("motion.setup()")
  open()
  figures(math.min(count, 6))
end

test("more effects than may play leave no window behind", function()
  local day = "SCHEDULED: <" .. TODAY .. ">"
  local function agenda(lines)
    begin({ ["work.org"] = lines })
    child.lua("motion.setup() require('straps-org.agenda').open({ window = 'only', span = 'day', parts = { { type = 'agenda' } } }) vim.wait(300)")
  end
  local function press(name, key)
    child.at(agenda_row(name))
    child.lua("vim.api.nvim_input(...)", key)
  end
  agenda({ "* TODO Alpha", day, "* TODO Beta", day, "* TODO Gamma", day, "* TODO Parent", day, "** TODO Delta", day, "** DONE Old" })
  for _, name in ipairs({ "Alpha", "Beta", "Gamma", "Delta" }) do
    press(name, "t")
    vim.wait(60)
  end
  T.eq(true, child.lua("return #floats()") > 0)
  rest(1800)
  T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
  agenda({ "* TODO Parent " .. ("long words "):rep(8), day, "** TODO Child", day })
  press("Child", "t")
  vim.wait(600)
  T.eq(true, child.lua("return #floats()") > 0)
  press("Child", "T")
  vim.wait(60)
  press("Child", "t")
  rest(1800)
  T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
end)

test("the same windows serve all figures, also after a pause", function()
  working_agents(3, 100)
  local made = child.lua([[
    _G.made, _G.open_win, motion.TICK, motion.QUIET, motion.STEP = 0, vim.api.nvim_open_win, 1, 1, 20
    vim.api.nvim_open_win = function(...) made = made + 1 return open_win(...) end
    local shown = 0
    for round = 1, 60 do
      if round % 3 == 0 then
        vim.api.nvim_exec_autocmds("FocusLost", {})
        vim.api.nvim_exec_autocmds("FocusGained", {})
      else
        vim.api.nvim_feedkeys(vim.keycode(round % 3 == 1 and "<C-e>" or "<C-y>"), "xt", false)
      end
      vim.cmd("redraw")
      if #floats() == 0 then shown = shown + 1 end
      vim.wait(200, function() return #floats() > 0 end, 2)
    end
    vim.api.nvim_open_win, motion.TICK, motion.QUIET, motion.STEP = open_win, 33, 150, 500
    return { made, shown > 40, #floats() }
  ]])
  T.eq({ 0, true, 3 }, made)
  child.lua("require('straps-org.config').options().motion = false motion.setup()")
  T.eq(0, child.lua("return #vim.tbl_filter(function(win) return vim.w[win].straps_eyecandy_overlay end, vim.api.nvim_list_wins())"))
end)

test("the first six of eight working figures move", function()
  working_agents(8)
  child.lua("local view = require('straps-org.view') _G.old_rows = view.working_rows view.working_rows = function(win) return vim.fn.reverse(old_rows(win)) end")
  local rows = child.lua("vim.o.lines = 60 vim.cmd('redraw') vim.wait(1200) return lit()")
  child.lua("require('straps-org.view').working_rows = old_rows")
  local names = child.lua("return vim.tbl_map(line_at, ...)", rows)
  T.eq(6, #names)
  for index, line in ipairs(names) do T.eq({ index, true }, { index, line:find("Target " .. index, 1, true) ~= nil }) end
end)

test("the figures rest while the text changes and move again a second later", function()
  working_agents(3)
  T.eq(3, child.lua("return #floats()"))
  for _ = 1, 4 do
    child.lua("vim.api.nvim_input('GAx<Esc>')")
    vim.wait(250)
    T.eq(0, child.lua("return #floats()"))
  end
  figures(3)
end)

test("a parent's effect follows its heading and never lights another", function()
  for _, case in ipairs({ { "ggyyP", { "Child", "Parent" } }, { "ggdd", { "Child", "Parent" } }, { "3G4dd", { "Child" } } }) do
    begin({ ["work.org"] = { "* TODO Alpha", "* TODO Beta", "* TODO Parent", "** TODO Child", "Text", "* TODO Omega" } })
    child.lua(LAYER)
    open(nil, 4)
    child.lua("vim.o.scrolloff = 10")
    child.lua("watch_lit() vim.api.nvim_input(',t')")
    vim.wait(200)
    child.lua("vim.api.nvim_input(...)", case[1])
    rest(1000)
    local all = child.lua("vim.api.nvim_set_decoration_provider(vim.api.nvim_create_namespace('lit'), {}) return vim.tbl_keys(seen_rows)")
    table.sort(all)
    T.eq({ case[1], case[2] }, { case[1], all })
    quiet()
    T.eq({}, child.lua("return vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace('straps-org-motion-places'), 0, -1, {})"))
  end
end)

test("floats of other plugins cover figures and effects", function()
  agents(RUNNING, 20)
  child.lua([[local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { ("CONTEXT "):rep(13) })
    vim.api.nvim_open_win(buf, false, { relative = "win", win = 0, row = 0, col = 0, width = 100, height = 1, zindex = 20, focusable = false, style = "minimal" })
    motion.setup() require("straps-org.records").change(101, { phase = "running" })]])
  vim.wait(700)
  T.eq({ 1, ("CONTEXT "):rep(13):sub(1, 100) }, child.lua("vim.cmd('redraw') return { #floats(), line_at(1) }"))
end)

local GROUNDS = {
  "vim.wo.cursorline = true vim.api.nvim_set_hl(0, 'CursorLine', { bg = '#334455' })",
  "vim.api.nvim_set_hl(0, 'NormalNC', { bg = '#550000' }) vim.api.nvim_set_hl(0, 'Normal', { bg = '#111111' })",
  "vim.wo.winhighlight = 'Normal:Visual' vim.api.nvim_set_hl(0, 'Visual', { bg = '#777777' })",
  "vim.wo.cursorline = true vim.wo.winhighlight = 'CursorLine:Pmenu' vim.api.nvim_set_hl(0, 'Pmenu', { bg = '#00aa00' })",
}

local GROUND = [[
  function _G.grounds()
    vim.cmd("redraw!")
    return vim.tbl_map(function(win)
      local groups = {}
      for from, to in vim.wo[win].winhighlight:gmatch("([^:,]+):([^,]+)") do groups[from] = to end
      return ("%s %s %s %s"):format(groups.NormalFloat, groups.NormalNC, groups.CursorLine or "CursorLine", vim.wo[win].cursorline)
    end, floats())
  end
]]

test("a figure and an effect keep the background of their row", function()
  local expected = {
    { "Normal Normal CursorLine true", "Normal Normal CursorLine true" },
    { "Normal Normal CursorLine false", "Normal NormalNC CursorLine false" },
    { "Visual Visual CursorLine false", "Visual Visual CursorLine false" },
    { "Normal Normal Pmenu true", "Normal Normal Pmenu true" },
  }
  for index, ground in ipairs(GROUNDS) do
    agents(RUNNING, 10)
    child.lua(GROUND)
    child.lua(ground)
    child.lua("motion.setup() require('straps-org.records').change(101, { phase = 'running' })")
    figures(1)
    T.eq({ index, { expected[index][1] } }, { index, child.lua("return grounds()") })
    child.lua("vim.cmd('new | set nocursorline winhighlight= | redraw')")
    figures(1)
    T.eq({ index, "other", { expected[index][2] } }, { index, "other", child.lua("return grounds()") })
    child.lua("vim.cmd('only') vim.wo.winhighlight = '' vim.wo.cursorline = false")
    begin({ ["work.org"] = { "* TODO Target", "Text" } })
    open(nil, 1)
    child.lua(ground)
    child.lua("vim.api.nvim_input(',t')")
    vim.wait(250)
    T.eq({ index, "effect", { expected[index][1], expected[index][1] } }, { index, "effect", child.lua("return grounds()") })
    child.lua("vim.wo.winhighlight = '' vim.wo.cursorline = false")
    child.lua("for _, name in ipairs({ 'Normal', 'NormalNC', 'CursorLine' }) do vim.api.nvim_set_hl(0, name, {}) end")
  end
end)

test("the line of the cursor reaches an effect in the same draw", function()
  begin({ ["work.org"] = { "* TODO Target", "Text", "Text" } })
  child.lua(GROUND)
  open(nil, 1)
  child.lua("vim.wo.cursorline = true vim.cmd('redraw!') vim.api.nvim_input(',t')")
  vim.wait(200)
  for _, case in ipairs({ { 2, "false" }, { 1, "true" } }) do
    local line = "Normal Normal CursorLine " .. case[2]
    T.eq({ line, line }, child.lua("vim.api.nvim_win_set_cursor(0, { ..., 0 }) return grounds()", case[1]))
  end
  child.lua("vim.wo.cursorline = false")
end)

test("redraws of others start no timer while the agent is off the screen", function()
  agents(RUNNING, 100)
  child.lua("motion.setup() vim.cmd('redraw')")
  child.keys("G")
  vim.wait(900)
  child.lua("_G.made, _G.new_timer = 0, vim.uv.new_timer vim.uv.new_timer = function() made = made + 1 return new_timer() end")
  for _ = 1, 20 do
    child.lua("vim.api.nvim__redraw({ win = 0, valid = false, flush = true }) vim.uv.sleep(5)")
    vim.wait(20)
  end
  T.eq({ 0, 0 }, child.lua("vim.uv.new_timer = new_timer return { made, #floats() }"))
  child.keys("gg")
  figures(1)
end)

test("the figures come back at once with the focus", function()
  agents(RUNNING)
  child.lua("motion.setup() require('straps-org.records').change(101, { phase = 'running' })")
  figures(1)
  T.eq({ 1, 0, 1 }, child.lua([[
    local before = #floats()
    vim.api.nvim_exec_autocmds("FocusLost", {})
    local away = #floats()
    vim.api.nvim_exec_autocmds("FocusGained", {})
    vim.wait(150)
    return { before, away, #floats() }
  ]]))
end)

test("an effect takes the place of the figure", function()
  agents(RUNNING)
  child.lua("motion.setup() require('straps-org.records').change(101, { phase = 'running' })")
  figures(1)
  T.eq({ 1, 2 }, child.lua([[
    local before, buf = #floats(), vim.api.nvim_get_current_buf()
    vim.api.nvim_exec_autocmds("WinScrolled", {})
    motion.play({ name = "failed", in_buffer = function(shown) return shown == buf and 0 or nil end, in_agenda = function() return false end })
    vim.wait(100)
    return { before, #floats() }
  ]]))
end)

test("a run that is met after its failure shows no effect", function()
  agents("{}")
  child.lua([[watch()
    live.x = { session = 101, phase = "failed", seconds = 0, usage = { requests = 0, input = 0, output = 0 }, complete = true }
    require("straps-org.records").open({ session = 101, id = "x", name = "Target 7k2m", file = vim.api.nvim_buf_get_name(0), phase = "failed" })]])
  vim.wait(300)
  T.eq(0, child.lua("return last_shown()"))
end)

test("an effect ends when the strap under it changes in place", function()
  agents(RUNNING)
  child.lua("watch() vim.api.nvim_input(',t')")
  vim.wait(150)
  T.eq(2, child.lua("return #floats()"))
  child.lua("work[101] = 'exec' say('x', live.x)")
  child.lua("vim.wait(60) vim.cmd('redraw')")
  T.eq({ true, 0 }, { child.screen()[1]:find("⟦•╺•⟧", 1, true) ~= nil, child.lua("return #floats()") })
end)

local function rope_down()
  agents("{}")
  child.lua([[
    package.loaded["straps_eyecandy.config"] = { values = { animate = true, rope = true } }
    package.loaded["straps_eyecandy.rope"] = { cells = function() return {} end }
    function _G.ropes() return #vim.tbl_filter(function(win) return vim.wo[win].winblend == 100 end, floats()) end
    _G.org = vim.api.nvim_get_current_win()
    vim.cmd("botright 12split | enew")
    _G.session = vim.api.nvim_get_current_buf()
    vim.api.nvim_set_current_win(org)
    vim.cmd("redraw")
  ]])
end

local ASSIGN = [[
  live.x = { session = session, phase = "running", seconds = 0, usage = { requests = 0, input = 0, output = 0 }, complete = true }
  require("straps-org.records").open({ session = session, id = "x", name = "Target 7k2m", file = vim.api.nvim_buf_get_name(0), phase = "running" })
]]

local function end_rope() child.lua("motion.stop() package.loaded['straps_eyecandy.config'], package.loaded['straps_eyecandy.rope'] = nil, nil vim.cmd('only')") end

test("a rope that would cross a request leaves the way to Cinch", function()
  rope_down()
  child.lua("local screen = require('straps-org.screen') _G.has_request = screen.has_request screen.has_request = function(_, bottom) return bottom >= 5 end")
  child.lua(ASSIGN)
  vim.wait(300)
  local found = child.lua("return { #floats(), ropes() }")
  child.lua("require('straps-org.screen').has_request = has_request")
  end_rope()
  T.eq({ 2, 0 }, found)
end)

test("a rope ends when the session's window moves", function()
  rope_down()
  child.lua(ASSIGN)
  vim.wait(300)
  T.eq(1, child.lua("return ropes()"))
  child.lua("vim.api.nvim_win_set_height(vim.fn.win_findbuf(session)[1], 8) vim.cmd('redraw')")
  T.eq(0, child.lua("return ropes()"))
  end_rope()
end)

test("an effect in the agenda waits for the new state of its row", function()
  planned()
  child.at(agenda_row("Second"))
  settle()
  child.lua([[
    local agenda, is_written = require("straps-org.agenda"), false
    _G.refresh, _G.out, _G.poll = agenda.refresh, { early = 0, late = 0 }, vim.uv.new_timer()
    agenda.refresh = function() vim.defer_fn(function() is_written = true refresh() end, 70) end
    poll:start(0, 5, vim.schedule_wrap(function() if #floats() > 0 then out[is_written and "late" or "early"] = 1 end end))
    vim.api.nvim_input("t")
  ]])
  vim.wait(350)
  local found = child.lua("poll:stop() poll:close() require('straps-org.agenda').refresh = refresh return out")
  T.eq({ early = 0, late = 1 }, found)
end)

test("the hole does not take text that the screen does not show yet", function()
  holed(nil, 1)
  child.lua(ARCHIVE)
  child.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '* TODO New' }) archive('user', 'Second')")
  vim.wait(90)
  T.eq({ nil, {} }, { child.text():find("Second", 1, true), child.lua("return holes()") })
  no_hole()
end)

test("the hole ends when its window moves", function()
  holed(nil, 3)
  child.lua("vim.o.equalalways = true vim.o.lines = 31 vim.cmd('botright split | enew | wincmd p | wincmd = | redraw')")
  T.eq(1, #first_hole(",$"))
  T.eq({ true, true, true, 0 }, child.lua([[
    local win = vim.api.nvim_get_current_win()
    local before = { vim.api.nvim_win_get_height(win), vim.api.nvim_win_get_position(win)[1] }
    vim.cmd("wincmd r | redraw")
    return { win == vim.api.nvim_get_current_win(), vim.api.nvim_win_get_height(win) == before[1], vim.api.nvim_win_get_position(win)[1] > before[2], #holes() }
  ]]))
  child.lua("vim.cmd('only') vim.o.lines = 30")
end)

test("Cinch sews only a heading that is done when the run ends", function()
  broken(nil, LEVEL2)
  child.at(2)
  child.lua("live.x.phase = 'running' require('straps-org.records').change(101, { phase = 'running' })")
  vim.wait(100)
  play(",t", 700)
  play(",T", 700)
  T.eq("** DOING Target", child.lines()[2])
  child.lua("_G.keeps = true watch() live.x.phase = 'finished' require('straps-org.records').change(101, { phase = 'finished' })")
  vim.wait(800)
  child.lua("_G.keeps = false")
  T.eq(false, vim.iter(child.lua("return frames")):any(function(each) return each[2] > 0 end))
end)

test("a run that ends without the focus is not sewn later", function()
  broken(nil, LEVEL2)
  child.at(2)
  child.lua("live.x.phase = 'running' require('straps-org.records').change(101, { phase = 'running' })")
  vim.wait(100)
  play(",t", 700)
  child.lua("vim.api.nvim_exec_autocmds('FocusLost', {}) live.x.phase = 'finished' require('straps-org.records').change(101, { phase = 'finished' })")
  vim.wait(100)
  child.lua("vim.api.nvim_exec_autocmds('FocusGained', {}) _G.keeps = true watch() require('straps-org.records').change(101, { has_ended = true })")
  vim.wait(700)
  child.lua("_G.keeps = false")
  T.eq(false, vim.iter(child.lua("return frames")):any(function(each) return each[2] > 0 end))
  T.eq(true, child.screen()[2]:find("╫ Target", 1, true) ~= nil)
end)

local COPIES = { "** DONE Copy", ":PROPERTIES:", ":ID: x", ":AGENT: Copy 7k2m", ":END:", "* TODO Elsewhere", "** DONE Unharmed", ":PROPERTIES:", ":ID: x", ":END:" }

local function seams()
  local out = {}
  for _, line in ipairs(child.screen()) do
    if line:find("╫", 1, true) then out[#out + 1] = line:match("%u%l+") end
  end
  return out
end

test("only the heading that failed shows the seam, not the copies of its ID", function()
  for _, is_before in ipairs({ true, false }) do
    broken(nil, is_before and vim.list_extend(vim.list_slice(LEVEL2), COPIES) or LEVEL2)
    child.at(2)
    play(",t")
    if not is_before then
      local copies = vim.list_slice(COPIES)
      table.insert(copies, 2, child.lines()[3])
      T.eq(true, copies[2]:find("CLOSED", 1, true) ~= nil)
      child.lua("vim.api.nvim_buf_set_lines(0, -1, -1, false, ...)", copies)
    end
    settle()
    T.eq({ is_before, { "Parent", "Target" } }, { is_before, seams() })
    T.eq({ is_before, false }, { is_before, child.screen()[2]:find("failed", 1, true) ~= nil })
  end
end)

test("the seam returns with redo, and a state typed by hand has none", function()
  broken(nil, LEVEL2)
  child.at(2)
  play(",t")
  child.keys("u")
  settle()
  T.eq({}, seams())
  child.keys("<C-r>")
  settle()
  T.eq({ "Parent", "Target" }, seams())
  child.keys("u")
  child.lua("vim.api.nvim_buf_set_lines(0, 1, 2, false, { '** DONE Target' })")
  settle()
  T.eq({ "** DONE Target", {} }, { child.lines()[2], seams() })
end)

local BREAKS = {
  ["working rows"] = "local view = require('straps-org.view') old, view.working_rows = view.working_rows, boom",
  records = "local records = require('straps-org.records') old, records.all = records.all, boom",
  ["the background"] = "old, vim.api.nvim_get_hl = vim.api.nvim_get_hl, boom",
}
local MENDS = {
  ["working rows"] = "require('straps-org.view').working_rows = old",
  records = "require('straps-org.records').all = old",
  ["the background"] = "vim.api.nvim_get_hl = old",
}

test("an error while the screen is drawn stops the effects once and leaves the keys", function()
  for name, broken_part in pairs(BREAKS) do
    agents(RUNNING, 10)
    figures(1)
    child.notices()
    child.lua("vim.v.errmsg = '' _G.boom = function() error('boom') end " .. broken_part)
    if name == "working rows" then child.lua("motion.stop()") end
    child.keys("j")
    for _ = 1, 3 do
      child.lua("vim.cmd('redraw!') vim.wait(30)")
      T.eq({ name, false }, { name, waits_for_key() })
    end
    child.keys("Gox<Esc>")
    local state = child.lua([[return { motion.is_moving(), vim.fn.getline("$"), vim.v.errmsg,
      #vim.tbl_filter(function(win) return vim.w[win].straps_eyecandy_overlay end, vim.api.nvim_list_wins()) }]])
    child.lua(MENDS[name])
    T.eq({ name, { false, "x", "", 0 } }, { name, state })
    T.eq({ name, { "straps-org: the animations stopped after an error" } }, { name, child.notices() })
    child.keys("u")
    child.at(1)
    T.eq({ name, 0, true }, { name, #play(",t"), child.lua("return motion.before_archive(vim.api.nvim_buf_get_name(0), {}) == nil") })
    child.lua("motion.setup()")
  end
end)

test("an effect that cannot be prepared is left out without a message", function()
  local parts = {
    { "_G.old = motion.play motion.play = boom", "motion.play = old" },
    { "local view = require('straps-org.view') _G.old = view.strap_at view.strap_at = boom", "require('straps-org.view').strap_at = old" },
    { [=[_G.old = vim.api.nvim_buf_set_extmark
      vim.api.nvim_buf_set_extmark = function(buf, space, ...)
        if space == vim.api.nvim_get_namespaces()["straps-org-motion-places"] then error("boom") end
        return old(buf, space, ...)
      end]=], "vim.api.nvim_buf_set_extmark = old" },
  }
  for index, case in ipairs(parts) do
    begin({ ["work.org"] = { "* TODO Target" } })
    open(nil, 1)
    child.lua("vim.v.errmsg = '' _G.boom = function() error('boom') end " .. case[1])
    child.notices()
    local frames = play(",t")
    child.lua(case[2])
    T.eq({ index, 0, "* DONE Target" }, { index, #frames, child.lines()[1] })
    T.eq({ index, "", {}, false }, { index, child.lua("return vim.v.errmsg"), child.notices(), waits_for_key() })
  end
  T.eq(true, #play(",T") == 0 and #play(",t") > 0)
  agents(RUNNING)
  child.notices()
  child.lua("vim.v.errmsg = '' _G.old = motion.play motion.play = function() error('boom') end")
  child.lua("vim.schedule(function() require('straps-org.records').change(101, { phase = 'failed' }) end)")
  vim.wait(100)
  T.eq(false, waits_for_key())
  T.eq({ "", {} }, { child.lua("motion.play = old return vim.v.errmsg"), child.notices() })
end)

test("a request closes an open hole before it is drawn", function()
  begin({ ["work.org"] = { "* DOING Target", ":PROPERTIES:", ":ID: x", ":AGENT: Target 7k2m", ":END:", "Text", "* TODO Two", "text", "text", "* TODO Three" } })
  child.lua(HOLE)
  stub.load(child, RUNNING)
  child.lua("motion.setup()")
  open(nil, 7)
  T.eq(1, #first_hole(",$"))
  T.eq(0, child.lua("live.x.phase = 'waiting' require('straps-org.records').change(101, { phase = 'waiting' }) return #holes()"))
end)

test("an error of the hole does not stop the archive", function()
  for _, broken_part in ipairs({ "function() error('boom') end", "function() return function() error('boom') end end" }) do
    holed(nil, 3)
    child.lua(ARCHIVE)
    child.lua("vim.v.errmsg = '' _G.before_archive = motion.before_archive motion.before_archive = " .. broken_part)
    child.notices()
    local answer = child.lua("return archive('user', 'Second')")
    child.lua("motion.before_archive = before_archive")
    T.eq({ broken_part, { true }, nil, "", {} }, { broken_part, answer, child.text():find("Second", 1, true), child.lua("return vim.v.errmsg"), child.notices() })
  end
end)

test("together with straps-eyecandy", function()
  if not vim.uv.fs_stat(EYECANDY .. "/lua/straps_eyecandy/rope.lua") then
    io.stdout:write("not run: straps-eyecandy is not at " .. EYECANDY .. "\n")
    return
  end
  agents(RUNNING)
  child.lua([[
    vim.opt.runtimepath:append((...))
    vim.opt.runtimepath:append(vim.env.STRAPS)
    vim.opt.runtimepath:append(vim.fs.dirname((...)) .. "/straps-render.nvim")
    require("straps-render").setup()
    require("straps_eyecandy").setup({ critter = true })
  ]], EYECANDY)
  child.at(1)
  figures(1)
  T.eq({ 1, true }, child.lua("return { #floats(), package.loaded['straps_eyecandy.critter'] ~= nil }"))
  child.lua("vim.cmd('messages clear') vim.v.errmsg = ''")
  local frames = play(",t")
  T.eq(true, #frames > 0)
  T.eq("", child.lua("return vim.v.errmsg"))
  T.eq(nil, child.lua("return vim.api.nvim_exec2('messages', { output = true }).output"):match("[^\n]*E%d+:[^\n]*"))
  child.lua("require('straps_eyecandy.config').values.animate = false")
  rest(700)
  T.eq({ 0, false }, child.lua("return { #floats(), motion.is_moving() }"))
end)
