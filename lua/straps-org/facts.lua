local address = require("straps-org.address")
local cinch = require("straps-org.cinch")
local clock = require("straps-org.clock")
local date = require("straps-org.date")
local look = require("straps-org.look")
local mend = require("straps-org.mend")
local parse = require("straps-org.parse")
local slice = require("straps-org.slice")

local M = {}

local BOX_LOOK = { on = "done", off = "open", partial = "running" }

function M.state_of(outline, heading)
  local word = outline.lines[heading.row + 1]:match("^%*+[ \t]+([^ ]+)")
  local state = word and outline.settings.states[word]
  return state and { state = word, done = state.done }
end

local Counted = {}

local function add(facts, mark)
  facts.total = facts.total + 1
  if mark == "done" or mark == "dropped" then facts.done = facts.done + 1 end
  if #facts.marks < 80 then facts.marks[#facts.marks + 1] = mark end
end

local BOX = "^%[([ xX-])%]%f[%z%s]"

local function count_long(lines, from, to, facts)
  local found = slice.containers(lines, from, to)
  local spans = vim.list_extend(vim.list_slice(found), found.notes)
  table.sort(spans, function(a, b) return a[1] < b[1] end)
  local next_span, row, list = 1, from, nil
  while row < to do
    while spans[next_span] and spans[next_span][1] < row do next_span = next_span + 1 end
    local span = spans[next_span]
    if span and row == span[1] then
      if list and (lines[row + 1]:find("[^ \t]") or 1) <= list then list = nil end
      row, next_span = span[2], next_span + 1
    else
      local line = lines[row + 1]
      local at = line:find("[^ \t]")
      if not at and row + 1 < to and not lines[row + 2]:find("[^ \t]") then list = nil end
      if at and (not list or at <= list) then
        local after = line:match("^[-+][ \t]+()", at) or line:match("^%w+[.)][ \t]+()", at) or at > 1 and line:match("^%*[ \t]+()", at)
        list = after and at or nil
        local box = after and line:match(BOX, line:match("^%[@%w+%][ \t]*()", after) or after)
        if box then add(facts, box == " " and "open" or box == "-" and "running" or "done") end
      end
    end
    row = row + 1
  end
end

local function count_boxes(outline, heading, facts)
  if heading.section_end - heading.row > slice.WHOLE then
    return count_long(outline.lines, heading.row + 1, heading.section_end, facts)
  end
  local has_box = false
  for row = heading.row + 1, heading.section_end - 1 do
    has_box = outline.lines[row + 1]:find("^[ \t]*%S+[ \t]+.-%[[ xX-]%]") ~= nil
    if has_box then break end
  end
  if not has_box then return end
  for _, element in ipairs(parse.section(outline, heading).elements) do
    for _, item in ipairs(element.type == "list" and element.children or {}) do
      if item.checkbox then add(facts, BOX_LOOK[item.checkbox]) end
    end
  end
end

function M.is_sewn(facts) return facts.look == "done" and mend.any() and facts.check_seam ~= nil and facts.check_seam() end

local function plan_of(facts, outline, heading, path_of)
  local plan = package.loaded["straps-org.plan"]
  if plan and plan.is_armed() then
    local words, is_step = plan.words(facts.id, outline, heading, type(path_of) == "function" and path_of() or path_of)
    if is_step then return words end
  end
  local due = facts.autostart and require("straps-org.schedule").words(facts.autostart, facts.id, outline, heading,
    type(path_of) == "function" and path_of() or path_of)
  return due or facts.depends and require("straps-org.depends").words(outline, heading) or nil
end

function M.of(outline, heading)
  local facts = setmetatable({ level = heading.level, tags = heading.tags, commented = heading.commented }, Counted)
  if heading.state then facts.look, facts.word = look.of(heading), look.word(heading) end
  local properties = parse.properties(outline, heading)
  facts.agent, facts.effort = parse.property(properties, "AGENT"), parse.property(properties, "EFFORT")
  facts.depends, facts.autostart = parse.property(properties, "DEPENDS") ~= nil, (parse.property(properties, "AUTOSTART"))
  facts.identify = function() facts.id = parse.property(properties, "ID") or false end
  if heading.done and not facts.agent then facts.last_agent = parse.property(properties, "AGENT_LAST") end
  if facts.agent or facts.last_agent then facts.title = address.title(heading) end
  facts.check_seam = function() return mend.is_sewn(outline, heading, facts.id) end
  facts.look_again = function(path_of)
    if facts.agent then facts.now = cinch.live(facts.id, outline, heading, type(path_of) == "function" and path_of() or path_of) end
    if facts.now and facts.now.phase == "failed" and M.is_sewn(facts) then facts.now.phase = "finished" end
    facts.plan = plan_of(facts, outline, heading, path_of)
    if rawget(facts, "marks") and facts.mended ~= mend.version() then facts.count() end
    return facts
  end
  facts.planned = facts.effort and date.duration(facts.effort)
  facts.worked = function() return clock.worked(outline, heading) end
  facts.count = function()
    facts.total, facts.done, facts.marks, facts.mended = 0, 0, {}, mend.version()
    count_boxes(outline, heading, facts)
    for _, child in ipairs(heading.children) do
      local state = M.state_of(outline, child)
      local mark = state and look.of(state)
      if mark then add(facts, mark) end
      local is_sewn = mark == "done" and #facts.marks < 80 and mend.any()
        and mend.is_sewn(outline, child, parse.property(parse.properties(outline, child), "ID"))
      if is_sewn then facts.marks[#facts.marks] = "sewn" end
    end
    if heading.title:find("%[%d*/%d*%]") or heading.title:find("%[%d*%%%]") then facts.total = 0 end
  end
  return facts
end

function Counted.__index(facts, key)
  if key == "id" then
    rawget(facts, "identify")()
    return rawget(facts, "id")
  end
  if key ~= "total" and key ~= "done" and key ~= "marks" then return nil end
  rawget(facts, "count")()
  return rawget(facts, key)
end

function M.top(outline)
  local out = { marks = {}, counts = {} }
  for _, heading in ipairs(outline.headings) do
    local state = heading.level == 1 and M.state_of(outline, heading)
    if state then
      local mark = look.of(state)
      out.counts[mark] = (out.counts[mark] or 0) + 1
      if #out.marks < 80 then out.marks[#out.marks + 1] = mark end
    end
  end
  return out
end

return M
