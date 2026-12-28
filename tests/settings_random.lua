local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local config, parse = require("straps-org.config"), require("straps-org.parse")
local count, seed = tonumber(arg[1] or "20000"), tonumber(arg[2] or "1")
math.randomseed(seed)
local LINES = { "* h", "text", "", "", "- a", "  - b", "[fn:1] n", ":LOGBOOK:", ":END:", "  :end:", "#+begin_quote", "#+end_quote", "#+begin_example", "#+end_example", "  #+begin_example",
  "  #+end_example", "#+begin_comment", "#+end_comment", "\\begin{a}", "\\end{a}", "#+begin: x", "#+end:", "#+TODO: %s | D", "  #+TODO: %s | D", "#+TODO: %s | D" }
local hidden, wrong = 0, 0
for _ = 1, count do
  local lines = {}
  for i = 1, math.random(3, 22) do lines[i] = LINES[math.random(#LINES)]:format("S" .. i) end
  local expected, total = {}, 0
  local outline = parse.outline(lines, {})
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if node.type == "keyword" and lines[node.row + 1]:find("TODO") then expected[#expected + 1] = "S" .. node.row + 1 end
      visit(node.children)
    end
  end
  visit(parse.section(outline).elements)
  for _, heading in ipairs(outline.headings) do visit(parse.section(outline, heading).elements) end
  for _, line in ipairs(lines) do if line:find("TODO") then total = total + 1 end end
  if total > #expected then hidden = hidden + 1 end
  local got = {}
  for _, sequence in ipairs(config.for_lines(lines).sequences) do if sequence[1].name ~= "TODO" then got[#got + 1] = sequence[1].name end end
  if not vim.deep_equal(expected, got) then
    wrong = wrong + 1
    if wrong < 4 then print(vim.inspect({ lines, expected, got })) end
  end
end
print(("seed %d: %d files, %d with settings inside blocks, %d wrong"):format(seed, count, hidden, wrong))
os.exit(wrong == 0 and 0 or 1)
