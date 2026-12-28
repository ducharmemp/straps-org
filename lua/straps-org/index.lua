local address = require("straps-org.address")
local config = require("straps-org.config")
local disk = require("straps-org.disk")
local links = require("straps-org.links")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")

local M = {}
local api, uv = vim.api, vim.uv

local SLICE = 5e6
local PAUSE = 1
local RECENT = 0.1
local MAX_FILES = 20000
local WAIT = 3000
local MAX_DIRECTORIES = 100000
local ABSENT = "it does not exist"

local store = { entries = {}, changed = {}, problems = {}, version = 0 }
local resolved = {}
local tops, running

local function forget_paths() resolved, tops = {}, nil end

local function resolve_name(name)
  if resolved[name] == nil then resolved[name] = paths.resolve(name) or false end
  return resolved[name] or nil
end

local function reset()
  forget_paths()
  store = { entries = {}, changed = {}, problems = {}, version = store.version + 1, generation = config.generation() }
end

local function is_org_name(path) return path:find("%.org$") ~= nil end
local function is_archive_name(path) return path:find("%.org_archive$") ~= nil end
local function is_hidden(rest) return ("/" .. rest):find("/%.") ~= nil end

local function listed_places()
  if tops then return tops end
  tops = {}
  local function add(entry, kind) tops[#tops + 1] = { entry = entry, kind = kind, top = paths.resolve(entry.path) } end
  for _, entry in ipairs(config.options().files) do add(entry, "files") end
  add(config.options().notebooks, "notebooks")
  for _, view in vim.spairs(config.options().views) do
    for _, part in ipairs(view.parts) do for _, entry in ipairs(part.files or {}) do add(entry, "view") end end
  end
  return tops
end

local function lists(place, path)
  local entry = place.entry
  local rest = place.top and paths.held(entry, path, place.top)
  if not rest then return false end
  if rest == "" then return true end
  return not is_hidden(rest) and (is_org_name(path) or entry.pattern ~= nil and is_archive_name(path))
end

local function kind_of(path)
  if resolve_name(path) ~= path then return nil end
  for _, place in ipairs(listed_places()) do
    if lists(place, path) then return place.kind end
  end
end

local function stamp(path)
  local stat = uv.fs_stat(path)
  if not stat then return "missing", false end
  local now, changed = uv.clock_gettime("realtime"), stat.ctime
  local recent = now.sec - changed.sec + (now.nsec - changed.nsec) / 1e9 < RECENT
  local times = ("%d.%09d %d.%09d"):format(stat.mtime.sec, stat.mtime.nsec, changed.sec, changed.nsec)
  return ("%s %d %d %s"):format(stat.type, stat.ino, stat.size, times), recent
end

local function open_buffers()
  local out = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    if name ~= "" and api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and not vim.b[buf].straps_org_capture then
      local path = resolve_name(name)
      if path and (vim.bo[buf].filetype == "org" or is_org_name(name) or is_archive_name(name) or kind_of(path)) then
        local stat = uv.fs_stat(path)
        if not (stat and stat.type == "directory") and (not out[path] or name == path) then out[path] = buf end
      end
    end
  end
  return out
end

local function read(path, buf)
  if buf then
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    return #lines == 1 and lines[1] == "" and {} or lines
  end
  local stat, err, code = uv.fs_stat(path)
  if not stat then return nil, code ~= "ENOENT" and code ~= "ENOTDIR" and err or nil end
  if stat.type == "directory" then return nil end
  if stat.type ~= "file" then return nil, "it is not a file" end
  local bytes, err = disk.read(path)
  if not bytes then return nil, err end
  return disk.decode(bytes)
end

local function store_entry(path, entry)
  if entry or store.entries[path] then store.version = store.version + 1 end
  store.entries[path], store.changed[path] = entry, nil
end

local function entry_for(path, buf, kind)
  local entry = { path = path, kind = kind, buf = buf, tick = buf and api.nvim_buf_get_changedtick(buf), setup = {} }
  if not buf then entry.stamp, entry.recent = stamp(path) end
  local lines, problem = read(path, buf)
  if not lines and not problem then return nil end
  if lines then
    local settings = config.for_lines(lines, path)
    for _, file in ipairs(settings.setup_files) do
      local mark, recent = stamp(file.path)
      entry.setup[#entry.setup + 1] = { path = file.path, resolved = paths.resolve(file.path), stamp = mark, refused = file.refused ~= nil }
      entry.recent = entry.recent or recent
    end
    entry.settings, entry.outline = settings, parse.outline(lines, settings)
  else
    entry.problem = problem
  end
  return entry
end

local function load(path, buf, kind) store_entry(path, entry_for(path, buf, kind)) end

local function has_new_setup(entry)
  if #entry.setup == 0 then return false end
  if entry.recent then return true end
  for _, file in ipairs(entry.setup) do if stamp(file.path) ~= file.stamp then return true end end
  return false
end

local function sync_buffers(pause)
  if store.generation ~= config.generation() then reset() end
  local open = open_buffers()
  for path, buf in pairs(open) do
    if pause then pause() end
    local entry, kind = store.entries[path], kind_of(path) or "open"
    if not api.nvim_buf_is_loaded(buf) then
      store.changed[path] = true
    elseif not entry or entry.buf ~= buf or entry.tick ~= api.nvim_buf_get_changedtick(buf) or store.changed[path]
      or has_new_setup(entry) then
      load(path, buf, kind)
    else
      entry.kind = kind
    end
  end
  for path, entry in pairs(store.entries) do
    if entry.buf and not open[path] then store.changed[path] = true end
  end
end

local function sync()
  sync_buffers()
  for path in pairs(store.changed) do
    local kind = kind_of(path)
    if kind then load(path, nil, kind) else store_entry(path, nil) end
  end
end

local function touch(path)
  forget_paths()
  local full = resolve_name(path)
  if not full then return end
  local known = store.entries[full]
  if not (known and known.buf) then store.changed[full] = true end
  for name, entry in pairs(store.entries) do
    for _, file in ipairs(entry.setup) do
      if file.resolved == full then store.changed[name] = true end
    end
  end
end

local function is_current(entry)
  if entry.recent or not entry.buf and stamp(entry.path) ~= entry.stamp then return false end
  for _, file in ipairs(entry.setup) do
    if stamp(file.path) ~= file.stamp or paths.resolve(file.path) ~= file.resolved then return false end
    if paths.includable(file.path, entry.path) == file.refused then return false end
  end
  return true
end

function M.fresh(path)
  M.get(path)
  local entry = store.entries[paths.resolve(path) or ""]
  if entry and not entry.buf and not is_current(entry) then
    local kind = kind_of(entry.path)
    if kind then load(entry.path, nil, kind) else store_entry(entry.path, nil) end
  end
  return M.get(path)
end

function M.read(path)
  local entry = M.fresh(path)
  path = paths.resolve(path)
  if entry or not path or store.entries[path] then return entry end
  store.unlisted = store.unlisted or {}
  local known = store.unlisted[path]
  if not known or not is_current(known) then known = entry_for(path, nil, "unlisted") end
  store.unlisted[path] = known
  return known and known.outline and known or nil
end

local function depth_of(entry)
  local pattern = entry.pattern and entry.text:sub(entry.path == "/" and 2 or #entry.path + 2)
  if not pattern or pattern:find("**", 1, true) then return math.huge end
  return select(2, pattern:gsub("/", ""))
end

local function walk(top, depth, visit, pause, problem)
  local pending, count = { { path = top, depth = 0 } }, 0
  while #pending > 0 do
    pause()
    local directory = table.remove(pending)
    local handle, err = uv.fs_scandir(directory.path)
    if not handle then problem(directory.path, err) end
    count = count + 1
    if count > MAX_DIRECTORIES then return problem(top, ("only the first %d directories were read"):format(MAX_DIRECTORIES)) end
    while handle do
      pause()
      local name, kind = uv.fs_scandir_next(handle)
      if not name then break end
      local path = (directory.path == "/" and "" or directory.path) .. "/" .. name
      if not kind or kind == "unknown" then kind = (uv.fs_lstat(path) or {}).type end
      if kind == "directory" and name:sub(1, 1) ~= "." and directory.depth < depth then
        pending[#pending + 1] = { path = path, depth = directory.depth + 1 }
      elseif kind == "file" and (is_org_name(name) or is_archive_name(name)) then
        if visit(path) == false then return end
      end
    end
  end
end

local function scan(pause, problem)
  local found, count = {}, 0
  local function add(path, kind)
    if found[path] then return end
    if count == MAX_FILES then
      problem(path, ("only the first %d files are listed"):format(MAX_FILES))
      return false
    end
    found[path], count = kind, count + 1
  end
  for _, place in ipairs(listed_places()) do
    local entry, kind, top = place.entry, place.kind, place.top
    local stat = top and uv.fs_stat(top)
    if not stat then
      if kind == "files" then problem(entry.text, ABSENT) end
    elseif stat.type == "directory" then
      walk(top, depth_of(entry), function(path) if lists(place, path) then return add(path, kind) end end, pause, problem)
    elseif lists(place, top) then
      add(top, kind)
    end
  end
  return found
end

local function reload(entry)
  local buf = entry.buf and api.nvim_buf_is_loaded(entry.buf) and entry.buf or nil
  local kind = kind_of(entry.path) or buf and "open"
  if kind then load(entry.path, buf, kind) else store_entry(entry.path, nil) end
end

local function refresh(pause)
  forget_paths()
  store.failure = nil
  local problems = {}
  local function problem(path, message) problems[#problems + 1] = { path = path, message = message } end
  sync_buffers(pause)
  local found = scan(pause, problem)
  local order = vim.tbl_keys(found)
  table.sort(order)
  store.total, store.done = #order, 0
  for _, path in ipairs(order) do
    pause()
    local entry = store.entries[path]
    if not entry then
      load(path, nil, found[path])
    elseif not is_current(entry) then
      reload(entry)
    elseif not entry.buf then
      entry.kind = found[path]
    end
    store.done = store.done + 1
  end
  for _, entry in ipairs(vim.tbl_values(store.entries)) do
    pause()
    if not found[entry.path] and (not is_current(entry) or not entry.buf and not kind_of(entry.path)) then reload(entry) end
  end
  sync_buffers(pause)
  while next(store.changed) do
    local path = next(store.changed)
    reload(store.entries[path] or { path = path })
    pause()
  end
  for _, entry in ipairs(vim.tbl_values(store.entries)) do
    pause()
    if entry.problem then problem(entry.path, entry.problem) end
    if entry.outline then
      address.ids(entry.outline)
      links.prepare(entry.outline, pause)
    end
  end
  store.problems, store.complete = problems, true
end

local function report(err) vim.schedule(function() messages.show(tostring(err), vim.log.levels.ERROR) end) end

local start

local function finish(run, err)
  running = nil
  if run.next then start(run.next) end
  if err then
    err = tostring(err)
    store.complete, store.problems, store.failure = false, { { path = "", message = err } }, err:match("[^\n]*")
  end
  for _, callback in ipairs(run.callbacks) do
    local ok, problem = xpcall(callback, debug.traceback, M.status())
    if not ok then report(problem) end
  end
  local ok, problem = pcall(api.nvim_exec_autocmds, "User", { pattern = "StrapsOrgIndexed", modeline = false, data = M.status() })
  if not ok then report(problem) end
end

local function step(run)
  if run.generation ~= config.generation() then
    running = nil
    start(vim.list_extend(run.callbacks, run.next or {}))
    return
  end
  run.begun, run.slice = true, uv.hrtime()
  local ok, err = coroutine.resume(run.thread)
  if not ok then return finish(run, debug.traceback(run.thread, err)) end
  if coroutine.status(run.thread) == "dead" then return finish(run) end
  vim.defer_fn(function() step(run) end, PAUSE)
end

start = function(callbacks)
  local run = { callbacks = callbacks, generation = config.generation() }
  run.thread = coroutine.create(function()
    refresh(function() if uv.hrtime() - run.slice > SLICE then coroutine.yield() end end)
  end)
  running = run
  vim.defer_fn(function() step(run) end, PAUSE)
end

function M.refresh(on_done)
  on_done = on_done or function() end
  if not running then
    start({ on_done })
  elseif not running.begun then
    table.insert(running.callbacks, on_done)
  else
    running.next = running.next or {}
    table.insert(running.next, on_done)
  end
end

function M.status()
  if store.generation ~= config.generation() then reset() end
  local complete = store.complete == true
  return { loading = running ~= nil, complete = complete, done = store.done or 0, total = store.total or 0, problems = store.problems,
    failure = store.failure }
end

function M.wait()
  if not M.status().complete then
    if not running then M.refresh() end
    vim.wait(WAIT, function() return store.complete == true or running == nil end, 5)
  end
  return store.complete == true
end

function M.unread()
  if M.wait() then return nil end
  if store.failure then return "the Org files could not be read: " .. store.failure end
  return "not all Org files are read yet. Try again in a moment"
end

local function not_read(list)
  if #list == 0 then return nil end
  local more = #list > 1 and (", and %d more"):format(#list - 1) or ""
  return ("Not read: %s (%s)%s"):format(vim.fn.fnamemodify(list[1].path, ":~"), list[1].message, more)
end

function M.nothing(text)
  local problems = not_read(store.problems)
  return problems and text .. ". " .. problems or text
end

function M.unreadable(path)
  return store.complete and not_read(vim.tbl_filter(function(each)
    return each.message ~= ABSENT and (not path or path == each.path or vim.startswith(path, each.path .. "/"))
  end, store.problems)) or nil
end

function M.is_listed(path) return kind_of(resolve_name(path) or path) ~= nil end

function M.entries(kind)
  sync()
  local out = {}
  for _, entry in pairs(store.entries) do
    if entry.outline and (not kind or entry.kind == kind) then out[#out + 1] = entry end
  end
  table.sort(out, function(a, b) return a.path < b.path end)
  return out
end

function M.get(path)
  sync()
  local entry = store.entries[paths.resolve(path) or ""]
  return entry and entry.outline and entry or nil
end

local function id_places()
  if store.ids_version ~= store.version then
    store.ids, store.ids_version = {}, store.version
    for _, entry in ipairs(M.entries()) do
      for id, headings in pairs(address.ids(entry.outline)) do
        store.ids[id] = store.ids[id] or {}
        for _, heading in ipairs(headings) do
          table.insert(store.ids[id], { path = entry.path, entry = entry, heading = heading or nil })
        end
      end
    end
  end
  return store.ids
end

function M.find_id(id)
  sync()
  return vim.list_slice(id_places()[id] or {})
end

function M.holders(ids, except)
  sync()
  local out = {}
  for path, entry in pairs(store.entries) do
    local known = entry.outline and entry.buf ~= except and address.ids(entry.outline)
    for id in pairs(known or {}) do
      local outline = ids[id] and (M.fresh(path) or {}).outline
      local headings = outline and address.ids(outline)[id]
      if headings then out[#out + 1] = { id = id, outline = outline, headings = headings } end
    end
  end
  return out
end

local function place_in(path, target, within)
  local entry = store.entries[path]
  if not entry or not entry.outline then return { path = path, unknown = (target.search or target.line) and true or nil } end
  if target.line then
    local row = math.max(0, math.min(target.line, #entry.outline.lines) - 1)
    return { path = path, entry = entry, row = row, heading = parse.at(entry.outline, row) }
  end
  if not target.search then return { path = path, entry = entry, row = within and within.row, heading = within } end
  local found = links.find(entry.outline, target.search, within)
  if not found then return { path = path, entry = entry, missing = true } end
  return { path = path, entry = entry, row = found.row, heading = found.heading }
end

local function resolve(link, entry)
  local target = links.destination(link)
  if not target then return nil end
  if target.id then
    local places = id_places()[target.id]
    if not places then return { missing = true } end
    local chosen = places[1]
    for _, place in ipairs(places) do
      if place.path == entry.path then
        chosen = place
        break
      end
    end
    return place_in(chosen.path, target, chosen.heading)
  end
  if not target.file then return place_in(entry.path, target) end
  local name = target.file
  if not name:find("^/") and not name:find("^~/") and name ~= "~" then name = vim.fs.dirname(entry.path) .. "/" .. name end
  local path = resolve_name(name)
  return path and place_in(path, target) or { missing = true }
end

function M.resolve(link, entry)
  sync()
  return resolve(link, entry)
end

function M.backlinks(path, row)
  local out = {}
  path = paths.resolve(path) or path
  for _, entry in ipairs(M.entries()) do
    for _, link in ipairs(links.read(entry.outline).links) do
      local target = resolve(link, entry)
      if target and target.path == path and (not row or target.heading and target.heading.row == row) then
        out[#out + 1] = { path = entry.path, entry = entry, link = link, target = target }
      end
    end
  end
  return out
end

function M.setup()
  local group = api.nvim_create_augroup("StrapsOrgIndex", {})
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgChanged", callback = function(event) touch(event.data.path) end })
  api.nvim_create_autocmd({ "BufWritePost", "FileWritePost", "FileAppendPost", "BufFilePost" }, {
    group = group,
    callback = function(event) touch(vim.fn.fnamemodify(event.match, ":p")) end,
  })
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgIndexed", callback = function()
    local clock = require("straps-org.clock")
    if #clock.running() > 0 then clock.watch() end
  end })
end

M.setup()

return M
