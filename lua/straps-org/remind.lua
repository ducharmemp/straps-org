local config = require("straps-org.config")
local date = require("straps-org.date")
local days = require("straps-org.days")
local index = require("straps-org.index")
local jump = require("straps-org.jump")
local links = require("straps-org.links")
local look = require("straps-org.look")
local messages = require("straps-org.messages")
local query = require("straps-org.query")
local strap = require("straps-org.strap")

local M = { LONGEST_WAIT = 5000 }
local api, fn = vim.api, vim.fn
local SHOWN_FOR, DAY, ROWS = 30000, 1440, 6
local LATEST = DAY
local LONGEST_SLEEP = 7 * DAY
local ALL = { today = -1, warning_days = 0, repeats = true, skip_done_deadline = true, skip_done_scheduled = true, log = false }

local RANK = { deadline = 1, scheduled = 2, date = 3 }

local function wall()
  local now = os.date("*t")
  return date.day_number(now.year, now.month, now.day) * DAY + now.hour * 60 + now.min
end

local function hourly(value, from, to)
  local repeater = value.repeater
  local start = days.number(value) * DAY + value.hour * 60 + (value.minute or 0)
  local out, length = {}, repeater.count * 60
  for time = start + math.max(0, math.ceil((from - start) / length)) * length, to, length do out[#out + 1] = time end
  return out
end

local function warning_minutes(value)
  local warning = value.warning
  return warning and warning.count > 0 and value.hour and (warning.unit == "h" and warning.count * 60 or days.days_of(warning) * DAY) or nil
end

function M.between(from, to)
  local options, out = config.options().remind, {}
  local furthest = math.max(0, unpack(options.before))
  local function add(record, kind, value, time, before)
    if not options.kinds[kind] or time - before <= from or time - before > to then return end
    out[#out + 1] = { record = record, kind = kind, date = value, time = time, minutes = time - to }
  end
  local records = vim.tbl_filter(function(record) return not record.heading.done end, query.records({}))
  local first = math.floor(from / DAY)
  for _, place in ipairs(days.build(records, first, math.floor((to + furthest) / DAY) - first + 1, ALL)) do
    for _, item in ipairs(vim.tbl_filter(function(each) return (each.part or 1) == 1 end, place.items)) do
      local value = item.date
      if value.repeater and value.repeater.unit == "h" and value.repeater.count > 0 and item.first then
        local start = place.day * DAY
        for _, before in ipairs(options.before) do
          for _, time in ipairs(hourly(value, math.max(start, from + before), math.min(start + DAY - 1, to + before))) do add(item.record,
            item.kind, value, time, before) end
        end
      elseif item.first then
        for _, before in ipairs(options.before) do add(item.record, item.kind, value, place.day * DAY + item.first, before) end
      elseif options.all_day then
        add(item.record, item.kind, value, place.day * DAY + options.all_day, 0)
      end
    end
  end
  for _, record in ipairs(records) do
    local start = record.planning.scheduled
    local delay = start and start.active and date.is_shown(start) and start.warning and days.days_of(start.warning) or 0
    local timed = start and start.hour and start.hour * 60 + (start.minute or 0) <= DAY
    if start and start.repeater and start.repeater.unit == "h" and start.repeater.count > 0 then delay = 0 end
    if delay > 0 and not timed and options.all_day then
      add(record, "scheduled", start, (days.number(start) + delay) * DAY + options.all_day, 0)
    elseif delay > 0 and timed then
      for _, before in ipairs(options.before) do
        add(record, "scheduled", start, (days.number(start) + delay) * DAY + start.hour * 60 + (start.minute or 0), before)
      end
    end
    local value = record.planning.deadline
    local ahead = value and value.active and date.is_shown(value) and warning_minutes(value)
    if ahead and value.repeater and value.repeater.unit == "h" and value.repeater.count > 0 then
      for _, time in ipairs(hourly(value, from + ahead, to + ahead)) do add(record, "deadline", value, time, ahead) end
      ahead = nil
    end
    local day = ahead and math.floor((from + ahead) / DAY)
    for _, place in ipairs(ahead and days.build({ record }, day, math.floor((to + ahead) / DAY) - day + 1, ALL) or {}) do
      for _, item in ipairs(place.items) do
        if item.kind == "deadline" and item.first then add(record, "deadline", value, place.day * DAY + item.first, ahead) end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.time ~= b.time then return a.time < b.time end
    if a.record.position ~= b.record.position then return a.record.position < b.record.position end
    return RANK[a.kind] < RANK[b.kind]
  end)
  local seen = {}
  return vim.tbl_filter(function(each)
    local key = each.record.position .. " " .. each.time
    if seen[key] then return false end
    seen[key] = true
    return true
  end, out)
end

function M.when(minutes)
  if minutes == 0 then return "now" end
  local size = math.abs(minutes)
  local text = size < 60 and size .. " min" or size < DAY and ("%d h%s"):format(size / 60, size % 60 > 0 and (" %d min"):format(size % 60)
    or "") or ("%d d"):format(size / DAY)
  return minutes > 0 and "in " .. text or text .. " ago"
end

local LABELS = { deadline = "due", scheduled = "starts", date = "on" }

function M.describe(each)
  local minute = each.time % DAY
  return { path = each.record.path, title = links.plain(each.record.title), state = each.record.heading.state, kind = each.kind,
    minutes = each.minutes,
    address = each.record.address, when = M.when(each.minutes), time = ("%02d:%02d"):format(math.floor(minute / 60), minute % 60),
      category = each.record.category,
    tags = each.record.heading.tags, label = LABELS[each.kind] }
end

local shown

local function hide()
  if not shown then return end
  pcall(api.nvim_win_close, shown.win, true)
  if not shown.timer:is_closing() then shown.timer:close() end
  shown = nil
end

local function line_of(each, width)
  local group = each.minutes > 0 and look.state("open") or "StrapsOrgLate"
  local out = { { " ● ", group }, { each.time .. " ", "StrapsOrgDate" }, { each.when .. "  ", group },
    { fn.strcharpart(each.title, 0, width), "StrapsOrgTitle" } }
  out[#out + 1] = { "  " .. each.category .. " ", "StrapsOrgDim" }
  return out
end

function M.show(list)
  local rows, hidden, width = shown and shown.rows or {}, shown and shown.hidden or 0, math.max(20, math.min(60, vim.o.columns - 30))
  for _, each in ipairs(list) do rows[#rows + 1] = line_of(each, width) end
  while #rows > ROWS do
    table.remove(rows, 1)
    hidden = hidden + 1
  end
  hide()
  local kept = vim.list_slice(rows)
  if hidden > 0 then table.insert(rows, 1, { { (" and %d more "):format(hidden), "StrapsOrgDim" } }) end
  local widest = 24
  for _, row in ipairs(rows) do widest = math.max(widest, strap.width_of(row)) end
  widest = math.min(widest, vim.o.columns - 4)
  local buf, space = api.nvim_create_buf(false, true), api.nvim_create_namespace("straps-org-remind")
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.tbl_map(function() return "" end, rows))
  for at, row in ipairs(rows) do api.nvim_buf_set_extmark(buf, space, at - 1, 0, { virt_text = row, virt_text_pos = "overlay" }) end
  local edge = look.gradient("Notice", 1)
  local win = api.nvim_open_win(buf, false, { relative = "editor", anchor = "NE", row = 1, col = vim.o.columns - 1, width = widest,
    height = #rows, style = "minimal", border = "rounded",
    focusable = false, noautocmd = true, zindex = 150, title = { { " ⟦ ", edge }, { "Reminder", "StrapsOrgTitle" }, { " ⟧━━ ", edge } } })
  vim.wo[win][0].winhighlight = "NormalFloat:Normal"
  shown = { win = win, rows = kept, hidden = hidden, timer = vim.uv.new_timer() }
  shown.timer:start(SHOWN_FOR, 0, vim.schedule_wrap(hide))
end

local function tell(list)
  M.last = list[#list]
  local own = config.options().remind.notify
  if own then
    local ok, problem = pcall(own, list)
    if not ok then messages.show("Org: the function remind.notify failed: " .. tostring(problem), vim.log.levels.ERROR) end
  else
    M.show(list)
  end
  pcall(api.nvim_exec_autocmds, "User", { pattern = "StrapsOrgReminder", modeline = false, data = { reminders = list } })
end

local timer, checked

function M.check(now)
  now = now or wall()
  local from = math.max(checked or now - 1, now - LONGEST_SLEEP)
  if now <= from then
    if checked and now < checked - 1 then checked = now end
    return {}
  end
  checked = now
  local list = vim.tbl_map(M.describe, vim.tbl_filter(function(each) return each.time > now - LATEST end, M.between(from, now)))
  if #list > 0 then tell(list) end
  return list
end

function M.go()
  if not M.last then return messages.answer("Org: there was no reminder yet", vim.log.levels.INFO) end
  hide()
  jump.to(M.last.path, M.last.address)
end

function M.stop()
  if timer then timer:close() end
  timer, checked = nil, nil
  hide()
end

function M.setup()
  M.stop()
  if not config.options().remind.active then return end
  timer = vim.uv.new_timer()
  local wait = 60000 - math.floor(vim.uv.clock_gettime("realtime").sec % 60) * 1000
  timer:start(wait, 60000, vim.schedule_wrap(function()
    if #api.nvim_list_uis() == 0 or not timer then return end
    index.refresh(function()
      if not timer then return end
      local ok, problem = pcall(M.check)
      if not ok then
        M.stop()
        messages.show("Org: reminders are off: " .. tostring(problem), vim.log.levels.ERROR)
      end
    end)
  end))
end

function M.desktop_command(title, text, with_osascript)
  if fn.executable("notify-send") == 1 then
    local plain = text:gsub("[&<>]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" })
    return { "notify-send", "--app-name=straps-org", "--", title, plain }
  end
  if fn.executable("terminal-notifier") == 1 then return { "terminal-notifier", "-title", title, "-message", "\\" .. text } end
  if with_osascript and fn.executable("osascript") == 1 then
    return { "osascript", "-e", "on run argv", "-e", "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run",
      title, text }
  end
end

local function show_or_print(each)
  local title, text = ("%s %s"):format(each.time, each.when), each.title .. "\n" .. each.category
  local argv = M.desktop_command(title, text)
  local ok, result = pcall(function() return argv and vim.system(argv):wait(M.LONGEST_WAIT) end)
  if ok and result and result.code == 0 and result.signal == 0 then return end
  io.stdout:write(title .. "  " .. text:gsub("\n", "  ") .. "\n")
end

local function tell_outside()
  local unread = index.unread()
  local now = wall()
  local list = vim.tbl_map(M.describe, M.between(now - 1, now))
  local own = config.options().remind.notify
  if own and #list > 0 then own(list) end
  for _, each in ipairs(own and {} or list) do show_or_print(each) end
  if unread then io.stderr:write("straps-org: reminders can be missing: " .. unread .. "\n") end
end

function M.cron()
  local ok, problem = pcall(tell_outside)
  if ok then return vim.cmd("qall!") end
  io.stderr:write("straps-org: " .. tostring(problem) .. "\n")
  vim.cmd("cquit 1")
end

return M
