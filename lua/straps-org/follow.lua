local address = require("straps-org.address")
local config = require("straps-org.config")
local inline = require("straps-org.inline")
local index = require("straps-org.index")
local jump = require("straps-org.jump")
local links = require("straps-org.links")
local marks = require("straps-org.marks")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local pick = require("straps-org.pick")
local targets = require("straps-org.targets")
local uris = require("straps-org.uri")

local M = {}
local api, fn = vim.api, vim.fn
local MOST_STORED = 20
local SEARCH_TIME, LOAD_TIME = 1000, 10000

M.stored = {}

local function say(message, level) messages.answer("Org: " .. message, level) end

local OUTSIDE = {}
for name in ("png jpg jpeg gif webp bmp svg ico tiff avif heic pdf ps djvu epub mp3 ogg flac wav m4a mp4 mkv webm mov avi doc docx xls xlsx ppt "
  .. "pptx odt ods odp zip gz xz zst tar 7z"):gmatch("%S+") do
  OUTSIDE[name] = true
end

local WEB = { http = true, https = true, ftp = true, mailto = true, news = true }

local escaped = links.escaped

local NOT_LINKED = "a file name with :: cannot be linked. Give the heading an ID, or rename the file"

local function relative(path, from)
  local folder = (vim.fs.dirname(from) .. "/"):gsub("/+$", "/")
  if vim.startswith(path, folder) then return (path:sub(#folder + 1):gsub("^~", "./~")) end
  return fn.fnamemodify(path, ":~")
end

local function file_part(path, from) return path == from and "" or "file:" .. relative(path, from) end

local function property(outline, heading, name)
  local value = parse.property(parse.section(outline, heading), name)
  return value and value ~= "" and value or nil
end

function M.link_to(entry, heading, from)
  local id = heading and property(entry.outline, heading, "ID")
  if id then return escaped("id:" .. id) end
  if entry.path ~= from and relative(entry.path, from):find("::", 1, true) then return nil end
  if not heading then return escaped("file:" .. relative(entry.path, from)) end
  local custom = property(entry.outline, heading, "CUSTOM_ID")
  local search = custom and "#" .. custom or "*" .. address.title(heading)
  local file = file_part(entry.path, from)
  return escaped(file == "" and search or file .. "::" .. search)
end

function M.written(target, description)
  description = vim.trim(description or ""):gsub("%]%]+", function(run) return (("] "):rep(#run - 1)) .. "]" end):gsub("%]$", "] ")
  return description ~= "" and ("[[%s][%s]]"):format(target, description) or ("[[%s]]"):format(target)
end

local function vim_search(pattern, shown)
  local script = api.nvim_get_runtime_file("lua/straps-org/search_process.lua", false)[1]
  local input = vim.mpack.encode({ pattern = pattern, lines = api.nvim_buf_get_lines(0, 0, -1, false), ignorecase = vim.o.ignorecase,
    smartcase = vim.o.smartcase, options = { iskeyword = vim.bo.iskeyword, tabstop = vim.bo.tabstop } })
  local output, result = "", nil
  local process = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-n", "-l", script },
    { stdin = input, stdout = function(_, data) output = output .. (data or "") end }, function(ended) result = ended end)
  vim.wait(LOAD_TIME, function() return output ~= "" or result ~= nil end, 5, true)
  vim.wait(output ~= "" and SEARCH_TIME or 0, function() return result ~= nil end, 5, true)
  if not result then
    process:kill(9)
    return nil, "the search for " .. shown .. " took too long"
  end
  local ok, found = pcall(vim.mpack.decode, output:sub(2))
  if result.code ~= 0 or not ok then return nil, "the search for " .. shown .. " stopped with an error" end
  if not found then return nil, "the pattern " .. shown .. " is not valid" end
  if found[1] > 0 then return { row = found[1] - 1, col = found[2] - 1 } end
end

local function text_place(search)
  local pattern = search:match("^/(.*)/$")
  if pattern then return vim_search(pattern, search) end
  local wanted = search:gsub("^[*#]", "")
  local words = vim.tbl_map(function(word) return "\\V" .. fn.escape(word, "\\") .. "\\m" end, vim.split(vim.trim(wanted), "%s+"))
  local view = fn.winsaveview()
  fn.cursor(1, 1)
  local found = fn.searchpos("\\c" .. table.concat(words, "\\_s\\+"), "cnW", 0, LOAD_TIME)
  fn.winrestview(view)
  if found[1] > 0 then return { row = found[1] - 1, col = found[2] - 1 } end
end

local function in_file(path, target)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type ~= "file" and stat.type ~= "directory" then return say(path .. " is not a file") end
  if stat and stat.type == "directory" then
    jump.leave_float()
    return pcall(vim.cmd.edit, { args = { path }, magic = { file = false } })
  end
  if not jump.open(path) then return end
  if target.line then return jump.go({ row = target.line - 1 }) end
  if not target.search then return end
  local found, problem
  local is_org = vim.bo.filetype == "org" or path:find("%.org$") ~= nil or path:find("%.org_archive$") ~= nil
  if is_org and not target.search:find("^/.*/$") then
    found = links.find(require("straps-org.draw").parsed(0).outline, target.search)
  end
  local only_org = is_org and target.search:find("^[*#]")
  if not found and not only_org then found, problem = text_place(target.search) end
  if not found then return say(problem or ('"%s" was not found in %s'):format(target.search, vim.fs.basename(path))) end
  jump.go(found)
end

local function outside(target)
  local _, problem = vim.ui.open(target)
  if problem then say(problem) end
end

local PROGRAMS = {}
for name in ("desktop app exe bat cmd com lnk msi scr ps1 vbs jar command workflow scpt appimage"):gmatch("%S+") do PROGRAMS[name] = true end

local function starts_as_desktop_entry(path)
  local file = io.open(path)
  local text = file and file:read(4096) or ""
  if file then file:close() end
  return text:find("[Desktop Entry]", 1, true) ~= nil
end

local function runs(path)
  if PROGRAMS[(path:match("%.([^./]+)$") or ""):lower()] then return true end
  return fn.isdirectory(path) == 0 and (vim.uv.fs_access(path, "X") == true or starts_as_desktop_entry(path))
end

local function open_outside(path)
  local real = vim.uv.fs_realpath(path)
  local stat = real and vim.uv.fs_stat(real)
  if not stat then return say(path .. " does not exist") end
  if stat.type ~= "file" and stat.type ~= "directory" then return say(path .. " is not a file") end
  if runs(real) and fn.confirm(("%s is a program. Open it?"):format(real), "&Yes\n&No", 2) ~= 1 then return end
  outside(real:find("[$~%%]") and uris.from_fname(real) or real)
end

local function open_file(name, target, here, how)
  if not name:find("^/") and not name:find("^~/") and name ~= "~" then name = vim.fs.joinpath(vim.fs.dirname(here.path), name) end
  local path = vim.fs.normalize(name, { expand_env = false })
  if how ~= "file+emacs" and (how == "file+sys" or OUTSIDE[(path:match("%.([^./]+)$") or ""):lower()]) then
    return open_outside(path)
  end
  in_file(path, target)
end

local function session_turn(buf, turn)
  local count = 0
  for _, block in ipairs(require("straps.state").list_blocks(buf)) do
    if block.kind == "user" then
      count = count + 1
      if count == turn then return block.marker_lnum end
    end
  end
end

function M.open_session(path)
  local name, turn = path:match("^([%w][%w._-]*)#(%d+)$")
  name = name or path
  if not name:find("^[%w][%w._-]*$") then return say(('"%s" is not the name of a session'):format(name)) end
  local ok, state = pcall(require, "straps.state")
  local folder = ok and state.session_dir()
  if not folder then return say("Straps is not installed, so the session cannot be opened") end
  local file = vim.fs.joinpath(folder, name .. ".straps")
  if not vim.uv.fs_stat(file) then return say("the session " .. name .. " does not exist") end
  vim.cmd("normal! m'")
  local buf = state.open_session_file(file)
  require("straps.ui").show_session(buf, "none", { keep_unmodified = true })
  local line = turn and session_turn(buf, tonumber(turn))
  if line then
    api.nvim_win_set_cursor(0, { line, 0 })
    vim.cmd("normal! zvzt")
  elseif turn then
    say(("the session has no turn %s"):format(turn))
  end
end

local function attachment(link, here)
  local above = here.heading
  while true do
    local folder = property(here.outline, above, "DIR") or property(here.outline, above, "ATTACH_DIR")
    local id = property(here.outline, above, "ID")
    if not folder and id and #id > 2 then folder = ("data/%s/%s"):format(id:sub(1, 2), id:sub(3)) end
    if folder then
      local target = links.destination({ type = "file", path = link.path })
      return open_file(vim.fs.joinpath(folder, target.file or ""), target, here)
    end
    if not above then return say("the heading has no folder for attachments (property DIR or ID)") end
    above = above.parent
  end
end

function M.open(link, here)
  local custom = config.options().link_types[link.type]
  if custom then
    if custom.follow then return custom.follow(link.path, { path = here.path, link = link }) end
    return outside(links.filled(custom.url, link.path))
  end
  if WEB[link.type] then return outside(link.raw) end
  if link.type == "doi" then return outside("https://doi.org/" .. link.path) end
  if link.type == "help" then
    if #link.path > 200 or select(2, link.path:gsub("[*?]", "")) > 3 then return say("this is not the name of a help topic: "
      .. link.path:sub(1, 60)) end
    local ok, err = pcall(vim.cmd.help, { args = { link.path } })
    return ok or say(tostring(err))
  end
  if link.type == "straps" then return M.open_session(link.path) end
  if link.type == "attachment" then return attachment(link, here) end
  if link.type == "shell" or link.type == "elisp" then return say("a link does not run commands: " .. link.raw) end
  local target = links.destination(link)
  if not target then return say("links of the type " .. link.type .. " cannot be opened") end
  if target.file then return open_file(target.file, target, here, link.type) end
  if target.id then
    local place = index.resolve(link, here)
    if place.missing and not place.path then
      local unread = index.unread()
      place = index.resolve(link, here)
      if place.missing and not place.path then return say(unread or index.nothing("no Org file has the ID " .. target.id)) end
    end
    if place.missing then say(('"%s" was not found below the ID'):format(target.search)) end
    local by_id = not target.search and #(index.find_id(target.id) or {}) == 1
    return jump.to(place.path, by_id and place.heading and { id = target.id } or { row = place.row or 0 })
  end
  local function go(place)
    if here.path == "" or api.nvim_get_current_buf() == here.buf then
      vim.cmd("normal! m'")
      return jump.go(place)
    end
    jump.to(here.path, place)
  end
  if target.line then return go({ row = target.line - 1 }) end
  local found, problem = links.find(here.outline, target.search or ""), nil
  if not found and target.search and target.search:find("^/.*/$") then found, problem = text_place(target.search) end
  if not found then return say(problem or ('nothing here has the name "%s"'):format(link.path)) end
  go({ row = found.row, col = found.col })
end

local function covers(link, row, col)
  if row < link.row or row > link.last_row then return false end
  return (row > link.row or col >= link.column) and (row < link.last_row or col < link.last_column)
end

local function here_of(ctx, kit)
  return { path = require("straps-org.capture").target_path(ctx.buf) or kit.path(ctx), outline = ctx.state.outline,
    settings = ctx.state.settings, heading = ctx.heading, buf = ctx.buf }
end

local function objects_at(ctx)
  local line = ctx.state.outline.lines[ctx.row + 1]
  local best
  local function visit(nodes)
    for _, node in ipairs(nodes) do
      if ctx.col >= node.first and ctx.col < node.last then
        if node.type == "link" or node.type == "footnote" or node.type == "timestamp" then best = node end
        visit(node.children or {})
      end
    end
  end
  visit(inline.parse(line, "title"))
  return best
end

function M.link_at(ctx)
  for _, link in ipairs(links.near(ctx.state.outline, ctx.heading).links) do if covers(link, ctx.row, ctx.col) then return link end end
  local node = objects_at(ctx)
  if not node or node.type ~= "link" then return nil end
  local line = ctx.state.outline.lines[ctx.row + 1]
  return links.expanded({ type = node.link_type, path = node.path, raw = node.raw_link,
    format = node.format, row = ctx.row, column = node.first,
    last_row = ctx.row, last_column = node.last,
      description = node.inner_first and line:sub(node.inner_first + 1, node.inner_last) or nil },
    ctx.state.settings)
end

local function footnote(ctx, kit)
  local line = ctx.state.outline.lines[ctx.row + 1]
  local label, from
  for start, name in line:gmatch("()%[fn:([%w_\128-\255-]+)[%]:]") do
    local stop = line:find("]", start, true) or #line
    if ctx.col >= start - 1 and ctx.col < stop then label, from = name, start end
  end
  if not label then return false end
  local wanted_definition = from > 1
  for row, text in ipairs(ctx.state.outline.lines) do
    local at = 1
    while true do
      local start = text:find("[fn:" .. label, at, true)
      if not start then break end
      local after = text:sub(start + 4 + #label, start + 4 + #label)
      local is_definition = start == 1 and after == "]"
      if wanted_definition and (is_definition or after == ":") or not wanted_definition and not is_definition and after:find("[%]:]") then
        jump.to(kit.path(ctx), { row = row - 1, col = start - 1 })
        return true
      end
      at = start + 1
    end
  end
  say(("the footnote %s has no %s"):format(label, wanted_definition and "text" or "place that uses it"))
  return true
end

local function link_item(link, here)
  local lines = here.outline.lines
  return {
    parts = { { links.plain(link.description or link.raw):gsub("%s+", " "), "StrapsOrgLink" },
      { "  " .. link.raw, "StrapsOrgDim" } }, link = link,
    preview = function() return vim.list_slice(lines, link.row + 1, math.min(#lines, link.row + 30)), true end,
  }
end

function M.define(kit)
  local function on_tag(ctx)
    local columns = ctx.on_heading and ctx.heading.columns.tags
    if not columns or ctx.col < columns[1] then return nil end
    local from = 1
    local line = ctx.state.outline.lines[ctx.row + 1]
    for start, tag, stop in line:sub(columns[1] + 1):gmatch("()([^:%s]+)()") do
      from = columns[1] + start - 1
      if ctx.col >= from and ctx.col < columns[1] + stop - 1 then return tag end
    end
  end

  function M.at_cursor(ctx)
    local link = M.link_at(ctx)
    if link then return function() M.open(link, here_of(ctx, kit)) end end
    if ctx.state.outline.lines[ctx.row + 1]:sub(1, ctx.col + 5):find("%[fn:") then
      local node = objects_at(ctx)
      if node and node.type == "footnote" and not node.label then
        return function() say("a footnote without a name has no other place") end
      end
      if node and node.type == "footnote" or ctx.state.outline.lines[ctx.row + 1]:find("^%[fn:[%w_\128-\255-]+%]") and ctx.col < 5 then
        return function() footnote(ctx, kit) end
      end
    end
    local tag = on_tag(ctx)
    if tag then return function() require("straps-org.agenda").commands.match(tag) end end
  end

  kit.define("open", { "o" }, "open the link, footnote, date or tag here", function(ctx)
    if ctx.file then kit.stop("open the heading first") end
    local run = M.at_cursor(ctx)
    if run then return run() end
    if footnote(ctx, kit) then return end
    local node = objects_at(ctx)
    if node and node.type == "timestamp" then
      return require("straps-org.agenda").agenda("day", require("straps-org.days").number(node.date))
    end
    local here, items = here_of(ctx, kit), {}
    for _, link in ipairs(links.near(ctx.state.outline, ctx.heading).links) do items[#items + 1] = link_item(link, here) end
    if #items == 0 then kit.stop("there is no link here") end
    if #items == 1 then return M.open(items[1].link, here) end
    pick.open({ title = "Links here", items = items }, function(item) M.open(item.link, here) end)
  end)

  kit.define("backlinks", { "B" }, "headings that link here", function(ctx)
    local items, unread = {}
    ctx, unread = kit.after(ctx, index.unread)
    local path = kit.path(ctx)
    for _, each in ipairs(index.backlinks(path, ctx.heading and ctx.heading.row)) do
      local item = each.link.heading and targets.heading(each.entry, each.link.heading) or targets.file(each.entry)
      item.row, item.col = each.link.row, each.link.column
      items[#items + 1] = item
    end
    if #items == 0 then kit.stop(unread or index.nothing("nothing links here")) end
    unread = unread or index.unreadable()
    if unread then kit.say(unread) end
    local name = ctx.heading and address.title(ctx.heading) or vim.fs.basename(path)
    pick.open({ title = "Links to " .. name, items = items }, function(item)
      jump.to(item.path, { row = item.row, col = item.col })
    end)
  end)

  kit.define("id", { "iu" }, "give the heading an ID", function(ctx)
    local heading = kit.need_heading(ctx)
    local id = property(ctx.state.outline, heading, "ID")
    if not id then
      id = address.new_id()
      if not kit.set(ctx, { properties = { { name = "ID", value = id } } }) then return end
    end
    pcall(fn.setreg, vim.v.register, id, "c")
    kit.say("the ID is " .. id, vim.log.levels.INFO)
  end)

  local function remember(one)
    for position = #M.stored, 1, -1 do
      local each = M.stored[position]
      if each.path == one.path and each.title == one.title and each.link == one.link
        and each.id == one.id and each.custom == one.custom and each.line == one.line then table.remove(M.stored, position) end
    end
    table.insert(M.stored, 1, one)
    M.stored[MOST_STORED + 1] = nil
    local text = M.written(M.target_of(one, ""), one.title)
    pcall(fn.setreg, vim.v.register, text, "c")
    say("stored the link to " .. (one.title or one.path), vim.log.levels.INFO)
  end

  kit.define("store_link", { "Y" }, "keep a link to this heading", function(ctx)
    if ctx.outside then return M.store_here() end
    local path, heading = kit.path(ctx), ctx.heading
    if config.options().link_ids and heading and not property(ctx.state.outline, heading, "ID") then
      if not kit.set(ctx, { properties = { { name = "ID", value = address.new_id() } } }) then return end
      ctx = kit.now(ctx, heading.row)
      heading = ctx.heading
    end
    remember({ path = path, id = heading and property(ctx.state.outline, heading, "ID"),
      custom = heading and property(ctx.state.outline, heading, "CUSTOM_ID"),
      title = heading and links.plain(address.title(heading)) or nil,
      search = heading and address.title(heading) })
  end)

  function M.store_here()
    local origin = M.origin()
    if not origin then return say("this buffer has no file to link to") end
    remember(origin)
  end

  local function link_items(ctx)
    local items, path = {}, kit.path(ctx)
    for _, one in ipairs(M.stored) do
      items[#items + 1] = { parts = { { one.title or vim.fs.basename(one.path or one.link), "StrapsOrgLink" },
        { "  stored  " .. (one.path and fn.fnamemodify(one.path, ":~") or one.link), "StrapsOrgDim" } }, stored = one,
        lead = { { "● ", "StrapsOrgSoon" } } }
    end
    local all, unread = targets.all({ files = true })
    unread = unread or index.unreadable()
    if unread then kit.say(unread) end
    vim.list_extend(items, all)
    for name, kind in vim.spairs(config.options().link_types) do
      if kind.complete then items[#items + 1] = { parts = { { name .. ": …", "StrapsOrgLink" },
        { "  " .. (kind.about or "own link type"), "StrapsOrgDim" } },
        custom = kind, name = name } end
    end
    return items, path
  end

  local function address_text(text)
    local whole = "[[" .. text .. "][x]]"
    local node = inline.parse(whole, "title")[1]
    return node and node.type == "link" and node.last == #whole and not text:gsub("\\[%[%]\\]", ""):find("[%[%]]") and text or escaped(text)
  end

  local function source_of(ctx, link)
    local lines = vim.list_slice(ctx.state.outline.lines, link.row + 1, link.last_row + 1)
    lines[#lines] = lines[#lines]:sub(1, link.last_column)
    lines[1] = lines[1]:sub(link.column + 1)
    local text, at = table.concat(lines, " "), 3
    if link.format ~= "bracket" then return link.raw end
    while at <= #text and text:sub(at, at) ~= "]" do at = at + (text:find("^\\[%[%]\\]", at) and 2 or 1) end
    return text:sub(3, at - 1)
  end

  local function choose_target(ctx, title, default, on_target, on_cancel)
    local items, path = link_items(ctx)
    local options = { title = title, items = items, free = true, default = default, hint = "type an address, or choose a heading",
      on_cancel = on_cancel }
    local function use(target, name)
      if not target then
        on_cancel()
        return say(NOT_LINKED)
      end
      on_target(target, name)
    end
    pick.open(options, function(item, text)
      if not item then return on_target(address_text(vim.trim(text)), nil) end
      if item.stored then return use(M.target_of(item.stored, path), item.stored.title) end
      if item.custom then
        return item.custom.complete(function(found, about)
          if found then on_target(escaped(item.name .. ":" .. found), about) else on_cancel() end
        end)
      end
      local name = item.heading and links.plain(address.title(item.heading)) or targets.name(item.path)
      use(M.link_to(item.entry, item.heading, path), name)
    end)
  end

  local function put(ctx, from, to, text)
    local line = api.nvim_buf_get_lines(ctx.buf, from[1], from[1] + 1, true)[1]
    if text:find("|", 1, true) and line:find("^[ \t]*|") then
      return say("a link with | would break the row of the table. Give its heading an ID, and choose a text without |")
    end
    api.nvim_buf_set_text(ctx.buf, from[1], from[2], to[1], to[2], { text })
    kit.go(ctx, from[1], from[2])
  end

  local function row_of(ctx, lines)
    local row, is_same = lines.find()
    lines.drop()
    if row and is_same then return row end
    say(api.nvim_buf_is_loaded(ctx.buf) and "the line changed meanwhile, so no link was written" or "the buffer is gone")
  end

  kit.define("insert_link", { "il" }, "insert a link, or change the one here", function(ctx, value)
    kit.need_modifiable(ctx)
    local old = M.link_at(ctx)
    local first = old and old.row or ctx.row
    local lines = marks.lines(ctx.buf, first, old and old.last_row or ctx.row)
    if old and old.format ~= "bracket" then old.description = nil end
    local function describe(target, title)
      vim.ui.input({ prompt = "Text of the link (empty for none): ", default = old and old.description or title or "" }, function(text)
        if not text then return lines.drop() end
        local row = row_of(ctx, lines)
        if not row then return end
        local written = M.written(target, text)
        if old then return put(ctx, { row, old.column }, { row + old.last_row - old.row, old.last_column }, written) end
        local line = api.nvim_buf_get_lines(ctx.buf, row, row + 1, true)[1]
        local col = math.min(ctx.col, #line)
        if col > 0 and col == #line - #vim.fn.matchstr(line, ".$") then col = #line end
        local heading = parse.outline({ line }, ctx.state.settings).headings[1]
        if heading and heading.title == "" then
          col = heading.columns.title[1]
          written = (line:sub(col, col):find("%S") and " " or "") .. written .. (line:sub(col + 1, col + 1):find("%S") and " " or "")
        elseif heading then
          col = math.max(col, heading.columns.title[1])
        end
        put(ctx, { row, col }, { row, col }, written)
      end)
    end
    if value then return describe(value) end
    choose_target(ctx, old and "Change the link" or "Link to", old and source_of(ctx, old), describe, lines.drop)
  end)

  local function text_span(ctx, row, line)
    local heading, from, to = parse.at(ctx.state.outline, row), #line:match("^%s*"), #line:gsub("%s+$", "")
    if heading and heading.row == row then return heading.columns.title[1] + 1, heading.columns.title[2] end
    local function visit(nodes)
      for _, node in ipairs(nodes or {}) do
        if node.type == "item" and node.row == row then from = math.max(from, node.content) end
        visit(node.children)
      end
    end
    visit(parse.section(ctx.state.outline, heading).elements)
    from = from + #line:sub(from + 1):match("^%s*")
    return from + 1, to
  end

  function M.link_selection()
    local mode, one, two = fn.mode(), fn.getpos("v"), fn.getpos(".")
    if one[2] > two[2] or one[2] == two[2] and one[3] > two[3] then one, two = two, one end
    vim.cmd("normal! \27")
    if one[2] ~= two[2] then return say("select text on one line") end
    local ctx = kit.context()
    kit.need_modifiable(ctx)
    local line = api.nvim_get_current_line()
    local stop = math.min(#line, two[3] - 1 + #fn.matchstr(line:sub(two[3]), "^."))
    if mode == "V" then one[3], stop = text_span(ctx, one[2] - 1, line)
    elseif vim.o.selection == "exclusive" then stop = two[3] - 1 end
    if stop < one[3] then return say("select some text") end
    local text, lines = line:sub(one[3], stop), marks.lines(ctx.buf, one[2] - 1, one[2] - 1)
    choose_target(ctx, "Link to", nil, function(target)
      local row = row_of(ctx, lines)
      if row then put(ctx, { row, one[3] - 1 }, { row, stop }, M.written(target, text)) end
    end, lines.drop)
  end
end

function M.target_of(one, from)
  if one.link then return one.link end
  if one.id then return escaped("id:" .. one.id) end
  if one.path ~= from and relative(one.path, from):find("::", 1, true) then return nil end
  local file = file_part(one.path, from)
  local search = one.custom and "#" .. one.custom or one.search and "*" .. one.search or one.line and tostring(one.line)
  if not search then return escaped("file:" .. relative(one.path, from)) end
  return escaped(file == "" and search or file .. "::" .. search)
end

function M.origin()
  local buf, line = api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)[1]
  local name = api.nvim_buf_get_name(buf)
  if vim.b[buf].straps_session and name ~= "" then
    local turn = 0
    for _, block in ipairs(require("straps.state").list_blocks(buf)) do
      if block.kind == "user" and block.marker_lnum <= line then turn = turn + 1 end
    end
    local session = vim.fs.basename(name):gsub("%.straps$", "")
    return { link = "straps:" .. session .. (turn > 0 and "#" .. turn or ""), title = turn > 0 and "turn " .. turn or "session" }
  end
  if name == "" or vim.bo[buf].buftype ~= "" then return nil end
  local path = paths.resolve(name) or name
  local held = require("straps-org.capture").target_path(buf)
  if held then return { path = held, title = targets.name(held) } end
  if vim.bo[buf].filetype ~= "org" then return { path = path, line = line, title = ("%s:%d"):format(vim.fs.basename(path), line) } end
  local state = require("straps-org.draw").parsed(buf)
  local heading = parse.at(state.outline, line - 1)
  if not heading then return { path = path, title = targets.name(path) } end
  return { path = path, id = property(state.outline, heading, "ID"), custom = property(state.outline, heading, "CUSTOM_ID"),
    search = address.title(heading), title = links.plain(address.title(heading)) }
end

return M
