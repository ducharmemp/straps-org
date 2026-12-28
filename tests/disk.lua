local T = ...
local disk = require("straps-org.disk")
local uv = vim.uv
local path = vim.fn.tempname()

local function round(bytes)
  local lines, format = disk.decode(bytes)
  T.eq(bytes, disk.encode(lines, format))
  return lines, format
end
local function put(bytes)
  uv.fs_unlink(path)
  T.eq(true, (disk.write(path, bytes)))
end
local function with_write(replacement, body)
  local write = uv.fs_write
  uv.fs_write = function(...) return replacement(write, ...) end
  local ok, err = pcall(body)
  uv.fs_write = write
  if not ok then error(err, 0) end
end

T.test("the format of a file is kept", function()
  T.eq({ "a", "b" }, (round("a\nb\n")))
  T.eq({ "a", "b" }, (round("a\nb")))
  T.eq({ "a", "b" }, (round("a\r\nb\r\n")))
  T.eq({ "a", "b" }, (round("a\r\nb")))
  T.eq({ "a\r", "b" }, (round("a\r\nb\n")))
  T.eq({ "é", "b\0" }, (round("\239\187\191é\nb\0\n")))
  T.eq({ "a\rb" }, (round("a\rb")))
  T.eq({ "" }, (round("\n")))
  T.eq({}, (round("")))
  T.eq({}, (round("\239\187\191")))
  local lines, format = disk.decode("")
  T.eq("x\n", disk.encode({ "x" }, format))
  lines, format = disk.decode("x")
  T.eq("x\n\n", disk.encode({ "x", "" }, format))
  T.eq({ "x", "x\ny", "" }, { lines[1], disk.encode({ "x", "y" }, format), disk.encode({}, format) })
  for _, wrong in ipairs({ "a\255b", "\195", "\192\128", "\128", ("é"):rep(100000) .. "\195" }) do T.eq(nil, (disk.decode(wrong))) end
  T.eq(nil, (disk.decode("\255\254a\0")))
end)

T.test("a file is written in place, shorter or longer", function()
  put("one\n")
  local inode = uv.fs_stat(path).ino
  uv.fs_chmod(path, 384)
  T.eq(true, (disk.write(path, "one and two\n", "one\n")))
  T.eq("one and two\n", disk.read(path))
  T.eq(true, (disk.write(path, "1\n", "one and two\n")))
  T.eq({ "1\n", inode, 384 }, { disk.read(path), uv.fs_stat(path).ino, bit.band(uv.fs_stat(path).mode, 511) })
  local long = ("line\n"):rep(500000)
  T.eq(true, (disk.write(path, long, "1\n")))
  T.eq(true, disk.read(path) == long)
end)

T.test("a short write goes on where it stopped", function()
  put("one\n")
  with_write(function(write, fd, bytes, offset) return write(fd, bytes:sub(1, 2), offset) end, function()
    T.eq(true, (disk.write(path, "a longer text\n", "one\n")))
  end)
  T.eq("a longer text\n", disk.read(path))
end)

T.test("a failed write puts the old text back, or says that the file is damaged", function()
  put("old text\n")
  local calls = 0
  with_write(function(write, fd, bytes, offset)
    calls = calls + 1
    if calls == 2 then return nil, "ENOSPC" end
    return write(fd, calls == 1 and bytes:sub(1, 12) or bytes, offset)
  end, function()
    local ok, problem = disk.write(path, "a much longer new text\n", "old text\n")
    T.eq({ nil, "not_writable", nil }, { ok, problem.reason, problem.damaged })
    T.eq(true, problem.message:find("ENOSPC", 1, true) ~= nil)
  end)
  T.eq("old text\n", disk.read(path))
  calls = 0
  with_write(function(write, fd, bytes, offset)
    calls = calls + 1
    if calls > 1 then return nil, "EIO" end
    return write(fd, bytes:sub(1, 3), offset)
  end, function()
    local _, problem = disk.write(path, "new\n", "old text\n")
    T.eq(true, problem.damaged)
  end)
end)

T.test("a write that did not arrive is a failure, and a directory cannot be read", function()
  put("old\n")
  with_write(function(write, fd, bytes, offset)
    write(fd, bytes:upper(), offset)
    return #bytes
  end, function()
    local ok, problem = disk.write(path, "new\n", "old\n")
    T.eq({ nil, true }, { ok, problem.damaged })
  end)
  T.eq(nil, (disk.read(vim.fs.dirname(path))))
end)

T.test("a change by another program is not overwritten", function()
  put("other\n")
  T.eq("disk_changed", select(2, disk.write(path, "new\n", "old\n")).reason)
  T.eq("other\n", disk.read(path))
end)

T.test("a new file is not left behind after a failure and never replaces another", function()
  uv.fs_unlink(path)
  with_write(function() return nil, "ENOSPC" end, function() T.eq("not_writable", select(2, disk.write(path, "x")).reason) end)
  T.eq(nil, uv.fs_stat(path))
  put("there\n")
  T.eq("not_writable", select(2, disk.write(path, "x")).reason)
  T.eq({ "there\n", "invalid" }, { disk.read(path), select(2, disk.write(path, "\255", "there\n")).reason })
  uv.fs_chmod(path, 256)
  T.eq("not_writable", select(2, disk.write(path, "x", "there\n")).reason)
  uv.fs_chmod(path, 0)
  T.eq(nil, (disk.read(path)))
  uv.fs_unlink(path)
end)
