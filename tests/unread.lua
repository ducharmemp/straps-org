local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 30)
local child, test = H.child, H.test

local NOT_READ = "not all Org files are read yet. Try again in a moment"
local FILES = {
  ["a.org"] = "* Mine\n[[id:far][x]] [[id:none][y]] [[file:z.org::*Far][w]]\n* Target",
  ["z.org"] = "* Far :remote:\n:PROPERTIES:\n:ID: far\n:END:\nin the far file [[file:a.org::*Target][back]]\n* TODO Clocked\nCLOCK: [2026-01-02 Fri 10:00]",
}

local function begin(is_stuck, options, files)
  H.begin(files or FILES, "{}")
  H.edit("a.org")
  child.lua([[
    local folder, is_stuck, options = ...
    local index = require("straps-org.index")
    require("straps-org").setup(vim.tbl_extend("force", { files = { folder }, notebooks = folder .. "/books", notes = folder .. "/n.org",
      prefix = "," }, loadstring("return " .. options)()))
    _G.old_wait = _G.old_wait or index.wait
    index.wait = is_stuck and function() return false end or _G.old_wait
  ]], H.folder, is_stuck, options or "{}")
  T.eq(false, child.lua("return require('straps-org.index').status().complete"))
  child.notices()
end

local function both(name, body, options, files)
  for _, is_stuck in ipairs({ false, true }) do
    test(name .. (is_stuck and " says that files are not read yet" or " reads the files first"), function()
      begin(is_stuck, options, files)
      local ok, err = xpcall(body, debug.traceback, is_stuck)
      child.lua("require('straps-org.index').wait = _G.old_wait")
      if not ok then error(err, 0) end
    end)
  end
end

local function has(text, part)
  if not text:find(part, 1, true) then error(("%s is not in %s"):format(part, text), 2) end
end

local function press(keys)
  child.keys(keys)
  H.settle(100)
end

local function ask(method, row, col, more)
  return child.lua([[
    local method, row, col, more = ...
    local params = vim.tbl_extend("force", { textDocument = { uri = require("straps-org.uri").from_buf(0) }, position = { line = row, character = col } }, more)
    local answer = vim.lsp.get_clients({ bufnr = 0, name = "straps-org" })[1]:request_sync(method, params, 5000, 0)
    return { answer.result or false, answer.err and answer.err.message or false }
  ]], method, row or 0, col or 0, more or vim.empty_dict())
end

for name, keys in pairs({ refile = ",r", find = ",f", ["the target of a link"] = ",il" }) do
  both(name, function(is_stuck)
    press(keys)
    T.eq({ not is_stuck, is_stuck and { "Org: " .. NOT_READ } or {} }, { H.shown("Far  z"), child.notices() })
  end)
end

for name, case in pairs({
  ["the list of tags"] = { ",F", 1, "remote" }, ["the list of backlinks"] = { ",B", 3, "Links to Target" },
}) do
  both(name, function(is_stuck)
    child.at(case[2])
    press(case[1])
    T.eq({ not is_stuck, is_stuck and { "Org: " .. NOT_READ } or {} }, { H.shown(case[3]), child.notices() })
  end)
end

test("a list that is not whole says so", function()
  begin(true, nil, { ["a.org"] = "* Mine :here:\n[[*Target]]\n* Target", ["z.org"] = "* Far" })
  for _, keys in ipairs({ ",F", ",B" }) do
    child.at(3)
    press(keys)
    T.eq({ keys, true, { "Org: " .. NOT_READ } }, { keys, H.shown(keys == ",F" and "here" or "Links to Target"), child.notices() })
    child.keys("<C-\\><C-n>")
    child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_config(win).relative ~= '' then pcall(vim.api.nvim_win_close, win, true) end end")
  end
  child.lua("require('straps-org.index').wait = _G.old_wait")
end)

test("a search for a heading in no open file says that files are not read yet", function()
  begin(true)
  child.lua("vim.cmd('silent! %bwipeout!') vim.bo.filetype = ''")
  for _, keys in ipairs({ ",f", ",F" }) do
    press(keys)
    T.eq({ keys, { "Org: " .. NOT_READ } }, { keys, child.notices() })
  end
  child.lua("require('straps-org.index').wait = _G.old_wait")
end)

both("a link to an ID", function(is_stuck)
  child.at(2, 3)
  press("gx")
  T.eq({ is_stuck and "a.org" or "z.org", is_stuck and { "Org: " .. NOT_READ } or {} }, { H.name(), child.notices() })
end)

both("a link to an ID that is nowhere", function(is_stuck)
  child.at(2, 18)
  press("gx")
  T.eq({ "Org: " .. (is_stuck and NOT_READ or "no Org file has the ID none") }, child.notices())
end)

local UNKNOWN = "Org: a clock that runs in another file is not known: " .. NOT_READ

both("the way to the clock", function(is_stuck)
  press(",wj")
  T.eq({ is_stuck and "a.org" or "z.org", is_stuck and { UNKNOWN, "Org: " .. NOT_READ } or {} }, { H.name(), child.notices() })
end)

both("the end of the clock", function(is_stuck)
  press(",wo")
  local said = child.notices()
  T.eq({ is_stuck and 2 or 1, not is_stuck, not is_stuck }, { #said, said[#said] ~= "Org: " .. NOT_READ, H.get("z.org"):find("--[", 1, true) ~= nil })
end)

test("the clock does not start again on a heading that may not be the last", function()
  begin(true, nil, { ["a.org"] = "* Mine\nCLOCK: [2026-01-01 Thu 10:00]--[2026-01-01 Thu 11:00] =>  1:00", ["z.org"] = "* Far\nCLOCK: [2026-01-02 Fri 10:00]--[2026-01-02 Fri 11:00] =>  1:00" })
  press(",wl")
  T.eq({ false, { UNKNOWN, "Org: " .. NOT_READ } }, { H.has("LOGBOOK"), child.notices() })
  child.lua("require('straps-org.index').wait = _G.old_wait")
end)

both("a note below the running task", function(is_stuck)
  press(",cc")
  T.eq({ not is_stuck, is_stuck and { UNKNOWN, "Org: " .. NOT_READ } or {} }, { H.shown("Under"), child.notices() })
end, [[{ capture = { c = { about = "c", template = "* Under\n%?", clock = true } } }]])

both("a note with the title of the running task", function(is_stuck)
  press(",ck")
  local said = child.notices()
  T.eq({ not is_stuck, is_stuck and "Org: a clock that runs in another file is not known: " .. NOT_READ or nil, is_stuck and 1 or 0 },
    { H.shown("at Clocked"), said[1], #said })
end, [[{ capture = { k = { about = "k", template = "* at %k\n%?", file = "n.org" } } }]])

both("the server", function(is_stuck)
  local far = ask("workspace/symbol", 0, 0, { query = "Far" })
  local references = ask("textDocument/references", 2, 3)
  local definition, nowhere = ask("textDocument/definition", 1, 4), ask("textDocument/definition", 1, 18)
  local file = ask("textDocument/definition", 1, 38)
  if is_stuck then
    for at, each in ipairs({ far, references, definition, nowhere, file }) do T.eq({ at, { false, NOT_READ } }, { at, each }) end
    T.eq(vim.fn["repeat"]({ "Org: " .. NOT_READ }, 4), child.notices())
    T.eq({ NOT_READ, NOT_READ }, { ask("textDocument/hover", 1, 4)[1].contents.value, ask("textDocument/hover", 1, 38)[1].contents.value })
    T.eq(true, ask("textDocument/hover", 2, 3)[1].contents.value:find("**Links to it** " .. NOT_READ, 1, true) ~= nil)
    return
  end
  T.eq({ 1, 1, "z.org", { false, false } }, { #far[1], #references[1], vim.fs.basename(definition[1].uri), nowhere })
end)

for method, case in pairs({ ["textDocument/hover"] = { 1, 4, "in the far file" }, ["textDocument/references"] = { 2, 3, "z.org" },
  ["textDocument/definition"] = { 1, 4, "z.org" }, ["workspace/symbol"] = { 0, 0, "z.org" } }) do
  test(method .. " reads the files first", function()
    begin(false)
    T.eq(true, vim.inspect(ask(method, case[1], case[2], { query = "Far" })[1]):find(case[3], 1, true) ~= nil)
  end)
end

both("the server for a file that is not open", function(is_stuck)
  local got = ask("textDocument/documentSymbol", 0, 0, { textDocument = { uri = require("straps-org.uri").from_fname(H.path("z.org")) } })
  T.eq({ is_stuck and 0 or 2, is_stuck and NOT_READ or false }, { got[1] and #got[1] or 0, got[2] })
end)

test("the agenda of a day does not say that nothing is planned while files are not read", function()
  begin(false)
  local function shown() return child.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')") end
  local first = child.lua("require('straps-org.agenda').agenda('day') return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
  T.eq({ true, false }, { first:find("not all files are read yet", 1, true) ~= nil, first:find("nothing planned", 1, true) ~= nil })
  H.settle(300)
  T.eq({ false, true }, { shown():find("not all files", 1, true) ~= nil, shown():find("nothing planned", 1, true) ~= nil })
end)

both("the api", function(is_stuck)
  local got = child.lua([[
    local path = ...
    local org, out = require("straps-org.api"), {}
    local function reset() require("straps-org").setup({ files = { vim.fs.dirname(path) }, notebooks = vim.fs.dirname(path) .. "/books" }) end
    for name, run in pairs({ file = function() return org.file(path) end, id = function() return org.find("far") end,
      title = function() return org.find({ path = path, title = "Far" }) end, export = function() return org.export(path, "html") end,
      files = org.files, search = function() return org.search("remote") end }) do
      reset()
      local found, problem = run()
      out[name] = { type(found) == "table" and vim.islist(found) and #found or found ~= nil, problem or false }
    end
    return out
  ]], H.path("z.org"))
  local one, problem = not is_stuck, is_stuck and NOT_READ or false
  T.eq({ file = { one, problem }, id = { one, problem }, title = { one, problem }, export = { one, problem },
    files = { is_stuck and 1 or 2, problem }, search = { is_stuck and 0 or 1, problem } }, got)
end)

both("an export", function(is_stuck)
  local got = child.lua([[
    local text, doc = require("straps-org.export").text(vim.api.nvim_buf_get_lines(0, 0, -1, false), (...), "html")
    return { text:find('href="z.html#', 1, true) ~= nil, vim.fn.sort(doc.problems) }
  ]], H.path("a.org"))
  local late = " was not found: " .. NOT_READ
  T.eq(is_stuck and { "the link file:z.org::*Far may lead to the wrong place: " .. NOT_READ,
    "the link id:far" .. late, "the link id:none" .. late } or { "the link id:none leads nowhere" }, got[2])
end)

both("a table of worked time over named files", function(is_stuck)
  local got = child.lua([[
    local entry = require("straps-org.index").get((...))
    local lines, problem = require("straps-org.report").table(':scope ("z.org")', entry)
    return { lines ~= nil, type(problem) == "string" and problem or false }
  ]], H.path("a.org"))
  T.eq({ not is_stuck, is_stuck and NOT_READ or false }, got)
end)

test("the agenda does not wait, and says that files are not read yet", function()
  begin(false)
  local first = child.lua([[
    require("straps-org.agenda").commands.match("remote")
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  ]])
  T.eq({ true, true, false }, { first:find("reading the files", 1, true) ~= nil, first:find("not all files are read yet", 1, true) ~= nil, first:find("nothing found", 1, true) ~= nil })
  H.settle(300)
  T.eq({ true, false, false }, { H.has("Far"), H.has("reading"), H.has("not all files") })
  child.lua("require('straps-org.agenda').commands.match('nosuch')")
  T.eq({ true, false }, { H.has("nothing found"), H.has("not all files") })
end)

test("an export finds the place in a file that was not read", function()
  begin(false, nil, { ["a.org"] = "* A\n[[file:z.org::Far away][x]]", ["z.org"] = "* Far away\n:PROPERTIES:\n:CUSTOM_ID: own\n:END:" })
  has(child.lua("return (require('straps-org.export').text(vim.api.nvim_buf_get_lines(0, 0, -1, false), (...), 'html'))", H.path("a.org")), 'href="z.html#own"')
end)

test("the values can be put into a list, and a message comes only when it is needed", function()
  local function count()
    return child.lua([=[
      local org = require("straps-org.api")
      local function counted(...) return select("#", ...) end
      return { counted(org.files()), counted(org.search("x")), counted(org.find("nosuch")), counted(org.file("/nosuch.org")),
        counted(org.find({ path = "/nosuch.org", title = "x" })) }
    ]=])
  end
  begin(false)
  T.eq({ 1, 1, 1, 1, 1 }, count())
  begin(true)
  T.eq({ 2, 2, 2, 2, 2 }, count())
  child.lua("require('straps-org.index').wait = _G.old_wait")
end)

test("a target that is read already is not waited for", function()
  begin(true, nil, { ["a.org"] = "* Mine\n[[id:own][x]] [[*Target]] [[file:n.txt::2][y]]\n* Target\n:PROPERTIES:\n:ID: own\n:END:", ["n.txt"] = "one\ntwo" })
  child.lua("local index = require('straps-org.index') _G.waits = 0 index.wait = function() _G.waits = _G.waits + 1 return false end")
  T.eq({ 2, 2, "n.txt" }, { ask("textDocument/definition", 1, 4)[1].range.start.line, ask("textDocument/definition", 1, 18)[1].range.start.line,
    vim.fs.basename(ask("textDocument/definition", 1, 32)[1].uri) })
  child.at(2, 3)
  press("gx")
  T.eq({ 3, {}, 0 }, { child.cursor()[1], child.notices(), child.lua("require('straps-org.index').wait = _G.old_wait return _G.waits") })
end)

test("a note below an older clock says that another file is not read", function()
  begin(true, "{ capture = { c = { about = 'c', template = '* Under\\n%?', clock = true } } }",
    { ["a.org"] = "* Old\nCLOCK: [2026-01-01 Thu 10:00]", ["z.org"] = "* New\nCLOCK: [2026-01-02 Fri 10:00]" })
  press(",cc")
  T.eq({ true, { UNKNOWN } }, { H.shown("Under"), child.notices() })
  child.lua("require('straps-org.index').wait = _G.old_wait")
end)

test("a folder that cannot be read is named", function()
  begin(false, "{ capture = { c = { about = 'c', template = '* Under\\n%?', clock = true } } }",
    { ["a.org"] = "* Mine\n[[id:none][y]]", ["locked/z.org"] = "* Far" })
  vim.uv.fs_chmod(H.path("locked"), 0)
  local got = {}
  for _, keys in ipairs({ ",F", ",B", ",wo", ",wj", ",wl", "gx", ",cc" }) do
    child.at(2, 3)
    press(keys)
    local said = child.notices()
    got[#got + 1] = { keys, #said, said[1] and said[1]:find("Not read: " .. H.path("locked"), 1, true) ~= nil }
  end
  vim.uv.fs_chmod(H.path("locked"), 493)
  T.eq({ { ",F", 1, true }, { ",B", 1, true }, { ",wo", 1, true }, { ",wj", 1, true }, { ",wl", 1, true }, { "gx", 1, true },
    { ",cc", 1, true } }, got)
end)

test("no file at all names the folder that cannot be read", function()
  begin(false)
  child.lua("vim.cmd('silent! %bwipeout!') vim.bo.filetype = '' require('straps-org').setup({ files = { (...) }, notebooks = (...) .. '/books', prefix = ',' })", H.path("none"))
  press(",f")
  T.eq({ "Org: no Org file is known, see the option files. Not read: " .. vim.fn.fnamemodify(H.path("none"), ":~") .. " (it does not exist)" }, child.notices())
end)

test("the wait ends when the reading fails, and the message names the error", function()
  begin(false)
  child.lua("local links = require('straps-org.links') _G.prepare = links.prepare links.prepare = function() error('the reading broke') end")
  local took = child.lua("local from = vim.uv.hrtime() require('straps-org.actions').run('find_tag') return (vim.uv.hrtime() - from) / 1e6")
  local said = child.notices()
  child.lua("require('straps-org.links').prepare = _G.prepare")
  T.eq({ true, 1, true }, { took < 2000, #said, said[1]:find("could not be read: .*the reading broke$") ~= nil })
  child.keys("<Esc><Esc>")
  press(",F")
  has(table.concat(child.screen(), "\n") .. vim.inspect(child.notices()), "remote")
end)

test("a buffer that changes during the wait is looked at again", function()
  local text = "* Mine\n[[*Target]]\n* Target\nCLOCK: [2026-01-01 Thu 10:00]"
  local function during(code, line, keys)
    begin(false, nil, { ["a.org"] = text, ["z.org"] = "* Far" })
    child.lua("local index, code = require('straps-org.index'), ... index.wait = function() index.wait = _G.old_wait loadstring(code)() return _G.old_wait() end", code)
    child.at(line)
    press(keys)
    return child.notices()
  end
  local insert = "vim.api.nvim_buf_set_lines(0, 0, 0, false, { '* New', 'a', 'b', 'c' })"
  T.eq({ {}, true }, { during(insert, 3, ",B"), H.shown("Links to Target") })
  child.lua("vim.cmd('stopinsert')")
  child.keys("<C-\\><C-n>")
  child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_config(win).relative ~= '' then pcall(vim.api.nvim_win_close, win, true) end end")
  during(insert, 1, ",wi")
  T.eq("* Mine", child.lines()[5])
  T.eq(true, child.lines()[6] == ":LOGBOOK:" and child.lines()[7]:find("CLOCK", 1, true) ~= nil)
  child.lua("vim.cmd('silent! %bwipeout!')")
  T.eq({ "Org: worked", true }, { (during(insert, 1, ",wo")[1] or ""):sub(1, 11), child.text():find("* Target\nCLOCK: [2026-01-01 Thu 10:00]--[", 1, true) ~= nil })
  for _, keys in ipairs({ ",B", ",wo", ",wi" }) do
    T.eq({ keys, { "Org: the buffer is gone" } }, { keys, during("vim.cmd('bwipeout!')", 1, keys) })
  end
  T.eq({}, during("vim.cmd('bwipeout!')", 3, ",il"))
end)

test("a rename stops when the buffer changes or closes during the wait", function()
  local files = { ["a.org"] = "* Mine\n[[*Target]]\n* Target\nword\nmore\n* Last", ["z.org"] = "* Z\n[[file:a.org::*Target][x]]" }
  local function rename(code)
    begin(false, nil, files)
    child.lua("_G.first = vim.api.nvim_get_current_buf() local index, code = require('straps-org.index'), ... index.wait = function() index.wait = _G.old_wait loadstring(code)() return _G.old_wait() end", code)
    child.at(3, 3)
    child.lua("vim.lsp.buf.rename('Renamed') vim.wait(1500, function() return #notices > 0 or #vim.api.nvim_list_bufs() > 0 and vim.fn.bufloaded('z.org') == 1 end, 5) vim.wait(100)")
    local lines = child.lua("return vim.api.nvim_buf_is_loaded(_G.first) and table.concat(vim.api.nvim_buf_get_lines(_G.first, 0, -1, false), '\\n')")
    local far = child.lua("local buf = vim.fn.bufnr('z.org') return buf > 0 and vim.fn.bufloaded(buf) == 1 and vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1]")
    local said = vim.inspect(child.notices())
    child.lua("vim.cmd('silent! %bwipeout!')")
    return { lines, far, said:find("the buffer changed or was closed while the files were read, so nothing was renamed", 1, true) ~= nil }
  end
  T.eq({ "* Mine\n[[*Renamed]]\n* Renamed\nword\nmore\n* Last", "[[file:a.org::*Renamed][x]]", false }, rename(""))
  T.eq({ "* New\na\n* Other\nb\n" .. files["a.org"], false, true }, rename("vim.api.nvim_buf_set_lines(0, 0, 0, false, { '* New', 'a', '* Other', 'b' })"))
  T.eq({ "* Mine\n[[*Target]]\nmore\n* Last", false, true }, rename("vim.api.nvim_buf_set_lines(0, 2, 4, false, {})"))
  T.eq({ false, false, true }, rename("vim.cmd('bwipeout!')"))
end)

test("a file that cannot be read is named when something else is found", function()
  local text = "* Mine :here:\n[[*Old]]\n* Old\nCLOCK: [2026-01-01 Thu 10:00]"
  local options = "{ capture = { c = { about = 'c', template = '* Under\\n%?', clock = true }, k = { about = 'k', template = '* at %k\\n%?', file = 'n.org' } } }"
  for _, case in ipairs({ { ",f" }, { ",F" }, { ",B" }, { ",il" }, { ",wo", true }, { ",wq", true }, { ",wj", true }, { ",wi", true, 5 }, { ",cc", true }, { ",ck", true } }) do
    begin(false, options, { ["a.org"] = text .. "\n* Third", ["z.org"] = "* New\nCLOCK: [2026-01-02 Fri 10:00]" })
    vim.uv.fs_chmod(H.path("z.org"), 0)
    child.at(case[3] or case[1] == ",B" and 3 or 1)
    press(case[1])
    local named = vim.tbl_filter(function(each) return each:find("Not read: " .. H.path("z.org"), 1, true) ~= nil end, child.notices())
    vim.uv.fs_chmod(H.path("z.org"), 420)
    T.eq({ case[1], 1, case[2] or false }, { case[1], #named, named[1] ~= nil and named[1]:find("a clock that runs in another file is not known: ", 1, true) ~= nil })
    child.keys("<C-\\><C-n>")
    child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_config(win).relative ~= '' then pcall(vim.api.nvim_win_close, win, true) end end vim.cmd('silent! %bwipeout!')")
  end
end)

test("a folder that does not exist is not named when something is found", function()
  begin(false, "{ files = { vim.fn.getcwd(), vim.fn.getcwd() .. '/none' } }", { ["a.org"] = "* Mine :here:\nCLOCK: [2026-01-01 Thu 10:00]\n* Other" })
  child.lua("require('straps-org').setup({ files = { (...), (...) .. '/none' }, notebooks = (...) .. '/books', notes = (...) .. '/n.org', prefix = ',' })", H.folder)
  press(",F")
  T.eq({ true, {} }, { H.shown("here"), child.notices() })
  child.keys("<C-\\><C-n>")
  child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_config(win).relative ~= '' then pcall(vim.api.nvim_win_close, win, true) end end")
  child.at(3)
  press(",wo")
  T.eq(1, #child.notices())
end)

test("find and file name a file that cannot be read", function()
  begin(false, nil, { ["a.org"] = "* Mine\n:PROPERTIES:\n:ID: own\n:END:", ["z.org"] = "* Far\n:PROPERTIES:\n:ID: far\n:END:" })
  vim.uv.fs_chmod(H.path("z.org"), 0)
  local got = child.lua([=[
    local org, folder, out = require("straps-org.api"), ..., {}
    local function ask(run, ...)
      local count, value, text = select("#", run(...)), run(...)
      out[#out + 1] = { count, value ~= nil, type(text) == "string" and text:find("^Not read: .*z%.org %(") ~= nil }
    end
    ask(org.find, "far") ask(org.find, "own") ask(org.find, { path = folder .. "/z.org", title = "Far" }) ask(org.file, folder .. "/z.org")
    ask(org.file, folder .. "/none.org")
    return out
  ]=], H.folder)
  vim.uv.fs_chmod(H.path("z.org"), 420)
  T.eq({ { 2, false, true }, { 1, true, false }, { 2, false, true }, { 2, false, true }, { 1, false, false } }, got)
end)

test("the clock of the heading at the cursor stops and is dropped without a wait", function()
  for _, case in ipairs({ { ",wo", 3, 0, false }, { ",wq", 3, 0, false }, { ",wo", 1, 1, true } }) do
    begin(false, nil, { ["a.org"] = "* Mine\n* Target\nCLOCK: [2026-01-01 Thu 10:00]", ["z.org"] = "* Far" })
    child.lua("local index = require('straps-org.index') _G.waits = 0 index.wait = function() _G.waits = _G.waits + 1 return _G.old_wait() end")
    child.at(case[2])
    press(case[1])
    local said = child.notices()
    T.eq({ case[1], case[3], 1, case[4], false }, { case[1], child.lua("return _G.waits"), #said, said[1]:find(" today", 1, true) ~= nil,
      child.text():find("CLOCK: [2026-01-01 Thu 10:00]\n", 1, true) ~= nil or vim.endswith(child.text(), "CLOCK: [2026-01-01 Thu 10:00]") })
    child.lua("require('straps-org.index').wait = _G.old_wait vim.cmd('silent! %bwipeout!')")
  end
end)

test("the calendar, the reminders and the timer of the clock do not wait", function()
  begin(false)
  T.eq({ 0, true }, child.lua([=[
    package.loaded["straps-org.clock"] = nil
    local index, clock = require("straps-org.index"), require("straps-org.clock")
    local waits, old, new_timer, timed = 0, index.wait, vim.uv.new_timer, nil
    index.wait = function() waits = waits + 1 return old() end
    require("straps-org.agenda").busy(740000, 31)
    require("straps-org.remind").check()
    vim.uv.new_timer = function()
      return { start = function(_, _, _, run) timed = run end, stop = function() end, close = function() end }
    end
    clock.watch()
    vim.uv.new_timer = new_timer
    if timed then timed() end
    vim.wait(20)
    index.wait = old
    return { waits, timed ~= nil }
  ]=]))
end)

test("completion from other files does not wait", function()
  begin(false, nil, { ["a.org"] = "* A", ["z.org"] = "* Far :remote:\n:PROPERTIES:\n:ID: far\n:Colour: red\n:END:" })
  local function words(lines, col)
    return child.lua([=[
      local lines, col = ...
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      local index = require("straps-org.index")
      local waits, old = 0, index.wait
      index.wait = function() waits = waits + 1 return old() end
      local found = require("straps-org.complete").items(0, #lines - 1, #lines[#lines])
      index.wait = old
      return { waits, table.concat(vim.tbl_map(function(each) return each.word end, found and found.items or {}), " ") }
    ]=], lines)
  end
  local cases = { { { "* A :" }, "remote" }, { { "[[id:" }, "id:far" }, { { "[[Fa" }, "id:far" },
    { { "* A", ":PROPERTIES:", ":" }, "Colour" }, { { "* A", ":PROPERTIES:", ":Colour: " }, "red" } }
  for _, case in ipairs(cases) do T.eq({ case[2], 0 }, { case[2], words(case[1])[1] }) end
  child.lua("require('straps-org.index').wait()")
  for _, case in ipairs(cases) do has(words(case[1])[2], case[2]) end
end)

test("completion and the status line do not wait", function()
  begin(false)
  T.eq(false, child.lua([[
    local index = require("straps-org.index")
    local called, old = false, index.wait
    index.wait = function() called = true return old() end
    require("straps-org.clock").status()
    require("straps-org.actions").complete_tags("r")
    require("straps-org.complete").edits(0, 0, 2)
    vim.cmd("redraw")
    index.wait = old
    return called
  ]]))
end)
