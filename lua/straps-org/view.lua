local cinch = require("straps-org.cinch")
local draw = require("straps-org.draw")
local grid = require("straps-org.grid")
local look = require("straps-org.look")
local mirror = require("straps-org.mirror")
local parse = require("straps-org.parse")
local strap = require("straps-org.strap")

local M = {}
local api, fn = vim.api, vim.fn
local attached = {}
local REFRESHES_AT_ONCE, LEAST_TITLE = 8, 8

local OPTIONS = {
  wrap = true, linebreak = true, breakindent = true, breakindentopt = "list:2",
  conceallevel = 2, concealcursor = "nvc", foldmethod = "expr",
  foldexpr = "v:lua.require'straps-org.view'.fold()", foldtext = "v:lua.require'straps-org.view'.foldtext()", fillchars = "fold: ,eob: ",
  statuscolumn = "%{%v:lua.require'straps-org.view'.rail()%}", foldenable = true, foldlevel = 99,
}
local TICKS = {
  user = { done = "╂─", running = "┣━", waiting = "┠◆", open = "┠─", dropped = "╂─", failed = "┠╳" },
  agent = { done = "╫─", running = "╠═", waiting = "╟◆", open = "╟─", dropped = "╫─", failed = "╟╳" },
}

local function outline_for_fold(buf, row)
  local state = draw.latest(buf)
  local same_rows = state and mirror.pending(buf) and #state.outline.lines == api.nvim_buf_line_count(buf)
  if not same_rows then return draw.parsed(buf).outline end
  local heading, stars = parse.at(state.outline, row), fn.getline(row + 1):match("^(%*+) ")
  local level = heading and heading.row == row and heading.level or nil
  return level == (stars and #stars or nil) and state.outline or draw.parsed(buf).outline
end

function M.fold()
  local row = vim.v.lnum - 1
  local heading = parse.at(outline_for_fold(api.nvim_get_current_buf(), row), row)
  if not heading then return 0 end
  local level = math.min(heading.level, 20)
  return heading.row == row and ">" .. level or level
end

local function foldtext(win, row)
  local state = draw.parsed(api.nvim_win_get_buf(win))
  local heading = parse.at(state.outline, row)
  if not heading then return nil end
  local facts = draw.facts(state, heading).look_again(function() return draw.path(state) end)
  local open, close = strap.buckle(heading.level, strap.look(facts), facts)
  local edge = look.gradient(strap.kind_of(facts), 1)
  local done = facts.look == "done" or facts.look == "dropped"
  local group = heading.commented and "StrapsOrgFaint" or done and "StrapsOrgTitleDone" or "StrapsOrgTitle" ..
    (heading.level == 1 and "" or math.min(heading.level, 4))
  local width, chunks, places = draw.width(win) - 1, { { open, edge } }, strap.places(facts, open, edge)
  if heading.priority then
    local highest = heading.priority:upper() == state.settings.priorities.highest:upper()
    chunks[2] = { heading.priority .. " ", highest and "StrapsOrgHigh" or "StrapsOrgDim" }
  end
  vim.list_extend(chunks, grid.chunks(heading.title, "title", group))
  local below, below_short = cinch.below(state.outline, heading, draw.path(state))
  local tail, edges = nil, strap.width_of({ { open .. close } })
  if facts.agent or #below > 0 then
    local least = math.min(strap.width_of(chunks) - strap.width_of({ { open } }), LEAST_TITLE)
    tail = strap.folded(facts, width - edges - least, below, below_short)
  end
  local room = width - strap.width_of(tail or strap.tail(facts, false, 0)) - strap.width_of({ { close } })
  if strap.width_of(chunks) > room then
    while #chunks > 2 and strap.width_of(chunks) > room - 1 do chunks[#chunks] = nil end
    chunks[#chunks + 1] = { "…", group }
  end
  if close ~= "" then chunks[#chunks + 1] = { close, edge } end
  return vim.list_extend(chunks, strap.heading(facts, strap.width_of(chunks), width, tail, places)), places
end

function M.foldtext()
  local ok, chunks = pcall(foldtext, api.nvim_get_current_win(), vim.v.foldstart - 1)
  return ok and chunks or fn.getline(vim.v.foldstart)
end

local function shown_rows(win)
  local rows, line = {}, fn.line("w0", win)
  api.nvim_win_call(win, function()
    while line <= fn.line("w$") do
      local closed = fn.foldclosed(line)
      rows[line - 1] = closed == line and "closed" or closed == -1 and "open" or nil
      line = (closed == -1 and line or fn.foldclosedend(line)) + 1
    end
  end)
  return rows
end

function M.strap_at(win, row)
  if draw.width(win) < draw.NARROW then return nil end
  local closed = api.nvim_win_call(win, function() return fn.foldclosed(row + 1) end)
  if closed ~= -1 and closed ~= row + 1 then return nil end
  local places = draw.places(win)[row]
  if closed ~= -1 then
    local ok, _, found = pcall(foldtext, win, row)
    places = ok and found or nil
  end
  return places and strap.on_screen(win, row, places, api.nvim_win_get_width(win) - draw.width(win))
end

function M.working_rows(win)
  local out, places, outline = {}, draw.places(win), draw.parsed(api.nvim_win_get_buf(win)).outline
  for row, state in pairs(shown_rows(win)) do
    if state == "open" then
      if places[row] and places[row].is_running then out[#out + 1] = row end
    else
      local heading = parse.at(outline, row)
      if heading and heading.row == row and parse.property(parse.properties(outline, heading), "AGENT") then out[#out + 1] = row end
    end
  end
  return out
end

function M.is_attached(buf) return attached[buf] ~= nil end

local function numbers(win)
  local wo = vim.wo[win]
  if not wo.number and not wo.relativenumber then return "%s" end
  return vim.v.virtnum == 0 and "%s%=%l " or "%s%= "
end

local function rail()
  local win = api.nvim_get_current_win()
  local buf = api.nvim_win_get_buf(win)
  local lead = numbers(win)
  if api.nvim_win_get_width(win) < draw.NARROW then return lead end
  local state, row, first = draw.parsed(buf), vim.v.lnum - 1, vim.v.virtnum == 0
  local heading = parse.at(state.outline, row)
  if not heading then return lead .. (draw.edge(win, row) and "   %#StrapsOrgNoteName#▌ %*" or "     ") end
  local top = heading
  while top.parent do top = top.parent end
  local facts = draw.facts(state, top)
  if facts.agent and not facts.now then facts.look_again(draw.path(state)) end
  local kind = strap.kind_of(facts)
  local owner = facts.agent and "agent" or "user"
  local step = math.min(look.STEPS, math.floor((row - top.row) * look.STEPS / math.max(1, top.subtree_end - top.row)) + 1)
  lead = lead .. "%#" .. look.gradient(kind, step) .. "#"
  if row == top.row and first then
    local closed = fn.foldclosed(row + 1) ~= -1
    if owner == "agent" then return lead .. (closed and " ════%*" or " ╔═══%*") end
    return lead .. (closed and " ━━━━%*" or " ┏━━━%*")
  end
  local last, corner = draw.last_row(win, buf, top), owner == "agent" and " ╚" or " ┗"
  if row == heading.row and first then
    local own = draw.facts(state, heading)
    if own.agent and not own.now then own.look_again(draw.path(state)) end
    local tick = TICKS[owner][strap.look(own) or "open"]
    return lead .. (row == last and corner .. fn.strcharpart(tick, 1) or " " .. tick) .. "%*  "
  end
  local bar = owner == "agent" and " ║" or " ┃"
  local count = row == last and draw.rows_inside(win, row)
  if count then return lead .. (vim.v.virtnum == count - 1 and corner or bar) .. "%*   " end
  if row == last then bar = first and corner or "  " end
  if draw.edge(win, row) then return lead .. bar .. " %#StrapsOrgNoteName#▌ %*" end
  return lead .. bar .. "%*   "
end

function M.rail()
  if vim.v.virtnum == 0 then
    local win = api.nvim_get_current_win()
    draw.check_width(win)
    draw.check_row(win, vim.v.lnum - 1)
  end
  local ok, text = pcall(rail)
  return ok and text or "%s     "
end

local function each_window(buf, visit)
  for _, win in ipairs(fn.win_findbuf(buf)) do visit(win) end
end

local seen_headings, moved_lines, rail_shape, was_reshaped = {}, {}, {}, {}

local function folds_are_right(headings)
  for index, heading in ipairs(headings) do
    local level = math.min(heading.level, 20)
    if fn.foldlevel(heading.row + 1) ~= level or fn.foldlevel(heading.section_end) ~= level then return false end
    if index == 1 and heading.row > 0 and fn.foldlevel(heading.row) ~= 0 then return false end
  end
  return true
end

local function take_closed(headings)
  local out, index = {}, 1
  while index <= #headings do
    local line = headings[index].row + 1
    if fn.foldclosed(line) == line then
      out[#out + 1] = line
      vim.cmd(("silent! %dfoldopen"):format(line))
    end
    index = index + 1
  end
  return out
end

local function rebuild_folds(headings)
  local view = fn.winsaveview()
  local inside = fn.foldclosed(".") ~= -1
  local closed = take_closed(headings)
  vim.cmd("normal! zX")
  vim.cmd("silent! %foldopen!")
  for index = #closed, 1, -1 do pcall(vim.cmd, ("silent %dfoldclose"):format(closed[index])) end
  fn.winrestview(view)
  if not inside then vim.cmd("silent! normal! zv") end
end

local function update_rail(buf)
  local headings, row = draw.parsed(buf).outline, api.nvim_win_get_cursor(0)[1] - 1
  local heading = parse.at(headings, row)
  local shape = ("%d %d %s"):format(#headings.headings, heading and heading.level or 0, heading ~= nil and heading.row == row)
  if rail_shape[buf] and rail_shape[buf] ~= shape then
    each_window(buf, function(win) api.nvim__redraw({ win = win, statuscolumn = true }) end)
  end
  rail_shape[buf] = shape
end

local function update_folds(buf)
  if api.nvim_get_mode().mode:find("^[iR]") then
    local seen = seen_headings[buf]
    was_reshaped[buf] = was_reshaped[buf] or seen ~= nil and #seen ~= 2 * #draw.parsed(buf).outline.headings or nil
    if api.nvim_get_current_buf() == buf then update_rail(buf) end
    return
  end
  local headings, before = draw.parsed(buf).outline.headings, seen_headings[buf]
  local same = before ~= nil and not moved_lines[buf] and #before == 2 * #headings
  for index, heading in ipairs(headings) do
    if not same then break end
    same = before[2 * index - 1] == heading.row and before[2 * index] == heading.level
  end
  if same then return end
  local now, reshaped = {}, before ~= nil and (was_reshaped[buf] or #before ~= 2 * #headings)
  was_reshaped[buf] = nil
  for index, heading in ipairs(headings) do
    now[2 * index - 1], now[2 * index] = heading.row, heading.level
    reshaped = reshaped or before ~= nil and before[2 * index] ~= heading.level
  end
  seen_headings[buf], moved_lines[buf] = now, nil
  if not before then return end
  each_window(buf, function(win)
    api.nvim_win_call(win, function()
      if vim.wo.foldmethod == "expr" and (reshaped or not folds_are_right(headings)) then rebuild_folds(headings) end
    end)
  end)
end

function M.refresh(buf)
  update_folds(buf)
  each_window(buf, draw.refresh)
end

function M.dress(win)
  if vim.wo[win].foldexpr == OPTIONS.foldexpr then return end
  for name, value in pairs(OPTIONS) do vim.wo[win][0][name] = value end
  local colors = vim.wo[win].winhighlight
  if not colors:find("Folded:", 1, true) then vim.wo[win][0].winhighlight = (colors ~= "" and colors .. "," or "") .. "Folded:Normal" end
  vim.schedule(function() require("straps-org.folds").start(win) end)
end

local function forget(buf)
  attached[buf], seen_headings[buf], moved_lines[buf], rail_shape[buf], was_reshaped[buf] = nil, nil, nil, nil, nil
  draw.forget_buffer(buf)
  mirror.forget(buf)
  pcall(api.nvim_del_augroup_by_name, "StrapsOrgView" .. buf)
end

local FUNCTIONS = { omnifunc = "v:lua.require'straps-org.complete'.omnifunc", formatexpr = "v:lua.require'straps-org.format'.formatexpr()" }

local function undress(win)
  draw.forget_window(win)
  if vim.wo[win].foldexpr ~= OPTIONS.foldexpr then return end
  vim.wo[win][0].foldmethod = "manual"
  api.nvim_win_call(win, function() vim.cmd("silent! normal! zE") end)
  for name in pairs(OPTIONS) do vim.wo[win][0][name] = vim.go[name] end
  vim.wo[win][0].winhighlight = vim.go.winhighlight
end

function M.detach(buf)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  if not attached[buf] then return end
  forget(buf)
  require("straps-org.keys").detach(buf)
  require("straps-org.server").detach(buf)
  vim.bo[buf].formatlistpat = vim.go.formatlistpat
  for name, value in pairs(FUNCTIONS) do if vim.bo[buf][name] == value then vim.bo[buf][name] = "" end end
  each_window(buf, undress)
  local group = api.nvim_create_augroup("StrapsOrgLeft" .. buf, {})
  api.nvim_create_autocmd("BufWinEnter", { group = group, buffer = buf, callback = function()
    if not attached[buf] then each_window(buf, undress) end
  end })
end

function M.attach(buf)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  if attached[buf] then return end
  local token = {}
  attached[buf] = token
  look.setup()
  require("straps-org.copies").attach(buf)
  vim.bo[buf].formatlistpat = [[^\s*\([-+]\|\w\+[.)]\)\s\+\|^\s\+\*\s\+]]
  each_window(buf, M.dress)
  local group = api.nvim_create_augroup("StrapsOrgView" .. buf, {})
  local waiting, count = false, 0
  local function refresh_soon()
    if waiting then return end
    waiting = true
    vim.schedule(function()
      waiting, count = false, 0
      if api.nvim_buf_is_valid(buf) and attached[buf] == token then M.refresh(buf) end
    end)
  end
  local function refresh()
    count = count + 1
    if count > 1 then refresh_soon() end
    if count <= REFRESHES_AT_ONCE then M.refresh(buf) end
    if count == 1 then vim.schedule(function() if not waiting then count = 0 end end) end
  end
  local function on(events, callback, pattern)
    api.nvim_create_autocmd(events, { group = group, buffer = not pattern and buf or nil, pattern = pattern, callback = callback })
  end
  on("BufWinEnter", function() each_window(buf, M.dress) M.refresh(buf) end)
  on({ "TextChanged", "TextChangedI", "TextChangedP", "CursorMoved", "CursorMovedI", "InsertEnter", "InsertLeave" },
    refresh)
  on({ "WinScrolled", "WinResized", "ModeChanged", "ColorScheme" }, refresh, "*")
  on("TabEnter", refresh, "*")
  on("OptionSet", refresh, { "tabstop", "vartabstop", "wrap", "linebreak", "breakindent", "breakindentopt",
    "showbreak", "list", "listchars" })
  on("User", function(event) if draw.touch(buf, event.data and event.data.id) then refresh_soon() end end, "StrapsOrgAgent")
  on("WinClosed", function(event) draw.forget_window(tonumber(event.match)) end, "*")
  on("BufFilePost", function() require("straps-org.server").attach(buf) end)
  on("BufWipeout", function() forget(buf) end)
  mirror.track(buf)
  api.nvim_buf_attach(buf, false, {
    on_lines = function(_, _, tick, first, last, stop)
      if attached[buf] ~= token then return true end
      mirror.change(buf, tick, first, last, stop)
      moved_lines[buf] = moved_lines[buf] or last ~= stop or nil
      refresh_soon()
    end,
    on_changedtick = function(_, _, tick) mirror.ticked(buf, tick) end,
    on_reload = function()
      mirror.drop(buf)
      moved_lines[buf] = true
      refresh_soon()
    end,
    on_detach = function() if attached[buf] == token then forget(buf) end end,
  })
  require("straps-org.keys").attach(buf)
  for name, value in pairs(FUNCTIONS) do if vim.bo[buf][name] == "" then vim.bo[buf][name] = value end end
  require("straps-org.server").attach(buf)
  M.refresh(buf)
end

return M
