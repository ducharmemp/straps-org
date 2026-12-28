local T = ...
local address, config, edit = require("straps-org.address"), require("straps-org.config"), require("straps-org.edit")
local parse, paths, save = require("straps-org.parse"), require("straps-org.paths"), require("straps-org.save")
local api = vim.api
local folder = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/edit"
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
    local group = api.nvim_create_augroup("StrapsOrgEditTest", {})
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

test("an edit of a file without a buffer is saved and leaves no buffer", function(events)
  local path, before = new_file("* a\nb\n"), loaded()
  for _, actor in ipairs({ USER, AGENT }) do
    put(path, "* a\nb\n")
    local result = run(actor, path, { text = text("b", "c") })
    T.eq({ true, true, true, path }, { result.ok, result.saved, result.no_undo, result.path })
    T.eq({ "* a\nc\n", before }, { get(path), loaded() })
    T.eq(false, vim.tbl_contains(vim.fn.getbufinfo({ buflisted = 1 }), function(info) return info.name == path end, { predicate = true }))
  end
  T.eq({ path = path, actor = AGENT, old = { "* a", "b" }, new = { "* a", "c" }, written = true, changes = {} }, events[2])
  T.eq(2, #events)
end)

test("a key in a buffer changes the buffer only, and an agent's edit is saved", function(events)
  local path, buf = open("* a\nb\n")
  local result = run(USER, path, { origin = "buffer", text = text("b", "c") })
  T.eq({ false, "* a\nc", "* a\nb\n", true }, { result.saved, lines(buf), get(path), vim.bo[buf].modified })
  T.eq({ false, buf }, { events[1].written, events[1].buf })
  T.eq(nil, result.message)
  vim.cmd("silent undo")
  result = run(AGENT, path, { text = text("b", "d") })
  T.eq({ true, "* a\nd\n" }, { result.saved, get(path) })
  T.eq(nil, result.no_undo)
end)

test("a buffer with unsaved changes is saved in the notebooks only, and only when asked", function()
  local path, buf = open("* a\nb\n")
  api.nvim_buf_set_lines(buf, 0, 1, false, { "* typed" })
  local result = run(AGENT, path, { text = text("b", "c"), save_modified = true })
  T.eq({ false, "* a\nb\n", "* typed\nc" }, { result.saved, get(path), lines(buf) })
  T.eq(true, result.message:find("unsaved changes", 1, true) ~= nil)
  local note = folder .. "/notebooks/n.org"
  put(note, "* a\nb\n")
  vim.cmd("silent edit! " .. note)
  api.nvim_buf_set_lines(0, 0, 1, false, { "* typed" })
  T.eq(false, run(AGENT, note, { text = text("b", "c") }).saved)
  T.eq(true, run(AGENT, note, { text = text("c", "d"), save_modified = true }).saved)
  T.eq("* typed\nd\n", get(note))
end)

test("the message about an edit that is not saved asks the user to act, and tells an agent to ask the user", function()
  for _, actor in ipairs({ USER, AGENT }) do
    local asks = actor == AGENT
    local path, buf = open("* a\nb\n")
    api.nvim_buf_set_lines(buf, 0, 1, false, { "* typed" })
    T.eq(path .. " had unsaved changes, so the edit is only in its buffer. " .. (asks and "Ask the user to save" or "Save")
      .. " the buffer: a reload loses the edit", run(actor, path, { text = text("b", "c") }).message)
    path = new_file("* a\nb\n")
    vim.cmd("noautocmd silent edit! " .. path)
    put(path, "* a\nb\n* other\n")
    T.eq(path .. " was not saved: its buffer and the file on disk do not match. A reload loses the edit. Saving replaces the text on disk. "
      .. (asks and "Ask the user to compare" or "Compare") .. " both first", run(actor, path, { text = text("b", "c") }).message)
  end
end)

test("an agent's and an agenda's operation needs revisions, a key in a buffer does not", function()
  local path = open("* TODO a\n")
  local operation = { op = "set", at = { path = { "a" } }, title = "b" }
  T.eq("invalid", run(AGENT, path, { operations = { operation } }).reason)
  T.eq("invalid", run(USER, path, { operations = { operation } }).reason)
  T.eq(true, run(USER, path, { origin = "buffer", operations = { operation } }).ok)
  local outline = parse.outline({ "* TODO b" }, config.for_lines({ "* TODO b" }))
  operation = { op = "set", at = { path = { "b" } }, title = "c", revisions = address.revisions(outline, outline.headings[1]) }
  local result = run(AGENT, path, { operations = { operation } })
  T.eq({ true, { path = { "c" } } }, { result.ok, result.results[1].address })
  T.eq({ "stale", 1 }, { run(AGENT, path, { operations = { { op = "set", at = { path = { "c" } }, title = "d", revisions = operation.revisions } } }).reason,
    run(AGENT, path, { operations = { { op = "set", at = { path = { "c" } }, title = "d", revisions = operation.revisions } } }).operation })
end)

test("permission is asked once, and again if the path leads elsewhere", function()
  local path, asked = folder .. "/org/guarded.org", {}
  put(path, "a\n")
  local function permit(answer) return function(...) asked[#asked + 1] = { ... } answer(...) end end
  T.eq("denied", run(USER, path, { text = text("a", "b") }).reason)
  T.eq("denied", run(AGENT, path, { text = text("a", "b"), permit = permit(function(_, _, done) done(false, "no thanks") end) }).reason)
  T.eq({ path, "guarded" }, { asked[1][1], asked[1][2] })
  T.eq("denied", run(USER, path, { text = text("a", "b"), permit = permit(function() end) }).reason)
  T.eq("a\n", get(path))
  T.eq(true, run(USER, path, { text = text("a", "b"), permit = permit(function(_, _, done) done(true) done(true) end) }).ok)
  T.eq({ "b\n", 3 }, { get(path), #asked })
  local answer
  local result = apply(AGENT, path, { text = text("b", "c"), timeout = 50, permit = function(_, _, done) answer = done end })
  T.eq(nil, (result(200)))
  answer(true)
  T.eq({ true, "c\n" }, { result(1000).ok, get(path) })
  local link = folder .. "/org/guarded-link.org"
  vim.uv.fs_symlink(path, link)
  result = apply(AGENT, link, { text = text("c", "d"), permit = function(_, _, done) answer = done end })
  vim.uv.fs_unlink(link)
  local other = new_file("c\n")
  vim.uv.fs_symlink(other, link)
  answer(true)
  T.eq({ "denied", "c\n", "c\n" }, { result(1000).reason, get(path), get(other) })
end)

test("a permission counts for the reason that was shown", function()
  local path = folder .. "/org/guarded-reason.org"
  put(path, "a\n")
  local result = run(AGENT, path, { text = text("a", "b"), permit = function(_, _, done)
    package.loaded["straps.protected_paths"] = { match = function() return "a worse reason" end }
    done(true)
  end })
  T.eq({ "denied", "a\n" }, { result.reason, get(path) })
end)

test("an answer counts once, and a prompt that fails refuses the edit", function(events)
  local path = folder .. "/org/guarded-twice.org"
  put(path, "a\n")
  local function permit(_, _, done)
    done(true)
    done(true)
    error("prompt")
  end
  local result, calls = apply(AGENT, path, { text = text("a", "ba"), permit = permit })()
  T.eq({ true, 1, "ba\n", 1 }, { result.ok, calls, get(path), #events })
  T.eq(nil, result.event)
  result, calls = apply(USER, path, { text = text("a", "ca"), permit = permit })()
  T.eq({ true, 1, "bca\n", 2 }, { result.ok, calls, get(path), #events })
  put(path, "aa\n")
  T.eq("error", run(AGENT, path, { text = text("aa", "b"), permit = function() error("prompt") end }).reason)
end)

test("a key in the buffer of a protected file asks nothing, and protected properties hold for agents", function()
  local path = folder .. "/org/guarded-buffer.org"
  put(path, "a\n")
  vim.cmd("silent edit! " .. path)
  T.eq(true, run(USER, path, { origin = "buffer", text = text("a", "b") }).ok)
  path = new_file("* a\n:PROPERTIES:\n:TOOLS: read\n:END:\n")
  T.eq("protected", run(AGENT, path, { text = text("read", "bash") }).reason)
  T.eq(true, run(USER, path, { text = text("read", "bash") }).ok)
end)

test("an agent stays inside its files", function()
  local path = folder .. "/elsewhere/x.org"
  put(path, "a\n")
  T.eq("denied", run(AGENT, path, { text = text("a", "b") }).reason)
  paths.attach(7, path)
  T.eq(true, run(AGENT, path, { text = text("a", "b") }).ok)
  vim.uv.fs_unlink(path)
  T.eq("denied", run(AGENT, path, { create = true, text = { baseline = "", hunks = { { first = 1, last = 0, new = "x" } } } }).reason)
  paths.detach(7)
  T.eq("b\n", nil or run(USER, path, { create = true, operations = { { op = "insert", at = { preamble = true }, place = "last", lines = { "* b" } } } }).ok and "b\n")
end)

test("a new file is made with its directories, or not at all", function()
  local path = folder .. "/org/new/deep/x.org"
  local function insert(line) return { create = true, operations = { { op = "insert", at = { preamble = true }, place = "last", lines = { line } } } } end
  T.eq("missing", run(AGENT, path, { operations = insert("* a").operations }).reason)
  T.eq("invalid", run(AGENT, path, insert("a")).reason)
  T.eq(nil, vim.uv.fs_stat(folder .. "/org/new"))
  T.eq({ true, "* a\n" }, { outcome(run(AGENT, path, insert("* a"))), get(path) })
  T.eq("not_writable", run(AGENT, folder .. "/org/half/" .. ("x"):rep(300) .. "/x.org", insert("* a")).reason)
  T.eq(nil, vim.uv.fs_stat(folder .. "/org/half"))
  local file = new_file("x\n")
  T.eq("denied", run(AGENT, file .. "/y.org", insert("* a")).reason)
  local closed = folder .. "/org/closed"
  vim.fn.mkdir(closed, "p", 320)
  T.eq("not_writable", run(AGENT, closed .. "/a/b.org", insert("* a")).reason)
  T.eq("not_writable", run(AGENT, closed .. "/b.org", insert("* a")).reason)
  T.eq(1, loaded())
end)

test("the buffer of another name for the file is used", function()
  local path, buf = open("a\n")
  local link = folder .. "/org/link.org"
  vim.uv.fs_symlink(path, link)
  T.eq(true, run(AGENT, link, { text = text("a", "b") }).ok)
  T.eq({ "b", "b\n" }, { lines(buf), get(path) })
  vim.cmd("enew")
  vim.cmd("silent bunload " .. buf)
  T.eq(true, run(AGENT, path, { text = text("b", "c") }).no_undo)
  T.eq({ true, false, true }, { api.nvim_buf_is_valid(buf), api.nvim_buf_is_loaded(buf), vim.bo[buf].swapfile })
end)

test("a buffer that was opened through a link stays open", function()
  local path = new_file("a\n")
  local link = folder .. "/org/link-open.org"
  vim.uv.fs_symlink(path, link)
  vim.cmd("silent edit! " .. link)
  local buf = api.nvim_get_current_buf()
  vim.cmd("enew")
  T.eq({ true }, { run(AGENT, path, { text = text("a", "b") }).ok })
  T.eq({ true, "b" }, { api.nvim_buf_is_loaded(buf), lines(buf) })
end)

test("an edit of a file without a buffer runs no autocommands", function(_, group)
  local path, seen = new_file("a\n"), {}
  api.nvim_create_autocmd({ "BufReadPost", "BufAdd", "FileType", "SwapExists", "BufUnload", "BufWipeout" }, {
    group = group, callback = function(event) seen[#seen + 1] = event.event end,
  })
  T.eq(true, run(AGENT, path, { text = text("a", "b") }).ok)
  T.eq({ {}, "" }, { seen, vim.o.eventignore })
end)

test("an agent edits open files in UTF-8 with unix or dos line endings only", function()
  for name, case in pairs({
    utf8 = { "a\nb\n", "", "c\nb\n" }, dos = { "a\r\nb\r\n", "", "c\r\nb\r\n" }, mark = { "\239\187\191a\n", "", "\239\187\191c\n" },
    latin1 = { "a\n\233\n", "++enc=latin1" }, mac = { "a\rb\r", "++ff=mac" }, utf16 = { "a\0\n\0", "++enc=utf-16le" },
    ctrl_z = { "a\r\nb\26", "" },
  }) do
    local bytes, options, expected = unpack(case, 1, 3)
    local path, other = new_file(bytes), new_file("* A\n")
    vim.cmd("silent edit! " .. options .. " " .. path)
    local result = run(AGENT, path, { text = text("a", "c") })
    T.eq({ name, expected and true or "not_writable", expected or bytes }, { name, result.ok or result.reason, get(path) })
    if not expected then
      T.eq({ name, true }, { name, result.message:find(":set fileencoding=utf-8 fileformat=unix noendoffile", 1, true) ~= nil })
      local transfer = { op = "refile", at = { path = { "A" } }, file = path, revisions = {} }
      T.eq({ name, result.message }, { name, run(AGENT, other, { transfer = transfer }).message })
      T.eq({ name, true }, { name, run(USER, path, { text = text("a", "c") }).ok })
      vim.cmd("silent write!")
      vim.cmd("silent set fileencoding=utf-8 fileformat=unix noendoffile | silent write!")
      T.eq({ name, true }, { name, run(AGENT, path, { text = text("c", "d") }).ok })
    end
  end
end)

test("the format of a file without a buffer is kept, and another encoding is refused", function()
  local insert = { { op = "insert", at = { preamble = true }, place = "last", lines = { "* a" } } }
  local path = folder .. "/elsewhere/empty.txt"
  put(path, "")
  paths.attach(7, path)
  T.eq({ true, "* a\n" }, { run(AGENT, path, { operations = insert }).ok, get(path) })
  paths.detach(7)
  for bytes, expected in pairs({ ["a\r\nb\r\n"] = "c\r\nb\r\n", ["a\nb"] = "c\nb", ["\239\187\191a\n"] = "\239\187\191c\n" }) do
    path = new_file(bytes)
    T.eq({ true, expected }, { run(AGENT, path, { text = text("a", "c") }).ok, get(path) })
  end
  path = new_file("a\r\nb\n")
  T.eq({ "invalid", "a\r\nb\n" }, { run(AGENT, path, { text = text("b", "c") }).reason, get(path) })
  T.eq({ true, "a\r\nc\n" }, { run(USER, path, { text = text("b", "c") }).ok, get(path) })
  path = new_file("a\n")
  vim.uv.fs_chmod(path, 0)
  T.eq("not_writable", run(AGENT, path, { text = text("a", "c") }).reason)
  path = new_file("a\255\n")
  local result = run(AGENT, path, { text = text("a", "c") })
  T.eq({ "not_writable", "a\255\n", true }, { result.reason, get(path), result.message:find("UTF-8", 1, true) ~= nil })
end)

test("a file that changed on disk is not overwritten", function(events)
  local path, buf = open("a\n")
  vim.o.autoread = false
  put(path, "a\nother\n")
  local result = run(AGENT, path, { text = text("a", "b") })
  vim.o.autoread = true
  T.eq({ "disk_changed", "a\nother\n", "a", 0 }, { result.reason, get(path), lines(buf), #events })
end)

test("nothing is written or announced when nothing changes", function(events)
  local path = new_file("a\n")
  local result = run(AGENT, path, { text = text("a", "a") })
  T.eq({ true, false, false, 0 }, { result.ok, result.changed, result.saved, #events })
  T.eq(nil, result.no_undo)
end)

test("a wrong request is refused once", function()
  local path = new_file("a\n")
  for _, more in ipairs({ {}, { operations = {}, text = {} }, { origin = "buffer", text = text("a", "b") }, { colour = 1, text = text("a", "b") },
    { timeout = "x", text = text("a", "b") }, { timeout = -1, text = text("a", "b") }, { permit = 1, text = text("a", "b") }, { cancelled = true, text = text("a", "b") },
  }) do
    local result, calls = apply(AGENT, path, more)()
    T.eq({ "invalid", 1 }, { result.reason, calls })
  end
  local out
  edit.apply({ actor = USER, file = path, text = text("a", "b") }, function(result) out = result end)
  T.eq("invalid", out.reason)
  edit.apply({ actor = { kind = "agent" }, file = path, text = text("a", "b") }, function(result) out = result end)
  T.eq("invalid", out.reason)
end)

test("a failing caller does not stop the next request", function()
  local path = new_file("a\n")
  local errors = {}
  local notify = vim.notify
  vim.notify = function(message, level) errors[#errors + 1] = { message:find("caller", 1, true) ~= nil, level } end
  local first
  edit.apply({ actor = AGENT, file = path, text = text("a", "b") }, function(result)
    first = result
    error("caller")
  end)
  local second = run(AGENT, path, { text = text("b", "c") })
  vim.wait(200, function() return #errors > 0 end)
  vim.notify = notify
  T.eq({ true, true, { { true, vim.log.levels.ERROR } } }, { first.ok, second.ok, errors })
end)

test("a request made by a listener is applied after the edit that it hears of", function(_, group)
  local path, order = new_file("a\n"), {}
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgChanged", once = true, callback = function()
    edit.apply({ actor = AGENT, file = path, text = text("b", "c") }, function(result) order[#order + 1] = { 2, result.ok } end)
  end })
  edit.apply({ actor = AGENT, file = path, text = text("a", "b") }, function(result) order[#order + 1] = { 1, result.ok } end)
  T.eq({ { { 1, true }, { 2, true } }, "c\n" }, { vim.fn.sort(order), get(path) })
end)

test("a loaded buffer of the user is never unloaded or changed by a refused edit", function()
  local path, buf = open("a\n")
  vim.bo[buf].buftype = "nofile"
  api.nvim_buf_set_lines(buf, 0, -1, false, { "typed" })
  for _, actor in ipairs({ AGENT, USER }) do T.eq("not_writable", run(actor, path, { text = text("typed", "b") }).reason) end
  T.eq({ true, "typed", "a\n" }, { api.nvim_buf_is_loaded(buf), lines(buf), get(path) })
  local outside, inside = folder .. "/elsewhere/outside.org", folder .. "/org/hard.org"
  put(outside, "a\n")
  vim.uv.fs_link(outside, inside)
  vim.cmd("silent edit! " .. outside)
  buf = api.nvim_get_current_buf()
  local result = run(AGENT, inside, { text = text("a", "b") })
  T.eq({ true, nil, "b", "b\n" }, { result.ok, result.no_undo, lines(buf), get(inside) })
  vim.uv.fs_unlink(inside)
end)

test("an edit of a file without a buffer leaves Neovim's state alone", function(_, group)
  local path, seen = new_file("# vim: set ff=dos :\nb\nc\n"), {}
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  api.nvim_buf_set_mark(buf, "A", 2, 0, {})
  vim.cmd("silent! bunload! " .. buf)
  local options = vim.bo[buf].shiftwidth
  api.nvim_create_autocmd({ "OptionSet", "BufAdd", "BufEnter", "BufLeave", "BufReadPost", "BufWritePost" }, {
    group = group, callback = function(event) seen[#seen + 1] = event.event end,
  })
  local buffers = #api.nvim_list_bufs()
  T.eq(true, run(AGENT, path, { text = text("c", "x") }).ok)
  T.eq({ {}, buffers, false, options }, { seen, #api.nvim_list_bufs(), api.nvim_buf_is_loaded(buf), vim.bo[buf].shiftwidth })
  T.eq({ 2, "# vim: set ff=dos :\nb\nx\n" }, { api.nvim_get_mark("A", {})[1], get(path) })
  api.nvim_del_mark("A")
end)

test("a pipe is refused before it is read", function()
  local path = folder .. "/org/pipe.org"
  vim.fn.system({ "mkfifo", path })
  T.eq("not_writable", run(AGENT, path, { text = text("a", "b") }).reason)
  T.eq("not_writable", run(AGENT, folder .. "/org", { text = text("a", "b") }).reason)
end)

test("a damaged save keeps a buffer with the text", function(events)
  local path, buf = open("a\n")
  local change, write = save.change, vim.uv.fs_write
  save.change = function(target, new)
    api.nvim_buf_set_lines(target, 0, -1, false, new)
    return nil, { reason = "not_writable", message = "half", kept = true }
  end
  local result = run(AGENT, path, { text = text("a", "b") })
  save.change = change
  T.eq({ "not_writable", true, buf, false }, { result.reason, result.kept, events[1].buf, events[1].written })
  local other, calls = new_file("old\n"), 0
  vim.uv.fs_write = function(fd, bytes, offset)
    calls = calls + 1
    if calls > 1 then return nil, "EIO" end
    return write(fd, bytes:sub(1, 1), offset)
  end
  result = run(AGENT, other, { text = text("old", "new") })
  vim.uv.fs_write = write
  local kept = tonumber(result.message:match("The buffer (%d+) holds"))
  T.eq({ "not_writable", "old", true, 1 }, { result.reason, lines(kept), vim.bo[kept].buflisted, #events })
end)

test("the file that was permitted is written, whatever backupcopy says", function()
  local copy, skip = vim.o.backupcopy, vim.o.backupskip
  vim.o.backupcopy, vim.o.backupskip = "no", ""
  local outside, inside = folder .. "/elsewhere/h.org", folder .. "/org/h.org"
  put(outside, "a\n")
  vim.uv.fs_link(outside, inside)
  vim.cmd("silent edit! " .. outside)
  local hard = run(AGENT, inside, { text = text("a", "b") })
  local real, link = new_file("a\n"), folder .. "/org/l.org"
  vim.uv.fs_symlink(real, link)
  vim.cmd("silent edit! " .. link)
  local soft = run(AGENT, real, { text = text("a", "b") })
  local own = api.nvim_get_option_value("backupcopy", { buf = 0, scope = "local" })
  vim.o.backupcopy, vim.o.backupskip = copy, skip
  T.eq({ true, "b\n", "b\n" }, { hard.saved, get(inside), get(outside) })
  T.eq({ true, "b\n", "link", "" }, { soft.saved, get(real), vim.uv.fs_lstat(link).type, own })
end)

test("with two buffers for one file, a key changes the buffer that it was typed in", function()
  local real, link = new_file("a\n"), folder .. "/org/twolink.org"
  vim.uv.fs_symlink(real, link)
  vim.cmd("silent edit! " .. link)
  local first = api.nvim_get_current_buf()
  put(real .. ".new", "a\n")
  vim.uv.fs_rename(real .. ".new", real)
  vim.cmd("silent edit! " .. real)
  local second = api.nvim_get_current_buf()
  T.eq(true, first ~= second)
  T.eq(true, run(USER, real, { origin = "buffer", text = text("a", "b") }).ok)
  T.eq({ "a", "b" }, { lines(first), lines(second) })
  vim.cmd("silent undo")
  vim.cmd("buffer " .. first)
  T.eq(true, run(USER, link, { origin = "buffer", text = text("a", "k") }).ok)
  T.eq({ "k", "a" }, { lines(first), lines(second) })
  vim.cmd("silent undo")
  vim.cmd("enew")
  T.eq(true, run(AGENT, real, { text = text("a", "c") }).ok)
  T.eq({ "a", "c" }, { lines(first), lines(second) })
end)

test("a relative path means the directory at the time of the request", function()
  local path, directory, answer = folder .. "/org/guarded-rel.org", vim.fn.getcwd(), nil
  put(path, "a\n")
  vim.cmd.cd(folder .. "/org")
  local result = apply(AGENT, "guarded-rel.org", { text = text("a", "b"), permit = function(_, _, done) answer = done end })
  vim.cmd.cd(directory)
  answer(true)
  T.eq({ true, "b\n" }, { result(1000).ok, get(path) })
end)

test("a timeout of zero makes an edit that nothing holds up, and cancelled must not wait", function()
  local path = new_file("a\n")
  T.eq(true, run(AGENT, path, { timeout = 0, text = text("a", "b") }).ok)
  T.eq("error", run(AGENT, path, { text = text("b", "c"), cancelled = function() coroutine.yield() end }).reason)
  local object = setmetatable({}, { __call = function() return true end })
  T.eq("cancelled", run(AGENT, path, { text = text("b", "c"), cancelled = object }).reason)
  T.eq(true, run(AGENT, path, { text = text("b", "c") }).ok)
end)

test("creating follows the place of the file, also when a buffer has its name", function()
  local insert = { { op = "insert", at = { preamble = true }, place = "last", lines = { "* a" } } }
  local note = folder .. "/notebooks/attached.org"
  paths.attach(7, note)
  T.eq(true, run(AGENT, note, { create = true, operations = insert }).ok)
  local absent = folder .. "/elsewhere/absent.org"
  paths.attach(7, absent)
  vim.cmd("silent edit! " .. absent)
  T.eq("denied", run(AGENT, absent, { create = true, operations = insert }).reason)
  T.eq("missing", run(AGENT, absent, { operations = insert }).reason)
  paths.detach(7)
  T.eq(nil, vim.uv.fs_stat(absent))
  T.eq(true, run(USER, absent, { origin = "buffer", operations = insert }).ok)
  local deep = folder .. "/org/made/later/x.org"
  vim.cmd("silent edit! " .. deep)
  T.eq({ true, "* a\n" }, { run(AGENT, deep, { create = true, operations = insert }).saved, get(deep) })
end)

test("a request is taken as it was when it was made, and an answer can come from any callback", function()
  local path, answer = folder .. "/org/guarded-copy.org", nil
  put(path, "a\n")
  local request = { text = text("a", "b"), permit = function(_, _, done) answer = done end }
  local result = apply(AGENT, path, request)
  request.text.hunks[1].new = "evil"
  local async
  async = vim.uv.new_async(function()
    answer(true)
    async:close()
  end)
  async:send()
  T.eq({ true, "b\n" }, { result(1000).ok, get(path) })
  local fast
  edit.apply({ actor = AGENT, file = path, text = text("b", "c"), permit = request.permit }, function() fast = vim.in_fast_event() end)
  async = vim.uv.new_async(function()
    answer(false)
    async:close()
  end)
  async:send()
  vim.wait(1000, function() return fast ~= nil end, 10)
  T.eq(false, fast)
  T.eq("invalid", run({ kind = "agent", session = {} }, path, { text = text("b", "c") }).reason)
end)

test("an unopened file is not written when Neovim may not write, and a changed one is kept", function()
  local path = new_file("a\n")
  vim.o.write = false
  local result = run(AGENT, path, { text = text("a", "b") })
  vim.o.write = true
  T.eq({ "not_writable", "a\n" }, { result.reason, get(path) })
end)

test("the message tells why a buffer was not saved", function()
  local note = folder .. "/notebooks/unknown.org"
  put(note, "a\n")
  vim.cmd("silent noautocmd edit! " .. note)
  api.nvim_buf_set_lines(0, 1, 1, false, { "typed" })
  local result = run(AGENT, note, { text = text("a", "b"), save_modified = true })
  T.eq({ false, true }, { result.saved, result.message:find("do not match", 1, true) ~= nil })
end)

test("a key needs an open buffer", function()
  T.eq("invalid", run(USER, new_file("a\n"), { origin = "buffer", text = text("a", "b") }).reason)
end)

test("an error in cancelled ends that request only, and a caller can wait for another request", function()
  local path = new_file("a\n")
  T.eq("error", run(AGENT, path, { text = text("a", "b"), cancelled = function() error("c") end }).reason)
  local inner
  edit.apply({ actor = AGENT, file = path, text = text("a", "b") }, function() inner = run(AGENT, path, { text = text("b", "c") }) end)
  T.eq({ true, "c\n" }, { inner.ok, get(path) })
  coroutine.wrap(function() edit.apply({ actor = AGENT, file = path, text = text("c", "d") }, function() coroutine.yield() end) end)()
  T.eq(true, run(AGENT, path, { text = text("d", "e") }).ok)
end)

local function child()
  local channel = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE", "--cmd", "set noswapfile rtp^=" .. vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0]))) },
    { rpc = true })
  local function lua(code, ...) return vim.rpcrequest(channel, "nvim_exec_lua", code, { ... }) end
  lua([[
    local folder = ...
    package.loaded["straps.protected_paths"] = { match = function() end }
    require("straps-org.config").setup({ files = { folder .. "/org" }, notebooks = folder .. "/notebooks" })
    require("straps-org.save").setup()
    results = {}
    function agent(name, file, old, new, more)
      local request = { actor = { kind = "agent", session = 1 }, file = file, timeout = 5000, text = { hunks = { { old = old, new = new } } } }
      require("straps-org.edit").apply(vim.tbl_extend("force", request, more or {}), function(result) results[#results + 1] = { name, result.ok or result.reason } end)
    end
  ]], folder)
  return {
    channel = channel,
    lua = lua,
    keys = function(keys)
      vim.rpcrequest(channel, "nvim_input", keys)
      vim.wait(60)
    end,
    results = function(number, limit)
      local out
      vim.wait(limit or 2000, function()
        out = lua("return results")
        return #out >= number
      end, 20)
      return out
    end,
    stop = function() vim.fn.jobstop(channel) end,
  }
end

test("an agent waits while the user types in the buffer, and requests keep their order", function()
  local path, other = new_file("a\nb\n"), new_file("x\n")
  local nvim = child()
  nvim.lua("vim.cmd.edit(...)", path)
  for _, keys in ipairs({ "i", "R", "v", "V", "<C-v>", "gh", "d", ":", "/", "i<C-o>", "ix<C-n>" }) do
    nvim.lua("vim.cmd('silent edit!') results = {}")
    put(path, "a\nb\n")
    nvim.lua("vim.cmd('silent edit!')")
    nvim.keys(keys)
    nvim.lua("agent(1, ...)", path, "b", "c")
    nvim.lua("agent(2, ...)", path, "c", "d")
    T.eq({ keys, {} }, { keys, nvim.results(1, 250) })
    nvim.keys("<Esc><Esc><Esc>")
    T.eq({ keys, { { 1, true }, { 2, true } } }, { keys, nvim.results(2) })
  end
  nvim.lua("results = {}")
  nvim.keys("i")
  nvim.lua("agent(1, ...)", other, "x", "y")
  T.eq({ { { 1, true } }, "y\n", "i" }, { nvim.results(1), get(other), nvim.lua("return vim.api.nvim_get_mode().mode") })
  nvim.stop()
end)

test("an agent waits while Neovim asks a question, also in another buffer", function()
  local path, other = new_file("a\nb\n"), new_file("x\n")
  local nvim = child()
  nvim.lua("vim.cmd.edit(...)", path)
  vim.rpcrequest(nvim.channel, "nvim_ui_attach", 80, 24, {})
  nvim.keys(":call confirm('really?')<CR>")
  T.eq("r?", vim.rpcrequest(nvim.channel, "nvim_get_mode").mode)
  vim.rpcnotify(nvim.channel, "nvim_exec_lua", "agent(1, ...)", { other, "x", "y" })
  vim.wait(300)
  T.eq("x\n", get(other))
  nvim.keys("<CR>")
  T.eq({ { { 1, true } }, "y\n" }, { nvim.results(1), get(other) })
  nvim.stop()
end)

test("an agent waits while the command-line window is open or an expression mapping runs", function()
  local path, other = new_file("one\ntwo\nthree\nfour\n"), new_file("x\n")
  local nvim = child()
  nvim.lua("vim.cmd.edit(...)", path)
  nvim.keys(":2,3d<C-f>")
  nvim.lua("agent(1, ...)", path, "one\n", "")
  nvim.lua("agent(2, ...)", other, "x", "y")
  T.eq({}, nvim.results(1, 250))
  nvim.keys("<CR>")
  T.eq({ { 1, true }, { 2, true } }, vim.fn.sort(nvim.results(2)))
  T.eq({ "four" }, nvim.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
  nvim.lua("results = {} vim.cmd('silent write') vim.keymap.set('n', 's', function() return vim.fn.getcharstr() end, { expr = true })")
  nvim.keys("s")
  nvim.lua("agent(1, ...)", other, "y", "z")
  nvim.lua("agent(2, ...)", path, "four", "five")
  T.eq({}, nvim.results(1, 250))
  nvim.keys("l")
  T.eq({ { 1, true }, { 2, true } }, vim.fn.sort(nvim.results(2)))
  T.eq({ "z\n", "five\n" }, { get(other), get(path) })
  nvim.lua("results = {}")
  nvim.keys(":half")
  nvim.lua("agent(1, ...)", other, "z", "w")
  T.eq({ { 1, true } }, nvim.results(1))
  nvim.keys("<C-b><C-k>")
  nvim.stop()
end)

test("a file that another Neovim has open is edited without a question", function()
  local path = new_file("a\nb\n")
  local first, second = child(), child()
  local setup = "vim.o.swapfile = true vim.o.directory = vim.fs.dirname(...) .. '//'"
  first.lua(setup .. " vim.cmd.edit(...)", path)
  first.keys("ix<Esc>u")
  first.lua("vim.cmd.preserve()")
  second.lua(setup, path)
  vim.rpcrequest(second.channel, "nvim_ui_attach", 80, 24, {})
  vim.rpcnotify(second.channel, "nvim_exec_lua", "agent(1, ...)", { path, "b", "c" })
  vim.wait(300)
  T.eq("n", vim.rpcrequest(second.channel, "nvim_get_mode").mode)
  T.eq({ { { 1, true } }, "a\nc\n" }, { second.results(1), get(path) })
  first.stop()
  second.stop()
end)

test("a waiting request ends when its time is over or it is cancelled, and the user goes ahead", function()
  local path = new_file("a\nb\n")
  local nvim = child()
  nvim.lua("vim.cmd.edit(...)", path)
  nvim.keys("i")
  nvim.lua("agent('late', ..., 'b', 'c', { timeout = 200 })", path)
  nvim.lua("agent('stopped', ..., 'b', 'c', { cancelled = function() return stopped end })", path)
  nvim.lua("agent('last', ..., 'user', 'agent')", path)
  T.eq({ { "late", "timeout" } }, nvim.results(1))
  nvim.lua("stopped = true")
  T.eq({ { "late", "timeout" }, { "stopped", "cancelled" } }, nvim.results(2))
  nvim.lua([[require("straps-org.edit").apply({ actor = { kind = "user" }, origin = "buffer", file = ..., text = { hunks = { { old = "b", new = "user" } } } },
    function(result) results[#results + 1] = { "user", result.ok } end)]], path)
  nvim.keys("<Esc>")
  T.eq({ { "late", "timeout" }, { "stopped", "cancelled" }, { "user", true }, { "last", true } }, nvim.results(4))
  T.eq("a\nagent", table.concat(nvim.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "\n"))
  T.eq("a\nb\n", get(path))
  nvim.stop()
end)

test("typing before and after an agent's edit are separate undo steps", function()
  local path = new_file("a\nb\n")
  local nvim = child()
  nvim.lua("vim.cmd.edit(...)", path)
  nvim.keys("Atyped<Esc>")
  nvim.lua("agent(1, ...)", path, "b", "c")
  nvim.results(1)
  nvim.keys("Amore<Esc>")
  local seen = {}
  for _ = 1, 4 do
    seen[#seen + 1] = table.concat(nvim.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "/")
    nvim.keys("u")
  end
  T.eq({ "atypedmore/c", "atyped/c", "atyped/b", "a/b" }, seen)
  nvim.stop()
end)

local GIVEN = "* TODO A\n:PROPERTIES:\n:ID: a1\n:AGENT: Fix 7k2m\n:END:\n* B\n"

test("bookkeeping reads the text when its turn has come", function(events)
  local path = open(GIVEN)
  local seen
  local function operations(outline)
    seen = outline.headings[1].state
    return { { op = "usage", at = { id = "a1" }, requests = 1, input = 2, output = 3 } }
  end
  vim.cmd("normal! gg0ihelp\27u")
  local result = run(AGENT, path, { bookkeeping = true, operations = operations })
  T.eq({ true, "TODO", "TODO" }, { result.ok, seen, result.results[1].state })
  T.eq({ true, nil }, { events[#events].bookkeeping, run(AGENT, path, { text = text("* B", "* C") }) and events[#events].bookkeeping })
  T.eq(true, get(path):find(":AGENT_OUTPUT_TOKENS: 3\n", 1, true) ~= nil)
  local before = get(path)
  result = run(AGENT, path, { bookkeeping = true, operations = function() return nil, "the heading is gone" end })
  T.eq({ "stopped", "the heading is gone", before }, { result.reason, result.message, get(path) })
  T.eq("stopped", run(AGENT, path, { bookkeeping = true, operations = function() end }).reason)
  T.eq("error", run(AGENT, path, { bookkeeping = true, operations = function() error("oops") end }).reason)
  result = run(AGENT, path, { bookkeeping = true, operations = function(outline)
    return { { op = "set", at = { id = "a1" }, state = outline.headings[1].state == "TODO" and "DONE" or "TODO" } }
  end })
  T.eq({ true, "DONE" }, { result.ok, result.results[1].state })
end)

test("text that arrives while the operations are made is not lost", function()
  local path = open(GIVEN)
  local use = { { op = "usage", at = { id = "a1" }, requests = 1, input = 2, output = 3 } }
  local buf = vim.api.nvim_get_current_buf()
  local result = run(AGENT, path, { bookkeeping = true, operations = function()
    vim.schedule(function() vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "typed" }) end)
    vim.wait(30)
    return use
  end })
  T.eq({ "disk_changed", path .. " changed while the edit was prepared, so nothing was written" }, { result.reason, result.message })
  T.eq({ GIVEN, "typed" }, { get(path), vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1] })
  vim.cmd("silent write!")
  T.eq(true, run(AGENT, path, { bookkeeping = true, operations = function() return use end }).ok)
  result = run(AGENT, path, { bookkeeping = true, operations = function()
    vim.cmd("silent bwipeout! " .. buf)
    return use
  end })
  T.eq({ "disk_changed", true }, { result.reason, get(path):find("typed", 1, true) ~= nil })
end)

test("new files and folders of the notebooks are private", function()
  local function mode(path) return ("%o"):format(vim.uv.fs_stat(path).mode % 512) end
  local books, org = folder .. "/notebooks", folder .. "/org"
  vim.fn.delete(books, "rf")
  local mask = vim.fn.system("umask")
  local insert = { create = true, operations = { { op = "insert", at = { preamble = true }, place = "last", lines = { "* N" }, revisions = {} } } }
  T.eq({ true }, { run(AGENT, books .. "/a/b/new.org", insert).ok })
  T.eq({ "700", "700", "700", "600" }, { mode(books), mode(books .. "/a"), mode(books .. "/a/b"), mode(books .. "/a/b/new.org") })
  vim.cmd("silent edit " .. books .. "/buffer.org")
  T.eq({ true, "600" }, { run(AGENT, books .. "/buffer.org", insert).saved, mode(books .. "/buffer.org") })
  vim.cmd("silent edit " .. org .. "/deep/buffer.org")
  T.eq({ true, true }, { run(AGENT, org .. "/deep/new.org", insert).ok, run(AGENT, org .. "/deep/buffer.org", insert).saved })
  if vim.trim(mask):sub(-2) == "22" then
    T.eq({ "755", "644", "644" }, { mode(org .. "/deep"), mode(org .. "/deep/new.org"), mode(org .. "/deep/buffer.org") })
  end
  T.eq(mask, vim.fn.system("umask"))
  local from = new_file("* A\n* B\n")
  local outline = parse.outline({ "* A", "* B" }, config.for_lines({ "* A", "* B" }))
  local result = run(AGENT, from, { create = true, transfer = { op = "refile", at = { path = { "A" } }, file = books .. "/c/moved.org",
    revisions = address.revisions(outline, outline.headings[1]) } })
  T.eq({ true, "600", "700" }, { result.ok or result.message, mode(books .. "/c/moved.org"), mode(books .. "/c") })
  vim.uv.fs_chmod(books .. "/a/b/new.org", 420)
  T.eq({ true, "644" }, { run(AGENT, books .. "/a/b/new.org", { text = text("* N", "* M") }).ok, mode(books .. "/a/b/new.org") })
end)

test("only bookkeeping can pass a function or usage, and it takes operations only", function()
  local path = new_file(GIVEN)
  for _, more in ipairs({
    { operations = function() return { { op = "note", at = { id = "a1" }, text = "x" } } end }, { operations = { { op = "usage", at = { id = "a1" }, requests = 1, input = 1, output = 1 } } },
    { bookkeeping = true, text = text("A", "B") }, { bookkeeping = false, operations = {} }, { bookkeeping = 1, operations = { { op = "note", at = { id = "a1" }, text = "x" } } },
    { bookkeeping = true, transfer = { op = "refile", at = { id = "a1" }, file = path } },
  }) do
    T.eq("invalid", run(AGENT, path, more).reason)
  end
  T.eq(GIVEN, get(path))
end)

test("bookkeeping reaches files that the agent itself cannot edit", function()
  local outside, guarded = folder .. "/elsewhere/a.org", folder .. "/org/guarded.org"
  local wanted = { operations = { { op = "note", at = { id = "a1" }, text = "stopped" } } }
  for _, path in ipairs({ outside, guarded }) do
    put(path, GIVEN)
    T.eq("denied", run(AGENT, path, { text = text("* B", "* C") }).reason)
    local result = run(AGENT, path, vim.tbl_extend("force", { bookkeeping = true }, wanted))
    T.eq({ true, true }, { result.ok, get(path):find("stopped", 1, true) ~= nil })
    T.eq("denied", run(AGENT, path, { text = text("* B", "* C") }).reason)
  end
end)

test("an agent cannot change the heading of a record", function()
  local records = require("straps-org.records")
  local path = new_file(GIVEN)
  local function rename() return run(AGENT, path, { text = text(":ID: a1", ":ID: a2") }) end
  records.open({ session = 4242, id = "a1", clock_start = { year = 2026, month = 1, day = 5, hour = 9, minute = 0 } })
  T.eq("protected", rename().reason)
  put(path, "* TODO A\n:PROPERTIES:\n:ID: a1\n:END:\nCLOCK: [2026-01-05 Mon 09:00]\n* B\n")
  T.eq("protected", rename().reason)
  T.eq("protected", run(AGENT, path, { operations = { { op = "clock_out", at = { id = "a1" } } } }).reason)
  local other = folder .. "/org/other.org"
  put(other, "* X\n")
  T.eq("running_clock", run(AGENT, path, { transfer = { op = "refile", at = { id = "a1" }, file = other,
    revisions = { subtree = (function()
      local lines = vim.split(vim.trim(get(path)), "\n")
      local outline = parse.outline(lines, config.for_lines(lines, path))
      return address.revision(outline, outline.headings[1], "subtree")
    end)() } } }).reason)
  records.close(4242)
  T.eq("running_clock", rename().reason)
  put(path, "* TODO A\n:PROPERTIES:\n:ID: a1\n:END:\nCLOCK: [2026-01-05 Mon 09:00]--[2026-01-05 Mon 09:30] =>  0:30\n* B\n")
  T.eq(true, rename().ok)
end)

test("the done state of an agent leaves the clock of the user running, and the done state of the user stops it", function()
  local line = "CLOCK: [2026-01-05 Mon 09:00]"
  local function finish(actor)
    local path = new_file("* TODO A\n:LOGBOOK:\n" .. line .. "\n:END:\n")
    local lines = vim.split(vim.trim(get(path)), "\n")
    local outline = parse.outline(lines, config.for_lines(lines, path))
    local revisions = address.revisions(outline, outline.headings[1])
    local result = run(actor, path, { operations = { { op = "set", at = { path = { "A" } }, state = "DONE", revisions = revisions } } })
    T.eq({ true }, { result.ok, result.message })
    local each = result.results[1]
    return { get(path):find("* DONE A", 1, true) ~= nil, get(path):find(line .. "\n", 1, true) ~= nil, each.minutes and #each.minutes or 0, each.open_clocks or 0 }
  end
  T.eq({ true, true, 0, 0 }, finish(AGENT))
  T.eq({ true, false, 1, 0 }, finish(USER))
end)

test("check says whether an agent could edit a file and changes nothing", function()
  T.eq({ true, true }, { edit.check(new_file("* a\n"), AGENT), edit.check(new_file("* a\n"), USER) })
  local function refused(path, actor)
    local bytes, count_before = get(path), loaded()
    local ok, problem = edit.check(path, actor or AGENT)
    T.eq({ nil, bytes, count_before }, { ok, get(path), loaded() })
    return problem.reason
  end
  T.eq("missing", refused(new_file()))
  T.eq({ "invalid", "invalid", "invalid" }, { refused(new_file("* a\nx\r\ny\n")), refused(new_file("* a\nctrl \26 z\n")), refused(new_file("\239\187\191\239\187\191* a\n")) })
  T.eq("not_writable", refused(new_file("* a\ncaf\233\n")))
  T.eq(true, (edit.check(new_file("* a\nx\r\ny\n"), USER)))
  local path, buf = open("* a\nb\n")
  T.eq(true, (edit.check(path, AGENT)))
  api.nvim_buf_set_lines(buf, -1, -1, false, { "typed" })
  T.eq({ "unsaved", "unsaved" }, { refused(path), refused(path, USER) })
  T.eq({ "* a\nb\ntyped", true }, { lines(buf), vim.bo[buf].modified })
  vim.cmd("silent write")
  T.eq(true, (edit.check(path, AGENT)))
  vim.bo[buf].fileformat = "mac"
  vim.bo[buf].modified = false
  T.eq("not_writable", refused(path))
  vim.bo[buf].readonly = true
  T.eq("not_writable", refused(path, USER))
end)
