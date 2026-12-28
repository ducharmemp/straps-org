local address = require("straps-org.address")
local grid = require("straps-org.grid")
local index = require("straps-org.index")
local look = require("straps-org.look")
local strap = require("straps-org.strap")

local M = {}

local MAX_LINES = 60

function M.name(path) return (vim.fs.basename(path):gsub("%.org$", "")) end

function M.heading(entry, heading)
  local above = {}
  local parent = heading.parent
  while parent do
    table.insert(above, 1, address.title(parent))
    parent = parent.parent
  end
  table.insert(above, 1, M.name(entry.path))
  local place = "  " .. table.concat(above, " › ")
  local tags = #heading.tags > 0 and "  :" .. table.concat(heading.tags, ":") .. ":" or ""
  local function parts()
    local out, done = {}, heading.done and "StrapsOrgTitleDone" or "StrapsOrgTitle"
    for _, chunk in ipairs(grid.chunks(heading.title, "title", done)) do out[#out + 1] = { chunk[1], chunk[2] } end
    if #out == 0 then out[1] = { "(no title)", "StrapsOrgDim" } end
    vim.list_extend(out, { { place, "StrapsOrgDim" }, { tags, "StrapsOrgTag" } })
    return out
  end
  local state = heading.state and look.of(heading)
  local mark = strap.buckle(math.max(2, heading.level), state)
  return {
    parts = parts, text = heading.title .. place .. tags, lead = { { mark, state and look.state(state) or look.gradient("You", 1) } },
    path = entry.path, entry = entry, heading = heading,
    address = function() return address.of(entry.outline, heading) end,
    preview = function()
      return vim.list_slice(entry.outline.lines, heading.row + 1, math.min(heading.subtree_end, heading.row + MAX_LINES)), true
    end,
  }
end

function M.file(entry)
  return {
    parts = { { M.name(entry.path), "StrapsOrgTitle" }, { "  " .. vim.fn.fnamemodify(entry.path, ":~"), "StrapsOrgDim" } },
    lead = { { "⟦⟧ ", look.gradient("You", 1) } }, path = entry.path, entry = entry,
    preview = function() return vim.list_slice(entry.outline.lines, 1, MAX_LINES), true end,
  }
end

function M.all(options)
  options = options or {}
  local unread, out = index.unread(), {}
  for _, entry in ipairs(index.entries()) do
    if options.files then out[#out + 1] = M.file(entry) end
    for _, heading in ipairs(entry.outline.headings) do
      if not options.keep or options.keep(entry, heading) then out[#out + 1] = M.heading(entry, heading) end
    end
  end
  return out, unread
end

return M
