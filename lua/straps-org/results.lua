local disk = require("straps-org.disk")
local index = require("straps-org.index")

local M = {}
local uv = vim.uv

local function folder() return require("straps-org.schedule").folder() end

local function plural(count, word) return ("%d %s%s"):format(count, word, count == 1 and "" or "s") end

function M.add(fields)
  local place = vim.fs.joinpath(folder(), ("%d-%s-%d.report"):format(os.time(), uv.hrtime(), uv.os_getpid()))
  return disk.replace(place, vim.json.encode(vim.tbl_extend("force", { at = os.time() }, fields)))
end

function M.list()
  local out = {}
  for name in vim.fs.dir(folder()) do
    local place = vim.fs.joinpath(folder(), name)
    local value = name:find("%.report$") and disk.read_json(place)
    if value and type(value.at) == "number" and type(value.title) == "string" then
      value.place = place
      out[#out + 1] = value
    end
  end
  table.sort(out, function(a, b)
    if a.at ~= b.at then return a.at > b.at end
    return a.place > b.place
  end)
  return out
end

function M.remove(result) uv.fs_unlink(result.place) end

function M.copy(result)
  if type(result.note) ~= "string" then return "this run has no note that waits" end
  vim.fn.setreg('"', result.note)
  if vim.fn.has("clipboard") == 1 then pcall(vim.fn.setreg, "+", result.note) end
  return "the note is copied. p puts it into a buffer"
end

function M.open(result, before)
  local places = result.id and index.find_id(result.id) or {}
  if #places ~= 1 then
    require("straps-org.messages").answer("Org: the heading of this run was not found. x removes this line")
    return false
  end
  if before then before() end
  require("straps-org.jump").to(places[1].path, { id = result.id })
  M.remove(result)
  return true
end

local function one_line(text) return vim.trim((tostring(text):gsub("[%c%s]+", " "))) end

function M.facts(result)
  local out = {}
  if result.tokens then out[1] = plural(result.tokens, "token") end
  if (result.refused or 0) > 0 then out[#out + 1] = plural(result.refused, "refused call") end
  if (result.unanswered or 0) > 0 then out[#out + 1] = plural(result.unanswered, "unanswered question") end
  return table.concat(out, ", ")
end

function M.part(width, add, belt)
  local list, strap = M.list(), require("straps-org.strap")
  if #list == 0 then return end
  add({ chunks = belt("Ran without you", {}, { { ("  %d"):format(#list), "StrapsOrgDim" } }, width) })
  for _, result in ipairs(list) do
    local facts = M.facts(result)
    local group = result.result == "done" and require("straps-org.look").state("done") or "StrapsOrgSoon"
    local tail = { { "  " .. one_line(result.result or "not started"), group } }
    if facts ~= "" then tail[2] = { "  " .. facts, "StrapsOrgDim" } end
    local front = { { "  " .. os.date("%m-%d %H:%M", result.at) .. "  ", "StrapsOrgDate" } }
    local room = math.max(8, width - strap.width_of(front) - strap.width_of(tail) - 1)
    local row = vim.list_extend(front, strap.clipped({ { one_line(result.title) } }, room))
    add({ chunks = vim.list_extend(row, tail), result = result })
    for _, text in ipairs(type(result.texts) == "table" and result.texts or {}) do
      add({ chunks = strap.clipped({ { "    " .. one_line(text), "StrapsOrgDim" } }, width - 1), result = result })
    end
    if type(result.note) == "string" then
      local text = "    Its note was not written. Y copies it: " .. one_line(result.note)
      add({ chunks = strap.clipped({ { text, "StrapsOrgLate" } }, width - 1), result = result })
    end
  end
  add({ chunks = {} })
end

return M
