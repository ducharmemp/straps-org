local config = require("straps-org.config")
local messages = require("straps-org.messages")
local paths = require("straps-org.paths")

local M = {}
local api, fn = vim.api, vim.fn
local HEADING = "Notes from anywhere"
local PLAIN = { next_exercise = { "][", "/^[*] <CR>" }, next_heading = { "]]", "/^[*]<CR>" },
  previous_heading = { "[[", "?^[*]<CR>" } }
local OWNERS = { "agenda", "capture", "columnview" }
local OWN = { done = { "t", "next_state" }, edit = { "i", "edit_cell" }, change = { "cc", "edit_cell", "<C-o>D" } }

function M.path() return vim.fs.joinpath(fn.stdpath("state"), "straps-org", "tutorial", "tutorial.org") end

function M.file() return paths.resolve(M.path()) end

function M.holds(path)
  local own = M.file()
  return path ~= nil and own ~= nil and paths.resolve(path) == own
end

local function file_of(buf)
  for _, name in ipairs(OWNERS) do
    local owner = package.loaded["straps-org." .. name]
    local path = owner and owner.file_of(buf)
    if path then return path end
  end
  return api.nvim_buf_get_name(buf)
end

function M.is_here()
  local win = api.nvim_get_current_win()
  local buf = api.nvim_win_get_buf(win)
  local path = file_of(buf)
  if path == "" and api.nvim_win_get_config(win).relative ~= "" then
    local below = fn.win_getid(fn.winnr("#"))
    path = below ~= 0 and file_of(api.nvim_win_get_buf(below)) or path
  end
  return M.holds(path)
end

function M.parts(parts)
  return vim.tbl_map(function(part)
    return part.type == "agents" and part or vim.tbl_extend("force", part, { files = { { path = M.path() } } })
  end, vim.deepcopy(parts))
end

function M.templates()
  return { t = { about = "task for the tutorial", template = "* TODO %?", file = M.path(), heading = HEADING } }
end

local function mapping(lhs) return fn.maparg(lhs, "n", false, true) end
local function is_ours(found) return found.desc ~= nil and vim.startswith(found.desc, "Org: ") end
local function written(lhs) return (fn.keytrans(api.nvim_replace_termcodes(lhs, true, true, true)):gsub("<Bslash>", "\\")) end

local function action_key(name)
  local prefix, key = config.options().prefix, require("straps-org.actions").by_name[name].keys[1]
  local longer = mapping(prefix .. key)
  if is_ours(mapping(prefix)) and (not next(longer) or is_ours(longer)) then return written(prefix .. key) end
  return (":Org %s<CR>"):format(name)
end

local function leader_note()
  local name = "agent_allow"
  local shown = config.options().prefix .. require("straps-org.actions").by_name[name].keys[1]
  if not shown:lower():find("leader>", 1, true) or action_key(name):find("^:") then return "" end
  return ("\n   (the request shows ~%s~, the same key)"):format(shown)
end

local function shown(name)
  if name == "leader_note" then return leader_note() end
  local plain, own = PLAIN[name], OWN[name]
  if name == "today" then
    local today = require("straps-org.calendar").today()
    return require("straps-org.date").format(vim.tbl_extend("force", today, { active = true }))
  end
  if name == "prefix" then return is_ours(mapping(config.options().prefix)) and written(config.options().prefix) or ":Org<CR>" end
  if plain then return is_ours(mapping(plain[1])) and plain[1] or plain[2] end
  if own then return is_ours(mapping(own[1])) and own[1] or action_key(own[2]) .. (own[3] or "") end
  return action_key(name)
end

function M.lines() return vim.split((require("straps-org.tutorial_text"):gsub("{([%l_]+)}", shown)), "\n", { plain = true }) end

local function warn(text) messages.answer("Org: " .. text) end

local function fill(buf, is_new)
  local levels = vim.bo[buf].undolevels
  if is_new then vim.bo[buf].undolevels = -1 end
  api.nvim_buf_set_lines(buf, 0, -1, false, M.lines())
  vim.bo[buf].undolevels = levels
  vim.cmd("silent! normal! zR")
  api.nvim_win_set_cursor(0, { 1, 0 })
  local ok, err = pcall(vim.cmd, "silent write!")
  if not ok then warn("the copy of the tutorial was not saved: " .. tostring(err):gsub("^.-(E%d+:)", "%1")) end
end

local function can_write(path)
  if vim.uv.fs_stat(path) then return vim.uv.fs_access(path, "W") == true end
  return vim.uv.fs_access(vim.fs.dirname(path), "W") == true
end

local function busy(path)
  local at_work = vim.iter(require("straps-org.records").all()):find(function(record) return record.file == path and record.is_busy end)
  local plan = require("straps-org.plan").status()
  if plan and plan.path == path then return ("a plan runs in the tutorial. %s there ends it"):format(action_key("agent_plan_end")) end
  return at_work and ("an agent works in the tutorial. %s at its heading stops it"):format(action_key("agent_stop")) or nil
end

local function refusal()
  if vim.bo.readonly or not vim.bo.modifiable then return "the copy of the tutorial is read-only, so nothing was replaced" end
  return busy(M.file())
end

function M.open()
  local path, jump = M.path(), require("straps-org.jump")
  pcall(fn.mkdir, vim.fs.dirname(path), "p")
  local is_new = vim.uv.fs_stat(path) == nil and jump.buffer_of(M.file()) == nil
  local choice = is_new and 2 or fn.confirm("Org: there is a copy of the tutorial already.", "&Continue it\n&Start again", 1)
  if choice == 2 and not can_write(path) then return warn(path .. " cannot be written, so nothing was replaced") end
  if choice == 0 or not jump.open(path) or not M.holds(api.nvim_buf_get_name(0)) then return end
  if vim.bo.filetype ~= "org" then vim.bo.filetype = "org" end
  if choice == 1 then return end
  local problem = refusal()
  if problem then return warn(problem) end
  fill(0, is_new)
end

return M
