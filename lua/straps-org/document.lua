local address = require("straps-org.address")
local config = require("straps-org.config")
local date = require("straps-org.date")
local disk = require("straps-org.disk")
local index = require("straps-org.index")
local inline = require("straps-org.inline")
local links = require("straps-org.links")
local names = require("straps-org.names")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local source = require("straps-org.source")
local structure = require("straps-org.structure")
local tables = require("straps-org.table")

local M = {}
local fn = vim.fn
local MOST_LINES, DEEPEST, MOST_FILES, MOST_MACROS, MOST_BYTES = 200000, 10, 500, 100000, 20000000

M.defaults = {
  toc = true, num = true, H = 3, ["^"] = true, ["-"] = true, ["'"] = false, ["\\n"] = false, tags = true, todo = true, pri = false,
  ["<"] = true, e = true, f = true, d = true, c = false, p = false, prop = false, stat = true, title = true, author = true, date = true,
  email = false, tasks = true, arch = "headline", ["|"] = true, ["*"] = true, tex = true, inline = true, creator = false,
}

local function fail(message) error({ message = message }, 0) end

function M.read_options(text, into)
  for name, value in text:gmatch('([^%s:]+):(%b()%f[%s%z])') do into[name] = value end
  for name, value in text:gmatch('([^%s:]+):("?[^%s()"]*"?)%f[%s%z]') do
    local number = tonumber(value)
    if value == "nil" then into[name] = false elseif value == "t" then into[name] = true
    elseif number then into[name] = number elseif value ~= "" then into[name] = value:gsub('"', "") end
  end
  return into
end

local function include_parts(value)
  local target, rest = value:match('^"([^"]+)"[ \t]*(.*)$')
  if not target then target, rest = value:match("^(%S+)[ \t]*(.*)$") end
  if not target then return nil end
  local words = rest:match("^(.-)%f[^%s%z]:%S") or rest
  local file, search = target:match("^(.-)::(.*)$")
  return { file = file or target, search = search, arguments = source.arguments(rest), kind = words:match("^(%S+)"),
    more = words:match("^%S+%s+(%S+)") }
end

local function chosen_lines(lines, range)
  if not range then return lines end
  local first, last = range:match("^(%d*)%-(%d*)$")
  if not first then fail(":lines " .. range .. " is not a range such as 5-10") end
  return vim.list_slice(lines, tonumber(first) or 1, last ~= "" and tonumber(last) - 1 or #lines)
end

local function part_of(lines, search, path, only_contents)
  local outline = parse.outline(lines, config.for_lines(lines, path))
  local found = search and links.find(outline, search)
  if search and not found then fail(('"%s" was not found in %s'):format(search, path)) end
  if not found then return lines end
  local heading = found.heading
  if heading and heading.row == found.row then
    local first = heading.row + 1
    if only_contents then
      local section = parse.section(outline, heading)
      first = (section.properties_end or section.planning_row and section.planning_row + 1 or heading.row + 1) + 1
    end
    return vim.list_slice(lines, first, heading.subtree_end)
  end
  local hit
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if found.row >= (node.affiliated_row or node.row) and found.row < node.end_row then hit = node end
      visit(node.children)
    end
  end
  visit(parse.section(outline, heading).elements)
  return hit and vim.list_slice(lines, hit.row + 1, hit.end_row) or lines
end

local function literal_rows(lines) return parse.literal_rows(parse.outline(lines, config.for_lines({}))) end

local function shifted(lines, least)
  local literal, by, out = literal_rows(lines), nil, {}
  for row, line in ipairs(lines) do
    local stars = not literal[row] and line:match("^(%*+) ")
    if stars then by = by and math.min(by, #stars) or #stars end
  end
  for row, line in ipairs(lines) do
    local stars = not literal[row] and line:match("^(%*+) ")
    out[row] = stars and ("*"):rep(#stars - by + least) .. line:sub(#stars + 1) or line
  end
  return out
end

local function wrapped(lines, parts)
  local kind = parts.kind
  if not kind then return nil end
  local title = kind == "src" and "src " .. (parts.more or "text") or kind == "export" and "export " .. (parts.more or "") or kind
  local out = { "#+begin_" .. title }
  for _, line in ipairs(lines) do out[#out + 1] = (line:gsub("^([ \t]*)(,*%*)", "%1,%2"):gsub("^([ \t]*)(,*#%+)", "%1,%2")) end
  out[#out + 1] = "#+end_" .. kind
  return out
end

local function outside_code(line, change)
  if not line:find("[=~]") then return change(line) end
  local spans = {}
  local function visit(nodes)
    for _, node in ipairs(nodes) do
      if node.type == "verbatim" or node.type == "code" then spans[#spans + 1] = node end
      visit(node.children or {})
    end
  end
  visit(inline.parse(line))
  local out, at = {}, 0
  for _, span in ipairs(spans) do
    out[#out + 1] = change(line:sub(at + 1, span.first)) .. line:sub(span.first + 1, span.last)
    at = span.last
  end
  return table.concat(out) .. change(line:sub(at + 1))
end

local function with_own_notes(lines, number)
  local literal, defined = literal_rows(lines), {}
  for row, line in ipairs(lines) do
    local label = not literal[row] and line:match("^%[fn:([%w_\128-\255-]+)%]")
    if label then defined[label] = true end
    if not literal[row] and line:find("[fn:", 1, true) then
      outside_code(line, function(text)
        for own in text:gmatch("%[fn:([%w_\128-\255-]+):") do defined[own] = true end
        return text
      end)
    end
  end
  if not next(defined) then return lines end
  local out = {}
  for row, line in ipairs(lines) do
    out[row] = (literal[row] or not line:find("[fn:", 1, true)) and line or outside_code(line, function(text)
      return (text:gsub("%[fn:([%w_\128-\255-]+)", function(label)
        return defined[label] and ("[fn:%s-in-%d"):format(label, number) or nil
      end))
    end)
  end
  return out
end

local function relative(path, from)
  local folder = vim.fs.dirname(from) .. "/"
  if vim.startswith(path, folder) then return path:sub(#folder + 1) end
  local up, base = "", vim.fs.dirname(from)
  while base ~= "/" and not vim.startswith(path, base .. "/") do base, up = vim.fs.dirname(base), up .. "../" end
  return base ~= "/" and up .. path:sub(#base + 2) or path
end

local function links_from(lines, real, main)
  local folder = vim.fs.dirname(real)
  if folder == vim.fs.dirname(main) then return lines end
  local literal, out = literal_rows(lines), {}
  local before = relative(folder .. "/", main):gsub("%%", "%%%%")
  for row, line in ipairs(lines) do
    out[row] = (literal[row] or not line:find("file:", 1, true) and not line:find("[[.", 1, true)) and line
      or outside_code(line, function(text)
        return (text:gsub("([%[%]]%[)file:([^/~:%]])", "%1file:" .. before .. "%2"):gsub("%[%[(%.%.?/)", "[[file:" .. before
          .. "%1"):gsub("%f[^%s%z]file:([^/~:%s])", "file:" .. before .. "%1"))
      end)
  end
  return out
end

local function read_included(parts, path, job)
  local name = parts.file:find("^[/~]") and parts.file or vim.fs.joinpath(vim.fs.dirname(path), parts.file)
  local allowed, reason, real = paths.includable(name, job.path)
  if not allowed then fail(("%s cannot be included: %s"):format(parts.file, reason)) end
  local stat = vim.uv.fs_stat(real)
  local bytes = stat and stat.type == "file" and disk.read(real)
  local text = bytes and disk.decode(bytes)
  if not text then fail(parts.file .. " cannot be read") end
  job.files, job.bytes = (job.files or 0) + 1, (job.bytes or 0) + #bytes
  if job.files > MOST_FILES then fail("more than " .. MOST_FILES .. " files are included") end
  if job.bytes > MOST_BYTES then fail("the included files are too large") end
  if text[#text] == "" then text[#text] = nil end
  job.included[#job.included + 1] = real
  return text, real
end

local function with_includes(lines, path, job, depth)
  local found = false
  for _, line in ipairs(lines) do
    if line:find("^[ \t]*#%+[Ii][Nn][Cc][Ll][Uu][Dd][Ee]:") then found = true break end
  end
  if not found then return lines end
  local literal, out, level = literal_rows(lines), {}, 0
  for row, line in ipairs(lines) do
    local value = not literal[row] and line:match("^[ \t]*#%+[Ii][Nn][Cc][Ll][Uu][Dd][Ee]:[ \t]*(.-)[ \t]*$")
    if not literal[row] then level = #(line:match("^(%*+) ") or ("*"):rep(level)) end
    if value then
      local parts = include_parts(value)
      if not parts then fail("#+INCLUDE: needs a file name") end
      if depth >= DEEPEST then fail("the files include each other more than " .. DEEPEST .. " times") end
      local text, real = read_included(parts, path, job)
      text = part_of(text, parts.search, real, parts.arguments["only-contents"] == "t")
      text = chosen_lines(text, parts.arguments.lines)
      local block = wrapped(text, parts)
      if not block then
        text = links_from(with_own_notes(text, job.files), real, job.path)
        text = shifted(with_includes(text, real, job, depth + 1), tonumber(parts.arguments.minlevel) or level + 1)
      end
      local indent = line:match("^[ \t]*")
      for _, each in ipairs(block or text) do
        out[#out + 1] = (each == "" or not block and each:find("^%*+ ")) and each or indent .. each
      end
    else
      out[#out + 1] = line
    end
    if #out > MOST_LINES then fail("the included files give more than " .. MOST_LINES .. " lines") end
  end
  return out
end

local function gather_keywords(outline, doc)
  local function visit(nodes)
    for _, node in ipairs(nodes) do
      if node.type == "keyword" then
        local key, value = outline.lines[node.row + 1]:match("^[ \t]*#%+([^%s:]+):[ \t]*(.-)[ \t]*$")
        if key then
          key = key:upper()
          doc.keywords[key] = doc.keywords[key] or {}
          table.insert(doc.keywords[key], value)
        end
      elseif node.type == "footnote" then
        doc.definitions[node.name] = doc.definitions[node.name] or node
      end
      if node.children then visit(node.children) end
    end
  end
  visit(parse.section(outline, nil).elements)
  for _, heading in ipairs(outline.headings) do visit(parse.section(outline, heading).elements) end
end

local function slug(text)
  local word = fn.tolower(links.plain(text)):gsub("[%s%p]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
  return word ~= "" and word or "part"
end

function M.anchor(outline, heading)
  local properties = parse.properties(outline, heading)
  local own = parse.property(properties, "CUSTOM_ID") or parse.property(properties, "ID")
  if own and own ~= "" then return (own:gsub("%s+", "-")) end
  return slug(address.title(heading))
end

local function has_any(tags, wanted)
  for _, tag in ipairs(tags) do if wanted[tag] then return true end end
  return false
end

local function word_set(values, usual)
  local out = {}
  for _, value in ipairs(values or { usual }) do for word in value:gmatch("%S+") do out[word] = true end end
  return out
end

local function named_in(value, name)
  if type(value) ~= "string" then return value end
  local words, inverted = {}, value:find("^%(%s*not%s") ~= nil
  for word in value:gmatch('[^%s()"]+') do words[word] = true end
  return (words[name] == true) ~= inverted
end

local function only_notes(outline, heading)
  if address.title(heading) ~= "Footnotes" or #heading.children > 0 then return false end
  local elements = parse.section(outline, heading).elements
  return #elements > 0 and vim.iter(elements):all(function(node) return node.type == "footnote" end)
end

local function free_id(doc, base)
  local id, count, first = base, doc.last_count[base] or 1, base
  if count > 1 then id = base .. "-" .. count end
  while doc.used[id] or id:find("^note%-%d+$") or id:find("^note%-of%-") do
    count = count + 1
    id = base .. "-" .. count
    if base:find("^note%-") then base = "section-" .. base end
  end
  doc.used[id], doc.last_count[first] = true, count
  return id
end

local function place_id(doc, name)
  local key = links.normal(name)
  doc.places[key] = doc.places[key] or free_id(doc, slug(name))
  return doc.places[key]
end

local function choose(doc, top)
  local outline, options = doc.outline, doc.options
  local selected, excluded = word_set(doc.keywords.SELECT_TAGS, "export"), word_set(doc.keywords.EXCLUDE_TAGS, "noexport")
  local chosen, any = {}, false
  for _, heading in ipairs(outline.headings) do
    if has_any(heading.tags, selected) then
      any = true
      chosen[heading] = "all"
      local above = heading.parent
      while above do
        chosen[above], above = chosen[above] or "path", above.parent
      end
    elseif heading.parent and chosen[heading.parent] == "all" then
      chosen[heading] = "all"
    end
  end
  local function is_kept(heading)
    if heading.commented or has_any(heading.tags, excluded) or only_notes(outline, heading) then return false end
    if any and not chosen[heading] then return false end
    if heading.state and options.tasks ~= true then
      if not options.tasks then return false end
      if options.tasks == "todo" and heading.done or options.tasks == "done" and not heading.done then return false end
      if tostring(options.tasks):find("^%(") and not named_in(options.tasks, heading.state) then return false end
    end
    return options.arch or not vim.tbl_contains(heading.tags, "ARCHIVE")
  end
  local function add(heading, level, into, numbers, is_below_plain)
    if not is_kept(heading) then return end
    local archived = options.arch == "headline" and vim.tbl_contains(heading.tags, "ARCHIVE")
    local properties = parse.properties(outline, heading)
    local part = { heading = heading, level = level, children = {}, hidden = any and chosen[heading] == "path" or archived,
      plain = (parse.property(properties, "UNNUMBERED") or "nil") ~= "nil", unlisted = parse.property(properties, "UNNUMBERED") == "notoc" }
    part.id = free_id(doc, M.anchor(outline, heading))
    part.unnumbered = part.plain or is_below_plain
    doc.anchors[heading], doc.hidden[heading] = part.id, part.hidden
    local deep = type(options.num) == "number" and options.num or math.huge
    if options.num and level <= deep and not part.plain and numbers then
      numbers.count = (numbers.count or 0) + 1
      part.number = (numbers.text and numbers.text .. "." or "") .. numbers.count
    end
    into[#into + 1] = part
    if archived then return end
    local below = { text = part.number }
    for _, child in ipairs(heading.children) do add(child, level + 1, part.children, part.number and below or nil, part.unnumbered) end
  end
  local numbers = {}
  if top then
    doc.sections, doc.first = {}, top
    for _, child in ipairs(top.children) do add(child, 1, doc.sections, numbers) end
  else
    local headings = vim.tbl_filter(function(heading) return not heading.parent end, outline.headings)
    for _, heading in ipairs(headings) do add(heading, 1, doc.sections, numbers) end
  end
  doc.limited = any
end

local function joined(values, by) return values and vim.trim(table.concat(values, by or " ")) or nil end

function M.read(lines, path, setup)
  setup = setup or {}
  local job = { path = path, included = {} }
  lines = vim.tbl_map(function(line) return (line:gsub("\r+$", ""):gsub("\r", " ")) end, with_includes(lines, path, job, 0))
  local settings = config.for_lines(lines, path)
  local outline = parse.outline(lines, settings)
  local doc = { path = path, included = job.included, lines = lines, settings = settings,
    outline = outline, keywords = {}, definitions = {}, sections = {},
    anchors = {},
    notes = {}, note_numbers = {}, problems = {}, macros = {}, counts = {},
    used = {}, places = {}, hidden = {}, macro_count = 0, macro_bytes = 0, last_count = {}, linked = {}, placed = {}, absent = {} }
  gather_keywords(outline, doc)
  local above = {}
  for _, keyword in ipairs(config.setup_keywords(lines, path)) do
    above[keyword.key] = above[keyword.key] or {}
    table.insert(above[keyword.key], keyword.value)
  end
  for key, values in pairs(above) do
    if key == "MACRO" or key == "OPTIONS" then vim.list_extend(values, doc.keywords[key] or {}) end
    if key == "MACRO" or key == "OPTIONS" or not doc.keywords[key] then doc.keywords[key] = values end
  end
  doc.options = vim.tbl_extend("force", M.defaults, setup.options or {})
  for _, text in ipairs(doc.keywords.OPTIONS or {}) do M.read_options(text, doc.options) end
  local top = setup.find and setup.find(outline)
  local own = top and parse.properties(outline, top)
  local function property(name) return own and parse.property(own, "EXPORT_" .. name) end
  if property("OPTIONS") then M.read_options(property("OPTIONS"), doc.options) end
  if type(doc.options.H) ~= "number" then doc.options.H = M.defaults.H end
  if own then
    doc.keywords.EXCLUDE_TAGS = property("EXCLUDE_TAGS") and { property("EXCLUDE_TAGS") } or doc.keywords.EXCLUDE_TAGS
  end
  for _, text in ipairs(doc.keywords.MACRO or {}) do
    local name, body = text:match("^(%S+)[ \t]*(.*)$")
    if name then doc.macros[name:lower()] = body end
  end
  local function word(name) return property(name) or joined(doc.keywords[name]) end
  doc.title = property("TITLE") or top and address.title(top) or joined(doc.keywords.TITLE) or fn.fnamemodify(path, ":t:r")
  doc.subtitle, doc.language = word("SUBTITLE"), word("LANGUAGE") or setup.language or "en"
  doc.names_language = word("LANGUAGE") ~= nil
  doc.author, doc.date, doc.email = word("AUTHOR") or setup.author, word("DATE"), word("EMAIL") or setup.email
  doc.description, doc.words = word("DESCRIPTION"), word("KEYWORDS")
  doc.file_name = property("FILE_NAME") or not top and joined(doc.keywords.EXPORT_FILE_NAME) or nil
  doc.now = setup.now or os.time()
  choose(doc, top)
  return doc
end

local function macro_text(doc, node, heading)
  local name, args = node.name:lower(), {}
  local text = (node.args or ""):gsub("\\,", "\1")
  for part in (text .. ","):gmatch("([^,]*),") do args[#args + 1] = (vim.trim(part):gsub("\1", ",")) end
  local body = doc.macros[name]
  if body then
    if body:find("^%(eval") then fail(("the macro %s holds Emacs Lisp, which is not run"):format(name)) end
    return (body:gsub("%$(%d)", function(number) return number == "0" and node.args or args[tonumber(number)] or "" end))
  end
  if name == "results" then return node.args or "" end
  if name == "title" or name == "author" or name == "email" then return doc[name] or "" end
  if name == "date" then
    local value = doc.date or ""
    local found = args[1] ~= "" and args[1] and date.at(value, 0)
    return found and os.date(args[1], date.epoch(found)) or value
  end
  if name == "time" then return os.date(args[1] ~= "" and args[1] or "%Y-%m-%d", doc.now) end
  if name == "input-file" then return vim.fs.basename(doc.path) end
  if name == "modification-time" then
    local stat = vim.uv.fs_stat(doc.path)
    return os.date(args[1] ~= "" and args[1] or "%Y-%m-%d", stat and stat.mtime.sec or doc.now)
  end
  if name == "keyword" then return joined(doc.keywords[(args[1] or ""):upper()]) or "" end
  if name == "property" then return heading and parse.property(parse.properties(doc.outline, heading), args[1] or "") or "" end
  if name == "n" then
    local key = args[1] or ""
    doc.counts[key] = tonumber(args[2]) or args[2] == "-" and (doc.counts[key] or 0) or (doc.counts[key] or 0) + 1
    return tostring(doc.counts[key])
  end
  fail("there is no macro with the name " .. name)
end

local IMAGE = { png = true, jpg = true, jpeg = true, gif = true, svg = true, webp = true, avif = true, bmp = true }

function M.is_image(name) return IMAGE[(name:match("%.([%w]+)$") or ""):lower()] == true end

local function note_number(doc, node, inner)
  local key = node.label or node
  if not doc.note_numbers[key] then
    doc.notes[#doc.notes + 1] = { label = node.label, text = node.inner_first and inner or nil, node = node.label
      and doc.definitions[node.label] }
    doc.note_numbers[key] = #doc.notes
    return #doc.notes, true
  end
  local note = doc.notes[doc.note_numbers[key]]
  note.text = note.text or node.inner_first and inner or nil
  return doc.note_numbers[key], false
end

local function full_path(doc, name)
  if name:find("^~") then return vim.fs.normalize(name, { expand_env = false }) end
  if name:find("^/") then return (name:gsub("^/+", "/")) end
  return vim.fs.normalize(vim.fs.joinpath(vim.fs.dirname(doc.path), name), { expand_env = false })
end

function M.local_name(doc, name)
  if name:find("^[/~]") then return full_path(doc, name) end
  if doc.folder and doc.folder ~= vim.fs.dirname(doc.path) then name = relative(full_path(doc, name), doc.folder .. "/x") end
  return name:find("^%a[%w+.-]*:") and "./" .. name or name
end

local function unread(doc)
  if doc.unread == nil then doc.unread = index.unread() or false end
  return doc.unread
end

function M.link_target(doc, link, back)
  local kind = link.type
  local function place(found)
    if not found then return nil end
    if found.heading and found.heading.row == found.row then return doc.anchors[found.heading] and "#" .. doc.anchors[found.heading],
      address.title(found.heading) end
    local label = links.plain(link.path)
    local id = place_id(doc, label)
    if doc.absent[id] then return nil end
    doc.linked[id] = true
    return "#" .. id, label
  end
  local function other_file(path, find)
    local entry = index.get(path)
    local late = find and not entry and index.is_listed(path) and unread(doc)
    entry = entry or index.get(path)
    if late and not entry then
      doc.problems[#doc.problems + 1] = ("the link %s may lead to the wrong place: %s"):format(link.raw, late)
    end
    local hit = entry and find and find(entry.outline)
    local folder = doc.folder_of and doc.folder_of(path) or vim.fs.dirname(path)
    local name = vim.fs.joinpath(folder, vim.fs.basename(path):gsub("%.org$", "") .. "." .. back.extension)
    return relative(name, (doc.folder or vim.fs.dirname(doc.path)) .. "/x"), hit and hit.heading and entry, hit
  end
  if kind == "custom-id" or kind == "heading" or kind == "fuzzy" then
    local target = links.destination(link)
    return place(links.find(doc.outline, target.search))
  end
  if kind == "coderef" then
    local name = link.path:gsub("^%(", ""):gsub("%)$", "")
    local found = doc.code_lines and doc.code_lines[name]
    if found then doc.linked[found.id] = true end
    return found and back.has_code_lines and not doc.absent[found.id] and "#" .. found.id or nil, found and found.shown or name
  end
  if kind == "id" then
    local target = links.destination(link)
    if not doc.by_id then
      doc.by_id = {}
      for _, heading in ipairs(doc.outline.headings) do
        local own = parse.property(parse.properties(doc.outline, heading), "ID")
        if own then doc.by_id[own] = doc.by_id[own] or heading end
      end
    end
    local own = doc.by_id[target.id]
    if own then return place({ heading = own, row = own.row }) end
    local hit = index.find_id(target.id)
    if #hit == 0 and not unread(doc) then hit = index.find_id(target.id) end
    hit = hit and (hit.path and hit or hit[1])
    local entry = hit and index.get(hit.path)
    if not entry then return nil end
    local file = other_file(hit.path)
    return hit.heading and file .. "#" .. M.anchor(entry.outline, hit.heading) or file, hit.heading and address.title(hit.heading) or nil
  end
  if kind == "file" or kind:find("^file%+") then
    local target = links.destination(link)
    if not target.file then return place(links.find(doc.outline, target.search or "")) end
    if not target.file:find("%.org$") then return M.local_name(doc, target.file) end
    local search, path = target.search, full_path(doc, target.file)
    local name, entry, hit = other_file(path, search and function(outline) return links.find(outline, search) end)
    if target.file:find("^[/~]") then name = path:gsub("%.org$", "." .. back.extension) end
    if entry then name = name .. "#" .. M.anchor(entry.outline, hit.heading)
    elseif search and search:sub(1, 1) == "#" then name = name .. search:gsub("%s+", "-")
    elseif search and search:sub(1, 1) == "*" then name = name .. "#" .. slug(search:sub(2)) end
    return name:find("^%a[%w+.-]*:") and "./" .. name or name
  end
  if kind == "http" or kind == "https" or kind == "ftp" or kind == "mailto" or kind == "news" or kind == "doi" then
    return kind == "doi" and "https://doi.org/" .. link.path or kind .. ":" .. link.path
  end
  local custom = config.options().link_types[kind]
  if custom and custom.url then return links.filled(custom.url, link.path) end
  return nil
end

local DASHES = { ["---"] = "—", ["--"] = "–", ["..."] = "…" }

local function dressed(text, options, before)
  if options["-"] then
    text = text:gsub("%-%-%-?%f[^%-]", DASHES):gsub("%.%.%.", DASHES):gsub("\\%-", "\194\173")
  end
  if options["'"] then
    text = ((before or " ") .. text):gsub('([%s(%[])"', "%1“"):gsub('"', "”"):gsub("([%s(%[])'", "%1‘"):gsub("'",
      "’"):sub(#(before or " ") + 1)
  end
  return text
end

local EMPHASIS = { bold = true, italic = true, underline = true, strike = true }
local Writer = {}
Writer.__index = Writer

local function hides_results(node)
  local shows = source.arguments(node.headers or "").exports
  return shows == "none" or shows == "code"
end

function Writer:inline(text, context, depth)
  depth = depth or 0
  if depth > DEEPEST then fail("the macros use each other more than " .. DEEPEST .. " times") end
  local back, options = self.back, self.doc.options
  local function plain(piece, before)
    piece = dressed(piece, options, before)
    return back.text(piece, options["\\n"])
  end
  local function run(nodes, first, last)
    local out, at, hidden = {}, first, nil
    for _, node in ipairs(nodes) do
      if node.first >= at then
        if node.first > at then
          self.ends_with_note = false
          out[#out + 1] = plain(text:sub(at + 1, node.first), at > first and text:sub(at, at) or nil)
        end
        local function inner() return run(node.children or {}, node.inner_first, node.inner_last) end
        local follows = hidden and node.type == "macro" and node.name:lower() == "results"
          and text:sub(hidden + 1, node.first):find("^[ \t]*$")
        hidden = node.type == "source" and hides_results(node) and node.last or nil
        if not follows then
          if not (EMPHASIS[node.type] or node.type == "footnote") then self.ends_with_note = false end
          out[#out + 1] = self:object(node, inner, text, depth, plain)
        end
        at = node.last
      end
    end
    if last > at then
      self.ends_with_note = false
      out[#out + 1] = plain(text:sub(at + 1, last), at > first and text:sub(at, at) or nil)
    end
    return table.concat(out)
  end
  if depth == 0 then self.ends_with_note = false end
  return run(inline.parse(text, context), 0, #text)
end

function Writer:object(node, inner, text, depth, plain)
  local back, doc, options, kind = self.back, self.doc, self.doc.options, node.type
  local raw = text:sub(node.first + 1, node.last)
  if EMPHASIS[kind] then return options["*"] and back.emphasis(kind, inner()) or plain(raw) end
  if kind == "verbatim" or kind == "code" then return back.verbatim(text:sub(node.inner_first + 1, node.inner_last)) end
  if kind == "entity" then return options.e and back.entity(node) or plain(raw) end
  if kind == "subscript" or kind == "superscript" then
    if not options["^"] or options["^"] == "{}" and not node.braces then return plain(raw) end
    return back.script(kind == "superscript", inner())
  end
  if kind == "latex" then return options.tex and back.math(raw, raw:find("^%$%$") ~= nil or raw:find("^\\%[") ~= nil) or plain(raw) end
  if kind == "break" then return back.line_break() end
  if kind == "snippet" then return back.names[node.backend] and (back.raw_words and back.raw_words(node.value) or node.value) or "" end
  if kind == "macro" then     local body = macro_text(doc, node, self.heading)
    doc.macro_count, doc.macro_bytes = doc.macro_count + 1, doc.macro_bytes + #body
    if doc.macro_count > MOST_MACROS or doc.macro_bytes > MOST_BYTES then fail("the macros give too much text") end
    return self:inline(body, nil, depth + 1)
  end
  if kind == "source" then
    local arguments = source.arguments(node.headers or "")
    return (arguments.exports == "code" or arguments.exports == "both") and back.verbatim(node.value) or ""
  end
  if kind == "call" then return "" end
  if kind == "cookie" then return options.stat and plain(raw) or "" end
  if kind == "timestamp" then return options["<"] and back.date(dressed(raw, { ["-"] = true })) or "" end
  if kind == "target" or kind == "radio" then
    local shown = kind == "radio" and inner() or ""
    if self.bare then return shown end
    local id = place_id(doc, node.name)
    doc.placed[id] = true
    return back.target(id, shown)
  end
  if kind == "citation" then
    local rest, out = raw:match("^%[cite[^:]*:(.*)%]$"), { (plain("[")) }
    for _, key in ipairs(node.keys) do
      local first, last = rest:find("@" .. key, 1, true)
      out[#out + 1] = self:inline(rest:sub(1, first - 1), "cell", depth + 1) .. plain(key)
      rest = rest:sub(last + 1)
    end
    return table.concat(out) .. self:inline(rest, "cell", depth + 1) .. plain("]")
  end
  if kind == "footnote" then
    if not options.f or self.bare then return "" end
    local follows = self.ends_with_note
    local number, is_first = note_number(doc, node, node.inner_first and vim.trim(inner()) or nil)
    self.ends_with_note = true
    return back.note(number, is_first, follows)
  end
  if kind == "link" then
    local link = links.expanded({ type = node.link_type, path = node.path, raw = node.raw_link, format = node.format }, doc.settings)
    local target, title = M.link_target(doc, link, back)
    local described = node.inner_first ~= nil
    if target and not described and target:sub(1, 1) ~= "#" and M.is_image(target) and link.type ~= "mailto" then
      self.has_image = true
      return back.image(target, self.attributes, self.caption)
    end
    local shown = described and inner() or back.text(title or target or node.raw_link)
    if self.bare then return shown end
    local picture = described and text:sub(node.inner_first + 1, node.inner_last):match("^file:(%S+)$")
    if picture and M.is_image(picture) then
      self.has_image = true
      shown = back.image(M.local_name(doc, picture), self.attributes, self.caption)
    end
    if not target then
      if link.type == "fuzzy" or link.type == "heading" or link.type == "custom-id" or link.type == "id" then
        doc.problems[#doc.problems + 1] = "the link " .. node.raw_link .. (link.type == "id" and unread(doc)
          and " was not found: " .. unread(doc) or " leads nowhere")
      end
      return shown
    end
    return back.link(target, shown, described)
  end
  return plain(raw)
end

local function text_of(lines, first, last, owner)
  local out = vim.list_slice(lines, first + 1, last)
  if owner and owner.row == first then
    out[1] = owner.type == "item" and out[1]:sub(owner.content + 1) or out[1]:gsub("^%[fn:[^%]]+%][ \t]*", "")
  end
  for at, line in ipairs(out) do out[at] = line:gsub("^[ \t]+", "") end
  return (table.concat(out, "\n"):gsub("[ \t]+$", ""))
end

function Writer:add_problem(problem)
  if not vim.list_contains(self.doc.problems, problem) then table.insert(self.doc.problems, problem) end
end

function Writer:check_settings(kind, attributes, name)
  if not self.back.has_effect then return end
  for setting, value in vim.spairs(attributes) do
    if not self.back.has_effect(kind, setting, tostring(value), name) then
      self:add_problem(("the setting :%s %s has no effect on this kind of element: %s"):format(setting, value, kind))
    end
  end
end

function Writer:affiliated(node)
  local lines, out = self.doc.lines, { attributes = {} }
  for row = node.affiliated_row or node.row, node.row - 1 do
    local key, value = lines[row + 1]:match("^[ \t]*#%+([%w_]+)[^:]*:[ \t]*(.-)[ \t]*$")
    key = key and key:upper()
    if key == "CAPTION" then out.caption = (out.caption and out.caption .. " " or "") .. value end
    if key == "NAME" then out.name, out.id = value, value ~= "" and place_id(self.doc, value) or nil end
    if key == "RESULTS" then out.results, out.of = true, value:lower() end
    if key and self.back.names[(key:match("^ATTR_(.+)$") or ""):lower()] then
      for name, text in pairs(source.arguments(value)) do out.attributes[name] = type(text) == "table" and text[1] or text end
    end
  end
  return out
end

function Writer:list(node, extra, alternate)
  local items = {}
  for _, item in ipairs(node.children) do
    local tag = item.columns.tag and self.doc.lines[item.row + 1]:sub(item.columns.tag[1] + 1, item.columns.tag[2])
    local paragraphs = vim.tbl_filter(function(child) return child.type == "paragraph" end, item.children)
    item.loose = #paragraphs > 1
    items[#items + 1] = { text = self:elements(item.children, item), tag = tag and self:inline(tag, "title"), box = item.checkbox,
      counter = item.counter }
  end
  local tagged = #items > 0 and vim.iter(items):all(function(item) return item.tag ~= nil end)
  local kind = tagged and "tagged" or node.ordered and "ordered" or "plain"
  return self.back.list(kind, items, extra, alternate)
end

local MARKS = { [""] = true, ["#"] = true, ["*"] = true, ["/"] = "row", ["!"] = "row", ["$"] = "row", ["^"] = "row", ["_"] = "row" }

local function first_text(row) return vim.trim(row.cells[1] and row.cells[1].text or "") end

local function groups_columns(row)
  return not row.rule and first_text(row) == "/" and vim.iter(vim.list_slice(row.cells, 2)):all(function(cell)
    local text = vim.trim(cell.text or "")
    return text == "" or text == ">" or text:find("^<[lrc]?%d*>?$") ~= nil
  end)
end

local function marking_column(model)
  local found = false
  for _, row in ipairs(model.rows) do
    local text = not row.rule and vim.trim(row.cells[1] and row.cells[1].text or "") or ""
    if not MARKS[text] and not row.cookies or text == "/" and not groups_columns(row) then return false end
    found = found or text ~= "" and not row.cookies
  end
  return found
end

function Writer:table(node, extra)
  local model = tables.read(vim.list_slice(self.doc.lines, node.row + 1, node.end_row))
  local has_marks = model.columns > 1
  if has_marks and marking_column(model) then
    model.rows = vim.tbl_filter(function(row)
      return row.rule or MARKS[vim.trim(row.cells[1] and row.cells[1].text or "")] ~= "row"
    end, model.rows)
    for _, row in ipairs(model.rows) do if row.cells then row.cells = vim.list_slice(row.cells, 2) end end
    model.sides, model.columns = vim.list_slice(model.sides, 2), model.columns - 1
  end
  model.rows = vim.tbl_filter(function(row) return not has_marks or not groups_columns(row) end, model.rows)
  local head, rows, group = tables.header_rows(model), {}, 1
  for at, row in ipairs(model.rows) do
    if row.rule then
      group = group + 1
    elseif not row.cookies then
      local cells = {}
      for column = 1, model.columns do cells[column] = self:inline(row.cells[column] and row.cells[column].text or "", "cell") end
      rows[#rows + 1] = { cells = cells, head = at <= head, group = group }
    end
  end
  return self.back.table(rows, model.sides, extra)
end

local function code_id(name) return "code-" .. name:gsub("[^%w_-]", "-") end

local function code_lines(block)
  local before, after = (block.switches:match('%-l[ \t]+"([^"]*%%s[^"]*)"') or "(ref:%s)"):match("^(.-)%%s(.*)$")
  local pattern = "[ \t]*" .. vim.pesc(before) .. "([%w_ -]+)" .. vim.pesc(after) .. "[ \t]*$"
  local removed = block.switches:find("%f[^%s%z]%-r%f[%s%z]") ~= nil
  local out, marks = {}, {}
  for at, line in ipairs(block.lines) do
    local name = line:match(pattern)
    marks[at] = name
    out[at] = name and line:gsub(pattern, removed and "" or " (" .. name:gsub("%%", "%%%%") .. ")") or line
  end
  return out, marks, removed
end

function Writer:find_code_lines()
  local doc = self.doc
  self.blocks, self.hidden_names, doc.code_lines = {}, {}, {}
  local last = 0
  for _, block in ipairs(source.blocks(doc.outline, doc.settings)) do
    self.blocks[block.row] = block
    local shows = (block.headers.exports or "code"):match("^%S+")
    if block.name and (shows == "code" or shows == "none") then self.hidden_names[block.name:lower()] = true end
    local how, number = block.switches:match("([-+])n[ \t]*(%d*)")
    local first = how and (how == "+" and last + (tonumber(number) or 1) or tonumber(number) or 1)
    if first then last = first + #block.lines - 1 end
    local _, marks, by_number = code_lines(block)
    for at, name in pairs(marks) do
      doc.code_lines[name] = doc.code_lines[name] or { id = code_id(name), shown = by_number and first and tostring(first + at - 1)
        or name }
    end
  end
end

local function literal_body(lines, node) return (source.body(vim.list_slice(lines, node.row + 2, node.end_row - 1))) end

function Writer:element(node, owner, alternate)
  local back, doc, options, kind = self.back, self.doc, self.doc.options, node.type
  local lines = doc.lines
  if kind == "planning" then
    return options.p and back.paragraph(back.date(dressed(vim.trim(lines[node.row + 1]), { ["-"] = true })), {}) or nil
  end
  if kind == "properties" then
    return options.prop and back.example(vim.list_slice(lines, node.row + 2, node.end_row - 1), {}) or nil
  end
  if kind == "comment" or kind == "footnote" or kind == "diary" or kind == "call" or kind == "comment-block" then return nil end
  if kind == "clock" then return options.c and back.paragraph(back.date(vim.trim(lines[node.row + 1])), {}) or nil end
  if kind == "keyword" then
    local key, value = lines[node.row + 1]:match("^[ \t]*#%+([^%s:]+):[ \t]*(.-)[ \t]*$")
    key = key and key:lower()
    if key and back.names[key] then return back.raw and back.raw({ value }) or value end
    if key == "toc" and value:find("^headlines") then
      return back.toc(self:contents(tonumber(value:match("%d+")), value:find("%f[%w]local%f[%W]") and self.part),
        names.of("contents", doc.language), { depth = tonumber(value:match("%d+")),
        part = value:find("%f[%w]local%f[%W]") and self.part or nil })
    end
    if key == "toc" and value ~= "" then self:add_problem(("#+toc: %s has no effect"):format(value)) end
    return nil
  end
  local extra = self:affiliated(node)
  extra.caption = extra.caption and self:inline(extra.caption, "title")
  if kind ~= "paragraph" then self:check_settings(node.name or kind, extra.attributes, node.name) end
  if kind == "paragraph" then
    local text = text_of(lines, node.row, node.end_row, owner)
    if text == "" then return nil end
    local first = inline.parse(text)[1]
    local is_link = first and first.type == "link" and first.first == 0
    local picture = is_link and first.inner_first and text:sub(first.inner_first + 1, first.inner_last):match("^file:(%S+)$")
    local is_image = is_link and M.is_image(picture or not first.inner_first and first.path or "")
    local rest = is_image and vim.trim(text:sub(first.last + 1)) or ""
    local is_figure = is_image and (rest == "" and not picture or extra.caption or extra.id)
    self.attributes, self.caption, self.has_image = extra.attributes, extra.caption, false
    local made = self:inline(is_figure and text:sub(1, first.last) or text)
    self:check_settings(self.has_image and "image" or kind, extra.attributes)
    self.attributes, self.caption = nil, nil
    if not is_figure then return back.paragraph(made, extra, owner) end
    made = back.figure(made, extra)
    return rest == "" and made or made .. back.between .. back.paragraph(self:inline(rest), { attributes = {} }, owner)
  end
  if kind == "list" then return self:list(node, extra, alternate) end
  if kind == "table" then return options["|"] and self:table(node, extra) or nil end
  if kind == "rule" then return back.rule() end
  if kind == "fixed" then
    local out = {}
    for row = node.row, node.end_row - 1 do out[#out + 1] = lines[row + 1]:gsub("^[ \t]*: ?", "") end
    return back.example(out, extra)
  end
  if kind == "src" then
    if self.exports[node] == "results" or self.exports[node] == "none" then return nil end
    local language = lines[node.row + 1]:match("^[ \t]*#%+%S+[ \t]+([^%s:]%S*)")
    local how, numbered = lines[node.row + 1]:match("^[^:]*[ \t]([-+])n[ \t]*(%d*)")
    local block = self.blocks[node.row]
    local text, marks = literal_body(lines, node), nil
    if block then text, marks = code_lines(block) end
    for at, name in pairs(marks or {}) do
      marks[at] = code_id(name)
      doc.placed[marks[at]] = true
    end
    local first = how and (how == "+" and (self.last_number or 0) + (tonumber(numbered) or 1) or tonumber(numbered) or 1)
    if first then self.last_number = first + #text - 1 end
    if first and not back.has_code_lines then self:add_problem("the setting -n has no effect: only html exports number the lines of code") end
    return back.code(language, text, extra, first, marks)
  end
  if kind == "example" then return back.example(literal_body(lines, node), extra) end
  if kind == "export" then
    local wanted, body = lines[node.row + 1]:match("^[ \t]*#%+%S+[ \t]+(%S+)") or "", literal_body(lines, node)
    return back.names[wanted:lower()] and (back.raw and back.raw(body) or table.concat(body, "\n")) or nil
  end
  if kind == "latex" then return options.tex and back.math_block(vim.list_slice(lines, node.row + 1, node.end_row), extra) or nil end
  if kind == "verse" then
    local out = {}
    for _, line in ipairs(literal_body(lines, node)) do out[#out + 1] = back.verse_line(#line:match("^[ \t]*"),
      self:inline(vim.trim(line))) end
    return back.verse(out, extra)
  end
  if kind == "drawer" then
    if not named_in(options.d, node.name or "") or (node.name or ""):upper() == config.options().log_drawer:upper() then return nil end
    return self:elements(node.children)
  end
  if kind == "dynamic" then return self:elements(node.children) end
  if kind == "quote" then return back.quote(self:elements(node.children), extra) end
  if kind == "center" then return back.center(self:elements(node.children), extra) end
  if node.children then
    local title = (node.name or kind):lower()
    extra.title = title ~= "minipage" and names.of(title, doc.language)
    return back.special(node.name or kind, self:elements(node.children), extra)
  end
  doc.problems[#doc.problems + 1] = "nothing writes the element " .. kind
  return nil
end

function Writer:note_exports(nodes)
  local before
  for _, node in ipairs(nodes) do
    local extra = node.affiliated_row and self:affiliated(node)
    if extra and extra.results and extra.of ~= "" and self.hidden_names[extra.of] then self.dropped[node] = true end
    if extra and extra.results and before
      and (self.exports[before] == "code" or self.exports[before] == "none") then self.dropped[node] = true end
    if node.type == "src" then
      local block = self.blocks[node.row]
      self.exports[node] = block and (block.headers.exports or "code"):match("^%S+") or "code"
      before = node
    elseif not (extra and extra.results) then
      before = nil
    end
  end
end

function Writer:elements(nodes, owner)
  local out, before, alternate = {}, nil, false
  self:note_exports(nodes or {})
  for _, node in ipairs(nodes or {}) do
    alternate = before == "list" and node.type == "list" and not alternate
    local made = not self.dropped[node] and self:element(node, owner, alternate)
    if made and made ~= "" then before = node.type end
    local id = made and made ~= "" and node.affiliated_row and self:affiliated(node).id
    if id then
      self.doc.placed[id] = true
      if self.back.named then made = self.back.named(id, made) end
    end
    local tight = owner and owner.type == "item" and not owner.loose and node.type == "list"
    if made and made ~= "" then
      if #out > 0 then out[#out + 1] = tight and "\n" or self.back.between end
      out[#out + 1] = made
    end
  end
  return table.concat(out)
end

function Writer:contents(depth, part)
  local deepest, out = depth or type(self.doc.options.toc) == "number" and self.doc.options.toc or self.doc.options.H, {}
  local above = part and part.level or 0
  local function add(sections)
    for _, part in ipairs(sections) do
      if part.level - above <= deepest and not part.unlisted then
        out[#out + 1] = { level = part.level - above, id = part.id, number = part.number, title = part.shown
          or self:bare_text(part, self.doc.counts) }
        add(part.children)
      end
    end
  end
  add(part and part.children or self.doc.sections)
  return out
end

function Writer:heading_text(part)
  self.heading = part.heading
  return self:inline(part.heading.title, "title")
end

function Writer:bare_text(part, counts)
  local now, heading = self.doc.counts, self.heading
  self.doc.counts, self.bare = vim.deepcopy(counts), true
  local text = self:heading_text(part)
  self.doc.counts, self.bare, self.heading = now, nil, heading
  return vim.trim(text)
end

function Writer:section(part)
  local back, options, heading = self.back, self.doc.options, part.heading
  local facts = { number = part.number, unnumbered = part.unnumbered, unlisted = part.unlisted, id = part.id, level = part.level, state = options.todo and heading.state or nil,
    done = heading.done,
    priority = options.pri and heading.priority or nil, tags = options.tags and options.tags ~= "not-in-toc" and heading.tags
      or options.tags and heading.tags or {} }
  part.shown = self:bare_text(part, self.doc.counts)
  facts.title = self:heading_text(part)
  self.part = part
  local body = part.hidden and "" or self:elements(parse.section(self.doc.outline, heading).elements)
  local below = {}
  for _, child in ipairs(part.children) do below[#below + 1] = self:section(child) end
  if part.level > options.H then return back.deep(facts, body, table.concat(below, back.between)) end
  return back.section(facts, body, table.concat(below, back.between))
end

local function each_list(outline, run)
  local function visit(nodes)
    run(nodes)
    for _, node in ipairs(nodes) do if node.children then visit(node.children) end end
  end
  visit(parse.section(outline, nil).elements)
  for _, heading in ipairs(outline.headings) do visit(parse.section(outline, heading).elements) end
end

function M.without_hidden(doc)
  local writer, out = setmetatable({ doc = doc, back = { names = {} }, exports = {}, dropped = {} }, Writer), vim.list_slice(doc.lines)
  writer:find_code_lines()
  each_list(doc.outline, function(nodes)
    writer:note_exports(nodes)
    for _, node in ipairs(nodes) do
      if writer.dropped[node] or writer.exports[node] == "none" or writer.exports[node] == "results" then
        for row = (node.affiliated_row or node.row) + 1, node.end_row do out[row] = out[row]:match("^[ \t]*") .. "#" end
      end
    end
  end)
  return out
end

local function write_once(doc, back)
  local writer = setmetatable({ doc = doc, back = back, exports = {}, dropped = {} }, Writer)
  writer:find_code_lines()
  local function line(text) return text and text ~= "" and writer:inline(text, "title") or nil end
  local options = doc.options
  local title, subtitle = options.title and line(doc.title) or nil, line(doc.subtitle)
  local author, day = options.author and line(doc.author) or nil, options.date and line(doc.date) or nil
  local top = doc.first
  local first = ""
  if not doc.limited then first = writer:elements(parse.section(doc.outline, top).elements) end
  local parts = {}
  for _, part in ipairs(doc.sections) do parts[#parts + 1] = writer:section(part) end
  local notes, at = {}, 1
  while doc.notes[at] do
    local note = doc.notes[at]
    if note.label and not note.text and not note.node then
      doc.problems[#doc.problems + 1] = "the footnote " .. note.label .. " has no text"
    end
    notes[at] = { number = at, text = note.text or note.node and writer:elements(note.node.children, note.node) or "" }
    at = at + 1
  end
  return back.page({ doc = doc, title = title, subtitle = subtitle, plain_title = links.plain(doc.title), author = author, date = day,
    email = options.email
      and doc.email or nil,
    contents = options.toc and #doc.sections > 0 and writer:contents() or nil, first = first, body = table.concat(parts, back.between),
      notes = notes })
end

function M.write(doc, back)
  local text, missing = write_once(doc, back), false
  for id in pairs(doc.linked) do
    if not doc.placed[id] then doc.absent[id], missing = true, true end
  end
  if not missing then return text end
  doc.notes, doc.note_numbers, doc.counts, doc.problems, doc.macro_count, doc.macro_bytes = {}, {}, {}, {}, 0, 0
  return write_once(doc, back)
end

return M
