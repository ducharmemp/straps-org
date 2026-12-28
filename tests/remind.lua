local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 30)
local child, test = H.child, H.test

local function given(text, options)
  H.begin({ ["a.org"] = text }, options or "{ remind = true }")
  child.lua("require('straps-org.index').wait()")
end

local function at(day, time, minutes)
  return child.lua([[
    local day, time, span = ...
    local date, remind = require("straps-org.date"), require("straps-org.remind")
    local y, m, d = day:match("(%d+)-(%d+)-(%d+)")
    local hour, minute = time:match("(%d+):(%d+)")
    local now = date.day_number(tonumber(y), tonumber(m), tonumber(d)) * 1440 + hour * 60 + minute
    return vim.tbl_map(function(each) each = remind.describe(each) return each.title .. " " .. each.when .. " " .. each.kind end, remind.between(now - (span or 1), now))
  ]], day, time, minutes)
end

test("reminders come ahead of time and on time, once a minute", function()
  given(table.concat({ "* TODO Pay", "DEADLINE: <2026-03-10 Tue 10:00>", "* DONE Paid", "<2026-03-10 Tue 10:00>", "* Call", "<2026-03-10 Tue 00:05-01:00>", "* TODO Day", "SCHEDULED: <2026-03-10 Tue>" }, "\n"))
  T.eq({ { "Pay in 10 min deadline" }, {}, { "Pay now deadline" }, {} }, { at("2026-03-10", "09:50"), at("2026-03-10", "09:51"), at("2026-03-10", "10:00"), at("2026-03-10", "10:01") })
  T.eq({ { "Call in 10 min date" }, {} }, { at("2026-03-09", "23:55"), at("2026-03-10", "09:00") })
  T.eq({ { "Pay in 9 min deadline" } }, { at("2026-03-10", "09:51", 5) })
  T.eq({ { "Pay now deadline" } }, { at("2026-03-10", "10:00", 15) })
end)

test("repeated dates, warnings and days without a time", function()
  given(table.concat({ "* TODO Week", "SCHEDULED: <2026-03-03 Tue 08:00 +1w>", "* TODO Pill", "SCHEDULED: <2026-03-03 Tue 08:00 +5h>", "* TODO Tax", "DEADLINE: <2026-04-01 Wed 12:00 -2h>", "* TODO Day",
    "SCHEDULED: <2026-05-05 Tue>" }, "\n"), "{ remind = { before = { 0 }, all_day = '9:00' } }")
  T.eq({ "Week now scheduled" }, at("2026-03-10", "08:00"))
  T.eq({ {}, { "Pill now scheduled" }, { "Pill now scheduled" }, { "Pill now scheduled" } }, { at("2026-03-03", "12:00"), at("2026-03-03", "13:00"), at("2026-03-03", "18:00"), at("2026-03-04", "04:00") })
  T.eq({ { "Tax in 2 h deadline" }, { "Day now scheduled" }, {} }, { vim.tbl_filter(function(each) return each:find("Tax") end, at("2026-04-01", "10:00")), vim.tbl_filter(function(each) return each:find("Day") end, at("2026-05-05", "09:00")),
    vim.tbl_filter(function(each) return each:find("Day") end, at("2026-05-06", "09:00")) })
end)

test("a reminder shows a small window and leads to its heading", function()
  if os.time() % 60 > 54 then vim.wait((61 - os.time() % 60) * 1000) end
  local soon = os.time() + 10 * 60
  given("* One\n* TODO See this\nSCHEDULED: <" .. os.date("%Y-%m-%d %a %H:%M", soon) .. ">")
  H.edit("a.org", 1)
  child.lua("_G.told = 0 vim.api.nvim_create_autocmd('User', { pattern = 'StrapsOrgReminder', callback = function(e) _G.told = _G.told + #e.data.reminders end })")
  child.lua("require('straps-org.remind').check()")
  if os.time() + 10 * 60 - soon < 59 then
    T.eq({ true, 1 }, { H.shown("See this") and H.shown("Reminder") and H.shown("in 10 min") or H.shown("in 9 min"), child.lua("return _G.told") })
    child.keys(",wr")
    T.eq({ 2, false }, { child.cursor()[1], H.shown("Reminder") })
  end
end)

test("a check tells each reminder once", function()
  given("* TODO Far\nSCHEDULED: <2026-03-03 Tue 08:00>", "{ remind = { before = { 0 }, notify = function() end } }")
  T.eq({ 0, 1, 0, 0 }, child.lua([[
    local date, remind, out = require("straps-org.date"), require("straps-org.remind"), {}
    local base = date.day_number(2026, 3, 3) * 1440 + 480
    for _, ahead in ipairs({ -2, 3, 4, 200 }) do out[#out + 1] = #remind.check(base + ahead) end
    return out
  ]]))
end)

test("an own function takes the reminders, and a wrong option is refused", function()
  local soon = os.time()
  given("* TODO Now\nSCHEDULED: <" .. os.date("%Y-%m-%d %a %H:%M", soon) .. ">", "{ remind = { notify = function(list) _G.got = list[1].title end } }")
  child.lua("require('straps-org.remind').check()")
  if os.date("%M", soon) == os.date("%M") then T.eq({ "Now", false }, { child.lua("return _G.got"), H.shown("Reminder") }) end
  for _, wrong in ipairs({ "{ before = 5 }", "{ all_day = '25:00' }", "{ kinds = { 'x' } }", "{ other = 1 }", "3" }) do
    T.eq({ wrong, false }, { wrong, child.lua("return (pcall(require('straps-org.config').setup, { files = {}, notebooks = '/x', remind = " .. wrong .. " }))") })
  end
end)

test("odd repeats and ranges", function()
  given("* TODO Z\nSCHEDULED: <2026-03-10 Tue 09:00 +0h>\n* TODO Trip\n<2026-04-10 Fri 09:00>--<2026-04-12 Sun 17:00>\n* TODO Same\nSCHEDULED: <2026-05-05 Tue 09:00> DEADLINE: <2026-05-05 Tue 09:00>\n* TODO Tax\nDEADLINE: <2026-06-01 Mon 12:00 +1w -2h>")
  T.eq({ "Z now scheduled" }, at("2026-03-10", "09:00"))
  T.eq({ {}, { "Same now deadline" } }, { at("2026-04-12", "17:00"), at("2026-05-05", "09:00") })
  T.eq({ { "Tax in 2 h deadline" }, { "Tax in 2 h deadline" }, {} }, { at("2026-06-01", "10:00"), at("2026-06-08", "10:00"), at("2026-06-09", "10:00") })
end)

test("no warning means no reminder, and a clock that was set back goes on", function()
  given("* TODO Tax\nDEADLINE: <2026-06-01 Mon 12:00 -0d>", "{ remind = { before = { 10 }, notify = function() end } }")
  T.eq({ {}, { "Tax in 10 min deadline" } }, { at("2026-06-01", "12:00"), at("2026-06-01", "11:50") })
  T.eq({ 0, 0, 1 }, child.lua([[
    local date, remind, out = require("straps-org.date"), require("straps-org.remind"), {}
    local base = date.day_number(2026, 6, 1) * 1440 + 710
    for _, ahead in ipairs({ 60, -2, 0 }) do out[#out + 1] = #remind.check(base + ahead) end
    return out
  ]]))
end)

test("reminders read files by themselves and see other programs", function()
  given("* TODO Old\nSCHEDULED: <2026-03-03 Tue 08:00>", "{ remind = true }")
  local soon = os.date("%Y-%m-%d %a %H:%M", os.time())
  H.put("a.org", "* DONE Old\n* TODO New\nSCHEDULED: <" .. soon .. ">")
  child.lua([[local real = vim.uv.new_timer
    vim.uv.new_timer = function() local timer = real() return setmetatable({ start = function(_, _, _, run) _G.tick = run end, close = function() timer:close() end, is_closing = function() return timer:is_closing() end }, {}) end
    _G.uis = vim.api.nvim_list_uis
    vim.api.nvim_list_uis = function() return { {} } end
    vim.api.nvim_create_autocmd("User", { pattern = "StrapsOrgReminder", callback = function(event) _G.titles = vim.tbl_map(function(each) return each.title end, event.data.reminders) end })
    require("straps-org.remind").setup() vim.uv.new_timer = real _G.tick()]])
  H.settle(400)
  child.lua("vim.api.nvim_list_uis = _G.uis")
  if os.date("%Y-%m-%d %a %H:%M", os.time()) == soon then T.eq({ "New" }, child.lua("return _G.titles")) end
end)

test("a sleep loses no reminder, and many are counted", function()
  local function told(text, options, checks)
    given(text, ("{ remind = { before = %s, notify = function() end } }"):format(options))
    return child.lua([[
      local date, remind, out = require("straps-org.date"), require("straps-org.remind"), {}
      for _, minute in ipairs(...) do
        out[#out + 1] = table.concat(vim.tbl_map(function(each) return each.title .. " " .. each.when end, remind.check(date.day_number(2026, 4, 10) * 1440 + minute)), ",")
      end
      return out
    ]], checks)
  end
  T.eq({ "", "A in 22 h 30 min", "" }, told("* A\n<2026-04-11 Sat 12:00>", "{ 1440 }", { 660, 810, 811 }))
  T.eq({ "", "A 1 h 30 min ago" }, told("* A\n<2026-04-10 Fri 12:00>", "{ 0 }", { 660, 810 }))
  T.eq({ "", "" }, told("* A\n<2026-04-10 Fri 12:00>", "{ 0 }", { 660, 660 + 2880 }))
  T.eq({ "", "", "A now" }, told("* TODO A\nSCHEDULED: <2026-04-10 Fri 12:00 --2d>", "{ 0 }", { 719, 720, 720 + 2880 }))
  child.lua([[local list = {} for at = 1, 9 do list[at] = { title = "T" .. at, minutes = 1, time = "10:00", when = "in 1 min", category = "a" } end require("straps-org.remind").show(list)]])
  T.eq({ true, true, false }, { H.shown("and 3 more"), H.shown("T9"), H.shown("T3 ") })
end)

test("delays with repeats or without a time, and hourly warnings", function()
  local function times(text, options)
    given(text, ("{ remind = { before = { 0 }, all_day = %s } }"):format(options or "false"))
    return child.lua([[local date, remind = require("straps-org.date"), require("straps-org.remind")
      local start = date.day_number(2026, 4, 10) * 1440
      return vim.tbl_map(function(each) return (each.time + each.minutes * 0 - start) end, remind.between(start - 1, start + 7 * 1440 + 1000))]])
  end
  T.eq({ 2 * 1440 + 720, 7 * 1440 + 720 }, times("* TODO A\nSCHEDULED: <2026-04-10 Fri 12:00 +1w -2d>"))
  T.eq({ 2 * 1440 + 540 }, times("* TODO A\nSCHEDULED: <2026-04-10 Fri -2d>", "'9:00'"))
  T.eq({}, vim.tbl_filter(function(time) return time % 300 ~= 120 end, times("* TODO A\nSCHEDULED: <2026-04-10 Fri 12:00 +5h -1d>")))
  T.eq({ "", "A", "A", "A" }, child.lua([[
    local date, remind, index = require("straps-org.date"), require("straps-org.remind"), require("straps-org.index")
    local path = ...
    vim.fn.writefile({ "* TODO A", "DEADLINE: <2026-04-10 Fri 12:00 +5h -2h>" }, path) index.fresh(path)
    local start = date.day_number(2026, 4, 10) * 1440
    return vim.tbl_map(function(at) return table.concat(vim.tbl_map(function(each) return each.record.title end, remind.between(start + at - 1, start + at)), ",") end, { 599, 600, 900, 1200 })]], H.path("a.org")))
end)

test("the run for cron says that files were not read", function()
  local folder = vim.fn.tempname()
  vim.fn.mkdir(folder, "p")
  local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
  local result = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "--cmd", "set rtp^=" .. root, "+lua require('straps-org').setup({ files = { '"
    .. folder .. "' }, notebooks = '" .. folder .. "/b', notes = '" .. folder .. "/n.org' }) require('straps-org.index').wait = function() return false end "
    .. "require('straps-org.remind').cron()" }):wait(8000)
  T.eq({ 0, true }, { result.code, result.stderr:find("reminders can be missing: not all Org files are read yet", 1, true) ~= nil })
end)

test("the run for cron prints a reminder when the program for it fails or does not end", function()
  local folder = vim.fn.tempname()
  for _, name in ipairs({ "bin", "org", "home", "run" }) do vim.fn.mkdir(folder .. "/" .. name, "p", "0700") end
  local root, shell, sleep = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0]))), vim.fn.exepath("sh"), vim.fn.exepath("sleep")
  local lines = {}
  for minute = 0, 2 do
    vim.list_extend(lines, { "* TODO Now", os.date("!SCHEDULED: <%Y-%m-%d %a %H:%M>", os.time() + 60 * minute) })
  end
  vim.fn.writefile(lines, folder .. "/org/a.org")
  local function printed(body)
    vim.fn.writefile({ "#!" .. shell, body }, folder .. "/bin/notify-send")
    vim.uv.fs_chmod(folder .. "/bin/notify-send", 493)
    local env = { PATH = folder .. "/bin", HOME = folder .. "/home", XDG_RUNTIME_DIR = folder .. "/run", FOLDER = folder,
      DBUS_SESSION_BUS_ADDRESS = "unix:path=" .. folder .. "/none", TZ = "UTC0" }
    for _, name in ipairs({ "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME" }) do
      env[name] = folder .. "/" .. name
    end
    local result = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "--cmd", "set rtp^=" .. vim.fn.fnameescape(root),
      ("+lua require('straps-org').setup({ files = { %q }, notebooks = %q, remind = { before = { 0 } } }) "
        .. "local remind = require('straps-org.remind') remind.LONGEST_WAIT = 500 remind.cron()"):format(
          folder .. "/org", folder .. "/b") },
      { env = env, clear_env = true }):wait(8000)
    T.eq({ body, 0 }, { body, result.code })
    return result.stdout:find("Now", 1, true) ~= nil
  end
  T.eq({ true, true, false }, { printed("exit 1"), printed("exec " .. sleep .. " 3"), printed(": > \"$FOLDER/sent\"") })
  T.eq(true, vim.uv.fs_stat(folder .. "/sent") ~= nil)
end)

test("the run for cron ends when it fails", function()
  local folder = vim.fn.tempname()
  vim.fn.mkdir(folder, "p")
  local file = io.open(folder .. "/a.org", "w")
  file:write(os.date("* TODO Now\nSCHEDULED: <%Y-%m-%d %a %H:%M>\n"), os.date("* TODO Next\nSCHEDULED: <%Y-%m-%d %a %H:%M>\n", os.time() + 60))
  file:close()
  local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
  local result = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "--cmd", "set rtp^=" .. root, "+lua require('straps-org').setup({ files = { '"
    .. folder .. "' }, notebooks = '" .. folder .. "/b', notes = '" .. folder .. "/n.org', remind = { before = { 0 }, notify = function() error('boom') end } }) require('straps-org.remind').cron()" }):wait(8000)
  T.eq({ 1, true }, { result.code, result.stderr:find("boom", 1, true) ~= nil })
end)

test("a message about a failed reminder waits", function()
  local soon = os.time() + 60
  given("* TODO Now\nSCHEDULED: <" .. os.date("%Y-%m-%d %a %H:%M", soon) .. ">", "{ remind = { before = { 0 }, notify = function() error('boom') end } }")
  T.eq({ "show", 1 }, child.kind("remind.notify failed", function()
    child.lua("require('straps-org.remind').check(...)", child.lua([[
      local date = require("straps-org.date")
      local at = os.date("*t", ...)
      return date.day_number(at.year, at.month, at.day) * 1440 + at.hour * 60 + at.min
    ]], soon))
  end))
  T.eq({ "answer", 1 }, child.kind("there was no reminder yet", function() child.lua("local remind = require('straps-org.remind') remind.last = nil remind.go()") end))
end)
