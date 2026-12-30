local address = require("straps-org.address")
local clock = require("straps-org.clock")
local config = require("straps-org.config")
local date = require("straps-org.date")
local decorate = require("straps-org.decorate")
local index = require("straps-org.index")
local inline = require("straps-org.inline")
local links = require("straps-org.links")
local messages = require("straps-org.messages")
local parse = require("straps-org.parse")
local paths = require("straps-org.paths")
local query = require("straps-org.query")
local source = require("straps-org.source")
local uris = require("straps-org.uri")

local M = {}
local api = vim.api
local NAME, MOST, SHOWN_LINES = "straps-org", 500, 20
local KIND = vim.lsp.protocol.SymbolKind
local INVALID = -32602

local function fail(message) error({ message = message }, 0) end

local function fail_aloud(message)
  messages.answer("Org: " .. message)
  fail(message)
end

local function entry_of(uri)
  local path = uris.to_fname(uri)
  local entry = index.get(path)
  if entry then return entry end
  local buf = vim.fn.bufexists(path) == 1 and vim.fn.bufadd(path)
  if not buf or not api.nvim_buf_is_loaded(buf) then
    local unread = index.unread()
    return index.get(path) or fail(unread or path .. " is not a known Org file")
  end
  local state = require("straps-org.draw").parsed(buf)
  return { path = paths.resolve(path) or path, outline = state.outline, settings = state.settings }
end

local function range(row, first, last_row, last) return { start = { line = row, character = first },
  ["end"] = { line = last_row or row, character = last } } end

local function line_range(outline, row) return range(row, 0, row, #(outline.lines[row + 1] or "")) end

local function location(entry, row) return { uri = uris.from_fname(entry.path), range = line_range(entry.outline, row) } end

local function covers(link, row, col)
  return (row > link.row or row == link.row and col >= link.column) and (row < link.last_row or row == link.last_row
    and col <= link.last_column)
end

local function link_at(entry, row, col)
  for _, link in ipairs(links.read(entry.outline).links) do if covers(link, row, col) then return link end end
end

local function footnote_at(entry, row, col)
  local line, from = entry.outline.lines[row + 1] or "", 1
  while true do
    local first, last, label = line:find("%[fn:([%w_\128-\255-]+)[%]:]", from)
    if not first then return nil end
    if col >= first - 1 and col < last then return label end
    from = last + 1
  end
end

local function footnote_rows(entry, label)
  local out, definition = {}, nil
  local wanted = "[fn:" .. label
  for row, line in ipairs(entry.outline.lines) do
    if line:find(wanted .. "]", 1, true) or line:find(wanted .. ":", 1, true) then
      out[#out + 1] = row - 1
      if vim.startswith(line, wanted .. "]") or not definition and line:find(wanted .. ":", 1, true) then definition = row - 1 end
    end
  end
  return out, definition
end

local function symbols(entry)
  local outline, out, made = entry.outline, {}, {}
  local named = {}
  for _, places in pairs(links.read(outline).names) do
    for _, place in ipairs(places) do table.insert(named, { row = place.row, heading = place.heading }) end
  end
  for _, heading in ipairs(outline.headings) do
    local title = links.plain(address.title(heading))
    local symbol = { name = title ~= "" and title or "(no title)", kind = KIND.Struct, detail = heading.state,
      range = range(heading.row, 0, heading.subtree_end - 1, #(outline.lines[heading.subtree_end] or "")),
        selectionRange = line_range(outline, heading.row) }
    made[heading] = symbol
    local list = out
    if heading.parent then
      made[heading.parent].children = made[heading.parent].children or {}
      list = made[heading.parent].children
    end
    list[#list + 1] = symbol
  end
  table.sort(named, function(a, b) return a.row < b.row end)
  for _, each in ipairs(named) do
    local symbol = { name = outline.lines[each.row + 1]:match(":[ \t]*(.-)[ \t]*$"), kind = KIND.Object,
      range = line_range(outline, each.row), selectionRange = line_range(outline, each.row) }
    if symbol.name ~= "" then
      local parent = made[each.heading]
      if parent then parent.children = parent.children or {} end
      table.insert(parent and parent.children or out, symbol)
    end
  end
  return out
end

local function found_target(entry, row, col)
  local link = link_at(entry, row, col)
  if not link then return nil end
  local target, unread = index.resolve(link, entry), nil
  if target and not target.entry and (not target.path or index.is_listed(target.path)) then
    unread = index.unread()
    target = index.resolve(link, entry)
  end
  return link, target, unread
end

local function subject(entry, row, col)
  local link, target = found_target(entry, row, col)
  if link then
    if not target or target.missing or not target.entry then return nil end
    return target.entry, target.row or 0, nil, target.row == nil
  end
  local heading = parse.at(entry.outline, row)
  local line = entry.outline.lines[row + 1] or ""
  if line:find("^[ \t]*#%+[Nn][Aa][Mm][Ee]:") then return entry, row end
  local from = 1
  while true do
    local first, last, name = line:find("<<<?([^<>\n]+)>>>?", from)
    if not first then break end
    if col >= first - 1 and col < last then return entry, row, name end
    from = last + 1
  end
  return entry, heading and heading.row or nil
end

local function references(entry, row, col, with_own)
  local label = footnote_at(entry, row, col)
  if label then return vim.tbl_map(function(each) return location(entry, each) end, (footnote_rows(entry, label))) end
  local unread = index.unread()
  if unread then fail_aloud(unread) end
  local target, target_row, name, whole_file = subject(entry, row, col)
  if not target or not target_row then return {} end
  local out = with_own and { location(target, target_row) } or {}
  for _, each in ipairs(index.backlinks(target.path)) do
    local wanted = whole_file and each.target.row == nil or not whole_file and each.target.row == target_row
    if name and wanted then wanted = links.normal((links.destination(each.link) or {}).search or "") == links.normal(name) end
    if wanted then
      out[#out + 1] = { uri = uris.from_fname(each.path), range = range(each.link.row, each.link.column, each.link.last_row,
        each.link.last_column) }
    end
  end
  return out
end

local function address_span(entry, link)
  if link.format ~= "bracket" or link.row ~= link.last_row then return nil end
  local line, at = entry.outline.lines[link.row + 1], link.column + 3
  while at <= #line and line:sub(at, at) ~= "]" do at = at + (line:find("^\\[%[%]\\]", at) and 2 or 1) end
  return link.column + 2, at - 1, line:sub(link.column + 3, at - 1)
end

local function renamed(entry, row)
  local outline = entry.outline
  local line, heading = outline.lines[row + 1] or "", parse.at(outline, row)
  if parse.literal_rows(outline)[row + 1] then return nil end
  local from, name = line:match("^[ \t]*:[Cc][Uu][Ss][Tt][Oo][Mm]_[Ii][Dd]:[ \t]+()(%S+)")
  if from and heading then return { kind = "#", old = name, first = from - 1, last = from - 1 + #name, row = row,
    target_row = heading.row } end
  from, name = line:match("^[ \t]*#%+[Nn][Aa][Mm][Ee]:[ \t]*()(.-)[ \t]*$")
  if from and name ~= "" then return { kind = "", old = name, first = from - 1, last = from - 1 + #name, row = row, target_row = row } end
  if heading and heading.row == row and address.title(heading) ~= "" then
    local first, last = unpack(heading.columns.title)
    return { kind = "*", old = line:sub(first + 1, last), first = first, last = last, row = row, target_row = row }
  end
end

local function other_type(name)
  return name:find("^[*#/.~(]") ~= nil or name:find("^%a[%w+.-]*:") ~= nil or name:find("^%d+$") ~= nil or name:find("::", 1, true) ~= nil
end

local function check_title(entry, row, found, name)
  local line = entry.outline.lines[row + 1]
  local old = parse.at(entry.outline, row)
  local new = parse.outline({ line:sub(1, found.first) .. name .. line:sub(found.last + 1) }, entry.settings).headings[1]
  local same = new.state == old.state and new.priority == old.priority and (new.commented or false) == (old.commented or false)
    and vim.deep_equal(new.tags, old.tags)
  if not same then fail("this name would also change the state, the priority, the tags or the comment mark") end
  return address.title(new)
end

local function named_so(entry, found, name)
  local out = {}
  for _, heading in ipairs(found.kind ~= "" and entry.outline.headings or {}) do
    local own = found.kind == "*" and address.title(heading) or parse.property(parse.properties(entry.outline, heading), "CUSTOM_ID")
    if own and heading.row ~= found.target_row and links.normal(own) == links.normal(name) then out[heading.row] = true end
  end
  for _, place in ipairs(found.kind == "" and links.read(entry.outline).names[links.normal(name)] or {}) do
    if place.row ~= found.row then out[place.row] = true end
  end
  return out
end

local function read_changed_files()
  for _, each in ipairs(index.entries()) do index.fresh(each.path) end
end

local function is_locked(entry)
  local buf = vim.fn.bufexists(entry.path) == 1 and vim.fn.bufadd(entry.path)
  return buf and api.nvim_buf_is_loaded(buf) and not vim.bo[buf].modifiable
end

local function can_change(entry)
  return not is_locked(entry) and paths.writable(entry.path, { kind = "user" }).decision == "allow"
end

local NAME_CHAR = "[%w_.\128-\255-]"

local function is_whole(line, first, last)
  return not line:sub(first - 1, first - 1):find(NAME_CHAR) and not line:sub(last + 1, last + 1):find(NAME_CHAR)
end

local function is_quoted(text, at) return select(2, text:sub(1, at - 1):gsub('"', "")) % 2 == 1 end

local function is_argument(before)
  local open = before:match("()%([^()]*$")
  if open and not before:sub(open - 1, open - 1):find("[%w_%-\128-\255%]]") then return false end
  return before:find("[=(,][ \t]*$") ~= nil
end

local function argument_places(line, old, from, to)
  local out, at = {}, from
  local begins = line:sub(from, from) == "(" and math.max(1, from - 1) or from
  while true do
    local first, last = line:find(old, at, true)
    if not first or last > to then return out end
    if is_whole(line, first, last) and not is_quoted(line:sub(from), first - from + 1)
      and is_argument(line:sub(begins, first - 1)) and not line:find("^[ \t]*=", last + 1) then out[#out + 1] = first end
    at = last + 1
  end
end

local function header_places(line, old, from, to)
  local out, at = {}, from
  while at <= to do
    local first, last, key = line:find(":(%a[%w-]*)[ \t]+", at)
    if not first or first > to then return out end
    local stop, seek = to, last
    while true do
      local after = line:find("[ \t]:%a", seek)
      if not after or after > to then break end
      if not is_quoted(line:sub(last + 1), after - last) then stop = after break end
      seek = after + 1
    end
    if key:lower() == "var" then vim.list_extend(out, argument_places(line, old, last + 1, stop)) end
    if key:lower() == "post" then
      if line:sub(last + 1, last + #old) == old and is_whole(line, last + 1, last + #old) then out[#out + 1] = last + 1 end
      vim.list_extend(out, argument_places(line, old, last + 1, stop))
    end
    at = stop + 1
  end
  return out
end

local function word_places(line, old, before)
  local out, at = {}, 1
  while true do
    local first, last = line:find(before .. old, at, true)
    if not first then return out end
    if not line:sub(last + 1, last + 1):find(NAME_CHAR) then out[#out + 1] = first + #before end
    at = last + 1
  end
end

local HEADER_LINES = { "^[ \t]*#%+begin_src[ \t]+()", "^[ \t]*#%+headers?:()", "^[ \t]*#%+property:[ \t]+header%-args[^ \t]*()",
  "^[ \t]*:header%-args[^ \t]*:()" }

local function places_in(line, old)
  local lower = line:lower()
  for _, pattern in ipairs(HEADER_LINES) do
    local from = lower:match(pattern)
    if from then return header_places(line, old, from, #line) end
  end
  if lower:find("^[ \t]*#%+tblfm:") then
    local out = {}
    for first in line:gmatch("remote%([ \t]*()") do
      if line:sub(first, first + #old - 1) == old and is_whole(line, first, first + #old - 1) then out[#out + 1] = first end
    end
    return out
  end
  local call, out = lower:match("^[ \t]*#%+call:[ \t]*()"), {}
  if call then
    if line:sub(call, call + #old - 1) == old and line:find("^[%[(]", call + #old) then out[1] = call end
    vim.list_extend(out, argument_places(line, old, call, #line))
  end
  return out
end

local function inline_places(line, old)
  local out = {}
  local function visit(nodes)
    for _, node in ipairs(nodes) do
      if node.type == "call" then
        local first = node.first + #"call_" + 1
        if node.name == old then out[#out + 1] = first end
        vim.list_extend(out, argument_places(line, old, first + #node.name, node.last))
      elseif node.type == "source" and node.headers then
        local first = line:find("[", node.first + 1, true)
        vim.list_extend(out, header_places(line, old, first + 1, first + #node.headers))
      else
        visit(node.children or {})
      end
    end
  end
  if line:find("call_", 1, true) or line:find("src_", 1, true) then visit(inline.parse(line)) end
  return out
end

local BY_LINE = { table = true, verse = true }

local function each_text(outline, visit)
  local lines = outline.lines
  local function walk(nodes)
    for _, node in ipairs(nodes or {}) do
      if node.type == "paragraph" then visit(node.row, table.concat(lines, "\n", node.row + 1, node.end_row)) end
      for row = node.row, BY_LINE[node.type] and node.end_row - 1 or -1 do visit(row, lines[row + 1]) end
      walk(node.children)
    end
  end
  walk(parse.section(outline, nil).elements)
  for _, heading in ipairs(outline.headings) do
    visit(heading.row, lines[heading.row + 1])
    walk(parse.section(outline, heading).elements)
  end
end

local function other_uses(entry, old, new)
  local out, literal, unsafe, left = {}, parse.literal_rows(entry.outline), new:find("[%s%[%]()<>{}\"'=,:;|]") ~= nil, 0
  local function add(row, first, is_plain)
    if unsafe and not is_plain then
      left = left + 1
    else
      out[#out + 1] = { range = range(row, first - 1, row, first - 1 + #old), newText = new }
    end
  end
  for _, block in ipairs(source.blocks(entry.outline, entry.settings)) do
    for row = block.row + 1, (block.headers.noweb or "no") == "no" and 0 or block.end_row - 2 do
      local line = entry.outline.lines[row + 1]
      for _, first in ipairs(word_places(line, old, "<<")) do
        if line:find("^%b()>>", first + #old) or line:find("^>>", first + #old) then add(row, first) end
      end
      for first, last in line:gmatch("<<[^<>()%s]+()%b()()>>") do
        for _, place in ipairs(argument_places(line, old, first, last - 1)) do add(row, place) end
      end
    end
  end
  for at, line in ipairs(entry.outline.lines) do
    if not literal[at] and line:find(old, 1, true) then
      for _, first in ipairs(places_in(line, old)) do add(at - 1, first) end
      local first, name = line:match("^[ \t]*#%+[Rr][Ee][Ss][Uu][Ll][Tt][Ss][^:]*:[ \t]*()(.-)[ \t]*$")
      if name == old then add(at - 1, first, true) end
    end
  end
  each_text(entry.outline, function(row, text)
    if not text:find(old, 1, true) or not (text:find("call_", 1, true) or text:find("src_", 1, true)) then return end
    for _, first in ipairs(inline_places(text, old)) do
      local before = text:sub(1, first - 1)
      add(row + select(2, before:gsub("\n", "")), first - (before:match(".*\n()") or 1) + 1)
    end
  end)
  return out, left
end

local function names_file(from, name, path)
  local full = name:find("^[/~]") and name or vim.fs.joinpath(vim.fs.dirname(from), name)
  return paths.resolve(vim.fs.normalize(full, { expand_env = false })) == path
end

local function uses_by_file(entry, found, old, shown, leads)
  local changes, left, clash = {}, 0, false
  for _, each in ipairs(index.entries()) do
    local literal
    for at, line in ipairs(each.outline.lines) do
      local first, quote = line:match("^[ \t]*#%+[Ii][Nn][Cc][Ll][Uu][Dd][Ee]:[ \t]*()(\"?)")
      local name, start, search = nil, nil, nil
      if first then name, start, search = line:match(quote == "" and "^([^%s]-)::()(%S+)" or '^"([^"]-)::()([^"]+)"', first) end
      local kind, word = (search or ""):match("^([*#]?)(.*)$")
      local fits = kind == found.kind or found.kind == "*" and kind == ""
      local is_old, is_new = links.normal(word) == links.normal(old), links.normal(word) == links.normal(shown)
      local place = search and fits and (is_old or is_new) and names_file(each.path, name, entry.path) and links.find(entry.outline, search)
      if place then literal = literal or parse.literal_rows(each.outline) end
      if place and literal[at] then place = nil end
      if place and place.row ~= found.target_row and leads(search, found.target_row) then clash = true end
      if place and is_old and place.row == found.target_row then
        clash = clash or not leads(found.kind .. shown, found.target_row)
        local text = (found.kind == "" and "" or found.kind) .. shown
        if text:find(quote == "" and '[%s"]' or '"') or each.path ~= entry.path and not can_change(each) then
          left = left + 1
        else
          changes[each.path] = changes[each.path] or {}
          table.insert(changes[each.path], { range = range(at - 1, start - 1, at - 1, start - 1 + #search), newText = text })
        end
      end
      local from = found.kind == "" and line:find(":" .. found.old, 1, true) and 1
      while from do
        local start_of, stop = line:find(":" .. found.old, from, true)
        if not start_of then break end
        local file = line:sub(1, start_of - 1):match("([^%s=(,\"]+)$")
        if file and is_whole(line, 1, stop) and (line:find("^[ \t]*#%+") or line:find("^[ \t]*:header%-args"))
          and names_file(each.path, file, entry.path) then left = left + 1 end
        from = stop + 1
      end
    end
  end
  return changes, left, clash
end

local function lines_of(buf) return api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_lines(buf, 0, -1, false) or nil end

local function rename(entry, row, name)
  local found = renamed(entry, row) or fail("only a heading, a name and a CUSTOM_ID can be renamed")
  name = vim.trim(name)
  if name == "" or name:find("[\r\n]") or found.kind == "#" and name:find("%s") or found.kind == "" and other_type(name) then
    fail("this name cannot be used")
  end
  if is_locked(entry) then fail("this file cannot be changed") end
  local changes, left = { [entry.path] = { { range = range(row, found.first, row, found.last), newText = name } } }, 0
  local shown = found.kind == "*" and check_title(entry, row, found, name) or name
  local old = found.kind == "*" and address.title(parse.at(entry.outline, row)) or found.old
  local taken = named_so(entry, found, shown)
  local clash = next(taken) ~= nil and found.kind ~= "*"
  local lines = vim.list_slice(entry.outline.lines)
  lines[row + 1] = lines[row + 1]:sub(1, found.first) .. name .. lines[row + 1]:sub(found.last + 1)
  local after = parse.outline(lines, entry.settings)
  local function leads(search, wanted)
    local place = links.find(after, search)
    return place ~= nil and place.row == wanted
  end
  for _, each in ipairs(index.backlinks(entry.path)) do
    local target = links.destination(each.link)
    local search = target and target.search or ""
    local kind = search:match("^[*#]") or ""
    local by_name = kind == found.kind or found.kind == "*" and kind == "" and links.normal(search) == links.normal(old)
    clash = clash or taken[each.target.row] and search ~= "" and kind ~= "#"
    if search ~= "" and by_name and each.target.row == found.target_row then
      clash = clash or next(taken) ~= nil
      local first, last, text = address_span(each.entry, each.link)
      local before = first and (target.file or target.id) and text:match("^(.-::)") or ""
      local mark = kind
      if kind == "" and found.kind == "*" then
        local word = shown:match("^([^:]+)")
        local as_link_word = config.options().link_types[word] or each.entry.settings.link_words[word]
        if other_type(shown) or as_link_word or not leads(shown, found.target_row) then mark = "*" end
      end
      clash = clash or not leads(mark .. shown, found.target_row)
      local short = first and each.entry.settings.link_words[text:match("^([^:]+):") or ""]
      local in_row = shown:find("|", 1, true) and each.entry.outline.lines[each.link.row + 1]:find("^[ \t]*|")
      if not first or short or in_row or each.path ~= entry.path and not can_change(each.entry) then
        left = left + 1
      else
        changes[each.path] = changes[each.path] or {}
        table.insert(changes[each.path], { range = range(each.link.row, first, each.link.row, last), newText = before
          .. links.escaped(mark .. shown) })
      end
    end
  end
  for _, each in ipairs(index.backlinks(entry.path)) do
    local search = (links.destination(each.link) or {}).search
    local kept = search and search ~= "" and links.normal(search:gsub("^[*#]", "")) ~= links.normal(old)
    clash = clash or kept and each.target.row ~= nil and leads(search, found.target_row) and each.target.row ~= found.target_row
  end
  local by_file, kept, by_include = uses_by_file(entry, found, old, shown, leads)
  if clash or by_include then fail(('"%s" is taken, so links would lead to the wrong place'):format(shown)) end
  local first_so_named = found.kind == "" and (links.read(entry.outline).names[links.normal(found.old)] or {})[1]
  if first_so_named and first_so_named.row == row then
    local uses, unsafe = other_uses(entry, found.old, name)
    vim.list_extend(changes[entry.path], uses)
    left = left + unsafe
  end
  local first_with_id = found.kind == "#" and name ~= found.old and not tonumber(found.old) and links.find(entry.outline, "#" .. found.old)
  if first_with_id and first_with_id.row == found.target_row and not links.read(entry.outline).names[links.normal(found.old)] then
    for _, use in ipairs((other_uses(entry, found.old, "x"))) do
      local before = entry.outline.lines[use.range.start.line + 1]:sub(1, use.range.start.character):lower()
      local names_block = before:find("call_$") or before:find("^[ \t]*#%+call:[ \t]*$")
        or before:find("^[ \t]*#%+results[^:]*:[ \t]*$") or before:find("^[ \t]*#%+tblfm:")
      if not names_block then left = left + 1 end
    end
  end
  left = left + kept
  for path, edits in pairs(by_file) do changes[path] = vim.list_extend(changes[path] or {}, edits) end
  local retitled = {}
  for _, edit in ipairs(changes[entry.path]) do
    local at = edit.range.start.line
    local heading = at ~= row and parse.at(entry.outline, at)
    if heading and heading.row == at then retitled[at] = true end
  end
  for _, each in ipairs(next(retitled) and index.backlinks(entry.path) or {}) do
    local search = (links.destination(each.link) or {}).search or ""
    if retitled[each.target.row] and search ~= "" and search:sub(1, 1) ~= "#" then left = left + 1 end
  end
  local out = {}
  for path, edits in pairs(changes) do out[uris.from_fname(path)] = edits end
  if left > 0 then messages.answer(("Org: %d %s to the old name and could not be changed"):format(left, left == 1 and "link still leads"
    or "links still lead")) end
  return { changes = out }
end

local function preview(entry, first, stop)
  local lines = vim.list_slice(entry.outline.lines, first + 1, math.min(stop, first + SHOWN_LINES))
  local fence = "```"
  while vim.iter(lines):any(function(line) return line:find(fence, 1, true) ~= nil end) do fence = fence .. "`" end
  return fence .. "org\n" .. table.concat(lines, "\n") .. "\n" .. fence
end

local function about(entry, heading)
  local record, out = query.of_entry(entry)[heading.index], {}
  local function add(name, value) if value and value ~= "" then out[#out + 1] = ("**%s** %s"):format(name, value) end end
  add("File", (vim.fn.fnamemodify(entry.path, ":~"):gsub("([*_`])", "\\%1")))
  local minutes = clock.worked(entry.outline, heading)
  add("Worked", minutes > 0 and clock.text(minutes))
  add("Planned time", parse.property(parse.properties(entry.outline, heading), "EFFORT"))
  add("Tags", table.concat(record.tags, " "))
  local unread = index.unread()
  local count = unread and 0 or #index.backlinks(entry.path, heading.row)
  add("Links to it", unread or count > 0 and tostring(count))
  return table.concat(out, "  \n")
end

local function hover(entry, row, col)
  local label = footnote_at(entry, row, col)
  if label then
    local _, definition = footnote_rows(entry, label)
    return definition and preview(entry, definition, definition + 6)
  end
  local link, target, unread = found_target(entry, row, col)
  if link then
    if not target then return nil end
    if target.missing or not target.entry then return not target.entry and unread or "The link leads nowhere." end
    local first = target.row or 0
    local stop = target.heading and target.heading.row == first and target.heading.subtree_end or first + SHOWN_LINES
    return preview(target.entry, first, stop) .. (target.heading and target.heading.row == first and "\n\n"
      .. about(target.entry, target.heading) or "")
  end
  local heading = parse.at(entry.outline, row)
  for _, node in ipairs(inline.parse(entry.outline.lines[row + 1] or "", "title")) do
    if node.type == "timestamp" and col >= node.first and col < node.last and node.date.valid then
      local now = os.date("*t")
      return decorate.days_text(date.day_number(node.date.year, node.date.month, node.date.day) - date.day_number(now.year, now.month,
        now.day))
    end
  end
  return heading and heading.row == row and about(entry, heading) or nil
end

local function at(params) return entry_of(params.textDocument.uri), params.position.line, params.position.character end

local ANSWERS = {
  ["textDocument/documentSymbol"] = function(params) return symbols(entry_of(params.textDocument.uri)) end,
  ["workspace/symbol"] = function(params)
    local unread, out, wanted = index.unread(), {}, vim.fn.tolower(params.query or "")
    if unread then fail(unread) end
    for _, entry in ipairs(index.entries()) do
      for _, heading in ipairs(entry.outline.headings) do
        if #out >= MOST then return out end
        local title = links.plain(address.title(heading))
        if vim.fn.tolower(title):find(wanted, 1, true) then
          out[#out + 1] = { name = title, kind = KIND.Struct, containerName = vim.fs.basename(entry.path),
            location = location(entry, heading.row) }
        end
      end
    end
    return out
  end,
  ["textDocument/definition"] = function(params)
    local entry, row, col = at(params)
    local label = footnote_at(entry, row, col)
    if label then
      local _, definition = footnote_rows(entry, label)
      return definition and location(entry, definition) or nil
    end
    local link, target, unread = found_target(entry, row, col)
    if unread and target and not target.entry and (target.missing or target.unknown) then fail_aloud(unread) end
    if not link or not target or target.missing then return nil end
    if target.entry then return location(target.entry, target.row or 0) end
    return target.path and vim.uv.fs_stat(target.path) and { uri = uris.from_fname(target.path), range = range(0, 0, 0, 0) } or nil
  end,
  ["textDocument/references"] = function(params)
    local entry, row, col = at(params)
    return references(entry, row, col, params.context and params.context.includeDeclaration)
  end,
  ["textDocument/hover"] = function(params)
    local text = hover(at(params))
    return text and { contents = { kind = "markdown", value = text } } or nil
  end,
  ["textDocument/prepareRename"] = function(params)
    local entry, row = at(params)
    local found = renamed(entry, row)
    return found and { range = range(row, found.first, row, found.last), placeholder = found.old } or nil
  end,
  ["textDocument/rename"] = function(params)
    local buf = uris.to_buf(params.textDocument.uri)
    local before = lines_of(buf)
    read_changed_files()
    local unread = index.unread()
    if unread then fail(unread) end
    if not vim.deep_equal(lines_of(buf), before) then
      fail("the buffer changed or was closed while the files were read, so nothing was renamed")
    end
    local entry, row = at(params)
    return rename(entry, row, params.newName)
  end,
  ["textDocument/completion"] = function(params)
    local buf = uris.to_buf(params.textDocument.uri)
    return { isIncomplete = true, items = api.nvim_buf_is_loaded(buf) and require("straps-org.complete").edits(buf, params.position.line,
      params.position.character) or {} }
  end,
}

local function capabilities()
  return { positionEncoding = "utf-8", textDocumentSync = 0, documentSymbolProvider = true, workspaceSymbolProvider = true,
    definitionProvider = true, referencesProvider = true,
    hoverProvider = true, renameProvider = { prepareProvider = true },
      completionProvider = { triggerCharacters = require("straps-org.complete").triggers } }
end

local function start(dispatchers)
  local closing, count, dropped = false, 0, {}
  local server = {}
  function server.request(method, params, done)
    count = count + 1
    local id = count
    if method == "initialize" then
      done(nil, { capabilities = capabilities(), serverInfo = { name = NAME } })
    elseif method == "shutdown" then
      done(nil, nil)
    else
      vim.schedule(function()
        if closing or dropped[id] then
          dropped[id] = nil
          return done({ code = -32800, message = "cancelled" })
        end
        if not ANSWERS[method] then return done({ code = -32601, message = method .. " is not known" }) end
        local ok, answer = xpcall(ANSWERS[method], function(problem) return type(problem) == "table" and problem
          or debug.traceback(problem) end, params)
        if ok then return done(nil, answer) end
        done({ code = INVALID, message = type(answer) == "table" and answer.message or tostring(answer) })
      end)
    end
    return true, id
  end
  function server.notify(method, params)
    if method == "$/cancelRequest" and params and params.id <= count then dropped[params.id] = true end
    if method == "exit" and not closing then
      closing = true
      dispatchers.on_exit(0, 0)
    end
    return true
  end
  function server.is_closing() return closing end
  function server.terminate() server.notify("exit") end
  return server
end

function M.attach(buf)
  if not config.options().server or vim.bo[buf].buftype ~= "" or api.nvim_buf_get_name(buf) == ""
    or vim.b[buf].straps_org_capture then return end
  vim.lsp.start({ name = NAME, cmd = start }, { bufnr = buf, reuse_client = function(client) return client.name == NAME
    and not client:is_stopped() end })
end

function M.detach(buf) for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf, name = NAME })) do vim.lsp.buf_detach_client(buf,
  client.id) end end

return M
