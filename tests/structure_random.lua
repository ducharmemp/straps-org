local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local config, parse, structure = require("straps-org.config"), require("straps-org.parse"), require("straps-org.structure")
local count, seed = tonumber(arg[1] or "20000"), tonumber(arg[2] or "1")
math.randomseed(seed)
local function pick(list) return list[math.random(#list)] end

local CLOCK = "CLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00] =>  1:00"
local PIECES = { "text", "", "", "- item", "  more", "SCHEDULED: <2026-03-03 Tue>", ":PROPERTIES:", ":END:", ":A: 1", ":LOGBOOK:", "- note", CLOCK, "  " .. CLOCK, "#+begin_src x", "#+end_src", "#+begin_quote",
  "#+end_quote", "| a |", "#+name: n", "[fn:1] f", "  ", "#+begin_example", "#+end_example", ":note:", "\\begin{a}", "\\end{a}" }
local function body(stars)
  local out = {}
  while math.random() < 0.75 do out[#out + 1] = math.random() < stars and pick({ "* s", "** s", "#+x: y" }) or pick(PIECES) end
  return out
end
local number = 0
local function file()
  local lines = body(0)
  for _ = 1, math.random(5) do
    number = number + 1
    lines[#lines + 1] = ("*"):rep(math.random(3)) .. " h" .. number
    if math.random() < 0.3 then lines[#lines + 1] = "DEADLINE: <2026-01-05 Mon>" end
    if math.random() < 0.3 then vim.list_extend(lines, { ":PROPERTIES:", ":ID: i", ":END:" }) end
    vim.list_extend(lines, body(0))
  end
  return lines
end

local function sections(lines, settings)
  local o = parse.outline(lines, settings)
  local out = { table.concat(lines, "\n", 1, o.preamble.section_end) }
  for _, h in ipairs(o.headings) do out[#out + 1] = h.title .. "\n" .. table.concat(lines, "\n", h.row + 2, h.section_end) end
  return out, o
end
local function clocks(o, h)
  local found = 0
  local function visit(nodes) for _, n in ipairs(nodes or {}) do if n.type == "clock" then found = found + 1 end visit(n.children) end end
  visit(parse.section(o, h).elements)
  return found
end

local applied, refused, wrong, reasons = 0, 0, 0, {}
local function report(what, ...)
  wrong = wrong + 1
  if wrong <= 4 then print(what, vim.inspect({ ... })) end
end
for _ = 1, count do
  local lines = file()
  local settings = config.for_lines(lines)
  local before, o = sections(lines, settings)
  local kept = vim.deepcopy(lines)
  local index = math.random(0, #o.headings)
  local heading = o.headings[index]
  local name = heading and pick({ "set_body", "set_body", "move", "copy", "delete", "shift", "insert" }) or "set_body"
  local other = o.headings[math.random(0, #o.headings)]
  local place = other and pick({ "before", "after", "first", "last" }) or pick({ "first", "last" })
  local new, info, args
  if name == "set_body" then
    args = body(0.05)
    new, info = structure.set_body(o, settings, heading, args)
  elseif name == "move" or name == "copy" then
    args = { other and other.index, place }
    new, info = structure[name](o, settings, heading, other, place)
  elseif name == "delete" then
    new, info = structure.delete(o, settings, heading)
  elseif name == "shift" then
    args = { pick({ 1, -1, 2 }), pick({ true, false }) }
    new, info = structure.shift(o, settings, heading, unpack(args))
  else
    args = vim.list_extend({ pick({ "* n", "*** n" }) }, body(0))
    new, info = structure.insert(o, settings, other, place, args)
  end
  if not vim.deep_equal(kept, lines) then report("changed its input", name, kept) end
  if not new then
    refused = refused + 1
    local key = name .. ": " .. info.message
    reasons[key] = (reasons[key] or 0) + 1
  else
    applied = applied + 1
    local after, n = sections(new, settings)
    if name == "set_body" then
      for i = 1, #before do if i ~= index + 1 and before[i] ~= after[i] then report("other section", index, args, lines, new) end end
      if clocks(o, heading) ~= clocks(n, n.headings[index]) then report("clock lines", index, args, lines, new) end
      local text = structure.body(n, n.headings[index])
      local again = structure.set_body(n, settings, n.headings[index], text)
      if not again or not vim.deep_equal(structure.body(parse.outline(again, settings), parse.outline(again, settings).headings[index]), text) then report("second time", index, args, lines, new, again or "refused") end
    else
      local size = #heading.children
      local function subtree_count(h) local c = 1 for _, child in ipairs(h.children) do c = c + subtree_count(child) end return c end
      size = subtree_count(heading)
      local expected = vim.deepcopy(before)
      if name == "delete" or name == "copy" or name == "move" then
        for i = index + 1, index + size do
          if name == "delete" then expected[i] = nil elseif name == "copy" then expected[#expected + 1] = before[i] end
        end
      elseif name == "insert" then
        for i, text in ipairs(after) do if text:sub(1, 2) == "n\n" then after[i] = text:gsub("\n([ \t]*),#%+", "\n%1#+") end end
        expected[#expected + 1] = "n\n" .. table.concat(args, "\n", 2)
      end
      local list = {}
      for _, text in pairs(expected) do list[#list + 1] = text end
      table.sort(list)
      table.sort(after)
      if not vim.deep_equal(list, after) then report(name, index, args, lines, new) end
      if name == "move" and not n.headings then report("move", lines, new) end
      if info.row and (name == "move" or name == "copy") then
        local at
        for _, h in ipairs(n.headings) do if h.row == info.row then at = h end end
        if not at or at.title ~= heading.title then report("row", name, index, args, info.row, lines, new) end
      end
    end
  end
end
print(("seed %d: %d applied, %d refused, %d wrong"):format(seed, applied, refused, wrong))
for message, times in vim.spairs(reasons) do print(times, message) end
os.exit(wrong == 0 and 0 or 1)
