local M = {}

local display = require("straps-org.chars").width

function M.bounds(text)
  local first, last = text:find("[^ \t]") or #text + 1, #text
  while last >= first and (text:byte(last) == 32 or text:byte(last) == 9) do last = last - 1 end
  return first, last
end

local function trim(text) return text:sub(M.bounds(text)) end

M.trim = trim

local function is_rule(line) return line:find("^[ \t]*|%-") ~= nil end

local function read_cells(line)
  local cells, at = {}, line:find("|", 1, true) + 1
  while at <= #line do
    local stop = line:find("|", at, true)
    if not stop and not line:find("[^ \t]", at) then break end
    local last = (stop or #line + 1) - 1
    local text = line:sub(at, last)
    local content = trim(text)
    local first = content == "" and at + (text:sub(1, 1) == " " and 1 or 0) or at + #text:match("^[ \t]*")
    cells[#cells + 1] = { text = content, first = first - 1, last = first - 1 + #content, from = at - 1, to = last }
    at = last + 2
  end
  if #cells == 0 then cells[1] = { text = "", first = #line, last = #line, from = #line, to = #line } end
  return cells
end

local function cookie(text) return text:match("^<([lrc]?)%d*>$") end

local function is_cookie_row(cells)
  local found = false
  for _, cell in ipairs(cells) do
    if cell.text ~= "" and not cookie(cell.text) then return false end
    found = found or cell.text ~= ""
  end
  return found
end

local NUMBER = { "^[-+]?%d[%d.,]*%%?$", "^[-+]?%.%d+$", "^[-+]?[%d.]+[eE][-+]?%d+$", "^%d+:%d%d$", "^%d+:%d%d:%d%d$" }

local function is_number(text)
  for _, pattern in ipairs(NUMBER) do if text:find(pattern) then return true end end
  return false
end

local SIDES = { l = "left", r = "right", c = "center" }

local function alignments(model)
  local out = {}
  for column = 1, model.columns do
    local numbers, filled, chosen = 0, 0, nil
    for _, row in ipairs(model.rows) do
      local text = row.cells and row.cells[column] and row.cells[column].text or ""
      local side = cookie(text)
      if side then
        chosen = SIDES[side] or chosen
      elseif text ~= "" then
        filled = filled + 1
        if is_number(text) then numbers = numbers + 1 end
      end
    end
    out[column] = chosen or (filled > 0 and numbers / filled >= 0.5 and "right" or "left")
  end
  return out
end

function M.read(lines)
  local model = { rows = {}, after = {}, columns = 0, indent = lines[1]:match("^[ \t]*") }
  for index, line in ipairs(lines) do
    if not line:find("^[ \t]*|") then
      model.after = vim.list_slice(lines, index)
      break
    end
    local row = is_rule(line) and { rule = true } or { cells = read_cells(line) }
    if row.cells then
      model.columns = math.max(model.columns, #row.cells)
      row.cookies = is_cookie_row(row.cells)
    end
    model.rows[index] = row
  end
  if model.columns == 0 then model.columns = math.max(1, select(2, lines[1]:gsub("%+", "")) + 1) end
  model.sides = alignments(model)
  return model
end

function M.header_rows(model)
  for index, row in ipairs(model.rows) do
    if row.rule and index > 1 then
      for after = index + 1, #model.rows do if model.rows[after].cells then return index - 1 end end
      return 0
    end
  end
  return 0
end

local function padded(text, width, side)
  local missing = width - display(text)
  local before = side == "right" and missing or side == "center" and math.floor(missing / 2) or 0
  return (" "):rep(before) .. text .. (" "):rep(missing - before)
end

M.padded = padded

function M.write(model)
  model.sides = alignments(model)
  local widths = {}
  for column = 1, model.columns do
    widths[column] = 1
    for _, row in ipairs(model.rows) do
      if row.cells and row.cells[column] then widths[column] = math.max(widths[column], display(row.cells[column].text)) end
    end
  end
  local out = {}
  for index, row in ipairs(model.rows) do
    local parts = {}
    for column, width in ipairs(widths) do
      if row.rule then
        parts[column] = ("-"):rep(width + 2)
      else
        parts[column] = " " .. padded(row.cells[column] and row.cells[column].text or "", width, model.sides[column]) .. " "
      end
    end
    out[index] = model.indent .. "|" .. table.concat(parts, row.rule and "+" or "|") .. "|"
  end
  return vim.list_extend(out, model.after)
end

local function empty_row(model)
  local cells = {}
  for column = 1, model.columns do cells[column] = { text = "" } end
  return { cells = cells }
end

local function escape(text) return trim((text:gsub("[\r\n]+", " "):gsub("|", "\\vert{}"))) end

function M.shown(text) return (text:gsub("\\vert{}", "|"):gsub("\\vert%f[^%a]", "|")) end

function M.set(model, index, column, text)
  local cells = assert(model.rows[index].cells, "a rule line has no cells")
  for at = #cells + 1, column do cells[at] = { text = "" } end
  cells[column].text = escape(text)
end

function M.insert_row(model, index) table.insert(model.rows, index, empty_row(model)) end

function M.insert_rule(model, index) table.insert(model.rows, index, { rule = true }) end

function M.delete_row(model, index) table.remove(model.rows, index) end

function M.move_row(model, index, by)
  local target = index + by
  if not model.rows[target] then return false end
  model.rows[index], model.rows[target] = model.rows[target], model.rows[index]
  return true
end

local function each_full_row(model, visit)
  for _, row in ipairs(model.rows) do
    if row.cells then
      for at = #row.cells + 1, model.columns do row.cells[at] = { text = "" } end
      visit(row.cells)
    end
  end
end

function M.insert_column(model, column)
  each_full_row(model, function(cells) table.insert(cells, column, { text = "" }) end)
  model.columns = model.columns + 1
end

function M.delete_column(model, column)
  if model.columns == 1 then return false end
  each_full_row(model, function(cells) table.remove(cells, column) end)
  model.columns = model.columns - 1
  return true
end

function M.move_column(model, column, by)
  local target = column + by
  if target < 1 or target > model.columns then return false end
  each_full_row(model, function(cells) cells[column], cells[target] = cells[target], cells[column] end)
  return true
end

local function sort_key(text)
  local sign, hours, minutes, seconds = text:match("^([+-]?)(%d+):(%d%d):?(%d*)$")
  if hours then
    local total = hours * 60 + minutes + (tonumber(seconds) or 0) / 60
    return sign == "-" and -total or total, text:lower()
  end
  local digits = text:gsub(",", ""):gsub("%%$", ""):gsub("^%+", "")
  return digits:find("^-?%.?%d") and not digits:find("[xX]") and tonumber(digits) or nil, text:lower()
end

function M.sort(model, index, column, descending)
  local first, last = index, index
  if not model.rows[index].cells then return false end
  while model.rows[first - 1] and model.rows[first - 1].cells do first = first - 1 end
  while model.rows[last + 1] and model.rows[last + 1].cells do last = last + 1 end
  local group = vim.list_slice(model.rows, first, last)
  for at, row in ipairs(group) do
    row.at, row.number, row.key = at, sort_key(row.cells[column] and row.cells[column].text or "")
  end
  table.sort(group, function(a, b)
    if descending then a, b = b, a end
    if a.number ~= b.number then return a.number ~= nil and (b.number == nil or a.number < b.number) end
    if a.key ~= b.key then return a.key < b.key end
    if descending then return b.at < a.at end
    return a.at < b.at
  end)
  for at, row in ipairs(group) do model.rows[first + at - 1] = row end
  return true
end

local function split_quoted(line, separator)
  local out, at = {}, 1
  while true do
    local opening = line:match('^ *()"', at)
    if opening then
      local parts, from = {}, opening + 1
      while true do
        local quote = line:find('"', from, true)
        if not quote then return nil end
        parts[#parts + 1] = line:sub(from, quote - 1)
        if line:sub(quote + 1, quote + 1) ~= '"' then
          at = line:match("^ *()", quote + 1)
          break
        end
        parts[#parts + 1], from = '"', quote + 2
      end
      out[#out + 1] = table.concat(parts)
      if at > #line then return out end
      if line:sub(at, at) ~= separator then return nil end
      at = at + 1
    else
      local stop = line:find(separator, at, true)
      out[#out + 1] = line:sub(at, (stop or 0) - 1)
      if not stop then return out end
      at = stop + 1
    end
  end
end

local function same_fields(lines, separator)
  local count
  for _, line in ipairs(lines) do
    if line:find("%S") then
      local fields = #(split_quoted(trim(line), separator) or {})
      if fields < 2 or count and count ~= fields then return false end
      count = fields
    end
  end
  return count ~= nil
end

local function separator_of(lines)
  local all = table.concat(lines, "\n")
  if all:find("\t", 1, true) then return "\t" end
  for _, separator in ipairs({ ";", "," }) do if same_fields(lines, separator) then return separator end end
  if vim.iter(lines):all(function(line) return not line:find("%S") or line:find("%S%s%s+%S") ~= nil end) then return nil end
  return all:find(",", 1, true) and "," or all:find(";", 1, true) and ";" or nil
end

function M.from_text(lines)
  if vim.iter(lines):all(function(line) return line:find("^%s*|") ~= nil end) then return M.write(M.read(lines)) end
  local separator = separator_of(lines)
  local model = { rows = {}, after = {}, columns = 1, indent = lines[1]:match("^[ \t]*") }
  for _, line in ipairs(lines) do
    local text = trim(line)
    local parts = separator and split_quoted(separator == "\t" and line or text, separator) or vim.split(text,
      separator and separator or "%s%s+")
    local cells = {}
    for column, part in ipairs(parts) do cells[column] = { text = escape(part) } end
    model.rows[#model.rows + 1] = { cells = cells }
    model.columns = math.max(model.columns, #cells)
  end
  return M.write(model)
end

function M.new(columns, rows)
  local model = { rows = {}, after = {}, columns = columns, indent = "" }
  for index = 1, rows do model.rows[index] = empty_row(model) end
  table.insert(model.rows, 2, { rule = true })
  return M.write(model)
end

return M
