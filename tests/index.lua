local T = ...
local config, index, paths = require("straps-org.config"), require("straps-org.index"), require("straps-org.paths")
local api, uv = vim.api, vim.uv
local top = uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/index"
local count, folder = 0, nil

local function put(name, text)
  local path = name:sub(1, 1) == "/" and name or folder .. "/" .. name
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "wb"))
  file:write(text or "")
  file:close()
  return path
end
local function setup(files) config.setup({ files = files or { folder .. "/org" }, notebooks = folder .. "/books" }) end
local function refresh()
  local status
  index.refresh(function(result) status = result end)
  assert(vim.wait(5000, function() return status ~= nil end, 1), "the index did not finish")
  return status
end
local function names(kind)
  return vim.tbl_map(function(entry) return entry.path:sub(#folder + 2) .. " " .. entry.kind end, index.entries(kind))
end
local function title(name)
  local entry = index.get(folder .. "/" .. name)
  return entry and (entry.outline.headings[1] or {}).title
end
local function count_a_second_per_look()
  local hrtime, now = uv.hrtime, 0
  uv.hrtime = function()
    if not debug.getinfo(2, "S").source:find("straps-org/index.lua", 1, true) then return hrtime() end
    now = now + 1e9
    return now
  end
  return function() uv.hrtime = hrtime end
end
local function settle() vim.wait(130, function() return false end) end

local function test(name, body)
  T.test(name, function()
    count = count + 1
    folder = top .. "/" .. count
    vim.fn.mkdir(folder .. "/org", "p")
    setup()
    index.setup()
    local ok, err = xpcall(body, debug.traceback)
    vim.wait(5000, function() return not index.status().loading end, 1)
    vim.cmd("silent! %bwipeout!")
    config.setup()
    if not ok then error(err, 0) end
  end)
end

test("directories, patterns and single files are listed", function()
  for _, name in ipairs({ "org/a.org", "org/deep/er/b.org", "org/x.txt", "org/a.org_archive", "org/.git/c.org", "org/.hid.org", "one/n.txt", "books/n.org",
    "glob/a.org", "glob/a.org_archive", "glob/b.txt", "glob/in/c.org", "all/in/d.org", "other/o.org" }) do put(name, "* A") end
  uv.fs_symlink(folder .. "/other", folder .. "/org/link")
  uv.fs_symlink(folder .. "/other/o.org", folder .. "/org/o.org")
  uv.fs_symlink(folder .. "/org", folder .. "/org/deep/loop")
  setup({ folder .. "/org", folder .. "/one/n.txt", folder .. "/glob/*", folder .. "/all/**/*.org", folder .. "/gone" })
  T.eq({ false, false }, { index.status().complete, index.status().loading })
  local status = refresh()
  T.eq({
    "all/in/d.org files", "books/n.org notebooks", "glob/a.org files", "glob/a.org_archive files", "one/n.txt files", "org/a.org files",
    "org/deep/er/b.org files",
  }, names())
  T.eq({ "books/n.org notebooks" }, names("notebooks"))
  T.eq({ true, false, 7, 7 }, { status.complete, status.loading, status.done, status.total })
  T.eq({ { path = folder .. "/gone", message = "it does not exist" } }, status.problems)
end)

test("a pattern without ** is read no deeper than it reaches", function()
  put("wide/a.org")
  put("wide/in/deep/b.org")
  put("wide/.git/c.org")
  local read, scandir = {}, uv.fs_scandir
  uv.fs_scandir = function(path)
    read[#read + 1] = path:sub(#folder + 2)
    return scandir(path)
  end
  setup({ folder .. "/wide/*.org" })
  refresh()
  setup({ folder .. "/wide/*/*.org" })
  refresh()
  uv.fs_scandir = scandir
  T.eq({ "wide", "wide", "wide/in" }, read)
end)

test("a refresh follows changed, new and deleted files", function()
  local path = put("org/a.org", "* A1")
  put("org/b.org", "* B")
  refresh()
  local kept = index.get(folder .. "/org/b.org")
  settle()
  refresh()
  kept = index.get(folder .. "/org/b.org")
  put("org/a.org", "* A2")
  put("org/c.org", "* C")
  T.eq({ "A1", nil }, { title("org/a.org"), title("org/c.org") })
  refresh()
  T.eq({ "A2", "C", true }, { title("org/a.org"), title("org/c.org"), rawequal(kept, index.get(folder .. "/org/b.org")) })
  put("org/a.org", "* A3")
  refresh()
  T.eq("A3", title("org/a.org"))
  uv.fs_unlink(path)
  refresh()
  T.eq({ "org/b.org files", "org/c.org files" }, names())
end)

test("a file read in the moment of its last change is read again", function()
  local path, stat = put("org/a.org", "* A1"), uv.fs_stat
  local fixed = stat(path)
  uv.fs_stat = function(name) return name == path and fixed or stat(name) end
  refresh()
  put("org/a.org", "* A2")
  settle()
  refresh()
  local again = title("org/a.org")
  put("org/a.org", "* A3")
  refresh()
  uv.fs_stat = stat
  T.eq({ "A2", "A2" }, { again, title("org/a.org") })
end)

test("a loaded buffer counts before the file", function()
  local path = put("org/a.org", "* Disk")
  refresh()
  vim.cmd("silent edit! " .. path)
  api.nvim_buf_set_lines(0, 0, -1, false, { "* Buffer" })
  T.eq("Buffer", title("org/a.org"))
  api.nvim_buf_set_lines(0, 0, -1, false, { "* Again" })
  T.eq("Again", title("org/a.org"))
  api.nvim_buf_set_lines(0, 0, -1, false, { "* Buffer" })
  refresh()
  T.eq("Buffer", title("org/a.org"))
  vim.cmd("silent bwipeout!")
  T.eq("Disk", title("org/a.org"))
  vim.cmd("silent edit! " .. folder .. "/org/new.org")
  api.nvim_buf_set_lines(0, 0, -1, false, { "* New" })
  vim.cmd("silent edit! " .. put("elsewhere/e.org", "* E"))
  T.eq({ "elsewhere/e.org open", "org/a.org files", "org/new.org files" }, names())
  refresh()
  T.eq({ "elsewhere/e.org open", "org/a.org files", "org/new.org files" }, names())
  vim.cmd("silent! %bwipeout!")
  T.eq({ "org/a.org files" }, names())
end)

test("an edit by the plugin and a save are seen without a refresh", function()
  local path = put("org/a.org", "* A")
  refresh()
  put("org/a.org", "* Edited")
  put("org/n.org", "* N")
  for _, name in ipairs({ path, folder .. "/org/n.org", folder .. "/other.org" }) do
    api.nvim_exec_autocmds("User", { pattern = "StrapsOrgChanged", data = { path = name } })
  end
  T.eq({ "Edited", "N", 2 }, { title("org/a.org"), title("org/n.org"), #index.entries() })
end)

test("a changed setup file changes the states of the files that read it", function()
  local setup_file = put("org/setup.txt", "#+TODO: WAIT | OK")
  put("org/a.org", "#+SETUPFILE: setup.txt\n* WAIT A")
  put("org/b.org", "#+SETUPFILE: later.txt\n* LATER B")
  vim.cmd("silent edit! " .. put("org/c.org", "#+SETUPFILE: setup.txt\n* WAIT C"))
  refresh()
  T.eq({ "A", "LATER B", "C" }, { title("org/a.org"), title("org/b.org"), title("org/c.org") })
  settle()
  refresh()
  put("org/setup.txt", "#+TODO: STOP | OK")
  put("org/later.txt", "#+TODO: LATER | OK")
  refresh()
  T.eq({ "WAIT A", "B", "WAIT C" }, { title("org/a.org"), title("org/b.org"), title("org/c.org") })
  vim.cmd("silent edit! " .. setup_file)
  api.nvim_buf_set_lines(0, 0, -1, false, { "#+TODO: WAIT | OK" })
  vim.cmd("silent write")
  T.eq({ "A", "C" }, { title("org/a.org"), title("org/c.org") })
end)

test("a new configuration drops the old files", function()
  put("org/a.org", "* WAIT A")
  put("two/b.org", "* B")
  refresh()
  config.setup({ files = { folder .. "/two" }, notebooks = folder .. "/books", todo = { "WAIT | OK" } })
  T.eq({ {}, false }, { names(), index.status().complete })
  local calls = 0
  index.refresh(function() calls = calls + 1 end)
  setup({ folder .. "/org" })
  assert(vim.wait(5000, function() return calls > 0 end, 1))
  T.eq({ 1, { "org/a.org files" } }, { calls, names() })
end)

test("a configuration changed during a refresh starts it again", function()
  for number = 1, 30 do put("org/" .. number .. ".org", "* A") end
  put("two/b.org", "* B")
  local usual_clock, status = count_a_second_per_look(), nil
  index.refresh(function(result) status = result end)
  local begun, waiting = vim.wait(5000, function() return index.status().done > 3 end, 1), 0
  for _ = 1, 3 do index.refresh(function() waiting = waiting + 1 end) end
  setup({ folder .. "/two" })
  local ended = vim.wait(5000, function() return status ~= nil end, 1)
  usual_clock()
  T.eq(3, waiting)
  T.eq({ true, true, true, 1, { "two/b.org files" } }, { begun, ended, status.complete, status.total, names() })
end)

test("a file that cannot be read is reported and not listed", function()
  local path = put("org/bad.org", "* \255")
  put("org/a.org", "* A")
  T.eq({ { path = path, message = "it is not encoded in UTF-8" } }, refresh().problems)
  T.eq({ "org/a.org files" }, names())
  T.eq(nil, index.get(path))
end)

test("a request during a refresh starts another one", function()
  put("org/a.org", "* A")
  local order = {}
  index.refresh(function()
    order[#order + 1] = "first"
    put("org/b.org", "* B")
    index.refresh(function() order[#order + 1] = "inner " .. #index.entries() end)
  end)
  index.refresh(function() order[#order + 1] = "second " .. #index.entries() end)
  T.eq({ true, {} }, { index.status().loading, order })
  assert(vim.wait(5000, function() return #order == 3 end, 1))
  T.eq({ "first", "second 1", "inner 2" }, order)
end)

test("an error in a callback does not stop the others", function()
  local notify, reported, called = vim.notify, 0, false
  index.refresh(function() error("broken") end)
  index.refresh(function() called = true end)
  vim.notify = function(text, level)
    if level == vim.log.levels.ERROR and text:find("broken", 1, true) then reported = reported + 1 end
  end
  local ok = vim.wait(5000, function() return called end, 1)
  local is_reported = vim.wait(1000, function() return reported > 0 end, 1)
  vim.notify = notify
  T.eq({ true, true, 1 }, { ok, is_reported, reported })
end)

local function place(target)
  if not target then return nil end
  return { target.path and target.path:sub(#folder + 2), target.row, target.missing or target.unknown }
end

test("many requests during a refresh cause one more", function()
  local events, calls = 0, 0
  local group = api.nvim_create_augroup("StrapsOrgIndexTest", {})
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgIndexed", callback = function(event)
    events = events + (event.data.complete and 1 or 0)
  end })
  index.refresh(function() for _ = 1, 20 do index.refresh(function() calls = calls + 1 end) end end)
  vim.wait(5000, function() return calls > 0 end, 1)
  for _ = 1, 20 do index.refresh(function() calls = calls + 1 end) end
  vim.wait(5000, function() return calls == 40 and not index.status().loading end, 1)
  api.nvim_del_augroup_by_id(group)
  T.eq({ 40, 3 }, { calls, events })
end)

test("requests after a refresh has begun wait for one more", function()
  for number = 1, 30 do put("org/" .. number .. ".org", "* A") end
  local usual_clock, calls, events = count_a_second_per_look(), {}, 0
  local group = api.nvim_create_augroup("StrapsOrgIndexTest", {})
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgIndexed", callback = function() events = events + 1 end })
  index.refresh(function() calls[#calls + 1] = "first " .. #index.entries() end)
  vim.wait(5000, function() return index.status().done > 3 end, 1)
  put("org/0.org", "* New")
  for _ = 1, 3 do index.refresh(function() calls[#calls + 1] = "next " .. #index.entries() end) end
  vim.wait(5000, function() return #calls == 4 and not index.status().loading end, 1)
  usual_clock()
  api.nvim_del_augroup_by_id(group)
  T.eq({ { "first 30", "next 31", "next 31", "next 31" }, 2 }, { calls, events })
end)

test("a file that a link replaces is listed only under its own path", function()
  local a, b, o = put("org/a.org", "* A\n:PROPERTIES:\n:ID: x\n:END:"), folder .. "/org/b.org", put("org/o.org", "* O")
  refresh()
  uv.fs_rename(a, b)
  uv.fs_symlink(b, a)
  uv.fs_rename(o, folder .. "/o.org")
  uv.fs_symlink(folder .. "/o.org", o)
  refresh()
  T.eq({ { "org/b.org files" }, 1 }, { names(), #index.find_id("x") })
end)

test("a link with a new target is followed again", function()
  put("v1/a.org", "* A1")
  put("v2/a.org", "* A2")
  local one, two = put("one.txt", "#+TODO: ONE | X"), put("two.txt", "#+TODO: TWO | X")
  uv.fs_symlink(folder .. "/v1", folder .. "/root")
  uv.fs_symlink(one, folder .. "/org/set.txt")
  put("org/s.org", "#+SETUPFILE: set.txt\n* TWO S")
  setup({ folder .. "/root", folder .. "/org", folder })
  refresh()
  T.eq("TWO S", title("org/s.org"))
  setup({ folder .. "/root", folder .. "/org", folder .. "/one.txt", folder .. "/two.txt" })
  refresh()
  settle()
  refresh()
  vim.cmd("silent edit! " .. folder .. "/v2/a.org")
  T.eq({ "org/s.org files", "v1/a.org files", "v2/a.org open" }, vim.list_slice(names("files"), 2, 3) and { names()[2], names()[4], names()[5] })
  uv.fs_unlink(folder .. "/root")
  uv.fs_symlink(folder .. "/v2", folder .. "/root")
  uv.fs_unlink(folder .. "/org/set.txt")
  uv.fs_symlink(two, folder .. "/org/set.txt")
  refresh()
  T.eq({ { "one.txt files", "org/s.org files", "two.txt files", "v2/a.org files" }, "S" }, { names(), title("org/s.org") })
end)

test("a buffer counts for a file named directly, whatever its type", function()
  setup({ folder .. "/n.txt" })
  vim.cmd("silent edit! " .. folder .. "/n.txt")
  api.nvim_buf_set_lines(0, 0, -1, false, { "* New" })
  T.eq({ "n.txt files" }, names())
  vim.cmd("silent! %bwipeout!")
  vim.cmd("silent edit! " .. put("foo", "* F"))
  vim.bo.filetype = "org"
  T.eq({ "foo open" }, names())
  vim.bo.filetype = "text"
  T.eq({}, names())
  vim.bo.filetype, vim.bo.buftype = "org", "nofile"
  T.eq({}, names())
end)

test("of two buffers for one file the one with its real path counts", function()
  local path = put("org/a.org", "* A")
  for _, name in ipairs({ "z.org", "org/a.org", "y.org" }) do
    local buf = api.nvim_create_buf(true, false)
    vim.bo[buf].swapfile = false
    api.nvim_buf_set_name(buf, folder .. "/" .. name)
    api.nvim_buf_set_lines(buf, 0, -1, false, { "* " .. name })
  end
  uv.fs_symlink(path, folder .. "/z.org")
  uv.fs_symlink(path, folder .. "/y.org")
  T.eq({ 1, "org/a.org" }, { #index.entries(), title("org/a.org") })
end)

test("a partial write and an append are seen", function()
  refresh()
  vim.cmd("silent edit! " .. folder .. "/other.txt")
  api.nvim_buf_set_lines(0, 0, -1, false, { "* One", "* Two" })
  vim.cmd("silent 2write " .. folder .. "/org/p.org")
  T.eq("Two", title("org/p.org"))
  vim.cmd("silent 1write >> " .. folder .. "/org/p.org")
  T.eq(2, #index.get(folder .. "/org/p.org").outline.headings)
end)

test("an error during a refresh is reported and the next one works", function()
  put("org/a.org", "* A")
  local address = require("straps-org.address")
  local ids = address.ids
  T.eq(true, refresh().complete)
  address.ids = function() error("broken") end
  local status = refresh()
  address.ids = ids
  T.eq({ false, false, 1, true }, { status.complete, status.loading, #status.problems, status.problems[1].message:find("broken") ~= nil })
  T.eq({ true, {} }, { refresh().complete, index.status().problems })
end)

test("a directory opened as a buffer is no file", function()
  put("org/a.org", "* A")
  refresh()
  local buf = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(buf, folder .. "/org")
  vim.bo[buf].filetype = "org"
  T.eq({ "org/a.org files" }, names())
  vim.cmd("silent! %bwipeout!")
  T.eq({ { "org/a.org files" }, {} }, { names(), refresh().problems })
end)

test("the kind of a file follows a link with a new target", function()
  put("books/b.org", "* B")
  put("v2/c.org", "* C")
  uv.fs_symlink(folder .. "/books", folder .. "/root")
  setup({ folder .. "/root" })
  refresh()
  settle()
  refresh()
  T.eq({ "books/b.org files" }, names())
  uv.fs_unlink(folder .. "/root")
  uv.fs_symlink(folder .. "/v2", folder .. "/root")
  vim.cmd("silent edit! " .. folder .. "/v2/c.org")
  T.eq({ "books/b.org files", "v2/c.org open" }, names())
  vim.cmd("silent write")
  T.eq({ "books/b.org files", "v2/c.org files" }, names())
  refresh()
  T.eq({ "books/b.org notebooks", "v2/c.org files" }, names())
end)

test("an open file reads a setup file again that another program changed, and no other file", function()
  local setup_file = put("org/setup.org", "#+TODO: WAIT | OK")
  vim.cmd("silent edit! " .. put("org/plain.org", "* WAIT B"))
  vim.cmd("silent edit! " .. put("org/open.org", "#+SETUPFILE: setup.org\n* WAIT A"))
  settle()
  local before, plain = index.get(folder .. "/org/open.org"), index.get(folder .. "/org/plain.org")
  T.eq({ "A", "WAIT B" }, { title("org/open.org"), title("org/plain.org") })
  T.eq(true, index.get(folder .. "/org/open.org") == before)
  local file = assert(io.open(setup_file, "wb"))
  file:write("#+TODO: STOP | OK")
  file:close()
  T.eq("WAIT A", title("org/open.org"))
  settle()
  local after = index.get(folder .. "/org/open.org")
  T.eq({ true, true }, { index.get(folder .. "/org/open.org") == after, index.get(folder .. "/org/plain.org") == plain })
  vim.uv.fs_unlink(setup_file)
  T.eq("WAIT A", title("org/open.org"))
  put("org/setup.org", "#+TODO: WAIT | OK")
  T.eq("A", title("org/open.org"))
end)

test("a setup file that becomes allowed is read", function()
  put("proj/set.txt", "#+TODO: WAIT | OK")
  local path = put("proj/in/p.org", "#+SETUPFILE: ../set.txt\n* WAIT P")
  setup({ path })
  refresh()
  settle()
  refresh()
  T.eq("WAIT P", title("proj/in/p.org"))
  vim.fn.mkdir(folder .. "/proj/.git")
  refresh()
  T.eq("P", title("proj/in/p.org"))
end)

test("files that read a saved setup file are read again with pauses", function()
  local set, slices = put("org/set.txt", "#+TODO: WAIT | OK"), 0
  for number = 1, 20 do put("org/" .. number .. ".org", "#+SETUPFILE: set.txt\n* WAIT A") end
  refresh()
  settle()
  refresh()
  vim.cmd("silent edit! " .. set)
  api.nvim_buf_set_lines(0, 0, -1, false, { "#+TODO: STOP | OK" })
  vim.cmd("silent write")
  local settings, usual_clock, defer, seen = config.for_lines, count_a_second_per_look(), vim.defer_fn, {}
  vim.defer_fn = function(...)
    slices = slices + 1
    return defer(...)
  end
  config.for_lines = function(...)
    seen[slices] = (seen[slices] or 0) + 1
    return settings(...)
  end
  refresh()
  usual_clock()
  config.for_lines, vim.defer_fn = settings, defer
  T.eq({ 20, "WAIT A" }, { vim.tbl_count(seen), title("org/1.org") })
end)

test("closed buffers and files marked during a refresh are read one at a time", function()
  local set = put("org/set.txt", "#+TODO: WAIT | OK")
  for number = 1, 20 do
    vim.cmd("silent edit! " .. put("org/" .. number .. ".org", "#+SETUPFILE: set.txt\n* WAIT A"))
  end
  refresh()
  settle()
  refresh()
  local settings, usual_clock, defer, slices, seen = config.for_lines, count_a_second_per_look(), vim.defer_fn, 0, {}
  vim.defer_fn = function(...)
    slices = slices + 1
    return defer(...)
  end
  config.for_lines = function(...)
    seen[slices] = (seen[slices] or 0) + 1
    return settings(...)
  end
  vim.cmd("silent! %bwipeout!")
  refresh()
  local closed = vim.tbl_count(seen)
  seen = {}
  local status
  index.refresh(function(result) status = result end)
  vim.wait(5000, function() return index.status().done == 20 end, 1)
  put("org/set.txt", "#+TODO: STOP | OK")
  api.nvim_exec_autocmds("User", { pattern = "StrapsOrgChanged", data = { path = set } })
  vim.wait(5000, function() return status ~= nil end, 1)
  usual_clock()
  config.for_lines, vim.defer_fn = settings, defer
  T.eq({ 20, 20, "WAIT A" }, { closed, vim.tbl_count(seen), title("org/1.org") })
end)

test("a file whose directory cannot be entered is reported", function()
  local path = put("org/shut/c.org", "* C")
  uv.fs_chmod(folder .. "/org/shut", 420)
  local problems = refresh().problems
  uv.fs_chmod(folder .. "/org/shut", 493)
  T.eq({ 1, path }, { #problems, problems[1].path })
end)

test("a setup file whose directory was renamed behind a link is still followed", function()
  put("org/v1/set.txt", "#+TODO: WAIT | OK")
  put("org/a.org", "#+SETUPFILE: cfg/set.txt\n* WAIT A")
  uv.fs_symlink("v1", folder .. "/org/cfg")
  refresh()
  settle()
  refresh()
  uv.fs_rename(folder .. "/org/v1", folder .. "/org/v2")
  uv.fs_unlink(folder .. "/org/cfg")
  uv.fs_symlink("v2", folder .. "/org/cfg")
  refresh()
  vim.cmd("silent edit! " .. folder .. "/org/v2/set.txt")
  api.nvim_buf_set_lines(0, 0, -1, false, { "#+TODO: STOP | OK" })
  vim.cmd("silent write")
  T.eq("WAIT A", title("org/a.org"))
end)

test("more files than the limit are not listed", function()
  local scandir, next_name, count_of = uv.fs_scandir, uv.fs_scandir_next, 0
  uv.fs_scandir = function(path) return path == folder .. "/org" and path or scandir(path) end
  uv.fs_scandir_next = function(handle)
    if type(handle) ~= "string" then return next_name(handle) end
    count_of = count_of + 1
    if count_of <= 20001 then return count_of .. ".org", "file" end
  end
  local status = refresh()
  uv.fs_scandir, uv.fs_scandir_next = scandir, next_name
  T.eq({ 20000, "only the first 20000 files are listed" }, { status.total, status.problems[1].message })
end)

test("IDs and links lead to a heading in any file", function()
  put("org/a.org", "* A\n:PROPERTIES:\n:ID: one\n:END:\n** Sub\n* Sub\n* Mine\n:PROPERTIES:\n:ID: twice\n:END:")
  put("org/b.org", table.concat({ ":PROPERTIES:", ":ID: file", ":END:", "* From", "[[id:one]]", "[[id:one::*Sub]]", "[[id:one::*Mine]]", "[[id:gone]]",
    "[[id:twice]]", "[[file:a.org]]", "[[file:a.org::*Sub]]", "[[./a.org::6]]", "[[file:none.org]]", "[[file:none.org::*A]]", "[[*Here]]", "[[file:::*Here]]",
    "[[id:file]]", "https://a.b", "* Here", ":PROPERTIES:", ":ID: twice", ":END:", "[[id:one]]" }, "\n"))
  refresh()
  local entry = index.get(folder .. "/org/b.org")
  T.eq({ { "org/a.org", 0 }, { "org/b.org" } }, { place({ path = index.find_id("one")[1].path, row = index.find_id("one")[1].heading.row }), place(index.find_id("file")[1]) })
  T.eq({ 2, 0, nil }, { #index.find_id("twice"), #index.find_id("gone"), index.find_id("file")[1].heading })
  local places = {}
  for number, link in ipairs(require("straps-org.links").read(entry.outline).links) do places[number] = place(index.resolve(link, entry)) or "none" end
  T.eq({
    { "org/a.org", 0 }, { "org/a.org", 4 }, { "org/a.org", nil, true }, { nil, nil, true }, { "org/b.org", 18 }, { "org/a.org" }, { "org/a.org", 4 },
    { "org/a.org", 5 }, { "org/none.org" }, { "org/none.org", nil, true }, { "org/b.org", 18 }, { "org/b.org", 18 }, { "org/b.org" }, "none", { "org/a.org", 0 },
  }, places)
  local function from(name, row)
    return vim.tbl_map(function(back) return back.path:sub(#folder + 6) .. " " .. back.link.row end, index.backlinks(folder .. "/org/" .. name, row))
  end
  T.eq({ { "b.org 4", "b.org 22" }, { "b.org 5", "b.org 10" }, { "b.org 11" } }, { from("a.org", 0), from("a.org", 4), from("a.org", 5) })
  T.eq({ { "b.org 8", "b.org 14", "b.org 15" }, 7 }, { from("b.org", 18), #from("a.org") })
  put("org/c.org", "* C\n[[file:" .. folder .. "/org/a.org::*Mine]] [[in text]]\n<<in text>>\n* D\n:PROPERTIES:\n:ID: gone soon\n:END:")
  refresh()
  local home, away = vim.env.HOME, { type = "file", path = "~/org/c.org" }
  vim.env.HOME = folder
  local target = index.resolve(away, entry)
  vim.env.HOME = home
  T.eq({ "org/c.org" }, place(target))
  settle()
  refresh()
  T.eq({ { "c.org 1" }, { "c.org 1" }, 1 }, { from("a.org", 6), from("c.org", 0), #index.find_id("gone soon") })
  uv.fs_unlink(folder .. "/org/c.org")
  refresh()
  T.eq(0, #index.find_id("gone soon"))
  vim.cmd("silent edit! " .. folder .. "/org/a.org")
  api.nvim_buf_set_lines(0, 2, 3, false, { ":ID: two" })
  T.eq({ 0, 1, {} }, { #index.find_id("one"), #index.find_id("two"), from("a.org", 0) })
end)
