local disk = require("straps-org.disk")

local M = {}

function M.place() return vim.fs.joinpath(vim.fn.stdpath("state"), "straps-org", "trusted.json") end

local function read()
  local place = M.place()
  local bytes = disk.read(place)
  if not bytes then
    local _, _, code = vim.uv.fs_lstat(place)
    return code == "ENOENT" and {} or nil
  end
  local ok, value = pcall(vim.json.decode, bytes)
  local files = ok and type(value) == "table" and value.files
  if type(files) ~= "table" or not vim.islist(files) then return nil end
  return vim.iter(files):all(function(file) return type(file) == "string" end) and files or nil
end

local until_the_end = {}

function M.missing(files)
  local known = read()
  return vim.tbl_filter(function(file)
    return not vim.list_contains(known or {}, file) and not vim.list_contains(until_the_end, file)
  end, files), known == nil
end

local function put_aside(place)
  local name = place .. ".broken-" .. os.date("%Y%m%d-%H%M%S")
  local free, count = name, 1
  while vim.uv.fs_lstat(free) do
    count = count + 1
    free = name .. "-" .. count
  end
  return vim.uv.fs_rename(place, free) and free or nil
end

local function write(files)
  local place, known = M.place(), read() or {}
  for _, file in ipairs(files) do if not vim.list_contains(known, file) then known[#known + 1] = file end end
  if not pcall(vim.fn.mkdir, vim.fs.dirname(place), "p", "0700") then return false end
  local beside = ("%s.%d.%s"):format(place, vim.uv.os_getpid(), vim.uv.hrtime())
  if not disk.write(beside, vim.json.encode({ files = known }), nil, true, 384) then return false end
  if vim.uv.fs_rename(beside, place) then return true end
  vim.uv.fs_unlink(beside)
  return false
end

function M.add(files)
  local place, notes, is_readable = M.place(), {}, read() ~= nil
  if not is_readable then
    local kept = put_aside(place)
    is_readable = kept ~= nil
    notes[1] = kept and "the list of trusted files could not be read, so it is kept as " .. kept .. " and a new list is started" or nil
  end
  if not is_readable or not write(files) then
    vim.list_extend(until_the_end, files)
    notes[#notes + 1] = ("the list of trusted files %s cannot be %s, so your answer counts only until Neovim ends"):format(place,
      is_readable and "written" or "read or renamed")
  end
  return notes[1] and table.concat(notes, ". ") or nil
end

return M
