local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local rounds, seed = tonumber(arg[1] or "2000"), tonumber(arg[2] or "1")
math.randomseed(seed)
local private = vim.fn.tempname()
for _, name in ipairs({ "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME" }) do vim.env[name] = private .. "/" .. name end
local made = dofile(here .. "/plan_child.lua")
local N = made.begin({ PAUSE = 4, LOOK = 3, width = 170, height = 220, todo = { "TODO | DONE CANCELLED" } })
local IDS = { "a", "b", "c", "d" }
local TITLES = { a = "One", b = "Two", c = "Three", d = "Four" }

N.lua([[
  agents.QUIET, agents.STANDS = 2, 2
  vim.ui.select = function(list, _, done) done(math.random(4) > 1 and list[math.random(#list)] or nil) end
  vim.ui.input = function(_, done)
    local kind = math.random(3)
    done(kind == 1 and '' or kind == 2 and 'Look again' or nil)
  end
  local steps = agents.steps
  _G.allowed, _G.broken, _G.starts, _G.compared, _G.path = {}, {}, 0, 0, folder .. "/org/random.org"
  _G.IDS = { One = "a", Two = "b", Three = "c", Four = "d" }
  _G.checked, _G.behind, _G.passed, _G.mine, _G.tried = {}, {}, {}, {}, {}
  _G.seen = { accepted = 0, checks = 0, real = 0, again = 0, messages = 0, children = 0, reopened = 0, after_yes = 0, pass = 0, line = 0, mine = 0 }
  local function wrong(text) table.insert(broken, text .. "\n" .. vim.inspect(plan.status()) .. "\n" .. vim.inspect(allowed)) end
  local function state_on_disk(id)
    local lines, title = vim.fn.readfile(path), nil
    for _, line in ipairs(lines) do
      title = line:match("^%*+ (%u+) ") or title
      if line == ":ID: " .. id then return title end
    end
  end
  local function text_now() return vim.api.nvim_buf_get_lines(vim.fn.bufnr(path), 0, -1, false) end
  local function lines_at(id)
    local out, title = {}, nil
    for _, line in ipairs(text_now()) do
      title = line:match("^%*+ %u+ (%u%l+)") or not line:find("^%* ") and title or nil
      if title and IDS[title] == id then out[#out + 1] = line end
    end
    return out
  end
  function _G.has_check(id) return vim.iter(lines_at(id)):any(function(line) return line:find("^:CHECK:") ~= nil end) end
  local function topmost(session)
    while sessions.parent(session) do session = sessions.parent(session) end
    return session
  end
  local known = {}
  local function id_of(session)
    local top = topmost(session)
    if vim.api.nvim_buf_is_valid(top) then known[top] = sessions.heading_id(top) or known[top] end
    return known[top]
  end
  local function is_at_work(id)
    return vim.iter(vim.api.nvim_list_bufs()):any(function(buf) return loop.running(buf) and id_of(buf) == id end)
  end
  vim.api.nvim_create_autocmd("User", { pattern = "StrapsRunStart", callback = function(event)
    local id = id_of(event.data.bufnr)
    if id and not behind[id] then passed[id] = nil end
  end })
  local check = require("straps-org.check")
  local usual_check, usual_stop, hanging = check.start, check.stop, {}
  local function random_end()
    local kind = math.random(3) > 1 and "exit" or ({ "exit", "exit", "time", "size", "signal", "stopped" })[math.random(6)]
    return { kind = kind, exit = kind == "exit" and (math.random(3) > 1 and 0 or 1) or nil, signal = 9, seconds = 0,
      out = { stdout = "", stderr = "", has_begun = true } }
  end
  check.start = function(one, on_end)
    local id = plan.status().checked_step
    seen.checks, seen.again, tried[id] = seen.checks + 1, seen.again + (tried[id] and 1 or 0), true
    if is_at_work(id) then wrong("a check of " .. id .. " while its session works") end
    if behind[id] then wrong("a check of " .. id .. " behind the position") end
    if not allowed.checks[id] then wrong("a check of " .. id .. " that the last yes did not show") end
    for _, row in ipairs(check.rows(one)) do
      local words = vim.trim(table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row)))
      if not allowed.text:find(words, 1, true) then wrong("a check runs that the last yes did not show: " .. words) end
    end
    local command = vim.iter(text_now()):find(function(line) return line:find("^echo ") ~= nil end)
    if not has_check(id) or not allowed.text:find("\n " .. command .. "\n", 1, true) then wrong("the file has another check at " .. id) end
    local run = {}
    local function ended(how)
      if run.is_over then return end
      run.is_over, hanging[run] = true, nil
      if how.kind == "exit" and how.exit == 0 then passed[id] = true end
      on_end(how)
    end
    if math.random(6) == 1 then
      seen.real = seen.real + 1
      run.started = usual_check(one, ended)
    elseif math.random(3) == 1 then
      hanging[run] = function() ended(random_end()) end
    else
      vim.defer_fn(function() ended(random_end()) end, math.random(0, 12))
    end
    return run
  end
  check.stop = function(run)
    run.is_over, hanging[run] = true, nil
    if run.started then usual_stop(run.started) end
  end
  local usual_let_go = _G.let_go
  function _G.let_go()
    for _, finish in pairs(vim.deepcopy(hanging)) do finish() end
    return usual_let_go()
  end
  local function is_told(title)
    return vim.iter(vim.split(allowed.text, "\n")):any(function(line)
      return line:find("^%s+[%d·]+%s+%u*%s*" .. title .. " .*No passed check is known") ~= nil
    end)
  end
  local function look_behind(id)
    for title, other in pairs(IDS) do
      local place = allowed.at[other]
      local is_before = not behind[other] and not (place and place >= (allowed.at[id] or 0))
      if is_before and (checked[other] or allowed.shown[other] and has_check(other)) then
        local why = passed[other] and "pass" or is_told(title) and "line" or mine[other] and "mine"
        if why then seen[why] = seen[why] + 1 else wrong("a start past " .. title .. " without a pass, the user's DONE or a line") end
      end
    end
  end
  local function shown_checks(shown)
    local out, id = {}, nil
    for line in shown:gmatch("[^\n]+") do
      local title = line:match("^%s+[%d·]+ (%u%l+)$")
      if title then id = IDS[title] end
      if id and line:find("^ Check ") then out[id] = true end
    end
    return out
  end
  local function accept(shown)
    seen.accepted = seen.accepted + 1
    if not plan.is_armed() then checked, behind = {}, {} end
    local count = 0
    allowed = { text = shown, at = {}, used = {}, last = 0, kept = {}, shown = {}, place = {}, pending = {}, directory = vim.fn.getcwd(),
      checks = shown_checks(shown) }
    for line in shown:gmatch("[^\n]+") do
      local number, title = line:match("^%s+(%d+) %u*%s*(%u%l+)")
      local kept = line:match("^%s+· %u*%s*(%u%l+)")
      local id = IDS[title or kept or ""]
      if id then
        local is_gone = line:find("not in this file any more", 1, true) ~= nil
        count, allowed.place[id] = count + 1, allowed.place[id] or is_gone and 0 or count
        allowed.shown[id], checked[id] = true, has_check(id) or kept and checked[id] or nil
        if kept then allowed.kept[id] = true else allowed.at[id], behind[id] = allowed.at[id] or tonumber(number), nil end
      end
    end
  end
  local question = require("straps-org.plan_question")
  local usual_compose, asked, from_plan = question.compose, nil, setmetatable({}, { __mode = "k" })
  question.compose = function(request, held)
    if from_plan[request] == nil then from_plan[request] = request.of_armed == true end
    local composed = usual_compose(request, held)
    if from_plan[request] then return composed end
    if answered and vim.deep_equal(composed.print, asked) then accept(answered) end
    answered, asked = nil, composed.print
    return composed
  end
  local usual = steps.start
  steps.start = function(view)
    local id = view.id or view.address and view.address.id
    local before = plan.status()
    if vim.api.nvim_buf_is_valid(vim.fn.bufnr(path)) and vim.bo[vim.fn.bufnr(path)].modified then wrong("a start over unsaved text") end
    if vim.fn.getcwd() ~= allowed.directory then wrong("a start in another directory") end
    for _, record in ipairs(records.all()) do
      if record.is_busy and allowed.at[record.id] then wrong("two steps are at work: " .. record.id) end
    end
    for _, other in ipairs(before.finished) do
      local word = state_on_disk(other)
      if word and word ~= "DONE" and not allowed.kept[other] then wrong("a start after the open step " .. other) end
    end
    if not allowed.at[id] then wrong("the last yes did not show " .. tostring(id)) end
    if allowed.used[id] then wrong("a second start for one yes: " .. id) end
    if (allowed.at[id] or 0) ~= allowed.last + 1 then wrong("a start against the order: " .. id) end
    look_behind(id)
    allowed.pending[id] = true
    local work, problem, changed = usual(view)
    if work then
      starts = starts + 1
      for _, other in pairs(IDS) do if (allowed.place[other] or 0) < allowed.place[id] then behind[other] = true end end
      allowed.used[id], allowed.last = true, allowed.at[id] or 0
    end
    return work, problem, changed
  end
  local reply = _G.reply
  function _G.reply(request, ctx)
    local id = require("straps-org.sessions").heading_id(ctx.bufnr)
    if id and allowed.pending[id] then
      allowed.pending[id], compared = nil, compared + 1
      local content = request.messages[1].content
      if type(content) == "table" then
        content = vim.tbl_filter(function(each) return not (each.text or ""):find("^%[straps%] Multiplayer:") end, content)
      end
      local text = type(content) == "string" and content or content[#content].text
      if not allowed.text:find(text, 1, true) then wrong("a text was sent that the last yes did not show: " .. id .. "\n" .. text) end
    end
    return reply(request, ctx)
  end
  function _G.condition()
    local status = plan.status()
    if not status then return "none" end
    local is_active = false
    for _, record in ipairs(records.all()) do
      if record.id == status.current and (record.is_busy or loop.running(record.session)) then is_active = true end
    end
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do if vim.b[buf].straps_parent and loop.running(buf) then is_active = true end end
    local pauses, waits = 0, 0
    for id, each in pairs(status.shown) do
      if each.is_check then waits = waits + 1 elseif each.wins then pauses = pauses + 1 end
      if each.front:find("^next") then waits = waits + 1 end
    end
    return is_active and "at work" or pauses > 0 and "paused" or waits > 0 and "next" or #status.rest == 0 and "last" or "nothing"
  end
]])

local function pick(list) return list[math.random(#list)] end
local function text()
  local list = {}
  for position, id in ipairs(IDS) do
    local is_done = math.random(5) == 1
    local check = (is_done or math.random(4) == 1) and ":OTHER: x" or ":CHECK: tests"
    list[position] = { title = TITLES[id], id = id, budget = 5000, state = is_done and "DONE" or nil, more = { check },
      depends = position > 1
      and pick({ "previous", "previous", IDS[position - 1], IDS[math.random(position - 1)] .. " previous", "previous user" }) or nil }
  end
  list[#list + 1] = "* Checks\n#+NAME: tests\n#+begin_src sh\necho first\nexit $((RANDOM % 3 / 2))\n#+end_src"
  return made.text(list)
end

local FILE = "org/random.org"
local function finished_run(id) return made.done(N.folder .. "/" .. FILE, id) end
local function held_run(id)
  local out = finished_run(id)
  out[1].hold = true
  return out
end
local function replies(id)
  local early = finished_run(id)
  return pick({ finished_run(id), finished_run(id), finished_run(id), held_run(id),
    { early[1], { hold = true } }, { early[1], { hold = true } }, { early[1], { hold = true } }, { early[1], { hold = true } }, { {} }, { { fail = true } },
    { early[1], { fail = true } }, made.done(N.folder .. "/" .. FILE, id, "CANCELLED") })
end

local counts, history, unanswered = {}, {}, 0
local function answer(key, is_plan)
  if not N.question() then return end
  local shown
  for _ = 1, 300 do
    N.ready()
    shown = N.question()
    if not shown then return end
    if key ~= "y" or N.lua("return vim.wait(150, function() local _, config = asked() return not config or not vim.inspect(config.footer):find("
      .. "'show the rest', 1, true) end, 1)") then break end
    N.child.keys(key)
    N.child.settle()
  end
  if key == "y" and is_plan then N.lua("answered = ...", shown) end
  N.child.keys(key)
  N.child.settle()
  if key == "y" and N.question() then
    if N.question() == shown then unanswered = unanswered + 1 end
    history[#history + 1] = "the next question: " .. N.question()
    N.child.keys("n")
    N.child.settle()
  end
end

local function act(name) return function(id)
  local is_here = N.lua([[
    for row, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line == ":ID: " .. ... then vim.api.nvim_win_set_cursor(0, { row - 1, 0 }) return true end
    end
    return false
  ]], id)
  if not is_here then return end
  N.act(name)
  answer(math.random(8) == 1 and "n" or "y", name == "agent_plan")
end end

local function replace(find, new) return function(id)
  N.lua([[
    local id, title, find, new = ...
    local lines, inside = vim.api.nvim_buf_get_lines(0, 0, -1, false), false
    for row, line in ipairs(lines) do
      if line:find("^%* ") then inside = line:find(title, 1, true) ~= nil end
      if inside and line:find(find) then
        vim.api.nvim_buf_set_lines(0, row - 1, row, false, { (line:gsub(find, new)) })
        return
      end
    end
  ]], id, TITLES[id], find, new)
end end

local function by_user(value, change) return function(id)
  change(id)
  N.lua("local id, value = ... mine[id], passed[id] = value, nil", id, value)
end end

local function subtree(code) return function(id)
  N.lua([[
    local title, change = ...
    local lines, first, last = vim.api.nvim_buf_get_lines(0, 0, -1, false), nil, nil
    for row, line in ipairs(lines) do
      if line:find("^%* ") then if line:find(title, 1, true) then first = row elseif first and not last then last = row - 1 end end
    end
    if first and last then loadstring(change)(vim.list_slice(lines, first, last), first, last) end
  ]], TITLES[id], code)
end end

local function in_session(code) return function(id)
  N.lua([[
    local id, code = ...
    local session
    for _, each in ipairs(requests) do if each.id == id then session = each.session end end
    if session and vim.api.nvim_buf_is_valid(session) then loadstring(code)(session) end
  ]], id, code)
end end

local function change_line(find, new) return function() N.lua([[
  local find, new = ...
  for row, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find(find) then vim.api.nvim_buf_set_lines(0, row - 1, row, false, { new }) end
  end
]], find, new) end end

local message = in_session("if sessions.run(..., 'once more') then seen.messages = seen.messages + 1 end")
local function save() N.lua("vim.cmd('silent! write')") end
local function saved(change) return function(id) change(id) save() end end

local OPERATIONS = {
  yes = act("agent_plan"), again = act("agent_plan"), more = act("agent_plan"), next = act("agent_plan"), rest = act("agent_plan"), ask = act("agent_plan"), start = act("agent_continue"), stop = act("agent_stop"),
  release = act("agent_release"), assign = act("agent_assign"), finish = act("agent_plan_end"), let_go = function() N.lua("let_go()") end,
  leave = function() N.lua("vim.cmd('cd ' .. (vim.fn.getcwd() == folder and folder .. '/other' or folder)) let_go()") end,
  reopen = function()
    local id = N.lua("local status = plan.status() return status and status.finished[1]")
    if id == nil or id == vim.NIL then return end
    replace("^%* %u+", "* TODO")(id)
    save()
    N.lua("let_go()")
  end,
  close = function(id) replace("^Text.*", "Text without a save.")(id) N.lua("let_go()") end,
  go = function() N.lua("let_go()") end, on = function() N.lua("let_go()") end,
  state = saved(by_user(true, replace("^%* %u+", "* DONE"))), open = saved(by_user(false, replace("^%* %u+", "* TODO"))),
  drop = saved(by_user(false, replace("^%* %u+", "* CANCELLED"))), other = saved(replace("^Text.*", "Text that differs.")),
  budget = saved(replace("^:BUDGET: .*", ":BUDGET: 6000")), unsaved = replace("^Text.*", "Text without a save."), save = save,
  typed = by_user(true, replace("^%* %u+", "* DONE")),
  undo = function()
    N.lua("vim.cmd('silent! undo') for _, id in pairs(IDS) do mine[id] = true end")
    save()
  end,
  delete = saved(subtree("local _, first, last = ... vim.api.nvim_buf_set_lines(0, first - 1, last, false, {})")),
  move = saved(subtree("local lines, first, last = ... vim.api.nvim_buf_set_lines(0, first - 1, last, false, {}) "
    .. "vim.api.nvim_buf_set_lines(0, 0, 0, false, lines)")),
  archive = saved(replace("^(%* %u+ %u%l+).*", "%1 :ARCHIVE:")),
  block = saved(change_line("^echo first$", "echo second")), block_back = saved(change_line("^echo second$", "echo first")),
  check_off = saved(replace("^:CHECK: .*", ":OTHER: x")), check_on = saved(replace("^:OTHER: .*", ":CHECK: tests")),
  later_check = function()
    local id = N.lua("local status = plan.status() return status and status.finished[math.random(math.max(1, #status.finished))]")
    if id == nil or id == vim.NIL then return end
    replace("^:OTHER: .*", ":CHECK: tests")(id)
    save()
    N.lua("let_go()")
  end,
  message = message,
  late = function(id)
    N.child.keys("Goopen")
    N.child.settle()
    N.lua("let_go() vim.wait(30)")
    message(id)
    N.child.keys("<Esc>")
    N.child.settle()
    N.lua("vim.cmd('silent! g/^open$/d')")
    save()
  end,
  message_after_yes = function()
    local ids = N.lua([[
      vim.cmd("cd " .. folder .. "/other")
      let_go()
      vim.wait(400, function()
        local status = plan.status()
        return not status or not status.current and status.checked_step and passed[status.checked_step] and #status.finished > 1
      end, 3)
      local status = plan.status()
      if not status or status.current or not status.checked_step then return {} end
      local before = vim.tbl_filter(function(id) return id ~= status.checked_step end, status.finished)
      return { status.checked_step, before[#before] }
    ]])
    if #ids < 2 then return end
    N.play(ids[2], { { hold = true }, {} })
    message(ids[2])
    act("agent_plan")(ids[1])
    if N.lua("return passed[...] == true", ids[1]) then N.lua("seen.after_yes = seen.after_yes + 1") end
    N.play(ids[1], { {} })
    message(ids[1])
    N.lua("vim.wait(20) let_go()")
  end,
  later_child = in_session([[
    local child = child_of(..., "help")
    replies[child] = { {} }
    if loop.start(child) ~= false then seen.children = seen.children + 1 end
  ]]),
  reopened = function(id)
    in_session([[
      local session = ...
      local path = sessions.path(session)
      if loop.running(session) or not path then return end
      vim.api.nvim_buf_call(session, function() vim.cmd("silent! write") end)
      vim.api.nvim_buf_delete(session, { force = true })
      require("straps.ui").resume_session(path, "split")
      _G.again = vim.api.nvim_get_current_buf()
      vim.cmd("wincmd p | silent! only")
      pcall(sessions.run, again, "once more")
    ]])(id)
    N.child.settle()
    if N.question() then
      N.child.keys("w")
      N.child.settle()
    end
    N.lua([[
      if again and vim.api.nvim_buf_is_valid(again) and not loop.running(again) then pcall(sessions.run, again, "once more") end
      if again and vim.api.nvim_buf_is_valid(again) and loop.running(again) then seen.reopened = seen.reopened + 1 end
      again = nil
    ]])
  end,
  folder = function() N.lua("vim.cmd('cd ' .. folder .. '/other')") end, back = function() N.lua("vim.cmd('cd ' .. folder)") end,
  program = function(id) N.lua("local found = require('straps-org.api').find((...)) if found then found:set({ state = 'DONE' }) end", id) end,
  child = function(id)
    N.lua([[
      local work = agents.of((...))
      if not work then return end
      local child = child_of(work.session, "help")
      replies[child] = { { hold = true }, {} }
      loop.start(child)
    ]], id)
  end,
}
OPERATIONS.next_check, OPERATIONS.last_check = OPERATIONS.later_check, OPERATIONS.later_check
OPERATIONS.again_after_yes, OPERATIONS.once_more_after_yes = OPERATIONS.message_after_yes, OPERATIONS.message_after_yes
local NAMES = vim.tbl_keys(OPERATIONS)
table.sort(NAMES)

local LENGTH = 12

local function check(round, name)
  local broken = N.lua("vim.wait(8) return broken")
  for _, each in ipairs(N.notices()) do if each:find("because of an error", 1, true) then broken[#broken + 1] = each end end
  if #broken > 0 then
    print(table.concat(vim.list_slice(history, math.max(1, #history - 13)), "\n"))
    error(("seed %d, round %d, after %s: %s"):format(seed, round, name, broken[1]), 0)
  end
  local found = N.lua("return condition()")
  counts[found] = (counts[found] or 0) + 1
  if found ~= "nothing" then return end
  if N.lua("return vim.wait(1000, function() return condition() ~= 'nothing' end, 3)") then return end
  error(("seed %d, round %d, after %s: no condition is shown: %s"):format(seed, round, name, N.lua("return vim.inspect(plan.status())")), 0)
end

local function settle(round)
  save()
  N.lua("vim.cmd('cd ' .. allowed.directory)")
  local is_said = N.lua([[
    return vim.wait(20000, function()
      let_go()
      local found = condition()
      return found == "none" or found == "paused"
    end, 5)
  ]])
  if not is_said then error(("seed %d, round %d: the plan neither ends nor says why: %s\n%s"):format(seed, round,
    N.lua("return condition()"), N.lua("return vim.inspect(plan.status())")), 0) end
end

local ran, problem = pcall(function()
  local settled = { finished = 0, paused = 0 }
  for round = 1, rounds do
    if round % LENGTH == 1 then
      N.clear()
      N.lua("allowed = { text = '', at = {}, used = {}, last = 0, kept = {}, shown = {}, place = {}, pending = {}, checks = {}, directory = folder }")
      N.lua("checked, behind, passed, mine, tried = {}, {}, {}, {}, {}")
      N.open(FILE, text())
      for _, id in ipairs(IDS) do N.play(id, replies(id)) end
      OPERATIONS.yes("a")
    end
    local name, id = pick(NAMES), pick(IDS)
    if math.random(3) == 1 then N.play(id, replies(id)) end
    history[#history + 1] = ("%d %s at %s"):format(round, name, id)
    OPERATIONS[name](id)
    check(round, name .. " at " .. id)
    if round % LENGTH == 0 then
      settle(round)
      local found = N.lua("return condition()")
      settled[found == "none" and "finished" or "paused"] = settled[found == "none" and "finished" or "paused"] + 1
      check(round, "the end of the changes")
    end
  end
  print(N.lua([[return ("%d checks, %d of them with a program, %d repeated, %d messages, %d late child sessions, %d reopened sessions, "
    .. "%d messages after a yes after a pass; "
    .. "past a step by a pass %d, by a line %d, by the user %d"):format(seen.checks, seen.real, seen.again, seen.messages, seen.children,
    seen.reopened, seen.after_yes, seen.pass, seen.line, seen.mine)]]))
  print(("seed %d: %d rounds, %d yes, %d starts by the plan, %d sent texts compared, %d times y had no effect, "
    .. "%d rows ended without a plan, %d ended in a pause, conditions %s"):format(seed,
    rounds, N.lua("return seen.accepted"), N.lua("return starts"), N.lua("return compared"), unanswered, settled.finished, settled.paused,
    vim.inspect(counts):gsub("%s+", " ")))
end)
N.child.stop()
if not ran then
  print(problem)
  os.exit(1)
end
