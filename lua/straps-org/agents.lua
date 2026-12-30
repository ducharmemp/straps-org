local address = require("straps-org.address")
local approval = require("straps-org.approval")
local approval_question = require("straps-org.approval_question")
local calendar = require("straps-org.calendar")
local chars = require("straps-org.chars")
local cinch = require("straps-org.cinch")
local classifier = require("straps-org.classifier")
local clock = require("straps-org.clock")
local config = require("straps-org.config")
local date = require("straps-org.date")
local disk = require("straps-org.disk")
local edit = require("straps-org.edit")
local index = require("straps-org.index")
local limits = require("straps-org.limits")
local logbook = require("straps-org.logbook")
local look = require("straps-org.look")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local records = require("straps-org.records")
local request_text = require("straps-org.request")
local schedule = require("straps-org.schedule")
local sessions = require("straps-org.sessions")
local when = require("straps-org.when")

local M = {}
local api, fn = vim.api, vim.fn

local NS = api.nvim_create_namespace("straps-org-agents")
local LETTERS = "abcdefghijklmnopqrstuvwxyz0123456789"
local LATER = { timeout = true, disk_changed = true, not_writable = true, unsaved = true, denied = true, missing = true, cancelled = true,
  elsewhere = true }
local MOVES = 3
local READINGS = 3
local LOOK_AFTER = 300
local ADRIFT = "The agent of this heading is not in this Neovim. Another Neovim may still work on it"
local PARTS = { "state", "earlier", "note", "clock" }
local PART_WORDS = { state = "the state", earlier = "the end of the earlier clock line", note = "the note", clock = "the clock" }
local FRAME = { " ⟦ ", " ⟧━━ " }
local LONGEST_REASON, LONGEST_BEGINNING = 160, 50
local SESSION_NAME = "^(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)(%d%d)"
local TURNED = " ! Some text here is written from right to left. The terminal can show it in another order"
local PHASE_WORDS = { finished = "done", failed = "failed", stopped = "stopped", running = "running", waiting = "waiting" }

M.QUIET = 400
M.STANDS = 200
M.WAKE = 100

local kit, question, plan
local works, chosen, asking, is_seen = {}, {}, {}, nil
local listening = false
local consider, refresh, advance, listen

local function say(text, level) messages.answer("Org: " .. text, level) end
local function show(text, level) messages.show("Org: " .. text, level) end

local function tools_kit()
  if not kit then require("straps-org.actions") end
  return kit
end

local function guarded(run)
  return function(...) return tools_kit().guard(run, ...) end
end

local function one_line(text) return vim.trim((text:gsub("[%c%s]+", " "))) end

local function property(outline, heading, name)
  return heading and parse.property(parse.properties(outline, heading), name)
end

local function id_of(outline, heading)
  local id = property(outline, heading, "ID")
  return id and id:find("%S") and id or nil
end

local function record_at(outline, heading, path)
  local id, agent = id_of(outline, heading), property(outline, heading, "AGENT")
  local record = id and records.of_id(id)
  if record and cinch.standing(record, path, outline, heading) == "copy" then return nil end
  return record and (not agent or agent == record.name) and record or nil
end

local function readable(text)
  if not text:find("[^\t\32-\126]") then return text, true end
  local parts, is_same = {}, true
  for _, part in ipairs(vim.split(text, "\t", { plain = true })) do
    local shown, same = cinch.written(part, #part)
    parts[#parts + 1], is_same = shown, is_same and same
  end
  return table.concat(parts, "\t"), is_same
end

local function word_for(outline, phase)
  local word = config.options().agents.states[PHASE_WORDS[phase]]
  return word ~= "" and outline.settings.states[word] and word or nil
end

local function origin_of(session, id, agent)
  local work = works[session]
  if work and work.record.id == id then return work.record, work.title end
  local last = sessions.last_heading(session, id)
  if not last then return nil end
  last.name = agent
  local outline = last.line and parse.outline({ last.line }, config.for_lines({ last.line }, last.file))
  return last, outline and outline.headings[1] and one_line(address.title(outline.headings[1])) or nil
end

local function start_of(session)
  local year, month, day, hour, minute, second = vim.fs.basename(sessions.path(session) or ""):match(SESSION_NAME)
  if not year then return "", "start not known" end
  return year .. month .. day .. hour .. minute .. second, ("%s-%s-%s %s:%s"):format(year, month, day, hour, minute)
end

local function sessions_at(path, outline, heading)
  local id, agent, out = id_of(outline, heading), property(outline, heading, "AGENT"), {}
  path = paths.resolve(path) or path
  for _, session in ipairs(id and sessions.list() or {}) do
    if sessions.heading_id(session) == id and not sessions.parent(session) then
      local origin, title = origin_of(session, id, agent)
      if not origin or origin.file == path or cinch.standing(origin, path, outline, heading) ~= "copy" then
        out[#out + 1] = { session = session, start = start_of(session), file = origin and origin.file, title = title }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.start ~= b.start then return a.start > b.start end
    return a.session > b.session
  end)
  return out
end

local function session_among(list, session)
  return vim.iter(list):find(function(each) return each.session == session end)
end

local function origin_words(own, path)
  if not own or not own.file then return ", and the file of its heading is not known" end
  if own.file == (paths.resolve(path) or path) then return "" end
  return (', last used for "%s" in %s'):format(own.title or "", own.file)
end

local function choice_text(each, path)
  local text = one_line(sessions.last_text(each.session) or "")
  local beginning = vim.trim(fn.strcharpart(text, 0, LONGEST_BEGINNING)) .. (fn.strchars(text) > LONGEST_BEGINNING and "…" or "")
  local place = not each.file and "  file not known" or each.file ~= path and "  " .. fn.fnamemodify(each.file, ":~") or ""
  return ("%s  %s%s"):format(select(2, start_of(each.session)), text == "" and "no message" or (readable(beginning)), place)
end

local WINDOW = { wrap = true, linebreak = false, smoothscroll = true, winhighlight = "NormalFloat:Normal", winfixbuf = true, scrolloff = 0,
  sidescrolloff = 0, showbreak = "NONE", fillchars = "eob: ", signcolumn = "no", foldenable = false, virtualedit = "none" }
local BUFFER = { bufhidden = "wipe", buftype = "nofile", buflisted = false, swapfile = false, modifiable = false, tabstop = 8,
  vartabstop = "", filetype = "", syntax = "" }
local HIDES_NOTHING = { cursorline = true, cursorlineopt = true, cursorcolumn = true, colorcolumn = true, spell = true, statusline = true,
  winfixheight = true, winfixwidth = true, winfixbuf = true, buflisted = true, swapfile = true, bufhidden = true, filetype = true }
local SET_ONCE = { scrolloff = true, sidescrolloff = true, number = true, relativenumber = true, numberwidth = true }
local LEFT_ALONE = { scroll = true }

local function question_options()
  local out = { { "display", "lastline", {} } }
  for name, info in vim.spairs(api.nvim_get_all_options_info()) do
    if info.scope == "win" and not LEFT_ALONE[name] then
      local value = WINDOW[name]
      if value == nil then value = info.default end
      out[#out + 1] = { name, value, "win" }
    end
  end
  for name, value in vim.spairs(BUFFER) do out[#out + 1] = { name, value, "buf" } end
  return out
end

local function put_right(win, buf, rows, lines, wanted)
  local hid = false
  for _, each in ipairs(wanted) do
    local name, value, kind = each[1], each[2], each[3]
    local at = kind == "win" and { win = win, scope = "local" } or kind == "buf" and { buf = buf } or {}
    if api.nvim_get_option_value(name, at) ~= value then
      api.nvim_set_option_value(name, value, at)
      hid = hid or not HIDES_NOTHING[name] and ("the option %s"):format(name)
    end
  end
  if not vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), lines) then
    vim.bo[buf].modifiable = true
    calendar.write(buf, NS, rows)
    vim.bo[buf].modifiable = false
    hid = hid or "the text"
  end
  return hid
end

local function first_byte(from, stop, is_wanted)
  while from < stop do
    local middle = math.floor((from + stop) / 2)
    if is_wanted(middle) then stop = middle else from = middle + 1 end
  end
  return from
end

local function row_stands(win, line, text, from, stop)
  local parts = chars.clusters(text:sub(from, stop - 1))
  return vim.iter({ 0, 1, 2, -1, -2 }):any(function(shift)
    local at = from
    return vim.iter(parts):all(function(char)
      local place = fn.screenpos(win, line, at)
      at = at + #char
      return fn.screenstring(place.row, place.col + shift) == (char == "\t" and " " or char)
    end)
  end)
end

local function shown_part(win, line, text, skip, lowest)
  local stop = math.max(1, #text) + 1
  local function row_of(byte) return fn.screenpos(win, line, byte).row end
  local from = skip == 0 and 1 or first_byte(1, stop, function(byte) return fn.virtcol({ line, byte }, true, win)[1] > skip end)
  local past = first_byte(from, stop, function(byte) return row_of(byte) == 0 end)
  if past == from then return from, from end
  local top, bottom = row_of(from), row_of(past - 1)
  local first = skip == 0 and from or first_byte(from, past, function(byte) return row_of(byte) > top end)
  local last = first_byte(first, past, function(byte) return row_of(byte) == bottom end)
  return first, (bottom < lowest or row_stands(win, line, text, last, past)) and past or last
end

local function with_range(ranges, from, stop)
  local out = {}
  for _, each in ipairs(ranges) do
    if each[2] < from or each[1] > stop then out[#out + 1] = each else from, stop = math.min(from, each[1]), math.max(stop, each[2]) end
  end
  out[#out + 1] = { from, stop }
  table.sort(out, function(a, b) return a[1] < b[1] end)
  return out
end

local function open_question(rows, options)
  if question then question.finish(nil) end
  local function turns(row) return vim.iter(row):any(function(chunk) return cinch.right_to_left(chunk[1]) end) end
  local first = { { { " " .. options.does, "StrapsOrgTitle" } } }
  if cinch.right_to_left(options.heading or "") or vim.iter(rows):any(turns) then first[2] = { { TURNED, "StrapsOrgLate" } } end
  rows = vim.list_extend(first, rows)
  look.setup()
  local buf = api.nvim_create_buf(false, true)
  calendar.write(buf, NS, rows)
  local lines, wanted = api.nvim_buf_get_lines(buf, 0, -1, false), question_options()
  local edge, back = look.gradient("Cinch", 1), api.nvim_get_current_win()
  local width, height = math.max(20, math.min(100, vim.o.columns - 4)), 0
  for _, line in ipairs(lines) do
    height = height + math.max(1, math.ceil(fn.strdisplaywidth(line) / width))
  end
  height = math.max(3, math.min(height, vim.o.lines - 6))
  local title = options.title .. (options.heading and ": " or "")
  local room = width - api.nvim_strwidth(FRAME[1] .. title .. FRAME[2])
  title = title .. (options.heading and cinch.clipped((readable(options.heading)), math.max(0, room)) or "")
  vim.cmd("stopinsert")
  local display = vim.o.display
  local win = api.nvim_open_win(buf, true, { relative = "editor", row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.floor((vim.o.columns - width) / 2), width = width, height = height, style = "minimal", border = "rounded", zindex = 70,
    title = { { FRAME[1], edge }, { title, "StrapsOrgTitle" }, { FRAME[2], edge } } })
  put_right(win, buf, rows, lines, wanted)
  wanted = vim.tbl_filter(function(each) return not SET_ONCE[each[1]] end, wanted)
  local starts, size = {}, 0
  for number, line in ipairs(lines) do starts[number], size = size, size + math.max(1, #line) end
  local self = { ready = false, shown = {}, told = {}, group = api.nvim_create_augroup("StrapsOrgQuestion", { clear = true }) }
  question = self
  local listener, timer = api.nvim_create_namespace("straps-org-early-keys"), vim.uv.new_timer()

  function self.finish(key)
    if self.closed then return end
    self.closed, question = true, nil
    vim.on_key(nil, listener)
    timer:stop()
    timer:close()
    pcall(api.nvim_del_augroup_by_id, self.group)
    vim.o.display = display
    if api.nvim_win_is_valid(back) and api.nvim_get_current_win() == win then api.nvim_set_current_win(back) end
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    options.on_answer(key)
  end

  local function unseen()
    local left = size
    for _, each in ipairs(self.shown) do left = left - (each[2] - each[1]) end
    return left
  end

  local function draw_footer()
    if self.closed then return end
    local footer, left = {}, unseen()
    local rest = ("show the rest (%d%%)"):format(math.ceil(100 * left / size))
    if not self.ready then
      footer[1] = { " keys work in a moment ", "StrapsOrgDim" }
    else
      for _, each in ipairs(options.keys) do
        footer[#footer + 1] = { (" %s "):format(each[1]), "StrapsOrgSoon" }
        footer[#footer + 1] = { (each.whole and left > 0 and rest or each[2]) .. " ", "StrapsOrgDim" }
      end
    end
    local room = width
    for _, chunk in ipairs(footer) do
      if api.nvim_strwidth(chunk[1]) > room then chunk[1] = chunk[1]:gsub(" %(%d+%%%)", "") end
      chunk[1] = cinch.clipped(chunk[1], room)
      room = room - api.nvim_strwidth(chunk[1])
    end
    api.nvim_win_set_config(win, { footer = footer })
  end

  local note_shown

  local function check_options()
    local hid = not self.closed and api.nvim_win_is_valid(win) and put_right(win, buf, rows, lines, wanted)
    if not hid then return true end
    self.shown, self.changed = {}, vim.uv.now()
    api.nvim_win_call(win, function() vim.cmd("normal! gg0") end)
    vim.cmd("redraw")
    draw_footer()
    if not self.told[hid] then show(hid .. " of the question window was changed, so the text is shown again from its start") end
    self.told[hid] = true
    note_shown()
    return false
  end

  local function add_shown()
    local view, info = api.nvim_win_call(win, fn.winsaveview), fn.getwininfo(win)[1]
    for line = view.topline, math.min(#lines, fn.line("w$", win) + 1) do
      local from, stop = shown_part(win, line, lines[line], line == view.topline and view.skipcol or 0, info.winrow + info.height)
      if from < stop then self.shown = with_range(self.shown, starts[line] + from, starts[line] + stop) end
    end
    draw_footer()
  end

  local function view_now()
    local view, info = api.nvim_win_call(win, fn.winsaveview), fn.getwininfo(win)[1]
    return { view.topline, view.skipcol, info.width, info.height, info.textoff, vim.o.columns, vim.o.lines }
  end

  function note_shown()
    self.looks, self.is_waiting = (self.looks or 0) + 1, true
    local this_look = self.looks
    local function look_after(time)
      vim.defer_fn(function()
        if self.closed or not api.nvim_win_is_valid(win) or this_look ~= self.looks or not check_options() or unseen() == 0 then return end
        vim.cmd("redraw")
        local before = self.view
        self.view = view_now()
        if time == 0 or not vim.deep_equal(before, self.view) then return look_after(M.STANDS) end
        self.is_waiting = false
        add_shown()
      end, time)
    end
    look_after(0)
  end

  local function show_end(info)
    local cells, top, rows = info.width - info.textoff, #lines + 1, 0
    while rows < info.height and top > 1 do
      top = top - 1
      rows = rows + api.nvim_win_text_height(win, { start_row = top - 1, end_row = top - 1 }).all
    end
    fn.winrestview({ topline = top, lnum = #lines, col = #lines[#lines], skipcol = math.max(0, rows - info.height) * cells })
  end

  local function show_unseen()
    local first = self.shown[1]
    local at, line = first and first[1] == 1 and first[2] or 1, #lines
    while starts[line] >= at do line = line - 1 end
    local info = fn.getwininfo(win)[1]
    local row = math.floor((fn.virtcol({ line, at - starts[line] }, true, win)[1] - 1) / (info.width - info.textoff))
    vim.wo[win][0].scrolloff = 0
    local rest = api.nvim_win_text_height(win, { start_row = line - 1, start_vcol = row * (info.width - info.textoff) }).all
    if rest < info.height and self.aligned_at ~= at then
      self.aligned_at = at
      show_end(info)
    else
      fn.winrestview({ topline = line, lnum = line, col = at - starts[line] - 1,
        skipcol = math.max(0, row - 1) * (info.width - info.textoff) })
    end
    note_shown()
  end

  local function wait_for_quiet()
    timer:stop()
    timer:start(M.QUIET, 0, vim.schedule_wrap(function()
      if self.closed or self.ready then return end
      if not api.nvim_win_is_valid(win) then return self.finish(nil) end
      if fn.getchar(1) ~= 0 then
        while fn.getchar(0) ~= 0 do end
        return wait_for_quiet()
      end
      self.ready = true
      vim.on_key(nil, listener)
      vim.cmd("redraw")
      check_options()
      draw_footer()
    end))
  end

  vim.on_key(function()
    wait_for_quiet()
    return ""
  end, listener)
  local function map(key, run) vim.keymap.set("n", key, run, { buffer = buf, nowait = true }) end
  map("y", "<Nop>")
  for _, each in ipairs(options.keys) do
    map(each[1], function()
      if not self.ready then return end
      check_options()
      if each.whole and self.changed and vim.uv.now() - self.changed < M.QUIET then return end
      if each.whole and unseen() > 0 then return (self.is_waiting and note_shown or show_unseen)() end
      self.finish(each[1])
    end)
  end
  for _, key in ipairs({ "q", "<Esc>", "<C-c>" }) do map(key, function() if self.ready then self.finish("closed") end end) end
  api.nvim_create_autocmd("WinScrolled", { group = self.group, callback = function() note_shown() end })
  api.nvim_create_autocmd({ "WinLeave", "BufWipeout" }, { group = self.group, buffer = buf, callback = function()
    vim.schedule(function() self.finish(nil) end)
  end })
  draw_footer()
  note_shown()
  wait_for_quiet()
end

local function fact(name, text, group) return { { (" %-10s"):format(name), "StrapsOrgDim" }, { (readable(text)), group } } end
local function warning(text) return { { " ! " .. readable(text), "StrapsOrgLate" } } end

local function listed(set)
  local names = vim.tbl_keys(set)
  table.sort(names)
  return #names > 0 and table.concat(names, ", ") or "none"
end

local function project_warning(path, directory)
  local markers = { ".git", ".jj" }
  local top, here = vim.fs.root(path, markers), vim.fs.root(directory, markers)
  if top and top ~= here then return ("The file belongs to another project: %s"):format(top) end
  if not top and vim.fs.relpath(directory, path) == nil then return "The file is not in this directory" end
end

local function limit_rows(view)
  local held, rows = view.limits, {}
  local model, provider = sessions.model(view.session)
  local text = model and ("%s (%s)"):format(held.model or model, provider) or held.model or "none. " .. tostring(provider)
  rows[#rows + 1] = fact("Model", text)
  local has_lua = limits.includes(held, "lua") and (held.tools ~= nil or classifier.missing() == nil)
  local all = not held.budget and "all that Straps permits" or has_lua and "all except define" or "all except lua and define"
  rows[#rows + 1] = fact("Tools", held.tools and listed(held.tools) or all)
  rows[#rows + 1] = fact("Budget", held.budget and ("%d tokens from now on, with all child sessions"):format(held.budget) or "none")
  local has_exec = limits.includes(held, "exec")
  if (held.tools or held.budget) and (has_exec or has_lua) then
    local front = has_exec and has_lua and "exec and lua are allowed. Shell commands and Lua code"
      or has_exec and "exec is allowed. A shell command" or "lua is allowed. Lua code"
    rows[#rows + 1] = warning(front .. " can read and change files, use the network and start other programs, "
      .. "and these limits do not hold for them")
  end
  if held.model and limits.includes(held, "spawn") then rows[#rows + 1] = warning("Child sessions can use another model") end
  return rows
end

local function place_warnings(view)
  local rows = {}
  if view.project then rows[#rows + 1] = warning(view.project) end
  if view.protected then
    local text = "The path is protected (%s). With yes, the plugin writes state, clock and usage there"
    rows[#rows + 1] = warning(text:format(view.protected))
  end
  return rows
end

local function session_words(view)
  return ('the open session "%s"%s'):format(one_line(sessions.title(view.session) or ""), view.target.origin or "")
end

local function keeps_state(heading, id, path) return plan ~= nil and heading.done == true and plan.keeps_state(id, path) end

local function rows_of(view)
  local rows = {
    fact("File", view.path),
    fact("Session", view.session and session_words(view) or "a new one"),
    fact("Directory", view.directory),
  }
  if view.target.is_step then rows = {} end
  if view.scheduled then
    if view.way == "assign" then
      rows[#rows + 1] = fact("Scheduled", schedule.fact_text(view.scheduled))
    elseif view.scheduled.is_due then
      rows[#rows + 1] = warning(("The task is %s. Yes counts for this date too, so it does not ask again"):format(
        schedule.fact_text(view.scheduled)))
    end
    rows[#rows + 1] = fact("End", "the agent is taken back, with or without DONE, so that the next date can come")
    if view.limits.tools and not view.limits.tools.edit and not view.limits.tools.org_update then
      rows[#rows + 1] = warning("TOOLS has no org_update, so the agent cannot write its result or set DONE")
    end
  elseif view.schedule_problem then
    rows[#rows + 1] = warning(view.schedule_problem .. ". No date starts this heading")
  end
  local state = view.way == "assign" and not view.target.is_step
    and request_text.state(view, word_for(view.outline, "finished"), keeps_state(view.heading, view.id, view.path))
  if state then rows[#rows + 1] = fact("State", state) end
  vim.list_extend(rows, limit_rows(view))
  if view.typed then rows[#rows + 1] = fact("Message", "The heading's text is not sent again") end
  if view.is_unattended then vim.list_extend(rows, approval_question.rows(view, fact, warning)) end
  if view.new_budget then
    rows[#rows + 1] = warning(("The budget of %d tokens was used up. With yes, the heading gets a new full budget"):format(view.new_budget))
  end
  if not view.target.is_step then vim.list_extend(rows, place_warnings(view)) end
  for _, each in ipairs(view.reopened) do
    rows[#rows + 1] = fact("Clock", ("the open line from %s is closed at %s"):format(date.format(each.start), date.format(each.time)))
  end
  if view.done then rows[#rows + 1] = warning("The heading is done") end
  if view.adrift then rows[#rows + 1] = warning(ADRIFT) end
  if #view.unanswered > 0 then rows[#rows + 1] = warning("The session has text without an answer, so the agent reads it too") end
  if #view.queued > 0 then
    rows[#rows + 1] = warning("Messages wait in the session, and the agent reads them too. They are below the text")
  end
  local text = {}
  vim.list_extend(rows, view.warnings or {})
  vim.list_extend(text, view.check_rows or {})
  local function add(title, lines)
    local count = #lines == 1 and "1 line" or #lines .. " lines"
    vim.list_extend(text, { { { "" } }, { { (" %s, %s:"):format(title, count), "StrapsOrgTitle" } } })
    for number, line in ipairs(lines) do
      local shown, is_same = readable(line)
      text[#text + 1] = { { shown } }
      if not is_same and not view.hides[title] then
        view.hides[title] = true
        rows[#rows + 1] = warning(("Line %d below \"%s\" has characters that are not visible here. They are shown as numbers")
          :format(number, title))
      end
    end
  end
  view.hides = {}
  if #view.unanswered > 0 then add("This text is in the session without an answer", view.unanswered) end
  add("This text is sent", view.message)
  for number, each in ipairs(view.queued) do add(("Waiting message %d, from %s"):format(number, each.from), each.lines) end
  return vim.list_extend(rows, text)
end

local function minute_of(given)
  return { year = given.year, month = given.month, day = given.day, hour = given.hour or 0, minute = given.minute or 0 }
end

local function minute_key(given) return date.format(minute_of(given)) end

local function closed_lines(outline, heading)
  local out = {}
  for _, each in ipairs(clock.scan(outline).clocks) do
    local key = each.at == heading.index and each.stop and minute_key(each.start)
    if key then out[key] = (out[key] or 0) + 1 end
  end
  return out
end

local function lines_in(work, outline, heading, stop)
  local started, own, foreign, left, closed = work.record.clock_start, {}, {}, {}, closed_lines(outline, heading)
  local current = started and minute_key(started)
  local open = logbook.open_clocks(outline, parse.section(outline, heading))
  for key, before in pairs(work.closed_before) do left[key] = before + 1 - (closed[key] or 0) end
  local is_open, free = current and (left[current] or 0) > 0, {}
  for _, each in ipairs(open) do
    local key = each.start.valid and minute_key(each.start)
    free[key] = (free[key] or work.users[key] and -1 or 0) + 1
  end
  for _, each in ipairs(open) do
    local key = each.start.valid and minute_key(each.start)
    if (key == current or work.ends[key]) and free[key] > 0 and (left[key] or 0) > 0 then
      left[key], free[key] = left[key] - 1, free[key] - 1
      own[#own + 1] = { start = each.start, row = each.row, time = work.ends[key] or stop, is_current = key == current }
    else
      foreign[#foreign + 1] = each
    end
  end
  local only, is_agents = open[1], property(outline, heading, "AGENT") == work.record.name
  if is_open and is_agents and #open == 1 and #own == 0 and only.start.valid and not next(work.users) then
    local time, start = work.ends[current] or stop, date.epoch(only.start)
    if start < date.epoch(started) or start > date.epoch(time) then
      own, foreign = { { start = only.start, row = only.row, time = time, is_current = true } }, {}
    end
  end
  for _, each in ipairs(own) do if not date.span(each.start, each.time) then each.time = minute_of(each.start) end end
  return own, foreign
end

local function clock_ends(own, at, is_current)
  local out, seen = {}, {}
  for _, each in ipairs(own) do
    local key = minute_key(each.start)
    if not seen[key] and (is_current == nil or each.is_current == is_current) then
      seen[key], out[#out + 1] = true, { op = "clock_out", at = at, start = minute_of(each.start), time = each.time }
    end
  end
  return out
end

local function relatives(outline, heading)
  local out, above = {}, heading.parent
  while above do
    out[#out + 1] = { heading = above, name = "the parent" }
    above = above.parent
  end
  local position = heading.index + 1
  while outline.headings[position] and outline.headings[position].row < heading.subtree_end do
    out[#out + 1] = { heading = outline.headings[position], name = "the child" }
    position = position + 1
  end
  return out
end

local function has_agent(outline, heading, path)
  local record = record_at(outline, heading, path)
  return property(outline, heading, "AGENT") ~= nil or record ~= nil and record.is_busy == true
end

local function facts_of_file(target, path, directory)
  local facts = target.facts or {}
  if facts.path ~= path then
    facts.path, facts.project = path, project_warning(path, directory)
    facts.protected, facts.has_protected = paths.protected(path)
  end
  return facts
end

local function busy_words(record, view)
  local work = works[record.session]
  local standing, file = cinch.standing(record, view.path, view.outline, view.heading)
  if standing == "copy" then
    if file then return ("an agent works on the heading with this ID in %s"):format(file) end
    return ("an agent works on a heading with this ID. It started in %s, and the heading is not found there now"):format(record.file)
  end
  if work and work.blocked and not next(work.active) then
    return "the end of its last run is not written yet. Save the file of the heading first"
  end
  return "an agent works on this heading already"
end

local function refusal(view, target, facts)
  local outline, heading = view.outline, view.heading
  local record = records.of_id(view.id)
  if record and record.is_busy then return busy_words(record, view) end
  if target.way == "assign" and property(outline, heading, "AGENT") then
    return "this heading has an agent already. Release it, or continue it"
  end
  for _, each in ipairs(relatives(outline, heading)) do
    if has_agent(outline, each.heading, view.path) then return ('%s "%s" has an agent'):format(each.name, address.title(each.heading)) end
  end
  if view.has_clock then return "stop the clock first" end
  if #view.limits.problems > 0 then return "the limits cannot be used. " .. table.concat(view.limits.problems, ". ") end
  local lua_problem = limits.lua_problem(view.limits)
  if lua_problem then return lua_problem end
  if (view.limits.tools or view.limits.budget) and not sessions.set_guard() then
    return "this heading has limits, but Straps started before the guard for them was there. Load straps-org before the first session"
  end
  if view.session and sessions.running(view.session) then return "the session of this heading runs" end
  local held = target.way == "assign" and not target.is_step and plan and plan.refusal_to_assign(view.id, view.path)
  if held then return held end
  local unclear = target.way == "assign" and view.scheduled and schedule.refusal(view.scheduled)
  if unclear then return unclear end
  local other = not target.is_step and plan and plan.other_at_work(view.id, view.path)
  if other then
    return ('the session of "%s" is working, and a plan runs one step at a time. Wait for its end, or stop it there'):format(other)
  end
  if view.session and sessions.unsent(view.session) then
    return "the session of this heading holds text that you did not send. Open the session, and send the text or delete it"
  end
  if not facts.has_protected then return "Straps' list of protected paths is not available" end
  if facts.fits == nil then facts.fits, facts.problem = edit.check(view.path, { kind = "agent", session = view.session or 0 }) end
  if not facts.fits then return facts.problem.message, facts.problem.reason end
  if table.concat(view.message):find("\n", 1, true) then return "the heading has a NUL character, which cannot be shown" end
  local twice = address.told_twice(outline, view.id)
  if twice then return "the ID of this heading is in this file twice, " .. twice end
end

local function used_budget(work)
  local limits = work and (work.cause == "budget" or work.child_note) and work.record.limits
  return limits and limits.budget or nil
end

local function inspect(target)
  local entry = target.entry or index.read(target.path)
  if not entry then tools_kit().stop("the file is gone") end
  local ok, heading = address.find(entry.outline, target.address)
  if not ok then tools_kit().stop(heading.message) end
  if not heading then tools_kit().stop("the cursor is not in a heading") end
  local outline = entry.outline
  target.id = id_of(outline, heading) or target.id or address.new_id()
  local facts = facts_of_file(target, entry.path, fn.getcwd(-1, -1))
  local view = { target = target, way = target.way, path = entry.path, outline = outline, heading = heading, id = target.id,
    limits = limits.read(outline, heading), title = one_line(address.title(heading)), revisions = address.revisions(outline, heading),
    directory = fn.getcwd(-1, -1), protected = facts.protected, done = heading.done, session = target.session }
  view.adrift = target.way ~= "assign" and not record_at(outline, heading, entry.path) and property(outline, heading, "AGENT") ~= nil
  view.project = facts.project
  if not target.is_step and not (plan and plan.is_current(view.id, view.path)) then
    view.scheduled, view.schedule_problem = schedule.of(outline, heading, view.path, view.id)
  end
  view.typed = target.typed
  local first = view.typed and ("This message is about the heading with the ID %s in the Org file %s."):format(view.id, view.path)
    or ("Work on this heading of the Org file %s. Its ID is %s."):format(view.path, view.id)
  view.message = { first, "" }
  local starts_schedule = view.scheduled ~= nil and view.way == "assign"
  if starts_schedule then
    local more = view.scheduled.mode == "unattended" and " " .. schedule.REQUEST_UNATTENDED or ""
    vim.list_extend(view.message, { schedule.REQUEST .. more, "" })
  end
  local added = target.added
  if type(added) == "function" then added, view.warnings, view.check_rows = added(view) end
  if added then vim.list_extend(view.message, vim.list_extend(vim.list_slice(added), { "" })) end
  view.text = view.typed or request_text.text(outline, heading)
  vim.list_extend(view.message, view.text)
  view.judged_bytes = #table.concat(view.message, "\n")
  if starts_schedule then vim.list_extend(view.message, request_text.notes(view)) end
  view.is_unattended = starts_schedule and view.scheduled.mode == "unattended" and not target.is_alone
  if view.is_unattended and not view.scheduled.is_approved then view.approval_problem = approval.refusal(view) end
  local known = record_at(outline, heading, entry.path)
  view.new_budget = known and used_budget(works[known.session])
  local own, foreign = {}, logbook.open_clocks(outline, parse.section(outline, heading))
  if known and works[known.session] then own, foreign = lines_in(works[known.session], outline, heading, clock.now()) end
  view.reopened, view.has_clock = own, #foreign > 0
  view.unanswered = view.session and sessions.unanswered(view.session) or {}
  view.queued = view.session and sessions.queued(view.session) or {}
  view.refused, view.refusal_code = refusal(view, target, facts)
  view.rows = rows_of(view)
  return view
end

local function same(a, b)
  return vim.deep_equal(a.revisions, b.revisions) and limits.same(a.limits, b.limits) and vim.deep_equal(a.rows, b.rows)
end

local function tell(work, text)
  if work.told[text] then return end
  work.told[text] = true
  show(('"%s": %s'):format(work.title, text))
end

local function is_open(work) return records.of_session(work.session) == work.record end

local function is_alone(work) return work.scheduled ~= nil and work.scheduled.is_alone == true end

local function used(work)
  local usage = work.record.usage
  return ("%d requests, %d tokens in and %d out"):format(usage.requests, usage.input, usage.output)
end

local function phase_of(work)
  if not next(work.active) then return work.outcome end
  return next(work.requests) and "waiting" or "running"
end

local function push(work, step)
  step.now = step.now or clock.now()
  if not step.starts and step.waits == nil then step.stop = clock.after(work.mark) end
  table.insert(work.steps, step)
  refresh(work)
  advance(work)
end

local function judge(work)
  local phase = work.ending
  if not phase then return end
  work.ending = nil
  local entry = index.fresh(work.record.file)
  local found = entry and address.ids(entry.outline)[work.record.id] or {}
  local heading = #found == 1 and found[1] or nil
  schedule.ended(work.scheduled, phase, entry and entry.outline, heading, work.was_done, work.was_repeated)
end

local function close(work)
  judge(work)
  records.close(work.session)
  if work.attached then paths.detach(work.session, work.attached) end
  work.attached = nil
end

local function stop_all(work)
  local ok, problem = pcall(sessions.stop, work.session)
  if not ok then tell(work, "the run cannot be stopped: " .. tostring(problem)) end
end

local function runs(session)
  local ok, answer = pcall(sessions.running, session)
  return ok and answer == true
end

local function settle(work)
  if not is_open(work) or not work.record.has_ended or next(work.active) or #work.steps > 0 or work.starting then return end
  if work.renamed then return close(work) end
  push(work, {})
end

function refresh(work)
  if not is_open(work) then return end
  local record, phase, fields = work.record, phase_of(work), {}
  local before = record.phase
  local is_busy = next(work.active) ~= nil or #work.steps > 0 or work.starting == true
  if record.is_busy ~= is_busy then fields.is_busy = is_busy end
  if before ~= phase then fields.phase = phase end
  local changed = next(fields) ~= nil
  if changed then records.change(work.session, fields) end
  local waits = phase == "waiting" and before == "running" or phase == "running" and before == "waiting"
  if waits and config.options().agents.states.waiting ~= "" then push(work, { waits = phase == "waiting" }) end
  return changed
end

local function other_files(work)
  local files, all = {}, {}
  for _, place in ipairs(index.find_id(work.record.id)) do
    if place.path ~= work.record.file then
      all[place.path] = true
      if place.heading and property(place.entry.outline, place.heading, "AGENT") == work.record.name then files[place.path] = true end
    end
  end
  return vim.tbl_keys(files), next(all) ~= nil
end

local function holds(work, lines, path)
  local outline = parse.outline(lines, config.for_lines(lines, path))
  return vim.iter(address.ids(outline)[work.record.id] or {}):any(function(heading)
    return heading and property(outline, heading, "AGENT") == work.record.name
  end)
end

local function buffer_of(path)
  return vim.iter(api.nvim_list_bufs()):find(function(buf)
    local name = api.nvim_buf_get_name(buf)
    return api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and name ~= "" and paths.resolve(name) == path
  end)
end

local function has_heading(work, outline)
  return vim.iter(address.ids(outline)[work.record.id] or {}):any(function(heading) return heading ~= false end)
end

local function may_return(work)
  local file = work.record.file
  local buf, bytes = buffer_of(file), disk.read(file)
  if buf and vim.bo[buf].modified then return true end
  if not bytes then return vim.uv.fs_stat(file) ~= nil end
  local lines = disk.decode(bytes)
  return not lines or has_heading(work, parse.outline(lines, config.for_lines(lines, file)))
end

local function locate(work, step)
  local record = work.record
  local entry = index.fresh(record.file)
  local unread = not entry and vim.uv.fs_stat(record.file) ~= nil and step.missed ~= record.file
  if unread or entry and has_heading(work, entry.outline) then return record.file end
  if record.moved_to and record.moved_to ~= record.file then
    local bytes = disk.read(record.moved_to)
    if bytes and holds(work, disk.decode(bytes), record.moved_to) then return record.moved_to end
  end
  local files, foreign = other_files(work)
  if #files == 1 and index.status().complete then return files[1] end
  if #files > 1 then
    table.sort(files)
    return nil, "nothing was written, because the heading is in several files now: " .. table.concat(files, ", ")
  end
  if may_return(work) or not index.status().complete then return nil, "the heading is missing now", nil, true end
  if foreign then return nil, "nothing was written, because the heading has another agent now" end
  return nil, "the heading is gone, so its usage was not written: " .. used(work), true
end

local function heading_in(work, path)
  local entry = index.fresh(path or work.record.file)
  local found = entry and address.ids(entry.outline)[work.record.id] or {}
  return #found == 1 and found[1] or nil
end

local function learn(work, path)
  local heading = heading_in(work, path)
  if heading then work.state = heading.state or false end
end

local function outline_of(path)
  local entry = index.fresh(path)
  if entry then return entry.outline end
  local bytes = disk.read(path)
  local lines = bytes and disk.decode(bytes)
  return lines and parse.outline(lines, config.for_lines(lines, path))
end

local function open_words(start, row, path)
  return ("clock line from %s stays open on line %d of %s"):format(date.format(start), row + 1, path)
end

local function lacks_end(work, outline, heading)
  local key = work.record.clock_start and minute_key(work.record.clock_start)
  local closed, new = closed_lines(outline, heading), {}
  if not key or (closed[key] or 0) > (work.closed_before[key] or 0) then return false end
  for start, count in pairs(closed) do
    if count > (work.closed_then[start] or 0) and not work.users[start] then new[#new + 1] = start end
  end
  if #new == 1 then return ("Its clock line from %s starts at %s now, and it is closed"):format(key, new[1]) end
  return ("The end of its clock line from %s is missing"):format(key)
end

local function clock_words(work)
  local seen, words, is_found, lacks, places = {}, {}, false, false, { work.record.file, work.record.moved_to }
  for _, each in ipairs(index.find_id(work.record.id)) do places[#places + 1] = each.path end
  for _, path in ipairs(places) do
    local outline = not seen[path] and outline_of(path)
    seen[path] = true
    for _, heading in ipairs(outline and address.ids(outline)[work.record.id] or {}) do
      local agent = heading and property(outline, heading, "AGENT")
      is_found = is_found or heading ~= false
      lacks = lacks or heading and lacks_end(work, outline, heading)
      if heading then
        local whose = (agent == nil or agent == work.record.name) and "Its " or "The "
        for _, each in ipairs((lines_in(work, outline, heading, clock.now()))) do
          words[#words + 1] = whose .. open_words(each.start, each.row, path)
        end
      end
    end
  end
  if is_found then return #words == 0 and lacks and { lacks } or words end
  return { ("If the heading is in another file now, its clock line from %s is open there"):format(date.format(work.record.clock_start)) }
end

local function has_begun(work, start)
  local outline, key = outline_of(work.record.file), minute_key(start)
  local heading = outline and (address.ids(outline)[work.record.id] or {})[1]
  work.closed_then = heading and closed_lines(outline, heading) or {}
  work.closed_before[key], work.ends[key] = work.closed_then[key] or 0, nil
end

local function name_open_lines(work, step)
  local outline = outline_of(work.record.file)
  local found = outline and address.ids(outline)[work.record.id] or {}
  if #found ~= 1 or not found[1] then return end
  for _, each in ipairs(logbook.open_clocks(outline, parse.section(outline, found[1]))) do
    local is_known = step.clocked and logbook.same_start(each, step.now) or work.clock_left and logbook.same_start(each, work.clock_left)
    local text = "the " .. open_words(each.start, each.row, work.record.file)
    if step.renames then work.told[text] = nil end
    if not is_known then tell(work, text) end
  end
end

local function kept_operations(work, operations, path)
  local outline = outline_of(path)
  local heading = outline and (address.ids(outline)[work.record.id] or {})[1]
  local revisions = heading and address.revisions(outline, heading) or nil
  return vim.tbl_map(function(each) return vim.tbl_extend("force", each, { revisions = revisions }) end, operations)
end

local function drop_next(step, reason)
  step.reasons = step.reasons or {}
  if not vim.tbl_contains(step.reasons, reason) then table.insert(step.reasons, reason) end
  if not step.choices then
    step.choices = {}
    for size = 1, #step.parts do
      for mask = 1, 2 ^ #step.parts - 1 do
        local choice = {}
        for position, part in ipairs(step.parts) do
          if math.floor(mask / 2 ^ (position - 1)) % 2 == 1 then choice[#choice + 1] = part end
        end
        if #choice == size then table.insert(step.choices, choice) end
      end
    end
  end
  step.without = table.remove(step.choices, 1)
  return step.without ~= nil
end

local function state_step(work, step, outline, heading)
  if keeps_state(heading, work.record.id, work.record.file) then return nil end
  if work.scheduled and not step.starts and schedule.has_moved(work.scheduled, outline, heading, work.was_repeated) then return nil end
  local word
  if step.waits ~= nil then
    word = word_for(outline, step.waits and "waiting" or "running")
    if step.waits then step.before = heading.state elseif not word then word = work.before_wait end
  else
    word = step.phase and word_for(outline, step.phase)
  end
  if not word or word == heading.state then return nil end
  return (step.starts or heading.state == work.record.last_state) and word or nil
end

local function operations_of(work, step)
  return function(outline)
    local record = work.record
    local found = address.ids(outline)[record.id] or {}
    step.renames, step.clocked, step.unclocked, step.names, step.state = false, false, false, false, nil
    step.lacks_end = false
    if not has_heading(work, outline) then
      step.missed = record.file
      return nil, "the heading is not there"
    end
    if #found > 1 then
      local rows = vim.tbl_map(function(each) return each and each.row + 1 or 1 end, found)
      step.wrong = ("nothing was written, because lines %s of %s have its ID"):format(table.concat(rows, " and "), step.file)
      return nil, step.wrong
    end
    local heading = found[1]
    if property(outline, heading, "AGENT") ~= record.name then
      step.wrong = "nothing was written, because the heading has lost its agent or has another one now. Used: " .. used(work)
      return nil, step.wrong
    end
    local at, out, parts, without = { id = record.id }, {}, {}, {}
    for _, part in ipairs(step.without or {}) do without[part] = true end
    local function add(part, operations)
      parts[part] = parts[part] or #operations > 0
      if not without[part] then vim.list_extend(out, operations) end
    end
    local fields, state = { op = "set", at = at, keep_clocks = true }, state_step(work, step, outline, heading)
    parts.state = state ~= nil
    if not without.state then fields.state = state end
    step.last = fields.state ~= nil or step.starts
    local own, foreign = lines_in(work, outline, heading, step.stop or step.now)
    if step.starts then
      add("earlier", clock_ends(own, at))
      add("clock", { { op = "clock_in", at = at, beside = #own + #foreign > 0 or nil } })
      step.clocked = not without.clock
      step.names = #foreign > 0 or parts.earlier and without.earlier
    elseif step.waits == nil then
      local usage = record.usage
      if usage.requests > 0 then
        out[1] = { op = "usage", at = at, requests = usage.requests, input = usage.input, output = usage.output }
      end
      if step.note then add("note", { { op = "note", at = at, text = step.note } }) end
      add("earlier", clock_ends(own, at, false))
      add("clock", clock_ends(own, at, true))
      step.unclocked = not (parts.clock and without.clock)
      step.names = not step.unclocked or parts.earlier and without.earlier or record.clock_start and #own == 0 and #foreign > 0
      step.lacks_end = #own == 0 and lacks_end(work, outline, heading)
      if record.has_ended and not next(work.active) and #work.steps == 1 then
        step.renames = true
        step.names = step.names or #foreign > 0
        fields.properties = { { name = "AGENT", value = false }, { name = "AGENT_LAST", value = record.name } }
      end
    end
    if fields.state or fields.properties then out[#out + 1] = fields end
    if not step.without then step.parts = vim.tbl_filter(function(part) return parts[part] end, PARTS) end
    if #out > 0 then return out end
    step.state = heading.state or vim.NIL
    return nil, "there is nothing to write"
  end
end

local function done_with(work, step, result)
  table.remove(work.steps, 1)
  if step.renames and result.ok then work.renamed = true end
  if step.wrong and work.record.has_ended then work.renamed = true end
  if not is_open(work) then return end
  local fields = {}
  if result.ok then
    if step.last then fields.last_state = result.results[1].state or vim.NIL end
    if step.waits then work.before_wait = step.before end
    if result.message then tell(work, result.message) end
  elseif step.starts and step.state then
    fields.last_state = step.state
  end
  if step.stop and work.record.clock_start then
    local key = minute_key(work.record.clock_start)
    work.ends[key] = work.ends[key] or step.stop
  end
  if step.lacks_end and not step.wrong then tell(work, step.lacks_end) end
  if step.unclocked and not step.wrong then fields.clock_start = vim.NIL end
  if step.clocked and result.ok then
    fields.clock_start = step.now
    has_begun(work, step.now)
  end
  if step.without and not step.wrong then
    local left = vim.tbl_map(function(part) return PART_WORDS[part] end, step.without)
    tell(work, ("%s, so it is written without %s"):format(table.concat(step.reasons, "; "), table.concat(left, " and ")))
  end
  if step.names and not step.wrong then name_open_lines(work, step) end
  if step.is_gone and not next(work.active) then fields.has_ended, work.renamed = true, true end
  if next(fields) then records.change(work.session, fields) end
  refresh(work)
  settle(work)
end

local function lost(work, step, text)
  step.wrong = text
  if step.is_gone and not next(work.active) then
    text = text .. ". The assignment has ended"
  end
  if work.record.clock_start then text = table.concat(vim.list_extend({ text }, clock_words(work)), ". ") end
  tell(work, text)
  done_with(work, step, { ok = false })
end

local function wait_for_heading(work, step)
  work.blocked, work.misses, step.moves = true, true, nil
  local text = ("the heading is missing in %s now, so its result waits. It is written when the heading is back, "
    .. "and the assignment ends when the file is saved without it"):format(work.record.file)
  if not step.waited then work.told[text] = nil end
  step.waited = true
  tell(work, text)
end

local function handle(work, step, result)
  work.writing = false
  if result.ok or result.reason == "stopped" and not step.wrong and step.missed ~= step.file then
    done_with(work, step, result)
  elseif step.wrong then
    lost(work, step, step.wrong)
  elseif step.operations and not LATER[result.reason] then
    table.insert(work.unwritten, step.operations)
    tell(work, "the kept note and state could not be written: " .. (result.message or result.reason))
    done_with(work, step, { ok = false })
  elseif result.reason == "stopped" then
    step.moves = (step.moves or 0) + 1
    if step.moves > MOVES then wait_for_heading(work, step) end
  elseif not LATER[result.reason] and drop_next(step, result.message or result.reason) then
    step.again = nil
  elseif result.reason == "disk_changed" and not step.again then
    step.again = true
  else
    work.blocked = true
    step.without, step.choices, step.reasons = nil, nil, nil
    if not is_alone(work) then
      tell(work, ("the result is not written yet: %s. It is tried again after a save"):format(result.message or result.reason))
    end
  end
  advance(work)
end

function advance(work)
  local step = work.steps[1]
  if not step or work.writing or work.blocked then return end
  work.writing = true
  vim.schedule(function()
    local path, problem, is_gone, may_come = locate(work, step)
    local reading = index.status()
    local is_unread = may_come and not reading.complete and not reading.failure
    if not path and (not step.refreshed or is_unread and step.refreshed < READINGS) then
      step.refreshed = (step.refreshed or 0) + 1
      return index.refresh(function()
        work.writing = false
        advance(work)
      end)
    end
    if may_come then
      work.writing = false
      return wait_for_heading(work, step)
    end
    if not path then
      work.writing, step.is_gone = false, is_gone
      lost(work, step, problem)
      return advance(work)
    end
    step.file, step.missed = path, nil
    if path ~= work.record.file and is_open(work) then records.change(work.session, { file = path }) end
    edit.apply({ actor = { kind = "agent", session = work.session }, bookkeeping = not step.operations or nil, file = path,
      now = step.now, operations = step.operations and kept_operations(work, step.operations, path) or operations_of(work, step) },
      function(result) handle(work, step, result) end)
  end)
end

local function retry(misses, is_saved)
  for _, work in pairs(works) do
    if work.blocked and (is_saved or (work.misses == true) == misses) then
      work.blocked, work.misses = false, false
      if is_saved and work.steps[1] then work.steps[1].refreshed = nil end
      advance(work)
    end
  end
end

local looks = 0

local function look_for_missing()
  if not vim.iter(pairs(works)):any(function(_, work) return work.misses end) then return end
  looks = looks + 1
  local this_look = looks
  vim.defer_fn(function() if this_look == looks then retry(true) end end, LOOK_AFTER)
end

local function count(work, session, totals)
  local seen = work.seen[session] or { requests = 0, input = 0, output = 0 }
  work.seen[session] = totals
  local input, output, requests = totals.input - seen.input, totals.output - seen.output, totals.requests - seen.requests
  if is_open(work) then
    local usage = work.record.usage
    local sum = { requests = usage.requests + requests, input = usage.input + input, output = usage.output + output,
      complete = usage.complete and totals.complete }
    if not vim.deep_equal(usage, sum) then records.change(work.session, { usage = sum }) end
  end
  local crossed = input + output > 0 and limits.spend(session, input + output)
  if not crossed or not vim.iter(vim.tbl_keys(work.active)):any(runs) then return end
  if runs(work.session) then
    work.cause = work.cause or "budget"
  elseif not work.cause then
    work.child_note = work.child_note or "due"
  end
  stop_all(work)
end

local function quoted(text)
  local shown = readable(one_line(text:match("[^\n]*%S[^\n]*") or ""))
  if fn.strchars(shown) > LONGEST_REASON then shown = fn.strcharpart(shown, 0, LONGEST_REASON) .. "…" end
  shown = shown:gsub("<", "‹"):gsub(">", "›"):gsub("[%[{]", "("):gsub("[%]}]", ")"):gsub("@@+", "@"):gsub("call_", "call ")
  return shown
end

local function failure_of(work)
  local ok, reason = pcall(sessions.failure, work.session)
  return ok and reason or nil
end

local function note_of(work, phase, reason)
  if work.cause == "budget" then
    return ("The agent %s was stopped, because the budget of %d tokens is used up"):format(work.record.name, work.record.limits.budget)
  end
  if phase == "stopped" then
    return ("The agent %s was stopped"):format(work.record.name) .. (work.cause_text and ", because " .. work.cause_text or "")
  end
  if phase == "failed" then return ("The run of the agent %s failed: %s"):format(work.record.name, quoted(tostring(reason))) end
end

local function child_note(work)
  local is_late = is_alone(work) and work.cause ~= nil and work.outcome ~= "stopped" and work.child_note == nil
    and next(work.stopped) ~= nil
  if work.child_note ~= "due" and not is_late then return nil end
  local reason = work.child_note == "due" and ("the budget of %d tokens is used up"):format(work.record.limits.budget) or work.cause_text
  work.child_note = "written"
  if is_alone(work) and work.outcome == "finished" then work.outcome, work.ending = "stopped", "stopped" end
  return ("The child sessions of the agent %s were stopped"):format(work.record.name) .. (reason and ", because " .. reason or "")
end

local function keep_reason(work, note)
  if note and (work.cause ~= "user" or work.cause_text) then work.end_note = (work.end_note and work.end_note .. ". " or "") .. note end
  return note
end

local function end_run(work, reason)
  if work.on_ending then work.on_ending(work, reason) end
  local phase = work.cause and "stopped" or reason == "ok" and "finished" or reason == "cancelled" and "stopped" or "failed"
  work.outcome = phase
  records.change(work.session, { finished = os.time(), reason = work.cause or tostring(reason) })
  if phase == "failed" and reason == "error" then reason = failure_of(work) or reason end
  if work.scheduled then
    work.ending = phase
    if not is_alone(work) then schedule.stopping(work.scheduled, phase) end
    records.change(work.session, { has_ended = true, leaves = next(work.active) ~= nil or nil })
  end
  for _, operations in ipairs(work.kept) do push(work, { operations = operations }) end
  work.kept = {}
  push(work, { outcome = true, phase = phase, note = keep_reason(work, note_of(work, phase, reason) or child_note(work)) })
end

local function on_end(work, session, result)
  if work.refused[session] then
    work.refused[session] = nil
    return
  end
  count(work, session, result.usage)
  work.active[session], work.requests[session], work.seen[session] = nil, nil, nil
  if session ~= work.session and sessions.was_stopped(session, result) then work.stopped[session] = true end
  if not is_open(work) then return end
  if session == work.session and work.failed_requests then
    if work.failed_requests ~= work.record.usage.requests then push(work, {}) end
    work.failed_requests = nil
  elseif session == work.session then
    if work.starting then work.ended = result else end_run(work, result.reason) end
  elseif not work.active[work.session] then
    push(work, { note = keep_reason(work, child_note(work)) })
  end
  refresh(work)
  settle(work)
end

local function end_later(work, session, result)
  if not is_alone(work) or session == work.session or work.refused[session] then return on_end(work, session, result) end
  work.leaving[session] = result
  vim.defer_fn(function()
    if work.leaving[session] ~= result then return end
    work.leaving[session] = nil
    on_end(work, session, result)
  end, M.WAKE)
end

local function on_start(work, session)
  local is_over = is_alone(work) and work.record.has_ended == true and not next(work.active)
  if is_over or not sessions.may_run(session) then
    work.refused[session] = is_over and "over" or true
    return
  end
  if work.leaving[session] then count(work, session, work.leaving[session].usage) end
  work.leaving[session] = nil
  work.active[session], work.seen[session], work.stopped[session] = true, nil, nil
  if session == work.session then
    work.cause, work.cause_text, work.child_note, work.failed_requests, work.end_note, work.stopped = nil, nil, nil, nil, nil, {}
    if plan then plan.on_run(work) end
    if is_open(work) and not work.starting then
      work.mark = clock.mark()
      records.change(session, { started = os.time(), reason = vim.NIL, finished = vim.NIL })
      push(work, { starts = true, phase = "running", now = work.mark.now })
    end
  end
  refresh(work)
end

local function follow(work)
  work.unfollow = sessions.follow(work.session, {
    on_start = function(session) on_start(work, session) end,
    on_usage = function(session, totals) count(work, session, totals) end,
    on_work = function(session) if session == work.session and is_open(work) then records.change(session, {}) end end,
    on_wait = function(session, request)
      work.requests[session] = request
      if not refresh(work) and is_open(work) then records.change(work.session, {}) end
    end,
    on_end = function(session, result) end_later(work, session, result) end,
  })
end

local function name_of(view, session)
  local bytes, letters = vim.uv.random(4), {}
  for position = 1, 4 do
    local at = bytes:byte(position) % #LETTERS + 1
    letters[position] = LETTERS:sub(at, at)
  end
  local title = vim.trim(fn.strcharpart(one_line(sessions.title(session) or view.title), 0, 40))
  return vim.trim(title .. " " .. table.concat(letters))
end

local function usage_before(view)
  local out = { complete = true }
  local names = config.options().usage_properties
  for position, field in ipairs({ "requests", "input", "output" }) do
    local value = property(view.outline, view.heading, names[position]) or ""
    out[field] = value:find("^%d+$") and tonumber(value) < 2 ^ 53 and tonumber(value) or 0
  end
  return out
end

local function start_operations(view, name)
  local at = address.of(view.outline, view.heading)
  local properties = { { name = "AGENT", value = name } }
  if not id_of(view.outline, view.heading) then table.insert(properties, 1, { name = "ID", value = view.id }) end
  local state = word_for(view.outline, "running")
  if state == view.heading.state or keeps_state(view.heading, view.id, view.path) then state = nil end
  local operations = { { op = "set", at = at, revisions = view.revisions, properties = properties, state = state } }
  vim.list_extend(operations, clock_ends(view.reopened, at))
  operations[#operations + 1] = { op = "clock_in", at = at, revisions = view.revisions }
  return operations
end

local function write_start(view, name, now)
  local result
  edit.apply({ actor = { kind = "user" }, origin = "agenda", file = view.path, now = now, operations = start_operations(view, name),
    permit = function(path, reason, done) done(path == view.path and reason == view.protected) end }, function(each) result = each end)
  return result
end

local CHANGED_FILE = { stale = true, disk_changed = true }

local function replace_works(work, earlier)
  if earlier then earlier.unfollow() end
  works[work.session] = work
  local kept = vim.tbl_values(works)
  if earlier then table.insert(kept, earlier) end
  for _, each in ipairs(kept) do
    if each ~= work and each.attached and not is_open(each) then
      if each.session ~= work.session or each.attached ~= work.attached then paths.detach(each.session, each.attached) end
      each.attached = nil
    end
  end
end

local function run_text(work, view)
  if view.session and view.limits.model then
    local set, reason = sessions.set_model(work.session, view.limits.model)
    if not set then return nil, reason end
  end
  if not vim.deep_equal(sessions.queued(work.session), view.queued) then
    return nil, "another message arrived in the session after your answer. Continue the heading to see it"
  end
  return sessions.run(work.session, table.concat(view.message, "\n"))
end

local function begin_run(work, view)
  local called, ran, reason = pcall(run_text, work, view)
  if not called then ran, reason = nil, ran end
  work.starting = false
  if ran and not work.ended and work.active[work.session] then return refresh(work) end
  if not work.ended and (ran or runs(work.session)) then
    stop_all(work)
    reason = reason or "its usage could not be counted, so it was stopped"
    work.failed_requests = work.record.usage.requests
  end
  work.active[work.session] = nil
  end_run(work, work.ended and work.ended.reason or reason)
  if not work.ended then tell(work, "the run did not start: " .. tostring(reason)) end
end

local function start(view)
  local session, reason = view.session, nil
  if not session then
    session, reason = sessions.create({ title = view.title, model = view.limits.model, id = view.id })
    if not session then return nil, reason end
  end
  local known, old = pcall(limits.of, session)
  if not known then
    if not view.session then pcall(sessions.discard, session) end
    return nil, tostring(old)
  end
  if not listening then listen() end
  local earlier, opened = works[session], false
  local before = earlier and earlier.record.id == view.id and earlier
  local work = { session = session, title = view.title, active = {}, requests = {}, seen = {}, steps = {}, told = {}, refused = {},
    leaving = {},
    ends = before and vim.deepcopy(before.ends) or {}, closed_before = before and vim.deepcopy(before.closed_before) or {}, users = {},
    outcome = "stopped", starting = true, stopped = {}, kept = {}, unwritten = {}, on_ending = view.on_ending }
  local function undo()
    if opened then records.undo(session) end
    if work.unfollow then work.unfollow() end
    if work.attached then paths.detach(session, work.attached) end
    if old then limits.set(session, old) else limits.clear(session) end
    if not view.session then sessions.discard(session) end
  end
  local function prepare()
    local known = paths.writable(view.path, { kind = "agent", session = session }).rule == "attached"
    limits.set(session, view.limits)
    if known and earlier then work.attached = earlier.attached elseif not known then work.attached = paths.attach(session, view.path) end
    follow(work)
    work.mark = clock.mark()
    local now, before = work.mark.now, usage_before(view)
    local current = inspect(view.target)
    if current.refused or not same(view, current) then return nil, nil, true end
    work.record = { session = session, file = view.path, id = view.id, name = name_of(view, session), limits = view.limits,
      before = before, usage = before, phase = "running", is_busy = true, started = os.time(),
      is_fixed = view.scheduled and view.way == "assign" and view.scheduled.is_approved or nil }
    opened, reason = records.open(work.record)
    if not opened then return nil, reason end
    local allowed, refused = sessions.may_run(session)
    if not allowed then return nil, refused end
    local unfit = view.on_session and view.on_session(session)
    if unfit then return nil, unfit end
    local result = write_start(view, work.record.name, now)
    if not result.ok then return nil, result.message or result.reason, CHANGED_FILE[result.reason] end
    records.change(session, { last_state = result.results[1].state or vim.NIL, clock_start = now })
    work.state = result.results[1].state or false
    has_begun(work, now)
    if result.message then tell(work, result.message) end
    return true
  end
  local ran, ready, problem, changed = xpcall(prepare, function(err) return type(err) == "table" and err or debug.traceback(err) end)
  if not (ran and ready) then
    if work.attached and earlier and work.attached == earlier.attached then work.attached = nil end
    undo()
    if not ran then error(ready, 0) end
    return nil, problem, changed
  end
  replace_works(work, earlier)
  chosen[view.id] = nil
  work.scheduled = view.scheduled
  if work.scheduled then
    schedule.begun(work.scheduled, sessions.path(session), view.target.is_alone and { is_alone = true, agent = work.record.name,
      clock = work.record.clock_start and minute_of(work.record.clock_start), last = os.time() } or nil)
  elseif property(view.outline, view.heading, "AUTOSTART") then
    schedule.handled(view.outline, view.heading, view.path)
  end
  if plan then plan.on_start(work) end
  begin_run(work, view)
  return work
end

local function start_claimed(view)
  if not view.scheduled or view.way ~= "assign" then return start(view) end
  local place, refused, is_elsewhere = schedule.claim(view.scheduled)
  if not place then return nil, refused, nil, is_elsewhere and "elsewhere" or "unwritten" end
  local ran, work, problem, changed = pcall(start, view)
  if not ran then
    schedule.broke(view.scheduled, work)
    error(work, 0)
  end
  if not work then schedule.unclaim(view.scheduled, place) end
  return work, problem, changed
end

local function write_id(view)
  if view.scheduled.has_id then return true end
  local result
  edit.apply({ actor = { kind = "user" }, origin = "agenda", file = view.path, operations = { { op = "set",
    at = address.of(view.outline, view.heading), revisions = view.revisions, properties = { { name = "ID", value = view.id } } } },
    permit = function(path, reason, done) done(path == view.path and reason == view.protected) end }, function(each) result = each end)
  return result.ok, result.message or result.reason
end

local function put_off(target, view, key)
  local current = inspect(target)
  if not current.scheduled or not current.scheduled.is_due then return end
  local written, problem = write_id(current)
  if not written then return say("the answer could not be kept: " .. problem) end
  local text, reason = schedule.answer(view.scheduled, key == "n" and "no" or "later")
  say(text or reason, text and vim.log.levels.INFO)
  schedule.look_soon()
  schedule.tell_rest()
end

local function approve(target, view)
  local current = inspect(target)
  if current.refused then tools_kit().stop(current.refused) end
  if not same(view, current) then
    return consider(target, "The heading or its limits changed since the question, so nothing was approved yet")
  end
  local written, problem = write_id(current)
  if not written then return say("nothing was approved: the ID could not be written: " .. problem) end
  current = inspect(target)
  local saved, reason = approval.save(current)
  if saved then
    saved, reason = schedule.approve(current.scheduled)
    if not saved then approval.withdraw(current.id) end
  end
  if not saved then return say("nothing was approved: " .. reason) end
  local starts = (current.scheduled.is_due and "Start: " or "Next start: ") .. schedule.next_start(current.scheduled)
  say("approved for unattended runs. " .. (approval_question.why_not() or starts), vim.log.levels.INFO)
end

local function withdraw(view)
  local done, problem = approval.withdraw(view.id)
  schedule.look_soon()
  say(done and "the approval is withdrawn. From now on you are asked before it starts" or "the approval is still there: " .. problem,
    done and vim.log.levels.INFO)
end

local function ask_without_start(target, view)
  local about = view.scheduled
  local rows = { warning(view.refused), fact("File", view.path), fact("Scheduled", schedule.fact_text(about)) }
  local asks, keys = about.is_due and not about.starts_alone, { { "n", "no" } }
  if about.is_approved then table.insert(keys, 1, { "w", "withdraw" }) end
  if asks then keys[#keys + 1] = { "l", "later" } end
  open_question(rows, { title = "Scheduled task", heading = view.title, keys = keys,
    does = "This task cannot start now. "
      .. (about.is_approved and "It is approved for unattended runs, and w withdraws the approval. " or "")
      .. (asks and schedule.no_or_later(about) or "n changes nothing"),
    on_answer = guarded(function(key)
      if key == "w" then return withdraw(view) end
      if key and asks then put_off(target, view, key) end
    end) })
end

local YES_NO = { { "y", "yes", whole = true }, { "n", "no" } }
local YES_NO_LATER = { { "y", "yes", whole = true }, { "n", "no" }, { "l", "later" } }

function consider(target, remark)
  if not sessions.available() then tools_kit().stop(sessions.MISSING) end
  local view = inspect(target)
  if view.refused and view.way == "assign" and view.scheduled and (view.scheduled.is_due or view.scheduled.is_approved) then
    return ask_without_start(target, view)
  end
  if view.refused then tools_kit().stop(view.refused) end
  if remark then table.insert(view.rows, 1, warning(remark)) end
  local again = remark and vim.list_slice(view.rows, 2) or view.rows
  local is_new = view.way == "assign"
  local is_due = is_new and view.scheduled ~= nil and view.scheduled.is_due
  local own = approval_question.keys(view) or {}
  open_question(view.rows, { title = own.title or is_due and "Scheduled task" or is_new and "Give to an agent" or "Continue",
    heading = view.title,
    does = own.does or is_due and "Yes starts the agent now. " .. schedule.no_or_later(view.scheduled)
      or is_new and "Yes gives this heading to an agent, which starts now"
      or "Yes lets the agent go on with this heading now",
    keys = own.keys or is_due and YES_NO_LATER or YES_NO, on_answer = guarded(function(key)
      if key == "w" then return withdraw(view) end
      if key == "a" then
        view.rows = again
        return approve(target, view)
      end
      if key == "s" then key = "y" end
      if is_due and key and key ~= "y" and not view.scheduled.starts_alone then return put_off(target, view, key) end
      if key ~= "y" then return end
      view.rows = again
      local current = inspect(target)
      if current.refused then tools_kit().stop(current.refused) end
      local started, problem, changed = nil, nil, not same(view, current)
      if not changed then started, problem, changed = start_claimed(view) end
      if changed and not problem then
        return consider(target, "The heading or its limits changed since the question, so nothing was started yet")
      end
      if not started then say("nothing was started: " .. problem) end
      if is_due then schedule.look_soon() end
    end) })
end

local function ask_clock(outline, heading, on_time, chosen_start, must_close)
  local started = chosen_start or clock.start_of(outline, heading)
  if not started then return on_time(nil) end
  local now = clock.now()
  calendar.ask({ prompt = ("Clock since %s, close at"):format(date.format(started):sub(2, -2)), default = date.format(now):sub(2, -2),
    empty = must_close and "type the time" or "leave it open", base = now }, guarded(function(text)
      if not text then return end
      if not text:find("%S") then
        if must_close then tools_kit().stop("the agent can go on only when the clock is closed, so a time is needed") end
        return on_time(nil, started)
      end
      local written, problem = when.read(text, now, now)
      local chosen = written and date.at(written, 0)
      if not chosen or not chosen.hour then tools_kit().stop(problem or "the time needs hours and minutes") end
      if date.epoch(chosen) < date.epoch(started) then tools_kit().stop("the clock started after that time") end
      if date.epoch(chosen) > date.epoch(clock.now()) then tools_kit().stop("that time is later than now") end
      on_time({ year = chosen.year, month = chosen.month, day = chosen.day, hour = chosen.hour, minute = chosen.minute }, started)
    end))
end

local function write_adrift(target, view, time, operations, start)
  if time then table.insert(operations, { op = "clock_out", at = view.address, revisions = view.revisions, start = start }) end
  if #operations == 0 then return true end
  local result
  edit.apply({ actor = { kind = "user" }, origin = "agenda", file = target.path, now = time, operations = operations,
    permit = function(path, reason, done) done(path == view.path and reason == view.protected) end }, function(each) result = each end)
  if not result.ok then tools_kit().stop("nothing was changed: " .. (result.message or result.reason)) end
  if result.message then say(result.message) end
  return true
end

local function adrift_view(target)
  local entry = index.fresh(target.path)
  if not entry then tools_kit().stop("the file is gone") end
  local ok, heading = address.find(entry.outline, target.address)
  if not ok or not heading then tools_kit().stop(ok and "the heading is gone" or heading.message) end
  return { path = entry.path, outline = entry.outline, heading = heading, address = address.of(entry.outline, heading),
    title = one_line(address.title(heading)), revisions = address.revisions(entry.outline, heading),
    agent = property(entry.outline, heading, "AGENT"), protected = (paths.protected(target.path)) }
end

local function ask_adrift(target, words, on_yes)
  local view = adrift_view(target)
  ask_clock(view.outline, view.heading, function(time, started)
    local rows = { fact("File", view.path), fact("Agent", view.agent or "none") }
    if view.protected then rows[#rows + 1] = warning(("The path is protected (%s)"):format(view.protected)) end
    rows[#rows + 1] = warning(ADRIFT)
    if words.keeps_done and view.heading.done and property(view.outline, view.heading, "CHECK") then
      rows[#rows + 1] = warning(("No passed check is known. The heading keeps %s"):format(view.heading.state))
    end
    if time then
      rows[#rows + 1] = fact("Clock", ("from %s, closed at %s"):format(date.format(started), date.format(time)))
    elseif started then
      rows[#rows + 1] = fact("Clock", ("from %s, stays open"):format(date.format(started)))
    end
    open_question(rows, { title = words.title, heading = view.title, does = words.does,
      keys = { { "y", "yes", whole = true }, { "n", "no" } }, on_answer = guarded(function(key)
        if key ~= "y" then return end
        local now = adrift_view(target)
        if not vim.deep_equal(now.revisions, view.revisions) or now.protected ~= view.protected then
          tools_kit().stop("the heading changed since the question, so nothing was changed")
        end
        on_yes(view, time)
      end) })
  end, nil, words.must_close)
end

local function release_adrift(target)
  ask_adrift(target, { title = "Release", does = "Yes takes this heading back from the agent", keeps_done = true }, function(view, time)
    write_adrift(target, view, time, { { op = "set", at = view.address, revisions = view.revisions,
      properties = { { name = "AGENT", value = false }, { name = "AGENT_LAST", value = view.agent } } } })
    schedule.look_soon()
  end)
end

local function take_up(target)
  local view = adrift_view(target)
  if not sessions.available() then tools_kit().stop(sessions.MISSING) end
  if record_at(view.outline, view.heading, view.path) or not clock.start_of(view.outline, view.heading) then return consider(target) end
  local words = { title = "Continue", does = "Yes closes the clock. A second question then shows what is sent", must_close = true }
  ask_adrift(target, words, function(now, time)
    write_adrift(target, now, time, {})
    consider(target)
  end)
end

local function finish_assignment(work, tell_user)
  if not is_open(work) then return end
  local leaves = next(work.active) ~= nil
  if leaves then
    local rest = plan and plan.after_end(work) or ""
    (tell_user or show)(('"%s": the agent still works. The heading is released when the run ends%s'):format(work.title, rest), vim.log.levels.INFO)
  end
  if work.record.has_ended then return end
  records.change(work.session, { has_ended = true, leaves = leaves or nil })
  settle(work)
end

local LEFT_BEHIND = { properties = true, drawer = true, clock = true }

local function node_at(nodes, row)
  return vim.iter(nodes or {}):find(function(node) return node.row <= row and row < node.end_row end)
end

local function refuse_other_drawer(ctx, heading)
  local outline = ctx.state.outline
  local lines, row = outline.lines, parse.is_planning(ctx.state.outline.lines[ctx.row + 1]) and ctx.row + 1 or ctx.row
  local first = math.min(row, heading.section_end - 1)
  local opens = "^[ \t]*:[Pp][Rr][Oo][Pp][Ee][Rr][Tt][Ii][Ee][Ss]:[ \t]*$"
  while first > heading.row and not lines[first + 1]:find(opens) do first = first - 1 end
  if first <= heading.row then return end
  local drawer = { row = first - 1, section_end = heading.section_end }
  local is_other = vim.iter({ "ID", "AGENT" }):any(function(name)
    local value = property(outline, drawer, name)
    return value ~= nil and value ~= property(outline, heading, name)
  end)
  if not is_other then return end
  for _, node in ipairs(parse.section(outline, drawer).elements) do
    if not LEFT_BEHIND[node.type] or node.row > row then return end
    if row < node.end_row then break end
  end
  local node = node_at(parse.section(outline, heading).elements, first)
  while node and node.type ~= "drawer" do node = node_at(node.children, first) end
  if node then tools_kit().stop("these lines belong to another heading or agent. Go to the line of the heading that you mean") end
end

local function here(ctx, only_opens)
  local heading = tools_kit().need_heading(ctx)
  if not only_opens then refuse_other_drawer(ctx, heading) end
  local outline = ctx.state.outline
  local id = id_of(outline, heading)
  local path = tools_kit().path(ctx)
  if path == "" then tools_kit().stop("save the buffer to a file first") end
  local record = record_at(outline, heading, path)
  return { path = path, address = address.of(outline, heading), id = id, agent = property(outline, heading, "AGENT"), record = record,
    work = record and works[record.session] }
end

local function with_session(ctx, place, name, again, use)
  local record, id = place.record, place.id
  if record and sessions.path(record.session) then
    chosen[id] = nil
    return use({ session = record.session, file = record.file, title = place.work and place.work.title })
  end
  local heading, path = tools_kit().need_heading(ctx), paths.resolve(place.path) or place.path
  local list, choice = sessions_at(path, ctx.state.outline, heading), chosen[id or false]
  local own = choice and choice.path == path and session_among(list, choice.session) or #list <= 1 and list[1] or nil
  if own or #list == 0 then return use(own) end
  local options = { prompt = ('Session of "%s"'):format(one_line(address.title(heading))),
    format_item = function(each) return choice_text(each, path) end }
  tools_kit().ask(ctx, name, options, function(answer, now)
    if not sessions.path(answer.session) then tools_kit().stop("the session is not open any more") end
    chosen[id] = { session = answer.session, path = path }
    again(now)
  end, { input = function(given, done) vim.ui.select(list, given, done) end })
end

local function with_work(ctx, place)
  if ctx.session then
    local work = works[ctx.session]
    if work and is_open(work) then return work end
    tools_kit().stop("the agent is not in this Neovim")
  end
  place = place or here(ctx)
  if place.work then return place.work end
  tools_kit().stop(place.agent and "the agent of this heading is not in this Neovim" or "no agent works on this heading")
end

local function assign_target(path, at)
  return { path = path, address = at, way = "assign",
    added = plan and function(view) return plan.for_assign(view.id, view.path, view.outline, view.heading) end }
end

function M.assign_at(path, at) consider(assign_target(path, at)) end

function M.assign(ctx)
  local place = here(ctx)
  M.assign_at(place.path, place.address)
end

function M.continue(ctx)
  local function place_to_continue(now)
    local place = here(now)
    if not place.agent and not place.record then tools_kit().stop("this heading has no agent. Give it to one") end
    if not place.id then tools_kit().stop("this heading has an agent and no ID. Release it") end
    local held = plan and plan.refusal_of(place.id, place.path)
    if held then tools_kit().stop(held) end
    return place
  end
  local place = place_to_continue(ctx)
  with_session(ctx, place, "agent_continue", M.continue, function(own)
    local function added() return plan and plan.added_text(place.id, place.path, own ~= nil) end
    local target = { path = place.path, address = place.address, way = "continue", session = own and own.session,
      origin = own and origin_words(own, place.path), added = added }
    if not (own and place.record and place.record.phase == "finished") or plan and plan.is_current(place.id, place.path) then
      return take_up(target)
    end
    local view = inspect(target)
    if view.refused then tools_kit().stop(view.refused) end
    tools_kit().ask(ctx, "agent_continue", { prompt = "Message for the agent (empty sends the whole heading): " }, function(text, now)
      local later = place_to_continue(now)
      if later.record ~= place.record or later.id ~= place.id then tools_kit().stop("the agent changed meanwhile, so nothing was sent") end
      target.address, target.typed = later.address, text:find("%S") and vim.split(text, "\r?\n") or nil
      take_up(target)
    end)
  end)
end

local function release_known(ctx, place)
  local work, outline, heading = place.work, ctx.state.outline, tools_kit().need_heading(ctx)
  local _, foreign = lines_in(work, outline, heading, clock.now())
  local valid = vim.tbl_filter(function(each) return each.start.valid end, foreign)
  local first = valid[1] and minute_of(valid[1].start)
  if not first or work.record.is_busy then return finish_assignment(work, say) end
  ask_clock(outline, heading, function(time)
    if time then
      local target = { path = place.path, address = place.address }
      write_adrift(target, adrift_view(target), time, {}, first)
    else
      work.clock_left = first
    end
    finish_assignment(work, say)
  end, first)
end

local function stop_alone(ctx, place)
  if place.work then return false end
  local saved = schedule.saved(ctx.state.outline, tools_kit().need_heading(ctx), paths.resolve(place.path) or place.path)
  if not (saved and saved.is_elsewhere and saved.is_alone) then return false end
  local done, problem = schedule.ask_to_stop(saved.key)
  if not done then tools_kit().stop("the unattended run could not be asked to stop: " .. tostring(problem)) end
  say("the unattended run is asked to stop within some seconds. If the file has unsaved changes, save them, so that the run can write its "
    .. "note and give the heading back", vim.log.levels.INFO)
  return true
end

function M.release(ctx)
  local place = here(ctx)
  if stop_alone(ctx, place) then return end
  local twice = place.work and address.told_twice(ctx.state.outline, place.id)
  if twice then tools_kit().stop("the ID of this heading is in this file twice, " .. twice) end
  if place.work then
    return release_known(ctx, place)
  end
  if not place.agent then tools_kit().stop("no agent works on this heading") end
  release_adrift({ path = place.path, address = place.address })
end

function M.stop(ctx)
  local place = not ctx.session and here(ctx) or nil
  if place and stop_alone(ctx, place) then return end
  local work = with_work(ctx, place)
  if not next(work.active) then
    local checks = plan and plan.is_checking(work.record.id, work.record.file)
    tools_kit().stop("the agent of this heading does not run" .. (checks and (". Its check %s, and %svk in this file stops it"):format(
      checks, config.options().prefix) or ""))
  end
  work.cause = work.cause or "user"
  sessions.stop(work.session)
end

function M.open(ctx)
  if ctx.session then
    local session = with_work(ctx).session
    if not sessions.path(session) then tools_kit().stop("the session of this heading is not open in this Neovim") end
    return sessions.show(session)
  end
  local place = here(ctx, true)
  local outline, heading = ctx.state.outline, tools_kit().need_heading(ctx)
  local saved = not place.record and schedule.saved(outline, heading, paths.resolve(place.path) or place.path)
  if saved and saved.is_elsewhere then
    tools_kit().stop(saved.is_alone and "the agent works unattended. Its session can be opened here when the run has ended"
      or ("the agent works in another Neovim, with the process ID %d. Open its session there"):format(saved.pid))
  end
  local session = saved and sessions.open_file(saved.path)
  if saved then schedule.seen(outline, heading, paths.resolve(place.path) or place.path) end
  if session then return sessions.show(session) end
  with_session(ctx, place, "agent_open", M.open, function(own)
    if not own then tools_kit().stop("the session of this heading is not open in this Neovim") end
    sessions.show(own.session)
  end)
end

local function waiting_in(work)
  local list = vim.tbl_keys(work.active)
  table.sort(list, function(a, b) return a ~= b and (a == work.session or b ~= work.session and a < b) end)
  for _, session in ipairs(list) do
    local request = sessions.request(session)
    if request then return session, request end
  end
end

function M.is_file_edit(text) return sessions.is_file_edit(text) end

local function answer(ctx, given)
  local work = with_work(ctx)
  local session, request = waiting_in(work)
  if not session then tools_kit().stop("the agent of this heading does not wait") end
  local is_whole, is_drawn = false, false
  if request.answerable and is_seen then is_whole, is_drawn = is_seen(session, request.id, request.text) end
  local is_enough = is_drawn
  if given == "yes" then is_enough = is_whole and not request.is_file_edit end
  if is_enough ~= true then return sessions.review(session) end
  local ok, reason = sessions.answer(session, request.id, given, given == "yes" and request.text or nil)
  if not ok then tools_kit().stop(reason) end
end

function M.allow(ctx) return answer(ctx, "yes") end
function M.deny(ctx) return answer(ctx, "no") end

function M.seen_by(given) is_seen = given end

function M.of(id)
  local record = records.of_id(id)
  local work = record and works[record.session]
  if not work or not is_open(work) then return nil end
  local waiting, request = waiting_in(work)
  local usage = record.usage
  if request then request.session = waiting end
  return { session = record.session, name = record.name, file = record.file, phase = record.phase, request = request,
    moved_to = record.moved_to,
    seconds = sessions.seconds(record.session), usage = { requests = usage.requests, input = usage.input, output = usage.output },
    complete = usage.complete, leaves = record.leaves == true }
end

local function heading_place(id)
  local unread = index.unread()
  if unread then return nil, "The heading is not known, because " .. unread end
  local places = vim.tbl_filter(function(place) return place.heading ~= nil end, index.find_id(id))
  if #places == 0 then return nil, "The heading was not found in the Org files" end
  if #places > 1 then return nil, "Several headings have this ID, so none can be continued from here" end
  return places[1]
end

local function may_ask(session)
  if records.of_session(session) or records.is_closed(session) or not sessions.path(session) then return false end
  if question then
    local tell_user = api.nvim_get_current_buf() == session and say or show
    tell_user("answer the open question first, and send the message again")
  end
  return question == nil
end

local function ask_session(session, id)
  asking[session] = nil
  if not may_ask(session) then return end
  local place, problem = heading_place(id)
  if not may_ask(session) then return end
  local rows = { fact("Session", one_line(sessions.title(session) or "")),
    fact("Heading", place and ("%s in %s"):format(one_line(address.title(place.heading)), place.path) or id) }
  if problem then rows[#rows + 1] = warning(problem) end
  local keys = {}
  if place then
    rows[#rows + 1] = { { " c reads the heading and its limits again and shows them for a yes or no" } }
    keys[1] = { "c", "continue the heading" }
  end
  rows[#rows + 1] = { { " w goes on without the heading: without limits, and nothing is written at the heading" } }
  vim.list_extend(keys, { { "w", "without the heading", whole = true }, { "n", "cancel" } })
  open_question(rows, { title = "Session of a heading",
    does = "This session worked on a heading. Go on with the heading (c) or without it (w)", keys = keys, on_answer = guarded(function(key)
    if key == "w" then
      records.allow_without(session)
      say("the session goes on without the heading. Your last message goes with the next one", vim.log.levels.INFO)
    elseif key == "c" then
      local outline, heading = place.entry.outline, place.heading
      take_up({ path = place.path, address = address.of(outline, heading), way = "continue", session = session,
        origin = origin_words(session_among(sessions_at(place.path, outline, heading), session), place.path) })
    end
  end) })
end

function M.check_run(session, id, is_question)
  if not id then return nil end
  local record = records.of_session(session)
  if record and record.id == id or records.is_closed(session) then return nil end
  if not is_question and not asking[session] then
    asking[session] = true
    vim.schedule(function() guarded(ask_session)(session, id) end)
  end
  return "this session worked on an Org heading, and this Neovim does not know its limits. Answer the question first"
end

local function refreshed(work, run)
  index.refresh(function() if index.status().complete and is_open(work) then run() end end)
end

local function on_state(event)
  local data = event.data
  local record = type(data) == "table" and data.address and data.address.id and records.of_id(data.address.id)
  local work = record and works[record.session]
  if not work then return end
  local path = paths.resolve(data.path) or data.path
  if not data.bookkeeping then work.was_done, work.was_repeated = data.done == true, work.was_repeated or data.repeated == true end
  if path == record.file then learn(work) end
  if not data.done or not data.actor or data.actor.kind ~= "user" then return end
  local function finish_here()
    if path == record.file or locate(work, {}) == path then vim.schedule(function() finish_assignment(work) end) end
  end
  if path ~= record.file and not index.status().complete then return refreshed(work, finish_here) end
  finish_here()
end

local function on_clock(event)
  local data = event.data
  if type(data) ~= "table" or data.kind ~= "in" or not data.actor or data.actor.kind ~= "user" then return end
  local record = data.address and data.address.id and records.of_id(data.address.id)
  local work = record and works[record.session]
  if not work then return end
  local outline, now = outline_of(data.path), date.epoch(clock.now())
  for _, heading in ipairs(outline and address.ids(outline)[record.id] or {}) do
    local is_of_run = heading and cinch.standing(record, data.path, outline, heading) ~= "copy"
    for _, each in ipairs(is_of_run and logbook.open_clocks(outline, parse.section(outline, heading)) or {}) do
      if each.start.valid and math.abs(now - date.epoch(each.start)) <= 60 then work.users[minute_key(each.start)] = true end
    end
  end
end

local function open_works()
  return vim.tbl_filter(function(work) return is_open(work) and not work.record.has_ended end, vim.tbl_values(works))
end

local function on_change(event)
  local data, all = event.data, vim.tbl_filter(is_open, vim.tbl_values(works))
  if #all == 0 or type(data) ~= "table" or type(data.new) ~= "table" or index.get(data.path) then return end
  for _, work in ipairs(all) do
    local is_new = work.record.moved_to ~= data.path and holds(work, data.new, data.path)
    if is_new then records.change(work.session, { moved_to = data.path }) end
  end
end

local function end_if_gone(work)
  index.refresh(function()
    if not is_open(work) or work.record.is_busy or not select(3, locate(work, {})) then return end
    records.change(work.session, { has_ended = true })
    tell(work, "the heading is gone, so its assignment has ended")
    close(work)
  end)
end

local look_at_saved
look_at_saved = function(path)
  for _, work in ipairs(open_works()) do
    local place, _, is_gone = locate(work, {})
    local heading = place == path and heading_in(work, path)
    if heading and heading.done and heading.state ~= work.state then
      finish_assignment(work)
      if next(work.active) and work.record.clock_start then push(work, {}) end
    elseif not place and not index.status().complete then
      refreshed(work, function() look_at_saved(path) end)
    elseif is_gone and not work.record.is_busy then
      end_if_gone(work)
    end
    if heading then learn(work, path) end
  end
end

local function on_file(event)
  if #open_works() == 0 then return end
  local path = paths.resolve(fn.fnamemodify(event.match, ":p"))
  local is_users = event.event == "BufWritePost" and not sessions.writer()
  if path and index.get(path) then
    vim.schedule(function()
      if is_users then return look_at_saved(path) end
      for _, work in ipairs(open_works()) do if work.record.file == path then learn(work) end end
    end)
  end
end

M.question, M.readable = open_question, readable

function M.define(given)
  kit = given
  kit.define("agent_assign", { "ma" }, "give the heading to an agent", M.assign)
  kit.define("agent_continue", { "mc" }, "let the agent go on", M.continue)
  kit.define("agent_stop", { "ms" }, "stop the agent", M.stop)
  kit.define("agent_release", { "mr" }, "take the heading back from the agent", M.release)
  kit.define("agent_allow", { "my" }, "allow what the agent asks", M.allow)
  kit.define("agent_deny", { "mn" }, "deny what the agent asks", M.deny)
  kit.define("agent_open", { "mo" }, "open the session of the agent", M.open)
  kit.define("agents", { "ml" }, "all agents", function() require("straps-org.agenda").commands.agents() end)
  kit.define("scheduled_task", { "md" }, "ask about the scheduled task that is due", schedule.next)
end

function M.set_plan(given) plan = given end

function M.keep(session, id, operations)
  local record = records.of_session(session)
  local work = record and record.is_fixed and record.id == id and works[session]
  if not work then return false end
  table.insert(work.kept, vim.tbl_map(function(each)
    each = vim.tbl_extend("force", each, { at = { id = id } })
    each.revisions = nil
    return each
  end, operations))
  return true
end

function M.unwritten(work)
  local notes, state = {}, nil
  local function add(operations)
    for _, each in ipairs(operations) do
      notes[#notes + 1] = each.op == "note" and each.text or each.note
      state = each.state or state
    end
  end
  for _, operations in ipairs(work.unwritten) do add(operations) end
  for _, operations in ipairs(work.kept) do add(operations) end
  for _, step in ipairs(work.steps) do add(step.operations or { { note = step.note } }) end
  return table.concat(notes, "\n"), state
end

function M.stop_run(work, text)
  if not work.cause then work.cause, work.cause_text = "limit", text end
  sessions.stop(work.session)
end

local function condition(work)
  local is_live = is_open(work)
  return { is_open = is_live, is_active = is_live and (next(work.active) ~= nil or work.starting == true),
    outcome = work.outcome,
    clock = work.record.clock_start and minute_of(work.record.clock_start) or nil, is_leaving = work.record.has_ended == true,
    stopped = (work.cause == "budget" or work.child_note) and "budget" or (work.cause or next(work.stopped)) and "user" or nil }
end

local function place_of(path, directory) return { project = project_warning(path, directory), protected = (paths.protected(path)) } end

M.steps = { text = request_text.text, place = place_of, model = function() return sessions.model() end, inspect = inspect, start = start,
  start_claimed = start_claimed, target = assign_target, retry = function() retry(false, true) end,
  finish = finish_assignment, condition = condition, ask = open_question, is_asking = function() return question ~= nil end,
  fact = fact, warning = warning, place_warnings = place_warnings, one_line = one_line, guarded = guarded }

function M.setup()
  sessions.before_run("assignment", M.check_run)
  listen()
end

function listen()
  listening = true
  local group = api.nvim_create_augroup("StrapsOrgAgents", { clear = true })
  local function again(event) vim.schedule(function() retry(false, event.event == "BufWritePost") end) end
  api.nvim_create_autocmd({ "InsertLeave", "BufWritePost" }, { group = group, callback = again })
  api.nvim_create_autocmd({ "BufWritePost", "BufReadPost", "FileChangedShellPost" }, { group = group, callback = on_file })
  api.nvim_create_autocmd("ModeChanged", { group = group, pattern = "*:n", callback = again })
  api.nvim_create_autocmd("ModeChanged", { group = group, pattern = "*:n", callback = look_for_missing })
  api.nvim_create_autocmd({ "TextChanged", "BufReadPost", "BufUnload" }, { group = group, callback = look_for_missing })
  api.nvim_create_autocmd("User", { group = group, pattern = { "StrapsOrgIndexed", "StrapsOrgChanged" }, callback = look_for_missing })
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgState", callback = on_state })
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgClock", callback = on_clock })
  api.nvim_create_autocmd("User", { group = group, pattern = "StrapsOrgChanged", callback = on_change })
end

return M
