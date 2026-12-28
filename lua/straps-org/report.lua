local address = require("straps-org.address")
local clock = require("straps-org.clock")
local config = require("straps-org.config")
local date = require("straps-org.date")
local disk = require("straps-org.disk")
local index = require("straps-org.index")
local links = require("straps-org.links")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local query = require("straps-org.query")
local structure = require("straps-org.structure")
local tables = require("straps-org.table")
local when = require("straps-org.when")

local M = {}

local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" }
local DAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

local function api_set(ctx, from, to, lines) vim.api.nvim_buf_set_lines(ctx.buf, from, to, true, lines) end

local function disk_lines(path)
  local bytes = disk.read(path)
  return bytes and disk.decode(bytes) or nil
end

local function refuse(message) error({ message = message }, 0) end

local function quoted(text, from)
  local at = from + 1
  while true do
    local stop = text:find('["\\]', at)
    if not stop then return nil end
    if text:sub(stop, stop) == '"' then return (text:sub(from + 1, stop - 1):gsub("\\(.)", "%1")), stop + 1 end
    at = stop + 2
  end
end

local function listed(text, from)
  local out, at = {}, text:match("^%([ \t]*()", from)
  while at <= #text do
    if text:sub(at, at) == ")" then return out, at + 1 end
    local word, after
    if text:sub(at, at) == '"' then word, after = quoted(text, at) else word, after = text:match('^([^%s()"]+)()', at) end
    if not word then return nil end
    out[#out + 1] = word
    at = text:match("^[ \t]*()", after)
  end
end

local LISTS = { scope = true, properties = true, formula = true }
local KNOWN = {}
for name in ("scope maxlevel block tstart tend match step stepskip0 fileskip0 hidefiles compact link tags properties formula level "
  .. "wstart"):gmatch("%S+") do
  KNOWN[name] = true
end

function M.parameters(text, known, lists)
  known, lists = known or KNOWN, lists or LISTS
  local out, unknown, at = {}, {}, 1
  local stray = text:match("^[ \t]*([^ \t:].*)$")
  if stray then
    at = text:find("[ \t]:%a") or #text + 1
    unknown[1] = ('"%s" before the options'):format(vim.trim(text:sub(1, at - 1)))
  end
  while true do
    local name, from = text:match("^[ \t]*:([%w-]+)[ \t]*()", at)
    if not name then break end
    local value, stop
    if text:sub(from, from) == '"' then value, stop = quoted(text, from) end
    if text:sub(from, from) == "(" then
      value, stop = listed(text, from)
      if value and not lists[name] then value = text:sub(from, stop - 1) end
    end
    if not stop then
      stop = text:find("[ \t]:[%a]", from) or #text + 1
      if text:sub(from, from) == ":" then stop = from end
      value = vim.trim(text:sub(from, stop - 1))
    end
    if known[name] then out[name] = value else unknown[#unknown + 1] = name end
    local more, next_at = text:match("^[ \t]*([^ \t:].-)()[ \t]*$", stop), text:find("^:%a", stop) or text:find("[ \t]:%a", stop)
    if more and next_at then more = vim.trim(text:sub(stop, next_at - 1)) end
    if more and more ~= "" then unknown[#unknown + 1] = ('"%s" after :%s'):format(more, name) end
    at = next_at or #text + 1
  end
  if out.formula and out.formula ~= "%" and out.formula ~= "nil" then
    out.formula = nil
    unknown[#unknown + 1] = "formula (only % is known)"
  end
  if out.maxlevel == "nil" then out.maxlevel = "3" end
  for name, value in pairs(out) do if value == "nil" or value == "" and name ~= "scope" then out[name] = nil end end
  return out, unknown
end

local function first_of_week(day, start) return day - (day + 4 - start) % 7 end

local function week_number(day)
  local thursday = day - (day + 3) % 7 + 3
  local year = date.from_day_number(thursday)
  return year, math.floor((thursday - date.day_number(year, 1, 1)) / 7) + 1
end

M.week_number = week_number

function M.week_start(year, week)
  local fourth = date.day_number(year, 1, 4)
  return fourth - (fourth + 3) % 7 + (week - 1) * 7
end

local function day_name(day)
  local year, month, number = date.from_day_number(day)
  return ("%s, %s %02d, %d"):format(DAYS[(day + 4) % 7 + 1], MONTHS[month], number, year)
end

local function week_name(day)
  local year, week = week_number(day)
  return ("week %d-W%02d"):format(year, week)
end

local function months(year, month, count) return date.day_number(year, month, 1), date.day_number(year, month + count, 1) end

local RELATIVE = { today = { "day", 0 }, yesterday = { "day", -1 },
  thisweek = { "week", 0 }, lastweek = { "week", -1 }, thismonth = { "month", 0 },
  lastmonth = { "month", -1 }, thisquarter = { "quarter", 0 }, lastquarter = { "quarter", -1 }, thisq = { "quarter", 0 },
  lastq = { "quarter", -1 }, thisyear = { "year", 0 },
  lastyear = { "year", -1 } }

function M.block(text, today, week_start, own_start)
  local year, month = date.from_day_number(today)
  local word, shift = text:match("^(%a+)([+-]?%d*)$")
  local first, stop
  if word == "untilnow" then return nil, today + 1, "all time until now" end
  if RELATIVE[word] then
    local unit, by = RELATIVE[word][1], RELATIVE[word][2] + (tonumber(shift) or 0)
    if unit == "day" then return today + by, today + by + 1, day_name(today + by) end
    if unit == "week" then
      first = first_of_week(today, week_start) + 7 * by
      return first, first + 7, week_name(first + 3)
    end
    if unit == "year" then return date.day_number(year + by, 1, 1), date.day_number(year + by + 1, 1, 1), "the year " .. year + by end
    if unit == "quarter" then
      first, stop = months(year, math.floor((month - 1) / 3) * 3 + 1 + 3 * by, 3)
    else
      first, stop = months(year, month + by, 1)
    end
    local of_year, of_month = date.from_day_number(first)
    if unit == "quarter" then return first, stop, ("quarter %d of %d"):format((of_month + 2) / 3, of_year) end
    return first, stop, ("%s %d"):format(MONTHS[of_month], of_year)
  end
  local y, m, d = text:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)$")
  if y and date.at(("<%s-%02d-%02d>"):format(y, m, d), 0).valid then
    first = date.day_number(tonumber(y), tonumber(m), tonumber(d))
    return first, first + 1, day_name(first)
  end
  y, m = text:match("^(%d%d%d%d)%-(%d%d?)$")
  if y and tonumber(m) >= 1 and tonumber(m) <= 12 then
    first, stop = months(tonumber(y), tonumber(m), 1)
    return first, stop, ("%s %s"):format(MONTHS[tonumber(m)], y)
  end
  y, m = text:match("^(%d%d%d%d)%-[Ww](%d%d?)$")
  if y and tonumber(m) >= 1 and tonumber(m) <= 53 then
    first = first_of_week(M.week_start(tonumber(y), tonumber(m)), own_start or 1)
    return first, first + 7, ("week %s-W%02d"):format(y, tonumber(m))
  end
  y, m = text:match("^(%d%d%d%d)%-[Qq]([1-4])$")
  if y then
    first, stop = months(tonumber(y), (tonumber(m) - 1) * 3 + 1, 3)
    return first, stop, ("quarter %s of %s"):format(m, y)
  end
  y = text:match("^%d%d%d%d$")
  if y then return date.day_number(tonumber(y), 1, 1), date.day_number(tonumber(y) + 1, 1, 1), "the year " .. y end
  refuse((":block %s is not a period. Use today, thisweek, lastmonth-1, 2026, 2026-12, 2026-W52 or a date"):format(text))
end

local function moment(text, now)
  text = vim.trim(text):gsub('^[<"%[]*', ""):gsub('[>"%]]*$', "")
  if text == "now" then return date.epoch(now) end
  local found = when.read(text, now)
  if not found then refuse(("the time %s cannot be read"):format(text)) end
  return date.epoch(date.at(found, 0))
end

local function period(options, now)
  local today = date.day_number(now.year, now.month, now.day)
  if options.block then
    local first, stop, name = M.block(options.block, today, tonumber(options.wstart) or config.options().agenda.week_start,
      tonumber(options.wstart))
    return { from = first and clock.day_start(first) or -math.huge, to = first and clock.day_start(stop) or date.epoch(now) }, name
  end
  if not options.tstart and not options.tend then return nil end
  return { from = options.tstart and moment(options.tstart, now) or -math.huge,
    to = options.tend and moment(options.tend, now) or math.huge }
end

local function plain_title(heading)
  return (links.plain(address.title(heading)):gsub("|", "\\vert{}"))
end

local function is_true(value) return value ~= nil and value ~= "no" end

local function under(outline, heading, options)
  if options.scope == "subtree" then return heading end
  local level = type(options.scope) == "string" and options.scope:match("^tree(%d*)$")
  if not level then return nil end
  while heading and heading.level > (tonumber(level) or 1) do heading = heading.parent end
  return heading
end

local function archive_of(path)
  local name = path .. "_archive"
  local entry = index.get(name)
  if entry then return entry end
  local lines = vim.uv.fs_stat(name) and disk_lines(name)
  if not lines then return nil end
  local settings = config.for_lines(lines, name)
  return { path = name, outline = parse.outline(lines, settings), settings = settings }
end

local function places(options, here)
  local scope = options.scope or "file"
  if type(scope) == "table" or scope == "agenda" or scope == "agenda-with-archives" then
    local out = {}
    local unread = index.unread()
    if type(scope) ~= "table" then
      if unread then refuse(unread) end
      for _, entry in ipairs(index.entries("files")) do
        if not entry.path:find("_archive$") then
          out[#out + 1] = entry
          out[#out + 1] = scope == "agenda-with-archives" and archive_of(entry.path) or nil
        end
      end
      return out, true
    end
    for _, name in ipairs(scope) do
      if not name:find("^[/~]") then name = vim.fs.joinpath(vim.fs.dirname(here.path), name) end
      local entry = index.get(vim.fs.normalize(name))
      if not entry then refuse(unread or ("%s is not one of the Org files"):format(name)) end
      out[#out + 1] = entry
    end
    return out, true
  end
  if scope == "file-with-archives" then return { here, archive_of(here.path) }, true end
  if scope ~= "file" and scope ~= "subtree" and not scope:find("^tree%d*$") then
    refuse((":scope %s is not known. Use file, subtree, tree, agenda or a list of files"):format(scope))
  end
  return { here }, false
end

local function limited(entry, pieces, top, options)
  local test, problem
  if options.match then
    test, problem = query.match(options.match)
    if not test then refuse(":match " .. options.match .. ": " .. problem) end
  end
  local records = test and query.of_entry(entry)
  return vim.tbl_filter(function(piece)
    local heading = piece.heading
    if top and not (heading and heading.row >= top.row and heading.row < top.subtree_end) then return false end
    return heading ~= nil and (not test or test(records[heading.index]))
  end, pieces)
end

local function link_to(entry, heading, here, title)
  local target = require("straps-org.follow").link_to(entry, heading, here.path)
  if not target then return title end
  if target:find("|", 1, true) then return title end
  return require("straps-org.follow").written(target, title)
end

local function names_of(value)
  return type(value) == "table" and value or value and vim.split(value, "[%s,]+", { trimempty = true }) or {}
end

local SPECIAL = {
  CATEGORY = function(record) return record.category end,
  TODO = function(record) return record.state end,
  PRIORITY = function(record) return record.heading.priority end,
  ITEM = function(record) return record.title end,
  TAGS = function(record) return table.concat(record.heading.tags, ":") end,
  ALLTAGS = function(record) return table.concat(record.tags, ":") end,
  FILE = function(record) return record.path end,
}

local function value_of(record, name)
  local special = SPECIAL[name:upper()]
  local value = special and special(record) or parse.property(parse.properties(record.outline, record.heading), name) or ""
  return (tostring(value):gsub("|", "\\vert{}"))
end

local function deepest(found, levels)
  local out = 1
  for _, each in ipairs(found) do
    for _, heading in ipairs(each.entry.outline.headings) do
      if heading.level <= levels and each.sums.total[heading.index] > 0 then out = math.max(out, heading.level) end
    end
  end
  return out
end

local function one_table(options, here, range, now)
  local list, several = places(options, here)
  local levels = math.max(0, tonumber(options.maxlevel) or 2)
  local compact, share, tags = is_true(options.compact), options.formula == "%", is_true(options.tags)
  local names, show_files = names_of(options.properties), several and not is_true(options.hidefiles)
  local show_level = is_true(options.level)
  local found, all = {}, 0
  for _, entry in ipairs(list) do
    local top = under(entry.outline, here.heading, options)
    if options.scope and not several and options.scope ~= "file" and not top then refuse("the table is not below a heading") end
    local sums = clock.sums(entry.outline, limited(entry, clock.pieces(entry.outline, range, now), top, options))
    local function lists(heading) return not top or heading.row >= top.row and heading.row < top.subtree_end end
    if sums.all > 0 or several and not is_true(options.fileskip0) then
      found[#found + 1] = { entry = entry, sums = sums, lists = lists }
    end
    all = all + sums.all
  end
  local lines, columns = {}, compact and 1 or deepest(found, levels)
  local function add(file, tag_text, values, title, level, minutes, strong)
    local cells = {}
    if show_files then cells[#cells + 1] = file end
    if show_level then cells[#cells + 1] = strong and "" or tostring(level) end
    if tags then cells[#cells + 1] = tag_text end
    for position = 1, #names do cells[#cells + 1] = values[position] or "" end
    cells[#cells + 1] = title
    for column = 1, columns do
      local time = column == math.min(level, columns) and clock.text(minutes) or ""
      cells[#cells + 1] = time ~= "" and strong and "*" .. time .. "*" or time
    end
    if share then cells[#cells + 1] = ("%.1f"):format(all > 0 and minutes * 100 / all or 0) end
    lines[#lines + 1] = "| " .. table.concat(cells, " | ") .. " |"
  end
  local head = {}
  if show_files then head[1] = "File" end
  if show_level then head[#head + 1] = "L" end
  if tags then head[#head + 1] = "Tags" end
  vim.list_extend(head, names)
  vim.list_extend(head, { "Headline", "Time" })
  for _ = 2, columns do head[#head + 1] = "" end
  if share then head[#head + 1] = "%" end
  lines[1], lines[2] = "| " .. table.concat(head, " | ") .. " |", "|-|"
  add("", "", {}, "*Total time*", 1, all, true)
  for position, each in ipairs(found) do
    local outline, sums = each.entry.outline, each.sums
    if position == 1 or several then lines[#lines + 1] = "|-|" end
    if show_files then add(vim.fs.basename(each.entry.path):gsub("|", "\\vert{}"), "", {}, "*File time*", 1, sums.all, true) end
    local records = (tags or #names > 0) and query.of_entry(each.entry)
    for _, heading in ipairs(outline.headings) do
      local minutes = sums.total[heading.index]
      if minutes > 0 and heading.level <= levels and each.lists(heading) then
        local title = plain_title(heading)
        if is_true(options.link) then title = link_to(each.entry, heading, here, title) end
        if heading.level > 1 then title = "\\_" .. ("  "):rep(heading.level - 1) .. title end
        local record = records and records[heading.index]
        local values = vim.tbl_map(function(name) return value_of(record, name) end, names)
        add("", tags and table.concat(record.tags, ", ") or "", values, title, heading.level, minutes)
      end
    end
  end
  return tables.write(tables.read(lines)), all
end

local STEPS = { day = "Daily report", week = "Weekly report", month = "Monthly report", quarter = "Quarterly report",
  year = "Yearly report", semimonth = "Semimonthly report" }

local function step_end(options, day)
  local year, month, number = date.from_day_number(day)
  if options.step == "day" then return day + 1 end
  if options.step == "week" then return first_of_week(day, tonumber(options.wstart) or config.options().agenda.week_start) + 7 end
  if options.step == "semimonth" and number < 16 then return date.day_number(year, month, 16) end
  if options.step == "quarter" then return date.day_number(year, math.floor((month - 1) / 3) * 3 + 4, 1) end
  if options.step == "year" then return date.day_number(year + 1, 1, 1) end
  return date.day_number(year, month + 1, 1)
end

local function stepped(options, here, range, now)
  if not STEPS[options.step] then refuse((":step %s is not day, week, semimonth, month, quarter or year"):format(options.step)) end
  if not range or range.from == -math.huge or range.to == math.huge then refuse(":step needs a :block, or :tstart and :tend") end
  local out, at = {}, os.date("*t", range.from)
  local day, count = date.day_number(at.year, at.month, at.day), 0
  while clock.day_start(day) < range.to do
    local after = step_end(options, day)
    count = count + 1
    if count > 400 then refuse("the table would have more than 400 parts") end
    local part = { from = math.max(range.from, clock.day_start(day)), to = math.min(range.to, clock.day_start(after)) }
    local lines, sum = one_table(options, here, part, now)
    if sum > 0 or not is_true(options.stepskip0) then
      local y, m, d = date.from_day_number(day)
      vim.list_extend(out, { "", ("%s: %s"):format(STEPS[options.step], date.format({ active = false, year = y, month = m, day = d })) })
      vim.list_extend(out, lines)
    end
    day = after
  end
  return out
end

function M.table(text, here, now)
  local options, unknown = M.parameters(text)
  now = now or clock.now()
  local ok, result = xpcall(function()
    local range, name = period(options, now)
    if options.step then return stepped(options, here, range, now) end
    local stamp = date.format(vim.tbl_extend("force", now, { active = false }))
    local caption = ("#+CAPTION: Clock summary at %s%s"):format(stamp, name and ", for " .. name .. "." or "")
    return vim.list_extend({ caption }, (one_table(options, here, range, now)))
  end, function(err) return type(err) == "table" and err or debug.traceback(err) end)
  if ok then return result, #unknown > 0 and ("not used: %s"):format(table.concat(unknown, ", ")) or nil end
  if type(result) == "table" then return nil, result.message end
  error(result, 0)
end

M.writers = {}

function M.writers.clocktable(text, here) return M.table(text, here) end

function M.writers.columnview(text, here) return require("straps-org.columns").block(text, here) end

function M.define(kit)
  local function block_at(ctx, section)
    local from = ctx.heading and ctx.heading.row + 1 or 0
    local function visit(nodes)
      for _, node in ipairs(nodes or {}) do
        if ctx.row >= node.row and ctx.row < node.end_row then
          if node.type == "dynamic" then return node end
          return visit(node.children)
        end
      end
    end
    return ctx.row >= from and visit((section or parse.section(ctx.state.outline, ctx.heading)).elements) or nil
  end

  local function write(ctx, node)
    local lines = ctx.state.outline.lines
    local indent, name, text = lines[node.row + 1]:match("^([ \t]*)%S+[ \t]+(%S+)(.*)$")
    local writer = name and M.writers[name:lower()]
    if not writer then
      return false, ("only %s blocks are updated"):format(table.concat(vim.fn.sort(vim.tbl_keys(M.writers)), " and "))
    end
    local here = { path = paths.resolve(kit.path(ctx)) or kit.path(ctx), outline = ctx.state.outline,
      settings = ctx.state.settings, heading = ctx.heading }
    local new, problem = writer(text, here)
    if not new then return false, problem end
    local size = #new
    for row = node.row + 1, node.end_row - 2 do
      if lines[row + 1]:find("^[ \t]*#%+[Tt][Bb][Ll][Ff][Mm]:") then new[#new + 1] = vim.trim(lines[row + 1]) end
    end
    if #new > size then
      local note
      new, note = require("straps-org.formulas").in_lines(ctx, new)
      problem = problem and note and problem .. ". " .. note or problem or note
    end
    for position, line in ipairs(new) do new[position] = line ~= "" and indent .. line or line end
    if not vim.deep_equal(new, vim.list_slice(lines, node.row + 2, node.end_row - 1)) then
      api_set(ctx, node.row + 1, node.end_row - 1, new)
    end
    return true, problem
  end

  local function update(ctx, node)
    kit.need_modifiable(ctx)
    local ok, problem = write(ctx, node)
    if not ok then kit.stop(problem) end
    if problem then kit.say(problem) end
  end

  M.block_at, M.write = block_at, write

  kit.define("update", { "u" }, "work out the table, block or clock line again", function(ctx)
    if not ctx.on_heading then
      local node = block_at(ctx)
      if node then return update(ctx, node) end
      if require("straps-org.formulas").update(ctx) then return end
      kit.need_modifiable(ctx)
      local ok, problem = clock.retotal(ctx.buf, ctx.row)
      if ok then return end
      if problem then kit.stop(problem) end
    end
    kit.stop("the cursor is not on a clock line, in a table or in a block")
  end)

  local function new_block(ctx, line, about)
    kit.need_modifiable(ctx)
    local outline = ctx.state.outline
    local section = parse.section(outline, ctx.heading)
    local first = structure.body_range(outline, ctx.heading, section)
    local row = math.max(first, ctx.row + 1)
    for _, node in ipairs(section.elements) do
      if ctx.row >= (node.affiliated_row or node.row) and ctx.row < node.end_row then row = math.max(first, node.end_row) end
    end
    if row < #outline.lines and row > 0 and outline.lines[row]:find("^[ \t]*$") and row - 1 > ctx.row then row = row - 1 end
    api_set(ctx, row, row, { line, "#+END:" })
    local now = kit.now(ctx, row)
    local node = block_at(now)
    if not node or node.row ~= row then
      api_set(ctx, row, row + 2, {})
      kit.stop(about .. " cannot stand here")
    end
    update(now, node)
    kit.go(ctx, row, 0)
  end

  kit.define("clock_table", { "wt" }, "new clock table here", function(ctx)
    new_block(ctx, "#+BEGIN: clocktable :scope " .. (ctx.heading and "subtree" or "file") .. " :maxlevel 3", "a clock table")
  end)
  kit.define("columns_block", { "wv" }, "new table of properties here", function(ctx)
    new_block(ctx, "#+BEGIN: columnview :hlines 1 :id " .. (ctx.heading and "local" or "global"), "a table of properties")
  end)
end

return M
