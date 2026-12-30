local actions = require("straps-org.actions")
local again = require("straps-org.again")
local chars = require("straps-org.chars")
local config = require("straps-org.config")
local date = require("straps-org.date")
local draw = require("straps-org.draw")
local grid = require("straps-org.grid")
local mappings = require("straps-org.mappings")
local menu = require("straps-org.menu")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")

local M = {}
local api, fn = vim.api, vim.fn

local attached = {}
local FAILING_KEY = "<C-k>"

local function native(keys) vim.cmd("normal! " .. keys) end

local function feed(keys) api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "in", false) end

local function usual_register()
  local clipboard = vim.o.clipboard
  return clipboard:find("unnamedplus", 1, true) and "+" or clipboard:find("unnamed", 1, true) and "*" or '"'
end

local function plain(key)
  local register = vim.v.register
  feed((register ~= usual_register() and '"' .. register or "") .. (vim.v.count > 0 and vim.v.count or "") .. key)
end

local function row_now() return api.nvim_win_get_cursor(0)[1] - 1 end

local function step(buf, by, row, skips)
  local last = api.nvim_buf_line_count(buf) - 1
  local edge = by > 0 and fn.foldclosedend(row + 1) or fn.foldclosed(row + 1)
  local target = (edge == -1 and row or edge - 1) + by
  while target >= 0 and target <= last do
    local first, stop
    if skips then first, stop = draw.hidden(buf, target) end
    if not first or row >= first and row < stop then break end
    target = by > 0 and stop or first - 1
  end
  if target < 0 or target > last then return false end
  return target
end

function M.rows(win)
  local buf, skips = api.nvim_win_get_buf(win), draw.width(win) >= draw.NARROW
  return function(row, by)
    local target = step(buf, by, row, skips)
    local here = target and skips and actions.table_context({ buf = buf, win = win, row = target, col = 0 }) or nil
    if not here then return target end
    local after, is_closed = target, fn.foldclosed(target + 1) ~= -1
    while not is_closed and here.model.rows[after - here.first + 1] and here.model.rows[after - here.first + 1].rule do after = after + by end
    if after ~= target then target = step(buf, by, after - by, skips) end
    return target, here
  end
end

local held_column = {}

local function title_start(outline, row)
  local heading = draw.width(0) >= draw.NARROW and parse.at(outline, row)
  return heading and heading.row == row and heading.columns.title[1] or nil
end

local function wanted_column(outline)
  local cursor, wanted = api.nvim_win_get_cursor(0), fn.winsaveview().curswant
  if wanted >= vim.v.maxcol then return vim.v.maxcol end
  local held = held_column
  if held.win == api.nvim_get_current_win() and held.row == cursor[1] and held.col == cursor[2] then return held.want end
  local start = title_start(outline, cursor[1] - 1)
  if not start then return wanted end
  return 2 + fn.strdisplaywidth(api.nvim_get_current_line():sub(start + 1, cursor[2]))
end

local function place(outline, row, want)
  local line = api.nvim_buf_get_lines(0, row, row + 1, true)[1]
  if want == vim.v.maxcol then
    api.nvim_win_set_cursor(0, { row + 1, #line })
    return native("$")
  end
  local start = title_start(outline, row)
  local prefix = start and line:sub(1, start) or ""
  local rest, left = line:sub(#prefix + 1), start and math.max(0, want - 2) or want
  local col = 0
  for _, char in ipairs(chars.clusters(rest)) do
    left = left - fn.strdisplaywidth(char)
    if left < 0 then break end
    col = col + #char
  end
  api.nvim_win_set_cursor(0, { row + 1, math.min(#prefix + col, math.max(0, #line)) })
end

function M.vertical(by)
  if fn.mode() == "\22" then return plain(by > 0 and "j" or "k") end
  local count = vim.v.count1
  local ctx = actions.context()
  local found = draw.width(0) >= draw.NARROW and actions.table_context(ctx) or nil
  local column, want = found and found.column, wanted_column(ctx.state.outline)
  local next_row = M.rows(ctx.win)
  for index = 1, count do
    local target, here = next_row(row_now(), by)
    if here then column = column or grid.column_at(here.layout, want) end
    if not target then
      if index == 1 then feed(FAILING_KEY) end
      break
    end
    if here and column and here.model.rows[target - here.first + 1] then
      actions.enter_cell(ctx, target, column)
    else
      place(ctx.state.outline, target, want)
    end
  end
  local cursor = api.nvim_win_get_cursor(0)
  held_column = { win = ctx.win, row = cursor[1], col = cursor[2], want = want }
end

local function covered()
  if draw.width(0) < draw.NARROW then return nil end
  local ctx = actions.context()
  local found = actions.table_context(ctx)
  return found and ctx, found
end

function M.horizontal(by)
  local ctx, found = covered()
  if not ctx then return plain(by > 0 and "l" or "h") end
  actions.enter_cell(ctx, ctx.row, math.max(1, math.min(found.column + by * vim.v.count1, found.model.columns)))
end

function M.word(key, by)
  local count = vim.v.count1
  if not covered() then return plain(key) end
  for _ = 1, count do
    local ctx = covered()
    if not ctx or not actions.next_cell(ctx, by) then return end
  end
end

local function open_fold(row)
  for _ = 1, 20 do
    if fn.foldclosed(row + 1) == -1 then return end
    vim.cmd(("silent! %dfoldopen"):format(row + 1))
  end
end

local function close_fold(row) if fn.foldclosed(row + 1) == -1 then pcall(vim.cmd, ("silent %dfoldclose"):format(row + 1)) end end

function M.cycle(heading)
  local row, children = heading.row, heading.children
  if fn.foldclosed(row + 1) ~= -1 then
    open_fold(row)
    for _, child in ipairs(children) do close_fold(child.row) end
    return
  end
  local shut = vim.iter(children):any(function(child) return fn.foldclosed(child.row + 1) ~= -1 end)
  if shut then return pcall(vim.cmd, ("silent %d,%dfoldopen!"):format(row + 1, heading.subtree_end)) end
  close_fold(row)
end

function M.cycle_all()
  local buf = api.nvim_get_current_buf()
  local outline = draw.parsed(buf).outline
  local deepest, top = 1, 99
  for _, heading in ipairs(outline.headings) do deepest, top = math.max(deepest, heading.level), math.min(top, heading.level) end
  local level = vim.wo.foldlevel
  if level >= deepest then
    vim.wo[0][0].foldlevel = 0
  elseif level < top and deepest > top then
    vim.wo[0][0].foldlevel = top
  else
    vim.wo[0][0].foldlevel = 99
  end
  draw.refresh(0)
end

function M.tab(by)
  local ctx, found = covered()
  if ctx and found then return actions.next_cell(ctx, by) end
  ctx = actions.context()
  if by < 0 then return M.cycle_all() end
  if ctx.on_heading then
    M.cycle(ctx.heading)
    return draw.refresh(0)
  end
  plain("<C-i>")
end

local PARTS = { { 0, 4, "y" }, { 5, 7, "m" }, { 8, 10, "d" } }

local function unit_at(found, col)
  local at, spans = col - found.first, found.source.spans
  if spans.clock and at >= spans.clock[1] - 1 and at < spans.clock[2] - 1 then
    local text = found.source.text:sub(spans.clock[1], spans.clock[2] - 1)
    local colon, dash = text:find(":", 1, true), text:find("-", 1, true)
    local within = at - spans.clock[1] + 2
    if dash and within > dash then return "end", within > text:find(":", dash, true) and "M" or "h" end
    return "start", within > colon and "M" or "h"
  end
  for _, name in ipairs({ "repeater", "warning" }) do
    if spans[name] and at >= spans[name][1] - 1 and at < spans[name][2] - 1 then return name end
  end
  for _, part in ipairs(PARTS) do if at >= part[1] + 1 and at < part[2] + 1 then return "start", part[3] end end
  return "start", "d"
end

local function shifted(found, col, by)
  local part, unit = unit_at(found, col)
  if part == "repeater" or part == "warning" then
    local value = vim.deepcopy(found[part])
    local slash = part == "repeater" and found.source.text:find("/", 1, true)
    if slash and col - found.first >= slash then
      value.limit.count = math.max(1, value.limit.count + by)
      return vim.tbl_extend("force", found, { repeater = value })
    end
    value.count = math.max(part == "repeater" and 1 or 0, value.count + by)
    return vim.tbl_extend("force", found, { [part] = value })
  end
  local minutes = by * (unit == "h" and 60 or 5)
  if part == "end" then
    local total = (found.end_hour * 60 + found.end_minute + minutes) % 1440
    return vim.tbl_extend("force", found, { end_hour = math.floor(total / 60), end_minute = total % 60 })
  end
  if unit == "h" or unit == "M" then
    local total = found.hour * 60 + (found.minute or 0) + minutes
    local moved = date.add(found, math.floor(total / 1440), "d")
    if not moved then return nil end
    moved.hour, moved.minute = math.floor(total % 1440 / 60), total % 60
    if found.end_hour then
      local ending = (found.end_hour * 60 + found.end_minute + minutes) % 1440
      moved.end_hour, moved.end_minute = math.floor(ending / 60), ending % 60
    end
    return moved
  end
  return date.add(found, by, unit)
end

function M.date(by, whole_day, only_look)
  if not vim.bo.modifiable then return false end
  local cursor, line = api.nvim_win_get_cursor(0), api.nvim_get_current_line()
  local found, at = nil, 0
  while true do
    local each = date.parse(line, at)
    if not each then break end
    local ends = each.stop and { each, each.stop } or { each }
    for _, one in ipairs(ends) do if cursor[2] >= one.first and cursor[2] < one.last then found = one end end
    at = each.last
  end
  local first_col = cursor[2]
  if not found then
    local ctx = actions.context()
    local section = ctx.heading and not ctx.on_heading and parse.section(ctx.state.outline, ctx.heading)
    if section and section.planning_row == ctx.row and draw.width(0) >= draw.NARROW then
      for _, entry in ipairs(section.planning_entries) do
        local here = cursor[2] >= entry.first and cursor[2] < entry.value_last
        if entry.date and (here or not found and entry.name ~= "closed") then found = entry.date end
      end
    end
    first_col = found and found.first or first_col
    whole_day = true
  end
  if not found or not found.valid then return false end
  if only_look then return true end
  local last = found.first + #found.source.text
  found = vim.tbl_extend("force", found, {})
  found.stop = nil
  local moved = shifted(found, whole_day and found.first or first_col, by)
  local ok, text = pcall(date.format, moved)
  if not ok or not date.at(text, 0) or not date.at(text, 0).valid then return true end
  api.nvim_buf_set_text(0, cursor[1] - 1, found.first, cursor[1] - 1, last, { text })
  actions.date_changed(cursor[1] - 1)
  return true
end

local function number_ahead()
  local line, col = api.nvim_get_current_line(), api.nvim_win_get_cursor(0)[2]
  local digit = line:find("%d", col + 1)
  local cell_end = line:find("^%s*|") and line:find("|", col + 2, true)
  if digit and cell_end and digit > cell_end then return "elsewhere" end
  local each = digit and date.parse(line)
  while each do
    if each.first < digit and digit <= each.last then return "date", each end
    each = date.parse(line, each.last)
  end
  return "number"
end

local function change_ahead(by, key)
  local kind, found = number_ahead()
  if kind == "number" then
    vim.cmd("normal! " .. math.abs(by) .. vim.keycode(key))
    return actions.guard(actions.cell_changed)
  end
  local moved = kind == "date" and found.valid and date.add(found, by, "d")
  local row = api.nvim_win_get_cursor(0)[1] - 1
  if not moved then return end
  api.nvim_buf_set_text(0, row, found.first, row, found.last, { date.format(moved) })
  actions.date_changed(row)
end

local function change_date(by, whole_day, key)
  local number = key == "<C-a>" or key == "<C-x>"
  if not number and not M.date(by, whole_day, true) then return plain(key) end
  if number and not vim.bo.modifiable then return plain(key) end
  local function change(count, column_lost)
    if column_lost then return messages.answer("Org: open the heading to repeat this change") end
    if count and count > 0 then by = by < 0 and -count or count end
    if M.date(by, whole_day) or not number then return end
    change_ahead(by, key)
    again.set(change, true)
  end
  again.set(change)
end

local function selection()
  local mode, one, two = fn.mode(), fn.getpos("v"), fn.getpos(".")
  if one[2] > two[2] or one[2] == two[2] and one[3] > two[3] then one, two = two, one end
  local to_end = mode == "\22" and fn.winsaveview().curswant == vim.v.maxcol
  local area = { mode = mode, rows = two[2] - one[2], row = one[2] - 1, first = one[3] - 1, last = two[3] }
  if mode == "\22" then
    local a, b = fn.virtcol("v", true), fn.virtcol(".", true)
    area.left, area.right = math.min(a[1], b[1]), to_end and math.huge or math.max(a[2], b[2])
    area.first = math.max(0, fn.virtcol2col(0, area.row + 1, area.left) - 1)
  end
  return area
end

local function block_part(area, row)
  if fn.virtcol({ row + 1, "$" }) <= area.left then return 0, 0 end
  local from = fn.virtcol2col(0, row + 1, area.left) - 1
  return from, area.right == math.huge and math.huge or fn.virtcol2col(0, row + 1, area.right)
end

local function dates_in(area)
  local found = {}
  for index, text in ipairs(api.nvim_buf_get_lines(0, area.row, area.row + area.rows + 1, false)) do
    local row = area.row + index - 1
    local whole = area.mode == "V"
    local from = (whole or area.mode == "v" and index > 1) and 0 or area.first
    local to = (whole or area.mode == "v" and index <= area.rows) and #text or area.last
    if area.mode == "\22" then from, to = block_part(area, row) end
    local each = date.parse(text)
    while each do
      for _, one in ipairs(each.valid and { each, each.stop } or {}) do
        local last = one.first + #one.source.text
        local alone = vim.tbl_extend("force", one, { last = last })
        alone.stop = nil
        if one.valid and one.first < to and last > from then table.insert(found, 1, { row = row, date = alone }) end
      end
      each = date.parse(text, each.last)
    end
  end
  return found
end

local function change_selected(by, key)
  local area = selection()
  local function change()
    local found = vim.bo.modifiable and dates_in(area) or {}
    for _, each in ipairs(found) do
      local moved = date.add(each.date, by, "d")
      if moved then api.nvim_buf_set_text(0, each.row, each.date.first, each.row, each.date.last, { date.format(moved) }) end
    end
    for at, each in ipairs(found) do if not found[at + 1] or found[at + 1].row ~= each.row then actions.date_changed(each.row) end end
  end
  if not vim.bo.modifiable or #dates_in(area) == 0 then return plain(key) end
  vim.cmd("normal! \27")
  change()
  api.nvim_win_set_cursor(0, { area.row + 1, area.mode == "V" and 0 or area.first })
  again.set(function(count, column_lost)
    if column_lost and area.mode ~= "V" then return end
    if count > 0 then by = by < 0 and -count or count end
    local cursor = api.nvim_win_get_cursor(0)
    local moved = cursor[2] - area.first
    area.row, area.first = cursor[1] - 1, cursor[2]
    if area.rows == 0 then area.last = area.last + moved end
    if area.mode == "\22" then
      local left = fn.virtcol(".", true)[1]
      area.left, area.right = left, area.right + left - area.left
    end
    change()
  end, true)
end

local function heading_jump(by)
  local ctx = actions.context()
  local list, index = ctx.state.outline.headings, ctx.heading and ctx.heading.index or 0
  local target = by > 0 and index + 1 or ctx.on_heading and index - 1 or index
  local function inside_fold(line)
    local closed = fn.foldclosed(line)
    return closed ~= -1 and closed ~= line
  end
  while list[target] and inside_fold(list[target].row + 1) do target = target + by end
  if not list[target] then return end
  vim.cmd("normal! m'")
  api.nvim_win_set_cursor(0, { list[target].row + 1, list[target].columns.title[1] })
end

local function sibling_jump(by)
  local ctx = actions.context()
  local heading = ctx.heading
  if not heading then return end
  if by == 0 then
    heading = heading.parent
  else
    local index = heading.index + by
    local list = ctx.state.outline.headings
    while list[index] and list[index].level > heading.level do index = index + by end
    heading = list[index] and list[index].level == heading.level and list[index] or nil
  end
  if not heading then return end
  vim.cmd("normal! m'")
  api.nvim_win_set_cursor(0, { heading.row + 1, heading.columns.title[1] })
end

local function enter()
  local ctx = actions.context()
  local follow = require("straps-org.follow").at_cursor(ctx)
  if follow then return actions.guard(follow) end
  local inside, found = covered()
  if inside then
    local index = found.index + 1
    while found.model.rows[index] and found.model.rows[index].rule do index = index + 1 end
    return actions.enter_cell(ctx, found.first + (found.model.rows[index] and index or found.index) - 1, found.column)
  end
  if ctx.item and ctx.item.checkbox then return again.set(function() actions.run("checkbox") end) end
  if ctx.on_heading then
    M.cycle(ctx.heading)
    return draw.refresh(0)
  end
  plain("<CR>")
end

local function edit_here(start, clear)
  return function(ctx)
    local found = actions.table_context(ctx)
    if not found.model.rows[found.index].rule then return actions.edit_cell(ctx, start, clear) end
    actions.table_add(ctx, 1)
    actions.edit_cell(actions.context())
  end
end

local function in_cell(key, run)
  return function()
    local ctx = covered()
    if ctx then return actions.guard(run, ctx) end
    plain(key)
  end
end

local function repeat_in_cell(run)
  return function()
    local register = vim.v.register
    again.set(function()
      local ctx = covered()
      if ctx then actions.guard(run, ctx, register) end
    end)
  end
end

local function clear_cell(ctx, register)
  actions.need_modifiable(ctx)
  local found = actions.table_context(ctx)
  local cell = found.model.rows[found.index].cells and found.model.rows[found.index].cells[found.column]
  if not cell or cell.text == "" then return end
  actions.write_register(register, cell.text)
  api.nvim_buf_set_text(ctx.buf, ctx.row, cell.first, ctx.row, cell.last, { (" "):rep(fn.strdisplaywidth(cell.text)) })
  actions.cell_changed()
end

function M.on_heading(name, key)
  return function()
    local count = vim.v.count1
    if actions.context().on_heading then
      return again.set(function(given)
        if given > 0 then count = given end
        if actions.context().on_heading then actions.run_times(name, count) end
      end)
    end
    plain(key)
  end
end

function M.attach(buf)
  attached[buf] = true
  local set = mappings.for_buffer(buf, config.options().prefix)
  local function map(mode, key, run, about) set(mode, key, run, { desc = "Org: " .. about }) end
  map({ "n", "x" }, "j", function() M.vertical(1) end, "down")
  map({ "n", "x" }, "k", function() M.vertical(-1) end, "up")
  map({ "n", "x" }, "<Down>", function() M.vertical(1) end, "down")
  map({ "n", "x" }, "<Up>", function() M.vertical(-1) end, "up")
  map("n", "l", function() M.horizontal(1) end, "right, or the next cell")
  map("n", "h", function() M.horizontal(-1) end, "left, or the previous cell")
  map("n", "w", function() M.word("w", 1) end, "next word or cell")
  map("n", "e", function() M.word("e", 1) end, "end of word, or next cell")
  map("n", "b", function() M.word("b", -1) end, "previous word or cell")
  map("n", "<Tab>", function() M.tab(1) end, "fold, or next cell")
  map("n", "<S-Tab>", function() M.tab(-1) end, "fold everything, or previous cell")
  map("n", "<CR>", enter, "toggle the box or fold here")
  map("n", "gx", function() actions.run("open") end, "open the link, footnote, date or tag here")
  map("n", "<C-Space>", function() again.set(function() actions.run("checkbox") end) end, "toggle the check box")
  map("n", "t", M.on_heading("next_state", "t"), "next state on a heading")
  map("n", "T", M.on_heading("previous_state", "T"), "previous state on a heading")
  map("n", "]]", function() for _ = 1, vim.v.count1 do heading_jump(1) end end, "next heading")
  map("n", "[[", function() for _ = 1, vim.v.count1 do heading_jump(-1) end end, "previous heading")
  map("n", "][", function() for _ = 1, vim.v.count1 do sibling_jump(1) end end, "next heading of this level")
  map("n", "[]", function() for _ = 1, vim.v.count1 do sibling_jump(-1) end end, "previous heading of this level")
  map("n", "[h", function() sibling_jump(0) end, "parent heading")
  for key, by in pairs({ ["<C-a>"] = 1, ["<C-x>"] = -1 }) do
    map("n", key, function() change_date(by * vim.v.count1, false, key) end, "change the date or number")
    map("x", key, function() change_selected(by * vim.v.count1, key) end, "move the dates by days, or change the numbers")
  end
  for key, by in pairs({ ["<S-Up>"] = 1, ["<S-Down>"] = -1 }) do
    map("n", key, function() change_date(by * vim.v.count1, true, key) end, "one day later or earlier")
  end
  for _, key in ipairs({ "i", "I" }) do map("n", key, in_cell(key, edit_here(true)),
    "insert, or edit the cell") end
  for _, key in ipairs({ "a", "A" }) do map("n", key, in_cell(key, edit_here()),
    "append, or edit the cell") end
  for _, key in ipairs({ "cc", "cw", "ciw", "C", "s", "S" }) do
    map("n", key, in_cell(key, edit_here(false, true)), "change, or replace the cell")
  end
  for rest, key in pairs({ c = "cc", w = "cw" }) do
    if not mappings.has_global("o", rest) then
      set("o", rest, function()
        local is_change = vim.v.operator == "c" and vim.v.count == 0 and api.nvim_get_mode().mode == "no"
        return is_change and covered() and "<C-\\><C-n>" .. key or rest
      end, { expr = true, remap = true, desc = "Org: after c, replace the cell" })
    end
  end
  for key, each in pairs({ ih = { false, false }, ah = { false, true }, ir = { true, false }, ar = { true, true } }) do
    set({ "x", "o" }, key, function() return require("straps-org.insert").keys(each[1], each[2], vim.v.count1) end,
      { expr = true, desc = "Org: " .. (each[1] and "the heading with everything below it"
        or "the heading with its own text") })
  end
  for key, keys in pairs({ gw = "g@", gww = "g@_", gwgw = "g@_" }) do
    set(key == "gw" and { "n", "x" } or "n", key, function() return require("straps-org.format").keep_place(keys) end,
      { expr = true, desc = "Org: format, and keep the cursor in place" })
  end
  map("n", "x", in_cell("x", repeat_in_cell(clear_cell)), "delete the character, or clear the cell")
  map("n", "o", in_cell("o", repeat_in_cell(function(ctx) actions.table_add(ctx, 1) end)), "new line, or new row below")
  map("n", "O", in_cell("O", repeat_in_cell(function(ctx) actions.table_add(ctx, -1) end)), "new line, or new row above")
  map("n", config.options().prefix, menu.open, "actions")
  map("x", config.options().prefix .. "il", function() actions.guard(require("straps-org.follow").link_selection) end,
    "turn the selection into a link")
  mappings.tell_left_out()
end

function M.detach(buf)
  attached[buf] = nil
  mappings.clear_buffer(buf)
end

function M.renew()
  for _, buf in ipairs(vim.tbl_keys(attached)) do
    attached[buf] = nil
    if api.nvim_buf_is_loaded(buf) then
      mappings.clear_buffer(buf)
      M.attach(buf)
    end
  end
end

return M
