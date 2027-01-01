local T = ...
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))), "straps")
if not vim.uv.fs_stat(straps .. "/lua/straps/init.lua") then error("set STRAPS to the folder of straps") end

local PREPARE = [==[
local straps, folder = ...
vim.env.HOME, vim.env.XDG_RUNTIME_DIR = folder .. "/home", folder .. "/run"
for _, each in ipairs({ "/home", "/run", "/org", "/sessions" }) do vim.fn.mkdir(folder .. each, "p") end
for _, name in ipairs({ "data", "state", "cache", "config", "run" }) do
  local path = vim.fn.stdpath(name)
  assert(vim.startswith(path, vim.fs.dirname(folder)) or vim.startswith(path, vim.fs.dirname(vim.fs.dirname(folder))), name .. " is not private: " .. path)
end
assert(not vim.fn.stdpath("data"):find("/.local/share", 1, true))
vim.cmd("cd " .. folder)
local system = vim.system
vim.system = function(command, ...)
  if command[1]:find("curl") then error("a test must not send a request") end
  return system(command, ...)
end
vim.opt.runtimepath:prepend(straps)
require("straps").setup({ session_dir = folder .. "/sessions", provider = "anthropic", model = "fixture", gzip = false,
  models = { { id = "fixture", context = 32000, max_output = 4096 } } })
require("straps-org").setup({ files = { folder .. "/org" }, notes = folder .. "/org/notes.org", notebooks = folder .. "/books" })
_G.registry, _G.loop, _G.state = require("straps.registry"), require("straps.loop"), require("straps.state")
_G.sessions, _G.share, _G.edit = require("straps-org.sessions"), require("straps-org.share"), require("straps-org.edit")
_G.books = folder .. "/books"
_G.requests, _G.replies, _G.fails = {}, {}, {}
local function define(name, source) registry.define({ name = name, kind = name:match("^%a+"), source = source }, { scope = "global" }) end
_G.define = define
define("fn.provider", "return function(request, ctx) return _G.reply(request, ctx) end")
define("fn.anthropic_api_key", "return function() return 'fixture', 'env' end")
define("hook.confirm", "return function() return true end")
function _G.reply(request, ctx)
  if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  table.insert(_G.requests, { session = ctx.bufnr, messages = request.messages })
  local answer = _G.replies[ctx.bufnr]
  if answer == "hold" then
    _G.replies[ctx.bufnr] = nil
    ctx.await(function(done)
      _G.release = function() done() end
      ctx.on_cancel(function() done() end)
    end)
    if ctx.cancelled() then return { stop_reason = "cancelled", content = {} } end
  elseif answer then
    answer(ctx)
  end
  return { content = { { type = "text", text = "end" } }, stop_reason = "end_turn" }
end
local notify = sessions.notify
function sessions.notify(session, text, options)
  if _G.fails[session] then
    _G.fails[session] = nil
    return nil, "no way"
  end
  local how, reason = notify(session, text, options)
  table.insert(_G.sent, { session = session, text = text, how = how })
  return how, reason
end
function _G.settle()
  vim.wait(20)
  vim.wait(6000, function() return not vim.iter(sessions.list()):any(loop.running) end, 5)
  vim.wait(20)
end
function _G.read(path)
  local handle = assert(io.open(path, "rb"))
  local text = handle:read("*a")
  handle:close()
  return text
end
function _G.write(path, text)
  local handle = assert(io.open(path, "wb"))
  handle:write(text)
  handle:close()
end
function _G.mode(path) return ("%o"):format(vim.uv.fs_stat(path).mode % 512) end
function _G.session(title) return assert(sessions.create({ title = title })) end
function _G.book(text, name)
  vim.fn.mkdir(books, "p", 448)
  _G.count = (_G.count or 0) + 1
  local path = ("%s/%s%d.org"):format(books, name or "b", _G.count)
  write(path, text)
  return path
end
function _G.reader(path, title)
  local each = session(title or "Reader")
  assert(share.subscribe(each, path))
  return each
end
function _G.agent(who, path, operations, more)
  local result
  edit.apply(vim.tbl_extend("force", { file = path, actor = { kind = "agent", session = who }, operations = operations, save_modified = true }, more or {}),
    function(value) result = value end)
  vim.wait(2000, function() return result end, 5)
  assert(result, "the edit did not end")
  return result
end
function _G.replace(who, path, old, new, more)
  local result = agent(who, path, nil, vim.tbl_extend("force", { text = { hunks = { { old = old, new = new } } } }, more or {}))
  assert(result.ok, result.message)
  return result
end
function _G.type_in(path, first, stop, lines)
  vim.cmd("edit " .. path)
  vim.api.nvim_buf_set_lines(0, first, stop, true, lines)
end
function _G.texts(session)
  local out = {}
  for _, each in ipairs(sent) do if each.session == session then out[#out + 1] = each.text end end
  return out
end
function _G.items(text)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    if line:find("^Line numbers") or line:find("^The diff has") then break end
    if line:find("^%- ") then out[#out + 1] = line:sub(3) end
  end
  return out
end
]==]

local child = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(100, 40)
child.lua(PREPARE, straps, vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. vim.fs.basename(vim.fn.tempname()))


child.lua([=[
_G.rawwrite, _G.notices = write, {}
jit.off()
local function set_limit(limit)
  local seen = {}
  local function search(fn)
    if seen[fn] then return end
    seen[fn] = true
    for i = 1, 60 do
      local name, value = debug.getupvalue(fn, i)
      if not name then return end
      if name == "MAX_STEPS" then debug.setupvalue(fn, i, limit) return true end
      if type(value) == "function" and search(value) then return true end
    end
  end
  assert(search(share.mark_read), "MAX_STEPS is not there")
end
vim.api.nvim_create_autocmd("FileChangedShell", { callback = function() vim.v.fcs_choice = "" end })
vim.notify = function(message) table.insert(_G.notices, message) end
local UNK = "the user or another program"
local address, parse, config, structure = require("straps-org.address"), require("straps-org.parse"), require("straps-org.config"), require("straps-org.structure")
local around
for i = 1, 60 do local n, v = debug.getupvalue(sessions.check_tool, i) if n == "around" then around = v end end
local function outline_of(l, path) return parse.outline(l, config.for_lines(l, path)) end
local function eq(a, b) return vim.deep_equal(a, b) end
local function counts(l) local o = {} for _, x in ipairs(l) do o[x] = (o[x] or 0) + 1 end return o end
local function net(old, new) local a, b, o = counts(old), counts(new), {} for k in pairs(vim.tbl_extend("keep", {}, a, b)) do local d = (b[k] or 0) - (a[k] or 0) if d ~= 0 and k ~= "" then o[k] = d end end return o end
local function keyed(l)
  local o, stack, cur = {}, {}, nil
  for _, x in ipairs(l) do
    local stars, rest = x:match("^(%*+) (.*)$")
    if stars then
      local state = rest:match("^(TODO) ") or rest:match("^(DONE) ")
      local title = state and rest:sub(6) or rest
      local key = title:match("^(%w+)")
      for i = #stars, 20 do stack[i] = nil end
      local parent for i = #stars - 1, 1, -1 do parent = parent or stack[i] end
      stack[#stars] = key
      cur = { title = title, state = state, body = "", parent = parent } o[key] = cur
    elseif cur and not x:find("^CLOSED") then cur.body = cur.body .. "\n" .. x end
  end
  return o
end
local function touches(old, new)
  local a, b, o = keyed(old), keyed(new), {}
  for k, v in pairs(b) do
    o[k] = {}
    if not a[k] then o[k].added = true o[k].parent = v.parent else
      if a[k].title ~= v.title then o[k].title = true end
      if a[k].state ~= v.state then o[k].state = true end
      if a[k].body ~= v.body then o[k].text = true end
      if a[k].parent ~= v.parent then o[k].moved = true end
    end
  end
  for k, v in pairs(a) do if not b[k] then o[k] = { removed = true, parent = v.parent } end end
  return o
end
function _G.model(seed, opt)
  math.randomseed(seed)
  vim.cmd("silent! %bwipeout!") vim.wait(5)
  sent, _G.replies, _G.fails = {}, {}, {}
  set_limit(opt.limit or 60)
  local R = math.random
  local log, n, bad, has_quiet_step = {}, 0, {}, false
  local function say(...) log[#log + 1] = table.concat(vim.tbl_map(tostring, { ... }), " ") end
  local books = {}
  for i = 1, opt.books or 2 do
    local text = {} for j = 1, 3 do local k = "k" .. i .. j text[#text + 1] = (j == 3 and "** " or "* ") .. k text[#text + 1] = "b-" .. k end
    books[i] = { path = book(table.concat(text, "\n") .. "\n"), readers = {} }
    if R() < 0.7 then vim.cmd("silent edit " .. books[i].path) books[i].buf = vim.fn.bufnr(books[i].path) end
  end
  local who = {}
  for i = 1, 3 do who[i] = session("S" .. i) end
  who[4] = session("S4")
  local function disk(b) local t = read(b.path) return t == "" and {} or vim.split((t:gsub("\n$", "")), "\n") end
  local function view(b) if b.buf then local l = vim.api.nvim_buf_get_lines(b.buf, 0, -1, false) return #l == 1 and l[1] == "" and {} or l end return disk(b) end
  local function dirty(b) return b.buf and vim.bo[b.buf].modified end
  for i = 1, 3 do for j, b in ipairs(books) do if R() < 0.85 then assert(share.subscribe(who[i], b.path)) b.readers[i] = { steps = {}, pend = {}, base = view(b) } end end end
  local group = 0
  local function next_group() group = group + 1 return group end
  local function add_ever(b, lines) for _, x in ipairs(lines) do b.ever[x] = true end end
  for _, b in ipairs(books) do b.last = view(b) b.saved = b.last b.ever = {} add_ever(b, b.saved) end
  local function behind_steps(b) return b.behind and vim.deepcopy(b.behind.steps) or {} end
  local function go_back(b, id)
    if not b.behind then return end
    for _, m in pairs(b.readers) do m.steps[#m.steps + 1] = { who = "unknown", old = b.saved, new = b.behind.base, group = id } end
    b.behind = nil
  end
  local read_by
  local function save_model(b)
    local final = view(b)
    local was_behind, id = b.behind ~= nil, next_group()
    add_ever(b, final)
    go_back(b, id)
    for r, m in pairs(b.readers) do
      local steps = {}
      for _, s in ipairs(m.pend) do
        local last = steps[#steps]
        if last and last.who == s.who then last.new = s.new else steps[#steps + 1] = { who = s.who, old = s.old, new = s.new } end
      end
      local loose, present = was_behind, counts(final)
      for _, s in ipairs(m.pend) do local before = counts(s.old) for _, x in ipairs(s.new) do if not before[x] and not present[x] then loose = true end end end
      if loose then m.loose = true end
      for _, s in ipairs(steps) do if not eq(s.old, s.new) then s.group = id m.steps[#m.steps + 1] = s end end
      m.pend, m.draft = {}, nil
    end
    b.saved = final
  end
  local function catch_up(b)
    if not b.behind or dirty(b) or not eq(view(b), disk(b)) then return end
    b.last, b.saved, b.behind = view(b), view(b), nil
    for _, m in pairs(b.readers) do m.pend, m.draft = {}, nil end
  end
  local enter
  local function observe(author, unsaved)
    for _, b in ipairs(books) do
      catch_up(b)
      local now = view(b)
      if not eq(now, b.last) then for _, m in pairs(b.readers) do m.pend[#m.pend + 1] = { who = author, old = b.last, new = now } end end
      b.last = now
      if not dirty(b) and not unsaved and not b.behind then save_model(b) end
    end
  end
  function enter(b) vim.cmd("silent buffer " .. b.buf) catch_up(b) end
  local function discard(b, command)
    local base = b.behind and b.behind.base
    enter(b) vim.cmd(command or "silent edit!")
    b.last, b.saved, b.behind = view(b), view(b), nil
    for _, m in pairs(b.readers) do
      if m.draft and not eq(m.draft, base or b.last) then m.steps[#m.steps + 1] = { who = "unknown", old = m.draft, new = base or b.last, is_lost = true, group = next_group() } end
      m.pend, m.draft = {}, nil
    end
  end
  local function pick(o) if #o.headings > 0 then return o.headings[R(#o.headings)] end end
  local function key(h) return h.title:match("^(%w+)") end
  local function raw(b, lines)
    local o = outline_of(vim.deepcopy(lines), b.path) local h, k = pick(o), R(100) lines = vim.deepcopy(lines) n = n + 1
    if not h or k <= 35 then local at = h and h.subtree_end or #lines table.insert(lines, at + 1, ("*"):rep(h and h.level + (R() < 0.4 and 1 or 0) or 1) .. " m" .. n) table.insert(lines, at + 2, "b-m" .. n) return lines, "add m" .. n end
    local stars, state = ("*"):rep(h.level), h.state and h.state .. " " or ""
    if k <= 48 then lines[h.row + 1] = stars .. " " .. state .. key(h) .. " r" .. n return lines, "rename " .. key(h) .. " r" .. n end
    if k <= 60 then lines[h.row + 1] = stars .. " " .. (h.state == "TODO" and "DONE" or "TODO") .. " " .. h.title return lines, "state " .. key(h) end
    if k <= 75 then table.insert(lines, h.row + 2, "t" .. n .. "x") return lines, "text " .. key(h) .. " t" .. n end
    if k <= 82 then for i = h.row + 2, h.section_end do if lines[i]:find("^t%d+x") then table.remove(lines, i) return lines, "untext " .. key(h) end end return lines, "nothing" end
    if k <= 90 then for _ = h.row + 1, h.subtree_end do table.remove(lines, h.row + 1) end return lines, "remove " .. key(h) end
    if h.level ~= 1 then return lines, "nothing" end
    local part = {} for _ = h.row + 1, h.subtree_end do part[#part + 1] = table.remove(lines, h.row + 1) end
    if R() < 0.5 then for i = #part, 1, -1 do table.insert(lines, 1, part[i]) end else vim.list_extend(lines, part) end
    return lines, "shift " .. key(h)
  end
  local function write_behind(b)
    local new, what = raw(b, disk(b))
    if b.behind and R() < 0.2 then new, what = b.behind.base, "back" elseif dirty(b) and R() < 0.3 then
      if R() < 0.5 then
        read_by(R(3), b)
        enter(b) n = n + 1
        vim.api.nvim_buf_set_lines(b.buf, 0, 0, true, { "* m" .. n, "b-m" .. n })
        observe("user")
      end
      new, what = view(b), "typed"
    end
    if eq(new, disk(b)) or #new == 0 then return end
    rawwrite(b.path, table.concat(new, "\n") .. "\n")
    add_ever(b, new)
    if eq(new, view(b)) then
      local old = b.behind and b.behind.base or b.saved
      local id = next_group()
      go_back(b, id)
      local is_looked_at, first = R() < 0.5, old
      if is_looked_at then share.is_behind(b.path) end
      has_quiet_step = true
      for _, m in pairs(b.readers) do
        m.loose, old = true, first
        if m.draft and is_looked_at then
          for _, s in ipairs(m.pend) do m.steps[#m.steps + 1] = { who = s.who, old = s.old, new = s.new, group = id } end
          old = new
        elseif m.draft and not eq(m.draft, old) then m.steps[#m.steps + 1] = { who = "unknown", old = m.draft, new = old, is_lost = true, group = id } end
        m.steps[#m.steps + 1], m.draft = { who = "unknown", old = old, new = new, group = id }, nil
      end
      say("program writes the typed text", vim.fs.basename(b.path))
      return discard(b)
    end
    local step = { who = "unknown", old = b.saved, new = new, group = next_group() }
    b.behind = b.behind or { base = b.saved, steps = {} }
    table.insert(b.behind.steps, step)
    b.saved = new
    for _, m in pairs(b.readers) do m.steps[#m.steps + 1], m.loose = vim.deepcopy(step), true end
    local is_behind = share.is_behind(b.path)
    if eq(new, b.behind.base) then b.behind = nil end
    if next(b.readers) and is_behind ~= (b.behind ~= nil) then bad[#bad + 1] = "is_behind says " .. tostring(is_behind) end
    behind_count = (behind_count or 0) + 1
    say("program behind the buffer", what, "in", vim.fs.basename(b.path))
  end
  local function write_over(b)
    enter(b) vim.cmd("silent write!") say("user write!", vim.fs.basename(b.path))
    save_model(b)
  end
  local function after_silent_reload(i, b)
    discard(b, "silent noautocmd edit!") n = n + 1
    local text = table.concat(view(b), "\n")
    say("S" .. i, "adds m" .. n, "after a reload without events in", vim.fs.basename(b.path))
    local result = agent(who[i], b.path, nil, { text = { hunks = { { first = 1, last = #view(b), old = text, new = text .. "\n* m" .. n .. "\nb-m" .. n } } } })
    if not result.ok then bad[#bad + 1] = "refused after a reload: " .. tostring(result.message) end
    observe(i)
  end
  local function by_tool(b)
    enter(b)
    local runs, new, what = sessions.text_tool_runs, raw(b, view(b))
    around.notebooks()
    sessions.text_tool_runs = function() return true end
    vim.api.nvim_buf_set_lines(b.buf, 0, -1, true, new)
    around.notebooks()
    sessions.text_tool_runs = runs
    say("while a tool runs", what, "in", vim.fs.basename(b.path)) observe("unknown")
  end
  local function save_as(b)
    enter(b) n = n + 1
    if dirty(b) and R() < 0.5 then
      read_by(R(3), b)
      vim.api.nvim_buf_set_lines(b.buf, 0, 0, true, { "* m" .. n, "b-m" .. n }) n = n + 1
      observe("user")
    end
    local copy = { path = _G.books .. "/copy" .. n .. "-" .. seed .. ".org", buf = b.buf, last = view(b), saved = b.saved, readers = {}, ever = vim.deepcopy(b.ever) }
    for r, m in pairs(b.readers) do
      copy.readers[r] = { steps = {}, pend = vim.deepcopy(m.pend), draft = m.draft, base = m.draft or b.saved, from = #sent, seen = m.seen }
      m.pend, m.draft = {}, nil
    end
    say("save as", vim.fs.basename(copy.path), "from", vim.fs.basename(b.path))
    vim.cmd("silent saveas " .. copy.path)
    b.buf, b.last = nil, b.saved
    books[#books + 1] = copy
    save_model(copy)
  end
  local function by_agent(i, b)
    if b.behind then
      if #b.behind.base == 0 then return end
      local l = view(b)
      local result = agent(who[i], b.path, nil, { text = { hunks = { { first = 1, last = 0, new = "* never" } }, baseline = table.concat(l, "\n") } })
      if result.ok or result.reason ~= "disk_changed" then bad[#bad + 1] = "an edit of a buffer that is behind: " .. vim.inspect(result.message) end
      settle() catch_up(b) say("S" .. i, "refused, behind", b.behind and "still" or "no longer")
      return
    end
    local old = view(b) local o = outline_of(old, b.path) local h, result, what = pick(o), nil, nil
    if R() < 0.6 then around.notebooks() end
    if h and R() < 0.6 then
      local at, rev, k = address.of(o, h), address.revisions(o, h), R(100) n = n + 1
      if k <= 25 then what = "op insert m" .. n result = agent(who[i], b.path, { { op = "insert", at = R() < 0.5 and at or { preamble = true }, place = R() < 0.5 and "first" or "last", lines = { "* m" .. n, "b-m" .. n } } })
      elseif k <= 40 then what = "op title " .. key(h) result = agent(who[i], b.path, { { op = "set", at = at, title = key(h) .. " r" .. n, revisions = rev } })
      elseif k <= 50 then what = "op state " .. key(h) result = agent(who[i], b.path, { { op = "set", at = at, state = h.state == "TODO" and "DONE" or "TODO", revisions = rev } })
      elseif k <= 58 then what = "op delete " .. key(h) result = agent(who[i], b.path, { { op = "delete", at = at, revisions = rev } })
      elseif k <= 75 then local to = pick(o) if to.row >= h.row and to.row < h.subtree_end then return end what = "op move " .. key(h) .. " to " .. key(to) result = agent(who[i], b.path, { { op = "move", at = at, to = address.of(o, to), place = "last", revisions = rev } })
      else
        local other = books[R(#books)] local is_archive = R() < 0.25
        if other == b and not is_archive then return end
        local there = keyed(view(other))
        for line = h.row + 1, h.subtree_end do
          local found = (old[line]:gsub("^(%*+ )%u%u%u%u ", "%1")):match("^%*+ (%w+)")
          if not is_archive and found and there[found] then return end
        end
        what = is_archive and "archive " .. key(h) or "refile " .. key(h)
        result = agent(who[i], b.path, nil, { transfer = is_archive and { op = "archive", at = at, revisions = rev } or { op = "refile", at = at, revisions = rev, file = other.path, to = { preamble = true }, place = "last" } })
      end
    else
      local new new, what = raw(b, old)
      if eq(old, new) or #old == 0 or #new == 0 then return end
      result = agent(who[i], b.path, nil, { text = { hunks = { { first = 1, last = #old, old = table.concat(old, "\n"), new = table.concat(new, "\n") } } } })
    end
    say("S" .. i, what, "in", vim.fs.basename(b.path), result.ok and "" or "REFUSED " .. tostring(result.message))
    if result.ok and result.changed and not result.saved and not result.destination then bad[#bad + 1] = "not saved" end
    observe(i)
  end
  local held = {}
  function read_by(r, b)
    if not b.readers[r] then return end
    share.mark_read(who[r], b.path)
    say("read", r, vim.fs.basename(b.path))
    b.readers[r] = { steps = behind_steps(b), pend = {}, base = view(b), from = #sent, draft = dirty(b) and view(b) or nil, loose = b.behind ~= nil or nil,
      seen = dirty(b) and net(b.behind and b.behind.base or b.saved, view(b)) or nil }
  end
  local function ask(r, b)
    if not b.readers[r] then return end
    local text = share.unseen(who[r], b.path)
    say("unseen", r)
    table.insert(sent, { session = who[r], text = "[straps] The notebook " .. b.path .. " was saved. " .. text, how = "unseen" })
  end
  local function follow(r, b)
    if b.readers[r] or dirty(b) then return end
    assert(share.subscribe(who[r], b.path))
    b.readers[r] = { steps = behind_steps(b), pend = {}, base = view(b), from = #sent, loose = b.behind ~= nil or nil }
    say("late", r)
  end
  local function look_while_behind(b)
    local r, k = R(3), R(100)
    if k <= 40 then return write_behind(b) end
    if k <= 60 then return read_by(r, b) end
    if k <= 75 then return ask(r, b) end
    if k <= 90 then
      if not b.readers[r] or dirty(b) then return end
      share.unsubscribe(who[r], b.path)
      b.readers[r] = nil
      return follow(r, b)
    end
    if not dirty(b) and not b.behind then return end
    if R() < 0.5 then read_by(r, b) end
    discard(b)
    say("discard", vim.fs.basename(b.path))
    if R() < 0.5 then settle() end
  end
  for step = 1, opt.steps do
    local k, b = R(100), books[R(#books)]
    catch_up(b)
    if b.behind and R() < (opt.limit and 0.08 or 0.25) then write_over(b)
    elseif opt.behind and b.buf and R() < (opt.often or 0.15) then if opt.often then look_while_behind(b) else write_behind(b) end
    elseif opt.more and R() < 0.08 then local r = R(3) fails[who[r]] = true say("the next notice fails", r)
    elseif opt.more and b.buf and R() < 0.08 then by_tool(b)
    elseif opt.more and b.buf and not b.behind and #books < 4 and R() < 0.06 then save_as(b)
    elseif opt.more and b.buf and (dirty(b) or b.behind) and #disk(b) > 0 and R() < 0.1 then after_silent_reload(R(4), b)
    elseif k <= 40 then by_agent(R(4), b)
    elseif k <= 68 and b.buf then
      enter(b)
      local new, what = raw(b, view(b))
      vim.api.nvim_buf_set_lines(b.buf, 0, -1, true, new) say("user", what, "in", vim.fs.basename(b.path)) observe("user")
      if R() < 0.5 and dirty(b) and not b.behind then vim.cmd("silent write!") say("user saves", vim.fs.basename(b.path)) observe("user") end
    elseif k <= 72 and b.buf then
      enter(b) vim.cmd("silent! undo") say("user undo") observe("user", true)
      if (R() < 0.6 or not dirty(b)) and not b.behind then vim.cmd("silent write!") say("user saves") observe("user") end
    elseif k <= 75 and dirty(b) then discard(b) say("discard", vim.fs.basename(b.path))
    elseif k <= 82 and not dirty(b) and not b.behind then
      local new, what = raw(b, disk(b))
      rawwrite(b.path, #new > 0 and table.concat(new, "\n") .. "\n" or "") say("program", what, "in", vim.fs.basename(b.path))
      if b.buf then vim.cmd("silent checktime") if not eq(view(b), disk(b)) then enter(b) vim.cmd("silent edit!") end end observe("unknown")
    elseif k <= 88 then settle() say("settle")
    elseif k <= 92 then
      read_by(R(3), b)
    elseif k <= 96 then
      ask(R(3), b)
    elseif k <= 98 then local r = R(3) if held[r] then share.release(who[r]) held[r] = nil else share.hold(who[r]) held[r] = true end say("hold", r, held[r])
    elseif opt.late then
      follow(R(3), b)
    end
    if R() < 0.2 then for _, s in ipairs(who) do require("straps.loop").note_user_activity(s) end end
  end
  for _, b in ipairs(books) do if b.behind then write_over(b) elseif dirty(b) then enter(b) vim.cmd("silent write!") say("last save") observe("user") end end
  for r in pairs(held) do share.release(who[r]) end
  settle() for _, s in ipairs(who) do require("straps.loop").note_user_activity(s) end
  _G.fails = {}
  for r = 1, 3 do share.hold(who[r]) share.release(who[r]) end
  local n0 repeat n0 = #sent vim.wait(50) until #sent == n0 settle()
  for r = 1, 3 do for _, b in ipairs(books) do if b.readers[r] then local x = share.unseen(who[r], b.path) local late = ("\n" .. x):match("\n%- .-, by the agent ") or ("\n" .. x):find("\n%- [^\n]*, by the user\n")
    if late and not opt.more and not has_quiet_step then bad[#bad + 1] = "S" .. r .. " did not get a waiting notice" end if x ~= "" then table.insert(sent, { session = who[r], text = "[straps] The notebook " .. b.path .. " was saved. " .. x, how = "unseen" }) say("rest", r) end end end end
  local label = { user = "the user", unknown = UNK } for i = 1, 4 do label[i] = ('the agent "S%d" (buffer %d)'):format(i, who[i]) end
  for r = 1, 3 do for bi, b in ipairs(books) do local m = b.readers[r] if m then
    local function wrong(...) bad[#bad + 1] = ("S%d %s: "):format(r, vim.fs.basename(b.path)) .. table.concat({ ... }, " ") end
    local expected, received, lists, missed = {}, {}, {}, 0
    for _, s in ipairs(m.steps) do if s.who ~= r then expected[#expected + 1] = s end end
    for index, e in ipairs(sent) do if index > (m.from or 0) and e.session == who[r] and e.how then
      for part in ("\n" .. e.text):gsub("\n%[straps%]", "\0[straps]"):gmatch("%z([^%z]*)") do
        if part:match("^%[straps%] The notebook (.-%.org) ") == b.path then
          missed = missed + tonumber(part:match("\n%- (%d+) earlier change") or 0)
          local head, diff = part:match("^(.-)\nLine numbers[^\n]*\n(.*)$")
          if head then
            local items = {} for line in head:gmatch("[^\n]+") do if line:find("^%- ") then items[#items + 1] = line end end
            local function sec(name, text) local o = {} for line in text:gmatch("[^\n]+") do local s, x = line:match("^([+-])(.*)$") if s and x ~= "" then o[x] = (o[x] or 0) + (s == "+" and 1 or -1) end end for x, c in pairs(o) do if c == 0 then o[x] = nil end end received[#received + 1] = { name = name, net = o } end
            local first = #received + 1
            if diff:find("^By ") then for name, text in ("\n" .. diff):gsub("\nBy ([^\n]+):\n@@", "\0%1\1@@"):gmatch("%z([^\1]*)\1([^%z]*)") do sec(name, text) end
            else sec((items[1] or ""):match(", by (.*)$") or (items[2] or ""):match(", by (.*)$") or "?", diff) end
            lists[#lists + 1] = { first = first, last = #received, items = items }
            for at = first, #received do received[at].is_lost = e.how == "unseen" or head:find("lost text that was not saved", 1, true) ~= nil end
          end
        end
      end
    end end
    local split = #expected == #received
    if not m.loose and not opt.limit then
      local e2, r2 = {}, {}
      for _, s in ipairs(expected) do local d = net(s.old, s.new) local l = e2[#e2] if l and l.who == s.who then for x, c in pairs(d) do l.net[x] = (l.net[x] or 0) + c if l.net[x] == 0 then l.net[x] = nil end end else e2[#e2 + 1] = { who = s.who, net = d } end end
      for _, g in ipairs(received) do local l = r2[#r2] if l and l.name == g.name then for x, c in pairs(g.net) do l.net[x] = (l.net[x] or 0) + c if l.net[x] == 0 then l.net[x] = nil end end else r2[#r2 + 1] = { name = g.name, net = vim.deepcopy(g.net) } end end
      local e3 = {} for _, s in ipairs(e2) do if next(s.net) then local l = e3[#e3] if l and l.who == s.who then for x, c in pairs(s.net) do l.net[x] = (l.net[x] or 0) + c if l.net[x] == 0 then l.net[x] = nil end end else e3[#e3 + 1] = s end end end e2 = e3
      local r3 = {} for _, s in ipairs(r2) do if next(s.net) then local l = r3[#r3] if l and l.name == s.name then for x, c in pairs(s.net) do l.net[x] = (l.net[x] or 0) + c if l.net[x] == 0 then l.net[x] = nil end end else r3[#r3 + 1] = s end end end r2 = r3
      if #e2 ~= #r2 then wrong("expected", #e2, "steps, got", #r2) end
      for i, s in ipairs(e2) do local g = r2[i] if g then
        if g.name ~= label[s.who] then wrong("step", i, "author", g.name, "want", label[s.who]) end
        if not eq(g.net, s.net) then wrong("step", i, "holds", vim.inspect(g.net, { newline = " ", indent = "" }), "want", vim.inspect(s.net, { newline = " ", indent = "" })) end
      end end
      if split then listed = (listed or 0) + 1 for _, l in ipairs(lists) do
        local texts = {}
        for _, line in ipairs(l.items) do
          local lab, text, by = line:match("^%- (.-): (.*), by (.*)$")
          local key = lab and lab:match("^(%w+)")
          if lab and lab ~= "Top of the file" then
            texts[#texts + 1] = { key = key, text = text, by = by }
            for _, piece in ipairs(vim.split(text, "; ")) do
              local ok = false
              for i = l.first, l.last do local s = expected[i] if label[s.who] == by then local c = touches(s.old, s.new)[key] or {}
                ok = ok or piece:find("^added") and (c.added or c.title) or piece:find("^removed") and (c.removed or c.title) or piece:find("title was", 1, true) and c.title or (piece:find("TODO") or piece:find("DONE")) and c.state or piece == "text changed" and c.text or piece:find("^moved") or piece:find("^closed") or piece:find("order of", 1, true) end end
              if not ok then wrong("list says", line, "| piece", piece) end
            end
          end
        end
        for i = l.first, l.last do local s = expected[i] local all = touches(s.old, s.new)
          for key, c in pairs(all) do for kind in pairs(c) do if kind ~= "parent" then
            local function told(k2, k) for _, t in ipairs(texts) do if t.key == k and t.by == label[s.who] and (k2 == "added" and t.text:find("added") or k2 == "removed" and t.text:find("removed") or k2 == "title" and t.text:find("title was", 1, true) or k2 == "state" and (t.text:find("TODO") or t.text:find("DONE")) or k2 == "text" and t.text:find("text changed") or k2 == "moved" and t.text:find("moved")) then return true end end end
            local ok = told(kind, key) or c.title and told("added", key)
            local up = c.parent while not ok and (kind == "added" or kind == "removed") and up do ok = told(kind, up) up = all[up] and all[up].parent or nil end
            if not ok and kind == "moved" then ok = told("title", key) or true end
            if not ok then wrong("list misses", key, kind, "by", label[s.who]) end
          end end end
        end
      end end
    else
      loose_count = (loose_count or 0) + 1
      local sum = {} for _, g in ipairs(received) do for x, c in pairs(g.net) do sum[x] = (sum[x] or 0) + c end end
      local own, joint = {}, false
      for _, s in ipairs(m.steps) do if s.who == r then for x, c in pairs(net(s.old, s.new)) do own[x] = (own[x] or 0) + c end end end
      for _, g in ipairs(received) do if g.name:find(label[r], 1, true) then joint = true end end
      local want, nets = net(m.base, b.saved), {}
      for x in pairs(vim.tbl_extend("keep", {}, sum, want, own)) do
        local d = (want[x] or 0) - (sum[x] or 0)
        if d ~= (own[x] or 0) and not (joint and d == 0) and not own[x] and not (m.seen and m.seen[x]) then
          nets[#nets + 1] = ("net of %s is %d, want %d"):format(x, sum[x] or 0, want[x] or 0)
        end
      end
      if missed == 0 or not opt.limit then for _, line in ipairs(nets) do wrong(line) end end
    end
    if missed > 0 and not opt.limit then wrong("counts", missed, "changes that are not listed") end
    local groups = {}
    for _, s in ipairs(m.steps) do
      local id = opt.limit and 0 or s.group or 0
      s.group, groups[id] = id, groups[id] or {}
      groups[id][s.who] = true
    end
    for _, g in ipairs(received) do
      local rest, named, all, only_lost, some = g.name, {}, {}, true, false
      if rest:find(UNK, 1, true) then named.unknown, rest = true, rest:gsub(UNK, "") end
      if rest:find("the user", 1, true) then named.user = true end
      for i = 1, 4 do if rest:find(label[i], 1, true) then named[i] = true end end
      for x, c in pairs(g.net) do
        local ok, found = false, false
        for _, s in ipairs(m.steps) do
          local d = net(s.old, s.new)[x]
          if d and (d > 0) == (c > 0) then
            found, only_lost = true, only_lost and s.is_lost == true
            for name in pairs(groups[s.group]) do all[name] = true end
            ok = ok or named[s.who] or s.who == "user" and named.unknown and groups[s.group].unknown
          end
        end
        some = some or found
        local is_repeated = m.loose and not found and m.seen and m.seen[x] and (m.seen[x] > 0) == (c > 0)
        if not ok and not is_repeated then wrong("author of", x, c, "is not", g.name) end
        if not b.ever[x] and not (m.seen and m.seen[x]) and not vim.tbl_contains(m.base, x) then wrong("was never saved:", x) end
      end
      if some then
        for name in pairs(named) do if not all[name] then wrong("names", label[name], "in", g.name) end end
      end
      g.only_lost = some and only_lost
    end
    for _, each in ipairs(lists) do
      local first = received[each.first]
      local all_lost = first and vim.iter(vim.list_slice(received, each.first, each.last)):all(function(g) return g.only_lost end)
      if all_lost and not first.is_lost then wrong("lost text is told as saved") end
    end
  end end end
  _G.checked = (_G.checked or 0) + 1
  if #bad > 0 then
    if opt.full then for i = 1, 3 do for _, e in ipairs(sent) do if e.session == who[i] then log[#log + 1] = "== S" .. i .. " " .. tostring(e.how) .. "\n" .. e.text end end end log[#log + 1] = vim.inspect(notices) end
    return "seed " .. seed .. "\n" .. table.concat(log, "\n") .. "\n** " .. table.concat(bad, "\n** ")
  end
end
]=])
local function check(name, from, to, options)
  T.test(name, function()
    child.lua("_G.answers = {}")
    local wanted = tonumber(vim.env.TO)
    for seed = wanted and tonumber(vim.env.FROM or 1) or from, wanted or to do
      if vim.env.ALL then io.stderr:write(seed .. " ") end
      local problem = child.lua("return model(...) or ''", seed, options)
      if problem ~= "" then
        if not vim.env.ALL then error(problem, 0) end
        io.stdout:write(problem .. "\n")
      end
    end
  end)
end

check("each reader hears each saved step of the others once, with its author", 1, 30, { steps = 12, books = 2, late = true })
check("the same while programs write files whose buffer is old or has unsaved text", 1001, 1030, { steps = 12, books = 2, late = true, behind = true })
check("the same with failed notices, tools that write in the buffer, copies and reloads without events", 2001, 2040,
  { steps = 14, books = 2, late = true, behind = true, more = true })
check("the same while sessions read, ask and follow when the buffer is behind the file", 4001, 4060,
  { steps = 16, books = 1, late = true, behind = true, often = 0.6 })
check("a short list of steps loses no change without a count", 3001, 3045, { steps = 24, books = 1, late = true, behind = true, more = true, limit = 4, often = 0.5 })

child.stop()
