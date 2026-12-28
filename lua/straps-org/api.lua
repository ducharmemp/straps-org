local address = require("straps-org.address")
local config = require("straps-org.config")
local date = require("straps-org.date")
local edit = require("straps-org.edit")
local index = require("straps-org.index")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local query = require("straps-org.query")

local M = { version = 1 }
local api, fn = vim.api, vim.fn

local Heading, File = {}, {}

local function permit(path, reason, done) done(fn.confirm(("%s is protected (%s). Edit it?"):format(path, reason), "&Yes\n&No", 2) == 1) end

local function send(path, request)
  local result
  local usual = { actor = { kind = "user" }, origin = "agenda", program = true, file = path, permit = permit }
  edit.apply(vim.tbl_extend("force", usual, request), function(answer) result = answer end)
  if not result then return nil, "no answer was given" end
  if not result.ok then return nil, result.message or result.reason end
  return result
end

local function made(entry, heading)
  if not heading then return nil end
  return setmetatable({ path = entry.path, address = address.of(entry.outline, heading), entry = entry, heading = heading,
    record = query.of_entry(entry)[heading.index] }, Heading)
end

local READ = {
  title = function(self) return self.record.title end,
  state = function(self) return self.heading.state end,
  done = function(self) return self.heading.done == true end,
  level = function(self) return self.heading.level end,
  line = function(self) return self.heading.row + 1 end,
  priority = function(self) return self.heading.priority end,
  tags = function(self) return vim.list_slice(self.heading.tags) end,
  all_tags = function(self) return vim.list_slice(self.record.tags) end,
  category = function(self) return self.record.category end,
  archived = function(self) return self.record.archived end,
  commented = function(self) return self.record.commented end,
  planning = function(self)
    local out = {}
    for name, value in pairs(self.record.planning) do if value then out[name] = date.format(value) end end
    return out
  end,
  properties = function(self)
    local out = {}
    for _, each in ipairs(parse.properties(self.entry.outline, self.heading).properties) do
      local name = each.name:upper():gsub("%+$", "")
      out[name] = parse.property(parse.properties(self.entry.outline, self.heading), name)
    end
    return out
  end,
  parent = function(self) return made(self.entry, self.heading.parent) end,
  children = function(self)
    local out = {}
    for _, heading in ipairs(self.entry.outline.headings) do if heading.parent == self.heading then out[#out + 1] = made(self.entry,
      heading) end end
    return out
  end,
  file = function(self) return M.file(self.path) end,
}

function Heading.__index(self, name)
  if READ[name] then return READ[name](self) end
  return Heading[name]
end

function Heading.__newindex(_, name) error(("a heading changes with heading:set({ %s = … })"):format(tostring(name)), 2) end

function Heading:reload()
  if self.gone then return nil, "the heading was moved or deleted. Look it up again" end
  local entry = index.fresh(self.path)
  if not entry then return nil, self.path .. " is not a known Org file" end
  local ok, heading = address.find(entry.outline, self.address)
  if not ok then return nil, heading.message end
  local new = made(entry, heading)
  for _, name in ipairs({ "address", "entry", "heading", "record" }) do rawset(self, name, rawget(new, name)) end
  return self
end

local function change(self, operation, transfer)
  local ok, problem = self:reload()
  if not ok then return nil, problem end
  operation.at, operation.revisions = self.address, address.revisions(self.entry.outline, self.heading)
  local result, refused = send(self.path, transfer and { transfer = operation } or { operations = { operation } })
  if not result then return nil, refused end
  return result
end

local function changed(self, operation)
  local result, problem = change(self, operation)
  if not result then return nil, problem end
  rawset(self, "address", result.results[1].address)
  local ok, gone = self:reload()
  return ok, gone or not result.saved and result.message or nil
end

function Heading:text() return vim.list_slice(self.entry.outline.lines, self.heading.row + 1, self.heading.subtree_end) end

function Heading:body() return require("straps-org.structure").body(self.entry.outline, self.heading) end

function Heading:property(name) return (parse.property(parse.properties(self.entry.outline, self.heading), name)) end

local PLANNED = { deadline = "due date", scheduled = "start", closed = "end" }

local function read_date(text)
  local found = date.at(text, 0)
  if found then return found.last == #text and found or nil end
  local written = require("straps-org.when").read(text, os.date("*t"))
  return written and date.at(written, 0)
end

function Heading:set(fields)
  if type(fields) ~= "table" then return nil, "set needs a table of fields" end
  if fields.properties ~= nil and type(fields.properties) ~= "table" then return nil, "properties is a table" end
  local operation = { op = "set" }
  for name, value in pairs(fields) do
    if PLANNED[name] then
      operation.planning = operation.planning or {}
      local found = type(value) == "string" and read_date(vim.trim(value))
      if value and not found then return nil, ("the %s %s cannot be read"):format(PLANNED[name], tostring(value)) end
      if found then found.active = name ~= "closed" end
      operation.planning[name] = found and date.format(found) or false
    elseif name == "properties" then
      operation.properties = {}
      for key, text in vim.spairs(value) do table.insert(operation.properties, { name = key, value = text }) end
    else
      operation[name] = value
    end
  end
  return changed(self, operation)
end

function Heading:set_property(name, value) return self:set({ properties = { [name] = value or false } }) end

function Heading:set_body(lines) return changed(self, { op = "body", lines = type(lines) == "string"
  and vim.split(lines, "\n", { plain = true }) or lines }) end

function Heading:add_note(text) return changed(self, { op = "note", text = text }) end

function Heading:clock_in()
  local clock = require("straps-org.clock")
  local ok, problem = self:reload()
  if not ok then return nil, problem end
  if clock.start_of(self.entry.outline, self.heading) then return nil, "the clock is already running here" end
  require("straps-org.actions").run_at({ path = self.path, address = self.address, win = api.nvim_get_current_win() }, "clock_in")
  ok, problem = self:reload()
  if not ok then return nil, problem end
  if not clock.start_of(self.entry.outline, self.heading) then return nil, "the clock was not started" end
  return self
end

function Heading:clock_out(note)
  local result, problem = change(self, { op = "clock_out", text = note })
  if not result then return nil, problem end
  rawset(self, "address", result.results[1].address)
  local ok, gone = self:reload()
  if ok then require("straps-org.clock").announce({ path = self.path, heading = self.heading }) end
  return ok, gone
end

function Heading:shift(delta, whole) return changed(self, { op = "shift", delta = delta, whole = whole ~= false }) end

function Heading:insert(lines, place)
  if type(lines) == "string" then lines = vim.split(lines, "\n", { plain = true }) end
  local result, problem = change(self, { op = "insert", lines = lines, place = place or "last" })
  if not result then return nil, problem end
  return M.find({ path = self.path, address = result.results[1].address })
end

function Heading:ensure_id()
  local ok, problem = self:reload()
  if not ok then return nil, problem end
  local id = self:property("ID")
  if id and id ~= "" then return id end
  id = address.new_id()
  ok, problem = self:set_property("ID", id)
  return ok and id or nil, problem
end

function Heading:link(from) return require("straps-org.follow").link_to(self.entry, self.heading, from and paths.resolve(from) or "") end

function Heading:leave(operation, transfer)
  local result, problem = change(self, operation, transfer)
  if not result then return false, problem end
  rawset(self, "gone", true)
  return true, not result.saved and result.message or nil
end

function Heading:refile(target)
  local operation = { op = "refile" }
  if type(target) == "string" then target = { path = target } end
  if getmetatable(target) == Heading then
    local ok, problem = target:reload()
    if not ok then return nil, problem end
    operation.to = target.address
  end
  if type(target) ~= "table" or type(target.path) ~= "string" then return nil, "refile needs a heading or the path of a file" end
  operation.file = target.path
  return self:leave(operation, true)
end

function Heading:archive()
  return self:leave({ op = "archive" }, true)
end

function Heading:delete()
  return self:leave({ op = "delete" })
end

function Heading:open() return require("straps-org.jump").to(self.path, self.address) end

function File.__index(self, name)
  if name == "headings" then return vim.tbl_map(function(heading) return made(self.entry, heading) end, self.entry.outline.headings) end
  if name == "lines" then return vim.list_slice(self.entry.outline.lines) end
  if name == "states" then return vim.tbl_keys(self.entry.settings.states) end
  return File[name]
end

function File:at(line) return made(self.entry, parse.at(self.entry.outline, line - 1)) end

function File:insert(lines, place)
  if type(lines) == "string" then lines = vim.split(lines, "\n", { plain = true }) end
  local result, problem = send(self.path,
    { operations = { { op = "insert", at = { preamble = true }, lines = lines, place = place or "last" } } })
  if not result then return nil, problem end
  self.entry = index.fresh(self.path) or self.entry
  return M.find({ path = self.path, address = result.results[1].address })
end

local function with(value, message)
  if message then return value, message end
  return value
end

local function entry_at(path)
  path = vim.fs.normalize(path)
  local entry = index.fresh(path)
  if entry then return entry end
  local unread = index.unread()
  return index.fresh(path), unread or index.unreadable(paths.resolve(path) or path)
end

function M.file(path)
  if type(path) ~= "string" then return nil, "file needs a path" end
  local entry, unread = entry_at(path)
  if not entry then return with(nil, unread) end
  return setmetatable({ path = entry.path, entry = entry }, File)
end

function M.files()
  local unread = index.unread()
  return with(vim.tbl_map(function(entry) return setmetatable({ path = entry.path, entry = entry }, File) end, index.entries()), unread)
end

function M.current()
  if vim.bo.filetype == "straps-org-agenda" then
    local place = require("straps-org.agenda").place_here()
    return place and M.find(place)
  end
  local file = vim.bo.filetype == "org" and M.file(api.nvim_buf_get_name(0))
  return file and file:at(api.nvim_win_get_cursor(0)[1]) or nil
end

function M.find(place)
  if type(place) == "string" then
    local unread, found = index.unread(), index.find_id(place)[1]
    if not found then return with(nil, unread or index.unreadable()) end
    return made(found.entry, found.heading)
  end
  if type(place) ~= "table" or type(place.path) ~= "string" or not (place.address or place.id or place.title) then return nil end
  local entry, unread = entry_at(place.path)
  if not entry then return with(nil, unread) end
  local ok, heading = address.find(entry.outline, place.address or place.id and { id = place.id } or { path = type(place.title) == "table"
    and place.title or { place.title } })
  return ok and made(entry, heading) or nil
end

function M.search(match, options)
  if type(match) ~= "string" then return nil, "search needs a text" end
  local unread = index.unread()
  local ok, test, problem = pcall(query.match, match)
  if not ok then error(test, 0) end
  if not test then return nil, type(problem) == "table" and problem.message or problem end
  local out = {}
  for _, record in ipairs(query.records(options or {})) do
    if test(record) then out[#out + 1] = made(index.get(record.path), record.heading) end
  end
  return with(out, unread)
end

function M.on(name, run)
  local known = { changed = "Changed", state = "State", level = "Level", note = "Note", clock = "Clock", captured = "Captured",
    reminder = "Reminder", indexed = "Indexed" }
  if not known[name] then error("there is no event " .. tostring(name) .. ". The events are " .. table.concat(fn.sort(vim.tbl_keys(known)),
    ", "), 2) end
  return api.nvim_create_autocmd("User", { pattern = "StrapsOrg" .. known[name], callback = function(event) run(event.data) end })
end

function M.agenda(view) require("straps-org.agenda").open(view or { parts = { { type = "agenda" } } }) end

function M.capture(key, options) require("straps-org.capture").start(key, options) end

function M.export(path, format)
  local entry, unread = entry_at(path)
  if not entry then return nil, unread or path .. " is not a known Org file" end
  local ok, text = pcall(require("straps-org.export").text, entry.outline.lines, entry.path, format)
  if ok then return text end
  return nil, type(text) == "table" and text.message or tostring(text)
end

function M.options() return vim.deepcopy(config.options()) end

return M
