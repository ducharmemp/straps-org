local calculate = require("straps-org.calculate")
local clock = require("straps-org.clock")
local config = require("straps-org.config")
local date = require("straps-org.date")
local decimal = require("straps-org.decimal")
local index = require("straps-org.index")
local parse = require("straps-org.parse")
local query = require("straps-org.query")
local tables = require("straps-org.table")

local M = {}
local MOST_PLAIN, MOST_DIGITS = decimal.DIGITS, 400

M.SPECIAL = {}
for _, name in ipairs({ "ITEM", "TODO", "PRIORITY", "TAGS", "ALLTAGS", "SCHEDULED", "DEADLINE", "CLOSED", "TIMESTAMP", "TIMESTAMP_IA",
  "CATEGORY", "FILE", "BLOCKED", "CLOCKSUM", "CLOCKSUM_T" }) do
  M.SPECIAL[name] = true
end

local function filled(text) return text and text:find("%S") and text or nil end

function M.read(text)
  local out, at = {}, 1
  while true do
    local from, stop, width, name = text:find("%%(%d*)([%w_\128-\255-]+)", at)
    if not from then break end
    local title, after = text:match("^%(([^)]*)%)()", stop + 1)
    stop = after or stop + 1
    local summary, last = text:match("^{([^}]*)}()", stop)
    at = last or stop
    local operator, format = summary, nil
    if summary and summary:find(";", 1, true) then operator, format = summary:match("^([^;]*);(.*)$") end
    if not filled(summary) then operator, format = nil, nil end
    out[#out + 1] = { name = name:upper(), written = name, title = filled(title) or name, width = tonumber(width),
      operator = operator, format = format }
  end
  return out
end

function M.write(list)
  local out = {}
  for index, column in ipairs(list) do
    local title = column.title ~= column.written and "(" .. column.title .. ")" or ""
    local summary = column.operator and "{" .. column.operator .. (column.format and ";" .. column.format or "") .. "}" or ""
    out[index] = "%" .. (column.width or "") .. column.written .. title .. summary
  end
  return table.concat(out, " ")
end

local function keyword_row(outline)
  for at, line in ipairs(outline.lines) do
    if line:find("#+", 1, true) and line:lower():find("^[ \t]*#%+columns: *%S") and not parse.literal_rows(outline, at - 1)[at] then
      return at - 1, vim.trim(line:match(":(.*)$"))
    end
  end
end

function M.definition(outline, heading)
  local at = heading
  while at do
    local text = filled((parse.property(parse.properties(outline, at), "COLUMNS")))
    if text then return { text = text, top = at, heading = at } end
    at = at.parent
  end
  local text = filled((parse.property(parse.properties(outline), "COLUMNS")))
  if text then return { text = text, top = heading, preamble = true } end
  local row, keyword = keyword_row(outline)
  if row then return { text = keyword, top = heading, row = row } end
  return { text = config.options().columns.default, top = heading }
end

local function number_in(text)
  local digits, stop = text:match("^[ \t]*([-+]?%d+)()")
  local whole = digits ~= nil
  local mantissa, after = text:match("^[ \t]*([-+]?%d*%.%d+)()")
  if mantissa then digits, stop, whole = mantissa, after, false end
  if not digits then return { number = decimal.ZERO, whole = true } end
  local power = text:match("^[eE][-+]?%d+", stop)
  local number, reason = decimal.parse(digits .. (power or ""))
  return { number = number, reason = reason, whole = whole and not power or nil }
end

local function complete(number)
  local digits, power = decimal.digits(number)
  local sign = decimal.sign(number) < 0 and "-" or ""
  if power < -4 or power >= MOST_PLAIN then
    return ("%s%s%se%s%02d"):format(sign, digits:sub(1, 1), #digits > 1 and "." .. digits:sub(2) or "", power < 0 and "-" or "+",
      math.abs(power))
  end
  if power < 0 then return sign .. "0." .. ("0"):rep(-power - 1) .. digits end
  digits = digits .. ("0"):rep(power + 1 - #digits)
  local rest = digits:sub(power + 2)
  return sign .. digits:sub(1, power + 1) .. "." .. (rest ~= "" and rest or "0")
end

local function number_text(result, notes)
  local number = result.number
  if result.whole and decimal.is_short_whole(number) then return (calculate.text(result, {})) end
  if not number.slack and (not result.is_mean or decimal.is_short_whole(number)) then return complete(number) end
  local text, lost = calculate.text({ number = number }, {})
  if lost and not (lost.is_rounded and lost.shows_cents) then notes.short = lost.count end
  return (text:gsub("%.$", ".0"))
end

local function read_format(format)
  if format == "" then return { empty = true } end
  local text = format:gsub("%%%%", "\1")
  local before, flags, width, precision, kind, after = text:match("^([^%%]*)%%([-+ 0]*)(%d*)%.?(%d*)([dfegs])([^%%]*)$")
  if not before then
    if not text:find("%", 1, true) then return { before = text:gsub("\1", "%%"), empty = true } end
    return nil
  end
  if #width > 2 or #precision > 2 or #flags > 5 then return nil end
  if text:find("%.[dfegs]") then precision = "0" end
  return { before = before:gsub("\1", "%%"), after = after:gsub("\1", "%%"), flags = flags, width = width, precision = precision,
    kind = kind }
end

local function formatted(format, result, notes)
  if format.empty then return format.before or "" end
  local shown = format.kind == "s" and number_text(result, notes) or nil
  return (calculate.text({ number = result.number, shown = shown }, { format = format }))
end

local function minutes_in(text)
  local number = text:match("^%s*(%d+%.?%d*)%s*$")
  return number and tonumber(number) or date.duration(text)
end

local function age_in(text, now)
  local stamp = date.parse(text)
  if stamp and stamp.valid then return (now - date.epoch(stamp)) / 60 end
  local sign, length = text:match("^%s*(%-?)(.*)$")
  local minutes = minutes_in(length)
  return minutes and (sign == "-" and -minutes or minutes)
end

local function age_text(seconds)
  local out, left = {}, math.floor(seconds / 60)
  local sign = left < 0 and "-" or ""
  left = math.abs(left)
  for _, unit in ipairs({ { "d", 1440 }, { "h", 60 }, { "min", 1 } }) do
    local count = math.floor(left / unit[2])
    left = left - count * unit[2]
    if count > 0 then out[#out + 1] = count .. unit[1] end
  end
  return sign .. (#out > 0 and table.concat(out, " ") or "0min")
end

local function time_text(seconds, texts)
  local is_clock, has_seconds = #texts > 0, false
  for _, text in ipairs(texts) do
    is_clock = is_clock and (text:find("^%s*%d+:%d%d:?%d*%s*$") ~= nil or not date.duration(text))
    has_seconds = has_seconds or text:find("^%s*%d+:%d%d:%d%d%s*$") ~= nil
  end
  local minutes = math.floor(seconds / 60)
  local hours = math.floor(minutes / 60)
  if is_clock and has_seconds then return ("%d:%02d:%02d"):format(hours, minutes % 60, seconds % 60) end
  if is_clock or minutes < 1440 then return ("%d:%02d"):format(hours, minutes % 60) end
  return ("%dd %d:%02d"):format(math.floor(hours / 24), hours % 24, minutes % 60)
end

local function added(numbers) return decimal.sum(numbers) end

local function mean(numbers) return decimal.divide(decimal.sum(numbers), decimal.index(#numbers)) end

local function extreme(order)
  return function(numbers)
    local out = 1
    for index = 2, #numbers do if decimal.order(numbers[index], numbers[out]) == order then out = index end end
    return numbers[out], out
  end
end

local least, most = extreme(-1), extreme(1)

local function text_of(value) return type(value) == "table" and value.text or value end

local function has_error(values)
  for _, value in ipairs(values) do if text_of(value) == "#ERROR" then return true end end
  return false
end

local function attempt(notes, work, ...)
  local ok, result, place = pcall(work, ...)
  if ok then return result, place end
  if type(result) ~= "table" or not result.reason then error(result, 0) end
  notes.reason = result.reason
end

local function read_number(text, notes)
  local out = number_in(text)
  if out.number then return out end
  notes.reason = out.reason
end

local function by_number(work, fixed_format)
  return function(values, format, notes)
    if has_error(values) then return "#ERROR" end
    local numbers, whole = {}, {}
    for index, value in ipairs(values) do
      if type(value) == "string" and not value:find("^%s*[-+]?%.?%d") then notes.text = notes.text + 1 end
      local each = type(value) == "table" and value or read_number(value, notes)
      if not each then return "#ERROR" end
      numbers[index], whole[index] = each.number, each.whole or false
    end
    local number, place = attempt(notes, work, numbers)
    if not number then return "#ERROR" end
    local result = { number = number, is_mean = work == mean }
    if place then result.whole = whole[place] elseif work == added then result.whole = not vim.list_contains(whole, false) end
    format = fixed_format or format
    return format and formatted(format, result, notes) or number_text(result, notes), result
  end
end

local function seconds_of(minutes) return minutes and (decimal.parse(("%.6f"):format(minutes * 60), MOST_DIGITS)) end

local function by_length(work, read, show)
  return function(values, _, notes)
    local lengths, texts = {}, vim.tbl_map(text_of, values)
    for index, value in ipairs(values) do
      local seconds = type(value) == "table" and value.seconds or type(value) == "string" and seconds_of(read(value, notes.now))
      if not seconds then notes.text = notes.text + 1 end
      lengths[index] = seconds or decimal.ZERO
    end
    local seconds = work(lengths)
    return show(decimal.to_index(decimal.round(seconds, 0, "floor")), texts), { seconds = seconds }
  end
end

local function is_checked(text)
  local done, all = text:match("^%[(%d+)/(%d+)%]$")
  return text == "[X]" or done ~= nil and done == all and tonumber(done) > 0
end

local WITHOUT_PLACES = read_format("%.0f")

local function rounded_text(number) return (calculate.text({ number = number }, { format = WITHOUT_PLACES })) end

local function range_in(text, notes)
  local numbers, two = {}, decimal.index(2)
  for index, part in ipairs(vim.split(text, "-", { plain = true })) do
    local each = read_number(part, notes)
    if not each then return nil end
    numbers[index] = each.number
  end
  if #numbers > 2 then return { middle = decimal.ZERO, square = decimal.ZERO } end
  local low, high = numbers[1], numbers[2] or numbers[1]
  local half = decimal.divide(decimal.subtract(high, low), two)
  return { middle = decimal.divide(decimal.add(low, high), two), square = decimal.multiply(half, half) }
end

local function estimate(values, notes)
  local middles, squares = {}, {}
  for index, value in ipairs(values) do
    local range = type(value) == "table" and value or range_in(value, notes)
    if not range then return nil end
    middles[index], squares[index] = range.middle, range.square
  end
  local out = { middle = decimal.sum(middles), square = decimal.sum(squares) }
  local spread = decimal.square_root(out.square)
  out.shown = rounded_text(decimal.subtract(out.middle, spread)) .. "-" .. rounded_text(decimal.add(out.middle, spread))
  return out
end

local function count(values, test)
  local out = 0
  for _, value in ipairs(values) do if test(text_of(value), value) then out = out + 1 end end
  return out
end

local function is_all_done(text, value)
  if type(value) == "table" then return value.is_done end
  return text == "[X]" or text == "[100%]"
end

M.SUMMARIES = {
  ["+"] = by_number(added),
  ["$"] = by_number(added, read_format("%.2f")),
  min = by_number(least),
  max = by_number(most),
  mean = by_number(mean),
  X = function(values)
    local done = count(values, function(text) return text == "[X]" end)
    return done == #values and "[X]" or done > 0 and "[-]" or "[ ]"
  end,
  ["X/"] = function(values) return ("[%d/%d]"):format(count(values, is_checked), #values) end,
  ["X%"] = function(values)
    local done = count(values, is_all_done)
    local percent = decimal.divide(decimal.index(100 * done), decimal.index(#values))
    return "[" .. rounded_text(percent) .. "%]", { is_done = done == #values }
  end,
  [":"] = by_length(added, minutes_in, time_text),
  [":min"] = by_length(least, minutes_in, time_text),
  [":max"] = by_length(most, minutes_in, time_text),
  [":mean"] = by_length(mean, minutes_in, time_text),
  ["@min"] = by_length(least, age_in, age_text),
  ["@max"] = by_length(most, age_in, age_text),
  ["@mean"] = by_length(mean, age_in, age_text),
  ["est+"] = function(values, _, notes)
    if has_error(values) then return "#ERROR" end
    for _, value in ipairs(values) do if type(value) == "string" and not value:find("%d") then notes.text = notes.text + 1 end end
    local result = attempt(notes, estimate, values, notes)
    return result and result.shown or "#ERROR", result
  end,
}

local function clock_texts(outline, today)
  local range, now = nil, clock.now()
  if today then
    range = clock.day_range(date.day_number(now.year, now.month, now.day), 1)
  end
  local out = {}
  for position, minutes in pairs(clock.sums(outline, clock.pieces(outline, range, now)).total) do
    if minutes > 0 then out[position] = time_text(minutes * 60, {}) end
  end
  return out
end

local function without_marks(title)
  return (title:gsub("%[fn:[^%]]*%]", ""):gsub("<<<?[^<>\n]+>>>?", ""))
end

M.without_marks = without_marks

function M.count_below(outline, heading)
  local out, at = 0, heading.index + 1
  while outline.headings[at] and outline.headings[at].row < heading.subtree_end do out, at = out + 1, at + 1 end
  return out
end

local function special(name, entry)
  if name == "CLOCKSUM" or name == "CLOCKSUM_T" then
    local texts = clock_texts(entry.outline, name == "CLOCKSUM_T")
    return function(record) return texts[record.heading.index] or "" end
  end
  if name == "BLOCKED" then return function() return "" end end
  if name == "ITEM" then return function(record) return without_marks(record.title) end end
  return function(record)
    local text = query.value(record, name) or ""
    if name ~= "FILE" and name ~= "TODO" and name ~= "PRIORITY" and name ~= "CATEGORY" and text:find("^<") then
      text = text:gsub("<([^<>]*)>", "[%1]")
    end
    return text
  end
end

function M.column(entry, column, notes)
  local records, headings = query.of_entry(entry), entry.outline.headings
  local out = { shown = {}, value = {}, own = {}, summed = {} }
  if M.SPECIAL[column.name] then
    local read = special(column.name, entry)
    for position, record in ipairs(records) do
      local text = read(record)
      out.value[position], out.shown[position], out.own[position] = text, text, text
    end
    return out
  end
  local summary = column.operator and M.SUMMARIES[column.operator]
  local format = summary and column.format and read_format(column.format)
  if column.operator and not summary then notes.unknown = notes.unknown or column.operator end
  if summary and column.format and not format then notes.format = notes.format or column.format end
  local calculated = {}
  for position = #headings, 1, -1 do
    local heading = headings[position]
    notes.properties[position] = notes.properties[position] or parse.properties(entry.outline, heading)
    local own = parse.property(notes.properties[position], column.name) or ""
    local value, below = own, {}
    if summary then
      for _, child in ipairs(heading.children) do
        local each = calculated[child.index] or out.value[child.index]
        if each ~= "" then below[#below + 1] = each end
      end
      if #below > 0 then
        local result
        value, result = summary(below, format, notes)
        calculated[position], out.summed[position] = vim.tbl_extend("error", result or {}, { text = value }), true
      end
    end
    if not value:find("%S") then value = "" end
    out.own[position], out.value[position] = own, value
    out.shown[position] = value
    local number = format and not out.summed[position] and number_in(value)
    if number and number.number then out.shown[position] = formatted(format, number, notes) end
  end
  return out
end

function M.values(entry, list)
  local notes, columns = { text = 0, now = os.time(), properties = {} }, {}
  for index, column in ipairs(list) do columns[index] = M.column(entry, column, notes) end
  local messages = {}
  if notes.unknown then messages[1] = ("the summary {%s} is not known, so its column shows the plain values"):format(notes.unknown) end
  if notes.format then messages[#messages + 1] = ("the format %s is not known"):format(notes.format) end
  if notes.reason then messages[#messages + 1] = "a field shows #ERROR: " .. notes.reason end
  if notes.short then messages[#messages + 1] = ("a field is shown with %d digits. For cents add ;%%.2f"):format(notes.short) end
  if notes.text > 0 then
    messages[#messages + 1] = notes.text == 1 and "a value that is not a number or time counts as 0"
      or ("%d values that are not numbers or times count as 0"):format(notes.text)
  end
  return columns, messages
end

local KNOWN = {}
for _, name in ipairs({ "id", "match", "hlines", "vlines", "maxlevel", "skip-empty-rows", "exclude-tags", "indent", "link", "format",
  "formatter" }) do
  KNOWN[name] = true
end

local function refuse(message) error({ message = message }, 0) end

local function is_true(value) return value ~= nil and value ~= "no" end

local function place_of(id, here)
  if not id or id == "local" then return here, here.heading end
  if id == "global" then return here end
  local file = id:match("^file:(.+)$")
  if file then
    if not file:find("^[/~]") then file = vim.fs.joinpath(vim.fs.dirname(here.path), file) end
    local path = vim.fs.normalize(file)
    if path == here.path then return here end
    return index.get(path) or refuse(("%s is not one of the Org files"):format(id:sub(6)))
  end
  for _, heading in ipairs(here.outline.headings) do
    if parse.property(parse.properties(here.outline, heading), "ID") == id then return here, heading end
  end
  local found = index.find_id(id)[1]
  if not found or not found.heading then refuse(("there is no heading with the ID %s"):format(id)) end
  return found.entry, found.heading
end

function M.rows(entry, top, records)
  local out = {}
  for position, record in ipairs(records or query.of_entry(entry)) do
    local heading = record.heading
    if not top or heading.row >= top.row and heading.row < top.subtree_end then out[#out + 1] = position end
  end
  return out
end

local function in_cell(text) return (text:gsub("|", "\\vert{}"):gsub("[\r\n]", " ")) end

local function item_of(record, options, entry, here)
  local title = in_cell(without_marks(record.title))
  if is_true(options.link) then
    local follow = require("straps-org.follow")
    local target = follow.link_to(entry, record.heading, here.path)
    if target and not target:find("|", 1, true) then title = follow.written(target, title) end
  end
  local level = record.heading.level
  return is_true(options.indent) and level > 1 and "\\_ " .. ("  "):rep(level - 1) .. title or title
end

local function block_table(options, here)
  if options.formatter then refuse(":formatter names an Emacs Lisp function, which is not run") end
  local entry, heading = place_of(options.id, here)
  local definition = M.definition(entry.outline, heading)
  local list = M.read(options.format or definition.text)
  if #list == 0 then refuse(("%s has no column such as %%ITEM"):format(options.format or definition.text)) end
  local test, problem
  if options.match then
    test, problem = query.match(options.match)
    if not test then refuse(":match " .. options.match .. ": " .. problem) end
  end
  local columns, messages = M.values(entry, list)
  local records, deepest = query.of_entry(entry), tonumber(options.maxlevel) or math.huge
  local excluded = type(options["exclude-tags"]) == "table" and options["exclude-tags"] or { options["exclude-tags"] }
  local lines_up_to = options.hlines and (tonumber(options.hlines) or options.hlines == "t" and math.huge) or 0
  local lines, wide = {}, is_true(options.vlines)
  local function add(cells)
    if wide then table.insert(cells, 1, "") end
    lines[#lines + 1] = "| " .. table.concat(cells, " | ") .. " |"
  end
  local widths = false
  for _, column in ipairs(list) do widths = widths or column.width ~= nil end
  if widths then add(vim.tbl_map(function(column) return column.width and "<" .. column.width .. ">" or "" end, list)) end
  add(vim.tbl_map(function(column) return in_cell(column.title) end, list))
  lines[#lines + 1] = "|-|"
  for _, position in ipairs(M.rows(entry, heading and definition.top, records)) do
    local record = records[position]
    local listed = record.heading.level <= deepest and not record.commented and not record.archived and (not test or test(record))
    for _, tag in ipairs(listed and excluded or {}) do if vim.list_contains(record.tags, tag) then listed = false end end
    local cells, empty, has_item = {}, true, false
    for number, column in ipairs(list) do
      local text = in_cell(columns[number].shown[position])
      if column.name ~= "ITEM" then
        empty = empty and text == ""
      elseif not has_item then
        text, has_item = item_of(record, options, entry, here), true
      end
      cells[number] = text
    end
    if listed and not (empty and is_true(options["skip-empty-rows"])) then
      if record.heading.level <= lines_up_to and lines[#lines] ~= "|-|" then lines[#lines + 1] = "|-|" end
      add(cells)
    end
  end
  if wide then lines[#lines + 1] = "| / " .. ("| <> "):rep(#list) .. "|" end
  return tables.write(tables.read(lines)), messages
end

function M.block(text, here)
  local options, unknown = require("straps-org.report").parameters(text, KNOWN, { ["exclude-tags"] = true })
  local ok, result, messages = xpcall(block_table, function(err)
    return type(err) == "table" and err or debug.traceback(tostring(err))
  end, options, here)
  if ok then
    if #unknown > 0 then table.insert(messages, 1, "not used: " .. table.concat(unknown, ", ")) end
    return result, #messages > 0 and table.concat(messages, ". ") or nil
  end
  if type(result) == "table" then return nil, result.message end
  error(result, 0)
end

return M
