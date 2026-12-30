local disk = require("straps-org.disk")
local messages = require("straps-org.messages")
local undo = require("straps-org.undo")

local M = {}
local api = vim.api

local MARK = "\239\187\191"
local BREAKS = { unix = "\n", dos = "\r\n", mac = "\r" }
local UNICODE = {
  ["utf-16"] = { "utf-16le", "(.)(.)", "%2%1" }, ["utf-16le"] = { "utf-16le" },
  ["ucs-2"] = { "ucs-2le", "(.)(.)", "%2%1" }, ["ucs-2le"] = { "ucs-2le" },
  ["ucs-4"] = { "ucs-4le", "(.)(.)(.)(.)", "%4%3%2%1" }, ["ucs-4le"] = { "ucs-4le" },
}

local baselines, damaged, moved_out = {}, {}, {}

local function hold_marks(buf) return require("straps-org.marks").hold(buf) end
local function refusal(reason, message) return { reason = reason, message = message } end
local function error_line(err)
  local text = tostring(err)
  return vim.trim(text:match("Vim%b():([^\n]+)") or text:match("Vim:([^\n]+)") or text:match("[^\n]+") or "")
end

local function read_disk(path)
  local stat, message, code = vim.uv.fs_stat(path)
  if not stat then return nil, code == "ENOENT" and "absent" or message end
  if stat.type ~= "file" then return nil, "not a file" end
  local file, reason = io.open(path, "rb")
  if not file then return nil, reason end
  local bytes, failure = file:read("*a")
  file:close()
  if not bytes then return nil, failure or "the file cannot be read" end
  return bytes
end

local function encoded(buf, text)
  local options = vim.bo[buf]
  local encoding = options.fileencoding:lower()
  local plain, unicode = encoding == "" or encoding == "utf-8", UNICODE[encoding]
  if options.bomb and (plain or unicode) then text = MARK .. text end
  if plain then return text end
  local out = vim.iconv(text, "utf-8", unicode and unicode[1] or encoding)
  if out and unicode and unicode[2] then out = out:gsub(unicode[2], unicode[3]) end
  return out
end

local function bytes_with(buf, last_break)
  local options = vim.bo[buf]
  if options.binary or options.endoffile then return nil end
  local lines, line_break = api.nvim_buf_get_lines(buf, 0, -1, false), BREAKS[options.fileformat]
  return encoded(buf, table.concat(lines, line_break) .. (last_break and line_break or ""))
end

local function is_empty(buf)
  return api.nvim_buf_line_count(buf) == 1 and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ""
end

local function buffer_bytes(buf)
  return bytes_with(buf, vim.bo[buf].endofline or vim.bo[buf].fixendofline), is_empty(buf) and bytes_with(buf, false) or nil
end

local function holds(buf, bytes)
  local expected, blank = buffer_bytes(buf)
  return bytes ~= nil and (expected == bytes or blank == bytes)
end

local function mark_of(bytes, problem)
  if bytes then return vim.fn.sha256(bytes) end
  return problem == "absent" and "absent" or nil
end

local function keep_ending(buf, bytes)
  local options = vim.bo[buf]
  local adds_break = not options.endofline and options.fixendofline
  if adds_break and #bytes > 0 and bytes == bytes_with(buf, false) then options.fixendofline = false end
end

local function has_org_name(path) return path:find("%.org$") ~= nil or path:find("%.org_archive$") ~= nil end

local function number_of(buf) return buf == 0 and api.nvim_get_current_buf() or buf end

local function time_of(path)
  local stat = vim.uv.fs_stat(path)
  return stat and ("%d.%d %d %d"):format(stat.mtime.sec, stat.mtime.nsec, stat.size, stat.ino) or "absent"
end

local function has_own_writer(buf, path)
  for _, entry in ipairs(api.nvim_get_autocmds({ event = "BufWriteCmd" })) do
    local name = entry.pattern:find("/", 1, true) and path or vim.fs.basename(path)
    if entry.buffer == buf or not entry.buflocal and vim.fn.match(name, vim.fn.glob2regpat(entry.pattern)) >= 0 then return true end
  end
  return false
end

local function may_be_converted(buf, path) return is_empty(buf) and (not has_org_name(path) or has_own_writer(buf, path)) end

function M.record(buf)
  buf = number_of(buf)
  if type(buf) ~= "number" then return false end
  baselines[buf] = nil
  if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" or vim.bo[buf].modified then return false end
  local path = api.nvim_buf_get_name(buf)
  local on_disk = path:find("^/") or path:find("^%a:[/\\]")
  if not on_disk then return false end
  local time = time_of(path)
  local bytes, problem = read_disk(path)
  if bytes then keep_ending(buf, bytes) end
  local same = holds(buf, bytes) or problem == "absent" and is_empty(buf)
  if not same or may_be_converted(buf, path) then return false end
  baselines[buf] = { path = path, mark = mark_of(bytes, problem), time = time }
  return true
end

local function baseline_of(buf)
  local baseline = baselines[buf]
  return baseline and baseline.path == api.nvim_buf_get_name(buf) and baseline or nil
end

local function disk_changed(baseline)
  local bytes, problem = read_disk(baseline.path)
  if mark_of(bytes, problem) == baseline.mark then return nil end
  if not bytes and problem ~= "absent" then return refusal("disk_changed", ("%s cannot be read: %s"):format(baseline.path, problem)) end
  local what = bytes and "changed on disk" or "was deleted from disk"
  local advice = "reload the buffer, or save it to replace the text on disk"
  return refusal("disk_changed", ("%s %s since its buffer was read or saved; %s"):format(baseline.path, what, advice))
end

local function record_again(buf)
  local baseline = baseline_of(buf)
  if M.record(buf) then return true end
  local same_file = baseline and mark_of(read_disk(baseline.path)) == baseline.mark
  local converted = same_file and not vim.bo[buf].modified
  if not converted then baselines[buf] = baseline end
  return false
end

local function shows_file(buf, path)
  if may_be_converted(buf, path) then return false end
  local bytes, problem = read_disk(path)
  if bytes then return holds(buf, bytes) or bytes == bytes_with(buf, false) end
  return problem == "absent" and is_empty(buf)
end

local function check_after_autocommands(buf)
  vim.schedule(function()
    if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].modified then return end
    if not record_again(buf) and not has_org_name(api.nvim_buf_get_name(buf)) then baselines[buf] = nil end
  end)
end

local function keep_marked(buf)
  if not damaged[buf] or vim.bo[buf].modified then return end
  local bytes = read_disk(api.nvim_buf_get_name(buf))
  local shown = bytes and (holds(buf, bytes) or bytes == bytes_with(buf, vim.bo[buf].endofline))
  if shown then damaged[buf] = nil else vim.bo[buf].modified = true end
end

local function reload(buf)
  local follows = vim.bo[buf].autoread
  if follows == nil then follows = vim.go.autoread end
  if not follows or vim.bo[buf].modified then return end
  local limit = vim.go.undoreload
  vim.go.undoreload = -1
  pcall(vim.cmd, "silent checktime " .. buf)
  vim.go.undoreload = limit
end

M.reload = reload

function M.prepare(buf, save_modified)
  buf = number_of(buf)
  if type(buf) ~= "number" or not api.nvim_buf_is_loaded(buf) then return nil, refusal("not_writable", "the buffer is not loaded") end
  if api.nvim_get_mode().mode == "r?" then return nil, refusal("not_writable", "Neovim is waiting for the answer to a question") end
  local path, options = api.nvim_buf_get_name(buf), vim.bo[buf]
  if options.buftype ~= "" or path == "" then return nil, refusal("not_writable", "the buffer does not belong to a file") end
  if options.readonly or not options.modifiable then return nil, refusal("not_writable", path .. " is read-only in Neovim") end
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type ~= "file" then return nil, refusal("not_writable", path .. " is not a file") end
  if stat and not vim.uv.fs_access(path, "W") then return nil, refusal("not_writable", path .. " is read-only") end
  local baseline = baseline_of(buf)
  if baseline then
    local problem = disk_changed(baseline)
    if problem and not record_again(buf) then
      vim.schedule(function() if api.nvim_buf_is_loaded(buf) then reload(buf) end end)
      return nil, problem
    end
    if not problem and not options.modified and not shows_file(buf, baseline.path) then baselines[buf] = nil end
  else
    M.record(buf)
  end
  local known, held = baseline_of(buf) ~= nil and buffer_bytes(buf) ~= nil, options.modified and moved_out[buf] ~= nil
  local saves = known and (not options.modified or save_modified == true and not held)
  return { saves = saves, known = known, modified = options.modified, text_moved_out = held }
end

local function diff_text(lines)
  return table.concat(lines, "\n") .. "\n"
end

local function starts_heading(line) return line ~= nil and line:byte(1) == 42 end

local function distance_to_heading(lines, first, count, most)
  local nearest
  for back = 0, most do
    local at = first - back
    if starts_heading(lines[at]) then
      if lines[at + count] == nil or starts_heading(lines[at + count]) then return back end
      nearest = nearest or back
    end
    if back == most or lines[at - 1] ~= lines[at + count - 1] then break end
  end
  return nearest or 0
end

local function put_part(buf, row, old, new)
  if #old == 0 or #new == 0 then
    if #old + #new > 0 then api.nvim_buf_set_lines(buf, row, row + #old, true, new) end
    return
  end
  local hunks = vim.diff(diff_text(old), diff_text(new), { result_type = "indices" })
  for index = #hunks, 1, -1 do
    local from, count, to, added = unpack(hunks[index])
    local first, before = count == 0 and from or from - 1, hunks[index - 1]
    local most = first - (before and before[1] + math.max(before[2] - 1, 0) or 0)
    local back = count == 0 and distance_to_heading(new, to, added, most) or added == 0 and distance_to_heading(old, from, count, most) or 0
    first, to = row + first - back, to - back
    api.nvim_buf_set_lines(buf, first, first + count, true, vim.list_slice(new, to, to + added - 1))
  end
end

local function in_order(rows)
  local from, best, before = vim.tbl_keys(rows), {}, {}
  table.sort(from)
  for _, row in ipairs(from) do
    local low, high = 1, #best + 1
    while low < high do
      local middle = math.floor((low + high) / 2)
      if rows[best[middle]] < rows[row] then low = middle + 1 else high = middle end
    end
    best[low], before[row] = row, best[low - 1]
  end
  local out, row = {}, best[#best]
  while row do
    out[#out + 1] = row
    row = before[row]
  end
  return out
end

local function is_same_part(old, new, from, to, count)
  for offset = 1, count do if old[from + offset] ~= new[to + offset] then return false end end
  return true
end

local function put_lines(buf, old, new, rows)
  local old_end, new_end = #old, #new
  for _, row in ipairs(rows and in_order(rows) or {}) do
    local to = rows[row]
    if old_end - row ~= new_end - to or not is_same_part(old, new, row, to, old_end - row) then
      put_part(buf, row + 1, vim.list_slice(old, row + 2, old_end), vim.list_slice(new, to + 2, new_end))
      if old[row + 1] ~= new[to + 1] then api.nvim_buf_set_lines(buf, row, row + 1, true, { new[to + 1] }) end
    end
    old_end, new_end = row, to
  end
  if old_end ~= new_end or not is_same_part(old, new, 0, 0, old_end) then
    put_part(buf, 0, vim.list_slice(old, 1, old_end), vim.list_slice(new, 1, new_end))
  end
end

local function check_text(new)
  if type(new) ~= "table" or not vim.islist(new) then return "the text is a list of lines" end
  for _, line in ipairs(new) do
    if type(line) ~= "string" or line:find("\n", 1, true) then return "each line is text without a line break" end
  end
end

local function check_encoding(buf, old, new, whole)
  local encoding = vim.bo[buf].fileencoding:lower()
  if encoding == "" or encoding == "utf-8" then return nil end
  local target, unchanged = UNICODE[encoding] and UNICODE[encoding][1] or encoding, {}
  if not whole then for _, line in ipairs(old) do unchanged[line] = true end end
  local function fits(text)
    local out = vim.iconv(text, "utf-8", target)
    return out ~= nil and vim.iconv(out, target, "utf-8") == text
  end
  local changed = vim.tbl_filter(function(line) return not unchanged[line] end, new)
  if fits(table.concat(changed, "\n")) then return nil end
  for _, line in ipairs(changed) do
    if not fits(line) then
      for _, char in ipairs(vim.fn.split((line:gsub("%z", "")), "\\zs")) do
        if not fits(char) then
          return ('%s is encoded in %s, which cannot represent "%s"'):format(api.nvim_buf_get_name(buf), encoding, vim.fn.strtrans(char))
        end
      end
      return ("%s is encoded in %s, which cannot represent a changed line"):format(api.nvim_buf_get_name(buf), encoding)
    end
  end
end

function M.moved(source, unsaved_destination)
  moved_out[source] = moved_out[source] or {}
  local move = unsaved_destination and { buf = unsaved_destination, path = api.nvim_buf_get_name(unsaved_destination) }
  table.insert(moved_out[source], move)
end

local function user_saved(buf)
  local moves = moved_out[buf] or {}
  moved_out[buf] = nil
  vim.schedule(function()
    local names = {}
    for _, move in ipairs(moves) do
      local name = vim.fs.basename(move.path)
      local unsaved = move.left_unsaved or move.buf and api.nvim_buf_is_loaded(move.buf) and vim.bo[move.buf].modified
      if unsaved and not vim.tbl_contains(names, name) then names[#names + 1] = name end
    end
    if #names == 0 then return end
    local others = #names > 1 and (" and %d more"):format(#names - 1) or ""
    messages.show(("Text was moved to %s%s. Check that it is saved there"):format(names[1], others))
  end)
end

local function unloaded(buf)
  for _, moves in pairs(moved_out) do
    for _, move in ipairs(moves) do
      if move.buf == buf then move.buf, move.left_unsaved = nil, vim.bo[buf].modified end
    end
  end
  vim.schedule(function() if not api.nvim_buf_is_loaded(buf) then moved_out[buf] = nil end end)
end

local function write_once(buf)
  local own = api.nvim_get_option_value("backupcopy", { buf = buf, scope = "local" })
  return pcall(api.nvim_buf_call, buf, function()
    vim.cmd("noautocmd setlocal backupcopy=yes")
    local ok, problem = pcall(vim.cmd, "noautocmd silent write!")
    vim.cmd("noautocmd setlocal backupcopy=" .. own)
    if not ok then error(problem, 0) end
  end)
end

local function write(buf, baseline)
  local early = disk_changed(baseline)
  if early then return { restore = true, problem = early } end
  local requested, blank = buffer_bytes(buf)
  local ran, err = write_once(buf)
  local cut_short = not ran and mark_of(read_disk(baseline.path)) ~= baseline.mark and not holds(buf, (read_disk(baseline.path)))
  if cut_short then ran, err = write_once(buf) end
  local note = not ran and error_line(err) or nil
  local time = time_of(baseline.path)
  local bytes, problem = read_disk(baseline.path)
  local mark = mark_of(bytes, problem)
  if bytes and (bytes == requested or bytes == blank) then
    vim.bo[buf].modified = false
    baselines[buf] = { path = baseline.path, mark = mark, time = time }
    return { saved = true, note = note }
  end
  local unchanged = mark == baseline.mark
  if not unchanged then baselines[buf] = nil end
  local reason = note or problem == "absent" and "the file is gone" or problem or "the file does not hold the text of the buffer"
  local message = ("%s was not saved%s: %s"):format(baseline.path, unchanged and "" or " completely", reason)
  return { restore = unchanged, problem = refusal("not_writable", message) }
end

local function remember(buf)
  local views = {}
  for _, window in ipairs(vim.fn.win_findbuf(buf)) do views[window] = api.nvim_win_call(window, vim.fn.winsaveview) end
  local before = undo.snapshot(buf)
  return function()
    undo.restore(buf, before)
    for window, view in pairs(views) do
      if api.nvim_win_is_valid(window) and api.nvim_win_get_buf(window) == buf then
        api.nvim_win_call(window, function() vim.fn.winrestview(view) end)
      end
    end
  end
end

function M.as_one_step(buf, work)
  local before = undo.snapshot(buf)
  work()
  if api.nvim_buf_get_changedtick(buf) == before.tick then return end
  local new, now = api.nvim_buf_get_lines(buf, 0, -1, false), hold_marks(buf)
  undo.restore(buf, before)
  put_lines(buf, before.lines, new)
  now.put_back()
  undo.start_step(buf)
end

function M.checkpoint(buf)
  local restore, held, baseline, path = remember(buf), hold_marks(buf), baseline_of(buf), api.nvim_buf_get_name(buf)
  local bytes = read_disk(path)
  return function()
    restore()
    held.put_back()
    local now, ours = read_disk(path), baselines[buf] and baselines[buf].mark
    if now ~= bytes and mark_of(now) == ours then
      if bytes then disk.write(path, bytes, now, true) else vim.uv.fs_unlink(vim.uv.fs_realpath(path) or path) end
    end
    baselines[buf] = baseline
    return read_disk(path) == bytes
  end
end

local function draw_now(buf)
  local view = require("straps-org.view")
  if view.is_attached(buf) then pcall(view.refresh, buf) end
end

function M.change(buf, new, options)
  buf, options = number_of(buf), options or {}
  local wrong = check_text(new) or type(options) ~= "table" and "the options are a table" or nil
  if wrong then return nil, refusal("invalid", wrong) end
  local plan, refused = M.prepare(buf, options.save_modified)
  if not plan then return nil, refused end
  local old = api.nvim_buf_get_lines(buf, 0, -1, false)
  if #new == 0 then new = { "" } end
  if vim.bo[buf].fileformat == "mac" and table.concat(new):find("\r", 1, true) then
    return nil, refusal("invalid", "a line holds a carriage return, which ends a line in this file")
  end
  local unfit = check_encoding(buf, old, new, plan.modified)
  if unfit then return nil, refusal("invalid", unfit) end
  local prepared, restore = pcall(remember, buf)
  if not prepared then return nil, refusal("not_writable", error_line(restore)) end
  local held = hold_marks(buf)
  local function undone(problem)
    restore()
    held.put_back()
    return nil, problem
  end
  local ok, err = pcall(put_lines, buf, old, new, options.rows)
  if not ok then return undone(refusal("not_writable", error_line(err))) end
  if not vim.deep_equal(new, api.nvim_buf_get_lines(buf, 0, -1, false)) then
    return undone(refusal("not_writable", "the edit could not be made exactly"))
  end
  held.follow(options.rows, old, new)
  undo.start_step(buf)
  draw_now(buf)
  if options.save == false or not plan.saves then return { saved = false, known = plan.known } end
  local baseline = baseline_of(buf)
  if not baseline then return undone(refusal("not_writable", "the buffer got another name during the edit")) end
  local result = write(buf, baseline)
  if result.saved then return { saved = true, known = true, note = result.note } end
  if result.restore then return undone(result.problem) end
  vim.bo[buf].modified, damaged[buf] = true, true
  result.problem.message = result.problem.message .. ". The buffer still holds the new text"
  return nil, vim.tbl_extend("force", result.problem, { kept = true })
end

local function wrote_own_file(event)
  local path, written = api.nvim_buf_get_name(event.buf), vim.fn.fnamemodify(event.match, ":p")
  return path == written or vim.uv.fs_realpath(path) ~= nil and vim.uv.fs_realpath(path) == vim.uv.fs_realpath(written)
end

local function is_followed(buf)
  return baselines[buf] ~= nil or vim.bo[buf].filetype == "org" or has_org_name(api.nvim_buf_get_name(buf))
end

function M.setup()
  local group = api.nvim_create_augroup("StrapsOrgSave", {})
  api.nvim_create_autocmd({ "BufReadPost", "BufWritePost", "BufNewFile", "FileType" }, {
    group = group,
    callback = function(event)
      local buf, name = event.buf, event.event
      local known = name == "FileType" and baseline_of(buf)
      if name == "BufWritePost" and not vim.bo[buf].modified and wrote_own_file(event) then
        damaged[buf] = nil
        user_saved(buf)
      end
      if not is_followed(buf) or known then return end
      if name == "BufWritePost" or vim.bo[buf].modified then record_again(buf) else M.record(buf) end
      check_after_autocommands(buf)
    end,
  })
  local function on_modified(event)
    local buf = event.buf == 0 and api.nvim_get_current_buf() or event.buf
    if api.nvim_buf_is_loaded(buf) then keep_marked(buf) end
    if not is_followed(buf) or vim.bo[buf].modified or not api.nvim_buf_is_loaded(buf) then return end
    local baseline = baseline_of(buf)
    if not baseline or baseline.time ~= time_of(baseline.path) then record_again(buf) end
  end
  api.nvim_create_autocmd("BufEnter", { group = group, callback = on_modified })
  if vim.fn.exists("##BufModifiedSet") == 1 then
    api.nvim_create_autocmd("BufModifiedSet", { group = group, callback = on_modified })
  else
    api.nvim_create_autocmd("OptionSet", { group = group, pattern = "modified", callback = on_modified })
  end
  api.nvim_create_autocmd("BufUnload", { group = group, callback = function(event)
    baselines[event.buf], damaged[event.buf] = nil, nil
    unloaded(event.buf)
  end })
  for _, buf in ipairs(api.nvim_list_bufs()) do if api.nvim_buf_is_loaded(buf) and is_followed(buf) then M.record(buf) end end
end

return M
