local calculate = require("straps-org.calculate")
local tables = require("straps-org.table")

local M = {}

local LIMITS = { cells = 50000, columns = 100, formula = 2000, formulas = 200, tables = 20, result = 1000, steps = 2e7, passes = 10,
  line = 20000, text = 100000 }
M.LIMITS = LIMITS
M.SECONDS = 0.8

local refuse = calculate.refuse
local GONE = "this formula used a field that was deleted. Write a new reference in place of INVALID"

local function count_of(count, name) return ("%d %s%s"):format(count, name, count == 1 and "" or "s") end

local trim = tables.trim

local function sheet_of(model)
  local sheet = { model = model, columns = model.columns, lines = {}, data = {}, header = tables.header_rows(model) }
  for line, row in ipairs(model.rows) do
    if row.cells then
      local cells = {}
      for column, cell in ipairs(row.cells) do cells[column] = cell.text end
      sheet.data[#sheet.data + 1] = { line = line, cells = cells, cookies = row.cookies }
      sheet.lines[line] = #sheet.data
    else
      sheet.lines[line] = false
    end
  end
  return sheet
end

local MARKS = { ["#"] = true, ["*"] = true, ["!"] = true, ["$"] = true, ["^"] = true, ["_"] = true }

local function read_names(sheet)
  local names, marks = { columns = {}, fields = {}, values = {} }, 0
  for index, row in ipairs(sheet.data) do
    local mark = row.cells[1]
    if MARKS[mark] then marks = marks + 1 end
    for column = 2, #row.cells do
      local text = row.cells[column]
      if text:find("^%a[%w_]*$") then
        if mark == "!" then names.columns[text] = column end
        if mark == "^" and sheet.lines[row.line - 1] then names.fields[text] = { index - 1, column } end
        if mark == "_" and sheet.lines[row.line + 1] then names.fields[text] = { index + 1, column } end
      end
      local name, value = text:match("^(%a[%w_]*)[ \t]*=[ \t]*(.-)$")
      if mark == "$" and name then names.values[name] = value end
    end
  end
  sheet.names, sheet.marked = names, marks > 0
  sheet.titled = marks == 1 and #sheet.data > 1 and sheet.data[1].cells[1] == "#"
end

local function new_sheet(lines)
  local model = tables.read(lines)
  local sheet = sheet_of(model)
  if #sheet.data * model.columns > LIMITS.cells then refuse(("the table has more than %d cells"):format(LIMITS.cells)) end
  read_names(sheet)
  return sheet
end

local SIGN = { row = "@", column = "$" }

local function read_place(text, at, axis)
  local out, after
  if axis == "row" and text:find("^INVALID", at) then
    out, after = { is_gone = true }, at + 7
  elseif axis == "row" then
    local sign, marks, stop = text:match("^([-+]?)(I+)()", at)
    if marks then
      local offset, offset_end = text:match("^([-+]%d+)()", stop)
      after = offset_end or stop
      out = { rule = #marks, back = sign == "-", from_here = sign ~= "", offset = offset and tonumber((offset:gsub("+", ""))) or 0 }
    end
  end
  local function try(pattern, use)
    if out then return end
    local found, stop = text:match("^(" .. pattern .. ")()", at)
    if found then out, after = use(found), stop end
  end
  try("%d+", function(count) return { [axis] = tonumber(count), written = true } end)
  try("[-+]%d+", function(count) return { moved = tonumber((count:gsub("+", ""))) } end)
  try("<+", function(marks) return { [axis] = #marks } end)
  try(">+", function(marks) return { last = #marks } end)
  if axis == "column" then try("%a[%w_]*", function(name) return { name = name } end) end
  if out then out.text = SIGN[axis] .. text:sub(at, after - 1) end
  return out, after
end

local function read_corner(text, at, bare_row)
  local corner, start = {}, at
  if text:sub(at, at) == "@" then
    corner.row, at = read_place(text, at + 1, "row")
    if not corner.row then return nil end
  elseif bare_row then
    local row, after = read_place(text, at, "row")
    if row then corner.row, at = row, after end
  end
  if text:sub(at, at) == "$" then
    local column, after = read_place(text, at + 1, "column")
    if not column and not corner.row then return nil end
    if column then corner.column, at = column, after end
  end
  return at > start and corner or nil, at
end

local function letters_corner(text, at, sheet)
  local letters, row, after = text:match("^(%u%u?)([%d&]+)()", at)
  if not letters or text:find("^[%w_(]", after) or row ~= "&" and not row:find("^%d+$") then return nil end
  local column = 0
  for char in letters:gmatch(".") do column = column * 26 + char:byte() - 64 end
  if column > sheet.columns or row ~= "&" and (tonumber(row) > #sheet.data or tonumber(row) == 0) then return nil end
  row = row ~= "&" and { row = tonumber(row), text = "@" .. tonumber(row), written = true } or { row = 0, text = "@0" }
  return { column = { column = column, text = "$" .. column, written = true }, row = row, letters = true }, after
end

local function read_reference(text, at, sheet)
  local first, after = read_corner(text, at)
  if not first then first, after = letters_corner(text, at, sheet) end
  if not first then return nil end
  if text:sub(after, after + 1) ~= ".." then return { first = first }, after end
  local second, stop
  if first.letters then second, stop = letters_corner(text, after + 2, sheet) end
  if not second then second, stop = read_corner(text, after + 2, first.row ~= nil) end
  if not second then return { first = first }, after, ("the range %s has no end"):format(text:sub(at, after + 1)) end
  return { first = first, last = second }, stop
end

local function read_remote(text, at, quoted)
  local inner, stop = text:match(quoted and '^%(([^()"]*)%)()' or '^%s*%(([^()"]*)%)()', at)
  local where, wanted = (inner or ""):match("^([^,]*),([^,]*)$")
  if where and trim(where) ~= "" then return { trim(where), trim(wanted) }, stop end
end

local function find_references(text, sheet)
  local out, at, quoted = {}, 1, false
  local function found(item, stop)
    item.from, item.to, item.quoted, item.text = at, stop - 1, quoted, text:sub(at, stop - 1)
    out[#out + 1], at = item, stop
  end
  while at <= #text do
    local char, item, stop, problem = text:sub(at, at), nil, nil, nil
    local word_end = text:match("^[%a_\128-\255][%w_\128-\255]*()", at)
    local number_end = not quoted and select(2, calculate.number_at(text, at)) or nil
    if text:find("^[@$]#", at) then
      item, stop = { counter = char == "@" and "row" or "column" }, at + 2
    elseif char == "@" or char == "$" or word_end and not quoted then
      local reference
      reference, stop, problem = read_reference(text, at, sheet)
      item = reference and { reference = reference, problem = problem }
    end
    if not item and word_end and text:sub(at, word_end - 1) == "remote" then
      local remote
      remote, stop = read_remote(text, word_end, quoted)
      item = remote and { remote = remote }
    end
    if item then
      found(item, stop)
    elseif char == '"' then
      quoted, at = not quoted, at + 1
    elseif quoted and text:find('^\\["\\]', at) then
      at = at + 2
    else
      at = number_end or word_end or at + 1
    end
  end
  return out
end

local function walk(sheet, line, count, back, wanted, text)
  for _ = 1, count do
    repeat line = line + (back and -1 or 1) until sheet.lines[line] == nil or (sheet.lines[line] ~= false) == wanted
    if sheet.lines[line] == nil and sheet.remote and not wanted and not back and line == #sheet.lines + 1 then
      line = #sheet.lines
    elseif sheet.lines[line] == nil then
      refuse(wanted and ("%s is outside the table"):format(text)
        or ("%s: the table has no such line between rows. For the rows above this one, use @I..@-1"):format(text))
    end
  end
  return line
end

local function line_of(spec, sheet, here, text)
  if not spec then return here.line end
  if spec.is_gone then refuse(GONE) end
  if spec.rule then
    local line = walk(sheet, spec.from_here and here.line or 0, spec.rule, spec.back, false, text)
    return spec.offset == 0 and line or walk(sheet, line, math.abs(spec.offset), spec.offset < 0, true, text)
  end
  if spec.moved then return walk(sheet, here.line, math.abs(spec.moved), spec.moved < 0, true, text) end
  if spec.row == 0 then return here.line end
  local row = sheet.data[spec.last and #sheet.data + 1 - spec.last or spec.row]
  if not row then refuse(("%s: the table has %s"):format(text, count_of(#sheet.data, "row"))) end
  return row.line
end

local function column_of(spec, sheet, here, text, wide, is_strict)
  if not spec then return here.column end
  local column = spec.column
  if spec.name then column = sheet.names.columns[spec.name] end
  if spec.moved then column = here.column + spec.moved end
  if spec.last then column = sheet.model.columns + 1 - spec.last end
  if spec.column == 0 or spec.moved and column == 0 and not is_strict then column = here.column end
  if spec.name == "INVALID" and not column then refuse(GONE) end
  if not column then refuse(("$%s is not the name of a column"):format(spec.name)) end
  if column < 1 then refuse(("%s is left of the table"):format(text)) end
  if column > (wide and LIMITS.columns or sheet.columns) then
    refuse(("%s: the table has %s"):format(text, count_of(sheet.columns, "column")))
  end
  return column
end

local function data_row(sheet, line, step)
  while sheet.lines[line] == false do line = line + step end
  return sheet.lines[line]
end

local function rectangle(reference, sheet, here, text, wide)
  local first, last = reference.first, reference.last or reference.first
  local has_row = first.row ~= nil or last.row ~= nil
  local is_strict = has_row or reference.last ~= nil
  local from, to = line_of(first.row, sheet, here, text), line_of(last.row, sheet, here, text)
  local left = column_of(first.column, sheet, here, text, wide, is_strict)
  local right = column_of(last.column, sheet, here, text, wide, is_strict)
  if from > to then from, to = to, from end
  if left > right then left, right = right, left end
  if not reference.last or has_row and from == to and left == right then
    local row = data_row(sheet, from, 1) or refuse(("%s is outside the table"):format(text))
    return row, left, row, left, true
  end
  if from == to and sheet.lines[from] == false then refuse(("%s begins and ends at the same line between rows"):format(text)) end
  return data_row(sheet, from, 1) or #sheet.data + 1, left, data_row(sheet, to, -1) or 0, right, false
end

local function key_of(row, column) return row * 1000 + column end

local function text_at(sheet, row, column) return sheet.data[row].cells[column] or "" end

local function cell_value(context, text, in_range)
  local known = context.known[in_range and 1 or 2]
  local value = known[text]
  if value == nil then
    local ok, result = pcall(calculate.cell, text, context.modes, in_range)
    if not ok and (type(result) ~= "table" or not result.reason) then error(result, 0) end
    value = not ok and { fails = result.reason } or result or false
    known[text] = value
  end
  if value and value.fails then calculate.fail(value.fails) end
  return value or nil
end

local function only_name(reference, sheet)
  local first = reference.first
  if reference.last or first.row or not first.column or not first.column.name then return nil end
  return not sheet.names.columns[first.column.name] and first.column.name or nil
end

local function named_text(context, name, sheet, depth)
  local field = sheet.names.fields[name]
  if field then return text_at(sheet, field[1], field[2]) end
  local text = sheet.names.values[name] or context.source.constant(name)
  if not text then
    if name == "INVALID" then refuse(GONE) end
    refuse(("$%s is not known. Names come from the marked rows of the table, #+CONSTANTS and properties ($PROP_Name)"):format(name))
  end
  if not text:find("[@$]") then return text end
  local other = text:match("^%$(%a[%w_]*)$")
  if other and (depth or 0) < 10 then return named_text(context, other, sheet, (depth or 0) + 1) end
  if #find_references(text:sub(1, LIMITS.formula), sheet) > 0 then
    refuse(("the value of $%s holds a reference. Write the reference in the formula"):format(name))
  end
  return text
end

local function remote_place(context, remote)
  local where, wanted = remote[1], remote[2]
  local name = where
  if where:find("^[@$]") then
    local place, stop = read_reference(where, 1, context.sheet)
    if not place or stop <= #where or place.last or not place.first.row then
      refuse(("remote(%s, ...) needs the name of a table, an ID, or a field such as @1$2"):format(where))
    end
    local row, column = rectangle(place, context.sheet, context, where)
    name = text_at(context.sheet, row, column)
  end
  local sheet = context.remotes[name]
  if not sheet then
    context.remotes.count = context.remotes.count + 1
    if context.remotes.count > LIMITS.tables then refuse(("a formula line reads at most %d other tables"):format(LIMITS.tables)) end
    local lines = context.source.table(name)
    if not lines then refuse(("there is no table with the name or ID %s"):format(name)) end
    sheet = new_sheet(lines)
    sheet.remote = true
    context.step(math.max(2001, #sheet.data * sheet.columns))
    context.remotes[name] = sheet
  end
  local text = wanted:gsub("@#", tostring(context.row)):gsub("%$#", tostring(context.column)):gsub("@@", "@")
  local reference, stop = read_reference(text, 1, sheet)
  local label = ("remote(%s, %s)"):format(name, text)
  if not reference or stop <= #text then refuse(label .. " is not a field or range") end
  if only_name(reference, sheet) then return sheet, reference end
  if not reference.first.row then refuse(label .. " needs a row, for example @2$3") end
  for _, corner in ipairs({ reference.first, reference.last }) do
    if corner.row and (corner.row.moved or corner.row.from_here or corner.row.row == 0) or corner.column and corner.column.moved then
      refuse(label .. " must name its rows and columns without + and -")
    end
  end
  if not reference.first.column then reference.first.column = { column = 1 } end
  return sheet, reference, { line = 1, column = 1 }, label
end

local function place_of(context, item)
  if item.remote then return remote_place(context, item.remote) end
  return context.sheet, item.reference, context, item.text
end

local function read_cell(context, sheet, row, column, label, in_range)
  local value = cell_value(context, text_at(sheet, row, column), in_range)
  if value and value.several and not context.notes.several then
    context.notes.several = sheet == context.sheet and ("@%d$%d"):format(row, column) or label
  end
  if sheet.cut and sheet.cut[key_of(row, column)] and not context.notes.short then
    context.notes.short = { row, column, sheet.cut[key_of(row, column)], ", and a later formula calculates with them" }
  end
  return value
end

local function value_of(context, item)
  if item.counter then return calculate.whole(context[item.counter]) end
  local sheet, reference, here, text = place_of(context, item)
  local name = only_name(reference, sheet)
  if name then
    local value = named_text(context, name, sheet)
    local read = value ~= "" and cell_value(context, value) or calculate.fail()
    local is_flagged = context.modes.N or context.modes.time == "U"
    if is_flagged and not calculate.is_number(value) then calculate.fail() end
    if read.several then context.notes.several = context.notes.several or "$" .. name end
    return read
  end
  local top, left, bottom, right, single = rectangle(reference, sheet, here, text)
  if single then return read_cell(context, sheet, top, left, text) end
  local list = {}
  context.step(math.max(0, bottom - top + 1) * (right - left + 1))
  for row = top, bottom do
    for column = left, right do list[#list + 1] = read_cell(context, sheet, row, column, text, true) end
  end
  return { list = list }
end

local function text_of(context, item)
  if item.counter then return tostring(context[item.counter]) end
  local sheet, reference, here, text = place_of(context, item)
  local name = only_name(reference, sheet)
  if name then return named_text(context, name, sheet) end
  local top, left, bottom, right, single = rectangle(reference, sheet, here, text)
  if single then
    local cell = text_at(sheet, top, left)
    if cell == "#ERROR" then calculate.fail("a field there shows #ERROR") end
    return cell, cell == ""
  end
  local parts, size = {}, 0
  context.step(math.max(0, bottom - top + 1) * (right - left + 1))
  for row = top, bottom do
    for column = left, right do
      local cell = text_at(sheet, row, column)
      if cell == "#ERROR" then calculate.fail("a field there shows #ERROR") end
      if cell ~= "" then parts[#parts + 1], size = cell, size + #cell end
      if size > LIMITS.text then refuse(("a text in quotes is longer than %d characters"):format(LIMITS.text)) end
    end
  end
  return "[" .. table.concat(parts, ", ") .. "]"
end

local function quoted_text(context, parts)
  local out, spelled, empty, size = {}, {}, false, 0
  for index, part in ipairs(parts) do
    if type(part) == "table" then out[index], empty = text_of(context, part) else out[index] = part end
    local is_value = type(part) == "table" and not part.counter and out[index]:sub(1, 1) ~= "["
    spelled[index] = is_value and "(" .. out[index] .. ")" or out[index]
    size = size + #out[index]
    if size > LIMITS.text then refuse(("a text in quotes is longer than %d characters"):format(LIMITS.text)) end
  end
  context.step(math.floor(size / 100))
  local is_nan = #parts == 1 and empty and context.modes.E or nil
  return { text = table.concat(out), spelled = table.concat(spelled), quoted = true, nan = is_nan }
end

local function unescaped(text) return (text:gsub("\\(.?)", "%1")) end

local function reader_for(text, sheet)
  local list, places, reader = find_references(text, sheet), {}, {}
  for _, item in ipairs(list) do places[item.from] = item end

  function reader.at(at)
    local item = places[at]
    if not item then return nil end
    if item.problem then refuse(item.problem) end
    return { op = "field", read = function(context) return value_of(context, item) end }, item.to + 1
  end

  function reader.quoted(from, to)
    local parts, at = {}, from
    for _, item in ipairs(list) do
      if item.from >= from and item.to <= to then
        if item.from > at then parts[#parts + 1] = unescaped(text:sub(at, item.from - 1)) end
        parts[#parts + 1], at = item, item.to + 1
      end
    end
    if at <= to then parts[#parts + 1] = unescaped(text:sub(at, to)) end
    return { op = "field", read = function(context) return quoted_text(context, parts) end }
  end

  return reader
end

local function find_outside(text, from, wanted)
  local at, quoted = from, false
  while true do
    at = text:find('["\\' .. wanted:sub(1, 1) .. "]", at)
    if not at then return nil end
    local char = text:sub(at, at)
    if char == "\\" then at = at + (quoted and 1 or 0)
    elseif char == '"' then quoted = not quoted
    elseif not quoted and text:sub(at, at + #wanted - 1) == wanted then return at end
    at = at + 1
  end
end

local function halves(right)
  local stop = find_outside(right, 1, ";")
  if not stop then return right, "" end
  return right:sub(1, stop - 1), right:sub(stop)
end

local HEAD = "^[ \t]*#%+[Tt][Bb][Ll][Ff][Mm]:"

function M.too_long(lines)
  for _, line in ipairs(lines) do
    if #line > LIMITS.line and line:find(HEAD) then return ("a formula line is longer than %d characters"):format(LIMITS.line) end
  end
end

function M.is_empty(line) return line:sub(1, LIMITS.line):find(HEAD .. "[ \t]*$") ~= nil end

function M.parts(line)
  local _, head = line:find(HEAD)
  if not head then return nil end
  local problem = M.too_long({ line })
  if problem then refuse(problem) end
  local out, from = {}, head + 1
  while from do
    local stop = find_outside(line, from, "::")
    local piece = line:sub(from, stop and stop - 1 or #line)
    local first, last = tables.bounds(piece)
    local part = piece:sub(first, last)
    if part ~= "" then
      local sign = part:find("=", 1, true)
      local left = sign and tables.trim(part:sub(1, sign - 1)) or part
      local start = sign and tables.bounds(part:sub(sign + 1))
      out[#out + 1] = { left = left, right = sign and part:sub(sign + start), broken = not sign or nil,
        equals = sign and part:sub(#left + 1, sign + start - 1), before = piece:sub(1, first - 1), after = piece:sub(last + 1) }
    end
    from = stop and stop + 2
  end
  return out
end

local function targets_of(formula, sheet)
  local left = formula.left
  local reference, after = read_reference(left, 1, sheet)
  if not reference or after <= #left then refuse(("%s = ...: the part before = is not a field, row, column or range"):format(left)) end
  local first, last = reference.first, reference.last
  local name = only_name(reference, sheet)
  if name then
    local field = sheet.names.fields[name]
    if not field then refuse(("$%s is not the name of a field or column of this table"):format(name)) end
    return { { field[1], field[2] } }
  end
  if not first.row and not (last and last.row) then
    if last then refuse(("%s: a formula for several columns needs rows too, for example @<$1..@>$3"):format(left)) end
    return nil, column_of(first.column, sheet, { column = 1 }, left, true)
  end
  local whole_rows = not first.column and (not last or not last.column)
  local top, from, bottom, to = rectangle(reference, sheet, { line = sheet.data[1].line, column = 1 }, left, true)
  if whole_rows then from, to = 1, sheet.model.columns end
  local out = {}
  for row = top, bottom do for column = from, to do out[#out + 1] = { row, column } end end
  return out
end

local function text_of_formula(formula) return formula.right and formula.left .. "=" .. formula.right or formula.left end

local function raise(problem, formula)
  if type(problem) == "table" and problem.refused and not problem.formula then problem.formula = text_of_formula(formula) end
  error(problem, 0)
end

local function for_formula(formula, run)
  local ok, problem = pcall(run)
  if not ok then raise(problem, formula) end
end

local function add_column(sheet, column)
  sheet.columns = math.max(sheet.columns, column)
  if #sheet.data * sheet.columns > LIMITS.cells then
    refuse(("with %d columns the table has more than %d cells"):format(sheet.columns, LIMITS.cells))
  end
end

local function read_formulas(line, sheet, unit)
  local list, columns, owners = {}, {}, {}
  local parts = M.parts(line)
  if #parts > LIMITS.formulas then refuse(("the line has more than %d formulas"):format(LIMITS.formulas)) end
  for index, part in ipairs(parts) do
    for_formula(part, function()
      if part.broken then refuse("a formula needs a =, for example $3=$1+$2") end
      if #part.right > LIMITS.formula then refuse(("the formula is longer than %d characters"):format(LIMITS.formula)) end
      if part.right == "" then return end
      local formula = { left = part.left, right = part.right, index = index }
      formula.targets, formula.column = targets_of(part, sheet)
      if formula.column then
        add_column(sheet, formula.column)
        if columns[formula.column] then refuse(("two formulas set the column $%d"):format(formula.column)) end
        columns[formula.column] = formula
      end
      for _, target in ipairs(formula.targets or {}) do
        local key = key_of(target[1], target[2])
        if owners[key] then refuse(("two formulas set the field @%d$%d"):format(target[1], target[2])) end
        owners[key] = formula
        if target[2] > sheet.columns then add_column(sheet, target[2]) end
      end
      list[#list + 1] = formula
    end)
  end
  for _, formula in ipairs(list) do
    for_formula(formula, function()
      local text, flags = halves(formula.right)
      formula.modes = calculate.modes(flags:sub(2))
      formula.modes.unit = unit
      formula.tree, formula.notes = calculate.read(text, reader_for(text, sheet))
    end)
  end
  return list, owners
end

local function timer(seconds, limit)
  local started, steps, checked, paused = vim.uv.hrtime(), 0, 0, 0
  local function check()
    if (vim.uv.hrtime() - started) / 1e9 > seconds then
      refuse(("the formulas need more than %g second%s, so nothing was changed"):format(limit, limit == 1 and "" or "s"))
    end
  end
  local function step(count)
    steps = steps + (count or 1)
    if steps > LIMITS.steps then refuse("the formulas need too many steps") end
    if steps - checked > 2000 then
      checked = steps
      check()
    end
  end
  local function pause()
    paused = paused + 1
    if paused % 500 == 0 then check() end
  end
  return step, pause
end

local function note_error(notes, reason, row, column)
  local found = notes.reasons[reason]
  if not found then
    found = { reason = reason, count = 0, row = row, column = column }
    notes.reasons[reason], notes.errors[#notes.errors + 1] = found, found
  end
  found.count = found.count + 1
end

local function run_formula(formula, sheet, row, column, shared, notes)
  local context = { modes = formula.modes, row = row, column = column, line = sheet.data[row].line, sheet = sheet,
    step = shared.step, pause = shared.pause, source = shared.source, remotes = shared.remotes, notes = notes }
  formula.known = formula.known or { {}, {} }
  context.known = formula.known
  shared.step()
  local ok, result, lost, is_beyond = pcall(function() return calculate.text(calculate.evaluate(formula.tree, context), formula.modes) end)
  sheet.cut[key_of(row, column)] = ok and lost and lost.is_rounded and lost.count or nil
  if not ok then
    if type(result) ~= "table" or result.refused then raise(result, formula) end
    note_error(notes, result.reason, row, column)
    result = "#ERROR"
  elseif lost and not (lost.is_rounded and lost.shows_cents) then
    notes.short = notes.short or { row, column, lost.count, ". For cents add ;%.2f" }
  end
  if ok and is_beyond then notes.beyond = notes.beyond or { row, column } end
  if #result > LIMITS.result then refuse(("a result is longer than %d characters"):format(LIMITS.result)) end
  notes.fields = notes.fields + 1
  sheet.data[row].cells[column] = result
end

local function by_number(a, b)
  if a.column and b.column then return a.column < b.column end
  local one, other = a.targets[1] or { 0, 0 }, b.targets[1] or { 0, 0 }
  if one[1] ~= other[1] then return one[1] < other[1] end
  return one[2] < other[2]
end

local function by_text(a, b) return a.left:gsub("^%$(%a)", "%1") < b.left:gsub("^%$(%a)", "%1") end

local function in_order(list, before)
  local columns, fields = {}, {}
  for _, formula in ipairs(list) do table.insert(formula.column and columns or fields, formula) end
  table.sort(columns, before)
  table.sort(fields, before)
  return { columns = columns, fields = fields }
end

local function has_column_formulas(sheet, index)
  local row = sheet.data[index]
  local mark = row.cells[1]
  if sheet.marked then return (mark == "#" or mark == "*") and not (sheet.titled and index == 1) end
  return row.line > sheet.header and not row.cookies and mark ~= "/"
end

local function pass(order, owners, sheet, shared, only)
  local notes = { errors = {}, reasons = {}, fields = 0 }
  sheet.cut = {}
  for index in ipairs(sheet.data) do
    if (not only or index == only) and has_column_formulas(sheet, index) then
      for _, formula in ipairs(order.columns) do
        if not owners[key_of(index, formula.column)] then run_formula(formula, sheet, index, formula.column, shared, notes) end
      end
    end
  end
  for _, formula in ipairs(order.fields) do
    for _, target in ipairs(formula.targets) do
      if not only or target[1] == only then run_formula(formula, sheet, target[1], target[2], shared, notes) end
    end
  end
  return notes
end

local function state_of(sheet)
  local out = {}
  for index, row in ipairs(sheet.data) do out[index] = vim.list_slice(row.cells, 1, #row.cells) end
  return out
end

local function restore(sheet, state)
  for index, row in ipairs(sheet.data) do row.cells = vim.list_slice(state[index], 1, #state[index]) end
end

local function differences(sheet, one, other)
  local count, place = 0, nil
  for index in ipairs(sheet.data) do
    for column = 1, sheet.columns do
      if (one[index][column] or "") ~= (other[index][column] or "") then count, place = count + 1, place or { index, column } end
    end
  end
  return count, place
end

local function same_order(one, other)
  for _, kind in ipairs({ "columns", "fields" }) do
    for index, formula in ipairs(one[kind]) do if formula ~= other[kind][index] then return false end end
  end
  return true
end

local function fields(count) return count_of(count, "field") end

local told = {}

local function messages_of(result, list, sheet)
  local out, notes = {}, result.notes
  for _, each in ipairs(notes.errors) do
    local place = ("@%d$%d"):format(each.row, each.column)
    out[#out + 1] = ("#ERROR in %s: %s"):format(each.count == 1 and place or fields(each.count) .. ", first " .. place, each.reason)
  end
  if notes.fields == 0 then
    out[#out + 1] = sheet.titled and "nothing was calculated: the # in the first row marks a title, and no other row is marked # or *"
      or sheet.marked and "nothing was calculated: the first column holds marks, and no row is marked # or *"
      or "nothing was calculated: the table has no rows below its header"
  end
  if result.unsettled then out[#out + 1] = ("the values still change after %d passes"):format(LIMITS.passes) end
  if result.again and result.again > 0 then out[#out + 1] = ("a second pass would change %s"):format(fields(result.again)) end
  if result.emacs and result.emacs > 0 then
    out[#out + 1] = ("Emacs would calculate these formulas in another order: %s would differ"):format(fields(result.emacs))
  end
  if result.unchecked then
    out[#out + 1] = "it was not checked whether a second pass or the order of Emacs gives other values, because that takes too long"
  end
  if notes.several then
    out[#out + 1] = notes.several .. " holds two times, or days or a date beside a time. A calculation reads one time there at most"
  end
  if notes.short then
    out[#out + 1] = ("@%d$%d is shown with %d digits%s"):format(unpack(notes.short))
  end
  if notes.beyond then
    out[#out + 1] = ("@%d$%d shows more digits than the result has, and the last ones can be wrong"):format(unpack(notes.beyond))
  end
  for _, formula in ipairs(list) do
    local key = text_of_formula(formula)
    if formula.notes.precedence and not told[key] then
      told[key] = true
      out[#out + 1] = ("%s: a/b*c is read as a/(b*c), as in Emacs. For a percentage write 100*a/b"):format(key)
    end
  end
  return out
end

local function guarded(run)
  local ok, result = xpcall(run, function(err) return type(err) == "table" and err or debug.traceback(tostring(err)) end)
  if ok then return result end
  if type(result) == "table" and result.refused then
    return nil, result.formula and ("%s: %s"):format(result.formula, result.refused) or result.refused
  end
  error(type(result) == "table" and vim.inspect(result) or result, 0)
end

function M.calculate(lines, line, source, options)
  options = options or {}
  return guarded(function()
    local step, pause = timer(options.seconds or M.SECONDS, options.limit or options.seconds or M.SECONDS)
    local sheet = new_sheet(lines)
    if #sheet.data == 0 then refuse("the table has no rows") end
    local list, owners = read_formulas(line, sheet, source.unit)
    if #list == 0 then refuse("the line has no formula") end
    for _, row in ipairs(sheet.data) do
      for column = #row.cells + 1, sheet.columns do row.cells[column] = "" end
    end
    local shared = { step = step, pause = pause, source = source, remotes = { count = 0 } }
    local before = state_of(sheet)
    local order, only = in_order(list, by_number), options.line and sheet.lines[options.line] or nil
    local result = { notes = pass(order, owners, sheet, shared, only) }
    local state = state_of(sheet)
    if options.settle then
      local count, passes = 1, 1
      while count > 0 and passes < LIMITS.passes do
        result.notes = pass(order, owners, sheet, shared)
        local now = state_of(sheet)
        count, state, passes = differences(sheet, state, now), now, passes + 1
      end
      result.unsettled = count > 0
    elseif not only then
      local checked, problem = pcall(function()
        pass(order, owners, sheet, shared)
        result.again = differences(sheet, state, state_of(sheet))
        local text_order = in_order(list, by_text)
        if not same_order(order, text_order) then
          restore(sheet, before)
          pass(text_order, owners, sheet, shared)
          result.emacs = differences(sheet, state, state_of(sheet))
        end
      end)
      if not checked and type(problem) ~= "table" then error(problem, 0) end
      result.unchecked = not checked
    end
    local changed = differences(sheet, before, state)
    local out = lines
    if changed > 0 or sheet.columns > sheet.model.columns then
      local model = sheet.model
      model.columns = sheet.columns
      for index, row in ipairs(sheet.data) do
        for column = 1, sheet.columns do
          local text = state[index][column] or ""
          if ((model.rows[row.line].cells[column] or {}).text or "") ~= text then tables.set(model, row.line, column, text) end
        end
      end
      out = tables.write(model)
    end
    return { lines = out, changed = changed, messages = messages_of(result, list, sheet), fields = result.notes.fields }
  end)
end

local function quiet(run, ...)
  local ok, first, second = pcall(run, ...)
  if ok then return first, second end
  if type(first) ~= "table" then error(first, 0) end
end

local function corner_text(corner) return (corner.row and corner.row.text or "") .. (corner.column and corner.column.text or "") end

local function rewrite(right, sheet, change)
  local text, flags = halves(right)
  local out, at = {}, 1
  for _, item in ipairs(find_references(text, sheet)) do
    if item.reference then
      out[#out + 1] = text:sub(at, item.from - 1) .. change(item.reference, item.text)
      at = item.to + 1
    end
  end
  return table.concat(out) .. text:sub(at) .. flags
end

local function moved_corner(corner, moves)
  local gone = false
  for _, axis in ipairs({ "row", "column" }) do
    local spec = corner[axis]
    local at = spec and spec.written and spec[axis] or 0
    local now = at > 0 and moves[axis](at)
    if now == nil then
      gone = axis
    elseif now and now ~= at then
      spec.text, corner.changed = SIGN[axis] .. now, true
    end
  end
  return gone
end

local function moved_reference(moves)
  return function(reference, raw)
    local gone, last_gone = moved_corner(reference.first, moves), reference.last and moved_corner(reference.last, moves)
    if not gone and not last_gone and not reference.first.changed and not (reference.last and reference.last.changed) then return raw end
    local first = gone and "$INVALID" or corner_text(reference.first)
    if not reference.last then return first end
    return first .. ".." .. (last_gone and "$INVALID" or corner_text(reference.last))
  end
end

local function moved_target(left, sheet, moves)
  local reference, after = read_reference(left, 1, sheet)
  if not reference or after <= #left then return left end
  local first, last = reference.first, reference.last
  local gone, last_gone = moved_corner(first, moves), last and moved_corner(last, moves)
  if not last then return not gone and (first.changed and corner_text(first) or left) or nil end
  if gone and last_gone and first[gone][gone] == last[last_gone][last_gone] then return nil end
  for _, each in ipairs({ { first, gone, 0 }, { last, last_gone, -1 } }) do
    local corner, axis = each[1], each[2]
    if axis then corner[axis].text, corner.changed = SIGN[axis] .. corner[axis][axis] + each[3], true end
  end
  return (first.changed or last.changed) and corner_text(first) .. ".." .. corner_text(last) or left
end

local function line_with(line, parts, stays)
  local out = {}
  for index, part in ipairs(parts) do
    local text = part.broken and part.left or part.left .. (part.equals or "=") .. part.right
    out[index] = (part.before or "") .. text .. (part.after or "")
  end
  local head = line:match("^[ \t]*#%+%a+:")
  if #out == 0 then return stays and head or nil end
  return head .. " " .. tables.trim(table.concat(out, "::"))
end

local function adapted(line, sheet, moves, stays)
  local parts, changed = {}, false
  for _, part in ipairs(M.parts(line)) do
    local left = part.broken and part.left or moved_target(part.left, sheet, moves)
    local right = part.right and rewrite(part.right, sheet, moved_reference(moves))
    changed = changed or left ~= part.left or right ~= part.right
    if left then parts[#parts + 1] = vim.tbl_extend("force", part, { left = left, right = right }) end
  end
  if not changed then return line end
  return line_with(line, parts, stays)
end

local function move_of(before, after)
  local places = {}
  for index, each in ipairs(after) do places[each] = index end
  return function(at)
    if at > #before then return at + #after - #before end
    return places[before[at]]
  end
end

function M.follow(model, change)
  local found = false
  for _, line in ipairs(model.after) do found = found or M.parts(line) ~= nil end
  if not found then return change() end
  local rows, cells = {}, nil
  for _, row in ipairs(model.rows) do
    if row.cells then
      rows[#rows + 1] = row
      cells = cells or row.cells
    end
  end
  for column = #(cells or {}) + 1, model.columns do cells[column] = { text = "" } end
  local sheet, columns = sheet_of(model), vim.list_slice(cells or {}, 1, #(cells or {}))
  sheet.names = { columns = {}, fields = {}, values = {} }
  local one, other = change()
  local rows_now = vim.tbl_filter(function(row) return row.cells ~= nil end, model.rows)
  local moves = { row = move_of(rows, rows_now), column = move_of(columns, cells or {}) }
  local after = {}
  for index, line in ipairs(model.after) do
    local below = model.after[index + 1]
    if M.parts(line) then line = adapted(line, sheet, moves, below ~= nil and M.parts(below) ~= nil) end
    after[#after + 1] = line
  end
  model.after = after
  return one, other
end

function M.formula_at(lines, line, row, column)
  return guarded(function()
    local sheet = new_sheet(lines)
    local index, found = sheet.lines[row], nil
    if not index then refuse("this line has no fields") end
    for position, part in ipairs(M.parts(line or "#+TBLFM:")) do
      local targets, whole = quiet(targets_of, part, sheet)
      if whole == column and not found then found = { part = position, right = part.right } end
      for _, target in ipairs(targets or {}) do
        if target[1] == index and target[2] == column then found = { part = position, right = part.right, field = true } end
      end
    end
    found = found or {}
    found.column, found.place = "$" .. column, ("@%d$%d"):format(index, column)
    return found
  end)
end

function M.store(lines, line, found, right, field, stays)
  local sheet = new_sheet(lines)
  local parts = M.parts(line or "#+TBLFM:")
  local left = field and found.place or found.column
  right = rewrite(trim(right), sheet, function(reference, raw)
    if not reference.first.letters then return raw end
    return corner_text(reference.first) .. (reference.last and ".." .. corner_text(reference.last) or "")
  end)
  if found.part and (found.field or false) == (field or false) then
    if right == "" then table.remove(parts, found.part) else parts[found.part].right = right end
  elseif right ~= "" then
    parts[#parts + 1] = { left = left, right = right }
  end
  return line_with(line or sheet.model.indent .. "#+TBLFM:", parts, stays), #parts == 0
end

function M.cells_used(lines, right, row, column, most)
  return guarded(function()
    local sheet, out = new_sheet(lines), {}
    local here = { line = row, column = column }
    for _, item in ipairs(find_references((halves(right:sub(1, LIMITS.formula))), sheet)) do
      if item.reference and not only_name(item.reference, sheet) then
        quiet(function()
          local top, left, bottom, last = rectangle(item.reference, sheet, here, item.text)
          for index = top, bottom do
            for at = left, last do
              if #out >= most then return end
              out[#out + 1] = { sheet.data[index].line, at }
            end
          end
        end)
      end
    end
    return out
  end) or {}
end

return M
