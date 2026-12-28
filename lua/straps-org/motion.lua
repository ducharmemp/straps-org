local config = require("straps-org.config")
local look = require("straps-org.look")
local mend = require("straps-org.mend")
local messages = require("straps-org.messages")
local records = require("straps-org.records")

local function later(name)
  return setmetatable({}, { __index = function(_, key) return require("straps-org." .. name)[key] end })
end

local address, agenda, cinch, draw = later("address"), later("agenda"), later("cinch"), later("draw")
local frames, hole, index, parse = later("frames"), later("hole"), later("index"), later("parse")
local screen, view = later("screen"), later("view")

local M = {}
local api, fn = vim.api, vim.fn
local NS, MARKS = api.nvim_create_namespace("straps-org-motion"), api.nvim_create_namespace("straps-org-motion-cells")

M.TICK, M.STEP, M.QUIET, M.LONGEST_WAIT, M.MOST, M.FIGURES, M.AFTER_TEXT = 33, 500, 150, 120, 3, 6, 1000
M.TIMES = { done = 450, again = 450, closed = 400, failed = 500, assigned = 900, sewn = 550, hole = 420 }
local ROPE_TIME, HOLE_ENDS, KEYS = 1500, 460, api.nvim_create_namespace("straps-org-motion-keys")
local PLACES = api.nvim_create_namespace("straps-org-motion-places")
local EFFECT_LAYER, HOLE_LAYER = 5, 6

local effects, figures, started, phases, spare = {}, {}, {}, {}, {}
local drawn, batch, unsewn = {}, {}, {}
local timer, timer_at, quiet_until, is_away, is_checking, is_broken = nil, 0, 0, false, false, false
local step

local function now_ms() return vim.uv.hrtime() / 1e6 end

local function eyecandy()
  local found = package.loaded["straps_eyecandy.config"]
  return type(found) == "table" and type(found.values) == "table" and found.values or nil
end

local function is_on()
  local candy = eyecandy()
  if is_away or is_broken then return false end
  return config.options().motion and vim.o.ambiwidth == "single" and not (candy and candy.animate == false)
end

local function stop_timer()
  if not timer then return end
  timer:stop()
  timer:close()
  timer = nil
end

local guarded

local function arm(wait)
  local at = now_ms() + wait
  if timer and timer_at <= at then return end
  stop_timer()
  local own = vim.uv.new_timer()
  timer, timer_at = own, at
  vim.uv.update_time()
  own:start(math.max(1, math.ceil(wait)), 0, vim.schedule_wrap(function()
    if timer ~= own then return end
    stop_timer()
    guarded(step)
  end))
end

local quiet_call = nil

function M.run_quietly() quiet_call.result = quiet_call.run() end

local function quietly(run)
  local before, own = quiet_call, { run = run }
  quiet_call = own
  local ok, err = pcall(vim.cmd, "noautocmd lua require('straps-org.motion').run_quietly()")
  quiet_call = before
  return ok and own.result or nil, err
end

local function hide(float)
  if float.is_hidden or not api.nvim_win_is_valid(float.win) then return end
  float.is_hidden = pcall(api.nvim_win_set_config, float.win, { hide = true })
end

local function put_away(float)
  if not api.nvim_win_is_valid(float.win) then return end
  hide(float)
  local tab = api.nvim_win_get_tabpage(float.win)
  spare[tab] = spare[tab] or {}
  table.insert(spare[tab], float)
end

local function close_spare()
  local left = spare
  spare = {}
  for _, floats in pairs(left) do
    for _, float in ipairs(floats) do
      if api.nvim_win_is_valid(float.win) then quietly(function() api.nvim_win_close(float.win, true) end) end
    end
  end
end

local function take()
  for tab in pairs(spare) do if not api.nvim_tabpage_is_valid(tab) then spare[tab] = nil end end
  local floats = spare[api.nvim_get_current_tabpage()] or {}
  while #floats > 0 do
    local float = table.remove(floats)
    if api.nvim_win_is_valid(float.win) and api.nvim_win_get_buf(float.win) == float.buf then return float end
  end
end

local function make(place)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden, vim.bo[buf].undolevels = "wipe", -1
  local ok, win = pcall(api.nvim_open_win, buf, false, vim.tbl_extend("error", place, {
    style = "minimal", border = "none", focusable = false, mouse = false, noautocmd = true }))
  if not ok then
    api.nvim_buf_delete(buf, { force = true })
    return nil
  end
  vim.w[win].straps_eyecandy_overlay = true
  vim.wo[win][0].wrap = false
  return { buf = buf, win = win }
end

local function open(area)
  local place = { relative = "editor", row = area.row - 1, col = area.col - 1, width = area.width, height = area.height,
    zindex = area.zindex or EFFECT_LAYER, hide = false }
  return quietly(function()
    local float = take()
    if float and pcall(api.nvim_win_set_config, float.win, place) then float.is_hidden = false else float = make(place) end
    if float then vim.wo[float.win][0].winblend = area.blend or 0 end
    return float
  end)
end

local function base_of(win)
  local groups, out, is_current = {}, {}, win == api.nvim_get_current_win()
  for from, to in vim.wo[win].winhighlight:gmatch("([^:,]+):([^,]+)") do
    groups[from] = to
    out[#out + 1] = from .. ":" .. to
  end
  local normal = groups.Normal or "Normal"
  local other = groups.NormalNC or next(api.nvim_get_hl(0, { name = "NormalNC" })) and "NormalNC" or normal
  vim.list_extend(out, { "NormalFloat:" .. normal, "NormalNC:" .. (is_current and normal or other) })
  local has_line = vim.wo[win].cursorline and vim.wo[win].cursorlineopt ~= "number"
  return { highlight = table.concat(out, ","), line = has_line and fn.screenpos(win, fn.line(".", win), 1).row or 0 }
end

local function dress(each, bases)
  local win = each.target.win
  bases[win] = bases[win] or base_of(win)
  for index, float in ipairs(each.floats) do
    local area = each.areas[index]
    local line = bases[win].line - area.row + 1
    if line < 1 or line > area.height or area.blend then line = 0 end
    local ground = bases[win].highlight .. " " .. line
    if float.ground ~= ground then
      float.ground = ground
      quietly(function()
        vim.wo[float.win][0].winhighlight, vim.wo[float.win][0].cursorline = bases[win].highlight, line > 0
        if line > 0 then api.nvim_win_set_cursor(float.win, { math.min(line, api.nvim_buf_line_count(float.buf)), 0 }) end
      end)
    end
  end
end

local function show(float, rows)
  local lines, spans = {}, {}
  for index, cells in ipairs(rows) do
    local text = {}
    local byte = 0
    for _, cell in ipairs(cells) do
      text[#text + 1] = cell[1]
      if cell[2] then spans[#spans + 1] = { index - 1, byte, byte + #cell[1], cell[2] } end
      byte = byte + #cell[1]
    end
    lines[index] = table.concat(text)
  end
  api.nvim_buf_set_lines(float.buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(float.buf, MARKS, 0, -1)
  for _, span in ipairs(spans) do
    api.nvim_buf_set_extmark(float.buf, MARKS, span[1], span[2], { end_col = span[3], hl_group = span[4] })
  end
end

local function parts_at(target)
  local win = target.win
  if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= target.buf then return nil end
  if draw.width(win) < draw.NARROW then return nil end
  if not target.is_agenda then return view.strap_at(win, target.row) end
  local shown = agenda.is_open(target.buf) and agenda.row(target.row)
  return shown and shown.item and shown.item.key == target.key and agenda.strap_at(win, target.row) or nil
end

local function digest(target)
  if target.digest then return target.digest() end
  local ok, parts = pcall(parts_at, target)
  if not ok or not parts then return nil end
  local out = { draw.width(target.win), target.is_agenda and 0 or api.nvim_buf_get_changedtick(target.buf) }
  for _, name in ipairs({ "sign", "strap" }) do
    local part = parts[name]
    if part then
      vim.list_extend(out, { name, part.row, part.col, part.width })
      for _, cell in ipairs(part.cells) do out[#out + 1] = cell[1] end
    end
  end
  return table.concat(out, " "), parts
end

local function is_same(each)
  if each.ends_at and not api.nvim_win_is_valid(each.ends_at.win) then return false end
  if each.ends_at and not vim.deep_equal(each.ends_at.place, api.nvim_win_get_position(each.ends_at.win)) then return false end
  return digest(each.target) == each.digest
end

local function key_of(target) return target.win .. ":" .. target.row end

local function finish(each)
  if each.has_keys then vim.on_key(nil, KEYS) end
  each.has_keys = nil
  for _, float in ipairs(each.floats or {}) do put_away(float) end
  each.floats, each.is_over = {}, true
  if each.forget then each.forget() end
  each.forget = nil
end

local function drop_ended()
  effects = vim.tbl_filter(function(each) return not each.is_over end, effects)
  for key, each in pairs(figures) do if each.is_over then figures[key] = nil end end
end

local function each_shown(visit)
  for _, each in ipairs(effects) do if each.floats then visit(each) end end
  for _, each in pairs(figures) do visit(each) end
end

function M.stop()
  for _, each in ipairs(effects) do finish(each) end
  for _, each in pairs(figures) do finish(each) end
  effects, figures, started = {}, {}, {}
  stop_timer()
end

local function give_up()
  if is_broken then return end
  is_broken = true
  each_shown(function(each) for _, float in ipairs(each.floats or {}) do pcall(hide, float) end end)
  vim.schedule(function()
    if not is_broken then return end
    for _, list in ipairs({ effects, figures }) do for _, each in pairs(list) do pcall(finish, each) end end
    pcall(close_spare)
    effects, figures, started = {}, {}, {}
    vim.on_key(nil, KEYS)
    stop_timer()
    messages.show("straps-org: the animations stopped after an error")
  end)
end

guarded = function(run, ...)
  if is_broken then return end
  if not pcall(run, ...) then give_up() end
end

local function check_soon()
  if is_checking then return end
  is_checking = true
  vim.schedule(function()
    is_checking = false
    guarded(function()
      each_shown(function(each) if each.is_wrong or not is_same(each) then finish(each) end end)
      drop_ended()
      if next(effects) then arm(M.TICK) elseif M.has_work() then arm(math.max(M.TICK, quiet_until - now_ms())) end
    end)
  end)
end

local function windows()
  local current, out = api.nvim_get_current_win(), {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_config(win).relative == "" then table.insert(out, win == current and 1 or #out + 1, win) end
  end
  return out
end

local function targets(event)
  local out = {}
  for _, win in ipairs(windows()) do
    local buf = api.nvim_win_get_buf(win)
    if agenda.is_open(buf) then
      for line = fn.line("w0", win), fn.line("w$", win) do
        local shown = agenda.row(line - 1)
        if shown and shown.item and event.in_agenda(shown.item) then
          out[#out + 1] = { win = win, buf = buf, row = line - 1, is_agenda = true, key = shown.item.key }
        end
      end
    elseif view.is_attached(buf) then
      local row = event.in_buffer(buf)
      if row then out[#out + 1] = { win = win, buf = buf, row = row } end
    end
  end
  return out
end

local function find(event)
  for _, target in ipairs(targets(event)) do
    local seen, parts = digest(target)
    if seen then return target, seen, parts end
  end
end

local function session_window(session)
  local candy = eyecandy()
  if not session or not candy or candy.rope == false then return nil end
  local ok, rope = pcall(require, "straps_eyecandy.rope")
  if not ok or type(rope.cells) ~= "function" then return nil end
  for _, win in ipairs(fn.win_findbuf(session)) do
    if api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage() then return win, rope.cells end
  end
end

local function lane_group(session)
  local ok, group = pcall(function()
    return require("straps_eyecandy.highlights").lane(require("straps_eyecandy.session").lane(session))
  end)
  return ok and type(group) == "string" and group or look.gradient("Cinch", 1)
end

local function rope_of(each, parts)
  local win, cells = session_window(each.session)
  if not win then return nil end
  local info, from = fn.getwininfo(win)[1], parts.strap or parts.sign
  local start = { row = from.row, col = from.col + (from.figure and from.figure.at or 0) }
  local goal = { row = info.winrow + info.winbar, col = info.wincol + info.textoff }
  local top, left = math.max(1, math.min(start.row, goal.row) - 4), math.min(start.col, goal.col)
  local width, height = math.abs(start.col - goal.col) + 1, math.max(start.row, goal.row) - top + 1
  if screen.has_request(top, top + height - 1) then return nil end
  local group = lane_group(each.session)
  local function inside(place) return { row = place.row - top, col = place.col - left } end
  start, goal = inside(start), inside(goal)
  each.ends_at = { win = win, place = api.nvim_win_get_position(win) }
  return { row = top, col = left, width = width, height = height, blend = 100, cells = function(part)
    local drawn, rows = cells(start, goal, part * ROPE_TIME, group, width, height), {}
    for row = 1, height do
      rows[row] = {}
      for col = 1, width do rows[row][col] = drawn[row] and drawn[row][col] or { " " } end
    end
    return rows
  end }
end

local function areas_of(each, parts)
  local rope = each.name == "assigned" and rope_of(each, parts)
  if rope then return { rope } end
  local out = {}
  for _, name in ipairs({ "sign", "strap" }) do
    local part = parts[name]
    if part then
      out[#out + 1] = { row = part.row, col = part.col, width = part.width, height = 1,
        cells = function(at) return { frames[name](each.name, part, at) } end }
    end
  end
  return out
end

local function crosses(areas)
  return vim.iter(areas):any(function(area) return screen.has_request(area.row, area.row + area.height - 1) end)
end

local function start(each, now)
  local target, seen, parts
  if each.find then target, seen, parts = each.find() else target, seen, parts = find(each) end
  if not target then
    if now - each.at > M.LONGEST_WAIT + (each.delay or 0) then finish(each) end
    return
  end
  local key = key_of(target)
  for _, other in ipairs(effects) do if other ~= each and other.key == key and other.floats then finish(other) end end
  if figures[key] then finish(figures[key]) end
  each.target, each.key, each.digest, each.began = target, key, seen, now
  each.areas, each.floats = each.find and parts or areas_of(each, parts), {}
  for _, area in ipairs(each.areas) do
    local float = open(area)
    if not float then return finish(each) end
    table.insert(each.floats, float)
  end
end

local function play(each, now)
  local time = M.TIMES[each.name]
  if each.name == "hole" then time = math.max(1, math.min(time, HOLE_ENDS - (each.began - each.at))) end
  local part = (now - each.began) / time
  if part >= 1 or crosses(each.areas) then return finish(each) end
  for index, area in ipairs(each.areas) do show(each.floats[index], area.cells(part)) end
  dress(each, {})
end

local function run(each, now)
  if now < each.at + (each.delay or 0) then return end
  if not each.floats then start(each, now) end
  if each.floats and not each.is_over then play(each, now) end
end

local function working()
  local out = {}
  for _, win in ipairs(windows()) do
    local buf = api.nvim_win_get_buf(win)
    if agenda.is_open(buf) then
      for line = fn.line("w0", win), fn.line("w$", win) do
        local shown = agenda.row(line - 1)
        if shown and shown.item and shown.item.places and shown.item.places.is_running then
          out[#out + 1] = { win = win, buf = buf, row = line - 1, is_agenda = true, key = shown.item.key }
        end
      end
    elseif view.is_attached(buf) then
      local rows = view.working_rows(win)
      table.sort(rows)
      for _, row in ipairs(rows) do out[#out + 1] = { win = win, buf = buf, row = row } end
    end
  end
  return out
end

local function move_figures(now)
  if now < quiet_until or not M.has_work() then return end
  local is_second, wanted = math.floor(now / M.STEP) % 2 == 1, {}
  local is_taken, count, bases = {}, 0, {}
  for _, each in ipairs(effects) do if each.floats then is_taken[each.key] = true end end
  for _, target in ipairs(working()) do
    if count >= M.FIGURES then break end
    local key, seen, parts = key_of(target), digest(target)
    local strap = parts and parts.is_running and parts.strap
    if strap and strap.figure and not is_taken[key] then
      local known = figures[key]
      if not known then
        local area = { row = strap.row, col = strap.col + strap.figure.at, width = strap.figure.width, height = 1 }
        local float = open(area)
        known = float and { target = target, digest = seen, floats = { float }, areas = { area } }
        figures[key] = known
      end
      if known then
        wanted[key], count = true, count + 1
        if known.is_second ~= is_second then show(known.floats[1], { frames.figure(strap, is_second) }) end
        known.is_second = is_second
        dress(known, bases)
      end
    end
  end
  for key, each in pairs(figures) do if not wanted[key] then finish(each) end end
end

function M.has_work()
  return vim.iter(records.all()):any(function(record) return record.phase == "running" end)
end

step = function()
  if not is_on() then return M.stop() end
  local now = now_ms()
  for _, each in ipairs(started) do
    if records.of_session(each.session) == each.record and each.record.phase == "running" then M.play(each.effect) end
  end
  started = {}
  table.sort(effects, function(a, b)
    if (a.name == "closed") ~= (b.name == "closed") then return a.name == "closed" end
    return a.number < b.number
  end)
  for index, each in ipairs(effects) do
    if index <= M.MOST then
      local ok = pcall(run, each, now)
      if not ok then finish(each) end
    else
      finish(each)
    end
  end
  drop_ended()
  if not pcall(move_figures, now) then for _, each in pairs(figures) do finish(each) end end
  drop_ended()
  if next(effects) then return arm(M.TICK) end
  if not next(figures) and (now >= quiet_until or not M.has_work()) then return end
  arm(now < quiet_until and quiet_until - now + 1 or M.STEP - now % M.STEP)
end

local number = 0

function M.play(effect)
  if not is_on() then return end
  number = number + 1
  effect.at, effect.number = now_ms(), number
  effects[#effects + 1] = effect
  arm(M.TICK)
end

local function hole_digest(shot)
  if not api.nvim_win_is_valid(shot.win) or api.nvim_win_get_buf(shot.win) ~= shot.buf then return nil end
  local info = fn.getwininfo(shot.win)[1]
  local place = { api.nvim_get_current_win(), info.winrow, info.wincol, info.width, info.height, info.topline, info.leftcol, info.winbar }
  if math.abs(info.topline - shot.topline) > 1 then return nil end
  if not shot.is_agenda then return table.concat(place, " ") .. " " .. api.nvim_buf_get_changedtick(shot.buf) end
  if not agenda.is_open(shot.buf) or agenda.row(shot.row) == shot.shown then return nil end
  local lines = api.nvim_buf_get_lines(shot.buf, shot.row, shot.row + shot.area.height, false)
  return table.concat(place, " ") .. "\n" .. table.concat(lines, "\n")
end

local function is_typing_in(shot)
  if not api.nvim_get_mode().mode:find("^[iRct]") then return false end
  if shot.win ~= api.nvim_get_current_win() then return false end
  local row = fn.screenpos(shot.win, fn.line("."), 1).row
  return row >= shot.area.row and row < shot.area.row + shot.area.height
end

local function hole_effect(shot)
  local bodies
  local area = vim.tbl_extend("force", shot.area, { zindex = HOLE_LAYER, cells = function(part)
    bodies = bodies or hole.bodies(shot.text, shot.area.width)
    return hole.frame(bodies, shot.area.width, shot.area.height, part)
  end })
  local target = { win = shot.win, buf = shot.buf, row = shot.row, digest = function() return hole_digest(shot) end }
  local each = { name = "hole", shot = shot }
  each.find = function()
    local seen = not is_typing_in(shot) and not crosses({ area }) and hole_digest(shot)
    if seen then return target, seen, { area } end
  end
  return each
end

local function watch_keys(each)
  each.has_keys = true
  vim.on_key(function(_, typed)
    if typed == "" then return end
    each.is_wrong = true
    for _, float in ipairs(each.floats or {}) do hide(float) end
    vim.schedule(function()
      guarded(function()
        finish(each)
        drop_ended()
      end)
    end)
  end, KEYS)
end

local function archived_in(win, buf, path, at)
  if not agenda.is_open(buf) then
    local resolved = view.is_attached(buf) and draw.path(draw.parsed(buf))
    if resolved ~= path then return nil end
    local ok, heading = address.find(draw.parsed(buf).outline, at)
    return ok and heading and { row = heading.row, stop = heading.subtree_end } or nil
  end
  local heading
  for line = fn.line("w0", win), fn.line("w$", win) do
    local shown = agenda.row(line - 1)
    local record = shown and shown.item and shown.item.record
    if record and record.path == path then
      if not heading then
        local ok, found = address.find(record.outline, at)
        if not ok or not found then return nil end
        heading = found
      end
      if record.heading.row == heading.row then return { row = line - 1, stop = line, shown = shown, is_agenda = true } end
    end
  end
end

local function is_as_drawn(win, buf, place)
  local last, tick = drawn[win], api.nvim_buf_get_changedtick(buf)
  if not last or last.buf ~= buf or last.topline ~= fn.getwininfo(win)[1].topline then return false end
  return last.tick == tick or batch[buf] ~= nil and batch[buf].tick == tick and place.stop <= batch[buf].above
end

local function shot_of(path, at)
  for order, win in ipairs(windows()) do
    local buf = api.nvim_win_get_buf(win)
    local place = archived_in(win, buf, path, at)
    local area = place and is_as_drawn(win, buf, place) and hole.area(win, place.row, place.stop)
    if area then
      return { win = win, buf = buf, order = order, row = place.row, area = area, text = hole.text(area), shown = place.shown,
        is_agenda = place.is_agenda, topline = drawn[win].topline }
    end
  end
end

local function is_before(one, two) return one.order < two.order or one.order == two.order and one.row < two.row end

function M.before_archive(path, at)
  if not is_on() then return nil end
  local held = vim.iter(effects):find(function(each) return each.name == "hole" and not each.is_over end)
  local shot = not (held and held.floats) and shot_of(path, at) or nil
  local ticks = {}
  for _, win in ipairs(windows()) do
    local buf = api.nvim_win_get_buf(win)
    local place = not ticks[buf] and not agenda.is_open(buf) and archived_in(win, buf, path, at)
    if place and is_as_drawn(win, buf, place) then ticks[buf] = place.row end
  end
  return function()
    for buf, row in pairs(ticks) do batch[buf] = { tick = api.nvim_buf_get_changedtick(buf), above = row } end
    if not shot or held and not is_before(shot, held.shot) then return end
    if held then finish(held) end
    drop_ended()
    local each = hole_effect(shot)
    watch_keys(each)
    M.play(each)
  end
end

local function look_of(state, done) return state and look.of({ state = state, done = done }) end

local function event_at(data, heading, state)
  local path, buf, title = data.path, data.buf, heading.title
  local mark = buf and api.nvim_buf_is_loaded(buf) and api.nvim_buf_set_extmark(buf, PLACES, heading.row, 0, {})
  local function row_now()
    if not mark then return heading.row end
    return api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_extmark_by_id(buf, PLACES, mark, {})[1] or nil
  end
  local function is_it(found, row)
    return found ~= nil and found.row == row and found.title == title and (not state or found.state == state)
  end
  return {
    in_buffer = function(shown)
      local row = shown == buf and row_now()
      return row and is_it(parse.at(draw.parsed(buf).outline, row), row) and row or nil
    end,
    in_agenda = function(item) return item.record.path == path and is_it(item.record.heading, row_now()) end,
    forget = function() if mark and api.nvim_buf_is_loaded(buf) then api.nvim_buf_del_extmark(buf, PLACES, mark) end end,
  }
end

local function closed_parent(heading)
  local parent = heading.parent
  if not parent or not parent.children then return nil end
  local has_done = false
  for _, child in ipairs(parent.children) do
    if child.state and not child.done then return nil end
    has_done = has_done or child.state and look.of(child) == "done"
  end
  return has_done and parent or nil
end

local function outline_of(data)
  if data.buf and view.is_attached(data.buf) then return draw.parsed(data.buf).outline end
  local entry = index.get(data.path)
  return entry and entry.outline
end

local function is_at_work(id)
  local record = id and records.of_id(id)
  return record ~= nil and (record.phase == "running" or record.phase == "waiting")
end

local function on_state(data)
  if not data or not data.line or not is_on() then return end
  local outline = outline_of(data)
  local heading = outline and parse.at(outline, data.line - 1)
  if not heading or heading.row ~= data.line - 1 then return end
  local is_done = look_of(data.to, data.done) == "done" and look_of(data.from, data.was_done) ~= "done"
  local name = data.repeated and "again" or is_done and "done"
  local id = name == "done" and mend.any() and parse.property(parse.properties(outline, heading), "ID")
  if id and mend.is_sewn(outline, heading, id) then
    unsewn[id] = is_at_work(id) or nil
    name = unsewn[id] and "done" or "sewn"
  end
  if name then
    local effect = event_at(data, heading, not data.repeated and data.to or nil)
    effect.name = name
    M.play(effect)
  end
  if data.repeated or not data.done or data.was_done then return end
  local parent = closed_parent(heading)
  if not parent then return end
  local effect = event_at(data, parent, parent.state)
  effect.name, effect.delay = "closed", name and M.TIMES[name] or 0
  for _, each in ipairs(effects) do if each.parent == data.path .. ":" .. parent.row then finish(each) end end
  effect.parent = data.path .. ":" .. parent.row
  M.play(effect)
end

local function effect_of(record, name)
  local id = record.id
  return { name = name, session = record.session,
    in_buffer = function(buf)
      local outline = draw.parsed(buf).outline
      local place = vim.iter(address.holders(outline, id)):find(function(heading)
        return cinch.is_place(record, draw.path(draw.latest(buf)), outline, heading)
      end)
      return place and place.row
    end,
    in_agenda = function(item)
      local facts = rawget(item.record, "facts")
      return facts ~= nil and facts.agent ~= nil and facts.id == id
    end }
end

local function sewn_effect(record)
  local effect, id = effect_of(record, "sewn"), record.id
  local find_row = effect.in_buffer
  effect.in_buffer = function(buf)
    local row, outline = find_row(buf), draw.parsed(buf).outline
    return row and mend.is_sewn(outline, parse.at(outline, row), id) and row or nil
  end
  effect.in_agenda = function(item) return mend.is_sewn(item.record.outline, item.record.heading, id) end
  return effect
end

local function on_agent(session)
  local record = session and records.of_session(session)
  if not record then
    phases[session or false] = nil
    return
  end
  local old = phases[session]
  phases[session] = record.phase
  local is_finished = unsewn[record.id] and not is_at_work(record.id)
  if is_finished then unsewn[record.id] = nil end
  if not is_on() then return end
  if record.phase == "waiting" then
    for _, each in ipairs(effects) do if each.name == "hole" then finish(each) end end
    drop_ended()
  end
  if record.phase == "failed" and old and old ~= "failed" then M.play(effect_of(record, "failed")) end
  if is_finished then M.play(sewn_effect(record)) end
  if not old and record.phase == "running" then
    started[#started + 1] = { session = session, record = record, effect = effect_of(record, "assigned") }
  end
  if record.phase == "running" then arm(M.TICK) end
end

local function has_changed_text()
  for win, last in pairs(drawn) do
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == last.buf and view.is_attached(last.buf)
      and api.nvim_buf_get_changedtick(last.buf) ~= last.tick then return true end
  end
  return false
end

local function on_draw()
  local bases = {}
  if M.has_work() and has_changed_text() then quiet_until = now_ms() + M.AFTER_TEXT end
  each_shown(function(each)
    if is_same(each) then return dress(each, bases) end
    each.is_wrong = true
    for _, float in ipairs(each.floats) do hide(float) end
    check_soon()
  end)
end

local function after_draw()
  drawn, batch = {}, {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    drawn[win] = { buf = buf, tick = api.nvim_buf_get_changedtick(buf), topline = fn.getwininfo(win)[1].topline }
  end
  if not timer and is_on() and M.has_work() and #working() > 0 then arm(M.STEP) end
end

function M.setup()
  M.stop()
  close_spare()
  is_broken = false
  local group = api.nvim_create_augroup("StrapsOrgMotion", { clear = true })
  phases, is_away, drawn, batch, unsewn, quiet_until = {}, false, {}, {}, {}, 0
  if not config.options().motion then return api.nvim_set_decoration_provider(NS, {}) end
  for _, record in ipairs(records.all()) do phases[record.session] = record.phase end
  local function on(events, callback, pattern)
    api.nvim_create_autocmd(events, { group = group, pattern = pattern, callback = function(event) guarded(callback, event) end })
  end
  local function wake() if is_on() and M.has_work() then arm(M.TICK) end end
  on("User", function(event) pcall(on_state, event.data) end, "StrapsOrgState")
  on("User", function(event) pcall(on_agent, event.data and event.data.session) end, "StrapsOrgAgent")
  on({ "FocusLost", "VimSuspend" }, function()
    is_away = true
    M.stop()
  end)
  on({ "FocusGained", "VimResume" }, function()
    is_away = false
    wake()
  end)
  on({ "TabLeave", "VimLeavePre" }, M.stop)
  on({ "WinEnter", "TabEnter", "BufWinEnter" }, wake)
  on("WinScrolled", function()
    if not M.has_work() then return end
    quiet_until = math.max(quiet_until, now_ms() + M.QUIET)
    check_soon()
  end)
  api.nvim_set_decoration_provider(NS, {
    on_start = function()
      guarded(on_draw)
      return false
    end,
    on_end = function() guarded(after_draw) end,
  })
end

function M.is_moving() return timer ~= nil end

return M
