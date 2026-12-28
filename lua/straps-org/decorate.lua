local date = require("straps-org.date")
local inline = require("straps-org.inline")
local look = require("straps-org.look")

local M = {}

local GROUPS = {
  bold = "StrapsOrgBold", italic = "StrapsOrgItalic", underline = "StrapsOrgUnderline", strike = "StrapsOrgStrike",
  verbatim = "StrapsOrgCode", code = "StrapsOrgCode", target = "StrapsOrgFaint", radio = "StrapsOrgUnderline", timestamp = "StrapsOrgDate",
  citation = "StrapsOrgLink", footnote = "StrapsOrgLink", latex = "StrapsOrgEntity", entity = "StrapsOrgEntity",
    command = "StrapsOrgEntity",
  macro = "StrapsOrgCode", snippet = "StrapsOrgCode", source = "StrapsOrgCode", call = "StrapsOrgCode", ["break"] = "StrapsOrgFaint",
}
local HIDES_MARKS = { bold = true, italic = true, underline = true, strike = true, verbatim = true, code = true, radio = true }
local ICONS = {
  file = "▤ ", attachment = "▤ ", id = "§ ", session = "◈ ", straps = "◈ ", http = "↗ ", https = "↗ ", mailto = "✉ ",
}
local RAISED = {
  ["0"] = "⁰", ["1"] = "¹", ["2"] = "²", ["3"] = "³", ["4"] = "⁴", ["5"] = "⁵", ["6"] = "⁶", ["7"] = "⁷", ["8"] = "⁸",
    ["9"] = "⁹",
  ["+"] = "⁺", ["-"] = "⁻", n = "ⁿ", i = "ⁱ",
}
local LOWERED = {
  ["0"] = "₀", ["1"] = "₁", ["2"] = "₂", ["3"] = "₃", ["4"] = "₄", ["5"] = "₅", ["6"] = "₆", ["7"] = "₇", ["8"] = "₈",
    ["9"] = "₉",
  ["+"] = "₊", ["-"] = "₋",
}

local function script_text(node, source)
  local text = source:sub(node.inner_first + 1, node.inner_last)
  local set, out = node.type == "superscript" and RAISED or LOWERED, {}
  for char in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    if not set[char] then return nil end
    out[#out + 1] = set[char]
  end
  return #out > 0 and table.concat(out) or nil
end

local function cookie_look(value)
  local done, total = value:match("^(%d*)/(%d*)$")
  local percent = value:match("^(%d*)%%$")
  local full = percent == "100" or done and done ~= "" and done == total and done ~= "0"
  return look.state(full and "done" or "running")
end

local function link_icon(node)
  local kind = node.link_type
  return ICONS[kind] or node.format ~= "bracket" and "" or "→ "
end

local function draw(nodes, source, out)
  for _, node in ipairs(nodes) do
    local first, last = node.first, node.last
    local group = GROUPS[node.type]
    if HIDES_MARKS[node.type] and node.inner_first then
      out.hide(first, node.inner_first)
      out.hide(node.inner_last, last)
      out.color(node.inner_first, node.inner_last, group)
    elseif node.type == "link" then
      local from, to = node.inner_first or first, node.inner_last or last
      if node.format == "bracket" then
        if not node.inner_first then from, to = first + 2, last - 2 end
        out.hide(first, from)
        out.hide(to, last)
      end
      local icon = link_icon(node)
      if icon ~= "" then out.insert(from, { { icon, "StrapsOrgDate" } }) end
      out.color(from, to, "StrapsOrgLink")
    elseif node.type == "entity" and node.symbol and node.symbol ~= "" then
      out.color(first, last, group)
      out.replace(first, last, { { node.symbol, group } })
    elseif node.type == "superscript" or node.type == "subscript" then
      local text = (node.braces or node.type == "superscript") and script_text(node, source)
      if text then out.replace(first, last, { { text, "StrapsOrgEntity" } }) end
    elseif node.type == "cookie" then
      out.color(first, last, cookie_look(node.value))
    elseif group then
      out.color(first, last, group)
    end
    if node.children then draw(node.children, source, out) end
  end
end

function M.text(source, context, out) draw(inline.parse(source, context), source, out) end

function M.days_text(days)
  if days == 0 then return "today" elseif days == 1 then return "tomorrow" elseif days == -1 then return "yesterday" end
  return days > 0 and ("in %d days"):format(days) or ("%d days ago"):format(-days)
end

function M.today()
  local now = os.date("*t")
  return date.day_number(now.year, now.month, now.day)
end

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local UNITS = { h = "hour", d = "day", w = "week", m = "month", y = "year" }

local function interval(value) return ("%d %s%s"):format(value.count, UNITS[value.unit], value.count == 1 and "" or "s") end

local function calendar_text(value, today)
  local out = ("%s %d %s"):format(date.weekday(value), value.day, MONTHS[value.month])
  local this_year = tonumber(os.date("%Y"))
  if value.year ~= this_year and math.abs(date.day_number(value.year, value.month, value.day) - today) > 180 then
    out = out .. " " .. value.year
  end
  if value.hour then
    out = out .. (" %02d:%02d"):format(value.hour, value.minute or 0)
    if value.end_hour then out = out .. ("–%02d:%02d"):format(value.end_hour, value.end_minute or 0) end
  end
  return out
end

M.calendar_text = calendar_text

local DAYS_IN = { h = 1 / 24, d = 1, w = 7, m = 30, y = 365 }

function M.rest_of_planning(line)
  local rest = line:gsub("[<%[]%d%d%d%d%-[^<>%[%]]*[>%]]", ""):gsub("%f[%-]%-%-%f[^%-]", "")
  return vim.trim((rest:gsub("%f[%u]%u+:", function(word)
    return (word == "SCHEDULED:" or word == "DEADLINE:" or word == "CLOSED:") and "" or nil
  end)))
end

local LABELS = { scheduled = { "starts ", "started " }, deadline = { "due ", "was due " }, closed = { "finished ", "finished " } }
local STARTING = { ["+"] = "", ["++"] = ", next future date", [".+"] = " after it is done" }

function M.planning(entries, done, today)
  local out = {}
  for _, entry in ipairs(entries) do
    local value = entry.date
    if not value or not value.valid then return nil end
    local days = date.day_number(value.year, value.month, value.day) - today
    local late = days < 0 and not done
    local warning = value.warning
    local group = "StrapsOrgTitle"
    if done or entry.name == "closed" then
      group = "StrapsOrgDim"
    elseif entry.name == "deadline" then
      local soon = warning and warning.count * DAYS_IN[warning.unit] or 3
      group = late and "StrapsOrgLate" or days <= soon and "StrapsOrgSoon" or group
    end
    if #out > 0 then out[#out + 1] = { "   ", "StrapsOrgFaint" } end
    out[#out + 1] = { LABELS[entry.name][days < 0 and 2 or 1], "StrapsOrgDim" }
    out[#out + 1] = { M.days_text(days), group }
    out[#out + 1] = { "  " .. calendar_text(value, today), "StrapsOrgDim" }
    if value.stop then out[#out + 1] = { " to " .. calendar_text(value.stop, today), "StrapsOrgDim" } end
    if value.repeater then
      local text = "  ↻ every " .. interval(value.repeater):gsub("^1 ", "") .. (STARTING[value.repeater.mark] or "")
      if value.repeater.limit then text = text .. ", at most " .. interval(value.repeater.limit) end
      out[#out + 1] = { text, "StrapsOrgDim" }
    end
    if warning then
      local once = warning.mark == "--" and ", first time only" or ""
      out[#out + 1] = { ("  ⚑ %s before%s"):format(interval(warning), once), "StrapsOrgDim" }
    end
  end
  return out
end

return M
