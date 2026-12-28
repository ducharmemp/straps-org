local calendar = require("straps-org.calendar")
local clock = require("straps-org.clock")
local date = require("straps-org.date")
local grid = require("straps-org.grid")
local look = require("straps-org.look")
local strap = require("straps-org.strap")

local M = {}

local NAME, TOTAL, SHARE = 11, 8, 10
local MOST_DAYS, MOST_SINGLE, WIDEST_SPARK, LEAST_SPARK = 14, 90, 31, 12
local SHORT = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

function M.collect(records, range, now)
  local groups, by_outline = {}, {}
  for _, record in ipairs(records) do
    local group = by_outline[record.outline]
    if not group then
      group = { path = record.path, outline = record.outline, records = {} }
      by_outline[record.outline], groups[#groups + 1] = group, group
    end
    group.records[record.heading.index] = record
  end
  local out, all = {}, 0
  for _, group in ipairs(groups) do
    local pieces = vim.tbl_filter(function(piece) return piece.heading ~= nil and group.records[piece.heading.index] ~= nil end,
      clock.pieces(group.outline, range, now))
    group.pieces, group.sums = pieces, clock.sums(group.outline, pieces)
    if group.sums.all > 0 then out[#out + 1] = group end
    all = all + group.sums.all
  end
  return out, all
end

local function hour_of(time, start, stop)
  if time <= start then return 0 end
  if time >= stop then return 24 end
  local at = os.date("*t", time)
  return at.hour + at.min / 60
end

local function hours(groups, first, count)
  local low, high = 8, 18
  for position = 0, count - 1 do
    local start, stop = clock.day_start(first + position), clock.day_start(first + position + 1)
    for _, group in ipairs(groups) do
      for _, piece in ipairs(group.pieces) do
        if piece.from and piece.from < stop and piece.to > start then
          low = math.min(low, math.floor(hour_of(piece.from, start, stop)))
          high = math.max(high, math.ceil(hour_of(piece.to, start, stop)))
        end
      end
    end
  end
  return low, math.min(24, high)
end

local function scale(low, high, room)
  local text, step = (" "):rep(NAME), room / (high - low) >= 3 and 1 or room / (high - low) >= 1.5 and 2 or 6
  local cells = {}
  for index = 1, room do cells[index] = " " end
  for hour = low, high - 1 do
    local at, word = math.floor((hour - low) * room / (high - low)) + 1, tostring(hour)
    if hour % step == 0 and at + #word - 1 <= room then for index = 1, #word do cells[at + index - 1] = word:sub(index, index) end end
  end
  return { { text .. table.concat(cells), "StrapsOrgDim" } }
end

local function day_row(groups, day, low, high, room)
  local start, stop, minutes, cells = clock.day_start(day), clock.day_start(day + 1), 0, {}
  for _, group in ipairs(groups) do
    for _, piece in ipairs(group.pieces) do
      if piece.from and piece.from < stop and piece.to > start then
        local from, to = math.max(piece.from, start), math.min(piece.to, stop)
        local record = group.records[piece.heading.index]
        minutes = minutes + math.floor((to - from) / 60)
        local left = math.floor((hour_of(from, start, stop) - low) * room / (high - low)) + 1
        local right = math.max(left, math.ceil((hour_of(to, start, stop) - low) * room / (high - low)))
        local is_agents = clock.was_agents(record.outline, record.heading)
        for index = left, math.min(room, right) do cells[index] = cells[index] or { agent = is_agents, running = false } end
        if piece.running and piece.to <= stop and cells[math.min(room, right)] then cells[math.min(room, right)].running = true end
      end
    end
  end
  local number = select(3, date.from_day_number(day))
  local weekday = calendar.weekday_number(day)
  local out = { { ("  %s %2d   "):format(SHORT[weekday + 1], number), weekday % 6 == 0 and "StrapsOrgDim" or "StrapsOrgTitle3" } }
  for index = 1, room do
    local cell = cells[index]
    local step = math.min(look.STEPS, math.floor((index - 1) * look.STEPS / room) + 1)
    if not cell then out[#out + 1] = { "·", "StrapsOrgFaint" }
    elseif cell.running then out[#out + 1] = { "●", look.state("running") }
    else out[#out + 1] = { cell.agent and "═" or "━", look.gradient(cell.agent and "Cinch" or "You", step) } end
  end
  out[#out + 1] = { ("  %5s"):format(clock.text(minutes)), "StrapsOrgTitle3" }
  return strap.merged(out), minutes
end

local function share_cells(minutes, all, kind)
  local filled = math.max(1, math.floor(minutes / all * SHARE + 0.5))
  local out = strap.band(kind, kind == "Cinch" and "═" or "━", 0, filled, SHARE)
  out[#out + 1] = { ("╌"):rep(SHARE - filled) .. "  ", "StrapsOrgFaint" }
  return out
end

local function spread(first, count, room)
  for _, days in ipairs({ 1, 7, 28, 91, 364 }) do
    local before = days > 1 and (calendar.weekday_number(first) + 6) % 7 or 0
    local parts = math.ceil((before + count) / days)
    if parts <= room and (days > 1 or count <= MOST_SINGLE) then
      return { days = days, count = parts, part_of = function(day) return math.floor((day - first + before) / days) + 1 end,
        first_of = function(part) return math.max(first, first - before + (part - 1) * days) end }
    end
  end
end

local function each_day(pieces, starts, count, visit)
  for _, piece in ipairs(pieces) do
    if piece.from and piece.to > starts[1] then
      local at = math.max(1, math.min(count, math.floor((piece.from - starts[1]) / 86400)))
      while at <= count and starts[at + 1] <= piece.from do at = at + 1 end
      while at <= count and starts[at] < piece.to do
        visit(piece, at, (math.min(piece.to, starts[at + 1]) - math.max(piece.from, starts[at])) / 60)
        at = at + 1
      end
    end
  end
end

local PARTS = { [1] = "a day", [7] = "a week", [28] = "4 weeks", [91] = "13 weeks", [364] = "52 weeks" }

local function month_row(first, count, parts, size)
  local cells, free = {}, 1
  for index = 1, parts.count * size do cells[index] = " " end
  for day = first, first + count - 1 do
    local _, month, number = date.from_day_number(day)
    local name, at = calendar.MONTHS[month]:sub(1, 3), (parts.part_of(day) - 1) * size + 1
    if (number == 1 or day == first) and at >= free and at + #name - 1 <= #cells then
      for index = 1, #name do cells[at + index - 1] = name:sub(index, index) end
      free = at + #name + 1
    end
  end
  return { { (" "):rep(NAME) .. table.concat(cells), "StrapsOrgDim" } }
end

local function long_rows(groups, first, count, starts, width, add)
  local room = width - NAME - TOTAL - 1
  local parts = spread(first, count, room)
  if not parts then return end
  local all, sums, totals = {}, { You = {}, Cinch = {} }, { You = 0, Cinch = 0 }
  for _, group in ipairs(groups) do
    each_day(group.pieces, starts, count, function(piece, at, minutes)
      local record, part = group.records[piece.heading.index], parts.part_of(first + at - 1)
      local kind = clock.was_agents(record.outline, record.heading) and "Cinch" or "You"
      sums[kind][part], totals[kind] = (sums[kind][part] or 0) + minutes, totals[kind] + minutes
      all[part] = (all[part] or 0) + minutes
    end)
  end
  local most, largest = 0, 0
  for _, kind in ipairs({ "You", "Cinch" }) do for _, minutes in pairs(sums[kind]) do largest = math.max(largest, minutes) end end
  local top
  for part = 1, parts.count do if (all[part] or 0) > most then most, top = all[part], part end end
  local size = math.max(1, math.min(3, math.floor(room / parts.count)))
  add({ chunks = month_row(first, count, parts, size) })
  for _, each in ipairs({ { "You", "you" }, { "Cinch", "agents" } }) do
    if totals[each[1]] > 0 then
      local row = { { ("  %-" .. NAME - 2 .. "s"):format(each[2]), "StrapsOrgTitle3" } }
      vim.list_extend(row, strap.bars(sums[each[1]], parts.count, largest, each[1], size))
      row[#row + 1] = { ("  %5s"):format(clock.text(totals[each[1]])), "StrapsOrgTitle3" }
      add({ chunks = row })
    end
  end
  local day = parts.first_of(top)
  local year, month, number = date.from_day_number(day)
  local name, unit = calendar.MONTHS[month], "  each bar is " .. PARTS[parts.days]
  local suffix = date.from_day_number(first) ~= date.from_day_number(first + count - 1) and " " .. year or ""
  local largest_at = ("%s %s %d "):format(clock.text(most), parts.days == 1 and "on" or "from", number)
  local texts = { unit .. ", the most is " .. largest_at .. name .. suffix }
  if #texts[1] > width then texts = { unit, "  most " .. largest_at .. name:sub(1, 3) .. suffix } end
  for _, text in ipairs(texts) do add({ chunks = { { text, "StrapsOrgDim" } }, day = day }) end
  add({ chunks = {} })
end

local function spark_sums(group, first, count, starts, parts)
  local out, headings = { [0] = {} }, group.outline.headings
  each_day(group.pieces, starts, count, function(piece, at, minutes)
    local part = parts.part_of(first + at - 1)
    for _, index in ipairs({ piece.heading.index, 0 }) do
      out[index] = out[index] or {}
      out[index][part] = (out[index][part] or 0) + minutes
    end
  end)
  for position = #headings, 1, -1 do
    local parent = headings[position].parent
    if out[position] and parent then
      local above = out[parent.index] or {}
      out[parent.index] = above
      for part, minutes in pairs(out[position]) do above[part] = (above[part] or 0) + minutes end
    end
  end
  return out
end

local function with_spark(chunks, sums, parts, width, kind)
  local left = width - strap.width_of(chunks) - parts.count - 1
  if left < 2 or not sums then return chunks end
  local most = 0
  for _, minutes in pairs(sums) do most = math.max(most, minutes) end
  chunks[#chunks + 1] = { (" "):rep(left) }
  return vim.list_extend(chunks, strap.bars(sums, parts.count, most, kind))
end

function M.rows(records, first, count, width, add)
  local range = clock.day_range(first, count)
  local groups, all = M.collect(records, range, clock.now())
  if all == 0 then
    add({ chunks = { { "  ∘──∘──∘  nothing clocked", "StrapsOrgDim" } } })
    return 0
  end
  local room = width - NAME - TOTAL - 1
  if count <= MOST_DAYS and room >= 20 then
    local low, high = hours(groups, first, count)
    add({ chunks = scale(low, high, room) })
    for position = 0, count - 1 do
      local chunks, minutes = day_row(groups, first + position, low, high, room)
      if minutes > 0 then add({ chunks = chunks, day = first + position }) end
    end
    add({ chunks = {} })
  end
  local starts, free = {}, math.min(WIDEST_SPARK, math.floor(width * 0.3))
  for position = 1, count + 1 do starts[position] = clock.day_start(first + position - 1) end
  if count > MOST_DAYS and room >= LEAST_SPARK then long_rows(groups, first, count, starts, width, add) end
  local parts = count > 1 and free >= LEAST_SPARK and spread(first, count, free)
  for _, group in ipairs(groups) do
    local sparks = parts and spark_sums(group, first, count, starts, parts)
    local name = vim.fn.fnamemodify(group.path, ":t:r")
    local head = { { ("  %6s  "):format(clock.text(group.sums.all)), "StrapsOrgTitle" } }
    vim.list_extend(head, share_cells(group.sums.all, all, "You"))
    head[#head + 1] = { name, "StrapsOrgTitle" }
    add({ chunks = sparks and with_spark(head, sparks[0], parts, width, "You") or head })
    for _, heading in ipairs(group.outline.headings) do
      local minutes = group.sums.total[heading.index]
      if minutes > 0 then
        local record = group.records[heading.index]
        local kind = record and clock.was_agents(record.outline, record.heading) and "Cinch" or "You"
        local row = { { ("  %6s  "):format(clock.text(minutes)), group.sums.own[heading.index] and "StrapsOrgTitle3" or "StrapsOrgDim" } }
        vim.list_extend(row, share_cells(minutes, all, kind))
        row[#row + 1] = { ("  "):rep(heading.level) }
        vim.list_extend(row, grid.chunks(heading.title, "title", heading.done and "StrapsOrgTitleDone" or "StrapsOrgTitle3"))
        add({ chunks = sparks and with_spark(row, sparks[heading.index], parts, width, kind) or row, record = record })
      end
    end
  end
  return all
end

return M
