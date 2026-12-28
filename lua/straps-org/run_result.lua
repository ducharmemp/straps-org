local code = require("straps-org.run_code")
local config = require("straps-org.config")
local disk = require("straps-org.disk")
local parse = require("straps-org.parse")
local source = require("straps-org.source")
local tables = require("straps-org.table")

local M = {}
local FEW = 9
local WRONG = "�"

local function whole_characters(line)
  if disk.is_utf8(line) then return line end
  local out, at = {}, 1
  while at <= #line do
    local size
    for _, length in ipairs({ 1, 2, 3, 4 }) do
      if at + length - 1 <= #line and disk.is_utf8(line:sub(at, at + length - 1)) then size = length break end
    end
    out[#out + 1] = size and line:sub(at, at + size - 1) or WRONG
    at = at + (size or 1)
  end
  return table.concat(out)
end

local function cut_text(text, most)
  local count, stop = 0, nil
  for at = 1, #text do
    if text:byte(at) == 10 then
      count = count + 1
      if count == most then stop = at end
    end
  end
  if #text > 0 and text:byte(#text) ~= 10 then count = count + 1 end
  return stop and text:sub(1, stop) or text, count
end

local function cut_list(list, most)
  if not most or #list <= most then return list end
  return vim.list_slice(list, 1, most), #list - most
end

function M.lines(text, most)
  text = text:gsub("\r\n", "\n"):gsub("\27%][^\7\27]*\7", ""):gsub("\27%][^\7\27]*\27\\", ""):gsub("\27%[[0-?]*[ -/]*[@-~]", "")
  local count
  if most then text, count = cut_text(text, most) end
  local lines = vim.split(text, "\n", { plain = true })
  if lines[#lines] == "" then lines[#lines] = nil end
  local cleaned = vim.tbl_map(function(line)
    local last = #line
    while line:byte(last) == 13 do last = last - 1 end
    return (whole_characters(line:sub(1, last)):gsub("[%z\1-\8\11-\31\127]", WRONG))
  end, lines)
  return cleaned, math.max(0, (count or #lines) - #lines)
end

local function cell(text)
  if text == nil or text == vim.NIL then return "" end
  if type(text) == "table" then text = vim.inspect(text) end
  return (table.concat(M.lines(text), " "):gsub("|", "\\vert{}"))
end

local function split_row(line)
  if line:find("\t", 1, true) then return vim.split(line, "\t", { plain = true }) end
  return vim.split(vim.trim(line), "%s+")
end

function M.read(item, out, most)
  local words = item.words
  local value, more
  if item.is_wrapped then
    local ok, decoded = pcall(vim.json.decode, out)
    if not ok then return nil, "the block gave no value" end
    if decoded == vim.NIL then return { kind = "text", lines = {} } end
    if type(decoded) ~= "table" then
      out = decoded:sub(-1) == "\n" and decoded or decoded .. "\n"
      value, more = M.lines(decoded, most)
    elseif words.type == "scalar" or words.type == "verbatim" then
      decoded, more = cut_list(decoded, most)
      local parts = vim.tbl_map(function(each)
        return type(each) == "table" and table.concat(vim.tbl_map(cell, each), "\t") or cell(each)
      end, decoded)
      return { kind = "text", lines = parts, more = more }
    elseif words.type == "list" then
      decoded, more = cut_list(decoded, most)
      return { kind = "list", more = more, items = vim.tbl_map(function(each)
        return type(each) == "table" and table.concat(vim.tbl_map(cell, each), " ") or cell(each)
      end, decoded) }
    else
      local is_nested = vim.iter(decoded):any(function(each) return type(each) == "table" end)
      if is_nested then decoded, more = cut_list(decoded, most) end
      local rows = is_nested and vim.tbl_map(function(each)
        if each == vim.NIL then return "rule" end
        return vim.tbl_map(cell, type(each) == "table" and each or { each })
      end, decoded) or { vim.tbl_map(cell, decoded) }
      if #decoded == 0 then return { kind = "text", lines = {} } end
      return { kind = "table", rows = rows, more = more }
    end
  end
  if not value then value, more = M.lines(out, most) end
  if more == 0 then more = nil end
  local asks_table = words.type == "table" or words.type == "vector"
  local is_plain = words.type or words.form
  local guesses = code.is_shell(item.language) and words.collection == "value" and not is_plain and #value + (more or 0) > 1
  if #value > 0 and (asks_table or guesses) then
    return { kind = "table", more = more, rows = vim.tbl_map(function(line) return vim.tbl_map(cell, split_row(line)) end, value) }
  end
  if words.type == "list" then return { kind = "list", items = value, more = more } end
  return { kind = "text", lines = value, more = more, bytes = out }
end

function M.as_text(result, separator)
  if result.kind == "text" then return result.lines end
  if result.kind == "list" then return result.items end
  local out = {}
  for _, row in ipairs(result.rows) do
    if row ~= "rule" then
      out[#out + 1] = table.concat(vim.tbl_map(function(text) return (text:gsub("\\vert{}", "|")) end, row), separator or "\t")
    end
  end
  return out
end

local function is_formula(line) return line:lower():find("^[ \t]*#%+tblfm:") ~= nil end

local function split_formulas(lines)
  local last = #lines
  while last > 0 and is_formula(lines[last]) do last = last - 1 end
  return vim.list_slice(lines, 1, last), vim.list_slice(lines, last + 1)
end

local HOLDS_FORMULAS = { table = true, drawer = true, quote = true, center = true, special = true }

local function formulas_of(outline, found)
  if not found or not HOLDS_FORMULAS[found.kind] then return {} end
  local lines = vim.tbl_filter(is_formula, vim.list_slice(outline.lines, found.first + 1, found.last))
  return vim.tbl_map(vim.trim, lines)
end

local function loss(old, new)
  local kept = {}
  for _, line in ipairs(new) do kept[vim.trim(line)] = true end
  local lost = vim.tbl_filter(function(line) return not kept[line] end, old)
  if #lost == 0 then return nil end
  local what = #lost == 1 and "this formula line of the earlier result is" or "these formula lines of the earlier result are"
  return ("%s removed: %s"):format(what, table.concat(lost, " "))
end

local function table_lines(rows, header)
  local out = {}
  if header and rows[1] and rows[1] ~= "rule" and #rows[1] == #header then
    out = { "| " .. table.concat(vim.tbl_map(cell, header), " | ") .. " |", "|-" }
  end
  for _, row in ipairs(rows) do out[#out + 1] = row == "rule" and "|-" or "| " .. table.concat(row, " | ") .. " |" end
  if #out == 0 then return out end
  return tables.write(tables.read(out))
end

local function block_of(name, lines, literal)
  if literal then lines = vim.tbl_map(source.escaped_line, lines) end
  local out = vim.list_extend({ "#+begin_" .. name }, lines)
  out[#out + 1] = "#+end_" .. name:match("^%S+")
  return out
end

local function in_drawer(lines)
  local out = vim.list_extend({ ":results:" }, lines)
  out[#out + 1] = ":end:"
  return out
end

local function plain(lines)
  if #lines > FEW then return block_of("example", lines, true), "example" end
  return vim.tbl_map(function(line) return line == "" and ":" or ": " .. line end, lines), "fixed"
end

local BLOCKS = { center = "center", comment = "comment-block", quote = "quote", verse = "verse", example = "example", export = "export",
  src = "drawer", results = "drawer" }
local LITERAL = { src = true, example = true, export = true }

local function around(block, form)
  local wrap = block.headers.wrap
  if wrap then return wrap ~= "" and wrap or "results" end
  local names = { html = "export html", latex = "export latex", org = "src org", code = "src " .. (block.language or ""), raw = "results",
    drawer = "results" }
  return names[form == "pp" and "code" or form]
end

local function first_word(text) return text:match("^%S+"):lower() end

function M.compose(item, result, formulas)
  local lines, kind
  if result.kind == "file" then
    lines, kind = { result.link }, "paragraph"
  elseif result.kind == "table" then
    lines, kind = vim.list_extend(table_lines(result.rows, item.state.header), formulas or {}), "table"
  elseif result.kind == "list" then
    lines, kind = vim.tbl_map(function(text) return "- " .. text end, result.items), "list"
  else
    lines = result.lines
  end
  if #lines == 0 then return {}, "empty" end
  local name = around(item.block, item.words.form)
  if name == "results" then return in_drawer(lines), "drawer" end
  if name then
    local first = first_word(name)
    local out = block_of(name, lines, LITERAL[first])
    return first == "src" and in_drawer(out) or out, BLOCKS[first] or "special"
  end
  if kind then return lines, kind end
  return plain(lines)
end

local function is_link(outline, node)
  return node.end_row == node.row + 1 and outline.lines[node.row + 1]:find("^[ \t]*%[%[[^%]]+%]%]?%[?[^%]]*%]?%]?[ \t]*$") ~= nil
end

local KNOWN = { table = true, list = true, example = true, export = true, fixed = true }

local function is_result(outline, node, block)
  if KNOWN[node.type] then return true end
  if node.type == "drawer" then return (node.name or ""):lower() == "results" end
  local name = around(block, source.result_words(block.headers.results).form)
  local kind, language = outline.lines[node.row + 1]:match("^[ \t]*#%+[Bb][Ee][Gg][Ii][Nn]_(%S+)[ \t]*(%S*)")
  if kind and kind:lower() == "src" then
    return name ~= nil and first_word(name) == "src" and code.language(name:match("^%S+%s+(%S+)")) == code.language(language)
  end
  if kind then return block.headers.wrap ~= nil and first_word(name) == kind:lower() end
  return node.type == "paragraph" and is_link(outline, node)
end

local function same_name(line, name)
  local found = code.results_line(line)
  return found ~= nil and (found == (name or "") or found == "")
end

function M.find(outline, block)
  local lines, row = outline.lines, block.end_row
  while lines[row + 1] and not lines[row + 1]:find("%S") do row = row + 1 end
  while code.is_affiliated(lines[row + 1]) do row = row + 1 end
  local at = lines[row + 1] and same_name(lines[row + 1], block.name) and row or nil
  if block.name then
    local literal = parse.literal_rows(outline)
    for index, line in ipairs(lines) do
      local is_named = code.results_line(line) == block.name and not literal[index]
      if is_named and not code.inside_result(outline, index - 1) then at = index - 1 break end
    end
  end
  if not at then return nil end
  local node, first = code.element_after(outline, at)
  local is_own = node ~= nil and is_result(outline, node, block)
  if not is_own then return { row = at, first = first, last = first } end
  local last, whole = code.end_of(outline, node), node.end_row
  while not lines[whole]:find("%S") do whole = whole - 1 end
  return { row = at, first = first, last = last, node = node, kind = node.type, joins = whole > last }
end

local TEXT = { fixed = true, example = true }

local function joined(outline, found, lines, kind, is_first, is_wrapped)
  local old = vim.list_slice(outline.lines, found.first + 1, found.last)
  local indent = old[1]:match("^[ \t]*")
  old = vim.tbl_map(function(line) return line:sub(1, #indent) == indent and line:sub(#indent + 1) or line end, old)
  local function both(one, two)
    if is_first then return vim.list_extend(vim.list_slice(two), one) end
    local is_table = two[1] ~= nil and two[1]:find("^[ \t]*|") ~= nil
    local above, formulas = split_formulas(one)
    if not is_table then above, formulas = vim.list_slice(one), {} end
    return vim.list_extend(vim.list_extend(above, two), formulas)
  end
  if TEXT[found.kind] and TEXT[kind] and not is_wrapped then
    local function text(from, type)
      if type == "fixed" then return vim.tbl_map(function(line) return (line:gsub("^[ \t]*: ?", "")) end, from) end
      return (source.body(vim.list_slice(from, 2, #from - 1), true))
    end
    return (plain(both(text(old, found.kind), text(lines, kind))))
  end
  if found.kind ~= kind then return nil end
  if kind == "table" then return tables.write(tables.read(both(old, lines))) end
  if kind == "list" then return both(old, lines) end
  if kind == "paragraph" or old[1]:lower() ~= lines[1]:lower() then return nil end
  local out = vim.list_extend({ old[1] }, both(vim.list_slice(old, 2, #old - 1), vim.list_slice(lines, 2, #lines - 1)))
  out[#out + 1] = old[#old]
  return out
end

function M.expected_kind(item)
  local words = item.words
  local name = around(item.block, words.form)
  if name then return BLOCKS[first_word(name)] or "special" end
  if item.block.headers.file or item.block.headers["file-ext"] or words.type == "file" then return "paragraph" end
  if words.type == "table" or words.type == "vector" then return "table" end
  if words.type == "list" then return "list" end
  return words.collection ~= "value" and "text" or nil
end

function M.fits(found, expected)
  if not found or not found.kind or not expected then return true end
  return found.kind == expected or expected == "text" and TEXT[found.kind] == true
end

local function same_settings(one, two)
  local function values(from)
    local out = {}
    for name, value in pairs(from) do if type(value) ~= "function" then out[name] = value end end
    return out
  end
  return vim.deep_equal(values(one), values(two))
end

local function headings_of(outline)
  return vim.tbl_map(function(heading) return outline.lines[heading.row + 1] end, outline.headings)
end

local function place_after(before, settings, lines, row)
  local new_settings = config.for_lines(lines)
  if not same_settings(settings, new_settings) then return nil end
  local after = parse.outline(lines, new_settings)
  if not vim.deep_equal(headings_of(before), headings_of(after)) then return nil end
  local block = source.at(after, new_settings, row)
  return block and M.find(after, block)
end

local function hunk_of(outline, block, body)
  local lines, indent = outline.lines, outline.lines[block.row + 1]:match("^[ \t]*")
  local shown = vim.tbl_map(function(line) return line == "" and "" or indent .. line end, body)
  local found = M.find(outline, block)
  local name = block.name and " " .. block.name or ""
  if not found then
    local from = block.end_row
    local new = { "", ("%s#+RESULTS:%s"):format(indent, name) }
    local written = { from + 2, from + 2 + #shown }
    vim.list_extend(new, shown)
    local next_line = lines[from + 1]
    if next_line and next_line:find("%S") then new[#new + 1] = "" end
    return { from = from, to = from, new = new, written = written }
  end
  local new = { ("%s#+RESULTS:%s"):format(lines[found.row + 1]:match("^[ \t]*"), name) }
  vim.list_extend(new, vim.list_slice(lines, found.row + 2, found.first))
  local first = found.row + #new
  vim.list_extend(new, shown)
  local next_line = lines[found.last + 1]
  if #shown > 0 and next_line and next_line:find("%S") and not next_line:find("^%*+ ") then new[#new + 1] = "" end
  return { from = found.row, to = found.last, new = new, written = { first, first + #shown }, found = found }
end

function M.write(outline, settings, item, block, result)
  local handling, found = item.words.handling, M.find(outline, block)
  local is_added = (handling == "append" or handling == "prepend") and found and found.node
  local formulas = formulas_of(outline, found)
  local body, kind = M.compose(item, result, not is_added and formulas or nil)
  local function attempt(lines)
    local hunk = hunk_of(outline, block, lines)
    local after = vim.list_slice(outline.lines, 1, hunk.from)
    vim.list_extend(after, hunk.new)
    vim.list_extend(after, outline.lines, hunk.to + 1)
    local moved = hunk.to <= block.row and #hunk.new - (hunk.to - hunk.from) or 0
    local place = place_after(outline, settings, after, block.row + moved)
    if not place or place.joins and not (found and found.joins) then return nil end
    if #lines == 0 then return not place.node and hunk or nil end
    return place.first == hunk.written[1] and place.last == hunk.written[2] and hunk or nil
  end
  if is_added and #body == 0 then return nil, "it printed nothing, so the present result stays", true end
  if is_added then
    body = joined(outline, found, body, kind, handling == "prepend", item.block.headers.wrap ~= nil)
    if not body then return nil, "the present result has another form, so nothing was added to it" end
  end
  local hunk, note = attempt(body), nil
  if not hunk and is_added then return nil, "the output does not fit into the present result, so nothing was added to it" end
  if not hunk then
    hunk = attempt(block_of("example", M.as_text(result.kind == "file" and { kind = "text", lines = { result.link } } or result), true))
    note = "the result would have changed the structure of the file, so it was written as an example block"
  end
  if not hunk then return nil, "the result cannot be written here without changing other text" end
  local lost = loss(formulas, hunk.new)
  if lost then note = note and note .. ". " .. lost or lost end
  return { first = hunk.from + 1, last = hunk.to, old = table.concat(vim.list_slice(outline.lines, hunk.from + 1, hunk.to), "\n"),
    new = table.concat(hunk.new, "\n") .. "\n" }, note
end

function M.removal(outline, block)
  local found = M.find(outline, block)
  if not found then return nil end
  local lines, from, to = outline.lines, found.row, found.last
  local function is_blank(row) return not (lines[row + 1] or ""):find("%S") end
  local kept = vim.list_slice(lines, from + 2, found.first)
  if #kept > 0 and not is_blank(to) then kept[#kept + 1] = "" end
  if #kept == 0 and from > 0 and is_blank(from - 1) and is_blank(to) then from = from - 1 end
  return { first = from + 1, last = to, old = table.concat(vim.list_slice(lines, from + 1, to), "\n"),
    new = #kept > 0 and table.concat(kept, "\n") .. "\n" or "" }, #kept > 0 or code.is_affiliated(lines[found.row]),
    loss(formulas_of(outline, found), {})
end

return M
