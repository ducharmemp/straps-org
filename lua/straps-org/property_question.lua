local address = require("straps-org.address")
local change = require("straps-org.change")
local draw = require("straps-org.draw")
local index = require("straps-org.index")
local limits = require("straps-org.limits")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local sessions = require("straps-org.sessions")

local M = {}
local NAME_PROMPT = "Property (NAME value, no value removes it): "
local COMPLETION = "customlist,v:lua.require'straps-org.property_question'.complete"
local UNCHECKED = "%s was %s and not checked, because Straps is missing or not set up"
local asked = nil

local function base_of(name) return (name:upper():gsub("%+$", "")) end

local function is_limit(name) return vim.list_contains(limits.NAMES, base_of(name)) end
M.is_limit = is_limit

local function lines_of(outline, heading)
  local out = {}
  for _, each in ipairs(parse.properties(outline, heading).properties) do
    out[#out + 1] = { name = each.name, value = vim.trim(each.value) }
  end
  return out
end

function M.written_lines(at, name)
  local out = {}
  for _, each in ipairs(lines_of(at.state.outline, at.heading)) do
    if base_of(each.name) == base_of(name) then out[#out + 1] = each.name .. " " .. each.value end
  end
  return table.concat(out, "\n")
end

local function fixed_reason(name, count)
  if change.is_assignment(name) or change.is_bookkeeping(name) then return name .. " is written by the plugin only" end
  if base_of(name) == "ID" then return "the ID names this heading for links and agents, so it is not changed here" end
  if count > 1 or name:find("%+$") then
    return ("%s has more than one line or adds to a value. Edit the drawer of the heading"):format(base_of(name))
  end
end

local function entries_of(outline, heading)
  local out, own, counts = { { label = "another property" } }, lines_of(outline, heading), {}
  for _, each in ipairs(own) do
    local base = base_of(each.name)
    counts[base] = (counts[base] or 0) + (each.name:find("%+$") and 2 or 1)
  end
  for _, each in ipairs(own) do
    out[#out + 1] = { name = each.name, value = each.value, label = vim.trim(each.name .. "  " .. each.value),
      reason = fixed_reason(each.name, counts[base_of(each.name)]) }
  end
  for _, each in ipairs(limits.inherited(outline, heading)) do
    local name = each.name .. (each.adds and "+" or "")
    out[#out + 1] = { name = each.name, value = "", label = ("%s  %s  from %s"):format(name, each.value or each.invalid, each.place),
      is_inherited = true,
      reason = counts[each.name] and ("this %s comes from %s, and the heading has its own"):format(name, each.place) or nil }
  end
  return out
end

local function outline_after(ctx)
  if not ctx.file then return draw.parsed(ctx.buf).outline end
  local entry = index.fresh(ctx.file)
  return entry and entry.outline
end

local function limit_message(name, outline, at, verb)
  if not sessions.tool_category("org_read") then return UNCHECKED:format(base_of(name), verb), true end
  local ok, heading = address.find(outline, at)
  if not ok or not heading then return nil end
  local found = limits.read(outline, heading)
  local problem = found.problems[1] or limits.lua_problem(found)
  if problem then return ("the value was %s, and no agent can start here: "):format(verb) .. problem, true end
  return limits.words(found, base_of(name)), false
end

local function verb_for(content) return content == "" and "removed" or "written" end

local function tell_limit(kit, name, ctx, verb)
  return function(result)
    local first, outline = result.results and result.results[1], outline_after(ctx)
    if not first or not outline then return end
    local text, is_problem = limit_message(name, outline, first.address, verb)
    if text then kit.say(text, not is_problem and vim.log.levels.INFO or nil) end
  end
end

function M.write(kit, ctx, text)
  if not text:find("%S") then return end
  local name, content = kit.property_named(text)
  if name == "" then return kit.say("write the property as NAME value") end
  local properties = { { name = name, value = content ~= "" and content or false } }
  kit.set(ctx, { properties = properties }, is_limit(name) and tell_limit(kit, name, ctx, verb_for(content)) or nil)
end

function M.tell_limits(kit, text, places)
  local name, content = kit.property_named(text)
  if #places == 0 then return end
  local verb = verb_for(content)
  local problems, message, is_problem = 0, nil, false
  for _, each in ipairs(places) do
    message, is_problem = limit_message(name, each.outline, each.address, verb)
    if is_problem then problems = problems + 1 end
  end
  if not sessions.tool_category("org_read") then return kit.say(UNCHECKED:format(base_of(name), verb)) end
  if #places == 1 and message then return kit.say(message, not is_problem and vim.log.levels.INFO or nil) end
  local count = ("%s %s at %d headings"):format(base_of(name), verb, #places)
  kit.say(count .. (problems > 0 and (", and %d of them have a problem with their limits"):format(problems) or ""),
    problems == 0 and vim.log.levels.INFO or nil)
end

local function here_of(outline, path) return { outline = outline, settings = outline.settings, path = paths.resolve(path) or path } end

function M.options(prompt, outline, path, name, default)
  asked = { here = here_of(outline, path), name = name }
  return { prompt = prompt, default = default, completion = COMPLETION }
end

function M.complete(lead)
  if not asked then return {} end
  local complete, name, before = require("straps-org.complete"), asked.name, ""
  local text = lead
  if not name then
    name, text = lead:match("^%s*(%S+)%s+(.*)$")
    if not name then
      local out, typed = {}, vim.trim(lead):upper()
      for _, each in ipairs(complete.names(asked.here)) do
        if vim.startswith(each:upper(), typed) then out[#out + 1] = each .. " " end
      end
      return out
    end
    before = lead:sub(1, #lead - #text)
  end
  local word = complete.is_list(name) and text:match("[^%s,]*$") or text
  local out = {}
  for _, item in ipairs(complete.values(asked.here, name)) do
    if vim.startswith(item.word, word) then out[#out + 1] = before .. text:sub(1, #text - #word) .. item.word end
  end
  return out
end

function M.ask(kit, ctx, own_property)
  local outline, heading = ctx.state.outline, kit.need_heading(ctx)
  local function path_of(now) return now.file or vim.api.nvim_buf_get_name(now.buf) end

  local function ask_value(now, entry)
    local name = entry.name
    local value = entry.is_inherited and "" or own_property(now, name) or ""
    local function use(text, later)
      text = vim.trim(text)
      local is_removal = text == "" and not entry.is_inherited
      if text == vim.trim(value) and not is_removal then return end
      M.write(kit, later, name .. " " .. text)
    end
    kit.ask(now, "property", M.options(name .. ": ", now.state.outline, path_of(now), name, value), use,
      { replaced = function(at) return M.written_lines(at, name) end })
  end

  local function choose(entry, now)
    local present = entries_of(now.state.outline, now.heading)
    local is_same = vim.iter(present):any(function(each) return vim.deep_equal(each, entry) end)
    if not is_same then return kit.say(kit.changed_message(now.heading)) end
    if entry.reason then return kit.say(entry.reason, vim.log.levels.INFO) end
    if entry.name then return ask_value(now, entry) end
    kit.ask(now, "property", M.options(NAME_PROMPT, now.state.outline, path_of(now)), function(text, later) M.write(kit, later, text) end)
  end

  local entries = entries_of(outline, heading)
  kit.ask(ctx, "property", { prompt = "Property", format_item = function(entry) return entry.label end }, choose, {
    input = function(options, done) vim.ui.select(entries, options, done) end,
    replaced = function() return "" end,
  })
end

return M
