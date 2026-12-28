local T = ...
local config = require("straps-org.config")

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
local lines = vim.fn.readfile(root .. "/doc/straps-org.txt")

local function chapter(name)
  local out, inside = {}, false
  for index, line in ipairs(lines) do
    if inside and line:find("^===") then break end
    if inside then out[#out + 1] = line end
    if line:find("*" .. name .. "*", 1, true) and lines[index - 1]:find("^===") then inside = true end
  end
  assert(#out > 0, "there is no chapter " .. name)
  return out
end

local function part(name)
  local out, inside = {}, false
  for _, line in ipairs(lines) do
    if inside and (line:find("^%-%-%-") or line:find("^===")) then break end
    if inside then out[#out + 1] = line end
    if line:find("*" .. name .. "*", 1, true) then inside = true end
  end
  assert(#out > 0, "there is no part " .. name)
  return out
end

local function sorted(list)
  table.sort(list)
  return list
end

local function firsts(list, pattern)
  local out = {}
  for _, line in ipairs(list) do
    local found = line:match(pattern)
    if found then out[#out + 1] = found end
  end
  return sorted(out)
end

local function documented_options()
  local out, name = {}, nil
  for _, line in ipairs(chapter("straps-org-options")) do
    local found, value = line:match("^([%w_.]+)  default: (.*)$")
    if found then
      name, out[found] = found, value
    elseif line == "" then
      name = nil
    elseif name then
      out[name] = out[name] .. " " .. vim.trim(line)
    end
  end
  return out
end

local GROUPS = { agenda = true, clock = true, source = true, export = true, remind = true, agents = true,
  formulas = true, columns = true, schedule = true }

T.test("the help names every option with its default", function()
  local names, options = {}, {}
  for name, value in pairs(config.defaults) do
    if GROUPS[name] then for field in pairs(value) do names[#names + 1] = name .. "." .. field end else names[#names + 1] = name end
  end
  local documented = documented_options()
  T.eq(sorted(names), sorted(vim.tbl_keys(documented)))
  local folder = vim.fn.tempname()
  local place = setmetatable({ stdpath = function() return folder end }, { __index = _G })
  for name, text in pairs(documented) do
    local value = setfenv(assert(loadstring("return " .. text), name), place)()
    local group, field = name:match("^(%w+)%.(.*)$")
    if group then
      options[group] = options[group] or {}
      options[group][field] = value
    else
      options[name] = value
    end
  end
  T.eq(folder .. "/straps/collab", options.notebooks)
  config.setup({ notebooks = options.notebooks })
  local usual = config.options()
  config.setup(options)
  T.eq(usual, config.options())
end)

T.test("the help lists every action with its key and text", function()
  local expected = {}
  for _, action in ipairs(require("straps-org.actions").list) do
    expected[#expected + 1] = ("%s %s %s"):format(action.keys[1], action.name, action.about)
  end
  local found = {}
  for _, line in ipairs(part("straps-org-actions")) do
    local key, name, about = line:match("^  (%S+)%s+([%l_]+)%s%s*(.*)$")
    if key then found[#found + 1] = ("%s %s %s"):format(key, name, about) end
  end
  T.eq(sorted(expected), sorted(found))
end)

local function mapped(buf)
  local out = {}
  for _, mode in ipairs({ "n", "x", "o", "i" }) do
    for _, map in ipairs(buf and vim.api.nvim_buf_get_keymap(buf, mode) or vim.api.nvim_get_keymap(mode)) do
      local about = map.desc and map.desc:match("^Org: (.*)$")
      if about then
        local key = map.lhs:gsub("^,", "<Leader>o"):gsub("^<C%-(%u)>$", function(letter) return "<C-" .. letter:lower() .. ">" end)
        local id = key .. " " .. about
        out[id] = { key = key, modes = (out[id] and out[id].modes or "") .. mode, about = about }
      end
    end
  end
  local list = {}
  for id, each in pairs(out) do list[#list + 1] = buf and ("%s %s %s"):format(each.key, each.modes, each.about) or id end
  return sorted(list)
end

local function written(name, pattern)
  local out = {}
  for _, line in ipairs(part(name)) do
    local words = { line:match(pattern) }
    if words[1] then out[#out + 1] = table.concat(words, " ") end
  end
  return sorted(out)
end

local WITH_MODES, WITHOUT = "^  (%S+)%s+([nxoi]+)%s+(.*)$", "^  (%S+)%s+(.*)$"

T.test("the help lists the keys everywhere, in Org files and in the agenda", function()
  local folder = vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/keys"
  vim.fn.mkdir(folder .. "/books", "p")
  vim.fn.writefile({ "* TODO One" }, folder .. "/a.org")
  require("straps-org").setup({ files = { folder }, notebooks = folder .. "/books", prefix = "," })
  T.eq(mapped(), written("straps-org-global-keys", WITHOUT))
  vim.cmd("edit " .. vim.fn.fnameescape(folder .. "/a.org"))
  require("straps-org.view").attach(0)
  T.eq(mapped(0), written("straps-org-buffer-keys", WITH_MODES))
  require("straps-org.agenda").agenda()
  local agenda = mapped(0)
  T.eq("n", agenda[1]:match("^%S+ (%a)"))
  T.eq(vim.tbl_map(function(line) return (line:gsub("^(%S+) n ", "%1 ")) end, agenda), written("straps-org-agenda-keys", WITHOUT))
end)

T.test("the help lists the views of the command", function()
  local found = {}
  for name in table.concat(chapter("straps-org-commands"), "\n"):gmatch("\n:Org (%l+)") do found[#found + 1] = name end
  T.eq(sorted(vim.list_extend({ "schedule" }, vim.tbl_keys(require("straps-org.agenda").commands))), sorted(found))
end)

T.test("the help lists the export formats with their keys", function()
  config.setup({ notebooks = vim.fn.tempname() })
  local expected = vim.tbl_map(function(each) return each.name .. " " .. each.keys[1] end, require("straps-org.export").formats())
  T.eq(sorted(expected), written("straps-org-export", "^  (%l+)%s+(%l)  "))
end)

T.test("the help lists the tools that setup registers", function()
  local sessions, names = require("straps-org.sessions"), {}
  local usual = sessions.define_tool
  sessions.define_tool = function(spec)
    names[#names + 1] = spec.name:gsub("^tool%.", "")
    return true
  end
  local function registered(options)
    names = {}
    assert(require("straps-org.tool_list").setup(options))
    return sorted(names)
  end
  local ok, problem = pcall(function()
    local list, text = require("straps-org.tool_list"), chapter("straps-org-tools")
    local for_files = registered()
    local both = registered({ notebooks = true })
    local others = vim.tbl_filter(function(name) return not vim.list_contains(for_files, name) end, both)
    T.eq(others, firsts(part("straps-org-notebooks"), "^  (org_%l+)"))
    T.eq(both, firsts(text, "^  (org_%l+)"))
    for _, name in ipairs({ "org_open", "org_start" }) do assert(list.of(name).schema.properties.dir, name) end
  end)
  sessions.define_tool = usual
  assert(ok, problem)
end)

T.test("the functions and variables of the setup in the help and the README exist", function()
  local count, start = 0, table.concat(vim.fn.readfile(root .. "/plugin/straps-org.lua"), "\n")
  for _, text in ipairs({ table.concat(lines, "\n"), table.concat(vim.fn.readfile(root .. "/README.md"), "\n") }) do
    for name in text:gmatch("require%(['\"]straps%-org['\"]%)%.([%l_]+)") do
      count = count + 1
      T.eq({ name, "function" }, { name, type(require("straps-org")[name]) })
    end
    for name in text:gmatch("vim%.g%.(straps_org_[%l_]+)") do
      count = count + 1
      assert(start:find("vim.g." .. name, 1, true), "there is no variable " .. name)
    end
  end
  T.eq(true, count > 4)
end)

local function source(name) return table.concat(vim.fn.readfile(root .. "/lua/straps-org/" .. name .. ".lua"), "\n") end

T.test("the help lists the functions, and the fields of a heading", function()
  local text, names = source("api"), {}
  for _, pattern in ipairs({ "function M%.([%l_]+)%(", "function File:([%l_]+)%(", "function Heading:([%l_]+)%(" }) do
    for name in text:gmatch(pattern) do if name ~= "leave" then names[#names + 1] = name end end
  end
  local found, help = {}, chapter("straps-org-api")
  for _, line in ipairs(help) do
    for name in (line:match("^  ([%l_]+%b().-)%s%s") or ""):gmatch("([%l_]+)%b()") do found[#found + 1] = name end
  end
  T.eq(sorted(names), sorted(found))
  local fields = { "path" }
  for name in text:match("\nlocal READ = {(.-)\n}\n"):gmatch("\n  ([%l_]+) = function") do fields[#fields + 1] = name end
  local shown = {}
  for name in table.concat(help, " "):match("A heading has the fields ([^.]*)%."):gmatch("[%l_]+") do shown[#shown + 1] = name end
  T.eq(sorted(fields), sorted(shown))
end)

T.test("the help lists the events with their short names", function()
  local names = {}
  for path in vim.fs.dir(root .. "/lua/straps-org") do
    local text = path:find("%.lua$") and source(path:sub(1, -5)) or ""
    for name in text:gmatch('pattern = "(StrapsOrg%a+)", modeline') do names[name] = true end
    for name in text:gmatch('send%("(StrapsOrg%a+)"') do names[name] = true end
    for name in (text:match("local EVENTS = (%b{})") or ""):gmatch('"(StrapsOrg%a+)"') do names[name] = true end
  end
  local short, found, listed = {}, {}, {}
  for name, long in source("api"):match("local known = (%b{})"):gmatch('(%l+) = "(%a+)"') do short["StrapsOrg" .. long] = name end
  for _, line in ipairs(chapter("straps-org-events")) do
    local name, word = line:match("^  (StrapsOrg%a+)%s?(%s*%l*)")
    if name then
      listed[#listed + 1] = name
      found[name] = vim.trim(word) ~= "" and vim.trim(word) or nil
    end
  end
  T.eq(sorted(vim.tbl_keys(names)), sorted(listed))
  T.eq(short, found)
end)

T.test("the help lists the highlight groups", function()
  require("straps-org.look").setup()
  local names, found = {}, {}
  for name in pairs(vim.api.nvim_get_hl(0, {})) do
    if name:find("^StrapsOrg") and (not name:find("%d$") or name:find("Title%d$")) then names[#names + 1] = name end
  end
  for _, line in ipairs(chapter("straps-org-highlights")) do
    if line:find("^  StrapsOrg") then for name in line:gmatch("StrapsOrg%w+") do found[#found + 1] = name end end
  end
  T.eq(sorted(names), sorted(found))
end)

T.test("the help lists the parameters of a clock table and the placeholders of capture", function()
  local names = {}
  for text in source("report"):match("for name in %((.-)%):gmatch"):gmatch('"([^"]*)"') do
    for name in text:gmatch("%S+") do names[#names + 1] = name end
  end
  local shown = {}
  for name in table.concat(chapter("straps-org-clock"), " "):match("It knows (.-)%. "):gmatch(":(%w+)") do shown[#shown + 1] = name end
  T.eq(sorted(names), sorted(shown))
  local letters, found = vim.split(source("templates"):match('local SIMPLE = "(%a+)"'), ""), {}
  for _, line in ipairs(chapter("straps-org-capture")) do
    for word in (line:match("^  (%%.-)  ") or ""):gmatch("%S+") do found[#found + 1] = word:match("^%%(%a)$") end
  end
  T.eq(sorted(letters), sorted(found))
end)

T.test("the help lists the kinds of TOOLS, the words of STARTUP and the fields of a template", function()
  local shown = {}
  local limits = table.concat(chapter("straps-org-agent-limits"), " "):gsub("%s+", " ")
  for name in limits:match("The kinds are (.-)%. "):gmatch("[%l_]+") do if name ~= "and" then shown[#shown + 1] = name end end
  local expected, refused, denied = {}, {}, {}
  for name in source("limits"):gmatch('category == "([%l_]+)" then say%(%("TOOLS cannot allow') do refused[#refused + 1] = name end
  for name in source("sessions"):match("local CATEGORIES = (%b{})"):gmatch('"([%l_]+)"') do
    if not vim.list_contains(refused, name) then expected[#expected + 1] = name end
  end
  T.eq(sorted(expected), sorted(shown))
  for name in limits:match("The kinds are .-%. ([^.]*) cannot be allowed here%."):gmatch("`([%l_]+)`") do denied[#denied + 1] = name end
  T.eq(sorted(refused), sorted(denied))

  local words, known, group = {}, {}, nil
  for _, line in ipairs(part("straps-org-startup")) do
    group = line:match("^  (%u%l+)") or line:find("^%s+%l") and group or nil
    local list = line:gsub("^  %u%l+", "")
    if group and not list:find("`") then
      for first, last in list:gmatch("show(%d)levels to show(%d)levels") do
        for level = tonumber(first), tonumber(last) do words["show" .. level .. "levels"] = true end
      end
      for word in list:gmatch("%l+%d*%l*") do
        if word ~= "to" then words[word] = true end
        if group == "Logging" then words[word:gsub("^log", "lognote")], words["no" .. word] = true, true end
      end
    end
  end
  for word in source("folds"):match("local LEVELS = (%b{})"):gmatch("(%l+) =") do known[word] = true end
  for word in source("config"):match("local LOG_WORDS = (%b{})"):gmatch("(%l+) = {") do known[word] = true end
  for level = 2, 9 do known["show" .. level .. "levels"] = true end
  T.eq(sorted(vim.tbl_keys(known)), sorted(vim.tbl_keys(words)))

  local fields, inside = {}, false
  for _, line in ipairs(chapter("straps-org-capture")) do
    if line:find("straps-org-capture-placeholders", 1, true) then break end
    inside = inside or line:find("Fields of a template:", 1, true) ~= nil
    fields[#fields + 1] = inside and line:match("^  ([%l_]+)%s%s+%S") or nil
  end
  local allowed = {}
  for name in source("templates"):match("local FIELDS = (%b{})"):gmatch("([%l_]+) = true") do allowed[#allowed + 1] = name end
  T.eq(sorted(allowed), sorted(fields))
end)

local function below(tag)
  local out, inside = {}, false
  for _, line in ipairs(lines) do
    if inside and (line:find("*straps-org-", 1, true) or line:find("^===")) then break end
    if inside then out[#out + 1] = line end
    if line:find("*" .. tag .. "*", 1, true) then inside = true end
  end
  assert(#out > 0, "there is no part " .. tag)
  return out
end

local function quoted_names(text) return vim.iter(text:gmatch('"([%w-]+)"')):totable() end

T.test("the help lists the languages, header arguments and words for running a block", function()
  local code, names, found = source("run_code"), {}, {}
  for name in ("\n" .. code:match("local PROGRAMS = {(.-)\n}\n")):gmatch("[\n ](%l+) = {") do
    if name ~= "compile" and name ~= "run" then names[name] = true end
  end
  for name in code:match("local NAMES = (%b{})"):gmatch("([%l+]+)\"?%]? = \"") do
    if name ~= "lisp" then names[name] = true end
  end
  for _, line in ipairs(below("straps-org-run-languages")) do
    for name in (line:match("^  (%a.-)   ") or ""):gmatch("%S+") do found[name:lower()] = true end
  end
  T.eq(sorted(vim.tbl_keys(names)), sorted(vim.tbl_keys(found)))

  local used = vim.list_extend(quoted_names(code:match("local USED = (%b{})")), { "mkdirp" })
  vim.list_extend(used, quoted_names(code:match("COMPILED%[language%] and vim%.list_contains%((%b{})")))
  T.eq(sorted(used), firsts(below("straps-org-run-headers"), "^  :([%l-]+)  "))
  local stops, refused = table.concat(below("straps-org-run-headers"), " "):match("These stop the block: (.-)%. "), {}
  for name in stops:gmatch("`:(%l+)") do refused[#refused + 1] = name end
  local expected = quoted_names(code:match("local OWN_PROGRAM = (%b{})"))
  T.eq(sorted(vim.list_extend(expected, { "session", "cache", "post", "rownames" })), sorted(refused))

  local groups, shown = {}, {}
  for group, words in source("source"):match("local RESULT_GROUPS = {}\nfor group, words in pairs%((%b{})%)"):gmatch('(%l+) = "([^"]*)"') do
    groups[group] = table.concat(sorted(vim.split(words, " ")), " ")
  end
  for _, line in ipairs(below("straps-org-run-results")) do
    local group, words = line:match("^  (%u%l+)%s%s+(.*)$")
    if group then shown[({ Read = "collection", Kind = "type", Form = "form", Handling = "handling" })[group]] = table.concat(sorted(vim.split(words, " ")), " ") end
  end
  T.eq(groups, shown)
end)

T.test("the numbers in the limits of a run are those of the code", function()
  local limits = table.concat(below("straps-org-run-limits"), " ")
  T.eq(require("straps-org.run_code").MOST_BYTES, tonumber((limits:match("can have ([%d,]+) bytes"):gsub(",", ""))))
  T.eq(source("run"):match("local MOST_OUTPUT = (%d+) %* 1024 %* 1024"), limits:match("(%d+) MiB"))
  local few = table.concat(below("straps-org-run-results"), " "):match("Up to (%l+) lines")
  T.eq(source("run_result"):match("local FEW = (%d+)"), ({ eight = "8", nine = "9", ten = "10" })[few])
end)

T.test("the help lists the functions, references and marks of table formulas", function()
  local names = {}
  for _, line in ipairs(below("straps-org-formula-functions")) do
    local words = line:match("^  %u%l+%s%s+(%l.*)$") or line:match("^%s%s%s%s%s%s%s%s+(%l[%l%d_ ]*)$")
    for name in (words or ""):gmatch("%S+") do names[#names + 1] = name end
  end
  T.eq(require("straps-org.calculate").names, sorted(names))
  local marks, shown = {}, {}
  for mark in source("formulas"):match("local MARKS = (%b{})"):gmatch('"(%p)"') do marks[#marks + 1] = mark end
  for _, line in ipairs(below("straps-org-formula-references")) do shown[#shown + 1] = line:match("^  (%p)    %l") end
  T.eq(sorted(marks), sorted(shown))
end)

local function calculated(rows, formula)
  local source_of_values = { constant = function() end, table = function() end, unit = 3600 }
  return assert(require("straps-org.tblfm").calculate(rows, "#+TBLFM: " .. formula, source_of_values))
end

local function result_of(cell, formula)
  local result = calculated({ "| " .. cell .. " | |" }, "$2=" .. formula)
  return require("straps-org.table").read(result.lines).rows[1].cells[2].text
end

T.test("the results of formulas in the help are those of the code", function()
  local example, count = {}, 0
  for _, line in ipairs(chapter("straps-org-formulas")) do
    if line:find("^    |") then example[#example + 1] = vim.trim(line) end
    local formula = #example > 0 and line:match("^    #%+TBLFM: (.*)$")
    if formula then
      local empty = vim.tbl_map(function(row) return (row:gsub("|[ %d.]+|$", "| |")) end, example)
      assert(not vim.deep_equal(empty, example))
      T.eq(example, calculated(empty, formula).lines)
      count = count + 1
      break
    end
  end
  for tag, cell in pairs({ ["straps-org-formula-decimals"] = "1", ["straps-org-formula-large"] = "9007199254740993" }) do
    local inside = false
    for _, line in ipairs(below(tag)) do
      local formula, wanted = line:match("^  (%S+)%s%s+(%S+)")
      if inside and formula then
        T.eq({ formula, wanted }, { formula, result_of(cell, formula) })
        count = count + 1
      end
      inside = inside and line ~= "" or formula == "Formula"
    end
  end
  T.eq(10, count)
end)

T.test("the messages and limits of formulas in the help are those of the code", function()
  local code = source("tblfm") .. source("calculate") .. source("decimal")
  local count, text = 0, table.concat(below("straps-org-formula-messages"), "\n")
  for message in ("\n" .. text):gmatch('\n"([^"]+)"') do
    count = count + 1
    assert(code:find(message, 1, true), "there is no message " .. message)
  end
  T.eq(14, count)
  local tblfm, words = require("straps-org.tblfm"), text:gsub("%s+", " "):gsub("(%d),(%d)", "%1%2")
  local limits = tblfm.LIMITS
  for name, pattern in pairs({ cells = "can have (%d+) cells", columns = "and (%d+) columns", formula = "a formula (%d+) characters",
    formulas = "line (%d+) formulas", line = "formulas and (%d+) characters" }) do
    T.eq({ name, limits[name] }, { name, tonumber(words:match(pattern)) })
  end
  T.eq(tblfm.SECONDS, tonumber(words:match("can take ([%d.]+) seconds")))
  T.eq(limits.passes, tonumber(table.concat(below("straps-org-formula-when"), " "):match("(%d+) times at most")))
end)

T.test("the help lists the keys, summaries, names and block parameters of the column view", function()
  local code, keys, found = source("columnview"), {}, {}
  for names in code:match("\nlocal KEYS = {(.-)\n}\n"):gmatch("\n  { (%b{}), ") do
    for key in names:gmatch('"([^"]+)"') do keys[#keys + 1] = key end
  end
  for _, line in ipairs(below("straps-org-column-keys")) do
    for key in (line:match("^  (%S.-)%s%s+%S") or ""):gmatch("%S+") do found[#found + 1] = key end
  end
  T.eq(sorted(keys), sorted(found))
  local columns, summaries = require("straps-org.columns"), {}
  for _, line in ipairs(below("straps-org-summaries")) do
    for name in (line:match("^  (%S.-)%s%s+%S") or ""):gmatch("%S+") do summaries[#summaries + 1] = name end
  end
  T.eq(sorted(vim.tbl_keys(columns.SUMMARIES)), sorted(summaries))
  local parts = {}
  for name in table.concat(below("straps-org-column-view"), " "):match("are parts of a heading: (.-)%. "):gmatch("%S+") do parts[#parts + 1] = name end
  T.eq(sorted(vim.tbl_keys(columns.SPECIAL)), sorted(parts))
  local parameters = quoted_names(source("columns"):match("for _, name in ipairs%((%b{})%) do\n  KNOWN"))
  local listed = firsts(below("straps-org-column-block"), "^  :([%l-]+)  ")
  T.eq(sorted(parameters), sorted(vim.list_extend(listed, { "formatter" })))
end)

local OF_NEOVIM = { ["<C-x><C-o>"] = true, ["<C-o>"] = true, ["<C-l>"] = true, gq = true, u = true, dd = true, p = true }
local OF_QUESTION = { y = true, n = true, q = true, G = true }
local NO_KEY = { H = true, ID = true, a = true, id = true, ["if"] = true, no = true, to = true }

T.test("each key in the text of the help and in the README exists", function()
  local known = {}
  for _, action in ipairs(require("straps-org.actions").list) do
    for _, key in ipairs(action.keys) do known["<Leader>o" .. key] = true end
  end
  for _, name in ipairs({ "straps-org-global-keys", "straps-org-buffer-keys", "straps-org-agenda-keys" }) do
    for _, line in ipairs(part(name)) do known[line:match("^  (%S+)%s") or ""] = true end
  end
  for _, line in ipairs(below("straps-org-column-keys")) do
    for key in (line:match("^  (%S.-)%s%s+%S") or ""):gmatch("%S+") do known[key] = true end
  end
  local places = { ["Cell of a table"] = "actions", Note = "capture", ["Source block"] = "source", Calendar = "calendar",
    ["Lists to choose"] = "pick" }
  local place, found = nil, {}
  for _, line in ipairs(part("straps-org-other-keys")) do
    local name = line:match("^(%u[%a ]-)%s%s")
    if name then place = assert(places[name], name) end
    for key in line:gmatch("`([^`]+)`") do
      if key:find("^<") then
        found[place] = true
        assert(source(place):lower():find(('"%s"'):format(key:lower()), 1, true), key .. " is no key of " .. place)
      end
      known[key] = true
    end
  end
  T.eq(sorted(vim.tbl_values(places)), sorted(vim.tbl_keys(found)))
  for key in pairs(OF_QUESTION) do
    known[key] = key == "G" or source("agents"):find(('"%s"'):format(key), 1, true) ~= nil
  end
  local count = 0
  for _, text in ipairs({ table.concat(lines, "\n"), table.concat(vim.fn.readfile(root .. "/README.md"), "\n") }) do
    for word in text:gmatch("`([^`\n ]+)`") do
      local is_key = word:find("^<.+>") or word:find("^%a%a?$") or word == "g?"
      if is_key and not NO_KEY[word] and not OF_NEOVIM[word] then
        count = count + 1
        assert(known[word], "there is no key " .. word)
      end
    end
    for key in text:gmatch("\n  (<Leader>o%S+)") do assert(known[key], "there is no key " .. key) end
  end
  T.eq(true, count > 40)
end)

T.test("links in the help and the README lead to tags, and lines fit", function()
  local tags = {}
  for _, line in ipairs(lines) do for tag in line:gmatch("%*([^%s*|]+)%*") do
    assert(not tags[tag], "the tag occurs twice: " .. tag)
    tags[tag] = true
  end end
  for number, line in ipairs(lines) do
    assert(vim.fn.strdisplaywidth(line) <= 78, "line " .. number .. " is too wide")
    for tag in line:gmatch("|(straps%-org[^%s|]*)|") do assert(tags[tag], "there is no tag " .. tag) end
  end
  local count = 0
  for tag in table.concat(vim.fn.readfile(root .. "/README.md"), "\n"):gmatch(":help (straps%-org[%w-]*)") do
    count = count + 1
    assert(tags[tag], "the README names no tag of the help: " .. tag)
  end
  T.eq(true, count > 0)
end)

local function plan_reasons()
  local code, reasons, answers = source("plan"), {}, {}
  local function add(word, keys)
    reasons[word] = reasons[word] or {}
    for _, key in ipairs(keys) do reasons[word][key] = true end
  end
  local function named(text)
    local out = text:find("AGAIN", 1, true) and { "agent_plan" } or {}
    for name in text:gmatch('{ "(agent_%l+)"') do out[#out + 1] = name end
    return text:find("answer_key(", 1, true) and vim.list_extend(out, answers) or out
  end
  answers = named(code:match("\nlocal function answer_key.-\nend\n"))
  local help = {}
  local ways = quoted_names(code:match("local how = ([^\n]*)"):gsub('state%.%w+ == "%l+"', ""):gsub('"budget used up"', '"budget-used-up"'))
  for line in code:gsub("local function pause%b()", ""):gmatch("[^\n]+") do
    help = line:find("^  local help = ") and named(line) or help
    local rest = line:match("pause%([%w. ]+, (.*)$") or line:match("pause%(last and last%.id, (.*)$")
    local word = rest and (rest:match('^"([^"]+)"') or rest:match('^%("([^"]+)"%):format'))
    if word and word:find("^its check") then
      word = (word:gsub("%%s, because %%s", "has not run, because REASON"):gsub("%%s", "failed"):gsub("^its check $", "its check failed"))
      if rest:find(", help, ", 1, true) then add(word, help) end
    end
    if word == "changed since your yes" then
      add("WHAT changed since your yes", named(rest))
    elseif word == "gone" then
      add('the ID of "TITLE" is not in this file', named(rest))
    elseif word == "twice" then
      add('the ID of "TITLE" is in this file twice', named(rest))
    elseif word then
      add(word == "set to " and "set to WORD" or word, named(rest))
    elseif rest and rest:find("^how,") then
      for _, way in ipairs(ways) do add((way:gsub("-", " ")), named(rest)) end
    elseif rest and rest:find("^each%.problem,") then
      for problem in code:gmatch('each%.problem = "([^"]+)"') do add(problem == "set to " and "set to WORD" or problem, named(rest)) end
    elseif rest and rest:find("^step%.difference,") then
      add('the ID of "TITLE" is not in this file', named(rest))
      add('the ID of "TITLE" is in this file twice', named(rest))
    elseif rest and rest:find("^first%.refused,") then
      add("any other message", named(rest))
    else
      assert(not rest, "this pause is not known to the test: " .. line)
    end
  end
  return reasons
end

T.test("the help gives each reason for a pause of a plan with the keys that help", function()
  local groups, reasons, by_name = {}, plan_reasons(), require("straps-org.actions").by_name
  for _, line in ipairs(below("straps-org-plan-pause")) do
    local word = line:match("^  ◆ (.*)$")
    local last = groups[#groups]
    if word and (not last or last.text ~= "") then
      last = { words = {}, text = "" }
      groups[#groups + 1] = last
    end
    if word then last.words[#last.words + 1] = word end
    if last and line:find("^        ") then last.text = last.text .. " " .. line end
  end
  local found = {}
  for _, group in ipairs(groups) do
    local wanted, keys = {}, {}
    for _, word in ipairs(group.words) do
      found[#found + 1] = word
      for name in pairs(assert(reasons[word], "there is no reason " .. word)) do wanted["<Leader>o" .. by_name[name].keys[1]] = true end
    end
    for key in group.text:gmatch("`(<Leader>o%l+)`") do keys[key] = true end
    T.eq({ group.words, wanted }, { group.words, keys })
  end
  T.eq(sorted(vim.tbl_keys(reasons)), sorted(found))
  T.eq(true, #found > 15)
end)

T.test("the help names each reason for which a check has not run, and the numbers of a check", function()
  local code, reasons, found = source("plan"):match("\nlocal function why_held_back.-\nend\n"), {}, {}
  for text in code:gmatch('return "([^"]+)"') do reasons[(text:gsub(": $", ": WHY"))] = true end
  for _, line in ipairs(below("straps-org-plan-pause")) do found[#found + 1] = line:match("^          (%l.*)$") end
  T.eq(sorted(vim.tbl_keys(reasons)), sorted(found))
  local check, text = source("check"), table.concat(below("straps-org-plan-checks"), " "):gsub("%s+", " ")
  local lines, bytes = check:match("MOST_LINES = (%d+)"), check:match("MOST_BYTES = (%d+)")
  T.eq({ lines, (bytes:gsub("(%d%d%d)$", ",%1")) }, { text:match("at most (%d+) lines and ([%d,]+) bytes") })
  T.eq(source("sessions"):match("\nlocal WAKES = (%d+)"), text:match("at most (%d+) times until you write to the session"))
  T.eq("A passed check says only what its command tests.", vim.trim(text):match("Checks~ (.-%.)"))
end)

T.test("the help gives each cause for the wait of a plan, its times and its keys", function()
  local code, causes, found = source("plan"), {}, {}
  local functions = code:match("\nlocal function cause_of_saving.-\nend\n") .. code:match("\nlocal function cause_of_wait.-\nend\n")
    .. code:match("\nlocal function start_next.-\nend\n"):match('return ("the file[^\n]*)')
  for text in functions:gsub('""', ""):gmatch('"([^"]+)"') do
    causes[text:gsub("%%s", "TITLE"):gsub("^when you are in $", "when you are in FOLDER")] = true
  end
  causes["TITLE" .. code:match('"next, ", current%.title, "( is at work)"')] = true
  local running = below("straps-org-plan-running")
  local first = vim.fn.index(running, '"next, " and the cause:') + 3
  while running[first]:find("^  ") do found[#found + 1], first = vim.trim(running[first]), first + 1 end
  T.eq(sorted(vim.tbl_keys(causes)), sorted(found))
  local text, plan = table.concat(running, " "), require("straps-org.plan")
  T.eq({ plan.PAUSE, plan.TELL }, { 1000 * text:match("starts (%d+) seconds"), 1000 * text:match("for (%d+) seconds") })
  T.eq({ "<Leader>omp", "<Leader>omx" }, firsts(below("straps-org-plans"), "^  (<Leader>%S+)  "))
  T.eq({ "ID", "previous", "user" }, firsts(below("straps-org-DEPENDS"), "^  (%a+)   +%u"))
end)

local readme = table.concat(vim.fn.readfile(root .. "/README.md"), "\n")

local function examples()
  local out, example = {}, nil
  for _, line in ipairs(lines) do
    if example and (line:find("^<") or line:find("^%S")) then
      out[#out + 1] = table.concat(example, "\n")
      example = nil
    end
    if example then example[#example + 1] = line end
    if line:find(">lua$") then example = {} end
  end
  for text in readme:gmatch("```lua\n(.-)\n```") do out[#out + 1] = text end
  return out
end

local function read(text) return loadstring(text) or loadstring("return {" .. text .. "}") or loadstring("return " .. text) end

T.test("the Lua examples in the help and the README can be read", function()
  local all = examples()
  for _, text in ipairs(all) do assert(read(text), text) end
  T.eq(true, #all > 10)
end)

T.test("setup accepts the options in the examples of the help and the README", function()
  local count = { setup = 0, lazy = 0, single = 0 }
  local function accept(kind, options)
    count[kind] = count[kind] + 1
    config.setup(options)
  end
  local other = setmetatable({}, { __call = function(self) return self end, __index = function(self) return self end })
  local place = setmetatable({ vim = other, require = function(name)
    return name == "straps-org" and { setup = function(options) accept("setup", options) end } or other
  end }, { __index = _G })
  for _, text in ipairs(examples()) do
    if text:find("require('straps-org').setup", 1, true) then setfenv(read(text), place)() end
    local list = loadstring("return {" .. text .. "}")
    local value = list and setfenv(list, place)() or {}
    for _, spec in ipairs(value) do if spec[1] == "ducharmemp/straps-org" then accept("lazy", spec.opts) end end
    for name, options in pairs(value) do if config.defaults[name] ~= nil then accept("single", { [name] = options }) end end
  end
  T.eq({ setup = 3, lazy = 2, single = 5 }, count)
end)

T.test("each option of a group in the text of the help and in the README exists", function()
  local count = 0
  for _, text in ipairs({ table.concat(lines, "\n"), readme }) do
    for group, field in (" " .. text):gmatch("%f[%w_](%l+)%.([%l_]+)") do
      if GROUPS[group] then
        count = count + 1
        assert(config.defaults[group][field] ~= nil, "there is no option " .. group .. "." .. field)
      end
    end
  end
  T.eq(true, count > 40)
end)

local function health(prepare)
  local out, usual, said = {}, {}, {}
  for _, kind in ipairs({ "start", "ok", "info", "warn", "error" }) do
    usual[kind] = vim.health[kind]
    vim.health[kind] = function(text, advice)
      out[#out + 1] = kind .. " " .. text
      said[#said + 1] = { kind = kind, text = text, advice = advice }
    end
  end
  require("straps-org.timer").report = function() return { "The timer is off." }, {} end
  local restore = prepare and prepare() or function() end
  local ok, problem = pcall(function()
    package.loaded["straps-org.health"] = nil
    require("straps-org.health").check()
  end)
  restore()
  for kind, run in pairs(usual) do vim.health[kind] = run end
  assert(ok, problem)
  return table.concat(out, "\n"), said
end

T.test("the health check gives a next step for each problem and makes no files", function()
  local folder = vim.fn.tempname()
  vim.fn.mkdir(folder .. "/locked", "p")
  vim.fn.writefile({ "x" }, folder .. "/file")
  vim.uv.fs_chmod(folder .. "/locked", tonumber("555", 8))
  config.setup({ files = { folder .. "/missing", folder .. "/locked" }, notes = folder .. "/file/notes.org",
    notebooks = folder .. "/new/books", export = { pandoc = "/no/such/pandoc", latex = "/no/such/pdflatex", folder = folder .. "/out" } })
  local text, said = health(function()
    local export = require("straps-org.export")
    local usual, makes_pdf = vim.fn.executable, export.makes_pdf
    vim.fn.executable, export.makes_pdf = function(name) return name == "xelatex" and 1 or 0 end, true
    return function() vim.fn.executable, export.makes_pdf = usual, makes_pdf end
  end)
  local function has(words) assert(text:find(words, 1, true), words .. "\n" .. text) end
  has("missing does not exist")
  if vim.uv.getuid() ~= 0 then has("locked cannot be written") end
  has("file is not a folder")
  has("new/books (does not exist yet)")
  has("out (does not exist yet)")
  has("pandoc was not found")
  has(" Now the option export.pandoc names /no/such/pandoc")
  has("xelatex is installed, and straps-org does not use it")
  has("Reminders are off")
  has("prints its reminders")
  for _, each in ipairs(said) do
    if each.kind == "error" or each.kind == "warn" then T.eq({ each.text, true }, { each.text, #(each.advice or {}) > 0 }) end
  end
  local pandoc = vim.iter(said):find(function(each) return each.text:find("^pandoc was not found") ~= nil end)
  T.eq({ "Correct the option export.pandoc, or install pandoc: https://pandoc.org/installing.html" }, pandoc.advice)
  T.eq({ "file", "locked" }, sorted(vim.fn.readdir(folder)))
end)

T.test("the health check names a pandoc that is too old", function()
  config.setup({ notebooks = vim.fn.tempname() })
  local export = require("straps-org.export")
  local _, said = health(function()
    local usual = export.programs
    export.programs = function()
      return { { name = "pandoc", path = "/x/pandoc", used_for = "PDF", page = "PAGE", option = "pandoc", trouble = "too old" } }
    end
    return function() export.programs = usual end
  end)
  local found = vim.iter(said):find(function(each) return each.text == "too old" end)
  T.eq({ "warn", { "Install a newer pandoc: PAGE" } }, { found.kind, found.advice })
end)

T.test("the health check says what orgmode.nvim, optional programs and Straps without its setup mean", function()
  config.setup({ notebooks = vim.fn.tempname() })
  local org, sessions = require("straps-org"), require("straps-org.sessions")
  local other, entry, folder, export, makes_pdf = nil, nil, vim.fn.tempname(), require("straps-org.export"), true
  local function run()
    return health(function()
      local usual, available, ready, path = org.other_plugin, sessions.available, sessions.guard_ready, vim.env.PATH
      local registry, usual_pdf = package.loaded["straps.registry"], export.makes_pdf
      export.makes_pdf = makes_pdf
      org.other_plugin, sessions.available = function() return other end, function() return true end
      sessions.guard_ready, vim.env.PATH = function() return true end, folder
      package.loaded["straps.registry"] = { get = function(name) return name == "fn.provider" and entry or nil end }
      return function()
        org.other_plugin, sessions.available, sessions.guard_ready, vim.env.PATH = usual, available, ready, path
        package.loaded["straps.registry"], export.makes_pdf = registry, usual_pdf
      end
    end)
  end
  local text = run()
  assert(text:find("ok orgmode.nvim is not installed", 1, true), text)
  assert(text:find("info pandoc was not found", 1, true) and text:find("info pdflatex was not found", 1, true), text)
  assert(text:find("install it from https://pandoc.org/installing.html, or name its path in the option export.pandoc", 1, true), text)
  assert(text:find("warn Straps is installed, and its setup did not run", 1, true), text)
  other, entry, makes_pdf = "loaded", {}, false
  text = run()
  T.eq(nil, text:find("pdflatex", 1, true))
  assert(text:find("warn orgmode.nvim is loaded", 1, true), text)
  assert(text:find("ok Straps found. Headings with TOOLS or BUDGET can be given to agents.", 1, true), text)
end)

local function without_straps(body)
  local function unload()
    local out = {}
    for name, module in pairs(package.loaded) do
      if name == "straps" or vim.startswith(name, "straps.") or name == "straps-org.sessions" then out[name] = module end
    end
    for name in pairs(out) do package.loaded[name] = nil end
    return out
  end
  local kept = unload()
  local ok, problem = xpcall(body, debug.traceback)
  unload()
  for name, module in pairs(kept) do package.loaded[name] = module end
  if not ok then error(problem, 0) end
end

T.test("the health check names orgmode.nvim, a missing setup, an old Neovim and an old Straps", function() without_straps(function()
  config.setup({ notebooks = vim.fn.tempname() })
  vim.o.packpath = vim.env.VIMRUNTIME
  local org, mappings = require("straps-org"), require("straps-org.mappings")
  local fine = health(function()
    local usual = org.is_ready
    org.is_ready = function() return true end
    return function() org.is_ready = usual end
  end)
  assert(fine:find("ok orgmode.nvim is not installed", 1, true), fine)
  assert(fine:find("ok The setup of straps-org ran", 1, true), fine)
  assert(fine:find("warn The option files is empty", 1, true), fine)
  assert(fine:find("info Straps is not installed", 1, true), fine)
  local folder = vim.fn.tempname()
  vim.fn.mkdir(folder .. "/lua/orgmode", "p")
  vim.fn.mkdir(folder .. "/lua/straps", "p")
  vim.fn.writefile({ "return {}" }, folder .. "/lua/orgmode/init.lua")
  vim.fn.writefile({ "return {}" }, folder .. "/lua/straps/init.lua")
  local text = health(function()
    local usual, left_out, has, path = org.is_ready, mappings.left_out, vim.fn.has, vim.o.runtimepath
    org.is_ready, mappings.left_out = function() return false end, function() return { "<Leader>oa (normal mode)" } end
    vim.fn.has = function(name) return name == "nvim-0.12" and 0 or has(name) end
    vim.opt.runtimepath:append(folder)
    return function()
      org.is_ready, mappings.left_out, vim.fn.has, vim.o.runtimepath = usual, left_out, has, path
    end
  end)
  assert(text:find("info orgmode.nvim is installed and not loaded", 1, true), text)
  assert(text:find("warn The setup of straps-org did not run", 1, true), text)
  assert(text:find("warn These keys had a mapping already, which stays: <Leader>oa (normal mode)", 1, true), text)
  local disabled = health(function()
    vim.g.straps_org_disabled = true
    return function() vim.g.straps_org_disabled = nil end
  end)
  assert(disabled:find("info vim.g.straps_org_disabled is set", 1, true) and not disabled:find("The setup of straps-org", 1, true), disabled)
  assert(text:find("is too old. straps-org needs 0.12", 1, true), text)
  assert(text:find("warn Headings cannot be given to agents, because Straps is too old or damaged", 1, true), text)
end) end)
