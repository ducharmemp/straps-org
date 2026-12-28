local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local config, lists, parse = require("straps-org.config"), require("straps-org.lists"), require("straps-org.parse")
local counters = require("straps-org.counters")
local count, seed = tonumber(arg[1] or "20000"), tonumber(arg[2] or "1")
math.randomseed(seed)
local function pick(list) return list[math.random(#list)] end
local number = 0
local function word()
  number = number + 1
  return "w" .. number
end

local function file()
  local lines = { pick({ "* TODO h [0/1]", "* h", "* h [%] x" }) }
  if math.random() < 0.3 then lines[#lines + 1] = word() end
  local depth = 0
  for _ = 1, math.random(9) do
    depth = math.max(0, math.min(depth + pick({ -1, 0, 0, 1 }), 3))
    local indent = math.random() < 0.1 and ("\t"):rep(depth) or ("   "):rep(depth)
    local kind = math.random()
    local extra = math.random()
    if extra < 0.05 then
      lines[#lines + 1] = indent .. pick({ "", "  " }) .. pick({ "#+name: ", "#+caption: ", "#+caption[a b]: " }) .. word()
    elseif extra < 0.1 then
      lines[#lines + 1] = indent .. pick({ "", "  " }) .. "| " .. word() .. " |"
    elseif extra < 0.14 then
      vim.list_extend(lines, { indent .. "  :" .. pick({ "LOGBOOK", "note" }) .. ":", indent .. "  " .. word(), indent .. "  :END:" })
    elseif kind < 0.75 then
      lines[#lines + 1] = indent .. pick({ "-", "-", "+", "1.", "7)", indent ~= "" and "*" or "-" }) .. pick({ " ", " ", "  " }) .. pick({ "", "", "[ ] ", "[X] ", "[-] ", "[@4] " }) .. word() .. pick({ "", "", " [1/9]", " =[1/9]=", " :: " .. word() })
    elseif kind < 0.85 then
      lines[#lines + 1] = indent .. "  " .. word()
    elseif kind < 0.92 then
      lines[#lines + 1] = ""
    else
      local kind_name = pick({ "example", "src lua", "quote", "comment" })
      vim.list_extend(lines, { indent .. "  #+begin_" .. kind_name, pick({ indent .. "  ", "", "\t", "      " }) .. word(), pick({ "", "  ,* " .. word(), indent .. "  - [ ] " .. word() }) })
      if math.random() < 0.9 then lines[#lines + 1] = indent .. "  #+end_" .. kind_name:match("%a+") end
    end
  end
  vim.list_extend(lines, { word(), "** DONE k", "- " .. word() })
  return lines
end

local function plain(line)
  line = line:gsub("^[ \t]*", ""):gsub("^[-+*]%f[%s%z]", "-"):gsub("^%d+[.)]%f[%s%z]", "-"):gsub("%[[ X-]%]", ""):gsub("%[%d*[/%%]%d*%]", "[]")
  return (vim.trim(line):gsub("[ \t]+", " "))
end
local function sorted(lines, skip)
  local out = {}
  for _, line in ipairs(lines) do if not skip or not skip[line] then out[#out + 1] = plain(line) end end
  table.sort(out)
  return out
end

local function read(lines, settings)
  local outline, out = parse.outline(lines, settings), {}
  local function name(row) return lines[row + 1]:match("w%d+") or lines[row + 1]:match("new") end
  local function visit(nodes, parent)
    for _, node in ipairs(nodes or {}) do
      if node.type == "list" then
        local number = 0
        for index, item in ipairs(node.children) do
          number = item.counter or number + 1
          local stated = tonumber(item.bullet:match("%d+"))
          out[name(item.row)] = { parent = parent, box = item.checkbox, tag = item.tag, numbered = not stated or stated == number, siblings = #node.children, list = name(node.row) }
          visit(item.children, name(item.row))
        end
      else
        for row = node.row, node.end_row - 1 do
          local own = name(row)
          if own and own ~= parent then out[own] = { parent = parent, kind = node.type, text = (node.type == "src" or node.type == "example") and lines[row + 1]:gsub("^ *", "") or nil } end
        end
        visit(node.children, parent)
      end
    end
  end
  visit(parse.section(outline, outline.headings[1]).elements, "top")
  return out
end

local function above(facts, name)
  local out = {}
  while facts[name] do
    out[name] = true
    name = facts[name].parent
  end
  return out
end

local applied, refused, wrong, reasons = 0, 0, 0, {}
local function report(what, ...)
  wrong = wrong + 1
  if wrong <= 4 then print(what, vim.inspect({ ... })) end
end
for _ = 1, count do
  local lines = file()
  local settings = config.for_lines(lines)
  local o = parse.outline(lines, settings)
  local rows = {}
  for row = 1, o.headings[2].row - 1 do if lists.find(o, row) then rows[#rows + 1] = row end end
  if #rows > 0 then
    local row = pick(rows)
    local found = lists.find(o, row)
    local name = pick({ "set_box", "set_box", "insert", "delete", "move", "shift", "renumber", "set_bullet" })
    local args = { set_box = { pick({ "on", "off", "partial", "toggle", false }) }, insert = { pick({ "before", "after", "child" }), "new" }, move = { pick({ true, false }) }, shift = { pick({ true, false }) },
      set_bullet = { pick({ "-", "+", "*", "1.", "1)" }) } }
    local kept = vim.deepcopy(lines)
    local new, info = lists[name](o, settings, row, unpack(args[name] or {}))
    if not vim.deep_equal(kept, lines) then report("changed its input", name) end
    if not new then
      refused = refused + 1
      local key = name .. ": " .. info.message
      reasons[key] = (reasons[key] or 0) + 1
    else
      applied = applied + 1
      local before, after = sorted(lines), sorted(new)
      if name == "insert" then
        for i, text in ipairs(after) do if text == "- new" then table.remove(after, i) break end end
      elseif name == "delete" then
        local gone = {}
        local next_item = found.list.children[found.index + 1]
        for r = found.item.row, (next_item and next_item.row or found.item.end_row) - 1 do gone[#gone + 1] = lines[r + 1] end
        local rest = {}
        for r = 0, #lines - 1 do if r < found.item.row or r >= found.item.row + #gone then rest[#rest + 1] = lines[r + 1] end end
        local function filled(text) return text ~= "" end
        before, after = vim.tbl_filter(filled, sorted(rest)), vim.tbl_filter(filled, after)
      end
      if name == "insert" then
        local function filled(text) return text ~= "" end
        before, after = vim.tbl_filter(filled, before), vim.tbl_filter(filled, after)
      end
      if not vim.deep_equal(before, after) then report(name .. " text", row, args[name], lines, new) end
      if name ~= "delete" and name ~= "insert" and #new ~= #lines then report(name .. " length", row, lines, new) end
      local n = parse.outline(new, settings)
      if vim.list_slice(new, n.headings[2].row + 1)[1] ~= "** DONE k" then report("heading", lines, new) end
      if name ~= "delete" then
        local at = lists.find(n, info.row)
        local own = name == "insert" and "- new" or plain(lines[found.item.row + 1])
        if at.item.row ~= info.row or plain(new[info.row + 1]) ~= own then report(name .. " row", row, info.row, args[name], lines, new) end
      end
      local old, now, own = read(lines, settings), read(new, settings), lines[found.item.row + 1]:match("w%d+")
      local ancestors, below = above(old, own), {}
      for other in pairs(old) do if above(old, other)[own] then below[other] = true end end
      for other, fact in pairs(old) do
        local after = now[other]
        if not after then
          if name ~= "delete" or not below[other] then report(name .. " lost " .. other, row, lines, new) end
        else
          local parent = fact.parent
          if name == "shift" and other == own then
            parent = args.shift[1] and lines[found.list.children[found.index - 1].row + 1]:match("w%d+") or old[fact.parent].parent
          elseif name == "shift" and not args.shift[1] and fact.siblings and not fact.kind and fact.parent == old[own].parent and after.parent == own then
            parent = own
          end
          if after.parent ~= parent then report(name .. " parent of " .. other, row, args[name], lines, new) end
          if after.kind ~= fact.kind or after.text ~= fact.text or after.tag ~= fact.tag and not (fact.tag or ""):find("%[") then report(name .. " kind of " .. other, row, args[name], lines, new) end
          local may_change = ancestors[other] or above(now, own)[other] or name == "set_box" and below[other]
          if after.box ~= fact.box and not may_change then report(name .. " box of " .. other, row, args[name], lines, new) end
        end
      end
      local forward, back, changed = {}, {}, {}
      for other, fact in pairs(old) do
        local after = now[other]
        local taken = name == "shift" and (other == own or after and after.parent == own and fact.parent ~= own)
        if fact.list and after and not taken then
          forward[fact.list], back[after.list or "none"] = forward[fact.list] or after.list or "none", back[after.list or "none"] or fact.list
          if forward[fact.list] ~= after.list or back[after.list] ~= fact.list then report(name .. " list of " .. other, row, args[name], lines, new) end
        end
        if after and not fact.kind and (after.box ~= fact.box or ancestors[other]) and name ~= "renumber" and name ~= "set_bullet" and name ~= "move" and not (name == "insert" and other == own and args.insert[1] ~= "child") then changed[other] = true end
      end
      local rows = {}
      for at, line in ipairs(new) do if changed[line:match("w%d+")] and line:find("^%s*[-+*%d]+[.)]?%s") then rows[#rows + 1] = at - 1 end end
      if not vim.deep_equal(counters.refresh(new, settings, rows, rows), new) then report(name .. " counters", row, args[name], lines, new) end
      if name == "set_box" and type(info.value) ~= "nil" and (now[own].box or false) ~= info.value then report("box not set", row, args[name], lines, new) end
      if name ~= "delete" and name ~= "set_box" and not now[name == "insert" and "new" or own].numbered then report(name .. " number", row, args[name], lines, new) end
      for _, line in ipairs(new) do if line:find("=%[%d+/%d+%]=") and not line:find("=[1/9]=", 1, true) then report("verbatim", lines, new) end end
      if name == "move" then
        local back = lists.move(n, settings, info.row, not args.move[1])
        local original = lists.renumber(o, settings, row)
        local again = back and lists.renumber(parse.outline(back, settings), settings, found.item.row)
        if not vim.deep_equal(again, original) then report("move back", row, args.move, lines, new, back or "refused") end
      end
    end
  end
end
print(("seed %d: %d applied, %d refused, %d wrong"):format(seed, applied, refused, wrong))
for message, times in vim.spairs(reasons) do print(times, message) end
os.exit(wrong == 0 and 0 or 1)
