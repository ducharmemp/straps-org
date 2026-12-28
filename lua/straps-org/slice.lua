local parse = require("straps-org.parse")

local M = {}

M.WHOLE = 1000
local REACH = 200

local function closer_of(line)
  local lower = line:lower()
  local kind = lower:match("^[ \t]*#%+begin_(%S+)")
  if kind then return "^[ \t]*#%+end_" .. vim.pesc(kind) .. "[ \t]*$" end
  if lower:find("^[ \t]*#%+begin:") then return "^[ \t]*#%+end:?[ \t]*$" end
  if lower:find("^[ \t]*:[%w_\128-\255-]+:[ \t]*$") and not lower:find("^[ \t]*:end:") then return "^[ \t]*:end:[ \t]*$" end
end

local function containers(lines, from, to)
  local out, row, note = {}, from, nil
  local open_until, notes = {}, {}
  out.notes = notes
  while row < to do
    local line = lines[row + 1]
    local byte = line:byte(1)
    if byte == 32 or byte == 9 then byte = line:byte((line:find("[^ \t]"))) end
    if line:byte(1) == 91 and line:find("^%[fn:[^%]]+%]") or note and byte == nil and (lines[row + 2] or "x"):find("^[ \t]*$") then
      if note then note[2] = row - 1 end
      note = byte ~= nil and { row, to - 1 } or nil
      notes[#notes + 1] = note
    end
    local closer = (byte == 35 or byte == 58) and closer_of(line)
    if closer and not open_until[closer] then
      local stop
      for at = row + 1, to - 1 do
        local text = lines[at + 1]
        local starts = text:byte(1)
        if (starts == 35 or starts == 58 or starts == 32 or starts == 9) and text:lower():find(closer) then
          stop = at
          break
        end
      end
      if stop then
        out[#out + 1] = { row, stop }
        row = stop
      else
        open_until[closer] = true
        out.unclosed = out.unclosed or line:lower():find("^[ \t]*#%+begin_") and row or nil
      end
    end
    row = row + 1
  end
  return out
end

M.containers = containers

local function bounds(lines, spans, from, to, first, last)
  local start, stop = math.max(from, first), math.min(to, last + REACH)
  local lowest = math.max(from, first - REACH)
  while start > lowest and not (lines[start + 1]:find("^[^ \t]") and not lines[start]:find("[^ \t]")) do start = start - 1 end
  while start > from and not lines[start + 1]:find("^[^ \t]") do start = start - 1 end
  for _, span in ipairs(spans) do
    if start > span[1] and start <= span[2] then start = span[1] end
    if stop > span[1] and stop <= span[2] then stop = span[2] + 1 end
  end
  for _, note in ipairs(spans.notes) do if start > note[1] and start <= note[2] then start = note[1] end end
  return start, stop
end

function M.section(outline, heading, first, last, cache)
  local from, to = heading and heading.row + 1 or 0, (heading or outline.preamble).section_end
  if to - from <= M.WHOLE then
    cache.whole = cache.whole or { section = parse.section(outline, heading), base = 0, from = from, to = to }
    return cache.whole
  end
  local held = cache.part
  if held and first >= held.from and last < held.to then return held end
  cache.spans = cache.spans or containers(outline.lines, from, to)
  local start, stop = from, math.min(to, last + REACH)
  if first > from + REACH then start, stop = bounds(outline.lines, cache.spans, from, to, first, last + 1) end
  for _, span in ipairs(cache.spans) do
    if stop > span[1] and stop <= span[2] then stop = span[2] + 1 end
  end
  local head = start == from and heading
  local lines = vim.list_slice(outline.lines, head and from or start + 1, stop)
  local base = head and heading.row or start
  local part = parse.outline(lines, outline.settings)
  cache.part = { section = parse.section(part, head and part.headings[1] or nil), base = base, from = start, to = stop }
  return cache.part
end

return M
