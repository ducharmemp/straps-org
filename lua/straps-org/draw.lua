local address = require("straps-org.address")
local cinch = require("straps-org.cinch")
local code = require("straps-org.code")
local config = require("straps-org.config")
local date = require("straps-org.date")
local decorate = require("straps-org.decorate")
local facts = require("straps-org.facts")
local grid = require("straps-org.grid")
local inline = require("straps-org.inline")
local look = require("straps-org.look")
local mend = require("straps-org.mend")
local mirror = require("straps-org.mirror")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local screen = require("straps-org.screen")
local slice = require("straps-org.slice")
local strap = require("straps-org.strap")

local M = {}
local api, fn = vim.api, vim.fn

M.NARROW, M.TABLE_ROWS, M.MINUTE, M.FIRST_STEP = 40, 500, 60000, 5000
local MARGIN = 12
local PARAGRAPH_REACH = 60

local buffers, windows = {}, {}
local chars = require("straps-org.chars")
local width_of_text = chars.width
local tabstop = 8
local function display(text) return width_of_text(text, tabstop) end

local setup_texts = {}
local function read_setup(path)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" then return nil end
  local stamp = ("%d:%d:%d"):format(stat.mtime.sec, stat.mtime.nsec, stat.size)
  local held = setup_texts[path]
  if held and held.stamp == stamp then return held.lines end
  local file = io.open(path, "rb")
  local text = file and file:read("*a")
  if file then file:close() end
  setup_texts[path] = text and { stamp = stamp, lines = config.split(text) }
  return text and setup_texts[path].lines
end

local function parsed(buf)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  local state, tick = buffers[buf], api.nvim_buf_get_changedtick(buf)
  local name, today = api.nvim_buf_get_name(buf), decorate.today()
  local current = state and state.tick == tick and state.generation == config.generation()
  if current and state.name == name and state.today == today then return state end
  local lines = mirror.lines(buf)
  local settings = config.for_lines(lines, name ~= "" and name or nil, read_setup)
  local before = state and state.outline
  state = { tick = tick, generation = config.generation(), name = name, today = today, settings = settings,
    facts = {}, sections = {}, unclosed = {},
    problems = {}, version = (state and state.version or 0) + 1 }
  state.outline = parse.outline(lines, settings)
  if before then address.keep_ids(before, state.outline) end
  buffers[buf] = state
  return state
end

M.parsed = parsed

function M.latest(buf) return buffers[buf] end

local function facts_of(state, heading)
  state.facts[heading.index] = state.facts[heading.index] or facts.of(state.outline, heading)
  return state.facts[heading.index]
end

M.facts = facts_of

function M.path(state)
  if state.path == nil then state.path = state.name ~= "" and (paths.resolve(state.name) or state.name) or false end
  return state.path or nil
end

local function section_of(state, heading, first, last)
  local key = heading and heading.index or 0
  state.sections[key] = state.sections[key] or {}
  return slice.section(state.outline, heading, first, last, state.sections[key])
end

local function hidden_nodes(state, part)
  local out = {}
  local names = { [state.settings.log_drawer:upper()] = true, LOGBOOK = true }
  for _, node in ipairs(part.section.elements) do
    if node.type == "properties" or node.type == "drawer" and names[node.name:upper()] then
      out[#out + 1] = { node.row + part.base, node.end_row + part.base }
    end
  end
  return out
end

function M.hidden(buf, row)
  local state = parsed(buf)
  local heading = parse.at(state.outline, row)
  if heading and heading.row == row then return nil end
  for _, range in ipairs(hidden_nodes(state, section_of(state, heading, row, row))) do
    if row >= range[1] and row < range[2] then return range[1], range[2] end
  end
end

local Painter = {}
Painter.__index = Painter

function Painter:place(row, info, sign, group)
  self.places[row] = strap.places(info, sign, group)
  return self.places[row]
end

function Painter:add(row, col, opts)
  if self.wanted[row] then self.marks[#self.marks + 1] = { row, col, opts } end
end

function Painter:line(row, group) self:add(row, 0, { line_hl_group = group, priority = 10 }) end

function Painter:color(row, first, last, group) if last > first then self:add(row, first, { end_col = last, hl_group = group }) end end

function Painter:hide(row, first, last)
  if last > first and not self.plain[row] then self:add(row, first, { end_col = last, conceal = "" }) end
end

function Painter:insert(row, col, chunks, right)
  if not self.plain[row] then self:add(row, col, { virt_text = chunks, virt_text_pos = "inline", right_gravity = right }) end
end

function Painter:cover(row, chunks, fill)
  if self.wanted[row] and not self.plain[row] then self.marks[#self.marks + 1] = { row, cover = chunks, fill = fill } end
end

function Painter:lay(row, lines, gap, above, below)
  self.marks[#self.marks + 1] = { row, lay = lines, gap = gap, above = above, below = below }
end

function Painter:finish(row, info, title) self.marks[#self.marks + 1] = { row, info = info, title = title } end

function Painter:region(position)
  local painter, region = self, { change = 0 }
  local function each(first, last, visit)
    local row, col = position(first)
    local stop_row, stop_col = position(last)
    for at = row, stop_row do visit(at, at == row and col or 0, at == stop_row and stop_col or #painter.lines[at + 1]) end
  end
  local function width(first, last)
    local sum = 0
    each(first, last, function(row, from, to) sum = sum + display(painter.lines[row + 1]:sub(from + 1, to)) end)
    return sum
  end
  function region.color(first, last, group) each(first, last, function(row, from, to) painter:color(row, from, to, group) end) end
  function region.hide(first, last)
    region.change = region.change - width(first, last)
    each(first, last, function(row, from, to) painter:hide(row, from, to) end)
  end
  function region.insert(at, chunks)
    local row, col = position(at)
    region.change = region.change + strap.width_of(chunks)
    painter:insert(row, col, chunks)
  end
  function region.replace(first, last, chunks)
    region.hide(first, last)
    region.insert(first, chunks)
  end
  return region
end

function Painter:text(text, context, position)
  local region = self:region(position)
  decorate.text(text, context, region)
  return region.change
end

function Painter:span(row, first, last, context)
  if not self.wanted[row] or last <= first then return 0 end
  return self:text(self.lines[row + 1]:sub(first + 1, last), context, function(offset) return row, first + offset end)
end

local draw_nodes

local function rows_in(painter, first, stop)
  return math.max(first, painter.first), math.min(stop, painter.last + 1)
end

local function paragraph(painter, row, stop, column)
  local lines = painter.lines
  local from, to = row, stop
  if stop - row > 2 * PARAGRAPH_REACH then
    from, to = math.max(row, painter.first - PARAGRAPH_REACH), math.min(stop, painter.last + PARAGRAPH_REACH)
  end
  if to <= from then return end
  local indent = from == row and column or 0
  local parts = { lines[from + 1]:sub(indent + 1) }
  for at = from + 1, to - 1 do parts[#parts + 1] = lines[at + 1] end
  local text = table.concat(parts, "\n")
  local position = inline.positions(text)
  painter:text(text, "paragraph", function(offset)
    local at, col = position(offset)
    return from + at, col + (at == 0 and indent or 0)
  end)
end

local function unclosed_panel(painter)
  local heading = painter.heading
  local held, key = painter.state.unclosed, heading and heading.index or 0
  if held[key] == nil then
    held[key] = slice.containers(painter.lines, heading and heading.row + 1 or 0, painter.section_end).unclosed or false
  end
  if not held[key] then return end
  local first, last = rows_in(painter, held[key], painter.section_end)
  for row = first, last - 1 do painter:line(row, "StrapsOrgPanel") end
end

local function open_block(painter, row, stop)
  for at = row, stop - 1 do
    if painter.lines[at + 1]:lower():find("^[ \t]*#%+begin_%S") then
      return at
    end
  end
end

local BULLETS = { "•", "◦", "▪", "▫" }
local BOXES = { on = { "✔ ", "done" }, off = { "☐ ", "open" }, partial = { "◐ ", "running" } }

local function after_space(line, col) return line:match("^[ \t]*()", col + 1) - 1 end

local function list_item(painter, item, base, depth)
  local row, columns = item.row + base, item.columns
  if painter.wanted[row] then
    local first, last = columns.bullet[1], columns.bullet[2]
    painter:color(row, first, last, look.state("open"))
    local ordered = item.bullet:find("%w") ~= nil
    if columns.counter then
      local value = painter.lines[row + 1]:sub(columns.counter[1] + 1, columns.counter[2]):match("%w+")
      painter:color(row, columns.counter[1], columns.counter[2], look.state("open"))
      if ordered then
        painter:hide(row, first, columns.counter[2])
        painter:insert(row, columns.counter[2], { { value .. item.bullet:match("%S+"):sub(-1), look.state("open") } })
      else
        painter:hide(row, columns.counter[1], after_space(painter.lines[row + 1], columns.counter[2]))
      end
    end
    if item.checkbox then
      local glyph = BOXES[item.checkbox]
      local group = look.state(glyph[2])
      painter:color(row, columns.checkbox[1], columns.checkbox[2], group)
      local after = after_space(painter.lines[row + 1], columns.checkbox[2])
      painter:hide(row, ordered and columns.checkbox[1] or first, after)
      painter:insert(row, after, { { glyph[1], group } })
      if item.checkbox == "on" then painter:color(row, after, #painter.lines[row + 1], "StrapsOrgTitleDone") end
    elseif not ordered then
      local indent = painter.lines[row + 1]:sub(1, first)
      local wide = display(indent)
      painter:cover(row, { { (" "):rep(wide) .. BULLETS[(depth - 1) % #BULLETS + 1], look.state("open") } }, false)
    end
    if columns.tag then
      painter:color(row, columns.tag[1], columns.tag[2], "StrapsOrgBold")
      painter:span(row, columns.tag[1], columns.tag[2], "title")
      painter:color(row, columns.tag[2], item.content, "StrapsOrgFaint")
    end
  end
  draw_nodes(painter, item.children, base, depth + 1, item)
end

local function panel(painter, node, base, opts)
  local top, bottom = node.row + base, node.end_row + base - 1
  local first, stop = rows_in(painter, top, bottom + 1)
  for row = first, stop - 1 do painter:line(row, opts.group) end
  painter:color(top, 0, #painter.lines[top + 1], opts.name_group)
  painter:color(bottom, 0, #painter.lines[bottom + 1], opts.name_group)
  painter:cover(top, opts.title, true)
  painter:cover(bottom, { { "", opts.group } }, true)
  if opts.flush then return end
  for row = math.max(first, top + 1), math.min(stop, bottom) - 1 do painter:insert(row, 0, { { "  ", opts.group } }, false) end
end

local function capital(text) return text:sub(1, 1):upper() .. text:sub(2) end

local draw_node = {}

function draw_node.src(painter, node, base)
  local top, bottom = node.row + base, node.end_row + base - 1
  local language, rest = painter.lines[top + 1]:match("^[ \t]*%S+[ \t]*(%S*)[ \t]*(.-)[ \t]*$")
  local title = { { "  " .. (language ~= "" and language or "source"), "StrapsOrgPanelName" } }
  if rest ~= "" then title[2] = { "  " .. rest, "StrapsOrgPanelDim" } end
  panel(painter, node, base, { group = "StrapsOrgPanel", name_group = "StrapsOrgPanelDim", title = title })
  if language == "" then return end
  local rows = code.rows(language, painter.lines, top + 2, bottom, painter.later) or {}
  local first, stop = rows_in(painter, top + 1, bottom)
  for row = first, stop - 1 do
    for _, span in ipairs(rows[row - top - 1] or {}) do painter:color(row, span[1], span[2], span[3]) end
  end
end

local function literal(painter, node, base)
  local rest = painter.lines[node.row + base + 1]:match("^[ \t]*%S+[ \t]*(.-)[ \t]*$")
  local title = { { "  " .. (node.name or node.type), "StrapsOrgPanelDim" } }
  if rest ~= "" then title[2] = { "  " .. rest, "StrapsOrgPanelDim" } end
  panel(painter, node, base, { group = "StrapsOrgPanel", name_group = "StrapsOrgPanelDim", title = title })
end

draw_node.example, draw_node.export, draw_node.verse = literal, literal, literal

local function quiet(painter, node, base)
  local first, stop = rows_in(painter, node.row + base, node.end_row + base)
  for row = first, stop - 1 do painter:color(row, 0, #painter.lines[row + 1], "StrapsOrgFaint") end
end

draw_node.comment, draw_node.latex, draw_node.diary, draw_node["comment-block"] = quiet, quiet, quiet, quiet

local function callout(painter, node, base, depth)
  local rest = painter.lines[node.row + base + 1]:match("^[ \t]*%S+[ \t]*(.-)[ \t]*$")
  local title = { { capital(node.name or node.type), "StrapsOrgNoteName" } }
  if rest ~= "" then title[2] = { "  " .. rest, "StrapsOrgNote" } end
  panel(painter, node, base, { group = "StrapsOrgNote", name_group = "StrapsOrgNoteName", title = title, flush = true })
  local first, stop = rows_in(painter, node.row + base, node.end_row + base)
  for row = first, stop - 1 do painter.edges[row] = true end
  draw_nodes(painter, node.children, base, depth)
end

draw_node.quote, draw_node.center, draw_node.special, draw_node.dynamic = callout, callout, callout, callout

function draw_node.fixed(painter, node, base)
  local first, stop = rows_in(painter, node.row + base, node.end_row + base)
  for row = first, stop - 1 do
    local indent, after = painter.lines[row + 1]:match("^[ \t]*():[ ]?()")
    painter:line(row, "StrapsOrgPanel")
    painter:hide(row, indent - 1, after - 1)
    painter:insert(row, after - 1, { { "  ", "StrapsOrgPanel" } })
    painter:color(row, after - 1, #painter.lines[row + 1], "StrapsOrgPanelDim")
  end
end

local function keyword(painter, row)
  local line = painter.lines[row + 1]
  if not painter.wanted[row] then return end
  local key, value = line:match("^[ \t]*#%+([^%s:%[]+):[ \t]*(.-)[ \t]*$")
  if not key then key, value = line:match("^[ \t]*#%+([^%s:%[]+)%[.*%]:[ \t]*(.-)[ \t]*$") end
  painter:color(row, 0, #line, "StrapsOrgDim")
  if not key then return end
  key = key:upper()
  if key == "TITLE" and value ~= "" then
    local top = facts.top(painter.state.outline)
    local edge = look.gradient("Notice", 1)
    local chunks = vim.list_extend({ { "⟦ ", edge } }, grid.chunks(value, "title", "StrapsOrgTitle"))
    chunks[#chunks + 1] = { " ⟧", edge }
    local width = painter.width - strap.width_of(chunks) - 1
    painter:cover(row, vim.list_extend(chunks, strap.band("Notice", "━", painter.width - width, width, painter.width, top.marks)), true)
  elseif key == "RESULTS" then
    painter:cover(row, { { "↳ output", "StrapsOrgDim" }, { value ~= "" and "  " .. value or "", "StrapsOrgFaint" } }, true)
  elseif key == "CAPTION" and value ~= "" then
    local short = line:match("^[^:]-%[(.*)%]:")
    local chunks = grid.chunks(value, "title", "StrapsOrgItalic")
    if short then chunks[#chunks + 1] = { "  (" .. short .. ")", "StrapsOrgDim" } end
    painter:cover(row, chunks, true)
  end
end

function draw_node.keyword(painter, node, base) keyword(painter, node.row + base) end

draw_node.call = draw_node.keyword

function draw_node.rule(painter, node, base)
  painter:color(node.row + base, 0, #painter.lines[node.row + base + 1], "StrapsOrgFaint")
  painter:cover(node.row + base, { { ("─"):rep(painter.width - 1), "StrapsOrgFaint" } }, true)
end

function draw_node.planning(painter, node, base)
  local row = node.row + base
  if not painter.wanted[row] then return end
  painter:color(row, 0, #painter.lines[row + 1], "StrapsOrgDate")
  local chunks = decorate.planning(painter.section.planning_entries, painter.heading and painter.heading.done, painter.state.today)
  local rest = decorate.rest_of_planning(painter.lines[row + 1])
  if chunks and rest ~= "" then chunks[#chunks + 1] = { "   " .. rest } end
  if chunks and #chunks > 0 then painter:cover(row, chunks, true) end
end

local CLOCK_CELL, CLOCK_CELLS = 15, 32

local function clock_band(painter, minutes, room)
  local agent = painter.heading and facts_of(painter.state, painter.heading).agent
  local wanted = math.max(1, math.floor(minutes / CLOCK_CELL + 0.5))
  local cells = math.min(CLOCK_CELLS, wanted, room - 1)
  if cells < 1 then return {} end
  local out = strap.band(agent and "Cinch" or "You", agent and "═" or "━", 0, cells, CLOCK_CELLS)
  if cells < wanted then out[#out + 1] = { "…", "StrapsOrgDim" } end
  return out
end

function draw_node.clock(painter, node, base)
  local row = node.row + base
  if not painter.wanted[row] then return end
  local line = painter.lines[row + 1]
  painter:color(row, 0, #line, "StrapsOrgDim")
  local found, indent = date.clock(line), #line:match("^[ \t]*")
  if not found or found.start and not found.start.valid or found.stop and not found.minutes then return end
  if painter.plain[row] or display(line) + (found.running and 11 or 6) > painter.width then return end
  local head = { { found.running and "● " or "◷ ", look.state(found.running and "running" or "open") } }
  if not found.start then
    painter:hide(row, indent, line:find("%d+:%d%d[ \t]*$") - 1)
    return painter:insert(row, indent, head)
  end
  local start, stop = found.start, found.stop
  local start_end = start.first + #start.source.text
  painter:hide(row, indent, start.first + 1)
  painter:insert(row, indent, head)
  if not stop then
    painter:hide(row, start_end - 1, start_end)
    if found.running then painter:insert(row, start_end, { { "  running", look.state("running") } }) end
    return
  end
  local same_day = start.year == stop.year and start.month == stop.month and start.day == stop.day and stop.source.spans.clock
  local second = same_day and stop.first + stop.source.spans.clock[1] - 1 or stop.first + 1
  painter:hide(row, start_end - 1, second)
  painter:insert(row, start_end - 1, { { " to ", "StrapsOrgDim" } })
  painter:hide(row, found.last - 1, #line)
  local total, written = ("%d:%02d"):format(math.floor(found.minutes / 60), found.minutes % 60), line:match("=>[ \t]*(%S+)", found.last)
  local tail = { { "  " .. total .. " ", "StrapsOrgTitle3" } }
  if written ~= total then tail[2] = { written and "(written " .. written .. ") " or "(no total) ", "StrapsOrgSoon" } end
  local shown = display(line:sub(1, indent)) + 2 + (start_end - start.first - 2) + 4 + (found.last - 1 - second)
  vim.list_extend(tail, clock_band(painter, found.minutes, painter.width - shown - strap.width_of(tail)))
  painter:add(row, 0, { virt_text = tail, virt_text_win_col = shown, hl_mode = "combine" })
end

local function drawer(painter, node, base, depth)
  local top, bottom = node.row + base, node.end_row + base - 1
  painter:color(top, 0, #painter.lines[top + 1], "StrapsOrgDim")
  painter:color(bottom, 0, #painter.lines[bottom + 1], "StrapsOrgDim")
  if node.type == "properties" then
    local first, stop = rows_in(painter, top + 1, bottom)
    for row = first, stop - 1 do
      local after = painter.lines[row + 1]:match("^[ \t]*:%S-:()")
      if after then painter:color(row, 0, after - 1, "StrapsOrgTag") end
    end
  end
  draw_nodes(painter, node.children, base, depth)
end

draw_node.properties, draw_node.drawer = drawer, drawer

function draw_node.footnote(painter, node, base, depth)
  local row = node.row + base
  local label = painter.lines[row + 1]:match("^%[fn:[^%]]+%]()")
  painter:color(row, 0, label - 1, "StrapsOrgLink")
  draw_nodes(painter, node.children, base, depth, { row = node.row, content = label - 1 })
end

function draw_node.list(painter, node, base, depth)
  for _, item in ipairs(node.children) do
    if item.row + base > painter.last then break end
    if item.end_row + base > painter.first then list_item(painter, item, base, depth) end
  end
end

local columns_held = {}

function M.hold_column(win, row, col, column) columns_held[win] = column and { row = row, col = col, column = column } or nil end

function M.column(win, layout, index, row, col)
  local held = columns_held[win]
  if held and held.row == row and held.col == col and held.column <= layout.model.columns then return held.column end
  return grid.cell_at(layout, index, col)
end

function M.table_rows(buf, row, limit)
  local state = parsed(buf)
  local heading = parse.at(state.outline, row)
  local lines = state.outline.lines
  if heading and heading.row == row or not lines[row + 1] or not lines[row + 1]:find("^[ \t]*|") then return nil end
  local part = section_of(state, heading, row, row)
  local function find(nodes)
    for _, node in ipairs(nodes or {}) do
      if row >= node.row + part.base and row < node.end_row + part.base then
        if node.type == "table" then return node end
        return find(node.children)
      end
    end
  end
  local node = find(part.section.elements)
  if not node then return nil end
  local first, stop = node.row + part.base, node.end_row + part.base
  while first > 0 and stop - first <= limit and lines[first]:find("^[ \t]*|") do first = first - 1 end
  while lines[stop + 1] and stop - first <= limit and lines[stop + 1]:find("^[ \t]*|") do stop = stop + 1 end
  if stop - first > limit then return nil end
  return first, stop
end

function M.grid(buf, row, width)
  local state, first, stop = parsed(buf), M.table_rows(buf, row, M.TABLE_ROWS)
  if not first then return nil end
  state.grids = state.grids or {}
  local key = first .. ":" .. width
  if state.grids[key] == nil then state.grids[key] = grid.lay(vim.list_slice(state.outline.lines, first + 1, stop), width) or false end
  return state.grids[key] or nil, first
end

function draw_node.table(painter, node, base)
  local first, stop = rows_in(painter, node.row + base, node.end_row + base)
  local layout, top = M.grid(painter.buf, node.row + base, painter.width)
  for row = first, stop - 1 do
    local index = layout and row - top + 1
    local line, drawn = painter.lines[row + 1], painter.wanted[row] and not painter.plain[row]
    if index and layout.model.rows[index] and drawn then
      local selected = painter.cell and painter.cell.row == row and painter.cell.column or nil
      painter:lay(row, grid.row(layout, index, selected), grid.gap(layout), index == 1 and grid.top(layout) or nil,
        index == #layout.model.rows and grid.bottom(layout) or nil)
    elseif line:find("^[ \t]*|%-") or line:find("^[ \t]*#") then
      painter:color(row, 0, #line, "StrapsOrgFaint")
    else
      for from, to in line:gmatch("()[^|]+()") do painter:span(row, from - 1, to - 1, "cell") end
      for at in line:gmatch("()|") do painter:color(row, at - 1, at, "StrapsOrgFaint") end
    end
  end
end

function draw_node.paragraph(painter, node, base, _, owner)
  local row, stop = node.row + base, node.end_row + base
  local column = owner and owner.row == node.row and owner.content or 0
  local block = open_block(painter, row, stop)
  if block then stop = block end
  paragraph(painter, row, stop, column)
end

local function guarded(painter, what, body, ...)
  local count = #painter.marks
  local ok, err = pcall(body, painter, ...)
  if ok then return end
  for index = #painter.marks, count + 1, -1 do painter.marks[index] = nil end
  painter.state.problems[what] = tostring(err)
end

draw_nodes = function(painter, nodes, base, depth, owner)
  for _, node in ipairs(nodes or {}) do
    local top = (node.affiliated_row or node.row) + base
    if top > painter.last then break end
    if node.end_row + base > painter.first then
      for row = top, node.row + base - 1 do guarded(painter, "keyword", keyword, row) end
      local body = draw_node[node.type]
      if body then guarded(painter, node.type, body, node, base, depth, owner) end
    end
  end
end

local function wraps_exactly(win) return vim.wo[win].wrap and vim.wo[win].showbreak == "" end

local function is_running(info) return info.now ~= nil and info.now.phase == "running" end

local function word_line(info, width)
  local word, leaving = strap.word(info, width), info.now and cinch.leaving(info.now) or {}
  if not word then return nil end
  if info.now and width_of_text(word[1]) + strap.width_of(leaving) > width then leaving = cinch.leaving_sign(info.now) end
  return vim.list_extend({ word }, leaving)
end

local function below_heading(painter, row, info)
  local now = info.now
  if not (now or info.plan) or not painter.wanted[row] then return end
  if now then M.keep_time(info, painter.win) end
  local lines, request = {}, now and now.request
  local word = painter.width < M.NARROW and painter.drawn[row] ~= "closed" and word_line(info, painter.width)
  local fits = word and strap.width_of(word) + cinch.spare(now) <= painter.width
  if fits and not request and is_running(info) and wraps_exactly(painter.win) then
    painter.marks[#painter.marks + 1] = { row, word = info }
    return
  end
  lines[1] = word or nil
  if request then
    local function lay(room) return cinch.request(request, cinch.short_name(info.agent, info.title), room) end
    local rows, is_whole = lay(painter.width)
    vim.list_extend(lines, rows)
    painter.requests[row] = { session = request.session or now.session, id = request.id, text = request.text or "", is_whole = is_whole,
      rows = screen.cells(rows), row = row, size = #rows, lay = lay }
    screen.register()
  end
  if #lines > 0 then painter.marks[#painter.marks + 1] = { row, below = lines } end
end

local function heading_line(painter, heading)
  local row, columns = heading.row, heading.columns
  local line, info = painter.lines[row + 1], facts_of(painter.state, heading).look_again(function() return M.path(painter.state) end)
  local first, last = columns.title[1], math.max(columns.title[1], columns.title[2])
  local done = info.look == "done" or info.look == "dropped"
  local title = done and "StrapsOrgTitleDone" or "StrapsOrgTitle" .. (heading.level == 1 and "" or math.min(heading.level, 4))
  local edge = look.gradient(strap.kind_of(info), 1)
  below_heading(painter, row, info)
  painter:color(row, 0, heading.level, edge)
  if columns.state then painter:color(row, columns.state[1], columns.state[2], look.state(info.look)) end
  if columns.priority then painter:color(row, columns.priority[1], columns.priority[2], "StrapsOrgHigh") end
  if columns.comment then painter:color(row, columns.comment[1], columns.comment[2], "StrapsOrgFaint") end
  painter:color(row, first, last, heading.commented and "StrapsOrgFaint" or title)
  if columns.tags then painter:color(row, columns.tags[1], columns.tags[2], "StrapsOrgTag") end
  if painter.drawn[row] == "closed" and heading.subtree_end == row + 1 then
    painter:add(row, #line, { virt_text = { { (" "):rep(painter.width) } }, virt_text_pos = "inline" })
  end
  local already = #painter.marks
  painter:span(row, first, last, "title")
  if painter.plain[row] then return end
  local open, close = strap.buckle(heading.level, strap.look(info), info)
  local before = { { open, edge } }
  if heading.priority then
    local highest = heading.priority:upper() == painter.state.settings.priorities.highest:upper()
    before[2] = { heading.priority .. " ", highest and "StrapsOrgHigh" or "StrapsOrgDim" }
  end
  local title_chunks = grid.chunks(line:sub(first + 1, last), "title", heading.commented and "StrapsOrgFaint" or title)
  local tab = line:find("\t", first + 1, true)
  while tab and tab <= last do
    painter:hide(row, tab - 1, tab)
    painter:insert(row, tab, { { " " } })
    tab = line:find("\t", tab + 1, true)
  end
  local shown = strap.width_of(title_chunks) + strap.width_of(before) + display(close)
  painter:hide(row, 0, first)
  painter:insert(row, first, before, false)
  if close ~= "" then painter:insert(row, last, { { close, edge } }) end
  local occupied = display(line)
  for index = already + 1, #painter.marks do
    local options = painter.marks[index][3]
    if options and options.virt_text_pos == "inline" then occupied = occupied + strap.width_of(options.virt_text) end
  end
  if painter.drawn[row] == "closed" then
    painter.marks[#painter.marks + 1] = { row, info = info, laid = {}, over = function() return {} end }
    return
  end
  local width = painter.width
  painter:place(row, info, open, edge)
  local function over()
    if occupied > width or shown + strap.least(info, false) >= width then return nil end
    return { { 0, shown, strap.heading(info, shown, width - 1, nil, painter:place(row, info, open, edge)) } }
  end
  local laid = over()
  if laid then
    painter:hide(row, last, #line)
    painter.marks[#painter.marks + 1] = { row, info = info, laid = laid, over = over }
  else
    painter:finish(row, info, vim.list_extend(vim.list_extend(vim.deepcopy(before), title_chunks), { { close, edge } }))
  end
end

local function screen_starts(win, row, line, width)
  local starts, size = { 0 }, display(line)
  if size > width and not vim.wo[win].wrap then error("the line runs out of the window", 0) end
  if size > width then
    local total = fn.virtcol({ row + 1, "$" }, false, win) - 1
    for column = width + 1, total, width do
      local start = math.max(1, fn.virtcol2col(win, row + 1, column))
      local splits = line:sub(start, start) == "\t" and start < #line and fn.virtcol({ row + 1, start }, true, win)[1] < column
      if splits then start = start + 1 end
      starts[#starts + 1] = start - 1
    end
  end
  return starts
end

local function filled(chunks, width) return vim.list_extend(vim.list_slice(chunks), { { (" "):rep(width - strap.width_of(chunks)) } }) end

local function redraw_rows(held, first, stop)
  local range = held.redraw or { first, stop }
  held.redraw = { math.min(range[1], first), math.max(range[2], stop) }
end

local function has_sign(win, name) return ("," .. vim.wo[win].listchars):find("," .. name .. ":", 1, true) ~= nil end

local LEAST_BESIDE_INDENT = 20

local function indentation(win, line, width)
  if not vim.wo[win].breakindent then return 0 end
  local options = "," .. vim.wo[win].breakindentopt
  local column, shift = tonumber(options:match(",column:(%d+)")) or 0, tonumber(options:match(",shift:(%-?%d+)")) or 0
  local blanks = line:match("^[ \t]*")
  if vim.wo[win].list and not has_sign(win, "tab") then blanks = blanks:gsub("\t", "^I") end
  local wanted = column > 0 and column or display(blanks) + shift
  local least = tonumber(options:match(",min:(%d+)")) or LEAST_BESIDE_INDENT
  return math.max(0, math.min(wanted, width - least))
end

local function laid_out(lines, shown, covered, indent, room)
  local own = shown and shown.size or 0
  local out = {}
  for index = 1, #lines - own do
    vim.list_extend(out, index <= covered and { lines[index] } or grid.split(lines[index], room - indent))
  end
  if own == 0 then return out end
  local rows, is_whole = shown.lay(room - indent)
  local moved = vim.tbl_map(function(chunks) return vim.list_extend({ { (" "):rep(indent) } }, chunks) end, rows)
  for index, chunks in ipairs(rows) do out[#out + 1] = #out < covered and moved[index] or chunks end
  shown.rows, shown.is_whole, shown.key = screen.cells(moved), is_whole, nil
  return out
end

local function free_last_row(win, row, line, width, is_open, starts, set)
  local used = fn.virtcol({ row + 1, "$" }, false, win) - 1
  local count = is_open and math.ceil(used / width) or #starts
  if count < 2 or line:sub(-1) ~= "\t" then return used end
  local border, before = (count - 1) * width, fn.virtcol({ row + 1, #line }, true, win)[1] - 1
  local row_start = border + indentation(win, line, width)
  if before > row_start then return used end
  set(#line - 1, { virt_text = { { (" "):rep(math.max(0, border - before) + 1) } }, virt_text_pos = "inline" })
  return display((" "):rep(row_start + 1) .. (vim.wo[win].list and not has_sign(win, "tab") and "^I" or "\t"))
end

local ABOVE_PADDING = 4097

local function hang(win, held, buf, row, lines, is_open, width, shown)
  local ids, line = {}, api.nvim_buf_get_lines(buf, row, row + 1, true)[1]
  local function set(col, opts) ids[#ids + 1] = api.nvim_buf_set_extmark(buf, held.ns, row, col, opts) end
  local is_exact = wraps_exactly(win)
  local starts, indent = is_open and {} or is_exact and screen_starts(win, row, line, width) or { 0 }, 0
  local used = free_last_row(win, row, line, width, is_open, starts, set)
  if is_exact then
    indent = indentation(win, line, width)
    local room = width - (vim.wo[win].list and has_sign(win, "eol") and 1 or 0)
    if indent > 0 or room < width then lines = laid_out(lines, shown, #starts, indent, room) end
  end
  for index, start in ipairs(starts) do
    set(start, { virt_text = filled(lines[index] or {}, width), virt_text_win_col = 0, hl_mode = "combine", strict = false,
      priority = ABOVE_PADDING })
  end
  local rest = vim.list_slice(lines, #starts + 1)
  local count = #rest + (is_open and is_exact and math.max(1, math.ceil(used / width)) or math.max(1, #starts))
  if shown then shown.before, shown.indent = count - #shown.rows, indent end
  if #rest == 0 then return ids, count end
  if not is_exact then
    set(0, { virt_lines = rest })
    return ids, count
  end
  local text = { { (" "):rep(-used % width) } }
  for index, chunks in ipairs(rest) do vim.list_extend(text, index < #rest and filled(chunks, width - indent) or chunks) end
  text = vim.tbl_filter(function(chunk) return chunk[1] ~= "" end, text)
  set(#line, { virt_text = text, virt_text_pos = "inline" })
  return ids, count
end

local function put_below(win, held, buf, row, lines, width)
  if width >= M.NARROW and M.hidden(buf, row + 1) then
    held.below[row] = lines
  else
    api.nvim_buf_set_extmark(buf, held.ns, row, 0, { virt_lines = lines })
  end
end

local function put_request(win, held, buf, row, lines, width)
  if width >= M.NARROW and (M.hidden(buf, row + 1) or M.hidden(buf, row + 2)) then
    held.below[row] = lines
  else
    hang(win, held, buf, row, lines, true, width, held.requests[row])
    redraw_rows(held, row, row + 1)
    if held.requests[row] then held.requests[row].inside, held.requests[row].follows = row, not wraps_exactly(win) and #lines or 0 end
  end
end

local function cover_marks(win, held, buf, mark, line, width)
  local ns = held.ns
  local row = mark[1]
  if mark.fill == false then
    api.nvim_buf_set_extmark(buf, ns, row, 0, { virt_text = mark.cover, virt_text_pos = "overlay", hl_mode = "combine" })
    return
  end
  local pieces, starts = grid.split(mark.cover, width), screen_starts(win, row, line, width)
  local background = mark.cover[#mark.cover][2]
  local extra = {}
  for index = 1, math.max(#pieces, #starts) do
    local chunks = pieces[index] or {}
    local missing = width - strap.width_of(chunks)
    if missing > 0 then chunks[#chunks + 1] = { (" "):rep(missing), chunks[1] and background or nil } end
    if starts[index] then
      api.nvim_buf_set_extmark(buf, ns, row, starts[index], { virt_text = chunks, virt_text_win_col = 0, hl_mode = "combine",
        strict = false })
    else
      extra[#extra + 1] = chunks
    end
  end
  if #extra > 0 then put_below(win, held, buf, row, extra, width) end
end

local function lay_marks(win, held, buf, mark, line, width)
  local ns = held.ns
  local row = mark[1]
  local starts, extra = screen_starts(win, row, line, width), {}
  for index = 1, math.max(#mark.lay, #starts) do
    local chunks = mark.lay[index] or vim.deepcopy(mark.gap)
    local missing = width - strap.width_of(chunks)
    if missing > 0 then chunks[#chunks + 1] = { (" "):rep(missing) } end
    if starts[index] then
      api.nvim_buf_set_extmark(buf, ns, row, starts[index], { virt_text = chunks, virt_text_win_col = 0, strict = false })
    else
      extra[#extra + 1] = chunks
    end
  end
  if mark.below then extra[#extra + 1] = mark.below end
  if #extra > 0 then put_below(win, held, buf, row, extra, width) end
  if mark.above then api.nvim_buf_set_extmark(buf, ns, row, 0, { virt_lines = { mark.above }, virt_lines_above = true }) end
end

local function two_lines(info, title, width, places)
  local pieces = grid.split(title, width)
  local last = pieces[2] or {}
  local from = strap.width_of(last)
  local tail = strap.tail(info, false, width - from - 1)
  local size = strap.width_of(tail)
  if #pieces > 2 or from + math.max(size, strap.least(info, false)) >= width then return nil end
  if #pieces == 1 then
    from = strap.width_of(pieces[1])
    vim.list_extend(pieces[1], strap.line(info, from, width - 1 - from, width, places))
    vim.list_extend(last, { { (" "):rep(width - 1 - size) } })
  else
    vim.list_extend(last, strap.line(info, from, width - 1 - from - size, width, places))
    if places.strap then places.strap.line = 1 end
  end
  return { pieces[1], vim.list_extend(last, tail) }
end

local function add_inline(buf, ns, held, row, col, opts)
  local key = row .. ":" .. col
  local known = held[key]
  if known then
    known.chunks = opts.right_gravity == false and vim.list_extend(vim.list_slice(opts.virt_text), known.chunks) or
      vim.list_extend(vim.list_slice(known.chunks), opts.virt_text)
  else
    known = { chunks = opts.virt_text }
    held[key] = known
  end
  local mark = { id = known.id, virt_text = known.chunks, virt_text_pos = "inline", strict = false }
  known.id = api.nvim_buf_set_extmark(buf, ns, row, col, mark)
end

local ABOVE_ROOM = 5000

local function set_over(held, buf, row, marks, ids)
  for index, mark in ipairs(marks) do
    local options = { id = ids[index], virt_text = mark[3], virt_text_win_col = mark[2], hl_mode = "combine", priority = ABOVE_ROOM }
    ids[index] = api.nvim_buf_set_extmark(buf, held.ns, row, mark[1], options)
  end
  return ids
end

local function lay_over(held, buf, row, info, over, laid)
  held.over[row] = { is_running = is_running(info), marks = over, ids = set_over(held, buf, row, laid, {}) }
end

local function lay_again(held, buf, row, info)
  local known = held.over[row]
  local marks = known and known.is_running and is_running(info) and known.marks()
  if not marks or #marks ~= #known.ids then return false end
  set_over(held, buf, row, marks, known.ids)
  return true
end

local function tail_over(info, col, at, chunks_of)
  local function over() return { { col, at, chunks_of() } } end
  local laid = over()
  return over, laid, (" "):rep(strap.width_of(laid[1][3]) + cinch.spare(info.now))
end

local function lay_word(win, held, buf, mark, line, width)
  local row, info = mark[1], mark.word
  local over, laid, room = tail_over(info, #line, 0, function() return word_line(info, width) end)
  local used = fn.virtcol({ row + 1, "$" }, false, win) - 1
  api.nvim_buf_set_extmark(buf, held.ns, row, #line, { virt_text = { { (" "):rep(-used % width) .. room } }, virt_text_pos = "inline" })
  lay_over(held, buf, row, info, over, laid)
end

local function text_rows(win, row)
  local height = api.nvim_win_text_height(win, { start_row = row, end_row = row })
  return height.all - height.fill
end

local function free_cells(win, buf, held, inline, row, col, width)
  local info = fn.getwininfo(win)[1]
  held.is_measured_early = held.is_measured_early or info.width - info.textoff ~= width
  add_inline(buf, held.ns, inline, row, col, { virt_text = {} })
  local known = inline[row .. ":" .. col]
  local function rows_with(count)
    local text = vim.list_extend(vim.list_slice(known.chunks), count > 0 and { { (" "):rep(count) } } or {})
    api.nvim_buf_set_extmark(buf, held.ns, row, col, { id = known.id, virt_text = text, virt_text_pos = "inline", strict = false })
    return text_rows(win, row)
  end
  local rows, free, too_many = rows_with(0), 0, width
  while too_many - free > 1 do
    local middle = math.floor((free + too_many) / 2)
    if rows_with(middle) > rows then too_many = middle else free = middle end
  end
  rows_with(0)
  return free
end

local function tail_mark(win, held, buf, mark, line, width, inline)
  local ns, info = held.ns, mark.info
  local rows = text_rows(win, mark[1])
  local free = vim.wo[win].wrap and free_cells(win, buf, held, inline, mark[1], #line, width)
  local second = rows == 2 and free == 0 and #line - 1 or #line
  local last_on_second = fn.virtcol({ mark[1] + 1, #line }, false, win) > width
  local function both()
    local places = strap.places(info, mark.title[1][1], mark.title[1][2])
    local lines = two_lines(info, vim.deepcopy(mark.title), width, places)
    held.places[mark[1]] = places
    for index, chunks in ipairs(lines or {}) do
      chunks[#chunks + 1] = { (" "):rep(width - strap.width_of(chunks)) }
      lines[index] = { index == 1 and 0 or second, 0, chunks }
    end
    return lines
  end
  local pair = vim.wo[win].wrap and last_on_second and rows <= 2 and both()
  if pair and rows == 1 then add_inline(buf, ns, inline, mark[1], #line, { virt_text = { { (" "):rep(free + 1) } } }) end
  if pair then return lay_over(held, buf, mark[1], info, both, pair) end
  local used = (free and width - free or fn.virtcol({ mark[1] + 1, "$" }, false, win) - 1) % width
  local least = strap.least(info, true)
  if least == 0 then return end
  local wraps = used > 0 and used + least > width
  if is_running(info) and wraps_exactly(win) then
    local over, laid, room = tail_over(info, #line, wraps and 0 or used, function()
      return strap.tail(info, true, (wraps and width or width - used) - cinch.spare(info.now))
    end)
    add_inline(buf, ns, inline, mark[1], #line, { virt_text = { { (" "):rep(wraps and width - used or 0) .. room } } })
    return lay_over(held, buf, mark[1], info, over, laid)
  end
  local chunks = strap.tail(info, true, wraps and width or width - used)
  if wraps then table.insert(chunks, 1, { (" "):rep(width - used) }) end
  add_inline(buf, ns, inline, mark[1], #line, { virt_text = chunks })
end

local FIRST_PRIORITY = 200

local function commit(win, buf, held, painter)
  local ns, inline, colors = held.ns, {}, {}
  for _, mark in ipairs(painter.marks) do
    if mark.lay then
      pcall(lay_marks, win, held, buf, mark, painter.lines[mark[1] + 1], painter.width)
    elseif mark.title then
      pcall(tail_mark, win, held, buf, mark, painter.lines[mark[1] + 1], painter.width, inline)
    elseif mark.cover then
      pcall(cover_marks, win, held, buf, mark, painter.lines[mark[1] + 1], painter.width)
    elseif mark.word then
      pcall(lay_word, win, held, buf, mark, painter.lines[mark[1] + 1], painter.width)
    elseif mark.over then
      pcall(lay_over, held, buf, mark[1], mark.info, mark.over, mark.laid)
    elseif mark.below then
      put_request(win, held, buf, mark[1], mark.below, painter.width)
    elseif mark[3].virt_text_pos == "inline" then
      pcall(add_inline, buf, ns, inline, mark[1], mark[2], mark[3])
    else
      if mark[3].hl_group then
        colors[mark[1]] = (colors[mark[1]] or FIRST_PRIORITY) + 1
        mark[3].priority = colors[mark[1]]
      end
      mark[3].strict = false
      pcall(api.nvim_buf_set_extmark, buf, ns, mark[1], mark[2], mark[3])
    end
  end
end

local function visible_rows(win, state, opened)
  local total, height = #state.outline.lines, api.nvim_win_get_height(win)
  local view = fn.getwininfo(win)[1]
  local rows, hidden, sources = {}, {}, {}
  local function hidden_at(row)
    local heading = parse.at(state.outline, row)
    if heading and heading.row == row then return nil end
    local part = section_of(state, heading, row, row)
    part.hidden = part.hidden or hidden_nodes(state, part)
    for _, range in ipairs(part.hidden) do
      if row >= range[1] and row < range[2] then return range, opened ~= nil and opened >= range[1] and opened < range[2] end
    end
  end
  local function walk(row, step, count)
    while count > 0 and row >= 0 and row < total do
      local range, is_open = hidden_at(row)
      if range and not hidden_at(range[1] - 1) then sources[range[1] - 1] = true end
      local owner = range and parse.at(state.outline, range[1])
      if owner and owner.row == range[1] - 2 then sources[owner.row] = true end
      if range and not is_open then
        hidden[range[1]] = range
        row = step > 0 and range[2] or range[1] - 1
      else
        local closed = fn.foldclosed(row + 1)
        rows[#rows + 1] = closed == -1 and row or closed - 1
        if closed ~= -1 then row = step > 0 and fn.foldclosedend(row + 1) - 1 or closed - 1 end
        count, row = count - 1, row + step
      end
    end
  end
  api.nvim_win_call(win, function()
    walk(view.topline - 1, 1, height + MARGIN)
    walk(view.topline - 2, -1, MARGIN)
  end)
  for _, row in ipairs(rows) do sources[row] = nil end
  vim.list_extend(rows, vim.tbl_keys(sources))
  table.sort(rows)
  return rows, hidden
end

screen.watch(function(visit)
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local held = windows[win]
    if held and api.nvim_win_get_buf(win) == held.buf then
      for _, request in pairs(held.requests) do visit(win, request) end
    end
  end
end)

local function namespace(win, buf)
  local held = windows[win]
  if held and held.buf == buf then return held end
  if held then
    if api.nvim_buf_is_valid(held.buf) then api.nvim_buf_clear_namespace(held.buf, held.ns, 0, -1) end
  end
  local ns = held and held.ns or api.nvim_create_namespace("straps-org:" .. win)
  api.nvim__ns_set(ns, { wins = { win } })
  windows[win] = { ns = ns, buf = buf, drawn = {}, hidden = {}, below = {}, tails = {}, edges = {}, requests = {},
    touched = {}, over = {}, late = {}, places = {} }
  return windows[win]
end

local function erase(held, buf, first, stop)
  api.nvim_buf_clear_namespace(buf, held.ns, first, stop)
  for row = first, stop - 1 do
    held.drawn[row], held.hidden[row], held.requests[row], held.below[row], held.over[row] = nil, nil, nil, nil, nil
    held.late[row], held.places[row] = nil, nil
  end
  for range, tail in pairs(held.tails) do if tail.row >= first and tail.row < stop then held.tails[range] = nil end end
end

local function plain_rows(win, buf)
  if api.nvim_get_current_win() ~= win or not api.nvim_get_mode().mode:find("^[iR]") then return nil end
  return api.nvim_win_get_buf(win) == buf and api.nvim_win_get_cursor(win)[1] - 1 or nil
end

local function fold_state(row) return fn.foldclosed(row + 1) == row + 1 and "closed" or "open" end

local function paint(win, buf, held, state, rows, width, editing)
  local groups = {}
  for _, row in ipairs(rows) do
    local fold = api.nvim_win_call(win, function() return fold_state(row) end)
    if held.drawn[row] and held.drawn[row] ~= fold then erase(held, buf, row, row + 1) end
    if not held.drawn[row] then
      local heading = parse.at(state.outline, row)
      local group = groups[#groups]
      if not group or group.heading ~= heading then
        group = { heading = heading, rows = {} }
        groups[#groups + 1] = group
      end
      table.insert(group.rows, row)
      held.drawn[row] = fold
    end
  end
  local function later()
    if held.waiting then return end
    held.waiting = true
    vim.defer_fn(function()
      held.waiting = nil
      if not api.nvim_win_is_valid(win) or windows[win] ~= held or buffers[buf] ~= state then return end
      state.settled = true
      M.reset(win)
      M.refresh(win)
    end, 120)
  end
  for _, group in ipairs(groups) do
    local heading, wanted, plain = group.heading, {}, {}
    for _, row in ipairs(group.rows) do wanted[row] = true end
    if editing then plain[editing] = true end
    if width < M.NARROW then plain = wanted end
    local painter = setmetatable({ win = win, buf = buf, drawn = held.drawn, cell = held.cell, edges = held.edges, requests = held.requests,
      places = held.places,
      state = state, lines = state.outline.lines,
      wanted = wanted, plain = plain, width = width, marks = {}, heading = heading,
      first = group.rows[1], last = group.rows[#group.rows], later = not state.settled and later or nil,
      section_end = (heading or state.outline.preamble).section_end }, Painter)
    if heading and wanted[heading.row] then guarded(painter, "heading", heading_line, heading) end
    if not heading or painter.last > heading.row then
      guarded(painter, "section", function()
        local part = section_of(state, heading, math.max(painter.first, heading and heading.row + 1 or 0), painter.last)
        painter.section = part.section
        unclosed_panel(painter)
        draw_nodes(painter, part.section.elements, part.base, 1)
      end)
    end
    commit(win, buf, held, painter)
  end
end

function M.touch(buf, id)
  local state = buffers[buf]
  if not state or id == nil or id and #address.holders(state.outline, id) == 0 then return false end
  for _, info in pairs(state.facts) do if info.id == id then info.now = nil end end
  for _, held in pairs(windows) do if held.buf == buf then held.touched[id] = true end end
  return true
end

local function note_touched(win, held, state)
  if next(held.touched) == nil then return end
  local touched = held.touched
  held.touched = {}
  for id in pairs(mend.any() and touched or {}) do
    for _, heading in ipairs(address.holders(state.outline, id)) do
      if heading.parent and held.drawn[heading.parent.row] then held.late[heading.parent.row] = true end
    end
  end
  for row in pairs(held.drawn) do
    local heading = parse.at(state.outline, row)
    if heading and heading.row == row and touched[facts_of(state, heading).id or false] then
      held.late[row] = true
      redraw_rows(held, row, heading.subtree_end)
    end
  end
  if vim.tbl_contains(vim.tbl_values(held.drawn), "closed") then api.nvim__redraw({ win = win, valid = false }) end
end

local function renew_late(win, buf, held, state, rows)
  for _, row in ipairs(next(held.late) and rows or {}) do
    if held.late[row] then
      held.late[row] = nil
      local heading = parse.at(state.outline, row)
      local info = facts_of(state, heading).look_again(function() return M.path(state) end)
      if lay_again(held, buf, row, info) then
        M.keep_time(info, win)
      else
        erase(held, buf, row, row + 1)
      end
    end
  end
end

local running, timer, timer_at = {}, nil, 0

local function stop_timer()
  if not timer then return end
  timer:stop()
  timer:close()
  timer = nil
end

function M.wait_for(seconds)
  if not seconds then return M.MINUTE end
  return seconds < 60 and M.FIRST_STEP or math.min(M.MINUTE, (60 - seconds % 60) * 1000)
end

local function is_in_tab(win) return api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage() end

function M.next_step()
  stop_timer()
  local ids, is_changed = running, false
  running = {}
  for win, held in pairs(windows) do
    for id in pairs(ids) do M.touch(held.buf, id) end
    if next(held.touched) ~= nil and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == held.buf and is_in_tab(win) then
      M.refresh(win)
      is_changed = true
    end
  end
  if is_changed and not api.nvim_get_mode().mode:find("^r") then vim.cmd("redraw") end
end

function M.keep_time(info, win)
  local phase = info.now.phase
  if phase == "copy" or not info.id then return end
  if phase == "running" and not is_in_tab(win) then
    windows[win].touched[info.id] = true
    return
  end
  running[info.id] = phase == "running" or nil
  if not next(running) then return stop_timer() end
  if phase ~= "running" then return end
  local wait = math.floor(M.wait_for(info.now.seconds))
  local at = vim.uv.hrtime() / 1e6 + wait
  if timer and timer_at <= at then return end
  stop_timer()
  local own = vim.uv.new_timer()
  timer, timer_at = own, at
  own:start(wait, 0, vim.schedule_wrap(function() if timer == own then M.next_step() end end))
end

function M.keeps_time() return timer ~= nil end

function M.last_row(win, buf, top)
  local state, held = parsed(buf), windows[win]
  local row = top.subtree_end - 1
  if held and (held.width or M.NARROW) < M.NARROW then return row end
  if held and held.opened and row >= held.opened[1] and row < held.opened[2] then return row end
  state.last_rows = state.last_rows or {}
  local last = state.last_rows[top.index]
  if not last then
    last = row
    local first, stop = M.hidden(buf, last)
    last = { row = last, tails = {} }
    while first do
      last.row, last.tails[#last.tails + 1] = first - 1, { first, stop - 1 }
      first, stop = M.hidden(buf, last.row)
    end
    state.last_rows[top.index] = last
  end
  for _, tail in ipairs(held and last.tails or {}) do if held.tails[tail[1]] then return tail[2] end end
  return last.row
end

function M.rows_inside(win, row)
  for _, tail in pairs(windows[win] and windows[win].tails or {}) do if tail.row == row then return tail.count end end
end

function M.check_row(win, row)
  local held = windows[win]
  if not held or held.looking or held.drawn[row] == fold_state(row) then return end
  held.looking = true
  vim.schedule(function()
    held.looking = nil
    if windows[win] == held and api.nvim_win_is_valid(win) then M.refresh(win) end
  end)
end

function M.reset(win)
  local held = windows[win]
  if not held then return end
  if api.nvim_buf_is_valid(held.buf) then api.nvim_buf_clear_namespace(held.buf, held.ns, 0, -1) end
  held.drawn, held.hidden, held.below, held.tails, held.edges, held.requests, held.over = {}, {}, {}, {}, {}, {}, {}
  held.late, held.places, held.is_measured_early = {}, {}, nil
end

function M.width(win)
  win = win == 0 and api.nvim_get_current_win() or win
  local info, held = fn.getwininfo(win)[1], windows[win]
  local is_own = held and held.buf == info.bufnr and vim.wo[win].statuscolumn:find("straps-org", 1, true)
  return info.width - (is_own and held.rail or info.textoff)
end

function M.check_width(win)
  local held = windows[win]
  if held then held.rail = fn.getwininfo(win)[1].textoff end
  if not held or held.checking or held.width == M.width(win) and not held.is_measured_early then return end
  held.checking = true
  vim.schedule(function()
    held.checking = nil
    if windows[win] ~= held or not api.nvim_win_is_valid(win) then return end
    if held.is_measured_early then M.reset(win) end
    M.refresh(win)
    api.nvim__redraw({ win = win, valid = false })
  end)
end

local function is_folded_away(win, heading_row, drawer_row)
  return api.nvim_win_call(win, function() return fn.foldclosed(heading_row + 1) ~= -1 and fn.foldclosed(drawer_row + 1) == -1 end)
end

local function hide_drawers(win, held, buf, state, hidden, width)
  local ranges = vim.tbl_extend("force", {}, hidden)
  for first, tail in pairs(held.tails) do ranges[first] = ranges[first] or { first, tail.row + 1 } end
  if held.opened then ranges[held.opened[1]] = held.opened end
  for first, range in pairs(ranges) do
    local heading = parse.at(state.outline, first)
    local above, request_row = held.below[first - 1], heading and heading.row == first - 2 and first - 2 or first - 1
    local request, is_open, tail = held.below[request_row], range == held.opened, held.tails[first]
    if request and is_folded_away(win, request_row, first) then above, request = above ~= request and above or nil, nil end
    local is_old = tail and (tail.above ~= above or tail.request ~= request or tail.is_open ~= is_open)
    if is_old then
      for _, id in ipairs(tail.ids) do api.nvim_buf_del_extmark(buf, held.ns, id) end
      tail, held.tails[first] = nil, nil
    end
    local is_new = (above or request) and not tail
    if is_new then
      local lines, row = vim.list_slice(above or {}), range[2] - 1
      if request ~= above then vim.list_extend(lines, request or {}) end
      local shown = request and held.requests[request_row]
      local ids, count = hang(win, held, buf, row, lines, is_open, width, shown)
      held.tails[first] = { row = row, above = above, request = request, is_open = is_open, count = count, ids = ids }
      if shown then shown.inside, shown.follows = row, not wraps_exactly(win) and #lines or 0 end
    end
    local last = range[2] - ((above or request) and 2 or 1)
    local known = held.hidden[first]
    if not is_open and (not known or known.last ~= last) then
      local options = { id = known and known.id, end_row = last, conceal_lines = "", strict = false }
      held.hidden[first] = { last = last, id = api.nvim_buf_set_extmark(buf, held.ns, first, 0, options) }
    end
    if is_old or is_new then redraw_rows(held, range[2] - 1, range[2]) end
  end
end

local function is_top_row(win, topline, row)
  if row < topline - 1 then return false end
  return row == topline - 1 or api.nvim_win_text_height(win, { start_row = topline - 1, start_vcol = 0, end_row = row - 1 }).all == 0
end

local MISSING, missing = api.nvim_create_namespace("straps-org:missing"), nil

local function missing_rows(win, held)
  if next(held.requests) == nil then return end
  local view, width = api.nvim_win_call(win, fn.winsaveview), M.width(win)
  if view.skipcol == 0 then return end
  for _, request in pairs(held.requests) do
    local count = math.floor(view.skipcol / width) - (request.before or 0) + 1
    if count > 0 and request.inside and request.follows == 0 and is_top_row(win, view.topline, request.inside) then
      local text = ("│ … %d %s above"):format(count, count == 1 and "row of the request is" or "rows of the request are")
      local notice = { cinch.clipped(text, width - request.indent), "StrapsOrgSoon" }
      return { row = request.inside, chunks = filled({ { (" "):rep(request.indent) }, notice }, width) }
    end
  end
end

api.nvim_set_decoration_provider(MISSING, {
  on_win = function(_, win, buf)
    local held = windows[win]
    missing = held and held.buf == buf and missing_rows(win, held) or nil
    return missing ~= nil
  end,
  on_line = function(_, win, buf, row)
    if row ~= missing.row then return end
    missing = missing_rows(win, windows[win]) or {}
    if row ~= missing.row then return end
    api.nvim_buf_set_extmark(buf, MISSING, row, 0, { ephemeral = true, virt_text = missing.chunks, virt_text_win_col = 0,
      priority = ABOVE_ROOM + 1 })
  end,
})

function M.refresh(win)
  win = win == 0 and api.nvim_get_current_win() or win
  local buf = api.nvim_win_get_buf(win)
  local state, held = parsed(buf), namespace(win, buf)
  local width = M.width(win)
  tabstop = chars.tab_stops(buf)
  local wo = vim.wo[win]
  local shape = ("%d %s %s %s %s %s %s %s"):format(width, vim.inspect(tabstop), wo.wrap, wo.linebreak, wo.breakindent, wo.showbreak,
    wo.breakindentopt, wo.list and wo.listchars)
  if held.version ~= state.version or held.shape ~= shape then
    M.reset(win)
    held.version, held.shape, held.width, held.editing = state.version, shape, width, nil
  end
  note_touched(win, held, state)
  local editing, cursor = plain_rows(win, buf), api.nvim_win_get_cursor(win)[1] - 1
  if held.editing ~= editing then
    for _, row in pairs({ held.editing or false, editing or false }) do if row then erase(held, buf, row, row + 1) end end
    held.editing = editing
  end
  local first, stop = M.hidden(buf, cursor)
  if first and not (held.opened and held.opened[1] == first) then erase(held, buf, first, stop) end
  held.opened = first and { first, stop } or nil
  local cell = nil
  local layout, top = nil, nil
  if api.nvim_get_current_win() == win and not editing then layout, top = M.grid(buf, cursor, width) end
  if layout and layout.model.rows[cursor - top + 1] then
    cell = { row = cursor, column = M.column(win, layout, cursor - top + 1, cursor, api.nvim_win_get_cursor(win)[2]) }
  end
  if not vim.deep_equal(cell, held.cell) then
    for _, each in pairs({ held.cell or false, cell or false }) do if each then erase(held, buf, each.row, each.row + 1) end end
    held.cell = cell
  end
  local rows, hidden = visible_rows(win, state, first and cursor or nil)
  renew_late(win, buf, held, state, rows)
  paint(win, buf, held, state, rows, width, editing)
  if width >= M.NARROW then hide_drawers(win, held, buf, state, hidden, width) end
  local range = held.redraw
  held.redraw = nil
  if range then api.nvim__redraw({ win = win, range = range, valid = false }) end
end

function M.forget_window(win)
  local held = windows[win]
  windows[win], columns_held[win] = nil, nil
  if held and api.nvim_buf_is_valid(held.buf) then api.nvim_buf_clear_namespace(held.buf, held.ns, 0, -1) end
end

function M.forget_buffer(buf) buffers[buf] = nil end

function M.problems(buf) return parsed(buf).problems end

function M.edge(win, row) return windows[win] ~= nil and windows[win].edges[row] == true end

function M.places(win)
  local held = windows[win]
  return held and held.buf == api.nvim_win_get_buf(win) and held.places or {}
end

function M.namespace(win) return windows[win] and windows[win].ns end

return M
