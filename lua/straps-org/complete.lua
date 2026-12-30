local address = require("straps-org.address")
local config = require("straps-org.config")
local date = require("straps-org.date")
local entities = require("straps-org.entities")
local index = require("straps-org.index")
local limits = require("straps-org.limits")
local links = require("straps-org.links")
local parse = require("straps-org.parse")
local sessions = require("straps-org.sessions")
local source = require("straps-org.source")

local M = { triggers = { "#", "+", ":", "*", "/", "[", "\\", "<", "@", "{" } }
local api, fn = vim.api, vim.fn
local MOST, LONGEST_LINE, KEPT_FOR = 200, 10000, 10000

local KEYWORDS = {
  title = "title of the document", subtitle = "second title", author = "author", email = "email address", date = "date of the document",
  description = "one line about the document", keywords = "words about the document", language = "language of the text",
    options = "what an export writes",
  export_file_name = "file name of an export", select_tags = "tags that an export takes", exclude_tags = "tags that an export leaves out",
  filetags = "tags of every heading", category = "category in the agenda", todo = "states of a task",
    seq_todo = "states of a task, one after the other",
  typ_todo = "states that are kinds of a task", tags = "known tags and their keys", priorities = "highest, lowest and usual priority",
  property = "a property of every heading", archive = "where archived headings go", startup = "how the file starts",
    setupfile = "a file with more settings",
  link = "a short name for an address", columns = "columns of the overview", constants = "constants of table formulas", macro = "a macro",
  include = "text of another file", toc = "table of contents", bibliography = "a bibliography", name = "name of the element below",
    caption = "caption of the element below",
  header = "arguments of the block below", results = "results of a block", attr_html = "attributes in HTML",
    attr_latex = "attributes in LaTeX", plot = "how the table is drawn",
  tblfm = "formulas of the table above", call = "runs a named block", html = "a line of HTML", latex = "a line of LaTeX",
}
local BLOCKS = { src = "source code", example = "text as it is", quote = "a quotation", verse = "lines as they are",
  center = "centered text", comment = "text for the writer only",
  export = "text for one export format", note = "a note", warning = "a warning", tip = "a tip" }
local HEADERS = {
  tangle = { "yes", "no" }, noweb = { "yes", "no", "tangle", "strip-export", "no-export", "strip-tangle", "eval" },
    exports = { "code", "results", "both", "none" }, ["noweb-ref"] = {},
  ["noweb-sep"] = {}, padline = { "yes", "no" }, shebang = {}, mkdirp = { "yes", "no" }, comments = { "no", "link", "yes", "org", "both",
    "noweb" },
  ["tangle-mode"] = {}, dir = {}, session = { "none" }, var = {}, cache = { "yes", "no" }, eval = { "yes", "no", "query", "never-export",
    "no-export" },
  results = { "output", "value", "table", "list", "verbatim", "raw", "org", "html", "latex", "code", "drawer", "file", "link", "graphics",
    "silent", "none", "replace", "append", "prepend" },
  cmdline = {}, prologue = {}, epilogue = {}, stdin = {}, file = {}, ["file-ext"] = {}, ["file-desc"] = {}, ["file-mode"] = {},
  ["output-dir"] = {}, sep = {}, wrap = {}, colnames = { "yes", "no" }, hlines = { "yes", "no" }, includes = {}, defines = {}, flags = {},
  libs = {}, main = { "no" },
}
local STARTUP = { "overview", "content", "showall", "show2levels", "show3levels", "showeverything", "fold", "nofold", "indent", "noindent",
  "logdone", "lognotedone", "nologdone",
  "logrepeat", "lognoterepeat", "nologrepeat", "logreschedule", "lognotereschedule", "logredeadline", "lognoteredeadline", "logrefile",
    "lognoterefile", "logdrawer", "nologdrawer",
  "logstatesreversed", "inlineimages", "noinlineimages", "align", "noalign", "hidestars", "showstars", "odd", "oddeven", "entitiespretty",
    "entitiesplain" }
local OPTIONS = { toc = "table of contents", num = "numbers of headings", H = "deepest level that is a heading", ["^"] = "a^b and a_b",
  ["-"] = "dashes and dots", ["\\n"] = "keep line ends",
  tags = "tags", todo = "states", pri = "priorities", ["<"] = "dates", e = "entities", f = "footnotes", d = "drawers", c = "clock lines",
    p = "planned dates", prop = "properties",
  stat = "counters", title = "the title", author = "the author", date = "the date", email = "the email address", tasks = "tasks",
    arch = "archived headings", ["|"] = "tables",
  ["*"] = "bold and italic text", tex = "LaTeX", inline = "code in the text" }
local PROPERTIES = { ID = "names this heading for links", CUSTOM_ID = "a short name for links", CATEGORY = "category in the agenda",
  AUTOSTART = "start an agent when SCHEDULED is due", TOOLS = "tools that an agent can use here", MODEL = "model of the agent",
    BUDGET = "most tokens for one agent", DEPENDS = "headings that must be done before", CHECK = "source block that checks the work",
  EFFORT = "planned time", ORDERED = "children are done in order",
  NOBLOCKING = "open children do not block", COOKIE_DATA = "what the counter counts", ARCHIVE = "where this heading is archived",
    LOGGING = "what is logged", LOG_INTO_DRAWER = "drawer of the log",
  CLOCK_INTO_DRAWER = "drawer of the clock", REPEAT_TO_STATE = "state after a repeat", STYLE = "habit",
    COLUMNS = "columns of the overview", EXPORT_FILE_NAME = "file name of an export",
  EXPORT_TITLE = "title of an export", EXPORT_OPTIONS = "options of an export", UNNUMBERED = "no number in an export",
    VISIBILITY = "how it is folded", LOCATION = "place in the calendar",
  ["header-args"] = "arguments of every block below", DIR = "folder of the attachments" }
local VALUES = { AUTOSTART = { "ask", "unattended" }, ORDERED = { "t" }, NOBLOCKING = { "t" }, STYLE = { "habit" },
  COOKIE_DATA = { "todo", "checkbox", "todo recursive", "checkbox recursive" },
  VISIBILITY = { "folded", "children", "content", "all" }, UNNUMBERED = { "t" }, LOGGING = { "nil", "logdone", "lognotedone",
    "logrepeat" } }
local LINK_TYPES = { file = "a file", id = "a heading with an ID", https = "a web page", http = "a web page", mailto = "a mail address",
  doi = "a publication", help = "a help topic of Neovim",
  attachment = "an attached file", straps = "a session" }

local function listed(words, before, after)
  local out = {}
  for name, about in vim.spairs(words) do
    if type(name) == "number" then name, about = about, "" end
    out[#out + 1] = { word = (before or "") .. name .. (after or ""), about = type(about) == "string" and about or "" }
  end
  return out
end

local function counted(found)
  local out = {}
  for name, count in vim.spairs(found) do out[#out + 1] = { word = name, about = count > 1 and count .. " times" or "", count = count } end
  table.sort(out, function(a, b) return a.count > b.count or a.count == b.count and a.word < b.word end)
  return out
end

local function files(base, from)
  local folder = base:match("^(.*/)") or ""
  local whole = folder:sub(1, 1) == "/" and folder or folder:sub(1, 2) == "~/" and vim.fs.normalize(folder, { expand_env = false })
    or vim.fs.joinpath(vim.fs.dirname(from), folder)
  local out = {}
  local hidden = vim.fs.basename(base):sub(1, 1) == "."
  for name, kind in vim.fs.dir(whole) do
    if (hidden or name:sub(1, 1) ~= ".") and not name:find("::", 1, true) then
      out[#out + 1] = { word = folder .. name .. (kind == "directory" and "/" or ""), about = kind == "directory" and "folder" or "file" }
    end
    if #out >= 2000 then break end
  end
  return out
end

local made_lists = setmetatable({}, { __mode = "k" })

local function once_for(outline, name, make)
  made_lists[outline] = made_lists[outline] or {}
  made_lists[outline][name] = made_lists[outline][name] or make()
  return made_lists[outline][name]
end

local function heading_items(outline, before, about)
  local out = {}
  for _, heading in ipairs(outline.headings) do
    local title = address.title(heading)
    if title ~= "" then out[#out + 1] = { word = before .. links.escaped("*" .. title), about = about or "heading",
      label = links.plain(title) } end
  end
  return out
end

local function search_items(outline, before)
  local out = heading_items(outline, before)
  for _, heading in ipairs(outline.headings) do
    local custom = parse.property(parse.properties(outline, heading), "CUSTOM_ID")
    if custom then out[#out + 1] = { word = before .. "#" .. links.escaped(custom), about = links.plain(address.title(heading)) } end
  end
  return out
end

local function own_places(here)
  local out = search_items(here.outline, "")
  local found = links.read(here.outline)
  for _, places in vim.spairs(found.names) do
    local name = here.outline.lines[places[1].row + 1]:match(":[ \t]*(.-)[ \t]*$")
    if name ~= "" then out[#out + 1] = { word = links.escaped(name), about = "named element" } end
  end
  for _, name in ipairs(vim.tbl_keys(found.targets)) do out[#out + 1] = { word = links.escaped(name), about = "target" } end
  vim.list_extend(out, listed(LINK_TYPES, nil, ":"))
  for name, one in vim.spairs(config.options().link_types) do out[#out + 1] = { word = name .. ":", about = one.about
    or "own link type" } end
  for name in vim.spairs(here.settings.link_words) do out[#out + 1] = { word = name .. ":", about = "short name" } end
  return out
end

local function link_items(base, here, own)
  local kind, rest = base:match("^(%a[%w-]*):(.*)$")
  local target, search = (rest or ""):match("^(.-)::(.*)$")
  if kind == "file" and target then
    local path = vim.fs.normalize(target:find("^[~/]") and target or vim.fs.joinpath(vim.fs.dirname(here.path), target),
      { expand_env = false })
    local entry = index.get(path)
    return entry and search and search_items(entry.outline, "file:" .. target .. "::") or {}
  end
  if kind == "file" then
    return vim.tbl_map(function(each) return { word = "file:" .. links.escaped(each.word), about = each.about } end, files(rest, here.path))
  end
  if kind == "id" then
    local out = {}
    for _, entry in ipairs(index.entries()) do
      for _, heading in ipairs(entry.outline.headings) do
        local id = parse.property(parse.properties(entry.outline, heading), "ID")
        if id then out[#out + 1] = { word = "id:" .. id, about = vim.fs.basename(entry.path),
          label = links.plain(address.title(heading)) } end
      end
    end
    return out
  end
  if kind then return {} end
  local first = base:sub(1, 1)
  if first == "*" then return heading_items(here.outline, "") end
  if first == "#" then return vim.tbl_filter(function(each) return each.word:sub(1, 1) == "#" end, search_items(here.outline, "")) end
  local out = own and vim.list_slice(own) or own_places(here)
  for _, entry in ipairs(#base >= 2 and index.entries() or {}) do
    local name = vim.fs.basename(entry.path)
    if entry.path ~= here.path then
      vim.list_extend(out, once_for(entry.outline, "far", function()
        local items = {}
        for _, heading in ipairs(entry.outline.headings) do
          if heading.title ~= "" then
            items[#items + 1] = { word = "", about = name, label = links.plain(address.title(heading)), entry = entry, heading = heading }
          end
        end
        return items
      end))
    end
  end
  return out
end

local function all_tags(here)
  local found = {}
  for _, tag in ipairs(here.settings.tags or {}) do found[tag.name] = (found[tag.name] or 0) + 1 end
  local function visit(outline)
    for _, heading in ipairs(outline.headings) do for _, tag in ipairs(heading.tags) do found[tag] = (found[tag] or 0) + 1 end end
  end
  visit(here.outline)
  for _, entry in ipairs(index.entries()) do if entry.path ~= here.path then visit(entry.outline) end end
  return counted(found)
end

local function tags_with_end(here)
  return vim.tbl_map(function(each) return { word = each.word .. ":", about = each.about } end, all_tags(here))
end

local function each_property(here, visit)
  local outlines = { here.outline }
  for _, entry in ipairs(index.entries()) do if entry.path ~= here.path then outlines[#outlines + 1] = entry.outline end end
  for _, outline in ipairs(outlines) do
    for _, heading in ipairs(outline.headings) do for _, each in ipairs(parse.properties(outline, heading).properties) do visit(each.name,
      each.value) end end
  end
end

local function property_counts(outline)
  return once_for(outline, "properties", function()
    local found = {}
    for _, heading in ipairs(outline.headings) do
      for _, each in ipairs(parse.properties(outline, heading).properties) do found[each.name] = (found[each.name] or 0) + 1 end
    end
    return found
  end)
end

local function names_at(outline, row)
  local heading = parse.at(outline, row)
  for _, each in ipairs(heading and parse.properties(outline, heading).properties or {}) do
    if each.row == row then return { [each.name] = 1 } end
  end
  return {}
end

local function property_names(here, row)
  local found, typed = {}, names_at(here.outline, row)
  local function count(outline, without)
    for name, uses in pairs(property_counts(outline)) do
      uses = uses - (without[name] or 0)
      if uses > 0 and not PROPERTIES[name:upper():gsub("%+$", "")] and not PROPERTIES[name] then found[name] = (found[name] or 0) + uses end
    end
  end
  count(here.outline, typed)
  for _, entry in ipairs(index.entries()) do if entry.path ~= here.path then count(entry.outline, {}) end end
  local out = listed(PROPERTIES, ":", ": ")
  for _, each in ipairs(counted(found)) do out[#out + 1] = { word = ":" .. each.word .. ": ", about = each.about } end
  out[#out + 1] = { word = ":END:", about = "end of the drawer" }
  return out
end

local function column_names(here)
  local found, out = {}, {}
  for name in vim.spairs(require("straps-org.columns").SPECIAL) do out[#out + 1] = { word = name, about = "part of a heading" } end
  each_property(here, function(name) found[name] = (found[name] or 0) + 1 end)
  if not found.Effort then out[#out + 1] = { word = "Effort", about = "planned time" } end
  return vim.list_extend(counted(found), out)
end

local WORD_LISTS = { TOOLS = true, DEPENDS = true }

function M.is_list(name) return WORD_LISTS[name:upper():gsub("%+$", "")] == true end

local function tool_words()
  if not sessions.tool_category("org_read") then return {} end
  local out = {}
  local without_lua = limits.lua_problem({ tools = { lua = true } }) ~= nil
  local function add(word, category, about)
    if category ~= "define" and not (category == "lua" and without_lua) then out[#out + 1] = { word = word, about = about } end
  end
  for _, kind in ipairs(sessions.categories()) do add(kind, kind, "kind of tools") end
  for _, tool in ipairs(sessions.tool_names()) do add(tool.name, tool.category, tool.category) end
  return out
end

local OWN_VALUES = {
  TOOLS = tool_words,
  MODEL = function() return listed(config.options().agents.models) end,
  DEPENDS = function(here)
    local out = { { word = "previous", about = "the task before this one" }, { word = "user", about = "your yes" } }
    for _, heading in ipairs(here.outline.headings) do
      local id = parse.property(parse.properties(here.outline, heading), "ID")
      if id then out[#out + 1] = { word = id, about = links.plain(address.title(heading)) } end
    end
    return out
  end,
  CHECK = function(here)
    local out = {}
    for _, block in ipairs(source.blocks(here.outline, here.settings)) do
      if block.name then out[#out + 1] = { word = block.name, about = "source block" } end
    end
    return out
  end,
}

local function property_values(here, name)
  local upper, found = name:upper(), {}
  if OWN_VALUES[upper] then return OWN_VALUES[upper](here) end
  each_property(here, function(each, value)
    each = each:upper()
    if each == upper .. "_ALL" then for word in value:gmatch("%S+") do found[word:gsub('^"(.*)"$', "%1")] = 1 end end
    if each == upper and value ~= "" and #value < 80 and upper ~= "ID" and upper ~= "CUSTOM_ID" then found[value] = (found[value]
      or 0) + 1 end
  end)
  for word in ((here.settings.properties or {})[upper .. "_ALL"] or ""):gmatch("%S+") do found[word] = 1 end
  for _, word in ipairs(VALUES[upper] or {}) do found[word] = found[word] or 1 end
  if upper == "REPEAT_TO_STATE" then for state in pairs(here.settings.states) do found[state] = 1 end end
  return counted(found)
end

function M.values(here, name) return property_values(here, (name:gsub("%+$", ""))) end

function M.names(here)
  local out = vim.tbl_keys(PROPERTIES)
  for name in pairs(property_counts(here.outline)) do
    if not PROPERTIES[name] and not PROPERTIES[name:upper()] and not name:find("%+$") then out[#out + 1] = name end
  end
  table.sort(out)
  return out
end

local function languages(here)
  local found = {}
  for name in pairs(config.options().source.languages) do found[name] = 1 end
  for _, name in ipairs({ "bash", "c", "cpp", "css", "emacs-lisp", "go", "haskell", "html", "java", "javascript", "json", "lua", "nix",
    "python", "ruby", "rust", "sh", "sql", "typescript", "vim", "yaml" }) do
    found[name] = 1
  end
  for _, block in ipairs(source.blocks(here.outline,
    here.settings)) do if block.language then found[block.language] = (found[block.language] or 0) + 1 end end
  return counted(found)
end

local function innermost(outline, row)
  local found
  local function visit(nodes)
    for _, node in ipairs(nodes or {}) do
      if row >= node.row and row < node.end_row then
        found = node
        visit(node.children)
      end
    end
  end
  visit(parse.section(outline, parse.at(outline, row)).elements)
  return found
end

local LITERAL = { src = true, example = true, export = true, comment = true, latex = true, fixed = true }

local function open_block(lines, row)
  for at = row, math.max(1, row - 500), -1 do
    local line = lines[at]
    if line:find("^%*+ ") then return nil end
    local kind, name = line:match("^%s*#%+([BbEe][EeNn][GgDd][Ii]?[Nn]?)_(%S+)")
    if kind then return kind:lower() == "begin" and name or nil end
  end
end

local function in_properties(lines, row)
  for at = row, 1, -1 do
    if lines[at]:upper():find("^%s*:PROPERTIES:%s*$") then return true end
    if lines[at]:upper():find("^%s*:END:%s*$") then return false end
    if not lines[at]:find("^%s*:%S+:") then return false end
  end
  return false
end

local function dates(base)
  local now, out = os.date("*t"), {}
  local today = date.day_number(now.year, now.month, now.day)
  local open, close = base:sub(1, 1), base:sub(1, 1) == "<" and ">" or "]"
  local function add(label, day)
    local year, month, number = date.from_day_number(day)
    local text = date.format({ active = open == "<", year = year, month = month, day = number })
    out[#out + 1] = { word = open .. text:sub(2, -2) .. close, about = label, label = label }
  end
  add("today", today)
  add("tomorrow", today + 1)
  for ahead = 2, 7 do add(os.date("!%A", (today + ahead) * 86400):lower(), today + ahead) end
  add("in two weeks", today + 14)
  return out
end

local function rest_of_date(before)
  return function(after)
    local open = before:sub(1, 1)
    local rest = after:match(open == "<" and "^[^<>%[%]]*>" or "^[^<>%[%]]*%]")
    if not rest then return "" end
    return (#rest == 1 or (before .. rest):find("^.%d%d%d%d%-%d%d%-%d%d%f[^%d]")) and rest or ""
  end
end

local function after_weekday(text)
  local weekday = text:match("^[^%s%d]+")
  if not weekday then return text end
  local sign = text:find("^%d", #weekday + 1) and (weekday:match("%.%+$") or weekday:match("[+-]+$")) or ""
  return text:sub(#weekday - #sign + 1)
end

local function rest_if(base, accept, pattern)
  return function(after)
    local rest = after:match(pattern)
    return rest and rest:find("%S") and accept(base .. vim.trim(rest)) and rest or ""
  end
end

local function is_one_of(items)
  local words = {}
  for _, item in ipairs(items) do words[vim.trim(item.word)] = true end
  return function(text) return words[text] == true end
end

local function is_property_of(items)
  return function(text)
    local wanted = text:upper():gsub("%+:$", ":")
    for _, item in ipairs(items) do if vim.trim(item.word):upper():gsub("%+:$", ":") == wanted then return true end end
    return false
  end
end

local function rest_of_tag(base)
  return function(after)
    return base ~= "" and after:find("^[%w_@#%%:\128-\255]*:[ \t]*$") and after:match("^[%w_@#%%\128-\255]*:") or ""
  end
end

local function rest_of_link(after, is_heading)
  local at, stop = 1, nil
  while at <= #after do
    local char = after:sub(at, at)
    if char == "\\" and after:find("^[%[%]\\]", at + 1) then
      at = at + 2
    elseif char == "[" then
      return ""
    elseif char == "]" then
      return after:find("^%][%]%[]", at) and after:sub(1, (stop or at) - 1) or ""
    else
      if not is_heading and not stop and after:sub(at, at + 1) == "::" then stop = at end
      at = at + 1
    end
  end
  return ""
end

local function at(from, items, base, following, kind)
  return { start = from, items = items, base = base, following = following, kind = kind or "" }
end

local function link_kind(base)
  local kind, rest = base:match("^(%a[%w-]*):(.*)$")
  if kind then return kind .. ":" .. (rest:match("^(.-::)") or kind == "file" and rest:match("^(.*/)") or "") end
  return base:match("^[*#]") or #base >= 2 and "all" or "own"
end

function M.context(here, line, row, col)
  local before = line:sub(1, col)
  local function match(pattern)
    local from, base = before:match(pattern)
    return from and from - 1, base
  end
  local element = innermost(here.outline, row)
  local inside = element and LITERAL[element.type] and row > element.row and row < element.end_row - 1
  local from, base = match("<<()([^<>]*)$")
  if inside then
    if element.type ~= "src" or not from then return nil end
    return at(from, function()
      local names = {}
      for _, block in ipairs(source.blocks(here.outline, here.settings)) do
        local name = block.name or block.headers["noweb-ref"]
        if name then names[name] = 1 end
      end
      return counted(names)
    end, base)
  end
  from, base = match("^%s*#%+[Tt][Bb][Ll][Ff][Mm]:.-()(%a[%w_]*)$")
  if from and not before:find("^[$@%w_]", from) then
    return at(from, function() return listed(require("straps-org.calculate").names, "", "(") end, base, function(after)
      return after:match("^[%w_]*%(") or ""
    end)
  end
  local is_definition = before:find("^%s*#%+[Cc][Oo][Ll][Uu][Mm][Nn][Ss]:") or before:find("^%s*:[Cc][Oo][Ll][Uu][Mm][Nn][Ss]:%s")
  if is_definition then
    from, base = match("%%%d*()([%w_-]*)$")
    return from and at(from, function() return column_names(here) end, base, base ~= "" and "^[%w_-]*" or nil) or nil
  end
  from, base = match("%[%[()([^%[%]]*)$")
  if from then
    return at(from, function(own) return link_items(base, here, own) end, base, function(after)
      local has_file = base:find("^%a[%w+-]*:") or base:find("^[./~]")
      return rest_of_link(after, not has_file or base:find("::", 1, true) ~= nil)
    end, link_kind(base))
  end
  from, base = match("%[fn:()([%w_-]*)$")
  if from then
    local names = {}
    for _, line_text in ipairs(here.outline.lines) do for name in line_text:gmatch("%[fn:([%w_-]+)") do names[name] = (names[name]
      or 0) + 1 end end
    names[base] = names[base] and names[base] > 1 and names[base] or nil
    return at(from, counted(names), base, base ~= "" and "^[%w_-]*%f[%]]" or nil)
  end
  local is_heading = before:find("^%*+ ")
  if is_heading then
    from, base = match("^%*+%s+()(%S*)$")
    if from and (base == "" or base:find("^%u[%u%d_-]*$")) then
      local states = listed(vim.tbl_map(function(state) return state.done and "done" or "open" end, here.settings.states), nil, " ")
      return at(from, states, base, rest_if(base, is_one_of(states), "^%S*%s?"))
    end
    from, base = match("[%s:]():([^%s:]*)$")
    if not from then from, base = match("%s:[^%s]*():([^%s:]*)$") end
    if from then return at(from + 1, function() return tags_with_end(here) end, base, rest_of_tag(base)) end
    from, base = match("()%[#(%w*)$")
    if from then
      local limits, out = here.settings.priorities, {}
      local first, last = tonumber(limits.highest), tonumber(limits.lowest)
      local numbers = first and last
      if not numbers then first, last = limits.highest:byte(), limits.lowest:byte() end
      for value = first, math.min(last, first + 100) do
        out[#out + 1] = { word = ("[#%s] "):format(numbers and value or string.char(value)), about = "priority" }
      end
      return at(from, out, "[#" .. base, function(after) return after:match("^%w*%] ?") or after:match("^ ") or "" end)
    end
  else
    from, base = match("^%s*#%+[Bb][Ee][Gg][Ii][Nn]_[Ss][Rr][Cc]%s+()(%S*)$")
    if from then return at(from, function() return languages(here) end, base, base ~= "" and "^%S*" or nil) end
    from, base = match("^%s*#%+[Bb][Ee][Gg][Ii][Nn]_[Ee][Xx][Pp][Oo][Rr][Tt]%s+()(%S*)$")
    if from then return at(from, listed({ "html", "latex", "markdown", "ascii" }), base, base ~= "" and "^%S*" or nil) end
    local arguments = before:find("^%s*#%+[Bb][Ee][Gg][Ii][Nn]_[Ss][Rr][Cc]%s") or before:find("^%s*#%+[Hh][Ee][Aa][Dd][Ee][Rr][Ss]?:")
      or before:lower():find("^%s*:header%-args[%w:+-]*:%s") or before:lower():find("^%s*#%+property:%s+header%-args")
    if arguments then
      from, base = match("%s():([%w-]*)$")
      local names = listed(vim.tbl_map(function() return "" end, HEADERS), ":", " ")
      if from then return at(from, names, ":" .. base, rest_if(":" .. base, is_one_of(names), "^[%w-]*%s?")) end
      local name
      name, from, base = before:match("%s:([%w-]+)%s[^:]-()([^%s:]*)$")
      local values = listed(HEADERS[name] or {})
      if name then return at(from - 1, values, base, rest_if(base, is_one_of(values), "^[^%s:]*")) end
      return nil
    end
    from, base = match("^%s*#%+[Ss][Tt][Aa][Rr][Tt][Uu][Pp]:.*%s()(%S*)$")
    local startup = listed(STARTUP)
    if from then return at(from, startup, base, base ~= "" and rest_if(base, is_one_of(startup), "^%S*")) end
    from, base = match("^%s*#%+[Oo][Pp][Tt][Ii][Oo][Nn][Ss]:.*%s()([^%s:]*)$")
    local options = listed(OPTIONS, nil, ":")
    if from then return at(from, options, base, base ~= "" and rest_if(base, is_one_of(options), "^[^%s:]*:")) end
    from, base = match("^%s*#%+[Ff][Ii][Ll][Ee][Tt][Aa][Gg][Ss]:%s.-()([^%s:]*)$")
    if from then return at(from, function() return tags_with_end(here) end, base, rest_of_tag(base)) end
    from, base = match("^%s*#%+[Ii][Nn][Cc][Ll][Uu][Dd][Ee]:%s+\"?()([^%s\"]*)$")
    if not from then from, base = match("^%s*#%+[Ss][Ee][Tt][Uu][Pp][Ff][Ii][Ll][Ee]:%s+\"?()([^%s\"]*)$") end
    if from then return at(from, files(base, here.path), base, function(after)
      local rest = base ~= "" and after:match("^[^%s\"]*") or ""
      return rest:match("^(.-)::") or rest
    end) end
    from, base = match("^%s*()(#%+?[%w_]*)$")
    if from then
      local items, block = {}, open_block(here.outline.lines, row)
      if block then items[1] = { word = "#+end_" .. block, about = "end of the block" } end
      vim.list_extend(items, listed(BLOCKS, "#+begin_"))
      vim.list_extend(items, listed(KEYWORDS, "#+", ": "))
      local known = is_one_of(items)
      local with_colon = line:find("^[%w_]*:", col + 1) and "^[%w_]*: ?" or "^[%w_]*"
      local function is_known(text)
        text = text:lower()
        return text == "#+headers:" or known(text)
      end
      return at(from, items, base, rest_if(base, is_known, with_colon))
    end
    if in_properties(here.outline.lines, row) then
      from, base = match("^%s*()(:[%w_+-]*)$")
      if from then
        return at(from, function() return property_names(here, row) end, base, function(after, items)
          return rest_if(base, is_property_of(items), "^[%w_+-]*: ?")(after)
        end)
      end
      local name
      name, from, base = before:match("^%s*:([%w_-]+)%+?:%s+()(.*)$")
      if name and M.is_list(name) then
        local before_word, word = base:match("^(.-)([^%s,]*)$")
        from, base = from + #before_word, word
      end
      if name then return at(from - 1, function() return property_values(here, name) end, base) end
      return nil
    end
    from, base = match("^%s*()(:[%w_-]*)$")
    if from then
      local log = config.options().log_drawer
      local drawers = { { word = ":PROPERTIES:", about = "properties of the heading" },
        { word = ":" .. log .. ":", about = "log and clock" }, { word = ":END:", about = "end of the drawer" },
        { word = ":NOTES:", about = "a drawer" } }
      return at(from, drawers, base, rest_if(base, is_one_of(drawers), "^[%w_-]*:"))
    end
    from, base = match("^%s*()(%u+)$")
    if from and row > 0 and (here.outline.lines[row] or ""):find("^%*+ ") then
      local words = { { word = "SCHEDULED: ", about = "day of the work" }, { word = "DEADLINE: ", about = "last day" },
        { word = "CLOSED: ", about = "end of the task" } }
      return at(from, words, base, rest_if(base, is_one_of(words), "^%u*: ?"))
    end
    from, base = match("%s()([<%[][%w ]*)$")
    if from and before:find("%u+:%s+[<%[][%w ]*$") or from and base:sub(1, 1) == "<" then
      local rest = rest_of_date(base)(line:sub(col + 1))
      local behind = (base .. rest):match("^.%d+%-%d+%-%d+(.*)[>%]]$") or ""
      local tail = after_weekday(behind:match("^ *(.*)$"))
      if tail:find("^[%d+.-]") then tail = " " .. tail end
      local items = dates(base)
      for _, item in ipairs(items) do item.word = item.word:sub(1, -2) .. tail .. item.word:sub(-1) end
      return at(from, items, base, rest_of_date(base))
    end
  end
  from, base = match("{{{()([%w-]*)$")
  if from then
    local names = { title = "", author = "", date = "", email = "", ["input-file"] = "", time = "", ["modification-time"] = "" }
    for _, text in ipairs(here.outline.lines) do
      local name = text:match("^%s*#%+[Mm][Aa][Cc][Rr][Oo]:%s*(%S+)")
      if name then names[name] = "macro of this file" end
    end
    local has_arguments = line:find("^[%w-]*%b()}}}", col + 1)
    return at(from, listed(names, nil, has_arguments and "" or "}}}"), base, has_arguments and "^[%w-]*" or "^[%w-]*}}}")
  end
  from, base = match("()(\\%a+)$")
  if from then
    local out = {}
    for name, symbol in vim.spairs(entities) do if type(symbol) == "string" then out[#out + 1] = { word = "\\" .. name,
      about = symbol } end end
    return at(from, out, base, rest_if(base, function(text) return entities[text:sub(2)] ~= nil end, "^%a*"))
  end
end

local kept

local function items_of(found, buf, row, line)
  if type(found.items) == "table" then return found.items end
  local key = table.concat({ buf, row, found.start, line:sub(1, found.start) }, "\n")
  local now = vim.uv.now()
  local usable = kept and kept.key == key and now - kept.time <= KEPT_FOR
  if not usable or kept.kind ~= found.kind then
    local own = usable and kept.kind == "own" and found.kind == "all"
    kept = { key = key, kind = found.kind, items = found.items(own and kept.items or nil), time = own and kept.time or now }
    api.nvim_create_autocmd({ "InsertLeave", "TextChanged", "BufEnter", "FocusGained" }, {
      group = api.nvim_create_augroup("straps-org-complete-kept", {}), once = true, callback = function() kept = nil end })
  end
  return kept.items
end

local function with_address(items, here)
  local out = {}
  for _, item in ipairs(items) do
    local word = item.entry and require("straps-org.follow").link_to(item.entry, item.heading, here.path) or item.word
    if word ~= "" then out[#out + 1] = item.entry and vim.tbl_extend("force", item, { word = word }) or item end
  end
  return out
end

local function chosen(found, fuzzy)
  local base, items = found.base:lower(), found.items
  if base == "" then return vim.list_slice(items, 1, MOST) end
  for _, item in ipairs(items.texts and {} or items) do item.search = item.label and item.word .. " " .. item.label or item.word end
  if fuzzy then
    local texts = items.texts
    if not texts then
      texts = {}
      for place, item in ipairs(items) do texts[place] = { search = item.search, place = place } end
      items.texts = texts
    end
    return vim.tbl_map(function(each) return items[each.place] end,
      fn.matchfuzzy(texts, found.base, { key = "search", limit = MOST }))
  end
  local first, later = {}, {}
  for _, item in ipairs(items) do
    local place = item.search:lower():find(base, 1, true)
    if place then table.insert(place == 1 and first or later, item) end
  end
  return vim.list_slice(vim.list_extend(first, later), 1, MOST)
end

function M.items(buf, row, col, fuzzy)
  local state = require("straps-org.draw").parsed(buf)
  local here = { outline = state.outline, settings = state.settings,
    path = require("straps-org.paths").resolve(api.nvim_buf_get_name(buf)) or api.nvim_buf_get_name(buf) }
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  if #line > LONGEST_LINE then return nil end
  local found = M.context(here, line, row, col)
  if not found then return nil end
  local all = items_of(found, buf, row, line)
  found.items = all
  found.items = with_address(chosen(found, fuzzy), here)
  if line:find("^[ \t]*|") then
    found.items = vim.tbl_filter(function(item) return not item.word:find("|", 1, true) end, found.items)
  end
  local following = found.following
  found.rest = type(following) == "function" and following(line:sub(col + 1), all) or type(following) == "string"
    and line:match(following, col + 1) or ""
  found.address = line:sub(found.start - 1, found.start) == "[[" and line:sub(found.start + 1) or nil
  return found
end

local function is_end(text) return vim.trim(text):upper() == ":END:" end

local function rest_for(found, word)
  if is_end(found.base .. found.rest) ~= is_end(word) then return "" end
  local is_same_type = found.address and word:find("^%a[%w_+-]*:$") and vim.startswith(found.address, word)
  return is_same_type and word:sub(#found.base + 1) or found.rest
end

local waiting

local function drop_rest(rests)
  local group = api.nvim_create_augroup("straps-org-complete-rest", {})
  if vim.iter(pairs(rests)):all(function(_, rest) return rest == "" end) then return end
  api.nvim_create_autocmd("CompleteDone", { group = group, buffer = 0, once = true, callback = function()
    local rest = vim.v.event.reason == "accept" and rests[vim.v.completed_item.word or ""] or ""
    if rest == "" then return end
    local row, col = unpack(api.nvim_win_get_cursor(0))
    if api.nvim_get_current_line():sub(col + 1, col + #rest) == rest then
      api.nvim_buf_set_text(0, row - 1, col, row - 1, col + #rest, {})
    end
  end })
end

function M.omnifunc(find_start, base)
  local cursor = api.nvim_win_get_cursor(0)
  if find_start == 1 then
    waiting = M.items(0, cursor[1] - 1, cursor[2], vim.o.completeopt:find("fuzzy", 1, true) ~= nil)
    return waiting and waiting.start or -3
  end
  local out, rests = {}, {}
  for _, item in ipairs(waiting and waiting.items or {}) do
    rests[item.word] = rest_for(waiting, item.word)
    out[#out + 1] = { word = item.word, abbr = item.label or vim.trim(item.word), menu = item.about, icase = 1, dup = item.label and 1
      or 0 }
  end
  drop_rest(rests)
  waiting = nil
  return { words = out, refresh = "always" }
end

function M.edits(buf, row, col)
  local found, out = M.items(buf, row, col, true), {}
  for position, item in ipairs(found and found.items or {}) do
    out[position] = { label = item.label or vim.trim(item.word), labelDetails = { description = item.about },
      kind = vim.lsp.protocol.CompletionItemKind.Text,
      filterText = item.search or item.word, sortText = ("%05d"):format(position),
      textEdit = { newText = item.word, range = { start = { line = row, character = found.start },
        ["end"] = { line = row, character = col + #rest_for(found, item.word) } } } }
  end
  return out
end

return M
