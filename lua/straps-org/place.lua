local address = require("straps-org.address")
local formula = require("straps-org.formula")

local M = {}

local SHORTEST, ENOUGH, MOST_TRIES, MOST_SHOWN = 4, 12, 40, 40
local CLOSES = { ["("] = "\\)", ["["] = "\\]" }

function M.valid(id)
  return (id:gsub("[\194-\244][\128-\191]+", function(char) return ("u%x"):format(vim.fn.char2nr(char, true)) end):gsub("[^%w_.:-]", "-"))
end

local function start_of(text)
  text = vim.trim((text:gsub("%s+", " ")))
  local start = vim.trim(vim.fn.strcharpart(text, 0, MOST_SHOWN, true))
  return start .. (#start < #text and "…" or "")
end

local function letters(text) return (text:gsub("[^%w\128-\255]+", "")) end

local function flat_of(doc)
  if doc.flat then return doc.flat end
  local parts, starts, size = {}, {}, 0
  for row, line in ipairs(doc.lines) do
    starts[row], parts[row] = size + 1, letters(line)
    size = size + #parts[row]
  end
  starts[#starts + 1] = size + 1
  doc.flat = { text = table.concat(parts), starts = starts }
  return doc.flat
end

local function last_at_most(count, wanted, value_of)
  local low, high = 0, count
  while low < high do
    local middle = math.ceil((low + high) / 2)
    if value_of(middle) <= wanted then low = middle else high = middle - 1 end
  end
  return low
end

local function heading_at(doc, row)
  local headings = doc.outline.headings
  return headings[last_at_most(#headings, row, function(at) return headings[at].row + 1 end)]
end

local function rows_of(doc, heading)
  if not heading then return 1, #doc.lines end
  return heading.row + 1, math.min(heading.subtree_end, #doc.lines)
end

local function keys_of(text)
  local words, out = {}, {}
  for word in text:gmatch("[%w\128-\255]+") do words[#words + 1] = word end
  for first = 1, math.min(#words, MOST_TRIES) do
    local key = ""
    for at = first, #words do
      key = key .. words[at]
      if #key >= ENOUGH then break end
    end
    if #key >= SHORTEST then out[#out + 1] = key:sub(1, 4 * ENOUGH) end
  end
  return out
end

local function row_with(doc, keys, heading)
  local flat = flat_of(doc)
  local first, last = rows_of(doc, heading)
  for _, key in ipairs(keys) do
    local found, stop = flat.text:find(key, flat.starts[first], true)
    if found and stop < flat.starts[last + 1] then
      return last_at_most(#doc.lines, found, function(row) return flat.starts[row] end)
    end
  end
end

local function row_of(doc, keys, heading) return heading and row_with(doc, keys, heading) or row_with(doc, keys) end

local function row_of_command(doc, name, heading)
  local first, last = rows_of(doc, heading)
  for row = first, last do if doc.lines[row]:find(vim.pesc(name) .. "%f[%A]") then return row end end
  return heading and row_of_command(doc, name) or nil
end

local described

function M.of_command(doc, name) return described(doc, row_of_command(doc, name)) end

function described(doc, row, heading, text)
  if row then heading = heading_at(doc, row) end
  local title = heading and address.title(heading)
  if row and heading and heading.row + 1 == row then return (' (in the heading "%s")'):format(start_of(title)) end
  text = text or row and doc.lines[row]
  local quoted = text and text:find("%S") and '"' .. start_of(text) .. '"' or nil
  if not title then return quoted and " (" .. quoted .. ")" or "" end
  return (' (under the heading "%s"%s)'):format(start_of(title), quoted and ": " .. quoted or "")
end

function M.in_org(doc, text) return described(doc, row_of(doc, keys_of(text)), nil, text) end

local function formulas_in(text)
  local out, at, line, counted = {}, 1, 1, 1
  local function line_at(position)
    line = line + select(2, text:sub(counted, position - 1):gsub("\n", ""))
    counted = math.max(counted, position)
    return line
  end
  while true do
    at = text:find("\\", at, true)
    if not at then return out end
    local sign, name = text:sub(at + 1, at + 1), text:match("^\\begin{(%a+%*?)}", at)
    local closing = CLOSES[sign] or name and (name == "verbatim" or formula.is_outer(name:gsub("%*", ""))) and "\\end{" .. name .. "}"
    local first, last = nil, nil
    if closing then first, last = text:find(closing, at + 2, true) end
    if first and name ~= "verbatim" then
      out[#out + 1] = { start = at, stop = last, first = line_at(at), last = line_at(last), is_inline = sign == "(",
        text = name and text:sub(at, last) or text:sub(at + 2, first - 1) }
    end
    at = last and last + 1 or at + 2
  end
end

local function without_commands(text)
  return (text:gsub("\\label%b{}", ""):gsub("\\begin%b{}", ""):gsub("\\end%b{}", ""):gsub("\\%a+%*?", " "))
end

local function common_start(a, b)
  local count = 0
  while count < #a and a:byte(count + 1) == b:byte(count + 1) do count = count + 1 end
  return count
end

local function most_alike(formulas, shown)
  local best, most = nil, 0
  for _, each in ipairs(formulas) do
    local count = common_start(letters(without_commands(each.text):gsub("[_^]%s*%b{}", ""):gsub("[_^]%s*%w", "")), letters(shown))
    if count > most then best, most = each, count end
  end
  return best
end

function M.finder(doc, text)
  local lines = vim.split(text, "\n", { plain = true })
  local starts, labels, formulas, of_id = {}, {}, formulas_in(text), {}
  local size = 1
  for heading, id in pairs(doc.anchors) do of_id[M.valid(id)] = heading end
  for row, line in ipairs(lines) do
    starts[row], size = size, size + #line + 1
    for id in line:gmatch("\\label{([^}]*)}") do
      if of_id[id] then labels[#labels + 1] = { row = row, heading = of_id[id] } end
    end
  end

  local function heading_above(row)
    local found = labels[last_at_most(#labels, row, function(at) return labels[at].row end)]
    return found and found.heading or doc.first
  end

  local function slide_of(row)
    if not (lines[row] or ""):find("^%s*\\end{frame}") then return nil end
    for above = row, 1, -1 do if lines[above]:find("\\begin{frame}", 1, true) then return above end end
  end

  local function formula_at(each, slide)
    if slide then
      local inside = vim.tbl_filter(function(one) return one.first >= slide and one.last <= each.first end, formulas)
      return each.shown and most_alike(inside, each.shown) or nil
    end
    if each.context then
      local line = lines[each.first] or ""
      local before = each.context:gsub("^%.%.%.", "")
      local _, column = line:find(before:sub(-60), 1, true)
      local position = starts[each.first] + (column or #line) - 1
      for _, one in ipairs(formulas) do if one.start <= position and position <= one.stop then return one end end
      return nil
    end
    local found
    for _, one in ipairs(formulas) do
      if not one.is_inline and one.first <= each.last and one.last >= each.first - 1 then found = one end
    end
    return found
  end

  local function plain_lines(each)
    local out = {}
    for row = each.first - 1, each.first do
      if (lines[row] or ""):find("^\\maketitle") or (lines[row] or ""):find("^\\frame{\\titlepage}") then
        return text:match("\n\\author(%b{})") or ""
      end
    end
    local has_words = false
    for row = each.first, math.min(#lines, each.first + 20) do
      if has_words and row > each.last then break end
      local line = lines[row]:find("\\begin{longtable}", 1, true) and "" or lines[row]
      for name in line:gmatch("\\includegraphics[^{]*{([^}]*)}") do
        out[#out + 1] = vim.fs.basename((doc.copies or {})[vim.fs.basename(name)] or name)
      end
      out[#out + 1] = without_commands(line:gsub("\\ref%a*%b{}", ""):gsub("\\includegraphics.*", ""):gsub("\\fi{}", ""))
      has_words = has_words or out[#out]:find("%w") ~= nil
    end
    return table.concat(out, " ")
  end

  local function tallest(count)
    local tall = vim.tbl_filter(function(each) return each.last - each.first >= 25 or select(2, each.text:gsub("\\\\", "")) >= 25 end,
      vim.tbl_filter(function(each) return not each.is_inline end, formulas))
    return tall[count]
  end

  return function(each)
    if each.command then
      local row = row_of_command(doc, each.command, each.first and heading_above(each.first))
      if row then return described(doc, row), "line" end
    end
    if each.id then return described(doc, nil, of_id[each.id]), "line" end
    if each.count then
      local tall = tallest(each.count)
      return tall and M.in_org(doc, tall.text) or "", tall and "formula" or "line"
    end
    if not each.first then
      return described(doc, each.shown and row_of(doc, keys_of(each.shown))), "line"
    end
    local slide = slide_of(each.first)
    local heading = heading_above(slide and slide + 1 or each.first)
    if slide and each.shown then
      local row = row_of(doc, vim.list_slice(keys_of(each.shown), 1, 5), heading)
      if row then return described(doc, row), "line" end
    end
    if each.kind == "slide" then
      local title = slide and lines[slide]:match("^\\begin{frame}%b[]{(.*)}$") or slide and lines[slide]:match("^\\begin{frame}{(.*)}$")
      local has_label = slide and (lines[slide + 1] or ""):find("\\label{", 1, true)
      return (has_label or not title) and described(doc, nil, heading) or described(doc, nil, nil, title), "line"
    end
    local found = formula_at(each, slide)
    if found then
      return described(doc, row_of(doc, keys_of(found.text), heading), heading, found.text:gsub("\\label%b{}", "")), "formula"
    end
    local keys = slide and {} or vim.list_extend(keys_of(each.shown or ""), keys_of(plain_lines(each)))
    return described(doc, row_of(doc, keys, heading), heading), "line"
  end
end

return M
