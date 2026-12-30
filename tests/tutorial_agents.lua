local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local make = dofile(here .. "/plan_child.lua").begin
local reader = dofile(here .. "/tutorial_reader.lua")
local N, child, R
local NOTE = "Org files are good for keeping notes, tasks, dates and small tables together in plain text that any editor can open."

local function start(width, height)
  N = make({ width = width, height = height })
  child, R = N.child, reader.start(N.child)
  N.lua([[
    registry.remove("hook.confirm", { scope = "global" })
    require("straps.layers.permissions").register()
    vim.fn.confirm = function() return 2 end
    agents.QUIET, agents.STANDS = 400, 200
    _G.answers, _G.usual_reply = {}, _G.reply
    _G.reply = function(request, ctx)
      local id = sessions.heading_id(ctx.bufnr)
      local entry = index.read(require("straps-org.tutorial").path())
      local heading = require("straps-org.address").ids(entry.outline)[id][1]
      local answer = table.remove(_G.answers[heading.title] or {}, 1)
      if answer and not answer.hold then
        answer = { calls = { { "org_update", vim.tbl_extend("force", { file = entry.path, at = "id:" .. id }, answer) } } }
      end
      _G.replies[id] = { answer or { text = "The heading has its note now." } }
      return _G.usual_reply(request, ctx)
    end
  ]])
end

local function test(name, body)
  T.test(name, function()
    R.pass_prompt()
    N.clear()
    N.lua("answers = {} vim.cmd('silent! %bwipeout!') vim.fn.delete(require('straps-org.tutorial').path())")
    R.press(":Org tutorial<CR>")
    R.waits, R.is_watched = {}, false
    child.notices()
    body()
    R.pass_prompt()
  end)
end

local function requests() return N.lua("return #requests") end
local function reviews()
  return N.lua("return vim.iter(vim.api.nvim_list_wins()):any(function(win) return vim.api.nvim_win_get_config(win).zindex == 250 end)")
end
local function allow(keys, goes_to_window, wait)
  R.shows("allow org_update")
  T.eq({ "zz", ",my" }, keys)
  if wait then
    R.press("zz", wait) R.press(",my", 300)
    if reviews() then R.press("y", 300) end
    return T.eq(false, reviews())
  end
  R.press("zz", 700)
  R.shows(goes_to_window and ",my review" or ",my allow")
  R.press(",my", 300)
  T.eq(goes_to_window, reviews())
  if goes_to_window then
    R.press("y", 300)
  end
  T.eq(false, reviews())
end

local function limits()
  R.read("Limit an agent")
  for number = 1, 3 do R.step(number) end
  R.has(":TOOLS: org_read org_update\n:BUDGET: 200000")
  R.step(4, 700)
  local footer = R.question()
  assert(footer and footer:find("n", 1, true))
  R.shows("Tools     org_read, org_update")
  R.shows("Budget    200000 tokens")
  R.shows("! The file is not in this directory")
  R.shows("Work on this heading")
  R.step(5)
  T.eq(false, R.question())
  T.eq(0, requests())
end

local function one_agent(note, goes_to_window, wait)
  R.read("Give a heading to an agent")
  N.lua("answers['Give a heading to an agent'] = { { note = ... } }", note)
  R.step(1)
  T.eq({ ",ma", "y" }, R.keys(2))
  R.press(",ma", 700)
  R.answer("y")
  R.shows("allow org_update")
  T.eq(nil, child.text():find("keeping notes, tasks", 1, true))
  allow(R.keys(3), goes_to_window, wait)
  R.has("keeping notes, tasks")
  R.shows("finished")
end

local function question_text()
  return N.lua("local win = asked() return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), '\\n')")
end

local function holds(text, part) assert(text:find(part, 1, true), ("%q is not in:\n%s"):format(part, text)) end

local function here_is(name) T.eq(name, N.lua("return vim.fs.basename(vim.api.nvim_buf_get_name(0))")) end

local function files() return N.lua("return vim.fn.readdir(vim.fs.dirname(require('straps-org.tutorial').path()))") end

local FRUIT = "/^[*].* fruit<CR>"

local function check()
  local before = files()
  R.read("Check the work of an agent")
  N.lua("answers['Name a fruit'] = { { text = 'Apple', state = 'DONE' } }")
  R.step(1)
  local start = R.keys(2)
  T.eq({ FRUIT, ",mp", "y" }, start)
  R.press(start[1])
  T.eq("** TODO Name a fruit", R.here())
  R.press(start[2], 700)
  local asks = question_text()
  holds(asks, "1 step, at most 200,000 tokens")
  holds(asks, "Check     approved (line ")
  holds(asks, 'grep -q "^Approved: yes" tutorial.org')
  holds(asks, "! The agent works in ")
  holds(asks, "Not here")
  R.answer(start[3])
  local first = R.keys(3)
  T.eq({ FRUIT, "zz", ",my" }, first)
  R.shows("allow org_update")
  R.press(first[1])
  T.eq("** TODO Name a fruit", R.here())
  allow({ first[2], first[3] }, false)
  R.has("The check approved failed with exit code 1")
  R.has("** TODO Name a fruit")
  R.shows("◆ its check failed")
  local output = R.keys(4)
  T.eq({ ",vo", "<C-w>j", "q" }, output)
  R.press(output[1], 300)
  here_is("tutorial.org")
  R.press(output[2])
  T.eq(true, N.lua("return vim.api.nvim_buf_get_name(0):find('[Org output', 1, true) ~= nil"))
  T.eq("Approved: no", child.lines()[#child.lines()])
  R.press(output[3])
  here_is("tutorial.org")
  R.step(5)
  T.eq("Approved: no", R.here())
  R.step(6)
  R.has("\nApproved: yes\n")
  T.eq(false, N.lua("return vim.bo.modified"))
  T.eq({ FRUIT, "zz" }, R.keys(7))
  R.step(7)
  T.eq("** TODO Name a fruit", R.here())
  N.lua("answers['Name a fruit'] = { { state = 'DONE' } }")
  R.named(",mc")
  R.wait("the question", R.question)
  holds(question_text(), "It failed with exit code 1. This is its output:\nApproved: no")
  R.answer("y")
  first = R.keys(3)
  R.shows("allow org_update")
  R.press(first[1])
  allow({ first[2], first[3] }, false)
  R.has("The check approved passed in ")
  R.has("** DONE Name a fruit")
  R.shows("The check approved passed in ")
  R.wait("the end of the plan", function()
    return vim.iter(N.notices()):any(function(each) return each:find("The plan is finished: 1 step, 1 check passed", 1, true) ~= nil end)
  end)
  R.named("[[")
  T.eq("* TODO Check the work of an agent", R.here())
  T.eq(before, files())
end

local function plan(bird, colour, goes_to_window, wait)
  R.read("Run a plan")
  N.lua([[
    local bird, colour = ...
    answers["Name a bird"] = { { text = bird, state = "DONE" } }
    answers["Name its colour"] = { { text = colour, state = "DONE" } }
  ]], bird, colour)
  R.step(1)
  T.eq({ ",mp", "y" }, R.keys(2))
  R.press(",mp", 700)
  R.answer("y")
  local first = R.keys(3)
  R.press(first[1])
  T.eq("** TODO Name a bird", R.here())
  allow({ first[2], first[3] }, goes_to_window, wait)
  R.has("** DONE Name a bird")
  local second = R.keys(4)
  R.press(second[1])
  T.eq("** TODO Name its colour", R.here())
  allow({ second[2], second[3] }, goes_to_window, wait)
  R.has("** DONE Name its colour")
  R.wait("the end of the plan", function()
    return vim.iter(N.notices()):any(function(each) return each:find("The plan is finished: 2 steps", 1, true) ~= nil end)
  end)
  R.heading = "The end"
  R.named("[[")
  R.press("[[")
  T.eq("* TODO Run a plan", R.here())
  R.heading = "Run a plan"
end

for _, size in ipairs({ { 120, 45 }, { 80, 24 } }) do
  start(size[1], size[2])
  local at = (" at %dx%d"):format(size[1], size[2])

  test("the keys of the text lead through part 3" .. at, function()
    R.to("Part 3")
    R.next()
    limits()
    R.finish()
    R.next()
    one_agent(NOTE, false)
    R.waits = {}
    R.step(4)
    assert(R.here():find("^%* DONE Give"), R.here())
    N.saw("had unsaved changes")
    T.eq(nil, child.text():find(":AGENT:", 1, true))
    T.eq(false, N.lua("return vim.bo.modified"))
    T.eq({ "Give a heading to an agent" }, R.waits)
    R.next()
    R.is_watched = true
    check()
    R.finish()
    R.press(":w<CR>")
    R.next()
    R.is_watched = true
    plan("Blackbird", "Black", false)
    R.finish()
    R.press("][")
    T.eq("* The end", R.here())
  end)

  test("a request that is too long opens a window, as the text says" .. at, function()
    R.to("Give a heading to an agent")
    one_agent("Org files are good for keeping notes, tasks and dates.\n" .. ("One more line.\n"):rep(8), true)
    R.press(":w<CR>")
    R.to("Run a plan")
    plan("- Blackbird, common in gardens\n- Robin, small with a red breast\n- Sparrow, lives near houses\n- Swift",
      "The first one is black.\n\nIt has a yellow beak.\n\nThe others are brown.", true)
  end)
  for _, wait in ipairs({ 0, 300 }) do
    test(("the request can be allowed %d ms after zz%s"):format(wait, at), function()
      R.to("Give a heading to an agent")
      R.press("zt")
      one_agent(NOTE, nil, wait)
      R.press(":w<CR>")
      R.to("Run a plan")
      R.press("zt")
      plan("Blackbird", "Black", nil, wait)
      R.finish()
    end)
  end
  if size[1] ~= 80 then child.stop() end
end

local function quiet_test(name, body)
  test(name, function()
    N.lua("is_quiet = true")
    body()
  end)
end

test("an agent does not start before the last part of the question", function()
  R.to("Give a heading to an agent")
  R.press(":w<CR>") R.press(",ma", 700) R.press("y", 700)
  assert(R.question())
  T.eq(0, requests())
  R.press("n")
  T.eq(false, R.question())
  T.eq(0, requests())
end)

quiet_test("the session of an agent opens and closes, and it does not belong to the tutorial", function()
  R.to("Give a heading to an agent")
  R.press(":w<CR>") R.press(",ma", 700) R.answer("y")
  R.wait("the request", function() return requests() > 0 end)
  N.idle()
  R.read("Give a heading to an agent")
  R.named(",mo", "<C-w>c")
  T.eq("tutorial.org", N.lua("return vim.fs.basename(vim.api.nvim_buf_get_name(0))"))
  R.press(",mo", 400)
  T.eq(true, N.lua("return vim.b.straps_session"))
  T.eq(false, N.lua("return require('straps-org.tutorial').is_here()"))
  R.press("<C-w>c")
  T.eq("tutorial.org", N.lua("return vim.fs.basename(vim.api.nvim_buf_get_name(0))"))
end)

local function both_sides(from_user)
  N.put("org/mine.org", "* TODO Heading of the user\n:PROPERTIES:\n:ID: own-1\n:END:\n* Garden")
  N.lua("_G.held_reply, _G.reply = _G.reply, _G.usual_reply")
  R.to("Give a heading to an agent")
  R.press(":w<CR>") R.press(",ma", 700) R.answer("y") N.idle()
  R.press(":silent edit " .. N.folder .. "/org/mine.org<CR>")
  R.press("gg") R.press(",ma", 700) R.answer("y") N.idle()
  N.lua("_G.reply = _G.held_reply")
  R.press(":silent write<CR>")
  local own = N.get("org/mine.org")
  if not from_user then
    N.lua("_G.old_confirm = vim.fn.confirm vim.fn.confirm = function() return 1 end")
    R.press(":Org tutorial<CR>")
    N.lua("vim.fn.confirm = _G.old_confirm")
  end
  N.lua("notices = {}")
  R.press(":Org agents<CR>", 400) R.shows("Heading of the user") R.shows("Give a heading")
  R.press("*") R.press(",r", 400)
  T.eq({ "Org: some of the marked headings are in the tutorial and some are not. Mark only one kind to move them" }, N.lua("return notices"))
  T.eq(false, vim.iter(child.screen()):any(function(line) return line:find("Move 2 headings", 1, true) ~= nil end))
  T.eq(own, N.get("org/mine.org"))
  T.eq(true, table.concat(vim.fn.readfile(N.lua("return require('straps-org.tutorial').path()")), "\n"):find("Give a heading", 1, true) ~= nil)
end
quiet_test("marked headings of the user and of the tutorial do not move, from the tutorial", function() both_sides(false) end)
quiet_test("marked headings of the user and of the tutorial do not move, from the user's file", function() both_sides(true) end)

quiet_test("the list of agents in the tutorial has the agents of other files", function()
  N.lua([[
    vim.fn.writefile({ "* TODO Heading of the user", ":PROPERTIES:", ":ID: own-1", ":END:" }, folder .. "/org/mine.org")
    _G.held_reply, _G.reply = _G.reply, _G.usual_reply
  ]])
  R.press(":silent edit " .. N.folder .. "/org/mine.org<CR>")
  R.press("gg") R.press(",ma", 700) R.answer("y")
  R.wait("the request", function() return requests() > 0 end)
  N.idle()
  R.press(":Org tutorial<CR>") R.press(":Org agents<CR>", 400)
  R.shows("Heading of the user")
  N.lua("_G.reply = _G.held_reply")
end)

local function start_check(has_answer)
  N.lua("answers['Name a fruit'] = ... and { { text = 'Apple', state = 'DONE' } } or {}", has_answer)
  R.read("Check the work of an agent")
  R.to("Name a fruit")
  R.press(":w<CR>") R.press(",mp", 700) R.answer("y")
end

local function fail_check()
  start_check(true)
  allow({ "zz", ",my" }, false)
  R.has("The check approved failed with exit code 1")
  R.shows("◆ its check failed")
end

local function end_plan()
  R.named(",mx")
  N.over()
  N.saw("The plan in tutorial.org has ended")
end

quiet_test("a run that ends without DONE starts again with the keys of the text", function()
  start_check(false)
  R.shows("◆ ended without DONE")
  T.eq(nil, child.text():find("The check approved failed with", 1, true))
  R.has("After step 7 or \"ended without DONE\": ~,mc~, ~y~, and step 3 again.")
  N.lua("answers['Name a fruit'] = { { text = 'Apple', state = 'DONE' } }")
  R.press(",mc", 700) R.answer("y")
  R.shows("allow org_update")
  R.press(FRUIT)
  allow({ "zz", ",my" }, false)
  R.has("The check approved failed with exit code 1")
  R.shows("◆ its check failed")
  end_plan()
end)

quiet_test("a request that the user denies changes nothing, and the plan waits without DONE", function()
  start_check(true)
  R.shows("allow org_update")
  R.press("zz", 700)
  R.shows(",my allow")
  R.named(",mn")
  R.shows("◆ ended without DONE")
  R.has("** TODO Name a fruit")
  T.eq(nil, child.text():find("Apple", 1, true))
  T.eq(nil, child.text():find("The check approved failed with", 1, true))
  end_plan()
end)

quiet_test("the plan of the exercise starts again after its end and the release of the heading", function()
  start_check(false)
  R.shows("◆ ended without DONE")
  end_plan()
  R.press(":w<CR>") R.press(",mp", 700)
  T.eq(false, R.question())
  N.saw("this heading has an agent already")
  R.named(",mr")
  R.press(":w<CR>") R.press(",mp", 700)
  holds(question_text(), "1 step, at most 200,000 tokens")
  R.press("n")
end)

quiet_test("Run a plan starts while the plan of the exercise before it is paused", function()
  fail_check()
  R.to("Run a plan")
  R.press(":w<CR>") R.press(",mp", 700)
  holds(question_text(), "! This ends the plan in tutorial.org")
  R.press("n")
  T.eq(false, R.question())
  plan("Blackbird", "Black", false)
  assert(child.text():find("** TODO Name a fruit", 1, true))
end)

quiet_test("your own DONE after a failed check ends the plan of the exercise without the check", function()
  fail_check()
  R.press("t") R.press(":w<CR>")
  N.over()
  N.saw("The plan is finished: 1 step, 0 of 1 check passed")
  T.eq(nil, child.text():find("The check approved passed in ", 1, true))
end)

quiet_test("Start again waits for an agent at work", function()
  N.lua("answers['Give a heading to an agent'] = { { hold = true } }")
  R.to("Give a heading to an agent")
  R.press(":w<CR>") R.press(",ma", 700) R.answer("y")
  N.holds()
  R.press("gg") R.press("Oown words<Esc>")
  R.press(":Org tutorial<CR>")
  N.saw("an agent works in the tutorial. ,ms at its heading stops it")
  assert(child.text():find("own words", 1, true))
  N.lua("let_go()")
  N.idle()
end)

quiet_test("Start again waits for a plan", function()
  N.lua("answers['Name a bird'] = { { hold = true } }")
  R.to("Run a plan")
  R.press(":w<CR>") R.press(",mp", 700) R.answer("y")
  N.holds()
  R.press("gg") R.press("Oown words<Esc>")
  R.press(":Org tutorial<CR>")
  N.saw("a plan runs in the tutorial. ,mx there ends it")
  assert(child.text():find("own words", 1, true))
end)

quiet_test("Start again ends the assignment of an agent that is not at work", function()
  R.to("Give a heading to an agent")
  R.press(":w<CR>") R.press(",ma", 700) R.answer("y")
  R.wait("the request", function() return requests() > 0 end)
  N.idle()
  T.eq(1, N.lua("return #records.all()"))
  R.press(":Org tutorial<CR>", 400)
  T.eq(0, N.lua("return #records.all()"))
  T.eq(nil, child.text():find(":AGENT", 1, true))
  N.saw("the heading is gone, so its assignment has ended")
end)

test("a refused request opens no window, and the session that the text names says why", function()
  N.lua("sessions.guard('refuse_test', function(_, tool) if tool == 'org_update' then return 'classifier: the judge did not answer' end end)")
  R.to("Give a heading to an agent")
  R.read("Give a heading to an agent")
  N.lua("answers['Give a heading to an agent'] = { { note = ... } }", NOTE)
  R.press(":w<CR>") R.press(",ma", 700) R.answer("y")
  R.shows("finished")
  T.eq({ false, nil }, { reviews(), child.text():find("keeping notes, tasks", 1, true) })
  T.eq(true, R.section(R.heading):find("no note is there, open its session with ~,mo~ and\nread why", 1, true) ~= nil)
  R.named(",mo")
  vim.wait(300)
  T.eq(true, child.text():find("classifier: the judge did not answer", 1, true) ~= nil)
  R.named("<C-w>c")
  N.lua("sessions.guard('refuse_test', function() end)")
end)

child.stop()
