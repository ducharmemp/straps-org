local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local start = dofile(here .. "/child.lua").start
local test = T.test

local LONG = ("a plan stopped and its message is wider than the screen "):rep(3)

local function later(child, text, level)
  child.lua("local text, level = ... vim.schedule(function() require('straps-org.messages').show(text, level) end)", text, level)
end

local function with_child(run)
  local child = start(80, 24, true)
  child.lua("vim.keymap.set('n', 'Q', function() require('straps-org.messages').answer('answer') end)")
  local ok, err = xpcall(run, debug.traceback, child)
  child.stop()
  if not ok then error(err, 0) end
end

local function told(child, count)
  child.lua("local count = ... vim.wait(3000, function() return #_G.notices >= count end, 10)", count)
  return child.notices()
end

local function history(child) return child.lua("return vim.api.nvim_exec2('messages', { output = true }).output:gsub('\\n', '')") end

local function enter(child, keys, count)
  local mode = child.type(keys)
  for _ = 1, 100 do
    if mode:find("^r") then break end
    mode = child.type("", 30)
  end
  T.eq({ keys, "r" }, { keys, mode })
  child.type("<CR>", 60)
  T.eq({ keys, count }, { keys, #child.notices() })
  assert(history(child):find(LONG:sub(1, -2), 1, true), "the full text is not in :messages")
end

test("text typed while a wide message comes stays as it was typed", function()
  with_child(function(child)
    child.open("* A\nThe parser\nend")
    child.at(2)
    child.type("A")
    later(child, LONG)
    for char in (" drops dates"):gmatch(".") do T.eq("i", child.type(char == " " and "<Space>" or char, 40)) end
    T.eq({ "The parser drops dates", { 2, 22 } }, { child.lines()[2], child.cursor() })
    child.lua("vim.wait(500)")
    T.eq({}, child.notices())
    enter(child, "<Esc>", 1)
  end)
end)

test("no message comes in another mode, in an operator or after a register", function()
  with_child(function(child)
    child.open("one two\nthree\nfour")
    for _, each in ipairs({ { "R", "<Esc>" }, { "v", "<Esc>" }, { "V", "<Esc>" }, { "<C-v>", "<Esc>" }, { "gh", "<Esc>" }, { ":", "<Esc>" },
      { "/", "<Esc>" }, { "d", "<Esc>" }, { '"a', "<Esc>" }, { "i<C-o>", "<Esc><Esc>" } }) do
      local mode = child.type(each[1])
      local cursor = child.cursor()
      later(child, LONG)
      child.lua("vim.wait(500)")
      T.eq({ each[1], mode, {}, cursor }, { each[1], child.type(""), child.notices(), child.cursor() })
      enter(child, each[2], 1)
      T.eq({ each[1], "one two\nthree\nfour" }, { each[1], child.text() })
    end
  end)
end)

test("no message comes in Terminal mode", function()
  with_child(function(child)
    child.lua("vim.cmd('terminal cat')")
    T.eq("t", child.type("i", 100))
    later(child, LONG)
    child.lua("vim.wait(500)")
    T.eq({ "t", {} }, { child.type(""), child.notices() })
    enter(child, "<C-\\><C-n>", 1)
  end)
end)

test("a message waits until no key was typed for a moment", function()
  with_child(function(child)
    child.open("one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine")
    child.type("i")
    later(child, LONG)
    child.type("<Esc>")
    for _ = 1, 8 do T.eq("n", child.type("j", 100)) end
    T.eq({ 9, {} }, { child.cursor()[1], child.notices() })
    enter(child, "", 1)
  end)
end)

test("messages keep their order, and each comes once with its level", function()
  with_child(function(child)
    child.lua("_G.seen = {} vim.notify = function(...) table.insert(_G.seen, { ... }) end")
    child.type("i")
    later(child, "one", 2)
    later(child, "two")
    later(child, "three", 4)
    child.lua("vim.wait(300)")
    T.eq({}, child.lua("return _G.seen"))
    child.type("<Esc>")
    child.lua("vim.wait(3000, function() return #_G.seen >= 3 end)")
    child.lua("vim.wait(200)")
    T.eq({ { "one", 2 }, { "two", 3 }, { "three", 4 } }, child.lua("return _G.seen"))
  end)
end)

test("an answer comes at once and does not bring the messages that wait", function()
  with_child(function(child)
    child.lua("_G.seen = {} vim.notify = function(text) table.insert(_G.seen, text) end")
    child.lua("require('straps-org.messages').QUIET = 1500")
    child.type("i")
    later(child, "one")
    later(child, "two")
    child.type("<Esc>")
    child.type("Q")
    T.eq({ "answer" }, child.lua("return _G.seen"))
    later(child, "three")
    child.lua("vim.wait(50)")
    T.eq({ "answer" }, child.lua("return _G.seen"))
    child.lua("vim.wait(5000, function() return #_G.seen >= 4 end)")
    T.eq({ "answer", "one", "two", "three" }, child.lua("return _G.seen"))
  end)
end)

test("an answer comes at once in each mode", function()
  with_child(function(child)
    child.lua([=[
      _G.seen = {}
      vim.notify = function(text) table.insert(_G.seen, { text, vim.api.nvim_get_mode().mode }) end
      vim.keymap.set({ "i", "x", "s", "c", "o" }, "<F2>", function() require("straps-org.messages").answer("answer") end)
    ]=])
    child.open("one two")
    for _, each in ipairs({ { "i", "i" }, { "v", "v" }, { "gh", "s" }, { ":", "c" }, { "d", "no" } }) do
      child.type(each[1])
      child.type("<F2>")
      T.eq({ each[1], { { "answer", each[2] } } }, { each[1], child.lua("local seen = _G.seen _G.seen = {} return seen") })
      child.type("<C-\\><C-n>")
    end
  end)
end)

test("the pause begins when the message comes", function()
  with_child(function(child)
    child.open("one\ntwo\nthree")
    child.type("j", 500)
    later(child, LONG)
    vim.wait(100)
    T.eq({ {}, "n" }, { child.notices(), child.type("d", 100) == "no" and child.type("d", 100) })
    T.eq({ "one\nthree", {} }, { child.text(), child.notices() })
    enter(child, "", 1)
  end)
end)

local TYPED = { "jjwciwnew<Esc>jjdd", "jddkp", "jddu", "wdwwi abc<Esc>", "wwbcwxy<Esc>", "jozz top<Esc>kx", "wwdiwidixit<Esc>", "Aabc def<Esc>",
  "Rabc<Esc>", "vwd", "Vjd", "<C-v>jlIx<Esc>", "ghq<Esc>", ":s/one/ONE/<CR>", "/three<CR>x", "dw", "d2w", "3x", "2dd", '"ayyj"ap',
  "ia<C-o>wb<Esc>", "qaAz<Esc>jq@a", "ciwq<Esc>w.", "fox", "rZ", "maj`ax", "guw", "othr<C-n><C-n><C-y>!<Esc>", ",ab", "wdix",
  "yiwA<C-r>0<Esc>", "A<C-v>u00e9<Esc>", "j<Space>otj" }

local function parted(keys)
  local out, at = {}, 1
  while at <= #keys do
    out[#out + 1] = keys:match("^<[%w-]+>", at) or keys:sub(at, at)
    at = at + #out[#out]
  end
  return out
end

local function result_of(child, keys, text)
  child.lua("_G.seen = {} for _, name in ipairs({ 'a', '0', '\"' }) do vim.fn.setreg(name, '') end")
  child.open("one two three four\nthree foo bar\nfour five six\nlast line here")
  child.at(1)
  for _, key in ipairs(keys) do
    if text then
      vim.rpcnotify(child.channel, "nvim_exec_lua", "local text = ... vim.schedule(function() require('straps-org.messages').show(text) end)",
        { text })
    end
    child.type(key, 60)
  end
  local mode = child.type("", 0)
  if mode:find("^r") then child.type("<CR>") end
  return { mode, child.text(), child.cursor(), child.lua("return { vim.fn.getreg('a'), vim.fn.getreg('0'), vim.fn.getreg('\"') }") }
end

test("wide messages before each key leave what the keys do", function()
  with_child(function(child)
    child.lua([=[
      _G.seen = {}
      vim.keymap.set("n", ",a", "ione<Esc>")
      vim.keymap.set("n", ",ab", "itwo<Esc>")
      vim.keymap.set("n", "<Space>ot", "Atodo<Esc>")
      local notify = vim.notify
      vim.notify = function(text, level) table.insert(_G.seen, text) if not _G.is_silent then notify(text, level) end end
    ]=])
    for _, typed in ipairs(TYPED) do
      local keys = parted(typed)
      child.lua("_G.is_silent = false")
      local wanted = result_of(child, keys)
      T.eq({ typed, "n" }, { typed, wanted[1] })
      T.eq({ typed, wanted, {} }, { typed, result_of(child, keys, LONG), child.lua("return _G.seen") })
      child.lua("_G.is_silent = true")
      child.lua("local count = ... vim.wait(5000, function() return #_G.seen >= count end, 10)", #keys)
      T.eq({ typed, #keys }, { typed, child.lua("return #_G.seen") })
    end
  end)
end)

test("a refused capture says why at once in Insert mode, on one line", function()
  with_child(function(child)
    local folder = vim.fn.tempname()
    vim.fn.mkdir(folder .. "/notebooks", "p")
    child.lua([=[
      local folder = ...
      require("straps-org").setup({ notebooks = folder .. "/notebooks", files = { folder },
        capture = { t = { about = "plain", template = "%?", file = folder .. "/in.org" } } })
    ]=], folder)
    local function capture()
      child.lua("vim.cmd('Org capture t')")
      vim.wait(150)
    end
    capture()
    child.type("x<CR>* Head", 100)
    T.eq({ "i", { "Org: text above the first heading cannot be kept. Move it below" } }, { child.type("<C-c><C-c>", 100), child.notices() })
    child.type("<C-c><C-k>", 100)
    T.eq({ "Org: nothing was kept" }, child.notices())
    child.type("<C-\\><C-n>")
    for _, key in ipairs({ "<C-c><C-c>", "<C-c><C-k>" }) do
      capture()
      child.lua("require('straps-org.source').unwritten = function() return true end")
      local mode = child.type(key, 100)
      T.eq({ key, "i", { "Org: an open block of this note has changes. Write or drop it first" } }, { key, mode, child.notices() })
      child.lua("require('straps-org.source').unwritten = function() return false end")
      child.type("<C-c><C-k>", 100)
      child.type("<C-\\><C-n>")
      child.notices()
    end
  end)
end)

test("the fixed messages of a capture fit on a line of 80 columns", function()
  local text, count = table.concat(vim.fn.readfile(vim.fs.dirname(here) .. "/lua/straps-org/capture.lua"), "\n"), 0
  for _, start_of in ipairs({ "say%(", "message = ", "return " }) do
    for message in text:gmatch(start_of .. '"([^"\n]* [^"\n]*)"') do
      count = count + 1
      T.eq({ message, true }, { message, #("Org: " .. message) < 80 })
    end
  end
  assert(count > 10, count)
end)

test("a second message has its own pause", function()
  with_child(function(child)
    child.open("one\ntwo\nthree")
    child.lua("_G.seen = {} vim.notify = function(text) table.insert(_G.seen, { text, vim.uv.hrtime() / 1e6 }) end")
    child.type("j")
    child.lua([=[
      local show = require("straps-org.messages").show
      show("one")
      _G.second_at = nil
      vim.defer_fn(function() second_at = vim.uv.hrtime() / 1e6 show("two") end, 200)
      vim.wait(3000, function() return #seen >= 2 end, 5)
    ]=])
    T.eq({ "one", "two", true }, child.lua("return { seen[1][1], seen[2][1], seen[2][2] - second_at >= 299 }"))
  end)
end)

test("keys that a program sends in Normal mode do not hold a message back, and keys after a completion do", function()
  with_child(function(child)
    child.open("* A\nother\n* B")
    child.lua([=[
      _G.timer = vim.uv.new_timer()
      timer:start(0, 100, vim.schedule_wrap(function() vim.cmd("silent! normal! zE") end))
    ]=])
    later(child, "short")
    T.eq({ "short" }, told(child, 1))
    child.lua("timer:stop()")
    child.lua("vim.api.nvim_win_set_cursor(0, { 2, 0 })")
    for _, key in ipairs({ "o", "o", "t", "h", "<C-n>", "<C-y>" }) do child.type(key, 60) end
    later(child, "waits")
    vim.wait(250)
    child.type("<Esc>", 0)
    vim.wait(200)
    T.eq({ "n", {} }, { child.type("", 0), child.notices() })
    T.eq({ "waits" }, told(child, 1))
  end)
end)

local function answer_now(child, text) child.lua("require('straps-org.messages').answer(...)", text) end

test("an answer that needs more room than the message line is cut, and its whole text comes later", function()
  for _, options in ipairs({ "laststatus=0", "showcmd ruler", "cmdheight=2", "cmdheight=0" }) do
    with_child(function(child)
      child.lua("vim.cmd('set ' .. ...) vim.keymap.set({ 'n', 'i', 'x', 'c' }, '<F3>', function() require('straps-org.messages').answer(_G.text) end)", options)
      local room = child.lua("return vim.v.echospace + math.max(0, vim.o.cmdheight - 1) * (vim.o.columns - 1)")
      child.open("one two three")
      child.lua("_G.seen = {} local usual = vim.notify vim.notify = function(text, ...) table.insert(_G.seen, text) return usual(text, ...) end")
      for _, each in ipairs({ { ("x"):rep(room), true }, { ("x"):rep(room + 1), false }, { ("字"):rep(math.floor(room / 2)), true },
        { ("字"):rep(room), false }, { "one\ntwo", false }, { ("a longer text "):rep(30), false } }) do
        child.lua("_G.text, _G.seen = ..., {}", each[1])
        for _, keys in ipairs({ { "i", "i" }, { "v", "v" }, { "", "n" } }) do
          child.lua("_G.seen = {}")
          child.type(keys[1])
          local at_once = child.type("<F3>", 60)
          T.eq({ options, each[1], keys[2], each[2] and { each[1] } or {} }, { options, each[1], at_once, child.lua("return _G.seen") })
          child.type("<C-\\><C-n>")
          if not each[2] then for _ = 1, 14 do if child.type("", 50):find("^r") then child.type("<CR>", 20) end end end
          T.eq({ options, each[1], { each[1] } }, { options, each[1], child.lua("return _G.seen") })
        end
      end
    end)
  end
end)

test("the cut answer ends in … on the screen, is not kept, and a repeated one replaces the one that waits", function()
  with_child(function(child)
    child.open("one")
    child.type("i")
    for _ = 1, 10 do answer_now(child, LONG) end
    answer_now(child, "another " .. LONG)
    local last = child.lua([=[
      local cells = {}
      for column = 1, 80 do cells[column] = vim.fn.screenstring(vim.o.lines, column) end
      return vim.trim(table.concat(cells))
    ]=])
    T.eq("another a plan stopped and its message is wider than the screen a plan stopped…", last)
    T.eq({ nil, {} }, { history(child):find("a plan stopped", 1, true), child.notices() })
    child.type("<Esc>", 500)
    for _ = 1, 5 do if child.type("", 100):find("^r") then child.type("<CR>", 400) end end
    T.eq({ LONG, "another " .. LONG }, child.notices())
  end)
end)

local function typed_alike(prepare, sequences)
  for _, sequence in ipairs(sequences) do
    local results = {}
    for _, is_silent in ipairs({ true, false }) do
      with_child(function(child)
        prepare(child)
        if is_silent then child.lua("vim.notify = function() end require('straps-org.messages').answer = function(text) table.insert(notices, text) end") end
        for _, key in ipairs(sequence) do
          local mode = child.type(key, 120)
          T.eq({ sequence, key, false }, { sequence, key, mode:find("^r") ~= nil })
        end
        local screen = child.lua([=[
          return vim.tbl_map(function(win) return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, 5, false) end, vim.api.nvim_list_wins())
        ]=])
        results[#results + 1] = { child.text(), child.cursor(), screen }
        if is_silent then T.eq({ sequence, true }, { sequence, #child.notices() > 0 }) end
      end)
    end
    T.eq({ sequence, results[1] }, { sequence, results[2] })
  end
end

test("a wide refusal in the cell editor leaves the keys that follow", function()
  typed_alike(function(child)
    child.open("| # | item | n | total |\n|---+------+---+-------|\n| # | pen | 2 | 0 |\n| # | cup | 3 | 0 |\n#+TBLFM: $4=$3*$price")
    child.at(3, 6)
  end, { { "c", "w", "b", "i", "g", "<Tab>", "k", "2", "<CR>" }, { "i", "x", "<Tab>", "<Space>", "7", "<Tab>" },
    { "i", "x", "<Tab>", "2", "0", "<Tab>", "5", "<Esc>" } })
end)

test("a file that cannot be read does not take the keys of a picker or a capture", function()
  typed_alike(function(child)
    local folder = vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. ("a folder with a long name "):rep(3) .. vim.fs.basename(vim.fn.tempname())
    vim.fn.mkdir(folder .. "/notebooks", "p")
    vim.fn.writefile({ "* Keep going :kind:", ":PROPERTIES:", ":ID: k1", ":END:", "* Kick drum :kin:", "[[id:k1]]", "text" }, folder .. "/a.org")
    vim.fn.writefile({ "* X" }, folder .. "/locked.org")
    assert(vim.fn.setfperm(folder .. "/locked.org", "---------") == 1)
    child.lua([=[
      local folder = ...
      require("straps-org").setup({ prefix = ",", files = { folder }, notes = folder .. "/notes.org", notebooks = folder .. "/notebooks",
        capture = { c = { about = "clock", template = "* %? %K", file = folder .. "/notes.org" } } })
      local is_ready
      require("straps-org.index").refresh(function() is_ready = true end)
      vim.wait(2000, function() return is_ready end)
      vim.cmd("silent edit " .. vim.fn.fnameescape(folder .. "/a.org"))
      vim.bo.filetype = "org"
      vim.cmd("runtime ftplugin/org.lua")
    ]=], folder)
    child.at(1)
  end, { { ",", "f", "k", "i" }, { ",", "F", "k", "i" }, { ",", "B", "k", "i" }, { ",", "i", "l", "k", "i" },
    { ":Org capture c<CR>", "k", "i", "t", "<Space>", "x" } })
end)

test("a wide reason at the choice of a place to refile does not take the keys", function()
  typed_alike(function(child)
    child.open("* Keep going\n* Kick drum")
    child.lua([=[
      local targets = require("straps-org.targets")
      local all = targets.all
      targets.all = function(...) return all(...), ("a file is not read "):rep(9) end
    ]=])
  end, { { "\\", "o", "r", "k", "i" } })
end)

local BROKEN = "error('broken ' .. ('and wide '):rep(20))"

local function no_prompt(prepare, keys)
  with_child(function(child)
    prepare(child)
    for _, key in ipairs(keys) do T.eq({ key, false }, { key, child.type(key, 120):find("^r") ~= nil }) end
    if child.type("", 0):find("^i") then child.type("<Esc>", 20) end
    for _ = 1, 10 do if child.type("", 100):find("^r") then child.type("<CR>", 20) end end
    T.eq(1, #vim.tbl_filter(function(each) return each:find("broken and wide", 1, true) ~= nil end, child.notices()))
  end)
end

test("an error of a key in the cell editor, a note or the window of a block opens no prompt", function()
  no_prompt(function(child)
    child.open("| a | b |\n| c | d |")
    child.at(1, 2)
    child.lua("require('straps-org.actions').next_cell = function() " .. BROKEN .. " end")
  end, { "i", "x", "<Tab>", "y" })
  for _, leave in ipairs({ "<C-\\><C-n>", "<F4>" }) do
    no_prompt(function(child)
      child.open("| a | b |\n| c | d |\nend")
      child.at(1, 2)
      child.lua([=[
        local win = vim.api.nvim_get_current_win()
        vim.keymap.set("i", "<F3>", function() vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf(win), 2, 3, true, { "other" }) end)
        vim.keymap.set("i", "<F4>", function() vim.api.nvim_set_current_win(win) end)
      ]=])
      child.lua("vim.fn.setreg = function() " .. BROKEN .. " end")
    end, { "i", "x", "<F3>", leave, "j", "k" })
  end
  no_prompt(function(child)
    child.open("#+begin_src lua\nlocal one\n#+end_src")
    child.at(2, 0)
    child.lua("require('straps-org.source').finish = function() " .. BROKEN .. " end")
    child.lua("require('straps-org.actions').run('edit_block')")
  end, { "i", "x", "<C-c><C-c>", "i", "y" })
  no_prompt(function(child)
    local folder = vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. vim.fs.basename(vim.fn.tempname())
    vim.fn.mkdir(folder, "p")
    child.lua([=[
      local folder = ...
      require("straps-org").setup({ files = { folder }, notes = folder .. "/notes.org", notebooks = folder .. "/notebooks",
        capture = { c = { about = "note", template = "* %?", file = folder .. "/notes.org" } } })
      vim.cmd("Org capture c")
    ]=], folder)
    child.lua("require('straps-org.capture').finish = function() " .. BROKEN .. " end")
  end, { "x", "<C-c><C-c>", "y" })
end)

test("an error after a date was typed opens no prompt", function()
  no_prompt(function(child)
    child.open("one")
    child.lua("require('straps-org.calendar').ask({ prompt = 'Date' }, function() vim.cmd('startinsert') " .. BROKEN .. " end)")
  end, { "2", "<CR>", "k", "i" })
end)

test("an error after a choice opens no prompt before the user types on", function()
  with_child(function(child)
    child.open("one")
    child.lua([=[
      require("straps-org.pick").open({ title = "T", items = { { parts = { { "one" } } } } }, function()
        vim.cmd("startinsert")
        error("broken " .. ("and wide "):rep(20))
      end)
    ]=])
    child.type("<CR>", 150)
    for _, key in ipairs({ "k", "i", "t" }) do T.eq("i", child.type(key, 60)) end
    T.eq("kitone", child.text())
  end)
end)

test("the message about text that was moved waits", function()
  local child = start(100, 30)
  local ok, err = xpcall(function()
    child.lua("require('straps-org.save').setup()")
    child.open("* A")
    local source = child.lua("return vim.api.nvim_get_current_buf()")
    child.open("* B")
    child.lua([=[
      local source = ...
      local destination = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(destination, 0, -1, true, { "* B", "* C" })
      vim.o.hidden = true
      vim.cmd("buffer " .. source)
      vim.api.nvim_buf_set_lines(source, 0, -1, true, { "* A", "x" })
      require("straps-org.save").moved(source, destination)
    ]=], source)
    T.eq({ "show", 1 }, child.kind("Text was moved to", function() child.lua("vim.cmd('silent write')") end))
  end, debug.traceback)
  child.stop()
  if not ok then error(err, 0) end
end)

test("a message is not lost when the function for messages fails", function()
  with_child(function(child)
    child.lua("vim.notify = function() error('broken', 0) end")
    later(child, "the plan stopped")
    for _ = 1, 10 do if child.type("", 100):find("^r") then child.type("<CR>", 50) end end
    T.eq({ true, true }, { history(child):find("the plan stopped", 1, true) ~= nil, history(child):find("broken", 1, true) ~= nil })
  end)
end)

test("a function for messages that fails does not hold the next one back", function()
  with_child(function(child)
    child.lua("_G.seen = {} vim.notify = function(text) table.insert(_G.seen, text) if text == 'one' then error('broken', 0) end end")
    child.type("i")
    later(child, "one")
    later(child, "two")
    child.type("<Esc>")
    for _ = 1, 10 do if child.type("", 100):find("^r") then child.type("<CR>", 100) end end
    T.eq({ "one", "two" }, child.lua("return _G.seen"))
  end)
end)

test("a message that waits comes when Neovim ends", function()
  with_child(function(child)
    local file = vim.fn.tempname()
    child.lua("local file = ... vim.notify = function(text) vim.fn.writefile({ text }, file, 'a') end", file)
    child.type("i")
    later(child, "kept")
    child.lua("vim.wait(50)")
    pcall(child.lua, "vim.cmd('qall!')")
    vim.wait(3000, function() return vim.uv.fs_stat(file) ~= nil end, 10)
    T.eq({ "kept" }, vim.fn.readfile(file))
  end)
end)

test("the menu gets each of its keys while a message waits", function()
  with_child(function(child)
    child.open("* TODO A")
    child.type("\\o", 1500)
    T.eq(2, child.lua("return #vim.api.nvim_list_wins()"))
    later(child, LONG)
    T.eq({ "n", {} }, { child.type("", 500), child.notices() })
    child.type("t", 100)
    enter(child, "", 1)
    T.eq("* DONE A", child.lines()[1])
  end)
end)

local function run_block(child, code, options, file)
  child.open(("#+begin_src sh%s\nsleep 1; %s\n#+end_src\nThe parser"):format(options, code), file)
  child.lua([[
    vim.o.hidden = true
    require("straps-org.agents").question = function(_, options) options.on_answer("y") end
    local actions = require("straps-org.actions")
    actions.guard(function() actions.by_name.run_block.run(actions.context()) end)
  ]])
end

local function type_during_run(child)
  child.at(4)
  child.type("A")
  for char in (" drops dates because of this"):gmatch(".") do T.eq("i", child.type(char == " " and "<Space>" or char, 80)) end
  local row = child.cursor()[1]
  T.eq({ "The parser drops dates because of this", 38 }, { child.lines()[row], child.cursor()[2] })
end

test("a block that ends while text is typed leaves the text and the cursor", function()
  with_child(function(child)
    run_block(child, "printf %0100d 7", " :results silent")
    type_during_run(child)
    T.eq({}, child.notices())
    T.eq("r", child.type("<Esc>", 600))
    child.type("<CR>")
    T.eq({ "Org: sh (line 1) ran. " .. ("0"):rep(99) .. "7" }, child.notices())
  end)
  with_child(function(child)
    run_block(child, "echo wrong; exit 3", "")
    type_during_run(child)
    child.type("<Esc>")
    T.eq(2, child.lua("return #vim.api.nvim_list_wins()"))
  end)
end)

test("the end of an export is an answer when it comes with the key, and waits when it comes later", function()
  with_child(function(child)
    child.open("* Heading")
    child.lua([=[
      _G.kinds = {}
      local messages, export = require("straps-org.messages"), require("straps-org.export")
      messages.answer = function(text) table.insert(kinds, { "answer", text }) end
      messages.show = function(text) table.insert(kinds, { "show", text }) end
      export.file = function(_, done) done(nil, "at once") vim.schedule(function() done(nil, "later") end) end
      vim.cmd("Org export html")
    ]=])
    child.lua("vim.wait(1000, function() return #kinds >= 2 end)")
    T.eq({ { "answer", "Org: at once" }, { "show", "Org: later" } }, child.lua("return kinds"))
  end)
end)

test("a refused run of a session is an answer in its own window only", function()
  local sessions, messages = require("straps-org.sessions"), require("straps-org.messages")
  local kinds, usual, loop = {}, { messages.answer, messages.show }, package.loaded["straps.loop"]
  messages.answer = function() kinds[#kinds + 1] = "answer" end
  messages.show = function() kinds[#kinds + 1] = "show" end
  package.loaded["straps.loop"] = { stop = function() end }
  for at = 1, 20 do
    if debug.getupvalue(sessions.check_run, at) == "start_problem" then
      local _, problem = debug.getupvalue(sessions.check_run, at)
      debug.setupvalue(sessions.check_run, at, function() return "refused" end)
      local other = vim.api.nvim_create_buf(false, true)
      local ok, err = pcall(function()
        sessions.check_run({ bufnr = vim.api.nvim_get_current_buf() })
        sessions.check_run({ bufnr = other })
      end)
      debug.setupvalue(sessions.check_run, at, problem)
      if not ok then error(err, 0) end
    end
  end
  messages.answer, messages.show, package.loaded["straps.loop"] = usual[1], usual[2], loop
  T.eq({ "answer", "show" }, kinds)
end)

test("in a row of blocks a refusal of the first is an answer, and one of a later block waits", function()
  with_child(function(child)
    for _, each in ipairs({ { "", "answer" }, { "sleep 0.3", "show" } }) do
      child.open("#+begin_src sh :results silent\n" .. each[1] .. "\n#+end_src\n#+begin_src sh :results silent\ntrue\n#+end_src")
      child.lua([=[
        local code = ...
        _G.kinds = {}
        local messages, actions = require("straps-org.messages"), require("straps-org.actions")
        for _, kind in ipairs({ "answer", "show" }) do
          messages[kind] = function(text) if text:find("an edit window of a block", 1, true) then table.insert(kinds, kind) end end
        end
        require("straps-org.agents").question = function(_, options)
          local source = require("straps-org.source")
          local usual = source.unwritten
          local function refuse() source.unwritten = function() return true end end
          if code == "" then refuse() end
          local mkdir = vim.uv.fs_mkdir
          vim.uv.fs_mkdir = function(...)
            refuse()
            return mkdir(...)
          end
          _G.allow = function() source.unwritten, vim.uv.fs_mkdir = usual, mkdir end
          options.on_answer("y")
        end
        actions.guard(function() actions.by_name.run_all.run(actions.context()) end)
        vim.wait(3000, function() return #kinds > 0 end)
        allow()
      ]=], each[1])
      T.eq({ each[1], { each[2] } }, { each[1], child.lua("return kinds") })
    end
  end)
end)

test("every message goes through one function", function()
  local root = vim.fs.dirname(here)
  local files = vim.fn.globpath(root, "{lua,plugin,ftplugin}/**/*.lua", false, true)
  assert(#files > 50)
  for _, file in ipairs(files) do
    local text = table.concat(vim.fn.readfile(file), "\n")
    local is_own = vim.fs.basename(file) == "messages.lua"
    T.eq({ file, is_own }, { file, text:find("vim.notify", 1, true) ~= nil })
    T.eq({ file, nil }, { file, text:find("vim%.schedule%(function%(%) error%(") })
  end
end)
