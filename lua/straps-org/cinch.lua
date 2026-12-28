local address = require("straps-org.address")
local chars = require("straps-org.chars")
local config = require("straps-org.config")
local look = require("straps-org.look")
local parse = require("straps-org.parse")

local M = {}

local LONGEST_LINE, NAMED_BY, LONGEST_TIME = 8000, 40, #"23h59"
local TEXT_ROWS, WIDEST_TUG, LONGEST_NAME, MOST_CHILDREN, HOLES = 6, 60, 18, 4, 5
local WORKING = {
  read = "⟦•╸•⟧▤", net = "⟦•╸•⟧▤", edit = "⟦•╸•⟧╱▀", delete = "⟦•╸•⟧╱▀", exec = "⟦•╺•⟧◜", lua = "⟦•╺•⟧◜", define = "⟦•╺•⟧◜",
  spawn = "⟦•╹•⟧╯", agent_tool = "⟦•╹•⟧╯",
}
local THINKING = "⟦•╸•══⟧"
local POSES = { waiting = "⟦>╸<⟧╯", finished = "⟦•╹•⟧", failed = "⟦°╹°⟧!", stopped = "⟦-╸-⟧", away = "⟦-╻-⟧ z" }
local CONTENT = "⟦^╹^⟧"
local SECOND = {
  ["⟦•╸•⟧▤"] = "⟦•╺•⟧▤", ["⟦•╸•⟧╱▀"] = "⟦•╸•⟧╲▄", ["⟦•╺•⟧◜"] = "⟦•╺•⟧◝", ["⟦•╹•⟧╯"] = "⟦•╹•⟧╮",
  ["⟦•╸•══⟧"] = "⟦══•╸•⟧",
}
local LANES = { "Cinch1", "You1", "Notice1", "Cinch8", "You8", "Notice8", "Cinch4" }

local SIGNS = {
  { 0x20, 0x7E }, { 0xA1, 0xAC }, { 0xAE, 0x34E }, { 0x350, 0x5F4 }, { 0x606, 0x61B }, { 0x61D, 0x6DC }, { 0x6DE, 0x70D },
  { 0x710, 0x88E }, { 0x897, 0x8E1 }, { 0x8E3, 0x115E }, { 0x1161, 0x167F }, { 0x1681, 0x17B3 }, { 0x17B6, 0x180A },
  { 0x1810, 0x1FFE }, { 0x2010, 0x2027 }, { 0x2030, 0x205E }, { 0x2070, 0x27FF }, { 0x2801, 0x2FFF }, { 0x3001, 0x3163 },
  { 0x3165, 0xD7FB }, { 0xF900, 0xFDCF }, { 0xFDF0, 0xFDFF }, { 0xFE10, 0xFEFC }, { 0xFF01, 0xFF9F }, { 0xFFA1, 0xFFEE },
  { 0xFFFC, 0xFFFD }, { 0x10000, 0x110BC }, { 0x110BE, 0x110C2 }, { 0x110D0, 0x1342F }, { 0x13440, 0x1BC9F }, { 0x1CC00, 0x1D172 },
  { 0x1D17B, 0x323AF },
}
local TURNED = { { 0x590, 0x8FF }, { 0xFB1D, 0xFDFF }, { 0xFE70, 0xFEFC }, { 0x10800, 0x10FFF }, { 0x1E800, 0x1EFFF } }
local EMOJI, CELL_BYTES, FLAG = 3, 31, "🏴"
local JOINER, WIDE = 0x200D, 0xFE0F
local FLAGS = vim.tbl_map(function(name)
  local letters = name:gsub(".", function(letter) return vim.fn.nr2char(0xE0000 + letter:byte(), true) end)
  return letters .. vim.fn.nr2char(0xE007F, true)
end, { "gbeng", "gbsct", "gbwls" })

M.ASLEEP = "⟦-╻-⟧ zzz"

local function written_tokens(outline, heading)
  local names, properties, total = config.options().usage_properties, parse.properties(outline, heading), 0
  for index = 2, 3 do total = total + (tonumber((parse.property(properties, names[index]))) or 0) end
  return total
end

local function children_of(session)
  local sessions = require("straps-org.sessions")
  return #vim.tbl_filter(function(child) return sessions.running(child) end, sessions.children(session))
end

local function is_named(outline, heading, name)
  return parse.property(parse.properties(outline, heading), "AGENT") == name
end

local function named_in(outline, record)
  local list = address.holders(outline, record.id)
  return vim.tbl_filter(function(each) return is_named(outline, each, record.name) end, list), list
end

local closed_files = {}

local function outline_in(path)
  local entry = require("straps-org.index").get(path)
  if entry and entry.buf then return entry.outline end
  local stat, _, code = vim.uv.fs_stat(path)
  if not stat then
    closed_files[path] = nil
    return nil, code ~= "ENOENT" and code ~= "ENOTDIR"
  end
  local stamp = ("%d:%d:%d:%d"):format(stat.mtime.sec, stat.mtime.nsec, stat.size, stat.ino)
  local known = closed_files[path]
  if known and known.stamp == stamp then return known.outline end
  local disk = require("straps-org.disk")
  local bytes = disk.read(path)
  local lines = bytes and disk.decode(bytes)
  if not lines then return nil, true end
  local outline = parse.outline(lines, config.for_lines(lines, path))
  closed_files[path] = { stamp = stamp, outline = outline }
  return outline
end

local function elsewhere(record, path, own)
  local paths, seen = { record.moved_to }, { [path] = true, [own] = true }
  for _, place in ipairs(require("straps-org.index").find_id(record.id)) do paths[#paths + 1] = place.path end
  local count, named_file = 0, nil
  for _, each in ipairs(paths) do
    local outline = not seen[each] and outline_in(each)
    seen[each] = true
    if outline then
      local named, list = named_in(outline, record)
      count, named_file = count + #list, named_file or named[1] and each or nil
    end
  end
  return count, named_file
end

function M.standing(record, path, outline, heading)
  local named, list = named_in(outline, record)
  local own = record.file
  if own and own ~= path then
    local resolve = require("straps-org.paths").resolve
    own, path = resolve(own) or own, resolve(path) or path
  end
  if own and own ~= path then
    local agent = parse.property(parse.properties(outline, heading), "AGENT")
    local original, is_unread = outline_in(own)
    if original and #address.holders(original, record.id) > 0 then return "copy", own end
    if agent and agent ~= record.name then return "copy", select(2, elsewhere(record, path, own)) end
    if is_unread then return agent and "unclear" or "copy" end
    local count, named_file = elsewhere(record, path, own)
    if named_file and #named == 0 then return "copy", named_file end
    if count > 0 and (named_file or #named == 0) then return "unclear" end
  end
  if #list == 1 and list[1] == heading or #named == 1 and named[1] == heading then return "own" end
  return "unclear"
end

function M.is_place(...) return (M.standing(...)) == "own" end

local function live(id, outline, heading, path)
  local now = id and require("straps-org.agents").of(id) or nil
  if not now then return { phase = "away", tokens = written_tokens(outline, heading), children = 0 } end
  local record = { id = id, file = now.file, name = now.name, moved_to = now.moved_to }
  if not M.is_place(record, path, outline, heading) then return { phase = "copy", tokens = 0, children = 0 } end
  local sessions, limits = require("straps-org.sessions"), require("straps-org.limits")
  local usage, active = now.usage or {}, now.phase == "running" or now.phase == "waiting"
  local own = limits.of(now.session)
  return {
    phase = now.phase, session = now.session, request = now.phase == "waiting" and now.request or nil, seconds = now.seconds,
    tokens = (usage.input or 0) + (usage.output or 0), is_least = now.complete == false, budget = own and own.budget,
    spent = own and own.budget and limits.spent(now.session), children = active and children_of(now.session) or 0,
    leaves = active and now.leaves == true, work = now.phase == "running" and sessions.work and sessions.work(now.session) or nil,
  }
end

function M.live(...)
  local ok, now = pcall(live, ...)
  return ok and now or { phase = "unknown", tokens = 0, children = 0 }
end

function M.duration(seconds)
  if seconds < 60 then return ("%ds"):format(seconds) end
  local minutes = math.floor(seconds / 60)
  return minutes < 60 and minutes .. "m" or ("%dh%02d"):format(math.floor(minutes / 60), minutes % 60)
end

local function amount(count)
  if count < 1000 then return tostring(count) end
  if count < 9950 then return ("%.1fk"):format(count / 1000) end
  if count < 999500 then return ("%dk"):format(math.floor(count / 1000 + 0.5)) end
  return ("%.1fM"):format(count / 1000000)
end

function M.leaving(now) return now.leaves and { { "  released at the end", "StrapsOrgSoon" } } or {} end

function M.leaving_sign(now) return now.leaves and { { "  ↗", "StrapsOrgSoon" } } or {} end

function M.spare(now)
  return now and now.phase == "running" and now.seconds and math.max(0, LONGEST_TIME - #M.duration(now.seconds)) or 0
end

function M.word(now, state_look)
  if now.phase == "running" then
    return { "  at work" .. (now.seconds and " " .. M.duration(now.seconds) or ""), look.state("running") }
  elseif now.phase == "waiting" then
    return { "  needs you", look.state("waiting") }
  elseif now.phase == "failed" then
    return { "  failed", look.state("failed") }
  elseif now.phase == "copy" then
    return { "  copy", "StrapsOrgDim" }
  elseif now.phase == "unknown" then
    return { "  state unknown", "StrapsOrgSoon" }
  elseif now.phase == "away" then
    return { "  not in this Neovim", "StrapsOrgDim" }
  elseif now.phase == "stopped" or state_look ~= "done" and state_look ~= "dropped" then
    return { "  " .. now.phase, "StrapsOrgDim" }
  end
end

function M.tokens(now)
  if now.tokens == 0 and not now.is_least then return {} end
  return { { "  " .. (now.is_least and "≥" or "") .. amount(now.tokens), "StrapsOrgDim" } }
end

function M.gauge(now)
  if not now.budget then return {} end
  local part = now.budget > 0 and math.min(1, now.spent / now.budget) or 1
  local at = math.min(HOLES, math.floor(part * HOLES) + 1)
  local group = part >= 1 and "StrapsOrgLate" or part >= 0.8 and "StrapsOrgSoon" or look.gradient("Cinch", 1)
  return { { "  " .. ("∘"):rep(at - 1), "StrapsOrgFaint" }, { "●", group }, { ("∘"):rep(HOLES - at), "StrapsOrgFaint" },
    { " of " .. amount(now.budget), "StrapsOrgDim" } }
end

function M.clipped(text, room)
  if chars.width(text) <= room then return text, true end
  local out, left = {}, room - chars.width("…")
  for _, char in ipairs(chars.clusters(text)) do
    left = left - chars.width(char)
    if left < 0 then break end
    out[#out + 1] = char
  end
  return table.concat(out) .. (room >= chars.width("…") and "…" or ""), false
end

local function within(ranges, code)
  for _, range in ipairs(ranges) do if code >= range[1] and code <= range[2] then return true end end
  return false
end

local function char_at(text, at)
  local char = text:match("^[%z\1-\127]", at) or text:match("^[\194-\244][\128-\191]+", at)
  local ok, code = pcall(vim.fn.char2nr, char or "", true)
  if not char or not ok or vim.fn.nr2char(code, true) ~= char then return text:sub(at, at), nil end
  return char, code
end

local function has_sign(code) return within(SIGNS, code) and code % 0x10000 < 0xFFFE end

local function is_one_cell(text) return #vim.fn.split(text, "\\zs") == 1 end

local function is_emoji(char) return char ~= "" and vim.fn.charclass(char) == EMOJI end

local function flag_at(text, at)
  return vim.iter(FLAGS):find(function(flag) return vim.startswith(text:sub(at, at + #flag - 1), flag) end)
end

local function new_cell() return { text = "", base = "", last = "", marks = {} } end

local function is_shown(text, at, char, code, cell)
  if #cell.text + #char > CELL_BYTES then return false end
  if code == WIDE then
    local is_key = cell.text:find("^[0-9#*]$") and select(2, char_at(text, at + #char)) == 0x20E3
    return cell.last == cell.base and cell.base ~= ""
      and (is_key or is_emoji(cell.base) or chars.width(cell.base .. char) > chars.width(cell.base)) or false
  end
  if code == JOINER then return is_emoji(cell.base) and cell.last ~= char and is_emoji((char_at(text, at + #char))) end
  if code >= 0x1F3FB and code <= 0x1F3FF and cell.text ~= "" then return cell.last == cell.base and is_emoji(cell.base) end
  return has_sign(code) and not (cell.marks[char] or cell.text == "" and is_one_cell("a" .. char))
end

function M.written(text, longest)
  longest = longest or LONGEST_LINE
  local out, is_same = {}, #text <= longest
  text = text:sub(1, longest)
  local cell, at = new_cell(), 1
  while at <= #text do
    local char, code = char_at(text, at)
    local flag = cell.text == FLAG and flag_at(text, at)
    if code == 0x20 or flag then
      char, cell = flag or char, new_cell()
      out[#out + 1] = char
    elseif code and code > 0x20 and code < 0x7F then
      cell = { text = char, base = char, last = char, marks = {} }
      out[#out + 1] = char
    else
      if code and cell.text ~= "" and not is_one_cell(cell.text .. char) then cell = new_cell() end
      if code and is_shown(text, at, char, code, cell) then
        local is_mark = cell.text ~= "" and is_one_cell("a" .. char)
        if is_mark then cell.marks[char] = true else cell.base, cell.marks = char, {} end
        cell.text, cell.last = cell.text .. char, char
        out[#out + 1] = char
      else
        is_same, cell = false, new_cell()
        out[#out + 1] = code and ("<%04x>"):format(code) or ("<%02x>"):format(char:byte())
      end
    end
    at = at + #char
  end
  return table.concat(out), is_same
end

function M.right_to_left(text)
  if not text:find("[\214-\224\239\240]") then return false end
  for _, code in ipairs(vim.fn.str2list(text, true)) do if within(TURNED, code) then return true end end
  return false
end

function M.short_name(name, title)
  local front, code = name:match("^(.-)%s+(%w%w%w%w)$")
  if front and title and (front == title or front == vim.trim(vim.fn.strcharpart(title, 0, NAMED_BY))) then return code end
  local text = M.written(name:sub(1, 200)):gsub("“", "'"):gsub("”", "'")
  if code and chars.width(text) > LONGEST_NAME then
    text = M.clipped(text:sub(1, -#code - 1), LONGEST_NAME - #code - 1) .. " " .. code
  end
  return "“" .. M.clipped(text, LONGEST_NAME) .. "”"
end

local function cells_of(text, group, out)
  for _, char in ipairs(chars.clusters(text)) do out[#out + 1] = { char, group } end
  return out
end

function M.figure(now, state_look, room, reserve)
  local pose = now.phase == "running" and (WORKING[now.work] or THINKING) or POSES[now.phase]
  if now.phase == "finished" and state_look == "done" then pose = CONTENT end
  local group = now.phase == "away" and "StrapsOrgFaint" or now.phase == "failed" and look.state("failed") or look.gradient("Cinch", 1)
  if not pose then return {} end
  local out = cells_of(pose, group, {})
  if #out > room then return {} end
  local shown = math.min(now.children, MOST_CHILDREN)
  local more = now.children > shown and "+" .. now.children - shown or ""
  if shown == 0 or #out + 1 + 3 * shown + #more + (reserve or 0) > room then return out end
  out[#out + 1] = { " " }
  for index = 1, shown do cells_of("(•)", "StrapsOrg" .. LANES[index], out) end
  return cells_of(more, "StrapsOrgDim", out)
end

function M.second(figure)
  for first, second in pairs(SECOND) do if vim.startswith(figure, first) then return second .. figure:sub(#first + 1) end end
end

local function rows_of(text, width)
  local out, is_whole = {}, true
  for _, line in ipairs(vim.split(text, "\n")) do
    local shown, same = M.written(line)
    is_whole = is_whole and same
    local row, used, has_text = "│ ", chars.width("│ "), false
    for _, char in ipairs(chars.clusters(shown)) do
      local size = chars.width(char)
      if has_text and used + size > width then
        out[#out + 1] = row
        row, used = "│↪ ", chars.width("│↪ ")
      end
      row, used, has_text = row .. char, used + size, true
      if #out > TEXT_ROWS then return out, false end
    end
    out[#out + 1] = row
    if #out > TEXT_ROWS then return out, false end
  end
  return out, is_whole
end

local function key_of(name)
  local actions = package.loaded["straps-org.actions"]
  local action = type(actions) == "table" and actions.by_name and actions.by_name[name]
  return action and action.keys[1] and config.options().prefix .. action.keys[1]
end

local function hints_of(request, is_whole)
  local list = { { "agent_allow", is_whole and "allow" or "review" }, { "agent_deny", "deny" } }
  if request.kind == "question" then list = { { "agent_open", "answer in the session" } } end
  local out = {}
  for _, each in ipairs(list) do
    local key = key_of(each[1])
    out[#out + 1] = key and { "  " .. key, "StrapsOrgSoon" } or nil
    out[#out + 1] = { (key and " " or "  ") .. each[2], "StrapsOrgAskText" }
  end
  return out
end

function M.view_hint(request)
  local name = request.kind == "question" and "agent_open" or "agent_allow"
  local key = key_of(name)
  return key and { { "  " .. key, "StrapsOrgSoon" }, { request.kind == "question" and " answer" or " review" } } or {}
end

local function width_of(chunks)
  local width = 0
  for _, chunk in ipairs(chunks) do width = width + chars.width(chunk[1]) end
  return width
end

function M.tug(name, width)
  local strap = require("straps-org.strap")
  local you, cinch = "⟦ you ⟧", "⟦ " .. name .. " ⟧"
  local most, cell = math.min(width, WIDEST_TUG) - chars.width(you .. "◆"), chars.width("━")
  local room = most - chars.width(cinch)
  if room < 4 then
    cinch = "⟦>╸<⟧"
    room = most - chars.width(cinch)
  end
  room = math.max(0, math.floor(room / cell))
  local left = math.floor(room / 2) * cell
  room = room * cell
  local out = { { you, look.gradient("You", 1) } }
  vim.list_extend(out, strap.band("You", "━", 0, left, left))
  out[#out + 1] = { "◆", look.state("waiting") }
  vim.list_extend(out, strap.band("Cinch", "═", 0, room - left, room - left))
  out[#out + 1] = { cinch, look.gradient("Cinch", look.STEPS) }
  return out
end

local function fitted(line, width)
  local out, left, is_cut = {}, width, false
  for _, chunk in ipairs(line) do
    local text, fits = M.clipped(chunk[1], left)
    is_cut = is_cut or not fits
    left = left - chars.width(text)
    out[#out + 1] = { text, { "StrapsOrgAsk", chunk[2] } }
  end
  out[#out + 1] = { (" "):rep(math.max(0, left)), "StrapsOrgAsk" }
  return out, is_cut
end

local function request_lines(request, name, width, is_whole)
  local title, same = M.written(request.title or "")
  same = same and not M.right_to_left((request.title or "") .. (request.text or ""))
  local lines, text = { { { "◆ ", look.state("waiting") }, { title, "StrapsOrgAskText" } } }, request.text or ""
  is_whole = is_whole and same
  if request.answerable and text ~= "" then
    local first, rest = text:match("^([^\n]*)\n(.*)$")
    local rows, all = rows_of(first == request.title and rest or text, width)
    is_whole = is_whole and all
    for index = 1, math.min(#rows, TEXT_ROWS) do lines[#lines + 1] = { { rows[index], "StrapsOrgAskDim" } } end
    if #rows > TEXT_ROWS then lines[#lines][1] = { "│ … the text goes on", "StrapsOrgSoon" } end
  end
  local hints = hints_of(request, is_whole)
  local size = width_of(hints)
  if width - size >= 24 then
    lines[#lines + 1] = vim.list_extend(M.tug(name, width - size - 1), hints)
  else
    if width >= 16 then lines[#lines + 1] = M.tug(name, width) end
    lines[#lines + 1] = hints
  end
  for index, line in ipairs(lines) do
    local is_cut
    lines[index], is_cut = fitted(line, width)
    is_whole = is_whole and not is_cut
  end
  return lines, is_whole
end

function M.request(request, name, width)
  local can_be_whole = request.kind == "permission" and request.answerable == true and
    not require("straps-org.agents").is_file_edit(request.text or "")
  local lines, is_whole = request_lines(request, name, width, can_be_whole)
  if can_be_whole and not is_whole then lines = request_lines(request, name, width, false) end
  return lines, is_whole
end

function M.below(outline, heading, path)
  if heading.subtree_end == heading.section_end then return {}, {} end
  local records, plan = require("straps-org.records").all(), package.loaded["straps-org.plan"]
  local paused = plan and plan.paused_id(path)
  if #records == 0 and not paused then return {}, {} end
  local counts, agents = { waiting = 0, running = 0 }, require("straps-org.agents")
  local function is_below(each) return each.row > heading.row and each.row < heading.subtree_end end
  for _, record in ipairs(records) do
    for _, each in ipairs(address.holders(outline, record.id)) do
      if is_below(each) and M.is_place(record, path, outline, each) then
        local ok, now = pcall(agents.of, record.id)
        if ok and now and record.id == paused and now.phase == "waiting" then paused = nil end
        if ok and now and counts[now.phase] then counts[now.phase] = counts[now.phase] + 1 end
      end
    end
  end
  if paused and vim.iter(address.holders(outline, paused)):any(is_below) then counts.waiting = counts.waiting + 1 end
  local long, short = {}, {}
  for _, each in ipairs({ { "waiting", "◆" }, { "running", "●" } }) do
    local count, group = counts[each[1]], look.state(each[1])
    if count > 0 then
      long[#long + 1] = { ("  %s %d below"):format(each[2], count), group }
      short[#short + 1] = { (" %s%d"):format(each[2], count), group }
    end
  end
  return long, short
end

return M
