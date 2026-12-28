local T = ...
local config, parse, request = require("straps-org.config"), require("straps-org.parse"), require("straps-org.request")

local function lasting(text)
  local lines = vim.split(text, "\n")
  local outline = parse.outline(lines, config.for_lines(lines))
  return table.concat(request.lasting(outline, outline.headings[1]), "\n")
end

local function same(a, b) return lasting(a) == lasting(b) end

T.test("the lasting request leaves out the state word, the log and the marks of the plugin", function()
  local plain = "* A\nSCHEDULED: <2026-01-05 Mon 03:00>\n:PROPERTIES:\n:ID: a\n:END:\ntext"
  local full = "* TODO A\nSCHEDULED: <2026-01-05 Mon 03:00>\n:PROPERTIES:\n:ID: a\n:AGENT: x\n:AGENT_LAST: y\n:LAST_REPEAT: "
    .. "[2026-01-01 Thu 03:00]\n:END:\n"
    .. ":LOGBOOK:\n- Note taken on [2026-01-01 Thu 03:00] \\\\\n  old\nCLOCK: [2026-01-05 Mon 09:00]\n:END:\ntext"
  T.eq(plain, lasting(full))
  T.eq({ true, false, false }, { same("* TODO A", "* DONE A"), same("* TODO A", "* TODOS A"), same("* A\n** TODO B", "* A\n** DONE B") })
end)

T.test("a CLOSED entry and empty lines at the end do not count, and other entries of the planning line do", function()
  local open = "* TODO A\nDEADLINE: <2026-01-06 Tue> SCHEDULED: <2026-01-05 Mon 03:00>\ntext"
  for _, done in ipairs({ "CLOSED: [2026-01-05 Mon 03:10] DEADLINE: <2026-01-06 Tue> SCHEDULED: <2026-01-05 Mon 03:00>",
    "DEADLINE: <2026-01-06 Tue> CLOSED: [2026-01-05 Mon 03:10] SCHEDULED: <2026-01-05 Mon 03:00>",
    "DEADLINE: <2026-01-06 Tue> SCHEDULED: <2026-01-05 Mon 03:00> CLOSED: [2026-01-05 Mon 03:10]" }) do
    T.eq(lasting(open), lasting("* DONE A\n" .. done .. "\ntext"))
  end
  T.eq({ "* A\ntext", "* A\n\ntext", "* A" }, { lasting("* DONE A\nCLOSED: [2026-01-05 Mon 03:10]\ntext"), lasting("* A\n\ntext\n\n \n* B"),
    lasting("* A\n\n") })
  T.eq(false, same(open, (open:gsub("DEADLINE: <2026%-01%-06 Tue> ", ""))))
end)

T.test("a repeating date counts only with its repeater and its time", function()
  local first = "* TODO A <2026-01-05 Mon 03:00 +1w>\nSCHEDULED: <2026-01-05 Mon 03:00 +1w -2d>\n:PROPERTIES:\n:X: <2026-01-05 Mon "
    .. "++1m>\n:END:\n"
    .. "on <2026-01-05 Mon 04:00 .+1d>--<2026-01-06 Tue 05:00>, and <2026-01-09 Fri 03:00-04:00 +1y>"
  local moved = "* TODO A <2026-01-12 Mon 03:00 +1w>\nSCHEDULED: <2026-01-12 Mon 03:00 +1w -2d>\n:PROPERTIES:\n:X: <2026-02-05 Thu "
    .. "++1m>\n:END:\n"
    .. "on <2026-01-06 Tue 04:00 .+1d>--<2026-01-07 Wed 05:00>, and <2027-01-09 Sat 03:00-04:00 +1y>"
  T.eq(true, same(first, moved))
  local function differs(old, new) return first:find(old, 1, true) ~= nil and not same(first, (first:gsub(vim.pesc(old),
    (new:gsub("%%", "%%%%"))))) end
  for _, case in ipairs({ { "Mon 03:00 +1w -2d", "Mon 04:00 +1w -2d" }, { "+1w -2d", "+2w -2d" }, { "-2d", "-3d" }, { "++1m", "+1m" },
    { "05:00>", "06:00>" }, { "03:00-04:00", "03:00-04:30" },
    { "Mon 03:00 +1w -2d", "push 03:00 +1w -2d" }, { "Mon 03:00 +1w -2d", "Mon 03:00 push +1w -2d" }, { "Fri 03:00", "Fri" } }) do
    T.eq({ case, true }, { case, differs(case[1], case[2]) })
  end
  T.eq(false, same("* A\n<2026-01-05 Mon>", "* A\n<2026-01-06 Tue>"))
  T.eq(false, same("* A\n[2026-01-05 Mon +1w]", "* A\n[2026-01-06 Tue +1w]"))
  T.eq(false, same("* A\n** B\n<2026-01-05 Mon +1w>", "* A\n** B\n<2026-01-12 Mon +1w>"))
end)

T.test("a date that repeats by hours counts without its time", function()
  T.eq({ true, false, false }, { same("* A\n<2026-01-05 Mon 03:00 +6h>", "* A\n<2026-01-05 Mon 09:00 +6h>"),
    same("* A\n<2026-01-05 Mon 03:00 +6h>", "* A\n<2026-01-05 Mon 03:00 +5h>"),
    same("* A\n<2026-01-05 Mon 03:00 +1d>", "* A\n<2026-01-05 Mon 09:00 +1d>") })
  T.eq(true, same("* A\n<2027-01-01 Fri 0:00 +6h>", "* A\n<2027-01-01 Fri 06:00 +6h>"))
end)
