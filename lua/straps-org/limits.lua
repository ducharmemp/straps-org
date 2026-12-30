local classifier = require("straps-org.classifier")
local config = require("straps-org.config")
local parse = require("straps-org.parse")
local sessions = require("straps-org.sessions")

local M = {}

local LARGEST = 2 ^ 53
local NAMES = { "TOOLS", "MODEL", "BUDGET" }
M.NAMES = NAMES

local held, inherited = {}, {}
local spent = setmetatable({}, { __mode = "k" })

function M.lines(section, names)
  local out = {}
  for _, property in ipairs(section.properties) do
    local name = property.name:upper()
    local base = name:gsub("%+$", "")
    if vim.list_contains(names or NAMES, base) then
      out[#out + 1] = { name = base, adds = name ~= base, value = vim.trim(property.value) }
    end
  end
  return out
end

local function levels_of(outline, heading)
  local settings, out = outline.settings, {}
  local function add(place, section)
    local level = M.lines(section)
    level.place = place
    out[#out + 1] = level
  end
  local each = heading
  while each do
    add(('"%s"'):format(each.title), parse.properties(outline, each))
    each = each.parent
  end
  add("the top of the file", parse.properties(outline, nil))
  local top = { place = "a #+PROPERTY line" }
  for _, name in ipairs(NAMES) do
    local values = name == "MODEL" and { settings.properties[name] } or settings.property_values[name] or {}
    for _, value in ipairs(values) do top[#top + 1] = { name = name, value = vim.trim(value) } end
    if settings.added_properties[name] then top[#top + 1] = { name = name, invalid = name .. "+ does not add in a #+PROPERTY line" } end
    if settings.empty_properties[name] then top[#top + 1] = { name = name, invalid = name .. " has no value in a #+PROPERTY line" } end
  end
  out[#out + 1] = top
  return out
end

function M.inherited(outline, heading)
  local out = {}
  for position, level in ipairs(levels_of(outline, heading)) do
    for _, each in ipairs(position > 1 and level or {}) do out[#out + 1] = vim.tbl_extend("force", each, { place = level.place }) end
  end
  return out
end

function M.written(outline, heading)
  local out = {}
  for position, level in ipairs(levels_of(outline, heading)) do
    for _, each in ipairs(level) do
      out[#out + 1] = ("%d %s%s %s"):format(position, each.name, each.adds and "+" or "", each.value or each.invalid)
    end
  end
  return out
end

local function read_tools(value, known, say)
  local out = {}
  for word in value:gmatch("[^%s,]+") do
    local category = known[word] and word or sessions.tool_category(word)
    if category == "define" then say(("TOOLS cannot allow %s, because Straps asks about each definition"):format(word))
    elseif not category then say(("TOOLS has the unknown word %s"):format(word))
    else out[word] = known[word] or category end
  end
  return out
end

local function covers(tools, word, kind)
  return tools[word] == kind or kind ~= true and tools[kind] == true
end

local function common(a, b)
  local out = {}
  for word, kind in pairs(a) do if covers(b, word, kind) then out[word] = kind end end
  for word, kind in pairs(b) do if covers(a, word, kind) then out[word] = kind end end
  return out
end

local function read_budget(value, say)
  local number = value:find("^%d+$") and tonumber(value)
  if number and number > 0 and number < LARGEST then return number end
  say(('BUDGET is a number of tokens, but it is "%s"'):format(value))
end

local function read_model(value, say)
  if vim.tbl_contains(config.options().agents.models, value) then return value end
  say(('the model "%s" is not in the option agents.models'):format(value))
end

function M.read(outline, heading)
  local out, known = { problems = {} }, {}
  for _, name in ipairs(sessions.categories()) do known[name] = true end
  for _, level in ipairs(levels_of(outline, heading)) do
    local function say(text) table.insert(out.problems, ("%s: %s"):format(level.place, text)) end
    local model
    for _, each in ipairs(level) do
      if each.invalid then
        say(each.invalid)
      elseif each.name == "TOOLS" then
        local tools = read_tools(each.value, known, say)
        out.tools = out.tools and common(out.tools, tools) or tools
      elseif each.name == "BUDGET" then
        local budget = read_budget(each.value, say)
        out.budget = budget and math.min(budget, out.budget or budget) or out.budget
      elseif each.name == "MODEL" then
        if each.adds then say("MODEL+ is not a model") else model = read_model(each.value, say) or model end
      end
    end
    out.model = out.model or model
  end
  for _, each in ipairs(outline.settings.unread_setup) do
    out.unread = (out.unread or 0) + 1
    table.insert(out.problems, ("the setup file %s is not read, so nobody knows its limits: %s"):format(each.path, each.reason))
  end
  return out
end

function M.same(a, b)
  return vim.deep_equal(a.tools, b.tools) and a.model == b.model and a.budget == b.budget and vim.deep_equal(a.problems, b.problems)
end

local function invalid_values(limits) return #limits.problems - (limits.unread or 0) end

function M.wider(old, new)
  if old.tools then
    if not new.tools then return "TOOLS" end
    for word, kind in pairs(new.tools) do if not covers(old.tools, word, kind) then return "TOOLS" end end
  end
  if old.budget and (not new.budget or new.budget > old.budget) then return "BUDGET" end
  if old.model and new.model ~= old.model then return "MODEL" end
  if invalid_values(old) > 0 and invalid_values(new) == 0 then return "an invalid value" end
end

function M.set(session, limits)
  assert(type(limits) == "table", "straps-org: limits are a table")
  held[session], inherited[session] = limits, nil
end

function M.clear(session) held[session], inherited[session] = nil, nil end

function M.of(session)
  local each, seen, kept = session, {}, nil
  while each and not seen[each] do
    if held[each] and not inherited[each] then
      if each ~= session then held[session], inherited[session] = held[each], true end
      return held[each]
    end
    kept = kept or held[each]
    seen[each] = true
    each = sessions.parent(each)
  end
  if kept then held[session], inherited[session] = kept, true end
  return kept
end

function M.spent(session)
  local limits = M.of(session)
  return limits and spent[limits] or 0
end

local function check_kind(limits, tool, category)
  if not (limits.tools or limits.budget) then return nil end
  if category == "define" then
    return ("the limits of this heading do not allow %s, because Straps asks about each definition"):format(tool)
  end
  if limits.tools and not (category and covers(limits.tools, tool, category)) then
    local kinds, names = {}, {}
    for word, kind in vim.spairs(limits.tools) do table.insert(kind == true and kinds or names, word) end
    local allowed = (#kinds > 0 or #names == 0) and "tools of the kinds " .. (#kinds > 0 and table.concat(kinds, ", ") or "(none)") or nil
    if #names > 0 then allowed = "the tools " .. table.concat(names, ", ") .. (allowed and " and " .. allowed or "") end
    return ("the heading allows %s only, and %s is of the kind %s"):format(allowed, tool, tostring(category or "unknown"))
  end
  local missing = category == "lua" and classifier.missing()
  if missing then return ("Lua can change the limits of this heading, so %s needs a check of each call, and %s"):format(tool, missing) end
end

function M.lua_problem(limits)
  local missing = limits.tools and M.includes(limits, "lua") and classifier.missing()
  return missing and ("TOOLS allows lua, which can change these limits, so each call needs a check, and %s"):format(missing) or nil
end

function M.words(limits, name)
  if name == "MODEL" then return "Model now: " .. (limits.model or "the one that Straps uses") end
  if name == "BUDGET" then return "Budget now: " .. (limits.budget and limits.budget .. " tokens" or "no limit") end
  if limits.tools then
    local words = vim.tbl_keys(limits.tools)
    table.sort(words)
    return "Tools now: " .. (#words > 0 and table.concat(words, ", ") or "none")
  end
  if not limits.budget then return "Tools now: all" end
  return "Tools now: all except " .. (classifier.missing() and "lua and define" or "define")
end

function M.check(session, tool, category, input)
  local limits = M.of(session)
  if not limits or not (limits.tools or limits.budget or limits.model) then return nil end
  local reason = check_kind(limits, tool, category)
  if reason or category == "read" then return reason end
  local path = sessions.session_file_in(session, tool, input)
  return path and ("a session with limits cannot change the files of sessions, and %s is one"):format(path) or nil
end

function M.permits(limits, tool) return check_kind(limits, tool, sessions.tool_category(tool)) == nil end

function M.includes(limits, category)
  if not limits.tools then return true end
  return limits.tools[category] == true or vim.list_contains(vim.tbl_values(limits.tools), category)
end

function M.spend(session, tokens)
  local limits = M.of(session)
  if not limits then return false end
  spent[limits] = (spent[limits] or 0) + tokens
  return limits.budget ~= nil and spent[limits] >= limits.budget
end

function M.check_start(session)
  local limits = M.of(session)
  if limits and limits.budget and (spent[limits] or 0) >= limits.budget then
    return ("the budget of %d tokens is used up"):format(limits.budget)
  end
end

return M
