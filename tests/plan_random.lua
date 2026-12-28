local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local rounds, seed = tonumber(arg[1] or "2000"), tonumber(arg[2] or "1")
math.randomseed(seed)
local private = vim.fn.tempname()
for _, name in ipairs({ "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME" }) do vim.env[name] = private .. "/" .. name end
local made = dofile(here .. "/plan_child.lua")
local N = made.begin({ PAUSE = 4, LOOK = 3, width = 170, height = 220 })
local IDS = { "a", "b", "c", "d" }
local TITLES = { a = "One", b = "Two", c = "Three", d = "Four" }

N.lua([[
  agents.QUIET, agents.STANDS = 2, 2
  local steps = agents.steps
  _G.allowed, _G.broken, _G.starts, _G.compared, _G.path = {}, {}, 0, 0, folder .. "/org/random.org"
  local function wrong(text) table.insert(broken, text .. "\n" .. vim.inspect(plan.status()) .. "\n" .. vim.inspect(allowed)) end
  local function state_on_disk(id)
    local lines, title = vim.fn.readfile(path), nil
    for _, line in ipairs(lines) do
      title = line:match("^%*+ (%u+) ") or title
      if line == ":ID: " .. id then return title end
    end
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
    allowed.pending[id] = true
    local work, problem, changed = usual(view)
    if work then
      starts = starts + 1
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
      if each.wins then pauses = pauses + 1 end
      if each.front:find("^next") then waits = waits + 1 end
    end
    return is_active and "at work" or pauses > 0 and "paused" or waits > 0 and "next" or #status.rest == 0 and "last" or "nothing"
  end
]])

local function pick(list) return list[math.random(#list)] end
local function text()
  local list = {}
  for position, id in ipairs(IDS) do
    list[position] = { title = TITLES[id], id = id, budget = 5000, depends = position > 1
      and pick({ "previous", "previous", IDS[position - 1], IDS[math.random(position - 1)] .. " previous", "previous user" }) or nil }
  end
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

local counts, accepted = {}, 0
local function answer(key, is_plan)
  if not N.question() then return end
  N.ready()
  local shown = N.question()
  if not shown then return end
  if key == "y" and is_plan then
    N.lua([[
      local shown, titles = ...
      _G.earlier = allowed
      allowed = { text = shown, at = {}, used = {}, last = 0, kept = {}, pending = {}, directory = vim.fn.getcwd() }
      for line in shown:gmatch("[^\n]+") do
        local number, title = line:match("^%s+(%d+) (%u%l+)")
        local kept = line:match("^%s+· (%u%l+)")
        for id, each in pairs(titles) do
          if each == title and not allowed.at[id] then allowed.at[id] = tonumber(number) end
          if each == kept then allowed.kept[id] = true end
        end
      end
    ]], shown, TITLES)
  end
  N.child.keys(key)
  N.child.settle()
  if key == "y" and N.question() then
    N.child.keys("n")
    N.child.settle()
    if is_plan then N.lua("allowed = earlier") end
  elseif key == "y" and is_plan then
    accepted = accepted + 1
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
  close = function(id) replace("^Text.*", "Text without a save.")(id) N.lua("let_go()") end, go = function() N.lua("let_go()") end, on = function() N.lua("let_go()") end, state = saved(replace("^%* %u+", "* DONE")), open = saved(replace("^%* %u+", "* TODO")),
  drop = saved(replace("^%* %u+", "* CANCELLED")), other = saved(replace("^Text.*", "Text that differs.")),
  budget = saved(replace("^:BUDGET: .*", ":BUDGET: 6000")), unsaved = replace("^Text.*", "Text without a save."), save = save,
  typed = replace("^%* %u+", "* DONE"), undo = function() N.lua("vim.cmd('silent! undo')") save() end,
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
local NAMES = vim.tbl_keys(OPERATIONS)
table.sort(NAMES)

local LENGTH = 12

local function check(round, name)
  local broken = N.lua("vim.wait(8) return broken")
  if #broken > 0 then error(("seed %d, round %d, after %s: %s"):format(seed, round, name, broken[1]), 0) end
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
    return vim.wait(3000, function()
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
      N.lua("allowed = { text = '', at = {}, used = {}, last = 0, kept = {}, pending = {}, directory = folder }")
      N.open(FILE, text())
      for _, id in ipairs(IDS) do N.play(id, replies(id)) end
      OPERATIONS.yes("a")
    end
    local name, id = pick(NAMES), pick(IDS)
    if math.random(3) == 1 then N.play(id, replies(id)) end
    OPERATIONS[name](id)
    check(round, name .. " at " .. id)
    if round % LENGTH == 0 then
      settle(round)
      local found = N.lua("return condition()")
      settled[found == "none" and "finished" or "paused"] = settled[found == "none" and "finished" or "paused"] + 1
      check(round, "the end of the changes")
    end
  end
  print(("seed %d: %d rounds, %d yes, %d starts by the plan, %d sent texts compared, %d rows ended without a plan, %d ended in a pause, conditions %s"):format(seed,
    rounds, accepted, N.lua("return starts"), N.lua("return compared"), settled.finished, settled.paused, vim.inspect(counts):gsub("%s+", " ")))
end)
N.child.stop()
if not ran then
  print(problem)
  os.exit(1)
end
