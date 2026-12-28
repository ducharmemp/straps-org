local T = ...
local config = require("straps-org.config")

local function names(settings)
  return vim.tbl_map(function(seq)
    return vim.tbl_map(function(state) return state.name .. (state.done and "!" or "") end, vim.list_extend({}, seq))
  end, settings.sequences)
end

T.test("default states", function() T.eq({ { "TODO", "DONE!" } }, names(config.for_lines({}))) end)

T.test("file states replace the defaults, and the last state is done without a bar", function()
  T.eq({ { "A", "B!" }, { "C", "D!", "E!" } }, names(config.for_lines({ "#+TODO: A B", "#+seq_todo: C | D E" })))
end)

T.test("state keys and logging marks", function()
  local states = config.for_lines({ "#+TODO: TODO(t) WAIT(w@/!) HOLD(!) | DONE(d@) STOP(/!)" }).states
  T.eq({ "t", nil, nil }, { states.TODO.key, states.TODO.enter, states.TODO.leave })
  T.eq({ "w", "@", "!" }, { states.WAIT.key, states.WAIT.enter, states.WAIT.leave })
  T.eq({ key = nil, enter = "!" }, { key = states.HOLD.key, enter = states.HOLD.enter })
  T.eq({ "d", "@", nil }, { states.DONE.key, states.DONE.enter, states.DONE.leave })
  T.eq({ enter = nil, leave = "!" }, { enter = states.STOP.enter, leave = states.STOP.leave })
end)

T.test("keywords in a closed source block do not count, in an unclosed one they do", function()
  T.eq({ { "TODO", "DONE!" } }, names(config.for_lines({ "#+begin_src org", "#+TODO: X | Y", "#+end_src" })))
  T.eq({ { "X", "Y!" } }, names(config.for_lines({ "#+begin_src org", "#+TODO: X | Y", "* One", "#+end_src" })))
end)

T.test("other file settings", function()
  local s = config.for_lines({
    "#+PRIORITIES: 1 9 5", "#+FILETAGS: :a:b:", "#+ARCHIVE: old.org::", "#+STARTUP: logdone content",
    "#+PROPERTY: header-args :x 1", "#+PROPERTY: header-args+ :y 2",
  })
  T.eq({ highest = "1", lowest = "9", default = "5" }, s.priorities)
  T.eq({ "a", "b" }, s.filetags)
  T.eq("old.org::", s.archive)
  T.eq({ "logdone", "logrepeat", "logdrawer", "logdone", "content" }, s.startup)
  T.eq(":x 1 :y 2", s.properties["HEADER-ARGS"])
end)

T.test("setup files are read relative to the file, once each, and web addresses are not", function()
  local reads = {}
  local content = { ["/n/s.org"] = { "#+TODO: S | T", "#+SETUPFILE: s.org", "#+SETUPFILE: deep/d.org" }, ["/n/deep/d.org"] = { "#+FILETAGS: :deep:" } }
  local s = config.for_lines({ "#+SETUPFILE: s.org", "#+SETUPFILE: https://example.com/x", "#+SETUPFILE: gone.org" }, "/n/a.org", function(path)
    reads[#reads + 1] = path
    return content[path]
  end)
  T.eq({ "/n/s.org", "/n/deep/d.org", "/n/gone.org" }, reads)
  T.eq({ { "S", "T!" } }, names(s))
  T.eq({ "deep" }, s.filetags)
  T.eq({ true, true, false }, vim.tbl_map(function(file) return file.found end, s.setup_files))
  T.eq({ { path = "https://example.com/x", reason = "only files on this computer are read" }, { path = "/n/gone.org", reason = "it does not exist" } },
    s.unread_setup)
end)

T.test("each setup file that is not read is named with the reason, also one named in a setup file", function()
  local folder = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/unread"
  vim.fn.mkdir(folder .. "/dir.org", "p")
  config.setup({ files = { folder } })
  vim.fn.writefile({ "#+SETUPFILE: inner.org", "#+SETUPFILE: a.org" }, folder .. "/outer.org")
  vim.fn.writefile({ "" }, folder .. "/closed.org")
  assert(vim.uv.fs_chmod(folder .. "/closed.org", 0))
  local function unread(...) return config.for_lines({ ... }, folder .. "/a.org").unread_setup end
  T.eq({}, unread("#+SETUPFILE:", "#+SETUPFILE: a.org"))
  T.eq({ { path = folder .. "/inner.org", reason = "it does not exist" }, { path = folder .. "/dir.org", reason = "it is not a file" },
    { path = folder .. "/closed.org", reason = "it cannot be read" } }, unread("#+SETUPFILE: outer.org", "#+SETUPFILE: dir.org", "#+SETUPFILE: closed.org"))
  local many = {}
  for number = 1, 52 do
    vim.fn.writefile({ "" }, ("%s/n%d.org"):format(folder, number))
    many[number] = ("#+SETUPFILE: n%d.org"):format(number)
  end
  local reason = "only the first 50 setup files are read"
  T.eq({ { path = folder .. "/n51.org", reason = reason }, { path = folder .. "/n52.org", reason = reason } }, unread(unpack(many)))
  config.setup()
end)

T.test("a property line without a value changes nothing", function()
  T.eq({ TOOLS = "a" }, config.for_lines({ "#+PROPERTY: TOOLS a", "#+PROPERTY: TOOLS", "#+PROPERTY: TOOLS+" }).properties)
end)

T.test("a setup file that is a directory counts as missing", function()
  T.eq({ { path = "/tmp", found = false, refused = "outside the Org files and the file's project" } }, config.for_lines({ "#+SETUPFILE: /tmp" }, "/x/a.org").setup_files)
end)

T.test("the first archive and priority lines and the last category line win", function()
  local s = config.for_lines({ "#+ARCHIVE: x::", "#+ARCHIVE: y::", "#+PRIORITIES: A C B", "#+PRIORITIES: A E C", "#+CATEGORY: work", "#+CATEGORY: home" })
  T.eq({ "x::", "C", "home" }, { s.archive, s.priorities.lowest, s.category })
end)

T.test("a category in the file counts before those of setup files", function()
  local function category(...)
    return config.for_lines({ ... }, "/n/a.org", function(path) return path:find("s1") and { "#+CATEGORY: one", "#+CATEGORY: more" } or { "#+CATEGORY: two" } end).category
  end
  config.setup({ files = { "/n" } })
  T.eq({ "own", "one" }, { category("#+CATEGORY: own", "#+SETUPFILE: s1.org"), category("#+SETUPFILE: s1.org", "#+SETUPFILE: s2.org") })
  config.setup()
end)

T.test("logging rules come from the options and then the file", function()
  T.eq({ done = "time", repeated = "time", drawer = true }, config.for_lines({}).log)
  T.eq({ done = "note", refile = "time" }, config.for_lines({ "#+STARTUP: lognotedone nologrepeat logrefile content", "#+STARTUP: nologdrawer" }).log)
end)

T.test("tags with keys and groups", function()
  local tags = config.for_lines({ "#+TAGS: { @a(a) @b } c [ G : d ] e(é)" }).tags
  T.eq({ "@a", "@b", "c", "G", "d", "e" }, vim.tbl_map(function(tag) return tag.name end, tags))
  T.eq({ "a", true, nil, "G", "é" }, { tags[1].key, tags[2].group.exclusive, tags[3].group, tags[5].group.head, tags[6].key })
  T.eq(false, tags[5].group.exclusive)
end)

T.test("changing the settings of one file leaves the options alone", function()
  local s = config.for_lines({})
  s.priorities.lowest = "Z"
  table.insert(s.startup, "x")
  table.insert(s.usage_properties, "x")
  local fresh = config.for_lines({})
  T.eq({ "C", 3, 3 }, { fresh.priorities.lowest, #fresh.startup, #fresh.usage_properties })
end)

T.test("state records and the options that reach the settings", function()
  local before = config.generation()
  config.setup({ log_drawer = "CLOCKS" })
  local s = config.for_lines({ "#+TYP_TODO: A B | C", "#+TODO: A X | D", "#+TODO: |" })
  T.eq({ before + 1, "CLOCKS" }, { s.generation, s.log_drawer })
  T.eq({ "type", "sequence", 2 }, { s.sequences[1].kind, s.sequences[2].kind, #s.sequences })
  T.eq({ 2, s.sequences[1], 1 }, { s.states.B.index, s.states.A.sequence, s.states.A.index })
  config.setup()
end)

T.test("reading removes a byte order mark and carriage returns", function()
  T.eq({ "* a", "b", "", "c" }, config.split("\239\187\191* a\r\nb\r\n\r\nc\r\n"))
end)

T.test("keywords in a verse block do not count, in a quote block they do", function()
  T.eq({ { "TODO", "DONE!" } }, names(config.for_lines({ "#+begin_verse", "#+TODO: X | Y", "#+end_verse" })))
  T.eq({ { "X", "Y!" } }, names(config.for_lines({ "#+begin_quote", "#+TODO: X | Y", "#+end_quote" })))
end)

T.test("options are checked when they are set", function()
  local function refused(opts) return not pcall(config.setup, opts) end
  T.eq({ true, true, true, true, true, true },
    { refused({ todoo = {} }), refused({ todo = {} }), refused({ todo = { 1 } }), refused({ archive = "" }), refused({ priorities = { top = "A" } }), refused({ priorities = { lowest = "zz" } }) })
  config.setup({ todo = { { "A", "|", "B" } }, startup = "content", priorities = { highest = 1, lowest = 9 } })
  local s = config.for_lines({})
  T.eq({ { { "A", "B!" } }, "1", "9", "B", { "content" } }, { names(s), s.priorities.highest, s.priorities.lowest, s.priorities.default, s.startup })
  config.setup({ todo = "X | Y" })
  T.eq({ { "X", "Y!" } }, names(config.for_lines({})))
  config.setup()
end)

T.test("keywords in a closed LaTeX environment do not count", function()
  T.eq({ { "TODO", "DONE!" } }, names(config.for_lines({ "\\begin{a}", "#+TODO: X | Y", "\\end{a}" })))
  T.eq({ { "X", "Y!" } }, names(config.for_lines({ "\\begin{a}", "#+TODO: X | Y", "* b", "\\end{a}" })))
  T.eq({ { "X", "Y!" } }, names(config.for_lines({ "\\begin{a} \\end{a}", "#+TODO: X | Y", "\\end{a}" })))
end)

T.test("quoted and home setup paths", function()
  local reads = {}
  config.setup({ files = { "~/c.org" } })
  config.for_lines({ '#+SETUPFILE: "a b.org"', "#+SETUPFILE: ~/c.org" }, "/n/a.org", function(path) reads[#reads + 1] = path end)
  config.setup()
  T.eq({ "/n/a b.org", vim.fs.normalize("~/c.org") }, reads)
end)

T.test("a list of single words is one sequence, and each sequence has a state", function()
  local function sequences(todo)
    config.setup({ todo = todo })
    local found = names(config.for_lines({}))
    config.setup()
    return found
  end
  T.eq({ { "TODO", "DONE!" } }, sequences({ "TODO", "DONE" }))
  T.eq({ { "TODO", "NEXT", "DONE!" } }, sequences({ "TODO", "NEXT", "|", "DONE" }))
  T.eq({ { "A", "B!" }, { "C", "D!" } }, sequences({ "A | B", "C | D" }))
  T.eq({ { "A", "B!" }, { "C", "D!" } }, sequences({ { "A", "B" }, { "C", "D" } }))
  T.eq({ { "A!" }, { "B!" } }, sequences({ { "A" }, { "B" } }))
  T.eq({ false, false, true }, { (pcall(config.setup, { todo = { "A | B", "|" } })), (pcall(config.setup, { priorities = { highest = 70 } })), (pcall(config.setup, { priorities = { highest = 64 } })) })
  config.setup()
end)

T.test("several LaTeX environments are each closed by their own name", function()
  T.eq({ { "X", "Y!" } }, names(config.for_lines({ "\\begin{a}", "#+TODO: P | Q", "\\END{A}", "#+TODO: X | Y" })))
  T.eq({ { "X", "Y!" } }, names(config.for_lines({ "\\begin{a}", "#+TODO: P | Q", "\\end{A}", "\\begin{a}", "#+TODO: R | S", "\\end{a}", "#+TODO: X | Y", "\\begin{b}" })))
  T.eq({ { "X", "Y!" } }, names(config.for_lines({ "\\begin{a}", "* h", "\\begin{a}", "#+TODO: P | Q", "\\end{a}", "#+TODO: X | Y" })))
end)

T.test("a key needs a name before it, and nested lists hold only text", function()
  T.eq({ { "(t)", "D!" } }, names(config.for_lines({ "#+TODO: (t) | D(d)" })))
  T.eq("(t)", config.for_lines({ "#+TAGS: (t)" }).tags[1].name)
  local ok, message = pcall(config.setup, { todo = { { {} } } })
  T.eq({ false, "straps-org: a todo sequence must be a list of strings" }, { ok, message })
end)

T.test("a property is added to, then replaced", function()
  T.eq({ A = "1 2", B = "4" }, config.for_lines({ "#+PROPERTY: a 1", "#+PROPERTY: A+ 2", "#+PROPERTY: b 3", "#+PROPERTY: b 4" }).properties)
end)

T.test("a block that starts in a drawer and ends after it does not hide a state list", function()
  local function states(...) return names(config.for_lines({ ... })) end
  T.eq({ { "X", "Y!" } }, states("* h", ":LOGBOOK:", "#+begin_comment", "#+title: t", ":END:", "#+TODO: X | Y", "#+end_comment", "* TODO n"))
  T.eq({ { "A", "B!" }, { "X", "Y!" } }, states("#+TODO: A | B", "* h", ":LOGBOOK:", "\\begin{a}", ":END:", "#+TODO: X | Y", "\\end{a}"))
  T.eq({ { "TODO", "DONE!" } }, states(":LOGBOOK:", "#+begin_example", ":END:", "#+begin_comment", "#+end_example", "#+TODO: X | Y", "#+end_comment"))
end)

T.test("settings after an unsure section still count", function()
  local lines = { "#+TODO: A | B", "* h", ":LOGBOOK:", "#+begin_comment", "#+title: t", ":END:", "#+end_comment", "* i", "#+TODO: X | Y" }
  T.eq({ { "A", "B!" }, { "X", "Y!" } }, names(config.for_lines(lines)))
end)

T.test("the options for agents are checked", function()
  config.setup()
  T.eq({ models = {}, states = { running = "", waiting = "", done = "REVIEW", stopped = "", failed = "" } }, config.options().agents)
  config.setup({ agents = { models = { "a", "b" }, states = { running = "DOING", done = "" } } })
  T.eq({ models = { "a", "b" }, states = { running = "DOING", waiting = "", done = "", stopped = "", failed = "" } }, config.options().agents)
  config.setup()
  T.eq("REVIEW", config.options().agents.states.done)
  for _, case in ipairs({
    { { agents = 1 }, "agents must be a table" }, { { motion = 1 }, "motion must be true or false" },
    { { copy_ids = 1 }, "copy_ids must be true or false" }, { { agents = { model = {} } }, "agents: unknown option model" },
    { { agents = { models = { 1 } } }, "agents.models must be a list of strings" }, { { agents = { states = "x" } }, "agents.states must be a table" },
    { { agents = { states = { busy = "x" } } }, "agents.states: unknown phase busy" },
    { { agents = { states = { done = "a b" } } }, "agents.states.done must be one word, or empty" },
    { { agents = { states = { done = false } } }, "agents.states.done must be one word, or empty" },
    { { usage_properties = { "A", "B" } }, "usage_properties needs three names: requests, input tokens and output tokens" },
    { { usage_properties = { "A", "B", "a" } }, "usage_properties: each name occurs once" },
    { { usage_properties = { "A", "B", "C+" } }, "usage_properties: each name is one word of letters, digits, _ and -" },
    { { usage_properties = { "A", "B", "tools" } }, "usage_properties: tools has another meaning" },
    { { usage_properties = { "ID", "A", "B" } }, "usage_properties: ID has another meaning" },
    { { usage_properties = { "A", "B", "CHECK" } }, "usage_properties: CHECK has another meaning" },
    { { usage_properties = { "A", "B", "C", "AGENT" } }, "usage_properties: AGENT has another meaning" },
    { { usage_properties = { "A", "B", "Autostart" } }, "usage_properties: Autostart has another meaning" },
    { { schedule = 1 }, "schedule must be a table" }, { { schedule = { day = 1 } }, "schedule: unknown option day" },
    { { schedule = { day_starts = "25:00" } }, "schedule.day_starts must be a time such as 9:00" },
    { { schedule = { day_starts = "9:60" } }, "schedule.day_starts must be a time such as 9:00" },
    { { schedule = { day_starts = 9 } }, "schedule.day_starts must be a time such as 9:00" },
    { { usage_properties = { "A", "Archive_Time", "B" } }, "usage_properties: Archive_Time has another meaning" },
    { { usage_properties = { "A", "EXPORT_X", "B" } }, "usage_properties: EXPORT_X has another meaning" },
    { { views = { x = { type = "agent" } } }, "views.x part 1: type must be agenda, tasks, match, search or agents" },
  }) do
    local ok, err = pcall(config.setup, case[1])
    T.eq({ false, "straps-org: " .. case[2] }, { ok, err })
  end
  config.setup({ views = { x = { type = "agents", title = "Lanes" } } })
  T.eq({ { type = "agents", title = "Lanes" } }, config.options().views.x.parts)
  config.setup()
end)

T.test("names given with + and names without a value are reported", function()
  local s = config.for_lines({ "#+PROPERTY: TOOLS read", "#+property: tools+ exec", "#+PROPERTY: K+ 1", "#+PROPERTY: BUDGET", "#+PROPERTY: X 1", "* a" })
  T.eq({ { TOOLS = true, K = true }, { BUDGET = true } }, { s.added_properties, s.empty_properties })
  T.eq({ TOOLS = "read exec", K = "1", X = "1" }, s.properties)
  T.eq({ name = "BUDGET", adds = false, value = "" }, s.setting_lines[4])
  local function read(path) return path:find("up%.org$") and { "#+PROPERTY: TOOLS+ exec", "#+PROPERTY: MODEL" } or nil end
  s = config.for_lines({ "#+SETUPFILE: up.org" }, "/x/a.org", read)
  T.eq({ { TOOLS = true }, { MODEL = true } }, { s.added_properties, s.empty_properties })
end)
