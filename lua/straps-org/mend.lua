local look = require("straps-org.look")
local records = require("straps-org.records")

local function later(name)
  return setmetatable({}, { __index = function(_, key) return require("straps-org." .. name)[key] end })
end

local address, cinch, draw = later("address"), later("cinch"), later("draw")
local index, parse, view = later("index"), later("parse"), later("view")

local M = {}
local failures, phases, version = {}, {}, 0

local function set(id, now)
  if failures[id] == now then return end
  failures[id], version = now, version + 1
end

local function traits(outline, heading)
  return { agent = parse.property(parse.properties(outline, heading), "AGENT"), closed = parse.planning(outline, heading).closed }
end

function M.version() return version end

function M.any() return next(failures) ~= nil end

function M.clear() failures, phases, version = {}, {}, version + 1 end

function M.is_sewn(outline, heading, id)
  local seam = id and failures[id] and failures[id].seam
  if not seam or not heading.state or look.of(heading) ~= "done" then return false end
  local same = vim.tbl_filter(function(each)
    return each.state and look.of(each) == "done" and vim.deep_equal(traits(outline, each), seam)
  end, address.holders(outline, id))
  return #same == 1 and same[1] == heading
end

local function on_agent(session)
  local record = session and records.of_session(session)
  if not record then
    phases[session or false] = nil
    return
  end
  if record.phase == "failed" and phases[session] ~= "failed" then
    set(record.id, { id = record.id, name = record.name, file = record.file })
  end
  phases[session] = record.phase
end

local function outline_of(data)
  if data.buf and view.is_attached(data.buf) then return draw.parsed(data.buf).outline end
  local entry = data.path and index.fresh(data.path)
  return entry and entry.outline
end

local function on_state(data)
  if not data or not data.line or not M.any() then return end
  local outline = outline_of(data)
  local heading = outline and parse.at(outline, data.line - 1)
  if not heading or heading.row ~= data.line - 1 then return end
  local id = parse.property(parse.properties(outline, heading), "ID")
  local failure = id and failures[id]
  if not failure or not cinch.is_place(failure, data.path, outline, heading) then return end
  if data.repeated then return set(id, nil) end
  if not data.to or look.of({ state = data.to, done = data.done }) ~= "done" then return end
  set(id, vim.tbl_extend("force", failure, { seam = traits(outline, heading) }))
  if data.buf then draw.touch(data.buf, id) end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("StrapsOrgMend", { clear = true })
  for _, record in ipairs(records.all()) do on_agent(record.session) end
  local function on(pattern, callback)
    vim.api.nvim_create_autocmd("User", { group = group, pattern = pattern, callback = function(event) callback(event.data or {}) end })
  end
  on("StrapsOrgAgent", function(data) on_agent(data.session) end)
  on("StrapsOrgState", on_state)
end

return M
