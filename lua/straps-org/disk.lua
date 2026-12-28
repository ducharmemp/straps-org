local M = {}
local uv = vim.uv

local MARK = "\239\187\191"

local UTF8 = vim.lpeg.utfR(0, 0x10FFFF) ^ 0 * -1

function M.is_utf8(text) return UTF8:match(text) ~= nil end

function M.read(path)
  local fd, err = uv.fs_open(path, "r", 0)
  if not fd then return nil, err end
  local parts, offset, chunk = {}, 0, nil
  repeat
    chunk, err = uv.fs_read(fd, 1048576, offset)
    parts[#parts + 1] = chunk
    offset = offset + #(chunk or "")
  until not chunk or chunk == ""
  uv.fs_close(fd)
  if not chunk then return nil, err end
  return table.concat(parts)
end

function M.read_json(path)
  local ok, value = pcall(vim.json.decode, M.read(path) or "", { luanil = { object = true, array = true } })
  return ok and type(value) == "table" and value or nil
end

function M.decode(bytes)
  local format = { mark = bytes:sub(1, 3) == MARK and MARK or "", last_break = true, line_break = "\n" }
  local text = bytes:sub(#format.mark + 1)
  if not M.is_utf8(text) then return nil, "it is not encoded in UTF-8" end
  local breaks, wide = select(2, text:gsub("\n", "")), select(2, text:gsub("\r\n", ""))
  if breaks > 0 and breaks == wide then format.line_break = "\r\n" end
  local lines = vim.split(text, format.line_break, { plain = true })
  format.last_break = lines[#lines] == ""
  if format.last_break then lines[#lines] = nil end
  return lines, format
end

function M.encode(lines, format)
  if #lines == 0 then return format.mark end
  local last_break = format.last_break or lines[#lines] == ""
  return format.mark .. table.concat(lines, format.line_break) .. (last_break and format.line_break or "")
end

local function put(fd, bytes)
  local offset = 0
  while offset < #bytes do
    local count, err = uv.fs_write(fd, offset == 0 and bytes or bytes:sub(offset + 1), offset)
    if not count then return nil, err end
    offset = offset + count
  end
  local ok, err = uv.fs_ftruncate(fd, #bytes)
  if ok then ok, err = uv.fs_fsync(fd) end
  return ok, err
end

function M.write(path, bytes, before, any_encoding, mode)
  if not any_encoding and not M.is_utf8(bytes) then return nil, { reason = "invalid", message = "the new text is not valid UTF-8" } end
  if before and M.read(path) ~= before then
    return nil, { reason = "disk_changed", message = path .. " was changed by another program during the edit" }
  end
  local fd, err = uv.fs_open(path, before and "r+" or "wx", mode or 438)
  if not fd then return nil, { reason = "not_writable", message = ("%s cannot be written: %s"):format(path, err) } end
  local ok, problem = put(fd, bytes)
  if ok and M.read(path) ~= bytes then ok, problem = false, "the file does not hold the new text" end
  if not ok and before then put(fd, before) end
  uv.fs_close(fd)
  if ok then return true end
  if not before then uv.fs_unlink(path) end
  local damaged = before ~= nil and M.read(path) ~= before
  local message = ("%s was not saved%s: %s"):format(path, damaged and " completely" or "", problem)
  return nil, { reason = "not_writable", message = message, damaged = damaged or nil }
end

function M.replace(path, bytes)
  if not pcall(vim.fn.mkdir, vim.fs.dirname(path), "p", "0700") then return nil, vim.fs.dirname(path) .. " cannot be made" end
  local beside = ("%s.%d.%s"):format(path, uv.os_getpid(), uv.hrtime())
  local done, problem = M.write(beside, bytes, nil, true, 384)
  if not done then return nil, problem.message end
  done, problem = uv.fs_rename(beside, path)
  if done then return true end
  uv.fs_unlink(beside)
  return nil, problem
end

return M
