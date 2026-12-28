local config = require("straps-org.config")
local draw = require("straps-org.draw")
local grid = require("straps-org.grid")
local index = require("straps-org.index")
local parse = require("straps-org.parse")
local tables = require("straps-org.table")

local M = {}
local api = vim.api
local MARKS = { "", "#", "*", "!", "^", "_", "$", "/" }
local UNITS = { days = 86400, hours = 3600, minutes = 60, seconds = 1 }
local MOST_MARKED = 300
local kit

local function tool() return require("straps-org.tblfm") end

local function is_row(line) return line ~= nil and line:find("^[ \t]*|") ~= nil end
local function is_formula(line) return line ~= nil and line:lower():find("^[ \t]*#%+tblfm:") ~= nil end

local function rows_from(lines, row)
  while lines[row + 1] and not is_row(lines[row + 1]) do
    if lines[row + 1]:find("^%*+ ") then return nil end
    row = row + 1
  end
  local stop = row
  while is_row(lines[stop + 1]) do stop = stop + 1 end
  return stop > row and vim.list_slice(lines, row + 1, stop) or nil
end

local function constant_in(lines, name)
  for at = #lines, 1, -1 do
    local rest = lines[at]:find("#+", 1, true) and lines[at]:match("^[ \t]*#%+[Cc][Oo][Nn][Ss][Tt][Aa][Nn][Tt][Ss]:(.*)$")
    for word in (rest or ""):gmatch("%S+") do
      local key, value = word:match("^(%a[%w_]*)=(.*)$")
      if key == name then return value end
    end
  end
end

local function property_above(ctx, name)
  local heading = ctx.heading
  while heading do
    local value = parse.property(parse.properties(ctx.state.outline, heading), name)
    if value then return value end
    heading = heading.parent
  end
  return (ctx.state.settings.properties or {})[name:upper()]
end

local function source_of(ctx)
  local lines, options = ctx.state.outline.lines, config.options().formulas
  local out = { unit = UNITS[options.duration] }
  function out.constant(name)
    local property = name:match("^PROP_(.+)$")
    if property then return property_above(ctx, property) end
    local value = constant_in(lines, name) or options.constants[name]
    return value and tostring(value)
  end
  function out.table(name)
    for at, line in ipairs(lines) do
      local found = line:find("#+", 1, true) and line:match("^[ \t]*#%+(.-):")
      if found and (found:lower() == "name" or found:lower() == "tblname") and vim.trim(line:match(":(.*)$")) == name then
        return rows_from(lines, at)
      end
    end
    local own = kit.path(ctx)
    for _, place in ipairs(index.find_id(name)) do
      local outline = place.path == own and ctx.state.outline or place.entry.outline
      for _, heading in ipairs(outline.headings) do
        if parse.property(parse.properties(outline, heading), "ID") == name then return rows_from(outline.lines, heading.row + 1) end
      end
    end
  end
  return out
end

local function table_at(ctx)
  local lines, row = ctx.state.outline.lines, ctx.row
  while row > 0 and is_formula(lines[row + 1]) do row = row - 1 end
  if not is_row(lines[row + 1]) then return nil end
  local first = draw.table_rows(ctx.buf, row, math.huge)
  if not first then return nil end
  local stop = row
  while is_row(lines[stop + 1]) do stop = stop + 1 end
  local out = { first = first, stop = stop, rows = vim.list_slice(lines, first + 1, stop), formulas = {}, chosen = 1 }
  while is_formula(lines[stop + 1]) do
    out.formulas[#out.formulas + 1] = lines[stop + 1]
    if stop == ctx.row then out.chosen, out.on_formula = #out.formulas, true end
    stop = stop + 1
  end
  return out
end

local function write(ctx, found, rows, formulas)
  local new, old = vim.list_extend(vim.list_extend({}, rows), formulas), vim.list_extend(vim.list_extend({}, found.rows), found.formulas)
  if vim.deep_equal(new, old) then return end
  local actions = require("straps-org.actions")
  local has_window = api.nvim_win_is_valid(ctx.win) and api.nvim_win_get_buf(ctx.win) == ctx.buf
  local is_here = has_window and api.nvim_win_get_cursor(ctx.win)[1] == ctx.row + 1
  local cell = is_here and not found.on_formula and actions.any_table(ctx)
  api.nvim_buf_set_lines(ctx.buf, found.first, found.first + #old, true, new)
  if has_window then draw.refresh(ctx.win) end
  if cell then api.nvim_win_call(ctx.win, function() actions.enter_cell(ctx, ctx.row, cell.column) end) end
end

local function calculate(ctx, found, options, line)
  line = line or found.formulas[found.chosen]
  if not line then return nil, "the table has no formulas. Type = and a formula in a cell, for example =$1+$2" end
  return tool().calculate(found.rows, line, source_of(ctx), options)
end

local function calculated(ctx, found, line, options)
  local result, problem = calculate(ctx, found, options, line)
  if not result then kit.stop(problem) end
  return result
end

local function run(ctx, options)
  local found = table_at(ctx)
  if not found then return false end
  kit.need_modifiable(ctx)
  local result = calculated(ctx, found, nil, options)
  write(ctx, found, result.lines, found.formulas)
  if #result.messages > 0 then kit.say(table.concat(result.messages, ". ")) end
  return true
end

function M.update(ctx) return run(ctx) end

function M.row_changed(ctx)
  local found = table_at(ctx)
  if not found or #found.formulas == 0 or tool().is_empty(found.formulas[1]) then return end
  local result = calculated(ctx, found, found.formulas[1], { line = ctx.row - found.first + 1 })
  write(ctx, found, result.lines, found.formulas)
end

function M.in_lines(ctx, lines)
  local last = 1
  while lines[last] and not is_formula(lines[last]) do last = last + 1 end
  local first = last
  while is_row(lines[first - 1]) do first = first - 1 end
  if first == last or last > #lines then return lines end
  local result, problem = tool().calculate(vim.list_slice(lines, first, last - 1), lines[last], source_of(ctx))
  if not result then return lines, problem end
  local out = vim.list_extend(vim.list_slice(lines, 1, first - 1), result.lines)
  return vim.list_extend(out, vim.list_slice(lines, last)), #result.messages > 0 and table.concat(result.messages, ". ") or nil
end

local function here_in(ctx, found)
  local cell = require("straps-org.actions").any_table(ctx)
  local place, problem = tool().formula_at(found.rows, found.formulas[1], ctx.row - found.first + 1, cell.column)
  if not place then kit.stop(problem) end
  return place, cell
end

local function replaced(before, after)
  local one, other, count = tables.read(before), tables.read(after), 0
  for line, row in ipairs(one.rows) do
    for column, cell in ipairs(row.cells or {}) do
      if cell.text ~= "" and cell.text ~= other.rows[line].cells[column].text then count = count + 1 end
    end
  end
  return count
end

local function write_result(ctx, found, result, formulas)
  local count, messages = replaced(found.rows, result.lines), result.messages
  write(ctx, found, result.lines, formulas)
  local level = #messages == 0 and vim.log.levels.INFO or nil
  if count > 0 then
    local text = count == 1 and "1 cell that was not empty was replaced. u takes it back"
      or ("%d cells that were not empty were replaced. u takes them back"):format(count)
    messages = vim.list_extend({ text }, messages)
  end
  if #messages > 0 then kit.say(table.concat(messages, ". "), level) end
end

local function calculate_and_write(ctx, found, line, formulas)
  write_result(ctx, found, calculated(ctx, found, line), formulas)
end

local function has_single_sign(right)
  return right:gsub('"[^"]*"', ""):gsub(";.*$", ""):gsub("[=!<>]=", ""):find("=", 1, true) ~= nil
end

local function store(ctx, found, place, right, field)
  if has_single_sign(right) then kit.stop("a comparison is written with ==, not with a single =") end
  local formulas = vim.list_slice(found.formulas)
  local line, is_empty = tool().store(found.rows, formulas[1], place, right, field, #formulas > 1)
  if line then formulas[1] = line else table.remove(formulas, 1) end
  if is_empty then return write(ctx, found, found.rows, formulas) end
  calculate_and_write(ctx, found, line, formulas)
end

function M.store(ctx, right, field)
  kit.need_modifiable(ctx)
  local found = table_at(ctx)
  store(ctx, found, here_in(ctx, found), right, field)
end

local function space() return api.nvim_create_namespace("straps-org-formulas") end

local function clear(buf) if api.nvim_buf_is_valid(buf) then api.nvim_buf_clear_namespace(buf, space(), 0, -1) end end

local function mark_cells(ctx, found, right, column)
  local layout = draw.grid(ctx.buf, found.first, draw.width(ctx.win))
  local model = tables.read(found.rows)
  for _, cell in ipairs(tool().cells_used(found.rows, right, ctx.row - found.first + 1, column, MOST_MARKED)) do
    local row, at = found.first + cell[1] - 1, 0
    if layout then
      for _, chunk in ipairs(grid.row(layout, cell[1], cell[2])[1]) do
        local group = chunk[2]
        if group == "Visual" or type(group) == "table" and vim.list_contains(group, "Visual") then
          api.nvim_buf_set_extmark(ctx.buf, space(), row, 0, { virt_text = { chunk }, virt_text_win_col = at, priority = 9000 })
        end
        at = at + api.nvim_strwidth(chunk[1])
      end
    else
      local place = model.rows[cell[1]].cells[cell[2]]
      if place then api.nvim_buf_set_extmark(ctx.buf, space(), row, place.from, { end_col = place.to, hl_group = "Visual" }) end
    end
  end
end

local function ask(ctx, prompt, default, use)
  local tick = api.nvim_buf_get_changedtick(ctx.buf)
  vim.ui.input({ prompt = prompt, default = default }, function(text)
    clear(ctx.buf)
    if not text then return end
    local stored = kit.guard(function()
      if not api.nvim_buf_is_valid(ctx.buf) or api.nvim_buf_get_changedtick(ctx.buf) ~= tick then
        kit.stop("the text changed meanwhile, so nothing was stored. Your formula is in the unnamed register")
      end
      use(text)
    end)
    if not stored and text:find("%S") then vim.fn.setreg('"', text) end
  end)
end

local function edit_formula(ctx)
  kit.need_modifiable(ctx)
  local found = table_at(ctx) or kit.stop("the cursor is not in a table")
  if found.on_formula then
    return ask(ctx, "Formulas: ", vim.trim(found.formulas[found.chosen]:match(":(.*)$")), function(text)
      if not text:find("%S") then kit.stop("the line needs a formula. Delete the line with dd") end
      local line = found.formulas[found.chosen]:match("^[ \t]*#%+%a+:") .. " " .. vim.trim(text)
      local formulas = vim.list_slice(found.formulas)
      formulas[found.chosen] = line
      calculate_and_write(ctx, found, line, formulas)
    end)
  end
  local place, cell = here_in(ctx, found)
  mark_cells(ctx, found, place.right or "", cell.column)
  vim.cmd("redraw")
  ask(ctx, (place.field and place.place or place.column) .. " = ", place.right or "", function(text)
    local sign, rest = text:match("^%s*(:?)=(.*)$")
    store(ctx, found, place, rest or text, sign == ":" or not sign and place.field)
  end)
end

local shown = {}

local function hide(buf)
  shown[buf] = nil
  clear(buf)
end

local function coordinates(ctx)
  if shown[ctx.buf] then return hide(ctx.buf) end
  local found = table_at(ctx) or kit.stop("the cursor is not in a table")
  local layout = draw.grid(ctx.buf, found.first, draw.width(ctx.win))
  if not layout then kit.stop("the table is not drawn here, so there is no place for the coordinates") end
  local top, count = "", 0
  for column in ipairs(layout.widths) do
    local start = grid.column_start(layout, column)
    top = top .. (" "):rep(start - #top) .. "$" .. column
  end
  local right = math.min(layout.width + 1, draw.width(ctx.win) - #tostring(#layout.model.rows) - 1)
  for position, row in ipairs(layout.model.rows) do
    if row.cells then
      count = count + 1
      api.nvim_buf_set_extmark(ctx.buf, space(), found.first + position - 1, 0,
        { virt_text = { { "@" .. count, "StrapsOrgFaint" } }, virt_text_win_col = right, priority = 9000 })
    end
  end
  local below = found.stop < api.nvim_buf_line_count(ctx.buf)
  api.nvim_buf_set_extmark(ctx.buf, space(), below and found.stop or found.stop - 1, 0,
    { virt_lines = { { { top, "StrapsOrgFaint" } } }, virt_lines_above = below })
  shown[ctx.buf] = true
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWinLeave", "WinResized" }, { buffer = ctx.buf, once = true,
    callback = function() hide(ctx.buf) end })
end

local function next_mark(model, line)
  local row = model.rows[line]
  if not row.cells then kit.stop("this line has no fields") end
  for _, each in ipairs(model.rows) do
    local text = each.cells and each.cells[1] and each.cells[1].text or ""
    if not vim.list_contains(MARKS, text) then return nil end
  end
  local text = row.cells[1].text
  return MARKS[vim.fn.index(MARKS, text) % #MARKS + 2] or MARKS[1]
end

local function named(count, name) return ("%g %s%s"):format(count, name, count == 1 and "" or "s") end

local function update_blocks(ctx, seconds_left, note)
  local report, rows, count = require("straps-org.report"), {}, 0
  for at, line in ipairs(ctx.state.outline.lines) do
    if line:find("#+", 1, true) and line:lower():find("^[ \t]*#%+begin:") then rows[#rows + 1] = at - 1 end
  end
  for at = #rows, 1, -1 do
    if seconds_left() <= 0 then return count end
    local now = kit.now(ctx, rows[at])
    local node = report.block_at(now)
    if node and node.row == rows[at] then
      local ok, problem = report.write(now, node)
      count = count + (ok and 1 or 0)
      note(rows[at], problem)
    end
  end
  return count
end

local function update_tables(ctx, seconds_left, note)
  local report, sections, changes, count = require("straps-org.report"), {}, {}, 0
  local state = draw.parsed(ctx.buf)
  local lines = vim.list_slice(state.outline.lines)
  local work = { outline = vim.tbl_extend("force", state.outline, { lines = lines }), settings = state.settings }
  for at = 2, #lines do
    if is_formula(lines[at]) and is_row(lines[at - 1]) then
      if seconds_left() <= 0 then break end
      local heading = parse.at(work.outline, at - 2)
      sections[heading or 0] = sections[heading or 0] or parse.section(work.outline, heading)
      local now = { buf = ctx.buf, win = ctx.win, state = work, row = at - 2, heading = heading }
      local found = not report.block_at(now, sections[heading or 0]) and table_at(now)
      if found and not tool().is_empty(found.formulas[1]) then
        local result, problem = calculate(now, found, { seconds = seconds_left(), limit = tool().SECONDS })
        count = count + (result and 1 or 0)
        note(at - 2, problem or result.messages[1])
        if result and not vim.deep_equal(result.lines, found.rows) then
          changes[#changes + 1] = { found.first, found.stop, result.lines }
          for index, line in ipairs(result.lines) do lines[found.first + index] = line end
        end
      end
    end
  end
  for _, each in ipairs(changes) do api.nvim_buf_set_lines(ctx.buf, each[1], each[2], true, each[3]) end
  return count
end

local function update_all(ctx)
  kit.need_modifiable(ctx)
  local limit = tool().SECONDS
  local started, problems, stopped = vim.uv.hrtime(), {}, false
  local function seconds_left()
    local left = limit - (vim.uv.hrtime() - started) / 1e9
    stopped = stopped or left <= 0
    return left
  end
  local function note(row, problem)
    if problem then problems[#problems + 1] = ("line %d: %s"):format(row + 1, problem) end
  end
  local blocks = update_blocks(ctx, seconds_left, note)
  local count = update_tables(ctx, seconds_left, note)
  draw.refresh(ctx.win)
  if count + blocks == 0 and #problems == 0 and not stopped then kit.stop("the file has no table with formulas and no block") end
  local done = {}
  if count > 0 then done[1] = named(count, "table") end
  if blocks > 0 then done[#done + 1] = named(blocks, "block") end
  local text = "worked out " .. (#done > 0 and table.concat(done, " and ") or "nothing")
  if stopped then text = ("%s and stopped after %s. Use u in the other tables and blocks"):format(text, named(limit, "second")) end
  if #problems > 0 then
    text = ("%s. %s%s"):format(text, problems[1], #problems > 1 and (" (and %d more messages)"):format(#problems - 1) or "")
  end
  kit.say(text, #problems == 0 and not stopped and vim.log.levels.INFO or nil)
end

function M.define(given)
  kit = given
  kit.define("table_settle", { "bu" }, "work out the table until nothing changes", function(ctx)
    if not run(ctx, { settle = true }) then kit.stop("the cursor is not in a table") end
  end)
  kit.define("table_formula", { "bf" }, "formula of the field or column", edit_formula)
  kit.define("table_coordinates", { "bg" }, "show the numbers of rows and columns", coordinates)
  kit.define("table_mark", { "bm" }, "change the mark of the row", function(ctx)
    kit.need_modifiable(ctx)
    require("straps-org.actions").change_mark(ctx, next_mark)
  end)
  kit.define("update_all", { "U" }, "work out all tables and blocks of the file", update_all)
end

return M
