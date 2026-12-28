local messages = require("straps-org.messages")

local M = {}
local api, fn = vim.api, vim.fn
local INTERRUPT = "\3"

local function read_key()
  local ok, key = pcall(fn.getcharstr, -1, { simplify = false })
  return ok and key or INTERRUPT
end

local function read_second()
  local key
  repeat key = read_key() until not fn.keytrans(key):find("ScrollWheel", 1, true)
  return key
end

local function count_and_register()
  local register, count = vim.v.register, vim.v.count
  return (register ~= '"' and '"' .. register or "") .. (count > 0 and count or "")
end

local function mapping_mode()
  local mode = api.nvim_get_mode().mode:sub(1, 1)
  return mode == "R" and "i" or mode
end

function M.wait_for_second(buf, modes, first, keeps_count)
  vim.keymap.set(modes, first, function()
    local mode = mapping_mode()
    local before = keeps_count and count_and_register() or ""
    local key = messages.while_reading(read_second)
    if api.nvim_get_current_buf() ~= buf then return end
    local mapping = fn.maparg(first .. fn.keytrans(key), mode, false, true)
    if mapping.callback and mapping.expr == 0 then return mapping.callback() end
    if next(mapping) then return api.nvim_feedkeys(before .. mapping.lhsraw, "im", true) end
    api.nvim_feedkeys(key, "im", true)
    api.nvim_feedkeys(before .. vim.keycode(first), "in", true)
  end, { buffer = buf, desc = "Org: wait for the second key" })
end

return M
