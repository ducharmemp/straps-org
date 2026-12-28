local agents = require("straps-org.agents")
local code = require("straps-org.run_code")
local config = require("straps-org.config")
local disk = require("straps-org.disk")
local draw = require("straps-org.draw")
local edit = require("straps-org.edit")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local results = require("straps-org.run_result")
local source = require("straps-org.source")

local M = {}
local api, fn, uv = vim.api, vim.fn, vim.uv
local NS = api.nvim_create_namespace("straps-org-run")
local MOST_OUTPUT = 16 * 1024 * 1024
local LONGEST_END = 1500

local runs, last_outputs, output_buf = {}, {}, nil

local function say(text, level) messages.answer("Org: " .. text, level) end
local function show(text, level) messages.show("Org: " .. text, level) end

local function straps_loaded() return package.loaded["straps"] ~= nil end

local function tool_is_running()
  local registry = package.loaded["straps.registry"]
  return registry ~= nil and registry.tool_body_running_here ~= nil and registry.tool_body_running_here()
end

local function show_output(title, sections, tell_user)
  local lines = { title }
  for _, section in ipairs(sections) do
    vim.list_extend(lines, { "", section[1] })
    vim.list_extend(lines, section[2])
  end
  if not (output_buf and api.nvim_buf_is_valid(output_buf)) then
    output_buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(output_buf, ("[Org output %d]"):format(output_buf))
    vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = output_buf, desc = "Org: close the output" })
  end
  vim.bo[output_buf].modifiable = true
  api.nvim_buf_set_lines(output_buf, 0, -1, false, lines)
  vim.bo[output_buf].modifiable = false
  if fn.win_findbuf(output_buf)[1] then return end
  local win = api.nvim_get_current_win()
  local ok = pcall(function() vim.cmd("noautocmd belowright sbuffer " .. output_buf) end)
  if not ok then return tell_user(title .. ". The window for the output cannot open here") end
  api.nvim_win_set_height(0, math.max(3, math.min(#lines, math.floor(vim.o.lines / 3))))
  api.nvim_set_current_win(win)
end

local function printed(item, out, most)
  if not item.is_wrapped then return (results.lines(out.stdout, most)) end
  if not out.has_begun then return {} end
  local value = results.read(item, out.stdout, most)
  return value and results.as_text(value) or (results.lines(out.stdout, most))
end

local function show_result(item, out, title, tell_user)
  local sections = {}
  local errors, lines = results.lines(out.stderr), printed(item, out)
  if #errors > 0 then sections[1] = { item.is_wrapped and "Errors, and what the code printed:" or "Errors:", errors } end
  if #lines > 0 then sections[#sections + 1] = { "Output:", lines } end
  if #sections == 0 then sections[1] = { "The block printed nothing.", {} } end
  show_output(title, sections, tell_user or show)
end

local function read(buf)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local settings = config.for_lines(lines)
  return parse.outline(lines, settings), settings
end

local function real_path(name) return paths.resolve(name) or name end

local function path_of(buf) return real_path(api.nvim_buf_get_name(buf)) end

local function of_buffer(list, buf)
  return vim.iter(vim.tbl_values(list)):find(function(each) return each.buf == buf end) or list[path_of(buf)]
end

local function shown_path(name, real)
  return real == name and name or ("%s, which leads to %s"):format(name, real)
end

local function label_of(block, row) return ("%s (line %d)"):format(block.name or block.language or "block", (row or block.row) + 1) end

local function has_unsaved_buffer(path)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local is_unsaved = api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified and vim.bo[buf].buftype == ""
    if is_unsaved and paths.leads_to(api.nvim_buf_get_name(buf), path) then return true end
  end
  return false
end

local function target_of(item, block, path)
  local headers = block.headers
  if not headers.file and not headers["file-ext"] then return nil end
  local name = headers.file
  if not name or name == "" then
    if not block.name or not headers["file-ext"] then code.refuse(":file-ext needs :file or a name of the block") end
    name = block.name .. "." .. headers["file-ext"]
  end
  if not name:find("^[/~]") then name = vim.fs.joinpath(item.output_folder or item.folder, name) end
  name = vim.fs.normalize(name, { expand_env = false })
  local answer = paths.writable(name, { kind = "user" })
  if answer.decision == "refuse" then code.refuse("%s cannot be written: %s", name, answer.reason) end
  if paths.leads_to(name, path) then code.refuse(":file is the Org file itself") end
  local stat = uv.fs_stat(answer.path)
  if stat and stat.type ~= "file" then code.refuse("%s is not a file", name) end
  local writes = not (item.words.form == "link" or item.words.form == "graphics")
  local folder_of_file = vim.fs.dirname(answer.path)
  local parent = uv.fs_stat(folder_of_file)
  local is_made = vim.iter(item.made):any(function(each) return vim.startswith(real_path(each) .. "/", folder_of_file .. "/") end)
  if parent and parent.type ~= "directory" or not parent and not is_made and (writes or #item.made == 0) then
    code.refuse("the folder of %s does not exist", name)
  end
  if writes and parent and not uv.fs_access(stat and answer.path or folder_of_file, "W") then code.refuse("%s cannot be written", name) end
  return { path = name, real = answer.path, exists = stat ~= nil, protected = answer.decision == "ask" and answer.reason or nil,
    mode = source.mode(headers["file-mode"], "file-mode"), writes = writes, is_unsaved = has_unsaved_buffer(answer.path) }
end

local function prepare(view, row, names)
  local outline, blocks, path = view.outline, view.blocks, view.path
  local block
  for _, each in ipairs(blocks) do if each.row == row then block = each end end
  if not block then return { problem = "there is no source block here" } end
  local item = code.build(block, blocks, outline, path, names)
  item.buf, item.path, item.label, item.row, item.is_check = view.buf, path, label_of(block), row, view.is_check
  item.is_inside = code.inside_result(outline, block.row)
  if item.problem then return item end
  return code.attempt(item, function()
    item.real_folder = real_path(item.folder)
    if item.is_check then return end
    item.target = target_of(item, block, path)
    local handling = item.words.handling
    if handling == "append" or handling == "prepend" then
      if not results.fits(results.find(outline, block), results.expected_kind(item)) then
        code.refuse(":results %s: the present result has another form", handling)
      end
    end
  end)
end

local function view_of(buf)
  local outline, settings = read(buf)
  return { buf = buf, path = path_of(buf), outline = outline, settings = settings, blocks = source.blocks(outline, settings) }
end

local QUIET = { silent = true, none = true, discard = true }

local function result_place(item)
  if item.is_check then return "only the exit code counts. Nothing is written below the block" end
  if QUIET[item.words.handling] then return "is not written into the Org file" end
  return (item.target and "a link " or "") .. (item.block.name and "at #+RESULTS: " .. item.block.name or "below the block")
end

local function facts_of(item)
  local function fact(name, text, group)
    return { { (" %-10s"):format(name), "StrapsOrgDim" }, { (agents.readable(text)), group } }
  end
  local name = item.shown_label or item.label
  local label = ("%s, runs after DONE, without another question. After %d s it is stopped"):format(name, item.timeout)
  local rows = { item.is_check and fact("Check", label) or fact("Block", item.label), fact("Program", table.concat(item.programs, ", ")),
    fact("Folder", shown_path(item.folder, item.real_folder)) }
  if item.is_inside then rows[#rows + 1] = { { " ! A program wrote this block as a result", "StrapsOrgLate" } } end
  for _, each in ipairs(item.made) do rows[#rows + 1] = fact("", "this folder is made: " .. each, "StrapsOrgLate") end
  rows[#rows + 1] = fact("Result", result_place(item))
  local file = item.target
  if file then
    local what = not file.writes and "the block writes it itself" or file.exists and "is replaced" or "is made"
    rows[#rows + 1] = fact("File", ("%s: %s"):format(shown_path(file.path, file.real), what))
    if file.mode then
      local when = file.writes and "gets" or "gets, if this run writes it,"
      rows[#rows + 1] = fact("", ("the file %s the mode %03o"):format(when, file.mode), "StrapsOrgLate")
    end
  end
  if file and file.is_unsaved then
    rows[#rows + 1] = { { " ! The file is open in Neovim with unsaved changes", "StrapsOrgLate" } }
  end
  if file and file.protected then
    rows[#rows + 1] = { { (" ! The file is protected: %s"):format(file.protected), "StrapsOrgLate" } }
  end
  if item.has_input and not item.is_wrapped and (item.language == "python" or item.language == "js") then
    rows[#rows + 1] = fact("", "with :stdin, modules beside the Org file are not found")
  end
  if #item.unused > 0 then rows[#rows + 1] = fact("Not used", table.concat(item.unused, " ")) end
  return rows
end

local function text_rows(item)
  local rows = {}
  for _, part in ipairs(item.parts) do
    for _, line in ipairs(vim.split(part[1], "\n", { plain = true })) do
      rows[#rows + 1] = { { " " .. (agents.readable(line)), part[2] == "code" and "StrapsOrgTitle" or "StrapsOrgDim" } }
    end
  end
  return rows
end

local function question_rows(items, skipped)
  local rows = { { { (" bash runs the text below, after your login profile. After %d s it is stopped"):format(items[1].timeout) } } }
  if #items > 1 then rows[#rows + 1] = { { " Files that an earlier block changes are not shown here", "StrapsOrgLate" } } end
  for _, each in ipairs(skipped) do
    rows[#rows + 1] = { { (" %s: "):format(each.again and "asks again at its turn" or "skipped"), "StrapsOrgDim" },
      { (agents.readable(each.label .. ", " .. each.reason)) } }
  end
  for _, item in ipairs(items) do
    rows[#rows + 1] = { { "" } }
    vim.list_extend(rows, facts_of(item))
    rows[#rows + 1] = { { "" } }
    vim.list_extend(rows, text_rows(item))
  end
  return rows
end

local function flat(rows)
  return vim.tbl_map(function(row) return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row)) end, rows)
end

local function signature(item)
  return table.concat(vim.list_extend(vim.list_slice(flat(facts_of(item)), 2), { item.timeout, item.command }), "\n")
end

local function ask(items, skipped, on_yes, on_no)
  local count = #items
  agents.question(question_rows(items, skipped or {}), { title = "Run code", heading = count == 1 and items[1].label or count .. " blocks",
    does = count == 1 and "Run this block?" or ("Run these %d blocks, one after the other?"):format(count),
    keys = { { "y", "run", whole = true }, { "n", "cancel" } },
    on_answer = function(key)
      vim.schedule(function() if key == "y" then on_yes() elseif on_no then on_no() end end)
    end })
end

local function mark_row(run)
  if not api.nvim_buf_is_loaded(run.buf) then return nil end
  return api.nvim_buf_get_extmark_by_id(run.buf, NS, run.mark, {})[1]
end

local function draw_state(run)
  if not run.mark or #fn.win_findbuf(run.buf) == 0 then return end
  local row = mark_row(run)
  if not row then return end
  local text = run.begun and ("  running %d s"):format(math.floor((uv.hrtime() - run.begun) / 1e9)) or "  waiting"
  run.shown = api.nvim_buf_set_extmark(run.buf, NS, row, 0,
    { id = run.shown, virt_text = { { text, "StrapsOrgSoon" } }, virt_text_pos = "eol" })
end

local function kill_group(run)
  if run.stopped_by == nil then run.stopped_by = "user" end
  if run.remove_approval then run.remove_approval() end
  for _, stop in ipairs(run.stops) do pcall(stop) end
  vim.defer_fn(function() run.on_done(nil, "stopped") end, LONGEST_END)
end

local function resume(co, scope)
  local registry = package.loaded["straps.registry"]
  local before = registry.active_scope()
  if scope then registry.set_active_scope(scope) end
  local ok, problem = coroutine.resume(co)
  registry.set_active_scope(before)
  return ok, problem
end

local function start_with_straps(run, command, on_done)
  local registry, pipeline = require("straps.registry"), require("straps.pipeline")
  if type(pipeline.observe_command) ~= "function" then return on_done(nil, "this version of Straps is too old to run blocks") end
  require("straps.ui").load_registries()
  registry.freeze_guards()
  if next(registry.granted(run.scope)) then return on_done(nil, "this buffer holds permissions already, so nothing was run") end
  local function forget() registry.clear_grants(run.scope) end
  local co
  local ctx = { bufnr = run.scope, cancelled = function() return run.stopped_by ~= nil end,
    on_cancel = function(stop) run.stops[#run.stops + 1] = stop end }
  local slots = registry.subprocess_state()
  function ctx.await(start)
    forget()
    local is_done, values, is_waiting, queued = false, { n = 0 }, false, #slots.waiters
    start(function(...)
      if is_done then return end
      is_done, values = true, vim.F.pack_len(...)
      if is_waiting then
        vim.schedule(function()
          local ok, problem = resume(co, run.scope)
          if not ok then on_done(nil, tostring(problem)) end
        end)
      end
    end)
    if #slots.waiters <= queued then
      run.begun = uv.hrtime()
      run.on_begin()
    end
    if not is_done then
      is_waiting = true
      coroutine.yield()
    end
    return vim.F.unpack_len(values)
  end
  co = coroutine.create(function()
    local ok, result = pcall(function()
      local before = registry.set_active_scope(run.scope)
      local key = registry.tool_grant_key("bash")
      registry.set_active_scope(before)
      if not pipeline.observe_command_on_confirm then registry.grant(run.scope, key) end
      local input = { command = command, timeout_ms = run.timeout * 1000 }
      if run.is_approved then run.remove_approval = require("straps-org.classifier").approve_call(run.scope, input) end
      return pipeline.observe_command(input, ctx, function(is_asking)
        if not is_asking then return forget() end
        if run.stopped_by ~= nil then error("stopped", 0) end
        if not api.nvim_buf_is_loaded(run.scope) then error("its buffer was closed, so nothing was run", 0) end
        registry.grant(run.scope, key)
      end)
    end)
    forget()
    if not ok then return on_done(nil, (tostring(result):gsub("^observe_command: ", ""))) end
    on_done({ exit = result.exit, stdout = result.stdout, stderr = result.stderr })
  end)
  local ok, problem = resume(co)
  if not ok then
    forget()
    on_done(nil, tostring(problem))
  end
end

local function start_alone(run, command, on_done)
  local bash = fn.exepath("bash")
  if bash == "" then return on_done(nil, "the program bash is not installed") end
  local size, parts, open_pipes, ended, problem = 0, { stdout = {}, stderr = {} }, 2, nil, nil
  local pipes, timer, process, pid = { stdout = uv.new_pipe(), stderr = uv.new_pipe() }, uv.new_timer(), nil, nil
  function run.close()
    for _, handle in ipairs({ timer, pipes.stdout, pipes.stderr }) do if not handle:is_closing() then handle:close() end end
  end
  local function check()
    if not ended or open_pipes > 0 and not problem and not run.stopped_by then return end
    vim.schedule(function()
      if run.stopped_by or problem then return on_done(nil, problem or "stopped") end
      if ended.signal ~= 0 then return on_done(nil, ("the signal %d ended it"):format(ended.signal)) end
      on_done({ exit = ended.code, stdout = table.concat(parts.stdout), stderr = table.concat(parts.stderr) })
    end)
  end
  local function kill()
    uv.kill(-pid, "sigkill")
    check()
  end
  local function give_up(reason)
    problem = reason
    kill()
    vim.schedule(function() vim.defer_fn(function() on_done(nil, reason) end, LONGEST_END) end)
  end
  process, pid = uv.spawn(bash, { args = { "-lc", command }, stdio = { nil, pipes.stdout, pipes.stderr }, cwd = fn.getcwd(-1, -1),
    detached = true }, function(exit, signal)
    process:close()
    ended = { code = exit, signal = signal }
    check()
  end)
  if not process then return on_done(nil, "bash did not start: " .. tostring(pid)) end
  run.stops[1] = kill
  for name, pipe in pairs(pipes) do
    pipe:read_start(function(_, data)
      if not data then
        open_pipes = open_pipes - 1
        return check()
      end
      size = size + #data
      if size <= MOST_OUTPUT then
        table.insert(parts[name], data)
      elseif not problem then
        give_up("the output is larger than 16 MiB, so it was dropped")
      end
    end)
  end
  timer:start(run.timeout * 1000, 0, function()
    if not problem then give_up(("it took longer than %d s, so its output was dropped"):format(run.timeout)) end
  end)
end

local function after_marker(text, marker)
  local _, stop = text:find(marker .. "\n", 1, true)
  return stop and text:sub(stop + 1)
end

local function state_of_file(path)
  local stat = uv.fs_stat(path)
  if not stat then return "missing" end
  return ("%d.%d %d %d %s"):format(stat.mtime.sec, stat.mtime.nsec, stat.size, stat.ino, fn.sha256(disk.read(path) or ""))
end

local function open_folders(folder)
  uv.fs_chmod(folder, 448)
  for name, kind in vim.fs.dir(folder) do if kind == "directory" then open_folders(vim.fs.joinpath(folder, name)) end end
end

local function remove_folder(run)
  local folder = run.folder
  if not folder then return end
  run.folder = nil
  pcall(open_folders, folder)
  pcall(vim.fs.rm, folder, { recursive = true, force = true })
  if uv.fs_lstat(folder) then show("the private folder of the run stays: " .. folder) end
end

local ENDS = {
  { kind = "time", "exceeded its timeout", "it took longer than" },
  { kind = "size", "output exceeded", "the output is larger" },
  { kind = "signal", "signal %d+ killed bash", "the signal %d+ ended it" },
}

local function end_of(run, result, problem)
  local item = run.item
  if not result then
    local kind = run.stopped_by and "stopped" or "refused"
    for _, each in ipairs(kind == "refused" and ENDS or {}) do
      if problem:find(each[1]) or problem:find(each[2]) then kind = each.kind end
    end
    local why = ("%s: %s"):format(item.label, run.stopped_by and "stopped. Its output is dropped" or problem)
    local last = run.buf and api.nvim_buf_is_valid(run.buf) and of_buffer(last_outputs, run.buf) or last_outputs[run.path] or {}
    last_outputs[run.path] = vim.tbl_extend("force", last, { later = why })
    return { kind = kind, problem = problem, words = why, signal = kind == "signal" and problem:match("signal (%d+)") or nil }
  end
  local stdout, stderr = after_marker(result.stdout, item.names.marker), after_marker(result.stderr, item.names.marker)
  local out = { stdout = stdout or result.stdout, stderr = stderr or result.stderr, has_begun = stdout ~= nil }
  last_outputs[run.path] = { buf = item.buf, item = item, out = out, exit = result.exit, time = os.date("%H:%M:%S") }
  return { kind = "exit", exit = result.exit, out = out }
end

function M.start(item, scope, given)
  local ok, problem = uv.fs_mkdir(item.names.folder, 448)
  if not ok then return nil, "the private folder cannot be made, so nothing was run: " .. tostring(problem) end
  local run = { buf = item.buf, path = item.path, scope = scope, item = item, stops = {}, folder = item.names.folder,
    timeout = item.timeout, on_begin = given.on_begin or function() end, is_approved = given.is_approved == true }
  runs[run.path] = run
  given.on_ready(run)
  local is_settled = false
  function run.on_done(result, why)
    if is_settled then return end
    is_settled, runs[run.path] = true, nil
    if run.remove_approval then run.remove_approval() end
    local ran, ended = xpcall(function()
      if run.close then run.close() end
      remove_folder(run)
      return not (run.is_leaving or run.is_dropped) and end_of(run, result, why)
    end, debug.traceback)
    if run.is_leaving or run.is_dropped then return end
    given.on_end(ran and ended or { kind = "error", problem = ended, words = ("%s: %s"):format(item.label, ended) })
  end
  if not straps_loaded() then run.begun = uv.hrtime() end
  run.on_begin()
  local start = straps_loaded() and start_with_straps or start_alone
  local started, failure = pcall(start, run, item.command, run.on_done)
  if not started then run.on_done(nil, tostring(failure)) end
  return run
end

function M.drop(run)
  run.is_dropped = true
  kill_group(run)
end

function M.is_running(path) return runs[path] ~= nil end

local function finish(run)
  if run.timer then
    run.timer:stop()
    run.timer:close()
  end
  if api.nvim_buf_is_valid(run.buf) and run.shown then pcall(api.nvim_buf_del_extmark, run.buf, NS, run.shown) end
end

local function forget_mark(run) if api.nvim_buf_is_valid(run.buf) then pcall(api.nvim_buf_del_extmark, run.buf, NS, run.mark) end end

local function identity(block)
  return { block.name or false, block.language or false, block.raw, block.switches, block.headers }
end

local function find_again(run, view)
  local row, wanted = mark_row(run), identity(run.item.block)
  local same = vim.tbl_filter(function(block) return vim.deep_equal(identity(block), wanted) end, view.blocks)
  for _, block in ipairs(same) do if block.row == row then return block end end
  return #same == 1 and same[1] or nil
end

local function link_to(path, item)
  local folder = vim.fs.dirname(item.path)
  local relative = vim.fs.relpath(folder, path) or path
  local description = item.block.headers["file-desc"]
  if description == "" then description = relative end
  return description and ("[[file:%s][%s]]"):format(relative, description) or ("[[file:%s]]"):format(relative)
end

local PICTURES = { png = true, jpg = true, jpeg = true, gif = true, webp = true, bmp = true, tif = true, tiff = true, ico = true }

local function put_in_file(item, result, before)
  local target = item.target
  local text = results.as_text(result, item.block.headers.sep and (item.block.headers.sep:gsub("\\t", "\t")) or nil)
  local bytes = result.bytes or #text > 0 and table.concat(text, "\n") .. "\n" or ""
  local now, is_same = state_of_file(target.real), real_path(target.path) == target.real
  local writes = target.writes and now == before and bytes ~= ""
  if writes then
    if now ~= "missing" and PICTURES[(target.real:match("%.([^./]*)$") or ""):lower()] and disk.is_utf8(bytes) and not bytes:find("%z") then
      return nil, target.path .. " is a picture, so the text of the output was not written into it"
    end
    if not is_same then return nil, target.path .. " leads to another place now, so it was not written" end
    local old = now ~= "missing" and disk.read(target.real) or nil
    local ok, problem = disk.write(target.real, bytes, old, true, target.mode)
    if not ok then return nil, ("%s was not written: %s"):format(target.path, problem.message) end
  elseif now == "missing" then
    return nil, target.path .. " was not made"
  end
  if target.mode and (writes or now ~= before) then
    local ok, problem = false, "it leads to another place now"
    if is_same then ok, problem = uv.fs_chmod(target.real, target.mode) end
    if not ok then show(("%s did not get its mode: %s"):format(target.path, problem)) end
  end
  return { kind = "file", link = link_to(target.path, item) }, now ~= before and bytes ~= ""
end

local function with_rest(result)
  if not result.more or not result.lines then return result end
  local lines = vim.list_slice(result.lines)
  lines[#lines + 1] = ("... %d more lines, not written here"):format(result.more)
  return { kind = result.kind, lines = lines, more = result.more }
end

local function write_result(run, out, on_end)
  local item = run.item
  local function keep(reason)
    show_result(item, out, ("%s: %s"):format(item.label, reason))
    on_end(false)
  end
  local needs_all, most = item.target or item.words.type == "file", config.options().source.most_lines
  local result, problem = results.read(item, out.stdout, not needs_all and most or nil)
  if not result then return keep(problem) end
  local opens = false
  if item.target then
    result, problem = put_in_file(item, result, run.file_before)
    if not result then return keep(problem) end
    opens = problem
  elseif item.words.type == "file" then
    local lines = vim.tbl_filter(function(line) return line:find("%S") ~= nil end, result.lines or {})
    if #lines == 1 then
      local name = vim.trim(lines[1])
      local is_address = name:find("^%a[%w+.-]*://") or name:find("^file:")
      if not name:find("^[/~]") then name = vim.fs.normalize(vim.fs.joinpath(item.folder, name), { expand_env = false }) end
      result = { kind = "file", link = is_address and "[[" .. vim.trim(lines[1]) .. "]]" or link_to(name, item) }
    else
      result = results.read(item, out.stdout, most)
    end
  end
  if QUIET[item.words.handling] then
    show(("%s ran. %s"):format(item.label, printed(item, out, 1)[1] or "It printed nothing"), vim.log.levels.INFO)
    return on_end(true)
  end
  if not api.nvim_buf_is_loaded(run.buf) then return keep("the Org file was closed, so nothing was written") end
  if not vim.bo[run.buf].modifiable or vim.bo[run.buf].readonly and not vim.bo[run.buf].modified then
    return keep("the Org file is read-only, so nothing was written")
  end
  local view = view_of(run.buf)
  local block = find_again(run, view)
  if not block then return keep("the block changed while it ran, so nothing was written") end
  local more = result.more
  local hunk, note, is_same = results.write(view.outline, view.settings, item, block, with_rest(result))
  if is_same then
    show(("%s: %s"):format(item.label, note), vim.log.levels.INFO)
    return on_end(true)
  end
  if not hunk then return keep(note) end
  if note then show(("%s: %s"):format(item.label, note)) end
  if more then show(("%s: %d more lines are only in the output window"):format(item.label, more), vim.log.levels.INFO) end
  if opens then show_result(item, out, item.label .. ": the program wrote the file itself, so its output is only here") end
  local function permit(path, reason, done)
    done(fn.confirm(("%s is protected (%s). Edit it?"):format(path, reason), "&Yes\n&No", 2) == 1)
  end
  edit.apply({ actor = { kind = "user" }, origin = "buffer", file = api.nvim_buf_get_name(run.buf), permit = permit,
    text = { hunks = { hunk } } }, function(answer)
    if not answer.ok then return keep(answer.message or answer.reason) end
    local message = results.lines(out.stderr, 1)[1]
    if message then show(("%s ran, with messages: %s"):format(item.label, fn.strcharpart(message, 0, 100)), vim.log.levels.INFO) end
    for _, win in ipairs(fn.win_findbuf(run.buf)) do draw.refresh(win) end
    on_end(true)
  end)
end

local function settle(run, ended, on_end)
  finish(run)
  local item = run.item
  local function done(is_written)
    forget_mark(run)
    on_end(is_written)
  end
  if ended.kind ~= "exit" then
    show(ended.words)
    return done(false)
  end
  local out = ended.out
  if not out.has_begun then
    show_result(item, out, item.label .. ": the login profile ended before the block began")
    return done(false)
  end
  if ended.exit ~= 0 then
    local hint = ""
    if item.language == "python" and not item.is_wrapped and out.stderr:find("'return' outside function", 1, true) then
      hint = ". Add :results value to use return"
    end
    show_result(item, out, ("%s failed with exit code %d. The earlier result stays%s"):format(item.label, ended.exit, hint))
    return done(false)
  end
  write_result(run, out, done)
end

local function launch(item, on_end, tell_user)
  local buf = item.buf
  if of_buffer(runs, buf) then
    tell_user("a block of this file runs already")
    return on_end(false)
  end
  local run
  local started, problem = M.start(item, buf, {
    is_approved = true,
    on_ready = function(given)
      run = given
      run.mark = api.nvim_buf_set_extmark(buf, NS, item.row, 0, {})
      if item.target then run.file_before = state_of_file(item.target.real) end
      run.timer = uv.new_timer()
      run.timer:start(1000, 1000, vim.schedule_wrap(function() if runs[run.path] == run then draw_state(run) end end))
    end,
    on_begin = function() draw_state(run) end,
    on_end = function(ended) settle(run, ended, on_end) end,
  })
  if not started then
    tell_user(problem)
    return on_end(false)
  end
end

local function refusal(buf)
  if api.nvim_buf_get_name(buf) == "" then return "save the file first. A result needs a file" end
  if tool_is_running() then return "a tool of an agent runs now. Only you can run a block" end
  if of_buffer(runs, buf) then return ("a block of this file runs already. %svk stops it"):format(config.options().prefix) end
  if source.unwritten(buf) then return "an edit window of a block holds text that is not written back. Write it back or drop it first" end
end

local function protected_file_allowed(item)
  local target = item.target
  if not target or not target.protected or not target.writes and not target.mode then return true end
  local name = shown_path(target.path, target.real)
  return fn.confirm(("The run changes the file %s, which is protected (%s). Go on?"):format(name, target.protected), "&Yes\n&No", 2) == 1
end

local function run_one(buf, find_row, on_end, tell_user, shown)
  local row = find_row()
  local names = shown and shown.names or code.names()
  local item = row and prepare(view_of(buf), row, names) or { problem = "the block is gone" }
  if item.problem then
    tell_user((item.label and item.label .. ": " or "") .. item.problem)
    return on_end(false)
  end
  if shown and signature(shown) == signature(item) then return launch(item, on_end, tell_user) end
  if shown then
    tell_user(item.label .. " changed since you saw it, so it is shown again", vim.log.levels.INFO)
    return run_one(buf, find_row, on_end, tell_user)
  end
  if not protected_file_allowed(item) then return on_end(false) end
  ask({ item }, {}, function()
    local why = api.nvim_buf_is_loaded(buf) and refusal(buf) or not api.nvim_buf_is_loaded(buf) and "the Org file was closed"
    if why then
      say(why)
      return on_end(false)
    end
    run_one(buf, find_row, on_end, say, item)
  end, function() on_end(false) end)
end

local function anchored(buf, row)
  local mark = api.nvim_buf_set_extmark(buf, NS, row, 0, {})
  local function find()
    if not api.nvim_buf_is_loaded(buf) then return nil end
    return api.nvim_buf_get_extmark_by_id(buf, NS, mark, {})[1]
  end
  return find, function() if api.nvim_buf_is_valid(buf) then api.nvim_buf_del_extmark(buf, NS, mark) end end
end

local function block_at(ctx, kit)
  local block = source.at(ctx.state.outline, ctx.state.settings, ctx.row)
  if not block or block.type ~= "src" then kit.stop("there is no source block here") end
  return block
end

function M.run_block(ctx, kit)
  local block = block_at(ctx, kit)
  local why = refusal(ctx.buf)
  if why then kit.stop(why) end
  kit.need_modifiable(ctx)
  local find, drop = anchored(ctx.buf, block.row)
  run_one(ctx.buf, find, drop, say)
end

local function blocks_here(ctx, view)
  local first = view.outline.headings[1]
  return vim.tbl_filter(function(block)
    if not ctx.heading then return not first or block.row < first.row end
    return block.row >= ctx.heading.row and block.row < ctx.heading.subtree_end
  end, view.blocks)
end

local function run_row(buf, list)
  local index = 0
  local function drop_all() for _, each in ipairs(list) do each.drop() end end
  local function next_block(is_good)
    if index > 0 and not is_good then
      local rest = vim.tbl_map(function(each) return each.label end, vim.list_slice(list, index + 1))
      if #rest > 0 then show("did not run: " .. table.concat(rest, ", ")) end
      return drop_all()
    end
    index = index + 1
    local each = list[index]
    if not each then return drop_all() end
    local why = api.nvim_buf_is_loaded(buf) and refusal(buf) or nil
    local tell_user = index == 1 and say or show
    if why then
      tell_user(why)
      return next_block(false)
    end
    run_one(buf, each.find, next_block, tell_user, each.item)
  end
  next_block(true)
end

function M.run_all(ctx, kit)
  local why = refusal(ctx.buf)
  if why then kit.stop(why) end
  kit.need_modifiable(ctx)
  local view = view_of(ctx.buf)
  local here = blocks_here(ctx, view)
  if #here == 0 then kit.stop("there is no source block here") end
  local items, notes, list, earlier = {}, {}, {}, {}
  for _, block in ipairs(here) do
    local label = label_of(block)
    local item = prepare(view, block.row, code.names())
    local missing = item.state and item.state.missing
    if block.resting then
      notes[#notes + 1] = { label = label, reason = "its heading rests" }
    elseif item.is_inside then
      notes[#notes + 1] = { label = label, reason = "a program wrote it as a result" }
    elseif item.problem and missing and earlier[missing] then
      notes[#notes + 1] = { label = label, reason = ("it needs the result of %s"):format(missing), again = true }
      list[#list + 1] = { row = block.row, label = label }
      if block.name then earlier[block.name] = true end
    elseif item.problem then
      notes[#notes + 1] = { label = label, reason = item.problem }
    elseif not protected_file_allowed(item) then
      notes[#notes + 1] = { label = label, reason = "its file is protected" }
    else
      items[#items + 1] = item
      list[#list + 1] = { row = block.row, label = label, item = item }
      if block.name then earlier[block.name] = true end
    end
  end
  if #items == 0 then kit.stop("no block here can run. " .. notes[1].label .. ": " .. notes[1].reason) end
  for _, each in ipairs(list) do each.find, each.drop = anchored(ctx.buf, each.row) end
  ask(items, notes, function() run_row(ctx.buf, list) end, function() for _, each in ipairs(list) do each.drop() end end)
end

function M.run_stop(ctx, kit)
  local run = of_buffer(runs, ctx.buf)
  if not run then kit.stop("no block of this file runs") end
  kill_group(run)
end

function M.run_output(ctx, kit)
  local last = of_buffer(last_outputs, ctx.buf)
  if not last then kit.stop("no block of this file ran yet") end
  if not last.item then kit.stop(last.later) end
  local title = ("%s ended at %s with exit code %d"):format(last.item.label, last.time, last.exit)
  show_result(last.item, last.out, last.later and ("%s. This is an earlier run. The last one is %s"):format(title, last.later) or title, say)
end

function M.run_text(ctx, kit)
  local block = block_at(ctx, kit)
  local item = prepare(view_of(ctx.buf), block.row, code.names())
  if item.problem then kit.stop(item.problem) end
  show_output(item.label .. ": this would run. Nothing was run",
    { { "Facts:", flat(facts_of(item)) }, { "Text for bash:", flat(text_rows(item)) } }, say)
end

function M.run_remove(ctx, kit)
  local outline, settings = ctx.state.outline, ctx.state.settings
  local block = source.at(outline, settings, ctx.row)
  if not block or block.type ~= "src" then
    for _, each in ipairs(source.blocks(outline, settings)) do
      local found = results.find(outline, each)
      if found and ctx.row >= found.row and ctx.row < math.max(found.last, found.row + 1) then block = each end
    end
  end
  if not block or block.type ~= "src" then kit.stop("there is no source block or result here") end
  local hunk, keeps_lines, lost = results.removal(outline, block)
  if not hunk then kit.stop("this block has no result in the file") end
  kit.need_modifiable(ctx)
  kit.request(ctx, { text = { hunks = { hunk } } }, function()
    if keeps_lines then kit.say("the result is removed. Its #+caption, #+attr and #+name lines stay", vim.log.levels.INFO) end
    if lost then kit.say(lost) end
  end)
end

api.nvim_create_autocmd("VimLeavePre", { group = api.nvim_create_augroup("straps-org-run", {}), callback = function()
  for _, run in pairs(vim.tbl_extend("force", {}, runs)) do
    run.is_leaving = true
    kill_group(run)
    remove_folder(run)
  end
end })

api.nvim_create_autocmd("BufWipeout", { group = "straps-org-run", callback = function(event)
  for path, last in pairs(last_outputs) do if last.buf == event.buf then last_outputs[path] = nil end end
end })

M.prepare, M.signature = prepare, signature

function M.shown(item) return vim.list_extend(vim.list_extend(facts_of(item), { { { "" } } }), text_rows(item)) end

return M
