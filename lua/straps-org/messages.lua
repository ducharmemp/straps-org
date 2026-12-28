local M = {}
local api, uv = vim.api, vim.uv
local chars = require("straps-org.chars")

M.QUIET = 300
M.LOOK = 100

local KEYS = api.nvim_create_namespace("straps-org-messages")
local GROUPS = { [vim.log.levels.WARN] = "WarningMsg", [vim.log.levels.ERROR] = "ErrorMsg" }
local waiting, is_watching, is_reading, typed_at = {}, false, false, 0

local function now() return uv.hrtime() / 1e6 end

function M.is_free()
  if #api.nvim_list_uis() == 0 then return true end
  local mode, state = api.nvim_get_mode().mode, vim.fn.state("oc")
  return not is_reading and (mode == "n" or mode == "nt") and (state:find("o") == nil or state:find("c") ~= nil)
end

local function give(each)
  if each.is_true and not each.is_true() then return end
  local ok, problem = pcall(each.is_once and vim.notify_once or vim.notify, each.text, each.level)
  if not ok then api.nvim_echo({ { ("%s\nvim.notify failed: %s"):format(each.text, problem), "ErrorMsg" } }, true, {}) end
end

local function stop()
  is_watching = false
  vim.on_key(nil, KEYS)
  api.nvim_create_augroup("StrapsOrgMessages", { clear = true })
end

local function look()
  if not is_watching then return end
  if #waiting == 0 then return stop() end
  local rest = math.ceil(M.QUIET - (now() - math.max(typed_at, waiting[1].came_at)))
  if rest > 0 or not M.is_free() then return vim.defer_fn(look, math.max(rest, M.LOOK)) end
  local first = table.remove(waiting, 1)
  vim.defer_fn(look, 1)
  give(first)
end

local function give_all()
  local list = waiting
  waiting = {}
  for _, each in ipairs(list) do give(each) end
end

local function watch()
  if is_watching then return end
  is_watching = true
  vim.on_key(function(_, typed)
    if typed ~= "" or not api.nvim_get_mode().mode:find("^n") then typed_at = now() end
  end, KEYS)
  api.nvim_create_autocmd("VimLeavePre", { group = api.nvim_create_augroup("StrapsOrgMessages", { clear = true }), callback = give_all })
  vim.defer_fn(look, math.max(M.QUIET, M.LOOK))
end

local function add(each)
  each.level = each.level or vim.log.levels.WARN
  if #api.nvim_list_uis() == 0 then return give(each) end
  each.came_at = now()
  waiting[#waiting + 1] = each
  watch()
end

local function room() return vim.v.echospace + math.max(0, vim.o.cmdheight - 1) * (vim.o.columns - 1) end

function M.answer(text, level)
  level = level or vim.log.levels.WARN
  local line, columns = vim.trim((text:gsub("[%c%s]+", " "))), room()
  local fits = not text:find("%c") and chars.width(text) <= columns
  if #api.nvim_list_uis() == 0 or fits then return vim.notify(text, level) end
  api.nvim_echo({ { require("straps-org.cinch").clipped(line .. "…", columns), GROUPS[level] } }, false, {})
  waiting = vim.tbl_filter(function(each) return not (each.is_answer and each.text == text) end, waiting)
  add({ text = text, level = level, is_answer = true })
end

function M.show(text, level) add({ text = text, level = level }) end

function M.show_once(text) add({ text = text, is_once = true }) end

function M.show_if(is_true, text, level) add({ is_true = is_true, text = text, level = level }) end

function M.while_reading(read, ...)
  is_reading = true
  local ok, result, problem = pcall(read, ...)
  is_reading = false
  if not ok then error(result, 0) end
  return result, problem
end

return M
