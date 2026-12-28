local config = require("straps-org.config")
local M = {}

local MAX_LINKS = 40
local PROTECTED_DIRECTORIES = { [".git"] = true, [".jj"] = true }
local PROTECTED_FILES = { [".straps.lua"] = true, [".nvim.lua"] = true, [".nvimrc"] = true, [".exrc"] = true, [".envrc"] = true }

local MAX_LENGTH = 4096

local function joined(parts) return "/" .. table.concat(parts, "/") end

local function walk(path)
  local pending, resolved, visited, links, at = {}, {}, {}, 0, 1
  for part in path:gmatch("[^/]+") do pending[#pending + 1] = part end
  while at <= #pending do
    local part = pending[at]
    at = at + 1
    if part == ".." then
      resolved[#resolved] = nil
    elseif part ~= "." then
      resolved[#resolved + 1] = part
      local here = joined(resolved)
      local stat, _, code = vim.uv.fs_lstat(here)
      if not stat and code ~= "ENOENT" then return nil end
      if stat and stat.type == "link" then
        local target = vim.uv.fs_readlink(here)
        links = links + 1
        if not target or links > MAX_LINKS then return nil end
        local rest = vim.list_slice(pending, at)
        visited[#visited + 1] = here
        pending, at = {}, 1
        for name in target:gmatch("[^/]+") do pending[#pending + 1] = name end
        vim.list_extend(pending, rest)
        if target:sub(1, 1) == "/" then resolved = {} else resolved[#resolved] = nil end
      elseif stat and stat.type ~= "directory" and at <= #pending then
        return nil
      end
    end
  end
  local out = joined(resolved)
  visited[#visited + 1] = out
  return out, visited
end

local function absolute(path)
  if type(path) ~= "string" or path == "" or #path > MAX_LENGTH or path:find("%z") or path:find("^%a[%w+.-]*://") then return nil end
  if path:sub(1, 1) == "/" then return path end
  local user, rest = path:match("^(~[%w_.-]*)(.*)$")
  if rest and rest ~= "" and rest:sub(1, 1) ~= "/" then user = nil end
  local base = user and vim.fn.fnamemodify(user, ":p") or vim.fn.getcwd()
  if base:sub(1, 1) ~= "/" then return nil end
  return user and base .. rest or base .. "/" .. path
end

M.absolute = absolute

function M.resolve(path)
  local full = absolute(path)
  if full then return walk(full) end
end

function M.leads_to(name, resolved)
  if name == "" then return false end
  if M.resolve(name) == resolved then return true end
  local one, other = vim.uv.fs_stat(name), vim.uv.fs_stat(resolved)
  return one ~= nil and other ~= nil and one.ino == other.ino and one.dev == other.dev
end

local function within(path, directory)
  return path == directory or vim.startswith(path, directory == "/" and "/" or directory .. "/")
end

function M.directory(text)
  local full = absolute(text)
  if not full then return nil, ("%q cannot be used as a path"):format(text) end
  return { text = full, path = full }
end

function M.entry(text)
  local full = absolute(text)
  if not full then return nil, ("%q cannot be used as a path"):format(text) end
  local tail = text:match("^~[^/]*(/.*)$") or text:sub(1, 1) ~= "/" and "/" .. text or text
  local fixed, pattern = tail:match("^(.-)/([^/]*[*?%[{].*)$")
  if pattern then fixed = full:sub(1, #full - #tail) .. fixed end
  if not pattern or vim.uv.fs_stat(full) then return { text = full, path = full } end
  local ok, compiled = pcall(vim.glob.to_lpeg, pattern)
  if not ok then return nil, text .. " is not a valid pattern" end
  return { text = full, path = fixed == "" and "/" or fixed, pattern = compiled }
end

function M.held(entry, path, known_top)
  local top = known_top or M.resolve(entry.path)
  if not top or not within(path, top) then return nil end
  local rest = path:sub(top == "/" and 2 or #top + 2)
  if entry.pattern then return entry.pattern:match(rest) and rest or nil end
  return (path == top or not top:find("%.org$") or vim.uv.fs_stat(top) ~= nil) and rest or nil
end

function M.in_roots(resolved)
  return vim.iter(config.options().files):any(function(entry) return M.held(entry, resolved) ~= nil end)
end

function M.in_notebooks(resolved)
  local notebooks = M.resolve(config.options().notebooks.path)
  return notebooks ~= nil and within(resolved, notebooks)
end

local PLACES = {
  { "config", "", "inside the Neovim config directory" }, { "data", "/site", "inside the Neovim data site directory" },
  { "data", "/straps/trusted.json", "the straps trust store" }, { "state", "/straps-org/trusted.json", "the straps-org trust store" },
  { "state", "/straps-org/approved.json", "the straps-org approval store" },
  { "state", "/straps-org/schedule", "inside the straps-org schedule directory" },
  { "state", "/straps/session-tools", "inside the straps session tool store" },
}

local function credential_directory()
  local base = vim.env.XDG_CONFIG_HOME
  if not base or base:sub(1, 1) ~= "/" then base = (vim.env.HOME or "") .. "/.config" end
  return base .. "/straps"
end

local function inside(path, directory) return within(path, (M.resolve(directory)) or directory) end

local function built_in_protected(path)
  for _, entry in ipairs(PLACES) do
    if inside(path, vim.fn.stdpath(entry[1]) .. entry[2]) then return entry[3] end
  end
  if inside(path, credential_directory()) then return "inside the straps credential directory" end
  for part in path:gmatch("[^/]+") do
    if PROTECTED_DIRECTORIES[part] then return "inside a " .. part .. " directory" end
  end
  local name = vim.fs.basename(path)
  return PROTECTED_FILES[name] and "a file named " .. name or nil
end

local function straps_protected(paths)
  local ok, list = pcall(require, "straps.protected_paths")
  if not ok then return nil, false end
  for _, path in ipairs(paths) do
    local checked, reason = pcall(function() return list.match(path) end)
    if not checked then return nil, false end
    if reason then return reason, true end
  end
  return nil, true
end

function M.protected(path)
  local resolved, visited = M.resolve(path)
  if not resolved then return "a path that cannot be resolved", false end
  local reason, complete = straps_protected(visited)
  for _, place in ipairs(visited) do reason = reason or built_in_protected(place) end
  return reason, complete
end

local attached = {}

function M.attach(session, path)
  local resolved = assert(M.resolve(path), "straps-org: the path cannot be resolved")
  attached[session] = attached[session] or {}
  attached[session][resolved] = true
  return resolved
end

function M.detach(session, path)
  if not path then
    attached[session] = nil
  elseif attached[session] then
    attached[session][M.resolve(path) or path] = nil
  end
end

function M.attached(session) return vim.fn.sort(vim.tbl_keys(attached[session] or {})) end

function M.is_attached(resolved)
  return vim.iter(pairs(attached)):any(function(_, files) return files[resolved] == true end)
end

function M.writable(path, actor)
  assert(actor and (actor.kind == "user" or actor.kind == "agent" and actor.session ~= nil), "straps-org: the actor is unknown")
  local resolved = M.resolve(path)
  if not resolved then return { decision = "refuse", reason = "the path cannot be resolved" } end
  local reason, complete = M.protected(path)
  local rule
  if actor.kind == "agent" then
    if not complete then
      return { decision = "refuse", reason = "Straps' list of protected paths is not available", path = resolved }
    end
    local files = attached[actor.session]
    rule = files and files[resolved] and "attached" or M.in_notebooks(resolved) and "notebooks"
      or M.in_roots(resolved) and "files"
    if not rule then
      return { decision = "refuse", reason = "outside the Org files, the notebooks and the attached files", path = resolved }
    end
  end
  return { decision = reason and "ask" or "allow", reason = reason, path = resolved, rule = rule }
end

local function project(resolved)
  local home = (M.resolve("~"))
  local directory = vim.fs.dirname(resolved)
  local function marked(place) return vim.uv.fs_stat(place .. "/.git") or vim.uv.fs_stat(place .. "/.jj") end
  local top = directory
  while top ~= "/" and not marked(top) do top = vim.fs.dirname(top) end
  if not marked(top) or home and within(home, top) then top = directory end
  return not (home and within(home, top)) and top or nil
end

function M.includable(path, from)
  local resolved = M.resolve(path)
  if not resolved then return false, "the path cannot be resolved" end
  local reason = M.protected(path)
  if reason then return false, reason end
  if M.in_roots(resolved) then return true, nil, resolved end
  local source = from and M.resolve(from)
  local top = source and project(source)
  if top and within(resolved, top) then return true, nil, resolved end
  return false, "outside the Org files and the file's project"
end

return M
