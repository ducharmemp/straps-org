local calendar = require("straps-org.calendar")
local chars = require("straps-org.chars")
local cinch = require("straps-org.cinch")
local clock = require("straps-org.clock")
local days = require("straps-org.days")
local index = require("straps-org.index")
local look = require("straps-org.look")
local parse = require("straps-org.parse")
local query = require("straps-org.query")
local strap = require("straps-org.strap")

local M = {}

local LANES = {
  { name = "waiting", title = "Needs you", look = "waiting" },
  { name = "running", title = "At work", look = "running" },
  { name = "today", title = "Finished today", look = "done" },
  { name = "earlier", title = "Finished before today", look = "done" },
  { name = "away", title = "Not in this Neovim", look = "open" },
}
local MARKS = { waiting = "◆", running = "●", finished = "╪", failed = "╳", stopped = "╪", away = "∘" }
local LOOKS = { waiting = "waiting", running = "running", finished = "done", failed = "failed", stopped = "open", away = "open" }

local LEAST_NAME = 10

local assigned = setmetatable({}, { __mode = "k" })

local function assigned_in(entry)
  local found = assigned[entry.outline]
  if found then return found end
  found = {}
  for position, heading in ipairs(entry.outline.headings) do
    local properties = parse.properties(entry.outline, heading)
    if properties and parse.property(properties, "AGENT") then
      found[#found + 1] = { position = position, id = parse.property(properties, "ID") }
    end
  end
  assigned[entry.outline] = found
  return found
end

local function wanted_by(view, part)
  local tests = {}
  for _, text in ipairs({ part.filter or "", view.filter or "" }) do
    if text ~= "" then tests[#tests + 1] = query.filter(text) end
  end
  return function(record)
    if record.commented or record.archived and not view.archives then return false end
    return vim.iter(tests):all(function(test) return test(record) end)
  end
end

local function place_of(record)
  local places = vim.tbl_filter(function(place) return place.heading and true or false end, index.find_id(record.id))
  return vim.iter(places):find(function(place) return cinch.is_place(record, place.path, place.entry.outline, place.heading) end), #places
end

local function in_files(files, path)
  if not files then return true end
  return vim.iter(query.entries(files)):any(function(entry) return entry.path == path end)
end

local function is_filtered(view, part) return (part.filter or "") .. (view.filter or "") ~= "" end

local function lane_of(record, phase)
  if phase == "waiting" or phase == "running" then return phase end
  local today = clock.day_start(days.number(calendar.today()))
  return record.finished and record.finished < today and "earlier" or "today"
end

local function collect(view, part)
  local lanes, known, wanted = {}, {}, wanted_by(view, part)
  for _, lane in ipairs(LANES) do lanes[lane.name] = {} end
  local agents = require("straps-org.agents")
  for _, record in ipairs(require("straps-org.records").all()) do
    known[record.id] = true
    local ok, now = pcall(agents.of, record.id)
    now = ok and now or nil
    local place, copies = place_of(record)
    local phase = now and now.phase or record.phase or "finished"
    local found = place and query.of_entry(place.entry)[place.heading.index]
    if found and wanted(found) and in_files(part.files, place.path) or not found and not part.files and not is_filtered(view, part) then
      table.insert(lanes[lane_of(record, phase)], { record = found, agent = record, copies = copies, phase = phase,
          request = now and now.request, seconds = now and now.seconds, leaves = now and now.leaves })
    end
  end
  for _, entry in ipairs(part.files and query.entries(part.files) or index.entries()) do
    for _, each in ipairs(assigned_in(entry)) do
      local record = not known[each.id or false] and query.of_entry(entry)[each.position]
      if record and wanted(record) then table.insert(lanes.away, { record = record, phase = "away" }) end
    end
  end
  local function last_first(a, b) return (a.agent.finished or 0) > (b.agent.finished or 0) end
  table.sort(lanes.today, last_first)
  table.sort(lanes.earlier, last_first)
  return lanes
end

local function label_of(each, lane, is_narrow)
  if each.phase == "waiting" then return "needs you", look.state("waiting") end
  if each.phase == "running" then
    return "at work" .. (each.seconds and " " .. cinch.duration(each.seconds) or ""), look.state("running")
  end
  if each.phase == "away" then
    local _, is_open = clock.worked(each.record.outline, each.record.heading)
    return is_open and "clock is open" or "", "StrapsOrgSoon"
  end
  local at = each.agent.finished and os.date(lane == "earlier" and "%d %b" or "%H:%M", each.agent.finished) or ""
  local label = each.phase == "finished" and at or is_narrow and each.phase or each.phase .. " " .. at
  return label, each.phase == "failed" and "StrapsOrgLate" or look.state(LOOKS[each.phase])
end

local function lane_heading(lane, count, width)
  local out = { { " " .. lane.title, look.state(lane.look) }, { "  " .. count .. " ", "StrapsOrgDim" } }
  out[#out + 1] = { ("─"):rep(math.floor(math.max(0, width - strap.width_of(out) - 1) / chars.width("─"))), "StrapsOrgFaint" }
  return out
end

local function request_row(each, width)
  local request, room = each.request, width - 6
  local title = cinch.written(request.title or "")
  local out = { { "    " } }
  if room >= 60 then
    vim.list_extend(out, cinch.tug(cinch.short_name(each.agent.name or "Cinch", each.record and each.record.title), 36))
    out[#out + 1] = { "  " }
  else
    out[#out + 1] = { "◆ ", look.state("waiting") }
  end
  local hint = cinch.view_hint(request)
  if width - strap.width_of(out) - strap.width_of(hint) < 12 then hint = {} end
  out[#out + 1] = { (cinch.clipped(title, math.max(1, width - strap.width_of(out) - strap.width_of(hint) - 1))), "StrapsOrgTitle3" }
  return vim.list_extend(out, hint)
end

local function gone_row(each, label, group, width)
  local out = { { "  " .. label .. (" "):rep(math.max(1, (width < 70 and 13 or 19) - #label)), group } }
  local reasons = { "  its heading is gone", "  no heading" }
  if not index.status().complete then reasons = { "  its file is not read yet", "  not read yet" } end
  if each.copies > 0 then reasons = { "  several headings have its ID", "  ID doubled" } end
  local name, room = cinch.written(each.agent.name or each.agent.id), width - strap.width_of(out) - 1
  local sign = cinch.leaving_sign(each)
  local least = math.min(chars.width(name), LEAST_NAME) + strap.width_of(sign)
  local reason = vim.iter(reasons):find(function(text) return chars.width(text) + least <= room end) or reasons[2]
  local leaving, size = cinch.leaving(each), chars.width(reason)
  if size + math.min(chars.width(name), 2 * LEAST_NAME) + strap.width_of(leaving) > room then leaving = sign end
  out[2] = { (cinch.clipped(name, math.max(4, room - size - strap.width_of(leaving)))), "StrapsOrgTitle" }
  out[3] = { (cinch.clipped(reason, math.max(1, width - strap.width_of(out) - strap.width_of(leaving) - 1))), "StrapsOrgDim" }
  return vim.list_extend(out, leaving)
end

function M.part(view, part, width, add, kit)
  local lanes, options, cells, tail = collect(view, part), kit.options_of(part), {}, {}
  for _, lane in ipairs(LANES) do
    for _, each in ipairs(lanes[lane.name]) do cells[#cells + 1] = { MARKS[each.phase], look.state(LOOKS[each.phase]) } end
  end
  if options.hide_empty and #cells == 0 then return end
  local asking, working = #lanes.waiting, #lanes.running
  local asks, works = asking == 1 and "  1 needs you" or "  %d need you", "  %d at work"
  if width < 45 then asks, works = "  ◆ %d", "  ● %d" end
  if asking > 0 then tail[1] = { asks:format(asking), look.state("waiting") } end
  if working > 0 then tail[#tail + 1] = { works:format(working), look.state("running") } end
  add({ chunks = kit.belt(part.title or "Agents", cells, tail, width), lane = "" })
  for _, lane in ipairs(LANES) do
    local list = lanes[lane.name]
    if #list > 0 then add({ chunks = lane_heading(lane, #list, width), lane = lane.name }) end
    for _, each in ipairs(list) do
      local label, group = label_of(each, lane.name, width < 70)
      if not each.record then
        if each.phase == "running" then kit.note_time(each.seconds) end
        add({ chunks = gone_row(each, label, group, width), agent = each.agent.session, within = lane.name })
      else
        local item = kit.keyed({ record = each.record, kind = "agents", offset = 0 })
        add({ chunks = kit.item_row(view, item, width, options, label, group), item = item, agent = each.agent and each.agent.session,
          within = lane.name })
      end
      if each.request then
        add({ chunks = request_row(each, width),
          item = each.record and kit.keyed({ record = each.record, kind = "agents", offset = 0 }) or nil,
          agent = each.agent.session, asks = true, within = lane.name })
      end
    end
  end
  if #cells == 0 then
    add({ chunks = { { "  " .. cinch.ASLEEP, look.gradient("Cinch", 1) }, { "  no agent is at work", "StrapsOrgDim" } }, lane = "" })
  end
end

return M
