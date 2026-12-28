local T = ...
local address, config, edit = require("straps-org.address"), require("straps-org.config"), require("straps-org.edit")
local parse, paths, save = require("straps-org.parse"), require("straps-org.paths"), require("straps-org.save")
local disk = require("straps-org.disk")
local api = vim.api
local folder = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/refile"
local count = 0
local AGENT, USER = { kind = "agent", session = 7 }, { kind = "user" }

local function put(path, bytes)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "wb"))
  file:write(bytes)
  file:close()
end
local function get(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local bytes = file:read("*a")
  file:close()
  return bytes
end
local function new_file(bytes)
  count = count + 1
  local path = ("%s/org/%d.org"):format(folder, count)
  if bytes then put(path, bytes) end
  return path
end
local function open(bytes)
  local path = new_file(bytes)
  vim.cmd("silent edit! " .. path)
  return path, api.nvim_get_current_buf()
end
local function lines(buf) return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") end
local function loaded() return #vim.tbl_filter(api.nvim_buf_is_loaded, api.nvim_list_bufs()) end
local function text(old, new) return { hunks = { { old = old, new = new } } } end
local function apply(actor, file, more)
  local out, calls = nil, 0
  local request = vim.tbl_extend("force", { actor = actor, file = file, timeout = 400 }, more)
  if actor == USER and not request.origin then request.origin = "agenda" end
  edit.apply(request, function(result) out, calls = result, calls + 1 end)
  return function(limit)
    if limit then vim.wait(limit, function() return out ~= nil end, 10) end
    return out, calls
  end
end
local function run(...) return (apply(...)(2000)) end
local function outcome(result) return result and (result.ok and result.saved or result.reason) end

local function test(name, body)
  T.test(name, function()
    local group = api.nvim_create_augroup("StrapsOrgRefileTest", {})
    local events, straps = {}, package.loaded["straps.protected_paths"]
    package.loaded["straps.protected_paths"] = { match = function(path) return path:find("guarded") and "guarded" or nil end }
    api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgChanged", callback = function(event) events[#events + 1] = event.data end })
    config.setup({ files = { folder .. "/org" }, notebooks = folder .. "/notebooks" })
    save.setup()
    local ok, err = xpcall(body, debug.traceback, events, group)
    package.loaded["straps.protected_paths"] = straps
    api.nvim_del_augroup_by_id(group)
    vim.cmd("silent! %bwipeout!")
    config.setup()
    if not ok then error(err, 0) end
  end)
end

local SOURCE, REST, TREE = "* A\n** a\n* B\n", "* B\n", "* A\n** a\n"

local function subtree(path, title)
  local buf = vim.fn.bufnr("^" .. path .. "$")
  local text = buf > 0 and api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_lines(buf, 0, -1, false)
    or vim.split(get(path):gsub("\n$", ""), "\n", { plain = true })
  local outline = parse.outline(text, config.for_lines(text, path))
  local _, heading = address.find(outline, { path = { title } })
  return { subtree = address.revision(outline, heading, "subtree") }
end
local function refile(actor, file, to, more)
  local ok, revisions = pcall(subtree, file, "A")
  local transfer = { op = "refile", at = { path = { "A" } }, file = to, revisions = ok and revisions or {} }
  return run(actor, file, vim.tbl_extend("force", { transfer = transfer }, more or {}))
end
local function hidden(path, typed)
  vim.cmd("silent edit! " .. path)
  local buf = api.nvim_get_current_buf()
  if typed then api.nvim_buf_set_lines(buf, -1, -1, false, { typed }) end
  vim.cmd("silent enew")
  return buf
end
local function state(path)
  local buf = vim.fn.bufnr("^" .. path .. "$")
  local open_buffer = buf > 0 and api.nvim_buf_is_loaded(buf)
  return { get(path), open_buffer and lines(buf) .. "\n" or nil, open_buffer and vim.bo[buf].modified }
end
local function drop(path) api.nvim_buf_delete(vim.fn.bufnr("^" .. path .. "$"), { force = true }) end

test("every combination of open and changed files saves what it may", function(events)
  local destinations = {
    absent = function() return new_file() end,
    unopened = function() return new_file("* Z\n") end,
    open = function()
      local path = new_file("* Z\n")
      hidden(path)
      return path
    end,
    modified = function()
      local path = new_file("* Z\n")
      hidden(path, "typed")
      return path
    end,
  }
  for _, case in ipairs({
    { "key", "open", "absent", false, true }, { "key", "open", "unopened", false, true },
    { "key", "open", "open", false, false }, { "key", "open", "modified", false, false },
    { "agent", "unopened", "absent", true, true }, { "agent", "unopened", "unopened", true, true },
    { "agent", "unopened", "open", true, true }, 
    { "agent", "open", "absent", true, true }, { "agent", "open", "open", true, true }, 
    { "agent", "modified", "absent", false, true }, { "agent", "modified", "open", false, true },
    { "agenda", "unopened", "open", true, true }, { "agenda", "modified", "unopened", false, true },
  }) do
    local who, from, into, source_saved, destination_saved = unpack(case)
    local name, source, destination = table.concat(vim.tbl_map(tostring, case), " "), new_file(SOURCE), destinations[into]()
    if from ~= "unopened" then hidden(source, from == "modified" and "typed" or nil) end
    if who == "key" then vim.cmd("silent buffer " .. vim.fn.bufnr("^" .. source .. "$")) end
    local before = #events
    local result = refile(who == "agent" and AGENT or USER, source, destination, { origin = who == "key" and "buffer" or nil, create = true })
    T.eq({ name, true, source_saved, destination_saved }, { name, result.ok, result.saved, result.destination_saved })
    local typed = "typed\n"
    local old = REST .. (from == "modified" and typed or "")
    local new = (into == "absent" and "" or "* Z\n") .. (into == "modified" and typed or "") .. TREE
    local kept = into ~= "absent" and "* Z\n" or nil
    T.eq({ name, source_saved and old or SOURCE }, { name, get(source) })
    T.eq({ name, destination_saved and new or kept }, { name, get(destination) })
    local now = state(source)
    T.eq({ name, not source_saved and old or now[2] }, { name, now[2] })
    T.eq({ name, not destination_saved and new or state(destination)[2] }, { name, state(destination)[2] })
    T.eq({ name, not source_saved or false }, { name, now[3] or false })
    T.eq({ name, 2, destination, destination_saved, source, source_saved },
      { name, #events - before, events[before + 1].path, events[before + 1].written, events[before + 2].path, events[before + 2].written })
    T.eq({ name, source_saved and destination_saved }, { name, result.message == nil })
    T.eq({ name, not source_saved }, { name, vim.fn.buflisted(source) == 1 and from == "unopened" or from ~= "unopened" and not source_saved })
  end
end)

test("an agent or the agenda moves nothing into a file with unsaved changes", function(events)
  for _, actor in ipairs({ AGENT, USER }) do
    for _, from in ipairs({ "unopened", "open", "modified" }) do
      local source, destination = new_file(SOURCE), new_file("* Z\n")
      hidden(destination, "typed")
      if from ~= "unopened" then hidden(source, from == "modified" and "typed" or nil) end
      local before, count_before = { state(source), state(destination), loaded() }, #events
      local result = refile(actor, source, destination)
      T.eq({ "unsaved", true }, { result.reason, result.message:find(destination .. " has unsaved changes. Save it first", 1, true) ~= nil })
      T.eq(before, { state(source), state(destination), loaded() })
      T.eq(count_before, #events)
    end
  end
  local source, destination = new_file(SOURCE), new_file("* Z\n")
  hidden(destination)
  put(destination, "* Y\n")
  T.eq("disk_changed", refile(AGENT, source, destination).reason)
  T.eq({ SOURCE, "* Y\n" }, { get(source), get(destination) })
end)

test("a failed write changes neither file", function()
  local source, destination = new_file(SOURCE), new_file("* Z\n")
  vim.uv.fs_chmod(destination, 292)
  T.eq("not_writable", refile(AGENT, source, destination).reason)
  T.eq({ SOURCE, "* Z\n" }, { get(source), get(destination) })
  vim.uv.fs_chmod(destination, 420)
  vim.uv.fs_chmod(source, 292)
  T.eq("not_writable", refile(AGENT, source, destination).reason)
  T.eq({ SOURCE, "* Z\n" }, { get(source), get(destination) })
  local absent = folder .. "/org/deep/er/x.org"
  T.eq("not_writable", refile(AGENT, source, absent, { create = true }).reason)
  T.eq({ SOURCE, nil, nil }, { get(source), get(absent), (vim.uv.fs_stat(folder .. "/org/deep")) })
  local buf = hidden(destination)
  T.eq("not_writable", refile(AGENT, source, destination).reason)
  T.eq({ SOURCE, "* Z\n", "* Z", false }, { get(source), get(destination), lines(buf), vim.bo[buf].modified })
  vim.uv.fs_chmod(source, 420)
end)

test("an agent moves headings between files it may write only", function()
  local source, outside = new_file(SOURCE), folder .. "/else/x.org"
  T.eq("denied", refile(AGENT, source, outside, { create = true }).reason)
  T.eq("missing", refile(AGENT, source, new_file()).reason)
  T.eq("missing", refile(AGENT, new_file(), new_file("* Z\n")).reason)
  T.eq("denied", refile(AGENT, source, folder .. "/org/guarded.org", { create = true }).reason)
  local asked = {}
  local function permit(path, _, done)
    asked[#asked + 1] = path
    done(true)
  end
  local result = refile(AGENT, source, folder .. "/org/guarded.org", { create = true, permit = permit })
  T.eq({ true, { folder .. "/org/guarded.org" }, TREE }, { result.saved, asked, get(folder .. "/org/guarded.org") })
  T.eq("invalid", refile(AGENT, source, outside, { operations = {} }).reason)
end)

test("an agent's move waits for both files, in order", function()
  local source, destination = new_file(SOURCE), new_file("* Z\n")
  vim.cmd("silent edit! " .. destination)
  vim.cmd("startinsert")
  local real, mode = api.nvim_get_mode, "i"
  api.nvim_get_mode = function() return { mode = mode, blocking = false } end
  local revisions = subtree(source, "A")
  local move = apply(AGENT, source, { transfer = { op = "refile", at = { path = { "A" } }, file = destination, revisions = revisions } })
  local after = apply(AGENT, source, { text = text("B", "C") })
  T.eq({ nil, nil }, { (move(150)), (after()) })
  mode = "n"
  local first, second = (move(1000)), (after(1000))
  api.nvim_get_mode = real
  T.eq({ true, true, "* C\n", "* Z\n" .. TREE }, { first.saved, second.saved, get(source), get(destination) })
end)

test("a heading is archived beside its file or below a heading", function(events)
  local source = new_file("* A\n* B :ARCHIVE:\n")
  local now = { year = 2026, month = 1, day = 5, hour = 10, minute = 0 }
  local function archive(more)
    local transfer = { op = "archive", at = { path = { "A" } }, revisions = subtree(source, "A") }
    return run(AGENT, source, vim.tbl_extend("force", { transfer = transfer, now = now }, more or {}))
  end
  local result = archive()
  T.eq({ true, true, source .. "_archive", 2 }, { result.saved, result.destination_saved, result.destination, #events })
  T.eq("* A\n:PROPERTIES:\n:ARCHIVE_TIME: 2026-01-05 Mon 10:00\n:ARCHIVE_FILE: " .. vim.fn.fnamemodify(source, ":~")
    .. "\n:ARCHIVE_CATEGORY: " .. vim.fn.fnamemodify(source, ":t:r") .. "\n:END:\n", get(source .. "_archive"))
  put(source, "#+ARCHIVE: ::* Old\n* A\n* B\n")
  result = archive()
  T.eq({ true, nil, 3 }, { result.saved, result.destination, #events })
  T.eq("#+ARCHIVE: ::* Old\n* B\n* Old\n** A\n", (get(source):gsub(":PROPERTIES:.-:END:\n", "")))
  put(source, "* A\n* B\n")
  T.eq(true, vim.uv.fs_symlink(source, source .. ".link.org") and refile(AGENT, source, source .. ".link.org").saved)
end)

test("the archive file is found again when the edit runs", function()
  local source = new_file("#+ARCHIVE: guarded.org::\n* A\n")
  local function permit(_, _, done)
    put(source, "#+ARCHIVE: other.org::\n* A\n")
    done(true)
  end
  local transfer = { op = "archive", at = { path = { "A" } }, revisions = subtree(source, "A") }
  T.eq({ "denied", nil }, { run(AGENT, source, { transfer = transfer, permit = permit }).reason, get(folder .. "/org/other.org") })
end)

test("a move that is not saved can be undone in both files", function()
  local source, destination = new_file(SOURCE), new_file("* Z\n")
  local into = hidden(destination)
  vim.cmd("silent edit! " .. source)
  local result = refile(USER, source, destination, { origin = "buffer" })
  T.eq({ true, nil, "* B", "* Z\n* A\n** a" }, { result.ok, result.no_undo, lines(0), lines(into) })
  vim.cmd("silent undo")
  api.nvim_buf_call(into, function() vim.cmd("silent undo") end)
  T.eq({ "* A\n** a\n* B", "* Z", false, false }, { lines(0), lines(into), vim.bo.modified, vim.bo[into].modified })
end)

test("the user's key asks for a protected destination, and a same-file archive that moves away is refused", function()
  local source, guarded = new_file(SOURCE), folder .. "/org/guarded-two.org"
  vim.cmd("silent edit! " .. source)
  T.eq("denied", refile(USER, source, guarded, { origin = "buffer", create = true }).reason)
  local inside = new_file("#+ARCHIVE: ::* Old\n* A\n* B\n")
  vim.cmd("silent edit! " .. inside)
  local real, mode = api.nvim_get_mode, "i"
  api.nvim_get_mode = function() return { mode = mode, blocking = false } end
  local move = apply(AGENT, inside, { transfer = { op = "archive", at = { path = { "A" } }, revisions = subtree(inside, "A") } })
  api.nvim_buf_set_lines(0, 0, 1, false, { "#+ARCHIVE: other.org::* Old" })
  mode = "n"
  local result = move(1000)
  api.nvim_get_mode = real
  T.eq({ "denied", "#+ARCHIVE: other.org::* Old\n* A\n* B" }, { result.reason, lines(0) })
end)

test("a destination that leads elsewhere after a wait is refused, and earlier requests on it run first", function()
  local source, one, two, link = new_file(SOURCE), new_file("* Z\n"), new_file("* Y\n"), folder .. "/org/link.org"
  vim.uv.fs_symlink(one, link)
  vim.cmd("silent edit! " .. one)
  local real, mode = api.nvim_get_mode, "i"
  api.nvim_get_mode = function() return { mode = mode, blocking = false } end
  local transfer = { op = "refile", at = { path = { "A" } }, file = link, revisions = subtree(source, "A") }
  local first = apply(AGENT, one, { text = text("Z", "ZZ") })
  local move = apply(AGENT, source, { transfer = transfer })
  vim.uv.fs_unlink(link)
  vim.uv.fs_symlink(two, link)
  mode = "n"
  local before = apply(AGENT, source, { text = text("B", "C") })
  local results = { first(1000).ok, move(1000).reason, before(1000).ok }
  api.nvim_get_mode = real
  T.eq({ { true, "denied", true }, "* ZZ\n", "* Y\n", "* A\n** a\n* C\n" }, { results, get(one), get(two), get(source) })
end)

test("requests on the destination keep their order", function()
  local source, destination = new_file(SOURCE), new_file("* Z\n")
  vim.cmd("silent edit! " .. destination)
  local real, mode = api.nvim_get_mode, "i"
  api.nvim_get_mode = function() return { mode = mode, blocking = false } end
  local seen = {}
  local function note(name) return function(result) seen[#seen + 1] = name .. " " .. tostring(result.ok) end end
  local transfer = { op = "refile", at = { path = { "A" } }, file = destination, revisions = subtree(source, "A") }
  edit.apply({ actor = AGENT, file = destination, text = text("Z", "Y") }, note("edit"))
  edit.apply({ actor = AGENT, file = source, transfer = transfer }, note("move"))
  mode = "n"
  edit.apply({ actor = AGENT, file = source, text = text("B", "C") }, note("last"))
  vim.wait(1000, function() return #seen == 3 end, 10)
  api.nvim_get_mode = real
  T.eq({ "edit true", "move true", "last true" }, seen)
end)

local function change_b(path, more)
  return run(AGENT, path, vim.tbl_extend("force", { text = text("* B", "* C"), save_modified = true }, more or {}))
end
local function note(bytes)
  count = count + 1
  local path = ("%s/notebooks/%d.org"):format(folder, count)
  if bytes then put(path, bytes) end
  return path
end

local function save_hidden(path)
  api.nvim_buf_call(vim.fn.bufnr(path), function() vim.cmd("silent write") end)
end
local function key_move(source, destination)
  if vim.fn.bufloaded(source) == 0 then hidden(source) end
  if vim.fn.bufloaded(destination) == 0 then hidden(destination) end
  vim.cmd("silent buffer " .. vim.fn.bufnr(source))
  local result = refile(USER, source, destination, { origin = "buffer" })
  vim.cmd("silent enew")
  T.eq({ true, false, false }, { result.ok, result.saved, result.destination_saved })
end
local function heard(body)
  local notes, notify = {}, vim.notify
  vim.notify = function(message) notes[#notes + 1] = message end
  local ok, err = pcall(body)
  vim.wait(20)
  vim.notify = notify
  if not ok then error(err, 0) end
  return notes
end

test("after the user's move the plugin does not save the source until the user does", function()
  for _, first in ipairs({ "nothing", "destination", "reload_destination", "close_destination" }) do
    local source, destination = note(SOURCE), note("* Z\n")
    key_move(source, destination)
    if first == "destination" then save_hidden(destination) end
    if first == "close_destination" then drop(destination) end
    if first == "reload_destination" then api.nvim_buf_call(vim.fn.bufnr(destination), function() vim.cmd("silent edit!") end) end
    local result = change_b(source)
    T.eq({ first, true, false, SOURCE }, { first, result.ok, result.saved, get(source) })
    T.eq({ first, true }, { first, result.message:find("text was moved out of it", 1, true) ~= nil })
    heard(function() save_hidden(source) end)
    api.nvim_buf_set_lines(vim.fn.bufnr(source), -1, -1, false, { "typed" })
    T.eq({ first, true, "* D\ntyped\n" }, { first, change_b(source, { text = text("* C", "* D") }).saved, get(source) })
  end
end)

test("text that came back and was taken out by an undo stays on disk", function()
  local source, destination = note(SOURCE), note("* Z\n")
  key_move(source, destination)
  key_move(destination, source)
  heard(function() save_hidden(destination) end)
  api.nvim_buf_call(vim.fn.bufnr(source), function() vim.cmd("silent undo") end)
  T.eq({ false, SOURCE }, { change_b(source).saved, get(source) })
end)

test("a source that a move left unsaved is written by the user only, also if the destination was saved", function()
  for _, who in ipairs({ "key", "agent" }) do
    local source, destination = note(SOURCE), note("* Z\n")
    local buf = hidden(source, who == "agent" and "typed" or nil)
    if who == "key" then vim.cmd("silent buffer " .. buf) end
    local result = refile(who == "key" and USER or AGENT, source, destination, { origin = who == "key" and "buffer" or nil })
    T.eq({ who, false, true }, { who, result.saved, result.destination_saved })
    put(destination, "* Z\n")
    T.eq({ who, false, SOURCE }, { who, change_b(source).saved, get(source) })
    T.eq({ who, {} }, { who, heard(function() save_hidden(source) end) })
  end
end)

test("the message names every destination that is not saved when all writes are done", function()
  local source, first, second = note("* A\nx\n* E\n* B\n"), note("* Z\n"), note("* Y\n")
  hidden(second)
  key_move(source, first)
  vim.cmd("silent buffer " .. vim.fn.bufnr(source))
  local transfer = { op = "refile", at = { path = { "E" } }, file = second, revisions = subtree(source, "E") }
  T.eq(true, run(USER, source, { transfer = transfer, origin = "buffer" }).ok)
  T.eq({ ("Text was moved to %s and 1 more. Check that it is saved there"):format(vim.fs.basename(first)) },
    heard(function() save_hidden(source) end))
  local before, after = note(SOURCE), note("* Z\n")
  key_move(before, after)
  T.eq({}, heard(function() vim.cmd("silent wall") end))
end)

test("a destination that becomes another name of the source during the wait is refused", function()
  local source, destination = note(SOURCE), note("* Z\n")
  vim.cmd("silent edit! " .. source)
  local real, mode = api.nvim_get_mode, "i"
  api.nvim_get_mode = function() return { mode = mode, blocking = false } end
  local transfer = { op = "refile", at = { path = { "A" } }, file = destination, revisions = subtree(source, "A") }
  local waiting = apply(AGENT, source, { transfer = transfer })
  vim.uv.fs_unlink(destination)
  vim.uv.fs_link(source, destination)
  mode = "n"
  local result = waiting(1000)
  api.nvim_get_mode = real
  T.eq({ "denied", SOURCE, "* A\n** a\n* B" }, { result.reason, get(source), lines(0) })
end)

test("a source that was reloaded or undone is saved again", function()
  for _, command in ipairs({ "edit!", "undo" }) do
    local source, destination = note(SOURCE), note("* Z\n")
    key_move(source, destination)
    api.nvim_buf_call(vim.fn.bufnr(source), function() vim.cmd("silent " .. command) end)
    T.eq({ command, true, TREE .. "* C\n" }, { command, change_b(source).saved, get(source) })
    api.nvim_buf_call(vim.fn.bufnr(source), function() vim.cmd("silent! undo | silent! undo") end)
  end
  local source, destination = note(SOURCE), note("* Z\n")
  key_move(source, destination)
  drop(source)
  T.eq({ true, TREE .. "* C\n" }, { change_b(source).saved, get(source) })
end)

test("the user hears that the destination of moved text is not saved", function()
  local source, destination = note(SOURCE), note("* Z\n")
  key_move(source, destination)
  local notes = heard(function()
    save_hidden(source)
    save_hidden(source)
  end)
  T.eq({ ("Text was moved to %s. Check that it is saved there"):format(vim.fs.basename(destination)) }, notes)
  source, destination = note(SOURCE), note("* Z\n")
  key_move(source, destination)
  vim.cmd("silent buffer " .. vim.fn.bufnr(source))
  T.eq(1, #heard(function() vim.cmd("silent write | bwipeout") end))
  source, destination = note(SOURCE), note("* Z\n")
  key_move(source, destination)
  drop(destination)
  T.eq(1, #heard(function() save_hidden(source) end))
  source, destination = note(SOURCE), note("* Z\n")
  key_move(source, destination)
  T.eq({}, heard(function()
    save_hidden(destination)
    drop(destination)
    save_hidden(source)
  end))
  source, destination = note(SOURCE), note("* Z\n")
  key_move(source, destination)
  api.nvim_buf_call(vim.fn.bufnr(destination), function() vim.cmd("silent edit!") end)
  T.eq(1, #heard(function() save_hidden(source) end))
end)

test("a move that was undone in both files gives no message", function()
  local source, destination = note(SOURCE), note("* Z\n")
  key_move(source, destination)
  T.eq({}, heard(function()
    for _, path in ipairs({ source, destination }) do
      api.nvim_buf_call(vim.fn.bufnr(path), function() vim.cmd("silent undo") end)
    end
    save_hidden(source)
  end))
end)

test("a destination that was not saved keeps the source as it is, and a read-only source leaves the destination's file alone", function()
  local source, destination, real = note(SOURCE), note("* Z\n"), save.change
  hidden(destination)
  save.change = function(buf, new, options) return real(buf, new, vim.tbl_extend("force", options, { save = false })) end
  local result = refile(AGENT, source, destination)
  save.change = real
  T.eq({ "unsaved", SOURCE, { "* Z\n", "* Z\n", false } }, { result.reason, get(source), state(destination) })
  local time = vim.uv.fs_stat(destination).mtime
  vim.uv.fs_chmod(source, 292)
  T.eq("not_writable", refile(AGENT, source, destination).reason)
  T.eq(time, vim.uv.fs_stat(destination).mtime)
  vim.uv.fs_chmod(source, 420)
end)

test("a source that cannot be written after all puts the destination back", function()
  local real = disk.write
  for _, typed in ipairs({ false, true }) do
    local source, destination = note(SOURCE), note("* Z\n")
    local buf = hidden(destination, typed and "typed" or nil)
    local before = state(destination)
    disk.write = function(path, ...)
      if path == source then return nil, { reason = "not_writable", message = "the disk is full" } end
      return real(path, ...)
    end
    local result = refile(AGENT, source, destination, { save_modified = true })
    local absent = note()
    local other = refile(AGENT, source, absent, { create = true })
    disk.write = real
    T.eq({ "not_writable", "not_writable" }, { result.reason, other.reason })
    T.eq({ before, SOURCE, nil }, { state(destination), get(source), get(absent) })
    T.eq(typed, vim.bo[buf].modified)
  end
end)

test("a change by another program during a failed move is kept, and an error says where the text is", function(events)
  local source, destination, real = note(SOURCE), note("* Z\n"), disk.write
  hidden(destination)
  local failure
  disk.write = function(path, ...)
    if path ~= source then return real(path, ...) end
    return failure()
  end
  failure = function()
    put(destination, "* Other program\n")
    return nil, { reason = "not_writable", message = "the disk is full" }
  end
  local result = refile(AGENT, source, destination)
  T.eq({ "not_writable", "* Other program\n", true }, { result.reason, get(destination), result.message:find("could not be taken back", 1, true) ~= nil })
  destination = note("* Z\n")
  failure = function() error("broken") end
  local before = #events
  result = refile(AGENT, source, destination)
  disk.write = real
  T.eq({ "error", SOURCE, "* Z\n" .. TREE, 1 }, { result.reason, get(source), get(destination), #events - before })
  T.eq(true, result.message:find(destination .. " holds the subtree", 1, true) ~= nil)
end)

test("a refused move leaves the destination as it was", function()
  local source, typed, absent = note(SOURCE), note("* Z\n"), note()
  local first, second = hidden(typed, "typed"), hidden(absent)
  vim.uv.fs_chmod(source, 292)
  T.eq("not_writable", refile(AGENT, source, typed, { save_modified = true }).reason)
  T.eq({ "* Z\n", "* Z\ntyped", true }, { get(typed), lines(first), vim.bo[first].modified })
  T.eq("not_writable", refile(AGENT, source, absent, { create = true }).reason)
  T.eq({ nil, "", false }, { get(absent), lines(second), vim.bo[second].modified })
  vim.uv.fs_chmod(source, 420)
  T.eq("missing", refile(AGENT, source, absent).reason)
  T.eq({ true, TREE }, { refile(AGENT, source, absent, { create = true }).destination_saved, get(absent) })
  local latin, clean = note("* A\n\228\n* B\n"), note("* Z\n")
  vim.cmd("silent edit! " .. latin)
  api.nvim_buf_set_lines(0, -1, -1, false, { "\226\130\172" })
  local buf = vim.fn.bufadd(clean)
  vim.fn.bufload(buf)
  T.eq("invalid", refile(USER, latin, clean, { origin = "buffer" }).reason)
  T.eq({ "* Z", false }, { lines(buf), vim.bo[buf].modified })
end)

test("the directory of an open archive file is made", function()
  local source = note("#+ARCHIVE: arch/x.org::\n* A\n* B\n")
  hidden(vim.fs.dirname(source) .. "/arch/x.org")
  local transfer = { op = "archive", at = { path = { "A" } }, revisions = subtree(source, "A") }
  local result = run(AGENT, source, { transfer = transfer })
  T.eq({ true, true, true }, { result.ok, result.saved, vim.startswith(get(vim.fs.dirname(source) .. "/arch/x.org") or "", "* A\n") })
end)

test("requests through two names of one file keep their order", function()
  local real, mode = api.nvim_get_mode, "i"
  for _ = 1, 6 do
    local path, seen = new_file("* a\nb\n"), {}
    vim.uv.fs_link(path, path .. ".two.org")
    vim.cmd("silent edit! " .. path)
    mode = "i"
    api.nvim_get_mode = function() return { mode = mode, blocking = false } end
    edit.apply({ actor = AGENT, file = path, text = text("b", "c") }, function(result) seen[#seen + 1] = result.ok end)
    edit.apply({ actor = AGENT, file = path .. ".two.org", text = text("c", "d") }, function(result) seen[#seen + 1] = result.ok end)
    mode = "n"
    vim.wait(1000, function() return #seen == 2 end, 10)
    api.nvim_get_mode = real
    T.eq({ { true, true }, "* a\nd\n" }, { seen, get(path) })
  end
end)

test("an archive request waits while Neovim asks a question, and the message fits a new source", function()
  local source = new_file("* A\n")
  vim.cmd("silent edit! " .. source)
  local real, mode = api.nvim_get_mode, "r?"
  api.nvim_get_mode = function() return { mode = mode, blocking = true } end
  local archive = apply(AGENT, source, { transfer = { op = "archive", at = { path = { "A" } }, revisions = subtree(source, "A") } })
  T.eq(nil, (archive()))
  mode = "n"
  local result = archive(1000)
  api.nvim_get_mode = real
  T.eq(true, result.ok)
  local fresh = new_file()
  vim.cmd("silent edit! " .. fresh)
  api.nvim_buf_set_lines(0, 0, -1, false, { "* A" })
  T.eq("not saved: " .. fresh, refile(USER, fresh, new_file("* Z\n"), { origin = "buffer" }).message)
end)

test("a refused move keeps a link, and a changed link is refused", function()
  local source, target = note(SOURCE), folder .. "/notebooks/target.org"
  vim.uv.fs_symlink(target, folder .. "/notebooks/dangling.org")
  hidden(folder .. "/notebooks/dangling.org")
  local real_write = disk.write
  disk.write = function(path, ...)
    if path == source then return nil, { reason = "not_writable", message = "the disk is full" } end
    return real_write(path, ...)
  end
  T.eq("not_writable", refile(AGENT, source, folder .. "/notebooks/dangling.org", { create = true }).reason)
  disk.write = real_write
  T.eq({ true, nil }, { vim.uv.fs_lstat(folder .. "/notebooks/dangling.org") ~= nil, (vim.uv.fs_stat(target)) })
  local destination = note("* Z\n")
  local link = folder .. "/notebooks/moving.org"
  local plain = note(SOURCE)
  vim.uv.fs_symlink(plain, link)
  vim.cmd("silent edit! " .. plain)
  local real, mode = api.nvim_get_mode, "i"
  api.nvim_get_mode = function() return { mode = mode, blocking = false } end
  local waiting = apply(AGENT, plain, { transfer = { op = "refile", at = { path = { "A" } }, file = link, revisions = subtree(plain, "A") } })
  vim.uv.fs_unlink(link)
  vim.uv.fs_symlink(destination, link)
  mode = "n"
  local result = waiting(1000)
  api.nvim_get_mode = real
  T.eq({ "denied", SOURCE }, { result.reason, get(plain) })
end)
