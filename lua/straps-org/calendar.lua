local date = require("straps-org.date")
local look = require("straps-org.look")
local strap = require("straps-org.strap")
local when = require("straps-org.when")

local M = {}
local api, fn = vim.api, vim.fn
local NS = api.nvim_create_namespace("straps-org-calendar")
local MONTH = 20
local GAP = 4
local WEEKS = 6
local function key_codes(names)
  local out = {}
  for name in names:gmatch("%S+") do out[vim.keycode("<" .. name .. ">")] = true end
  return out
end
local EDITS = key_codes("Left Right Up Down S-Left S-Right S-Up S-Down C-Left C-Right PageUp PageDown kPageUp kPageDown LeftMouse "
  .. "Home End S-Home S-End C-Home C-End kHome kEnd BS Del kDel C-H C-W C-T C-D C-O C-C Esc")
local TAKES_KEY = key_codes("C-R C-V C-Q C-K C-X C-Bslash")
local EMPTY_LINE = vim.keycode("<C-U>")
local WEEKDAYS = { "Su", "Mo", "Tu", "We", "Th", "Fr", "Sa" }
M.MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" }

local function week_start() return require("straps-org.config").options().agenda.week_start end

function M.today()
  local now = os.date("*t")
  return { year = now.year, month = now.month, day = now.day }
end

local function number(value) return date.day_number(value.year, value.month, value.day) end

function M.weekday_number(day) return (day + 4) % 7 end

local function month_rows(year, month, chosen, today, marks)
  local first, after = date.day_number(year, month, 1), date.day_number(year, month + 1, 1)
  local real_year, real_month = date.from_day_number(first)
  local kind = first <= chosen and chosen < after and "You" or "System"
  local head = { { "⟦ ", look.gradient(kind, 1) }, { M.MONTHS[real_month] .. " " .. real_year, "StrapsOrgTitle" },
    { " ⟧", look.gradient(kind, 1) } }
  local used = strap.width_of(head)
  local rows = { vim.list_extend(head, strap.band(kind, "━", used, MONTH - used, MONTH)) }
  local names = {}
  for index = 0, 6 do names[index + 1] = WEEKDAYS[(week_start() + index) % 7 + 1] end
  rows[2] = { { table.concat(names, " "), "StrapsOrgDim" } }
  local day = first - (M.weekday_number(first) - week_start()) % 7
  for week = 1, WEEKS do
    local row = {}
    for column = 1, 7 do
      local inside = day >= first and day < after
      local group = day == chosen and "StrapsOrgChosen" or day == today and "StrapsOrgSoon" or marks[day] or nil
      row[#row + 1] = { inside and ("%2d"):format(select(3, date.from_day_number(day))) or "  ", inside and group or nil }
      if column < 7 then row[#row + 1] = { " " } end
      day = day + 1
    end
    rows[week + 2] = row
  end
  return rows
end

function M.rows(chosen, today, width, marks)
  local count = math.max(1, math.min(3, math.floor((width + GAP) / (MONTH + GAP))))
  local year, month = date.from_day_number(chosen)
  local from, out = count == 3 and -1 or 0, {}
  for index = 0, count - 1 do
    for row, chunks in ipairs(month_rows(year, month + from + index, chosen, today, marks or {})) do
      out[row] = out[row] or {}
      if index > 0 then table.insert(out[row], { (" "):rep(GAP) }) end
      vim.list_extend(out[row], chunks)
    end
  end
  return out, count * MONTH + (count - 1) * GAP
end

function M.write_text(buf, rows)
  local lines = {}
  for index, chunks in ipairs(rows) do
    local parts = {}
    for position, chunk in ipairs(chunks) do parts[position] = chunk[1] end
    lines[index] = (table.concat(parts):gsub("\n", " "))
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
end

function M.color(buf, ns, row, chunks, ephemeral)
  local at = 0
  for _, chunk in ipairs(chunks) do
    if chunk[2] and #chunk[1] > 0 then
      for index, group in ipairs(type(chunk[2]) == "table" and chunk[2] or { chunk[2] }) do
        local mark = { end_col = at + #chunk[1], hl_group = group, priority = 100 + index, ephemeral = ephemeral }
        api.nvim_buf_set_extmark(buf, ns, row, at, mark)
      end
    end
    at = at + #chunk[1]
  end
end

function M.write(buf, ns, rows)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  M.write_text(buf, rows)
  for index, chunks in ipairs(rows) do M.color(buf, ns, index - 1, chunks) end
end

local function busy_days(first, count)
  local ok, days = pcall(function()
    return require("straps-org.agenda").busy(first, count)
  end)
  return ok and days or {}
end

local function fitted(text, room)
  if api.nvim_strwidth(text) <= room then return text end
  local count = vim.fn.strchars(text)
  while count > 0 and api.nvim_strwidth(vim.fn.strcharpart(text, 0, count) .. "…") > room do count = count - 1 end
  return vim.fn.strcharpart(text, 0, count) .. "…"
end

function M.ask(options, on_text)
  local today, base = M.today(), options.base
  local old = options.default ~= "" and options.default or nil
  local back, was_insert = api.nvim_get_current_win(), api.nvim_get_mode().mode:find("^i") ~= nil
  local marks, marked_month = {}, nil
  local function mark(chosen)
    local year, month = date.from_day_number(chosen)
    if marked_month == year * 12 + month then return end
    local first = date.day_number(year, month - 1, 1)
    marks, marked_month = busy_days(first, date.day_number(year, month + 3, 1) - first), year * 12 + month
  end
  mark(number(base or today))
  local page, line = api.nvim_create_buf(false, true), api.nvim_create_buf(false, true)
  vim.bo[page].bufhidden, vim.bo[line].bufhidden = "wipe", "wipe"
  local width = math.min(3 * MONTH + 2 * GAP, vim.o.columns - 6)
  local rows, used = M.rows(number(base or today), number(today), width, marks)
  local outer = { relative = "editor", style = "minimal", border = "none", zindex = 80, width = used + 4 }
  local two_rows = api.nvim_strwidth(options.prompt) > used
  local height = math.min(#rows + (two_rows and 4 or 3), math.max(1, vim.o.lines - 3))
  local top = math.max(0, math.floor((vim.o.lines - height) / 2) - 1)
  local left = math.max(0, math.floor((vim.o.columns - used - 4) / 2))
  local function float(buf, enter, place) return api.nvim_open_win(buf, enter, vim.tbl_extend("force", outer, place)) end
  local shown = float(page, false, { row = top, col = left, height = height, focusable = false })
  local input = float(line, true, { row = top + height - 2, col = left + 2, height = 1, width = used, zindex = 81 })
  vim.wo[input].wrap, vim.wo[input].winhighlight = false, "NormalFloat:StrapsOrgCode"
  local open, is_emptied, before, listener = true, false, "", nil

  local function written_text() return api.nvim_buf_get_lines(line, 0, 1, false)[1] or "" end
  local function kept()
    if written_text():find("%S") then return nil end
    if is_emptied then old = nil end
    return old
  end
  local function typed() return kept() or written_text() end
  local function put(text)
    if kept() then old = nil end
    api.nvim_buf_set_lines(line, 0, -1, false, { text })
    api.nvim_win_set_cursor(input, { 1, #text })
  end

  local function read(text)
    if not text:find("%S") or options.none and vim.trim(text) == "none" then return nil, nil end
    local written, problem = when.read(text, today, base)
    return written and date.at(written, 0), problem, written
  end

  local function show()
    if not open then return end
    local found, problem, written = read(typed())
    local chosen = found and number(found) or number(base or today)
    mark(chosen)
    local body = M.rows(chosen, number(today), width, marks)
    for _, row in ipairs(body) do table.insert(row, 1, { "  " }) end
    local note = { "  " .. options.prompt .. ": " .. (options.empty or "no date"), "StrapsOrgDim" }
    if options.none and vim.trim(typed()) == "none" then note = { "  " .. options.prompt .. ": remove the date", "StrapsOrgLate" } end
    if two_rows then body[#body + 1] = { { "  " .. fitted(options.prompt, used), "StrapsOrgDate" } } end
    if written and two_rows then
      note = { "  " .. written:sub(2, -2), "StrapsOrgDate" }
    elseif written then
      local text = " " .. written:sub(2, -2)
      note = { "  " .. fitted(options.prompt, used + 2 - api.nvim_strwidth(text)) .. text, "StrapsOrgDate" }
    end
    if problem then note = { "  " .. problem, "StrapsOrgLate" } end
    body[#body + 1] = { note }
    M.write(page, NS, body)
    api.nvim_buf_clear_namespace(line, NS, 0, -1)
    if kept() or written_text() == "" then
      local hint = old and { old, "StrapsOrgChosen" } or { "fri 10:00, +3d, 5 jan +1w, or arrows", "StrapsOrgDim" }
      api.nvim_buf_set_extmark(line, NS, 0, 0, { virt_text = { hint }, virt_text_pos = "overlay" })
    end
  end

  local function close(text)
    if not open then return end
    open = false
    vim.on_key(nil, listener)
    local cursor = api.nvim_win_is_valid(back) and api.nvim_win_get_cursor(back)
    local leaves = not was_insert and api.nvim_get_mode().mode:find("^i") ~= nil
    local function finish()
      if leaves and cursor and api.nvim_get_current_win() == back then pcall(api.nvim_win_set_cursor, back, cursor) end
      require("straps-org.actions").guard(on_text, text)
    end
    if leaves then
      api.nvim_create_autocmd("InsertLeave", { once = true, callback = vim.schedule_wrap(finish) })
      vim.cmd("stopinsert")
    end
    if api.nvim_win_is_valid(back) then api.nvim_set_current_win(back) end
    for _, win in ipairs({ input, shown }) do if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end end
    if not leaves then vim.schedule(finish) end
  end

  local function move(count, unit)
    return function()
      local found = read(typed()) or vim.tbl_extend("force", {}, base or today)
      local moved = date.add(found, count, unit)
      if not moved then return end
      moved.active = true
      local text = date.format(moved):gsub("[<>]", "")
      put(text)
      show()
    end
  end

  local function map(keys, run)
    for _, key in ipairs(keys) do vim.keymap.set({ "i", "n" }, key, run, { buffer = line, nowait = true }) end
  end
  map({ "<Left>" }, move(-1, "d"))
  map({ "<Right>" }, move(1, "d"))
  map({ "<Up>" }, move(-1, "w"))
  map({ "<Down>" }, move(1, "w"))
  map({ "<S-Left>", "<PageUp>" }, move(-1, "m"))
  map({ "<S-Right>", "<PageDown>" }, move(1, "m"))
  map({ "<S-Up>" }, move(-1, "y"))
  map({ "<S-Down>" }, move(1, "y"))
  map({ "<CR>" }, function()
    local _, problem = read(typed())
    if problem then return show() end
    close((typed():find("%S") or not options.none) and typed() or nil)
  end)
  map({ "<Esc>", "<C-c>" }, function() close(nil) end)
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, { buffer = line, callback = show })
  api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, { buffer = line, callback = function()
    vim.schedule(function() close(nil) end)
  end })
  show()
  listener = vim.on_key(function(key)
    if not old or api.nvim_get_current_buf() ~= line or api.nvim_get_mode().mode:find("^c") then return end
    local drawn, plain, is_part = kept(), key:gsub("^\128\252.", ""), TAKES_KEY[before]
    before = is_part and "" or plain
    is_emptied = plain == EMPTY_LINE and not is_part
    if drawn and EDITS[plain] and not is_part and fn.pumvisible() == 0 then put(drawn) end
    if is_emptied or drawn and not old then vim.schedule(show) end
  end)
  vim.cmd("startinsert!")
end

return M
