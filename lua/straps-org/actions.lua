local address = require("straps-org.address")
local again = require("straps-org.again")
local calendar = require("straps-org.calendar")
local date = require("straps-org.date")
local draw = require("straps-org.draw")
local edit = require("straps-org.edit")
local grid = require("straps-org.grid")
local index = require("straps-org.index")
local marks = require("straps-org.marks")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local structure = require("straps-org.structure")
local tables = require("straps-org.table")
local when = require("straps-org.when")

local M = {}
local api, fn = vim.api, vim.fn

M.list, M.by_name = {}, {}

local function define(name, keys, about, run, counted)
  local action = { name = name, keys = keys, about = about, run = run, counted = counted }
  M.list[#M.list + 1], M.by_name[name] = action, action
end

local function say(message, level) messages.answer("Org: " .. message, level) end
local function show(message, level) messages.show("Org: " .. message, level) end

local Stop = {}
local function stop(message) error(setmetatable({ message = message }, Stop), 0) end

function M.write_register(name, value, kind)
  local missing = (name == "+" or name == "*") and fn.has("clipboard") == 0
  if not missing and pcall(fn.setreg, name, value, kind or "c") then return end
  stop(("the register %s cannot be written, so nothing was changed"):format(name))
end

local function item_at(state, heading, row)
  if not state.outline.lines[row + 1]:find("%S") then return nil end
  local rows = structure.body_rows(state.outline, heading)
  local line
  for index, body_row in ipairs(rows) do if body_row == row then line = index end end
  if not line then return nil end
  local found
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if row >= node.row and row < node.end_row then
        if node.type == "item" then found = node end
        visit(node.children)
      end
    end
  end
  visit(parse.section(state.outline, heading).elements)
  if not found then return nil end
  for index, body_row in ipairs(rows) do if body_row == found.row then return found, index end end
end

local Context = {}

function Context.__index(ctx, key)
  if key ~= "item" and key ~= "item_line" or rawget(ctx, "looked") then return nil end
  ctx.looked = true
  if not ctx.on_heading then ctx.item, ctx.item_line = item_at(ctx.state, ctx.heading, ctx.row) end
  return rawget(ctx, key)
end

local function context()
  local buf = api.nvim_get_current_buf()
  local state = draw.parsed(buf)
  local cursor = api.nvim_win_get_cursor(0)
  local ctx = { buf = buf, win = api.nvim_get_current_win(), state = state, row = cursor[1] - 1, col = cursor[2], count = vim.v.count1 }
  ctx.heading = parse.at(state.outline, ctx.row)
  ctx.on_heading = ctx.heading ~= nil and ctx.heading.row == ctx.row
  return setmetatable(ctx, Context)
end

M.context = context

local function need_heading(ctx) return ctx.heading or stop("the cursor is not in a heading") end

local function at(ctx, heading) return address.of(ctx.state.outline, heading) end

local function in_file(entry, place, heading)
  local state = { outline = entry.outline, settings = entry.settings }
  return setmetatable({ file = place.path, place = place, win = place.win, count = 1, state = state, row = heading.row, col = 0,
    heading = heading, on_heading = true }, Context)
end

local function at_place(place)
  local entry = index.get(place.path)
  if not entry then return nil, "the file is gone" end
  local ok, found = address.find(entry.outline, place.address)
  if not ok then return nil, "the heading changed meanwhile: " .. found.message end
  return in_file(entry, place, found)
end

local function at_row(ctx, row, col)
  local state = draw.parsed(ctx.buf)
  local heading = parse.at(state.outline, row)
  return setmetatable({ buf = ctx.buf, win = ctx.win, state = state, row = row, col = col or 0, count = 1, heading = heading,
    on_heading = heading ~= nil and heading.row == row }, Context)
end

local function own_property(ctx, name) return (parse.property(parse.properties(ctx.state.outline, ctx.heading), name)) end

local function planned(ctx, name)
  local found = parse.section(ctx.state.outline, ctx.heading).planning[name]
  return found and date.format(found) or ""
end

local function state_of(ctx) return ctx.heading.state or "" end
local function priority_of(ctx) return ctx.heading.priority or "" end

local function property_named(text)
  local word, content = text:match("^%s*(%S+)%s*(.-)%s*$")
  return word and word:gsub("^:", ""):gsub(":$", "") or "", content
end

local REPLACED = {
  next_state = state_of, previous_state = state_of, state = state_of,
  priority_up = priority_of, priority_down = priority_of, priority = priority_of,
  archive_tag = function(ctx) return vim.list_contains(ctx.heading.tags, "ARCHIVE") end,
  comment = function(ctx) return ctx.heading.commented == true end,
  deadline = function(ctx) return planned(ctx, "deadline") end,
  schedule = function(ctx) return planned(ctx, "scheduled") end,
  effort = function(ctx) return own_property(ctx, "EFFORT") or "" end,
  property = function(ctx, text)
    local name = property_named(text or "")
    return require("straps-org.property_question").written_lines(ctx, name)
  end,
}

local ADDS = { tags = true, note = true, date = true, refile = true, table_new = true, clock_out = true, clock_cancel = true,
  store_link = true, export_heading = true, agent_open = true, agent_stop = true,
  agent_allow = true, agent_deny = true }

local function changed_message(heading)
  local name = heading and ('the heading "%s"'):format(address.title(heading)) or "the text before the first heading"
  return name .. " changed meanwhile, so nothing was written"
end

local function buffer_of(path)
  local entry = index.get(path)
  local buf = entry and entry.buf
  return buf and api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_changedtick(buf) == entry.tick and buf or nil
end

local function hold(ctx)
  local outline, heading, buf = ctx.state.outline, ctx.heading, ctx.buf or ctx.file and buffer_of(ctx.file)
  local tick, mark = ctx.buf and api.nvim_buf_get_changedtick(ctx.buf), heading and marks.heading(buf, outline, heading)
  local held = {}

  function held.drop()
    if mark then mark.drop() end
  end

  local function present(name)
    if ctx.file then
      local entry = index.fresh(ctx.file)
      if not entry then return nil, "the file is gone" end
      local found, problem = mark.find(entry.outline, ADDS[name])
      if not found then return nil, problem end
      return in_file(entry, vim.tbl_extend("force", ctx.place, { address = address.of(entry.outline, found) }), found)
    end
    if not api.nvim_buf_is_loaded(ctx.buf) then return nil, "the buffer is gone" end
    if api.nvim_buf_get_changedtick(ctx.buf) == tick then return ctx end
    if not heading then return at_row(ctx, ctx.row, ctx.col) end
    local found, problem = mark.find(draw.parsed(ctx.buf).outline, ADDS[name])
    if not found then return nil, problem end
    return at_row(ctx, found.row)
  end

  function held.now(name, text, replaced)
    local now, problem = present(name)
    held.drop()
    replaced = replaced or REPLACED[name]
    if not now or not heading or not replaced or replaced(ctx, text) == replaced(now, text) then return now, problem end
    return nil, changed_message(heading)
  end

  return held
end

function M.hold_place(place)
  local ctx, problem = at_place(place)
  return ctx and hold(ctx) or { now = function() return nil, problem end, drop = function() end }
end

local function ask(ctx, name, options, answer, more)
  more = more or {}
  local held = hold(ctx)
  local input = more.input or vim.ui.input
  input(options, function(text)
    if not text then return held.drop() end
    local now, problem = held.now(name, text, more.replaced)
    if not now then return say(problem) end
    M.guard(answer, text, now)
  end)
end

local function ask_note(ctx, result)
  local first = result.results and result.results[1]
  if not first or not first.questions or #first.questions == 0 then return end
  local about, now, problem = "", nil, nil
  if ctx.file then
    if ctx.heading then about = (' of "%s"'):format(address.title(ctx.heading)) end
    now, problem = at_place(vim.tbl_extend("force", ctx.place, { address = first.address }))
  else
    local ok, heading = address.find(draw.parsed(ctx.buf).outline, first.address)
    if ok then now = at_row(ctx, heading and heading.row or 0) else problem = heading.message end
  end
  if not now then return say(problem) end
  ask(now, "note", { prompt = ("Note for the log%s (empty for none): "):format(about) }, function(text, later)
    if text:find("%S") then M.apply(later, { { op = "note", at = at(later, later.heading), text = text } }) end
  end)
end

local function with_revisions(file, operation)
  local entry = index.get(file)
  if not entry then stop("the file is gone") end
  local ok, heading = address.find(entry.outline, operation.at)
  if not ok then stop("the heading changed meanwhile: " .. heading.message) end
  return vim.tbl_extend("force", operation, { revisions = address.revisions(entry.outline, heading) })
end

local function request(ctx, more, after)
  if ctx.file then
    more = vim.tbl_map(function(value)
      return value.op and with_revisions(ctx.file, value) or vim.tbl_map(function(each) return with_revisions(ctx.file, each) end, value)
    end, more)
  end
  local file = ctx.file or api.nvim_buf_get_name(ctx.buf)
  if file == "" then stop("save the buffer to a file first") end
  local out
  local function permit(path, reason, done)
    done(fn.confirm(("%s is protected (%s). Edit it?"):format(path, reason), "&Yes\n&No", 2) == 1)
  end
  local origin = ctx.file and "agenda" or "buffer"
  edit.apply(vim.tbl_extend("force", { actor = { kind = "user" }, origin = origin, file = file, permit = permit }, more), function(result)
    out = result
    if not result.ok then
      if ctx.place and ctx.place.refused then ctx.place.refused(result) end
      return say(result.message or result.reason)
    end
    if result.message then say(result.message) end
    if ctx.file then
      if ctx.place.after then ctx.place.after(result) end
    elseif api.nvim_win_is_valid(ctx.win) then
      draw.refresh(ctx.win)
    end
    if after then after(result) end
    ask_note(ctx, result)
  end)
  return out
end

function M.apply(ctx, operations, after) return request(ctx, { operations = operations }, after) end

local function go(ctx, row, col)
  if not api.nvim_win_is_valid(ctx.win) or api.nvim_win_get_buf(ctx.win) ~= ctx.buf then return end
  local last = api.nvim_buf_line_count(ctx.buf)
  api.nvim_win_set_cursor(ctx.win, { math.max(1, math.min(last, row + 1)), col or 0 })
  draw.refresh(ctx.win)
end

local function go_to_result(ctx, column)
  return function(result)
    local first = result.results and result.results[1]
    if first and first.line then go(ctx, first.line - 1, column and column(first.line - 1)) end
  end
end

local function title_column(ctx)
  return function(row)
    local heading = parse.at(draw.parsed(ctx.buf).outline, row)
    return heading and heading.columns.title[1] or 0
  end
end

local function set(ctx, fields, after)
  local heading = need_heading(ctx)
  M.apply(ctx, { vim.tbl_extend("force", { op = "set", at = at(ctx, heading) }, fields) }, after)
end

local function sequence_step(ctx, by)
  local heading, settings = need_heading(ctx), ctx.state.settings
  local current = heading.state and settings.states[heading.state]
  if not current then
    local sequence = settings.sequences[1]
    return sequence[by > 0 and 1 or #sequence].name
  end
  local following = current.sequence[current.index + by]
  return following and following.name or false
end

function M.set_state(ctx, state) set(ctx, { state = state }) end

define("next_state", { "t" }, "next state", function(ctx) M.set_state(ctx, sequence_step(ctx, 1)) end, true)
define("previous_state", { "T" }, "previous state", function(ctx) M.set_state(ctx, sequence_step(ctx, -1)) end, true)
define("state", { "s" }, "choose a state", function(ctx, name)
  need_heading(ctx)
  if name then return M.set_state(ctx, name ~= "none" and name or false) end
  local names, keys = { "none" }, {}
  for _, sequence in ipairs(ctx.state.settings.sequences) do
    for _, state in ipairs(sequence) do
      names[#names + 1] = state.name
      keys[state.name] = state.key
    end
  end
  local function shown(each) return keys[each] and ("%s (%s)"):format(each, keys[each]) or each end
  ask(ctx, "state", { prompt = "State", format_item = shown },
    function(chosen, now) M.set_state(now, chosen ~= "none" and chosen or false) end,
    { input = function(options, done) vim.ui.select(names, options, done) end })
end)

local function rank(priority) return tonumber(priority) or priority:upper():byte() end
local function written(value, like) return tonumber(like) and tostring(value) or string.char(value) end

local function priority_step(ctx, by)
  local heading, limits = need_heading(ctx), ctx.state.settings.priorities
  local highest, lowest = rank(limits.highest), rank(limits.lowest)
  local now = heading.priority and rank(heading.priority)
  local target = now and now - by or rank(limits.default)
  if target < highest or target > lowest then return set(ctx, { priority = false }) end
  set(ctx, { priority = written(target, limits.highest) })
end

define("priority_up", { "+" }, "raise the priority", function(ctx) priority_step(ctx, 1) end, true)
define("priority_down", { "-" }, "lower the priority", function(ctx) priority_step(ctx, -1) end, true)
define("priority", { "," }, "set the priority", function(ctx, value)
  need_heading(ctx)
  local function use(text, now) set(now, { priority = text:find("%S") and vim.trim(text):upper() or false }) end
  if value then return use(value, ctx) end
  local limits = ctx.state.settings.priorities
  local prompt = ("Priority %s to %s, empty for none: "):format(limits.highest, limits.lowest)
  ask(ctx, "priority", { prompt = prompt, default = ctx.heading.priority }, use)
end)

define("tags", { "g" }, "set the tags", function(ctx, value)
  local heading = need_heading(ctx)
  local function use(text, now)
    local tags = {}
    for tag in text:gmatch("[^:%s]+") do tags[#tags + 1] = tag end
    for _, tag in ipairs(now.heading.tags) do
      if not vim.tbl_contains(heading.tags, tag) and not vim.tbl_contains(tags, tag) then tags[#tags + 1] = tag end
    end
    set(now, { tags = tags })
  end
  if value then return use(value, ctx) end
  ask(ctx, "tags", { prompt = "Tags: ", default = table.concat(heading.tags, " "),
    completion = "customlist,v:lua.require'straps-org.actions'.complete_tags" }, use)
end)

function M.complete_tags(lead)
  local seen, out, outlines = {}, {}, {}
  if vim.bo.filetype == "org" then
    outlines[1] = draw.parsed(api.nvim_get_current_buf()).outline
  else
    for _, entry in ipairs(index.entries("files")) do outlines[#outlines + 1] = entry.outline end
  end
  local before, word = lead:match("^(.-)([^%s:]*)$")
  local function add(tag)
    if not seen[tag] and vim.startswith(tag, word) then seen[tag], out[#out + 1] = true, before .. tag end
  end
  for _, outline in ipairs(outlines) do
    for _, tag in ipairs(outline.settings.tags) do add(tag.name) end
    for _, heading in ipairs(outline.headings) do for _, tag in ipairs(heading.tags) do add(tag) end end
  end
  table.sort(out)
  return out
end

local function toggle_tag(ctx, tag)
  local tags = vim.list_slice(need_heading(ctx).tags)
  local index = vim.iter(ipairs(tags)):find(function(_, each) return each == tag end)
  if index then table.remove(tags, index) else tags[#tags + 1] = tag end
  set(ctx, { tags = tags })
end

define("archive_tag", { "A" }, "toggle the ARCHIVE tag", function(ctx) toggle_tag(ctx, "ARCHIVE") end)
define("comment", { ";" }, "toggle COMMENT", function(ctx) set(ctx, { commented = not need_heading(ctx).commented }) end)

local function today()
  local now = os.date("*t")
  return { year = now.year, month = now.month, day = now.day }
end

local function keep_details(found, old) return when.keep(found, old) end

local function ask_date(ctx, name, value, keep)
  need_heading(ctx)
  local function present(now) return parse.section(now.state.outline, now.heading).planning[name] end
  local current = present(ctx)
  local shown = current and date.format(current):gsub("[<>]", "") or ""
  local function use(text, now)
    if not value and text == shown then return end
    local is_changed = planned(ctx, name) ~= planned(now, name)
    local function need_same() if is_changed then stop("the date changed meanwhile, so nothing was written") end end
    if not text:find("%S") or value and vim.trim(text) == "none" then
      need_same()
      return set(now, { planning = { [name] = false } })
    end
    local found, problem = when.read(text, today(), present(now))
    if not found then return say(problem) end
    if vim.deep_equal(found, (when.read(text, today()))) then need_same() end
    set(now, { planning = { [name] = keep and keep_details(found, present(now)) or found } })
  end
  if value then return use(value, ctx) end
  ask(ctx, "date", { prompt = name == "deadline" and "Due" or "Starts", default = shown, base = current }, use, { input = calendar.ask })
end

define("deadline", { "d" }, "set the deadline", function(ctx, value, keep) ask_date(ctx, "deadline", value, keep) end)
define("schedule", { "S" }, "set the start date", function(ctx, value, keep) ask_date(ctx, "scheduled", value, keep) end)

define("property", { "p" }, "set a property", function(ctx, value)
  need_heading(ctx)
  local function use(text, now)
    if not text:find("%S") then return end
    local name, content = property_named(text)
    if name == "" then return say("write the property as NAME value") end
    set(now, { properties = { { name = name, value = content ~= "" and content or false } } })
  end
  if value then return use(value, ctx) end
  local tools = { say = say, ask = ask, set = set, need_heading = need_heading, property_named = property_named,
    changed_message = changed_message }
  require("straps-org.property_question").ask(tools, ctx, own_property)
end)

define("note", { "n" }, "add a note", function(ctx, value)
  need_heading(ctx)
  local function use(text, now)
    if text:find("%S") then M.apply(now, { { op = "note", at = at(now, now.heading), text = text } }) end
  end
  if value then return use(value, ctx) end
  ask(ctx, "note", { prompt = "Note: " }, use)
end)

local function toggle_box(ctx)
  if not ctx.item or not ctx.item.checkbox then return false end
  local value = ctx.item.checkbox == "on" and "off" or "on"
  M.apply(ctx, { { op = "box", at = at(ctx, ctx.heading), line = ctx.item_line, value = value } })
  return true
end

define("checkbox", { "x" }, "toggle the check box", function(ctx)
  if toggle_box(ctx) then return end
  if not ctx.item then stop("the cursor is not in a list item") end
  M.apply(ctx, { { op = "box", at = at(ctx, ctx.heading), line = ctx.item_line, value = "off" } })
end)

local function shift(ctx, delta, whole)
  if ctx.item and not ctx.on_heading then
    return M.apply(ctx, { { op = "item_shift", at = at(ctx, ctx.heading), line = ctx.item_line, right = delta > 0 } })
  end
  M.apply(ctx, { { op = "shift", at = at(ctx, need_heading(ctx)), delta = delta, whole = whole } })
end

define("promote", { "h" }, "raise the level with everything below", function(ctx) shift(ctx, -1, true) end, true)
define("demote", { "l" }, "lower the level with everything below", function(ctx) shift(ctx, 1, true) end, true)
define("promote_heading", { "H" }, "raise the level of the heading only", function(ctx) shift(ctx, -1, false) end, true)
define("demote_heading", { "L" }, "lower the level of the heading only", function(ctx) shift(ctx, 1, false) end, true)

local function siblings(ctx, heading)
  if heading.parent then return heading.parent.children end
  return vim.tbl_filter(function(each) return each.parent == nil end, ctx.state.outline.headings)
end

local function neighbour(ctx, heading, by)
  local list = siblings(ctx, heading)
  for index, each in ipairs(list) do if each == heading then return list[index + by] end end
end

local function path_to(nodes, wanted)
  for index, node in ipairs(nodes or {}) do
    if node.type == "item" and node.row == wanted.row then return { index } end
    local inside = path_to(node.children, wanted)
    if inside then return { index, unpack(inside) } end
  end
end

local function node_at(nodes, path)
  local node
  for _, index in ipairs(path) do
    node = (nodes or {})[index]
    nodes = node and node.children
  end
  return node
end

local function elements(state, row) return parse.section(state.outline, parse.at(state.outline, row)).elements end

local function move(ctx, by)
  if ctx.item and not ctx.on_heading then
    local offset, path = ctx.row - ctx.item.row, path_to(elements(ctx.state, ctx.row), ctx.item)
    return M.apply(ctx, { { op = "item_move", at = at(ctx, ctx.heading), line = ctx.item_line, down = by > 0 } }, function()
      path[#path] = path[#path] + by
      local moved = node_at(elements(draw.parsed(ctx.buf), ctx.heading and ctx.heading.row or 0), path)
      if moved then go(ctx, moved.row + offset, ctx.col) end
    end)
  end
  local heading = need_heading(ctx)
  local target = neighbour(ctx, heading, by)
  if not target then stop(by > 0 and "this is the last heading here" or "this is the first heading here") end
  local column, closed = ctx.on_heading and ctx.col or nil, fn.foldclosed(heading.row + 1) == heading.row + 1
  local arrive = go_to_result(ctx, function(row) return column or title_column(ctx)(row) end)
  M.apply(ctx, { { op = "move", at = at(ctx, heading), to = at(ctx, target), place = by > 0 and "after" or "before" } },
    function(result)
      arrive(result)
      if closed then vim.schedule(function() if api.nvim_get_current_win() == ctx.win then vim.cmd("silent! foldclose") end end) end
    end)
end

define("move_down", { "j" }, "move the heading, item or row down", function(ctx)
  if not M.table_move(ctx, "row", 1) then move(ctx, 1) end
end, true)
define("move_up", { "k" }, "move the heading, item or row up", function(ctx)
  if not M.table_move(ctx, "row", -1) then move(ctx, -1) end
end, true)

local function type_title(ctx)
  return function(result)
    local row = result.results[1].line - 1
    go(ctx, row, #api.nvim_buf_get_lines(ctx.buf, row, row + 1, true)[1])
    vim.cmd("startinsert!")
  end
end

local function insert_heading(ctx, place, state)
  local heading = ctx.heading
  local word = state and ctx.state.settings.sequences[1][1].name .. " " or ""
  local target = heading and at(ctx, heading) or { preamble = true }
  M.apply(ctx, { { op = "insert", at = target, place = heading and place or "first", lines = { "* " .. word } } }, type_title(ctx))
end

define("insert_heading", { "ih" }, "new heading after this one", function(ctx) insert_heading(ctx, "after") end)
define("insert_task", { "it" }, "new task after this one", function(ctx) insert_heading(ctx, "after", true) end)
define("insert_child", { "ic" }, "new heading inside this one", function(ctx) insert_heading(ctx, "last") end)
define("insert_above", { "iH" }, "new heading before this one", function(ctx) insert_heading(ctx, "before") end)

local function insert_item(ctx)
  M.apply(ctx, { { op = "item_insert", at = at(ctx, ctx.heading), line = ctx.item_line, place = "after", text = "" } }, function()
    local state = draw.parsed(ctx.buf)
    local row = ctx.item.end_row
    while state.outline.lines[row + 1] and not state.outline.lines[row + 1]:find("%S") do row = row + 1 end
    go(ctx, row, #(state.outline.lines[row + 1] or ""))
    vim.cmd("startinsert!")
  end)
end

define("add", { "<CR>" }, "add a heading, item or row like this one", function(ctx)
  if M.table_add(ctx, 1) then return end
  if ctx.item then return insert_item(ctx) end
  insert_heading(ctx, "after", ctx.heading and ctx.heading.state ~= nil)
end)

define("cut", { "X" }, "cut the heading with everything below", function(ctx)
  local heading = need_heading(ctx)
  local lines = vim.list_slice(ctx.state.outline.lines, heading.row + 1, heading.subtree_end)
  M.write_register(vim.v.register, lines, "l")
  M.apply(ctx, { { op = "delete", at = at(ctx, heading) } }, function() go(ctx, heading.row) end)
end)
define("copy", { "y" }, "copy the heading with everything below", function(ctx)
  local heading = need_heading(ctx)
  M.write_register(vim.v.register, vim.list_slice(ctx.state.outline.lines, heading.row + 1, heading.subtree_end), "l")
  say(("copied %d lines"):format(heading.subtree_end - heading.row), vim.log.levels.INFO)
end)
define("paste", { "P" }, "paste a heading after this one", function(ctx)
  local lines = fn.getreg(vim.v.register, 1, true)
  if not lines[1] or not lines[1]:find("^%*+ ") then stop("the register does not hold a heading") end
  local copies, show = require("straps-org.copies"), go_to_result(ctx, title_column(ctx))
  local new, count = copies.renewed(lines)
  M.apply(ctx, { { op = "insert", at = ctx.heading and at(ctx, ctx.heading) or { preamble = true },
    place = ctx.heading and "after" or "first",
    lines = new } }, function(result)
    show(result)
    copies.tell(count)
  end)
end)

define("agenda", { "a" }, "agenda and searches", function() require("straps-org.agenda").choose() end)
define("calendar", { "D" }, "a day in the calendar", function() require("straps-org.agenda").pick_day() end)
define("archive", { "$" }, "archive the heading", function(ctx)
  if ctx.buf and require("straps-org.capture").is_open(ctx.buf) then stop("keep the note first, then archive it") end
  request(ctx, { transfer = { op = "archive", at = at(ctx, need_heading(ctx)) } })
end)

function M.need_modifiable(ctx) if not vim.bo[ctx.buf].modifiable then stop("the buffer cannot be changed") end end

local function replace_table(ctx, first, model, index, column, before)
  M.need_modifiable(ctx)
  local lines = tables.write(model)
  if not vim.deep_equal(lines, api.nvim_buf_get_lines(ctx.buf, first, first + before, true)) then
    api.nvim_buf_set_lines(ctx.buf, first, first + before, true, lines)
  end
  draw.refresh(ctx.win)
  M.enter_cell(ctx, first + math.max(1, math.min(index, #model.rows)) - 1, math.max(1, math.min(column, model.columns)))
end

local function table_context(ctx)
  local layout, first = draw.grid(ctx.buf, ctx.row, draw.width(ctx.win))
  if not layout then return nil end
  local index = ctx.row - first + 1
  if not layout.model.rows[index] then return nil end
  local column = draw.column(ctx.win, layout, index, ctx.row, ctx.col)
  return { model = tables.read(layout.lines), layout = layout, first = first, index = index, column = column, size = #layout.lines }
end

local function any_table(ctx)
  local first, last = draw.table_rows(ctx.buf, ctx.row, math.huge)
  if not first then return nil end
  local lines = vim.list_slice(ctx.state.outline.lines, first + 1, last)
  local model, index = tables.read(lines), ctx.row - first + 1
  if not model.rows[index] then return nil end
  return { model = model, first = first, index = index, column = draw.column(ctx.win, { model = model }, index, ctx.row, ctx.col),
    size = #lines }
end

M.table_context, M.any_table = table_context, any_table

local function with_references(model, change)
  if #model.after == 0 then return change() end
  local tblfm = require("straps-org.tblfm")
  local problem = tblfm.too_long(model.after)
  if problem then stop(problem .. ", so the table keeps its rows and columns") end
  return tblfm.follow(model, change)
end

function M.cell_changed(row)
  local here = api.nvim_win_get_cursor(0)[1] - 1
  row = row or here
  if not api.nvim_buf_get_lines(0, row, row + 1, false)[1]:find("^[ \t]*|[ \t]*#[ \t]*|") then return end
  local ctx = context()
  require("straps-org.formulas").row_changed(row == here and ctx or M.at_row(ctx, row))
end

function M.date_changed(row)
  require("straps-org.clock").retotal(0, row)
  M.guard(M.cell_changed, row)
end

local function is_code(text)
  local close = text:match("^%s*:?=()[^%s=]")
  while close do
    close = text:find("=", close + 1, true)
    local before, after = text:sub((close or 1) - 1, (close or 1) - 1), close and text:sub(close + 1, close + 1)
    if close and not before:find("[%s=!<>]") and (after == "" or after:find("[%s%-.,;:!?'\")}%[%]\\]")) then return true end
  end
  return false
end

function M.enter_cell(ctx, row, column)
  local lines = api.nvim_buf_get_lines(ctx.buf, row, row + 1, false)
  local cells = lines[1] and tables.read(lines).rows[1].cells
  local cell = cells and cells[column]
  local missing = cells ~= nil and cell == nil
  local col = cell and cell.first or missing and #lines[1] - 1 or 0
  draw.hold_column(ctx.win, row, col, missing and column or nil)
  go(ctx, row, col)
end

function M.table_move(ctx, what, by)
  local found = any_table(ctx)
  if not found then return false end
  local move, from = what == "row" and tables.move_row or tables.move_column, what == "row" and found.index or found.column
  local moved = with_references(found.model, function() return move(found.model, from, by) end)
  if not moved then stop("there is no place to move it to") end
  replace_table(ctx, found.first, found.model, found.index + (what == "row" and by or 0), found.column + (what == "row" and 0 or by),
    found.size)
  return true
end

function M.table_add(ctx, by)
  local found = any_table(ctx)
  if not found then return false end
  local index = found.index + (by > 0 and 1 or 0)
  with_references(found.model, function() tables.insert_row(found.model, index) end)
  replace_table(ctx, found.first, found.model, index, 1, found.size)
  return true
end

local function in_table(ctx) return any_table(ctx) or stop("the cursor is not in a table") end

local function change_table(change, sorts)
  return function(ctx)
    local found = in_table(ctx)
    local index, column
    local function run() index, column = change(found.model, found.index, found.column) end
    if sorts then run() else with_references(found.model, run) end
    replace_table(ctx, found.first, found.model, index or found.index, column or found.column, found.size)
  end
end

define("table_align", { "ba" }, "align the table", change_table(function() end))
define("table_column_right", { "bl" }, "move the column right", function(ctx) in_table(ctx) M.table_move(ctx, "column", 1) end)
define("table_column_left", { "bh" }, "move the column left", function(ctx) in_table(ctx) M.table_move(ctx, "column", -1) end)
define("table_insert_column", { "bi" }, "new column after this one", change_table(function(model, _, column)
  tables.insert_column(model, column + 1)
  return nil, column + 1
end))
define("table_delete_column", { "bx" }, "delete the column", change_table(function(model, _, column)
  if not tables.delete_column(model, column) then stop("the table has one column") end
end))
define("table_delete_row", { "bd" }, "delete the row", change_table(function(model, index)
  if #model.rows == 1 then stop("the table has one row") end
  tables.delete_row(model, index)
end))
define("table_rule", { "b-" }, "new line below the row", change_table(function(model, index) tables.insert_rule(model, index + 1) end))
define("table_sort", { "bs" }, "sort by this column", change_table(function(model, index, column)
  if not tables.sort(model, index, column) then stop("the cursor is on a line between rows") end
end, true))
define("table_sort_down", { "bS" }, "sort by this column, highest first", change_table(function(model, index, column)
  if not tables.sort(model, index, column, true) then stop("the cursor is on a line between rows") end
end, true))
function M.change_mark(ctx, next_mark)
  change_table(function(model, index, column)
    local mark = next_mark(model, index)
    if not mark then tables.insert_column(model, 1) end
    tables.set(model, index, 1, mark or "#")
    return index, mark and column or column + 1
  end)(ctx)
end

local function same_line(old, row, new)
  local found = {}
  for index = 1, new.preamble.section_end do
    local is_same = true
    for by = 0, 2 do is_same = is_same and new.lines[index - 1 + by] == old.lines[row + by] end
    if is_same then found[#found + 1] = index - 1 end
  end
  return found[1], #found == 1
end

define("table_new", { "bn" }, "new table", function(ctx, size)
  local ns = api.nvim_create_namespace("straps-org-place")
  local mark, held, line = api.nvim_buf_set_extmark(ctx.buf, ns, ctx.row, 0, {}), hold(ctx), marks.lines(ctx.buf, ctx.row, ctx.row)
  local function place_now(near)
    local row = line.find()
    if row then return draw.parsed(ctx.buf).outline, row end
    local now, problem = held.now("table_new")
    if not now then stop(problem) end
    local outline, heading = now.state.outline, now.heading
    local is_there = parse.at(outline, near) == (ctx.heading and heading)
    if not ctx.heading and line.was_reloaded() then
      near, is_there = same_line(ctx.state.outline, ctx.row, outline)
    elseif line.was_reloaded() then
      near = heading.row + ctx.row - ctx.heading.row
      local is_same = ctx.on_heading or outline.lines[near + 1] == ctx.state.outline.lines[ctx.row + 1]
      is_there = is_same and near < heading.section_end
    end
    if not is_there then stop("the place of the table is gone, so nothing was written") end
    return outline, near
  end
  local function use(text)
    if not api.nvim_buf_is_loaded(ctx.buf) then stop("the buffer is gone") end
    local last = api.nvim_buf_line_count(ctx.buf) - 1
    local here = math.min(last, api.nvim_buf_get_extmark_by_id(ctx.buf, ns, mark, {})[1] or ctx.row)
    api.nvim_buf_del_extmark(ctx.buf, ns, mark)
    vim.schedule(held.drop)
    vim.schedule(line.drop)
    if not text then return end
    M.need_modifiable(ctx)
    local columns, rows = text:match("^%s*(%d+)%s*[xX ,]%s*(%d+)%s*$")
    if not columns or tonumber(columns) < 1 or tonumber(rows) < 1 then return say("write the size as columns x rows, for example 3x4") end
    local outline
    outline, here = place_now(here)
    local text, heading = outline.lines, parse.at(outline, here)
    local row = here + (text[here + 1]:find("%S") and 1 or 0)
    local body = heading and (structure.body_rows(outline, heading)[1] or heading.section_end) or 0
    row = math.max(row, body)
    local made = tables.new(math.min(tonumber(columns), 50), math.min(tonumber(rows), 1000))
    local function belongs_to_table(line) return line ~= nil and (line:find("^%s*|") or line:lower():find("^%s*#%+tblfm:")) ~= nil end
    if belongs_to_table(text[row + 1]) then made[#made + 1] = "" end
    local apart = belongs_to_table(text[row])
    if apart then table.insert(made, 1, "") end
    api.nvim_buf_set_lines(ctx.buf, row, row, true, made)
    row = row + (apart and 1 or 0)
    draw.refresh(ctx.win)
    M.enter_cell(ctx, row, 1)
  end
  if size then return use(size) end
  vim.ui.input({ prompt = "Columns x rows: ", default = "3x2" }, function(text) M.guard(use, text) end)
end)

function M.table_from_lines(first, last)
  local buf = api.nvim_get_current_buf()
  M.guard(function()
    M.need_modifiable({ buf = buf })
    api.nvim_buf_set_lines(buf, first - 1, last, true, tables.from_text(api.nvim_buf_get_lines(buf, first - 1, last, true)))
  end)
end

local function repeat_edit(before, text, start, clear)
  local added = not clear and (start and vim.endswith(text, before) and text:sub(1, #text - #before)
    or not start and vim.startswith(text, before) and text:sub(#before + 1)) or nil
  again.set(function()
    M.guard(function()
      if not added and not clear then stop("this cell edit cannot be repeated, because it changed the text that was there") end
      local found = in_table(context())
      local row = found.model.rows[found.index]
      if row.rule then stop("this line has no cells") end
      local shown = tables.shown(row.cells[found.column] and row.cells[found.column].text or "")
      tables.set(found.model, found.index, found.column, clear and text or start and added .. shown or shown .. added)
      replace_table(context(), found.first, found.model, found.index, found.column, found.size)
      M.cell_changed()
    end)
  end, true)
end

function M.edit_cell(ctx, start, clear)
  M.need_modifiable(ctx)
  local pad, float, cell, open = nil, nil, nil, true

  local function keep(text, reason)
    fn.setreg('"', text)
    say(reason .. ". Your text is in the unnamed register")
    return false
  end

  local function fit() api.nvim_win_set_height(float, math.max(1, api.nvim_win_text_height(float, {}).all)) end

  local function show(now, blank)
    local found = table_context(now) or in_table(now) and stop("the table is not drawn here, so it has no cells to edit")
    local row = found.model.rows[found.index]
    if row.rule then stop("this line has no cells") end
    cell = { found = found, before = tables.shown(row.cells[found.column] and row.cells[found.column].text or "") }
    cell.tick = api.nvim_buf_get_changedtick(ctx.buf)
    local screen = fn.screenpos(ctx.win, now.row + 1, 1)
    if screen.row == 0 then
      api.nvim_win_call(ctx.win, function() vim.cmd("normal! zt") end)
      screen = fn.screenpos(ctx.win, now.row + 1, 1)
    end
    pad = pad or api.nvim_create_buf(false, true)
    vim.bo[pad].bufhidden, vim.bo[pad].undolevels = "wipe", -1
    api.nvim_buf_set_lines(pad, 0, -1, false, { blank and "" or cell.before })
    vim.bo[pad].undolevels = vim.go.undolevels
    local place = { relative = "editor", row = screen.row - 1, col = screen.col - 1 + grid.column_start(found.layout, found.column),
      width = found.layout.widths[found.column] + 1, height = 1 }
    if float then
      api.nvim_win_set_config(float, place)
    else
      float = api.nvim_open_win(pad, true, vim.tbl_extend("force", place, { style = "minimal", border = "none", zindex = 60 }))
      vim.wo[float].wrap, vim.wo[float].linebreak, vim.wo[float].winhighlight = true, true, "NormalFloat:Visual"
    end
    fit()
  end

  local function typed() return table.concat(api.nvim_buf_get_lines(pad, 0, -1, false), " ") end

  local function save(text)
    if text == cell.before then return true end
    if not api.nvim_buf_is_valid(ctx.buf) or api.nvim_buf_get_changedtick(ctx.buf) ~= cell.tick then
      return keep(text, "the text changed meanwhile, so the cell was not changed")
    end
    local found = cell.found
    if not vim.bo[ctx.buf].modifiable then return keep(text, "the buffer cannot be changed") end
    local field, formula = text:match("^%s*(:?)=%s*(.*[^=%s])%s*$")
    if formula and not is_code(text) then
      if M.guard(require("straps-org.formulas").store, api.nvim_win_call(ctx.win, context), formula, field == ":") then return "formula" end
      fn.setreg('"', text)
      return false
    end
    tables.set(found.model, found.index, found.column, text)
    if not M.guard(replace_table, ctx, found.first, found.model, found.index, found.column, found.size) then return false end
    api.nvim_win_call(ctx.win, function() M.guard(M.cell_changed) end)
    return true
  end

  local function close(text, stay)
    open = false
    vim.cmd("stopinsert")
    if not stay and api.nvim_win_is_valid(ctx.win) then api.nvim_set_current_win(ctx.win) end
    if api.nvim_win_is_valid(float) then api.nvim_win_close(float, true) end
    local saved = false
    if text and api.nvim_win_is_valid(ctx.win) then
      saved = save(text)
    elseif text then
      keep(text, "the window of the table is gone")
    end
    if saved == true then repeat_edit(cell.before, text, start, clear) else again.clear() end
  end

  local function cancel() close() end
  local function finish() close(typed()) end

  local function step(by)
    local text = typed()
    if not save(text) then return close() end
    M.next_cell(api.nvim_win_call(ctx.win, context), by, true)
    if not M.guard(show, api.nvim_win_call(ctx.win, context)) then return close() end
    start, clear = false, false
    if api.nvim_get_mode().mode:find("^i") then
      api.nvim_win_set_cursor(float, { 1, #cell.before })
    else
      vim.cmd("startinsert!")
    end
  end

  show(ctx, clear)
  local function map(key, run) vim.keymap.set({ "i", "n" }, key, function() M.guard(run) end, { buffer = pad }) end
  map("<Esc>", finish)
  map("<CR>", finish)
  map("<Tab>", function() step(1) end)
  map("<S-Tab>", function() step(-1) end)
  map("<C-c>", cancel)
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, { buffer = pad, callback = fit })
  api.nvim_create_autocmd("ModeChanged", { pattern = "i*:n", callback = function()
    if not open then return true end
    if api.nvim_get_current_buf() == pad then M.guard(finish) end
  end })
  api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, { buffer = pad, callback = function()
    if not open then return end
    open = false
    local text = typed()
    vim.schedule(function() M.guard(close, text, true) end)
  end })
  if start then vim.cmd("startinsert") else vim.cmd("startinsert!") end
end

define("edit_cell", { "be" }, "edit the cell", function(ctx) M.edit_cell(ctx) end)

function M.next_cell(ctx, by, grow)
  local found = table_context(ctx)
  if not found then return false end
  local index, column = found.index, found.column + by
  if found.model.rows[index].rule then column = by > 0 and found.model.columns + 1 or 0 end
  if column < 1 or column > found.model.columns then
    repeat index = index + by until not found.model.rows[index] or found.model.rows[index].cells
    column = by > 0 and 1 or found.model.columns
  end
  if not found.model.rows[index] then
    if by < 0 then return true end
    if not grow then
      local below = found.first + #found.model.rows
      if below < api.nvim_buf_line_count(ctx.buf) then go(ctx, below) end
      return true
    end
    tables.insert_row(found.model, #found.model.rows + 1)
    replace_table(ctx, found.first, found.model, #found.model.rows, 1, found.size)
    return true
  end
  M.enter_cell(ctx, found.first + index - 1, column)
  return true
end

function M.guard(run, ...)
  local ok, err = xpcall(run, function(err) return getmetatable(err) == Stop and err or debug.traceback(tostring(err)) end, ...)
  if ok then return true end
  if getmetatable(err) == Stop then say(err.message) else say(err, vim.log.levels.ERROR) end
  return false
end

function M.run(name, ...)
  local action = M.by_name[name]
  if not action then return say("there is no action " .. tostring(name)) end
  return M.guard(function(...) return action.run(context(), ...) end, ...)
end

M.ELSEWHERE = { "next_state", "previous_state", "state", "priority_up", "priority_down", "priority", "tags", "archive_tag", "comment",
  "deadline", "schedule", "property", "note", "archive",
  "clock_in", "clock_out", "clock_cancel", "effort", "refile", "store_link",
  "agent_assign", "agent_continue", "agent_stop", "agent_release", "agent_allow", "agent_deny", "agent_open",
  "agents", "scheduled_task" }

function M.run_for(session, name)
  return M.guard(M.by_name[name].run, { session = session })
end

function M.run_at(place, name, ...)
  local action = M.by_name[name]
  if not action or not vim.tbl_contains(M.ELSEWHERE, name) then return say("there is no action " .. tostring(name) .. " here") end
  return M.guard(function(...)
    local ctx, problem = at_place(place)
    if not ctx then stop(problem) end
    return action.run(ctx, ...)
  end, ...)
end

M.ANYWHERE = { "capture", "capture_last", "find", "find_tag", "store_link", "clock_go", "clock_again",
  "clock_out", "clock_cancel", "agents", "scheduled_task" }

function M.run_anywhere(name, ...)
  if vim.bo.filetype == "org" then return M.run(name, ...) end
  if not vim.tbl_contains(M.ANYWHERE, name) then return say("this is not an Org buffer") end
  return M.guard(M.by_name[name].run, { outside = true }, ...)
end

local WITHOUT_HEADING = { capture = true, capture_last = true, find = true, find_tag = true, clock_go = true, clock_again = true,
  go_reminded = true, agents = true, scheduled_task = true, agenda = true, calendar = true }
local WHOLE_FILE = { export = true, run_stop = true }

local ON_HEADING = { cut = true, copy = true, paste = true, insert_heading = true, insert_task = true, insert_child = true,
  insert_above = true, id = true, export_heading = true, promote_heading = true, demote_heading = true }
for _, name in ipairs(M.ELSEWHERE) do ON_HEADING[name] = true end

local function has_same_section(ctx, now)
  local function lines(from)
    local first = from.heading and from.heading.row + 1 or 0
    return vim.list_slice(from.state.outline.lines, first + 1, (from.heading or from.state.outline.preamble).section_end)
  end
  return vim.deep_equal(lines(ctx), lines(now))
end

function M.hold_here()
  local ctx = context()
  local held, line = hold(ctx), marks.lines(ctx.buf, ctx.row, ctx.row)
  local function row_now(now)
    local row, is_same = line.find()
    if ctx.on_heading then return now.heading.row, is_same end
    if row then return row, is_same end
    if not has_same_section(ctx, now) then return nil end
    return now.heading and now.heading.row + ctx.row - ctx.heading.row or ctx.row, true
  end
  return function(name)
    if not name or WITHOUT_HEADING[name] or WHOLE_FILE[name] then
      held.drop()
      line.drop()
      if not WHOLE_FILE[name] then return name ~= nil end
      return api.nvim_get_current_buf() == ctx.buf or say("another file is shown now, so nothing was done")
    end
    local now, problem = held.now(name)
    if not now then
      line.drop()
      return say(problem)
    end
    local row, is_same = row_now(now)
    line.drop()
    local uses_line = not ON_HEADING[name] and (not ctx.on_heading or name == "toggle_active")
    if not row or uses_line and not is_same then return say(changed_message(ctx.heading)) end
    if api.nvim_get_current_buf() == ctx.buf and api.nvim_win_get_cursor(0)[1] - 1 == row then return true end
    return say("the cursor is at another place now, so nothing was written")
  end
end

function M.run_times(name, count)
  local action = M.by_name[name]
  for _ = 1, action and action.counted and count or 1 do
    local tick = api.nvim_buf_get_changedtick(0)
    if not M.run(name) or api.nvim_buf_get_changedtick(0) == tick then return end
  end
end

M.toggle_box, M.property_named = toggle_box, property_named

local kit = { define = define, keep_details = keep_details, say = say, show = show, stop = stop, ask = ask, hold = hold,
  at = at, go = go, context = context, need_heading = need_heading, request = request,
  need_modifiable = M.need_modifiable }

function kit.apply(ctx, operations, after)
  local result = M.apply(ctx, operations, after)
  return result ~= nil and result.ok
end

function kit.set(ctx, fields)
  return kit.apply(ctx, { vim.tbl_extend("force", { op = "set", at = at(ctx, need_heading(ctx)) }, fields) })
end

function kit.path(ctx)
  local name = ctx.file or api.nvim_buf_get_name(ctx.buf)
  return paths.resolve(name) or name
end

function kit.elsewhere(place)
  local ctx, problem = at_place({ path = place.path, address = place.address, win = api.nvim_get_current_win(), after = place.after,
    refused = place.refused or function() require("straps-org.index").refresh() end })
  return ctx or stop(problem)
end

kit.now = at_row

function kit.ask_on_line(ctx, options, answer, input)
  local line = marks.lines(ctx.buf, ctx.row, ctx.row)
  input(options, function(text)
    if not text then return line.drop() end
    local row, is_same = line.find()
    line.drop()
    if not api.nvim_buf_is_loaded(ctx.buf) then return say("the buffer is gone") end
    if not is_same then return say("the line changed meanwhile, so nothing was written") end
    M.guard(answer, text, at_row(ctx, row, ctx.col))
  end)
end

kit.guard = M.guard
M.at_row = kit.now

function kit.after(ctx, wait)
  if ctx.outside then return ctx, wait() end
  local held = hold(ctx)
  local result = wait()
  local now, problem = held.now("note")
  return now or stop(problem), result
end

function kit.found(ctx, heading, outline)
  local present = draw.parsed(ctx.buf).outline
  local now, problem = marks.find_again(outline, heading, present, marks.ANYWHERE, true)
  return at_row(ctx, (now or stop(problem)).row)
end

for _, name in ipairs({ "clock", "report", "formulas", "columnview", "follow", "refile", "capture", "source", "export", "insert",
  "agents", "plan" }) do
  require("straps-org." .. name).define(kit)
end

return M
