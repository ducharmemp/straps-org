local cinch = require("straps-org.cinch")
local chars = require("straps-org.chars")
local display = chars.width
local facts_of = require("straps-org.facts")
local look = require("straps-org.look")
local parse = require("straps-org.parse")

local M = {}

local function width_of(chunks)
  local width = 0
  for _, chunk in ipairs(chunks) do width = width + display(chunk[1]) end
  return width
end
M.width_of = width_of

function M.clipped(chunks, room)
  if width_of(chunks) <= room then return chunks end
  local out, left = {}, math.max(0, room - display("…"))
  for _, chunk in ipairs(chunks) do
    local text = {}
    for _, char in ipairs(chars.clusters(chunk[1])) do
      left = left - display(char)
      if left < 0 then break end
      text[#text + 1] = char
    end
    out[#out + 1] = { table.concat(text), chunk[2] }
    if left < 0 then break end
  end
  out[#out + 1] = { "…", "StrapsOrgDim" }
  return out
end

local FIGURE, SHORTEST_TITLE = 12, 4
local CALM = { away = true, copy = true, unknown = true }
local STITCH = { done = "╪", dropped = "╪", failed = "╳", running = "●", waiting = "◆", open = "∘", sewn = "╫" }

function M.kind(state_look, agent)
  if state_look == "done" or state_look == "dropped" then return "System", agent and "═" or "━" end
  if agent then return "Cinch", "═" end
  return "You", "━"
end

function M.look(facts)
  local now = facts.now
  if not now or CALM[now.phase] then return facts.look end
  if now.phase == "running" or now.phase == "waiting" or now.phase == "failed" then return now.phase end
  return facts.look == "running" and "open" or facts.look
end

local function is_sewn(facts) return M.look(facts) == "done" and facts_of.is_sewn(facts) end

function M.kind_of(facts)
  if facts.now and CALM[facts.now.phase] then return "System", "═" end
  return M.kind(M.look(facts), facts.agent)
end

local function band(kind, char, from, width, total)
  local cells, size = {}, display(char)
  for cell = 1, math.floor(width / size) do
    local step = math.min(look.STEPS, math.floor((from + (cell - 1) * size) * look.STEPS / math.max(1, total)) + 1)
    cells[cell] = { char, look.gradient(kind, step) }
  end
  return cells
end

local function stitch(cells, last, marks)
  if #marks == 0 or last < 4 then return 1 end
  local gap = math.max(2, math.min(4, math.floor((last - 1) / #marks)))
  local at = 2
  for index, mark in ipairs(marks) do
    if at + gap > last and index < #marks then
      cells[at] = { "…", look.state("open") }
      return at + 1
    end
    if at > last then return at end
    cells[at] = { STITCH[mark], look.state(mark == "sewn" and "done" or mark) }
    at = at + gap
  end
  return at
end

local function merged(cells)
  local out = {}
  for _, cell in ipairs(cells) do
    local last = out[#out]
    if last and last[2] == cell[2] then last[1] = last[1] .. cell[1] else out[#out + 1] = { cell[1], cell[2] } end
  end
  return out
end

M.merged = merged

local BARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

function M.bars(numbers, count, most, kind, size)
  local cells = {}
  for index = 1, count do
    local step = numbers[index] and numbers[index] > 0 and math.max(1, math.min(#BARS, math.ceil(numbers[index] / most * #BARS)))
    cells[index] = { (step and BARS[step] or "·"):rep(size or 1), step and look.gradient(kind, step) or "StrapsOrgFaint" }
  end
  return merged(cells)
end

function M.agent_of(record) return parse.property(parse.properties(record.outline, record.heading), "AGENT") end

local function note(places, cells, char, first, size)
  local out = { width = #cells, cells = cells, char = char, marks = {} }
  if first and first + size - 1 <= #cells then out.figure = { at = first - 1, width = size } end
  for index, cell in ipairs(cells) do
    local is_figure = out.figure and index >= first and index < first + size
    if not is_figure and cell[1] ~= char and cell[1] ~= "…" then out.marks[#out.marks + 1] = index - 1 end
  end
  places.strap = out
end

function M.band(kind, char, from, width, total, marks, figure, places)
  width = math.max(0, width)
  local cells = band(kind, char, from, width, total)
  local taken = figure and #figure > 0 and #figure + 2 or 0
  local at = math.min(stitch(cells, #cells - taken, marks or {}) + 1, #cells - taken + 2)
  if taken > 0 and at > 0 then for index, cell in ipairs(figure) do cells[at + index - 1] = cell end end
  local size = display(char)
  local left = width - width_of(cells)
  for index = #cells, 1, -1 do
    if left >= 0 then break end
    if cells[index][1] == char then left = left + display(table.remove(cells, index)[1]) end
  end
  while left < 0 do left = left + display(table.remove(cells)[1]) end
  for _ = 1, math.floor(left / size) do cells[#cells + 1] = { char, cells[#cells] and cells[#cells][2] or look.gradient(kind, 1) } end
  if places and size == 1 and #cells > 0 then note(places, cells, char, taken > 0 and at > 0 and at or nil, taken - 2) end
  local out = merged(cells)
  left = left % size
  if left > 0 then out[#out + 1] = { (" "):rep(left) } end
  return out
end

function M.time(facts)
  local minutes, running = 0, false
  if facts.worked then minutes, running = facts.worked() end
  if minutes == 0 and not running then return facts.effort and { { "  ≈" .. facts.effort, "StrapsOrgDim" } } or {} end
  local group = running and look.state("running") or facts.planned and minutes > facts.planned and "StrapsOrgLate" or "StrapsOrgDim"
  local out = { { (running and "  ● " or "  ◷ ") .. ("%d:%02d"):format(math.floor(minutes / 60), math.floor(minutes % 60)), group } }
  if facts.effort then out[2] = { "/" .. facts.effort, "StrapsOrgDim" } end
  return out
end

local function reserve(facts) return #facts.marks > 0 and math.min(4 * #facts.marks + 2, 14) or 0 end

local function plan_text(plan, room)
  local whole = plan.front .. plan.title .. plan.back
  if display(whole) <= room then return whole end
  local left = room - display(plan.front .. plan.back)
  if plan.title ~= "" and left >= SHORTEST_TITLE then return plan.front .. cinch.clipped(plan.title, left) .. plan.back end
  for _, form in ipairs(plan.shorter or {}) do if display(form) <= room then return form end end
  return display(plan.short) > room and plan.least or plan.short
end

function M.word(facts, room)
  local plan = facts.plan
  if plan and (plan.wins or not facts.now) then
    return { "  " .. plan_text(plan, room - 2), plan.group and look.state(plan.group) or "StrapsOrgDim" }
  end
  return facts.now and cinch.word(facts.now, facts.look) or nil
end

function M.agent(facts, room, without_word)
  local now, word = facts.now, not without_word and M.word(facts, room) or nil
  if not now then
    return vim.list_extend({ word }, facts.agent and { { "  " .. cinch.short_name(facts.agent, facts.title), "StrapsOrgDim" } } or {})
  end
  local out, spare = { word }, FIGURE + reserve(facts)
  local function fits(chunks, spare)
    if width_of(out) + width_of(chunks) + spare <= room then vim.list_extend(out, chunks) end
  end
  local before = #out
  for _, chunks in ipairs({ cinch.leaving(now), cinch.leaving_sign(now) }) do if #out == before then fits(chunks, 0) end end
  local is_told = #out > before
  fits(cinch.tokens(now), 0)
  fits(cinch.gauge(now), 0)
  fits({ { "  " .. cinch.short_name(facts.agent, facts.title), "StrapsOrgDim" } }, spare)
  return out, is_told
end

function M.mark(facts)
  local state_look = M.look(facts)
  return { "  " .. STITCH[state_look or "open"], look.state(state_look or "open") }
end

function M.state(facts)
  local out = {}
  if facts.level == 1 and is_sewn(facts) then out[1] = { " " .. STITCH.sewn, look.state("done") } end
  if facts.look then out[#out + 1] = { " " .. facts.word, look.state(facts.look) } end
  if facts.commented then out[#out + 1] = { " comment", "StrapsOrgDim" } end
  return out
end

local function counts(facts)
  return facts.total > 0 and { { ("  %d/%d"):format(facts.done, facts.total), "StrapsOrgDim" } } or {}
end

local function tags(facts) return #facts.tags > 0 and { { "  " .. table.concat(facts.tags, " "), "StrapsOrgTag" } } or {} end

function M.tail(facts, without_tags, room)
  local out = vim.list_extend(M.state(facts), counts(facts))
  if not without_tags then vim.list_extend(out, tags(facts)) end
  vim.list_extend(out, M.time(facts))
  return vim.list_extend(out, (M.agent(facts, (room or 0) - width_of(out))))
end

function M.least(facts, without_tags)
  local width = width_of(M.tail(facts, without_tags, 0))
  return width == 0 and 0 or width + cinch.spare(facts.now)
end

function M.folded(facts, room, below, below_short)
  local now, word = facts.now, M.word(facts, room - FIGURE)
  local name = facts.agent and { { "  " .. cinch.short_name(facts.agent, facts.title), "StrapsOrgDim" } } or {}
  local parts = {
    { M.state(facts), rank = 3 }, { counts(facts), rank = 4 }, { tags(facts), rank = 8 },
    { M.time(facts), rank = 7 }, { word and { word } or {}, rank = 1, short = word and { M.mark(facts) } },
    { now and cinch.leaving(now) or {}, rank = 2.5, short = now and cinch.leaving_sign(now) },
    { now and cinch.tokens(now) or {}, rank = 5 }, { now and cinch.gauge(now) or {}, rank = 6 },
    { name, rank = 9, spare = FIGURE + reserve(facts) },
    { below, rank = 2, short = below_short },
  }
  local order, taken, out = vim.list_slice(parts), 0, {}
  table.sort(order, function(a, b) return a.rank < b.rank end)
  for _, part in ipairs(order) do
    for _, chunks in ipairs({ part[1], part.short }) do
      local size = width_of(chunks)
      if not part.chosen and size > 0 and taken + size + (part.spare or 0) <= room then part.chosen, taken = chunks, taken + size end
    end
  end
  for _, part in ipairs(parts) do vim.list_extend(out, part.chosen or {}) end
  return out
end

function M.line(facts, from, room, width, places)
  local kind, char = M.kind_of(facts)
  if facts.plan and facts.plan.is_dashed then char = "╍" end
  local figure = facts.now and cinch.figure(facts.now, facts.look, room - 4, reserve(facts)) or {}
  if facts.level > 1 then
    local more = #figure > 0 and #figure + 2 or 0
    char = facts.plan and facts.plan.is_dashed and char or facts.agent and "╌" or "─"
    room = math.min(room, display(char) * ((#facts.marks > 0 and 3 * #facts.marks + 3 or 3) + more))
  end
  local out = M.band(kind, char, from, room, width, facts.marks, figure, places)
  if places and places.strap then places.strap.at = from end
  return out
end

function M.last_agent(facts, room)
  if not facts.last_agent then return {} end
  local out = { { "  last agent " .. cinch.short_name(facts.last_agent, facts.title), "StrapsOrgDim" } }
  return width_of(out) <= room and out or {}
end

function M.heading(facts, from, width, tail, places)
  tail = tail or M.tail(facts, false, width - from)
  if facts.last_agent then
    local least_line = #facts.marks > 0 and 3 * #facts.marks + 3 or 3
    tail = vim.list_extend(vim.list_slice(tail), M.last_agent(facts, width - from - width_of(tail) - least_line))
  end
  return vim.list_extend(M.line(facts, from, width - from - width_of(tail), width, places), tail)
end

local LEVELS = { "◇ ", "▹ ", "· " }

function M.buckle(level, state_look, facts)
  if level == 1 then return "⟦ ", state_look == "running" and "  " or " ⟧" end
  if facts and is_sewn(facts) then return STITCH.sewn .. " ", "" end
  return state_look and STITCH[state_look] .. " " or LEVELS[math.min(level - 1, #LEVELS)], ""
end

function M.places(facts, sign, group, at)
  local now = facts.now
  return { sign = { at = at or 0, width = 1, cells = { { vim.fn.strcharpart(sign, 0, 1), group } } },
    is_running = now ~= nil and now.phase == "running" }
end

function M.on_screen(win, row, places, rail)
  local info, first = vim.fn.getwininfo(win)[1], vim.fn.screenpos(win, row + 1, 1).row
  local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  if first == 0 or view.leftcol > 0 or view.skipcol > 0 and view.topline == row + 1 then return nil end
  local bottom, left = info.winrow + info.winbar + info.height - 1, info.wincol + (rail or info.textoff)
  local out = { is_running = places.is_running }
  for _, name in ipairs({ "sign", "strap" }) do
    local part = places[name]
    local line = part and first + (part.line or 0)
    if part and line <= bottom then
      out[name] = vim.tbl_extend("force", part, { row = line, col = left + part.at, cells = part.cells })
    end
  end
  return out.sign and out or nil
end

return M
