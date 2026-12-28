local address = require("straps-org.address")
local calendar = require("straps-org.calendar")
local clock = require("straps-org.clock")
local config = require("straps-org.config")
local date = require("straps-org.date")
local datetree = require("straps-org.datetree")
local disk = require("straps-org.disk")
local edit = require("straps-org.edit")
local lists = require("straps-org.lists")
local follow = require("straps-org.follow")
local index = require("straps-org.index")
local jump = require("straps-org.jump")
local look = require("straps-org.look")
local marks = require("straps-org.marks")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local refile = require("straps-org.refile")
local structure = require("straps-org.structure")
local targets = require("straps-org.targets")
local texts = require("straps-org.text")
local templates = require("straps-org.templates")
local tutorial = require("straps-org.tutorial")

local M = {}
local api, fn = vim.api, vim.fn

local open, last, folder, count = {}, nil, nil, 0

local function say(message, level) messages.answer("Org: " .. message, level) end

local Cancelled = {}

local function wait(start)
  local thread = coroutine.running()
  local value, answered, waiting = nil, false, false
  start(function(answer)
    if answered then return end
    value, answered = answer, true
    if waiting then
      coroutine.resume(thread)
    end
  end)
  if not answered then
    waiting = true
    coroutine.yield()
  end
  if value == nil then error(Cancelled, 0) end
  return value
end

local function ask_text(prompt, default)
  return wait(function(done) vim.ui.input({ prompt = prompt .. ": ", default = default }, done) end)
end

local function ask_choice(prompt, default, choices)
  local list = default ~= "" and { default } or {}
  for _, each in ipairs(choices) do if not vim.tbl_contains(list, each) then list[#list + 1] = each end end
  return wait(function(done) vim.ui.select(list, { prompt = prompt }, done) end)
end

local function ask_date(prompt, base)
  local text = wait(function(done) calendar.ask({ prompt = prompt, base = base, empty = "today" }, done) end)
  local found = require("straps-org.when").read(text:find("%S") and text or "today", calendar.today(), base)
  if not found then error({ message = ('"%s" is not a date'):format(text) }, 0) end
  return date.at(found, 0)
end

local function ask_tags(prompt)
  return wait(function(done)
    vim.ui.input({ prompt = prompt .. ": ", completion = "customlist,v:lua.require'straps-org.actions'.complete_tags" }, done)
  end)
end

local function stamp(day, letter)
  local value = { active = letter:lower() == "t", year = day.year, month = day.month, day = day.day }
  if letter == "T" or letter == "U" then value.hour, value.minute = day.hour, day.minute end
  return date.format(value)
end

local function register(name)
  local ok, text = pcall(fn.getreg, name)
  return ok and (text:gsub("\n$", "")) or ""
end

local function origin_link(origin, target, described)
  if not origin.link then return "" end
  local link = follow.target_of(origin.link, target)
  if not link then return described and origin.link.title or "" end
  return described and follow.written(link, origin.link.title) or link
end

local function running_clock(is_needed)
  local unread = index.unread()
  local one = clock.running()[1]
  local missing = unread or (one or not is_needed) and index.unreadable()
  if missing then say("a clock that runs in another file is not known: " .. missing) end
  return one, unread
end

local function clocked(target, described)
  local one = running_clock()
  if not one then return "" end
  if not described then return address.title(one.heading) end
  local link = follow.link_to(index.get(one.path), one.heading, target)
  return link and follow.written(link, address.title(one.heading)) or address.title(one.heading)
end

local SIMPLE = {
  f = function(job) return job.origin.path and vim.fs.basename(job.origin.path) or "" end,
  F = function(job) return job.origin.path or "" end,
  n = function() return vim.env.USER or vim.env.USERNAME or "" end,
  x = function() return register("+") end,
  c = function() return register('"') end,
  i = function(job) return job.origin.selection or "" end,
  a = function(job) return origin_link(job.origin, job.path, true) end,
  l = function(job) return origin_link(job.origin, job.path, true) end,
  L = function(job) return origin_link(job.origin, job.path, false) end,
  A = function(job)
    if not job.origin.link then return "" end
    local link = follow.target_of(job.origin.link, job.path)
    if not link then return job.origin.link.title or "" end
    return follow.written(link, ask_text("Text of the link", job.origin.link.title))
  end,
  k = function(job) return clocked(job.path, false) end,
  K = function(job) return clocked(job.path, true) end,
}
for letter in ("tTuU"):gmatch(".") do SIMPLE[letter] = function(job) return stamp(job.now, letter) end end

local function run_lua(code, job)
  local run, problem = loadstring("return " .. code)
  if not run then run, problem = loadstring(code) end
  if not run then error({ message = ("%%(%s): %s"):format(code, problem) }, 0) end
  local ok, result = pcall(run, job.now)
  if not ok then error({ message = ("%%(%s): %s"):format(code, result) }, 0) end
  if type(result) == "number" then return texts.number(result) end
  return result == nil and "" or tostring(result)
end

local ASK = {
  C = function(prompt) return ask_choice(prompt, "",
    vim.tbl_filter(function(text) return text ~= "" end, { register("+"), register("*"), register('"') })) end,
  L = function(prompt, job) return follow.written(ask_text(prompt, job.origin.link and follow.target_of(job.origin.link, job.path))) end,
}
for letter in ("tTuU"):gmatch(".") do
  ASK[letter] = function(prompt, job)
    local day = ask_date(prompt, job.now)
    if not day.hour and (letter == "T" or letter == "U") then day.hour, day.minute = job.now.hour, job.now.minute end
    day.active, day.source, day.stop = letter:lower() == "t", nil, nil
    if letter == "t" or letter == "u" then day.hour, day.minute, day.end_hour, day.end_minute = nil, nil, nil, nil end
    return date.format(day)
  end
end
for letter in ("gG"):gmatch(".") do
  ASK[letter] = function(prompt)
    local tags = vim.split(vim.trim(ask_tags(prompt)), "[%s:]+", { trimempty = true })
    return #tags > 0 and ":" .. table.concat(tags, ":") .. ":" or ""
  end
end

local PROMPTS = { t = "Date", T = "Date and time", u = "Date", U = "Date and time", g = "Tags", G = "Tags", C = "Clipboard", L = "Link" }

local function with_dates(text, job)
  return (text:gsub("%%([tTuU])", function(letter) return stamp(job.now, letter) end)
    :gsub("%%<([^>]+)>", function(format) return datetree.format(format, job.now) end))
end

local function answer(token, job)
  job.answered = true
  local parts = vim.tbl_map(function(part) return with_dates(part, job) end, vim.split(token.question, "|", { plain = true }))
  local prompt, default = parts[1] ~= "" and parts[1] or PROMPTS[token.letter] or "Text", parts[2] or ""
  if token.letter == "p" then
    local value = #parts > 2 and ask_choice(prompt, default, vim.list_slice(parts, 3)) or ask_text(prompt, default)
    job.properties[#job.properties + 1] = { name = prompt, value = value }
    return ""
  end
  if ASK[token.letter] then return ASK[token.letter](prompt, job) end
  if #parts > 2 then return ask_choice(prompt, default, vim.list_slice(parts, 3)) end
  return ask_text(prompt, default)
end

local function file_text(path)
  local ok, lines = pcall(fn.readfile, vim.fs.normalize(path))
  if not ok then error({ message = path .. " cannot be read" }, 0) end
  return table.concat(lines, "\n")
end

function M.expand(text, job)
  local out, answers, cursor = {}, {}, nil
  for _, token in ipairs(templates.tokens(text)) do
    local value = token.text
    if token.kind == "cursor" then
      cursor, value = cursor or #table.concat(out), ""
    elseif token.kind == "lua" then
      value = run_lua(token.code, job)
    elseif token.kind == "format" then
      value = datetree.format(token.format, job.now)
    elseif token.kind == "file" then
      value = file_text(token.path)
    elseif token.kind == "answer" then
      value = answers[token.number] or ""
    elseif token.kind == "simple" then
      value = SIMPLE[token.letter](job)
      if token.letter == "i" and value:find("\n") then
        value = value:gsub("\n", "\n" .. (table.concat(out):match("([^\n]*)$"):gsub("%%", "%%%%")))
      end
    elseif token.kind == "ask" then
      value = answer(token, job)
      if token.letter == "" then answers[#answers + 1] = value end
    end
    out[#out + 1] = value
  end
  return table.concat(out), cursor
end

local function notes_file()
  local options = config.options()
  if options.notes then return options.notes end
  for _, place in ipairs(options.files) do
    local path = place.path or place.text
    if path and path:find("%.org$") then return path end
    if path and not path:find("[*?]") then return vim.fs.joinpath(path, "notes.org") end
  end
  error({ message = "there is no file for new notes. Set notes or files in the setup" }, 0)
end

local function called(value, job)
  if not vim.is_callable(value) then return value end
  local ok, result = pcall(value, job.now)
  if not ok then error({ message = "a function of the template failed: " .. tostring(result) }, 0) end
  return result
end

local function target_of(template, job)
  if template.clock then
    local one, unread = running_clock(true)
    if not one then
      error({ message = unread or index.nothing("no clock is running, and the template writes below the running task") }, 0)
    end
    return { path = one.path, titles = address.path(one.heading), outline = one.outline, heading = one.heading, start = one.start,
      name = address.title(one.heading) }
  end
  local file = called(template.file, job)
  if file and type(file) ~= "string" then error({ message = "the function file of the template did not return a path" }, 0) end
  file = file and vim.trim(file):gsub("%%<([^>]+)>", function(format) return datetree.format(format, job.now) end)
  if file == "" then error({ message = "the template gives an empty file name" }, 0) end
  local path = fn.fnamemodify(file and vim.fs.normalize(file) or notes_file(), ":p")
  if fn.isdirectory(path) == 1 then error({ message = path .. " is a directory. The template needs a file" }, 0) end
  local heading = called(template.heading, job)
  if heading ~= nil and type(heading) ~= "string" and not (vim.islist(heading) and #heading > 0
    and vim.iter(heading):all(function(each) return type(each) == "string" end)) then
    error({ message = "the function heading of the template did not return a title or titles" }, 0)
  end
  local tree = template.datetree == true and {} or template.datetree or nil
  return { path = paths.resolve(path) or path, heading = type(heading) == "string" and { heading } or heading,
    after = template.after, tree = tree,
    place = template.place, day = job.day or job.now }
end

local function text_of(path)
  local entry = index.fresh(path)
  if entry then return entry.outline, entry.settings, true end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and paths.resolve(api.nvim_buf_get_name(buf)) == path then
      local state = require("straps-org.draw").parsed(buf)
      return state.outline, state.settings, true
    end
  end
  local exists = vim.uv.fs_stat(path) ~= nil
  local lines, problem = {}, nil
  if exists then
    local bytes, unread = disk.read(path)
    lines, problem = bytes and disk.decode(bytes), unread
    if not lines then
      error({ message = ("%s cannot be used: %s"):format(path, problem or select(2, disk.decode(bytes)) or "it cannot be read") }, 0)
    end
  end
  local settings = config.for_lines(lines, path)
  return parse.outline(lines, settings), settings, exists
end

local function is_item(line) return line:find("^[-+][ \t]") ~= nil or line:find("^%d+[.)][ \t]") ~= nil end

local function renumbered(settings, lines, row)
  local ok, result = pcall(lists.renumber, parse.outline(lines, settings), settings, row)
  return ok and result and (result.lines or result) or lines
end

local function with_empty(text, empty)
  local out = {}
  for _ = 1, empty and empty.before or 0 do out[#out + 1] = "" end
  vim.list_extend(out, text)
  for _ = 1, empty and empty.after or 0 do out[#out + 1] = "" end
  return out
end

local function merged(settings, body, text, place, empty)
  local first = place == "first"
  local elements = parse.section(parse.outline(body, settings), nil).elements
  local row, numbered, joined = first and 0 or #body, nil, false
  if text[1]:find("^[ \t]*|") then
    local found = vim.iter(elements):find(function(node) return node.type == "table" end)
    if found then
      local at, stop = found.row, found.row
      while stop < found.end_row and body[stop + 1]:find("^[ \t]*|") do stop = stop + 1 end
      if first then
        for each = at, stop - 1 do
          if body[each + 1]:find("^[ \t]*|%-") and each > at then
            at = each + 1
            break
          end
        end
      end
      row, joined = first and at or stop, true
    end
  elseif is_item(text[1]) then
    local found = vim.iter(elements):find(function(node) return node.type == "list" end)
    if found then
      row, joined = first and found.row or found.end_row, true
      while not first and row > found.row and not body[row]:find("%S") do row = row - 1 end
      local indent = body[found.row + 1]:match("^[ \t]*")
      text = vim.tbl_map(function(line) return line ~= "" and indent .. line or line end, text)
      numbered = text[1]:find("^[ \t]*%d+[.)]") and body[found.row + 1]:find("^[ \t]*%d+[.)]") and row or nil
    end
  end
  local out = vim.list_slice(body, 1, row)
  vim.list_extend(out, joined and text or with_empty(text, empty))
  vim.list_extend(out, body, row + 1)
  return numbered and renumbered(settings, out, numbered) or out
end

local function place_after(outline, settings, target, text, is_entry, empty)
  local pattern, found = vim.regex(target.after), nil
  for row, line in ipairs(outline.lines) do
    if pattern:match_str(line) then
      found = row - 1
      break
    end
  end
  if not found then error({ message = ('no line matches "%s"'):format(target.after) }, 0) end
  local heading = parse.at(outline, found)
  local on_heading = heading ~= nil and heading.row == found
  if is_entry then
    return { op = "insert", at = address.of(outline, heading), place = heading and not on_heading and "first" or "last",
      lines = text, empty = empty }
  end
  local body, rows = structure.body(outline, heading), structure.body_rows(outline, heading)
  local at = on_heading and 0 or nil
  for position, row in ipairs(rows) do if row == found then at = position end end
  if not at then error({ message = "text cannot stand after the line " .. found + 1 }, 0) end
  local out = vim.list_slice(body, 1, at)
  vim.list_extend(out, with_empty(text, empty))
  vim.list_extend(out, body, at + 1)
  if text[1]:find("^%d+[.)][ \t]") then out = renumbered(settings, out, at + (empty and empty.before or 0)) end
  return { op = "body", at = address.of(outline, heading), lines = out, as_is = true }
end

function M.operation(outline, settings, target, text, empty)
  local is_entry = text[1]:find("^%*+ ") ~= nil
  if target.after then return place_after(outline, settings, target, text, is_entry, empty) end
  local found = { missing = {} }
  if target.titles then
    local ok, heading = address.find(outline, target.address)
    if not ok then error({ message = ('"%s" changed meanwhile: %s'):format(target.name, heading.message) }, 0) end
    found.parent = heading
  elseif target.heading then
    found = datetree.path(outline, target.heading, settings)
  end
  if target.tree then
    local titles = datetree.titles(target.tree.kind, target.day)
    if #found.missing > 0 then found.missing = vim.list_extend(vim.list_slice(found.missing), titles)
    else found = datetree.place(outline, found.parent, target.tree, target.day) end
  end
  local place = target.place or target.tree and target.tree.reversed and "first" or "last"
  if #found.missing > 0 then
    local lines = datetree.nested(found.missing, is_entry and text or with_empty(text, empty))
    if found.before then return { op = "insert", at = address.of(outline, found.before), place = "before", lines = lines } end
    return { op = "insert", at = address.of(outline, found.parent), place = "last", lines = lines }
  end
  if is_entry then return { op = "insert", at = address.of(outline, found.parent), place = place, lines = text, empty = empty } end
  local body = merged(settings, structure.body(outline, found.parent), text, place, empty)
  return { op = "body", at = address.of(outline, found.parent), lines = body, as_is = true }
end

local function trimmed(lines)
  local from, to = 1, #lines
  while from <= to and not lines[from]:find("%S") do from = from + 1 end
  while to >= from and not lines[to]:find("%S") do to = to - 1 end
  return vim.list_slice(lines, from, to)
end

local function where_text(target)
  local parts = { targets.name(target.path) }
  vim.list_extend(parts, target.titles or target.heading or {})
  if target.tree then parts[#parts + 1] = datetree.titles(target.tree.kind, target.day)[#datetree.titles(target.tree.kind, target.day)] end
  if target.after then parts[#parts + 1] = "after " .. target.after end
  return table.concat(parts, " › ")
end

local function leveled(line) return (line:gsub("^%*+ ", "")) end

local function kept(template, target, text, result, old)
  local outline = text_of(target.path)
  local found = result.results[1]
  local row = (found.line or 1) - 1
  while text[1]:find("^%*+ ") == nil and outline.lines[row + 1] and outline.lines[row + 1] == old[row + 1] do row = row + 1 end
  local wanted = leveled(text[1])
  for at = row, #outline.lines - 1 do
    if leveled(outline.lines[at + 1]) == wanted then
      row = at
      break
    end
  end
  local heading = parse.at(outline, row)
  last = { path = target.path, titles = heading and address.path(heading), row = row }
  local title = text[1]:find("^%*+ ") and heading and address.title(heading) or vim.trim(text[1])
  say(("kept in %s"):format(where_text(target)), vim.log.levels.INFO)
  pcall(api.nvim_exec_autocmds, "User", { pattern = "StrapsOrgCaptured", modeline = false,
    data = { path = target.path, title = title, line = row + 1 } })
  if template.clock_in and heading then
    require("straps-org.actions").run_at({ path = target.path, address = address.of(outline, heading), win = api.nvim_get_current_win() },
      "clock_in")
  end
  if template.jump then vim.schedule(M.go_to_last) end
end

function M.go_to_last()
  if not jump.open(last.path) then return end
  local outline, row = require("straps-org.draw").parsed(0).outline, last.row
  local best
  for _, heading in ipairs(last.titles and outline.headings or {}) do
    if vim.deep_equal(address.path(heading), last.titles) and (not best or math.abs(heading.row - row) < math.abs(best - row)) then
      best = heading.row
    end
  end
  jump.go({ row = best or row })
end

local function without_heading(text, path)
  local literal = structure.literal_rows(text)
  for row, line in ipairs(text) do
    if not literal[row] and line:find("^%*+ ") then
      return "text above the first heading cannot be kept. Move it below"
    end
  end
  local wrapped = parse.outline(vim.list_extend({ "* x" }, text), config.for_lines({}, path))
  local section = parse.section(wrapped, wrapped.headings[1])
  if section.planning_row or section.properties_row then
    return "dates and properties need a heading. Start with a heading"
  end
  if next((structure.bookkeeping(section))) then return "a CLOCK line or a log needs a heading. Start with a heading" end
end

local function level_with_first(text)
  local literal, least, out = structure.literal_rows(text), #text[1]:match("^%*+"), {}
  for row, line in ipairs(text) do
    local stars = not literal[row] and line:match("^(%*+) ")
    out[row] = stars and #stars < least and ("*"):rep(least) .. line:sub(#stars + 1) or line
  end
  return out
end

local function clocked_heading(outline, target)
  local found, position = {}, nil
  for _, each in ipairs(clock.scan(outline).clocks) do
    local heading = each.at and each.at ~= position and each.start and outline.headings[each.at]
    if heading and date.epoch(each.start) == date.epoch(target.start) and vim.deep_equal(address.path(heading), target.titles) then
      found[#found + 1], position = heading, each.at
    end
  end
  if #found == 1 and not address.of(target.outline, target.heading).id then return found[1] end
  return marks.find_again(target.outline, target.heading, outline)
end

local function write(template, target, lines)
  local text = trimmed(lines)
  if #text > 0 then
    text = structure.escape_literals(text)
    if text[1]:find("^%*+ ") then
      text = level_with_first(text)
    else
      local problem = without_heading(text, target.path)
      if problem then
        say(problem)
        return false
      end
    end
  end
  if #text == 0 then
    say("nothing was written, so nothing is kept")
    return true
  end
  local old = {}
  local ok, operation = pcall(function()
    local outline, settings, exists = text_of(target.path)
    if target.start then
      local heading, problem = clocked_heading(outline, target)
      if not heading then error({ message = problem }, 0) end
      target.address = address.of(outline, heading)
    end
    local made = M.operation(outline, settings, target, text, template.empty_lines)
    local ok, heading = address.find(outline, made.at)
    if not ok then error(heading, 0) end
    made.revisions, old = address.revisions(outline, heading), outline.lines
    return { made = made, exists = exists }
  end)
  if not ok then
    if type(operation) ~= "table" then error(operation, 0) end
    say(operation.message)
    return false
  end
  local result
  edit.apply({ actor = { kind = "user" }, origin = "agenda", file = target.path, create = true, operations = { operation.made },
    permit = function(path, reason, done)
      done(fn.confirm(("%s is protected (%s). Edit it?"):format(path, reason), "&Yes\n&No", 2) == 1) end },
    function(answered) result = answered end)
  if not result.ok then
    say(result.message or result.reason)
    return result.kept ~= nil
  end
  if result.message then say(result.message) end
  local fine, problem = pcall(kept, template, target, text, result, old)
  if not fine then say("the note is kept, but " .. (type(problem) == "table" and problem.message or tostring(problem))) end
  return true
end

local function close(buf)
  local state = open[buf]
  if not state then return end
  open[buf] = nil
  config.lend(state.path, nil)
  require("straps-org.source").close_unchanged(buf)
  local back, was_here = state.back, api.nvim_get_current_buf() == buf
  local cursor = api.nvim_win_is_valid(back) and api.nvim_win_get_cursor(back)
  local mode = api.nvim_get_mode().mode
  if was_here and mode:find("^ni") or state.left_typing and not was_here and mode:find("^[iR]") then
    vim.cmd("stopinsert")
  elseif was_here and mode:find("^[iR]") then
    api.nvim_create_autocmd("InsertLeave", { once = true, callback = vim.schedule_wrap(function()
      if not cursor or api.nvim_get_current_win() ~= back then return end
      if vim.deep_equal(api.nvim_win_get_cursor(back), { cursor[1], cursor[2] - 1 }) then api.nvim_win_set_cursor(back, cursor) end
    end) })
    vim.cmd("stopinsert")
  end
  vim.bo[buf].modified = false
  for _, win in ipairs(fn.win_findbuf(buf)) do pcall(api.nvim_win_close, win, true) end
  if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
  if was_here and api.nvim_win_is_valid(back) then api.nvim_set_current_win(back) end
end

function M.is_open(buf) return open[buf] ~= nil end

function M.target_path(buf) return buf and open[buf] and open[buf].target.path or nil end

M.file_of = M.target_path

local function has_open_block(buf)
  if not require("straps-org.source").unwritten(buf) then return false end
  say("an open block of this note has changes. Write or drop it first")
  return true
end

function M.finish(buf, target)
  buf = buf or api.nvim_get_current_buf()
  local state = open[buf]
  if not state or state.kept or has_open_block(buf) then return end
  state.kept = true
  if not write(state.template, target or state.target, api.nvim_buf_get_lines(buf, 0, -1, false)) then
    state.kept = nil
    return
  end
  vim.bo[buf].modified = false
  close(buf)
end

function M.cancel(buf)
  buf = buf or api.nvim_get_current_buf()
  if has_open_block(buf) then return end
  close(buf)
  say("nothing was kept", vim.log.levels.INFO)
end

function M.move(buf)
  buf = buf or api.nvim_get_current_buf()
  if open[buf] then open[buf].choosing = true end
  local function done() if open[buf] then open[buf].choosing = nil end end
  refile.choose("Keep below", nil, function(chosen)
    done()
    local heading, problem, entry = refile.now(chosen)
    if problem then return say(problem) end
    M.finish(buf, { path = chosen.path, titles = chosen.titles, address = heading and address.of(entry.outline, heading),
      name = chosen.name })
  end, done, open[buf] and open[buf].target.path)
end

local function open_window(buf)
  local state = open[buf]
  local count = api.nvim_buf_line_count(buf)
  local width = math.max(30, math.min(100, vim.o.columns - 6))
  local height = math.max(3, math.min(math.max(count + 4, 10), vim.o.lines - 6))
  local edge = look.gradient("You", 1)
  local win = api.nvim_open_win(buf, true, { relative = "editor", row = math.max(0, math.floor((vim.o.lines - height) / 2) - 2),
    col = math.floor((vim.o.columns - width) / 2), width = width, height = height, style = "minimal", border = "rounded", zindex = 60,
    title = { { " ⟦ ", edge }, { state.template.about, "StrapsOrgTitle" }, { " ⟧━━ ", edge },
      { where_text(state.target) .. " ", "StrapsOrgDim" } },
    footer = { { " C-c C-c ", "StrapsOrgSoon" }, { "keep ", "StrapsOrgDim" },
      { " C-c C-r ", "StrapsOrgSoon" }, { "keep elsewhere ", "StrapsOrgDim" },
      { " C-c C-k ", "StrapsOrgSoon" }, { "drop ", "StrapsOrgDim" } } })
  vim.wo[win][0].foldenable, vim.wo[win][0].winhighlight = false, "NormalFloat:Normal"
  vim.wo[win].winfixbuf = true
  return win
end

local function hidden(buf)
  local state = open[buf]
  if not state or state.kept or not api.nvim_buf_is_valid(buf) or fn.getcmdwintype() ~= "" then return end
  if #fn.win_findbuf(buf) > 0 then
    state.left_hidden = nil
    return
  end
  if state.left_hidden then return end
  if not vim.bo[buf].modified and not require("straps-org.source").unwritten(buf) then return M.cancel(buf) end
  local now = vim.uv.now()
  state.opened = vim.tbl_filter(function(time) return now - time < 2000 end, state.opened or {})
  if #state.opened >= 3 then
    state.left_hidden, vim.bo[buf].buflisted = true, true
    return messages.show(("Org: something closes the window of the note again and again. :sbuffer %d shows the note"):format(buf))
  end
  table.insert(state.opened, now)
  open_window(buf)
  say("the note is still open. C-c C-k drops it")
end

local function show(template, target, text, cursor, changed)
  look.setup()
  folder, count = folder or fn.tempname(), count + 1
  fn.mkdir(folder, "p")
  local buf, path = api.nvim_create_buf(true, false), ("%s/capture-%d.org"):format(paths.resolve(folder) or folder, count)
  local back = api.nvim_get_current_win()
  local lines = vim.split(text, "\n", { plain = true })
  vim.bo[buf].swapfile, vim.bo[buf].undofile = false, false
  vim.b[buf].straps_org_capture = true
  api.nvim_buf_set_name(buf, path)
  local lender, _, exists = text_of(target.path)
  config.lend(path, exists and lender.lines or nil, target.path)
  local levels = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].undolevels = levels
  vim.bo[buf].bufhidden, vim.bo[buf].buflisted, vim.bo[buf].modified = "hide", false, changed == true
  open[buf] = { template = template, target = target, path = path, back = back }
  local win = open_window(buf)
  api.nvim_create_autocmd({ "BufWriteCmd", "FileWriteCmd" }, { buffer = buf, callback = function(event)
    local state = open[buf]
    if not state or state.kept or state.choosing or has_open_block(buf) then return end
    if event.match ~= path or event.event == "FileWriteCmd" then
      if api.nvim_buf_get_name(buf) ~= path then api.nvim_buf_set_name(buf, path) end
      return say("nothing was written. A plain :w keeps the note")
    end
    if api.nvim_get_current_buf() == buf and api.nvim_get_mode().mode:find("^[iR]") then
      return say("the note is not kept while you type. C-c C-c keeps it")
    end
    state.kept = true
    if not write(state.template, state.target, api.nvim_buf_get_lines(buf, 0, -1, false)) then
      state.kept, vim.bo[buf].modified = nil, true
      return
    end
    local target_buf = jump.buffer_of(state.target.path)
    vim.bo[buf].modified, vim.bo[buf].modifiable = target_buf ~= nil and vim.bo[target_buf].modified, false
    vim.schedule(function() close(buf) end)
  end })
  api.nvim_create_autocmd("BufLeave", { buffer = buf, callback = function()
    if not open[buf] or not api.nvim_get_mode().mode:find("^ni") then return end
    open[buf].left_typing = true
    vim.schedule(vim.schedule_wrap(function() if open[buf] then open[buf].left_typing = nil end end))
  end })
  api.nvim_create_autocmd("BufHidden", { buffer = buf, callback = function() vim.schedule(function() hidden(buf) end) end })
  local watch
  watch = api.nvim_create_autocmd("SafeState", { callback = function()
    if not open[buf] then return pcall(api.nvim_del_autocmd, watch) end
    if #fn.win_findbuf(buf) == 0 or open[buf].left_hidden then hidden(buf) end
  end })
  api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, { buffer = buf, callback = function()
    if open[buf] and not open[buf].kept then say("nothing was kept", vim.log.levels.INFO) end
    open[buf] = nil
    config.lend(path, nil)
    vim.schedule(function()
      if open[buf] or not api.nvim_buf_is_valid(buf) then return end
      for _, each in ipairs(fn.win_findbuf(buf)) do pcall(api.nvim_win_close, each, true) end
      if api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
    end)
  end })
  vim.bo[buf].filetype = "org"
  require("straps-org.view").attach(buf)
  local function map(modes, key, run, about)
    local options = { buffer = buf, desc = "Org: " .. about, nowait = true }
    vim.keymap.set(modes, key, function() require("straps-org.actions").guard(run) end, options)
  end
  map({ "n", "i" }, "<C-c><C-c>", function() M.finish(buf) end, "keep the note")
  map({ "n", "i" }, "<C-c><C-r>", function() M.move(buf) end, "keep the note below another heading")
  map({ "n", "i" }, "<C-c><C-k>", function() M.cancel(buf) end, "drop the note")
  require("straps-org.chord").wait_for_second(buf, { "n", "i" }, "<C-c>")
  local before = text:sub(1, cursor or #text)
  local row = select(2, before:gsub("\n", ""))
  local col = #before:match("([^\n]*)$")
  api.nvim_win_set_cursor(win, { row + 1, col })
  if cursor then if col >= #lines[row + 1] then vim.cmd("startinsert!") else vim.cmd("startinsert") end end
end

local function add_properties(text, cursor, properties)
  if #properties == 0 then return text, cursor end
  local from = text:match("^%s*()%*+ ")
  if not from or from > 1 and text:sub(from - 1, from - 1) ~= "\n" then
    error({ message = "the template asks for a property but does not start with a heading" }, 0)
  end
  local lines = { ":PROPERTIES:" }
  for _, each in ipairs(properties) do lines[#lines + 1] = (":%s: %s"):format(each.name, each.value) end
  local after = text:find("\n", from, true) or #text + 1
  local planned = text:match("^\n[ \t]*%u+:[ \t]*[<%[][^\n]*()", after)
  local word = planned and text:match("^\n[ \t]*(%u+):", after)
  if word == "SCHEDULED" or word == "DEADLINE" or word == "CLOSED" then after = planned end
  local inside = text:match("^\n[ \t]*:[Pp][Rr][Oo][Pp][Ee][Rr][Tt][Ii][Ee][Ss]:[ \t]*()\n", after)
  local block = "\n" .. table.concat(lines, "\n") .. "\n:END:"
  if inside then after, block = inside, "\n" .. table.concat(vim.list_slice(lines, 2), "\n") end
  if cursor and cursor >= after then cursor = cursor + #block end
  return text:sub(1, after - 1) .. block .. text:sub(after), cursor
end

local function begin(template, options)
  local job = { now = clock.now(), origin = options.origin, properties = {} }
  if options.day then
    local year, month, number = date.from_day_number(options.day)
    job.now.year, job.now.month, job.now.day = year, month, number
  end
  local at_once = true
  local thread = coroutine.create(function()
    local ok, err = pcall(function()
      if type(template.datetree) == "table" and template.datetree.pick then
        local day = ask_date("Day", job.now)
        job.now.year, job.now.month, job.now.day = day.year, day.month, day.day
      end
      local target = target_of(template, job)
      job.path = target.path
      text_of(target.path)
      local text = template.template
      text = called(text, job)
      if type(text) == "table" then text = table.concat(text, "\n") end
      if type(text) ~= "string" then error({ message = "the function template did not return text" }, 0) end
      local result, cursor = M.expand(text, job)
      result, cursor = add_properties(result, cursor, job.properties)
      local copies, count = require("straps-org.copies"), 0
      result, cursor, count = copies.renewed_text(result, cursor)
      copies.tell(count)
      local function finish()
        if template.immediate and write(template, target, vim.split(result, "\n", { plain = true })) then return end
        show(template, target, result, cursor, job.answered or template.immediate)
      end
      if at_once then finish() else vim.schedule(finish) end
    end)
    if ok then return end
    if err == Cancelled then return say("nothing was kept", vim.log.levels.INFO) end
    say(type(err) == "table" and err.message or err, vim.log.levels[type(err) == "table" and "WARN" or "ERROR"])
  end)
  coroutine.resume(thread)
  at_once = false
end

function M.origin(selection)
  local name = api.nvim_buf_get_name(0)
  local ok, link = pcall(follow.origin)
  return { path = vim.bo.buftype == "" and name ~= "" and name or nil, link = ok and link or nil, selection = selection }
end

function M.start(keys, options)
  options = options or {}
  options.origin = options.origin or M.origin(options.selection)
  local in_tutorial = tutorial.is_here()
  local all = in_tutorial and tutorial.templates() or config.options().capture
  if fn.getcmdwintype() ~= "" then return say("close the command-line window first") end
  if not keys then
    local list, groups = {}, {}
    for name, one in pairs(all) do
      if one.template then list[#list + 1] = { name = name, keys = { name }, about = one.about } else groups[name] = one.about end
    end
    keys = require("straps-org.menu").read(nil, list, "Capture", groups)
    if not keys then return end
  end
  if not all[keys] or not all[keys].template then
    return say(("there is no template %s%s"):format(tostring(keys), in_tutorial and " in the tutorial. It has only the template t" or ""))
  end
  begin(all[keys], options)
end

function M.selected()
  local mode, one, two = fn.mode(), fn.getpos("v"), fn.getpos(".")
  local lines = fn.getregion(one, two, { type = mode })
  vim.cmd("normal! \27")
  M.start(nil, { selection = table.concat(lines, "\n") })
end

function M.define(kit)
  kit.define("capture", { "c" }, "write a new note or task", function(ctx, keys)
    M.start(keys, { origin = ctx.outside and M.origin() or nil })
  end)
  kit.define("capture_last", { "C" }, "go to the last captured note", function()
    if not last then kit.stop("nothing was captured yet") end
    M.go_to_last()
  end)
end

return M
