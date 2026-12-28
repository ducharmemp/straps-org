local chars = require("straps-org.chars")
local date = require("straps-org.date")
local entities = require("straps-org.entities")

local M = {}

M.link_types = {
  http = true, https = true, ftp = true, mailto = true, file = true, id = true, shell = true, elisp = true, help = true, news = true,
  doi = true, info = true, attachment = true, ["file+sys"] = true, ["file+emacs"] = true,
  straps = true,
}
local BUILT_IN = vim.deepcopy(M.link_types)

function M.set_link_types(names)
  M.link_types = vim.deepcopy(BUILT_IN)
  for _, name in ipairs(names) do M.link_types[name] = true end
end

function M.is_own_type(name) return BUILT_IN[name] ~= nil end

local EMPHASIS = { ["*"] = "bold", ["/"] = "italic", ["_"] = "underline", ["+"] = "strike", ["="] = "verbatim", ["~"] = "code" }
local RAW = { verbatim = true, code = true }
local MAX_DEPTH = 200
local NAME_LENGTH = 200

local function set(names, base)
  local out = vim.deepcopy(base or {})
  for name in names:gmatch("%S+") do out[name] = true end
  return out
end

local MINIMAL = set("bold code command entity italic latex strike subscript superscript underline verbatim")
local TITLE = set("call citation cookie footnote link macro radio snippet source target timestamp", MINIMAL)
local CONTEXTS = {
  paragraph = set("break", TITLE),
  title = TITLE,
  cell = set("citation footnote link macro radio snippet target timestamp", MINIMAL),
}
local INSIDE = { link = set("call cookie macro snippet source", MINIMAL), radio = MINIMAL }

local function both(a, b)
  if not b then return a end
  local out = {}
  for name in pairs(a) do out[name] = b[name] end
  return out
end

local parse

local CLOSES = { edge = true, space = true }
local WORD = { word = true, cjk = true }

local function joins_word(ctx, at)
  local before = chars.before(ctx.text, at, ctx.start)
  return before:find("^[$%%']") ~= nil or chars.class(before) == "word"
end

local function closing_mark(ctx, mark, from, limit)
  if from >= (ctx.unmatched[mark] or math.huge) and limit <= ctx.unmatched_limit[mark] then return nil end
  local at = from
  while true do
    local found = ctx.text:find(mark, at, true)
    if not found or found > limit then
      ctx.unmatched[mark], ctx.unmatched_limit[mark] = from, limit
      return nil
    end
    local after = chars.at(ctx.text, found + 1, limit)
    if found > from and chars.class(chars.before(ctx.text, found)) ~= "space" and (after:find("^[%-.,;:!?'\")}\\%[]")
      or CLOSES[chars.class(after)]) then
      return found
    end
    at = found + 1
  end
end

local function emphasis(ctx, at, limit, char)
  local before = chars.before(ctx.text, at, ctx.start)
  if not before:find("^[%-('\"{]") and not CLOSES[chars.class(before)] then return nil end
  if CLOSES[chars.class(chars.at(ctx.text, at + 1, limit))] then return nil end
  local stop = closing_mark(ctx, char, at + 1, limit)
  if not stop then return nil end
  local kind = EMPHASIS[char]
  return { type = kind, first = at - 1, last = stop, inner_first = at, inner_last = stop - 1, raw = RAW[kind] }
end

local function bracket_pairs(text, open, close)
  local out, stack = {}, {}
  for at in text:gmatch("()[%" .. open .. "%" .. close .. "]") do
    if text:sub(at, at) == open then
      stack[#stack + 1] = at
    elseif #stack > 0 then
      out[table.remove(stack)] = at
    end
  end
  return out
end

local function balanced(ctx, at, limit, open, close)
  ctx.pairs[open] = ctx.pairs[open] or bracket_pairs(ctx.text, open, close)
  local stop = ctx.pairs[open][at]
  return stop and stop <= limit and stop or nil
end

local function find_mark(ctx, mark, from, pattern)
  local known = ctx.marks[mark]
  if known and from >= known.from and (not known.at or from <= known.at) then return known.at end
  local at = ctx.text:find(mark, from, not pattern)
  ctx.marks[mark] = { from = from, at = at }
  return at
end

local function link_target(raw)
  local kind, path = raw:match("^([%w+-]+):(.*)$")
  if kind and M.link_types[kind:lower()] then return kind:lower(), path end
  if raw:find("^/") or raw:find("^%.%.?/") or raw:find("^~/") or raw == "~" then return "file", raw end
  if raw:sub(1, 1) == "#" then return "custom-id", raw:sub(2) end
  if raw:sub(1, 1) == "*" then return "heading", raw:sub(2) end
  local label = raw:match("^%((.*)%)$")
  if label then return "coderef", label end
  return "fuzzy", raw
end

M.link_target = link_target

local function halver(size)
  return function(slashes, bracket, after)
    if bracket ~= "" or after > size then return ("\\"):rep(math.floor(#slashes / 2)) .. bracket end
  end
end

local function bracket_link(ctx, at, limit)
  local text, i = ctx.text, at + 2
  while i <= limit do
    local char = text:sub(i, i)
    if char == "\\" then
      i = i + 2
    elseif char == "[" then
      return nil
    elseif char == "]" then
      break
    else
      i = i + 1
    end
  end
  if i > limit or i == at + 2 then return nil end
  local written = text:sub(at + 2, i - 1)
  local raw = written:gsub("(\\+)([%[%]]?)()", halver(#written)):gsub("[ \t]*\n[ \t]*", " ")
  local out = { type = "link", format = "bracket", first = at - 1, raw_link = raw }
  out.link_type, out.path = link_target(raw)
  if text:sub(i + 1, i + 1) == "]" then
    out.last = i + 1
    return out
  end
  if text:sub(i + 1, i + 1) ~= "[" then return nil end
  local stop = find_mark(ctx, "]]", i + 3)
  if not stop or stop + 1 > limit then return nil end
  out.last, out.inner_first, out.inner_last = stop + 1, i + 1, stop - 1
  return out
end

local function bracket_group(text, at, limit, depth)
  local i = at + 1
  while i <= limit do
    local char = text:sub(i, i)
    if char:find("[%])>]") then return i end
    if char:find("[%[(<]") then
      local stop = depth == 0 and bracket_group(text, i, limit, 1)
      if not stop then return nil end
      i = stop
    elseif char:find("%s") then
      return nil
    end
    i = i + 1
  end
end

local function plain_link(ctx, at, limit)
  local text = ctx.text
  if joins_word(ctx, at) then return nil end
  local kind, i = text:match("^([%a][%w+]*):()", at)
  if not kind or not M.link_types[kind:lower()] then return nil end
  local from, units, good = i, 0, nil
  while i <= limit do
    local char = chars.at(text, i, limit)
    local stop = i + #char - 1
    if char:find("[%[(<]") then
      stop = bracket_group(text, i, limit, 0)
      if not stop then break end
      if units > 0 then good = stop end
    elseif char:find("[%s%])>]") then
      break
    elseif units > 0 and (char == "/" or char == "-" or WORD[chars.class(char)]) then
      good = stop
    end
    i, units = stop + 1, units + 1
  end
  if not good then return nil end
  return {
    type = "link", format = "plain", first = at - 1, last = good, link_type = kind:lower(), path = text:sub(from, good),
      raw_link = text:sub(at, good),
  }
end

local function angle(ctx, at, limit)
  local text = ctx.text
  local radio, radio_end = text:match("^<<<([^<>\n]+)>>>()", at)
  if radio and radio_end - 1 <= limit and not radio:find("^%s") and not radio:find("%s$") then
    return { type = "radio", first = at - 1, last = radio_end - 1, inner_first = at + 2, inner_last = radio_end - 4, name = radio }
  end
  local target, target_end = text:match("^<<([^<>\n]+)>>()", at)
  if target and target_end - 1 <= limit and not target:find("^%s") and not target:find("%s$") then
    return { type = "target", first = at - 1, last = target_end - 1, name = target }
  end
  local kind = text:match("^<([%a][%w+]*):", at)
  if not kind or not M.link_types[kind:lower()] then return nil end
  local close, line_end = find_mark(ctx, ">", at + 1), find_mark(ctx, "\n", at + 1)
  if not close or close > limit or line_end and line_end < close then return nil end
  local path = text:sub(at + #kind + 2, close - 1)
  return {
    type = "link", format = "angle", first = at - 1, last = close, link_type = kind:lower(), path = path, raw_link = kind .. ":" .. path,
  }
end

local function timestamp(ctx, at, limit)
  local stamp = date.at(ctx.text, at - 1)
  if not stamp or stamp.last > limit then return nil end
  return { type = "timestamp", first = stamp.first, last = stamp.last, date = stamp }
end

local CITATION_KEY = "@([%w\128-\255%-.:?!`'/*@+|(){}<>&_^$#%%~]+)"

local function citation(ctx, at, limit)
  if not ctx.allowed.citation then return nil end
  local style, from = ctx.text:match("^%[cite/([%w\128-\255/_-]+):()", at)
  from = from or ctx.text:match("^%[cite:()", at)
  local close = from and balanced(ctx, at, limit, "[", "]")
  local key_at = close and find_mark(ctx, CITATION_KEY, from, true)
  if not key_at or key_at >= close then return nil end
  local keys = {}
  for key in ctx.text:sub(from, close - 1):gmatch(CITATION_KEY) do keys[#keys + 1] = key end
  return { type = "citation", first = at - 1, last = close, style = style, keys = keys }
end

local function square(ctx, at, limit)
  local text = ctx.text
  if text:sub(at + 1, at + 1) == "[" then return bracket_link(ctx, at, limit) end
  local cookie, stop = text:match("^%[(%d*%%)%]()", at)
  if not cookie then cookie, stop = text:match("^%[(%d*/%d*)%]()", at) end
  if cookie and stop - 1 <= limit then return { type = "cookie", first = at - 1, last = stop - 1, value = cookie } end
  local label, after = text:match("^%[fn:([%w_\128-\255-]*)()", at)
  if label then
    local char = text:sub(after, after)
    if char == "]" and label ~= "" and after <= limit then return { type = "footnote", first = at - 1, last = after, label = label } end
    if char == ":" then
      local close = balanced(ctx, at, limit, "[", "]")
      if close then
        return {
          type = "footnote", first = at - 1, last = close, label = label ~= "" and label or nil, inner_first = after,
            inner_last = close - 1,
        }
      end
    end
    return nil
  end
  return citation(ctx, at, limit) or timestamp(ctx, at, limit)
end

local function known_entity(text, name, after, limit)
  return name and entities[name] and not chars.at(text, after, limit):find("^%a")
    and not (after <= limit and text:find("^[\128-\255]", after) and WORD[chars.class(chars.at(text, after, limit))]) or false
end

local function backslash(ctx, at, limit)
  local text = ctx.text
  local line_end = text:match("^\\\\[ \t]*()", at)
  if line_end and (line_end > limit or text:sub(line_end, line_end) == "\n") then
    if text:sub(at - 1, at - 1) == "\\" then return nil end
    return { type = "break", first = at - 1, last = math.min(line_end - 1, limit) }
  end
  local spaces = text:match("^\\_( +)", at)
  if spaces and at + 1 + #spaces <= limit then
    return { type = "entity", first = at - 1, last = at + 1 + #spaces, name = "_" .. spaces, symbol = ("\226\128\130"):rep(#spaces) }
  end
  local open = text:sub(at + 1, at + 1)
  if open == "(" or open == "[" then
    local mark = open == "(" and "\\)" or "\\]"
    local stop = find_mark(ctx, mark, at + 2)
    return stop and stop < limit and { type = "latex", first = at - 1, last = stop + 1 } or nil
  end
  local name, after
  for _, pattern in ipairs({ "^\\(there4)()", "^\\(sup[123])()", "^\\(frac[13][24])()" }) do
    if not name then name, after = text:match(pattern, at) end
  end
  if not known_entity(text, name, after, limit) then name, after = text:match("^\\(%a+)()", at) end
  if not name then return nil end
  after = math.min(after, limit + 1)
  name = text:sub(at + 1, after - 1)
  if known_entity(text, name, after, limit) then
    if after + 1 <= limit and text:sub(after, after + 1) == "{}" then after = after + 2 end
    return { type = "entity", first = at - 1, last = after - 1, name = name, symbol = entities[name] }
  end
  if text:sub(after, after) == "*" and after <= limit then after = after + 1 end
  if text:sub(after, after + 1) == "{}" and after < limit then
    after = after + 2
  else
    while true do
      local stop = text:match("^%[[^%[%]{}\n]*%]()", after) or text:match("^{[^{}\n]*}()", after)
      if not stop or stop > limit + 1 then break end
      after = stop
    end
  end
  return after - 1 <= limit and { type = "command", first = at - 1, last = after - 1, name = name } or nil
end

local function dollar(ctx, at, limit)
  local text = ctx.text
  if text:sub(at, at + 1) == "$$" then
    local _, stop = text:find("$$", at + 2, true)
    return stop and stop <= limit and { type = "latex", first = at - 1, last = stop } or nil
  end
  if at > ctx.start and text:sub(at - 1, at - 1) == "$" then return nil end
  if text:find("^[%s,;.$]", at + 1) then return nil end
  local stop = text:find("$", at + 1, true)
  if not stop or stop > limit or text:find("^[%s,.]", stop - 1) then return nil end
  local after = chars.at(text, stop + 1, limit)
  if #after == 1 and not after:find("[%s!\"#'(),.:;<>?@%[%]^`{}]") or #after > 1 and WORD[chars.class(after)] then return nil end
  return { type = "latex", first = at - 1, last = stop }
end

local function script(ctx, at, limit, char)
  local text = ctx.text
  if CLOSES[chars.class(chars.before(text, at, ctx.start))] then return nil end
  local kind, open = char == "_" and "subscript" or "superscript", text:sub(at + 1, at + 1)
  if open == "{" or open == "(" then
    local stop = balanced(ctx, at + 1, limit, open, open == "{" and "}" or ")")
    if not stop then return nil end
    local brace = open == "{"
    return {
      type = kind, first = at - 1, last = stop, inner_first = brace and at + 1 or at, inner_last = brace and stop - 1 or stop,
        braces = brace,
    }
  end
  if open == "*" and at < limit then return { type = kind, first = at - 1, last = at + 1, inner_first = at, inner_last = at + 1 } end
  local i, stop = text:match("^[+-]?()", at + 1), nil
  while i <= limit do
    local next_char = chars.at(text, i, limit)
    if WORD[chars.class(next_char)] then stop = i + #next_char - 1 elseif not next_char:find("^[.,\\]$") then break end
    i = i + #next_char
  end
  return stop and { type = kind, first = at - 1, last = stop, inner_first = at, inner_last = stop } or nil
end

local function code_call(ctx, at, limit)
  local text = ctx.text
  if joins_word(ctx, at) then return nil end
  local head = text:sub(at, at + NAME_LENGTH)
  local language, after = head:match("^src_([^%s%[{]+)()")
  if language then
    after = after + at - 1
    local headers
    if text:sub(after, after) == "[" then
      local stop = balanced(ctx, after, limit, "[", "]")
      if not stop then return nil end
      headers, after = text:sub(after + 1, stop - 1), stop + 1
    end
    if text:sub(after, after) ~= "{" then return nil end
    local stop = balanced(ctx, after, limit, "{", "}")
    if not stop then return nil end
    return {
      type = "source", first = at - 1, last = stop, language = language, headers = headers, value = text:sub(after + 1, stop - 1),
    }
  end
  local name, open = head:match("^call_([^%s%[(]+)()")
  if not name then return nil end
  open = open + at - 1
  if text:sub(open, open) == "[" then open = (balanced(ctx, open, limit, "[", "]") or limit) + 1 end
  if text:sub(open, open) ~= "(" then return nil end
  local stop = balanced(ctx, open, limit, "(", ")")
  if not stop then return nil end
  if text:sub(stop + 1, stop + 1) == "[" then stop = balanced(ctx, stop + 1, limit, "[", "]") or stop end
  return { type = "call", first = at - 1, last = stop, name = name }
end

local function object_at(ctx, at, limit)
  local text = ctx.text
  local char = text:sub(at, at)
  if char == "_" or char == "^" then
    return char == "_" and emphasis(ctx, at, limit, char) or script(ctx, at, limit, char)
  elseif EMPHASIS[char] then
    return emphasis(ctx, at, limit, char)
  elseif char == "[" then
    return square(ctx, at, limit)
  elseif char == "<" then
    return timestamp(ctx, at, limit) or angle(ctx, at, limit)
  elseif char == "\\" then
    return backslash(ctx, at, limit)
  elseif char == "$" then
    return dollar(ctx, at, limit)
  elseif char == "{" then
    local name, after = text:match("^{{{(%a[%w_-]*)()", at)
    if not name then return nil end
    local args
    if text:sub(after, after) == "(" then
      local stop = find_mark(ctx, ")}}}", after)
      if not stop then return nil end
      args, after = text:sub(after + 1, stop - 1), stop + 1
    end
    if text:sub(after, after + 2) ~= "}}}" or after + 2 > limit then return nil end
    return { type = "macro", first = at - 1, last = after + 2, name = name, args = args }
  elseif char == "@" then
    local backend, after = text:match("^@@([%w-]+):()", at)
    local stop = backend and find_mark(ctx, "@@", after)
    if not stop or stop >= limit then return nil end
    return { type = "snippet", first = at - 1, last = stop + 1, backend = backend, value = text:sub(after, stop - 1) }
  elseif char == "s" or char == "c" then
    return code_call(ctx, at, limit) or plain_link(ctx, at, limit)
  end
  return plain_link(ctx, at, limit)
end

parse = function(ctx, first, limit)
  local out, at = {}, first
  while at <= limit do
    at = ctx.text:find("[*/_^+=~%[<\\${@%a]", at)
    if not at or at > limit then break end
    local node = object_at(ctx, at, limit)
    if node and ctx.allowed[node.type] then
      if node.inner_first and not node.raw then
        node.children = ctx.depth < MAX_DEPTH and parse({
          text = ctx.text, start = node.inner_first + 1, pairs = ctx.pairs, marks = ctx.marks, unmatched = {}, unmatched_limit = {},
          allowed = both(ctx.allowed, INSIDE[node.type]), depth = ctx.depth + 1,
        }, node.inner_first + 1, node.inner_last) or {}
      end
      out[#out + 1] = node
      at = node.last + 1
    elseif ctx.text:find("^%a", at) then
      at = ctx.text:match("^%a%w*()", at)
    else
      at = at + 1
    end
  end
  return out
end

function M.positions(text)
  local starts = { 0 }
  for at in text:gmatch("\n()") do starts[#starts + 1] = at - 1 end
  return function(offset)
    local low, high = 1, #starts
    while low < high do
      local middle = math.ceil((low + high) / 2)
      if starts[middle] <= offset then low = middle else high = middle - 1 end
    end
    return low - 1, offset - starts[low]
  end
end

function M.parse(text, context)
  local allowed = assert(CONTEXTS[context or "paragraph"], "unknown context")
  return parse({ text = text, start = 1, pairs = {}, marks = {}, unmatched = {}, unmatched_limit = {}, allowed = allowed, depth = 0 }, 1,
    #text)
end

return M
