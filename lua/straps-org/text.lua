local address = require("straps-org.address")

local M = {}

local function refuse(reason, message, more) error(vim.tbl_extend("force", { reason = reason, message = message }, more or {}), 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

local FIELDS = { hunks = true, baseline = true, revision = true }
local HUNK_FIELDS = { old = true, new = true, all = true, first = true, last = true }

local function whole(number) return type(number) == "number" and number % 1 == 0 end

local function occurrences(text, hunk, index)
  need(hunk.old ~= "", ("hunk %d has no text to replace"):format(index))
  local found, at = {}, 1
  while true do
    local first, last = text:find(hunk.old, at, true)
    if not first then break end
    found[#found + 1] = { first = first, last = last, new = hunk.new, index = index }
    at = (hunk.all and last or first) + 1
  end
  if #found == 0 then refuse("missing", ("the text of hunk %d is not in the file"):format(index)) end
  if #found > 1 and not hunk.all then
    refuse("ambiguous", ("the text of hunk %d is in the file %d times; give more of it, or all"):format(index, #found))
  end
  return found
end

local function line_starts(lines)
  local starts, at = {}, 1
  for index, line in ipairs(lines) do
    starts[index] = at
    at = at + #line + 1
  end
  starts[#lines + 1] = at
  return starts
end

local function line_range(text, starts, hunk, index, known)
  local first, last = hunk.first, hunk.last
  local inside = whole(first) and whole(last) and first >= 1 and last >= first - 1 and last < #starts and first <= #starts
  need(inside, ("hunk %d is not a range of lines in this file"):format(index))
  local from, to = starts[first], starts[last + 1] - 1
  local present = text:sub(from, to)
  local new = hunk.new
  if new ~= "" and new:sub(-1) ~= "\n" then new = new .. "\n" end
  if hunk.old then
    if hunk.old ~= present and hunk.old .. "\n" ~= present then
      refuse("stale", ("the lines of hunk %d hold other text"):format(index), { current = { file = { text = (present:gsub("\n$", "")) } } })
    end
  else
    need(known, ("hunk %d needs the old text, the revision of the file or a baseline"):format(index))
  end
  return { first = from, last = to, new = new, index = index }
end

local function check_hunk(hunk, index)
  need(type(hunk) == "table", "a hunk is a table")
  for name in pairs(hunk) do need(HUNK_FIELDS[name], "a hunk has no field " .. tostring(name)) end
  need(type(hunk.new) == "string", ("hunk %d has no new text"):format(index))
  need(hunk.old == nil or type(hunk.old) == "string", ("the old text of hunk %d is not text"):format(index))
  need(hunk.all == nil or type(hunk.all) == "boolean", "all is true or false")
  need((hunk.first == nil) == (hunk.last == nil), "a range has a first and a last line")
  need(hunk.old or hunk.first, ("hunk %d has neither old text nor lines"):format(index))
  need(not (hunk.all and hunk.first), "a range of lines cannot have all")
end

local function in_order(edits)
  table.sort(edits, function(a, b)
    if a.first ~= b.first then return a.first < b.first end
    if (a.last < a.first) ~= (b.last < b.first) then return a.last < a.first end
    return a.index < b.index
  end)
  return edits
end

local function replace(text, edits)
  local out, at = {}, 1
  for _, edit in ipairs(edits) do
    if edit.first < at then refuse("overlap", ("hunk %d changes text that another hunk changes"):format(edit.index)) end
    out[#out + 1] = text:sub(at, edit.first - 1)
    out[#out + 1] = edit.new
    at = edit.last + 1
  end
  out[#out + 1] = text:sub(at)
  return table.concat(out)
end

local function breaks(text) return select(2, text:gsub("\n", "")) end

local function line_at(starts, at)
  local low, high = 1, #starts - 1
  while low < high do
    local middle = math.ceil((low + high) / 2)
    if starts[middle] <= at then low = middle else high = middle - 1 end
  end
  return low
end

local function changed_lines(text, starts, edits)
  local out = {}
  for _, edit in ipairs(edits) do
    local last_line = #starts - 1
    local first = edit.first >= starts[#starts] and #starts or line_at(starts, edit.first)
    local stop = edit.last < edit.first and first or line_at(starts, edit.last) + 1
    local is_whole = edit.first == starts[first] and edit.last + 1 == starts[stop] and (edit.new == "" or edit.new:sub(-1) == "\n")
    if not is_whole and edit.last + 1 >= starts[stop] then stop = math.min(stop + 1, last_line + 1) end
    local by, before = breaks(edit.new) - breaks(text:sub(edit.first, edit.last)), out[#out]
    if before and first < before.stop then
      before.stop, before.by = math.max(before.stop, stop), before.by + by
    else
      out[#out + 1] = { first = first, stop = stop, by = by }
    end
  end
  return out
end

local function by_name(outline, first, stop)
  local out = {}
  for _, heading in ipairs(outline.headings) do
    if heading.row >= first and heading.row < stop then
      local name = heading.level .. " " .. address.title(heading)
      out[name] = out[name] == nil and heading.row
    end
  end
  return out
end

function M.rows(old, new, parts)
  local rows, by, at = {}, 0, 1
  for _, heading in ipairs(old.headings) do
    while parts[at] and parts[at].stop <= heading.row + 1 do
      by, at = by + parts[at].by, at + 1
    end
    local part = parts[at]
    if not part or heading.row + 1 < part.first then
      rows[heading.row] = heading.row + by
    else
      part.old = part.old or by_name(old, part.first - 1, part.stop - 1)
      part.new = part.new or by_name(new, part.first - 1 + by, part.stop - 1 + by + part.by)
      local name = heading.level .. " " .. address.title(heading)
      rows[heading.row] = part.old[name] and part.new[name] or nil
    end
  end
  return rows
end

function M.apply(outline, request)
  need(type(request) == "table" and type(request.hunks) == "table" and vim.islist(request.hunks), "a text request has a list of hunks")
  need(#request.hunks > 0, "a text request has at least one hunk")
  for name in pairs(request) do need(FIELDS[name], "a text request has no field " .. tostring(name)) end
  local text = #outline.lines > 0 and table.concat(outline.lines, "\n") .. "\n" or ""
  local known = false
  if request.baseline ~= nil then
    need(type(request.baseline) == "string", "the baseline is text")
    if request.baseline ~= table.concat(outline.lines, "\n") then
      refuse("stale", "the file changed since it was read", { current = { file = { text = table.concat(outline.lines, "\n") } } })
    end
    known = true
  end
  if request.revision ~= nil then
    local problem = address.check(outline, nil, { file = request.revision })
    if problem then error(problem, 0) end
    known = true
  end
  local starts, edits = line_starts(outline.lines), {}
  for index, hunk in ipairs(request.hunks) do
    check_hunk(hunk, index)
    if hunk.first then
      edits[#edits + 1] = line_range(text, starts, hunk, index, known)
    else
      vim.list_extend(edits, occurrences(text, hunk, index))
    end
  end
  local lines = vim.split(replace(text, in_order(edits)), "\n", { plain = true })
  if lines[#lines] == "" then lines[#lines] = nil end
  return lines, changed_lines(text, starts, edits)
end

function M.number(value)
  if value % 1 == 0 and math.abs(value) < 2 ^ 53 then return ("%.0f"):format(value + 0) end
  for digits = 1, 17 do
    local written = ("%." .. digits .. "g"):format(value)
    if tonumber(written) == value or digits == 17 then return written end
  end
end

return M
