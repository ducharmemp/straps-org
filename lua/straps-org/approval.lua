local date = require("straps-org.date")
local disk = require("straps-org.disk")
local limits = require("straps-org.limits")
local logbook = require("straps-org.logbook")
local parse = require("straps-org.parse")
local request = require("straps-org.request")

local M = {}

local PARTS = {
  { "notes", "its notes go to another place now" },
  { "heading", "the heading, its text or its limits changed" },
  { "place", "the heading is in another file now" },
  { "project", "the .straps.lua of its folder changed" },
  { "instructions", "an instruction file of its folder changed" },
}
M.LOCKED, M.LEFT_LOCK = 2000, 10

local function kept_at(name) return vim.fs.joinpath(vim.fn.stdpath("state"), "straps-org", name) end

function M.place() return kept_at("approved.json") end

local function read() return disk.read_json(M.place()) or {} end

local function change(id, value)
  local place = M.place()
  local all = disk.read_json(place)
  if not all and vim.uv.fs_lstat(place) then return nil, place .. " cannot be read. Repair it or remove it" end
  all = all or {}
  all[id] = value
  local done, problem = disk.replace(place, next(all) and vim.json.encode(all) or "{}")
  return done, not done and ("%s cannot be written: %s"):format(place, problem) or nil
end

local function write(id, value)
  local lock = kept_at("schedule/approved.lock")
  pcall(vim.fn.mkdir, vim.fs.dirname(lock), "p", "0700")
  local function take()
    local stat = vim.uv.fs_stat(lock)
    if stat and os.time() - stat.mtime.sec > M.LEFT_LOCK then vim.uv.fs_unlink(lock) end
    return (disk.write(lock, "", nil, true, 384))
  end
  if not vim.wait(M.LOCKED, take, 20) then return nil, ("another Neovim holds %s, or it cannot be written"):format(lock) end
  local done, problem = change(id, value)
  vim.uv.fs_unlink(lock)
  return done, problem
end

local function digest(...) return vim.fn.sha256(table.concat(vim.iter({ ... }):flatten():totable(), "\n")) end

local function heading_parts(outline, heading, path, id)
  return { notes = request.usual_drawer({ outline = outline, heading = heading }) and "usual" or "none",
    heading = digest(request.lasting(outline, heading), "", limits.written(outline, heading)), place = digest(path, id) }
end

function M.in_folder(directory, run)
  if vim.fn.getcwd() == directory then return run() end
  local ok, before = pcall(vim.fn.chdir, directory)
  if not ok or before == "" then return nil, ("the folder %s cannot be opened"):format(directory) end
  local result = vim.F.pack_len(pcall(run))
  vim.fn.chdir(before)
  if not result[1] then error(result[2], 0) end
  return unpack(result, 2, result.n)
end

local function first_difference(known, now)
  for _, part in ipairs(PARTS) do
    if now[part[1]] and known[part[1]] ~= now[part[1]] then return part[2] end
  end
end

local function project_file(directory)
  local path = vim.fs.find(".straps.lua", { upward = true, path = directory, type = "file" })[1]
  return path and vim.fn.fnamemodify(path, ":p")
end

local function project_part(project, text) return project and digest(project, text) or "none" end

function M.folder(directory)
  local ok, found, problem = pcall(M.in_folder, directory, function() return require("straps.instructions").discover() end)
  if not ok or not found then return nil, tostring(ok and problem or found) end
  local project = project_file(directory)
  local text = project and disk.read(project)
  if project and not text then return nil, project .. " cannot be read" end
  local files = vim.tbl_map(function(source) return source.path end, found.sources)
  if project then files[#files + 1] = project end
  return { files = files, instructions = found.id, project = project_part(project, text) }
end

function M.untrusted(directory)
  local project = project_file(directory)
  if not project then return nil end
  local store = disk.read_json(vim.fs.joinpath(vim.fn.stdpath("data"), "straps", "trusted.json")) or {}
  return store[project] ~= vim.fn.sha256(disk.read(project) or "") and project or nil
end

function M.of(id) return id and read()[id] or nil end

function M.holds(outline, heading, path, id)
  local known = M.of(id)
  if not known then return false end
  local difference = first_difference(known, heading_parts(outline, heading, path, id))
  return difference == nil, difference
end

function M.project_difference(id)
  local known = M.of(id)
  local project = project_file(known.directory)
  return first_difference(known, { project = project_part(project, project and disk.read(project) or "") })
end

function M.difference(view)
  local known = M.of(view.id)
  if not known then return "it is not approved" end
  local now, problem = M.folder(known.directory)
  if not now then return problem end
  return first_difference(known, vim.tbl_extend("force", now, heading_parts(view.outline, view.heading, view.path, view.id)))
end

local function is_protected()
  local ok, list = pcall(require, "straps.protected_paths")
  if not ok then return false end
  return vim.iter({ M.place(), kept_at("schedule/any") }):all(function(path)
    local ran, reason = pcall(list.match, path)
    return ran and reason ~= nil
  end)
end

local function date_problem(view)
  local ok, dates, is_lost = pcall(logbook.repeating_dates, view.outline, view.heading)
  if not ok then return type(dates) == "table" and dates.message or tostring(dates) end
  for _, each in ipairs(dates) do
    local weekday = request.foreign_weekday(each)
    if weekday then
      return ("the date %s has the weekday %s, and DONE writes English names, so DONE would change the request. Write the weekday "
        .. "in English or leave it out"):format(date.format(each), weekday)
    end
  end
  return is_lost and ("SCHEDULED has no repeater and the date %s has one, so DONE would remove SCHEDULED. Give SCHEDULED a repeater, "
    .. "or remove the other one"):format(date.format(dates[1])) or nil
end

function M.refusal(view)
  local held, properties = view.limits, parse.properties(view.outline, view.heading)
  for _, name in ipairs({ "CHECK", "DEPENDS" }) do
    if parse.property(properties, name) then return ("a heading with %s cannot run unattended"):format(name) end
  end
  for _, name in ipairs({ "TOOLS", "MODEL", "BUDGET" }) do
    if not held[name:lower()] then return ("%s is missing"):format(name) end
  end
  if not limits.permits(held, "org_update") then return "TOOLS has neither edit nor org_update, so the agent cannot write its result" end
  local drawer, problem = request.usual_drawer(view)
  problem = not drawer and problem or date_problem(view)
  if problem then return problem end
  if not is_protected() then return "this version of Straps does not protect the file with the approvals. Update Straps" end
end

function M.load_definitions()
  local straps = require("straps")
  straps.load_global_registry()
  local loaded, answer = straps.load_project_registry()
  if loaded or answer == "none" then return true, loaded end
  return false, "the project file cannot be used: " .. tostring(answer)
end

function M.save(view)
  local loaded, answer = M.in_folder(view.directory, M.load_definitions)
  if not loaded then return nil, answer end
  local parts, problem = M.folder(view.directory)
  if not parts then return nil, problem end
  local value = vim.tbl_extend("force", heading_parts(view.outline, view.heading, view.path, view.id), {
    instructions = parts.instructions, project = parts.project, directory = view.directory, path = view.path, title = view.title,
    at = os.time() })
  return write(view.id, value)
end

function M.withdraw(id) return write(id, nil) end

return M
