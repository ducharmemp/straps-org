local T = ...
local decimal = require("straps-org.decimal")

local function read(text)
  local number, problem = decimal.parse(text)
  return number or error(text .. ": " .. tostring(problem))
end

local function text_of(number)
  local digits, power = decimal.digits(number)
  if digits == "0" then return "0" end
  return ("%s%se%d"):format(decimal.sign(number) < 0 and "-" or "", digits, power - #digits + 1)
end

local function list_of(text) return vim.tbl_map(read, vim.split(text, " ")) end

local RUN = {
  ["+"] = function(a, b) return decimal.add(read(a), read(b)) end,
  ["-"] = function(a, b) return decimal.subtract(read(a), read(b)) end,
  ["*"] = function(a, b) return decimal.multiply(read(a), read(b)) end,
  ["/"] = function(a, b) return decimal.divide(read(a), read(b)) end,
  ["\\"] = function(a, b) return decimal.whole_quotient(read(a), read(b)) end,
  ["%"] = function(a, b) return decimal.remainder(read(a), read(b)) end,
  ["<"] = function(a, b)
    T.eq(decimal.order(read(a), read(b)), decimal.compare(read(a), read(b)))
    return decimal.index(decimal.compare(read(a), read(b)))
  end,
  root = function(a) return decimal.square_root(read(a)) end,
  power = function(a, b) return decimal.power(read(a), read(b)) end,
  sum = function(a) return decimal.sum(list_of(a)) end,
  variance = function(a) return decimal.variance(list_of(a), 1) end,
}
for _, mode in ipairs({ "floor", "ceil", "trunc", "half" }) do
  RUN[mode] = function(a, b) return decimal.round(read(a), tonumber(b), mode) end
end

T.test("the results are those of exact fractions", function()
  local file = vim.env.DECIMALS or vim.fs.joinpath(vim.fs.dirname(vim.fs.abspath(arg[0])), "decimal.txt")
  local counts, wrong = {}, {}
  for line in io.lines(file) do
    local kind, a, b, wanted, mark = unpack(vim.split(line, "\t"))
    local ok, number = pcall(RUN[kind], a, b)
    local got = ok and text_of(number) or vim.inspect(number)
    local got_mark = ok and (number.slack and "rounded" or "exact")
    if got ~= wanted or got_mark ~= mark then wrong[#wrong + 1] = { line, got, got_mark } end
    counts[kind] = (counts[kind] or 0) + 1
  end
  if vim.env.DECIMALS then io.stdout:write(#wrong, " wrong of ", vim.inspect(counts), "\n") end
  T.eq({}, vim.list_slice(wrong, 1, 2))
  T.eq({}, vim.tbl_filter(function(kind) return not counts[kind] end, vim.tbl_keys(RUN)))
end)

T.test("a text is read without a loss, or refused with a reason", function()
  for text, wanted in pairs({ ["007"] = "7e0", ["-0"] = "0", ["+1.50"] = "15e-1", [".5"] = "5e-1", ["5."] = "5e0", ["1e3"] = "1e3",
    ["1.25E-7"] = "125e-9", ["0e999"] = "0",
    [("9"):rep(34)] = ("9"):rep(34) .. "e0", ["0." .. ("0"):rep(40) .. "12"] = "12e-42", ["1." .. ("0"):rep(60)] = "1e0",
    ["9.99e307"] = "999e305", ["1e-307"] = "1e-307" }) do
    T.eq({ text, wanted }, { text, text_of(read(text)) })
  end
  for text, reason in pairs({ [("1"):rep(35)] = "digits", ["0." .. ("1"):rep(35)] = "digits", ["1e308"] = "large",
    ["1e99999999999999999999"] = "large", ["1e-308"] = "small",
    ["123456789012345678e400"] = "large" }) do
    T.eq({ text, nil, decimal.REASONS[reason] }, { text, decimal.parse(text) })
  end
  for _, text in ipairs({ "", ".", "-", "e5", "1e", "1,5", "1.2.3", "0x10", "1 2", "nan", "inf", "5-3" }) do
    T.eq({ text }, { text, decimal.parse(text) })
  end
end)

T.test("only rounded numbers have a tolerance", function()
  local third = decimal.divide(read("1"), read("3"))
  local whole = decimal.multiply(third, read("3"))
  T.eq(nil, read("1.5").slack)
  T.eq({ 0, -1 }, { decimal.compare(whole, read("1")), decimal.order(whole, read("1")) })
  T.eq({ 0, -1 }, { decimal.compare(whole, read("1." .. ("0"):rep(30) .. "9")), decimal.compare(whole,
    read("1." .. ("0"):rep(28) .. "9")) })
  T.eq({ -1, 1 }, { decimal.compare(read("1"), read("1." .. ("0"):rep(32) .. "1")), decimal.compare(read("1." .. ("0"):rep(32) .. "1"),
    read("1")) })
  T.eq({ "1e0", "1e0" }, { text_of(decimal.round(whole, 0, "floor")), text_of(decimal.whole_quotient(whole, read("1"))) })
  T.eq({ "0", "0" }, { text_of(decimal.remainder(whole, read("1"))), text_of(decimal.subtract(whole, read("1"))) })
  local large = decimal.add(decimal.multiply(third, read("1e20")), read("1"))
  T.eq("0", text_of(decimal.subtract(decimal.subtract(large, read("1")), decimal.multiply(third, read("1e20")))))
  T.eq(false, pcall(decimal.remainder, decimal.divide(read("1e40"), read("3")), read("7")))
end)

local FUNCTIONS = { exponential = decimal.exponential, logarithm = decimal.logarithm, logarithm_to = decimal.logarithm,
  fraction_power = decimal.fraction_power, geometric_mean = function(...) return decimal.geometric_mean({ ... }) end }
for _, name in ipairs({ "sine", "cosine", "tangent", "arc_sine", "arc_cosine" }) do
  FUNCTIONS[name .. "_degrees"] = function(x) return decimal[name](x, false) end
  FUNCTIONS[name .. "_radians"] = function(x) return decimal[name](x, true) end
end
FUNCTIONS.arc_tangent_degrees = function(y, x) return decimal.arc_tangent(y, x, false) end
FUNCTIONS.arc_tangent_radians = function(y, x) return decimal.arc_tangent(y, x, true) end

T.test("the functions are right to 34 digits", function()
  local file = vim.env.FUNCTIONS or vim.fs.joinpath(vim.fs.dirname(vim.fs.abspath(arg[0])), "functions.txt")
  local counts, wrong = {}, {}
  for line in io.lines(file) do
    local name, given, wanted = unpack(vim.split(line, "\t"))
    local ok, number = pcall(FUNCTIONS[name], unpack(list_of(given)))
    local got = ok and text_of(number) or vim.inspect(number)
    if got ~= wanted then wrong[#wrong + 1] = { line, got } end
    counts[name] = (counts[name] or 0) + 1
  end
  if vim.env.FUNCTIONS then io.stdout:write(#wrong, " wrong of ", vim.inspect(counts), "\n") end
  T.eq({}, vim.list_slice(wrong, 1, 2))
  T.eq({}, vim.tbl_filter(function(name) return not counts[name] end, vim.tbl_keys(FUNCTIONS)))
end)

T.test("exact results of the functions have no mark, and all others have one", function()
  for wanted, number in pairs({ ["2e0"] = decimal.fraction_power(read("4"), read("0.5")),
      ["15e-1"] = decimal.fraction_power(read("2.25"), read("0.5")),
    ["125e-3"] = decimal.fraction_power(read("4"), read("-1.5")), ["3e0"] = decimal.logarithm(read("8"), read("2")),
    ["-3e0"] = decimal.logarithm(read("0.001"), read("10")), ["307e0"] = decimal.logarithm(read("1e307"), read("10")),
    ["4e0"] = decimal.geometric_mean({ read("2"), read("8") }), ["0"] = decimal.logarithm(read("1")),
      ["1e0"] = decimal.exponential(read("0")),
    ["45e0"] = decimal.arc_tangent(read("1"), read("1"), false), ["18e1"] = decimal.arc_cosine(read("-1"), false),
    ["-9e1"] = decimal.arc_sine(read("-1"), false), ["-1e0"] = decimal.cosine(read("180"), false) }) do
    T.eq({ wanted, nil }, { text_of(number), number.slack })
  end
  for _, number in ipairs({ decimal.exponential(read("1")), decimal.logarithm(read("2")), decimal.fraction_power(read("2"), read("0.5")),
    decimal.sine(read("20"), false), decimal.sine(read("1"), true), decimal.arc_tangent(read("1"), read("1"), true),
    decimal.geometric_mean({ read("2"), read("3") }), decimal.logarithm(read("5"), read("7")) }) do
    T.eq(30, math.floor(decimal.magnitude(number) - number.slack + 0.5))
  end
  local almost_square, almost_power = read("1.000000000000000000000000000000002"), read("100000000000000000000.0000000000002")
  assert(decimal.fraction_power(almost_square, read("0.5")).slack)
  assert(decimal.logarithm(almost_power, read("10000000000.00000000000000000000001")).slack)
  local long = "1.00000000000000000000001"
  T.eq({ 1, -1 }, { decimal.sign(decimal.sine(read(long), true)), decimal.sign(decimal.sine(read("-" .. long), true)) })
  local most = {}
  for index = 1, 11 do most[index] = read("999999999999999") end
  T.eq("10999999999999989e0", text_of(decimal.sum(most)))
  for _, reach in ipairs({ { "1e50", "sine" }, { "-1e200", "tangent" } }) do
    local ok, problem = pcall(decimal[reach[2]], read(reach[1]), true)
    T.eq({ reach, false, decimal.REASONS.angle }, { reach, ok, problem.reason })
  end
end)

T.test("the tolerance of a result follows from that of each value", function()
  local function unsure(number, slack) return { n = number.n, d = number.d, sign = number.sign, e = number.e, slack = slack } end
  local two = {
    divide = { "7", "0.3" }, multiply = { "7", "0.3" }, add = { "7", "0.3" }, fraction_power = { "7", "2.3" }, logarithm = { "7", "3" },
    arc_tangent = { "7", "0.3" }, square_root = { "7" }, exponential = { "2.5" }, sine = { "20" }, cosine = { "20" }, tangent = { "70" },
    arc_sine = { "0.97" }, arc_cosine = { "0.97" },
  }
  for name, texts in pairs(two) do
    for place = 1, #texts do
      local exact = vim.tbl_map(read, texts)
      local marked, moved = vim.list_slice(exact), vim.list_slice(exact)
      marked[place] = unsure(exact[place], -10)
      moved[place] = decimal.add(exact[place], read("1e-10"))
      local slack = decimal[name](unpack(marked)).slack
      local change = decimal.subtract(unsure(decimal[name](unpack(moved))), unsure(decimal[name](unpack(exact))))
      assert(math.abs(slack - decimal.magnitude(change)) < 0.31, vim.inspect({ name, place, slack, decimal.magnitude(change) }))
    end
  end
  T.eq(-10, decimal.sum({ unsure(read("7"), -10), read("3") }).slack)
  local root = decimal.square_root(unsure(read("40000"), -10))
  assert(math.abs(root.slack + 10 + math.log10(400)) < 0.01, root.slack)
  local nearly_two = decimal.multiply(decimal.divide(read("2"), read("3")), read("3"))
  local square = decimal.fraction_power(read("-7"), nearly_two)
  T.eq({ "49e0", true }, { text_of(square), square.slack ~= nil })
  assert(math.abs(square.slack - nearly_two.slack - math.log10(49 * math.log(7))) < 0.01, square.slack)
  local mean = decimal.geometric_mean({ unsure(read("7"), -10), read("3") })
  assert(math.abs(mean.slack + 10) < 0.6, mean.slack)
  T.eq(false, pcall(decimal.sine, unsure(read("1e12"), 2), true))
  T.eq(0, decimal.compare(decimal.sine(decimal.PI, true), decimal.ZERO))
  T.eq(false, pcall(decimal.tangent, decimal.divide(decimal.PI, read("2")), true))
end)

T.test("a calculation over a list can be stopped at each number", function()
  local numbers = {}
  for index = 1, 100 do numbers[index] = decimal.index(index) end
  for name, run in pairs({ sum = decimal.sum, product = decimal.product, geometric_mean = decimal.geometric_mean,
    variance = function(list, pause) return decimal.variance(list, 1, pause) end }) do
    local count = 0
    local ok, problem = pcall(run, numbers, function()
      count = count + 1
      if count == 50 then error("stopped", 0) end
    end)
    T.eq({ name, false, "stopped", 50 }, { name, ok, problem, count })
  end
end)
