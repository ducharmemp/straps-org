local calendar = require("straps-org.calendar")
local date = require("straps-org.date")
local draw = require("straps-org.draw")
local inline = require("straps-org.inline")
local parse = require("straps-org.parse")
local when = require("straps-org.when")

local M = {}
local api = vim.api

local function date_at(ctx)
  local line, found = ctx.state.outline.lines[ctx.row + 1] or "", nil
  local function visit(nodes)
    for _, node in ipairs(nodes) do
      if node.type == "timestamp" and ctx.col >= node.first and ctx.col < node.last then found = node end
      visit(node.children or {})
    end
  end
  visit(inline.parse(line, "title"))
  if found then return found.date, found.first, found.last end
  local each = date.parse(line)
  while each do
    if ctx.col >= each.first and ctx.col < each.last then return each, each.first, each.last end
    each = date.parse(line, each.last)
  end
end

local function put(ctx, first, last, text)
  api.nvim_buf_set_text(ctx.buf, ctx.row, first, ctx.row, last, { text })
  local is_shown = api.nvim_win_is_valid(ctx.win) and api.nvim_win_get_buf(ctx.win) == ctx.buf
  if is_shown then api.nvim_win_set_cursor(ctx.win, { ctx.row + 1, first + #text - 1 }) end
  local function calculate() require("straps-org.actions").date_changed(ctx.row) end
  if not is_shown then return api.nvim_buf_call(ctx.buf, calculate) end
  api.nvim_win_call(ctx.win, calculate)
  draw.refresh(ctx.win)
end

local function insert_date(kit, active)
  return function(ctx, value)
    kit.need_modifiable(ctx)
    local old, first, last = date_at(ctx)
    local function use(text, now)
      local found, problem = when.read(text:find("%S") and text or "today", calendar.today(), old)
      if not found then return kit.say(problem) end
      local new = date.at(found, 0)
      if old then new = date.at(kit.keep_details(found, old), 0) end
      local wanted = active
      if old then wanted = old.active end
      new.active = wanted
      if new.stop then new.stop.active = wanted end
      local line = api.nvim_buf_get_lines(now.buf, now.row, now.row + 1, false)[1]
      if old then return put(now, first, last, date.format(new)) end
      local at = math.min(#line, #line > 0 and now.col + #vim.fn.strpart(line, now.col, 1, true) or 0)
      if now.on_heading then
        local title = now.heading.columns.title
        at = math.max(title[1], math.min(at, title[1] + #vim.trim(line:sub(title[1] + 1, title[2]))))
      end
      local after = line:sub(at + 1, at + 1)
      put(now, at, at, (at > 0 and line:sub(at, at):find("%S") and " " or "") .. date.format(new)
        .. ((now.on_heading and after ~= "" and after:find("%S") or after:find("[%w\128-\255]")) and " " or ""))
    end
    if value then return use(value, ctx) end
    kit.ask_on_line(ctx, { prompt = "Date", default = old and date.format(old):sub(2, -2) or "", base = old, empty = "today" }, use,
      calendar.ask)
  end
end

local function toggle_active(kit)
  return function(ctx)
    kit.need_modifiable(ctx)
    local found, first, last = date_at(ctx)
    if not found then kit.stop("there is no date here") end
    found.active = not found.active
    if found.stop then found.stop.active = found.active end
    put(ctx, first, last, date.format(found))
  end
end

local BOXES = { [" "] = 1, ["-"] = 1, X = -1, x = -1 }

local function to_heading(ctx)
  local line = ctx.state.outline.lines[ctx.row + 1]
  local item = ctx.item and ctx.item.row == ctx.row and ctx.item
  local text = vim.trim(item and line:sub(item.columns.bullet[2] + 1) or line)
  local box, rest = text:match("^%[([ xX-])%][ \t]+(.*)$")
  if not item then box, rest = nil, nil end
  local settings, word = ctx.state.settings, ""
  if box then
    local sequence = settings.sequences[1]
    for _, state in ipairs(sequence) do if word == ""
      and (settings.states[state.name].done == true) == (BOXES[box] < 0) then word = state.name .. " " end end
  end
  return ("*"):rep(ctx.heading and ctx.heading.level + 1 or 1) .. " " .. word .. (rest or text)
end

local TEXT = { list = true, item = true, paragraph = true }

local function is_text(outline, heading, row)
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if row >= (node.affiliated_row or node.row) and row < node.end_row then return TEXT[node.type] and visit(node.children) or false end
    end
    return true
  end
  return visit(parse.section(outline, heading).elements)
end

local function has_log(nodes)
  for _, node in ipairs(nodes or {}) do
    if node.type == "clock" or node.type == "drawer" and has_log(node.children) then return true end
  end
  return false
end

local function toggle_heading(kit)
  return function(ctx)
    kit.need_modifiable(ctx)
    local new
    if ctx.on_heading then
      if #ctx.heading.children > 0 then kit.stop("the headings below this one would lose their place. Move them first") end
      local section = parse.section(ctx.state.outline, ctx.heading)
      if section.properties_end or section.planning_row then
        kit.stop("the heading has properties or dates, which text cannot have")
      end
      if has_log(section.elements) then kit.stop("the heading has clocks, which would count for the heading above") end
      new = ctx.state.outline.lines[ctx.row + 1]:gsub("^%*+[ \t]*", "")
    else
      if not is_text(ctx.state.outline, ctx.heading, ctx.row) then kit.stop("only a line of text or a list item becomes a heading") end
      new = to_heading(ctx)
    end
    api.nvim_buf_set_lines(ctx.buf, ctx.row, ctx.row + 1, false, { new })
    draw.refresh(ctx.win)
  end
end

local function range(whole, around, count)
  local outline = draw.parsed(api.nvim_get_current_buf()).outline
  local line = vim.fn.line(".")
  local heading = parse.at(outline, (vim.fn.foldclosed(line) == -1 and line or vim.fn.foldclosed(line)) - 1)
  if not heading then return nil end
  for _ = 2, count do heading = heading.parent or heading end
  local from, to = heading.row + (around and 0 or 1), whole and heading.subtree_end or heading.section_end
  if not around then while to > from and not outline.lines[to]:find("%S") do to = to - 1 end end
  if to <= from then return nil end
  return from, to
end

local function open_beyond(line, from, to)
  while vim.fn.foldclosed(line) ~= -1 and (vim.fn.foldclosed(line) <= from or vim.fn.foldclosedend(line) > to) do
    vim.cmd(("silent %dfoldopen"):format(line))
  end
end

function M.keys(whole, around, count)
  if range(whole, around, count) then return ("<Cmd>lua require('straps-org.insert').select(%s, %s, %d)<CR>"):format(whole, around,
    count) end
  return vim.fn.mode():find("^[vV\22]") and "" or "<Esc>"
end

function M.select(whole, around, count)
  local from, to = range(whole, around, count)
  if not from then return false end
  open_beyond(to, from, to)
  if api.nvim_get_mode().mode:find("^[vV\22]") then vim.cmd("normal! \27") end
  api.nvim_win_set_cursor(0, { from + 1, 0 })
  vim.cmd("normal! V")
  api.nvim_win_set_cursor(0, { to, 0 })
  return true
end

function M.define(kit)
  kit.define("insert_date", { "i." }, "write or change a date here", insert_date(kit, true))
  kit.define("insert_inactive_date", { "i!" }, "write a date that is not in the agenda", insert_date(kit, false))
  kit.define("toggle_active", { "i~" }, "turn <date> into [date] or back", toggle_active(kit))
  kit.define("toggle_heading", { "*" }, "turn the line into a heading or back", toggle_heading(kit))
end

return M
