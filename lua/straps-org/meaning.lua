local parse = require("straps-org.parse")

local M = {}

local function refuse(reason, message) error({ reason = reason, message = message }, 0) end
local function need(condition, message) if not condition then refuse("invalid", message) end end

local function blank(line) return not line:find("[^ \t]") end

local function style(list)
  return list.ordered and "ordered" or list.children[1].tag and "descriptive" or "unordered"
end

local function describe(outline, heading)
  local out = {}
  local function visit(nodes, owner, container)
    for _, node in ipairs(nodes or {}) do
      for row = node.affiliated_row or node.row, node.row - 1 do
        out[row] = { kind = "keyword above " .. node.type, owner = owner, container = container, group = node.row }
      end
      if node.type == "list" then
        for _, item in ipairs(node.children) do
          visit(item.children, item.row, container)
          out[item.row] = {
            kind = "item", owner = owner, container = container, group = node.row,
            box = item.checkbox, counter = item.counter, tag = item.tag, style = style(node),
          }
        end
      else
        for row = node.row, node.end_row - 1 do
          if not blank(outline.lines[row + 1]) then
            out[row] = { kind = node.type, owner = owner, container = container, group = node.type == "table" and node.row or nil }
          end
        end
        visit(node.children, owner, node.row)
      end
    end
  end
  visit(parse.section(outline, heading).elements)
  return out
end

local ATTRIBUTES = { "kind", "owner", "container", "box", "counter", "tag" }

local function pairing()
  local forward, back = {}, {}
  return function(old, new)
    if old == nil or new == nil then return old == new end
    if forward[old] == nil and back[new] == nil then forward[old], back[new] = new, old end
    return forward[old] == new and back[new] == old
  end
end

function M.check(outline, new, heading, edit)
  need(#new.headings == #outline.headings, "the change would add or remove a heading")
  local moved = heading and new.headings[heading.index]
  local before, after = describe(outline, heading), describe(new, moved)
  local source = edit.source or function(row) return row end
  local first, last = moved and moved.row or 0, (moved or new.preamble).section_end
  local same_group, claimed, list_of = pairing(), {}, {}
  local function differs(origin, expected)
    need(origin, "the text would be read as something else in this place")
    origin = origin - (edit.offset or 0)
    local kind = expected.kind or ""
    need(not vim.startswith(kind, "keyword"), ("the keyword on line %d would belong to another element"):format(origin + 1))
    need(kind ~= "table", ("the table on line %d would join another one"):format(origin + 1))
    refuse("invalid", ("the change would give line %d another meaning"):format(origin + 1))
  end
  local function check_row(row, origin)
    local expected = origin and vim.tbl_extend("force", before[origin] or {}, (edit.expected or {})[origin] or {}) or edit.inserted
    local found = after[row] or {}
    for _, name in ipairs(ATTRIBUTES) do
      local value = found[name]
      if (name == "owner" or name == "container") and value then value = source(value) or "inserted" end
      if (value or false) ~= (expected[name] or false) then
        need(origin or name ~= "box" and name ~= "counter", "the text starts with something that would be read as a checkbox or a counter")
        differs(origin, expected)
      end
    end
    local joined = edit.joins and expected.kind == "item" and found.kind == "item"
    local keyword = edit.keeps_owner and vim.startswith(found.kind or "", "keyword")
    if keyword and (found.group and source(found.group)) ~= expected.group then differs(origin, expected) end
    if edit.keeps_style and expected.style ~= found.style then differs(origin, expected) end
    if joined then
      list_of[expected.group] = list_of[expected.group] or found.group
      if list_of[expected.group] ~= found.group then differs(origin, expected) end
    end
    if not joined and not same_group(expected.group, found.group) then
      local claim = claimed[found.group] or { origin, expected }
      differs(claim[1] or origin, claim[2])
    end
    if found.group and not claimed[found.group] and vim.startswith(found.kind, "keyword") then
      claimed[found.group] = { origin, expected }
    end
  end
  for row = first, last - 1 do
    local origin = source(row)
    if origin or edit.inserted ~= false then check_row(row, origin) end
  end
end

return M
