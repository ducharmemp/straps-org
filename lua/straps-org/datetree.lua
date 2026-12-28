local address = require("straps-org.address")
local date = require("straps-org.date")
local parse = require("straps-org.parse")
local structure = require("straps-org.structure")

local M = {}

local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" }
local DAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

M.KINDS = {
  day = { "%Y", "%Y-%m %B", "%Y-%m-%d %A" },
  month = { "%Y", "%Y-%m %B" },
  week = { "%G", "%G-W%V", "%Y-%m-%d %A" },
}

function M.format(text, day)
  local weekday = (date.day_number(day.year, day.month, day.day) + 4) % 7 + 1
  local names = { A = DAYS[weekday], a = DAYS[weekday]:sub(1, 3), B = MONTHS[day.month], b = MONTHS[day.month]:sub(1, 3), ["%"] = "%%" }
  text = text:gsub("%%([%a%%])", function(letter) return names[letter] end)
  if text == "" then return "" end
  return os.date(text, os.time({ year = day.year, month = day.month, day = day.day, hour = day.hour or 12, min = day.minute or 0 }))
end

function M.titles(kind, day)
  return vim.tbl_map(function(text) return M.format(text, day) end, type(kind) == "table" and kind or M.KINDS[kind or "day"])
end

local function first_word(title) return title:match("^%s*(%S+)") or "" end

local function children(outline, parent)
  if parent then return parent.children end
  return vim.tbl_filter(function(heading) return heading.parent == nil end, outline.headings)
end

local function shape(word) return (word:gsub("%d", "0")) end

function M.find(outline, parent, titles, reversed, whole)
  for position, title in ipairs(titles) do
    local key, hit, before = first_word(title), nil, nil
    for _, each in ipairs(children(outline, parent)) do
      local word = first_word(address.title(each))
      if word == key and (not whole or address.title(each) == vim.trim(title)) then
        hit = each
        break
      end
      local later = word:find("^%d") and shape(word) == shape(key) and (reversed and word < key or not reversed and word > key)
      if later and not before then before = each end
    end
    if not hit then return { parent = parent, before = before, missing = vim.list_slice(titles, position) } end
    parent = hit
  end
  return { parent = parent, missing = {} }
end

function M.place(outline, parent, tree, day)
  local own = type(tree.kind) == "table"
  return M.find(outline, parent, M.titles(tree.kind, day), tree.reversed, own)
end

local function plain_title(text, settings)
  local outline = parse.outline({ "* " .. text }, settings)
  return outline.headings[1] and address.title(outline.headings[1]) or text
end

function M.path(outline, titles, settings)
  local parent
  local wanted = vim.tbl_map(function(title) return plain_title(title, settings) end, titles)
  if #titles == 1 then
    local hit = vim.iter(outline.headings):find(function(heading) return address.title(heading) == wanted[1] end)
    return { parent = hit, missing = hit and {} or titles }
  end
  for position, title in ipairs(wanted) do
    local hit = vim.iter(children(outline, parent)):find(function(each) return address.title(each) == title end)
    if not hit then return { parent = parent, missing = vim.list_slice(titles, position) } end
    parent = hit
  end
  return { parent = parent, missing = {} }
end

function M.nested(missing, lines)
  local out = {}
  for position, title in ipairs(missing) do out[position] = ("*"):rep(position) .. " " .. title end
  local literal = structure.literal_rows(lines)
  local first = lines[1] and lines[1]:match("^(%*+) ")
  local by = first and #missing + 1 - #first or nil
  for row, line in ipairs(lines) do
    local stars = by and not literal[row] and line:match("^(%*+) ")
    out[#out + 1] = stars and ("*"):rep(math.max(1, #stars + by)) .. line:sub(#stars + 1) or line
  end
  return out
end

return M
