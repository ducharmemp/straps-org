local address = require("straps-org.address")
local config = require("straps-org.config")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")

local M = {}
local api = vim.api

local BY_HAND = { [api.nvim_put] = true, [api.nvim_exec2] = true, [api.nvim_command] = true, [api.nvim_cmd] = true }

local watched = {}

local function last_change(buf) return vim.fn.undotree(buf).seq_last end

local function follow(state, first, last, stop)
  if first >= state.stop then return false end
  local by, is_inside, is_gone = stop - last, false, false
  state.stop = math.max(state.stop, last) + by
  for _, part in ipairs(state.parts) do
    if last > first and first >= part.first and last <= part.stop or first > part.first and last < part.stop then
      part.stop, is_inside = part.stop + by, true
    elseif last <= part.first then
      part.first, part.stop = part.first + by, part.stop + by
    elseif first < part.stop then
      if first <= part.first then part.first = stop else part.stop = first end
      if last < part.stop then part.stop = part.stop + by end
    end
    is_gone = is_gone or part.stop <= part.first
  end
  if is_gone then state.parts = vim.tbl_filter(function(part) return part.stop > part.first end, state.parts) end
  return is_inside
end

local function number_of_change(state)
  if api.nvim_get_current_buf() ~= state.buf then
    state.highest = nil
    return nil
  end
  local number, highest = vim.fn.changenr(), state.highest or last_change(state.buf)
  state.highest = math.max(number, highest)
  return number >= highest and number or nil
end

local function changed(state, first, last, stop)
  local number = number_of_change(state)
  if #state.parts == 0 and stop <= last then return end
  local caller = debug.getinfo(3, "f")
  local is_streamed = caller ~= nil and caller.func == api.nvim_put
  if stop == last and not is_streamed then return end
  if state.is_kept then
    state.parts = vim.tbl_filter(function(part) return not part.is_done or caller and part.number == number end, state.parts)
    state.is_kept = #state.parts > 0
  end
  if follow(state, first, last, stop) then
    state.is_new = state.is_new or is_streamed
    return
  end
  if stop <= last or last - first > 1 or caller and not BY_HAND[caller.func] then return end
  if not number then return end
  state.is_new, state.stop = true, math.max(state.stop, stop)
  table.insert(state.parts, { first = first, stop = stop, shares_lines = last > first, number = number, is_streamed = is_streamed,
    is_users = vim.fn.line("'[") == first + 1,
    given = {} })
end

local function is_inserted(part, row)
  if row < part.first or row >= part.stop then return false end
  return not part.shares_lines or row > part.first and row < part.stop - 1
end

local function agent_writes()
  local sessions = package.loaded["straps-org.sessions"]
  return sessions ~= nil and sessions.writer() ~= nil
end

local function taken(buf, state)
  local parts, line = state.parts, vim.fn.line("'[") - 1
  state.parts, state.is_new = vim.tbl_filter(function(part) return part.is_streamed end, parts), false
  for _, part in ipairs(state.parts) do part.is_done = true end
  state.is_kept = #state.parts > 0
  if not state.is_kept then state.stop = 0 end
  if not config.options().copy_ids or vim.bo[buf].filetype ~= "org" or agent_writes() then return {} end
  local is_inserting = api.nvim_get_mode().mode:find("^[iR]") ~= nil
  local function is_users(part) return is_inserting or part.is_streamed or part.is_users or line >= part.first and line < part.stop end
  local now = vim.fn.changenr()
  return vim.iter(parts):any(is_users) and vim.tbl_filter(function(part) return part.number <= now end, parts) or {}
end

local function leave_out(state)
  local first, stop = vim.fn.line("'[") - 1, vim.fn.line("']")
  state.parts = vim.tbl_filter(function(part) return part.first ~= first or part.stop ~= stop end, state.parts)
end

local function has_id(buf, part)
  for _, line in ipairs(api.nvim_buf_get_lines(buf, part.first, part.stop, false)) do
    if line:find("^[ \t]*:[Ii][Dd]:[ \t]") then return true end
  end
  return false
end

local function property_of(outline, heading, name)
  local found
  for _, each in ipairs(parse.properties(outline, heading).properties) do
    if each.name:upper() == name and each.value ~= "" then found = each end
  end
  return found
end

local function inserted_ids(outline, parts)
  local out = {}
  local function look(heading, first, stop)
    for _, part in ipairs(parts) do
      if first < part.stop and stop > part.first then
        local id = property_of(outline, heading, "ID")
        if id and is_inserted(part, id.row) then out[#out + 1] = { id = id.value, at = id, heading = heading, part = part } end
      end
    end
  end
  look(nil, 0, outline.preamble.section_end)
  for _, heading in ipairs(outline.headings) do look(heading, heading.row, heading.section_end) end
  return out
end

local function has_agent(outline, heading) return property_of(outline, heading or nil, "AGENT") ~= nil end

local function add_origin(origins, id, outline, headings)
  for _, heading in ipairs(headings) do
    origins[id] = origins[id] or { has_agent = false }
    origins[id].has_agent = origins[id].has_agent or has_agent(outline, heading)
  end
end

local function origins_of(buf, outline, inserted)
  local origins, wanted, is_copy = {}, {}, {}
  for _, each in ipairs(inserted) do wanted[each.id], is_copy[each.heading or outline] = true, true end
  local here = address.ids(outline)
  for id in pairs(wanted) do
    add_origin(origins, id, outline, vim.tbl_filter(function(heading) return not is_copy[heading or outline] end, here[id] or {}))
  end
  for _, place in ipairs(require("straps-org.index").holders(wanted, buf)) do
    add_origin(origins, place.id, place.outline, place.headings)
  end
  for _, other in ipairs(api.nvim_list_bufs()) do
    if other ~= buf and vim.b[other].straps_org_capture and api.nvim_buf_is_loaded(other) then
      local theirs = require("straps-org.draw").parsed(other).outline
      for id, headings in pairs(address.ids(theirs)) do if wanted[id] then add_origin(origins, id, theirs, headings) end end
    end
  end
  return origins
end

local function repeats(lines, part, period)
  if (part.stop - part.first) % period ~= 0 then return false end
  for row = part.first + 1, part.stop - period do if lines[row] ~= lines[row + period] then return false end end
  return true
end

local function period_of(outline, inserted, part)
  local one
  for _, each in ipairs(part.is_streamed and {} or inserted) do
    if each.part == part then
      one = one or each
      local period = each.id == one.id and each.at.row - one.at.row or 0
      if period > 0 and repeats(outline.lines, part, period) then return period end
    end
  end
end

local function number_of(part, row) return part.period and math.floor((row - part.first) / part.period) or 0 end

local function rename(outline, inserted, origins)
  local seen, copies, periods = {}, {}, {}
  for _, each in ipairs(inserted) do
    local part = each.part
    if not periods[part] then
      periods[part] = true
      part.period = period_of(outline, inserted, part)
    end
    local number, origin = number_of(part, each.at.row), origins[each.id]
    local given = part.given[number] or {}
    part.given[number] = given
    if origin or seen[each.id] then
      each.new = address.new_id()
      part.has_new, given[each.id] = true, given[each.id] == nil and each.new
      each.origin = origin or seen[each.id]
      copies[#copies + 1] = each
    else
      given[each.id] = (given[each.id] or each.id) == each.id and each.id
      seen[each.id] = { has_agent = has_agent(outline, each.heading) }
    end
  end
  return copies
end

local function references(outline, part, add)
  local literal = {}
  local function is_literal(row)
    local heading = parse.at(outline, row) or outline
    literal[heading] = literal[heading] or parse.literal_rows(outline, row)
    return literal[heading][row + 1]
  end
  local function given_at(row) return is_inserted(part, row) and part.given[number_of(part, row)] end
  local function replace(row, first, word, new)
    if new and new ~= word then add(row, first - 1, first - 1 + #word, new) end
  end
  for row = part.first, part.stop - 1 do
    local line, given = outline.lines[row + 1], given_at(row)
    if given and line:find("id:", 1, true) and not is_literal(row) then
      for first, word in line:gmatch("%f[%w]id:()([^%s%[%]<>]+)") do
        word = word:match("^(.-)::") or word
        if given[word] == nil then word = word:gsub("[%p]+$", "") end
        replace(row, first, word, given[word])
      end
    end
  end
  for _, heading in ipairs(outline.headings) do
    local is_near = heading.row < part.stop and heading.section_end > part.first
    for _, each in ipairs(is_near and parse.properties(outline, heading).properties or {}) do
      local given = each.name:upper():gsub("%+$", "") == "DEPENDS" and given_at(each.row)
      for first, word in (given and each.value or ""):gmatch("()([^%s,]+)") do replace(each.row, each.first + first, word, given[word]) end
    end
  end
end

local function has_run(id)
  local records = package.loaded["straps-org.records"]
  return records ~= nil and records.of_id(id) ~= nil
end

local function changed_line(line, edits)
  table.sort(edits, function(a, b) return a.first > b.first end)
  for _, edit in ipairs(edits) do line = line:sub(1, edit.first) .. edit.text .. line:sub(edit.last + 1) end
  return line
end

local function rewritten(outline, part, copies)
  local edits, left_out, first, last = {}, {}, math.huge, 0
  local function touch(row) first, last = math.min(first, row), math.max(last, row) end
  local function add(row, from, to, text)
    touch(row)
    edits[row] = edits[row] or {}
    table.insert(edits[row], { first = from, last = to, text = text })
  end
  for _, each in ipairs(copies) do
    add(each.at.row, each.at.first, each.at.last, each.new)
    local agent = property_of(outline, each.heading, "AGENT")
    if agent and is_inserted(part, agent.row) and (each.origin.has_agent or has_run(each.id)) then
      touch(agent.row)
      left_out[agent.row] = true
    end
  end
  references(outline, part, add)
  if last < first then return nil end
  local lines = {}
  for row = first, last do
    local line = outline.lines[row + 1]
    if not left_out[row] then lines[#lines + 1] = edits[row] and changed_line(line, edits[row]) or line end
  end
  return { first = first, last = last, lines = lines, left_out = left_out }
end

local function write_part(buf, new)
  local stop = vim.fn.getpos("']")
  for row in pairs(new.left_out) do if row < stop[2] then stop[2] = stop[2] - 1 end end
  pcall(vim.cmd, "undojoin")
  api.nvim_buf_set_lines(buf, new.first, new.last + 1, true, new.lines)
  if next(new.left_out) then vim.fn.setpos("']", stop) end
end

local function write(buf, outline, parts, copies)
  table.sort(parts, function(a, b) return a.first > b.first end)
  for _, part in ipairs(parts) do
    local new = rewritten(outline, part, vim.tbl_filter(function(each) return each.part == part end, copies))
    if new then write_part(buf, new) end
  end
end

function M.tell(count)
  if count == 0 then return end
  messages.show(count == 1 and "Org: 1 copy has a new ID" or ("Org: %d copies have new IDs"):format(count), vim.log.levels.INFO)
end

function M.renewed(lines)
  if not config.options().copy_ids then return lines, 0 end
  local outline, part = parse.outline(lines, config.for_lines(lines)), { first = 0, stop = #lines, given = {} }
  local inserted = inserted_ids(outline, { part })
  if #inserted == 0 then return lines, 0 end
  local copies = rename(outline, inserted, origins_of(nil, outline, inserted))
  local new = rewritten(outline, part, copies)
  if not new then return lines, 0 end
  local out = vim.list_extend(vim.list_slice(lines, 1, new.first), new.lines)
  return vim.list_extend(out, lines, new.last + 2), #copies, new.left_out
end

function M.renewed_text(text, cursor)
  local lines = vim.split(text, "\n", { plain = true })
  local new, count, left_out = M.renewed(lines)
  if count == 0 then return text, cursor, 0 end
  if cursor then
    local before = vim.split(text:sub(1, cursor), "\n", { plain = true })
    local row, col = #before, #before[#before]
    local old, at = lines[row], row
    for each in pairs(left_out) do if each < row then at = at - 1 end end
    local line = new[at] or ""
    if line:sub(1, col) ~= old:sub(1, col) then col = math.max(0, #line - #old + col) end
    cursor = #table.concat(vim.list_slice(new, 1, at - 1), "\n") + (at > 1 and 1 or 0) + col
  end
  return table.concat(new, "\n"), cursor, count
end

local function give_ids(buf, state)
  if not state.is_new then return end
  local parts = vim.tbl_filter(function(part) return has_id(buf, part) end, taken(buf, state))
  if #parts == 0 then return end
  local outline = require("straps-org.draw").parsed(buf).outline
  local inserted = inserted_ids(outline, parts)
  if #inserted == 0 then return end
  local copies = rename(outline, inserted, origins_of(buf, outline, inserted))
  write(buf, outline, vim.tbl_filter(function(part) return part.has_new end, parts), copies)
  M.tell(#copies)
end

function M.attach(buf)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  if watched[buf] then return end
  local state = { buf = buf, parts = {}, stop = 0 }
  local group = api.nvim_create_augroup("StrapsOrgCopies" .. buf, { clear = true })
  local function forget() state.parts, state.stop, state.is_new, state.is_kept = {}, 0, false, false end
  watched[buf] = api.nvim_buf_attach(buf, false, {
    on_lines = function(_, _, _, first, last, stop) changed(state, first, last, stop) end,
    on_reload = forget,
    on_detach = function()
      watched[buf] = nil
      pcall(api.nvim_del_augroup_by_id, group)
    end,
  }) or nil
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, { group = group, buffer = buf,
    callback = function() give_ids(buf, state) end })
  api.nvim_create_autocmd("BufWritePre", { group = group, buffer = buf, callback = function()
    local ok, problem = pcall(give_ids, buf, state)
    if not ok then messages.show("Org: the copies have no new IDs: " .. tostring(problem)) end
  end })
  api.nvim_create_autocmd({ "FileReadPost", "FilterReadPost", "ShellFilterPost" }, { group = group,
    callback = function() if api.nvim_get_current_buf() == buf then leave_out(state) end end })
end

return M
