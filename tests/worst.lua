local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local config, parse, date = require("straps-org.config"), require("straps-org.parse"), require("straps-org.date")
local size = tonumber(arg[1] or "2000")

local function each(count, body)
  local out = {}
  for i = 1, count do vim.list_extend(out, body(i)) end
  return out
end
local gap = (" "):rep(size * 8)
local cases = {
  { "unclosed source blocks", function(n) return each(n, function() return { "#+begin_src lua", "x", "y", "z" } end) end },
  { "unclosed drawers", function(n) return each(n, function() return { ":note:", "x", "y", "z" } end) end },
  { "unclosed blocks, all named apart", function(n) return each(n, function(i) return { "#+begin_x" .. i, "x" } end) end },
  { "unclosed LaTeX", function(n) return each(n, function() return { "\\begin{a}", "x" } end) end },
  { "unclosed LaTeX, all named apart", function(n) return each(n, function(i) return { "\\begin{a" .. i .. "}", "x" } end) end },
  { "brackets in one keyword", function(n) return { "x", "#+" .. ("[]"):rep(n) } end },
  { "brackets in one state", function(n) return { "#+TODO: " .. ("("):rep(n) } end },
  { "brackets in one tag", function(n) return { "#+TAGS: " .. ("("):rep(n) } end },
  { "property added to many times", function(n) return each(n * 4, function() return { "#+PROPERTY: a+ xxxxxxxx" } end) end },
  { "drawer property added to", function(n) return vim.list_extend({ "* a", ":PROPERTIES:" }, vim.list_extend(each(n * 4, function() return { ":a+: xxxxxxxx" } end), { ":END:" })) end },
  { "unclosed dynamic blocks", function(n) return each(n, function() return { "#+begin: x", "x" } end) end },
  { "orphaned captions", function(n) return each(n, function() return { "#+name: x" } end) end },
  { "deep list", function(n) return each(n / 4, function(i) return { (" "):rep(i) .. "- x" } end) end },
  { "list 60 deep", function(n) return each(n, function(i) return { ("  "):rep(i % 60) .. "- x" } end) end },
  { "unclosed blocks in a list", function(n) return each(n, function() return { "- x", "  #+begin_src a", "  :note:" } end) end },
  { "blocks inside blocks", function(n)
    return vim.list_extend(each(n / 4, function(i) return { "#+begin_x" .. i } end), each(n / 4, function(i) return { "#+end_x" .. (n / 4 + 1 - i) } end))
  end },
  { "long gaps in lines", function() return { "* a" .. gap .. "b", ":PROPERTIES:", ":a: x" .. gap .. "y", ":END:", "- a" .. gap .. "b", "CLOCK: x" .. gap .. "x", "#+a:" .. gap .. "x" .. gap .. "y" } end },
  { "long planning line", function(n) return { "* a", "SCHEDULED: " .. ("SCHEDULED:"):rep(n), "* b", "SCHEDULED: " .. ("<2026-01-01 "):rep(n) } end },
}
local slow = 0
local function bad_growth(sizes, times)
  local bad = times[2] > 20 and times[2] / times[1] > 1.45 * sizes[2] / sizes[1]
  if bad then print("grows faster than its input:") end
  return bad
end
for _, case in ipairs(cases) do
  local times, sizes = {}, {}
  for step, n in ipairs({ size, size * 2 }) do
    local lines = case[2](n)
    sizes[step] = #table.concat(lines, "\n")
    local start = vim.uv.hrtime()
    local o = parse.outline(lines, config.for_lines(lines))
    parse.section(o)
    for _, heading in ipairs(o.headings) do
      local _ = heading.title
      parse.section(o, heading)
    end
    times[step] = (vim.uv.hrtime() - start) / 1e6
  end
  if times[2] > 1000 or bad_growth(sizes, times) then slow = slow + 1 end
  print(("%-36s %8.1f ms, twice the size %8.1f ms"):format(case[1], times[1], times[2]))
end
local inline = require("straps-org.inline")
for _, piece in ipairs({ "*a ", "_{", "[fn::", "[[", "\\(", "$a", "<<a ", "{{{a(", "@@a:", "src_a{", "call_a(", "http://a(", "a_(", "[[a][", "<http:a ", "\\a{", "*a /b _c ", "x^", "<2026-01-01 ",
  "a@b ", "{{{a() ", "*\\(a* ", "src_-", "call_-", "<a:b ", "<http:b ", "$$a ", "x_a.", "\\_ ", "[fn:", "“*a*” " }) do
  local times, sizes = {}, {}
  for step, n in ipairs({ size * 4, size * 8 }) do
    local text = "w " .. piece:rep(n) .. "\n>"
    sizes[step], times[step] = #text, math.huge
    for _ = 1, 3 do
      local begin = vim.uv.hrtime()
      inline.parse(text)
      times[step] = math.min(times[step], (vim.uv.hrtime() - begin) / 1e6)
    end
  end
  if bad_growth(sizes, times) then slow = slow + 1 end
  print(("%-36s %8.1f ms, twice the size %8.1f ms"):format("repeated " .. piece, times[1], times[2]))
end
local start = vim.uv.hrtime()
date.next_repeat(date.parse("<1990-01-01 Mon 10:00 ++1h>"), { year = 2026, month = 1, day = 1, hour = 1, minute = 0 })
print(("%-36s %8.1f ms"):format("hourly repeat since 1990", (vim.uv.hrtime() - start) / 1e6))
os.exit(slow == 0 and 0 or 1)
