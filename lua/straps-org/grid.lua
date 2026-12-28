local chars = require("straps-org.chars")
local decorate = require("straps-org.decorate")
local tables = require("straps-org.table")

local M = {}
local display, chars_of = chars.width, chars.clusters
local LINE = "StrapsOrgFaint"
local PLAIN = "^[%w%s.,]*$"

local sizes, held = {}, 0

local function styled(line, cell, context)
  local text = line:sub(cell.first + 1, cell.last)
  local hidden, groups, inserted, drawer = {}, {}, {}, {}
  function drawer.hide(first, last) for at = first, last - 1 do hidden[at] = true end end
  function drawer.color(first, last, group) for at = first, last - 1 do groups[at] = group end end
  function drawer.insert(at, chunks) inserted[at] = vim.list_extend(inserted[at] or {}, chunks) end
  function drawer.replace(first, last, chunks)
    drawer.hide(first, last)
    drawer.insert(first, chunks)
  end
  if not text:find(PLAIN) then decorate.text(text, context or "cell", drawer) end
  local out = {}
  local function add(chars, group)
    for _, char in ipairs(chars_of(chars)) do out[#out + 1] = { char, group, width = display(char) } end
  end
  local at, after = 1, 1
  for _, char in ipairs(chars_of(text)) do
    at, after = after, after + #char
    for _, chunk in ipairs(inserted[at - 1] or {}) do add(chunk[1], chunk[2]) end
    if not hidden[at - 1] then add(char == "\t" and " " or char, groups[at - 1]) end
  end
  return out
end

function M.chunks(text, context, base)
  return vim.tbl_map(function(char)
    return { char[1], char[2] and { base, char[2] } or base }
  end, styled(text, { first = 0, last = #text }, context))
end

local function measure(chars)
  local total, word, longest = 0, 0, 0
  for _, char in ipairs(chars) do
    total = total + char.width
    word = char[1] == " " and 0 or word + char.width
    longest = math.max(longest, word)
  end
  return total, longest
end

local function size_of(line, cell)
  local known = sizes[cell.text]
  if not known then
    if cell.text:find(PLAIN) then
      local longest = 0
      for word in cell.text:gmatch("[^%s]+") do longest = math.max(longest, #word) end
      known = { #cell.text, longest }
    else
      known = { measure(styled(line, cell)) }
    end
    if held > 50000 then sizes, held = {}, 0 end
    sizes[cell.text], held = known, held + 1
  end
  return known[1], known[2]
end

local function wrap(chars, width)
  local lines, line, used, space = {}, {}, 0, nil
  for _, char in ipairs(chars) do
    local breaks = used + char.width > width
    if breaks and char[1] == " " then
      lines[#lines + 1], line, used, space = line, {}, 0, nil
    else
      if breaks and #line > 0 then
        local rest = space and vim.list_slice(line, space + 1) or {}
        lines[#lines + 1] = space and vim.list_slice(line, 1, space - 1) or line
        line, used, space = rest, 0, nil
        for _, moved in ipairs(rest) do used = used + moved.width end
      end
      if char[1] ~= " " or #line > 0 then
        line[#line + 1], used = char, used + char.width
        if char[1] == " " then space = #line end
      end
    end
  end
  lines[#lines + 1] = line
  return lines
end

function M.split(chunks, width)
  local chars, out = {}, {}
  for _, chunk in ipairs(chunks) do
    local text = chunk[1]:gsub("\t", " ")
    for _, char in ipairs(chars_of(text)) do chars[#chars + 1] = { char, chunk[2], width = display(char) } end
  end
  for index, line in ipairs(wrap(chars, width)) do
    out[index] = {}
    for _, char in ipairs(line) do
      local last = out[index][#out[index]]
      if last and last[2] == char[2] then last[1] = last[1] .. char[1] else table.insert(out[index], { char[1], char[2] }) end
    end
  end
  return out
end

local function fit(natural, least, available)
  local total = 0
  for _, width in ipairs(natural) do total = total + width end
  for _, floor in ipairs({ least, vim.tbl_map(function() return 1 end, least) }) do
    while total > available do
      local widest
      for column, width in ipairs(natural) do
        if width > floor[column] and (not widest or width > natural[widest]) then widest = column end
      end
      if not widest then break end
      natural[widest], total = natural[widest] - 1, total - 1
    end
  end
  return natural
end

function M.lay(lines, width)
  local model = tables.read(lines)
  local out = { model = model, header = tables.header_rows(model) }
  local natural, least = {}, {}
  for column = 1, model.columns do natural[column], least[column] = 1, 1 end
  for index, row in ipairs(model.rows) do
    if row.cells and not row.cookies then
      for column, cell in ipairs(row.cells) do
        local total, word = size_of(lines[index], cell)
        natural[column], least[column] = math.max(natural[column], total), math.max(least[column], math.min(word, 16))
      end
    end
  end
  model.indent = (" "):rep(display(model.indent, require("straps-org.chars").tab_stops(0)))
  out.indent = #model.indent
  local available = width - out.indent - 3 * model.columns - 1
  if available < model.columns then return nil end
  out.widths, out.lines = fit(natural, least, available), lines
  local all = 0
  for _, size in ipairs(out.widths) do all = all + size + 3 end
  out.width = all + 1 + out.indent
  return out
end

local function rule(layout, left, middle, right)
  local parts = vim.tbl_map(function(width) return ("─"):rep(width + 2) end, layout.widths)
  return { { layout.model.indent .. left .. table.concat(parts, middle) .. right, LINE } }
end

function M.top(layout) return rule(layout, "┌", "┬", "┐") end
function M.bottom(layout) return rule(layout, "└", "┴", "┘") end

local function cell_line(chars, width, side, base, selected)
  local used = 0
  for _, char in ipairs(chars) do used = used + char.width end
  local missing = width - used
  local before = side == "right" and missing or side == "center" and math.floor(missing / 2) or 0
  local out = { { (" "):rep(before + 1), selected } }
  for _, char in ipairs(chars) do
    local groups = {}
    for _, group in ipairs({ base or false, char[2] or false, selected or false }) do if group then groups[#groups + 1] = group end end
    out[#out + 1] = { char[1], #groups > 0 and groups or nil }
  end
  out[#out + 1] = { (" "):rep(missing - before + 1), selected }
  return out
end

function M.gap(layout)
  local chunks = { { layout.model.indent .. "│", LINE } }
  for _, width in ipairs(layout.widths) do vim.list_extend(chunks, { { (" "):rep(width + 2) }, { "│", LINE } }) end
  return chunks
end

function M.row(layout, index, selected)
  local row, model = layout.model.rows[index], layout.model
  if row.rule then return { rule(layout, "├", "┼", "┤") } end
  local pieces, height = {}, 1
  for column, width in ipairs(layout.widths) do
    local cell = row.cells[column]
    pieces[column] = wrap(cell and styled(layout.lines[index], cell) or {}, width)
    height = math.max(height, #pieces[column])
  end
  local base = row.cookies and LINE or index <= layout.header and "StrapsOrgTitle" or nil
  local out = {}
  for line = 1, height do
    local chunks = { { model.indent .. "│", LINE } }
    for column, width in ipairs(layout.widths) do
      vim.list_extend(chunks, cell_line(pieces[column][line] or {}, width, model.sides[column], base,
        selected == column and "Visual" or nil))
      chunks[#chunks + 1] = { "│", LINE }
    end
    out[line] = chunks
  end
  return out
end

function M.column_start(layout, column)
  local at = layout.indent + 2
  for before = 1, column - 1 do at = at + layout.widths[before] + 3 end
  return at
end

function M.column_at(layout, x)
  for column = #layout.widths, 1, -1 do if x >= M.column_start(layout, column) - 1 then return column end end
  return 1
end

function M.cell_at(layout, index, col)
  local cells = layout.model.rows[index].cells
  if not cells then return 1 end
  for column, cell in ipairs(cells) do if col <= cell.to then return column end end
  return #cells
end

return M
