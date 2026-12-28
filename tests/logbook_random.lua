local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local config, parse, logbook = require("straps-org.config"), require("straps-org.parse"), require("straps-org.logbook")
local count, seed = tonumber(arg[1] or 2000), tonumber(arg[2] or 1)
math.randomseed(seed)
local NOW = { year = 2026, month = 1, day = 5, hour = 12, minute = 5 }
local STAMP = "[2026-01-05 Mon 12:05]"

local function pick(list) return list[math.random(#list)] end
local function day() return pick({ "<2026-01-02 Fri +1d>", "<2026-01-02 Fri ++1w>", "<2026-01-02 Fri>", "[2026-01-02 Fri +1d]", "<2026-01-02 Fri 10:00 .+5h>", "<2026-01-02 Fri +0d>" }) end

local function part()
  return pick({
    { "text " .. day() }, { "  indented" }, { "" }, { "- item " .. day(), "  more", "  - [ ] inner" }, { "3. a", "", "4. b" }, { "- t " .. day() .. " :: d" },
    { "| a | " .. day() .. " |", "#+TBLFM: $1=2" }, { "#+name: n", "| x |" }, { "#+begin_example", day(), "* no", "#+end_example" }, { "#+begin_quote", day(), "#+end_quote" },
    { ":LOGBOOK:", "CLOCK: [2026-01-05 Mon 10:00]", "- old", ":END:" }, { "  :LOGBOOK:", "    - old " .. day(), "  :END:" }, { ":note:", "- x", ":END:" },
    { "CLOCK: [2026-01-05 Mon 10:00]" }, { "CLOCK: [2026-01-01 Thu 10:00]--[2026-01-01 Thu 11:00] =>  1:00" }, { ":LOGBOOK:" }, { ":END:" }, { "#+end_example" }, { "# " .. day() }, { "[fn:1] note " .. day() },
  })
end

local function file()
  local lines = { "#+TODO: " .. pick({ "TODO WAIT(w!) | DONE(d@)", "TODO(t!/!) WAIT | DONE", "TODO WAIT | DONE KILL" }) }
  lines[2] = "#+STARTUP: " .. pick({ "logdone", "lognotedone", "nologdone" }) .. " " .. pick({ "logrepeat", "nologrepeat" }) .. " " .. pick({ "logdrawer", "nologdrawer" }) .. " logreschedule"
  for index = 1, math.random(4) do
    lines[#lines + 1] = ("*"):rep(math.random(2)) .. " " .. pick({ "TODO ", "WAIT ", "DONE ", "" }) .. "h" .. index .. pick({ "", " [/]", " " .. day() })
    if math.random() < 0.5 then lines[#lines + 1] = pick({ "SCHEDULED: ", "DEADLINE: " }) .. day() end
    if math.random() < 0.3 then vim.list_extend(lines, { ":PROPERTIES:", ":A: " .. day(), ":END:" }) end
    for _ = 1, math.random(0, 4) do vim.list_extend(lines, part()) end
  end
  return lines
end

local NOTES = { "n", "a\n\nb", "- list\n- two", "#+begin_example\n* x\n#+end_example", "#+begin_example", "a\n:END:", "x\n\n\ny", "CLOCK: " .. STAMP, "* star", ":LOGBOOK:\nx" }

local function heading_text(outline, heading)
  return { level = heading.level, title = (heading.title:gsub("%[%d*/%d*%]", ""):gsub("<[^>]*>", "")) }
end

local function plain(line)
  return (line:gsub("<%d%d%d%d%-[^>]*>", "<>"):gsub("^(%*+) %u+ ", "%1 "):gsub("%[%d*/%d*%]", ""):gsub("CLOSED: %b[]", ""):gsub("[ \t]+$", ""):gsub(":[ ]+", ":"))
end

local applied, refused, wrong, reasons = 0, 0, 0, {}
local function report(what, lines, new, request)
  wrong = wrong + 1
  if wrong <= 3 then io.stdout:write(what, "\n", vim.inspect(request), "\n", table.concat(lines, "\n"), "\n--\n", table.concat(new or {}, "\n"), "\n\n") end
end

for _ = 1, count do
  local lines = file()
  local settings = config.for_lines(lines)
  local outline = parse.outline(lines, settings)
  local heading = pick(outline.headings)
  local kind = pick({ "fields", "fields", "fields", "note", "clock_in", "clock_out", "clock_cancel" })
  local note = pick(NOTES)
  local ok, new, info
  local request = { kind = kind, row = heading.row, note = note }
  if kind == "fields" then
    local requests = {}
    for _, each in ipairs(outline.headings) do
      if each == heading or math.random() < 0.5 then
        local fields = { heading = each, state = pick({ "TODO", "DONE", "WAIT", false }), note = math.random() < 0.3 and note or nil }
        if math.random() < 0.2 then fields.planning = { scheduled = pick({ false, "<2026-02-01 Sun>" }) } end
        requests[#requests + 1] = fields
        request[#request + 1] = { each.row, fields.state, fields.note, fields.planning }
      end
    end
    ok, new, info = pcall(logbook.fields, outline, settings, requests, NOW)
  elseif kind == "note" then
    ok, new, info = pcall(logbook.note, outline, settings, heading, note, NOW)
  elseif kind == "clock_out" then
    ok, new, info = pcall(logbook.clock_out, outline, settings, heading, NOW, math.random() < 0.5 and note or nil)
  else
    ok, new, info = pcall(logbook[kind], outline, settings, heading, kind == "clock_in" and NOW or nil)
  end
  if not ok then
    report("error " .. tostring(new), lines, nil, request)
  elseif not new then
    refused = refused + 1
    local message = kind .. ": " .. info.message:gsub("%d+", "N")
    reasons[message] = (reasons[message] or 0) + 1
  else
    applied = applied + 1
    local after = parse.outline(new, config.for_lines(new))
    local same = #after.headings == #outline.headings
    for index, old in ipairs(outline.headings) do
      same = same and vim.deep_equal(heading_text(outline, old), heading_text(after, after.headings[index]))
    end
    if not same then report("headings", lines, new, request) end
    local at = 1
    for _, line in ipairs(lines) do
      local want = plain(line)
      local skip = want == "" or line:find("^SCHEDULED") or line:find("^DEADLINE") or kind == "clock_cancel" and (line:find("CLOCK: ", 1, true) or line:find(":LOGBOOK:", 1, true) or line:find(":END:", 1, true))
      if line:find("CLOCK: %b[]$") then want = "CLOCK" end
      if not skip then
        local from = at
        while new[at] and not (want == "CLOCK" and new[at]:find(line, 1, true) or plain(new[at]) == want) do at = at + 1 end
        if not new[at] then
          report("lost line " .. line .. " after line " .. from, lines, new, request)
          break
        end
        at = at + 1
      end
    end
  end
end
io.stdout:write(("seed %d: %d applied, %d refused, %d wrong\n"):format(seed, applied, refused, wrong))
local names = vim.tbl_keys(reasons)
table.sort(names)
for _, name in ipairs(names) do io.stdout:write(reasons[name], " ", name, "\n") end
os.exit(wrong == 0 and 0 or 1)
