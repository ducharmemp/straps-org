local T = ...
local columns, config, parse = require("straps-org.columns"), require("straps-org.config"), require("straps-org.parse")

local function lines(text) return vim.split(text, "\n") end

local function entry_of(text, path)
  local list = lines(text)
  local settings = config.for_lines(list, path or "/x/???.org")
  return { path = path or "/x/???.org", outline = parse.outline(list, settings), settings = settings }
end

local function compact(text)
  local out = {}
  for _, line in ipairs(lines(text)) do
    out[#out + 1] = line:find("^|%-") and "|-" or (line:gsub("%s*|%s*", "|"):gsub("%s+$", ""):gsub("%s%s+", " "))
  end
  return table.concat(out, "\n")
end

local ROWS = { exact = true, half = true, digits = true, format = true, plain = true, item = true, link = true, value = true,
  summary = true, checked = true, vlines = true, bar = true }

local function on_the_day_of_the_data(run, ...)
  local usual, noon = os.date, os.time({ year = 2026, month = 12, day = 27, hour = 12 })
  os.date = function(format, time) return usual(format, time or noon) end
  local ok, result, problem = pcall(run, ...)
  os.date = usual
  if not ok then error(result, 0) end
  return result, problem
end

T.test("every view of the data file gives the stored result", function()
  local count, wrong = 0, {}
  for _, line in ipairs(vim.fn.readfile(vim.fs.joinpath(vim.fs.dirname(vim.fs.abspath(arg[0])), "columns.jsonl"))) do
    local view = vim.json.decode(line)
    count = count + 1
    local entry = entry_of(view.text .. "\n* View\n#+BEGIN: columnview " .. view.block .. "\n#+END:")
    entry.heading = entry.outline.headings[#entry.outline.headings]
    local result, problem = on_the_day_of_the_data(columns.block, " " .. view.block, entry)
    local wanted = view.mark == "same" and view.emacs or view.here
    if view.mark == "differs" and not ROWS[view.row] or not vim.list_contains({ "same", "differs", "refused" }, view.mark) then
      wrong[#wrong + 1] = "mark " .. tostring(view.mark) .. " " .. tostring(view.row)
    end
    local got = result and compact(table.concat(result, "\n"))
    if got ~= (wanted and compact(wanted)) then
      wrong[#wrong + 1] = vim.json.encode({ text = view.text, block = view.block, wanted = wanted and compact(wanted), got = got,
        problem = problem })
    end
  end
  if vim.env.SHOW then io.stdout:write(table.concat(wrong, "\n\n"), "\n") end
  T.eq({}, #wrong > 0 and { #wrong .. " wrong", wrong[1] } or {})
  assert(count > 150)
end)

local function summary(operator, texts, format)
  local list = { "#+COLUMNS: %ITEM %Cost{" .. operator .. (format and ";" .. format or "") .. "}", "* A" }
  for _, text in ipairs(texts) do vim.list_extend(list, { "** B", ":PROPERTIES:", ":Cost: " .. text, ":END:" }) end
  local found, messages = columns.values(entry_of(table.concat(list, "\n")), columns.read(list[1]))
  T.eq(found[2].value[1], found[2].shown[1])
  return found[2].shown[1], messages[1], found[2].shown
end

local function told_of(...)
  local shown, message = summary(...)
  return shown, message
end

T.test("sums, smallest and largest values are exact and complete", function()
  for _, case in ipairs({ { "+", "44.99", "19.99", "19.99", "5.01" }, { "+", "1.0", "0.69", "0.08", "0.23" }, { "+", "0.0", "0.1", "0.2",
    "-0.3" },
    { "+", "100000000000000.0625", "100000000000000", "0.0625" }, { "+", "9007199254740993", "9007199254740992", "1" }, { "+", "-0.05",
    "-0.05" },
    { "+", "1000000000000000000000000000001.5", "1e30", "1.5" }, { "+", "3e-05", "1e-5", "2e-5" }, { "+", "0.0003", "1e-4", "2e-4" },
    { "+", "1.25e+40", "1e40", "0.25e40" }, { "+", "0", "x" }, { "min", "0.1", "0.10", "0.2" }, { "max", "12345678.901", "12345678.901",
    "7" },
    { "min", "-3", "-3", "-2.5" }, { "max", "2.0", "2.0", "2" }, { "$", "1.01", "1.005" }, { "$", "44.99", "19.99", "19.99", "5.01" } }) do
    T.eq({ case[1], case[2] }, { case[1], (summary(case[1], vim.list_slice(case, 3))) })
  end
  for _, case in ipairs({ { ";%d", "1", "0.69", "0.08", "0.23" }, { ";%d", "-1", "-1.999" }, { ";%.1f%%", "2.7%", "1.45", "1.2" },
    { ";%06.2f", "001.01", "1.005" }, { ";%s h", "0.3 h", "0.1", "0.2" }, { ";$%.2f", "$3.50", "1.5", "2" }, { ";%.f", "3", "2.5" } }) do
    T.eq(case[2], (summary("+", vim.list_slice(case, 3), case[1]:sub(2))))
  end
end)

T.test("a mean shows 8 digits, and percent and estimates round a half up", function()
  local hint = "a field is shown with 8 digits. For cents add ;%.2f"
  T.eq({ "0.33333333", nil }, { told_of("mean", { "1", "0", "0" }) })
  T.eq({ "617.28395", hint }, { told_of("mean", { "1234.56789", "0" }) })
  T.eq({ "2.0", nil }, { told_of("mean", { "1", "3" }) })
  T.eq({ "12345678912.0", nil }, { told_of("mean", { "12345678911", "12345678913" }) })
  T.eq({ "4115226.3", hint }, { told_of("mean", { "12345678.8", "0", "0" }) })
  T.eq({ "4115226.27", nil }, { told_of("mean", { "12345678.8", "0", "0" }, "%.2f") })
  T.eq({ "0.67", nil }, { told_of("mean", { "0.005", "1.335" }, "%.2f") })
  T.eq({ "[13%]", "[67%]", "[100%]" }, { (summary("X%", { "[X]", "[ ]", "[ ]", "[ ]", "[ ]", "[ ]", "[ ]", "[ ]" })),
    (summary("X%", { "[X]", "[X]", "[ ]" })), (summary("X%", { "[X]" })) })
  T.eq({ "3-3", "3-7", "5-15", "0-1" }, { (summary("est+", { "1.5", "1" })), (summary("est+", { "3-7" })), (summary("est+", { "2-8",
    "1-9" })),
    (summary("est+", { "0-1" })) })
end)

T.test("a number that cannot be calculated gives #ERROR with its reason, and keeps its own text", function()
  local digits, large = ("1"):rep(35), "a field shows #ERROR: a number is 1e308 or more"
  local many = "a field shows #ERROR: a number has more than 34 digits"
  for _, operator in ipairs({ "+", "$", "min", "max", "mean", "est+" }) do
    local shown, message, all = summary(operator, { digits, "1" })
    T.eq({ operator, "#ERROR", many, digits }, { operator, shown, message, all[2] })
    T.eq({ operator, "#ERROR", large }, { operator, told_of(operator, { "1e400" }) })
  end
  T.eq({ "#ERROR", large }, { told_of("+", { "9e307", "9e307" }) })
  T.eq({ "#ERROR", large }, { told_of("est+", { "1e200-3e200" }) })
  T.eq(digits, (select(3, summary("+", { digits, "1" }, "%.2f"))[2]))
  T.eq("#ERROR", (columns.SUMMARIES["est+"]({ "#ERROR", "1" }, nil, { text = 0 })))
end)

T.test("random sums, means and percents are right to the last digit", function()
  math.randomseed(11)
  for round = 1, 3000 do
    local texts, total, count = {}, 0, math.random(1, 30)
    for index = 1, count do
      local places = math.random(0, 4)
      local each = math.random(-99999, 99999)
      total = total + each * 10 ^ (4 - places)
      local digits = ("%0" .. places + 1 .. "d"):format(math.abs(each))
      texts[index] = (each < 0 and "-" or "") .. digits:sub(1, #digits - places) .. (places > 0 and "." .. digits:sub(-places) or "")
    end
    local size = math.abs(total)
    local cents = math.floor(size / 100 + 0.5)
    local sign = total < 0 and "-" or ""
    local full = ("%s%d.%04d"):format(sign, math.floor(size / 10000), size % 10000):gsub("(%.%d-)0+$", "%1"):gsub("%.$", "")
    local got = columns.SUMMARIES["+"](texts, nil, { text = 0 })
    T.eq({ round, full }, { round, (got:gsub("%.0$", "")) })
    T.eq({ round, ("%s%d.%02d"):format(sign, math.floor(cents / 100), cents % 100) },
      { round, (columns.SUMMARIES["$"](texts, nil, { text = 0 })) })
    local middle = math.floor((2 * size + 100 * count) / (200 * count))
    T.eq({ round, ("%s%d.%02d"):format(sign, math.floor(middle / 100), middle % 100) },
      { round, (columns.SUMMARIES.mean(texts, { before = "", after = "", flags = "", width = "", precision = "2", kind = "f" },
      { text = 0 })) })
  end
end)

T.test("an upper sum uses the calculated values below it and not their text", function()
  local function top(operator, format, groups, own)
    local list = { "#+COLUMNS: %Cost{" .. operator .. (format and ";" .. format or "") .. "}", "* A" }
    for _, texts in ipairs(groups) do
      list[#list + 1] = "** B"
      if own then vim.list_extend(list, { ":PROPERTIES:", ":Cost: " .. own, ":END:" }) end
      for _, text in ipairs(texts) do vim.list_extend(list, { "*** C", ":PROPERTIES:", ":Cost: " .. text, ":END:" }) end
    end
    local found, messages = columns.values(entry_of(table.concat(list, "\n")), columns.read(list[1]))
    return found[1].shown[1], messages[1]
  end
  local many, tenth = {}, { "[X]" }
  for index = 1, 200 do many[index] = index == 1 and "[ ]" or "[X]" end
  local pair = { { "0.4", "0.4" }, { "0.4", "0.4" } }
  for _, case in ipairs({ { "$5.50", "+", "$%.2f", { { "1.5", "2" }, { "2" } } }, { "2", "+", "%.0f", pair },
    { "2", "+", "%.0f", pair, "7" },
    { "3", "+", "%.0f", { { "0.7", "0.7" }, { "0.7", "0.7" } } }, { "1.6", "+", nil, pair, "7" }, { "0.02", "$", nil,
    { { "0.004", "0.004" }, { "0.004", "0.004" } } },
    { "1", "+", nil, { { "x1" }, { "1" } } }, { "2", "max", "%.0f", { { "1.6" }, { "1.8" } } }, { "0.6", "mean", nil, { { "1", "0", "0" },
    { "2", "0.6", "0" } } },
    { "EUR 0.3", "min", "EUR %.1f", { { "0.3", "4" }, { "2" } } }, { "0.50", "mean", "%.2f", { { "1", "0", "0" }, { "1", "1", "0" } } },
    { "3.0", "min", nil, { { "3.0", "4" }, { "5" } } }, { "[0%]", "X%", nil, { many } }, { "[50%]", "X%", nil, { many, tenth } },
    { "3-6", "est+", nil, { { "1.4-3.4" }, { "1.4-3.4" } } },
    { "0:01:01", ":", nil, { { "0:00:20.5" }, { "0:01:01" } } }, { "2:01", ":mean", nil, { { "1:00", "1:01" }, { "3:01", "3:02" } } },
    { "2min", "@mean", nil, { { "1", "2" }, { "2", "3" } } }, { "#ERROR", "+", "%.2f", { { ("1"):rep(35) }, { "1" } } } }) do
    T.eq({ case[2], case[1] }, { case[2], (top(case[2], case[3], case[4], case[5])) })
  end
  T.eq({ "$5.50", nil }, { top("+", "$%.2f", { { "1.5", "2" }, { "2" } }) })
end)

T.test("columns in an example below a heading do not count", function()
  local entry = entry_of("text\n* A\n#+BEGIN_EXAMPLE\n#+COLUMNS: %ITEM %X\n#+END_EXAMPLE")
  T.eq({ nil, config.options().columns.default }, { columns.definition(entry.outline).row, columns.definition(entry.outline).text })
end)

T.test("times keep their seconds beside a plain number, and an age reads its own text", function()
  local function result(operator, ...) return (columns.SUMMARIES[operator]({ ... }, nil, { text = 0, now = 0 })) end
  T.eq({ "0:59:01", "0:56:00", "25:10", "1d 1:02", "-6d 4h" }, { result(":mean", "1:02:03", "56"), result(":min", "1:02:03", "56"),
    result(":", "1500", "10"), result(":", "1:02:03", "1d"), result("@mean", "-13d 8h", "1d") })
  T.eq("4h 6min", result("@max", "4.1h"))
  for digits, count in pairs({ [40] = 0, [330] = 1 }) do
    local notes = { text = 0, now = 0 }
    columns.SUMMARIES["@max"]({ ("9"):rep(digits) .. "h" }, nil, notes)
    T.eq({ digits, count }, { digits, notes.text })
  end
  T.eq({ "0:01:00", "0:00:20", "0:06", "0:00:13" }, { result(":", "0:00:20", "0:00:20", "0:00:20"), result(":mean", "0:00:20", "0:00:20",
    "0:00:20"),
    result(":", "0.1h", "0:00"), result(":mean", "0:00:20", "0:00:20", "0:00:01") })
end)

T.test("the columns of a long file are read without reading every heading", function()
  local list = { "#+COLUMNS: %ITEM %A{+} %B{+} %TODO" }
  for index = 1, 50 do vim.list_extend(list, { "* TODO H" .. index, ":PROPERTIES:", ":A: 1", ":END:", "text" }) end
  local entry, links = entry_of(table.concat(list, "\n")), require("straps-org.links")
  local real, count = { parse.section, parse.properties, links.read }, { 0, 0, 0 }
  local function counted(number) return function(...) count[number] = count[number] + 1 return real[number](...) end end
  parse.section, parse.properties, links.read = counted(1), counted(2), counted(3)
  local ok, problem = pcall(function()
    local found = columns.definition(entry.outline)
    count[2] = 0
    columns.values(entry, columns.read(found.text))
  end)
  parse.section, parse.properties, links.read = unpack(real)
  T.eq({ true, nil, { 1, 50, 0 } }, { ok, problem, count })
end)

local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 14)
local child, test = H.child, H.test

local HEAD = "#+COLUMNS: %20ITEM(Task) %TODO %PRIORITY(P) %TAGS %Effort(Time){:} %Cost{+} %Ok{X/}"
local TREE = HEAD .. [[

* TODO Release :work:
:PROPERTIES:
:Cost: 99
:END:
** DONE Notes
CLOSED: [2026-12-26 Sat 10:00]
:PROPERTIES:
:Effort: 1:30
:Cost: 12
:Ok: [X]
:END:
** TODO Test
:PROPERTIES:
:Effort: 3:00
:Cost: 30
:Ok: [ ]
:END:
*** Machine
* TODO Paper
:PROPERTIES:
:Cost_ALL: 1 2 3
:END:]]

local function begin(text, line, options)
  H.begin({ ["a.org"] = text or TREE }, options)
  H.edit("a.org", line or 1)
  child.keys(",K")
end
local function file_lines() return child.lua("return vim.api.nvim_buf_get_lines(vim.fn.bufnr('a.org'), 0, -1, false)") end
local function file_text() return table.concat(file_lines(), "\n") end
local function tick() return child.lua("return vim.api.nvim_buf_get_changedtick(vim.fn.bufnr('a.org'))") end
local function undos() return child.lua("return vim.api.nvim_buf_call(vim.fn.bufnr('a.org'), function() return vim.fn.undotree().seq_cur end)") end
local function told(...) T.eq({ ... }, child.notices()) end
local function row(number) return (child.screen()[number + 1]:gsub("%s+$", "")) end
local function note() return vim.trim(child.screen()[13]) end
local function has(text) T.eq({ text, true }, { text, file_text():find(text, 1, true) ~= nil or file_text() }) end

test("the view shows values and sums and leaves the file as it is", function()
  begin(TREE, 4)
  T.eq("⟦ Release ⟧", vim.trim(row(1):match("^.-⟧")))
  T.eq("TODO  B  work  Σ 4:30  Σ 42  Σ [1/2]", row(1):match("TODO.*$"))
  T.eq("DONE  B          1:30    12  ╪", row(2):match("DONE.*$"))
  T.eq("TODO  B          3:00    30  ∘", row(3):match("TODO.*$"))
  T.eq({ 5, 1 }, { #child.lines(), child.cursor()[1] })
  local before = tick()
  H.keys("$", "h", "j", "k", "0", "<Tab>", "<Tab>", "t", "t", "l", ">", "<", "r")
  T.eq({ before, TREE }, { tick(), file_text() })
  child.keys("jj")
  child.keys("q")
  T.eq({ "a.org", 4 }, { H.name(), child.cursor()[1] })
  begin(TREE, 1)
  T.eq(5, #vim.tbl_filter(function(line) return line:find("%S") end, child.lines()))
  child.keys("jjo")
  T.eq({ "a.org", { 13, 8 } }, { H.name(), child.cursor() })
  told()
end)

test("the details line names the sum, the value of the file and the allowed values", function()
  begin(TREE, 1)
  H.keys("$", "h")
  T.eq("Cost  42  {+} of the headings below  the file has 99", note())
  H.keys("<CR>", "n")
  told("Org: this value comes from the headings below. Change one of those", "Org: this value comes from the headings below. Change one of those")
  child.keys("jjjj")
  T.eq("Cost  empty  one of 1, 2, 3", note())
end)

test("every field changes the file through the action of the file, one undo step each", function()
  begin(TREE, 1)
  child.keys("jj")
  local before = undos()
  H.answer("Trial", "4:00", "31")
  child.keys("0<CR>")
  has("** TODO Trial\n")
  child.keys("ln")
  has("** DONE Trial\nCLOSED: ")
  child.keys("p")
  has("** TODO Trial\n:PROPERTIES:")
  child.keys("ln")
  has("** TODO [#B] Trial\n")
  child.keys("ll<CR>")
  has(":Effort: 4:00\n")
  child.keys("l<CR>")
  has(":Cost: 31\n")
  child.keys("l<C-Space>")
  has(":Cost: 31\n:Ok: [X]\n")
  T.eq({ "Title: ", "Planned time (1:30, 90min, 2h, empty for none): ", "Cost (empty removes it): " }, H.asked())
  T.eq({ "TODO  B          4:00    31  ╪", "TODO  B  work  Σ 5:30  Σ 43  Σ [2/2]" }, { row(3):match("TODO.*$"), row(1):match("TODO.*$") })
  T.eq(true, child.screen()[1]:find("unsaved", 1, true) ~= nil)
  T.eq(before + 7, undos())
  for _ = 1, 7 do child.keys("u") end
  T.eq(TREE, file_text())
  child.keys("<C-r>")
  has("** TODO Trial\n")
  T.eq("│ ∘ Trial", vim.trim(row(3):match("^.- %s")))
end)

test("state, tags, dates, category and typed values are edited as in the file", function()
  begin("#+COLUMNS: %ITEM %TODO %TAGS %SCHEDULED %DEADLINE %CATEGORY %Size %CLOCKSUM\n* TODO A\n:PROPERTIES:\n:Size_ALL: 1 :ETC\n:END:", 1)
  H.answer("DONE", "home")
  child.keys("l<CR>")
  has("* DONE A\nCLOSED: ")
  child.keys("u")
  child.keys("l<CR>")
  has("* TODO A")
  has(":home:")
  child.keys("l<CR>")
  child.keys("2027-05-05<CR>")
  has("SCHEDULED: <2027-05-05 Wed>")
  child.keys("l<CR>")
  child.keys("2027-05-06<CR>")
  has("DEADLINE: <2027-05-06 Thu>")
  child.keys("l")
  H.answer("mine")
  child.keys("<CR>")
  has(":CATEGORY: mine")
  child.keys("l")
  child.lua([[
    vim.ui.select = function(list, options, done) _G.shown = vim.tbl_map(options.format_item, list) done(list[2]) end
    vim.ui.input = function(_, done) done(" 77 ") end
  ]])
  child.keys("<CR>")
  T.eq({ "1", "another value" }, child.lua("return _G.shown"))
  has(":Size: 77\n")
  child.keys("l<CR>")
  told("Org: CLOCKSUM comes from the text of the file and is not edited here")
  T.eq("A ⟧", row(1):match("A ⟧"))
  T.eq(true, row(1):find("TODO  home  2027-05-05 Wed  2027-05-06 Thu  mine", 1, true) ~= nil or row(1))
end)

test("allowed values are chosen, stepped through and changed", function()
  begin(TREE, 1)
  H.keys("G", "$", "h")
  H.answer("2", "5 6 :ETC", nil)
  child.keys("<CR>")
  T.eq({ "1,2,3" }, H.asked())
  has(":Cost: 2")
  child.keys("n")
  has(":Cost: 3")
  child.keys("n")
  has(":Cost: 1")
  child.keys("p")
  has(":Cost: 3")
  child.keys("a")
  has(":Cost_ALL: 5 6 :ETC")
  T.eq("Cost  3  one of 5, 6 or another", note())
  child.keys("kn")
  told("Org: there are no allowed values for Cost. Set them with a")
end)

test("the prefix offers the actions for the heading under the cursor", function()
  begin("* TODO One\n* TODO Two", 1, "{ prefix = '<Leader>o' }")
  child.keys("\\oK")
  child.keys("\\ot")
  T.eq("straps-org-columns", child.lua("return vim.bo.filetype"))
  has("* DONE One\nCLOSED: ")
  has("\n* TODO Two")
  told()
end)

test("nothing is written when the heading changed since it was drawn", function()
  begin(TREE, 1)
  child.keys("jj$")
  child.lua([[
    local buf = vim.fn.bufnr("a.org")
    vim.api.nvim_buf_set_lines(buf, 16, 17, true, { ":Ok: [-]" })
    vim.api.nvim_feedkeys(vim.keycode("<C-Space><C-Space>"), "xt", false)
  ]])
  has(":Cost: 30\n:Ok: [-]\n")
  local refused = "Org: the heading changed since it was drawn, so nothing was written"
  told(refused, refused)
  H.settle()
  T.eq("TODO  B          3:00    30  ◐", row(3):match("TODO.*$"))
  child.lua([[
    vim.fn.confirm = function() return 1 end
    vim.api.nvim_buf_set_lines(vim.fn.bufnr("a.org"), 0, 0, true, { "text" })
    vim.api.nvim_feedkeys("=", "xt", false)
  ]])
  told("Org: the file changed since it was drawn, so nothing was written")
  has(":Cost: 99")
end)

local function change_file(code)
  child.lua("local b = vim.fn.bufnr('a.org') loadstring('local b = ... ' .. ...)(b) _G.changed = vim.api.nvim_buf_get_lines(b, 0, -1, false)", code)
end
local function soon(code)
  child.lua("local code = ... vim.defer_fn(function() local b = vim.fn.bufnr('a.org') loadstring('local b = ... ' .. code)(b) _G.changed = vim.api.nvim_buf_get_lines(b, 0, -1, false) end, 60)", code)
end
local function untouched() T.eq(child.lua("return _G.changed"), file_lines()) end
local function answer_later()
  child.lua([[
    _G.old_input, _G.old_select, _G.answer = _G.old_input or vim.ui.input, _G.old_select or vim.ui.select, nil
    vim.ui.input = function(_, done) _G.answer = done end
    vim.ui.select = function(list, _, done)
      _G.answer = function(text) done(text == "another value" and list[#list] or text) end
    end]])
end
local function answer(text) child.lua("local done = _G.answer _G.answer = nil done(...)", text) end
local function answer_now() child.lua("vim.ui.input, vim.ui.select = _G.old_input, _G.old_select") end
local FIVE = "#+COLUMNS: %ITEM %TODO %Cost{+}\n#+PROPERTY: Cost_ALL 1 2 3 :ETC\n* One\n:PROPERTIES:\n:Cost: 1\n:END:\n* Two\n:PROPERTIES:\n:Cost: 1\n:END:\n* Three"
local GONE = 'Org: the heading changed meanwhile: there is no heading "Two"'
local CHANGED = 'Org: the heading "Two" changed meanwhile, so nothing was written'
local DELETE, VALUE = "vim.api.nvim_buf_set_lines(b, 6, 10, true, {})", "vim.api.nvim_buf_set_lines(b, 8, 9, true, { ':Cost: 500' })"

test("a value that is chosen or typed later is written only into the heading and value of the question", function()
  for _, code in ipairs({ DELETE, VALUE }) do
    for _, step in ipairs({ "choose", "another", "type", "title" }) do
      begin(FIVE, 1)
      child.keys("j")
      answer_later()
      child.keys(step == "title" and "0<CR>" or "$<CR>")
      if step == "type" or step == "another" then answer("another value") end
      if step == "another" then
        answer(nil)
        child.keys("<CR>")
      end
      change_file(code)
      H.settle()
      answer(step == "another" and "another value" or "2")
      H.settle()
      if step == "title" and code == VALUE then
        local wanted = child.lua("return _G.changed")
        wanted[7] = "* 2"
        T.eq(wanted, file_lines())
      else
        T.eq({ step, code == DELETE and GONE or CHANGED }, { step, child.notices()[1] })
        untouched()
      end
      answer_now()
    end
  end
  begin(FIVE, 1)
  child.keys("j")
  answer_later()
  child.keys("$<CR>")
  child.lua("vim.cmd('vsplit') vim.api.nvim_win_set_cursor(0, { 3, 0 })")
  change_file("vim.api.nvim_buf_set_lines(b, 2, 2, true, { '* New' })")
  H.settle()
  answer("2")
  answer_now()
  local wanted = child.lua("return _G.changed")
  wanted[10] = ":Cost: 2"
  T.eq(wanted, file_lines())
  told()
end)

test("a title or a list of allowed values that changed is not replaced by a late answer", function()
  for _, each in ipairs({ { "0<CR>", "vim.api.nvim_buf_set_text(b, 6, 2, 6, 5, { 'Too' })", CHANGED },
    { "$a", "vim.api.nvim_buf_set_lines(b, 7, 8, true, { ':PROPERTIES:', ':Cost_ALL: 7 8' })", CHANGED } }) do
    begin(FIVE, 1)
    child.keys("j")
    answer_later()
    child.keys(each[1])
    change_file(each[2])
    H.settle()
    answer("9")
    H.settle()
    untouched()
    told(each[3])
    answer_now()
  end
end)

test("a late answer finds one of two headings with the same path when only another part changed", function()
  local two = "\n* Two\n:PROPERTIES:\n:Cost: 1\n:END:"
  local file = "#+COLUMNS: %ITEM %Cost\n#+PROPERTY: Cost_ALL 1 2 3\n* One" .. two .. two .. "\n* Up\n** Low\n* End"
  local function late(line, code, wanted, message)
    begin(file, line)
    child.lua("vim.cmd('normal! 0')")
    child.keys("$<CR>")
    change_file(code)
    H.settle()
    answer("2")
    H.settle()
    local now, said = child.lua("return _G.changed"), child.notices()
    if wanted then table.remove(now, wanted) table.insert(now, wanted, ":Cost: 2") end
    T.eq({ line, now, message }, { line, file_lines(), said[#said] })
  end
  begin(file, 1)
  answer_later()
  late(8, "vim.api.nvim_buf_set_lines(b, 2, 3, true, { '* New', 'text' })", 11)
  late(4, "vim.api.nvim_buf_set_lines(b, -1, -1, true, { '* New' })", 6)
  late(4, "vim.api.nvim_buf_set_lines(b, 3, 7, true, {})", nil, CHANGED)
  late(8, "vim.api.nvim_buf_set_lines(b, 3, 7, true, {})", 6, "Org: the heading of this view is gone, so it shows the whole file")
  late(8, "vim.api.nvim_buf_set_lines(b, 9, 10, true, { ':Cost: 3' })", nil, CHANGED)
  answer_now()
end)

test("a key directly after a late answer counts", function()
  begin(FIVE, 1)
  answer_later()
  child.keys("$j<CR>")
  child.lua("vim.keymap.set('n', 'Y', function() local done = _G.answer done('2') end)")
  child.keys("Yn")
  T.eq(":Cost: 3", file_lines()[9])
  child.lua("vim.cmd('belowright vsplit') vim.api.nvim_win_set_buf(0, vim.fn.bufnr('a.org')) vim.api.nvim_win_set_cursor(0, { 1, 0 })")
  child.keys(",K")
  child.keys("$j<CR>")
  child.keys("Y<C-w>hn")
  answer_now()
  T.eq(":Cost: 3", file_lines()[9])
  told()
  child.lua("vim.cmd('only')")
end)

test("a change from outside is noticed after a key on another heading", function()
  begin(FIVE, 1)
  child.keys("$")
  child.lua([[
    vim.api.nvim_buf_set_lines(vim.fn.bufnr("a.org"), 8, 9, true, { ":Cost: 500" })
    vim.api.nvim_feedkeys("njn", "xt", false)
  ]])
  T.eq({ ":Cost: 2", ":Cost: 500" }, { file_lines()[5], file_lines()[9] })
  told("Org: the heading changed since it was drawn, so nothing was written")
end)

test("another value is asked for the heading of the list, wherever the cursor went", function()
  begin(FIVE, 1)
  child.keys("j")
  answer_later()
  child.keys("$<CR>")
  change_file("vim.api.nvim_buf_set_lines(b, 2, 2, true, { '* New', 'text', 'text', 'text' })")
  H.settle()
  child.lua("vim.api.nvim_win_set_cursor(0, { 4, 0 })")
  answer("another value")
  answer("9")
  H.settle()
  answer_now()
  local wanted = child.lua("return _G.changed")
  wanted[13] = ":Cost: 9"
  T.eq(wanted, file_lines())
  told()
end)

test("the prefix menu of the view works on the heading where it was opened", function()
  local STATE = "vim.api.nvim_buf_set_lines(b, 6, 7, true, { '* DONE Two' })"
  for _, each in ipairs({ { DELETE, GONE }, { STATE, CHANGED }, { VALUE } }) do
    begin(FIVE, 1)
    child.keys("j")
    soon(each[1])
    child.keys(",")
    vim.wait(450)
    child.keys("t")
    H.settle()
    if each[2] then
      untouched()
      told(each[2])
    else
      local wanted = child.lua("return _G.changed")
      wanted[7] = "* TODO Two"
      T.eq(wanted, file_lines())
      told()
    end
  end
  begin(FIVE, 7)
  soon("vim.api.nvim_buf_set_lines(b, 2, 2, true, { '* New' })")
  child.keys(",")
  vim.wait(450)
  child.keys("t")
  T.eq("* TODO Two", file_lines()[8])
end)

test("the sums are not written when the file changed during the question", function()
  begin(TREE, 1)
  child.lua([[
    _G.old_confirm = _G.old_confirm or vim.fn.confirm
    vim.fn.confirm = function()
      local buf = vim.fn.bufnr("a.org")
      vim.api.nvim_buf_set_lines(buf, 8, 9, true, { ":Cost: 500" })
      _G.changed = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      vim.wait(200)
      return 1
    end]])
  child.keys("=")
  vim.wait(400)
  child.lua("vim.fn.confirm = _G.old_confirm")
  H.settle()
  untouched()
  told("Org: the file changed during the question, so nothing was written")
end)

test("columns are written below the first property drawer, and names keep all their letters", function()
  begin(":PROPERTIES:\n:ID: abc\n:END:\n#+TITLE: x\n* A", 5)
  child.keys("$x")
  child.keys("W")
  H.settle()
  T.eq({ ":PROPERTIES:", ":ID: abc", ":END:", "#+TITLE: x", "#+COLUMNS: %25ITEM %TODO %3PRIORITY", "* A" }, file_lines())
  begin("#+COLUMNS: %ITEM %Größe %TODO\n* A\n:PROPERTIES:\n:Größe: 7\n:END:", 2)
  T.eq({ true, true }, { row(0):find("Größe", 1, true) ~= nil, row(1):find("7", 1, true) ~= nil })
  child.keys("$xW")
  H.settle()
  T.eq("#+COLUMNS: %ITEM %Größe", file_lines()[1])
  H.answer("8")
  child.keys("<CR>")
  has(":Größe: 8")
end)

test("columns in an example do not count, and columns directly below one do", function()
  local example = "#+BEGIN_EXAMPLE\n#+COLUMNS: %ITEM %X\n#+END_EXAMPLE\n"
  begin(example .. "* A", 4)
  H.keys("$", "x", "W")
  T.eq("#+COLUMNS: %25ITEM %TODO %3PRIORITY\n" .. example .. "* A", file_text())
  begin(example .. "#+COLUMNS: %ITEM %X %Y\n* A", 5)
  H.keys("$", "x", "W")
  T.eq(example .. "#+COLUMNS: %ITEM %X\n* A", file_text())
end)

test("columns are written below the comments at the top", function()
  for _, top in ipairs({ "# -*- mode: org; fill-column: 33 -*-\n", "# one\n#\n#+TITLE: x\n" }) do
    begin(top .. "text\n* A", 1)
    child.keys("q")
    child.keys("G,K")
    H.keys("$", "x", "W")
    T.eq(top .. "#+COLUMNS: %25ITEM %TODO %3PRIORITY\ntext\n* A", file_text())
  end
  for _, element in ipairs({ "#+BEGIN: clocktable\n| 1 |\n#+END:\n", "#+NAME: x\n| 1 |\n", "#+RESULTS: calc\n| 1 |\n",
    "#+TBLNAME: x\n| 1 |\n", "#+ATTR_HTML: x\n| 1 |\n", "#+CAPTION[a]: x\n| 1 |\n" }) do
    begin("#+TITLE: x\n" .. element .. "* A", 1)
    child.keys("q")
    child.keys("G,K")
    H.keys("$", "x", "W")
    T.eq("#+TITLE: x\n#+COLUMNS: %25ITEM %TODO %3PRIORITY\n" .. element .. "* A", file_text())
  end
end)

test("a change in one view counts at once in another view of the file", function()
  begin(FIVE:gsub("1 2 3", "1 2 3 4 5 6"), 7)
  child.lua("vim.cmd('belowright vsplit') vim.api.nvim_win_set_buf(0, vim.fn.bufnr('a.org')) vim.api.nvim_win_set_cursor(0, { 7, 0 })")
  child.keys(",K")
  child.keys("$<C-w>h$")
  child.keys("nn<C-w>lnnu<C-w>hn")
  T.eq(":Cost: 5", file_lines()[9])
  told()
  child.lua("vim.cmd('only')")
end)

test("a count repeats a step as one undo step, and repeats undo and redo", function()
  begin(FIVE:gsub("1 2 3", "1 2 3 4 5 6"), 7)
  local before = file_text()
  local function cost() return file_lines()[9] end
  child.keys("$3nn")
  T.eq(":Cost: 5", cost())
  child.keys("u")
  T.eq(":Cost: 4", cost())
  child.keys("u")
  T.eq(before, file_text())
  child.keys("9<C-r>")
  T.eq(":Cost: 5", cost())
  child.keys("p2p")
  T.eq(":Cost: 2", cost())
  child.keys("3u")
  T.eq(":Cost: 4", cost())
  child.keys("9u")
  T.eq(before, file_text())
  told()
  begin("#+COLUMNS: %ITEM %A %B %C\n* A\n* B\n* C", 1)
  child.keys("gg5<M-j>")
  T.eq("#+COLUMNS: %ITEM %A %B %C\n* B\n* C\n* A", file_text())
  told("Org: this is the last heading here")
  child.keys("u")
  T.eq("#+COLUMNS: %ITEM %A %B %C\n* A\n* B\n* C", file_text())
  child.keys("$2<M-h>W")
  T.eq("#+COLUMNS: %ITEM %C %A %B", file_lines()[1])
end)

test("a column of width 0 keeps the header above its values, and a negative age stands at the right", function()
  begin("#+COLUMNS: %ITEM %0Cost %Ok %Age(Duration)\n* A\n:PROPERTIES:\n:Cost: 7\n:Ok: yes\n:Age: -13d 8h\n:END:", 2)
  local function column(line, word) return vim.fn.strdisplaywidth(line:sub(1, (assert(line:find(word, 1, true))) - 1)) end
  T.eq(column(row(0), "Ok "), column(row(1), "yes"))
  T.eq({ 100, true }, { vim.fn.strdisplaywidth(row(1)), vim.endswith(row(1), " -13d 8h") })
end)

test("each W is one undo step", function()
  begin("#+COLUMNS: %ITEM %A %B\n* A", 2)
  H.keys("$", "x", "W", "<M-h>", "W")
  T.eq("#+COLUMNS: %A %ITEM\n* A", file_text())
  child.keys("u")
  T.eq("#+COLUMNS: %ITEM %A\n* A", file_text())
  child.keys("u")
  T.eq("#+COLUMNS: %ITEM %A %B\n* A", file_text())
end)

test("keys that arrive together all count", function()
  begin(TREE, 1)
  H.keys("G", "$", "h")
  child.keys("nn")
  has(":Cost: 2\n")
  child.lua("vim.fn.setreg('q', 'n')")
  child.keys("2@q")
  has(":Cost: 1\n")
  told()
end)

test("a view whose file has no buffer any more says so and q opens the file", function()
  for _, key in ipairs({ "n", "=", "W", "u", "<C-r>", "<CR>", "," }) do
    begin(TREE, 1)
    child.lua("vim.cmd('bwipeout! ' .. vim.fn.bufnr('a.org'))")
    if key == "W" then child.keys("$<M-h>") end
    child.keys(key)
    H.settle()
    T.eq({ key, { "Org: the buffer of the file is gone. Press q to open the file again" } }, { key, child.notices() })
  end
  for _, key in ipairs({ "q", "o" }) do
    begin(TREE, 1)
    child.keys("jj")
    child.lua("vim.cmd('bwipeout! ' .. vim.fn.bufnr('a.org'))")
    H.settle()
    child.keys(key)
    T.eq({ "a.org", TREE, 13, {} }, { H.name(), child.text(), key == "o" and child.cursor()[1] or 13, child.notices() })
  end
end)

test("undo in a view of a file that cannot be changed says so", function()
  begin(TREE, 1)
  child.keys("G")
  child.keys("<M-k>")
  local before = file_text()
  child.lua("vim.bo[vim.fn.bufnr('a.org')].modifiable = false")
  child.keys("u")
  child.keys("<C-r>")
  H.settle()
  T.eq(before, file_text())
  local said = child.notices()
  T.eq({ 2, false }, { #said, table.concat(said):find("stack", 1, true) ~= nil })
end)

test("a new width does not calculate the values again", function()
  begin(TREE, 1)
  child.lua([[local columns = require("straps-org.columns") _G.calls, _G.old_values = 0, columns.values
    columns.values = function(...) _G.calls = _G.calls + 1 return _G.old_values(...) end]])
  H.keys("$", ">", "<lt>")
  T.eq(0, child.lua("return _G.calls"))
  child.keys("x")
  T.eq(1, child.lua("local columns = require('straps-org.columns') columns.values = _G.old_values return _G.calls"))
end)

test("each window on a view has the columns that fit into it", function()
  begin(TREE, 1)
  child.lua("vim.cmd('vsplit') vim.cmd('vertical resize 40')")
  H.settle()
  local function bars()
    return child.lua([[return vim.tbl_map(function(win)
      return { vim.api.nvim_win_get_width(win), (vim.wo[win].winbar:gsub("%%#[%w_]*#", ""):gsub("%s+$", "")) }
    end, vim.api.nvim_tabpage_list_wins(0))]])
  end
  local found = vim.tbl_filter(function(each) return each[2] ~= "" end, bars())
  T.eq(2, #found)
  table.sort(found, function(a, b) return a[1] < b[1] end)
  T.eq({ true, false, true }, { found[1][2]:find("›", 1, true) ~= nil, found[1][2]:find("Ok", 1, true) ~= nil, found[2][1] > 50 })
  for _, each in ipairs(found) do assert(vim.fn.strdisplaywidth(each[2]) <= each[1], vim.inspect(each)) end
  assert(vim.fn.strdisplaywidth(found[2][2]) > 40)
  local windows = child.lua([[return vim.tbl_map(function(win)
    return { vim.api.nvim_win_get_width(win), vim.fn.win_screenpos(win)[2] }
  end, vim.tbl_filter(function(win) return vim.wo[win].winbar ~= "" end, vim.api.nvim_tabpage_list_wins(0)))]])
  T.eq(2, #windows)
  for _, each in ipairs(windows) do
    local drawn = vim.fn.strcharpart(child.screen()[2], each[2] - 1, each[1])
    T.eq(each[1] > 40, drawn:find("[1/2]", 1, true) ~= nil)
  end
  child.keys("jj")
  child.lua("vim.cmd('wincmd w')")
  child.keys("j")
  child.lua("vim.cmd('only')")
  H.settle()
  T.eq(true, row(0):find("Ok", 1, true) ~= nil)
end)

test("the allowed values are changed in the heading that holds them, and folds follow their heading", function()
  begin("* Top\n:PROPERTIES:\n:COLUMNS: %ITEM %Cost\n:Cost_ALL: 1 2\n:END:\n** Child\n*** Deep\n** Other\n*** Low", 6)
  child.keys("$")
  H.answer("5 6")
  child.keys("a")
  T.eq("* Top\n:PROPERTIES:\n:COLUMNS: %ITEM %Cost\n:Cost_ALL: 5 6\n:END:\n** Child\n*** Deep\n** Other\n*** Low", file_text())
  local function titles() return vim.tbl_map(vim.trim, vim.tbl_filter(function(text) return text ~= "" end, child.lines())) end
  child.keys("/Other<CR>")
  child.keys("<Tab>")
  T.eq({ "Top", "Child", "Deep", "Other" }, titles())
  change_file("vim.api.nvim_buf_set_lines(b, 5, 5, true, { '** New', '*** Newer' })")
  H.settle()
  T.eq({ "Top", "New", "Newer", "Child", "Deep", "Other" }, titles())
end)

test("the sums are written after a question and undone in one step", function()
  begin(TREE, 1)
  child.lua("_G.old_confirm = _G.old_confirm or vim.fn.confirm _G.answer = 2 vim.fn.confirm = function(text) _G.question = text return _G.answer end")
  child.keys("=")
  T.eq({ "Write the sums into 1 heading?", TREE }, { child.lua("return _G.question"), file_text() })
  child.lua("_G.answer = 1")
  local before = undos()
  child.keys("=")
  has("* TODO Release :work:\n:PROPERTIES:\n:Cost: 42\n:Effort: 4:30\n:Ok: [1/2]\n:END:")
  T.eq(before + 1, undos())
  child.keys("=")
  told("Org: there is no sum to write")
  child.keys("u")
  T.eq(TREE, file_text())
  child.lua("vim.fn.confirm = _G.old_confirm")
end)

test("columns are added, moved, sized and dropped, and written where they came from", function()
  begin(TREE, 1)
  H.answer("Owner(Who)")
  H.keys("$", "+", "<M-h>", "<M-h>", "<lt>", "<lt>", "h", "x")
  T.eq(true, child.screen()[1]:find("columns changed", 1, true) ~= nil)
  T.eq(TREE, file_text())
  child.keys("W")
  T.eq("#+COLUMNS: %20ITEM(Task) %TODO %PRIORITY(P) %TAGS %1Owner(Who) %Cost{+} %Ok{X/}", file_lines()[1])
  T.eq(false, child.screen()[1]:find("columns changed", 1, true) ~= nil)
  child.keys("W")
  told("Org: the file has these columns already")
  child.keys("0x")
  child.keys("<C-Space>")
  told("Org: the column of the titles stays", "Org: this value is not a checkbox")
  H.answer("Cost{?}")
  child.keys("+")
  told("Org: the summary {?} is not known")
  begin("#+TITLE: x\ntext\n* A", 3)
  child.keys("$x")
  child.keys("W")
  T.eq({ "#+TITLE: x", "#+COLUMNS: %25ITEM %TODO %3PRIORITY", "text" }, vim.list_slice(file_lines(), 1, 3))
  begin("* A\n:PROPERTIES:\n:COLUMNS: %ITEM %TODO\n:END:\n** B", 5)
  T.eq(3, #child.lines())
  child.keys("$xW")
  has(":COLUMNS: %ITEM\n")
end)

test("two views of one file have their own folds and columns, and both follow a change", function()
  begin(TREE, 1)
  child.keys("<Tab>")
  child.keys("$x")
  T.eq({ 3, true }, { #child.lines(), row(1):find("+3", 1, true) ~= nil })
  child.lua("vim.cmd('belowright vsplit') vim.api.nvim_win_set_buf(0, vim.fn.bufnr('a.org')) vim.api.nvim_win_set_cursor(0, { 1, 0 })")
  child.keys(",K")
  T.eq(6, #child.lines())
  local names = child.lua("return vim.tbl_map(function(win) return vim.fn.bufname(vim.api.nvim_win_get_buf(win)):match('^org://columns/%d+/(.*)$') end, vim.api.nvim_list_wins())")
  T.eq("a.org", names[1])
  H.answer("Task")
  child.keys("0<CR>")
  H.settle()
  local first = child.lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(vim.fn.win_getid(1)), 0, -1, false)")
  T.eq({ 3, "  Task", 6 }, { #first, (first[1]:gsub("^ +", "  ")), #child.lines() })
  child.lua("vim.fn.win_gotoid(vim.fn.win_getid(1)) vim.cmd('only')")
  H.settle()
  T.eq({ true, false }, { child.screen()[1]:find("columns changed", 1, true) ~= nil, child.screen()[1]:find("Ok", 1, true) ~= nil })
end)

test("headings move among their neighbours and the cursor stays on them", function()
  begin(TREE, 1)
  child.keys("jj")
  child.keys("<M-k>")
  T.eq({ "Test", 2 }, { child.lines()[2]:match("Test"), child.cursor()[1] })
  child.keys("<M-k>")
  told("Org: this is the first heading here")
  child.keys("<M-j>")
  T.eq({ TREE, 3 }, { file_text(), child.cursor()[1] })
end)

test("hidden columns are counted, wide characters stay in line and the cursor keeps its distance", function()
  local list = { HEAD }
  for index = 1, 40 do list[#list + 1] = "* 日本語 " .. index end
  begin(table.concat(list, "\n"), 1)
  child.lua("vim.o.scrolloff = 10 vim.o.columns = 45")
  H.settle()
  T.eq(true, child.screen()[1]:find("2›", 1, true) ~= nil)
  child.keys("$")
  T.eq(true, child.screen()[1]:find("‹1", 1, true) ~= nil)
  child.keys("20G")
  T.eq({ 20, "Ok" }, { child.cursor()[1], note():match("^%S+") })
  child.keys("G")
  T.eq(40, child.cursor()[1])
  child.lua("vim.o.scrolloff = 0 vim.o.columns = 100")
  begin(table.concat(list, "\n"), 1)
  for _ = 1, 25 do child.keys("j") end
  T.eq(true, child.lua("return vim.fn.winline() < vim.fn.winheight(0)"))
end)

test("a view of one heading follows its heading, and a view whose heading is gone shows the file", function()
  begin("* A\n:PROPERTIES:\n:COLUMNS: %ITEM %TODO\n:END:\n** B\n* C", 5)
  T.eq(3, #child.lines())
  child.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('a.org'), 0, 1, true, { '* Z' })")
  H.settle()
  T.eq({ "  Z", "    B" }, vim.tbl_map(function(line) return (line:gsub("%s+$", "")) end, vim.list_slice(child.lines(), 1, 2)))
  child.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('a.org'), 0, 5, true, {})")
  H.settle()
  told("Org: the heading of this view is gone, so it shows the whole file")
  T.eq({ "* C" }, file_lines())
  child.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('a.org'), 0, -1, true, { 'text' })")
  H.settle()
  told("Org: there is no heading in this file any more")
  T.eq("a.org", H.name())
end)

test("a view follows typing when it ends, and a file read again from the disk", function()
  begin(TREE, 1)
  child.lua("vim.cmd('belowright vsplit') vim.api.nvim_win_set_buf(0, vim.fn.bufnr('a.org')) vim.api.nvim_win_set_cursor(0, { 2, 0 })")
  local function first() return vim.trim(child.lua("return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(vim.fn.win_getid(1)), 0, 1, false)")[1]) end
  child.keys("cc* Typed")
  H.settle()
  T.eq("Release", first())
  child.keys("<Esc>")
  H.settle()
  T.eq("Typed", first())
  child.lua("vim.cmd('silent write') vim.o.autoread = true")
  H.put("a.org", "* From the disk")
  child.lua("vim.cmd('checktime')")
  H.settle()
  T.eq("From the disk", first())
  child.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('a.org'), 0, 1, true, { '* Later' })")
  H.settle()
  T.eq("Later", first())
end)

test("the finished headings of the last days are drawn from CLOSED", function()
  local day, now = os.date("%Y-%m-%d %a"), os.date("*t")
  local before = os.date("%Y-%m-%d %a", os.time({ year = now.year, month = now.month, day = now.day - 1, hour = 12 }))
  begin(("* P\n** DONE a\nCLOSED: [%s]\n** DONE b\nCLOSED: [%s]\n** TODO c\n** DONE d\nCLOSED: [2020-01-01 Wed]\n** DONE e\nCLOSED: [2020-01-01 Wed]"
    .. "\n** DONE f\nCLOSED: [2020-01-01 Wed]\n** DONE g\nCLOSED: [%s]"):format(day, day, before), 1)
  child.keys("t")
  T.eq("············▄█ 6/7", row(1):match("·.*$"))
  child.keys("t")
  T.eq(nil, row(1):match("·.*$"))
  child.lua("vim.o.columns = 50")
  child.keys("t")
  told("Org: the window is too narrow for the finished headings")
  child.lua("vim.o.columns = 100")
end)

test("the option gives the columns when the file has none", function()
  begin("* A\n:PROPERTIES:\n:Cost: 5\n:END:", 1, "{ columns = { default = '%ITEM(Name) %Cost(Price)' } }")
  T.eq({ true, true }, { child.screen()[1]:find("Name", 1, true) ~= nil, vim.endswith(child.screen()[1]:gsub("%s+$", ""), "Price") })
  begin("text", 1)
  told("Org: there is no heading in this file")
end)

test("opening names what cannot be calculated", function()
  begin("#+COLUMNS: %ITEM %Cost{+} %Size{?}\n* A\n** B\n:PROPERTIES:\n:Cost: many\n:END:", 1)
  told("Org: the summary {?} is not known, so its column shows the plain values. a value that is not a number or time counts as 0")
end)

test("a block of properties is inserted and filled", function()
  H.begin({ ["a.org"] = TREE .. "\n* End\n" })
  H.edit("a.org", #vim.split(TREE, "\n") + 2)
  child.keys(",wv")
  T.eq(true, H.has("#+BEGIN: columnview"))
  T.eq(true, H.has("#+END:"))
end)

test("a session opens the file instead of the view, and leaves the agenda out", function()
  for _, twins in ipairs({ false, true }) do
    H.begin({ ["a.org"] = "* A\n* B", ["below/a.org"] = "* C" })
    child.lua("vim.cmd('filetype plugin on | silent! only! | enew | edit ' .. ...)", H.path("a.org"))
    local function keys_of_file()
      return child.lua([[
        local buf = vim.fn.bufnr((...))
        return { vim.bo[buf].filetype, #vim.api.nvim_buf_get_keymap(buf, "n") }]], H.path("a.org"))
    end
    local usual = keys_of_file()
    T.eq({ "org", true }, { usual[1], usual[2] > 0 })
    child.at(2)
    if twins then child.lua("vim.cmd.badd(...)", H.path("below/a.org")) end
    child.keys(",K")
    child.keys(":Org agenda<CR>")
    H.settle()
    local shown = child.lua([[
      local shown = {}
      local function names()
        local out = {}
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do out[#out + 1] = vim.fs.basename(vim.fn.bufname(vim.api.nvim_win_get_buf(win))) end
        table.sort(out)
        return out
      end
      local session = ... .. "/session.vim"
      shown.before = names()
      vim.cmd("mksession! " .. session)
      vim.cmd("silent! only! | enew")
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if buf ~= vim.api.nvim_get_current_buf() then vim.api.nvim_buf_delete(buf, { force = true }) end
      end
      vim.cmd("silent source " .. session)
      shown.after = names()
      shown.left = vim.tbl_filter(function(buf) return vim.api.nvim_buf_get_name(buf):find("^org://") ~= nil end, vim.api.nvim_list_bufs())
      return shown]], H.folder)
    T.eq({ before = { "a.org", "agenda" }, after = twins and { "", "" } or { "", "a.org" }, left = {} }, shown)
    if not twins then T.eq(usual, keys_of_file()) end
  end
end)

test("opening takes at most 300 ms and a key at most 10 ms at 20,000 lines", function()
  local list = { HEAD }
  for index = 1, 2500 do
    vim.list_extend(list, { ("*"):rep(index % 4 + 1) .. " TODO Heading " .. index, ":PROPERTIES:", ":Effort: 0:" .. 10 + index % 50,
      ":Cost: " .. index, ":END:", "text", "more text", "- [ ] item" })
  end
  H.begin({ ["a.org"] = list })
  H.edit("a.org", 1)
  local times = child.lua([[
    local best = { open = math.huge }
    local function median(key)
      local out = {}
      for index = 1, 21 do
        local start = vim.uv.hrtime()
        vim.api.nvim_feedkeys(key, "xt", false)
        vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
        vim.cmd("redraw")
        out[index] = (vim.uv.hrtime() - start) / 1e6
      end
      table.sort(out)
      return out[11]
    end
    for _ = 1, 3 do
      vim.cmd("buffer a.org")
      local start = vim.uv.hrtime()
      require("straps-org.actions").run("columns")
      vim.cmd("redraw")
      best.open = math.min(best.open, (vim.uv.hrtime() - start) / 1e6)
    end
    for _, key in ipairs({ "j", "l", "\4" }) do best[key] = math.min(median(key), median(key), median(key)) end
    return best
  ]])
  if vim.env.SHOW then io.stdout:write(vim.inspect(times), "\n") end
  T.eq({ true, true, true, true }, { times.open <= 300 or times.open, times.j <= 10 or times.j, times.l <= 10 or times.l, times["\4"] <= 10 or times["\4"] })
end)

test("the message about a lost heading of a view waits, and a refusal comes at once", function()
  begin("* A\n:PROPERTIES:\n:COLUMNS: %ITEM %TODO\n:END:\n** B\n* C", 5)
  T.eq({ "show", 1 }, child.kind("the heading of this view is gone", function()
    child.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('a.org'), 0, 5, true, {})")
  end))
  begin("* A\n** B", 2)
  T.eq({ "answer", 1 }, child.kind("there is no sum to write", function() child.keys("=") end))
end)
