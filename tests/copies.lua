local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 30)
local child, test = H.child, H.test

local A = "* A\n:PROPERTIES:\n:ID: a\n:END:\nText"
local FILES = { ["a.org"] = A .. "\n* Last", ["b.org"] = "* B\n:PROPERTIES:\n:ID: b\n:END:\n* End" }

local function begin(files, options, name)
  child.keys("<C-\\><C-n>")
  child.lua("for _, record in ipairs(require('straps-org.records').all()) do require('straps-org.records').close(record.session) end vim.cmd('silent! %bwipeout!')")
  H.begin(files or FILES, options)
  H.edit(name or "a.org")
  child.notices()
end

local function ids()
  local out, names = {}, {}
  for _, line in ipairs(child.lines()) do
    local id = line:match("^%s*:ID: (.+)$")
    if id and #id == 36 then
      names[id] = names[id] or "new" .. vim.tbl_count(names) + 1
      id = names[id]
    end
    out[#out + 1] = id
  end
  return out
end

local ONE, TWO = "Org: 1 copy has a new ID", "Org: 2 copies have new IDs"

test("each way to insert a copy by hand gives it a new ID", function()
  for _, case in ipairs({
    { "gg5yyGp" }, { "gg5yyGP" }, { "gg5yyGgp" }, { "gg5yyGgP" }, { "gg5yyG]p" }, { 'gg"q5yyG"qp' }, { "gg5yy:$put<CR>" }, { ":1,5t$<CR>" },
    { ":1,5copy $<CR>" }, { "gg5yyGVp" }, { "gg5yyGo<C-r>\"<Esc>" }, { "gg5yyGo<C-r><C-o>\"<Esc>" }, { "ggv4jyGo<Esc>p" }, { "gg5yyG:normal! p<CR>" },
    { "gg5yyG2p", "a", 2 }, { "gg5yyGp.", "a", 2 }, { "gg5yyGqqpq@q", "a", 2 }, { "gg5yyG:g/Last/normal! p<CR>" },
  }) do
    begin()
    child.keys(case[1])
    local count = case[3] or 1
    T.eq({ case[1], vim.list_slice({ "a", "new1", "new2" }, 1, count + 1) }, { case[1], ids() })
    T.eq({ case[1], true }, { case[1], #child.notices() > 0 })
  end
end)

test("text that the terminal pastes gets new IDs, also in pieces", function()
  for _, mode in ipairs({ "Go<Esc>", "Go" }) do
    begin()
    child.keys(mode)
    vim.rpcrequest(child.channel, "nvim_paste", A .. "\n", true, -1)
    child.settle()
    T.eq({ mode, 1 }, { mode, #vim.tbl_filter(function(id) return id == "a" end, ids()) })
    T.eq({ mode, mode == "Go" and {} or { ONE } }, { mode, child.notices() })
    child.keys("<Esc>")
    T.eq({ mode, mode == "Go" and { ONE } or {} }, { mode, child.notices() })
  end
  begin()
  child.keys("Go<Esc>")
  for phase, text in ipairs({ "* A\n:PROPERTIES:\n:ID: a", "\n:END:\n[[id:a]] ", "[[id:a]]\n" }) do
    vim.rpcrequest(child.channel, "nvim_paste", text, true, phase)
    child.settle()
  end
  T.eq({ { "a", "new1" }, { ONE } }, { ids(), child.notices() })
  child.keys("u")
  T.eq({ "a" }, ids())
  child.keys("<C-r>")
  T.eq(2, select(2, child.text():gsub("%[%[id:%x+%-[%x-]+%]%]", "")))
end)

test("a second paste from the terminal does not change the first one", function()
  begin()
  child.keys("gg5dd")
  vim.rpcrequest(child.channel, "nvim_paste", A .. "\n", true, -1)
  child.settle()
  T.eq({ "a" }, ids())
  child.keys("gg0")
  vim.rpcrequest(child.channel, "nvim_paste", "* Before\n" .. A .. "\n", true, -1)
  child.settle()
  T.eq(1, #child.notices())
  H.put("a.org", "x\n" .. A .. "\n" .. A)
  child.lua("vim.o.autoread = true")
  child.keys(":write! | sleep 1m<CR>gg0")
  vim.rpcrequest(child.channel, "nvim_paste", "* New\n" .. A .. "\n", true, -1)
  child.settle()
  child.notices()
  H.put("a.org", A .. "\n" .. A .. "\n" .. A)
  child.lua("vim.bo.modified = false vim.cmd('checktime')")
  child.settle()
  vim.rpcrequest(child.channel, "nvim_paste", "x", true, -1)
  child.settle()
  T.eq({ { "a", "a", "a" }, {} }, { ids(), child.notices() })
end)

test("undo, redo, a reload, a read file and edits by programs change no ID", function()
  local function stays(name, run)
    child.notices()
    run()
    child.settle()
    T.eq({ name, { "a", "a" }, {} }, { name, ids(), child.notices() })
  end
  local lines = vim.split(A, "\n")
  begin()
  stays("lua", function() child.lua("vim.api.nvim_buf_set_lines(0, -1, -1, false, ...)", lines) end)
  begin()
  stays("lua function", function() child.lua("vim.fn.append('$', ...)", lines) end)
  begin()
  stays("other program", function() vim.rpcrequest(child.channel, "nvim_buf_set_lines", 0, -1, -1, false, lines) end)
  stays("undo and redo of an edit by a program", function() child.keys("u") child.keys("<C-r>") end)
  begin()
  child.keys("Go")
  stays("undo and redo above the last line", function()
    child.keys("<Esc>u")
    child.lua("vim.api.nvim_buf_set_lines(0, 5, 5, false, ...)", lines)
    child.keys("u")
    child.keys("<C-r>")
  end)
  child.keys("uGo")
  stays("lua while the user types", function() child.lua("vim.api.nvim_buf_set_lines(0, -1, -1, false, ...)", lines) end)
  child.keys("<Esc>")
  stays("undo of a deletion", function() child.keys("ggdGu") end)
  stays("undo and redo", function() child.keys("gg5ddu<C-r>u<C-r>u") end)
  begin()
  H.put("c.org", A)
  stays("read", function() child.keys(":$read c.org<CR>") end)
  begin()
  H.put("a.org", A .. "\n" .. A)
  stays("reload", function() child.keys(":edit!<CR>") end)
  begin()
  stays("agent", function()
    child.lua("_G.usual_writer = require('straps-org.sessions').writer require('straps-org.sessions').writer = function() return 1 end")
    child.keys("gg5yyGp")
    child.lua("require('straps-org.sessions').writer = usual_writer")
  end)
end)

test("a heading that was cut keeps its ID at the first place, and more copies get their own", function()
  for _, case in ipairs({
    { "gg5ddGp", { "a" } }, { "gg5ddGpGp", { "a", "new1" }, { ONE } }, { "gg5ddG3p", { "a", "new1", "new2" }, { TWO } }, { ":1,5m$<CR>", { "a" } },
    { "gg5yyGp", { "a", "new1" }, { ONE } }, { "gg5yyP", { "new1", "a" }, { ONE } },
  }) do
    begin()
    child.keys(case[1])
    T.eq({ case[1], case[2], case[3] or {} }, { case[1], ids(), child.notices() })
  end
end)

test("the original counts in another buffer and in a file, as long as its text still has it", function()
  begin()
  child.keys("gg5yy")
  H.edit("b.org", 5)
  child.keys("p")
  T.eq({ "b", "new1" }, ids())
  begin()
  child.keys("gg5dd")
  H.edit("b.org", 5)
  child.keys("p")
  T.eq({ { "b", "a" }, {}, true }, { ids(), child.notices(), H.get("a.org"):find(":ID: a", 1, true) ~= nil })
  begin()
  child.keys("gg5yy")
  H.edit("b.org", 5)
  child.lua("vim.cmd('bwipeout! ' .. vim.fn.bufnr('a.org'))")
  child.keys("p")
  T.eq({ "b", "new1" }, ids())
  child.keys("u")
  H.put("a.org", "* Last")
  child.keys("p")
  T.eq({ "b", "a" }, ids())
end)

test("a buffer without a file does not count as an original, and an open note does", function()
  for _, kind in ipairs({ "", "nofile" }) do
    begin()
    child.lua("vim.cmd('hide enew') vim.bo.filetype, vim.bo.buftype = 'org', ... vim.api.nvim_buf_set_lines(0, 0, -1, false, select(2, ...))",
      kind, vim.split(A, "\n"))
    child.lua("vim.cmd('hide buffer ' .. vim.fn.bufnr('a.org'))")
    child.keys("gg5ddGp")
    T.eq({ kind, { "a" }, {} }, { kind, ids(), child.notices() })
  end
  begin({ ["a.org"] = "* Last" }, [=[{ capture = { n = { about = "n", template = "* A\n:PROPERTIES:\n:ID: a\n:END:\nText", file = "b.org" } } }]=])
  child.lua("require('straps-org.capture').start('n')")
  child.settle()
  child.keys("gg5yy")
  child.lua("local note = vim.api.nvim_get_current_win() vim.cmd('wincmd p') _G.is_note_open = vim.api.nvim_win_is_valid(note)")
  child.keys("Gp")
  T.eq({ true, { "new1" } }, { child.lua("return _G.is_note_open"), ids() })
  child.lua("vim.cmd('wincmd w')")
  child.keys("<C-c><C-k>")
end)

test("only the property drawer of a heading has DEPENDS that changes", function()
  local text = "* A\n:PROPERTIES:\n:ID: a\n:DEPENDS+: a b\n:END:\n:DEPENDS: a\n#+begin_example\n:DEPENDS: a\n#+end_example\n#+begin_src org\n:DEPENDS: a\n#+end_src"
  for _, keys in ipairs({ "gg12yyGp", "gg,yG,P" }) do
    begin({ ["a.org"] = text .. "\n* Last" })
    child.keys(keys)
    local new = vim.list_slice(child.lines(), 14)
    local id = new[3]:match("^:ID: (.+)$")
    T.eq({ keys, 36, vim.split((text:gsub(":ID: a", ":ID: " .. id):gsub("%+: a", "+: " .. id)), "\n") }, { keys, #id, new })
  end
end)

test("the DEPENDS of a heading above the pasted text stays", function()
  local text = "Line\n* A\n:PROPERTIES:\n:ID: a\n:END:\n* X\n:PROPERTIES:\n:DEPENDS: a\n:END:"
  begin({ ["a.org"] = text })
  child.keys("gg5yyGp")
  T.eq({ { "a", "new1" }, text }, { ids(), table.concat(vim.list_slice(child.lines(), 1, 9), "\n") })
end)

test("a link stays if the terminal pastes the ID twice before it", function()
  begin()
  child.keys("Go<Esc>")
  for phase, text in ipairs({ A .. "\n" .. A, "\n[[id:a]]", "\n" }) do
    vim.rpcrequest(child.channel, "nvim_paste", text, true, phase)
    child.settle()
  end
  T.eq({ { "a", "new1", "new2" }, true }, { ids(), H.has("[[id:a]]") })
end)

test("a paste counts when a write, a filter or a read follows in the same command line", function()
  for _, first in ipairs({ "$put", "1,5t$", "$normal! p" }) do
    for _, second in ipairs({ "w", "update", "w !true", "1!cat", "$!cat", "$read c.org", "$read !cat c.org" }) do
      begin()
      H.put("c.org", "* C\n:PROPERTIES:\n:ID: b\n:END:")
      child.keys("gg5yy:silent exe '" .. first .. "' | silent " .. second .. "<CR>")
      child.settle()
      local found = ids()
      T.eq({ first, second, second:find("read") and { "a", "new1", "b" } or { "a", "new1" } }, { first, second, found })
      if second == "w" or second == "update" then
        T.eq({ first, second, child.text(), false }, { first, second, H.get("a.org"), child.lua("return vim.bo.modified") })
        child.keys("u")
        T.eq({ first, second, A .. "\n* Last" }, { first, second, child.text() })
      end
    end
  end
end)

test("a write succeeds although the new IDs fail", function()
  begin()
  child.lua("local index = require('straps-org.index') _G.usual_holders = index.holders index.holders = function() error('broken') end")
  child.keys("gg5yy:silent $put | silent w<CR>")
  child.settle()
  child.lua("require('straps-org.index').holders = usual_holders")
  local notices = child.notices()
  T.eq({ { "a", "a" }, child.text(), false, 1 }, { ids(), H.get("a.org"), child.lua("return vim.bo.modified"), #notices })
  T.eq(true, notices[1]:find("Org: the copies have no new IDs: ", 1, true) == 1)
end)

test("a program that inserts and writes gives no new ID", function()
  begin()
  vim.rpcrequest(child.channel, "nvim_buf_set_lines", 0, 5, 5, false, vim.split(A, "\n"))
  vim.rpcrequest(child.channel, "nvim_command", "silent write")
  child.settle()
  T.eq({ { "a", "a" }, {} }, { ids(), child.notices() })
end)

test("a shell command that only reads the text does not change the next paste", function()
  for _, command in ipairs({ "silent w !true", "silent 1,2w !cat", "silent !true" }) do
    begin()
    child.keys("gg5yy:" .. command .. "<CR>Gp")
    T.eq({ command, { "a", "new1" } }, { command, ids() })
  end
  begin()
  H.put("c.org", A)
  child.keys("gg5yy:$read !cat c.org<CR>")
  T.eq({ "a", "a" }, ids())
  child.keys(":%!cat<CR>")
  T.eq({ "a", "a" }, ids())
end)

test("with an ID twice in the copied text, a link to it stays and the others lead into the copy", function()
  local text = "* A\n:PROPERTIES:\n:ID: a\n:END:\n[[id:c]] [[id:a]]\n* C\n:PROPERTIES:\n:ID: c\n:END:\n* A2\n:PROPERTIES:\n:ID: a\n:DEPENDS: c a\n:END:\n[[id:c]]"
  for keys, count in pairs({ ["gg15yyGp"] = 1, ["gg15yyG2p"] = 2 }) do
    begin({ ["a.org"] = text .. "\n* Last" })
    child.keys(keys)
    local lines, used = child.lines(), {}
    for copy = 1, count do
      local part = vim.list_slice(lines, 15 * copy + 2, 15 * copy + 16)
      local c = part[8]:match("^:ID: (.+)$")
      T.eq({ 36, nil }, { #c, used[c] })
      used[c] = true
      T.eq({ "[[id:" .. c .. "]] [[id:a]]", ":DEPENDS: " .. c .. " a", "[[id:" .. c .. "]]" }, { part[5], part[13], part[15] })
      T.eq({ 36, 36, false }, { #part[3] - 5, #part[12] - 5, part[3] == part[12] })
    end
  end
  begin({ ["a.org"] = text .. "\n* Last" })
  child.keys("gg15ddGp")
  T.eq({ "a", "c", "new1" }, ids())
  T.eq({ "[[id:c]] [[id:a]]", ":DEPENDS: c a" }, { child.lines()[6], child.lines()[14] })
end)

test("a command that inserts in 8,000 places takes little more time", function()
  local function time(attaches)
    return child.lua([=[
      vim.cmd("enew!")
      local lines = {}
      for row = 1, 8000 do lines[row] = "text " .. row end
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      if ... then require("straps-org.copies").attach(0) end
      local from = vim.uv.hrtime()
      vim.cmd("silent g/^/t.")
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
      return (vim.uv.hrtime() - from) / 1e6
    ]=], attaches)
  end
  begin()
  local without, with = time(false), time(true)
  if vim.env.SHOW then print(("%.0f ms, %.0f ms"):format(without, with)) end
  T.eq({ true, without, with }, { with - without < 600, without, with })
end)

test("one undo removes the copy, and redo brings the same ID back", function()
  for _, keys in ipairs({ "gg5yyGp", "gg5yyG3p", "gg5yyGo<C-r>\"<Esc>", ":1,5t$<CR>" }) do
    begin()
    local before = child.text()
    child.keys(keys)
    local after = child.text()
    T.eq({ keys, false }, { keys, before == after })
    child.keys("u")
    T.eq({ keys, before }, { keys, child.text() })
    child.keys("<C-r>")
    T.eq({ keys, after }, { keys, child.text() })
    T.eq(1, #child.notices())
  end
end)

test("the new ID belongs to the paste although another plugin starts a new undo step", function()
  child.lua("vim.api.nvim_create_autocmd('TextChanged', { group = vim.api.nvim_create_augroup('Other', {}), command = 'let &undolevels = &undolevels' })")
  begin()
  local before = child.text()
  child.keys("gg5yyGp")
  T.eq({ "a", "new1" }, ids())
  child.keys("u")
  child.lua("vim.api.nvim_del_augroup_by_name('Other')")
  T.eq(before, child.text())
end)

local PAIR = "* A\n:PROPERTIES:\n:ID: a\n:DEPENDS: user b, c\n:END:\n[[id:b][B]] id:b. [[id:b::*X]] [[id:bb]]\n: id:b\n#+begin_example\nid:b\n#+end_example\n"
  .. "* B\n:PROPERTIES:\n:ID: b\n:DEPENDS: previous\n:END:"

test("references inside the copy lead to the new IDs, and those from outside stay", function()
  begin({ ["a.org"] = PAIR .. "\n* C\n:PROPERTIES:\n:ID: c\n:DEPENDS: b\n:END:\n[[id:a]]", ["b.org"] = "* X\n[[id:b]]" })
  local before = child.lines()
  child.keys("gg15yyG2p")
  local lines = child.lines()
  T.eq(before, vim.list_slice(lines, 1, #before))
  for copy = 0, 1 do
    local part = vim.list_slice(lines, #before + copy * 15 + 1, #before + copy * 15 + 15)
    local a, b = part[3]:match("^:ID: (.+)$"), part[13]:match("^:ID: (.+)$")
    T.eq({ 36, 36, false }, { #a, #b, a == b })
    T.eq({ ":DEPENDS: user " .. b .. ", c", ("[[id:%s][B]] id:%s. [[id:%s::*X]] [[id:bb]]"):format(b, b, b), "id:b" }, { part[4], part[6], part[9] })
  end
  T.eq({ "Org: 4 copies have new IDs" }, child.notices())
end)

test("a copy has no agent if the original has one, and keeps everything else", function()
  local text = "* A\n:PROPERTIES:\n:ID: a\n:AGENT: Cinch 1234\n:AGENT_REQUESTS: 3\n:END:\n:LOGBOOK:\nCLOCK: [2026-12-26 Sat 10:00]\n:END:"
  begin({ ["a.org"] = text .. "\n* Last" })
  child.keys("gg9yyGp")
  local lines = child.lines()
  T.eq({ ":AGENT: Cinch 1234", "* Last", "* A", ":AGENT_REQUESTS: 3", ":END:", ":LOGBOOK:", "CLOCK: [2026-12-26 Sat 10:00]" },
    { lines[4], lines[10], lines[11], lines[14], lines[15], lines[16], lines[17] })
  child.keys("u")
  T.eq(text .. "\n* Last", child.text())
  child.keys("gg4Gdd5Gp")
  T.eq(true, H.has(":AGENT: Cinch"))
  begin({ ["a.org"] = text .. "\n* Last" })
  child.keys('gg"a9yy4GddG"ap')
  T.eq(1, select(2, child.text():gsub(":AGENT: Cinch", "")))
  begin({ ["a.org"] = text .. "\n* Last" })
  child.lua("require('straps-org.records').open({ session = 77, id = 'a', file = (...), name = 'Cinch 1234', phase = 'running' })", H.path("a.org"))
  child.keys('gg"a9yy4GddG"ap')
  T.eq(0, select(2, child.text():gsub(":AGENT: Cinch", "")))
  child.keys("ugg9dd")
  child.lua("vim.fn.setreg('\"', (...), 'l')", text)
  child.keys("p")
  T.eq(1, select(2, child.text():gsub(":AGENT: Cinch", "")))
end)

test("a paste that changes no ID leaves the next change a step of its own", function()
  begin()
  child.keys("gg5ddGp")
  local moved = child.text()
  child.keys("ggOmore<Esc>u")
  T.eq(moved, child.text())
end)

test("the cursor and the marks of the paste stay, also when a line of the copy goes", function()
  local text = A:gsub(":ID: a", ":ID: a\n:AGENT: Cinch 1234")
  local function places(keys, option)
    begin({ ["a.org"] = text .. "\n* Last\n* End" }, option)
    child.keys(keys)
    return child.lua("return { vim.fn.line('.'), vim.fn.line(\"'[\"), vim.fn.line(\"']\") }")
  end
  for keys, less in pairs({ ["gg6yy7Ggp"] = 1, ["gg6yy7Gp"] = 0 }) do
    local plain, new = places(keys, "{ copy_ids = false }"), places(keys)
    T.eq({ keys, plain[1] - less, plain[2], plain[3] - 1 }, { keys, new[1], new[2], new[3] })
  end
end)

test("pasting still counts after a reload", function()
  for _, undoreload in ipairs({ 10000, 0 }) do
    begin()
    child.lua("vim.o.undoreload, vim.o.autoread = ..., true", undoreload)
    child.keys("Gox<Esc>oy<Esc>:write<CR>")
    H.put("a.org", A .. "\n" .. A .. "\n* Longer last")
    child.keys(":checktime<CR>")
    child.settle()
    T.eq({ undoreload, { "a", "a" }, {} }, { undoreload, ids(), child.notices() })
    child.keys("gg5yyGp")
    T.eq({ undoreload, { "a", "a", "new1" } }, { undoreload, ids() })
  end
  child.lua("vim.o.undoreload = 10000")
  begin()
  child.keys(":edit!<CR>")
  H.edit("a.org")
  child.keys("gg5yyGp")
  T.eq({ "a", "new1" }, ids())
end)

test("a mapping in Lua that runs p counts too", function()
  begin()
  child.lua("vim.keymap.set('n', 'Q', function() vim.cmd('normal! p') end, { buffer = 0 })")
  child.keys("gg5yyGQ")
  T.eq({ "a", "new1" }, ids())
  child.keys("u")
  T.eq({ "a" }, ids())
end)

test("the paste of the plugin gives a copy a new ID, and a heading cut with its key keeps the ID", function()
  local before
  begin()
  before = child.text()
  child.keys("gg,yG,P")
  T.eq({ { "a", "new1" }, { "Org: copied 5 lines", ONE } }, { ids(), child.notices() })
  local after = child.text()
  child.keys("u")
  T.eq(before, child.text())
  child.keys("<C-r>")
  T.eq(after, child.text())
  begin()
  child.keys("gg,XG,P")
  T.eq({ { "a" }, {} }, { ids(), child.notices() })
  child.keys("G,P")
  T.eq({ { "a", "new1" }, { ONE } }, { ids(), child.notices() })
  begin()
  child.keys("gg,y")
  H.edit("b.org", 5)
  child.keys(",P")
  T.eq({ "b", "new1" }, ids())
  begin({ ["a.org"] = "* P\n** A\n:PROPERTIES:\n:ID: a\n:AGENT: Cinch 1234\n:END:\n** B\n:PROPERTIES:\n:ID: b\n:DEPENDS: a c\n:END:\n[[id:a]]\n* Last" })
  child.keys("gg,yG,P")
  local lines = child.lines()
  local a = lines[17]:match("^:ID: (.+)$")
  T.eq({ 36, ":END:", ":DEPENDS: " .. a .. " c", "[[id:" .. a .. "]]", TWO }, { #a, lines[18], lines[22], lines[24], child.notices()[2] })
  begin(nil, "{ copy_ids = false }")
  child.keys("gg,yG,P")
  T.eq({ { "a" }, 2 }, { ids(), #child.notices() })
end)

test("archive, refile and moves keep the ID", function()
  begin()
  child.keys("gg,j")
  T.eq({ { "a" }, {} }, { ids(), child.notices() })
  begin()
  child.lua("require('straps-org.edit').apply({ actor = { kind = 'user' }, origin = 'buffer', file = (...), transfer = { op = 'refile', "
    .. "at = { path = { 'A' } }, file = select(2, ...), to = { path = { 'B' } } } }, function(result) _G.result = result end)", H.path("a.org"), H.path("b.org"))
  child.settle()
  T.eq({ true, {}, {} }, { child.lua("return _G.result.ok or _G.result.message"), ids(), child.notices() })
  H.edit("b.org")
  T.eq({ "b", "a" }, ids())
  begin()
  child.keys("gg,$")
  child.settle()
  T.eq({}, ids())
  T.eq(true, vim.iter(vim.fn.glob(H.folder .. "/*archive*", true, true)):any(function(path) return table.concat(vim.fn.readfile(path), "\n"):find(":ID: a", 1, true) ~= nil end))
end)

test("a note that takes a copy of a heading gets a new ID, and the cursor stays", function()
  local capture = [[{ capture = { n = { about = "n", template = "%i\nmore %?end", file = "b.org" },
    i = { about = "i", template = "%i", file = "b.org", immediate = true }, c = { about = "c", template = "%c", file = "b.org", immediate = true } } }]]
  local text = "* A\n:PROPERTIES:\n:ID: a\n:AGENT: Cinch 1234\n:END:"
  begin({ ["a.org"] = text .. "\n* Last", ["b.org"] = "* End" }, capture)
  child.lua("vim.cmd('normal! ggV4j') local text = vim.fn.getregion(vim.fn.getpos('v'), vim.fn.getpos('.'), { type = 'V' }) vim.cmd('normal! \\27') "
    .. "require('straps-org.capture').start('n', { selection = table.concat(text, '\\n') })")
  child.settle()
  T.eq({ { "new1" }, { ONE }, false, { 5, 5 } },
    { ids(), child.notices(), H.has(":AGENT:"), child.lua("return vim.api.nvim_win_get_cursor(0)") })
  child.keys("<C-c><C-k>")
  begin()
  for _, case in ipairs({ { "[[id:a]] x|y", "x" }, { "see| [[id:a]]", "see" } }) do
    local head, tail = case[1]:match("^(.*)|(.*)$")
    local start = "* A\n:PROPERTIES:\n:ID: a\n:END:\n"
    local text, cursor = unpack(child.lua("return { require('straps-org.copies').renewed_text(...) }", start .. head .. tail, #start + #head))
    T.eq({ false, case[2], tail }, { text:find("id:a]", 1, true) ~= nil, text:sub(cursor - #case[2] + 1, cursor), text:sub(cursor + 1) == tail and tail
      or text:sub(cursor + 1):gsub("id:[%x-]+", "id:a") .. "" })
  end
  for _, key in ipairs({ "i", "c" }) do
    begin({ ["a.org"] = text .. "\n* Last", ["b.org"] = "* End" }, capture)
    child.keys("gg5yy")
    child.lua("require('straps-org.capture').start(..., { selection = vim.fn.getreg('\"'):gsub('\\n$', '') .. '' })", key)
    child.settle()
    H.edit("b.org")
    T.eq({ key, { "new1" } }, { key, ids() })
    H.edit("a.org")
    T.eq({ key, { "a" } }, { key, ids() })
  end
end)

test("text that only looks like an ID, and a typed ID, stay", function()
  begin({ ["a.org"] = A .. "\n#+begin_example\n:ID: a\n:END:\n#+end_example\n* Last" })
  child.keys("gg6Gyy3jGp")
  child.keys("gg6G4yyGp")
  T.eq({ { "a", "a", "a" }, {} }, { ids(), child.notices() })
  begin()
  child.keys("Go:PROPERTIES:<CR>")
  for _, each in ipairs({ ":", "I", "D", ":", " ", "a", "<CR>", ":END:<Esc>" }) do child.keys(each) end
  T.eq({ { "a", "a" }, {} }, { ids(), child.notices() })
  begin({ ["a.org"] = A .. "\n" .. A })
  child.keys("3GA<CR><Esc>8GI<CR><Esc>")
  T.eq({ { "a", "a" }, {} }, { ids(), child.notices() })
end)

test("the option copy_ids turns this off", function()
  begin(nil, "{ copy_ids = false }")
  child.keys("gg5yyGp")
  T.eq({ { "a", "a" }, {} }, { ids(), child.notices() })
end)

local WATCH = [[
  local copies, draw, index = require("straps-org.copies"), require("straps-org.draw"), require("straps-org.index")
  _G.old_parsed, _G.old_holders, _G.calls = _G.old_parsed or draw.parsed, _G.old_holders or index.holders, 0
  index.holders = function(...) _G.calls = _G.calls + 1 return _G.old_holders(...) end
]]

test("typing and text without an ID look for nothing, and many IDs take less than 100 ms", function()
  begin()
  child.lua(WATCH)
  child.keys("Gosome text<CR>more<Esc>yyppggyyGp")
  T.eq(0, child.lua("return _G.calls"))
  child.keys("gg5yyGp")
  T.eq(1, child.lua("return _G.calls"))
  local many = {}
  for number = 1, 500 do
    vim.list_extend(many, { "* Heading " .. number, ":PROPERTIES:", ":ID: m" .. number, ":DEPENDS: m" .. math.max(1, number - 1), ":END:", "a", "b", "c", "[[id:m1]]", "d" })
  end
  begin({ ["a.org"] = table.concat(many, "\n") })
  child.keys("ggyG")
  child.lua([[
    local group
    for _, each in ipairs(vim.api.nvim_get_autocmds({ event = "TextChanged", buffer = 0 })) do
      if (each.group_name or ""):find("StrapsOrgCopies", 1, true) then group = each end
    end
    vim.api.nvim_del_autocmd(group.id)
    vim.api.nvim_create_autocmd("TextChanged", { buffer = 0, callback = function(event)
      local from = vim.uv.hrtime()
      group.callback(event)
      local took = (vim.uv.hrtime() - from) / 1e6
      if took > 1 then _G.took = took end
    end })
  ]])
  local took = math.huge
  for _ = 1, 3 do
    child.keys("Gp")
    T.eq({ "Org: 500 copies have new IDs" }, child.notices())
    took = math.min(took, child.lua("return _G.took"))
    child.keys("u")
  end
  if vim.env.SHOW then print(("%.1f ms"):format(took)) end
  T.eq({ true, took }, { took < 100, took })
end)

test("the message about new IDs waits", function()
  begin()
  T.eq({ "show", 1 }, child.kind("1 copy has a new ID", function()
    child.lua("vim.fn.setreg('a', ..., 'l')", A)
    child.keys('G"ap')
  end))
end)
