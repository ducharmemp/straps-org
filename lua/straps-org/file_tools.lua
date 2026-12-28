local config = require("straps-org.config")
local disk = require("straps-org.disk")
local edit = require("straps-org.edit")
local file_limits = require("straps-org.file_limits")
local messages = require("straps-org.messages")
local paths = require("straps-org.paths")
local sessions = require("straps-org.sessions")

local M = {}
local api, fn = vim.api, vim.fn

local ONE_FILE = { write_file = true, edit_file = true, patch_file = true, bulk_replace = true, undo_edit = true, format = true }
local PREVIEWED = { write_file = true, edit_file = true, patch_file = true }
local WHOLE_FILES = { delete_file = true, delete_files = true, move_file = true, move_files = true }
local ORG_WITH_FILE = { org_edit = true, org_patch = true, org_update = true, org_insert = true, org_move = true, org_capture = true }
local NESTING = { capture = { "tool" }, pipe = { "to" }, tee = { "tool", "to" }, peek = { "tool" } }
local ADVICE = "Only the user changes TOOLS, MODEL, BUDGET, DEPENDS, CHECK and AUTOSTART of a heading, SCHEDULED and DEADLINE of a heading "
  .. "with AUTOSTART, the #+PROPERTY lines for these names and #+SETUPFILE. Leave these lines as they are, or ask the user."
local MORE = {
  { "#+SETUPFILE", "" },
  { "inherits", " Leave the heading where it is, or choose a place with the same limits." },
  { "the ID of", " Keep the ID of this heading too." },
  { "DEPENDS", " org_insert adds new steps with DEPENDS." },
  { "the dates of", " org_update with the state DONE moves a repeated date." },
  { "", " Leave TOOLS, MODEL, BUDGET, CHECK and AUTOSTART out of new headings." },
}
local TWO_EDITS = " If you remove or rename one heading and add another, use two edits."
local EARLIER = "an earlier call of the same answer can still change this file"
local HAS_AGENT = "because this heading has AGENT"
local RELEASE = "A heading with AGENT belongs to an agent. Ask the user to release it before you remove it."
local states, checked, followed = {}, {}, {}

local function registry() return require("straps.registry") end

local function full_path(path)
  local ok, full = pcall(require("straps.state").file_path, path)
  return ok and full or nil
end

local function is_org_file(path, buf)
  if path:find("%.org$") or path:find("%.org_archive$") or buf and vim.bo[buf].filetype == "org" then return true end
  return vim.iter(config.options().files):any(function(entry) return paths.resolve(entry.path) == path end)
end

local function guarded(path, buf)
  local resolved = path and paths.resolve(path)
  if not resolved or not is_org_file(resolved, buf) then return nil end
  return (paths.is_attached(resolved) or paths.in_notebooks(resolved) or paths.in_roots(resolved)) and resolved or nil
end

local function text_of(buf)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  return #lines == 1 and lines[1] == "" and {} or lines
end

local function loaded_buf(path)
  local found
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
      local name = api.nvim_buf_get_name(buf)
      if name == path then return buf end
      if name ~= "" and fn.fnamemodify(name, ":t") == fn.fnamemodify(path, ":t") and paths.resolve(name) == path then found = buf end
    end
  end
  return found
end

local function disk_text(path)
  local bytes = disk.read(path)
  return bytes and disk.decode(bytes) or nil
end

local function splice(lines, first, last, new)
  if #new ~= last - first then
    table.move(lines, last + 1, #lines, first + #new + 1)
    for _ = 1, last - first - #new do lines[#lines] = nil end
  end
  for index, line in ipairs(new) do lines[first + index] = line end
end

local function shown(path) return fn.fnamemodify(path, ":~:.") end

local function placed(problem, path) return problem .. (vim.endswith(problem, EARLIER) and ": " or " in ") .. path end

local function report(tool, text) messages.show(("straps-org: %s of an agent: %s"):format(tool, text)) end

local function same_lines(old, new)
  if not old or #old ~= #new then return false end
  for row, line in ipairs(old) do if new[row] ~= line then return false end end
  return true
end

local function is_checked(session, path, before, after)
  local last = checked[session]
  return last ~= nil and last.path == path and same_lines(last.before, before or {}) and same_lines(last.after, after)
end

local function advice(problem)
  if problem:find(EARLIER, 1, true) then return "Call this tool again in your next answer." end
  if problem:find(HAS_AGENT, 1, true) then return RELEASE end
  local out = ADVICE
  for _, each in ipairs(MORE) do
    if problem:find(each[1], 1, true) then
      out = out .. each[2]
      break
    end
  end
  for _, part in ipairs({ "remove or rename", "other values", "removes or renames" }) do
    if problem:find(part, 1, true) then return out .. TWO_EDITS end
  end
  return out
end

local function path_of(file) return paths.resolve(api.nvim_buf_get_name(file.buf)) or file.path end

local function entry_of(call, path, buf)
  local file = { path = path, buf = buf, lines = text_of(buf) }
  local first = call.unloaded[path]
  if first and not same_lines(first, file.lines) then
    file.lines, file.by_agent, file.is_unsure = first, true, true
  end
  call.unloaded[path], call.files[buf] = nil, file
  return file
end

local function watch(call, path, buf)
  local file = entry_of(call, path, buf)
  api.nvim_buf_attach(buf, false, {
    on_lines = function(_, _, _, first, last, new_last)
      if call.is_settled then return true end
      if sessions.writer() == call.session then
        file.by_agent = true
      elseif file.by_agent then
        file.is_unsure = true
      elseif #file.lines == 0 then
        file.lines = text_of(buf)
      else
        splice(file.lines, first, last, api.nvim_buf_get_lines(buf, first, new_last, false))
      end
    end,
    on_reload = function() if file.by_agent then file.is_unsure = true else file.lines = text_of(buf) end end,
    on_detach = function()
      if call.files[buf] ~= file then return end
      call.files[buf] = nil
      if file.by_agent then call.unloaded[file.path], call.closed[file.path] = file.lines, true end
    end,
  })
end

local UNSURE = "straps-org cannot tell who did it, and left the text as it is"

local function check_save(call, event)
  if sessions.writer() ~= call.session or WHOLE_FILES[call.tool] then return end
  local path = guarded(fn.fnamemodify(event.match, ":p"), event.buf)
  local file = path and call.files[event.buf]
  if not path or file and file.is_unsure then return end
  if file and path_of(file) ~= path then file = nil end
  local before, now = file and file.lines or disk_text(path), text_of(event.buf)
  if not before and vim.uv.fs_stat(path) then
    report(call.tool, ("straps-org cannot read the old text of %s, and did not check the change. Look at the file."):format(shown(path)))
    return
  end
  local problem = not is_checked(call.session, path, before, now) and file_limits.problem(before, now, path) or nil
  if not problem then
    if file then file.lines, file.earlier, file.by_agent = now, file.earlier or before, false end
    return
  end
  report(call.tool, ("%s in %s. The edit was refused."):format(problem, shown(path)))
  error(("%s. %s"):format(problem, advice(problem)), 0)
end

local function listen(call)
  call.group = api.nvim_create_augroup("StrapsOrgFileTools" .. call.session, { clear = false })
  local function on(event, run) table.insert(call.commands, api.nvim_create_autocmd(event, { group = call.group, callback = run })) end
  on("BufWritePre", function(event) check_save(call, event) end)
  on({ "FileType", "BufReadPost" }, function(event)
    local path = guarded(api.nvim_buf_get_name(event.buf), event.buf)
    if not path or call.files[event.buf] or not api.nvim_buf_is_loaded(event.buf) or not vim.uv.fs_stat(path) then return end
    watch(call, path, event.buf)
  end)
  on("BufNew", function(event)
    local path = guarded(fn.fnamemodify(event.match, ":p"))
    if path then call.unloaded[path] = disk_text(path) end
  end)
end

local function split(text)
  local lines = {}
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  return lines
end

local function without_last(lines)
  if lines[#lines] == "" then lines[#lines] = nil end
  return lines
end

local EDITS = {}

function EDITS.write_file(input, _, plain)
  return type(input.content) == "string" and without_last(split(plain(input.content))) or nil
end

function EDITS.edit_file(input, lines, plain)
  if type(input.old_string) ~= "string" or input.old_string == "" or type(input.new_string) ~= "string" then return nil end
  local old, new, text = plain(input.old_string), plain(input.new_string), table.concat(lines, "\n")
  local parts, from = {}, 1
  while true do
    local first, last = text:find(old, from, true)
    if not first then break end
    parts[#parts + 1], parts[#parts + 2], from = text:sub(from, first - 1), new, last + 1
  end
  if #parts == 0 or #parts > 2 and not input.replace_all then return nil end
  parts[#parts + 1] = text:sub(from)
  return split(table.concat(parts))
end

function EDITS.patch_file(input, lines, plain)
  if type(input.hunks) ~= "table" then return nil end
  local hunks = {}
  for index, hunk in ipairs(input.hunks) do
    local first, last = type(hunk) == "table" and tonumber(hunk.start_line), type(hunk) == "table" and tonumber(hunk.end_line)
    if not first or not last or first < 1 or first % 1 ~= 0 or last % 1 ~= 0 or last < first - 1 or last > #lines
      or type(hunk.new_text) ~= "string" then
      return nil
    end
    hunks[index] = { first = first, last = last, text = plain(hunk.new_text) }
  end
  table.sort(hunks, function(a, b) return a.first < b.first end)
  local out, at = {}, 1
  for _, hunk in ipairs(hunks) do
    if hunk.first < at then return nil end
    vim.list_extend(out, lines, at, hunk.first - 1)
    if hunk.text ~= "" then vim.list_extend(out, without_last(split(hunk.text))) end
    at = hunk.last + 1
  end
  return vim.list_extend(out, lines, at, #lines)
end

local function lines_at(path)
  local buf = loaded_buf(path)
  if buf then return text_of(buf) end
  return disk_text(path)
end

local function nested_tool(call)
  return vim.iter(NESTING[call.tool] or {}):any(function(key) return call.input[key] ~= nil end)
end

local function can_change(call) return call.is_guarded or call.category == "edit" or call.category == "delete" or nested_tool(call) end

local function changes_unseen(state)
  return vim.iter(state.waiting):any(function(call)
    return not PREVIEWED[call.tool] and (call.category ~= "read" or nested_tool(call))
  end)
end

local function known_problem(state, session, tool, input, ctx)
  local edit, name = EDITS[tool], type(input.path) == "string" and full_path(input.path)
  local buf = name and loaded_buf(paths.resolve(name) or "")
  local path = name and guarded(name, buf)
  if not edit or not path or not registry().is_default("tool." .. tool) or changes_unseen(state) then return nil end
  local preview = ctx and type(ctx.batch_preview) == "function" and ctx.batch_preview(input.path) or nil
  local before = preview and split(preview) or lines_at(path)
  if not before and vim.uv.fs_stat(path) then return nil end
  local is_dos = buf and vim.bo[buf].fileformat == "dos"
  local function plain(text) return is_dos and (text:gsub("\r\n", "\n")) or text end
  local after = edit(input, before or {}, plain)
  local problem = after and file_limits.problem(before, after, path)
  if problem then return problem, path end
  checked[session] = after and { path = path, before = before or {}, after = after } or nil
end

local function names_of_call(call)
  local input = call.input
  if WHOLE_FILES[call.tool] then return sessions.path_arguments(call.session, call.tool, input) end
  if ONE_FILE[call.tool] and call.tool ~= "bulk_replace" then return { input.path } end
  if not ORG_WITH_FILE[call.tool] or type(input.file) ~= "string" then return nil end
  if call.tool ~= "org_move" or input.to_file then return { input.file, input.to_file } end
  return not vim.startswith(tostring(input.to or ""), "id:") and { input.file } or nil
end

local function waits_for(state, path)
  return vim.iter(state.waiting):any(function(call)
    if not can_change(call) then return false end
    local names = names_of_call(call)
    return not names or vim.iter(names):any(function(name)
      if type(name) ~= "string" then return false end
      if ORG_WITH_FILE[call.tool] and not name:find("/", 1, true) then return vim.fs.basename(path) == vim.fs.basename(name) end
      local full = full_path(name)
      return full ~= nil and paths.resolve(full) == path
    end)
  end)
end

local function move_problem(state, from, to)
  local old, new = from and paths.resolve(from), to and paths.resolve(to)
  if not old or not new then return nil end
  local is_from, is_to = guarded(old, loaded_buf(old)), guarded(new)
  if not is_from and not is_to then return nil end
  if waits_for(state, old) then return EARLIER, old end
  if not vim.uv.fs_stat(old) then return nil end
  local lines = lines_at(old)
  if not lines then return nil end
  return file_limits.problem(is_from and lines or nil, is_to and lines or nil, old, new), old
end

local function delete_problem(state, path)
  local resolved = path and guarded(path, loaded_buf(paths.resolve(path) or ""))
  if not resolved then return nil end
  if waits_for(state, resolved) then return EARLIER, resolved end
  local lines = lines_at(resolved)
  if not lines then return nil end
  return file_limits.problem(lines, nil, resolved), resolved
end

local function whole_file_problem(state, tool, category, input)
  local moves = tool == "move_file" and { input } or tool == "move_files" and input.moves or {}
  for _, move in ipairs(type(moves) == "table" and moves or {}) do
    if type(move) == "table" and type(move.from) == "string" and type(move.to) == "string" then
      local problem, path = move_problem(state, full_path(move.from), full_path(move.to))
      if problem then return "moving the file there is refused: " .. problem, path end
    end
  end
  if category ~= "delete" then return nil end
  local all = vim.list_extend({ input.path }, type(input.paths) == "table" and input.paths or {})
  for _, each in ipairs(all) do
    local problem, path = delete_problem(state, type(each) == "string" and full_path(each) or nil)
    if problem then return "deleting the file is refused: " .. problem, path end
  end
end

local function is_guarded_tool(tool, category, input)
  return (category == "edit" or category == "delete") and type(input) == "table" and not require("straps-org.tool_list").of(tool)
end

local function state_of(session)
  states[session] = states[session] or { waiting = {}, ran = {} }
  return states[session]
end

local function watch_files(call)
  for _, each in ipairs(sessions.path_arguments(call.session, call.tool, call.input)) do
    local name = each ~= "" and full_path(each)
    local path = name and paths.resolve(name)
    if path and not loaded_buf(path) and guarded(path) and vim.uv.fs_stat(path) then
      pcall(registry().call, "fn.load_file_buf", fn.bufadd(name))
    end
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    local path = name ~= "" and vim.bo[buf].buftype == "" and guarded(name, buf)
    if path and api.nvim_buf_is_loaded(buf) then
      if not call.files[buf] then watch(call, path, buf) end
    elseif path and not ONE_FILE[call.tool] then
      call.unloaded[path] = disk_text(path)
    end
  end
end

local function add_loaded(call)
  for path, lines in pairs(call.unloaded) do
    local buf = loaded_buf(path)
    if buf and not call.files[buf] then
      entry_of(call, path, buf)
    elseif not buf and call.closed[path] then
      call.files[path] = { path = path, lines = lines, by_agent = true, is_unsure = true }
    end
  end
  call.unloaded, call.closed = {}, {}
end

local function begin(call)
  if not call.is_guarded then return end
  local problem, path = whole_file_problem({ waiting = {} }, call.tool, call.category, call.input)
  call.late = { problem and problem:gsub("^[^:]*: ", ""), path }
  listen(call)
  watch_files(call)
end

local function put_back(session, buf, lines, is_saved)
  local now, first, last = api.nvim_buf_get_lines(buf, 0, -1, false), 1, 0
  while first <= #now and first <= #lines and now[first] == lines[first] do first = first + 1 end
  while last < #now - first + 1 and last < #lines - first + 1 and now[#now - last] == lines[#lines - last] do last = last + 1 end
  return pcall(api.nvim_buf_call, buf, function()
    vim.cmd("let &l:undolevels = &l:undolevels")
    api.nvim_buf_set_lines(buf, first - 1, #now - last, false, vim.list_slice(lines, first, #lines - last))
    if is_saved then vim.cmd("silent noautocmd update") end
    registry().call("fn.mark_seen", session, buf, true)
  end)
end

local function check_file(call, file)
  if not file.by_agent then return nil end
  local is_open = file.buf and api.nvim_buf_is_valid(file.buf) and api.nvim_buf_is_loaded(file.buf)
  local path = is_open and path_of(file) or file.path
  local on_disk = disk_text(path)
  local now = is_open and text_of(file.buf) or on_disk
  if not now then return nil end
  local problem = file_limits.problem(file.lines, now, path)
  if not problem or file.earlier and not file_limits.problem(file.earlier, now, path) then return nil end
  local place, is_saved = ("%s in %s"):format(problem, shown(path)), is_open and not vim.bo[file.buf].modified
  if file.is_unsure or is_saved and not (on_disk and same_lines(on_disk, now)) then
    report(call.tool, ("%s, but it happened during the tool. %s. Look at the file."):format(place, UNSURE))
    return ("%s, but it happened during this tool. %s. Tell the user."):format(place, UNSURE), problem
  end
  local ok, reason = put_back(call.session, file.buf, file.lines, is_saved)
  if not ok then
    report(call.tool, ("%s, but it happened, and straps-org could not take it back: %s"):format(place, tostring(reason)))
    return ("%s, but this tool did it, and it could not be taken back. Tell the user."):format(place), problem
  end
  local ending = is_saved and "in this file and saved it" or "in this file, which has unsaved changes"
  report(call.tool, ("%s. straps-org took back all changes of the tool %s."):format(place, ending))
  return ("%s. straps-org took back all changes of this tool %s."):format(place, ending), problem
end

local function settle(call)
  if not call or call.is_settled then return end
  call.is_settled = true
  if not call.is_guarded then return end
  for _, id in ipairs(call.commands) do pcall(api.nvim_del_autocmd, id) end
  add_loaded(call)
  local out, first = {}, nil
  local late, path = unpack(call.late)
  if late and not vim.uv.fs_stat(path) then
    report(call.tool, ("%s in %s, but it happened. Look at the file."):format(late, shown(path)))
    out[1], first = ("%s in %s, but this tool did it. Tell the user."):format(late, shown(path)), late
  end
  local files = vim.tbl_values(call.files)
  table.sort(files, function(a, b) return a.path < b.path end)
  for _, file in ipairs(files) do
    local text, problem = check_file(call, file)
    out[#out + 1], first = text, first or problem
    file.lines, file.earlier = nil, nil
  end
  if first then out[#out + 1] = advice(first) end
  call.files, call.answer = {}, first and table.concat(out, "\n") or nil
end

local function settle_all(state)
  settle(state.inner)
  settle(state.running)
  state.inner, state.running = nil, nil
end

local function take(list, tool, input)
  for index, call in ipairs(list) do
    if call.tool == tool and (input == nil or vim.deep_equal(call.input, input)) then return table.remove(list, index) end
  end
end

local function drop_ran(state)
  for _, call in ipairs(state.ran) do call.input = nil end
  state.ran = {}
end

local function forget(session)
  if states[session] then drop_ran(states[session]) end
  states[session], checked[session] = nil, nil
end

local function is_gating(session) return (vim.b[session].straps_phase or ""):find("^gate: ") ~= nil end

local function change_phase(state, session, phase)
  if phase:find("^gate: ") then
    if state.running or #state.ran > 0 then
      settle_all(state)
      drop_ran(state)
    end
    return
  end
  local tool = phase:match("^tool: (.*)$")
  local call = tool and take(state.waiting, tool)
  if tool and not call and state.running and state.running.tool == tool then return end
  settle_all(state)
  if not tool then
    forget(session)
    return
  end
  if not call then return end
  state.running = call
  table.insert(state.ran, call)
  begin(call)
end

function M.on_phase(session, phase)
  if not states[session] then return end
  local ok, problem = xpcall(change_phase, debug.traceback, states[session], session, phase)
  if not ok then messages.show("straps-org: the check of the file tools failed: " .. tostring(problem), vim.log.levels.ERROR) end
end

local function follow_phase(session)
  if followed[session] then return end
  followed[session] = true
  local callback = "{_, key, change -> v:lua.require'straps-org.file_tools'.on_phase(%d, get(change, 'new', ''))}"
  vim.cmd(("call dictwatcheradd(getbufvar(%d, ''), 'straps_phase', " .. callback .. ")"):format(session, session))
end

local function held_problem(session, tool, input)
  for _, each in ipairs(sessions.path_arguments(session, tool, input)) do
    local name = full_path(each)
    local path = name and guarded(name, loaded_buf(paths.resolve(name) or ""))
    local reason = path and edit.held(path)
    if reason then return reason end
  end
end

function M.before(session, tool, category, input, ctx)
  if not is_guarded_tool(tool, category, input) then return nil end
  local held = held_problem(session, tool, input)
  if held then return ("%s. Nothing was changed. Do other work first, and try this call again later."):format(held) end
  local state = is_gating(session) and states[session] or { waiting = {} }
  local problem, path = whole_file_problem(state, tool, category, input)
  if not problem then problem, path = known_problem(state, session, tool, input, ctx) end
  if not problem then return nil end
  report(tool, ("%s. The tool was refused."):format(placed(problem, shown(path))))
  return ("%s. Nothing was changed. %s"):format(placed(problem, path), advice(problem))
end

function M.approve(tool, input, ctx)
  local session = ctx and ctx.bufnr
  if type(session) ~= "number" or not api.nvim_buf_is_valid(session) or type(input) ~= "table" then return end
  local ok, category = pcall(registry().try_call, "fn.capability", tool, input)
  category = ok and category or nil
  local call = { session = session, tool = tool, category = category, input = vim.deepcopy(input), files = {}, unloaded = {}, closed = {},
    commands = {}, is_guarded = is_guarded_tool(tool, category, input) }
  local state = state_of(session)
  follow_phase(session)
  if is_gating(session) then
    table.insert(state.waiting, call)
    return
  end
  settle(state.inner)
  state.inner = call
  begin(call)
end

function M.after(session, tool, input, result)
  local state = states[session]
  if not state then return nil end
  local call = state.inner and take({ state.inner }, tool, input)
  if call then
    settle(call)
    state.inner = nil
  else
    settle_all(state)
    call = take(state.ran, tool, input)
  end
  if call then call.input = nil end
  if not call or not call.answer then return nil end
  local has_result = type(result) == "string" and result ~= ""
  return call.answer .. (has_result and "\nThe tool answered: " .. result or "")
end

function M.after_run(session)
  if sessions.running(session) or not states[session] then return end
  settle_all(states[session])
  forget(session)
end

return M
