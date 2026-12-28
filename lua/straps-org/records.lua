local M = {}

local FIELDS = {
  session = true, file = true, id = true, name = true, limits = true, before = true, usage = true, phase = true, last_state = true,
  has_ended = true, is_busy = true, started = true, finished = true, clock_start = true, reason = true,
  leaves = true, moved_to = true, is_fixed = true,
}

local open, closed, earlier = {}, {}, {}

local function check_fields(fields)
  for name in pairs(fields) do assert(FIELDS[name], "straps-org: a record has no field " .. tostring(name)) end
end

local function announce(record)
  vim.api.nvim_exec_autocmds("User", { pattern = "StrapsOrgAgent", modeline = false,
    data = { id = record.id, session = record.session } })
end

function M.all()
  local out = vim.tbl_values(open)
  table.sort(out, function(a, b) return a.session < b.session end)
  return out
end

function M.by_id()
  local out = {}
  for _, record in ipairs(M.all()) do out[record.id] = record end
  return out
end

function M.of_session(session) return open[session] end

function M.of_id(id)
  return vim.iter(M.all()):find(function(record) return record.id == id end)
end

function M.is_closed(session) return closed[session] == true end

function M.allow_without(session) closed[session] = true end

function M.open(record)
  check_fields(record)
  assert(type(record.session) == "number" and type(record.id) == "string", "straps-org: a record has a session and an ID")
  local replaced = {}
  for _, each in ipairs(M.all()) do
    if each.session == record.session or each.id == record.id then
      if each.is_busy then
        return nil, each.id == record.id and "an agent works on this heading already" or "this session works on another heading"
      end
      replaced[#replaced + 1] = each
    end
  end
  earlier[record.session] = { records = replaced, mark = closed[record.session] }
  for _, each in ipairs(replaced) do open[each.session], closed[each.session] = nil, true end
  open[record.session], closed[record.session] = record, nil
  for _, each in ipairs(replaced) do if each.id ~= record.id then announce(each) end end
  announce(record)
  return true
end

function M.change(session, fields)
  check_fields(fields)
  local record = assert(open[session], "straps-org: this session has no record")
  assert(fields.session == nil and fields.id == nil, "straps-org: the session and the ID of a record do not change")
  for name, value in pairs(fields) do
    if value == vim.NIL then record[name] = nil else record[name] = value end
  end
  announce(record)
end

function M.close(session)
  local record = open[session]
  if not record then return end
  open[session], closed[session], earlier[session] = nil, true, nil
  announce(record)
end

function M.undo(session)
  local record, before = open[session], earlier[session]
  if not (record and before) then return end
  open[session], earlier[session], closed[session] = nil, nil, before.mark
  local restored = {}
  for _, each in ipairs(before.records) do
    if not open[each.session] and not M.of_id(each.id) then
      open[each.session], closed[each.session] = each, nil
      restored[#restored + 1] = each
    elseif not open[each.session] then
      closed[each.session] = true
    end
  end
  announce(record)
  for _, each in ipairs(restored) do if each.id ~= record.id then announce(each) end end
end

return M
