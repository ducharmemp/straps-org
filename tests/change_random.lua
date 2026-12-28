local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local change, config, parse = require("straps-org.change"), require("straps-org.config"), require("straps-org.parse")
local count, seed = tonumber(arg[1] or "20000"), tonumber(arg[2] or "1")
math.randomseed(seed)
local function pick(list) return list[math.random(#list)] end
local function maybe(list, chance) return math.random() < chance and pick(list) or "" end

local GAPS = { " ", " ", " ", "  ", "\t", " \t" }
local TITLES = { "a", "a b", "DONE", "TODO x", "[#B] c", "COMMENT", "x :q:", "é", "a:b:", "[1/2] n", "" }
local PLAN = { "SCHEDULED: <2026-01-05 Mon>", "DEADLINE: <2026-02-01 Sun 10:00 +1w -2d>", "CLOSED: [2026-01-01 Thu]", "SCHEDULED:", "SCHEDULED: soon", "DEADLINE:<2026-01-05>", "note", "RESCHEDULED: <2026-01-09>",
  "DEADLINE: <2026-01-05 SCHEDULED: x>", "scheduled: <2026-01-05>" }
local DRAWER = { ":A: 1", ":a+: 2", ":B:", ":ID: x y", "  :C:  z ", ":B: 3" }
local BODY = { "text", "", "- [ ] x", "SCHEDULED: <2026-03-03 Tue>", ":PROPERTIES:", ":END:", ":A: 1", "#+begin_src x", "#+end_src", "* ", ":LOGBOOK:" }

local function file()
  local lines = {}
  for _ = 1, math.random(3) do
    local gap = pick(GAPS)
    lines[#lines + 1] = ("*"):rep(math.random(3)) .. " " .. (gap == " " and "" or gap) .. maybe({ "TODO", "DONE", "NOPE" }, 0.5) .. pick(GAPS) .. maybe({ "[#A]", "[#7]", "[#99]" }, 0.4) .. maybe(GAPS, 0.8)
      .. maybe({ "COMMENT" }, 0.2) .. pick(GAPS) .. pick(TITLES) .. maybe(GAPS, 0.8) .. maybe({ ":x:", ":x:y:", ":a b:" }, 0.4) .. maybe(GAPS, 0.2)
    while math.random() < 0.4 do lines[#lines + 1] = maybe({ "  " }, 0.3) .. pick(PLAN) .. maybe({ " " .. pick(PLAN), "  " .. pick(PLAN), pick(PLAN) }, 0.5) end
    if math.random() < 0.4 then
      lines[#lines + 1] = ":PROPERTIES:"
      while math.random() < 0.6 do lines[#lines + 1] = pick(DRAWER) end
      lines[#lines + 1] = ":END:"
    end
    while math.random() < 0.5 do lines[#lines + 1] = pick(BODY) end
  end
  return lines
end

local VALUES = {
  state = { "TODO", "DONE", false }, priority = { "A", "12", false }, commented = { true, false }, title = { "new", "", "b c" }, tags = { {}, { "n" }, { "n", "m" } },
  planning = { "<2027-01-01 Fri>", "<2027-01-01 Fri 10:00 ++1m>", false },
}
local function request(heading)
  local out = { heading = heading }
  for _ = 1, math.random(3) do
    local name = pick({ "state", "priority", "commented", "title", "tags", "planning", "properties" })
    if name == "planning" then
      out.planning = out.planning or {}
      local key = pick({ "scheduled", "deadline", "closed" })
      out.planning[key] = pick(VALUES.planning)
      if key == "closed" and out.planning[key] then out.planning[key] = "[2027-01-01 Fri]" end
    elseif name == "properties" then
      out.properties = { { name = pick({ "A", "b", "NEW" }), value = pick({ "v", "", false, "v w" }) } }
    else
      out[name] = pick(VALUES[name])
    end
  end
  return out
end

local function words(lines)
  local out = {}
  for _, line in ipairs(lines) do for word in line:gmatch("%S+") do out[word] = (out[word] or 0) + 1 end end
  return out
end

local refused, applied, wrong, reasons = 0, 0, 0, {}
local function report(what, lines, wanted, new)
  wrong = wrong + 1
  if wrong <= 5 then print(what, vim.inspect(lines), vim.inspect(vim.tbl_extend("force", wanted, { heading = wanted.heading.index })), vim.inspect(new)) end
end
for _ = 1, count do
  local lines = file()
  local settings = config.for_lines(lines)
  local outline = parse.outline(lines, settings)
  local heading = pick(outline.headings)
  local wanted = request(heading)
  local kept = vim.deepcopy(lines)
  local new, err = change.fields(outline, settings, { wanted })
  if not vim.deep_equal(kept, lines) then report("changed its input", kept, wanted, lines) end
  if not new then
    refused = refused + 1
    reasons[err.message] = (reasons[err.message] or 0) + 1
  else
    applied = applied + 1
    local again = parse.outline(new, settings)
    for index, other in ipairs(outline.headings) do
      if other ~= heading then
        local copy = again.headings[index]
        if not vim.deep_equal(vim.list_slice(lines, other.row + 1, other.section_end), vim.list_slice(new, copy.row + 1, copy.section_end)) then report("other heading", lines, wanted, new) end
      end
    end
    local before, after = words(vim.list_slice(lines, heading.row + 2, heading.section_end)), words(vim.list_slice(new, again.headings[heading.index].row + 2, again.headings[heading.index].section_end))
    if not wanted.planning and not wanted.properties and not vim.deep_equal(before, after) then report("text below", lines, wanted, new) end
    for _, word in ipairs({ "note", "soon", "text", "x", "y" }) do
      if (after[word] or 0) < (before[word] or 0) then report("lost " .. word, lines, wanted, new) end
    end
    local second = change.fields(again, settings, { vim.tbl_extend("force", wanted, { heading = again.headings[heading.index] }) })
    if not second or not vim.deep_equal(second, new) then report("second time differs", lines, wanted, { new, second or "refused" }) end
  end
end
print(("seed %d: %d applied, %d refused, %d wrong"):format(seed, applied, refused, wrong))
for message, times in vim.spairs(reasons) do print(times, message) end
os.exit(wrong == 0 and 0 or 1)
