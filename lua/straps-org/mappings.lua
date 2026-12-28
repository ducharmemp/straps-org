local messages = require("straps-org.messages")

local M = {}
local api = vim.api

local own = setmetatable({}, { __mode = "k" })
local global, left_out = {}, {}

local function raw(lhs) return api.nvim_replace_termcodes(lhs, true, true, true) end

local function found_in(list, key)
  for _, each in ipairs(list) do
    if each.lhsraw == key or each.lhsrawalt == key then return each end
  end
end

local function is_foreign(mapping) return mapping ~= nil and not own[mapping.callback or false] end

local function mark(mode, lhs)
  left_out[mode .. lhs] = { mode = mode, lhs = lhs }
end

local function set(mode, lhs, run, options)
  own[run] = true
  vim.keymap.set(mode, lhs, run, options)
end

function M.has_global(mode, lhs) return found_in(api.nvim_get_keymap(mode), raw(lhs)) ~= nil end

function M.start_global()
  for _, each in ipairs(global) do
    local found = found_in(api.nvim_get_keymap(each.mode), raw(each.lhs))
    if found and found.callback == each.run then vim.keymap.del(each.mode, each.lhs) end
  end
  global, left_out = {}, {}
end

function M.set_global(mode, lhs, run, about)
  if is_foreign(found_in(api.nvim_get_keymap(mode), raw(lhs))) then return mark(mode, lhs) end
  set(mode, lhs, run, { desc = "Org: " .. about })
  global[#global + 1] = { mode = mode, lhs = lhs, run = run }
end

function M.for_buffer(buf, prefix)
  local taken, everywhere = {}, {}
  for _, mode in ipairs({ "n", "x", "o" }) do taken[mode], everywhere[mode] = api.nvim_buf_get_keymap(buf, mode), api.nvim_get_keymap(mode) end
  local start = raw(prefix)
  local function longer(mode)
    for _, each in ipairs(everywhere[mode]) do
      if is_foreign(each) and each.lhsraw ~= start and vim.startswith(each.lhsraw, start) then return true end
    end
    return false
  end
  return function(modes, lhs, run, options)
    local key = raw(lhs)
    for _, mode in ipairs(type(modes) == "table" and modes or { modes }) do
      if is_foreign(found_in(taken[mode], key)) or vim.startswith(key, start) and is_foreign(found_in(everywhere[mode], key)) then
        mark(mode, lhs)
      else
        set(mode, lhs, run, vim.tbl_extend("force", options, { buffer = buf, nowait = key == start and not longer(mode) or nil }))
      end
    end
  end
end

function M.clear_buffer(buf)
  for _, mode in ipairs({ "n", "x", "o" }) do
    for _, each in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
      if own[each.callback or false] then vim.keymap.del(mode, each.lhs, { buffer = buf }) end
    end
  end
end

function M.left_out()
  local out = {}
  for _, each in vim.spairs(left_out) do out[#out + 1] = ("%s (%s)"):format(each.lhs, each.mode == "n" and "normal mode" or each.mode == "x"
    and "visual mode" or "after an operator") end
  return out
end

function M.tell_left_out()
  local keys = M.left_out()
  if #keys == 0 then return end
  pcall(messages.show_once, ("straps-org: these keys had a mapping already, which stays: %s. Set another prefix with require('straps-org').setup(), "
    .. "or use :Org."):format(table.concat(keys, ", ")))
end

return M
