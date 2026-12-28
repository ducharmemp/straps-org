local M = {}

local ANYWHERE = {
  c = { "capture", "write a new note or task" }, C = { "capture_last", "go to the last captured note" }, f = { "find", "find a heading" },
  F = { "find_tag", "find a tag" }, Y = { "store_link", "keep a link to this place" }, wj = { "clock_go", "go to the running clock" },
  ml = { "agents", "all agents" }, wl = { "clock_again", "start the clock on the last heading again" },
  wo = { "clock_out", "stop the clock" }, wq = { "clock_cancel", "drop the running clock" },
  wr = { "go_reminded", "go to the heading of the last reminder" }, md = { "scheduled_task", "ask about the scheduled task that is due" },
}

local OTHER = "straps-org: orgmode.nvim is loaded too, and both plugins act on Org files. Remove orgmode.nvim, then restart Neovim."
local LATE = "call require('straps-org').setup() at startup, then restart Neovim"
local EARLY = "set Straps up before straps-org, then restart Neovim"
local USED = "straps-org was set up already, so these options have no effect"
local is_ready, refusal, came_first, has_warned = false, nil, false, false

local function say_once(text) pcall(require("straps-org.messages").show_once, text) end

local function warn_unguarded()
  if has_warned then return end
  has_warned = true
  local repair = not require("straps-org.sessions").setup() and "update straps" or refusal and "setup() failed, fix it"
    or came_first and "set up Straps first" or "call setup() at startup"
  say_once(("straps-org: TOOLS/BUDGET are off: %s, restart"):format(repair))
end

function M.other_plugin()
  if package.loaded["orgmode"] then return "loaded" end
  return #vim.api.nvim_get_runtime_file("lua/orgmode/init.lua", false) > 0 and "installed" or nil
end

function M.name_other_plugin()
  if package.loaded["orgmode"] then say_once(OTHER) end
end

local function set_keys()
  local mappings = require("straps-org.mappings")
  local prefix = require("straps-org.config").options().prefix
  mappings.start_global()
  mappings.set_global("n", prefix .. "a", function() require("straps-org.agenda").choose() end, "agenda and searches")
  mappings.set_global("x", prefix .. "c", function() require("straps-org.capture").selected() end, "write a note about the selection")
  for key, each in pairs(ANYWHERE) do
    mappings.set_global("n", prefix .. key, function() require("straps-org.actions").run_anywhere(each[1]) end, each[2])
  end
  if package.loaded["straps-org.keys"] then require("straps-org.keys").renew() end
  mappings.tell_left_out()
end

local function set_up_reminders()
  if require("straps-org.config").options().remind.active or package.loaded["straps-org.remind"] then require("straps-org.remind").setup() end
end

local function switch_on()
  if not vim.g.straps_org_disabled then return end
  vim.g.straps_org_disabled = nil
  vim.cmd.runtime("plugin/straps-org.lua")
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "org" then
      vim.api.nvim_buf_call(buf, function() vim.cmd.runtime("ftplugin/org.lua") end)
    end
  end
end

local function set_up(opts)
  require("straps-org.config").setup(opts)
  require("straps-org.look").setup()
  require("straps-org.save").setup()
  set_up_reminders()
  require("straps-org.schedule").setup()
  local sessions = require("straps-org.sessions")
  local has_straps = sessions.setup()
  came_first = came_first or not pcall(require, "straps.registry")
  if has_straps then require("straps-org.tool_list").setup() end
  require("straps-org.mend").setup()
  require("straps-org.motion").setup()
  set_keys()
  M.name_other_plugin()
  is_ready, refusal = true, nil
  if has_straps and not sessions.set_guard() then warn_unguarded() end
  switch_on()
end

function M.setup(opts)
  local ok, problem = pcall(set_up, opts)
  if ok then return end
  refusal = tostring(problem)
  error(problem, 0)
end

function M.is_ready() return is_ready end
function M.refused() return refusal end

local function refused_setup() return "require('straps-org').setup() failed: " .. refusal end

function M.guard_sessions()
  if vim.g.straps_org_disabled or not pcall(require, "straps.registry") then return false end
  if require("straps-org.sessions").set_guard() then return true end
  warn_unguarded()
  return true
end

local function connected(sessions)
  if sessions.guard_ready() then return true end
  if require("straps.registry").guards_frozen() then return nil, came_first and EARLY or LATE end
  local done, reason = require("straps-org.tool_list").setup()
  if not done then return nil, reason end
  return sessions.set_guard() or nil, "straps-org could not register its guard"
end

function M.ensure(opts)
  if not is_ready and refusal then return nil, refused_setup() end
  if not is_ready and vim.g.straps_org_disabled then return nil, LATE end
  local sessions = require("straps-org.sessions")
  local available, missing = sessions.available()
  if not available then return nil, "update straps; straps-org needs " .. table.concat(missing, ", ") end
  if not is_ready and require("straps.registry").guards_frozen() and not sessions.guard_ready() then return nil, LATE end
  local was_ready = is_ready
  if not was_ready then
    local ok, problem = pcall(set_up, opts)
    if not ok then return nil, tostring(problem) end
  end
  local ok, done, reason = pcall(connected, sessions)
  if not (ok and done) then return nil, tostring(ok and reason or done) end
  sessions.setup()
  return true, was_ready and next(opts or {}) and USED or nil
end

return M
