local disk = require("straps-org.disk")
local marks = require("straps-org.marks")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")

local M = {}
local api, fn = vim.api, vim.fn
local NS = api.nvim_create_namespace("straps-org-source")
local EDITED = { src = true, example = true, export = true, comment = true }
local MOST_LINES = 200000

local FILETYPES = { bash = "sh", shell = "sh", js = "javascript", ts = "typescript", py = "python", ["c++"] = "cpp",
  ["emacs-lisp"] = "lisp",
  elisp = "lisp", viml = "vim", yml = "yaml", rs = "rust", latex = "tex", md = "markdown", conf = "conf", text = "text", ["c#"] = "cs" }

local EXTENSIONS = { ["emacs-lisp"] = "el", elisp = "el", python = "py", py = "py", ruby = "rb", rust = "rs", javascript = "js", js = "js",
  typescript = "ts", ts = "ts", bash = "sh", shell = "sh", zsh = "zsh", haskell = "hs", perl = "pl", markdown = "md", latex = "tex",
  ocaml = "ml", clojure = "clj", kotlin = "kt", ["c++"] = "cpp", csharp = "cs", ["c#"] = "cs", elixir = "ex", erlang = "erl", julia = "jl",
  fennel = "fnl", scheme = "scm", lisp = "lisp", yaml = "yaml", makefile = "mk", dockerfile = "dockerfile", r = "R", pony = "pony",
    text = "txt" }

local IGNORED = { comments = "no", ["prologue"] = "", ["epilogue"] = "" }

local function options() return require("straps-org.config").options().source end

function M.filetype(language)
  local name = language:lower()
  return options().languages[name] or FILETYPES[name] or name
end

function M.arguments(text)
  local out, at, key, from = {}, 1, nil, nil
  local function finish(stop)
    if not key then return end
    local value = vim.trim(text:sub(from, stop))
    value = value:match('^"([^"]*)"$') or value
    if key == "var" then
      out.var = vim.list_extend(out.var or {}, { value })
    else
      out[key] = value
    end
  end
  local quoted, depth, fresh = false, 0, true
  while at <= #text do
    local char = text:sub(at, at)
    if quoted then
      if char == "\\" then at = at + 1 elseif char == '"' then quoted = false end
    elseif char == '"' then
      quoted = true
    elseif char == "(" or char == "[" then
      depth = depth + 1
    elseif char == ")" or char == "]" then
      depth = math.max(0, depth - 1)
    elseif char == ":" and fresh and depth == 0 then
      local name, stop = text:match("^:([^%s:]+)()", at)
      if name then
        finish(at - 1)
        key, from = name:lower(), stop
        at = stop - 1
      end
    end
    fresh = char:find("%s") ~= nil
    at = at + 1
  end
  finish(#text)
  return out
end

local RESULT_GROUPS = {}
for group, words in pairs({ type = "file list vector table scalar verbatim", form = "raw html latex org code pp drawer link graphics",
  handling = "replace silent none discard append prepend", collection = "output value" }) do
  for word in words:gmatch("%S+") do RESULT_GROUPS[word] = group end
end

function M.result_words(text)
  local out = {}
  for word in (text or ""):gmatch("%S+") do
    local group = RESULT_GROUPS[word:lower()]
    if group then out[group] = word:lower() end
  end
  return out
end

local function merged_results(before, more)
  local new, out = M.result_words(more), {}
  for word in (before or ""):gmatch("%S+") do if not new[RESULT_GROUPS[word:lower()] or ""] then out[#out + 1] = word end end
  out[#out + 1] = more
  return table.concat(out, " ")
end

local function merge(into, more)
  for name, value in pairs(more) do
    if name == "var" then
      into.var = vim.list_extend(vim.list_slice(into.var or {}), value)
    elseif name == "results" then
      into.results = merged_results(into.results, value)
    else
      into[name] = value
    end
  end
  return into
end

local function inherited(outline, settings, heading, name)
  local chain, value, properties = {}, settings.properties[name:upper()], {}
  while heading do
    table.insert(chain, 1, heading)
    heading = heading.parent
  end
  table.insert(chain, 1, false)
  for _, each in ipairs(chain) do
    properties = parse.properties(outline, each or nil)
    local own, replaces = parse.property(properties, name)
    if own then value = replaces and own or vim.trim((value or "") .. " " .. own) end
  end
  return value
end

function M.extension(language)
  local name = language:lower()
  return options().extensions[name] or EXTENSIONS[name] or language
end

local function from_configuration()
  local out = {}
  for name, value in pairs(options().headers) do out[name:gsub("^:", ""):lower()] = tostring(value) end
  return out
end

function M.headers(outline, settings, node, heading, language, line)
  local out = from_configuration()
  local names = language and { "header-args", "header-args:" .. language } or { "header-args" }
  for _, name in ipairs(names) do merge(out, M.arguments(inherited(outline, settings, heading, name) or "")) end
  merge(out, M.arguments(line))
  for row = node.affiliated_row or node.row, node.row - 1 do
    merge(out, M.arguments(outline.lines[row + 1]:match("^[ \t]*#%+[Hh][Ee][Aa][Dd][Ee][Rr][Ss]?:[ \t]*(.*)$") or ""))
  end
  return out
end

local function plain_line(line) return (line:gsub("^([ \t]*),(,*%*)", "%1%2"):gsub("^([ \t]*),(,*#%+)", "%1%2")) end

local function escaped_line(line) return (line:gsub("^([ \t]*)(,*%*)", "%1,%2"):gsub("^([ \t]*)(,*#%+)", "%1,%2")) end

local function common_indent(lines)
  local least
  for _, line in ipairs(lines) do
    if line:find("%S") then
      local indent = line:match("^[ \t]*")
      if not least then least = indent end
      while indent:sub(1, #least) ~= least do least = least:sub(1, -2) end
    end
  end
  return least or ""
end

function M.body(lines, keep)
  local indent = keep and "" or common_indent(lines)
  return vim.tbl_map(function(line) return plain_line(line:sub(1, #indent) == indent and line:sub(#indent + 1)
    or line:match("^[ \t]*(.*)$")) end,
    lines), indent
end

local function affiliated(outline, node, name)
  for row = node.affiliated_row or node.row, node.row - 1 do
    local key, value = outline.lines[row + 1]:match("^[ \t]*#%+([%w_]+):[ \t]*(.-)[ \t]*$")
    if key and key:upper() == name then return value end
  end
end

local function each_node(nodes, visit)
  for _, node in ipairs(nodes or {}) do
    visit(node)
    each_node(node.children, visit)
  end
end

local function read_block(outline, settings, node, heading)
  local first = outline.lines[node.row + 1]
  local language, rest = first:match("^[ \t]*#%+%S+[ \t]+([^%s:]%S*)(.*)$")
  if node.type ~= "src" then language, rest = first:match("^[ \t]*#%+%S+[ \t]+(%S+)(.*)$") end
  rest = rest or first:match("^[ \t]*#%+%S+(.*)$")
  local switches = (rest or ""):match("^(.-)%f[^%s%z]:%S") or rest or ""
  local lines = vim.list_slice(outline.lines, node.row + 2, node.end_row - 1)
  local body, indent = M.body(lines, switches:find("%f[^%s%z]%-i%f[%s%z]") ~= nil)
  return { type = node.type, row = node.row, end_row = node.end_row, heading = heading, name = affiliated(outline, node, "NAME"),
    language = language, switches = switches, lines = body, raw = lines, indent = indent,
    headers = node.type == "src" and M.headers(outline, settings, node, heading, language, rest) or {} }
end

function M.blocks(outline, settings)
  local out, resting = {}, {}
  local function section(heading)
    each_node(parse.section(outline, heading).elements, function(node)
      if node.type ~= "src" then return end
      out[#out + 1] = read_block(outline, settings, node, heading)
      out[#out].resting = heading ~= nil and resting[heading]
    end)
  end
  section(nil)
  for _, heading in ipairs(outline.headings) do
    resting[heading] = heading.commented or vim.tbl_contains(heading.tags, "ARCHIVE") or resting[heading.parent] or false
    section(heading)
  end
  return out
end

function M.at(outline, settings, row)
  local heading, found = parse.at(outline, row), nil
  each_node(parse.section(outline, heading).elements, function(node)
    if EDITED[node.type] and row >= (node.affiliated_row or node.row) and row < node.end_row and node.end_row - node.row >= 2
      and outline.lines[node.row + 1]:lower():find("^[ \t]*#%+begin_") then
      found = node
    end
  end)
  return found and read_block(outline, settings, found, heading)
end

local function strip(lines) return vim.tbl_map(function(line) return (line:gsub("[ \t]*<<[^%s<>][^<>]*>>[ \t]*$",
  ""):gsub("<<[^%s<>][^<>]*>>", "")) end, lines) end

local function literally(text) return (text:gsub("%p", "%%%0")) end

local function code_of(block)
  if not block.switches:find("%f[^%s%z]%-r%f[%s%z]") then return block.lines end
  local before, after = (block.switches:match('%-l[ \t]+"([^"]*%%s[^"]*)"') or "(ref:%s)"):match("^(.-)%%s(.*)$")
  local label = "[ \t]*" .. literally(before) .. "[%w_ -]+" .. literally(after) .. "[ \t]*$"
  return vim.tbl_map(function(line) return (line:gsub(label, "")) end, block.lines)
end

local function references(line)
  local parts, at = {}, 1
  while true do
    local first, last, name = line:find("<<([^%s<>][^<>]*)>>", at)
    if not first then break end
    if name:find("%s$") then
      parts[#parts + 1] = { text = line:sub(at, last) }
    else
      parts[#parts + 1] = { text = line:sub(at, first - 1) }
      parts[#parts + 1] = { name = name }
    end
    at = last + 1
  end
  parts[#parts + 1] = { text = line:sub(at) }
  return parts
end

local EXPANDS = { tangle = { yes = true, tangle = true, ["no-export"] = true, ["strip-export"] = true },
  run = { yes = true, eval = true, ["no-export"] = true, ["strip-export"] = true, ["strip-tangle"] = true } }

function M.expanded(block, blocks, job, purpose)
  job = job or { inside = {}, lines = 0, purpose = purpose or "tangle" }
  local mode = block.headers.noweb or "no"
  if mode == "strip-tangle" and job.purpose == "tangle" then return strip(code_of(block)) end
  if not EXPANDS[job.purpose][mode] then return code_of(block) end
  if job.inside[block] then error({ message = "the noweb references of " .. (block.name or "a block") .. " form a loop" }, 0) end
  job.inside[block] = true

  local function referred(name)
    if job.purpose == "run" and name:find("%(") then error({ message = ("the call <<%s>> is not run"):format(name) }, 0) end
    for _, each in ipairs(blocks) do if each.name == name then return M.expanded(each, blocks, job) end end
    local text = {}
    for _, each in ipairs(blocks) do
      if each.headers["noweb-ref"] == name then
        local joint = each.headers["noweb-sep"]
        local lines = vim.list_slice(M.expanded(each, blocks, job))
        if joint and joint ~= "\\n" and #text > 0 and #lines > 0 then
          local gap = vim.split((joint:gsub("\\n", "\n")), "\n", { plain = true })
          gap[1] = table.remove(text) .. gap[1]
          lines[1] = table.remove(gap) .. lines[1]
          vim.list_extend(text, gap)
        end
        vim.list_extend(text, lines)
      end
    end
    if #text == 0 then error({ message = ("there is no block with the name %s"):format(name) }, 0) end
    return text
  end

  local out = {}
  for _, line in ipairs(code_of(block)) do
    local pieces, prefix = { "" }, block.headers["noweb-prefix"] ~= "no" and line:match("^(.-)<<") or ""
    for _, part in ipairs(references(line)) do
      if part.text then pieces[#pieces] = pieces[#pieces] .. part.text else
        for index, text in ipairs(referred(part.name)) do
          if index == 1 then pieces[#pieces] = pieces[#pieces] .. text else pieces[#pieces + 1] = text == "" and "" or prefix .. text end
        end
      end
    end
    job.lines = job.lines + #pieces
    if job.lines > MOST_LINES then error({ message = "the noweb references give more than " .. MOST_LINES .. " lines" }, 0) end
    vim.list_extend(out, pieces)
  end
  job.inside[block] = nil
  return out
end

local function target_of(block, path)
  local value = block.headers.tangle or "no"
  if value == "no" or value == "" then return nil end
  if value == "yes" then
    if not block.language then return nil end
    return fn.fnamemodify(path, ":r") .. "." .. M.extension(block.language)
  end
  if not value:find("^/") and value ~= "~" and not value:find("^~/") then value = vim.fs.joinpath(vim.fs.dirname(path), value) end
  return vim.fs.normalize(value, { expand_env = false })
end

local BITS = { r = 4, w = 2, x = 1 }
local PLACES = { u = 64, g = 8, o = 1 }

local function mode_in_words(text)
  local mode = 0
  if text:find("^[r-][w-][x-][r-][w-][x-][r-][w-][x-]$") then
    for at = 1, 9 do if text:sub(at, at) ~= "-" then mode = mode + 2 ^ (9 - at) end end
    return mode
  end
  mode = tonumber("644", 8)
  for part in vim.gsplit(text, ",", { plain = true }) do
    local who, how, what = part:match("^([ugoa]*)([-+=])([rwx]*)$")
    if not who then return nil end
    for name, place in pairs(PLACES) do
      if who == "" or who:find("[a" .. name .. "]") then
        local wanted = 0
        for letter, bit in pairs(BITS) do
          local has, named = math.floor(mode / place / bit) % 2 == 1, what:find(letter, 1, true) ~= nil
          if how == "=" and named or how == "+" and (has or named) or how == "-" and has and not named then wanted = wanted + bit end
        end
        mode = mode - math.floor(mode / place) % 8 * place + wanted * place
      end
    end
  end
  return mode
end

function M.mode(text, name)
  if not text then return nil end
  local digits = text:match("^[#o\"]*o?([0-7][0-7][0-7])\"?$") or text:match("#o([0-7][0-7][0-7])")
  local mode = digits and tonumber(digits, 8) or mode_in_words(text)
  return mode or error({ message = (":%s %s is not a mode such as o755"):format(name, text) }, 0)
end

local function mode_of(block) return M.mode(block.headers["tangle-mode"], "tangle-mode") end

M.each_node, M.escaped_line = each_node, escaped_line

function M.targets(outline, settings, path, wanted)
  local blocks, by_path, out, notes = M.blocks(outline, settings), {}, {}, {}
  for _, block in ipairs(blocks) do
    local name = target_of(block, path)
    if name and not block.resting and (not wanted or wanted(block)) then
      local file = by_path[name]
      if not file then
        file = { path = name, lines = {}, count = 0 }
        by_path[name], out[#out + 1] = file, file
      end
      local ok, problem = pcall(function()
        local lines, mode = M.expanded(block, blocks), mode_of(block)
        if file.count > 0 and block.headers.padline ~= "no" then file.lines[#file.lines + 1] = "" end
        vim.list_extend(file.lines, lines)
        file.mode = file.mode or mode
      end)
      if not ok then file.problem = file.problem or type(problem) == "table" and problem.message or tostring(problem) end
      if (block.headers.shebang or "") ~= "" then file.shebang = file.shebang or block.headers.shebang end
      if block.headers.tangle:find("^%(") then file.problem = "Emacs Lisp does not run here" end
      if block.headers.tangle:find("/$") then file.problem = "the target names a folder" end
      file.count = file.count + 1
      file.makes_folder = file.makes_folder or block.headers.mkdirp == "yes" or block.headers.mkdirp == "t"
      for key, usual in pairs(IGNORED) do
        if (block.headers[key] or usual) ~= usual then notes[":" .. key] = true end
      end
      if block.headers.var then notes[":var"] = true end
    end
  end
  for _, file in ipairs(out) do
    if file.shebang then
      table.insert(file.lines, 1, file.shebang)
      file.mode = file.mode or tonumber("755", 8)
    end
  end
  return out, vim.fn.sort(vim.tbl_keys(notes))
end

local function state_of(file, org)
  if file.problem then return "refused", file.problem end
  if paths.leads_to(file.path, paths.resolve(org) or org) then return "refused", "it is the Org file itself" end
  file.bytes = table.concat(file.lines, "\n") .. "\n"
  local answer = paths.writable(file.path, { kind = "user" })
  if answer.decision == "refuse" then return "refused", answer.reason end
  file.real, file.reason = answer.path, answer.reason
  local stat = vim.uv.fs_stat(file.real)
  if stat and stat.type ~= "file" then return "refused", "it is not a file" end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = vim.bo[buf].modified and vim.bo[buf].buftype == "" and api.nvim_buf_get_name(buf) or ""
    if name ~= "" and (paths.resolve(name) or name) == file.real then return "refused", "it has unsaved changes in Neovim" end
  end
  if not stat then
    if not vim.uv.fs_stat(vim.fs.dirname(file.real)) and not file.makes_folder then
      return "refused", "its folder does not exist. Add :mkdirp yes to make it"
    end
    return "new"
  end
  file.before = disk.read(file.real)
  if not file.before then return "refused", "it cannot be read" end
  local same_mode = not file.mode or stat.mode % 512 == file.mode
  return file.before == file.bytes and same_mode and "unchanged" or "changed"
end

local function write_file(file)
  if not vim.uv.fs_stat(vim.fs.dirname(file.real)) then fn.mkdir(vim.fs.dirname(file.real), "p") end
  if file.before ~= file.bytes then
    local ok, problem = disk.write(file.real, file.bytes, file.before, true, file.mode)
    if not ok then return nil, problem.message end
  end
  if file.mode then
    local ok, problem = vim.uv.fs_chmod(file.real, file.mode)
    if not ok then return nil, problem end
  end
  return true
end

function M.tangle(outline, settings, path, wanted)
  local files, notes = M.targets(outline, settings, path, wanted)
  if #files == 0 then return nil, "no block here has a :tangle target" end
  local rows, work = {}, {}
  for _, file in ipairs(files) do
    file.state, file.problem = state_of(file, path)
    local shown = fn.fnamemodify(file.path, ":~")
    if file.real and file.real ~= file.path then shown = shown .. " → " .. fn.fnamemodify(file.real, ":~") end
    rows[#rows + 1] = ("%-9s %s  (%d %s%s)"):format(file.state, shown, file.count, file.count == 1 and "block" or "blocks",
      file.problem and ", " .. file.problem or file.reason and ", protected: " .. file.reason or "")
    if file.state == "new" or file.state == "changed" then work[#work + 1] = file end
  end
  local report = { files = files, notes = notes, written = {}, problems = {} }
  for _, file in ipairs(files) do
    if file.state == "refused" then report.problems[#report.problems + 1] = ("%s was not written: %s"):format(file.path, file.problem) end
  end
  if #work == 0 then return report end
  if fn.confirm("Write these files?\n" .. table.concat(rows, "\n"), "&Yes\n&No", 1) ~= 1 then return nil, "nothing was written" end
  for _, file in ipairs(work) do
    local ok, problem = write_file(file)
    if ok then report.written[#report.written + 1] = file.path else report.problems[#report.problems + 1] = tostring(problem) end
  end
  vim.cmd("silent! checktime")
  return report
end

local open, leaving = {}, false

local function current(state)
  if not api.nvim_buf_is_loaded(state.origin) then return nil end
  local mark = api.nvim_buf_get_extmark_by_id(state.origin, NS, state.mark, { details = true })
  if not mark[1] then return nil end
  local first, last = mark[1], mark[3].end_row
  local begins = api.nvim_buf_get_lines(state.origin, first, first + 1, false)[1] or ""
  local ends = api.nvim_buf_get_lines(state.origin, last, last + 1, false)[1] or ""
  if last <= first or not begins:lower():find("^[ \t]*#%+begin_") or not ends:lower():find("^[ \t]*#%+end_") then return nil end
  return first, last, api.nvim_buf_get_lines(state.origin, first + 1, last, false)
end

local function mark_block(state, first, last)
  state.mark = api.nvim_buf_set_extmark(state.origin, NS, first, 0, { id = state.mark, end_row = last, end_col = 0, right_gravity = true,
    end_right_gravity = true })
end

local function say(message, level) messages.answer("Org: " .. message, level) end

function M.unwritten(origin)
  for buf, state in pairs(open) do
    if state.origin == origin and api.nvim_buf_is_valid(buf) and vim.bo[buf].modified
      and not vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), state.shown) then return true end
  end
  return false
end

local failed_at = {}

function M.write_back(buf, saves)
  local state = open[buf]
  if not state then return false end
  local typed, closed = api.nvim_buf_get_lines(buf, 0, -1, false), not api.nvim_buf_is_loaded(state.origin)
  local is_written = vim.deep_equal(typed, state.shown)
  local first, last, lines = current(state)
  if not first or not vim.deep_equal(lines, state.raw) then
    say(closed and "the Org file is closed, so nothing was written. Open it, then open the block again from there"
      or "the block changed in the Org file meanwhile, so nothing was written. Open the block again from there to choose a text")
    return false
  end
  local is_locked = not vim.bo[state.origin].modifiable or vim.bo[state.origin].readonly and not vim.bo[state.origin].modified
  if is_locked and not is_written then
    say("the Org file is read-only, so nothing was written")
    return false
  end
  local is_retry = failed_at[state.origin] == api.nvim_buf_get_changedtick(state.origin)
  local may_save = not vim.bo[state.origin].modified or is_retry
  if not is_written then
    local new = vim.tbl_map(function(line)
      line = escaped_line(line)
      return line == "" and "" or state.indent .. line
    end, typed)
    api.nvim_buf_set_lines(state.origin, first + 1, last, false, new)
    mark_block(state, first, first + 1 + #new)
    state.raw, state.shown = new, typed
  end
  local kind, is_note = vim.bo[state.origin].buftype, vim.b[state.origin].straps_org_capture
  local on_disk = (kind == "" or kind == "acwrite") and api.nvim_buf_get_name(state.origin) ~= "" and not is_note
  if on_disk and (leaving or saves and may_save) and vim.bo[state.origin].modified then
    local ok, problem = pcall(api.nvim_buf_call, state.origin, function() vim.cmd("silent write") end)
    failed_at[state.origin] = (not ok or vim.bo[state.origin].modified) and api.nvim_buf_get_changedtick(state.origin) or nil
    if failed_at[state.origin] then
      say("the Org file was not saved" .. (ok and "" or ": " .. tostring(problem):match("^[^\n]*")))
      return false
    end
    state.raw = select(3, current(state)) or state.raw
  elseif on_disk and saves and vim.bo[state.origin].modified then
    say("the block is in the Org file, which has other unsaved changes. Save it there", vim.log.levels.INFO)
  end
  if leaving and vim.bo[state.origin].modified then
    say(is_note and "the block is in its note now. Keep the note with C-c C-c, or use :wqa again"
      or "the block is written back, but its own buffer is not saved yet. Use :wqa again")
    return false
  end
  vim.bo[buf].modified = false
  return true
end

local function release(state)
  if not api.nvim_buf_is_valid(state.origin) then return end
  pcall(api.nvim_buf_del_extmark, state.origin, NS, state.mark)
  if state.window == "current" then vim.schedule(function()
    if api.nvim_buf_is_valid(state.origin) then vim.bo[state.origin].bufhidden = state.hides end
  end) end
end

local function close(buf)
  local state = open[buf]
  if not state then return end
  local wins, changed = fn.win_findbuf(buf), vim.bo[buf].modified
  vim.bo[buf].modified = false
  local back = state.back
  if not (back and api.nvim_win_is_valid(back) and api.nvim_win_get_buf(back) == state.origin) then
    back = fn.win_findbuf(state.origin)[1]
  end
  for _, win in ipairs(wins) do
    if state.window == "current" or #api.nvim_list_wins() == 1 then
      local instead = api.nvim_buf_is_valid(state.origin) and state.origin or api.nvim_create_buf(true, false)
      local ok, problem = pcall(api.nvim_win_set_buf, win, instead)
      if not ok then
        vim.bo[buf].modified = changed
        return say("the block stays open: " .. tostring(problem):gsub("^.-(E%d+:)", "%1"))
      end
    else
      pcall(api.nvim_win_close, win, true)
    end
  end
  open[buf] = nil
  release(state)
  if back and api.nvim_win_is_valid(back) then api.nvim_set_current_win(back) end
  if api.nvim_buf_is_valid(buf) then
    vim.bo[buf].modified = false
    api.nvim_buf_delete(buf, { force = true })
  end
end

function M.close_unchanged(origin)
  for buf, state in pairs(vim.tbl_extend("force", {}, open)) do
    if state.origin == origin and api.nvim_buf_is_valid(buf) and (not vim.bo[buf].modified
      or vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), state.shown)) then close(buf) end
  end
end

function M.finish(buf) if M.write_back(buf) then close(buf) end end

function M.cancel(buf)
  local changed = vim.bo[buf].modified
  close(buf)
  if changed and not open[buf] then say("the changes to the block were dropped", vim.log.levels.INFO) end
end

local WINDOWS = { split = "belowright split", vsplit = "belowright vsplit", tab = "tab split", current = "" }

local function indent_of(origin, block)
  return #block.lines > 0 and block.indent or api.nvim_buf_get_lines(origin, block.row, block.row + 1, false)[1]:match("^[ \t]*")
end

local function fill(buf, block)
  local state = open[buf]
  state.raw, state.name, state.indent = block.raw, block.name, indent_of(state.origin, block)
  state.shown = #block.lines > 0 and block.lines or { "" }
  local levels = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1
  api.nvim_buf_set_lines(buf, 0, -1, false, state.shown)
  vim.bo[buf].undolevels, vim.bo[buf].modified = levels, false
  vim.bo[buf].buftype, vim.bo[buf].swapfile = "acwrite", false
  if (block.type == "src" or block.type == "export") and block.language then
    local filetype = M.filetype(block.language)
    if filetype:find("^[%w_.-]+$") then vim.bo[buf].filetype = filetype end
  end
  local function map(modes, keys, run, about)
    local options = { buffer = buf, desc = "Org: " .. about, nowait = true }
    for _, key in ipairs(keys) do vim.keymap.set(modes, key, function() require("straps-org.actions").guard(run) end, options) end
  end
  map({ "n", "i" }, { "<C-c><C-c>", "<C-c>'" }, function()
    vim.cmd("stopinsert")
    M.finish(buf)
  end, "write the block back and close")
  map({ "n", "i" }, { "<C-c><C-k>" }, function()
    vim.cmd("stopinsert")
    M.cancel(buf)
  end, "close without writing")
  require("straps-org.chord").wait_for_second(buf, { "n", "i" }, "<C-c>")
end

local function read_again(buf)
  local state = open[buf]
  local first = state and current(state)
  local parsed = first and require("straps-org.draw").parsed(state.origin)
  local block = parsed and M.at(parsed.outline, parsed.settings, first)
  if block then return fill(buf, block) end
  if state then state.raw = nil end
  say("the block is no longer in the Org file")
end

local function typed_line(buf, state)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  for _, line in ipairs(lines) do
    if line:find("%S") and not vim.list_contains(state.shown, line) then return fn.strcharpart(vim.trim(line), 0, 60) end
  end
  return fn.strcharpart(vim.trim(lines[1] or ""), 0, 60)
end

local function find_open(origin, block)
  local lost = {}
  for buf, state in pairs(open) do
    if state.origin == origin and api.nvim_buf_is_valid(buf) then
      local first = current(state)
      if first == block.row then return buf, state end
      local starts = api.nvim_buf_get_extmark_by_id(origin, NS, state.mark, {})[1]
      local fits = starts == block.row or vim.deep_equal(state.raw, block.raw) or block.name and block.name == state.name
      if not first and vim.bo[buf].modified and fits then lost[#lost + 1] = buf end
    end
  end
  table.sort(lost)
  for position, buf in ipairs(lost) do
    local answer = fn.confirm(('An open window holds changed text of a block that lost its place in the Org file (%d of %d):\n\n  %s\n\n'
      .. "Is this its block?"):format(position, #lost, typed_line(buf, open[buf])), "&Yes, use that text here\n&No\n&Cancel", 3)
    if answer == 1 then
      return buf, open[buf], true
    end
    if answer ~= 2 then return nil, nil, nil, true end
  end
end

function M.edit(origin, block, cursor)
  if open[origin] then return say("this window holds a block already. Edit the inner block here, as text") end
  local lines = marks.lines(origin, block.row, block.end_row - 1)
  local function is_same_block()
    local row, is_same = lines.find()
    if not is_same then return say("the block changed in the Org file during the question, so it was not opened") end
    block = vim.tbl_extend("force", block, { row = row, end_row = row + block.end_row - block.row })
    return true
  end
  local held, known, is_found_again, is_cancelled = find_open(origin, block)
  if is_cancelled or not is_same_block() then return lines.drop() end
  if held then
    local same = vim.deep_equal(known.raw, block.raw)
      or is_found_again and vim.deep_equal(known.shown, #block.lines > 0 and block.lines or { "" })
    local answer = same and 1 or vim.bo[held].modified
      and fn.confirm("The block changed in the Org file since you opened it. Which text stays?", "&Mine\n&The Org file's\n&Cancel", 3) or 2
    if answer == 0 or answer == 3 or not is_same_block() then return lines.drop() end
    lines.drop()
    mark_block(known, block.row, block.end_row - 1)
    if answer == 2 then
      fill(held, block)
    elseif is_found_again or not same then
      known.raw, known.shown, known.indent = block.raw, {}, indent_of(origin, block)
    end
    known.back = api.nvim_get_current_win()
    local win = fn.win_findbuf(held)[1]
    if win then api.nvim_set_current_win(win) else vim.cmd("sbuffer " .. held) end
    return held
  end
  lines.drop()
  local window = options().window
  local back = api.nvim_get_current_win()
  if window == "current" and vim.wo[back].winfixbuf then window = "split" end
  if WINDOWS[window] ~= "" then vim.cmd(WINDOWS[window]) end
  local buf = api.nvim_create_buf(true, false)
  local label = block.name or block.language or block.type
  local path = api.nvim_buf_get_name(origin)
  api.nvim_buf_set_name(buf, ("%s[%s %d]"):format(path ~= "" and path or "org", label:gsub("[/%c]", "-"), buf))
  local hides = vim.bo[origin].bufhidden
  if window == "current" and hides == "" then vim.bo[origin].bufhidden = "hide" end
  local shown, problem = pcall(api.nvim_win_set_buf, 0, buf)
  if not shown then
    vim.bo[origin].bufhidden = hides
    api.nvim_buf_delete(buf, { force = true })
    return say("the block cannot be shown here: " .. tostring(problem):gsub("^.-(E%d+:)", "%1"))
  end
  local state = { origin = origin, window = window, back = back, hides = hides }
  open[buf] = state
  mark_block(state, block.row, block.end_row - 1)
  fill(buf, block)
  api.nvim_create_autocmd("ExitPre", { group = api.nvim_create_augroup("straps-org-source", {}), callback = function()
    leaving = true
    api.nvim_create_autocmd("SafeState", { once = true, callback = function() leaving = false end })
  end })
  api.nvim_create_autocmd("BufReadCmd", { buffer = buf, callback = function() read_again(buf) end })
  api.nvim_create_autocmd("BufWriteCmd", { buffer = buf, nested = true, callback = function(event)
    if event.match ~= api.nvim_buf_get_name(buf) then return say("nothing was written. Use :w without a name to write the block back") end
    M.write_back(buf, true)
  end })
  api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, { buffer = buf, callback = function()
    if open[buf] then release(state) end
    open[buf] = nil
  end })
  local row = math.max(1, math.min(#block.lines, cursor[1]))
  api.nvim_win_set_cursor(0, { math.max(1, row), math.max(0, cursor[2] - #block.indent) })
  local edge = "%#StrapsOrgSoon#"
  vim.wo[0][0].winbar = (" %s⟦%%#StrapsOrgTitle# %s %s⟧%%* C-c ' keep  C-c C-k drop"):format(edge, label:gsub("%%", "%%%%"), edge)
  return buf
end

function M.define(kit)
  local function block_here(ctx)
    local block = M.at(ctx.state.outline, ctx.state.settings, ctx.row)
    return block or kit.stop("there is no source, example or export block here")
  end

  kit.define("edit_block", { "'" }, "edit the block in its language", function(ctx)
    local block = block_here(ctx)
    kit.need_modifiable(ctx)
    M.edit(ctx.buf, block, { ctx.row - block.row, ctx.col })
  end)

  local function tangle(ctx, wanted)
    local path = kit.path(ctx)
    if path == "" then kit.stop("save the file first. The targets are named from its place") end
    local ok, report, problem = pcall(M.tangle, ctx.state.outline, ctx.state.settings, path, wanted)
    if not ok then kit.stop(type(report) == "table" and report.message or tostring(report)) end
    if not report then kit.stop(problem) end
    local words = {}
    local count = #report.written
    if count > 0 then words[1] = ("wrote %s"):format(count == 1 and fn.fnamemodify(report.written[1], ":~") or count .. " files") end
    vim.list_extend(words, report.problems)
    if #words == 0 then words[1] = "all targets hold the text already" end
    if #report.notes > 0 then words[#words + 1] = "not used: " .. table.concat(report.notes, " ") end
    kit.say(table.concat(words, ". "), #report.problems == 0 and #report.notes == 0 and vim.log.levels.INFO or nil)
  end

  for _, each in ipairs({ { "run_block", "vv", "run this block" }, { "run_all", "va", "run all blocks of this heading" },
    { "run_stop", "vk", "stop the running block" }, { "run_output", "vo", "show the last output" },
    { "run_text", "vx", "show what would run" }, { "run_remove", "vr", "remove this result" } }) do
    kit.define(each[1], { each[2] }, each[3], function(ctx) require("straps-org.run")[each[1]](ctx, kit) end)
  end
  kit.define("tangle", { "vt" }, "write the source blocks to their files", function(ctx) tangle(ctx) end)
  kit.define("tangle_here", { "vb" }, "write this block, or the blocks of this heading", function(ctx)
    local block, heading = M.at(ctx.state.outline, ctx.state.settings, ctx.row), ctx.heading
    tangle(ctx, function(each)
      if block then return each.row == block.row end
      local first = ctx.state.outline.headings[1]
      if not heading then return not first or each.row < first.row end
      return each.row >= heading.row and each.row < heading.subtree_end
    end)
  end)
end

return M
