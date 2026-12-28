local datetree = require("straps-org.first_use")("datetree")

local M = {}

local function check(condition, message) if not condition then error("straps-org: " .. message, 0) end end

local FIELDS = { about = true, template = true, file = true, heading = true,
  after = true, datetree = true, place = true, clock = true, immediate = true,
  clock_in = true, jump = true, empty_lines = true }

local function check_tree(tree, where)
  if type(tree) == "boolean" then return end
  check(type(tree) == "table", where .. ".datetree must be true or a table")
  for name in pairs(tree) do
    check(name == "kind" or name == "pick" or name == "reversed", where .. ".datetree: unknown field " .. tostring(name))
  end
  local kind = tree.kind
  local own = type(kind) == "table" and vim.islist(kind) and #kind > 0
    and vim.iter(kind):all(function(each) return type(each) == "string" end)
  check(kind == nil or datetree.KINDS[kind] or own, where .. ".datetree.kind must be day, week, month or a list of date formats")
end

function M.check(capture)
  check(type(capture) == "table", "capture must be a table of keys and templates")
  local out = {}
  for keys, one in pairs(capture) do
    local where = "capture." .. tostring(keys)
    check(type(keys) == "string" and keys ~= "" and not keys:find("[%s%c]"), "capture: the keys must be text without spaces")
    if type(one) == "string" then one = { about = one } end
    check(type(one) == "table", where .. " must be a table, or the name of a group")
    for name in pairs(one) do check(FIELDS[name], where .. ": unknown field " .. tostring(name)) end
    check(type(one.about) == "string", where .. " needs about")
    local copy = vim.tbl_extend("force", {}, one)
    if one.template ~= nil then
      local kind = type(one.template)
      check(kind == "string" or kind == "function" or vim.islist(one.template),
        where .. ".template must be text, a list of lines or a function")
      if kind == "table" then copy.template = table.concat(one.template, "\n") end
      check(one.file == nil or type(one.file) == "string" or vim.is_callable(one.file), where .. ".file must be a path or a function")
      local heading = one.heading
      check(heading == nil or type(heading) == "string" or vim.is_callable(heading) or vim.islist(heading),
        where .. ".heading must be a title, a list of titles or a function")
      check(one.after == nil or type(one.after) == "string" and pcall(vim.regex, one.after), where .. ".after must be a pattern")
      check(one.place == nil or one.place == "first" or one.place == "last", where .. ".place must be first or last")
      check(not (one.after and (one.heading or one.datetree)), where .. " has after, so it cannot have heading or datetree")
      check(not (one.clock and (one.file or one.heading or one.after or one.datetree)),
        where .. " has clock, so it cannot have another target")
      check_tree(one.datetree or false, where)
      local empty = one.empty_lines
      if type(empty) == "number" then empty = { before = empty, after = empty } end
      check(empty == nil or type(empty) == "table", where .. ".empty_lines must be a number or a table with before and after")
      for name, count in pairs(empty or {}) do
        check((name == "before" or name == "after") and type(count) == "number" and count >= 0 and count <= 20 and count % 1 == 0,
          where .. ".empty_lines must hold numbers from 0 to 20 for before and after")
      end
      copy.empty_lines = empty
    end
    out[keys] = copy
  end
  for keys, one in pairs(out) do
    local is_group = false
    for other in pairs(out) do is_group = is_group or #other > #keys and vim.startswith(other, keys) end
    check(one.template ~= nil or is_group, ("capture.%s needs a template, or templates with keys that start with %s"):format(keys, keys))
  end
  return out
end

local SIMPLE = "tTuUnfFaAlLixckK"

local function next_token(text, at)
  local start = text:find("%", at, true)
  if not start then return { text = text:sub(at) }, #text + 1 end
  if start > at then
    local slashed = text:sub(start - 1, start - 1) == "\\"
    if slashed then return { text = text:sub(at, start - 2) .. "%" }, start + 1 end
    return { text = text:sub(at, start - 1) }, start
  end
  local rest = text:sub(start + 1)
  if rest:sub(1, 1) == "?" then return { kind = "cursor" }, start + 2 end
  local code = rest:match("^%b()")
  if code then return { kind = "lua", code = code:sub(2, -2) }, start + 1 + #code end
  local format = rest:match("^<([^>\n]+)>")
  if format then return { kind = "format", format = format }, start + 3 + #format end
  local file = rest:match("^%[([^%]\n]+)%]")
  if file then return { kind = "file", path = file }, start + 3 + #file end
  local number = rest:match("^\\(%d+)")
  if number then return { kind = "answer", number = tonumber(number) }, start + 2 + #number end
  local question, letter = rest:match("^%^{([^}\n]*)}([tTuUgGpCL]?)")
  if question then return { kind = "ask", question = question, letter = letter }, start + 4 + #question + #letter end
  letter = rest:match("^%^([tTuUgGCL])")
  if letter then return { kind = "ask", question = "", letter = letter }, start + 3 end
  letter = rest:sub(1, 1)
  if letter ~= "" and SIMPLE:find(letter, 1, true) then return { kind = "simple", letter = letter }, start + 2 end
  return { text = "%" }, start + 1
end

function M.tokens(text)
  local out, at = {}, 1
  while at <= #text do
    out[#out + 1], at = next_token(text, at)
  end
  return out
end

return M
