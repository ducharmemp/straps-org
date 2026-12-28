local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local config, parse, address = require("straps-org.config"), require("straps-org.parse"), require("straps-org.address")
local change, logbook, structure = require("straps-org.change"), require("straps-org.logbook"), require("straps-org.structure")
local count, seed = tonumber(arg[1] or "2000"), tonumber(arg[2] or "1")
math.randomseed(seed)

local TITLES = { "a", "b", "a", "TODO a", "DONE b [1/2]", "=[1/2]=[3/4]b", "==b", "", "é  x", "COMMENT a", "[#A] b :t:", "[[l][a]]", "[1/2] a" }
local BODY = {
  "text", "", "", "- [ ] i [0/1]", ":LOGBOOK:\n:END:", ":LOGBOOK:\nCLOCK: [2026-01-04 Sun 10:00]--[2026-01-04 Sun 11:00] =>  1:00\n:END:",
  "CLOCK: [2026-01-04 Sun 10:00]--[2026-01-04 Sun 11:00] =>  1:00", ":OTHER:\n:END:", ":LOGBOOK:\n- note\n:END:", "#+begin_src x\nCLOCK: [2026-01-04 Sun 10:00]\n#+end_src",
}
local DRAWERS = { ":PROPERTIES:\n:END:", ":PROPERTIES:\n:A: 1\n:END:", ":PROPERTIES:\n:CLOCK_INTO_DRAWER: CLOCKING\n:END:", ":PROPERTIES:\n:LAST_REPEAT: x\n:END:" }
local function pick(list) return list[math.random(#list)] end

local function make()
  local out = { math.random(3) == 1 and "top" or nil }
  for _ = 1, math.random(5) do
    out[#out + 1] = ("*"):rep(math.random(3)) .. " " .. pick(TITLES)
    if math.random(3) == 1 then out[#out + 1] = "SCHEDULED: <2026-01-05 Mon>" end
    if math.random(2) == 1 then out[#out + 1] = pick(DRAWERS) end
    for _ = 1, math.random(0, 4) do out[#out + 1] = pick(BODY) end
  end
  return vim.split(table.concat(out, "\n"), "\n", { plain = true })
end
local function open(lines)
  local settings = config.for_lines(lines)
  return parse.outline(lines, settings), settings
end

local NOW = { year = 2026, month = 1, day = 5, hour = 12, minute = 0 }
local wrong, written, found, refused = 0, 0, 0, 0
local function report(what, before, after)
  wrong = wrong + 1
  if wrong <= 5 then print(what, "\n" .. table.concat(before, "\n"), "\n--\n" .. table.concat(after, "\n")) end
end

for _ = 1, count do
  local lines = make()
  local outline, settings = open(lines)
  local index = math.random(#outline.headings)
  local heading = outline.headings[index]
  local revisions, own = address.revisions(outline, heading), address.of(outline, heading)
  local ok, same = address.find(outline, own)
  if not ok or same ~= heading then report("address", lines, { vim.inspect(own) }) end

  local new, message
  if math.random(2) == 1 then
    new, message = logbook.clock_in(outline, settings, heading, NOW)
  else
    new, message = change.fields(outline, settings, { { heading = heading, bookkeeping = true, properties = { { name = "LAST_REPEAT", value = "y" } } } })
  end
  if new then
    written = written + 1
    local after = open(new)
    if not vim.deep_equal(revisions, address.revisions(after, after.headings[index])) then report("bookkeeping", lines, new) end
  elseif message.reason ~= "invalid" then
    report("refusal " .. vim.inspect(message), lines, {})
  end

  local cut = outline.headings[math.random(#outline.headings)]
  local shorter = vim.list_slice(lines, 1, cut.row)
  vim.list_extend(shorter, lines, cut.subtree_end + 1)
  local rest = open(shorter)
  local still, other = address.find(rest, own)
  if still then
    found = found + 1
    if not vim.deep_equal(address.path(other), address.path(heading)) then report("path", lines, shorter) end
    if own.revision then report("replaced", lines, shorter) end
  else
    refused = refused + 1
    if cut.row >= heading.subtree_end and other.reason ~= "ambiguous" and other.reason ~= "stale" then report("lost", lines, shorter) end
  end
end
print(("seed %d: %d written, %d found, %d refused, %d wrong"):format(seed, written, found, refused, wrong))
os.exit(wrong == 0 and written > 0 and found > 0 and refused > 0 and 0 or 1)
