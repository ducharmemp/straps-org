local M = {}

local SPACES = { [0xA0] = true, [0x1680] = true, [0x202F] = true, [0x205F] = true, [0x3000] = true, [0xFEFF] = false }
local LETTERS = { [0xAA] = true, [0xB5] = true, [0xBA] = true }
local PUNCTUATION = {
  { 0xA1, 0xBF }, { 0xD7, 0xD7 }, { 0xF7, 0xF7 }, { 0x2010, 0x205E }, { 0x20A0, 0x20CF }, { 0x2190, 0x2BFF }, { 0x2E00, 0x2E7F },
    { 0x3001, 0x3004 },
  { 0x3008, 0x3020 }, { 0x3030, 0x3030 }, { 0xFE10, 0xFE1F }, { 0xFE30, 0xFE6F }, { 0xFF01, 0xFF0F }, { 0xFF1A, 0xFF20 },
    { 0xFF3B, 0xFF40 },
  { 0xFF5B, 0xFF65 }, { 0x1F000, 0x1FAFF },
}
local CJK = { { 0x3005, 0x3007 }, { 0x3040, 0x30FF }, { 0x3400, 0x4DBF }, { 0x4E00, 0x9FFF }, { 0xAC00, 0xD7AF }, { 0xF900, 0xFAFF },
  { 0x20000, 0x3FFFF } }

local function within(ranges, code)
  for _, range in ipairs(ranges) do
    if code >= range[1] and code <= range[2] then return true end
  end
  return false
end

local function decode(char)
  local a, b, c, d = char:byte(1, 4)
  if d then return (a % 8) * 262144 + (b % 64) * 4096 + (c % 64) * 64 + d % 64 end
  if c then return (a % 16) * 4096 + (b % 64) * 64 + c % 64 end
  return b and (a % 32) * 64 + b % 64 or a
end

local known = {}

function M.class(char)
  if char == "" then return "edge" end
  if #char == 1 then
    if char:find("%s") then return "space" end
    return char:find("%w") and "word" or char:find("%p") and "punct" or "word"
  end
  local class = known[char]
  if not class then
    local code = decode(char)
    if SPACES[code] or code >= 0x2000 and code <= 0x200B then
      class = "space"
    elseif not LETTERS[code] and within(PUNCTUATION, code) then
      class = "punct"
    else
      class = within(CJK, code) and "cjk" or "word"
    end
    known[char] = class
  end
  return class
end

function M.tab_stops(buf)
  local own = vim.bo[buf].vartabstop
  return own ~= "" and own ~= "0" and vim.tbl_map(tonumber, vim.split(own, ",")) or vim.bo[buf].tabstop
end

local function to_next_stop(at, stops)
  if type(stops) == "number" then return stops - at % stops end
  local stop = 0
  for _, size in ipairs(stops) do
    stop = stop + size
    if at < stop then return stop - at end
  end
  return stops[#stops] - (at - stop) % stops[#stops]
end

function M.width(text, tabstop)
  if not text:find("%c") then return vim.api.nvim_strwidth(text) end
  local total = 0
  for part, control in (text .. "\n"):gmatch("(%C*)(%c)") do
    total = total + vim.api.nvim_strwidth(part)
    if control == "\t" then
      total = total + (tabstop and to_next_stop(total, tabstop) or 1)
    else
      total = total + 2
    end
  end
  return total - 2
end

function M.clusters(text)
  if not text:find("[\128-\255]") then return vim.split(text, "") end
  return vim.fn.split(text, "\\zs")
end

function M.before(text, at, first)
  if at <= (first or 1) then return "" end
  local from = at - 1
  while from > (first or 1) and at - from < 4 and text:find("^[\128-\191]", from) do from = from - 1 end
  return text:sub(from, at - 1)
end

function M.at(text, at, last)
  if at > (last or #text) then return "" end
  return text:match("^[%z\1-\127]", at) or text:match("^[\194-\244][\128-\191]+", at) or text:sub(at, at)
end

return M
