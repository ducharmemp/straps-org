local T = ...
local save = require("straps-org.save")
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))), "straps")
local api = vim.api
local folder = vim.fn.tempname()
vim.fn.mkdir(folder, "p")
local count = 0

local function tell_modified(buf)
  if vim.fn.exists("##BufModifiedSet") == 1 then return api.nvim_exec_autocmds("BufModifiedSet", { buffer = buf }) end
  api.nvim_buf_call(buf, function() api.nvim_exec_autocmds("OptionSet", { pattern = "modified" }) end)
end

local function put(path, bytes)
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
local function open(bytes, command)
  count = count + 1
  local path = vim.fs.joinpath(folder, count .. ".org")
  if bytes then put(path, bytes) end
  vim.cmd("silent " .. (command or "edit!") .. " " .. path)
  return api.nvim_get_current_buf(), path
end
local function lines(buf) return api.nvim_buf_get_lines(buf, 0, -1, false) end
local function change(buf, new, options)
  local result, refused = save.change(buf, new, options)
  return result or refused.reason, refused
end
local function test(name, body)
  T.test(name, function()
    local path = package.path
    package.path = straps .. "/lua/?.lua;" .. path
    vim.opt.runtimepath:prepend(straps)
    local group = api.nvim_create_augroup("StrapsOrgSaveTest", {})
    save.setup()
    local ok, err = xpcall(body, debug.traceback, group)
    api.nvim_del_augroup_by_id(group)
    package.path = path
    vim.opt.runtimepath:remove(straps)
    vim.o.autoread = true
    if not ok then error(err, 0) end
  end)
end
local SAVED = { saved = true, known = true }

test("an edit is saved and one undo takes it back", function()
  local buf, path = open("* a\nb\nc\n")
  T.eq(SAVED, (change(buf, { "* a", "B", "c", "d" })))
  T.eq({ "* a\nB\nc\nd\n", false }, { get(path), vim.bo[buf].modified })
  vim.cmd("silent undo")
  T.eq({ "* a", "b", "c" }, lines(buf))
end)

test("a save that was interrupted is made again", function()
  local buf, path = open("* a\nb\n")
  local command, calls = vim.cmd, 0
  vim.cmd = setmetatable({}, { __index = command, __call = function(_, text)
    if text == "noautocmd silent write!" then
      calls = calls + 1
      if calls == 1 then
        put(path, "* a")
        error("Keyboard interrupt", 0)
      end
    end
    return command(text)
  end })
  local result = change(buf, { "* a", "new" })
  vim.cmd = command
  T.eq({ true, "* a\nnew\n", false, 2 }, { type(result) == "table" and result.saved, get(path), vim.bo[buf].modified, calls })
end)

test("the format of the file is kept", function()
  for _, case in ipairs({
    { "a\r\nb\r\n", "a\r\nc\r\n" }, { "a\nb", "a\nc" }, { "\239\187\191a\nb\n", "\239\187\191a\nc\n" }, { "a\0x\nb\n", "a\0x\nc\n", "a\0x" },
    { "\239\187\191a\r\nb", "\239\187\191a\r\nc" },
  }) do
    local buf, path = open(case[1])
    T.eq(SAVED, (change(buf, { case[3] or "a", "c" })))
    T.eq(case[2], get(path))
  end
end)

test("other encodings are written as Neovim writes them", function()
  for _, encoding in ipairs({ "latin1", "utf-16", "utf-16le", "ucs-2", "ucs-2le", "ucs-4", "ucs-4le", "cp1252", "euc-jp" }) do
    for _, mark in ipairs({ "bomb", "nobomb" }) do
      local buf, path = open("a\nb\n")
      vim.cmd(("silent setlocal %s fileencoding=%s | silent write!"):format(mark, encoding))
      T.eq({ encoding, SAVED }, { encoding, (change(buf, { "a", "c" })) })
      local ours = get(path)
      vim.cmd("silent write!")
      T.eq({ encoding, mark, get(path) }, { encoding, mark, ours })
    end
  end
end)

test("text that the encoding cannot hold is refused", function()
  local buf, path = open("\233\nb\n", "edit! ++enc=latin1")
  local reason, refused = change(buf, { "é", "日" })
  T.eq({ "invalid", { "é", "b" }, false, "\233\nb\n" }, { reason, lines(buf), vim.bo[buf].modified, get(path) })
  T.eq(true, refused.message:find('latin1, which cannot represent "日"', 1, true) ~= nil)
  local _, with_zero = save.change(0, { "x\0y日" })
  T.eq({ "invalid", true }, { with_zero.reason, with_zero.message:find('cannot represent "日"', 1, true) ~= nil })
end)

test("a file that changed on disk is refused before the buffer changes", function()
  local buf, path = open("a\n")
  put(path, "b\n")
  T.eq("disk_changed", (change(buf, { "c" })))
  T.eq({ { "a" }, "b\n", false }, { lines(buf), get(path), vim.bo[buf].modified })
  vim.fn.delete(path)
  T.eq("disk_changed", (change(buf, { "c" })))
  T.eq(nil, get(path))
  put(path, "a\n")
  T.eq(SAVED, (change(buf, { "c" })))
end)

test("a new file is created, unless another program created it first", function()
  local buf, path = open()
  T.eq(SAVED, (change(buf, { "a" })))
  T.eq("a\n", get(path))
  buf, path = open()
  put(path, "x\n")
  T.eq("disk_changed", (change(buf, { "a" })))
  T.eq({ { "" }, "x\n" }, { lines(buf), get(path) })
end)

test("a buffer with unsaved changes is edited and not saved", function()
  local buf, path = open("a\n")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  T.eq({ saved = false, known = true }, (change(buf, { "mine", "b" })))
  T.eq({ { "mine", "b" }, "a\n", true }, { lines(buf), get(path), vim.bo[buf].modified })
  T.eq(SAVED, (change(buf, { "mine", "c" }, { save_modified = true })))
  T.eq("mine\nc\n", get(path))
  T.eq({ saved = false, known = true }, (change(buf, { "d" }, { save = false })))
  T.eq({ "mine\nc\n", true }, { get(path), vim.bo[buf].modified })
end)

test("a buffer without a known disk state is never saved", function()
  local buf, path = open("a\n")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "x" })
  put(path, "other\n")
  vim.bo[buf].modified = false
  T.eq(false, save.record(buf))
  T.eq({ saved = false, known = false }, (change(buf, { "y" }, { save_modified = true })))
  T.eq("other\n", get(path))
end)

test("read-only files and buffers are refused", function()
  local buf, path = open("a\n")
  vim.uv.fs_chmod(path, 256)
  T.eq("not_writable", (change(buf, { "b" })))
  vim.uv.fs_chmod(path, 420)
  vim.bo[buf].readonly = true
  T.eq("not_writable", (change(buf, { "b" })))
  vim.bo[buf].readonly, vim.bo[buf].modifiable = false, false
  T.eq("not_writable", (change(buf, { "b" })))
  vim.bo[buf].modifiable = true
  T.eq({ { "a" }, "a\n" }, { lines(buf), get(path) })
  T.eq("not_writable", (change(api.nvim_create_buf(false, true), { "b" })))
  T.eq("not_writable", (change(99999, { "b" })))
end)

test("a new file in a folder that does not exist is refused and restored", function()
  vim.cmd("silent edit! " .. folder .. "/none/x.org")
  local buf = api.nvim_get_current_buf()
  T.eq("not_writable", (change(buf, { "b" })))
  T.eq({ { "" }, false }, { lines(buf), vim.bo[buf].modified })
end)

test("the user's save and reload set the known state", function()
  local buf, path = open("a\n")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  vim.cmd("silent write")
  T.eq(SAVED, (change(buf, { "b" })))
  put(path, "outside\n")
  vim.cmd("silent edit!")
  T.eq(SAVED, (change(buf, { "outside", "c" })))
  T.eq("outside\nc\n", get(path))
end)

test("a buffer that got another name is not saved over that file", function()
  local buf = open("a\n")
  local other = folder .. "/other.org"
  put(other, "precious\n")
  vim.cmd("silent file " .. other)
  T.eq(false, change(buf, { "b" }).saved)
  T.eq("precious\n", get(other))
end)

test("empty files and empty results", function()
  local buf, path = open("")
  T.eq(SAVED, (change(buf, { "a" })))
  T.eq("a\n", get(path))
  T.eq(true, change(buf, {}).saved)
  T.eq({ { "" }, true }, { lines(buf), get(path) == "" or get(path) == "\n" })
end)

test("marks outside the edited lines stay", function()
  local buf = open("a\nb\nc\nd\n")
  local space = api.nvim_create_namespace("straps-org-save-test")
  local mark = api.nvim_buf_set_extmark(buf, space, 2, 0, {})
  change(buf, { "new", "a", "b", "c", "D" })
  T.eq({ 3, 0 }, api.nvim_buf_get_extmark_by_id(buf, space, mark, {}))
end)

test("a file that changes on disk during the edit is not overwritten", function()
  local buf, path = open("a\n")
  api.nvim_buf_attach(buf, false, { on_lines = function()
    put(path, "outside\n")
    return true
  end })
  T.eq("disk_changed", (change(buf, { "b" })))
  T.eq({ { "a" }, "outside\n", false }, { lines(buf), get(path), vim.bo[buf].modified })
end)

test("a file with the same bytes and a new time is saved without a question", function()
  local buf, path = open("a\n")
  vim.uv.fs_utime(path, os.time() + 100, os.time() + 100)
  T.eq(SAVED, (change(buf, { "b" })))
  T.eq("b\n", get(path))
end)

test("only a buffer that matches its file has a known state", function()
  local buf, path = open("a\n")
  vim.bo[buf].modified = true
  T.eq(false, save.record(buf))
  vim.bo[buf].modified = false
  T.eq(true, save.record(buf))
  vim.fn.delete(path)
  T.eq(false, save.record(buf))
  buf = open("a\n")
  vim.bo[buf].binary = true
  T.eq(false, save.record(buf))
end)

test("a save or reload without autocommands is noticed", function()
  local buf, path = open("a\n")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  vim.cmd("silent noautocmd write")
  T.eq(SAVED, (change(buf, { "b" })))
  put(path, "c\n")
  vim.cmd("silent noautocmd edit!")
  T.eq(SAVED, (change(buf, { "d" })))
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  vim.cmd("silent noautocmd write")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "typed" })
  local reason, refused = change(buf, { "e" })
  T.eq({ "disk_changed", true, { "typed" } }, { reason, refused.message:find("reload the buffer, or save it", 1, true) ~= nil, lines(buf) })
end)

test("the last line break follows the user's setting", function()
  local buf, path = open("a\nb")
  vim.cmd("setlocal fixendofline | silent write | silent write")
  T.eq("a\nb\n", get(path))
  buf, path = open("a\nb")
  vim.cmd("setlocal fixendofline")
  T.eq(SAVED, (change(buf, { "c" })))
  T.eq("c\n", get(path))
end)

test("saving a copy keeps the known state", function()
  local buf, path = open("a\n")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  vim.cmd("silent write " .. path .. ".copy.org")
  T.eq(SAVED, (change(buf, { "b" }, { save_modified = true })))
end)

test("bytes that are not UTF-8 are refused for another encoding", function()
  local buf, path = open("\233\n", "edit! ++enc=latin1")
  T.eq("invalid", (change(buf, { "\255z" })))
  T.eq("invalid", (change(buf, { "x\200" })))
  T.eq({ { "é" }, "\233\n" }, { lines(buf), get(path) })
end)

test("wrong arguments are refused, and 0 is the current buffer", function()
  local buf = open("a\n")
  for _, wrong in ipairs({ "text", { 1 }, { "a\nb" }, { a = "b" }, false }) do T.eq("invalid", (change(buf, wrong))) end
  T.eq("invalid", (change(buf, nil)))
  T.eq("invalid", (change(buf, { "a" }, true)))
  T.eq("not_writable", (change("1", { "a" })))
  T.eq("not_writable", (change(nil, { "a" })))
  T.eq(SAVED, (change(0, { "b" })))
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  vim.cmd("silent write")
  T.eq(SAVED, (change(0, { "c" })))
end)

test("a path that is a folder, and buffers that were open before the setup", function()
  local buf, path = open("a\n")
  vim.fn.delete(path)
  vim.fn.mkdir(path)
  T.eq("not_writable", (change(buf, { "b" })))
  buf = open("a\n", "noautocmd edit!")
  save.setup()
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  T.eq(SAVED, (change(buf, { "b" }, { save_modified = true })))
end)

test("a save through a linked folder is recorded", function()
  local real, link = folder .. "/real", folder .. "/link"
  vim.fn.mkdir(real)
  vim.uv.fs_symlink(real, link)
  put(real .. "/s.org", "a\n")
  vim.cmd("silent edit! " .. link .. "/s.org")
  local buf = api.nvim_get_current_buf()
  for _, text in ipairs({ "b", "c" }) do
    api.nvim_buf_set_lines(buf, 0, -1, false, { text })
    vim.cmd("silent write")
    api.nvim_buf_set_lines(buf, 0, -1, false, { text .. "typed" })
    T.eq({ saved = false, known = true }, (change(buf, { "x" }, { save = false })))
  end
end)

test("saves inside another plugin's autocommand are noticed", function()
  local path = folder .. "/autosave.org"
  put(path, "a\n")
  local channel = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE" }, { rpc = true })
  local function lua(code, ...) return vim.rpcrequest(channel, "nvim_exec_lua", code, { ... }) end
  vim.rpcrequest(channel, "nvim_ui_attach", 80, 20, {})
  local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
  lua("local root, straps, path = ... vim.opt.runtimepath:prepend(straps) vim.opt.runtimepath:prepend(root) require('straps-org.save').setup() vim.cmd('silent edit ' .. path) vim.cmd('autocmd InsertLeave * silent! write')", root, straps, path)
  vim.rpcrequest(channel, "nvim_input", "onew<Esc>")
  vim.wait(300, function() return get(path) == "a\nnew\n" end, 10)
  vim.wait(100)
  vim.rpcrequest(channel, "nvim_input", "dd")
  vim.wait(100)
  local result = lua("local result, refused = require('straps-org.save').change(0, { 'x' }, { save = false }) return result or refused")
  vim.fn.jobstop(channel)
  T.eq({ "a\nnew\n", { saved = false, known = true } }, { get(path), result })
end)

local function child()
  local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
  local channel = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE" }, { rpc = true })
  vim.rpcrequest(channel, "nvim_ui_attach", 80, 20, {})
  local function lua(code, ...) return vim.rpcrequest(channel, "nvim_exec_lua", code, { ... }) end
  lua("local root, straps = ... vim.opt.runtimepath:prepend(straps) vim.opt.runtimepath:prepend(root) save = require('straps-org.save') save.setup()", root, straps)
  return channel, lua, function(keys)
    vim.rpcrequest(channel, "nvim_input", keys)
    vim.wait(100)
  end
end

test("an edit is refused while Neovim asks whether to overwrite the file", function()
  local path = folder .. "/question.org"
  put(path, "* one\nold\n")
  local channel, lua, input = child()
  lua("vim.cmd('silent edit ' .. ...)", path)
  input("Gouser<Esc>")
  vim.uv.fs_utime(path, os.time() + 100, os.time() + 100)
  lua("vim.defer_fn(function() mode = vim.api.nvim_get_mode().mode result = { save.change(1, { 'agent', '* one', 'old', 'user' }) } end, 300)")
  input(":w<CR>")
  vim.wait(500)
  input("y")
  input("<CR>")
  local mode, reason = unpack(lua("return { mode, result[2] and result[2].reason or 'none' }"))
  vim.fn.jobstop(channel)
  T.eq({ "r?", "not_writable", "* one\nold\nuser\n" }, { mode, reason, get(path) })
end)

test("after a refusal the buffer follows the file, so that a second try works", function()
  local buf, path = open("a\n")
  put(path, "formatted\n")
  T.eq("disk_changed", (change(buf, { "b" })))
  T.eq({ "a" }, lines(buf))
  vim.wait(200, function() return lines(buf)[1] == "formatted" end, 5)
  T.eq({ "formatted" }, lines(buf))
  T.eq(SAVED, (change(buf, { "b" })))
end)

test("a write that did not happen keeps the known state", function()
  local buf, path = open("a\n")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  put(path, "outside\n")
  api.nvim_exec_autocmds("BufWritePost", { buffer = buf })
  T.eq("disk_changed", (change(buf, { "b" }, { save_modified = true })))
end)

test("a save of a hidden buffer is noticed when the buffer is entered", function()
  local buf = open("a\n")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  vim.cmd("silent enew")
  api.nvim_buf_call(buf, function() vim.cmd("silent noautocmd write") end)
  vim.cmd("silent buffer " .. buf)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "typed" })
  T.eq({ saved = false, known = true }, (change(buf, { "b" })))
end)

local function during_write(replacement, body)
  local original = vim.cmd
  vim.cmd = function(command)
    if command ~= "noautocmd silent write!" then return original(command) end
    return replacement(function() original(command) end)
  end
  local ok, err = pcall(body)
  vim.cmd = original
  if not ok then error(err, 0) end
end

local WRITE_EVENTS = {
  "BufWritePre", "BufWriteCmd", "BufWritePost", "FileWritePre", "FileWriteCmd", "FileWritePost", "FileChangedShell", "FileChangedShellPost",
}

test("no autocommand runs when an edit is saved, and all run at the user's next save", function(group)
  local buf, path = open("a\n")
  local seen = {}
  for _, event in ipairs(WRITE_EVENTS) do
    api.nvim_create_autocmd(event, { group = group, buffer = buf, callback = function()
      seen[#seen + 1] = event
      if event == "BufWritePre" then api.nvim_buf_set_lines(buf, -1, -1, false, { "formatter" }) end
    end })
  end
  T.eq(SAVED, (change(buf, { "b  " })))
  T.eq({ {}, { "b  " }, "b  \n", false, "" }, { seen, lines(buf), get(path), vim.bo[buf].modified, vim.o.eventignore })
  api.nvim_clear_autocmds({ group = group, event = "BufWriteCmd" })
  vim.cmd("silent write")
  T.eq({ { "BufWritePre", "BufWritePost" }, "b  \nformatter\n" }, { seen, get(path) })
  T.eq(SAVED, (change(buf, { "c" })))
end)

test("an edit made inside an autocommand is saved, and the next edit too", function(group)
  local buf, path = open("a\n")
  local result
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgTest", once = true, callback = function() result = change(buf, { "b" }) end })
  vim.cmd("doautocmd User StrapsOrgTest")
  T.eq({ SAVED, "b\n", SAVED }, { result, get(path), (change(buf, { "c" })) })
end)

test("a hidden buffer is saved without a change of window", function()
  local buf, path = open("a\n")
  vim.cmd("silent enew")
  local window, current = api.nvim_get_current_win(), api.nvim_get_current_buf()
  T.eq(SAVED, (change(buf, { "b" })))
  T.eq({ "b\n", false, window, current }, { get(path), vim.bo[buf].modified, api.nvim_get_current_win(), api.nvim_get_current_buf() })
end)

test("a failed save restores the text, the cursors and the modified flag", function()
  local text = {}
  for index = 1, 200 do text[index] = "line " .. index end
  local bytes = table.concat(text, "\n") .. "\n"
  local buf, path = open(bytes)
  vim.cmd("silent split")
  api.nvim_win_set_cursor(0, { 150, 2 })
  local other = vim.fn.win_getid(vim.fn.winnr("#"))
  api.nvim_win_set_cursor(other, { 90, 1 })
  during_write(function() error("disk trouble") end, function()
    local reason, refused = change(buf, { "x", unpack(text, 20) })
    T.eq({ "not_writable", nil, true }, { reason, refused.kept, refused.message:find("was not saved: .*disk trouble") ~= nil })
  end)
  T.eq({ text, bytes, false, { 150, 2 }, { 90, 1 } },
    { lines(buf), get(path), vim.bo[buf].modified, api.nvim_win_get_cursor(0), api.nvim_win_get_cursor(other) })
  vim.cmd("silent close")
  T.eq(SAVED, (change(buf, { "b" })))
end)

test("a file left with other bytes keeps the new text in a buffer marked as changed", function()
  local buf, path = open("a\n")
  during_write(function(run)
    run()
    put(path, "half")
  end, function()
    local reason, refused = change(buf, { "b" })
    T.eq({ "not_writable", true, true }, { reason, refused.kept, refused.message:find("not saved completely", 1, true) ~= nil })
  end)
  T.eq({ { "b" }, true, "half" }, { lines(buf), vim.bo[buf].modified, get(path) })
  T.eq({ saved = false, known = false }, (change(buf, { "c" }, { save_modified = true })))
  T.eq("half", get(path))
end)

test("an error after the text reached the file is a note", function()
  local buf, path = open("a\n")
  during_write(function(run)
    run()
    vim.bo[buf].modified = true
    error("late")
  end, function()
    local result = change(buf, { "b" })
    T.eq({ true, true, "b\n", false }, { result.saved, result.note:find("late", 1, true) ~= nil, get(path), vim.bo[buf].modified })
  end)
end)

test("failures are found under silent!", function()
  local buf, path = open("a\n")
  api.nvim_buf_attach(buf, false, { on_lines = function()
    put(path, "outside\n")
    return true
  end })
  _G.straps_org_test = function() _G.straps_org_result = { save.change(0, { "b" }) } end
  vim.cmd("silent! lua straps_org_test()")
  T.eq({ "disk_changed", "outside\n", { "a" } }, { _G.straps_org_result[2].reason, get(path), lines(buf) })
  vim.cmd("silent edit! " .. folder .. "/none/y.org")
  vim.cmd("silent! lua straps_org_test()")
  T.eq({ "not_writable", { "" } }, { _G.straps_org_result[2].reason, lines(0) })
end)

test("an empty file that a plugin may encrypt or compress is not saved", function()
  for _, bytes in ipairs({ false, "" }) do
    local path = folder .. "/secret" .. tostring(bytes) .. ".org.gpg"
    if bytes then put(path, bytes) end
    vim.cmd("silent edit! " .. path)
    vim.bo.filetype = "org"
    T.eq({ saved = false, known = false }, (change(0, { "secret" }, { save_modified = true })))
    T.eq(bytes or nil, get(path))
  end
end)

test("the reload after a refusal keeps the undo history of a large file", function()
  local text = {}
  for index = 1, 12000 do text[index] = "line " .. index end
  local buf, path = open(table.concat(text, "\n") .. "\n")
  put(path, "")
  T.eq("disk_changed", (change(buf, { "agent" })))
  vim.wait(500, function() return #lines(buf) == 1 end, 5)
  T.eq({ "" }, lines(buf))
  vim.cmd("silent undo")
  T.eq({ text, 10000 }, { lines(buf), vim.go.undoreload })
end)

test("only a buffer number is recorded", function() T.eq({ false, false }, { save.record(nil), save.record("x") }) end)

test("a file that a later autocommand decrypts is not written", function(group)
  local path = folder .. "/cipher.org"
  local function flip() vim.cmd("silent %normal! g??") end
  api.nvim_create_autocmd("BufReadPost", { group = group, pattern = "*/cipher.org", callback = function()
    flip()
    vim.bo.modified = false
  end })
  for _, typed in ipairs({ false, true }) do
    put(path, "frperg\n")
    vim.cmd("silent edit! " .. path)
    if typed then
      vim.wait(20)
      api.nvim_buf_set_lines(0, -1, -1, false, { "typed" })
    end
    T.eq({ { "secret", typed and "typed" or nil }, { saved = false, known = false }, "frperg\n" },
      { lines(0), (change(0, { "plain" }, { save_modified = true })), get(path) })
    vim.cmd("silent bwipeout!")
  end
  api.nvim_clear_autocmds({ group = group })
  api.nvim_create_autocmd("BufWritePre", { group = group, pattern = "*/cipher.org", callback = function()
    vim.cmd("let &l:undolevels = &l:undolevels")
    flip()
  end })
  api.nvim_create_autocmd("BufWritePost", { group = group, pattern = "*/cipher.org", callback = function() vim.cmd("silent undo") end })
  put(path, "a\n")
  vim.cmd("silent edit! " .. path)
  api.nvim_buf_set_lines(0, 0, -1, false, { "secret" })
  vim.cmd("silent write")
  vim.wait(20)
  T.eq({ { "secret" }, "frperg\n" }, { lines(0), get(path) })
  T.eq({ saved = false, known = false }, (change(0, { "plain" }, { save_modified = true })))
  T.eq("frperg\n", get(path))
end)

test("a file that is compressed after the user's save can be edited and is not written", function(group)
  local path = folder .. "/n.org.gz"
  put(path, "text\n")
  vim.cmd("silent edit! " .. path)
  vim.bo.filetype = "org"
  api.nvim_create_autocmd("BufWritePost", { group = group, buffer = 0, callback = function() put(path, "compressed") end })
  vim.cmd("silent write")
  vim.wait(20)
  T.eq({ { saved = false, known = false }, "compressed" }, { change(0, { "new" }), get(path) })
end)

test("a remote buffer can be edited and is not written", function(group)
  api.nvim_create_autocmd("BufReadCmd", { group = group, pattern = "myscp://*", callback = function() end })
  vim.cmd("silent edit! myscp://h/x.org")
  T.eq({ { saved = false, known = false }, { "a" } }, { change(0, { "a" }), lines(0) })
end)

test("a buffer set to another way of writing is edited and not saved", function()
  for _, option in ipairs({ "binary", "endoffile" }) do
    for _, typed in ipairs({ false, true }) do
      local buf, path = open("a\n")
      vim.bo[buf][option] = true
      if typed then api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" }) end
      T.eq({ option, { saved = false, known = false }, "a\n" }, { option, change(buf, { "b" }, { save_modified = true }), get(path) })
    end
  end
end)

test("a buffer whose file was damaged stays marked as changed after an undo", function()
  local buf, path = open("a\n")
  during_write(function()
    put(path, "half")
    error("disk full")
  end, function() change(buf, { "b" }) end)
  vim.cmd("silent undo")
  tell_modified(buf)
  T.eq({ { "a" }, true, "half" }, { lines(buf), vim.bo[buf].modified, get(path) })
  vim.cmd("silent write!")
  tell_modified(buf)
  T.eq({ false, "a\n" }, { vim.bo[buf].modified, get(path) })
end)

test("the text of an agent's save is known when the user types next", function()
  local buf, path = open("a\n")
  T.eq(SAVED, (change(buf, { "b" })))
  api.nvim_buf_set_lines(buf, -1, -1, false, { "typed" })
  T.eq(SAVED, (change(buf, { "b", "typed", "c" }, { save_modified = true })))
  T.eq("b\ntyped\nc\n", get(path))
end)

test("a new name during the edit stops the save", function()
  local buf, path = open("a\n")
  local other = folder .. "/renamed.org"
  put(other, "precious\n")
  api.nvim_buf_attach(buf, false, { on_lines = function()
    api.nvim_buf_set_name(buf, other)
    return true
  end })
  T.eq("not_writable", (change(buf, { "b" })))
  T.eq({ { "a" }, "a\n", "precious\n" }, { lines(buf), get(path), get(other) })
end)

test("the user's unsaved text must also fit the encoding", function()
  local buf, path = open("a\n", "edit! ++enc=latin1")
  api.nvim_buf_set_lines(buf, -1, -1, false, { "日" })
  T.eq("invalid", (change(buf, { "b", "日" }, { save_modified = true })))
  T.eq("a\n", get(path))
end)

test("a refusal does not reload a buffer that is modified or has autoread off", function(group)
  local asked = 0
  api.nvim_create_autocmd("FileChangedShell", { group = group, callback = function() asked = asked + 1 end })
  for _, setting in ipairs({ "modified", "autoread" }) do
    local buf, path = open("a\n")
    if setting == "autoread" then vim.o.autoread = false else api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" }) end
    local before = lines(buf)
    put(path, "outside\n")
    T.eq("disk_changed", (change(buf, { "b" }, { save_modified = true })))
    vim.wait(50)
    T.eq({ setting, before, 0 }, { setting, lines(buf), asked })
    vim.o.autoread = true
  end
end)

test("no question appears when only the time of the file changed", function()
  local path = folder .. "/time.org"
  put(path, "a\n")
  local channel, lua = child()
  lua("vim.cmd('silent edit ' .. ...)", path)
  vim.uv.fs_utime(path, os.time() + 100, os.time() + 100)
  lua("vim.defer_fn(function() result = save.change(1, { 'b' }) end, 20)")
  local mode
  vim.wait(300, function()
    mode = vim.rpcrequest(channel, "nvim_get_mode").mode
    return mode == "r?" or get(path) == "b\n"
  end, 10)
  vim.fn.jobstop(channel)
  T.eq({ "n", "b\n" }, { mode, get(path) })
end)

test("typing that continues in insert mode is a separate undo step", function()
  local path = folder .. "/insert.org"
  put(path, "* A\nb\n")
  local channel, lua, input = child()
  lua("vim.cmd('silent edit ' .. ...)", path)
  input("Gomine ")
  T.eq({ saved = false, known = true }, lua("return save.change(1, { '* A agent', 'b', 'mine ' })"))
  input("more<Esc>")
  local typed = lua("return vim.api.nvim_buf_get_lines(1, 0, -1, false)")
  input("u")
  local first = lua("return vim.api.nvim_buf_get_lines(1, 0, -1, false)")
  input("u")
  local second = lua("return vim.api.nvim_buf_get_lines(1, 0, -1, false)")
  vim.fn.jobstop(channel)
  T.eq({ { "* A agent", "b", "mine more" }, { "* A agent", "b", "mine " }, { "* A", "b", "mine " } }, { typed, first, second })
end)

T.test("saving works without Straps", function()
  local path = folder .. "/alone.org"
  put(path, "a\n")
  local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
  local channel = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE" }, { rpc = true })
  local result = vim.rpcrequest(channel, "nvim_exec_lua", [[
    local root, path = ...
    vim.opt.runtimepath:prepend(root)
    local save = require("straps-org.save")
    save.setup()
    vim.cmd("silent edit " .. path)
    local saved = save.change(0, { "b" })
    vim.fn.delete(path)
    vim.fn.mkdir(path)
    local _, refused = save.change(0, { "c" })
    return { saved, refused.reason, pcall(require, "straps.state") == false }
  ]], { root, path })
  vim.fn.jobstop(channel)
  T.eq({ SAVED, "not_writable", true }, result)
end)

test("an empty buffer that another plugin writes itself is not saved", function(group)
  for number, pattern in ipairs({ "tarfile::*", "*/tarfile::*.org", "buffer" }) do
    local path = ("%s/tarfile::%d.org"):format(folder, number)
    local where = pattern == "buffer" and { buffer = api.nvim_create_buf(true, false) } or { pattern = pattern }
    if where.buffer then
      api.nvim_buf_set_name(where.buffer, path)
      api.nvim_win_set_buf(0, where.buffer)
    end
    api.nvim_create_autocmd("BufWriteCmd", vim.tbl_extend("force", where, { group = group, callback = function() end }))
    if not where.buffer then vim.cmd("silent edit! " .. path) end
    T.eq({ pattern, path, { saved = false, known = false } }, { pattern, api.nvim_buf_get_name(0), change(0, { "agent" }) })
    T.eq(nil, get(path))
    T.eq(SAVED, (change(open(), { "a" })))
    api.nvim_clear_autocmds({ group = group })
  end
end)

test("the user's save of a file with another name is noticed", function()
  local path = folder .. "/x.md"
  put(path, "a\n")
  vim.cmd("silent edit! " .. path)
  T.eq(SAVED, (change(0, { "b" })))
  api.nvim_buf_set_lines(0, 0, -1, false, { "mine" })
  vim.cmd("silent write")
  api.nvim_buf_set_lines(0, 0, -1, false, { "typed" })
  T.eq({ saved = false, known = true }, (change(0, { "c" })))
end)

test("the mark of a damaged file ends with the user's save, also when a formatter follows", function(group)
  local buf, path = open("a\n")
  during_write(function()
    put(path, "half")
    error("disk full")
  end, function() change(buf, { "b" }) end)
  api.nvim_create_autocmd("BufWritePost", { group = group, buffer = buf, callback = function() put(path, "formatted\n") end })
  vim.cmd("silent write!")
  tell_modified(buf)
  T.eq(false, vim.bo[buf].modified)
end)

test("a repeated read event keeps the known state of a modified buffer", function()
  local buf = open("a\n")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  api.nvim_exec_autocmds("BufReadPost", { buffer = buf })
  T.eq(SAVED, (change(buf, { "b" }, { save_modified = true })))
end)

test("a carriage return is refused where it ends a line", function()
  local buf, path = open("a\rb\r", "edit! ++ff=mac")
  T.eq({ "invalid", "a\rb\r" }, { change(buf, { "x\ry" }), get(path) })
  T.eq(SAVED, (change(buf, { "x" })))
  T.eq("x\r", get(path))
end)

test("a new archive file is saved", function()
  local path = folder .. "/n.org_archive"
  vim.cmd("silent edit! " .. path)
  T.eq(SAVED, (change(0, { "a" })))
  T.eq("a\n", get(path))
end)

test("a refused edit keeps the user's redo, also in a saved undo file", function()
  for _, wanted in ipairs({ "one", "two" }) do
    local buf = open("a\n")
    for _, text in ipairs({ "one", "two" }) do
      api.nvim_buf_set_lines(buf, 0, -1, false, { text })
      vim.cmd("silent undo")
    end
    if wanted == "one" then vim.cmd("silent undo 1 | silent undo") end
    during_write(function() error("no") end, function() T.eq("not_writable", (change(buf, { "b" }))) end)
    T.eq({ "a" }, lines(buf))
    local undo_file = vim.fn.tempname()
    vim.cmd("silent wundo! " .. undo_file)
    vim.cmd("silent redo")
    T.eq({ wanted }, lines(buf))
    vim.cmd("silent undo")
    vim.cmd("silent rundo " .. undo_file)
    vim.cmd("silent redo")
    T.eq({ wanted }, lines(buf))
  end
end)

test("saving a copy, or a repeated event, does not end the mark of a damaged file", function()
  for _, command in ipairs({ "silent write! %s.copy", "silent 1write! %s.copy", "doautocmd BufReadPost %s" }) do
    local buf, path = open("a\n")
    during_write(function()
      put(path, "half")
      error("disk full")
    end, function() change(buf, { "b" }) end)
    vim.cmd("silent undo")
    vim.cmd(command:format(path))
    tell_modified(buf)
    T.eq({ command, { "a" }, true, "half" }, { command, lines(buf), vim.bo[buf].modified, get(path) })
    vim.cmd("silent write!")
    T.eq({ "a\n", false }, { get(path), vim.bo[buf].modified })
    T.eq(SAVED, (change(buf, { "c" })))
  end
end)

test("a plain save ends the refusal after a save with another line ending", function()
  local buf, path = open("a\n")
  vim.cmd("silent write ++ff=dos")
  T.eq({ "a\r\n", "disk_changed" }, { get(path), (change(buf, { "b" })) })
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  vim.cmd("silent write!")
  T.eq(SAVED, (change(buf, { "b" })))
end)

test("the mark of a damaged file ends when the buffer shows its file", function()
  local function check(buf) tell_modified(buf) end
  local cases = {
    load_other = function(path) put(path, "fixed") vim.cmd("silent noautocmd edit!") return { "fixed" } end,
    load_damaged = function() vim.cmd("silent noautocmd edit!") return { "half" } end,
    rename = function(path) vim.cmd("silent undo | silent saveas! " .. path .. ".new") return { "a" } end,
    repaired = function(path) put(path, "a\n") vim.cmd("silent undo") return { "a" } end,
  }
  for name, act in pairs(cases) do
    local buf, path = open("a\n")
    during_write(function()
      put(path, "half")
      error("disk full")
    end, function() change(buf, { "b" }) end)
    local expected = act(path)
    vim.bo[buf].fixendofline = true
    check(buf)
    T.eq({ name, expected, false }, { name, lines(buf), vim.bo[buf].modified })
    vim.cmd("silent! bwipeout!")
  end
end)

test("a failed save by the user does not end the mark of a damaged file", function()
  local buf, path = open("a\n")
  during_write(function()
    put(path, "half")
    error("disk full")
  end, function() change(buf, { "b" }) end)
  put(path, "other half")
  api.nvim_exec_autocmds("BufWritePost", { buffer = buf })
  vim.cmd("silent undo")
  tell_modified(buf)
  T.eq({ { "a" }, true }, { lines(buf), vim.bo[buf].modified })
end)

test("the mark of a damaged file ends with a save through a linked folder", function(group)
  local real, link = folder .. "/real_damaged", folder .. "/link_damaged"
  vim.fn.mkdir(real)
  vim.uv.fs_symlink(real, link)
  put(real .. "/s.org", "a\n")
  vim.cmd("silent edit! " .. link .. "/s.org")
  local buf = api.nvim_get_current_buf()
  during_write(function()
    put(real .. "/s.org", "half")
    error("disk full")
  end, function() change(buf, { "b" }) end)
  api.nvim_create_autocmd("BufWritePost", { group = group, buffer = buf, callback = function() put(real .. "/s.org", "formatted\n") end })
  vim.cmd("silent write!")
  tell_modified(buf)
  T.eq(false, vim.bo[buf].modified)
end)

test("the buffer gets the new text whatever changed around equal headings", function()
  local buf = open("* A\n")
  vim.bo[buf].modified = true
  local texts, seed = { "* A", "* A", "* B", "x", "" }, 7
  local function random(most)
    seed = (seed * 16807) % 2147483647
    return seed % most + 1
  end
  for _ = 1, 3000 do
    local new = vim.list_slice(lines(buf))
    for _ = 1, random(3) do
      local at, kind = random(#new), random(3)
      if kind == 1 and #new < 12 then table.insert(new, at, texts[random(5)])
      elseif kind == 2 and #new > 1 then table.remove(new, at)
      else new[at] = texts[random(5)] end
    end
    local result = change(buf, new)
    T.eq({ "table", new }, { type(result), lines(buf) })
  end
end)
