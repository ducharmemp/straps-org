local floor, fmod, abs, log10 = math.floor, math.fmod, math.abs, math.log10

local new_table = require("table.new")

local M = { DIGITS = 34, LARGEST = 307 }

local BASE, WIDTH, MOST_SMALL = 1e7, 7, 9e15
local WORKING, WIDE = 120, math.huge
local COMPARED = 30
local PLACES, LONGER, LONGEST_ANGLE, STEPS, MOST_COLUMN, MOST_KNOWN = 7, 60, 50, 64, 80, 20000
local ZERO, ONE = { n = 0, e = 0 }, { n = 1, e = 0 }
local TENS = {}
for count = 0, 22 do TENS[count] = tonumber("1e" .. count) end

M.ZERO, M.ONE = ZERO, ONE
M.REASONS = {
  zero = "a division by 0",
  digits = ("a number has more than %d digits"):format(M.DIGITS),
  large = ("a number is 1e%d or more"):format(M.LARGEST + 1),
  small = ("a number is too close to 0, below 1e-%d"):format(M.LARGEST),
  power = "an exponent has more than 15 digits",
  remainder = ("a result needs more than %d digits"):format(M.DIGITS),
  undefined = "a function has no value for this number",
  angle = ("an angle in radians is 1e%d or more, or too few of its digits are known"):format(LONGEST_ANGLE),
}

local function fail(name) error({ reason = M.REASONS[name] }, 0) end

local function trimmed(limbs)
  local count = #limbs
  while count > 0 and limbs[count] == 0 do
    limbs[count] = nil
    count = count - 1
  end
  return limbs
end

local function count_digits(limbs)
  local count = #limbs
  if count == 0 then return 0 end
  local top, out = limbs[count], (count - 1) * WIDTH + 1
  while top >= 10 do top, out = top / 10, out + 1 end
  return out
end

local function limbs_of(x)
  if x.d then return x.d end
  local value, out = abs(x.n), {}
  while value > 0 do
    local rest = value % BASE
    out[#out + 1], value = rest, (value - rest) / BASE
  end
  return out
end

local function raised(limbs, count)
  if count == 0 or #limbs == 0 then return limbs end
  local part = count % WIDTH
  local whole, factor, carry = (count - part) / WIDTH, TENS[part], 0
  local out = new_table(whole + #limbs + 1, 0)
  for index = 1, whole do out[index] = 0 end
  for index = 1, #limbs do
    local value = limbs[index] * factor + carry
    carry = floor(value / BASE)
    out[whole + index] = value - carry * BASE
  end
  if carry > 0 then out[whole + #limbs + 1] = carry end
  return out
end

local function lowered(limbs, count)
  local part, place = count % WIDTH, (count - 1) % WIDTH
  local whole = (count - part) / WIDTH
  local next_digit = floor((limbs[(count - 1 - place) / WIDTH + 1] or 0) / TENS[place]) % 10
  local unit, above, is_exact, out = TENS[part], TENS[WIDTH - part], (limbs[whole + 1] or 0) % TENS[part] == 0, {}
  for index = 1, math.min(whole, #limbs) do is_exact = is_exact and limbs[index] == 0 end
  for index = whole + 1, #limbs do
    out[index - whole] = floor(limbs[index] / unit) + (limbs[index + 1] or 0) % unit * above
  end
  return trimmed(out), next_digit, is_exact
end

local function increased(limbs)
  for index = 1, #limbs do
    if limbs[index] < BASE - 1 then
      limbs[index] = limbs[index] + 1
      return limbs
    end
    limbs[index] = 0
  end
  limbs[#limbs + 1] = 1
  return limbs
end

local function order_limbs(a, b)
  if #a ~= #b then return #a < #b and -1 or 1 end
  for index = #a, 1, -1 do
    if a[index] ~= b[index] then return a[index] < b[index] and -1 or 1 end
  end
  return 0
end

local function add_limbs(a, b)
  local out, carry = new_table(math.max(#a, #b) + 1, 0), 0
  for index = 1, math.max(#a, #b) do
    local value = (a[index] or 0) + (b[index] or 0) + carry
    carry = value >= BASE and 1 or 0
    out[index] = value - carry * BASE
  end
  if carry > 0 then out[#out + 1] = 1 end
  return out
end

local function subtract_limbs(a, b)
  local out, carry = new_table(#a, 0), 0
  for index = 1, #a do
    local value = a[index] - (b[index] or 0) - carry
    carry = value < 0 and 1 or 0
    out[index] = value + carry * BASE
  end
  return trimmed(out)
end

local function multiply_limbs(a, b)
  local out, count = new_table(#a + #b, 0), #b
  for index = 1, #a + count do out[index] = 0 end
  for index = 1, #a do
    local carry, factor = 0, a[index]
    for other = 1, count do
      local value = out[index + other - 1] + factor * b[other] + carry
      carry = floor(value / BASE)
      out[index + other - 1] = value - carry * BASE
    end
    out[index + count] = carry
  end
  return trimmed(out)
end

local function divide_by_limb(limbs, divisor)
  local out, rest = new_table(#limbs, 0), 0
  for index = #limbs, 1, -1 do
    local value = rest * BASE + limbs[index]
    rest = value % divisor
    out[index] = (value - rest) / divisor
  end
  return trimmed(out), rest
end

local function divide_limbs(a, b)
  local count = #b
  if count == 1 then
    local out, rest = divide_by_limb(a, b[1])
    return out, rest == 0 and {} or { rest }
  end
  if order_limbs(a, b) < 0 then return {}, a end
  local factor = floor(BASE / (b[count] + 1))
  local rest, by, out = multiply_limbs(a, { factor }), multiply_limbs(b, { factor }), {}
  local top, second = by[count], by[count - 1]
  for index = #rest + 1, #a + 1 do rest[index] = 0 end
  for index = #a - count + 1, 1, -1 do
    local head = rest[index + count] * BASE + rest[index + count - 1]
    local left = head % top
    local guess = (head - left) / top
    while guess >= BASE or guess * second > left * BASE + rest[index + count - 2] do
      guess, left = guess - 1, left + top
      if left >= BASE then break end
    end
    local carry = 0
    for other = 1, count do
      local value = rest[index + other - 1] - guess * by[other] - carry
      carry = -floor(value / BASE)
      rest[index + other - 1] = value + carry * BASE
    end
    rest[index + count] = rest[index + count] - carry
    if rest[index + count] < 0 then
      guess, carry = guess - 1, 0
      for other = 1, count do
        local value = rest[index + other - 1] + by[other] + carry
        carry = value >= BASE and 1 or 0
        rest[index + other - 1] = value - carry * BASE
      end
      rest[index + count] = 0
    end
    out[index] = guess
  end
  return trimmed(out), (divide_by_limb(trimmed(rest), factor))
end

local function magnitude(x)
  if x.n then return log10(abs(x.n)) + x.e end
  local limbs = x.d
  local count = #limbs
  return log10(limbs[count] * BASE + limbs[count - 1]) + (count - 2) * WIDTH + x.e
end

M.magnitude = magnitude

local function wider(one, other)
  if one and other then return one > other and one or other end
  return one or other
end

local function finished(limbs, sign, e, digits, slack, is_cut)
  local count = count_digits(limbs)
  if count > digits then
    local next_digit, is_exact
    limbs, next_digit, is_exact = lowered(limbs, count - digits)
    e, is_cut = e + count - digits, is_cut or not is_exact
    if next_digit >= 5 then limbs = increased(limbs) end
  end
  if #limbs == 0 then return ZERO end
  local zeros = 0
  while limbs[zeros + 1] == 0 do zeros = zeros + 1 end
  if zeros > 0 then
    local out = {}
    for index = zeros + 1, #limbs do out[index - zeros] = limbs[index] end
    limbs, e = out, e + zeros * WIDTH
  end
  local out = #limbs <= 2 and { n = sign * (limbs[1] + (limbs[2] or 0) * BASE), e = e } or { d = limbs, sign = sign, e = e }
  out.slack = is_cut and wider(slack, magnitude(out) - COMPARED) or slack
  return out
end

local function checked(x)
  if x.n and abs(x.e) < 290 then return x end
  if x.n == 0 then return ZERO end
  local size = magnitude(x)
  if size >= M.LARGEST + 1 then fail("large") end
  if size < -M.LARGEST then fail("small") end
  return x
end

local function sign_of(x)
  if x.d then return x.sign end
  return x.n > 0 and 1 or x.n < 0 and -1 or 0
end

local function negated(x)
  if x.d then return { d = x.d, sign = -x.sign, e = x.e, slack = x.slack } end
  if x.n == 0 then return ZERO end
  return { n = -x.n, e = x.e, slack = x.slack }
end

M.sign, M.negated = sign_of, negated

local function marked(x, slack) return { n = x.n, d = x.d, sign = x.sign, e = x.e, slack = slack } end

local function without_noise(x)
  if x.slack and x.n ~= 0 and magnitude(x) <= x.slack then return ZERO end
  return x
end

local function added(x, y, digits)
  if x.n == 0 then return y end
  if y.n == 0 then return x end
  local slack = wider(x.slack, y.slack)
  if x.n and y.n then
    local gap, a, b, e = x.e - y.e, x.n, y.n, x.e
    if gap > 0 and gap <= 15 then
      a, e = a * TENS[gap], y.e
    elseif gap < 0 and gap >= -15 then
      b = b * TENS[-gap]
    end
    if gap <= 15 and gap >= -15 and abs(a) <= MOST_SMALL and abs(b) <= MOST_SMALL and abs(a + b) <= MOST_SMALL then
      if a + b == 0 then return ZERO end
      return without_noise({ n = a + b, e = e, slack = slack })
    end
  end
  local e = math.min(x.e, y.e)
  local a, b, one, other = raised(limbs_of(x), x.e - e), raised(limbs_of(y), y.e - e), sign_of(x), sign_of(y)
  if one == other then return without_noise(finished(add_limbs(a, b), one, e, digits, slack)) end
  local order = order_limbs(a, b)
  if order == 0 then return ZERO end
  if order < 0 then a, b, one = b, a, other end
  return without_noise(finished(subtract_limbs(a, b), one, e, digits, slack))
end

local function multiplied(x, y, digits)
  if x.n == 0 or y.n == 0 then return ZERO end
  local slack
  if x.slack or y.slack then
    slack = wider(x.slack and x.slack + magnitude(y), y.slack and y.slack + magnitude(x))
  end
  local product = x.n and y.n and x.n * y.n
  if product and abs(product) <= MOST_SMALL then return { n = product, e = x.e + y.e, slack = slack } end
  return finished(multiply_limbs(limbs_of(x), limbs_of(y)), sign_of(x) * sign_of(y), x.e + y.e, digits, slack)
end

local function quotient_slack(x, y)
  if not (x.slack or y.slack) then return nil end
  local size = magnitude(y)
  return wider(x.slack and x.slack - size, y.slack and y.slack + magnitude(x) - 2 * size)
end

local function quotient(x, y, digits)
  if y.n == 0 then fail("zero") end
  if x.n == 0 then return ZERO end
  local slack = quotient_slack(x, y)
  if x.n and y.n and fmod(x.n, y.n) == 0 then return { n = x.n / y.n, e = x.e - y.e, slack = slack } end
  local a, b = limbs_of(x), limbs_of(y)
  local more = math.max(0, digits + 1 - count_digits(a) + count_digits(b))
  local out, rest = divide_limbs(raised(a, more), b)
  return finished(out, sign_of(x) * sign_of(y), x.e - y.e - more, digits, slack, #rest > 0)
end

function M.add(x, y) return checked(added(x, y, M.DIGITS)) end
function M.subtract(x, y) return checked(added(x, negated(y), M.DIGITS)) end
function M.multiply(x, y) return checked(multiplied(x, y, M.DIGITS)) end
function M.divide(x, y) return checked(quotient(x, y, M.DIGITS)) end

local function shortened(x, digits)
  if x.n and digits >= 16 then return x end
  return finished(limbs_of(x), sign_of(x), x.e, digits, x.slack)
end

function M.compare(x, y) return sign_of(added(x, negated(y), WIDE)) end

function M.order(x, y)
  if x.e == y.e then
    if x.n and y.n then return x.n < y.n and -1 or x.n > y.n and 1 or 0 end
    if x.d and y.d and x.sign == y.sign then return x.sign * order_limbs(x.d, y.d) end
  end
  return sign_of(added(marked(x), negated(marked(y)), WIDE))
end

function M.sum(numbers, pause)
  local out, totals = ZERO, {}
  for index = 1, #numbers do
    if pause then pause() end
    local number = numbers[index]
    local e = number.e
    local total = number.n and not number.slack and (totals[e] or 0) + number.n
    if total and abs(total) <= MOST_SMALL then totals[e] = total else out = added(out, number, WIDE) end
  end
  for e, total in pairs(totals) do
    if total ~= 0 then out = added(out, { n = total, e = e }, WIDE) end
  end
  return checked(shortened(out, M.DIGITS))
end

function M.product(numbers, pause)
  local out = ONE
  for index = 1, #numbers do
    if pause then pause() end
    out = multiplied(out, numbers[index], WORKING)
  end
  return checked(shortened(out, M.DIGITS))
end

function M.factorial(x)
  if sign_of(x) < 0 or not M.is_whole(x) then fail("undefined") end
  if x.n ~= 0 and magnitude(x) >= 3 then fail("large") end
  local out = ONE
  for factor = 2, M.to_index(x) do out = multiplied(out, { n = factor, e = 0 }, WIDE) end
  return checked(shortened(out, M.DIGITS))
end

function M.variance(numbers, less, pause)
  local count, total, squares = #numbers, ZERO, ZERO
  for index = 1, count do
    local number = numbers[index]
    if pause then pause() end
    total, squares = added(total, number, WIDE), added(squares, multiplied(number, number, WIDE), WIDE)
  end
  local above = added(multiplied(squares, { n = count, e = 0 }, WIDE), negated(multiplied(total, total, WIDE)), WIDE)
  return checked(quotient(above, { n = count * (count - less), e = 0 }, M.DIGITS))
end

function M.index(value) return { n = value, e = 0 } end

function M.parse(text, most)
  local sign, whole, part = text:match("^([-+]?)(%d*)%.?(%d*)$")
  local power = 0
  if not sign then
    local body, exponent = text:match("^(.-)[eE]([-+]?%d+)$")
    if not body then return nil end
    sign, whole, part = body:match("^([-+]?)(%d*)%.?(%d*)$")
    power = tonumber((exponent:gsub("^%+", "")))
  end
  if not sign or whole == "" and part == "" then return nil end
  local digits = whole .. part
  local count = #digits
  local direction = sign == "-" and -1 or 1
  if count <= 15 then
    local value = tonumber(digits)
    if value == 0 then return ZERO end
    local out = { n = direction * value, e = power - #part }
    if power == 0 then return out end
    local size = magnitude(out)
    if size >= M.LARGEST + 1 then return nil, M.REASONS.large end
    if size < -M.LARGEST then return nil, M.REASONS.small end
    return out
  end
  local e = power - #part
  digits = digits:gsub("^0+", "")
  if part ~= "" then
    local short = digits:gsub("0+$", "")
    local zeros = math.min(#digits - #short, #part)
    digits, e = digits:sub(1, #digits - zeros), e + zeros
  end
  if digits == "" then return ZERO end
  if #digits > (most or M.DIGITS) then return nil, M.REASONS.digits end
  local limbs = {}
  for stop = #digits, 1, -WIDTH do limbs[#limbs + 1] = tonumber(digits:sub(math.max(1, stop - WIDTH + 1), stop)) end
  local ok, out = pcall(checked, finished(limbs, direction, e, WIDE))
  if ok then return out end
  return nil, out.reason
end

local function all_digits(x)
  if x.n then return ("%.0f"):format(abs(x.n)) end
  local limbs, out = x.d, {}
  for index = #limbs - 1, 1, -1 do out[#out + 1] = ("%07d"):format(limbs[index]) end
  return ("%d"):format(limbs[#limbs]) .. table.concat(out)
end

function M.digits(x)
  if x.n == 0 then return "0", 0 end
  if not x.text then
    local text = all_digits(x)
    x.power = #text - 1 + x.e
    if text:byte(-1) == 48 then text = text:gsub("0+$", "") end
    x.text = text
  end
  return x.text, x.power
end

local function is_whole(x)
  if x.e >= 0 then return true end
  if x.n then return x.e >= -16 and fmod(x.n, TENS[-x.e]) == 0 end
  return select(3, lowered(x.d, -x.e))
end

M.is_whole = is_whole

function M.is_short_whole(x)
  if x.slack then return false end
  if x.n and x.e == 0 then return true end
  return is_whole(x) and count_digits(limbs_of(x)) + x.e <= M.DIGITS
end

local function whole_limbs(x)
  if x.e >= 0 then return raised(limbs_of(x), x.e) end
  return (lowered(limbs_of(x), -x.e))
end

function M.in_base(x, base)
  local step, width = base == 16 and 16 ^ 5 or 8 ^ 7, base == 16 and 5 or 7
  local pattern = "%0" .. width .. (base == 16 and "x" or "o")
  local limbs, out, rest = whole_limbs(x), {}, nil
  repeat
    limbs, rest = divide_by_limb(limbs, step)
    table.insert(out, 1, pattern:format(rest))
  until #limbs == 0
  local text = table.concat(out):gsub("^0+", "")
  return text == "" and "0" or text
end

function M.to_index(x)
  local value = 0
  local limbs = whole_limbs(x)
  for index = #limbs, 1, -1 do value = value * BASE + limbs[index] end
  return sign_of(x) < 0 and -value or value
end

local function moved_to(x, e, mode)
  local count = e - x.e
  if count <= 0 then return x end
  if x.n then
    if count > 16 then
      local away = mode == "floor" and x.n < 0 and -1 or mode == "ceil" and x.n > 0 and 1 or 0
      return away == 0 and ZERO or { n = away, e = e }
    end
    local unit = TENS[count]
    local rest = fmod(x.n, unit)
    local value = (x.n - rest) / unit
    if mode == "half" then
      if abs(rest) * 2 >= unit then value = value + (x.n < 0 and -1 or 1) end
    elseif mode == "floor" then
      if rest < 0 then value = value - 1 end
    elseif mode == "ceil" then
      if rest > 0 then value = value + 1 end
    end
    return value == 0 and ZERO or { n = value, e = e }
  end
  local limbs, next_digit, is_exact = lowered(x.d, count)
  local is_up = not is_exact and (mode == "floor" and x.sign < 0 or mode == "ceil" and x.sign > 0)
  if mode == "half" then is_up = next_digit >= 5 end
  return finished(is_up and increased(limbs) or limbs, x.sign, e, WIDE)
end

function M.round(x, places, mode)
  local given = x
  if x.slack then
    local near = moved_to(x, mode == "half" and -places - 1 or -places, "half")
    if M.compare(x, near) == 0 then given = near end
  end
  local out = moved_to(given, -places, mode)
  return marked(out, x.slack and x.slack >= -places and out.n ~= 0 and x.slack or nil)
end

local function floor_divided(x, y)
  if y.n == 0 then fail("zero") end
  if x.n == 0 then return ZERO, ZERO end
  local slack = quotient_slack(x, y)
  if not slack and x.n and y.n and x.e == y.e then
    local rest = fmod(x.n, y.n)
    local count = (x.n - rest) / y.n
    if rest ~= 0 and (rest < 0) ~= (y.n < 0) then count, rest = count - 1, rest + y.n end
    return count == 0 and ZERO or { n = count, e = 0 }, rest == 0 and ZERO or { n = rest, e = y.e }
  end
  local e, sign = math.min(x.e, y.e), sign_of(x) * sign_of(y)
  local a, b = raised(limbs_of(x), x.e - e), raised(limbs_of(y), y.e - e)
  local limbs, left = divide_limbs(a, b)
  local count = finished(limbs, sign, 0, WIDE)
  local rest = added(x, negated(multiplied(count, y, WIDE)), WIDE)
  if #left > 0 and slack then
    local next_count = added(count, { n = sign, e = 0 }, WIDE)
    local next_rest = added(x, negated(multiplied(next_count, y, WIDE)), WIDE)
    if next_rest.n == 0 then count, rest = next_count, next_rest end
  end
  if rest.n ~= 0 and sign_of(rest) ~= sign_of(y) then
    count, rest = added(count, { n = -1, e = 0 }, WIDE), added(rest, y, WIDE)
  end
  return count, rest, slack and slack >= 0 and slack or nil
end

function M.whole_quotient(x, y)
  local count, _, slack = floor_divided(x, y)
  count = shortened(count, M.DIGITS)
  if not slack or count.n == 0 then return checked(count) end
  return checked(marked(count, wider(count.slack, slack)))
end

function M.remainder(x, y)
  local _, rest, slack = floor_divided(x, y)
  if slack then fail("remainder") end
  return checked(shortened(rest, M.DIGITS))
end

local function to_power(x, count)
  local out
  while true do
    if count % 2 == 1 then out = out and multiplied(out, x, WORKING) or x end
    count = floor(count / 2)
    if count == 0 then return out end
    x = multiplied(x, x, WORKING)
  end
end

function M.power(x, count)
  if count.n == 0 then return ONE end
  local is_below = sign_of(count) < 0
  if x.n == 0 then
    if is_below then fail("zero") end
    return ZERO
  end
  if count_digits(limbs_of(count)) + count.e > 15 then fail("power") end
  local out = to_power(x, abs(M.to_index(count)))
  if is_below then return checked(quotient(ONE, out, M.DIGITS)) end
  return checked(shortened(out, M.DIGITS))
end

local function whole_root(limbs)
  local count = #limbs
  local low = count - 3
  local head = (limbs[count] * BASE + limbs[count - 1]) * BASE + limbs[count - 2]
  if low % 2 == 1 then head, low = head * BASE + limbs[low], low - 1 end
  local guess = limbs_of({ n = floor(math.sqrt(head) * (1 + 1e-14)) + 2 })
  guess = raised(guess, low / 2 * WIDTH)
  while true do
    local following = divide_by_limb(add_limbs(guess, (divide_limbs(limbs, guess))), 2)
    if order_limbs(following, guess) >= 0 then return guess end
    guess = following
  end
end

local function root_of(x, digits)
  if x.n == 0 then return ZERO end
  local limbs = limbs_of(x)
  local more = math.max(0, 2 * digits + 3 - count_digits(limbs))
  more = more + (x.e - more) % 2
  limbs = raised(limbs, more)
  local root = whole_root(limbs)
  local slack = x.slack and x.slack - magnitude(x) / 2 - log10(2)
  return finished(root, 1, (x.e - more) / 2, digits, slack, order_limbs(multiply_limbs(root, root), limbs) ~= 0)
end

function M.square_root(x)
  if sign_of(x) < 0 then fail("undefined") end
  return root_of(x, M.DIGITS)
end

local function to_double(x)
  if x.n and abs(x.e) <= 22 then return x.e < 0 and x.n / TENS[-x.e] or x.n * TENS[x.e] end
  return tonumber((sign_of(x) < 0 and "-" or "") .. all_digits(x) .. "e" .. x.e)
end

local function constant(text) return assert(M.parse(text, 200)) end

local LN10 = constant("2.302585092994045684017991454684364207601101488628772976033327900967572609677352"
  .. "48023599720")
local PI = constant("3.141592653589793238462643383279502884197169399375105820974944592307816406286208"
  .. "99862803482534211706798214808651328230664709384460955058223172535940812")
local EULER = constant("2.7182818284590452353602874713526624977572470936999595749669676277240766")
local HALF_PI = multiplied(PI, { n = 5, e = -1 }, WIDE)
local RADIANS, DEGREES = marked(quotient(PI, { n = 180, e = 0 }, LONGER)), marked(quotient({ n = 180, e = 0 }, PI, LONGER))
local TO_RADIANS, HALF = log10(math.pi / 180), log10(0.5)
local LN10_DOUBLE = to_double(shortened(LN10, 17))

M.PI, M.EULER = shortened(PI, M.DIGITS), shortened(EULER, M.DIGITS)

local function rounded(x, slack)
  return without_noise(checked(finished(limbs_of(x), sign_of(x), x.e, M.DIGITS, slack, true)))
end

local function fixed(x, places)
  local count = x.e + places * WIDTH
  if count >= 0 then return raised(limbs_of(x), count) end
  return (lowered(limbs_of(x), -count))
end

local function from_fixed(limbs, sign, places) return finished(limbs, sign, -places * WIDTH, WIDE) end

local function fixed_double(value, places)
  local out = {}
  for index = 1, places - 3 do out[index] = 0 end
  for index = places + 1, places - 2, -1 do
    local part = floor(value)
    out[index], value = part, (value - part) * BASE
  end
  return trimmed(out)
end

local function fixed_product(a, b, places)
  local long, short, carry = #a, #b, 0
  local out = new_table(math.max(1, long + short - places), 0)
  if math.min(long, short) > MOST_COLUMN then
    local all = multiply_limbs(a, b)
    for index = places + 1, #all do out[index - places] = all[index] end
    return out
  end
  for column = math.max(2, places - 1), long + short do
    local total = carry
    for index = math.max(1, column - short), math.min(long, column - 1) do total = total + a[index] * b[column - index] end
    carry = floor(total / BASE)
    if column > places + 1 then out[column - places - 1] = total - carry * BASE end
  end
  if carry > 0 and long + short > places then out[long + short - places] = carry end
  return trimmed(out)
end

local function fixed_quotient(a, b, places) return (divide_limbs(raised(a, places * WIDTH), b)) end

local function places_for(x) return PLACES + math.max(0, math.ceil(-magnitude(x) / WIDTH)) end

local function one(places) return raised({ 1 }, places * WIDTH) end

function M.geometric_mean(numbers, pause)
  local product = ONE
  for index = 1, #numbers do
    if pause then pause() end
    if sign_of(numbers[index]) < 0 then fail("undefined") end
    product = multiplied(product, numbers[index], WORKING)
  end
  return M.root(product, #numbers)
end

local function start_of(limbs, places)
  local out = new_table(places + 1, 0)
  for index = 1, places + 1 do out[index] = limbs[index] or 0 end
  return out
end

local function accumulate(sum, term, sign)
  for index = 1, #term do sum[index] = sum[index] + sign * term[index] end
end

local function settled(sum)
  local carry = 0
  for index = 1, #sum do
    local value = sum[index] + carry
    carry = floor(value / BASE)
    sum[index] = value - carry * BASE
  end
  return trimmed(sum)
end

local function exponential_series(limbs, sign)
  local sum, term, count, side = start_of(one(PLACES), PLACES), limbs, 1, sign
  while #term > 0 do
    accumulate(sum, term, side)
    count, side = count + 1, side * sign
    term = divide_by_limb(fixed_product(term, limbs, PLACES), count)
  end
  return settled(sum)
end

local function nearest_step(limbs, places)
  local count = floor(((limbs[places + 1] or 0) + (limbs[places] or 0) / BASE) * STEPS + 0.5)
  local at = raised(limbs_of({ n = count * (BASE / STEPS) }), (places - 1) * WIDTH)
  if order_limbs(limbs, at) < 0 then return count, at, subtract_limbs(at, limbs), -1 end
  return count, at, subtract_limbs(limbs, at), 1
end

local EXPONENTIALS, SINES = {}, {}

local function fixed_exponential(limbs, sign)
  local count, at, rest, side = nearest_step(limbs, PLACES)
  local short = exponential_series(rest, sign * side)
  if count == 0 then return short end
  local known = EXPONENTIALS[sign * count]
  if not known then
    known = exponential_series(at, sign)
    EXPONENTIALS[sign * count] = known
  end
  return fixed_product(known, short, PLACES)
end

local function exponential(x)
  if x.n == 0 then return ONE end
  if magnitude(x) >= 3 then fail(sign_of(x) < 0 and "small" or "large") end
  local power = floor(to_double(shortened(x, 17)) / LN10_DOUBLE + 0.5)
  local rest = added(x, negated(multiplied(LN10, { n = power, e = 0 }, WIDE)), WIDE)
  return finished(fixed_exponential(fixed(rest, PLACES), sign_of(rest)), 1, power - PLACES * WIDTH, WIDE)
end

local function logarithm_near_one(gap)
  local places = places_for(gap)
  local ratio = fixed_quotient(fixed(gap, places), fixed(added(gap, { n = 2, e = 0 }, WIDE), places), places)
  local square, term, sum, count = fixed_product(ratio, ratio, places), ratio, start_of(ratio, places), 1
  while true do
    term, count = fixed_product(term, square, places), count + 2
    if #term == 0 then break end
    accumulate(sum, (divide_by_limb(term, count)), 1)
  end
  local half = settled(sum)
  return from_fixed(add_limbs(half, half), sign_of(gap), places)
end

local function logarithm(x)
  if sign_of(x) <= 0 then fail("undefined") end
  local power = floor(magnitude(x) + 0.5)
  local value = { n = x.n, d = x.d, sign = x.sign, e = x.e - power }
  local gap, out = added(value, negated(ONE), WIDE), ZERO
  if gap.n ~= 0 and magnitude(gap) < -3 then
    out = logarithm_near_one(gap)
  elseif gap.n ~= 0 then
    local guess, wanted = math.log(to_double(shortened(value, 17))), fixed(value, PLACES)
    local sign, near = guess < 0 and -1 or 1, fixed_double(abs(guess), PLACES)
    local found = fixed_exponential(near, sign)
    local side = order_limbs(wanted, found)
    local missing = side < 0 and subtract_limbs(found, wanted) or subtract_limbs(wanted, found)
    local step = fixed_quotient(add_limbs(missing, missing), add_limbs(wanted, found), PLACES)
    out = added(from_fixed(near, sign, PLACES), from_fixed(step, side, PLACES), WIDE)
  end
  return power == 0 and out or added(out, multiplied(LN10, { n = power, e = 0 }, WIDE), WIDE)
end

local function logarithm_slack(x) return x.slack and x.slack - magnitude(x) or nil end

local function is_close(x, short)
  local gap = added(x, negated(short), WIDE)
  return gap.n == 0 or magnitude(gap) < magnitude(short) - 40
end

local function is_exact_power(root, count, x)
  local ok, power = pcall(to_power, root, count)
  return ok and not power.slack and M.order(power, x) == 0
end

function M.logarithm(x, base)
  local out = marked(logarithm(x), logarithm_slack(x))
  if out.n == 0 then return ZERO end
  if not base then return rounded(out, out.slack) end
  local below = marked(logarithm(base), logarithm_slack(base))
  if below.n == 0 then fail("undefined") end
  out = quotient(out, below, M.DIGITS)
  local near = moved_to(out, 0, "half")
  if near.n and near.n ~= 0 and not x.slack and not base.slack and magnitude(near) < 4 and is_close(out, near) then
    local target = near.n < 0 and quotient(ONE, x, WORKING) or x
    if is_exact_power(base, abs(M.to_index(near)), target) then return near end
  end
  return rounded(out, out.slack)
end

local function common(a, b)
  while b > 0 do a, b = b, a % b end
  return a
end

function M.fraction_power(x, y)
  if x.n == 0 then
    if sign_of(y) < 0 then fail("zero") end
    return ZERO
  end
  local near = y.slack and moved_to(y, 0, "half")
  if near and M.compare(y, near) == 0 then
    local out, growth = M.power(x, marked(near)), logarithm(sign_of(x) < 0 and negated(x) or x)
    return marked(out, wider(out.slack, growth.n ~= 0 and y.slack + magnitude(growth) + magnitude(out) or nil))
  end
  local growth = logarithm(x)
  if growth.n == 0 then return x.slack and marked(ONE, x.slack + magnitude(y)) or ONE end
  local value = exponential(multiplied(growth, marked(y), LONGER))
  local slack = wider(x.slack and logarithm_slack(x) + magnitude(y), y.slack and y.slack + magnitude(growth))
  if slack then return rounded(value, slack + magnitude(value)) end
  local short = marked(shortened(value, M.DIGITS))
  if y.n and y.e >= -15 and is_close(value, short) then
    local below = TENS[-y.e]
    local shared = common(abs(y.n), below)
    local ok, target = pcall(to_power, x, abs(y.n) / shared)
    if ok and y.n < 0 then target = quotient(ONE, target, WORKING) end
    if ok and is_exact_power(short, below / shared, target) then return checked(short) end
  end
  return rounded(value)
end

function M.exponential(x)
  if x.n == 0 then return ONE end
  local value = exponential(marked(x))
  return rounded(value, x.slack and x.slack + magnitude(value))
end

function M.root(product, count)
  if product.n == 0 then return ZERO end
  local growth = logarithm(marked(shortened(product, LONGER)))
  local value = exponential(quotient(growth, { n = count, e = 0 }, LONGER))
  if product.slack then return rounded(value, product.slack - magnitude(product) + magnitude(value)) end
  local short = marked(shortened(value, M.DIGITS))
  if is_close(value, short) and is_exact_power(short, count, product) then return checked(short) end
  return rounded(value)
end

local function alternating_series(first, square, places, count)
  local sum, term, side = start_of(first, places), first, 1
  while true do
    term = divide_by_limb(fixed_product(term, square, places), (count + 1) * (count + 2))
    if #term == 0 then return settled(sum) end
    count, side = count + 2, -side
    accumulate(sum, term, side)
  end
end

local function sine_and_cosine_series(limbs, places)
  local square = fixed_product(limbs, limbs, places)
  return alternating_series(limbs, square, places, 1), alternating_series(one(places), square, places, 0)
end

local function sine_and_cosine(limbs, places)
  if places > PLACES then return sine_and_cosine_series(limbs, places) end
  local count, at, rest, side = nearest_step(limbs, places)
  local sine, cosine = sine_and_cosine_series(rest, places)
  if count == 0 then return sine, cosine end
  local known = SINES[count]
  if not known then
    known = { sine_and_cosine_series(at, places) }
    SINES[count] = known
  end
  local one_way, other_way = side > 0 and add_limbs or subtract_limbs, side > 0 and subtract_limbs or add_limbs
  return one_way(fixed_product(known[1], cosine, places), fixed_product(known[2], sine, places)),
    other_way(fixed_product(known[2], cosine, places), fixed_product(known[1], sine, places))
end

local function quarter_of(x, is_radians)
  if x.n == 0 then return 0, ZERO end
  local count, rest
  if is_radians then
    if magnitude(x) >= LONGEST_ANGLE then fail("angle") end
    count = moved_to(quotient(marked(x), HALF_PI, LONGER), 0, "half")
    rest = added(marked(x), negated(multiplied(count, HALF_PI, WIDE)), WIDE)
  else
    local _, turn = floor_divided(marked(x), { n = 360, e = 0 })
    count = moved_to(quotient(turn, { n = 90, e = 0 }, LONGER), 0, "half")
    rest = multiplied(added(turn, negated(multiplied(count, { n = 90, e = 0 }, WIDE)), WIDE), RADIANS, LONGER)
  end
  local quarter = (whole_limbs(count)[1] or 0) % 4
  return sign_of(count) < 0 and (4 - quarter) % 4 or quarter, rest
end

local function angle_slack(x, is_radians)
  if not x.slack then return nil end
  local slack = x.slack + (is_radians and 0 or TO_RADIANS)
  if slack >= 0 then fail("angle") end
  return slack
end

local function sides(x, is_radians, more)
  local slack = angle_slack(x, is_radians)
  local quarter, rest = quarter_of(x, is_radians)
  quarter = (quarter + more) % 4
  if rest.n == 0 then
    local sine, cosine = quarter % 2 == 1 and ONE or ZERO, quarter % 2 == 0 and ONE or ZERO
    return quarter > 1 and negated(sine) or sine, (quarter == 1 or quarter == 2) and negated(cosine) or cosine, slack, true
  end
  local places = places_for(rest)
  local sine, cosine = sine_and_cosine(fixed(rest, places), places)
  sine, cosine = from_fixed(sine, sign_of(rest), places), from_fixed(cosine, 1, places)
  if quarter % 2 == 1 then sine, cosine = cosine, negated(sine) end
  if quarter > 1 then sine, cosine = negated(sine), negated(cosine) end
  return sine, cosine, slack, false
end

local function sine_of(x, is_radians, more)
  local sine, cosine, slack, is_exact = sides(x, is_radians, more)
  if is_exact and not slack or sine.n == 0 then return sine end
  return rounded(sine, slack and wider(cosine.n ~= 0 and slack + magnitude(cosine) or nil, 2 * slack + HALF))
end

function M.sine(x, is_radians) return sine_of(x, is_radians, 0) end
function M.cosine(x, is_radians) return sine_of(x, is_radians, 1) end

function M.tangent(x, is_radians)
  local sine, cosine, slack = sides(x, is_radians, 0)
  if cosine.n == 0 or slack and magnitude(cosine) <= slack then fail("undefined") end
  if sine.n == 0 then return ZERO end
  return rounded(quotient(sine, cosine, LONGER), slack and slack - 2 * magnitude(cosine))
end

local function arc_of_ratio(ratio)
  local places = places_for(ratio)
  local limbs = fixed(ratio, places)
  if magnitude(ratio) < -3 then
    local square, term, sum, count, side = fixed_product(limbs, limbs, places), limbs, start_of(limbs, places), 1, 1
    while true do
      term, count, side = fixed_product(term, square, places), count + 2, -side
      if #term == 0 then return from_fixed(settled(sum), 1, places) end
      accumulate(sum, (divide_by_limb(term, count)), side)
    end
  end
  local near = fixed_double(math.atan(to_double(shortened(ratio, 17))), PLACES)
  limbs = fixed(ratio, PLACES)
  local sine, cosine = sine_and_cosine(near, PLACES)
  local wanted, side = fixed_product(limbs, cosine, PLACES), 1
  local missing
  if order_limbs(wanted, sine) < 0 then missing, side = subtract_limbs(sine, wanted), -1 else missing = subtract_limbs(wanted, sine) end
  local step = fixed_quotient(missing, add_limbs(cosine, fixed_product(limbs, sine, PLACES)), PLACES)
  return added(from_fixed(near, 1, PLACES), from_fixed(step, side, PLACES), WIDE)
end

local function arc(y, x, is_radians)
  local high, wide = sign_of(y) < 0 and negated(y) or y, sign_of(x) < 0 and negated(x) or x
  local is_steep = M.order(high, wide) > 0
  local ratio = is_steep and quotient(wide, high, LONGER) or quotient(high, wide, LONGER)
  ratio = marked(ratio)
  local quarter = is_radians and HALF_PI or { n = 90, e = 0 }
  local out, is_exact = ZERO, not is_radians
  if ratio.n == 1 and ratio.e == 0 then
    out = multiplied(quarter, { n = 5, e = -1 }, WIDE)
  elseif ratio.n ~= 0 then
    out, is_exact = arc_of_ratio(ratio), false
    if not is_radians then out = multiplied(out, DEGREES, LONGER) end
  end
  if is_steep then out = added(quarter, negated(out), WIDE) end
  if sign_of(x) < 0 then out = added(multiplied(quarter, { n = 2, e = 0 }, WIDE), negated(out), WIDE) end
  return sign_of(y) < 0 and negated(out) or out, is_exact
end

local function finished_arc(out, is_exact, slack, is_radians)
  if slack and not is_radians then slack = slack - TO_RADIANS end
  if is_exact and not slack then return out end
  return rounded(out, slack)
end

function M.arc_tangent(y, x, is_radians)
  if y.n == 0 and sign_of(x) >= 0 then return ZERO end
  local out, is_exact = arc(marked(y), marked(x), is_radians)
  local slack
  if y.slack or x.slack then
    local high, wide = y.n == 0 and -math.huge or magnitude(y), x.n == 0 and -math.huge or magnitude(x)
    slack = wider(y.slack and y.slack + wide, x.slack and x.slack + high) - 2 * math.max(high, wide)
  end
  return finished_arc(out, is_exact, slack, is_radians)
end

local function other_side(x)
  local order = M.compare(sign_of(x) < 0 and negated(x) or x, ONE)
  if order > 0 then fail("undefined") end
  if order == 0 then return ZERO, x.slack and (x.slack - HALF) / 2 end
  local out = root_of(added(ONE, negated(multiplied(marked(x), marked(x), WIDE)), WIDE), LONGER)
  return marked(out), x.slack and math.min(x.slack - magnitude(out), (x.slack - HALF) / 2)
end

function M.arc_sine(x, is_radians)
  local other, slack = other_side(x)
  if x.n == 0 then return ZERO end
  local out, is_exact = arc(marked(x), other, is_radians)
  return finished_arc(out, is_exact, slack, is_radians)
end

function M.arc_cosine(x, is_radians)
  local other, slack = other_side(x)
  if other.n == 0 and sign_of(x) > 0 then return ZERO end
  local out, is_exact = arc(other, marked(x), is_radians)
  return finished_arc(out, is_exact, slack, is_radians)
end

local function key_of(x)
  local digits = x.n and ("%.0f"):format(x.n) or table.concat(x.d, ",") .. (x.sign < 0 and "-" or "+")
  return digits .. "e" .. x.e .. (x.slack and ("s%.17g"):format(x.slack) or "")
end

local known, count_known = {}, 0

local REMEMBERED = {
  "square_root", "root", "logarithm", "exponential", "fraction_power", "sine", "cosine", "tangent", "arc_tangent", "arc_sine", "arc_cosine",
}

for _, name in ipairs(REMEMBERED) do
  local run = M[name]
  M[name] = function(x, other, is_radians)
    local more = type(other) == "table" and key_of(other) or tostring(other)
    local key = name .. key_of(x) .. ";" .. more .. ";" .. tostring(is_radians)
    local out = known[key]
    if out then return out end
    out = run(x, other, is_radians)
    if count_known >= MOST_KNOWN then known, count_known = {}, 0 end
    known[key], count_known = out, count_known + 1
    return out
  end
end

return M
