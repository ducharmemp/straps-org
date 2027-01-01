local T = ...
local complete = require("straps-org.complete")
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 40)
local child, test = H.child, H.test
local YEAR = os.date("%Y")

local FILES = {
  ["a.org"] = table.concat({ "#+todo: OPEN WAIT | DONE GONE", "#+tags: home work", "#+link: bug https://b/%s", "#+macro: hi hello", "* OPEN First [x] :home:", ":PROPERTIES:", ":CUSTOM_ID: one",
    ":Colour: red", ":END:", "#+name: tbl", "| a |", "<<spot>> text[fn:note]", "* Second", ":PROPERTIES:", ":Colour: blue", ":END:", "[fn:note] It.", "#+begin_src lua :noweb-ref part", "x",
    "#+end_src" }, "\n"),
  ["b.org"] = "* Other place :far:\n:PROPERTIES:\n:ID: abc-1\n:END:\n* Plain place",
}

local function words(text, above)
  child.lua([[
    local text, above = ...
    local lines = _G.first or vim.api.nvim_buf_get_lines(0, 0, -1, false)
    _G.first = lines
    local new = vim.list_extend(vim.list_slice(lines), above)
    new[#new + 1] = text
    vim.api.nvim_buf_set_lines(0, 0, -1, false, new)
  ]], text, above or {})
  return child.lua([[
    local row = vim.api.nvim_buf_line_count(0) - 1
    local found = require("straps-org.complete").items(0, row, #vim.api.nvim_buf_get_lines(0, row, row + 1, false)[1])
    if not found then return false end
    return { found.start, vim.tbl_map(function(each) return each.word end, found.items) }
  ]])
end

local function gives(text, start, wanted, above)
  local found = words(text, above)
  T.eq({ text, start }, { text, found and found[1] })
  for _, word in ipairs(wanted) do T.eq({ text, word, true }, { text, word, vim.tbl_contains(found[2], word) }) end
  return found[2]
end

test("lists follow changes, and odd states, numbers and names are offered", function()
  H.begin({ ["a.org"] = "#+todo: IN-PROGRESS | DONE\n#+priorities: 8 12 9\n#+name: My Table\n| 1 |\n* Alpha\n:PROPERTIES:\n:ID: x\n:END:\n" })
  H.edit("a.org")
  gives("* IN-", 2, { "IN-PROGRESS " })
  gives("* [#", 2, { "[#8] ", "[#12] " })
  gives("[[my", 2, { "My Table" })
  gives("#+begin_src lua :results output rep", 32, { "replace" })
  child.lua("_G.first = nil vim.api.nvim_buf_set_lines(0, 0, -1, false, { '* Alpha', ':PROPERTIES:', ':ID: x', ':END:' })")
  gives("\\alp", 0, { "\\alpha" })
  gives(":", 0, { ":LOGBOOK:" })
  gives("[[*", 2, { "*Alpha" })
  child.lua("_G.first = nil vim.api.nvim_buf_set_lines(0, 0, 1, false, { '* Zebra' })")
  child.at(2)
  child.keys("A <Esc>")
  local after = child.lua([[local last = vim.api.nvim_buf_line_count(0) vim.api.nvim_buf_set_lines(0, last - 1, last, false, { "[[*" })
    return vim.tbl_map(function(each) return each.word end, require("straps-org.complete").items(0, last - 1, 3).items)]])
  T.eq({ "*Zebra" }, after)
end)

test("AUTOSTART and its words are offered in the drawer", function()
  H.begin({ ["a.org"] = "* TODO Alpha\n" })
  child.lua("_G.first = nil")
  H.edit("a.org")
  gives(":AUTO", 0, { ":AUTOSTART: " }, { "* A", ":PROPERTIES:" })
  T.eq({ "ask", "unattended" }, gives(":AUTOSTART: ", 12, { "ask", "unattended" }, { "* A", ":PROPERTIES:" }))
end)

test("functions are offered in a formula line", function()
  H.begin({ ["a.org"] = "| 1 |\n" })
  H.edit("a.org")
  gives("#+TBLFM: $2=vs", 12, { "vsum(", "vsdev(" })
  gives("#+tblfm: $2=1+if", 14, { "if(" })
  T.eq(false, words("#+TBLFM: $2=$vs"))
  T.eq(false, words("text $2=vs"))
end)

test("columns are offered in the definition of a column view", function()
  H.begin(FILES)
  child.lua("_G.first = nil")
  H.edit("a.org")
  gives("#+COLUMNS: %25", 14, { "ITEM", "TODO", "CLOCKSUM", "Colour", "Effort" })
  gives("#+COLUMNS: %25IT", 14, { "ITEM" })
  gives("#+columns: %ITEM(Task) %Co", 24, { "Colour" })
  gives(":COLUMNS: %", 11, { "Colour", "ITEM" }, { "* A", ":PROPERTIES:" })
  T.eq(false, words("#+COLUMNS: %ITEM(Ta"))
  T.eq(false, words("text %IT"))
end)

test("a property replaces its whole old name", function()
  H.begin({ ["a.org"] = "* A\n:PROPERTIES:\n:Owner: x\n:END:\n* B\n:PROPERTIES:\n\n:END:" })
  H.edit("a.org", 7)
  for before, after in pairs({ [":Ow|ner: Robin"] = ":Owner: Robin", [":EFF|ORT+: 1"] = ":EFFORT: 1", [":CO|Meeting: x"] = "Meeting: x" }) do
    local got = child.lua([[local line, col = ...
      vim.api.nvim_buf_set_lines(0, 6, 7, false, { line })
      local edit = require("straps-org.complete").edits(0, 6, col)[1].textEdit
      return line:sub(1, edit.range.start.character) .. edit.newText .. line:sub(edit.range["end"].character + 1)]], (before:gsub("|", "", 1)), before:find("|", 1, true) - 1)
    T.eq({ before, after }, { before, before:find("CO|", 1, true) and got:gsub("^:%S+ ", "") or got })
  end
end)

test("words that do not belong to an item stay", function()
  H.begin({ ["a.org"] = "* TODO Y :home:mé:\n* Second\n\n" })
  H.edit("a.org", 3)
  for before, after in pairs({ ["* |API design"] = "* DONE API design", ["* T|ODO x"] = "* TODO x", ["* Fix [#|Buy milk"] = "* Fix [#A] Buy milk",
    ["* Fix :|login bug"] = "* Fix :home:login bug", ["* X :ho|mé:"] = "* X :home:", ["#+ti|hello world"] = "#+title: hello world", ["#+ti|tle: x"] = "#+title: x",
    ["#+begin_src l|ua"] = "#+begin_src lua", ["* Fix :|login: bug"] = "* Fix :home:login: bug", ["* X :home:|work:"] = "* X :home:home:work:",
    ["* X :ho|me:work:"] = "* X :home:work:", ["#+begin_s|rc lua"] = "#+begin_src lua", ["see <" .. YEAR .. "|-01-01 10:00>"] = os.date("see <%Y-%m-%d %a 10:00>"),
    ["#+startup: sho|wall"] = "#+startup: showall", ["#+ti|Meeting: budget"] = "#+title: Meeting: budget",
    ["#+include: \"a.|org::*Bee\" :lines \"1-3\""] = "#+include: \"a.org::*Bee\" :lines \"1-3\"", ["#+options: to|c:nil"] = "#+options: toc:nil",
    ["see <" .. YEAR .. "|-01-01 .+1d>"] = os.date("see <%Y-%m-%d %a .+1d>"), ["see <" .. YEAR .. "|-01-01 Do. 10:00>"] = os.date("see <%Y-%m-%d %a 10:00>"),
    ["[[*Sec|ond :: x]]"] = "[[*Second]]", ["#+options: |toc:nil"] = "#+options: *:toc:nil", ["#+header|s: :var x=1"] = "#+header: :var x=1",
    ["see <" .. YEAR .. "|-01-01 q.fei 10:00>"] = os.date("see <%Y-%m-%d %a 10:00>"), [":PRO|PERTIES:"] = ":PROPERTIES:", ["{{{|see(1) for"] = "{{{author}}}see(1) for",
    ["[[*Sec|ond \\[x\\]]]"] = "[[*Second]]", ["x \\alp|ha"] = "x \\alpha", ["{{{ti|m(1)}}}"] = "{{{time(1)}}}",
    ["see <" .. YEAR .. "|-01-01 Thu 10:00 +1w>"] = os.date("see <%Y-%m-%d %a 10:00 +1w>") }) do
    local got = child.lua([[local line, col = ...
      vim.api.nvim_buf_set_lines(0, 2, 3, false, { line })
      local edit = require("straps-org.complete").edits(0, 2, col)[1].textEdit
      return line:sub(1, edit.range.start.character) .. edit.newText .. line:sub(edit.range["end"].character + 1)]], (before:gsub("|", "", 1)), before:find("|", 1, true) - 1)
    T.eq({ before, after }, { before, got })
  end
end)

test("leaving the menu keeps the text after the cursor", function()
  H.begin({ ["a.org"] = "* Second\n* Sector\n" })
  H.edit("a.org", 3)
  child.lua("vim.o.completeopt = 'menuone,noselect'")
  for keys, line in pairs({ ["<Esc>"] = "[[*Secxx]]", ["x<Esc>"] = "[[*Secxxx]]", ["<C-n><C-y><Esc>"] = "[[*Second]]", ["<C-y><Esc>"] = "[[*Secxx]]" }) do
    child.lua("vim.api.nvim_buf_set_lines(0, 2, 3, false, { '[[*Secxx]]' })")
    child.at(3, 0)
    child.keys("6li<C-x><C-o>")
    child.keys(keys)
    T.eq({ keys, line }, { keys, child.lines()[3] })
  end
  child.lua("vim.o.completeopt = 'menu,popup'")
end)

test("the second letter adds other files to the same list", function()
  H.begin({ ["a.org"] = "* Alpha\n\n", ["b.org"] = "* Albatross" })
  H.edit("a.org", 2)
  child.lua([[require("straps-org.index").wait() _G.first = nil
    local links = require("straps-org.links") _G.reads, _G.read = 0, links.read
    links.read = function(...) _G.reads = _G.reads + 1 return _G.read(...) end]])
  local out = child.lua([[local out = {}
    for _, text in ipairs({ "[[a", "[[al", "[[alb", "[[a" }) do
      vim.api.nvim_buf_set_lines(0, 2, 3, false, { text })
      out[#out + 1] = table.concat(vim.tbl_map(function(each) return each.word end, require("straps-org.complete").items(0, 2, #text).items), " ")
    end
    require("straps-org.links").read = _G.read
    return out]])
  T.eq({ true, false, true, true, true, false }, { out[1]:find("*Alpha", 1, true) ~= nil, out[1]:find("Albatross", 1, true) ~= nil,
    out[2]:find("*Alpha", 1, true) ~= nil, out[2]:find("Albatross", 1, true) ~= nil, out[3]:find("Albatross", 1, true) ~= nil, out[4]:find("Albatross", 1, true) ~= nil })
  T.eq(2, child.lua("return _G.reads"))
end)

test("very long lines give nothing", function()
  H.begin(FILES)
  H.edit("a.org")
  T.eq(false, words(("x"):rep(10001) .. " \\alp"))
end)

test("each place offers its own words", function()
  H.begin(FILES)
  H.edit("a.org")
  T.eq({ "#+title: ", "#+tblfm: " }, { gives("#+ti", 0, { "#+title: " })[1], gives("  #+tbl", 2, {})[1] })
  gives("#+begin_", 0, { "#+begin_src", "#+begin_quote" })
  T.eq("#+end_quote", gives("#+", 0, {}, { "#+begin_quote", "text" })[1])
  gives("#+begin_src l", 12, { "lua" })
  T.eq("sh", gives("#+begin_src s", 12, { "css" })[1])
  gives("#+begin_src lua :ta", 16, { ":tangle " })
  gives("#+begin_src lua :noweb s", 23, { "strip-export" })
  gives("#+startup: sho", 11, { "showall" })
  gives("#+options: toc:nil to", 19, { "todo:", "toc:" })
  gives("* W", 2, { "WAIT " })
  gives("* OPEN task :h", 13, { "home:" })
  gives("* OPEN task :home:f", 18, { "far:" })
  gives("* OPEN [#", 7, { "[#A] ", "[#C] " })
  gives(":PRO", 0, { ":PROPERTIES:" }, { "* X" })
  gives(":C", 0, { ":Colour: ", ":CUSTOM_ID: " }, { "* X", ":PROPERTIES:" })
  T.eq({ "red" }, gives(":Colour: r", 9, {}, { "* X", ":PROPERTIES:" }))
  gives("SCH", 0, { "SCHEDULED: " }, { "* X" })
  gives("text \\alp", 5, { "\\alpha" })
  gives("text [fn:n", 9, { "note" })
  T.eq(false, vim.tbl_contains(gives("text [fn:unique", 9, {}), "unique"))
  T.eq("#+name: ", gives("#+na", 0, {})[1])
  gives("{{{h", 3, { "hi}}}" })
  gives("see <", 4, { os.date("<%Y-%m-%d ") .. ({ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" })[tonumber(os.date("%w")) + 1] .. ">" })
end)

test("links offer headings, files, IDs and short names", function()
  H.begin(FILES)
  H.edit("a.org")
  gives("[[", 2, { "*First \\[x\\]", "#one", "file:", "bug:", "tbl", "spot" })
  gives("[[*Sec", 2, { "*Second" })
  T.eq({ "#one" }, gives("a [[#o", 4, {}))
  gives("[[plac", 2, { "id:abc-1", "file:b.org::*Plain place" })
  gives("[[id:", 2, { "id:abc-1" })
  gives("[[file:b", 2, { "file:b.org" })
  gives("[[file:b.org::*Pl", 2, { "file:b.org::*Plain place" })
end)

test("nothing is offered inside code, and noweb names are", function()
  H.begin(FILES)
  H.edit("a.org")
  child.lua("vim.api.nvim_buf_set_lines(0, 18, 19, false, { '#+ti', '<<pa', '[[' })")
  local function at(row) return child.lua("local f = require('straps-org.complete').items(0, ..., #vim.api.nvim_buf_get_lines(0, ..., (...) + 1, false)[1]) return f and f.items[1].word", row) end
  T.eq({ vim.NIL, "part", vim.NIL }, { at(18) or vim.NIL, at(19), at(20) or vim.NIL })
end)

test("CTRL-X CTRL-O and the sources for completion plugins", function()
  H.begin(FILES)
  H.edit("b.org")
  child.keys("Go[[*Plai<C-x><C-o>")
  H.settle()
  T.eq(true, child.text():find("[[*Plain place", 1, true) ~= nil)
  child.keys("<C-e><Esc>u")
  local row = child.lua("return vim.api.nvim_buf_line_count(0)")
  child.keys("Go\\alph<Esc>")
  local got = child.lua([[
    local row, out = ..., {}
    require("straps-org.completion.blink").new():get_completions({ bufnr = 0, cursor = { row, 5 } }, function(answer) out.blink = answer.items[1] end)
    require("straps-org.completion.cmp").new():complete({ context = { bufnr = 0, cursor = { row = row, col = 6 } } }, function(answer) out.cmp = answer.items[1] end)
    return out
  ]], row + 1)
  T.eq(got.blink, got.cmp)
  T.eq({ "\\alpha", "α", 0, 5 }, { got.blink.textEdit.newText, got.blink.labelDetails.description, got.blink.textEdit.range.start.character, got.blink.textEdit.range["end"].character })
end)

test("text that follows the cursor is replaced, not written twice", function()
  for before, after in pairs({
    ["* X [#|]"] = "* X [#A] ", ["{{{h|}}}"] = "{{{hello}}}", ["see <|>"] = "see <", ["* X :ho|me:"] = "* X :home:", ["* T|ODO x"] = "* TODO x",
    ["[[file:b|.org]]"] = "[[file:b.org]]", ["[[*Sec|ond]]"] = "[[*Second]]", ["#+ti|tle: x"] = "#+title: x", ["* X [#| rest"] = "* X [#A] rest",
  }) do
    local line, col = before:gsub("|", ""), before:find("|", 1, true) - 1
    H.begin({ ["a.org"] = "#+macro: hello x\n* TODO Y :home:\n* Second\n" .. line, ["b.org"] = "* B" })
    H.edit("a.org", 4)
    child.lua("require('straps-org.index').wait()")
    local got = child.lua([[
      local col, line = ...
      local edit = require("straps-org.complete").edits(0, 3, col)[1].textEdit
      return line:sub(1, edit.range.start.character) .. edit.newText .. line:sub(edit.range["end"].character + 1)
    ]], col, line)
    if before == "see <|>" then got = got:gsub("<%d.*>$", "<") end
    T.eq({ before, after }, { before, got })
  end
end)

test("the own function completes with the server on, and rows keep their cells", function()
  H.begin({ ["a.org"] = "* Second one\n* A | B\n* Ab\n\n| x", ["b.org"] = "* Over there\n:PROPERTIES:\n:ID: o-1\n:END:" })
  H.edit("a.org", 4)
  child.lua("require('straps-org.index').wait()")
  T.eq({ "v:lua.require'straps-org.complete'.omnifunc", 1 }, child.lua("return { vim.bo.omnifunc, #vim.lsp.get_clients({ bufnr = 0 }) }"))
  child.keys("i[[Sec<C-x><C-o><C-y><Esc>")
  T.eq("[[*Second one", child.lines()[4])
  child.keys("cc[[Over<C-x><C-o><C-y><Esc>")
  T.eq("[[id:o-1", child.lines()[4])
  child.keys("cc* X [#]<Left><C-x><C-o><C-y><Esc>")
  T.eq("* X [#A] ", child.lines()[4])
  for before, after in pairs({ ["* [#^B] A"] = "* [#A] A", ["{{{ti^tle}}}"] = "{{{time}}}", ["[[*Sec^ond x]]"] = "[[*Second one]]", ["see <^2026-01-01 Thu>"] = os.date("see <%Y-%m-%d %a>"),
    ["[[*Sec^ and (b] c)"] = "[[*Second one and (b] c)", ["if a <^ b then c > d"] = os.date("if a <%Y-%m-%d %a> b then c > d") }) do
    local col = before:find("^", 1, true) - 1
    child.lua("vim.api.nvim_buf_set_lines(0, 3, 4, false, { ... })", (before:gsub("%^", "")))
    child.at(4, 0)
    child.keys(("%dli<C-x><C-o><C-y><Esc>"):format(col))
    T.eq({ before, after }, { before, child.lines()[4] })
  end
  child.lua("vim.api.nvim_buf_set_lines(0, 3, 4, false, { '[[*Second x]]' })")
  child.at(4, 0)
  child.keys("6li<C-x><C-o><C-e><Esc>")
  T.eq("[[*Second x]]", child.lines()[4])
  child.keys("cc[[*Sec<C-x><C-o><C-e><Esc>")
  T.eq("[[*Sec", child.lines()[4])
  child.lua("vim.api.nvim_buf_set_lines(0, 4, 5, false, { '| [[*A' })")
  T.eq({ "*Ab" }, child.lua("return vim.tbl_map(function(each) return each.word end, require('straps-org.complete').items(0, 4, 6).items)"))
end)

test("later keys use the list of the first one", function()
  H.begin({ ["a.org"] = "* Alpha\n* Beta\n", ["b.org"] = "* Bravo" })
  H.edit("a.org", 3)
  child.lua("require('straps-org.index').wait()")
  local function words(line)
    return child.lua([[
      vim.api.nvim_buf_set_lines(0, 2, 3, false, { ... })
      return vim.tbl_map(function(each) return each.word end, require("straps-org.complete").items(0, 2, #(...)).items)
    ]], line)
  end
  T.eq({ "*Beta", "file:b.org::*Bravo" }, { words("[[Bet")[1], words("[[Bra")[1] })
  T.eq({ "*Beta" }, words("[[*B"))
  T.eq({ "#+title: " }, { words("#+titl")[1] })
end)

local function accepted(before, item)
  local line, col = before:gsub("|", "", 1), before:find("|", 1, true) - 1
  child.lua("vim.api.nvim_set_current_line(...)", line)
  local row = child.lua("return vim.api.nvim_win_get_cursor(0)[1]")
  local server = child.lua([[local row, line, col, word = ...
    for _, item in ipairs(require("straps-org.complete").edits(0, row - 1, col)) do
      local edit = item.textEdit
      if not word or edit.newText == word then
        return line:sub(1, edit.range.start.character) .. edit.newText .. line:sub(edit.range["end"].character + 1)
      end
    end
    return "no item"]], row, line, col, item)
  child.at(row, col)
  child.keys(col == #line and "A<C-x><C-o>" or "i<C-x><C-o>")
  local place = child.lua([[for at, item in ipairs(vim.fn.complete_info({ "items" }).items) do
    if not ... or item.word == ... then return at end end return 0]], item)
  if place > 0 then child.lua("vim.api.nvim_select_popupmenu_item(... - 1, true, true, {})", place) end
  child.keys("<C-\\><C-n>")
  return { server, child.lines()[row] }
end

local function becomes(cases)
  for _, case in ipairs(cases) do
    local before, item, after = unpack(case)
    T.eq({ before, item or "first", after, after }, { before, item or "first", unpack(accepted(before, item)) })
  end
end

test("the end of a drawer replaces the end that is there", function()
  H.begin({ ["a.org"] = "* A\n:PROPERTIES:\n:END:" })
  H.edit("a.org", 3)
  becomes({ { ":E|ND:", ":END:", ":END:" }, { ":EN|D:", ":END:", ":END:" }, { ":|END:", ":END:", ":END:" } })
end)

test("a property that another heading uses replaces the name in every kind of drawer", function()
  for name, text in pairs({ ["before the headings"] = ":PROPERTIES:\n\n:END:\n* A", ["without an end"] = "* A\n:PROPERTIES:\n\n",
    ["with an end"] = "* A\n:PROPERTIES:\n\n:END:" }) do
    H.begin({ ["a.org"] = text, ["b.org"] = "* X\n:PROPERTIES:\n:OWNER: x\n:Colour: x\n:Size+: 1\n:END:" })
    H.edit("a.org", text:find("^:") and 2 or 3)
    child.lua("require('straps-org.index').wait()")
    becomes({ { ":OW|NER: Robin", ":OWNER: ", ":OWNER: Robin" }, { ":Col|our: red", ":Colour: ", ":Colour: red" },
      { ":Si|ze: 2", ":Size+: ", ":Size+: 2" }, { ":EFF|ect: 2", ":EFFORT: ", ":EFFORT: ect: 2" } })
    T.eq({ name, {} }, { name, child.lua([[vim.api.nvim_set_current_line(...)
      return require("straps-org.complete").items(0, vim.api.nvim_win_get_cursor(0)[1] - 1, 6).items]], (":Zed%d: 1"):format(#name)) })
  end
end)

test("a key inside a property name does not read the properties again", function()
  H.begin({ ["a.org"] = "* A\n:PROPERTIES:\n:Owner: x\n:END:\n* B\n:PROPERTIES:\n\n:END:", ["b.org"] = "* C\n:PROPERTIES:\n:Owner: y\n:END:" })
  H.edit("a.org", 7)
  local reads = child.lua([[require("straps-org.index").wait()
    local parse, complete, out = require("straps-org.parse"), require("straps-org.complete"), {}
    local read, count = parse.properties, 0
    parse.properties = function(...) count = count + 1 return read(...) end
    for col = 1, 4 do
      vim.api.nvim_buf_set_lines(0, 6, 7, false, { ":Owner: Robin" })
      count = 0
      local rest = complete.items(0, 6, col).rest
      out[#out + 1] = { count > 0, rest }
    end
    local far = 0
    parse.properties = function(outline, ...)
      if outline.lines[1] == "* C" then far = far + 1 end
      return read(outline, ...)
    end
    vim.api.nvim_buf_set_lines(0, 2, 3, false, { ":Ow" })
    out[#out + 1] = { complete.items(0, 2, 3).items[1].word, far }
    parse.properties = read
    return out]])
  T.eq({ { true, "Owner: " }, { false, "wner: " }, { false, "ner: " }, { false, "er: " }, { ":Owner: ", 0 } }, reads)
end)

test("a time or a repeater that touches the weekday stays", function()
  H.begin({ ["a.org"] = "* A\n\n" })
  H.edit("a.org", 2)
  for before, tail in pairs({ ["Thu+1w"] = " +1w", ["Thu10:00"] = " 10:00", ["Do.10:00 +1w"] = " 10:00 +1w", ["Thu.+1d"] = " .+1d", ["Thu++1d"] = " ++1d",
    ["Thu-3d"] = " -3d", ["Thu--3d"] = " --3d", ["Thu 10:00+1w"] = " 10:00+1w", ["Do."] = "", ["seg-feira 10:00"] = " 10:00", ["四"] = "", ["Thu"] = "" }) do
    becomes({ { "see <" .. YEAR .. "|-01-01 " .. before .. ">", nil, os.date("see <%Y-%m-%d %a") .. tail .. ">" } })
  end
end)

test("the type of a link keeps the address behind it", function()
  H.begin({ ["a.org"] = "* A\n* Second :login:\n\n", ["b.org"] = "* Box" })
  H.edit("a.org", 3)
  becomes({ { "* Fix :|login: bug", "login:", "* Fix :login:login: bug" } })
  becomes({ { "[[fi|le:b.org::*Box]]", "file:", "[[file:b.org::*Box]]" }, { "[[|file:b.org::*Box]]", "file:", "[[file:b.org::*Box]]" },
    { "[[fi|le:b.org::*Box][text]]", "file:", "[[file:b.org::*Box][text]]" }, { "[[ht|tps://x.y/a::b]]", "https:", "[[https://x.y/a::b]]" },
    { "[[ht|tps://x.y/a]]", "http:", "[[http:]]" }, { "[[|file:b.org]]", "*Second", "[[*Second]]" } })
end)

test("the end of a drawer and a property never replace each other", function()
  H.begin({ ["a.org"] = "#+link: my_bug https://b/%s\n* A\n:PROPERTIES:\n:END:\n\n" })
  H.edit("a.org", 4)
  becomes({ { ":E|ND:", ":EFFORT: ", ":EFFORT: ND:" }, { ":E|FFORT: 2", ":END:", ":END:FFORT: 2" } })
  child.at(6)
  becomes({ { "[[my_|bug:12][text]]", "my_bug:", "[[my_bug:12][text]]" } })
end)

test("limits, waits and checks are offered in the drawer", function()
  H.begin({ ["a.org"] = "#+NAME: tests\n#+begin_src sh\ntrue\n#+end_src\n* TODO Alpha\n:PROPERTIES:\n:ID: a1\n:END:\n" }, "{ agents = { models = { 'small' } } }")
  H.edit("a.org")
  child.lua([[
    _G.first = nil
    local sessions = require("straps-org.sessions")
    _G.kept = { sessions.tool_category, sessions.tool_names }
    sessions.tool_category = function() return "read" end
    sessions.tool_names = function() return { { name = "org_read", category = "read" }, { name = "defines", category = "define" } } end]])
  local ok, problem = xpcall(function()
    local above = { "* TODO B", ":PROPERTIES:" }
    gives(":TOO", 0, { ":TOOLS: " }, above)
    local tools = gives(":TOOLS: read, org", 14, { "org_read" }, above)
    T.eq(false, vim.list_contains(tools, "defines"))
    T.eq({ "small" }, gives(":MODEL: ", 8, {}, above))
    gives(":DEPENDS: user ", 15, { "previous", "user", "a1" }, above)
    T.eq({ "tests" }, gives(":CHECK: te", 8, {}, above))
  end, debug.traceback)
  child.lua("local sessions = require('straps-org.sessions') sessions.tool_category, sessions.tool_names = unpack(_G.kept)")
  if not ok then error(problem, 0) end
end)
