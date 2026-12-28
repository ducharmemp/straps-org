local address = require("straps-org.address")
local config = require("straps-org.config")
local date = require("straps-org.date")
local index = require("straps-org.index")
local jump = require("straps-org.jump")
local look = require("straps-org.look")
local parse = require("straps-org.parse")

local M = {}
local api = vim.api
local BAR = 8

function M.now()
  local now = os.date("*t")
  return { year = now.year, month = now.month, day = now.day, hour = now.hour, minute = now.min }
end

function M.ticks() return vim.uv.hrtime() / 1e9 end

function M.mark() return { now = M.now(), second = tonumber(os.date("%S")), ticks = M.ticks() } end

function M.after(mark)
  local counted, now = date.after(mark.now, math.floor((mark.second + math.max(0, M.ticks() - mark.ticks)) / 60)), M.now()
  return date.epoch(now) > date.epoch(counted) and now or counted
end

function M.text(minutes) return ("%d:%02d"):format(math.floor(minutes / 60), math.floor(minutes % 60)) end

function M.day_start(day)
  local year, month, number = date.from_day_number(day)
  return date.epoch({ year = year, month = month, day = number })
end

function M.day_range(first, count) return { from = M.day_start(first), to = M.day_start(first + count) } end

function M.sums(outline, pieces)
  local own, total, all = {}, {}, 0
  for _, piece in ipairs(pieces) do
    local at = piece.heading and piece.heading.index or 0
    own[at] = (own[at] or 0) + piece.minutes
    all = all + piece.minutes
  end
  for position = #outline.headings, 1, -1 do
    local heading = outline.headings[position]
    total[position] = (total[position] or 0) + (own[position] or 0)
    local parent = heading.parent and heading.parent.index
    if parent then total[parent] = (total[parent] or 0) + total[position] end
  end
  return { own = own, total = total, all = all }
end

local CLOCK_WORD = "^[ \t]*[Cc][Ll][Oo][Cc][Kk]:"
local read_lines, read_count = {}, 0

local function clock_of(line)
  local known = read_lines[line]
  if known == nil then
    if read_count >= 50000 then read_lines, read_count = {}, 0 end
    known = date.clock(line) or false
    if known and not parse.is_clock_line(line)
      and not (known.stop and line:find("^[ \t]*[Cc][Ll][Oo][Cc][Kk]:[ \t]+%[")) then known = false end
    read_lines[line], read_count = known, read_count + 1
  end
  return known or nil
end

local scanned = setmetatable({}, { __mode = "k" })

local function day_key(day) return day.year * 10000 + day.month * 100 + day.day end

local SECTION_BYTES = 8 * 1024 * 1024
local read_sections, section_bytes, read_zone = {}, 0, nil

local function forget_other_zone()
  local zone = (vim.env.TZ or "") .. os.date("%z")
  if zone == read_zone then return end
  scanned, read_zone = setmetatable({}, { __mode = "k" }), zone
  read_lines, read_count, read_sections, section_bytes = {}, 0, {}, 0
end

local function section_clocks(outline, heading)
  local first, stop = heading and heading.row or 0, (heading or outline.preamble).section_end
  local text = table.concat(outline.lines, "\n", first + 1, stop)
  if read_sections[text] then return read_sections[text], first end
  if section_bytes + #text > SECTION_BYTES then read_sections, section_bytes = {}, 0 end
  local section, out, open = parse.section(outline, heading), {}, {}
  local raw = parse.raw_rows(section)
  for _, each in ipairs(require("straps-org.logbook").open_clocks(outline, section)) do open[each.row] = each.start.valid end
  for row = first, stop - 1 do
    local found = outline.lines[row + 1]:find(CLOCK_WORD) and not raw[row] and clock_of(outline.lines[row + 1])
    if found and (open[row] or found.minutes) then
      out[#out + 1] = { offset = row - first, start = found.start, stop = found.stop, minutes = found.minutes, running = open[row] == true }
    end
  end
  read_sections[text], section_bytes = out, section_bytes + #text
  return out, first
end

local function counts(outline, heading)
  while heading do
    if outline.lines[heading.row + 1]:find("COMMENT", 1, true) and heading.commented then return false end
    heading = heading.parent
  end
  return true
end

function M.scan(outline)
  forget_other_zone()
  if scanned[outline] then return scanned[outline] end
  local clocks, counted, running, open, sums, read_to = {}, {}, {}, {}, {}, 0
  for position, line in ipairs(outline.lines) do
    if position > read_to and line:find(CLOCK_WORD) then
      local heading = parse.at(outline, position - 1)
      read_to = (heading or outline.preamble).section_end
      local found, first = section_clocks(outline, heading)
      local is_counted = found[1] ~= nil and counts(outline, heading)
      for _, each in ipairs(found) do
        local at = heading and heading.index
        clocks[#clocks + 1] = { at = at, row = first + each.offset, start = each.start, stop = each.stop, minutes = each.minutes,
          running = each.running }
        if is_counted then counted[#counted + 1] = clocks[#clocks] end
        if each.running and is_counted then open[#open + 1] = clocks[#clocks] end
        if each.running and at then
          running[at] = running[at] or {}
          table.insert(running[at], each.start)
        end
        if each.minutes and is_counted then sums[#sums + 1] = { heading = heading, minutes = each.minutes } end
      end
    end
  end
  scanned[outline] = { clocks = clocks, counted = counted, running = running, open = open,
    total = #sums > 0 and M.sums(outline, sums).total or {} }
  return scanned[outline]
end

local function is_later(start) return date.epoch(start) > date.epoch(M.now()) end

function M.start_of(outline, heading)
  local best
  for _, start in ipairs(M.scan(outline).running[heading.index] or {}) do
    local better = not best or is_later(best) and not is_later(start) or is_later(best) == is_later(start)
      and date.epoch(start) > date.epoch(best)
    if better then best = start end
  end
  return best
end

function M.is_clock(outline, row)
  for _, each in ipairs(M.scan(outline).clocks) do if each.row == row then return true end end
  return false
end

local function limits_of(range)
  local function key(time) return tonumber(os.date("%Y%m%d", time)) end
  return range and range.from > -math.huge and key(range.from) or 0, range and range.to < math.huge and key(range.to) or math.huge
end

function M.pieces(outline, range, now)
  local out, open_end, first, last = {}, date.epoch(now or M.now()), limits_of(range)
  for _, each in ipairs(M.scan(outline).counted) do
    local heading = each.at and outline.headings[each.at]
    if not each.start then
      if not range then out[#out + 1] = { heading = heading, minutes = each.minutes, row = each.row } end
    elseif day_key(each.start) <= last and (each.running or day_key(each.stop) >= first) then
      local from = date.epoch(each.start)
      local to = each.stop and date.epoch(each.stop) or each.running and open_end or nil
      if range and to then from, to = math.max(from, range.from), math.min(to, range.to) end
      if to and to > from then
        out[#out + 1] = { heading = heading, from = from, to = to, minutes = math.floor((to - from) / 60), row = each.row,
          running = each.running }
      end
    end
  end
  return out
end

function M.worked(outline, heading)
  local found = M.scan(outline)
  local total = found.total[heading.index] or 0
  for _, each in ipairs(found.open) do
    if each.row >= heading.row and each.row < heading.subtree_end then total = total + (date.span(each.start, M.now()) or 0) end
  end
  return total, found.running[heading.index] ~= nil
end

local function is_agents(outline, heading) return parse.property(parse.properties(outline, heading), "AGENT") ~= nil end

function M.was_agents(outline, heading)
  return is_agents(outline, heading) or parse.property(parse.properties(outline, heading), "AGENT_LAST") ~= nil
end

function M.running()
  local out = {}
  for _, entry in ipairs(index.entries()) do
    for _, each in ipairs(M.scan(entry.outline).clocks) do
      local heading = each.running and each.at and entry.outline.headings[each.at]
      if heading and not is_agents(entry.outline, heading) then
        out[#out + 1] = { path = entry.path, address = address.of(entry.outline, heading), outline = entry.outline, heading = heading,
          start = each.start, row = each.row }
      end
    end
  end
  table.sort(out, function(a, b)
    if is_later(a.start) ~= is_later(b.start) then return is_later(b.start) end
    return date.epoch(a.start) > date.epoch(b.start)
  end)
  return out
end

local touched

local function is_touched(entry, heading)
  return touched ~= nil and touched.path == entry.path and touched.title == address.title(heading)
end

function M.last()
  local best, best_time, best_start = nil, 0, 0
  for _, entry in ipairs(index.entries()) do
    for _, each in ipairs(M.scan(entry.outline).clocks) do
      local last, heading = each.stop or each.start, each.at and entry.outline.headings[each.at]
      local time, start = last and heading and date.minutes(last) or 0, each.start and date.minutes(each.start) or 0
      local newer = time > best_time or time > 0 and time == best_time
        and (start > best_start or start == best_start and is_touched(entry, heading))
      if newer and not M.was_agents(entry.outline, heading) then
        best, best_time, best_start = { entry = entry, heading = heading }, time, start
      end
    end
  end
  if not best then return nil end
  local outline = best.entry.outline
  return { path = best.entry.path, address = address.of(outline, best.heading), outline = outline, heading = best.heading }
end

function M.total_line(line)
  local found = date.clock(line)
  if not found or not found.stop or not found.minutes then return nil end
  local rest = line:sub(found.last + 1)
  if rest:find("%S") and not rest:find("^[ \t]*=>[ \t]*%-?%d+:%d%d[ \t]*$") then return nil, "other text follows the clock on this line" end
  return ("%s => %5s"):format(line:sub(1, found.last), M.text(found.minutes))
end

function M.retotal(buf, row)
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  if not line or not line:find("^[ \t]*[Cc][Ll][Oo][Cc][Kk]:") then return false end
  if not M.is_clock(require("straps-org.draw").parsed(buf).outline, row) then return false end
  local new, problem = M.total_line(line)
  if not new then return false, problem end
  if new == line then return true end
  local found = date.clock(line)
  api.nvim_buf_set_text(buf, row, found.last, row, #line, { new:sub(found.last + 1) })
  return true
end

local held

local function current()
  local now = vim.uv.now()
  if not held or now - held.time > 1000 or held.generation ~= config.generation() then
    held = { time = now, generation = config.generation(), clock = M.running()[1] }
  end
  return held.clock
end

local function effort_of(outline, heading)
  local text = parse.property(parse.properties(outline, heading), "EFFORT")
  local minutes = text and date.duration(text)
  return minutes and minutes > 0 and minutes or nil
end

function M.bar(minutes, effort, width)
  width = width or BAR
  local done = math.max(0, math.min(width - 1, math.floor(minutes / effort * width)))
  return ("━"):rep(done) .. (minutes > effort and "╳" or "●") .. ("╌"):rep(width - done - 1)
end

function M.status()
  local one = current()
  if not one then return "" end
  local minutes, effort = M.worked(one.outline, one.heading), effort_of(one.outline, one.heading)
  local title = vim.fn.strcharpart(require("straps-org.links").plain(address.title(one.heading)), 0, 40)
  if not effort then return ("● %s %s"):format(M.text(minutes), title) end
  return ("%s %s/%s %s"):format(M.bar(minutes, effort), M.text(minutes), M.text(effort), title)
end

local timer

local function redraw()
  held = nil
  local draw = require("straps-org.draw")
  local seen = false
  for _, win in ipairs(api.nvim_list_wins()) do
    local state = draw.latest(api.nvim_win_get_buf(win))
    if state and next(M.scan(state.outline).running) then
      seen = true
      draw.reset(win)
      draw.refresh(win)
    end
  end
  if not seen and not current() then
    timer:stop()
    timer:close()
    timer = nil
  end
  vim.cmd("redrawstatus!")
end

function M.watch()
  if timer then return end
  timer = vim.uv.new_timer()
  local wait = 60000 - math.floor(vim.uv.clock_gettime("realtime").sec % 60) * 1000
  timer:start(wait, 60000, vim.schedule_wrap(redraw))
end

function M.announce(one)
  held, touched = nil, { path = one.path, title = address.title(one.heading) }
  vim.cmd("redrawstatus!")
end

local announce = M.announce

local function today_total()
  local now = M.now()
  local range, sum = M.day_range(date.day_number(now.year, now.month, now.day), 1), 0
  for _, entry in ipairs(index.entries()) do
    for _, piece in ipairs(M.pieces(entry.outline, range, now)) do
      if piece.heading and not M.was_agents(entry.outline, piece.heading) then sum = sum + piece.minutes end
    end
  end
  return sum
end

function M.define(kit)
  local function say_unknown(missing)
    if missing then kit.say("a clock that runs in another file is not known: " .. missing) end
  end

  local function all_read()
    local unread = index.unread()
    say_unknown(unread)
    local seen, last = {}, M.last()
    for _, one in ipairs(vim.list_extend(M.running(), { last })) do
      if not seen[one.path] then
        seen[one.path] = true
        index.fresh(one.path)
      end
    end
    return unread
  end

  local function still_running(others, begun)
    return vim.tbl_filter(function(one)
      if one.path == begun.path and one.heading.index == begun.index then return false end
      return vim.iter(others):any(function(each)
        return each.path == one.path and date.epoch(each.start) == date.epoch(one.start)
          and vim.deep_equal(address.path(each.heading), address.path(one.heading))
      end)
    end, M.running())
  end

  local function stop_in_file(path, list)
    local operations, seen = {}, {}
    for _, one in ipairs(list) do
      if one.path == path and not seen[one.heading] and not is_later(one.start) then
        seen[one.heading] = true
        operations[#operations + 1] = { op = "clock_out", at = one.address }
      end
    end
    if #operations == 0 then return false end
    local done = false
    kit.guard(function() done = kit.apply(kit.elsewhere({ path = path, address = operations[1].at }), operations) end)
    return done
  end

  local function stop_others(others, begun)
    local files = {}
    for _, one in ipairs(others) do files[one.path] = true end
    for path in vim.spairs(files) do while stop_in_file(path, still_running(others, begun)) do end end
    for _, one in ipairs(still_running(others, begun)) do
      local name = ('the clock of "%s" in %s'):format(address.title(one.heading), vim.fs.basename(one.path))
      kit.say(name .. (is_later(one.start) and " starts later than now, so it still runs. Go there and drop it, or correct its start"
        or " still runs"))
    end
  end

  local function mine(ctx)
    if not ctx.outside and ctx.heading and M.start_of(ctx.state.outline, ctx.heading) then return ctx end
    local unread
    ctx, unread = kit.after(ctx, all_read)
    local one = M.running()[1]
    if not one then kit.stop(unread or index.nothing("no clock is running")) end
    say_unknown(index.unreadable())
    if ctx.outside or ctx.file or kit.path(ctx) ~= one.path then return kit.elsewhere(one) end
    local found, heading = address.find(ctx.state.outline, one.address)
    if not found then kit.stop(heading.message) end
    return { buf = ctx.buf, win = ctx.win, state = ctx.state, row = heading.row, col = 0, count = 1, heading = heading, on_heading = true }
  end

  local function stopped(ctx)
    return function(result)
      local minutes = (result.results[1].minutes or {})[1] or 0
      local title = address.title(ctx.heading)
      announce({ path = kit.path(ctx), heading = ctx.heading })
      local today = index.status().complete and (", %s today"):format(M.text(today_total())) or ""
      kit.say(("worked %s on %s%s"):format(M.text(minutes), title, today), vim.log.levels.INFO)
    end
  end

  local function begin(ctx)
    if ctx.buf and require("straps-org.capture").is_open(ctx.buf) then kit.stop("keep the note first, then start its clock") end
    ctx = kit.after(ctx, all_read)
    say_unknown(index.unreadable())
    local heading, state = kit.need_heading(ctx), config.options().clock.state
    if M.start_of(ctx.state.outline, heading) then kit.stop("the clock is already running here") end
    local operations = { { op = "clock_in", at = kit.at(ctx, heading) } }
    local others, stopping = {}, {}
    for _, one in ipairs(M.running()) do
      if kit.path(ctx) == one.path and not stopping[one.heading.index] and not is_later(one.start) then
        stopping[one.heading.index] = true
        operations[#operations + 1] = { op = "clock_out", at = one.address }
      else
        others[#others + 1] = one
      end
    end
    local known = state and ctx.state.settings.states[state]
    if known and heading.state and not heading.done and heading.state ~= state then
      operations[#operations + 1] = { op = "set", at = kit.at(ctx, heading), state = state }
    end
    kit.apply(ctx, operations, function()
      M.watch()
      announce({ path = kit.path(ctx), heading = heading })
      stop_others(others, { path = kit.path(ctx), index = heading.index })
    end)
  end

  kit.define("clock_in", { "wi" }, "start the clock", begin)

  kit.define("clock_out", { "wo" }, "stop the clock", function(ctx, text)
    local where = mine(ctx)
    local start = M.start_of(where.state.outline, where.heading)
    if start and is_later(start) then
      kit.stop(('the clock of "%s" starts later than now. Drop it, or correct its start'):format(address.title(where.heading)))
    end
    local function use(note, now)
      kit.apply(now, { { op = "clock_out", at = kit.at(now, now.heading), text = note and note:find("%S") and note or nil } }, stopped(now))
    end
    if text or not config.options().clock.note then return use(text, where) end
    kit.ask(where, "clock_out", { prompt = "What was done (empty for none): " }, use)
  end)

  kit.define("clock_cancel", { "wq" }, "drop the running clock", function(ctx)
    local where = mine(ctx)
    local start
    for _, each in ipairs(M.scan(where.state.outline).running[where.heading.index] or {}) do
      if not start or date.epoch(each) > date.epoch(start) then start = each end
    end
    local minutes, title = start and date.span(start, M.now()) or 0, address.title(where.heading)
    kit.apply(where, { { op = "clock_cancel", at = kit.at(where, where.heading) } }, function()
      announce({ path = kit.path(where), heading = where.heading })
      kit.say(('dropped the clock of "%s" (%s)'):format(title, M.text(minutes)), vim.log.levels.INFO)
    end)
  end)

  kit.define("go_reminded", { "wr" }, "go to the heading of the last reminder", function() require("straps-org.remind").go() end)

  kit.define("clock_go", { "wj" }, "go to the running clock, or the last one", function()
    local unread = all_read()
    local one = M.running()[1] or M.last()
    if not one then kit.stop(unread or index.nothing("nothing was clocked yet")) end
    say_unknown(index.unreadable())
    jump.to(one.path, one.address)
  end)

  kit.define("clock_again", { "wl" }, "start the clock on the last heading again", function()
    local unread = all_read()
    if unread then kit.stop(unread) end
    local one = M.running()[1]
    if one then kit.stop(('the clock is running on "%s"'):format(address.title(one.heading))) end
    one = M.last()
    if not one then kit.stop(index.nothing("nothing was clocked yet")) end
    begin(kit.elsewhere(one))
  end)

  kit.define("effort", { "we" }, "set the planned time", function(ctx, value)
    local heading = kit.need_heading(ctx)
    local function use(text, now)
      text = vim.trim(text)
      if text ~= "" and text ~= "none" and not date.duration(text) then return kit.say("write the time as 1:30, 90min or 2h") end
      kit.set(now, { properties = { { name = "EFFORT", value = text ~= "" and text ~= "none" and text or false } } })
    end
    if value then return use(value, ctx) end
    local old = parse.property(parse.properties(ctx.state.outline, heading), "EFFORT")
    kit.ask(ctx, "effort", { prompt = "Planned time (1:30, 90min, 2h, empty for none): ", default = old }, use)
  end)
end

return M
