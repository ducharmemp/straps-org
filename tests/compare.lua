local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local config, parse = require("straps-org.config"), require("straps-org.parse")
local mode, dir, count, seed = arg[1], arg[2], tonumber(arg[3] or "300"), tonumber(arg[4] or "1")

local FRAGMENTS = {
  "* One", "** Two", "*** TODO three :a:b:", "* DONE four", "* NEXT five :x_y:", "** [#A] six", "** TODO [#B] seven  :t:", "* COMMENT eight",
  "* TODO COMMENT nine", "* TODO", "* TODO :tag:", "*bold* text", "* ", "**************** deep", "* tab\there  :é:", "* [1/3] count", "* todo low",
  "SCHEDULED: <2026-01-05 Mon>", "DEADLINE: <2026-01-05 Mon +1w -2d> SCHEDULED: <2026-01-04 Sun 10:00-11:30>", "  CLOSED: [2026-01-05 Mon 10:00]",
  "SCHEDULED: soon", ":PROPERTIES:", ":ID: abc", ":Custom+: x y", ":EMPTY:", ":END:", "  :end:", ":LOGBOOK:", ":note:",
  "CLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00] =>  1:00", "CLOCK: [2026-01-05 Mon 10:00]", "CLOCK: nothing", "", "", "", "", "  ",
  "plain text", "  indented text", "      deep text", "- item", "- [ ] box", "- [X] done", "  - nested", "  - [-] partial", "+ plus", "  * star item",
  "1. one", "2) two", "   3. [@7] seven", "- term :: meaning", "-", "- #+begin_src lua", "\t- tabbed", "-----", "------ x", "- | a |",
  "| a | b |", "|---+---|", "  | c |", "#+TBLFM: $1=2", "# comment", "#", "  # indented", "#hash", ": fixed", ":", "  : more",
  "#+begin_src lua", "#+end_src", "  #+BEGIN_SRC sh", "  #+END_SRC", "#+begin_quote", "#+end_quote", "#+begin_example", "#+end_example",
  "#+begin_note", "#+end_note", "#+begin_center", "#+end_center", "#+begin_verse", "#+end_verse", "#+begin_export html", "#+end_export",
  "#+begin_comment", "#+end_comment", "#+BEGIN: clocktable", "#+END:", "#+caption: words", "#+CAPTION[short]: long", "#+caption[short title]: long", "#+results[a b]: r", "#+name[a b]: n", "#+name: n",
  "#+attr_html: :width 3", "#+results:", "#+title: T", "#+foo", "#+foo[x]: y", "#+call: f()", "[fn:1] note", "[fn:a-b] other", "text [fn:1]",
  "%%(diary-float t 4 2)", "\\begin{equation}", "\\end{equation}", "\\begin{a} x \\end{a}", "#+TODO: TODO NEXT | DONE", "é ü", "a. alpha",
  "CLOCK: [2026-01-05 Mon 10:00]--[2026-01-05 Mon 11:00]", "scheduled: <2026-01-05 Mon>", "* [#a] low", "- [@c] letter", "*   TODO \t [#C]   spaced\t:t: ",
  "#+begin:x", "#+end", "#+begin_foo:", "      - deeper", "    - deep", "\t\t+ tabs", "- a ::", "- b :: c :: d", "** COMMENT", "* DONE [#1] n :a:",
}

if mode == "generate" then
  math.randomseed(seed)
  for index = 1, count do
    local lines = {}
    for _ = 1, math.random(4, 45) do lines[#lines + 1] = FRAGMENTS[math.random(#FRAGMENTS)] end
    local file = assert(io.open(("%s/%05d.org"):format(dir, index), "wb"))
    file:write(table.concat(lines, "\n"), "\n")
    file:close()
  end
  return
end

local function dump(lines)
  local out, outline = {}, parse.outline(lines, config.for_lines(lines))
  local function walk(nodes, depth)
    for _, node in ipairs(nodes) do
      local extra = ""
      if node.type == "item" then
        extra = (" %s %s"):format(node.checkbox == "partial" and "trans" or node.checkbox or "-", node.counter or "-")
      elseif node.type == "planning" then
        local planning, line = parse.section(outline, parse.at(outline, node.row)).planning, lines[node.row + 1]
        for _, key in ipairs({ "scheduled", "deadline", "closed" }) do
          extra = extra .. " " .. (planning[key] and line:sub(planning[key].first + 1, planning[key].last) or "-")
        end
      end
      out[#out + 1] = ("E %d %s %d %d%s"):format(depth, node.type, node.row, node.end_row, extra)
      walk(node.children or {}, depth + 1)
    end
  end
  walk(parse.section(outline).elements, 0)
  for _, h in ipairs(outline.headings) do
    out[#out + 1] = ("H %d %d %s %s %s %s [%s]"):format(h.row, h.level, h.state or "-", h.priority or "-", h.commented and "C" or "-",
      table.concat(h.tags, ":"), h.title)
    walk(parse.section(outline, h).elements, 0)
  end
  return out
end

local exceptions = { empty_paragraph = 0, formula_outside_item = 0 }

local function without_exceptions(lines, expected)
  local out, ends = {}, {}
  for _, entry in ipairs(expected) do
    local depth, kind, row, stop, rest = entry:match("^E (%d+) (%S+) (%d+) (%d+)(.*)$")
    if depth then
      depth, row, stop = tonumber(depth), tonumber(row), tonumber(stop)
      if kind == "paragraph" and not (lines[row + 1] or ""):find("%S") then
        exceptions.empty_paragraph = exceptions.empty_paragraph + 1
        while row < stop and not lines[row + 1]:find("%S") do row = row + 1 end
      elseif kind == "table" and depth > 0 and stop > ends[depth - 1] then
        exceptions.formula_outside_item = exceptions.formula_outside_item + 1
        stop = ends[depth - 1]
      end
      ends[depth] = stop
      entry = row < stop and ("E %d %s %d %d%s"):format(depth, kind, row, stop, rest) or nil
    end
    out[#out + 1] = entry
  end
  return out
end

local files, different = vim.fn.glob(dir .. "/*.org", true, true), 0
for _, path in ipairs(files) do
  local lines, expected = vim.fn.readfile(path), vim.fn.readfile(path .. ".emacs")
  expected = without_exceptions(lines, expected)
  local ok, actual = pcall(dump, lines)
  if not ok then actual = { "error " .. tostring(actual) } end
  if not vim.deep_equal(actual, expected) then
    different = different + 1
    if different <= tonumber(arg[3] or "4") then
      for i = 1, math.max(#actual, #expected) do
        if actual[i] ~= expected[i] then
          print(("%s\n  emacs %s\n  ours  %s"):format(path, expected[i] or "nothing", actual[i] or "nothing"))
          break
        end
      end
    end
  end
end
print(("%d files, %d different, %d empty paragraphs and %d formula lines outside an item excepted"):format(#files, different,
  exceptions.empty_paragraph, exceptions.formula_outside_item))
os.exit(#files > 0 and different == 0 and 0 or 1)
