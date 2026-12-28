local chars = require("straps-org.chars")

local M = {}
local api, fn = vim.api, vim.fn
local NS = api.nvim_create_namespace("straps-org-screen")
local each_request, is_waiting, is_registered = nil, false, false
local drawn, watched, looked, timer, is_off = {}, {}, 0, nil, false

M.SEEN_AFTER, M.LOOK_EVERY, M.LONGEST_GAP = 500, 50, 200

function M.cells(rows)
  return vim.tbl_map(function(chunks)
    local out = {}
    for _, chunk in ipairs(chunks) do
      for _, char in ipairs(chars.clusters(chunk[1])) do
        out[#out + 1] = char
        for _ = 2, chars.width(char) do out[#out + 1] = "" end
      end
    end
    while out[#out] == " " and out[#out - 1] == " " do out[#out] = nil end
    return out
  end, rows)
end

local function row_stands(line, left, cells)
  for index, cell in ipairs(cells) do if fn.screenstring(line, left + index - 1) ~= cell then return false end end
  return true
end

local function edge(win, side)
  local part = (api.nvim_win_get_config(win).border or {})[side]
  local char = type(part) == "table" and part[1] or part
  return (char or "") ~= "" and 1 or 0
end

local function place(win, request)
  local info = fn.getwininfo(win)[1]
  local top, line = info.winrow + info.winbar + edge(win, 2), (request.inside or request.row) + 1
  if line > api.nvim_buf_line_count(info.bufnr) or line < info.topline or line > info.botline + 1 then return end
  local own = fn.screenpos(win, line, 1).row
  local above = 0
  if line > info.topline then
    above = api.nvim_win_text_height(win, { start_row = info.topline - 1, start_vcol = 0, end_row = line - 2 }).all
  end
  if own == 0 then own = top + above end
  local height = api.nvim_win_text_height(win, { start_row = line - 1, start_vcol = 0, end_row = line - 1 }).all + (request.follows or 0)
  return math.min(own, top + above), math.min(top + info.height, own + height), info.wincol + edge(win, 8) + info.textoff
end

local function standing_rows(win, request)
  if fn.pumvisible() == 1 or not api.nvim_win_is_valid(win) then return 0 end
  local first, stop, left = place(win, request)
  local most = 0
  for line = first or 1, (stop or 1) - 1 do
    local count = 0
    while count < #request.rows and line + count < stop and row_stands(line + count, left, request.rows[count + 1]) do count = count + 1 end
    most = math.max(most, count)
  end
  return most
end

local function key_of(request)
  if request.key then return request.key end
  local rows = vim.tbl_map(function(cells) return table.concat(cells) end, request.rows)
  request.key = ("%s\0%s\0%s\0%s"):format(request.session, request.id, request.text, table.concat(rows, "\n"))
  return request.key
end

local function timed(before, stands, now, has_gap)
  if not stands then return before and before.is_enough and before or nil end
  local held = before and (before.is_enough or not has_gap) and before or { since = now }
  held.is_enough = held.is_enough or now - held.since >= M.SEEN_AFTER
  return held
end

local function look_again()
  local now, rows, found, is_open = vim.uv.hrtime() / 1e6, {}, {}, false
  for index, each in ipairs(drawn) do
    local key = key_of(each.request)
    rows[index] = { key = key, count = standing_rows(each.win, each.request) }
    found[key] = math.max(found[key] or 0, rows[index].count)
  end
  local has_gap, before = now - looked > M.LONGEST_GAP, watched
  watched, looked = {}, now
  for index, each in ipairs(drawn) do
    local key = rows[index].key
    local held = before[key] or {}
    local is_whole = found[key] == #each.request.rows
    watched[key] = { title = timed(held.title, found[key] > 0, now, has_gap), whole = timed(held.whole, is_whole, now, has_gap) }
    for _, part in pairs(watched[key]) do is_open = is_open or not part.is_enough end
  end
  return rows, is_open
end

local function stop_timer()
  if not timer then return end
  timer:stop()
  timer:close()
  timer = nil
end

local function watch()
  local _, is_open = look_again()
  if not is_open then return stop_timer() end
  if timer then return end
  timer = vim.uv.new_timer()
  timer:start(M.LOOK_EVERY, M.LOOK_EVERY, vim.schedule_wrap(function() if timer then watch() end end))
end

function M.has_request(top, bottom)
  return vim.iter(drawn):any(function(each)
    if not api.nvim_win_is_valid(each.win) then return false end
    local first, stop = place(each.win, each.request)
    return first ~= nil and first <= bottom and stop > top
  end)
end

function M.is_watching() return timer ~= nil end

function M.reviewing(run, ...)
  is_off = true
  local ok, result = pcall(run, ...)
  is_off = false
  if not ok then error(result, 0) end
  return result
end

function M.is_seen(session, id, text)
  if is_off then return false, false end
  local is_whole, is_drawn, rows = false, false, look_again()
  for index, each in ipairs(drawn) do
    local request, held, count = each.request, watched[rows[index].key], rows[index].count
    if request.session == session and request.id == id and request.text == text then
      is_drawn = is_drawn or count > 0 and held.title.is_enough
      is_whole = is_whole or request.is_whole and count == #request.rows and held.whole.is_enough
    end
  end
  return is_whole, is_drawn
end

function M.register()
  if is_registered then return end
  is_registered = true
  require("straps-org.agents").seen_by(M.is_seen)
end

function M.watch(visit) each_request = visit end

api.nvim_set_decoration_provider(NS, {
  on_end = function()
    local before = #drawn
    drawn = {}
    each_request(function(win, request) if request.id then drawn[#drawn + 1] = { win = win, request = request } end end)
    if is_waiting or before == 0 and #drawn == 0 then return end
    is_waiting = true
    vim.schedule(function()
      is_waiting = false
      watch()
    end)
  end,
})

return M
