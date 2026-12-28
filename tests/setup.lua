local T = ...
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))), "straps")
local children = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua")

local PREPARE = [==[
local straps, with_straps = ...
_G.folder = vim.fn.tempname()
vim.env.HOME, vim.env.XDG_RUNTIME_DIR = folder .. "/home", folder .. "/run"
for _, each in ipairs({ "/home", "/run", "/org", "/books", "/sessions" }) do vim.fn.mkdir(folder .. each, "p", 448) end
assert(not vim.fn.stdpath("data"):find("/.local/share", 1, true))
_G.once = {}
vim.notify_once = function(text) if not vim.list_contains(once, text) then table.insert(once, text) end end
function _G.add_straps() vim.opt.runtimepath:prepend(straps) end
function _G.start_straps()
  require("straps").setup({ session_dir = folder .. "/sessions" })
  _G.registry = require("straps.registry")
end
function _G.own() return { files = { folder .. "/org" }, notes = folder .. "/org/own.org", notebooks = folder .. "/books", prefix = "<Leader>z" } end
function _G.mapped(lhs) return vim.fn.maparg(lhs, "n") ~= "" or vim.fn.maparg(lhs, "n", false, true).callback ~= nil end
function _G.state_of(result)
  local kept = require("straps-org.config").options()
  local names = {}
  for _, name in ipairs({ "hook.on_run_start.straps_org", "hook.on_turn_start.straps_org", "tool.org_read" }) do
    if registry and registry.get(name) then names[#names + 1] = name end
  end
  local ok, events = pcall(vim.api.nvim_get_autocmds, { group = "StrapsOrgSessions" })
  return { result = result, guard = require("straps-org.sessions").guard_ready(), names = #names, events = ok and #events or 0,
    own = kept.prefix == "<Leader>z", keys = { mapped("<Leader>oa"), mapped("<Leader>za") } }
end
_G.org = require("straps-org")
if with_straps then add_straps() start_straps() end
]==]

local function with_child(name, with_straps, body)
  T.test(name, function()
    local child = children.start(80, 20)
    local ok, err = xpcall(function()
      child.lua(PREPARE, straps, with_straps)
      body(child)
    end, debug.traceback)
    child.stop()
    if not ok then error(err, 0) end
  end)
end

local READY = { guard = true, names = 3, events = 4 }

local function is_ready(state, own)
  T.eq(READY, { guard = state.guard, names = state.names, events = state.events })
  T.eq({ own, { not own, own } }, { state.own, state.keys })
end

with_child("ensure sets the plugin up once and keeps what the user has set", true, function(child)
  local out = child.lua([=[
    local first = { org.is_ready() }
    first[2] = state_of({ org.ensure() })
    first[3] = state_of({ org.ensure() })
    first[4] = state_of({ org.ensure({ prefix = "<Leader>x" }) })
    first[5] = mapped("<Leader>xa")
    org.setup(own())
    first[6] = state_of({ org.ensure({}) })
    return first
  ]=])
  T.eq(false, out[1])
  for index = 2, 4 do is_ready(out[index], false) end
  T.eq({ { true }, { true }, { true, "straps-org was set up already, so these options have no effect" }, false, { true } },
    { out[2].result, out[3].result, out[4].result, out[5], out[6].result })
  is_ready(out[6], true)
end)

with_child("a refused second setup changes nothing, and a key that the user replaced stays", true, function(child)
  local out = child.lua([=[
    org.setup()
    vim.keymap.set("n", "<Leader>of", "ihello<Esc>")
    local out = { pcall(org.setup, { nonsense = true }) }
    out[2] = state_of()
    org.setup(own())
    out[3] = state_of()
    out[4] = { vim.fn.maparg("<Leader>of", "n"), mapped("<Leader>oc") }
    return out
  ]=])
  T.eq(false, out[1])
  is_ready(out[2], false)
  is_ready(out[3], true)
  T.eq({ "ihello<Esc>", false }, out[4])
end)

with_child("ensure refuses when the guards are frozen, and nothing is set up", true, function(child)
  local out = child.lua([=[
    registry.freeze_guards()
    local out = state_of({ org.ensure() })
    out.result[1] = out.result[1] == nil
    out.is_ready, out.tool = org.is_ready(), registry.get("tool.org_open") ~= nil
    return out
  ]=])
  T.eq({ true, "call require('straps-org').setup() at startup, then restart Neovim" }, out.result)
  T.eq({ false, false, 0, false, { false, false } }, { out.is_ready, out.guard, out.names, out.tool, out.keys })
end)

for _, is_frozen in ipairs({ false, true }) do
  with_child("a setup before Straps can be loaded is " .. (is_frozen and "refused after the guards froze" or "completed by ensure"), false, function(child)
    local out = child.lua([=[
      local is_frozen = ...
      org.setup(own())
      local before = { org.is_ready(), org.ensure() == nil, (select(2, org.ensure())) }
      add_straps()
      start_straps()
      if is_frozen then registry.freeze_guards() end
      local result = { org.ensure({ prefix = "<Leader>x" }) }
      result[1] = result[1] or false
      return { before, state_of(result) }
    ]=], is_frozen)
    T.eq({ true, true }, { out[1][1], out[1][2] })
    assert(vim.startswith(out[1][3], "update straps; straps-org needs "), out[1][3])
    if is_frozen then
      T.eq({ false, "set Straps up before straps-org, then restart Neovim" }, out[2].result)
      T.eq(false, out[2].guard)
    else
      T.eq({ true, "straps-org was set up already, so these options have no effect" }, out[2].result)
      is_ready(out[2], true)
    end
  end)
end

with_child("an error in each step of setup leaves no guard, and the next setup is complete", true, function(child)
  local out = child.lua([=[
    local out = {}
    for _, step in ipairs({ "look", "save", "sessions", "tool_list", "mappings", "remind" }) do
      local module, name = require("straps-org." .. step), step == "mappings" and "set_global" or "setup"
      local usual = module[name]
      module[name] = function() error("broken " .. step, 0) end
      local result = { org.ensure() }
      module[name] = usual
      out[#out + 1] = { step, result[1] == nil, result[2], require("straps-org.sessions").guard_ready(), org.is_ready() }
    end
    out.last = state_of({ org.ensure(own()) })
    return { steps = vim.list_slice(out), last = out.last }
  ]=])
  T.eq(6, #out.steps)
  for _, step in ipairs(out.steps) do T.eq({ step[1], true, "broken " .. step[1], false, false }, step) end
  T.eq({ true }, out.last.result)
  is_ready(out.last, true)
end)

with_child("hooks that went missing come back with ensure", true, function(child)
  local out = child.lua([=[
    org.setup()
    registry.remove("hook.on_run_start.straps_org", { scope = "global" })
    registry.remove("hook.on_turn_start.straps_org", { scope = "global" })
    local before = state_of().names
    return { before, state_of({ org.ensure() }) }
  ]=])
  T.eq(1, out[1])
  is_ready(out[2], false)
end)

with_child("orgmode.nvim beside this plugin gives one message", true, function(child)
  local out = child.lua([=[
    local out = { org.other_plugin() == nil }
    org.setup()
    out[2] = #once
    vim.fn.mkdir(folder .. "/other/lua/orgmode", "p")
    vim.fn.writefile({ "return {}" }, folder .. "/other/lua/orgmode/init.lua")
    vim.opt.runtimepath:append(folder .. "/other")
    out[3] = org.other_plugin()
    org.setup()
    out[4] = #once
    require("orgmode")
    out[5] = org.other_plugin()
    vim.cmd("filetype plugin on")
    vim.cmd("edit " .. folder .. "/org/a.org")
    vim.bo.filetype = "org"
    out[6] = vim.deepcopy(once)
    org.setup()
    out[7] = #once
    return out
  ]=])
  T.eq({ true, 0, "installed", 0, "loaded" }, vim.list_slice(out, 1, 5))
  T.eq({ { "straps-org: orgmode.nvim is loaded too, and both plugins act on Org files. Remove orgmode.nvim, then restart Neovim." }, 1 },
    { out[6], out[7] })
end)

local HELD = [=[
function _G.is_held(text, ready)
  if not registry then add_straps() start_straps() end
  local sessions = require("straps-org.sessions")
  local session = assert(sessions.create({ cwd = vim.fn.getcwd() }))
  local lines, limits = vim.split(text, "\n"), require("straps-org.limits")
  local outline = require("straps-org.parse").outline(lines, require("straps-org.config").for_lines(lines, folder .. "/org/a.org"))
  limits.set(session, limits.read(outline, outline.headings[1]))
  registry.set_active_scope(session)
  _G.ran = {}
  for _, each in ipairs({ { "bash", "exec" }, { "look", "read" } }) do
    registry.define({ name = "tool.t_" .. each[1], kind = "tool", capability = each[2], input_schema = { type = "object" },
      source = "return function() _G.ran[#_G.ran + 1] = '" .. each[1] .. "' return 'ran' end" }, { scope = session })
  end
  local first = { pcall(registry.call, "tool.t_bash", {}, { bufnr = session }) }
  pcall(registry.call, "tool.t_look", {}, { bufnr = session })
  local said = {}
  vim.notify = function(message) said[#said + 1] = message end
  sessions.check_run({ bufnr = session })
  local before = #said
  limits.spend(session, 5)
  sessions.check_run({ bufnr = session })
  registry.set_active_scope(nil)
  return { sessions.guard_ready(), ran, first[1] == false and tostring(first[2]):find("the heading allows", 1, true) ~= nil,
    before, table.concat(said, "\n"):find("the budget of 5 tokens is used up", 1, true) ~= nil }
end
]=]

local ORDERS = {
  { "nobody calls setup", "" },
  { "vim.g.straps_org_disabled is set", "vim.g.straps_org_disabled = true" },
  { "setup comes before Straps", "org.setup() add_straps() start_straps()" },
  { "setup comes before Straps, and ensure after it", "org.setup() add_straps() start_straps() org.ensure()" },
  { "setup comes after Straps", "add_straps() start_straps() org.setup()" },
  { "only ensure is called", "add_straps() start_straps() org.ensure()" },
  { "setup is called twice", "add_straps() start_straps() org.setup() org.setup(own())" },
  { "setup is refused", "add_straps() start_straps() pcall(org.setup, { nonsense = true }) org.ensure()" },
}

for _, order in ipairs(ORDERS) do
  with_child("a heading with TOOLS holds when " .. order[1], false, function(child)
    child.lua(HELD)
    local out = child.lua(order[2] .. '\nreturn is_held("* A\\n:PROPERTIES:\\n:TOOLS: read\\n:BUDGET: 5\\n:END:")')
    T.eq({ true, { "look" }, true, 0, true }, out)
  end)
end

local HEALTH = [=[
function _G.health_text()
  vim.cmd("silent checkhealth straps-org")
  local text = ""
  vim.wait(5000, function()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.bo[buf].filetype == "checkhealth" then text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n") end
    end
    return text:find("straps-org: setup", 1, true) ~= nil
  end)
  return text
end
]=]

local FOREIGN = HEALTH .. [=[
vim.g.mapleader = " "
_G.notes = {}
vim.notify_once = function(text) if not vim.list_contains(notes, text) then table.insert(notes, text) end end
function _G.press_kind(lhs, buf, mode)
  local found = buf and vim.fn.maparg(lhs, mode or "n", false, true) or nil
  if not buf then
    for _, each in ipairs(vim.api.nvim_get_keymap(mode or "n")) do
      if each.lhsraw == vim.api.nvim_replace_termcodes(lhs, true, true, true) then found = each end
    end
  end
  if not found or not next(found) then return "none" end
  return found.callback == mine and "mine" or found.rhs == "ihello" and "mine" or "org"
end
function _G.mine() end
]=]

with_child("a mapping of the user stays, one message names it, and health lists it", true, function(child)
  local out = child.lua(FOREIGN .. [=[
    vim.keymap.set("n", "<leader>oa", mine, { desc = "Org: my own" })
    vim.keymap.set("n", "<leader>of", "ihello")
    vim.keymap.set("v", "<leader>oc", "ihello")
    org.setup()
    local out = { { press_kind("<leader>oa"), press_kind("<leader>of"), press_kind("<leader>oc", nil, "x"), press_kind("<leader>oc") } }
    vim.keymap.set("n", "<leader>oc", mine)
    vim.keymap.set("n", "<leader>oC", "ihello")
    out[2] = #notes
    org.setup()
    out[3] = { press_kind("<leader>oa"), press_kind("<leader>of"), press_kind("<leader>oc"), press_kind("<leader>oC"), press_kind("<leader>oF") }
    out[4] = notes
    out[5] = health_text():match("mapping already, which stays: ([^\n]*)")
    org.setup({ prefix = "<Leader>z" })
    out[6] = { require("straps-org.mappings").left_out(), press_kind("<leader>za"), press_kind("<leader>oa"), press_kind("<leader>oF") }
    return out
  ]=])
  T.eq({ "mine", "mine", "mine", "org" }, out[1])
  T.eq(1, out[2])
  T.eq({ "mine", "mine", "mine", "mine", "org" }, out[3])
  T.eq(2, #out[4])
  T.eq("straps-org: these keys had a mapping already, which stays: <Leader>oa (normal mode), <Leader>of (normal mode), <Leader>oc (visual mode). "
    .. "Set another prefix with require('straps-org').setup(), or use :Org.", out[4][1])
  T.eq("<Leader>oC (normal mode), <Leader>oa (normal mode), <Leader>oc (normal mode), <Leader>of (normal mode), <Leader>oc (visual mode)", out[5])
  T.eq({ {}, "org", "mine", "none" }, out[6])
end)

with_child("an Org buffer keeps the user's mappings and gets the new prefix with a second setup", true, function(child)
  local out = child.lua(FOREIGN .. [=[
    vim.keymap.set("n", "<leader>oa", mine)
    vim.keymap.set("n", "<leader>x", mine)
    vim.api.nvim_create_autocmd("BufReadPre", { callback = function(event)
      vim.keymap.set("n", "t", mine, { buffer = event.buf })
      vim.keymap.set("n", "<leader>z", "ihello", { buffer = event.buf })
    end })
    vim.cmd("filetype plugin on")
    org.setup()
    vim.fn.writefile({ "* A" }, folder .. "/org/a.org")
    vim.cmd("edit " .. folder .. "/org/a.org")
    local function menu(lhs) return { press_kind(lhs, true), vim.fn.maparg(lhs, "n", false, true).nowait or 0 } end
    local out = { { press_kind("t", true), press_kind("T", true), press_kind("<leader>oa", true) }, menu("<leader>o") }
    org.setup({ prefix = "<Leader>k" })
    out[3] = { menu("<leader>o"), menu("<leader>k"), press_kind("t", true), press_kind("T", true) }
    org.setup({ prefix = "<Leader>z" })
    out[4] = { menu("<leader>k"), menu("<leader>z"), press_kind("<leader>zil", true, "x"), press_kind("<leader>oil", true, "x") }
    org.setup({ prefix = "<Leader>x" })
    out[5] = press_kind("<leader>x", true)
    require("straps-org.view").detach(0)
    out[6] = { press_kind("t", true), press_kind("T", true), press_kind("<leader>z", true) }
    org.setup({ prefix = "<Leader>q" })
    out[7] = press_kind("<leader>q", true)
    return out
  ]=])
  T.eq({ { "mine", "org", "mine" }, { "org", 0 } }, { out[1], out[2] })
  T.eq({ { "none", 0 }, { "org", 1 }, "mine", "org" }, out[3])
  T.eq({ { "none", 0 }, { "mine", 0 }, "org", "none" }, out[4])
  T.eq({ "mine", { "mine", "none", "mine" }, "none" }, { out[5], out[6], out[7] })
end)

with_child("a setup that comes too late says so once", true, function(child)
  local out = child.lua([=[
    registry.freeze_guards()
    org.setup() org.setup()
    return { once, org.is_ready() }
  ]=])
  T.eq({ { "straps-org: TOOLS/BUDGET are off: call setup() at startup, restart" }, true }, out)
end)

with_child("vim.g.straps_org_disabled leaves Org files alone until setup is called", true, function(child)
  local out = child.lua(HEALTH .. [=[
    vim.g.straps_org_disabled = true
    package.loaded.orgmode = {}
    vim.cmd("filetype plugin on")
    pcall(vim.api.nvim_del_user_command, "Org")
    vim.cmd("runtime! plugin/straps-org.lua")
    vim.cmd("edit " .. folder .. "/org/a.org")
    local function state() return { vim.fn.exists(":Org"), #vim.api.nvim_buf_get_keymap(0, "n") > 0, mapped("<Leader>oa"), #once, vim.bo.filetype } end
    local out = { state(), { org.ensure() == nil, (select(2, org.ensure())) }, org.is_ready() }
    out[4] = health_text():find("straps_org_disabled is set", 1, true) ~= nil
    vim.cmd("buffer " .. vim.fn.bufnr(folder .. "/org/a.org"))
    package.loaded.orgmode = nil
    org.setup()
    out[5] = state()
    return out
  ]=])
  T.eq({ { 0, false, false, 0, "org" }, { true, "call require('straps-org').setup() at startup, then restart Neovim" }, false, true, { 2, true, true, 0, "org" } }, out)
end)

with_child("ensure names the error of a refused setup and sets no defaults", true, function(child)
  local out = child.lua([=[
    local _, problem = pcall(org.setup, { nonsense = true })
    local out = { problem, { org.ensure() == nil, (select(2, org.ensure())) }, org.is_ready(), mapped("<Leader>oa") }
    org.setup(own())
    out[5] = state_of({ org.ensure() })
    return out
  ]=])
  T.eq({ { true, "require('straps-org').setup() failed: " .. out[1] }, false, false }, { out[2], out[3], out[4] })
  is_ready(out[5], true)
end)

with_child("a vim.notify that fails stops neither the setup nor the guard", true, function(child)
  local out = child.lua([=[
    package.loaded.orgmode = {}
    vim.keymap.set("n", "<Leader>of", "ihello")
    vim.notify_once = function() error("no window") end
    return state_of({ org.ensure() })
  ]=])
  T.eq({ true }, out.result)
  is_ready(out, false)
end)

with_child("the setup loads only what the start needs", true, function(child)
  T.eq({}, child.lua([=[
    org.ensure()
    local out = {}
    for _, name in ipairs({ "agenda", "actions", "agents", "capture", "clock", "draw", "export", "index", "limits", "parse", "query", "server", "share", "tools", "view" }) do
      if package.loaded["straps-org." .. name] then out[#out + 1] = name end
    end
    return out
  ]=]))
end)

local SESSION = [=[
function _G.outcome(session)
  session = session or vim.api.nvim_get_current_buf()
  _G.ran = {}
  registry.define({ name = "tool.t_bash", kind = "tool", capability = "exec", input_schema = { type = "object" },
    source = "return function() _G.ran[#_G.ran + 1] = 'bash' return 'ran' end" }, { scope = "global" })
  registry.define({ name = "fn.provider", kind = "fn", source = "return function() _G.asked_provider = true return { stop_reason = 'end_turn', content = {} } end" },
    { scope = "global" })
  local state = require("straps.state")
  local old = state.new_session({ straps_org_id = "abc" })
  vim.api.nvim_buf_set_lines(old, 0, -1, false, { "%%[straps:system]%%", "", "This session works on the Org heading with the ID abc.", "", "%%[straps:user]%%", "go on", "" })
  _G.said = {}
  vim.notify = function(text) said[#said + 1] = text end
  require("straps.loop").start(old)
  vim.wait(1000, function() return #said > 0 or asked_provider end, 5)
  return { require("straps-org.sessions").guard_ready(), asked_provider or false, table.concat(said, "\n"):find("does not know its limits", 1, true) ~= nil, once }
end
]=]

for _, case in ipairs({
  { "the plugin file is loaded after Straps", "add_straps() start_straps() vim.cmd('runtime! plugin/straps-org.lua') registry.freeze_guards()", true },
  { "Straps is set up between the plugin file and the end of the start",
    "add_straps() start_straps() vim.cmd('doautocmd VimEnter') registry.freeze_guards()", true },
  { "a saved session is the first thing that uses Straps",
    "add_straps() start_straps() vim.cmd('enew') vim.bo.filetype = 'straps' registry.freeze_guards()", true },
  { "the guard comes too late", "add_straps() start_straps() registry.freeze_guards()", false },
  { "the plugin file is loaded too late", "add_straps() start_straps() registry.freeze_guards() vim.cmd('runtime! plugin/straps-org.lua')", false },
}) do
  with_child("without a setup a session of a heading asks for its limits when " .. case[1], false, function(child)
    child.lua(SESSION)
    local late = { "straps-org: TOOLS/BUDGET are off: call setup() at startup, restart" }
    T.eq({ case[3], false, true, case[3] and {} or late }, child.lua(case[2] .. "\nreturn outcome()"))
  end)
end

with_child("a guard that was there before the guards froze lets ensure go on without a message", true, function(child)
  local out = child.lua([=[
    local sessions = require("straps-org.sessions")
    local out = { sessions.set_guard() }
    registry.freeze_guards()
    org.guard_sessions()
    out[2], out[3] = #once, state_of({ org.ensure() })
    return out
  ]=])
  T.eq({ true, 0 }, { out[1], out[2] })
  is_ready(out[3], false)
end)

with_child("a plugin file that was loaded before vim.g.straps_org_disabled was set registers nothing", false, function(child)
  T.eq({ false, 0 }, child.lua([=[
    vim.g.straps_org_disabled = true
    add_straps() start_straps()
    vim.cmd("doautocmd VimEnter")
    vim.cmd("enew")
    vim.bo.filetype = "straps"
    return { registry.get("hook.on_run_start.straps_org") ~= nil or require("straps-org.sessions").guard_ready(), #once }
  ]=]))
end)

local LOAD = " vim.cmd('runtime! plugin/straps-org.lua') "
local OPEN = " vim.cmd('enew') vim.bo.filetype = 'straps' "
local STARTED = "add_straps() start_straps() "
local FROZEN = STARTED .. "registry.freeze_guards() "

for _, case in ipairs({
  { "setup comes after the session", FROZEN .. LOAD .. "org.setup() org.setup()", "call setup() at startup" },
  { "setup comes after the session and ends vim.g.straps_org_disabled", "vim.g.straps_org_disabled = true " .. FROZEN .. LOAD .. "org.setup()" .. OPEN,
    "call setup() at startup" },
  { "a failed setup is repaired after the session", FROZEN .. "pcall(org.setup, { nonsense = true })" .. LOAD .. "org.setup()" .. OPEN, "setup() failed, fix it" },
  { "setup came before Straps", "org.setup() " .. FROZEN .. LOAD .. OPEN .. "org.setup()", "set up Straps first" },
  { "Straps has no guards_frozen", STARTED .. "registry.guards_frozen = nil" .. LOAD .. OPEN .. "org.setup()", "update straps" },
}) do
  with_child("one message on one line names the repair when " .. case[1], false, function(child)
    local out = child.lua([=[
      vim.o.laststatus, vim.o.showcmd, vim.o.ruler = 2, true, true
      vim.notify_once = function(text)
        table.insert(once, text)
        vim.schedule(function() vim.api.nvim_echo({ { text, "WarningMsg" } }, true, {}) end)
      end
    ]=] .. case[2] .. "\nreturn { once, #vim.api.nvim_get_autocmds({ group = 'StrapsOrgGuard' }) > 0, org.is_ready() }")
    T.eq({ { "straps-org: TOOLS/BUDGET are off: " .. case[3] .. ", restart" }, true }, { out[1], out[2] })
    vim.wait(100)
    T.eq({ blocking = false, mode = "n" }, vim.rpcrequest(child.channel, "nvim_get_mode"))
    T.eq(true, child.lua("return vim.o.columns == 80 and vim.api.nvim_exec2('messages', { output = true }).output:find('TOOLS/BUDGET', 1, true) ~= nil"))
  end)
end
