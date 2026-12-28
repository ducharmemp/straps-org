local address = require("straps-org.address")
local calendar = require("straps-org.calendar")
local chars = require("straps-org.chars")
local columns = require("straps-org.columns")
local config = require("straps-org.config")
local date = require("straps-org.date")
local facts = require("straps-org.facts")
local grid = require("straps-org.grid")
local index = require("straps-org.index")
local look = require("straps-org.look")
local parse = require("straps-org.parse")
local query = require("straps-org.query")
local save = require("straps-org.save")
local strap = require("straps-org.strap")
local undo = require("straps-org.undo")

local M = {}
local api, fn = vim.api, vim.fn
local NS = api.nvim_create_namespace("straps-org-columns")
local GAP, WIDEST, LEAST_TITLE, FINISHED_DAYS = 2, 40, 25, 14
local FINISHED_WIDTH = FINISHED_DAYS + 8
local kit
local views, numbered = {}, 0

local function item_of(list)
  for number, column in ipairs(list) do if column.name == "ITEM" then return number end end
end

local function read_definition(view, heading)
  local found = columns.definition(view.entry.outline, heading)
  local list = columns.read(found.text)
  if #list == 0 then return nil, ("%s has no column such as %%ITEM"):format(found.text) end
  if not item_of(list) then table.insert(list, 1, { name = "ITEM", written = "ITEM", title = "ITEM", added = true }) end
  view.definition, view.list, view.has_changed = found, list, false
  return found
end

local function is_number(text)
  return text:find("^[-+]?[%d.,]+%%?$") ~= nil or text:find("^%d+:%d%d:?%d*$") ~= nil or date.duration((text:gsub("^%-", ""))) ~= nil
    or text:find("^%[%d+[/%%]%d*%]$") ~= nil
end

local BOXES = { ["[X]"] = { "╪", "done" }, ["[ ]"] = { "∘", "open" }, ["[-]"] = { "◐", "running" } }

local DAY = "^%[%d%d%d%d%-%d%d%-%d%d.*%]$"

local function drawn_text(column, text)
  if BOXES[text] then return BOXES[text][1] end
  if column.name == "TAGS" or column.name == "ALLTAGS" then return vim.trim((text:gsub(":", " "))) end
  return text:find(DAY) and text:sub(2, -2) or text
end

local function measure(view)
  view.natural, view.is_right = {}, {}
  for number, column in ipairs(view.list) do
    local widest, all_numbers, any = chars.width(column.title), true, false
    if column.name ~= "ITEM" then
      local values, seen = view.columns[number], {}
      for _, position in ipairs(view.all) do
        local text = drawn_text(column, values.shown[position])
        local key = values.summed[position] and "\0" .. text or text
        if text ~= "" and not seen[key] then
          seen[key], any = true, true
          widest = math.max(widest, chars.width(text) + (values.summed[position] and 2 or 0))
          all_numbers = all_numbers and is_number(text)
        end
      end
    end
    view.natural[number], view.is_right[number] = widest, any and all_numbers
  end
end

local function visible_rows(view)
  local out, stop = {}, 0
  for _, position in ipairs(view.all) do
    local heading = view.entry.outline.headings[position]
    if heading.row >= stop then
      out[#out + 1] = position
      if view.closed[position] then stop = heading.subtree_end end
    end
  end
  view.rows, view.line_of = out, {}
  for line, position in ipairs(out) do view.line_of[position] = line end
end

local function finished(view)
  local today = calendar.today()
  local last = date.day_number(today.year, today.month, today.day)
  local out, headings = {}, view.entry.outline.headings
  for position, record in ipairs(query.of_entry(view.entry)) do
    local day = record.done and record.planning.closed
    local at = day and FINISHED_DAYS - (last - date.day_number(day.year, day.month, day.day))
    out[position] = { days = {}, done = 0, total = 0, own_day = at and at >= 1 and at <= FINISHED_DAYS and at or nil,
      own = record.state and 1 or 0, own_done = record.done and 1 or 0 }
  end
  for position = #headings, 1, -1 do
    local each, parent = out[position], headings[position].parent
    local above = parent and out[parent.index]
    if above then
      above.done, above.total = above.done + each.done + each.own_done, above.total + each.total + each.own
      if each.own_day then above.days[each.own_day] = (above.days[each.own_day] or 0) + 1 end
      for day, count in pairs(each.days) do above.days[day] = (above.days[day] or 0) + count end
    end
  end
  return out
end

local function lay_out(view, win)
  local list, item = view.list, item_of(view.list)
  local width = math.max(20, api.nvim_win_get_width(win) - fn.getwininfo(win)[1].textoff)
  local layout = { width = width, drawn = {}, shows_finished = view.finished ~= nil and width >= 60,
    first = view.layouts[win] and view.layouts[win].first or 1, places = {} }
  view.layouts[win] = layout
  local extra = layout.shows_finished and FINISHED_WIDTH + GAP or 0
  local least = math.min(math.max(list[item].width or LEAST_TITLE, 12), math.floor(width * 0.55))
  local room = width - least - extra
  local others, widths, field = {}, {}, nil
  for number in ipairs(list) do if number ~= item then others[#others + 1] = number end end
  for at, number in ipairs(others) do
    widths[number] = math.max(1, math.min(list[number].width or math.min(view.natural[number], WIDEST), math.max(4, room - GAP)))
    if number == view.field then field = at end
  end
  local function fitting(first)
    local used, last = 0, first - 1
    for at = first, #others do
      used = used + widths[others[at]] + GAP
      if used > room or width < 40 and at > first then break end
      last = at
    end
    return last
  end
  layout.first = math.max(1, math.min(layout.first, #others, field or math.huge))
  while field and field > fitting(layout.first) do layout.first = layout.first + 1 end
  while layout.first > 1 and fitting(layout.first - 1) >= #others do layout.first = layout.first - 1 end
  local last = fitting(layout.first)
  layout.before, layout.after = layout.first - 1, #others - last
  local used, shown = 0, {}
  for at = layout.first, last do
    shown[others[at]] = true
    used = used + widths[others[at]] + GAP
  end
  widths[item] = width - extra - used
  local at = 0
  for number in ipairs(list) do
    if number == item or shown[number] then
      if at > 0 then at = at + GAP end
      layout.places[#layout.places + 1] = { number = number, at = at, width = widths[number] }
      at = at + widths[number]
    end
  end
  return layout
end

local function facts_at(view, position)
  local record = query.of_entry(view.entry)[position]
  if not rawget(record, "facts") then rawset(record, "facts", facts.of(record.outline, record.heading)) end
  return record.heading, record.facts.look_again(record.path)
end

local function title_cell(view, position, width)
  local heading, info = facts_at(view, position)
  local level = math.max(1, heading.level - view.base + 1)
  local kind, char = strap.kind_of(info)
  local state_look = strap.look(info)
  local open, close = strap.buckle(level, state_look)
  local out = { { ("│ "):rep(math.min(level - 1, math.floor(width / 6))), "StrapsOrgFaint" } }
  out[2] = { open, state_look and look.state(state_look) or look.gradient(kind, 1) }
  local title = grid.chunks(columns.without_marks(heading.title), "title", heading.done and "StrapsOrgTitleDone"
    or level == 1 and "StrapsOrgTitle" or "StrapsOrgTitle3")
  if #title == 0 then title = { { "(no title)", "StrapsOrgDim" } } end
  local tail = view.closed[position] and { { (" +%d"):format(columns.count_below(view.entry.outline, heading)), "StrapsOrgDim" } } or {}
  local room = width - strap.width_of(out) - chars.width(close) - strap.width_of(tail)
  vim.list_extend(out, strap.clipped(title, math.max(1, room)))
  if close ~= "" then out[#out + 1] = { close, look.gradient(kind, 1) } end
  local left = width - strap.width_of(out) - strap.width_of(tail)
  if level == 1 and left > 1 then vim.list_extend(out, strap.band(kind, char, width - left, left, width)) end
  return vim.list_extend(out, tail)
end

local function value_cell(view, number, position)
  local column, values = view.list[number], view.columns[number]
  local text, is_sum = values.shown[position], values.summed[position]
  if text == "" then return {} end
  local record = query.of_entry(view.entry)[position]
  local out = is_sum and { { "Σ ", "StrapsOrgDim" } } or {}
  if BOXES[text] then
    out[#out + 1] = { drawn_text(column, text), look.state(BOXES[text][2]) }
    return out
  end
  local group = is_sum and "StrapsOrgTitle" or nil
  if column.name == "TODO" then
    group = look.state(look.of(record.heading))
  elseif column.name == "PRIORITY" then
    local is_highest = text:upper() == record.settings.priorities.highest:upper()
    group = not record.heading.priority and "StrapsOrgFaint" or is_highest and "StrapsOrgHigh" or "StrapsOrgDim"
  elseif column.name == "TAGS" or column.name == "ALLTAGS" then
    group = "StrapsOrgTag"
  elseif text:find(DAY) then
    group = "StrapsOrgDate"
  elseif is_sum and text:match("^%[(%d+)/%1%]$") then
    group = look.state("done")
  end
  out[#out + 1] = { drawn_text(column, text), group }
  return out
end

local function finished_cell(view, position)
  local each, most = view.finished[position], 0
  if each.total == 0 then return {} end
  for _, count in pairs(each.days) do most = math.max(most, count) end
  local out = strap.bars(each.days, FINISHED_DAYS, most, "You")
  out[#out + 1] = { (" %d/%d"):format(each.done, each.total), each.done == each.total and look.state("done") or "StrapsOrgDim" }
  return out
end

local function padded(chunks, width, right, selected)
  local out = strap.clipped(chunks, width)
  local left = width - strap.width_of(out)
  local space = left > 0 and { { (" "):rep(left) } } or {}
  out = right and vim.list_extend(space, out) or vim.list_extend(vim.list_slice(out), space)
  if not selected then return out end
  return vim.tbl_map(function(chunk)
    local groups = type(chunk[2]) == "table" and vim.list_slice(chunk[2]) or { chunk[2] }
    groups[#groups + 1] = "Visual"
    return { chunk[1], groups }
  end, out)
end

local function row_chunks(view, layout, line, field)
  local out, position = {}, view.rows[line]
  layout.drawn[line] = layout.drawn[line] or {}
  for at, place in ipairs(layout.places) do
    if at > 1 then out[#out + 1] = { (" "):rep(GAP) } end
    local drawn, number = layout.drawn[line], place.number
    drawn[number] = drawn[number] or view.list[number].name == "ITEM" and title_cell(view, position, place.width)
      or value_cell(view, number, position)
    vim.list_extend(out, padded(drawn[number], place.width, view.is_right[number], field == number))
  end
  if layout.shows_finished then
    out[#out + 1] = { (" "):rep(GAP) }
    vim.list_extend(out, padded(finished_cell(view, position), FINISHED_WIDTH))
  end
  return out
end

local function header_item(view, layout, column, width, group)
  local edge, tail = look.gradient("You", 1), {}
  local before, after = layout.before > 0 and " ‹" .. layout.before or "", layout.after > 0 and (" %d›"):format(layout.after) or ""
  local hidden = { before .. after, "StrapsOrgDim" }
  if api.nvim_buf_is_valid(view.file) and vim.bo[view.file].modified then tail[1] = { " unsaved", "StrapsOrgSoon" } end
  if view.has_changed then tail[#tail + 1] = { " columns changed", "StrapsOrgSoon" } end
  tail[#tail + 1] = hidden
  if width - strap.width_of(tail) < 10 then tail = { hidden } end
  local out = { { "⟦ ", edge } }
  vim.list_extend(out, strap.clipped({ { column.title, group } }, math.max(1, width - strap.width_of(tail) - 4)))
  out[#out + 1] = { " ⟧", edge }
  local left = width - strap.width_of(out) - strap.width_of(tail)
  if left > 0 then vim.list_extend(out, strap.band("You", "━", width - left, left, layout.width)) end
  return vim.list_extend(out, tail)
end

local function header_chunks(view, layout)
  local out = {}
  for at, place in ipairs(layout.places) do
    if at > 1 then out[#out + 1] = { (" "):rep(GAP) } end
    local column = view.list[place.number]
    local group = place.number == view.field and "StrapsOrgChosen" or "StrapsOrgTitle"
    local chunks = column.name == "ITEM" and header_item(view, layout, column, place.width, group) or { { column.title, group } }
    vim.list_extend(out, padded(chunks, place.width, view.is_right[place.number]))
  end
  if layout.shows_finished then
    out[#out + 1] = { (" "):rep(GAP) }
    vim.list_extend(out, padded({ { ("finished in %d days"):format(FINISHED_DAYS), "StrapsOrgTitle" } }, FINISHED_WIDTH))
  end
  return out
end

local function bar_text(chunks)
  return table.concat(vim.tbl_map(function(chunk)
    return ("%%#%s#%s"):format(chunk[2] or "Normal", (chunk[1]:gsub("%%", "%%%%")))
  end, chunks))
end

local function window_of(view)
  local win = api.nvim_get_current_win()
  if api.nvim_win_get_buf(win) == view.buf then return win end
  return fn.win_findbuf(view.buf)[1]
end

local function position_in(view, win)
  local line = win and api.nvim_win_get_cursor(win)[1] or 1
  return view.rows[math.min(line, #view.rows)]
end

local function position_here(view) return position_in(view, window_of(view)) end

local function inherited(view, heading, name)
  local at = heading
  while at do
    local value = parse.property(parse.properties(view.entry.outline, at), name)
    if value then return value, at end
    at = at.parent
  end
  return parse.property(parse.properties(view.entry.outline), name) or (view.entry.settings.properties or {})[name]
end

local function allowed_values(view, heading, column)
  local text = inherited(view, heading, column.name .. "_ALL")
  if not text then return column.operator and column.operator:find("^X") and { "[ ]", "[X]" } or {}, false end
  local out, open, at = {}, false, 1
  while true do
    local word, after = text:match('^%s*"([^"]*)"()', at)
    if not word then word, after = text:match("^%s*(%[.%])()", at) end
    if not word then word, after = text:match("^%s*(%S+)()", at) end
    if not word then return out, open end
    if word == ":ETC" then open = true else out[#out + 1] = word end
    at = after
  end
end

local function details(view)
  local position = position_here(view)
  local column, values = view.list[view.field], view.columns[view.field]
  local shown = values.shown[position]
  local out = { { " " .. column.title, "StrapsOrgSoon" }, { "  " .. (shown ~= "" and shown or "empty") } }
  if values.summed[position] then
    local own = values.own[position]
    out[#out + 1] = { ("  {%s} of the headings below"):format(column.operator), "StrapsOrgDim" }
    if own ~= "" and own ~= values.value[position] then out[#out + 1] = { "  the file has " .. own, "StrapsOrgLate" } end
  end
  local list, open = {}, false
  if not columns.SPECIAL[column.name] then list, open = allowed_values(view, view.entry.outline.headings[position], column) end
  if #list > 0 then
    out[#out + 1] = { "  one of " .. table.concat(list, ", ") .. (open and " or another" or ""), "StrapsOrgDim" }
  end
  return out
end

local function close_note(view)
  if view.note and api.nvim_win_is_valid(view.note) then api.nvim_win_close(view.note, true) end
  view.note = nil
end

local function show_note(view, win)
  local height, width = api.nvim_win_get_height(win), api.nvim_win_get_width(win)
  if height < 5 then return close_note(view) end
  if not view.note_buf or not api.nvim_buf_is_valid(view.note_buf) then
    view.note_buf = api.nvim_create_buf(false, true)
    vim.bo[view.note_buf].bufhidden = "hide"
  end
  calendar.write(view.note_buf, NS, { strap.clipped(details(view), width - 1) })
  local place = { relative = "win", win = win, row = height - 2, col = 0, width = width, height = 1 }
  if view.note and api.nvim_win_is_valid(view.note) then return api.nvim_win_set_config(view.note, place) end
  view.note = api.nvim_open_win(view.note_buf, false, vim.tbl_extend("force", place, { focusable = false, style = "minimal", zindex = 20,
    border = "none", noautocmd = true }))
  vim.wo[view.note].winhighlight = "NormalFloat:StrapsOrgPanel"
end

local function place_cursor(view, win)
  local layout = view.layouts[win] or lay_out(view, win)
  local line = math.min(api.nvim_win_get_cursor(win)[1], #view.rows)
  local at = 0
  for _, place in ipairs(layout.places) do if place.number == view.field then at = place.at end end
  local text = api.nvim_buf_get_lines(view.buf, line - 1, line, true)[1]
  local size = fn.strdisplaywidth(text)
  api.nvim_win_call(win, function()
    if at < size then fn.cursor(line, fn.virtcol2col(win, line, at + 1), 0) else fn.cursor(line, #text + 1, at - size) end
  end)
end

local function show(view)
  local windows = fn.win_findbuf(view.buf)
  for win in pairs(view.layouts) do if not vim.list_contains(windows, win) then view.layouts[win] = nil end end
  for _, win in ipairs(windows) do
    vim.wo[win][0].winbar = bar_text(header_chunks(view, lay_out(view, win)))
    place_cursor(view, win)
    if win == api.nvim_get_current_win() then show_note(view, win) end
    api.nvim__redraw({ win = win, valid = false })
  end
end

local function write_lines(view)
  local lines, records = {}, query.of_entry(view.entry)
  for line, position in ipairs(view.rows) do
    lines[line] = ("  "):rep(records[position].heading.level) .. records[position].title:gsub("\n", " ")
  end
  lines[#lines + 1] = ""
  vim.bo[view.buf].modifiable = true
  api.nvim_buf_set_lines(view.buf, 0, -1, false, lines)
  vim.bo[view.buf].modifiable, vim.bo[view.buf].modified = false, false
end

local function calculate(view)
  view.columns, view.messages = columns.values(view.entry, view.list)
  if view.finished then view.finished = finished(view) end
  measure(view)
end

local function to_position(view, win, position)
  local heading = view.entry.outline.headings[position]
  while heading and not view.line_of[heading.index] do heading = heading.parent end
  if heading then api.nvim_win_set_cursor(win, { view.line_of[heading.index], 0 }) end
end

local function headings_under_cursors(view)
  local out = {}
  for _, win in ipairs(fn.win_findbuf(view.buf)) do out[win] = view.entry.outline.headings[position_in(view, win)] end
  return out
end

local function find_again(old, heading, new)
  if not heading then return nil end
  local ok, found = address.find(new, address.of(old, heading))
  if ok then return found end
  local same_place = #old.headings == #new.headings and new.headings[heading.index]
  return address.nth(new, address.path(heading), address.position(old, heading)) or same_place or nil
end

local function take_rows(view)
  view.all = columns.rows(view.entry, view.top)
  view.base = math.huge
  for _, position in ipairs(view.all) do view.base = math.min(view.base, view.entry.outline.headings[position].level) end
end

function M.refresh(view, reads_definition)
  if not api.nvim_buf_is_valid(view.file) then return show(view) end
  if not api.nvim_buf_is_loaded(view.file) then fn.bufload(view.file) end
  local entry, old = index.get(view.path), view.entry
  if not entry then return kit.show("the file is gone") end
  view.tick = api.nvim_buf_get_changedtick(view.file)
  if entry.outline == old.outline and not reads_definition then return show(view) end
  local here, lines = headings_under_cursors(view), {}
  for win in pairs(here) do lines[win] = api.nvim_win_get_cursor(win)[1] end
  local from, top = find_again(old.outline, view.from, entry.outline), find_again(old.outline, view.top, entry.outline)
  if #entry.outline.headings == 0 then
    kit.show("there is no heading in this file any more")
    return M.close(view)
  end
  if view.top and not top then kit.show("the heading of this view is gone, so it shows the whole file") end
  local closed = {}
  for each in pairs(view.closed) do
    local found = find_again(old.outline, old.outline.headings[each], entry.outline)
    if found then closed[found.index] = true end
  end
  view.entry, view.from, view.top, view.closed = entry, from, top, closed
  if reads_definition or not view.has_changed then
    local name = view.list[view.field].name
    local found, problem = read_definition(view, from)
    if not found then
      kit.show(problem)
      view.list = columns.read(config.options().columns.default)
    end
    view.field = math.min(view.field, #view.list)
    for number, column in ipairs(view.list) do
      if column.name == name then
        view.field = number
        break
      end
    end
  end
  take_rows(view)
  calculate(view)
  visible_rows(view)
  write_lines(view)
  for win, heading in pairs(here) do
    api.nvim_win_set_cursor(win, { math.min(lines[win], #view.rows), 0 })
    local found = find_again(old.outline, heading, entry.outline)
    if found then to_position(view, win, found.index) end
  end
  show(view)
end

local watch

local function refresh_soon(view)
  if view.is_waiting then return end
  view.is_waiting = true
  vim.schedule(function()
    view.is_waiting = false
    if not api.nvim_buf_is_valid(view.buf) or #fn.win_findbuf(view.buf) == 0 then return end
    if api.nvim_get_mode().mode:find("^[iR]") then return end
    M.refresh(view)
    if views[view.buf] == view then watch(view) end
  end)
end

function watch(view)
  if view.is_watching or not api.nvim_buf_is_loaded(view.file) then return end
  local function changed_there()
    if views[view.buf] ~= view then return true end
    refresh_soon(view)
  end
  view.is_watching = api.nvim_buf_attach(view.file, false, { on_lines = changed_there, on_reload = changed_there,
    on_detach = function() view.is_watching = false end })
end

api.nvim_set_decoration_provider(NS, {
  on_win = function(_, win, buf, top, bottom)
    local view = views[buf]
    if not view then return false end
    local layout = view.layouts[win] or lay_out(view, win)
    if api.nvim_buf_is_loaded(view.file) and api.nvim_buf_get_changedtick(view.file) ~= view.tick then refresh_soon(view) end
    local line = api.nvim_win_get_cursor(win)[1]
    for row = top, math.min(bottom, #view.rows - 1) do
      local chunks = row_chunks(view, layout, row + 1, row + 1 == line and view.field or nil)
      api.nvim_buf_set_extmark(buf, NS, row, 0, { virt_text = chunks, virt_text_win_col = 0, hl_mode = "combine", ephemeral = true })
    end
    return false
  end,
})

local function leave(view, position)
  local win = window_of(view)
  if not win then return end
  local heading = position and view.entry.outline.headings[position]
  close_note(view)
  api.nvim_set_current_win(win)
  local ok, problem
  if api.nvim_buf_is_valid(view.file) then
    fn.bufload(view.file)
    ok, problem = pcall(api.nvim_win_set_buf, win, view.file)
  else
    ok, problem = pcall(vim.cmd.edit, { args = { view.path }, magic = { file = false } })
  end
  if not ok then return kit.say(tostring(problem)) end
  if heading then
    vim.cmd("normal! m'")
    api.nvim_win_set_cursor(win, { math.min(heading.row + 1, api.nvim_buf_line_count(0)), heading.columns.title[1] })
    vim.cmd("normal! zvzz")
  end
end

function M.close(view) leave(view) end

function M.file_of(buf) return views[buf] and views[buf].path or nil end

local function file_context(view)
  if not api.nvim_buf_is_valid(view.file) then kit.stop("the buffer of the file is gone. Press q to open the file again") end
  if not api.nvim_buf_is_loaded(view.file) then fn.bufload(view.file) end
  return { buf = view.file, win = -1 }
end

local function check_file(view)
  local ctx = file_context(view)
  if api.nvim_buf_get_changedtick(view.file) ~= view.tick then
    refresh_soon(view)
    kit.stop("the file changed since it was drawn, so nothing was written")
  end
  kit.need_modifiable(ctx)
  return ctx
end

local function context_here(view)
  local position = position_here(view)
  local outline = view.entry.outline
  local heading = outline.headings[position]
  local ctx = kit.found(file_context(view), heading, outline)
  kit.need_modifiable(ctx)
  local seen = address.revisions(outline, heading)
  if address.check(ctx.state.outline, ctx.heading, { heading = seen.heading, metadata = seen.metadata }) then
    refresh_soon(view)
    kit.stop("the heading changed since it was drawn, so nothing was written")
  end
  return ctx, position, view.list[view.field], view.columns[view.field]
end

function M.place_here()
  local view = views[api.nvim_get_current_buf()]
  local heading = view and view.entry.outline.headings[position_here(view)]
  return heading and { path = view.entry.path, address = address.of(view.entry.outline, heading) } or nil
end

local OWN = { TODO = "state", PRIORITY = "priority", TAGS = "tags", ALLTAGS = "tags", SCHEDULED = "schedule", DEADLINE = "deadline" }
local EDITABLE = { ITEM = true, CATEGORY = true }

local function set_property(ctx, name, value)
  kit.set(ctx, { properties = { { name = name, value = value ~= "" and value or false } } })
end

local function check_editable(column, values, position)
  if columns.SPECIAL[column.name] and not EDITABLE[column.name] and not OWN[column.name] then
    kit.stop(column.name .. " comes from the text of the file and is not edited here")
  end
  if values.summed[position] then kit.stop("this value comes from the headings below. Change one of those") end
end

local function run(ctx, name, ...) return require("straps-org.actions").by_name[name].run(ctx, ...) end

local function own_value(ctx, name) return (parse.property(parse.properties(ctx.state.outline, ctx.heading), name)) or "" end

local function edit_here(view)
  local ctx, position, column, values = context_here(view)
  check_editable(column, values, position)
  if OWN[column.name] then return run(ctx, OWN[column.name]) end
  if column.name == "ITEM" then
    return kit.ask(ctx, "title", { prompt = "Title: ", default = ctx.heading.title }, function(text, now)
      if vim.trim(text) ~= now.heading.title then kit.set(now, { title = vim.trim(text) }) end
    end, { replaced = function(from) return address.title(from.heading) end })
  end
  local function shown(from) return own_value(from, column.name) end
  local function type_it(from)
    if column.name == "EFFORT" then return run(from, "effort") end
    local own = own_value(from, column.name)
    kit.ask(from, "value", { prompt = column.written .. " (empty removes it): ", default = own ~= "" and own or nil }, function(text, now)
      set_property(now, column.written, vim.trim(text))
    end, { replaced = shown })
  end
  local list, open = allowed_values(view, view.entry.outline.headings[position], column)
  if #list == 0 then return type_it(ctx) end
  local other = {}
  local choices = open and vim.list_extend(vim.list_slice(list), { other }) or list
  kit.ask(ctx, "value", { prompt = column.title, format_item = function(each) return each == other and "another value" or each end },
    function(chosen, now)
      if chosen == other then return type_it(now) end
      set_property(now, column.written, chosen)
    end,
    { replaced = shown, input = function(options, done) vim.ui.select(choices, options, done) end })
end

local function step_value(by)
  return function(view)
    local ctx, position, column, values = context_here(view)
    check_editable(column, values, position)
    if column.name == "TODO" then return run(ctx, by > 0 and "next_state" or "previous_state") end
    if column.name == "PRIORITY" then return run(ctx, by > 0 and "priority_up" or "priority_down") end
    local list = columns.SPECIAL[column.name] and {} or allowed_values(view, view.entry.outline.headings[position], column)
    if #list == 0 then kit.stop(("there are no allowed values for %s. Set them with a"):format(column.title)) end
    local at = by > 0 and 0 or #list + 1
    for number, each in ipairs(list) do if each == values.own[position] then at = number end end
    set_property(ctx, column.written, list[(at + by - 1) % #list + 1])
  end
end

local function toggle_box(view)
  local ctx, position, column, values = context_here(view)
  check_editable(column, values, position)
  local own = values.own[position]
  local is_box = BOXES[own] or own == "" and column.operator and column.operator:find("^X")
  if columns.SPECIAL[column.name] or not is_box then kit.stop("this value is not a checkbox") end
  set_property(ctx, column.written, own == "[X]" and "[ ]" or "[X]")
end

local function edit_allowed(view)
  local ctx, position, column = context_here(view)
  if columns.SPECIAL[column.name] then kit.stop(column.name .. " has no list of allowed values") end
  local outline = view.entry.outline
  local text, holder = inherited(view, outline.headings[position], column.name .. "_ALL")
  local target = holder and kit.found(file_context(view), holder, outline) or ctx
  kit.ask(target, "value", { prompt = ("Allowed values of %s: "):format(column.title), default = text }, function(answer, now)
    set_property(now, column.written .. "_ALL", vim.trim(answer))
  end, { replaced = function(from) return own_value(from, column.name .. "_ALL") end })
end

local function changed(view, has_same_values)
  view.has_changed = true
  if not has_same_values then calculate(view) end
  show(view)
end

local function change_width(by)
  return function(view)
    local column = view.list[view.field]
    local is_item = column.name == "ITEM"
    local now = column.width or is_item and LEAST_TITLE or math.min(view.natural[view.field], WIDEST)
    column.width = math.max(is_item and 12 or 1, now + by * vim.v.count1)
    changed(view, true)
  end
end

local function add_column(view)
  vim.ui.input({ prompt = "New column, such as EFFORT or Cost(Price){+}: " }, function(text)
    if not text or not text:find("%S") then return end
    text = vim.trim(text)
    local list = columns.read(text:sub(1, 1) == "%" and text or "%" .. text)
    if #list ~= 1 then return kit.say("a column is the name of a property, then its title and summary") end
    if list[1].operator and not columns.SUMMARIES[list[1].operator] then
      return kit.say(("the summary {%s} is not known"):format(list[1].operator))
    end
    view.field = view.field + 1
    table.insert(view.list, view.field, list[1])
    changed(view)
  end)
end

local function drop_column(view)
  if view.list[view.field].name == "ITEM" then kit.stop("the column of the titles stays") end
  table.remove(view.list, view.field)
  view.field = math.min(view.field, #view.list)
  changed(view)
end

local function move_column(by)
  return function(view)
    local to = math.max(1, math.min(#view.list, view.field + by * vim.v.count1))
    if to == view.field then return end
    table.insert(view.list, to, table.remove(view.list, view.field))
    view.field = to
    changed(view)
  end
end

local function move_heading(by)
  return function(view)
    local ctx, position = context_here(view)
    local heading, target = ctx.heading, nil
    local list = heading.parent and heading.parent.children
      or vim.tbl_filter(function(each) return not each.parent end, ctx.state.outline.headings)
    for number, each in ipairs(list) do if each == heading then target = list[number + by] end end
    if not target or view.entry.outline.headings[position] == view.top then
      kit.stop(by > 0 and "this is the last heading here" or "this is the first heading here")
    end
    kit.apply(ctx, { { op = "move", at = kit.at(ctx, heading), to = kit.at(ctx, target), place = by > 0 and "after" or "before" } })
  end
end

local function keyword_place(outline)
  local lines, row = outline.lines, parse.section(outline).properties_end or 0
  while lines[row + 1] and (lines[row + 1]:find("^[ \t]*#%s") or lines[row + 1]:find("^[ \t]*#$")) do row = row + 1 end
  local function is_setting(line)
    local name = line and line:match("^[ \t]*#%+(%a[%w_]*):")
    return name and name:lower() ~= "begin" and not parse.is_affiliated(line)
  end
  while is_setting(lines[row + 1]) do row = row + 1 end
  return row
end

local function store_definition(view)
  local ctx, found, outline = check_file(view), view.definition, view.entry.outline
  local text = columns.write(vim.tbl_filter(function(column) return not column.added end, view.list))
  if found.text == text then return kit.say("the file has these columns already", vim.log.levels.INFO) end
  if found.heading then
    set_property(kit.found(ctx, found.heading, outline), "COLUMNS", text)
  elseif found.preamble then
    kit.apply(kit.now(ctx, 0), { { op = "set", at = { preamble = true }, properties = { { name = "COLUMNS", value = text } } } })
  else
    local row = found.row or keyword_place(outline)
    local start = found.row and outline.lines[row + 1]:match("^[ \t]*#%+%a+:") or "#+COLUMNS:"
    undo.start_step(view.file)
    api.nvim_buf_set_lines(view.file, row, row + (found.row and 1 or 0), true, { start .. " " .. text })
  end
  if api.nvim_buf_get_changedtick(view.file) ~= view.tick then M.refresh(view, true) end
end

local function store_sums(view)
  local ctx, operations, headings, names = check_file(view), {}, {}, {}
  for number, column in ipairs(view.list) do
    if column.operator and not columns.SPECIAL[column.name] and not names[column.name] then
      names[column.name] = true
      local values = view.columns[number]
      for _, position in ipairs(view.all) do
        local value = values.value[position]
        if values.summed[position] and values.own[position] ~= value and value ~= "#ERROR" then
          headings[position] = headings[position] or {}
          table.insert(headings[position], { name = column.written, value = value })
        end
      end
    end
  end
  for position, properties in vim.spairs(headings) do
    local at = address.of(view.entry.outline, view.entry.outline.headings[position])
    operations[#operations + 1] = { op = "set", at = at, properties = properties }
  end
  if #operations == 0 then return kit.say("there is no sum to write", vim.log.levels.INFO) end
  local question = ("Write the sums into %d heading%s?"):format(#operations, #operations == 1 and "" or "s")
  local tick = view.tick
  if fn.confirm(question, "&Yes\n&No", 2) ~= 1 then return end
  if not api.nvim_buf_is_valid(view.file) or api.nvim_buf_get_changedtick(view.file) ~= tick then
    kit.stop("the file changed during the question, so nothing was written")
  end
  kit.apply(kit.now(ctx, 0), operations)
end

local function to_field(view, field)
  view.field = math.max(1, math.min(#view.list, field))
  show(view)
end

local function step_field(by) return function(view) to_field(view, view.field + by * vim.v.count1) end end

local function toggle_fold(view)
  local position = position_here(view)
  if #view.entry.outline.headings[position].children == 0 then
    return kit.say("there is no heading below this one", vim.log.levels.INFO)
  end
  local here = headings_under_cursors(view)
  view.closed[position] = not view.closed[position] or nil
  visible_rows(view)
  write_lines(view)
  for win, heading in pairs(here) do to_position(view, win, heading.index) end
  show(view)
end

local function read_at_once(file, tick)
  for _, view in pairs(views) do
    if view.file == file and view.tick == tick and api.nvim_buf_is_loaded(file) and api.nvim_buf_get_changedtick(file) ~= tick
      and window_of(view) then M.refresh(view) end
  end
end

local function change_history(command)
  return function(view)
    local ctx = file_context(view)
    kit.need_modifiable(ctx)
    for _ = 1, vim.v.count1 do
      local tick = api.nvim_buf_get_changedtick(ctx.buf)
      api.nvim_buf_call(ctx.buf, function() vim.cmd("silent " .. command) end)
      if api.nvim_buf_get_changedtick(ctx.buf) == tick then break end
    end
    M.refresh(view)
  end
end

local function counted(step)
  return function(view)
    local count, file, tick = vim.v.count1, file_context(view).buf, nil
    if count == 1 then return step(view) end
    save.as_one_step(file, function()
      for _ = 1, count do
        tick = api.nvim_buf_get_changedtick(file)
        if not kit.guard(step, view) or api.nvim_buf_get_changedtick(file) == tick then break end
      end
      tick = api.nvim_buf_get_changedtick(file)
    end)
    read_at_once(file, tick)
  end
end

local function toggle_finished(view)
  view.finished = not view.finished and finished(view) or nil
  show(view)
  if view.finished and not view.layouts[window_of(view)].shows_finished then
    kit.say("the window is too narrow for the finished headings")
  end
end

local help

local KEYS = {
  { { "h", "b", "<Left>" }, step_field(-1), "the field before" },
  { { "l", "w", "<Right>" }, step_field(1), "the next field" },
  { { "0", "^" }, function(view) to_field(view, 1) end, "the first field" },
  { { "$" }, function(view) to_field(view, #view.list) end, "the last field" },
  { { "<CR>" }, edit_here, "change the value" },
  { { "n" }, counted(step_value(1)), "the next allowed value" },
  { { "p" }, counted(step_value(-1)), "the allowed value before" },
  { { "<C-Space>" }, toggle_box, "check or uncheck" },
  { { "a" }, edit_allowed, "change the allowed values" },
  { { "<" }, change_width(-1), "a narrower column" },
  { { ">" }, change_width(1), "a wider column" },
  { { "+" }, add_column, "a new column after this one" },
  { { "x" }, drop_column, "drop the column from the view" },
  { { "<M-h>" }, move_column(-1), "move the column left" },
  { { "<M-l>" }, move_column(1), "move the column right" },
  { { "<M-j>" }, counted(move_heading(1)), "move the heading down" },
  { { "<M-k>" }, counted(move_heading(-1)), "move the heading up" },
  { { "W" }, store_definition, "write the columns into the file" },
  { { "=" }, store_sums, "write the sums into the file" },
  { { "<Tab>" }, toggle_fold, "close or open the headings below" },
  { { "t" }, toggle_finished, ("headings finished in %d days"):format(FINISHED_DAYS) },
  { { "u" }, change_history("undo"), "undo in the file" },
  { { "<C-r>" }, change_history("redo"), "redo in the file" },
  { { "r" }, function(view) M.refresh(view, true) end, "read the file and its columns again" },
  { { "o" }, function(view) leave(view, position_here(view)) end, "go to the heading" },
  { { "q" }, M.close, "back to where the view was opened" },
  { { "g?" }, function() help() end, "this list" },
}

help = function()
  local rows, widest = {}, 0
  for number, each in ipairs(KEYS) do
    local names = table.concat(each[1], " ")
    rows[number] = { { "  " .. names .. (" "):rep(13 - #names), "StrapsOrgSoon" }, { each[3] .. "  " } }
    widest = math.max(widest, strap.width_of(rows[number]))
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  calendar.write(buf, NS, rows)
  local height = math.max(1, math.min(#rows, vim.o.lines - 4))
  api.nvim_open_win(buf, true, { relative = "editor", row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - widest) / 2)), width = math.min(widest, vim.o.columns - 4), height = height,
    style = "minimal", border = "rounded", title = " column view keys ", zindex = 90 })
  for _, key in ipairs({ "q", "<Esc>", "g?", "<CR>" }) do vim.keymap.set("n", key, "<Cmd>close<CR>", { buffer = buf, nowait = true }) end
end

local function prefix_menu(view)
  local actions, menu = require("straps-org.actions"), require("straps-org.menu")
  local list = vim.tbl_map(function(name) return actions.by_name[name] end, actions.ELSEWHERE)
  local held = kit.hold((context_here(view)))
  local name = menu.read(nil, list, nil, menu.GROUPS)
  if not name then return held.drop() end
  local now, problem = held.now(name)
  run(now or kit.stop(problem), name)
end

local function press(view, action)
  local tick = api.nvim_buf_is_loaded(view.file) and api.nvim_buf_get_changedtick(view.file)
  kit.guard(action, view)
  read_at_once(view.file, tick)
end

local function had_drawn(view, lines)
  local drawn = view.entry.outline.lines
  if #drawn ~= #lines then return false end
  for row, line in ipairs(lines) do if drawn[row] ~= line then return false end end
  return true
end

local function follow_change(view, change)
  local here = views[api.nvim_get_current_buf()]
  local is_own = change.actor.kind == "user" and change.buf == view.file and here and here.file == view.file
  if is_own and window_of(view) and had_drawn(view, change.old) then M.refresh(view) else refresh_soon(view) end
end

local function attach(view)
  local buf = view.buf
  local function map(key, action, about)
    vim.keymap.set("n", key, function() press(view, action) end, { buffer = buf, desc = "Org: " .. about, nowait = true })
  end
  for _, each in ipairs(KEYS) do for _, key in ipairs(each[1]) do map(key, each[2], each[3]) end end
  map(config.options().prefix, prefix_menu, "actions")
  local group = api.nvim_create_augroup("StrapsOrgColumns" .. buf, {})
  local function on(events, options)
    api.nvim_create_autocmd(events, vim.tbl_extend("keep", options, { group = group, callback = function() refresh_soon(view) end }))
  end
  on("CursorMoved", { buffer = buf, callback = function()
    local win = api.nvim_get_current_win()
    if api.nvim_win_get_cursor(win)[1] > #view.rows then api.nvim_win_set_cursor(win, { #view.rows, 0 }) end
    place_cursor(view, win)
    show_note(view, win)
    local line, layout = api.nvim_win_get_cursor(win)[1], view.layouts[win]
    for _, each in ipairs({ layout.line or line, line }) do
      if each <= #view.rows then api.nvim__redraw({ win = win, range = { each - 1, each }, valid = false }) end
    end
    layout.line = line
  end })
  on("User", { pattern = "StrapsOrgIndexed" })
  on("User", { pattern = "StrapsOrgChanged", callback = function(event) follow_change(view, event.data) end })
  on("BufEnter", { buffer = buf })
  on({ "BufWritePost", "InsertLeave" }, { buffer = view.file })
  on({ "WinResized", "VimResized", "ColorScheme" }, {})
  on({ "BufWinLeave", "BufLeave" }, { buffer = buf, callback = function() close_note(view) end })
  on("BufWipeout", { buffer = buf, callback = function()
    close_note(view)
    if view.note_buf and api.nvim_buf_is_valid(view.note_buf) then api.nvim_buf_delete(view.note_buf, { force = true }) end
    views[buf] = nil
    api.nvim_del_augroup_by_id(group)
  end })
end

function M.open(ctx)
  look.setup()
  local entry = index.get(kit.path(ctx))
  if not entry then kit.stop("save the buffer to a file first") end
  if #entry.outline.headings == 0 then kit.stop("there is no heading in this file") end
  local heading = ctx.heading and entry.outline.headings[ctx.heading.index]
  local view = { file = ctx.buf, path = entry.path, entry = entry, from = heading, closed = {}, layouts = {},
    tick = api.nvim_buf_get_changedtick(ctx.buf) }
  local found, problem = read_definition(view, heading)
  if not found then kit.stop(problem) end
  view.top, view.field = heading and found.top or nil, item_of(view.list)
  take_rows(view)
  calculate(view)
  visible_rows(view)
  view.buf = api.nvim_create_buf(false, true)
  numbered = numbered + 1
  api.nvim_buf_set_name(view.buf, ("org://columns/%d/%s"):format(numbered, fn.fnamemodify(entry.path, ":t")))
  vim.bo[view.buf].bufhidden, vim.bo[view.buf].filetype = "wipe", "straps-org-columns"
  write_lines(view)
  local win = api.nvim_get_current_win()
  local ok, err = pcall(api.nvim_win_set_buf, win, view.buf)
  if not ok then
    api.nvim_buf_delete(view.buf, { force = true })
    kit.stop(tostring(err))
  end
  views[view.buf] = view
  attach(view)
  watch(view)
  for name, value in pairs({ wrap = false, number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", cursorline = true,
    list = false, spell = false, foldenable = false, statuscolumn = "", virtualedit = "all", conceallevel = 0,
    scrolloff = math.max(1, vim.o.scrolloff) }) do vim.wo[win][0][name] = value end
  if heading then to_position(view, win, heading.index) end
  show(view)
  if #view.messages > 0 then kit.say(table.concat(view.messages, ". ")) end
end

function M.define(given)
  kit = given
  kit.define("columns", { "K" }, "properties of the headings in columns", M.open)
end

return M
