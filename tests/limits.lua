local T = ...
local config, parse = require("straps-org.config"), require("straps-org.parse")
local folder = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/limits"
local WORDS = { "read", "edit", "exec", "net", "spawn", "lua", "define", "delete", "agent_tool", "browser" }

local function test(name, body)
  T.test(name, function()
    local names = { "straps-org.sessions", "straps-org.limits" }
    local before, above, set = {}, {}, {}
    set.kinds = { org_read = "read", org_find = "read", org_update = "edit", bash = "exec", eval_lua = "lua", registry_define = "define", exec = "read" }
    for _, each in ipairs(names) do before[each], package.loaded[each] = package.loaded[each], nil end
    package.loaded["straps-org.sessions"] = {
      categories = function() return WORDS end,
      tool_category = function(name) return set.kinds[name] end,
      session_file_in = function(session, tool, input) return input and input.path end,
      parent = function(session) return above[session] end,
      guard = function(which, check) set.guard = { which, check } end,
      before_run = function(which, check) set.start = { which, check } end,
    }
    config.setup({ files = { folder }, notebooks = folder .. "/books", agents = { models = { "small", "large" } } })
    local ok, err = xpcall(body, debug.traceback, require("straps-org.limits"), above, set)
    for _, each in ipairs(names) do package.loaded[each] = before[each] end
    config.setup()
    if not ok then error(err, 0) end
  end)
end

local function read(limits, text, title, path)
  local lines = vim.split(text, "\n")
  local outline = parse.outline(lines, config.for_lines(lines, path))
  local heading = vim.iter(outline.headings):find(function(each) return each.title == (title or "T") end)
  return limits.read(outline, heading)
end
local function drawer(...) return ":PROPERTIES:\n" .. table.concat({ ... }, "\n") .. "\n:END:" end
local function words(found)
  if not found.tools then return "all" end
  return table.concat(vim.fn.sort(vim.tbl_keys(found.tools)), " ")
end

test("several #+PROPERTY lines and setup files only take away", function(limits)
  vim.fn.mkdir(folder, "p")
  vim.fn.writefile({ "#+PROPERTY: TOOLS read", "#+PROPERTY: BUDGET 100", "#+SETUPFILE: inner.org" }, folder .. "/outer.org")
  vim.fn.writefile({ "#+PROPERTY: BUDGET 60" }, folder .. "/inner.org")
  local function both(text) local found = read(limits, text .. "\n* T", "T", folder .. "/a.org") return { words(found), found.budget or 0, #found.problems } end
  T.eq({ "read", 60, 0 }, both("#+SETUPFILE: outer.org\n#+PROPERTY: TOOLS read exec\n#+PROPERTY: BUDGET 9000"))
  T.eq({ "read", 60, 0 }, both("#+PROPERTY: TOOLS read exec\n#+PROPERTY: BUDGET 9000\n#+SETUPFILE: outer.org"))
  T.eq({ "edit", 5, 0 }, both("#+PROPERTY: TOOLS read edit\n#+PROPERTY: TOOLS edit exec\n#+PROPERTY: BUDGET 5\n#+PROPERTY: BUDGET 7"))
  T.eq({ "", 0, 0 }, both("#+PROPERTY: TOOLS read\n#+PROPERTY: TOOLS exec"))
  T.eq(1, both("#+PROPERTY: TOOLS nonsense\n#+PROPERTY: TOOLS read")[3])
  T.eq(1, both("#+PROPERTY: BUDGET x\n#+PROPERTY: BUDGET 7")[3])
  T.eq("large", read(limits, "#+PROPERTY: MODEL small\n#+PROPERTY: MODEL large\n* T").model)
end)

test("a setup file that is no Org text is a problem", function(limits)
  vim.fn.mkdir(folder, "p")
  local text = "#+PROPERTY: BUDGET 100\n#+PROPERTY: TOOLS read\n"
  local function found(bytes)
    local file = assert(io.open(folder .. "/s.org", "wb"))
    file:write(bytes)
    file:close()
    local out = read(limits, "#+SETUPFILE: s.org\n* T", "T", folder .. "/a.org")
    return out.problems[1] and out.problems[1]:match("limits: (.*)$") or out.budget
  end
  local wide, mac = "it is written in UTF-16 or UTF-32", "it has line endings of old Macs"
  T.eq({ 100, 100, 100 }, { found(text), found((text:gsub("\n", "\r\n"))), found("\239\187\191" .. text) })
  T.eq({ wide, wide }, { found("\255\254" .. text:gsub(".", "%0\0")), found("\254\255" .. text:gsub(".", "\0%0")) })
  T.eq({ "it has NUL bytes", "it has NUL bytes" }, { found((text:gsub(".", "%0\0"))), found(text .. "\0") })
  T.eq({ mac, mac, mac }, { found((text:gsub("\n", "\r"))), found("a\r" .. text), found("# x\r") })
end)

test("each level of TOOLS can only take away", function(limits)
  local cases = {
    { "* T", "all" },
    { "* T\n" .. drawer(":TOOLS: read edit"), "edit read" },
    { "* T\n" .. drawer(":tools: read, edit"), "edit read" },
    { "#+PROPERTY: TOOLS read edit\n* T\n" .. drawer(":TOOLS: read exec"), "read" },
    { "#+property: tools read\n* T\n" .. drawer(":TOOLS: exec"), "" },
    { drawer(":TOOLS: read") .. "\n* T\n" .. drawer(":TOOLS: read exec"), "read" },
    { "* P\n" .. drawer(":TOOLS: read") .. "\n** Q\n*** T\n" .. drawer(":TOOLS: read edit exec"), "read" },
    { "* P\n" .. drawer(":TOOLS: read edit") .. "\n** T\n" .. drawer(":TOOLS+: exec"), "" },
    { "* T\n" .. drawer(":TOOLS: read edit", ":TOOLS+: exec edit"), "edit" },
    { "* T\n" .. drawer(":TOOLS+: read"), "read" },
    { "* T\n" .. drawer(":TOOLS: read", ":TOOLS: read exec"), "read" },
    { "* T\n" .. drawer(":TOOLS: read exec", ":TOOLS: read"), "read" },
    { "* T\n" .. drawer(":TOOLS:"), "" },
    { "* P\n" .. drawer(":TOOLS:") .. "\n** T\n" .. drawer(":TOOLS: read"), "" },
    { "* S\n" .. drawer(":TOOLS: read") .. "\n* T", "all" },
    { "* T\n" .. drawer(":TOOLS: browser"), "browser" },
  }
  for _, case in ipairs(cases) do
    local found = read(limits, case[1])
    T.eq({ case[1], case[2], {} }, { case[1], words(found), found.problems })
  end
end)

test("TOOLS takes names of tools", function(limits, _, set)
  local cases = {
    { { ":TOOLS: org_read org_update" }, { org_read = "read", org_update = "edit" } },
    { { ":TOOLS: org_read exec" }, { org_read = "read", exec = true } },
    { { ":TOOLS: org_read org_update", ":TOOLS: org_read" }, { org_read = "read" } },
    { { ":TOOLS: org_read org_update", ":TOOLS: read" }, { org_read = "read" } },
    { { ":TOOLS: read", ":TOOLS: org_read org_update" }, { org_read = "read" } },
    { { ":TOOLS: read edit", ":TOOLS: read org_update" }, { read = true, org_update = "edit" } },
    { { ":TOOLS: org_read", ":TOOLS: org_find" }, {} },
  }
  for _, case in ipairs(cases) do
    local found = read(limits, "* T\n" .. drawer(unpack(case[1])))
    T.eq({ case[1], case[2], {} }, { case[1], found.tools, found.problems })
    local levels = case[1][2] and read(limits, "* P\n" .. drawer(case[1][1]) .. "\n** T\n" .. drawer(case[1][2]))
    if levels then T.eq({ case[1], case[2] }, { case[1], levels.tools }) end
  end
  T.eq({ '"T": TOOLS cannot allow registry_define, because Straps asks about each definition' },
    read(limits, "* T\n" .. drawer(":TOOLS: read registry_define")).problems)
  local lua = read(limits, "* T\n" .. drawer(":TOOLS: read eval_lua"))
  T.eq({ { read = true, eval_lua = "lua" }, {} }, { lua.tools, lua.problems })
  T.eq({ '"T": TOOLS has the unknown word org_raed' }, read(limits, "* T\n" .. drawer(":TOOLS: org_raed")).problems)
  local held = read(limits, "* T\n" .. drawer(":TOOLS: org_update read"))
  set.kinds.org_update = "exec"
  T.eq(false, limits.same(held, read(limits, "* T\n" .. drawer(":TOOLS: org_update read"))))
end)

test("a named tool is allowed while it has the category from the assignment", function(limits)
  limits.set(1, { tools = { org_update = "edit", read = true }, problems = {} })
  T.eq({ nil, nil }, { limits.check(1, "org_update", "edit"), limits.check(1, "org_find", "read") })
  T.eq("the heading allows the tools org_update and tools of the kinds read only, and org_update is of the kind exec", limits.check(1, "org_update", "exec"))
  T.eq({ true, true }, { limits.check(1, "org_edit", "edit") ~= nil, limits.check(1, "org_update", nil) ~= nil })
  limits.set(2, { tools = { org_update = "edit" }, problems = {} })
  T.eq("the heading allows the tools org_update only, and org_read is of the kind read", limits.check(2, "org_read", "read"))
  T.eq(true, limits.check(2, "x", "org_update") ~= nil)
  T.eq({ true, false, true, true, false }, { limits.includes(limits.of(1), "edit"), limits.includes(limits.of(1), "exec"),
    limits.includes(limits.of(1), "read"), limits.includes({ problems = {} }, "exec"), limits.includes(limits.of(1), "org_update") })
end)

test("invalid values are named with their place", function(limits)
  local function problems(text) return read(limits, text).problems end
  T.eq({ '"T": TOOLS has the unknown word Read' }, problems("* T\n" .. drawer(":TOOLS: Read edit")))
  T.eq({ '"T": TOOLS has the unknown word all' }, problems("* T\n" .. drawer(":TOOLS: all")))
  T.eq({ '"T": TOOLS cannot allow define, because Straps asks about each definition' }, problems("* T\n"
    .. drawer(":TOOLS: lua read define")))
  T.eq({ "the top of the file: TOOLS has the unknown word x" }, problems(drawer(":TOOLS: x") .. "\n* T"))
  T.eq({ "a #+PROPERTY line: TOOLS+ does not add in a #+PROPERTY line" }, problems("#+PROPERTY: TOOLS read\n#+PROPERTY: TOOLS+ exec\n* T"))
  T.eq({ "a #+PROPERTY line: TOOLS has no value in a #+PROPERTY line" }, problems("#+PROPERTY: TOOLS\n* T"))
  for _, value in ipairs({ "0", "-5", "1.5", "200k", "1e9", "", "9007199254740993" }) do
    T.eq({ ('"T": BUDGET is a number of tokens, but it is "%s"'):format(value) }, problems("* T\n" .. drawer(":BUDGET: " .. value)))
  end
  T.eq({ '"T": the model "huge" is not in the option agents.models' }, problems("* T\n" .. drawer(":MODEL: huge")))
  T.eq({ '"T": MODEL+ is not a model' }, problems("* T\n" .. drawer(":MODEL+: small")))
  T.eq({ '"P": the model "huge" is not in the option agents.models' }, problems("* P\n" .. drawer(":MODEL: huge") .. "\n** T\n" .. drawer(":MODEL: small")))
end)

test("a setup file cannot add tools", function(limits)
  vim.fn.mkdir(folder, "p")
  vim.fn.writefile({ "#+PROPERTY: TOOLS read", "#+PROPERTY: TOOLS+ exec" }, folder .. "/setup.org")
  local found = read(limits, "#+SETUPFILE: setup.org\n* T", "T", folder .. "/a.org")
  T.eq({ "a #+PROPERTY line: TOOLS+ does not add in a #+PROPERTY line" }, found.problems)
  vim.fn.writefile({ "#+PROPERTY: TOOLS read" }, folder .. "/setup.org")
  found = read(limits, "#+SETUPFILE: setup.org\n* T\n" .. drawer(":TOOLS: read exec"), "T", folder .. "/a.org")
  T.eq({ "read", {} }, { words(found), found.problems })
end)

test("the smallest budget and the nearest model count", function(limits)
  local found = read(limits, "#+PROPERTY: BUDGET 500\n#+PROPERTY: MODEL large\n* P\n" .. drawer(":BUDGET: 900", ":MODEL: small") .. "\n** T\n" .. drawer(":BUDGET: 700"))
  T.eq({ 500, "small", {} }, { found.budget, found.model, found.problems })
  T.eq(70, read(limits, "#+PROPERTY: BUDGET 500\n* T\n" .. drawer(":BUDGET: 70")).budget)
  T.eq("large", read(limits, "#+PROPERTY: MODEL large\n* T").model)
end)

test("same compares every part", function(limits)
  local function of(tools, model, budget, problems) return { tools = tools, model = model, budget = budget, problems = problems or {} } end
  T.eq(true, limits.same(of({ read = true }, "a", 1), of({ read = true }, "a", 1)))
  for _, other in ipairs({ of({ edit = true }, "a", 1), of(nil, "a", 1), of({ read = true }, "b", 1), of({ read = true }, "a", 2),
    of({ read = true }, "a", 1, { "x" }) }) do
    T.eq(false, limits.same(of({ read = true }, "a", 1), other))
  end
end)

test("wider names what allows more", function(limits)
  local function of(tools, budget, model, problem) return { tools = tools, budget = budget, model = model, problems = { problem } } end
  local read, both, name = { read = true }, { read = true, edit = true }, { org_read = "read" }
  for _, case in ipairs({
    { of(), of() }, { of(), of(read, 5, "a") }, { of(both), of(read) }, { of(read), of(read) }, { of(read), of({}) }, { of(read), of(name) }, { of(name), of(name) },
    { of(read), of(both), "TOOLS" }, { of(read), of({ edit = true }), "TOOLS" }, { of(read), of(), "TOOLS" }, { of({}), of(read), "TOOLS" },
    { of(name), of(read), "TOOLS" }, { of(name), of({ org_find = "read" }), "TOOLS" }, { of(read), of({ org_update = "edit" }), "TOOLS" },
    { of(nil, 5), of(nil, 5) }, { of(nil, 5), of(nil, 4) }, { of(nil, 5), of(nil, 6), "BUDGET" }, { of(nil, 5), of(), "BUDGET" },
    { of(nil, nil, "a"), of(nil, nil, "a") }, { of(nil, nil, "a"), of(nil, nil, "b"), "MODEL" }, { of(nil, nil, "a"), of(), "MODEL" },
    { of(nil, nil, nil, "x"), of(), "an invalid value" }, { of(nil, nil, nil, "x"), of(nil, nil, nil, "y") }, { of(), of(nil, nil, nil, "x") },
  }) do T.eq({ case[1], case[2], case[3] }, { case[1], case[2], (limits.wider(case[1], case[2])) }) end
end)

test("check refuses what is not listed", function(limits)
  T.eq(nil, limits.check(1, "bash", "exec"))
  limits.set(1, { tools = { read = true, edit = true, lua = true, define = true }, problems = {} })
  T.eq({ nil, nil }, { limits.check(1, "a", "read"), limits.check(1, "b", "edit") })
  T.eq("the heading allows tools of the kinds define, edit, lua, read only, and bash is of the kind exec", limits.check(1, "bash", "exec"))
  T.eq("the heading allows tools of the kinds define, edit, lua, read only, and odd is of the kind unknown", limits.check(1, "odd", nil))
  local texts = { define = "the limits of this heading do not allow x, because Straps asks about each definition",
    lua = "Lua can change the limits of this heading, so x needs a check of each call, and straps-classifier is not installed" }
  limits.set(2, { budget = 5, problems = {} })
  limits.set(3, { model = "small", problems = {} })
  for kind, text in pairs(texts) do
    T.eq({ text, text }, { limits.check(1, "x", kind), limits.check(2, "x", kind) })
    T.eq(nil, limits.check(3, "x", kind))
  end
  T.eq({ nil, nil }, { limits.check(2, "bash", "exec"), limits.check(2, "odd", nil) })
  limits.set(4, { tools = {}, problems = {} })
  T.eq("the heading allows tools of the kinds (none) only, and r is of the kind read", limits.check(4, "r", "read"))
  limits.clear(4)
  T.eq(nil, limits.check(4, "r", "read"))
end)

test("children keep the limits when the sessions above them are gone", function(limits, above)
  local own = { tools = { read = true }, budget = 100, problems = {} }
  limits.set(1, own)
  above[2], above[3], above[4] = 1, 2, 3
  T.eq(true, limits.of(3) == own)
  above[2], above[3] = nil, nil
  T.eq({ true, true }, { limits.of(3) == own, limits.of(4) == own })
  T.eq(nil, limits.of(2))
  limits.clear(1)
  T.eq(true, limits.check(3, "bash", "exec") ~= nil)
  above[8], above[9] = 9, 8
  T.eq(nil, limits.of(8))
end)

test("children follow the limits that a session gets later", function(limits, above)
  local first = { tools = { read = true, exec = true }, budget = 100, problems = {} }
  local second = { tools = { read = true }, budget = 100, problems = {} }
  above[2], above[3], above[4] = 1, 2, 1
  limits.set(1, first)
  local own = { tools = { exec = true }, problems = {} }
  limits.set(4, own)
  T.eq({ true, true, true }, { limits.of(2) == first, limits.of(3) == first, limits.of(4) == own })
  limits.set(1, second)
  T.eq({ true, true, true }, { limits.of(3) == second, limits.of(2) == second, limits.of(4) == own })
  T.eq({ true, 100, true }, { limits.spend(3, 100), limits.spent(1), limits.check(2, "bash", "exec") ~= nil })
  limits.clear(1)
  T.eq({ true, true, true }, { limits.of(2) == second, limits.of(3) == second, limits.of(1) == nil })
  limits.set(1, first)
  T.eq({ true, true }, { limits.of(2) == first, limits.of(3) == first })
  limits.set(2, own)
  T.eq({ true, true, true }, { limits.of(2) == own, limits.of(3) == own, limits.of(1) == first })
end)

test("a budget is shared with the children and stays with its limits", function(limits, above)
  local start, own = limits.check_start, { budget = 100, problems = {} }
  limits.set(1, own)
  above[2] = 1
  T.eq({ nil, false, false, 99 }, { start(1), limits.spend(1, 60), limits.spend(2, 39), limits.spent(1) })
  T.eq({ true, 100 }, { limits.spend(2, 1), limits.spent(2) })
  T.eq({ "the budget of 100 tokens is used up", "the budget of 100 tokens is used up" }, { start(1), start(2) })
  limits.set(1, { budget = 100, problems = {} })
  T.eq({ 0, true, true }, { limits.spent(1), start(1) == nil, start(2) == nil })
  limits.set(1, own)
  T.eq(100, limits.spent(1))
  T.eq({ false, 0 }, { limits.spend(7, 5), limits.spent(7) })
  limits.set(8, { problems = {} })
  T.eq({ false, 5, nil }, { limits.spend(8, 5), limits.spent(8), start(8) })
end)

test("a setup file that is not read is a problem of every heading, and does not count as a wider limit", function(limits)
  local lines = "#+SETUPFILE: gone.org\n* T\n" .. drawer(":TOOLS: read")
  local with = read(limits, lines, "T", folder .. "/a.org")
  T.eq({ ("the setup file %s/gone.org is not read, so nobody knows its limits: it does not exist"):format(folder) }, with.problems)
  T.eq("read", words(with))
  local without = read(limits, "* T\n" .. drawer(":TOOLS: read"), "T", folder .. "/a.org")
  T.eq({ nil, false }, { limits.wider(with, without), limits.same(with, without) })
  local bad = read(limits, lines:gsub("read$", "x") .. "\n:X: 1", "T", folder .. "/a.org")
  bad.problems[#bad.problems + 1] = "TOOLS has the unknown word x"
  T.eq({ "an invalid value", "an invalid value" }, { limits.wider(bad, without), (limits.wider(bad, with)) })
end)

test("Lua is allowed only while the classifier checks each call", function(limits)
  local options = {}
  local function check(classifier)
    package.loaded["straps_classifier"] = classifier
    local out = { limits.check(1, "eval_lua", "lua"), limits.check(2, "eval_lua", "lua"), limits.lua_problem(limits.of(1)) }
    package.loaded["straps_classifier"] = nil
    return out[1] or "", out[2] or "", out[3] or ""
  end
  local function classifier(installed) return { installed = installed, effective = function() return { best_effort = options } end } end
  limits.set(1, { tools = { lua = true }, problems = {} })
  limits.set(2, { budget = 5, problems = {} })
  limits.set(3, { tools = { read = true }, problems = {} })
  local front = "Lua can change the limits of this heading, so eval_lua needs a check of each call, and "
  local start = "TOOLS allows lua, which can change these limits, so each call needs a check, and "
  local absent, strict = "straps-classifier is not installed", "straps-classifier is not in auto mode"
  T.eq({ front .. absent, front .. absent, start .. absent }, { check(nil) })
  options = { auto = true }
  T.eq({ front .. absent, front .. absent, start .. absent }, { check(classifier(false)) })
  T.eq({ "", "", "" }, { check(classifier(true)) })
  options = { auto = false }
  T.eq({ front .. strict, front .. strict, start .. strict }, { check(classifier(true)) })
  options = false
  T.eq({ front .. strict, front .. strict, start .. strict }, { check(classifier(true)) })
  T.eq({ nil, nil }, { limits.lua_problem(limits.of(2)), limits.lua_problem(limits.of(3)) })
  options = { auto = true }
  package.loaded["straps_classifier"] = classifier(true)
  T.eq("the heading allows tools of the kinds read only, and eval_lua is of the kind lua", limits.check(3, "eval_lua", "lua"))
  T.eq("the limits of this heading do not allow x, because Straps asks about each definition", limits.check(2, "x", "define"))
  package.loaded["straps_classifier"] = nil
end)

test("a session file is refused for each kind of limit, and not for reading or without limits", function(limits)
  local input, out = { path = "s.straps" }, {}
  limits.set(1, { tools = { edit = true, read = true }, problems = {} })
  limits.set(2, { budget = 5, problems = {} })
  limits.set(3, { model = "small", problems = {} })
  limits.set(4, { problems = {} })
  for session = 1, 5 do out[session] = { limits.check(session, "edit_file", "edit", input) ~= nil, limits.check(session, "read_file", "read", input) ~= nil } end
  T.eq({ { true, false }, { true, false }, { true, false }, { false, false }, { false, false } }, out)
  T.eq({ true, true }, { limits.check(1, "edit_file", "edit", {}) == nil, limits.check(3, "eval_lua", "lua", {}) == nil })
end)

test("the first run of a child stores its limits", function(limits, above)
  limits.set(1, { tools = {}, problems = {} })
  above[2] = 1
  limits.check_start(2)
  above[2] = nil
  T.eq(true, limits.check(2, "bash", "exec") ~= nil)
end)
