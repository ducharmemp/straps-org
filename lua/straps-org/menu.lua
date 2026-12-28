local actions = require("straps-org.actions")
local cinch = require("straps-org.cinch")
local look = require("straps-org.look")
local messages = require("straps-org.messages")
local strap = require("straps-org.strap")

local M = {}
local api, fn = vim.api, vim.fn
local DELAY, LEAST_COLUMN = 250, 20
M.GROUPS = { b = "table", i = "insert", m = "agent", v = "code", w = "work clock" }

local function choices(typed, list, groups)
  local out, seen = {}, {}
  for _, action in ipairs(list) do
    for _, keys in ipairs(action.keys) do
      if vim.startswith(keys, typed) then
        local rest = keys:sub(#typed + 1)
        local key = rest:match("^<[^>]+>") or rest:match("^[%z\1-\127\194-\244][\128-\191]*")
        if key and not seen[key] then
          local more = #rest > #key
          seen[key] = true
          out[#out + 1] = { key = key, is_group = more, about = more and (groups[typed .. key] or "more") .. " …" or action.about }
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.key:lower() ~= b.key:lower() then return a.key:lower() < b.key:lower() end
    return a.key > b.key
  end)
  return out
end

local function layout(count, widest, most_rows)
  local width = vim.o.columns - 4
  local columns = math.max(1, math.min(3, math.floor(width / widest)))
  while math.ceil(count / columns) > most_rows and math.floor(width / (columns + 1)) >= LEAST_COLUMN do columns = columns + 1 end
  return columns, math.min(widest, math.max(LEAST_COLUMN, math.floor(width / columns)))
end

local function fitting(list, most)
  if #list <= most then return list end
  local out = vim.tbl_filter(function(each) return each.is_group end, list)
  for _, each in ipairs(list) do if not each.is_group then out[#out + 1] = each end end
  return vim.list_slice(out, 1, most), #list - most
end

local function open(typed, actions_here, name, groups)
  local list, widest = choices(typed, actions_here, groups), 0
  for _, each in ipairs(list) do widest = math.max(widest, fn.strdisplaywidth(each.about) + 8) end
  local most_rows = math.max(1, vim.o.lines - 5)
  local columns, room = layout(#list, widest, most_rows)
  widest = room
  local shown, left = fitting(list, columns * (#list > columns * most_rows and math.max(1, most_rows - 1) or most_rows))
  list = shown
  local rows = math.ceil(#list / columns)
  local width = columns * widest
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.fn["repeat"]({ "" }, rows + (left and 2 or 1)))
  local ns = api.nvim_create_namespace("straps-org-menu")
  local edge = look.gradient("You", 1)
  local title = { { "⟦ ", edge }, { name .. (typed ~= "" and " " .. typed or ""), "StrapsOrgTitle" }, { " ⟧", edge } }
  local used = strap.width_of(title)
  vim.list_extend(title, strap.band("You", "━", used, width - used, width))
  api.nvim_buf_set_extmark(buf, ns, 0, 0, { virt_text = title, virt_text_pos = "overlay" })
  for row = 1, rows do
    local chunks = {}
    for column = 0, columns - 1 do
      local each = list[column * rows + row]
      local key = each and each.key or ""
      chunks[#chunks + 1] = { "  " .. key .. (" "):rep(5 - #key), "StrapsOrgSoon" }
      local about = cinch.clipped(each and each.about or "", widest - 8)
      chunks[#chunks + 1] = { about .. (" "):rep(widest - 7 - fn.strdisplaywidth(about)) }
    end
    api.nvim_buf_set_extmark(buf, ns, row, 0, { virt_text = chunks, virt_text_pos = "overlay" })
  end
  if left then
    local text = cinch.clipped(("  %d more keys need a larger screen"):format(left), width)
    api.nvim_buf_set_extmark(buf, ns, rows + 1, 0, { virt_text = { { text, "StrapsOrgDim" } }, virt_text_pos = "overlay" })
  end
  local height = math.min(rows + (left and 2 or 1), math.max(1, vim.o.lines - 4))
  local win = api.nvim_open_win(buf, false, { relative = "editor", anchor = "SW",
    row = vim.o.lines - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0),
    col = 2, width = math.min(width, vim.o.columns), height = height, style = "minimal", border = "none", focusable = false, zindex = 90 })
  return win
end

local function read_key()
  local ok, char = pcall(fn.getcharstr)
  if not ok or char == "\27" or char == "\3" then return nil end
  return char == "\r" and "<CR>" or char == "\t" and "<Tab>" or char
end

local function continues(typed, list)
  vim.wait(vim.o.timeoutlen, function() return fn.getchar(1) ~= 0 end, 5)
  local code = fn.getchar(1)
  local longer = typed .. (type(code) == "number" and code > 0 and fn.nr2char(code) or "\0")
  return vim.iter(list):any(function(action)
    return vim.iter(action.keys):any(function(keys) return vim.startswith(keys, longer) end)
  end)
end

local function read(delay, list, name, groups)
  list = list or actions.list
  local typed, win = "", nil
  vim.wait(delay or DELAY, function() return fn.getchar(1) ~= 0 end, 5)
  local function close()
    if win and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    win = nil
  end
  while true do
    if fn.getchar(1) == 0 then
      close()
      win = open(typed, list, name or "Org", groups or list == actions.list and M.GROUPS or {})
      vim.cmd("redraw")
    end
    local key = read_key()
    close()
    if not key then return nil end
    if key:find("^\128\253") then key = "" end
    typed = typed .. key
    local partial, exact = false, nil
    for _, action in ipairs(list) do
      for _, keys in ipairs(action.keys) do
        if keys == typed then exact = exact or action.name elseif vim.startswith(keys, typed) then partial = true end
      end
    end
    if exact and not (partial and continues(typed, list)) then return exact end
    if not partial then return nil, "Org: no action has the keys " .. typed end
  end
end

function M.read(...)
  local name, problem = messages.while_reading(read, ...)
  if problem then messages.answer(problem) end
  return name
end

function M.open()
  local count, held = vim.v.count1, actions.hold_here()
  local name = M.read()
  if held(name) then actions.run_times(name, count) end
end

return M
