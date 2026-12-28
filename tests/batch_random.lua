local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local address, batch = require("straps-org.address"), require("straps-org.batch")
local config, parse, structure = require("straps-org.config"), require("straps-org.parse"), require("straps-org.structure")
local count, seed = tonumber(arg[1] or "500"), tonumber(arg[2] or "1")
math.randomseed(seed)
local NOW = { year = 2026, month = 1, day = 5, hour = 10, minute = 0 }
local CLOCK = "CLOCK: [2026-01-04 Sun 10:00]--[2026-01-04 Sun 11:00] =>  1:00"

local function pick(list) return list[math.random(#list)] end
local function chance(n) return math.random(n) == 1 end

local function body()
  local out = {}
  for _ = 1, math.random(0, 3) do
    if chance(2) then
      for index = 1, math.random(1, 4) do
        out[#out + 1] = "- " .. pick({ "", "[ ] ", "[X] " }) .. "item " .. index .. pick({ "", " [0/0]" })
        if chance(3) then out[#out + 1] = "  - " .. pick({ "", "[ ] ", "[X] " }) .. "sub" end
      end
    else
      out[#out + 1] = pick({ "text", "| a | b |", "* text" and "more text", "" })
    end
    out[#out + 1] = pick({ "end", "", "end" })
  end
  return out
end

local function make()
  local lines, level = chance(3) and { "top", "- [ ] top item" } or {}, 0
  local total = math.random(2, 9)
  for number = 1, total do
    level = math.random(1, level + 1)
    local state = pick({ "", "TODO ", "DONE " })
    lines[#lines + 1] = ("*"):rep(level) .. " " .. state .. "h" .. number .. pick({ "", " [0/0]", " [%]" }) .. pick({ "", " :t:" })
    if chance(4) then lines[#lines + 1] = pick({ "SCHEDULED: <2026-01-02 Fri +1w>", "DEADLINE: <2026-02-01 Sun>" }) end
    vim.list_extend(lines, { ":PROPERTIES:", ":ID: h" .. number, ":END:" })
    if chance(4) then vim.list_extend(lines, { ":LOGBOOK:", CLOCK, ":END:" }) end
    vim.list_extend(lines, body())
  end
  return lines, total
end

local function item_lines(outline, heading)
  local out = {}
  for index, line in ipairs(structure.body(outline, heading)) do if line:find("^%s*%- ") then out[#out + 1] = index end end
  return out
end

local function operation(outline, total, number)
  local id = "h" .. math.random(total)
  local at, other = { id = id }, { id = "h" .. math.random(total) }
  local _, heading = address.find(outline, at)
  local items = item_lines(outline, heading)
  local place = pick({ "first", "last", "before", "after" })
  local name = pick({ "set", "set", "body", "insert", "move", "copy", "delete", "shift", "note", "clock_in", "item", "item", "item" })
  if name == "set" then
    return pick({
      { op = "set", at = at, state = pick({ "TODO", "DONE" }) }, { op = "set", at = at, title = "renamed " .. number },
      { op = "set", at = at, properties = { { name = "P", value = "v" .. number } } }, { op = "set", at = at, tags = { "new" }, priority = "A" },
    })
  elseif name == "body" then
    return { op = "body", at = at, lines = body() }
  elseif name == "insert" then
    return { op = "insert", at = at, place = place, lines = { "* TODO new " .. number, "text", "** below " .. number } }
  elseif name == "move" or name == "copy" then
    return { op = name, at = at, to = other, place = place }
  elseif name == "shift" then
    return { op = "shift", at = at, delta = pick({ 1, -1 }), whole = chance(2) }
  elseif name == "note" then
    return { op = "note", at = at, text = "note " .. number }
  elseif name ~= "item" then
    return { op = name, at = at }
  elseif #items == 0 then
    return nil
  end
  return vim.tbl_extend("force", pick({
    { op = "box", value = pick({ "on", "off", false }) }, { op = "item_delete" }, { op = "item_move", down = chance(2) }, { op = "item_shift", right = chance(2) },
    { op = "item_insert", place = pick({ "before", "after", "child" }), text = "added " .. number, box = chance(2) }, { op = "bullet", value = pick({ "+", "1." }) },
  }), { at = at, line = pick(items) })
end

local PHASE = { body = 1, set = 4, note = 3, clock_in = 3 }
local function phase(each) return PHASE[each.op] or each.line and 1 or 2 end

local function tie(operations)
  local seen = {}
  for _, each in ipairs(operations) do
    local target = each.to or each.at
    local key = each.place and phase(each) == 2 and target.id .. each.place or each.place and target.id .. each.line .. each.place or phase(each) == 3 and target.id
    if key and seen[key] then return true end
    if key then seen[key] = true end
  end
  return false
end

local new_id, ids = address.new_id, 0
address.new_id = function()
  ids = ids + 1
  return "copy" .. ids
end

local function apply(outline, operations)
  ids = 0
  return batch.apply(outline, outline.settings, { operations = operations }, { now = NOW })
end

local function heading_of(outline, id)
  local ok, heading = address.find(outline, { id = id })
  return ok and heading or nil
end

local function without_copies(lines) return (table.concat(lines, "\n"):gsub(":ID: copy%d+", ":ID: copy"):gsub(":LAST_REPEAT:[^\n]*\n", "")) end

local wrong, accepted, refused, compared = 0, 0, 0, 0
for number = 1, count do
  local lines, total = make()
  local outline = parse.outline(lines, config.for_lines(lines))
  local operations = {}
  for index = 1, math.random(1, 4) do operations[#operations + 1] = operation(outline, total, index) end
  local function check(condition, what, details)
    if condition then return end
    wrong = wrong + 1
    if wrong <= 3 then print(number, what, table.concat(lines, "\n"), vim.inspect(operations), details or "") end
  end
  if #operations > 0 then
    local ok, new, results = pcall(apply, outline, vim.deepcopy(operations))
    check(ok, "error", new)
    if ok and not new then refused = refused + 1 end
    if ok and new then
      accepted = accepted + 1
      local touched, deleted = {}, {}
      for index, each in ipairs(operations) do
        touched[each.at.id] = true
        local result = results[index]
        if each.op ~= "delete" then
          local found, heading = address.find(new, result.address)
          local creates = each.op == "insert" or each.op == "copy"
          local id = found and parse.property(parse.section(new, heading), "ID")
          check(found and (creates and id ~= each.at.id or id == each.at.id), "address", vim.inspect(result))
          check(found and vim.deep_equal(address.revisions(new, heading), result.revisions), "revisions")
        else
          local heading = heading_of(outline, each.at.id)
          for _, other in ipairs(outline.headings) do
            if other.row >= heading.row and other.row < heading.subtree_end then deleted[parse.property(parse.section(outline, other), "ID")] = true end
          end
        end
      end
      for index = 1, total do
        local id = "h" .. index
        local before, after = heading_of(outline, id), heading_of(new, id)
        check((after ~= nil) == not deleted[id], "a heading is lost or doubled", id)
        if after and not touched[id] then
          local function line(heading) return { heading.state or "", heading.priority or "", address.title(heading), heading.tags } end
          check(vim.deep_equal(line(before), line(after)), "another heading line changed", id)
          for _, part in ipairs({ "metadata", "body" }) do
            local same = address.revision(outline, before, part) == address.revision(new, after, part)
            check(same, "another heading changed", id .. " " .. part .. "\n" .. table.concat(new.lines, "\n"))
          end
        end
      end
      if not tie(operations) then
        local shuffled = vim.deepcopy(operations)
        for index = #shuffled, 2, -1 do
          local other = math.random(index)
          shuffled[index], shuffled[other] = shuffled[other], shuffled[index]
        end
        local again, problem = apply(outline, shuffled)
        check(again and without_copies(again.lines) == without_copies(new.lines), "the order of the request matters", vim.inspect(problem) .. "\n" .. table.concat(new.lines, "\n"))
        table.sort(shuffled, function(a, b)
          if phase(a) ~= phase(b) then return phase(a) < phase(b) end
          if a.op == "shift" and b.op == "shift" then return heading_of(outline, a.at.id).row < heading_of(outline, b.at.id).row end
          if a.line and a.line == b.line then
            local rank = { box = 0, before = 2 }
            return (rank[a.op] or rank[a.place] or 1) < (rank[b.op] or rank[b.place] or 1)
          end
          return (a.line or 0) > (b.line or 0)
        end)
        local one, failed = outline, nil
        for _, each in ipairs(shuffled) do
          local next_one, reason = apply(one, { each })
          if not next_one then failed = reason break end
          one = next_one
        end
        if not failed then
          compared = compared + 1
          check(without_copies(one.lines) == without_copies(new.lines), "one by one differs", table.concat(new.lines, "\n") .. "\n=====\n" .. table.concat(one.lines, "\n"))
        end
      end
    end
  end
end
address.new_id = new_id
print(("seed %d: %d accepted, %d refused, %d compared with single requests, %d wrong"):format(seed, accepted, refused, compared, wrong))
os.exit(wrong == 0 and accepted > 0 and refused > 0 and compared > 0 and 0 or 1)
