local mode, work = arg[1], arg[2]
vim.opt.runtimepath:prepend(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0]))))
local config, parse, source = require("straps-org.config"), require("straps-org.parse"), require("straps-org.source")
local code, results = require("straps-org.run_code"), require("straps-org.run_result")

local TABLE = "#+name: t\n| h | k |\n|---+---|\n| 1 | 2 |\n| 3 | 4 |\n\n"
local NOWEB = "\n#+name: n\n#+begin_src sh\nIN\n#+end_src\n"

local SAMPLES = {
  { "python rows", "python :results value", "return [[1,2],[3,'a']]" },
  { "python text of two lines", "python :results value", "x = '''a\n  b'''\nreturn x" },
  { "python dictionary", "python :results value", "return {'a': 1.5}" },
  { "python tuple", "python :results value", "return (1, 'b c')" },
  { "python output", "python :results output", "print(1)\nprint('* x')" },
  { "python None", "python :results value", "print(5)", differs = "an empty result where Emacs writes None" },
  { "python rows with None", "python :results value", "return [[1], None, [2]]" },
  { "shell rows as value", "sh :results value", "echo 1 2\necho 3 4", differs = "the output, where Emacs writes the exit code" },
  { "shell line as value", "sh :results value", "echo a b", differs = "the output, where Emacs writes the exit code" },
  { "shell output", "sh :results output", "echo 1 2\necho 3 4" },
  { "eleven lines", "sh :results output", "seq 11" },
  { "ten lines", "sh :results output", "seq 10" },
  { "nine lines", "sh :results output", "seq 9" },
  { "list", "sh :results output list", "printf 'a\\nb\\n'", differs = "a list, where Emacs writes the list as text" },
  { "table", "sh :results output table", "printf '1 2\\n3 4\\n'" },
  { "no output", "sh :results output", "true" },
  { "perl list", "perl :results value", "return (1,2);", differs = "a list becomes a row" },
  { "perl value", "perl :results value", "my $x = 4; $x * 2" },
  { "raw", "sh :results output raw", "printf 'one\\ntwo\\n'", differs = "raw text stands in a drawer" },
  { "drawer", "sh :results output drawer", "echo a" },
  { "code", "sh :results output code", "echo a", differs = "the code block stands in a drawer" },
  { "org", "sh :results output org", "echo a", differs = "the org block stands in a drawer" },
  { "html", "sh :results output html", "echo a" },
  { "path without :file", "sh :results output file", "echo a.png", differs = "Emacs keeps the line end in the link" },
  { "file", "sh :results output file :file out.txt", "echo a" },
  { "two variables in one argument", "sh :results output :var a=1 b=2", "echo $a $b" },
  { "variable twice", "sh :results output :var a=1 :var a=2", "echo $a" },
  { "wrap", "sh :results output :wrap note", "echo a" },
  { "append", "sh :results output append", "echo a" },
  { "prepend", "sh :results output drawer prepend", "echo a", differs = "one drawer, where Emacs writes a second one inside" },
  { "verbatim", "sh :results verbatim", "echo 1 2" },
  { "failure", "sh :results output", "echo o; exit 3", differs = "a failed run writes nothing" },
  { "groups on two levels", "sh :results table", "echo 1 2", "#+property: header-args :results output\n", differs = "a table of one row, where Emacs writes text" },
  { "own paragraph", "sh :results output", "echo a", nil, "\n#+RESULTS:\nmy own text\n" },
  { "own source block", "sh :results output", "echo a", nil, "\n#+RESULTS:\n#+begin_src sh\nmine\n#+end_src\n", differs = "a source block stays" },
  { "link", "sh :results output", "echo a", nil, "\n#+RESULTS:\n[[file:a.png]]\n\nafter\n" },
  { "hash", "sh :results output", "echo a", nil, "\n#+RESULTS[abc]:\n: old\n", differs = "the hash goes away" },
  { "result elsewhere", "sh :results output", "echo a", "#+name: x\n", "\ntext\n\n#+RESULTS: x\n: old\n" },
  { "caption above", "sh :results output", "echo a", nil, "\n#+CAPTION: c\n#+RESULTS:\n: old\n" },
  { "caption below", "sh :results output", "echo a", nil, "\n#+RESULTS:\n#+CAPTION: c\n: old\n", differs = "a caption below the line stays" },
  { "table for python", "python :results value :var x=t", "return x", TABLE, differs = "the header comes back" },
  { "table with its header", "python :results value :var x=t :colnames no", "return x", TABLE },
  { "table with rule lines", "python :results output :var x=t :colnames no :hlines yes", "print(x)", TABLE },
  { "table for sh", "sh :results output :var x=t", "echo \"$x\"", TABLE },
  { "table for bash", "bash :results output :var x=t", "echo ${x[1]} ${x[3]}", TABLE },
  { "column for bash", "bash :results output :var x=t[,1]", "declare -p x", TABLE },
  { "cell", "bash :results output :var x=t[2,1]", "declare -p x", TABLE },
  { "range", "python :results output :var x=t[2:-1,0]", "print(x)", TABLE },
  { "list as a variable", "python :results output :var x=l", "print(x)", "#+name: l\n- a\n- b\n\n" },
  { "example as a variable", "python :results output :var x=l", "print(repr(x))", "#+name: l\n#+begin_example\na\n b\n#+end_example\n\n" },
}
for _, name in ipairs({ "yes", "no", "tangle", "no-export", "strip-export", "strip-tangle", "eval" }) do
  table.insert(SAMPLES, { "noweb " .. name, "sh :results output :noweb " .. name, "echo '<<n>>'", nil, NOWEB })
end

local function text_of(sample)
  return ("%s#+begin_src %s\n%s\n#+end_src\n%s"):format(sample[4] or "", sample[2], sample[3], sample[5] or "")
end

local function once(lines, path)
  local settings = config.for_lines(lines)
  local outline = parse.outline(lines, settings)
  local blocks = source.blocks(outline, settings)
  local block = vim.iter(blocks):find(function(each) return outline.lines[each.row + 1]:find("^#%+begin_src") ~= nil end)
  local item = code.build(block, blocks, outline, path, code.names())
  if item.problem then return lines, item.problem end
  vim.fn.mkdir(item.names.folder, "", 448)
  local done = vim.system({ "bash", "-c", item.command }):wait()
  vim.fs.rm(item.names.folder, { recursive = true })
  if done.code ~= 0 then return lines, "exit code " .. done.code end
  local result = assert(results.read(item, done.stdout:sub(#item.names.marker + 2)))
  if block.headers.file then
    result = { kind = "file", link = "[[file:" .. block.headers.file .. "]]" }
  elseif item.words.type == "file" then
    result = { kind = "file", link = "[[file:" .. result.lines[1] .. "]]" }
  end
  local hunk = assert(results.write(outline, settings, item, block, result))
  local after = vim.list_slice(lines, 1, hunk.first - 1)
  vim.list_extend(after, vim.split(hunk.new:sub(1, -2), "\n", { plain = true }))
  return vim.list_extend(after, lines, hunk.last + 1)
end

local function normal(lines)
  local text = table.concat(lines, "\n"):gsub("\n%s*\n+", "\n"):gsub("%s+$", ""):gsub("%-%+", "-+"):gsub("#%+%a+", string.lower)
  return (text:gsub(":RESULTS:", ":results:"):gsub(":END:", ":end:"):gsub("|%-[-+]*|?", "|-|"))
end

local problems, expected = 0, {}
for index, sample in ipairs(SAMPLES) do
  local path = ("%s/%02d.org"):format(work, index)
  local lines = vim.split(text_of(sample), "\n", { plain = true })
  if mode == "generate" then
    vim.fn.writefile(lines, path, "b")
  else
    local ours, why = lines, nil
    for _ = 1, 2 do ours, why = once(ours, path) end
    local one, two = normal(ours), normal(vim.fn.readfile(path .. ".emacs"))
    if (one ~= two) ~= (sample.differs ~= nil) then
      problems = problems + 1
      print(("%s%s\n--- here\n%s\n--- Emacs\n%s\n"):format(sample[1], why and ": " .. why or "", one, two))
    elseif sample.differs then
      expected[#expected + 1] = sample[1] .. ": " .. sample.differs
    end
  end
end
if mode == "check" then
  print(("%d samples, %d unexpected, %d known differences\n%s"):format(#SAMPLES, problems, #expected, table.concat(expected, "\n")))
  os.exit(problems == 0 and 0 or 1)
end
