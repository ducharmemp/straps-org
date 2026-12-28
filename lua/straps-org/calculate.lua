local date = require("straps-org.date")
local decimal = require("straps-org.decimal")

local M = {}

local MOST_VALUES = 500000

local DEEPEST, LONGEST_NUMBER, UNSURE_DIGITS = 50, 100, 3
local NO_NUMBER = "a value there cannot be calculated with"
local MINUTES = decimal.index(1440)

local function refuse(message) error({ refused = message }, 0) end
local function fail(reason) error({ reason = reason or NO_NUMBER }, 0) end

M.refuse, M.fail = refuse, fail

local function value_of(number, is_whole) return { number = number, whole = is_whole and decimal.is_short_whole(number) or nil } end

local function whole(value) return { number = decimal.index(value), whole = true } end

M.whole = whole

local function cut(digits, power, keep)
  if keep < 0 then return "0", 0 end
  if #digits <= keep then return digits, power end
  local head = digits:sub(1, keep)
  if digits:byte(keep + 1) < 53 then return keep == 0 and "0" or head, power end
  local before, last, nines = head:match("^(%d*)([0-8])(9*)$")
  if last then return before .. last + 1 .. ("0"):rep(#nines), power end
  return "1" .. ("0"):rep(#head), power + 1
end

local function without_zeros(digits) return (digits:gsub("0+$", "")) end

local function scientific(digits, power, keep, step)
  digits, power = cut(digits, power, keep)
  local left = step and power % step or 0
  if step then digits = digits .. ("0"):rep(left + 1 - #digits) end
  local rest = without_zeros(digits:sub(left + 2))
  return digits:sub(1, left + 1) .. (rest ~= "" and "." .. rest or "") .. "e" .. power - left
end

local function plain(digits, power)
  if power < 0 then return "0." .. ("0"):rep(-power - 1) .. without_zeros(digits) end
  digits = digits .. ("0"):rep(power + 1 - #digits)
  return digits:sub(1, power + 1) .. "." .. without_zeros(digits:sub(power + 2))
end

local function fixed(digits, power, places)
  digits, power = cut(digits, power, power + 1 + places)
  if power < 0 then digits, power = ("0"):rep(-power) .. digits, 0 end
  digits = digits .. ("0"):rep(power + 1 + places - #digits)
  return digits:sub(1, power + 1) .. "." .. digits:sub(power + 2, power + 1 + places)
end

local function digits_at(number, places)
  return decimal.digits(number.slack and decimal.round(number, places, "half") or number)
end

local function whole_text(number)
  local digits, power = decimal.digits(number)
  return digits .. ("0"):rep(power + 1 - #digits)
end

local function shown_number(number, modes)
  local precision = modes.p or 12
  local kind, count = modes.style or "n", modes.style and modes.count or 8
  if number.n == 0 then
    if kind == "n" then return "0.", 0 end
    return kind == "f" and count ~= 0 and "0." .. ("0"):rep(math.abs(count)) or "0e0", 0
  end
  local all = decimal.digits(number)
  local _, before = digits_at(number, math.floor(-(number.slack or 0)))
  local sign, keep = decimal.sign(number) < 0 and "-" or "", count == 0 and precision or math.min(math.abs(count), precision)
  local digits, power = digits_at(number, keep - 1 - before)
  if kind == "f" then
    if count >= 0 and before < -count then return sign .. scientific(digits, power, keep), power + 1 - keep end
    digits, power = digits_at(number, math.abs(count))
    return sign .. fixed(digits, power, math.abs(count)), -math.abs(count)
  end
  if kind == "s" then return sign .. scientific(digits, power, keep), power + 1 - keep end
  if kind == "e" then return sign .. scientific(digits, power, keep, 3), power + 1 - keep end
  local last = power + 1 - math.min(#all, keep)
  digits, power = cut(digits, power, keep)
  if power < -2 or power >= precision then return sign .. scientific(digits, power, keep), last end
  return sign .. plain(digits, power), last
end

local FLAGS = { L = "L (Lisp)", S = "S (symbolic)", F = "F (fractions)", u = "u (units)" }

local function read_format(text)
  local spec
  local from, to, flags, width, precision, kind = 1, nil, nil, nil, nil, nil
  local before, after, target = {}, {}, nil
  target = before
  while from <= #text do
    local char = text:sub(from, from)
    if text:sub(from, from + 1) == "%%" then
      target[#target + 1], from = "%", from + 2
    elseif char == "%" then
      if spec then refuse("a format has one value, not two") end
      from, to, flags, width, precision, kind = text:find("^%%([-+ 0]*)(%d*)%.?(%d*)(%a?)", from)
      if not kind or not kind:find("[dieEfgGxXos]") then refuse("the format " .. text .. " is not known. Use one like %.2f") end
      if #width > 2 or #precision > 2 or #flags > 5 then refuse("the width or the number of digits in " .. text .. " is above 99") end
      if text:sub(from, to):find("%.%a$") then precision = "0" end
      spec = { flags = flags, width = width, precision = precision, kind = kind }
      from, target = to + 1, after
    elseif char:find("[%w|;]") then
      refuse(("the format %s has letters or signs beside the value. Write the unit in the title of the column"):format(text))
    else
      target[#target + 1], from = char, from + 1
    end
  end
  if not spec then refuse("the format " .. text .. " has no value such as %.2f") end
  spec.before, spec.after = table.concat(before), table.concat(after)
  return spec
end

function M.modes(text)
  local out, at = {}, 1
  while true do
    at = text:find("%S", at)
    if not at then return out end
    local kind, count, after = text:match("^([pnsef])(%-?%d+)()", at)
    local char = text:sub(at, at)
    if kind then
      count = tonumber(count)
      if kind == "p" then
        if count > 12 or count < 1 then refuse(("p%d is not possible: p takes 1 to 12 digits"):format(count)) end
        out.p = count
      else
        if math.abs(count) > 99 or count < 0 and kind ~= "f" then refuse(("the mode %s%d is not known"):format(kind, count)) end
        out.style, out.count = kind, count
      end
      at = after
    elseif char:find("[DRENTtU]") then
      if char == "T" or char == "t" or char == "U" then out.time = char else out[char] = true end
      at = at + 1
    elseif FLAGS[char] then
      refuse(("the mode %s is not supported"):format(FLAGS[char]))
    elseif char:find("%w") then
      refuse(("the mode %s after ; is not known"):format(text:match("%w+", at)))
    else
      out.format = read_format(vim.trim(text:sub(at)))
      if out.time and out.time ~= "t" then refuse("T and U write a time, so they take no format") end
      return out
    end
  end
end

local function starts_like_number(text) return text:find("^[-+]?%.?%d") ~= nil end

local STAMP = "[<%[]%d%d%d%d%-%d%d%-%d%d[^%]>]*[%]>]"

local function number_of(text)
  local number, problem = decimal.parse(text)
  if number then return { number = number, whole = text:find("^[-+]?%d+$") and decimal.is_short_whole(number) or nil } end
  return problem and { problem = problem } or nil
end

local function time_of(text)
  local sign, hours, minutes, seconds = text:match("(%-?)(%d+):(%d+):(%d+)")
  if not hours and not text:find(STAMP) then sign, hours, minutes = text:match("(%-?)(%d+):(%d+)") end
  if not hours then return nil end
  if #minutes ~= 2 or minutes > "59" or seconds and (#seconds ~= 2 or seconds > "59") then fail() end
  local size, problem = decimal.parse(hours)
  if not size then fail(problem) end
  local total = decimal.sum({ decimal.multiply(size, decimal.index(3600)), decimal.multiply(decimal.parse(minutes), decimal.index(60)),
    decimal.parse(seconds or "0") })
  return value_of(sign == "-" and decimal.negated(total) or total, true)
end

local function holds_more_than_a_time(text)
  local _, stop = text:find("%d:%d%d")
  if not stop then return false end
  return text:find("%d:%d%d", stop + 1) ~= nil or text:find("%d%d%d%d%-%d%d%-%d%d") ~= nil or text:find("%f[%d]%d+%s*d%f[%W]") ~= nil
end

local function date_of(text)
  local first = text:sub(1, 1)
  if first ~= "<" and first ~= "[" then return nil end
  local found = date.parse(text)
  if not found or found.stop or found.first ~= 0 or found.last ~= #text or not found.valid then return nil end
  local minutes = date.day_number(found.year, found.month, found.day) * 1440 + (found.hour or 0) * 60 + (found.minute or 0)
  return { date = decimal.index(minutes), clock = found.hour ~= nil }
end

function M.is_number(text) return #text <= LONGEST_NUMBER and number_of(text) ~= nil end

local function numeric(value)
  if value.nan and not value.text then error({ reason = NO_NUMBER, nan = true }, 0) end
  if not value.number then fail(value.problem) end
  return value
end

local function days_of(minutes, is_whole)
  local out = value_of(decimal.divide(minutes, MINUTES), is_whole)
  out.minutes = minutes
  return out
end

local function minutes_of(value) return value.minutes or decimal.multiply(numeric(value).number, MINUTES) end

local function product(a, b)
  numeric(a)
  numeric(b)
  local is_whole = a.whole and b.whole
  if a.minutes and not b.minutes then return days_of(decimal.multiply(a.minutes, b.number), is_whole) end
  if b.minutes and not a.minutes then return days_of(decimal.multiply(a.number, b.minutes), is_whole) end
  return value_of(decimal.multiply(a.number, b.number), is_whole)
end

local function quotient(a, b)
  numeric(a)
  numeric(b)
  local is_whole = a.whole and b.whole
  if b.minutes then return value_of(decimal.divide(minutes_of(a), b.minutes), is_whole) end
  if a.minutes then return days_of(decimal.divide(a.minutes, b.number), is_whole) end
  return value_of(decimal.divide(a.number, b.number), is_whole)
end

function M.cell(text, modes, in_range)
  local value
  if text == "#ERROR" then fail("a field there shows #ERROR") end
  if text == "" then
    if modes.E and not modes.N then value = { nan = true }
    elseif in_range and not modes.E then return nil
    else value = whole(0) end
    value.raw = ""
    return value
  end
  local short = #text <= LONGEST_NUMBER
  value = short and number_of(text)
  if value then
    value.raw = text
    return value
  end
  local flagged = modes.N or modes.time
  local day, is_several = short and date_of(text), nil
  if modes.time then
    if not short and text:find("%d:%d") then fail() end
    local seconds = short and time_of(text)
    is_several = short and holds_more_than_a_time(text)
    if seconds then
      seconds.several = is_several
      return seconds
    end
  end
  if day or short and text:find("^[-+]?[%d.]+%%$") then
    if flagged then fail() end
    local share = not day and number_of(text:sub(1, -2))
    value = day or share and share.problem and share or share and quotient(share, whole(100)) or { text = text }
  elseif flagged then
    if starts_like_number(text) then fail() end
    return { number = decimal.ZERO, whole = true, several = is_several }
  else
    local is_long_number = not short and starts_like_number(text) and not text:find("[^%d.]", 2)
    value = { text = text, problem = is_long_number and decimal.REASONS.digits or nil }
  end
  value.raw = text
  return value
end

local function is_midnight(minutes) return decimal.remainder(minutes, MINUTES).n == 0 end

local function add(a, b, sign)
  if a.date and b.date then
    if sign > 0 then fail() end
    local minutes = decimal.subtract(a.date, b.date)
    return days_of(minutes, is_midnight(minutes))
  elseif a.date or b.date then
    if b.date and sign < 0 then fail() end
    local day, other = a.date and a or b, a.date and b or a
    local more = minutes_of(other)
    local minutes = decimal.add(day.date, sign < 0 and decimal.negated(more) or more)
    if minutes.n ~= 0 and decimal.magnitude(minutes) >= 15 then fail("a date is too far away") end
    return { date = minutes, clock = day.clock or not is_midnight(minutes) }
  end
  numeric(a)
  numeric(b)
  local is_whole, run = a.whole and b.whole, sign < 0 and decimal.subtract or decimal.add
  if a.minutes or b.minutes then return days_of(run(minutes_of(a), minutes_of(b)), is_whole) end
  return value_of(run(a.number, b.number), is_whole)
end

local function truth(value) return numeric(value).number.n ~= 0 end

local function yes(condition) return whole(condition and 1 or 0) end

local function bare(text) return text:match("^%((.*)%)$") or text end

local function equal(a, b)
  if a.text and b.text then
    local one, other = bare(a.text), bare(b.text)
    local is_spelled = (a.spelled or a.text) == (b.spelled or b.text)
    return one == other or is_spelled or a.nan and other == "nan" or b.nan and one == "nan" or false
  end
  if a.nan or b.nan then fail() end
  if a.date and b.date then return decimal.compare(a.date, b.date) == 0 end
  if a.number and b.number then return decimal.compare(a.number, b.number) == 0 end
  if a.list or b.list or a.date or b.date then fail() end
  if a.problem and not b.text or b.problem and not a.text then fail(a.problem or b.problem) end
  return false
end

local function same(a, b)
  for text, number in pairs({ [a] = b, [b] = a }) do
    if text.text and not text.quoted and number.number and starts_like_number(text.text) then fail() end
  end
  return equal(a, b)
end

local COMPARE = {
  ["=="] = same,
  ["="] = same,
  ["!="] = function(a, b) return not same(a, b) end,
}
for name, run in pairs({
  ["<"] = function(order) return order < 0 end,
  [">"] = function(order) return order > 0 end,
  ["<="] = function(order) return order <= 0 end,
  [">="] = function(order) return order >= 0 end,
}) do
  COMPARE[name] = function(a, b)
    if a.date and b.date then return run(decimal.compare(a.date, b.date)) end
    return run(decimal.compare(numeric(a).number, numeric(b).number))
  end
end

local function remainder(a, b)
  return value_of(decimal.remainder(numeric(a).number, numeric(b).number), a.whole and b.whole or a.whole and a.number.n == 0)
end

local FUNCTIONS, KINDS = {}, {}

for kind, names in pairs({
  exact = "+ - * % \\ ! abs sign sqr fact lnot mod min max floor ceil trunc round vsum vmin vmax vmedian vprod vcount vlen "
    .. "string typeof lookup lookup_last",
  rounded = "/ ^ sqrt vmean vvar vpvar vsdev vpsdev vhmean vgmean exp ln log log10 sin cos tan arcsin arccos arctan arctan2",
}) do
  for name in names:gmatch("%S+") do KINDS[name] = kind end
end
M.KINDS = KINDS

local function power(a, b)
  if numeric(b).number.slack or not decimal.is_whole(b.number) then return value_of(decimal.fraction_power(numeric(a).number, b.number)) end
  return value_of(decimal.power(numeric(a).number, b.number), a.whole and b.whole or a.number.n == 0 and b.number.n == 0)
end

local MATH = {
  ["+"] = function(a, b) return add(a, b, 1) end,
  ["-"] = function(a, b) return add(a, b, -1) end,
  ["*"] = product,
  ["/"] = quotient,
  ["%"] = remainder,
  ["\\"] = function(a, b) return value_of(decimal.whole_quotient(numeric(a).number, numeric(b).number), true) end,
  ["^"] = power,
}

local function negative(value)
  numeric(value)
  return { number = decimal.negated(value.number), whole = value.whole, minutes = value.minutes and decimal.negated(value.minutes) }
end

local function flat(args, pause)
  local out = {}
  for _, value in ipairs(args) do
    pause()
    if value.list then vim.list_extend(out, value.list) else out[#out + 1] = value end
  end
  return out
end

local function each_number(args, pause)
  local out = flat(args, pause)
  for _, value in ipairs(out) do
    pause()
    numeric(value)
  end
  return out
end

local function all_whole(values, pause)
  for _, value in ipairs(values) do
    pause()
    if not value.whole then return false end
  end
  return true
end

local function numbers_of(values, pause)
  local out = {}
  for index, value in ipairs(values) do
    pause()
    out[index] = value.number
  end
  return out
end

local function sum(values, pause)
  local has_minutes = false
  for _, value in ipairs(values) do
    pause()
    has_minutes = has_minutes or value.minutes ~= nil
  end
  if not has_minutes then return value_of(decimal.sum(numbers_of(values, pause), pause), all_whole(values, pause)) end
  local minutes = {}
  for index, value in ipairs(values) do
    pause()
    minutes[index] = minutes_of(value)
  end
  return days_of(decimal.sum(minutes, pause), all_whole(values, pause))
end

local function some(values, least) if #values < (least or 1) then fail() end return values end

local function mean(values, pause) return quotient(sum(some(values), pause), whole(#values)) end

local function spread(less, is_root)
  return { 0, 99, function(args, _, pause)
    local values = some(each_number(args, pause), less + 1)
    local found = decimal.variance(numbers_of(values, pause), less, pause)
    local has_whole_mean = all_whole(values, pause) and mean(values, pause).whole
    return value_of(is_root and decimal.square_root(found) or found, has_whole_mean)
  end }
end

local function extreme(wanted)
  return function(args, _, pause)
    local out
    for _, value in ipairs(some(each_number(args, pause))) do
      pause()
      if not out or decimal.order(value.number, out.number) == wanted then out = value end
    end
    return { number = out.number, whole = out.whole, minutes = out.minutes }
  end
end

local LARGEST, SMALLEST = extreme(1), extreme(-1)

FUNCTIONS.vsum = { 0, 99, function(args, _, pause) return sum(each_number(args, pause), pause) end }
FUNCTIONS.vmean = { 0, 99, function(args, _, pause) return mean(each_number(args, pause), pause) end }
FUNCTIONS.vmax, FUNCTIONS.vmin = { 0, 99, LARGEST }, { 0, 99, SMALLEST }
FUNCTIONS.vprod = { 0, 99, function(args, _, pause)
  local values = each_number(args, pause)
  return value_of(decimal.product(numbers_of(values, pause), pause), all_whole(values, pause))
end }
FUNCTIONS.vmedian = { 0, 99, function(args, _, pause)
  local values = some(each_number(args, pause))
  table.sort(values, function(a, b)
    pause()
    return decimal.order(a.number, b.number) < 0
  end)
  local middle = math.floor(#values / 2)
  if #values % 2 == 1 then
    local found = values[middle + 1]
    return { number = found.number, whole = found.whole, minutes = found.minutes }
  end
  return mean({ values[middle], values[middle + 1] }, pause)
end }

local function counted(args, _, pause)
  local out = flat(args, pause)
  for _, value in ipairs(out) do
    pause()
    if value.date or value.text and value.text:find("[%c%p]") and not value.text:find("^[%w_ \128-\255]+$") then fail() end
  end
  return whole(#out)
end

FUNCTIONS.vcount, FUNCTIONS.vlen = { 0, 99, counted }, { 0, 99, counted }
FUNCTIONS.vvar = spread(1, false)
FUNCTIONS.vpvar = spread(0, false)
FUNCTIONS.vsdev = spread(1, true)
FUNCTIONS.vpsdev = spread(0, true)
FUNCTIONS.vgmean = { 0, 99, function(args, _, pause)
  local values = some(each_number(args, pause))
  return value_of(decimal.geometric_mean(numbers_of(values, pause), pause), all_whole(values, pause))
end }
FUNCTIONS.vhmean = { 0, 99, function(args, _, pause)
  local values, shares = some(each_number(args, pause)), {}
  for index, value in ipairs(values) do
    pause()
    shares[index] = quotient(whole(1), value)
  end
  return quotient(whole(#values), sum(shares, pause))
end }

FUNCTIONS.max, FUNCTIONS.min = { 1, 99, LARGEST, single = true }, { 1, 99, SMALLEST, single = true }
FUNCTIONS.abs = { 1, 1, function(args) return decimal.sign(numeric(args[1]).number) < 0 and negative(args[1]) or args[1] end }
FUNCTIONS.sign = { 1, 1, function(args) return whole(decimal.sign(numeric(args[1]).number)) end }
FUNCTIONS.sqr = { 1, 1, function(args) return MATH["*"](args[1], args[1]) end }
FUNCTIONS.sqrt = { 1, 1, function(args) return value_of(decimal.square_root(numeric(args[1]).number), args[1].whole) end }
FUNCTIONS.fact = { 1, 1, function(args) return value_of(decimal.factorial(numeric(args[1]).number), args[1].whole) end }
FUNCTIONS.lnot = { 1, 1, function(args) return yes(not truth(args[1])) end }
FUNCTIONS.mod = { 2, 2, function(args) return remainder(args[1], args[2]) end }
FUNCTIONS.exp = { 1, 1, function(args)
  local value = numeric(args[1])
  return value_of(decimal.exponential(value.number), value.whole)
end }

local function logarithm(value, base)
  numeric(value)
  return value_of(decimal.logarithm(value.number, base and numeric(base).number), value.whole and (not base or base.whole))
end

FUNCTIONS.ln = { 1, 1, function(args) return logarithm(args[1]) end }
FUNCTIONS.log = { 1, 2, function(args) return logarithm(args[1], args[2]) end }
FUNCTIONS.log10 = { 1, 1, function(args) return logarithm(args[1], whole(10)) end }

local function rounding(mode)
  return { 1, 2, function(args)
    local value, places = numeric(args[1]), args[2] or whole(0)
    if not numeric(places).whole then fail() end
    local count = decimal.to_index(places.number)
    if math.abs(count) > 99 then fail() end
    return value.whole and value or value_of(decimal.round(value.number, count, mode), true)
  end }
end

FUNCTIONS.floor, FUNCTIONS.ceil = rounding("floor"), rounding("ceil")
FUNCTIONS.trunc, FUNCTIONS.round = rounding("trunc"), rounding("half")

local function turned(run)
  return { 1, 1, function(args, modes)
    local value = numeric(args[1])
    local out = run(value.number, modes.R or false)
    return value_of(out, value.whole or modes.R and out.n == 0 and value.number.n ~= 0)
  end }
end

FUNCTIONS.sin, FUNCTIONS.cos, FUNCTIONS.tan = turned(decimal.sine), turned(decimal.cosine), turned(decimal.tangent)

local function angle(run)
  return { 1, 1, function(args, modes)
    local value = numeric(args[1])
    local out = value_of(run(value.number, modes.R or false))
    out.whole = not modes.R and value.whole and decimal.is_whole(out.number) or nil
    return out
  end }
end

FUNCTIONS.arcsin, FUNCTIONS.arccos = angle(decimal.arc_sine), angle(decimal.arc_cosine)
FUNCTIONS.arctan = angle(function(number, is_radians) return decimal.arc_tangent(number, decimal.ONE, is_radians) end)
FUNCTIONS.arctan2 = { 2, 2, function(args, modes)
  return value_of(decimal.arc_tangent(numeric(args[1]).number, numeric(args[2]).number, modes.R or false))
end }
FUNCTIONS.string = { 1, 1, function(args)
  if args[1].text then return { text = args[1].text } end
  fail()
end }
FUNCTIONS.typeof = { 1, 1, function(args)
  local value = args[1]
  if value.nan then return whole(12) end
  if value.text and not value.quoted then return whole(100) end
  return whole(numeric(value).whole and 1 or 3)
end, sees_nan = true }

local function lookup(from_end)
  return { 2, 3, function(args, _, pause)
    local wanted, places, results = args[1], args[2], args[3] or args[2]
    if not places.list or not results.list then refuse("lookup takes a value and two ranges") end
    if #places.list ~= #results.list then refuse("the two ranges of lookup have different sizes. With empty cells, add ;E") end
    local first, last, step = 1, #places.list, 1
    if from_end then first, last, step = last, first, -1 end
    for index = first, last, step do
      pause()
      local place = places.list[index]
      local comparable = not place.nan and not wanted.nan and (place.date ~= nil) == (wanted.date ~= nil)
      if comparable and equal(wanted, place) then return results.list[index] end
    end
    fail()
  end, keeps = true }
end

FUNCTIONS.lookup, FUNCTIONS.lookup_last = lookup(false), lookup(true)

M.names = vim.tbl_keys(FUNCTIONS)
vim.list_extend(M.names, { "if", "remote" })
table.sort(M.names)

local HINTS = {
  taylor = "algebra is not supported", deriv = "algebra is not supported", integ = "algebra is not supported",
  solve = "algebra is not supported", now = "the time of day changes the result at each calculation. Write the date in a cell",
  sum = "use vsum", mean = "use vmean", count = "use vcount", average = "use vmean", avg = "use vmean", ceiling = "use ceil",
}

local SIGNS = { "==", "!=", "<=", ">=", "&&", "||" }

function M.number_at(text, at)
  local digits, stop = text:match("^(%d+%.?%d*[eE][-+]?%d+)()", at)
  if not digits then digits, stop = text:match("^(%d+%.?%d*)()", at) end
  if not digits then digits, stop = text:match("^(%.%d+)()", at) end
  return digits, stop
end

local function read_tokens(text, reader)
  local out, at = {}, 1
  local function push(token)
    token.at = at
    out[#out + 1] = token
  end
  while true do
    at = text:find("%S", at)
    if not at then break end
    local char, pair = text:sub(at, at), text:sub(at, at + 1)
    local word, after = text:match("^([%a_\128-\255][%w_\128-\255]*)()", at)
    local digits, stop = M.number_at(text, at)
    local node, next_at = reader.at(at)
    if node then
      push({ kind = "node", node = node })
      at = next_at
    elseif digits then
      if text:find("^:%d", stop) then
        refuse(("a time such as %s stands in a cell, not in a formula. For seconds write a number"):format(text:match("^[%d:]+", at)))
      end
      if text:find("^[%d._]", stop) then refuse(("%s is not a number"):format(text:match("^[%w._]+", at))) end
      push({ kind = "number", value = number_of(digits) })
      at = stop
    elseif char == '"' then
      local close = text:find('["\\]', at + 1)
      while close and text:sub(close, close) ~= '"' do close = text:find('["\\]', close + 2) end
      if not close then refuse('a " is missing') end
      push({ kind = "quoted", from = at + 1, to = close - 1 })
      at = close + 1
    elseif char == "@" or char == "$" then
      refuse(("%s is not a field"):format(text:match("^%S+", at)))
    elseif word then
      if word == "remote" and text:find("^%s*%(", after) then
        refuse("remote takes the name of a table and a field, for example remote(prices, @2$3)")
      end
      push({ kind = "word", text = word })
      at = after
    elseif vim.list_contains(SIGNS, pair) then
      push({ kind = pair })
      at = at + 2
    elseif char:find("[-+*/%%\\^!<>=?:(),]") then
      push({ kind = char })
      at = at + 1
    elseif char == "[" or char == "]" then
      refuse("a list such as [1,2] is not supported. Write a range")
    else
      refuse(("%s is not understood"):format(text:sub(at, at + 9)))
    end
  end
  push({ kind = "end" })
  return out
end

local LEVELS = {
  { ["||"] = "or" }, { ["&&"] = "and" }, { ["=="] = 1, ["="] = 1, ["!="] = 1, ["<"] = 1, [">"] = 1, ["<="] = 1, [">="] = 1 },
  { ["+"] = 1, ["-"] = 1 }, { ["/"] = 1, ["%"] = 1, ["\\"] = 1 }, { ["*"] = 1 },
}
local COMPARISONS = 3

local function starts_value(token)
  return token.kind == "number" or token.kind == "quoted" or token.kind == "node" or token.kind == "word" or token.kind == "("
end

local WORDS = { pi = decimal.PI, e = decimal.EULER }

function M.read(text, reader)
  if text:find("^%s*'") then refuse("Emacs Lisp is not run. Use the functions of formulas, for example lookup()") end
  if text:find("%z") then refuse("the formula holds a NUL byte") end
  local tokens, at, depth, notes = read_tokens(text, reader), 1, 0, {}
  local expression, level

  local function take(kind)
    if tokens[at].kind ~= kind then return false end
    at = at + 1
    return true
  end
  local function need(kind) if not take(kind) then refuse(('a "%s" is missing'):format(kind)) end end
  local function deeper(run)
    depth = depth + 1
    if depth > DEEPEST then refuse(("the formula is nested deeper than %d"):format(DEEPEST)) end
    local out = run()
    depth = depth - 1
    return out
  end

  local function call(name)
    local args = {}
    if not take(")") then
      repeat args[#args + 1] = expression() until not take(",")
      need(")")
    end
    if name == "if" then
      if #args ~= 3 then refuse("if takes a condition and two results") end
      return { op = "if", args[1], args[2], args[3] }
    end
    local known = FUNCTIONS[name]
    if not known then
      refuse(("there is no function %s%s"):format(name, HINTS[name] and ": " .. HINTS[name] or ""))
    end
    if #args < known[1] or #args > known[2] then
      refuse(("%s takes %s"):format(name, known[1] == known[2] and (known[1] == 1 and "one value" or known[1] .. " values")
        or ("%d to %d values"):format(known[1], known[2])))
    end
    return { op = "call", run = known[3], keeps = known.keeps, single = known.single, sees_nan = known.sees_nan, args = args }
  end

  local function primary()
    local token = tokens[at]
    at = at + 1
    if token.kind == "number" then return { op = "value", value = token.value } end
    if token.kind == "node" then return token.node end
    if token.kind == "quoted" then return reader.quoted(token.from, token.to) end
    if token.kind == "(" then
      local inner = expression()
      need(")")
      return inner
    end
    if token.kind == "word" then
      if take("(") then return call(token.text) end
      local words = { token.text }
      while tokens[at].kind == "word" and tokens[at + 1].kind ~= "(" do
        if token.text == "mod" or tokens[at].text == "mod" then refuse("write mod(a, b) or a % b") end
        words[#words + 1], at = tokens[at].text, at + 1
      end
      if tokens[at].kind == "word" and tokens[at].text == "mod" then refuse("write mod(a, b) or a % b") end
      if #words > 1 then return { op = "value", value = { text = table.concat(words, " ") } } end
      if token.text == "mod" then refuse("write mod(a, b) or a % b") end
      if token.text == "nan" or token.text == "inf" then return { op = "value", value = { nan = true } } end
      if WORDS[token.text] then return { op = "value", value = value_of(WORDS[token.text]) } end
      return { op = "value", value = { text = token.text } }
    end
    refuse(token.kind == "end" and "the formula ends too early" or ("%s has no value before it"):format(token.kind))
  end

  local unary
  local function share_sign()
    if tokens[at].kind ~= "%" then return false end
    local after = tokens[at + 1]
    if after.kind == "+" or after.kind == "-" then refuse("write (5%) + 1 with parentheses: without them it means a remainder") end
    return not starts_value(after) and after.kind ~= "!"
  end

  local function raised()
    local base = primary()
    while tokens[at].kind == "!" or share_sign() do
      if take("!") then
        base = { op = "call", run = FUNCTIONS.fact[3], args = { base } }
      else
        at = at + 1
        if share_sign() then refuse("two % signs in a row have no meaning") end
        base = { op = "math", run = MATH["/"], base, { op = "value", value = whole(100) } }
      end
    end
    if take("^") then return { op = "math", run = MATH["^"], base, deeper(unary) } end
    return base
  end

  unary = function()
    if take("-") then return { op = "minus", deeper(unary) } end
    if take("+") then return deeper(unary) end
    if take("!") then return { op = "not", deeper(unary) } end
    return raised()
  end

  level = function(number)
    if number > #LEVELS then return unary() end
    local left = level(number + 1)
    while true do
      local kind = tokens[at].kind
      if number == #LEVELS and starts_value(tokens[at]) then
        if tokens[at].kind == "word" and tokens[at].text == "mod" then refuse("write mod(a, b) or a % b") end
        left = { op = "math", run = MATH["*"], times = true, left, level(number + 1) }
      elseif LEVELS[number][kind] then
        at = at + 1
        local right = level(number + 1)
        if number == COMPARISONS then
          local sign = kind:sub(1, 1)
          if left.op == "compare" then
            if not (sign == left.sign and (sign == "<" or sign == ">")) then
              refuse("comparisons in a row are possible only as a < b < c or a > b > c")
            end
            left = { op = "and", left, { op = "compare", run = COMPARE[kind], sign = sign, left[2], right } }
            left.sign = sign
          elseif left.op == "and" and left.sign then
            if sign ~= left.sign then refuse("comparisons in a row are possible only as a < b < c or a > b > c") end
            left = { op = "and", sign = sign, left, { op = "compare", run = COMPARE[kind], sign = sign, left[2][2], right } }
          else
            left = { op = "compare", run = COMPARE[kind], sign = sign, left, right }
          end
        elseif number <= 2 then
          left = { op = LEVELS[number][kind], left, right }
        else
          if kind == "/" and right.times then notes.precedence = true end
          left = { op = "math", run = MATH[kind], times = kind == "*" or nil, left, right }
        end
      else
        break
      end
    end
    return left
  end

  expression = function()
    return deeper(function()
      local test = level(1)
      if not take("?") then
        return { op = "group", test }
      end
      local first = expression()
      need(":")
      return { op = "if", test, first, expression() }
    end)
  end

  local out = expression()
  if tokens[at].kind ~= "end" then
    refuse(tokens[at].kind == ")" and 'a "(" is missing' or tokens[at].kind == ":" and "A:B is not a range. Write $1..$3"
      or ("%s is at a wrong place"):format(tokens[at].text or tokens[at].kind))
  end
  return out, notes
end

local function without_text(value)
  if not value.raw then return value end
  local out = vim.tbl_extend("force", value, {})
  out.raw = nil
  return out
end

local function value_or_nan(node, context)
  local ok, value = pcall(M.evaluate, node, context)
  if ok then return value end
  if type(value) == "table" and value.nan then return { nan = true } end
  error(value, 0)
end

function M.evaluate(node, context)
  local op = node.op
  context.step()
  if op == "value" then return node.value end
  if op == "group" then return M.evaluate(node[1], context) end
  if op == "if" then return M.evaluate(truth(M.evaluate(node[1], context)) and node[2] or node[3], context) end
  if op == "math" then return node.run(M.evaluate(node[1], context), M.evaluate(node[2], context)) end
  if op == "minus" then return negative(M.evaluate(node[1], context)) end
  if op == "not" then return yes(not truth(M.evaluate(node[1], context))) end
  if op == "compare" then return yes(node.run(M.evaluate(node[1], context), M.evaluate(node[2], context))) end
  if op == "and" or op == "or" then
    local left = M.evaluate(node[1], context)
    if truth(left) == (op == "or") then return without_text(left) end
    local right = M.evaluate(node[2], context)
    truth(right)
    return without_text(right)
  end
  if op == "call" then
    local args, size = {}, 0
    for index, each in ipairs(node.args) do
      args[index] = node.sees_nan and value_or_nan(each, context) or M.evaluate(each, context)
      if node.single and args[index].list then fail() end
      size = size + (args[index].list and #args[index].list or 0)
    end
    if size > MOST_VALUES then refuse(("a function takes at most %d values"):format(MOST_VALUES)) end
    context.step(size)
    local out = node.run(args, context.modes, context.pause)
    return node.keeps and out or without_text(out)
  end
  return node.read(context)
end

local function shortest(number)
  local all, before = decimal.digits(number)
  local most = before < 15 and 15 or 17
  local digits, power = digits_at(number, most - 1 - before)
  local precision = (number.n == 0 or power >= -2 and power < 12) and most or math.min(#digits, most)
  local last = power + 1 - math.min(#all, most)
  digits, power = cut(digits, power, most)
  digits = without_zeros(digits)
  local sign = decimal.sign(number) < 0 and "-" or ""
  if number.n == 0 then return "0", 0 end
  if power < -4 or power >= precision then
    local rest = #digits > 1 and "." .. digits:sub(2) or ""
    return ("%s%s%se%s%02d"):format(sign, digits:sub(1, 1), rest, power < 0 and "-" or "+", math.abs(power)), last
  end
  return sign .. (plain(digits, power):gsub("%.$", "")), last
end

local function exponent_text(digits, power, keep, is_short)
  digits, power = cut(digits, power, keep)
  digits = is_short and without_zeros(digits) or digits:sub(1, keep) .. ("0"):rep(keep - #digits)
  local rest = #digits > 1 and "." .. digits:sub(2) or ""
  return ("%s%se%s%02d"):format(digits:sub(1, 1), rest, power < 0 and "-" or "+", math.abs(power))
end

local function padded(text, sign, format)
  local missing = (tonumber(format.width) or 0) - #text - #sign
  if missing <= 0 then return sign .. text end
  if format.flags:find("-", 1, true) then return sign .. text .. (" "):rep(missing) end
  if format.flags:find("0", 1, true) then return sign .. ("0"):rep(missing) .. text end
  return (" "):rep(missing) .. sign .. text
end

local function whole_part(number) return decimal.round(number, 0, "trunc") end

local function text_with_places(digits, power, places) return (fixed(digits, power, places):gsub("%.$", "")) end

local function in_general(digits, power, keep)
  keep = math.max(keep, 1)
  local short, following = cut(digits, power, keep)
  if following < -4 or following >= keep then return exponent_text(digits, power, keep, true) end
  return (plain(without_zeros(short), following):gsub("%.$", ""))
end

local function formatted(value, format)
  local kind, number, out, last = format.kind, value.number, nil, nil
  if kind == "s" then
    local left, limit = format.flags:find("-", 1, true) and "-" or "", format.precision ~= "" and "." .. format.precision or ""
    out = value.shown
    if not out and value.whole then out = (decimal.sign(number) < 0 and "-" or "") .. whole_text(number) end
    if not out then out, last = shortest(number) end
    return format.before .. ("%" .. left .. format.width .. limit .. "s"):format(out) .. format.after, last
  end
  local is_cut = not kind:find("[eEfgG]")
  if is_cut then number = whole_part(number) end
  local plus = format.flags:find("+", 1, true) and "+" or format.flags:find(" ", 1, true) and " " or ""
  local sign = decimal.sign(number) < 0 and "-" or plus
  if kind:find("[xXo]") then
    local filled = { flags = format.flags:gsub("-", ""), width = format.width }
    out = padded((sign == "-" and "-" or "") .. decimal.in_base(number, kind == "o" and 8 or 16), "", filled)
    if kind == "X" then out = out:upper() end
    return format.before .. out .. format.after, 0, true
  end
  local digits, power = decimal.digits(number)
  local places = tonumber(format.precision) or 6
  if is_cut then
    out, last = whole_text(number), 0
  elseif kind == "f" then
    digits, power = digits_at(number, places)
    out, last = text_with_places(digits, power, places), -places
  elseif kind == "e" or kind == "E" then
    digits, power = digits_at(number, places - power)
    out, last = exponent_text(digits, power, places + 1), power - places
  else
    last = power + 1 - math.min(math.max(places, 1), #digits)
    digits, power = digits_at(number, math.max(places, 1) - 1 - power)
    out = in_general(digits, power, places)
  end
  if kind == "E" or kind == "G" then out = out:upper() end
  return format.before .. padded(out, sign, format) .. format.after, last, is_cut
end

local function clock_text(number, kind)
  local size = whole_part(decimal.sign(number) < 0 and decimal.negated(number) or number)
  local hour = decimal.index(3600)
  local hours, seconds = decimal.whole_quotient(size, hour), decimal.to_index(decimal.remainder(size, hour))
  local out = ("%s:%02d"):format(padded(whole_text(hours), "", { flags = "0", width = "2" }), math.floor(seconds / 60))
  if kind == "T" then out = out .. (":%02d"):format(seconds % 60) end
  return (decimal.sign(number) < 0 and "-" or "") .. out, 0, true, number.slack or hours.slack
end

local function date_text(value)
  local minutes = decimal.to_index(decimal.round(decimal.add(value.date, decimal.divide(decimal.ONE, decimal.index(2))), 0, "floor"))
  local out = { active = false }
  out.year, out.month, out.day = date.from_day_number(math.floor(minutes / 1440))
  if value.clock then out.hour, out.minute = math.floor(minutes % 1440 / 60), minutes % 60 end
  return date.format(out)
end

local function number_text(value, modes)
  if modes.time == "t" then
    local count = decimal.divide(value.number, decimal.index(modes.unit or 3600))
    local digits, power = digits_at(count, 2)
    local shown = (decimal.sign(count) < 0 and "-" or "") .. text_with_places(digits, power, 2)
    if not modes.format then return shown, -2, false, count.slack end
    local text, last, is_cut = formatted({ number = count, shown = shown }, modes.format)
    return text, last, is_cut, count.slack
  elseif modes.time then
    return clock_text(value.number, modes.time)
  end
  if modes.format then
    local text, last, is_cut = formatted(value, modes.format)
    return text, last, is_cut, value.number.slack
  end
  if value.whole then return (decimal.sign(value.number) < 0 and "-" or "") .. whole_text(value.number) end
  local text, last = shown_number(value.number, modes)
  return text, last, false, value.number.slack
end

local function lost_digits(value, modes)
  if value.whole or modes.time or modes.style or modes.format and modes.format.kind ~= "s" then return nil end
  local digits, power = decimal.digits(value.number)
  local most = not modes.format and 8 or power < 15 and 15 or 17
  if #digits <= most then return nil end
  if value.number.slack and decimal.compare(decimal.round(value.number, most - 1 - power, "half"), value.number) == 0 then return nil end
  return { count = most, is_rounded = value.number.slack ~= nil, shows_cents = most - 1 - power >= 2 }
end

function M.text(value, modes)
  if value.list or value.nan and not value.text then fail() end
  local changes = modes.p or modes.style or modes.time or modes.N or modes.format
  if value.raw and not changes then return value.raw end
  if value.text then return value.text end
  if value.problem then fail(value.problem) end
  if value.date then return value.raw or date_text(value) end
  if modes.p and not value.whole and value.number.n ~= 0 then
    local _, power = decimal.digits(value.number)
    value = { number = decimal.round(value.number, modes.p - 1 - power, "half") }
  end
  local text, last, is_cut, slack = number_text(value, modes)
  return text, lost_digits(value, modes), slack ~= nil and last ~= nil and last < slack - (is_cut and 0 or UNSURE_DIGITS)
end

return M
