local inline = require("straps-org.inline")
local parse = require("straps-org.parse")
local tables = require("straps-org.table")

local M = {}
local api, fn = vim.api, vim.fn

local WHOLE = {}
for name in ("link timestamp code verbatim macro target radio cookie latex citation call source snippet"):gmatch("%S+") do
  WHOLE[name] = true
end

local STARTS = { "^[-+*]$", "^%w+[.)]$", "^%*+$", "^#", "^|", "^:", "^\\begin{", "^\\%[", "^%$%$", "^%[fn:", "^%%%%%(", "^CLOCK:",
  "^SCHEDULED:", "^DEADLINE:", "^CLOSED:", "^%-%-%-%-%-+$" }

local function opens_element(word)
  for _, pattern in ipairs(STARTS) do if word:upper():find(pattern) or word:find(pattern) then return true end end
  return false
end

local function words_of(text)
  local held = {}
  local function visit(nodes)
    for _, node in ipairs(nodes) do if WHOLE[node.type] then held[#held + 1] = node else visit(node.children or {}) end end
  end
  visit(inline.parse(text))
  local out, from, at, position = {}, nil, 1, 1
  while at <= #text do
    while held[position] and held[position].last < at do position = position + 1 end
    local node = held[position]
    if node and at > node.first then
      from, at = from or at, node.last + 1
    elseif text:find("^%s", at) then
      if from then out[#out + 1] = text:sub(from, at - 1) end
      from, at = nil, at + 1
    else
      from, at = from or at, at + 1
    end
  end
  if from then out[#out + 1] = text:sub(from) end
  local joined = {}
  for _, word in ipairs(out) do
    word = word:gsub("[ \t]*\n[ \t]*", " ")
    if #joined > 0 and joined[#joined]:find("\\\\$") then joined[#joined] = joined[#joined] .. " " .. word else
      joined[#joined + 1] = word
    end
  end
  return joined
end

function M.fill(text, width, first, rest)
  local out, line, size = {}, first, fn.strdisplaywidth(first)
  local empty = true
  for _, word in ipairs(words_of(text)) do
    local length = fn.strdisplaywidth(word)
    if not empty and size + 1 + length > width and not opens_element(word) then
      out[#out + 1], line, size, empty = line, rest, fn.strdisplaywidth(rest), true
    end
    line, size = line .. (empty and "" or " ") .. word, size + length + (empty and 0 or 1)
    empty = false
  end
  out[#out + 1] = line
  return out
end

local function shape(outline)
  local out = {}
  local function visit(nodes, depth)
    for _, node in ipairs(nodes or {}) do
      out[#out + 1] = depth .. node.type
      visit(node.children, depth + 1)
    end
  end
  visit(parse.section(outline, nil).elements, 0)
  for _, heading in ipairs(outline.headings) do
    out[#out + 1] = heading.title
    visit(parse.section(outline, heading).elements, 0)
  end
  return out
end

local function parts(line, row, item)
  local first, text = line:match("^([ \t]*)(.*)$")
  if not item or item.row ~= row then return first, text, first end
  first = line:sub(1, item.content)
  local hanging = item.tag and line:sub(1, item.columns.bullet[2]) .. " " or first
  return first, line:sub(item.content + 1), (" "):rep(fn.strdisplaywidth(hanging))
end

local function paragraph(lines, node, item, width)
  local from, to = node.row, node.end_row
  while to > from and not lines[to]:find("%S") do to = to - 1 end
  local first, text, rest = parts(lines[from + 1], from, item)
  local out, part = {}, { text }
  local function finish()
    vim.list_extend(out, M.fill(table.concat(part, "\n"), width, first, rest))
    first, part = rest, {}
  end
  for row = from + 1, to - 1 do
    if lines[row]:find("\\\\[ \t]*$") then finish() end
    part[#part + 1] = lines[row + 1]:match("^[ \t]*(.*)$")
  end
  finish()
  return { from = from, to = to, lines = out }
end

function M.hunks(outline, from, to, width)
  local lines, out = outline.lines, {}
  local function visit(nodes, item, in_drawer)
    for _, node in ipairs(nodes or {}) do
      if node.end_row > from and (node.affiliated_row or node.row) <= to then
        if in_drawer and node.type ~= "clock" then
          visit(node.children, nil, true)
        elseif node.type == "paragraph" and node.row <= to then
          out[#out + 1] = paragraph(lines, node, item, width)
        elseif node.type == "table" then
          local stop = node.end_row
          while stop > node.row and not lines[stop]:find("^[ \t]*|") do stop = stop - 1 end
          out[#out + 1] = { from = node.row, to = stop, lines = tables.write(tables.read(vim.list_slice(lines, node.row + 1, stop))) }
        elseif node.type == "clock" then
          local line = require("straps-org.clock").total_line(lines[node.row + 1])
          if line then out[#out + 1] = { from = node.row, to = node.row + 1, lines = { line } } end
        elseif node.type ~= "verse" then
          visit(node.children, node.type == "item" and node or nil, node.type == "drawer")
        end
      end
    end
  end
  local seen = {}
  for row = from, to do
    local heading = parse.at(outline, row)
    local key = heading or outline.preamble
    if not seen[key] then
      seen[key] = true
      visit(parse.section(outline, heading).elements)
    end
  end
  return out
end

local function surroundings(outline, row)
  local heading = parse.at(outline, row)
  local start = heading and heading.row or 0
  local stop = heading and heading.section_end or outline.headings[1] and outline.headings[1].row or #outline.lines
  local elements = parse.section(outline, heading).elements
  for index, node in ipairs(elements) do
    if row >= (node.affiliated_row or node.row) and row < node.end_row then
      local before, after = elements[index - 1], elements[index + 1]
      return before and (before.affiliated_row or before.row) or start, after and after.end_row or stop
    end
  end
  return start, stop
end

local MOST_WRITES = 40

local function in_few_writes(hunks, lines)
  if #hunks <= MOST_WRITES then return hunks end
  local out, size = {}, math.ceil(#hunks / MOST_WRITES)
  for index, hunk in ipairs(hunks) do
    local last = out[#out]
    if (index - 1) % size == 0 then
      out[#out + 1] = { from = hunk.from, to = hunk.to, lines = vim.list_slice(hunk.lines) }
    else
      vim.list_extend(vim.list_extend(last.lines, lines, last.to + 1, hunk.from), hunk.lines)
      last.to = hunk.to
    end
  end
  return out
end

function M.apply(buf, from, to, width)
  local state = require("straps-org.draw").parsed(buf)
  local hunks = M.hunks(state.outline, from, to, width)
  local lines = state.outline.lines
  hunks = vim.tbl_filter(function(hunk) return not vim.deep_equal(vim.list_slice(lines, hunk.from + 1, hunk.to), hunk.lines) end, hunks)
  if #hunks == 0 then return end
  local start, stop = surroundings(state.outline, hunks[1].from), select(2, surroundings(state.outline, hunks[#hunks].from))

  local function shape_with(list)
    local new, at = {}, start
    for _, hunk in ipairs(list) do
      vim.list_extend(new, lines, at + 1, hunk.from)
      vim.list_extend(new, hunk.lines)
      at = hunk.to
    end
    return shape(parse.outline(vim.list_extend(new, lines, at + 1, stop), state.settings))
  end

  local before = shape_with({})
  local function safe(list)
    if #list == 0 or vim.deep_equal(before, shape_with(list)) then return list end
    if #list == 1 then return {} end
    local middle = math.floor(#list / 2)
    return vim.list_extend(vim.list_slice(safe(vim.list_slice(list, 1, middle))), safe(vim.list_slice(list, middle + 1)))
  end
  hunks = in_few_writes(safe(hunks), lines)
  for position = #hunks, 1, -1 do
    local hunk = hunks[position]
    api.nvim_buf_set_lines(buf, hunk.from, hunk.to, false, hunk.lines)
  end
end

local function paragraph_at(outline, row)
  local heading = parse.at(outline, row)
  if heading and heading.row == row then return nil end
  local found, holder
  local function visit(nodes, item)
    for _, node in ipairs(nodes or {}) do
      if row >= node.row and row < node.end_row then
        found, holder = node, item
        if node.type ~= "verse" and node.type ~= "drawer" then visit(node.children, node.type == "item" and node or nil) end
      end
    end
  end
  visit(parse.section(outline, heading).elements)
  if found and found.type == "paragraph" then return found, holder end
end

local function split_typed(width)
  local cursor, char = api.nvim_win_get_cursor(0), vim.v.char
  local row, at = cursor[1] - 1, cursor[2] + 1
  local node, item = paragraph_at(require("straps-org.draw").parsed(0).outline, row)
  if not node then return 0 end
  if char == "" or not vim.bo.formatoptions:find("t") or fn.mode():find("^R") then return 1 end
  local line = api.nvim_get_current_line()
  line = line:sub(1, at - 1) .. char .. line:sub(at)
  local first, _, rest = parts(line, row, item)
  if at <= #first then return 0 end
  local out = {}
  while true do
    local kept = M.fill(line:sub(#first + 1), width, first, rest)
    if #kept == 1 then break end
    local stop = #first
    for _ = 1, #kept[1]:sub(#first + 1):gsub("%s", "") do stop = line:find("%S", stop + 1) end
    local from = line:find("%S", stop + 1)
    out[#out + 1] = line:sub(1, stop)
    if at >= from then row, at = row + 1, #rest + at - from + 1 end
    line, first = rest .. line:sub(from), rest
  end
  if #out == 0 then return 0 end
  out[#out + 1] = line
  local mine = row - cursor[1] + 2
  out[mine] = out[mine]:sub(1, at - 1) .. out[mine]:sub(at + #char)
  api.nvim_buf_set_lines(0, cursor[1] - 1, cursor[1], false, out)
  api.nvim_win_set_cursor(0, { row + 1, at - 1 })
  return 0
end

local function width_here() return vim.bo.textwidth > 0 and vim.bo.textwidth or 79 end

function M.formatexpr()
  if fn.mode():find("^[iR]") then return split_typed(width_here()) end
  if fn.mode():find("^c") then return 1 end
  local count, last = api.nvim_buf_line_count(0), vim.v.lnum + vim.v.count - 1
  M.apply(api.nvim_get_current_buf(), vim.v.lnum - 1, last - 1, width_here())
  last = math.max(1, last + api.nvim_buf_line_count(0) - count)
  api.nvim_win_set_cursor(0, { last, #api.nvim_buf_get_lines(0, last - 1, last, false)[1]:match("^%s*") })
  return 0
end

local place

function M.operator()
  M.apply(api.nvim_get_current_buf(), fn.line("'[") - 1, fn.line("']") - 1, width_here())
  local kept
  kept, place = place, nil
  if kept then api.nvim_win_set_cursor(0, { math.min(kept[1], api.nvim_buf_line_count(0)), kept[2] }) end
end

function M.keep_place(keys)
  place = api.nvim_win_get_cursor(0)
  vim.go.operatorfunc = "v:lua.require'straps-org.format'.operator"
  return keys
end

return M
