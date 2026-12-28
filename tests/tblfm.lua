local T = ...
local tblfm = require("straps-org.tblfm")

local function lines(text) return vim.split(text, "\n") end

local function source_of(before)
  local text = lines(before or "")
  return {
    constant = function(name)
      for _, line in ipairs(text) do
        local all = line:match("^#%+CONSTANTS:(.*)$")
        if all then for key, value in all:gmatch("(%w+)=(%S+)") do if key == name then return value end end end
        local property, value = line:match("^:(%w+): +(.+)$")
        if property and "PROP_" .. property == name then return value end
      end
    end,
    table = function(name)
      for index, line in ipairs(text) do
        if line:match("^#%+NAME: (.*)$") == name then
          local out = {}
          while text[index + 1] and text[index + 1]:find("^|") do
            index = index + 1
            out[#out + 1] = text[index]
          end
          return out
        end
      end
    end,
  }
end

local function compact(list)
  return table.concat(vim.tbl_map(function(line)
    if line:find("^|%-") then return "|-" end
    local out = {}
    for _, cell in ipairs(require("straps-org.table").read({ line }).rows[1].cells) do out[#out + 1] = cell.text == "" and " |" or " " .. cell.text .. " |" end
    return "|" .. table.concat(out)
  end, list), "\n")
end

local ROWS = { copy = true, text = true, compare = true, words = true, quoted = true, constants = true, digits = true, zeros = true,
  order = true, sine = true, branch = true, header = true, cookies = true, letters = true, remote = true, wider = true, vlen = true,
  empty = true, fresh = true, decimal = true, rounding = true, backwards = true, joined = true }
local MARKED = { same = 2146, error = 346, refused = 117, differs = 356 }

T.test("every formula of the data file gives the stored result", function()
  local counts, wrong = {}, {}
  for _, line in ipairs(vim.fn.readfile(vim.fs.joinpath(vim.fs.dirname(vim.fs.abspath(arg[0])), "formulas.jsonl"))) do
    local entry = vim.json.decode(line)
    counts[entry.mark] = (counts[entry.mark] or 0) + 1
    local result, problem = tblfm.calculate(lines(entry.table), "#+TBLFM: " .. entry.formula, source_of(entry.before))
    local wanted = entry.mark == "same" and entry.emacs or entry.here
    if entry.mark == "refused" then wanted = nil end
    if entry.mark == "differs" and not ROWS[entry.row] then wrong[#wrong + 1] = "no row " .. tostring(entry.row) end
    local got = result and compact(result.lines)
    if got ~= wanted then
      wrong[#wrong + 1] = ("%s\n%s\n%s, wanted:\n%s\ngot:\n%s"):format(entry.formula, entry.table, entry.mark, wanted or "a refusal", got or problem)
    end
  end
  if vim.env.SHOW then io.stdout:write(table.concat(wrong, "\n\n"), "\n") end
  T.eq({}, #wrong > 0 and { #wrong .. " wrong", wrong[1] } or {})
  T.eq(MARKED, counts)
end)

local function calculate(text, formula, before, options)
  local result, problem = tblfm.calculate(lines(text), "#+TBLFM: " .. formula, source_of(before), options)
  return result and compact(result.lines) or problem, result
end

T.test("a refusal names the formula and the reason", function()
  local function refused(text, formula, wanted)
    local problem, result = calculate(text, formula)
    T.eq(nil, result)
    T.eq(wanted, problem)
  end
  refused("| 1 | 2 |", "$2='(+ 1 2)", "$2='(+ 1 2): Emacs Lisp is not run. Use the functions of formulas, for example lookup()")
  refused("| 1 | 2 |", "$2=sum($1)", "$2=sum($1): there is no function sum: use vsum")
  refused("| 1 | 2 |", "$2=$1;L", "$2=$1;L: the mode L (Lisp) is not supported")
  refused("| 1 | 2 |", "$2=$1;p13", "$2=$1;p13: p13 is not possible: p takes 1 to 12 digits")
  refused("| 1 | 2 |", "$2=$1+1:00",
    "$2=$1+1:00: a time such as 1:00 stands in a cell, not in a formula. For seconds write a number")
  refused("| 1 | 2 |", "$2=($1", '$2=($1: a ")" is missing')
  refused("| 1 | 2 |", "$2=$1 $9", "$2=$1 $9: $9: the table has 2 columns")
  refused("| 1 | 2 |", "@4$1=1", "@4$1=1: @4$1: the table has 1 row")
  refused("| 1 | 2 |", "$2=1::$2=3", "$2=3: two formulas set the column $2")
  refused("| 1 | 2 |", "@1$2=1::@1=3", "@1=3: two formulas set the field @1$2")
  refused("| 1 | 2 |", "$2=$1;%.2f EUR",
    "$2=$1;%.2f EUR: the format %.2f EUR has letters or signs beside the value. Write the unit in the title of the column")
  refused("| 1 | 2 |", "$2=$INVALID+1",
    "$2=$INVALID+1: this formula used a field that was deleted. Write a new reference in place of INVALID")
  refused("| 1 | 2 |", "$2=$1..$INVALID",
    "$2=$1..$INVALID: this formula used a field that was deleted. Write a new reference in place of INVALID")
  refused("| 1 | 2 |", '$2="@INVALID$1"',
    '$2="@INVALID$1": this formula used a field that was deleted. Write a new reference in place of INVALID')
  refused("| 1 | 2 |", "$2=remote(none,@1$1)", "$2=remote(none,@1$1): there is no table with the name or ID none")
end)

T.test("messages tell of passes, order, digits and errors", function()
  local function messages(text, formula, options) return select(2, calculate(text, formula, nil, options)).messages end
  T.eq({}, messages("| 1 | |", "$2=$1+1"))
  T.eq({ "a second pass would change 1 field" }, messages("| 1 | 2 | |", "$2=$3+1::$3=$1"))
  T.eq({ "Emacs would calculate these formulas in another order: 1 field would differ" }, messages("| 1 | 1 | | | | | | | | |", "$10=$2+1::$2=5"))
  T.eq({ "@1$2 is shown with 8 digits. For cents add ;%.2f" }, messages("| 1234567.89 | |", "$2=$1+1"))
  T.eq({}, messages("| 1234567.89 | |", "$2=$1+1;%.2f"))
  T.eq({ "@1$2 is shown with 8 digits. For cents add ;%.2f" }, messages("| 1234567890.12 | |", "$2=$1+1"))
  T.eq({ "@1$2 is shown with 8 digits. For cents add ;%.2f" }, messages("| 9999999999.12 | |", "$2=$1*1"))
  local cents = " is shown with 8 digits. For cents add ;%.2f"
  T.eq({ "@1$2" .. cents }, messages("| 12345678901.2 | |", "$2=$1+1"))
  T.eq({ "@1$2" .. cents }, messages("| 4111111111111111 | |", "$2=$1/7"))
  T.eq({ "@1$2" .. cents }, messages("| 12345678.90 | |", "$2=$1/1.19"))
  T.eq({ "@1$2" .. cents }, messages("| 3000001 | |", "$2=$1/3"))
  T.eq({}, messages("| 2999998 | |", "$2=$1/3"))
  T.eq({}, messages("| 12345678.90 | |", "$2=$1/1.19;%.2f"))
  for _, formula in ipairs({ "$2=$1*1", "$2=$1;N", "$2=$1;EN", "$2=$1;p12", "$2=if(1,$1,0);N" }) do
    T.eq({ formula, { "@1$2" .. cents } }, { formula, messages("| 0.123456789 | |", formula) })
  end
  T.eq({ "@1$2" .. cents }, messages("| 684787.195 | |", "$2=$1+41880.124"))
  T.eq({}, messages("| 684787.195 | |", "$2=$1+41880.124;%.2f"))
  T.eq({ "@1$2 is shown with 15 digits. For cents add ;%.2f" }, messages("| 1.23456789012345678 | |", "$2=$1*1;%s"))
  local later = " is shown with 8 digits, and a later formula calculates with them"
  T.eq({ "@1$2" .. later }, messages("| 1 | | |", "$2=$1/3::$3=$2*3"))
  T.eq({}, messages("| 1 | | |", "$2=$1/3;%.2f::$3=$2*3"))
  T.eq({}, messages("| 1 | | |", "$2=$1/4::$3=$2*3"))
  T.eq({}, messages("| 1 | | |", "$2=($1/3)*3::$3=$2*3"))
  T.eq({ "@2$2" .. later }, messages("| a | |\n|-\n| 1 | |\n| 1 | |", "$2=@-1$2+$1/3;N"))
  local beyond = " shows more digits than the result has, and the last ones can be wrong"
  T.eq({ "@1$2" .. beyond }, messages("| 40 | |", "$2=fact($1);%d"))
  T.eq({ "@1$2" .. beyond }, messages("| 3 | |", "$2=1/$1;%.40f"))
  T.eq({ "@1$2" .. beyond }, messages("| 20 | |", "$2=sin($1);%.40f"))
  T.eq({}, messages("| 3 | |", "$2=1/$1;%.30f"))
  T.eq({ "@1$2" .. beyond }, messages("| 1:20 | |", "$2=$1;t%.40f"))
  T.eq({}, messages("| 1:20 | |", "$2=$1;t"))
  T.eq({ "@1$2" .. beyond }, messages("| 1e40 | |", "$2=$1;T"))
  T.eq({}, messages("| 36e40 | |", "$2=$1;T"))
  T.eq({}, messages("| 20 | |", "$2=sin($1);%s"))
  for formula, reason in pairs({ ["1/0"] = "a division by 0", ["0^-1"] = "a division by 0", ["5%0"] = "a division by 0",
    ["5\\0"] = "a division by 0",
    ["9^9^9"] = "a number is 1e308 or more", ["fact(200)"] = "a number is 1e308 or more", ["1e999*1"] = "a number is 1e308 or more",
    ["0.5^9^9"] = "a number is too close to 0, below 1e-307", ["1e-200*1e-200"] = "a number is too close to 0, below 1e-307",
    ["12345678901234567890123456789012345+1"] = "a number has more than 34 digits", ["1.5^1e20"] = "an exponent has more than 15 digits",
    ["1e40/3%7"] = "a result needs more than 34 digits", ["sqrt(-1)"] = "a function has no value for this number",
    ["tan(90)"] = "a function has no value for this number", ["ln(0)"] = "a function has no value for this number",
    ["abc+1"] = "a value there cannot be calculated with" }) do
    T.eq({ formula, { "#ERROR in @1$2: " .. reason } }, { formula, messages("| 1 | |", "$2=" .. formula) })
  end
  T.eq({ "#ERROR in 2 fields, first @2$2: a number has more than 34 digits", "#ERROR in @4$2: a value there cannot be calculated with" },
    messages("| 1 | |\n| " .. ("1"):rep(35) .. " | |\n| " .. ("1"):rep(200) .. " | |\n| x | |", "$2=$1+1"))
  T.eq({ "#ERROR in @1$2: a division by 0", "#ERROR in @1$3: a field there shows #ERROR" }, messages("| 1 | | |", "$2=1/0::$3=$2+1"))
  T.eq({}, messages("| 1 | |", "$2=$1/0.3"))
  local hour = "| <2026-12-27 Sun 10:00> | <2026-12-27 Sun 09:00> | |"
  T.eq({}, messages(hour, "$3=($1-$2)*24;%.40f"))
  T.eq("1." .. ("0"):rep(40), (calculate(hour, "$3=($1-$2)*24;%.40f"):match("([^ ]*) |$")))
  T.eq({}, messages(hour, "$3=24*($1-$2);%.40f"))
  local several = " holds two times, or days or a date beside a time. A calculation reads one time there at most"
  T.eq({ "@2$1" .. several }, messages("| 1:30 | |\n| 8:00-9:30 | |\n| 1d 2:30 | |", "$2=$1;U"))
  T.eq({ "@1$2" .. several }, messages("| 1:30 | 2026-12-27 14:30 | |", "$3=vsum($1..$2);T"))
  for text, is_named in pairs({ ["1d 2:30"] = true, ["3 d 1:00"] = true, ["at 8:00 to 9:00:30"] = true, ["x <2026-12-27 Sun 10:00>"] = true, ["*3:30*"] = false,
    ["1:30:15"] = false, ["ca. 1:30"] = false, ["x 2 days"] = false, ["dd 1:30"] = false, ["John 3:16"] = false }) do
    T.eq({ text, is_named and { "@1$1" .. several } or {} }, { text, messages("| " .. text .. " | |", "$2=$1;T") })
  end
  T.eq({}, messages("| 8:00-9:30 | |", "$2=$1"))
  T.eq({ "remote(t, @1$1)" .. several }, tblfm.calculate({ "| 1 | |" }, "#+TBLFM: $2=remote(t,@1$1);T",
    { table = function() return { "| 8:00-9:30 |" } end, constant = function() end }).messages)
  T.eq({ "$k" .. several }, messages("| # | |\n| $ | k=8:00-9:30 |", "$2=$k;T"))
  T.eq({}, messages("| 9007199254740993 | 9007199254740992 | |", '$3=if("$1"=="$2",1,$1)'))
  T.eq({ "#ERROR in @1$2: a value there cannot be calculated with" }, messages("| x | |", "$2=$1+1"))
  T.eq({ "$2=6/4*$1: a/b*c is read as a/(b*c), as in Emacs. For a percentage write 100*a/b" }, messages("| 7 | |", "$2=6/4*$1"))
  T.eq({}, messages("| 7 | |", "$2=6/4*$1"))
  T.eq({ "nothing was calculated: the first column holds marks, and no row is marked # or *" }, messages("| # t | |\n|-\n| ! | |", "$2=1"))
  T.eq({ "nothing was calculated: the # in the first row marks a title, and no other row is marked # or *" },
    messages("| # | t |\n| | 2 |", "$2=1"))
  T.eq({}, messages("| # | t |\n| ! | x |", "$2=1"))
  T.eq({ "Emacs would calculate these formulas in another order: 1 field would differ" },
    messages("| # | 5 | |\n| # | 8 | |\n| ^ | g | |\n| # | 1 | |", "$g=7::@4$3=@2$2"))
  local text, steps = ("| 1 | |\n"):rep(10):sub(1, -2), tblfm.LIMITS.steps
  T.eq({}, messages(text, "$2=$1+1"))
  tblfm.LIMITS.steps = 70
  local late = messages(text, "$2=$1+1")
  tblfm.LIMITS.steps = steps
  T.eq({ "it was not checked whether a second pass or the order of Emacs gives other values, because that takes too long" }, late)
  T.eq("| 3 | 5 | 6 |", (calculate("| 3 | | |", "$2=$1+2::$3=$2+1")))
  T.eq("| 1 | 2 | 1 |", (calculate("| 1 | 9 | |", "$2=$3+1::$3=$1", nil, { settle = true })))
  T.eq({ "the values still change after 10 passes" }, messages("| 1 |", "$1=$1+1", { settle = true }))
end)

T.test("whole numbers are complete up to 34 digits", function()
  local function last(formula, text) return vim.trim((calculate(text or "| 9007199254740993 | 9007199254740991 | |",
    "$3=" .. formula):match("([^|\n]*) |$"))) end
  for formula, wanted in pairs({ ["$1+0"] = "9007199254740993", ["$1-$2"] = "2", ["$1==$2"] = "0", ["$1>$2"] = "1", ["$1%2"] = "1",
    ["7%$1"] = "7", ["-$1"] = "-9007199254740993",
    ["vmax($1..$2)"] = "9007199254740993", ["vsum($1..$2)"] = "18014398509481984", ["lookup($2,$1..$2)"] = "9007199254740991",
    ["$1;%d"] = "9007199254740993",
    ["$1;%.2f"] = "9007199254740993.00", ["$1;%s"] = "9007199254740993", ["$1;N"] = "9007199254740993",
    ["$1*$2"] = "81129638414606681695789005144063", ["$1^2%10"] = "9",
    ["2^64;%x"] = "10000000000000000", ["2^64;%X"] = "10000000000000000", ["2^70-1;%X"] = "3FFFFFFFFFFFFFFFFF",
    ["2^64;%o"] = "2000000000000000000000", ["3^40"] = "12157665459056928801",
    ["fact(20)"] = "2432902008176640000", ["fact(30)"] = "265252859812191058636308480000000", ["10^33"] = "1" .. ("0"):rep(33),
    ["10^34"] = "1e34",
    [("9"):rep(34)] = ("9"):rep(34), [("9"):rep(34) .. "+1"] = "1e34", ["2^200"] = "1.606938e60", ["$1*$1*$1"] = "7.3075082e47",
    ["2^60/2^40"] = "1048576",
    ["fact(40);%d"] = "815915283247897734345611269596115900000000000000", ["(-2)^53"] = "-9007199254740992",
    ["10^16-9007199254730001;%d"] = "992800745269999",
    ["vmean($1..$2)"] = "9007199254740992", ["12345678901234567890/7"] = "1.7636684e18", ["mod(21050170012345678,97)"] = "13",
    ["sqrt(1152921504606846976)"] = "1073741824" }) do
    T.eq({ formula, wanted }, { formula, last(formula) })
  end
  local long = "| " .. ("1"):rep(35) .. " | | |"
  for formula, wanted in pairs({ ["$1"] = ("1"):rep(35), ["if(1,$1,2)"] = ("1"):rep(35), ["$1+1"] = "#ERROR", ["$1;%d"] = "#ERROR",
    ["$1;N"] = "#ERROR", ["vcount($1..$1)"] = "1",
    ['if("$1"=="$1",5,6)'] = "5", ["if($1==1,5,6)"] = "#ERROR", ["if(0,$1+1,3)"] = "3" }) do
    T.eq({ formula, wanted }, { formula, last(formula, long) })
  end
  T.eq({ "0.1234567890123456789012345678901234" }, { last("$1;%.34f", "| 0.12345678901234567890123456789012340000 | | |") })
  T.eq({ "9007199254740993:00:00", "9007199254740993:00", "9007199254740993.00" },
    { last("$1;T", "| 9007199254740993:00 | | |"), last("$1;U", "| 9007199254740993:00 | | |"),
    last("$1;t", "| 9007199254740993:00 | | |") })
  T.eq({ "#ERROR", "#ERROR" }, { last("$1+10^20", "| <2026-12-27 Sun> | | |"), last("$1+1", "| 8e36212 | | |") })
end)

T.test("a calculation rounds nothing in between", function()
  local function last(formula) return vim.trim(calculate("| |", "$1=" .. formula):match("^| (.*) |$")) end
  for formula, wanted in pairs({ ["(1/3)*3==1"] = "1", ["150000000.5*50000000.25;%.2f"] = "7500000062500000.13",
    ["vpvar(-331,20.44,213331,84);%.2f"] = "8539214252.22",
    ["vsdev(1767047301951,3499,3429,5649);%.0f"] = "883523648879", ["vsdev(3915287556,517976237860);%.0f"] = "363495983903",
    ["vsdev(1766836800000,1766923200000,1767009600000)"] = "86400000",
    ["vvar(1766836800001,1766836800002,1766836800003)"] = "1", ["vpvar(1766836800001,1766836800003)"] = "1", ["vvar(1,2,4)"] = "2.3333333", ["vvar(1,2)"] = "0.5", ["vvar(0,0,3,3)"] = "3.",
    ["vvar(1.5,2.5,3.5)"] = "1.", ["vpvar(1,3,5)"] = "2.6666667", ["vsdev(9007199254740991,9007199254740989,9007199254740987)"] = "2", ["sqrt(8100000000000001)"] = "90000000.",
    ["sqrt(8100000000000000)"] = "90000000", ["1^-2"] = "1", ["(-1)^-3"] = "-1", ["1234567890123.5;f1"] = "1234567890123.5", ["1000000000000.01;%.2f"] = "1000000000000.01", ["9876543210000.05;%.2f"] = "9876543210000.05", ["9000000000000.01;%.2f"] = "9000000000000.01", ["12345.5;p3T"] = "03:25:00",
    ["vgmean(2.0,8.0)"] = "4.", ["vgmean(1e-200,1e-200)"] = "1e-200",
    ["vgmean(1000,1000,1000,1000,1000,1000)"] = "1000", ["vgmean(2,8)"] = "4", ["vgmean(2,0)"] = "0", ["vgmean(1.5,0)"] = "0.",
    ["round(1.005,2)"] = "1.01", ["round(2.675,2);%.2f"] = "2.68", ["round(-2.5)"] = "-3", ["round(0.49999999999999994)"] = "0", ["floor(1.15,2)"] = "1.15", ["ceil(1.15,2)"] = "1.15",
    ["ceil(1.151,2)"] = "1.16", ["trunc(-1.159,2)"] = "-1.15", ["round(1234.5,-2)"] = "1200", ["round(0.3,20)"] = "0.3", ["round(2.04,1)"] = "2", ["-7.5%2"] = "0.5", ["-7.5\\2"] = "-4",
    ["0.035*1;%.2f"] = "0.04", ["0.1*0.35;%.3f"] = "0.035", ["0.1+0.2;%.17f"] = "0.30000000000000000", ["1/3;n12"] = "0.333333333333",
    ["1/3;n20"] = "0.333333333333", ["1/3;p5"] = "0.33333",
    ["1/3;p5%.8f"] = "0.33333000", ["1766836800123/7;p5"] = "2.5241e11", ["1.00001*100000;p3"] = "1e5" }) do
    T.eq({ formula, wanted }, { formula, last(formula) })
  end
end)

T.test("exact numbers have no tolerance, and rounding errors count as nothing", function()
  local function last(formula) return vim.trim(calculate("| |", "$1=" .. formula):match("^| (.*) |$")) end
  local BIG, THIRTY = "1766836800123", "1." .. ("0"):rep(28)
  for formula, wanted in pairs({ ["0.1+0.2==0.3"] = "1", ["1.1*3>3.3"] = "0", ["1.1*3<=3.3"] = "1", ["if(0.29*100=29,5,6)"] = "5",
    ["if(0.29*100<29,5,6)"] = "6",
    ["1.000000000004==1"] = "0", ["1.000000000004>1"] = "1", ["10000000000.01==10000000000"] = "0", ["0.5==-0.5"] = "0",
    ["1e-20==0"] = "0", ["1e-20>0"] = "1",
    ["1234567890123.0==1234567890124.0"] = "0", ["12345678901234.56<12345678901234.57"] = "1", [THIRTY .. "00001==1"] = "0",
    ["(1/3)*3==1"] = "1", ["(1/3)*3!=1"] = "0", ["(1/3)*3<1"] = "0", ["(1/3)*3>=1"] = "1", ["1/3+1/3+1/3==1"] = "1",
    ["1/3+1/3+1/3-1"] = "0.", ["if(1/3+1/3+1/3-1,5,6)"] = "6",
    ["vsum(1/3,1/3,1/3,-1)"] = "0.", ["(1/3)*3==" .. THIRTY .. "00001"] = "1", ["(1/3)*3==" .. THIRTY:sub(1, -2) .. "1"] = "0",
    ["1/3==0.33333333333333333333333333333"] = "0",
    ["floor((1/3)*3)"] = "1", ["ceil((2/3)*3)"] = "2", ["trunc(-(1/3)*3)"] = "-1", ["((1/3)*3)\\1"] = "1", ["((1/3)*3)%1"] = "0.",
    ["(-(1/3)*3)\\1"] = "-1", ["(10/7)*7;%d"] = "10", ["(10/7)*7;T"] = "00:00:10",
    ["(1/7)*7-1+1e-20"] = "1e-20", ["(1/3+1000000)-1000000==1/3"] = "1", ["((1/3+10000000000)-10000000000)*3==1"] = "1",
    ["(1/3+10^20)-10^20-1/3"] = "0.",
    ["sqrt(2)^2==2"] = "1", ["(1.05^(1/12))^12==1.05"] = "1",
    ["floor((2^(1/365))^365)"] = "2", ["(7^(1/365))^365==7"] = "1", ["(3^(1/365))^365==3.0000001"] = "0",
    ["88118.51*((1+8.44/100)^(1/12))^360;%.2f"] = "1001733.99", ["(1.03^(1/12))^360==1.03^30*1.0000000001"] = "0",
    ["(1.03^(1/12))^360==1.03^30"] = "1", ["log10(5e307)"] = "307.69897", ["log(9e307,10)"] = "307.95424",
    ["log10(1e307)"] = "307.",
    ["(2/3)^900*(3/2)^900==1"] = "1", ["sqrt(2)*sqrt(2)-2"] = "0.", ["sqrt(1.44)"] = "1.2", ["sqrt(1.44)==1.2"] = "1",
    ["sqrt(0.0001)"] = "0.01",
    ["sqrt(1/9)==1/3"] = "1",
    ["2^0.5*2^0.5==2"] = "1", ["4^0.5==2"] = "1", ["8^(1/3)==2"] = "1", ["(-8)^((1/3)*3)"] = "-8.", ["(-8)^((1/3)*3+1e-20)"] = "#ERROR", ["floor(8^(1/3))"] = "2", ["sin(30)==0.5"] = "1",
    ["sin(exp(20.5))==sin(exp(20.5)+1e-22)"] = "1", ["sin(exp(20.5))==sin(exp(20.5)+1e-19)"] = "0", ["sin(20)==sin(20.0001)"] = "0",
   
    ["sin(30)==0.500000000001"] = "0", ["sin(30)==0.50000000000000000000000000000001"] = "1",
    ["sin(20)^2+cos(20)^2==1"] = "1", ["exp(ln(5))==5"] = "1", ["exp(1)==e"] = "1", ["ln(1.0000000000000000001)"] = "1e-19",
    ["1.0000001^12345678.5"] = "3.4368927", ["tan(45)==1"] = "1",
    ["arcsin(0.99999999999999999999)"] = "90.", ["90-arcsin(0.99999999999999999999)"] = "8.1028468e-9", ["arctan(1)"] = "45",
    ["log(8,2)"] = "3", ["log10(0.001)"] = "-3.",
    ["floor(0.29*100)"] = "29", ["ceil(1.1*3*10)"] = "33", ["trunc(-4.35*100)"] = "-435", ["floor(28.99999999999999)"] = "28",
    ["floor(" .. BIG .. ".5)"] = BIG,
    ["floor(1999999999999.999)"] = "1999999999999", ["ceil(2000000000000.001)"] = "2000000000001",
    ["floor(12345678901.23999,2);%.2f"] = "12345678901.23", ["floor(19324945784.98)"] = "19324945784",
    ["round(0.29*100-0.5)"] = "29", ["round(2.5)"] = "3", ["round(-2.5)"] = "-3", ["0.125;%.2f"] = "0.13", ["-0.125;%.2f"] = "-0.13",
    ["0.375;%.2f"] = "0.38", ["1.005*100;%.0f"] = "101", ["2.5;%.0f"] = "3",
    ["0.3%0.1"] = "0.", ["0.7\\0.1"] = "7", ["-0.3%0.1"] = "0.", ["-0.7\\0.1"] = "-7", ["5.3%0.5"] = "0.3", ["5.3\\0.5"] = "10",
    ["4930.98*100%99"] = "78.", ["1e300%7"] = "1.",
    ["0.1+0.2-0.3"] = "0.", ["vsum(0.1,0.2,-0.3)"] = "0.", ["1/(0.1+0.2-0.3)"] = "#ERROR", ["vsum(1e33,0.0001,-1e33)"] = "1e-4",
    [BIG .. ".5-" .. BIG] = "0.5", ["1e-20-2e-20"] = "-1e-20",
    ["12345678901234.56-12345678901234.57"] = "-0.01", ["vsum(9007199254740991.0,1,-1)"] = "9.0071993e15",
    ["916.70+586.50+821.40+696.30-216.51-554.13-2250.26"] = "0.",
    ["836388394308.45+101431701887.71+0.84;%.2f"] = "937820096197.00", ["sin(0.0000000000001);R"] = "1e-13", ["sin(pi);R"] = "0",
    ["cos(0.5*pi);R"] = "0", ["cos(pi);R"] = "-1.", ["sin(3.14159265358979);R"] = "3.2384626e-15",
    ["2000000000000.001*1;%.3f"] = "2000000000000.001", ["vpvar(1/3,1/3,1/3)"] = "0.", ["(3.115/3)*3==3.115"] = "1",
    ["3.115*3/3;%.2f"] = "3.12" }) do
    T.eq({ formula, wanted }, { formula, last(formula) })
  end
end)

T.test("a rounded number near a half counts as the half, in round and in each format", function()
  local function last(formula) return vim.trim(calculate("| |", "$1=" .. formula):match("^| (.*) |$")) end
  for ending, wanted in pairs({ [";%.2f"] = { "3.12", "3.11" }, [";%.2e"] = { "3.12e+00", "3.11e+00" }, [";%.3g"] = { "3.12", "3.11" },
    [";%.2E"] = { "3.12E+00", "3.11E+00" }, [";%.3G"] = { "3.12", "3.11" }, [";f2"] = { "3.12", "3.11" }, [";n3"] = { "3.12", "3.11" },
    [";s3"] = { "3.12e0", "3.11e0" }, [";e3"] = { "3.12e0", "3.11e0" }, [";p3"] = { "3.12", "3.11" } }) do
    for number, place in pairs({ ["(3.115/3)*3"] = 1, ["exp(ln(3.115))"] = 1, ["3.115"] = 1, ["(3.114999999999999999999999999/3)*3"] = 2,
      ["exp(ln(3.114999999999999999999999999))"] = 2, ["3.114999999999999999999999999999999"] = 2 }) do
      T.eq({ number .. ending, wanted[place] }, { number .. ending, last(number .. ending) })
      T.eq({ number .. ending, "-" .. wanted[place] }, { number .. ending, last("-(" .. number .. ")" .. ending) })
    end
  end
  for formula, wanted in pairs({ ["round((3.115/3)*3,2)"] = "3.12", ["round(-(3.115/3)*3,2)"] = "-3.12", ["round((2.5/3)*3)"] = "3",
    ["round((2.499999999999999999999999999/3)*3)"] = "2", ["round(2.499999999999999999999999999999999)"] = "2",
    ["round(exp(ln(2.5)))"] = "3", ["round(exp(ln(2.499999999999999999999999999)))"] = "2", ["(1.23456785/3)*3"] = "1.2345679",
    ["(1.23456784999999999999/3)*3"] = "1.2345678",
    ["(0.5/3)*3;%.0f"] = "1", ["(1000/3-333)*3*11214;t"] = "3.12", ["(1000/3-333)*3*11214;t%.2f"] = "3.12",
    ["(1.00000000000000005/3)*3;%.16f"] = "1.0000000000000001",
    ["2/3;%.3f"] = "0.667", ["sin(20);%s"] = "0.342020143325669", ["(1000/3-333)*3*1.000000000000015;%s"] = "1.00000000000002",
    ["(1e16/3)*3+0.5;%s"] = "10000000000000001", ["(9.995/3)*3;%.2f"] = "10.00",
    ["(0.00995/3)*3;f2"] = "1e-2", ["0.00995;f2"] = "1e-2", ["(0.01/3)*3;f2"] = "0.01",
    ["(0.07/7);f2"] = "0.01", ["1-(2.97/3);f2"] = "0.01" }) do
    T.eq({ formula, wanted }, { formula, last(formula) })
  end
end)

T.test("each function belongs to the kind that the table names", function()
  local calculator, decimal = require("straps-org.calculate"), require("straps-org.decimal")
  local samples = { log = "log(3,7)", arctan2 = "arctan2(1,3)", arcsin = "arcsin(0.3)", arccos = "arccos(0.3)",
    ["mod"] = "mod(7.5,2)", fact = "fact(5)", ["^"] = "3^-1", ["^fraction"] = "2^0.3",
    ["/"] = "1/3", ["\\"] = "7.5\\2", ["!"] = "!5",
    ["if"] = "if(1,2,3)", lookup = "lookup(2,$1..$1)", lookup_last = "lookup_last(2,$1..$1)", string = "string($2)" }
  local digits = { rounded = 30 }
  local function result(formula)
    local reader = { at = function(at)
      if formula:sub(at, at) ~= "$" then return nil end
      local is_range = formula:sub(at + 2, at + 3) == ".."
      local two = { number = decimal.index(2), whole = true }
      return { op = "field", read = function() return is_range and { list = { two } } or { text = "x" } end }, at + (is_range and 6 or 2)
    end }
    return calculator.evaluate(calculator.read(formula, reader), { modes = {}, step = function() end, pause = function() end })
  end
  for _, name in ipairs(calculator.names) do assert(name == "if" or name == "remote" or calculator.KINDS[name], name) end
  for name, kind in pairs(calculator.KINDS) do
    local formula = samples[name] or name:find("^%p$") and "7.5" .. name .. "2" or name:find("^v") and name .. "(1.5,2.5,7)" or name ..
      "(7.5)"
    if name == "min" or name == "max" then formula = name .. "(1.5,2)" end
    local number = result(formula).number
    local slack = number and number.slack
    local found = slack and math.floor(decimal.magnitude(number) - slack + 0.5) or nil
    T.eq({ name, digits[kind] }, { name, found })
  end
end)

local function stamp(minutes, is_active)
  local date = require("straps-org.date")
  local out = { active = is_active, hour = math.floor(minutes % 1440 / 60), minute = minutes % 60 }
  out.year, out.month, out.day = date.from_day_number(math.floor(minutes / 1440))
  return date.format(out)
end

T.test("dates with times are calculated in whole minutes", function()
  math.randomseed(12)
  local function last(cells, formula) return vim.trim(calculate(cells, "$3=" .. formula):match("([^|]*) |$")) end
  for _ = 1, tonumber(vim.env.COUNT) or 200 do
    local a = math.random(0, 60000 * 1440)
    local b, count = math.random(2) == 1 and a + math.random(-3000, 3000) or math.random(0, 60000 * 1440), math.random(-100000, 100000)
    local two = ("| %s | %s | |"):format(stamp(a, true), stamp(b, true))
    local plus = ("| %s | %d | |"):format(stamp(a, true), count)
    for formula, wanted in pairs({ ["floor(($1-$2)*1440)"] = ("%d"):format(a - b), ["($1-$2)*1440;%d"] = ("%d"):format(a - b), [("($1-$2)*1440==%d"):format(a - b)] = "1",
      ["$2+($1-$2)==$1"] = "1", ["$1<$2"] = a < b and "1" or "0", ["$1==$2"] = a == b and "1" or "0" }) do
      T.eq({ two, formula, wanted }, { two, formula, last(two, formula) })
    end
    for formula, wanted in pairs({ ["$1+$2/1440"] = a + count, ["$1-$2/24"] = a - count * 60, ["$1+$2"] = a + count * 1440, ["$1+$2/4320+$2/4320+$2/4320"] = a + count }) do
      T.eq({ plus, formula, stamp(wanted) }, { plus, formula, last(plus, formula) })
    end
  end
  local noon = "| <2026-12-27 Sun 12:00> | <2026-12-27 Sun> | |"
  for formula, wanted in pairs({ ["$1-$2"] = "0.5", ["$1-$1"] = "0", ["$2+1/3"] = "[2026-12-27 Sun 08:00]", ["$2+1.5"] = "[2026-12-28 Mon 12:00]", ["$2+2.0"] = "[2026-12-29 Tue]",
    ["$1+1/4320==$1"] = "0", ["$1+1/4320>$1"] = "1", ["$1+1/4320+1/4320==$1+2/4320"] = "1", ["($1+1/4320-$1)*4320==1"] = "1", ["$1+30/24480+19/24480==$1+49/24480"] = "1",
    ["$1+20/17280+10/17280==$1+30/17280"] = "1", ["$1+31/14400+23/14400==$1+54/14400"] = "1", ["$1+1/2880"] = "[2026-12-27 Sun 12:01]",
    ["$1+1/2881"] = "[2026-12-27 Sun 12:00]" }) do
    T.eq({ formula, wanted }, { formula, last(noon, formula) })
  end
end)

T.test("a format gets the number that was calculated", function()
  math.randomseed(13)
  local function last(formula) return vim.trim(calculate("| |", "$1=" .. formula):match("^| (.*) |$")) end
  for formula, wanted in pairs({ ["1766836800123.5;%d"] = "1766836800123", ["1766836800123.5;%i"] = "1766836800123", ["1766836800123.5;%x"] = "19b5fae0a7b", ["1766836800123.5;%o"] = "31553753405173",
    ["1766836800123.5;%s"] = "1766836800123.5", ["1234567890123456.5;%s"] = "1234567890123456.5", ["1/3;%s"] = "0.333333333333333", ["0.1+0.2;%s"] = "0.3", ["100.0;%s"] = "100", ["0.0;%s"] = "0",
    ["1e-20;%s"] = "1e-20", ["100000001+0.5;T"] = "27777:46:41", ["100000001+0.5;U"] = "27777:46", ["-100000001-0.5;T"] = "-27777:46:41", ["0.29*100;%d"] = "29", ["-0.29*100;%d"] = "-29", ["0.29*100;T"] = "00:00:29",
    ["1.1*3*10;%x"] = "21", ["28.999;%d"] = "28", ["9.6;%.0e"] = "1e+01", ["9.996;%.2e"] = "1.00e+01", ["99999.95;%.3g"] = "1e+05",
    ["-3.5;%06.1f"] = "-003.5", ["3.5;%+d"] = "+3",
    ["1e-5*1.25;%G"] = "1.25E-05", ["0.000125;%g"] = "0.000125", ["7;%-4d"] = "7", ["2^70;%s"] = "1180591620717411303424",
    ["-31;%5x"] = "-1f", ["19324945784.98;%d"] = "19324945784", ["1000000000.96;%d"] = "1000000000",
    ["99999999999999.96;%d"] = "99999999999999",
    ["1234567890119999.5;%d"] = "1234567890119999", ["5025;t"] = "1.40", ["5025;t%.4f"] = "1.3958", ["5025;t%s"] = "1.40", ["4842.36;t%.1f"] = "1.3", ["7199;t%d"] = "1",
    ["1234567890123456.5;f1"] = "1234567890123456.5", ["123456789012345.67;%.2f"] = "123456789012345.67", ["123456789012345.67;f2"] = "123456789012345.67" }) do
    T.eq({ formula, wanted }, { formula, last(formula) })
  end
  for _ = 1, tonumber(vim.env.COUNT) or 100 do
    for power = 5, 14 do
      local first, second = math.floor(math.random() * 10 ^ power), math.floor(math.random() * 10 ^ power)
      local third = math.random(2) == 1 and 100 - (first + second) % 100 or math.random(0, 99)
      local all = first + second + third
      local function text(cents) return ("%d.%02d"):format(math.floor(cents / 100), cents % 100) end
      local whole, right = math.floor(all / 100), text(first) .. "+" .. text(second) .. "+" .. text(third)
      for format, wanted in pairs({ d = ("%d"):format(whole), x = ("%x"):format(whole), [".2f"] = text(all) }) do
        T.eq({ right, format, wanted }, { right, format, last(right .. ";%" .. format) })
      end
      T.eq({ right, ("%02d:%02d:%02d"):format(math.floor(whole / 3600), math.floor(whole % 3600 / 60), whole % 60) }, { right, last(right .. ";T") })
    end
  end
end)

T.test("amounts give the results of whole cents", function()
  math.randomseed(11)
  local wrong, counts = {}, {}
  local function text(value, unit)
    local size = math.abs(value)
    return ("%s%d.%0" .. (unit == 100 and 2 or 3) .. "d"):format(value < 0 and "-" or "", math.floor(size / unit), size % unit)
  end
  local function check(kind, table_text, formula, wanted)
    counts[kind] = (counts[kind] or 0) + 1
    local got = tonumber(calculate(table_text, formula):match("([^| ]*) |$"))
    if got ~= tonumber(wanted) then wrong[#wrong + 1] = { table_text, formula, wanted, got } end
  end
  for _ = 1, tonumber(vim.env.COUNT) or 300 do
    local unit = math.random(2) == 1 and 100 or 1000
    local function amount() return math.random(-1, 1) * math.random(0, 10 ^ math.random(1, 9)) + math.random(0, 99) end
    local a, b = amount(), amount()
    local c = math.random(3) == 1 and amount() or a + b
    local cells = ("| %s | %s | %s | |"):format(text(a, unit), text(b, unit), text(c, unit))
    check("sum", cells, "$4=($1+$2-$3)*" .. unit .. ";%.0f", ("%d"):format(a + b - c))
    check("zero", cells, "$4=if($1+$2-$3,1,0)", a + b == c and "0" or "1")
    check("vsum", cells, "$4=if(vsum($1..$2)-$3,1,0)", a + b == c and "0" or "1")
    local sign, is_true = unpack(({ { "==", a + b == c }, { "!=", a + b ~= c }, { "<", a + b < c }, { "<=", a + b <= c }, { ">", a + b > c },
      { ">=", a + b >= c } })[math.random(6)])
    check(sign, cells, "$4=$1+$2" .. sign .. "$3", is_true and "1" or "0")
    if b ~= 0 then
      if math.random(2) == 1 then a = b * math.random(-900, 900) end
      cells = ("| %s | %s | |"):format(text(a, unit), text(b, unit))
      check("\\", cells, "$3=$1\\$2", ("%d"):format(math.floor(a / b)))
      check("%", cells, "$3=($1%$2)*" .. unit .. ";%.0f", ("%d"):format(a - b * math.floor(a / b)))
    end
    local price, count = math.random(1, 99999), math.random(1, 1000)
    check("floor", ("| %s | %d | |"):format(text(price, unit), count), "$3=floor($1*$2)", ("%d"):format(math.floor(price * count / unit)))
    check("ceil", ("| %s | %d | |"):format(text(price, unit), count), "$3=ceil($1*$2)", ("%d"):format(math.ceil(price * count / unit)))
  end
  for size = 1, 3 do
    local rows, total, length = {}, 0, 10 ^ (size + 1) * 3
    for index = 1, length do
      local value = math.random(-10 ^ 6, 10 ^ 7)
      rows[index], total = "| " .. text(value, 100) .. " |", total + value
    end
    vim.list_extend(rows, { "| " .. text(-total, 100) .. " |", "|---|", "| |" })
    T.eq({ length, "| 0. |" }, { length, calculate(table.concat(rows, "\n"), "@>$1=vsum(@1..@-1)"):match("[^\n]*$") })
  end
  if vim.env.COUNT then io.stdout:write(#wrong, " wrong of ", vim.inspect(counts), "\n") end
  T.eq({}, vim.list_slice(wrong, 1, 2))
end)

T.test("whole numbers are exact", function()
  math.randomseed(7)
  local LARGE, wrong, count = 2LL ^ 53, {}, 0
  local function number()
    local kind = math.random(4)
    if kind == 1 then return LARGE + math.random(-4, 2) end
    if kind == 2 then return math.random(1, 9) * 10LL ^ math.random(11, 14) + math.random(0, 999999) end
    if kind == 3 then return LARGE / math.random(1, 9) + math.random(-2, 2) end
    return 0LL + math.random(0, 100000000)
  end
  local function text(value) return (tostring(value):gsub("LL$", "")) end
  local function applied(sign, a, b)
    if sign == "+" then return a + b elseif sign == "-" then return a - b end
    return math.abs(tonumber(a) * tonumber(b)) < 4e18 and a * b or nil
  end
  for _ = 1, 3000 do
    local a, b, c, signs = number(), number(), number(), {}
    for index = 1, 2 do signs[index] = ({ "+", "-", "*" })[math.random(3)] end
    local first = applied(signs[1], a, b)
    local second = first and applied(signs[2], first, c)
    if second then
      count = count + 1
      local tests = math.random(2) == 1
      local formula = ("($1%s$2)%s%s"):format(signs[1], signs[2], text(c))
      if tests then formula = ("if((%s)==(%s),1,0)"):format(formula, text(second)) end
      local got = calculate(("| %s | %s | |"):format(text(a), text(b)), "$3=" .. formula):match("([^| ]*) |$")
      if got ~= (tests and "1" or text(second)) then wrong[#wrong + 1] = { formula, text(a), text(b), text(second), got } end
    end
  end
  T.eq({}, vim.list_slice(wrong, 1, 2))
  assert(count > 1000, count)
end)

T.test("a duration is found inside other text", function()
  T.eq("| L | Headline | Time | h |\n|-\n| | *Total time* | *3:30* | 3.50 |\n|-\n| 1 | A | 3:30 | 3.50 |",
    (calculate("| L | Headline | Time | h |\n|-\n| | *Total time* | *3:30* | |\n|-\n| 1 | A | 3:30 | |", "$4=$3;t")))
  T.eq("| ca. 1:30 | 01:30 |", (calculate("| ca. 1:30 | |", "$2=$1;U")))
  T.eq("| at 8:00 to 9:00 | 08:00 |", (calculate("| at 8:00 to 9:00 | |", "$2=$1;U")))
  T.eq("| " .. ("x"):rep(97) .. "1:30 | #ERROR |", (calculate("| " .. ("x"):rep(97) .. "1:30 | |", "$2=$1;U")))
end)

T.test("lookup finds the first or the last fitting row", function()
  local text = "| a | 1 |\n| b | 2 |\n| a | 3 |\n| | 4 |\n| <2026-12-27> | 5 |\n|-\n| a | |"
  local function found(formula)
    local out = calculate(text, "@>$2=" .. formula)
    return out:match("([^|\n]*) |$") or out
  end
  T.eq(" 1", found("lookup($1, @1$1..@5$1, @1$2..@5$2);E"))
  T.eq(" 3", found("lookup_last($1, @1$1..@5$1, @1$2..@5$2);E"))
  T.eq(" 2", found("lookup(b, @1$1..@3$1, @1$2..@3$2)"))
  T.eq(" b", found("lookup(2, @1$2..@3$2, @1$1..@3$1)"))
  T.eq(" 5", found("lookup(@5$1, @1$1..@5$1, @1$2..@5$2);E"))
  T.eq(" 2", (calculate("| 5 kg | 1 |\n| 5 | 2 |\n|-\n| 5 | |", "@>$2=lookup($1, @1$1..@2$1, @1$2..@2$2)"):match("([^|\n]*) |$")))
  T.eq(" #ERROR", found("lookup(z, @1$1..@5$1, @1$2..@5$2);E"))
  T.eq(true, found("lookup($1, @1$1..@5$1, @1$2..@5$2)"):find("have different sizes. With empty cells, add ;E", 1, true) ~= nil)
end)

T.test("limits stop a calculation and nothing is returned", function()
  local function refusal(text, formula)
    local started = vim.uv.hrtime()
    local problem, result = calculate(text, formula)
    T.eq(nil, result)
    assert((vim.uv.hrtime() - started) / 1e9 < 1.5)
    return problem
  end
  local function has(wanted, text) if not text:find(wanted, 1, true) then error(("%s is not in %s"):format(wanted, text), 2) end end
  has("nested deeper than 50", refusal("| 1 |", "$1=" .. ("("):rep(300) .. "1" .. (")"):rep(300)))
  has("nested deeper than 50", refusal("| 1 |", "$1=" .. ("-"):rep(300) .. "1"))
  has("nested deeper than 50", refusal("| 1 |", "$1=" .. ("2^"):rep(300) .. "1"))
  has("longer than 2000 characters", refusal("| 1 |", "$1=1" .. ("+1"):rep(1000)))
  has("more than 200 formulas", refusal("| 1 |", ("@1$1=1::"):rep(201)))
  has("more than 50000 cells", refusal(("| 1 | 2 |\n"):rep(25001):sub(1, -2), "$1=1"))
  T.eq(true, vim.startswith(calculate("| a | b |\n|-\n" .. ("| 1 | 2 |\n|-\n"):rep(24999):sub(1, -5), "@2$1=3"), "| a |"))
  T.eq(true, vim.startswith(calculate(("| 1 | 2 |\n|-\n"):rep(300):sub(1, -5), "@1$100=3"), "| 1 |"))
  has("the table has 1 column", refusal("| 1 |", "$101=1"))
  has("need more than 0.1 seconds", (function()
    tblfm.SECONDS = 0.1
    local out = refusal(("| 1 | 2 |\n"):rep(8000):sub(1, -2), "$2=vsum(@1$1..@0$1)")
    tblfm.SECONDS = 1
    return out
  end)())
  local rows = {}
  for index = 1, 24000 do rows[index] = ("| %d.%02d | |"):format(index * 37 % 99991, index % 100) end
  local column, ranges = table.concat(rows, "\n"), ("@1$1..@>$1,"):rep(19) .. "1"
  tblfm.SECONDS = 0.3
  for _, name in ipairs({ "vprod", "vmedian", "vvar", "vpsdev", "vgmean", "vhmean" }) do
    local started = vim.uv.hrtime()
    has("need more than 0.3 seconds", refusal(column, "@1$2=" .. name .. "(" .. ranges .. ")"))
    local seconds = (vim.uv.hrtime() - started) / 1e9
    assert(seconds < 0.6, name .. " " .. seconds)
  end
  tblfm.SECONDS = 1
  has("longer than 1000 characters", refusal("| " .. ("x"):rep(600) .. " | |", '$2="$1$1"'))
  has("the width or the number of digits", refusal("| 1 | |", "$2=$1;%999999s"))
  has("the width or the number of digits", refusal("| 1 | |", "$2=$1;%100d"))
  local long = vim.split(("| 1 | 2 |\n"):rep(3000), "\n")
  has("need more than 0.001 seconds", select(2, tblfm.calculate({ "| 1 | |" }, "#+TBLFM: $2=remote(t,@1$1)",
    { table = function() return long end }, { seconds = 0.001 })))
  local names = {}
  for index = 1, 21 do names[index] = "remote(t" .. index .. ",@1$1)" end
  local function other() return { "| 1 |" } end
  local function sum(count) return "#+TBLFM: $2=" .. table.concat(names, "+", 1, count) end
  T.eq("| 1 | 20 |", tblfm.calculate({ "| 1 | |" }, sum(20), { table = other }).lines[1])
  has("at most 20 other tables", select(2, tblfm.calculate({ "| 1 | |" }, sum(21), { table = other })))
  T.eq("| #ERROR |", (calculate("| 1 |", "$1=9^9^9^9")))
  T.eq("| #ERROR |", (calculate("| 1 |", "$1=170!*170!")))
  has("with 100 columns the table has more than 50000 cells", refusal(("| 1 | 2 |\n"):rep(600):sub(1, -2), "$100=1"))
  has("with 100 columns the table has more than 50000 cells", refusal(("| 1 | 2 |\n"):rep(600):sub(1, -2), "@1$100=1"))
  has("a formula line is longer than 20000 characters", refusal("| 1 |", ("a::"):rep(200000)))
  has("a formula line is longer than 20000 characters", refusal("| 1 |", "$1=1::a" .. (" "):rep(50000) .. "b"))
  has("a text in quotes is longer than 100000 characters",
    refusal("| " .. ("x"):rep(1000000) .. " | |", '$2=if("' .. ("$1"):rep(600) .. '"=="x",1,0)'))
  has("a text in quotes is longer than 100000 characters",
    refusal(("| 123456789 | 2 |\n"):rep(12000):sub(1, -2), '$2=if("@1$1..@>$1"=="x",1,0)'))
  has("two formulas set the field @1$1", refusal(("| 1 | 2 |\n"):rep(20000):sub(1, -2), ("@1$1..@>$2=1::"):rep(199) .. "$1=1"))
  for _, ending in ipairs({ "x", "%", ":00", "" }) do
    local started = vim.uv.hrtime()
    calculate("| " .. ("1"):rep(100000) .. ending .. " | |", "$2=$1+1;T")
    local out = calculate("| " .. ("1"):rep(100000) .. ending .. " | |", "$2=$1+1")
    T.eq(" #ERROR |", out:sub(-9))
    assert((vim.uv.hrtime() - started) / 1e9 < 1)
  end
  has("a function takes at most 500000 values", refusal(("| 1 | 2 |\n"):rep(24000):sub(1, -2), "$2=vsum(" .. ("@1$1..@>$1,"):rep(98) .. "1)"))
  local started = vim.uv.hrtime()
  has("remote takes", refusal("| 1 |", "$1=remote(" .. (" "):rep(1900)))
  assert((vim.uv.hrtime() - started) / 1e9 < 0.2)
  has("NUL", refusal("| 1 |", "$1=1\0"))
end)

T.test("no text makes the reader fail with an error of its own", function()
  local pieces = { "$1", "@2", "..", "@I", "$", "@", "(", ")", "+", "-", "*", "/", "^", "%", "!", "::", "=", ";", "\"", "if(", "vsum(", "remote(", ",",
    "T", "N", "%.2f", "%", "1", "0.5", "e", "x", "\\", "&&", "||", "<", ">", "?", ":", "'", "\255", "ä", " ", "B1", "@#", "$#", "[", "]", "|", "e5", "INVALID" }
  math.randomseed(7)
  local good = 0
  for _ = 1, 20000 do
    local parts = {}
    for index = 1, math.random(1, 9) do parts[index] = pieces[math.random(#pieces)] end
    local formula = "$2=" .. table.concat(parts)
    local ok, result = pcall(calculate, "| 1 | 2 |\n|-\n| x | |", formula)
    if not ok then error(formula .. "\n" .. tostring(result)) end
    if type(result) == "string" and result:find("^|") then good = good + 1 end
  end
  assert(good > 500, good)
end)

local MOVES = {
  { "insert_row", { 1 }, "@1$1=@<$1+@I$1+$<", "@2$1=@<$1+@I$1+$<" },
  { "insert_row", { 2 }, "@2$1=@1$1+@3$2::$2=$1", "@3$1=@1$1+@4$2::$2=$1" },
  { "insert_row", { 2 }, "@2$1=remote(T,@2$1)+@-1$1+@>$1+@<$1+@I$1", "@3$1=remote(T,@2$1)+@-1$1+@>$1+@<$1+@I$1" },
  { "delete_row", { 2 }, "@2$1=5::$2=@2$1+@3$1", "$2=$INVALID+@2$1" },
  { "delete_row", { 2 }, "@2$1..@3$2=7::@4$1=vsum(@2$1..@3$1)", "@2$1..@2$2=7::@3$1=vsum($INVALID..@2$1)" },
  { "delete_row", { 2 }, "@1$1..@2$2=7", "@1$1..@1$2=7" },
  { "delete_row", { 2 }, "@2=7", nil },
  { "move_row", { 1, 1 }, "@1$1=@2$2;%.2f", "@2$1=@1$2;%.2f" },
  { "insert_column", { 2 }, "$2=$1+$3::$3=\"$2\"::@1$>=$#", "$3=$1+$4::$4=\"$3\"::@1$>=$#" },
  { "insert_column", { 1 }, "$2=$-1+$+1+$0", "$3=$-1+$+1+$0" },
  { "delete_column", { 2 }, "$2=1::$3=$1+$2::$1=vsum($2..$3)", "$2=$1+$INVALID::$1=vsum($INVALID..$2)" },
  { "move_column", { 1, 1 }, "$1=$2+2e3+$3;N%.1f::@2$2=vsum(@1$1..@2$1)", "$2=$1+2e3+$3;N%.1f::@2$1=vsum(@1$2..@2$2)" },
  { "move_column", { 1, 1 }, "$3=A1+\"A1\"", "$3=@1$2+\"A1\"" },
  { "insert_column", { 3 }, "$2=$1", "$2=$1" },
  { "insert_column", { 1 }, "$5=$1+$2+$9", "$6=$2+$3+$10" },
  { "insert_column", { 4 }, "$4=$1", "$5=$1" },
  { "delete_column", { 1 }, "$5=$2", "$4=$1" },
  { "insert_row", { 1 }, "@6$1=@5$1", "@7$1=@6$1" },
  { "move_row", { 1, 1 }, "@6$1=5", "@6$1=5" },
  { "insert_column", { 1 }, '$3=if("$1 $2"=="$2..$3",$1,"a\\"$1")', '$4=if("$2 $3"=="$3..$4",$2,"a\\"$2")' },
  { "delete_column", { 2 }, '$3=if("$2"=="x",$1,"$2..$3")', '$2=if("$INVALID"=="x",$1,"$INVALID..$2")' },
  { "move_column", { 1, 1 }, '$3="\\"A1"', '$3="\\"A1"' },
  { "insert_column", { 1 }, '$3="remote(T,@1$2) $2"', '$4="remote(T,@1$2) $3"' },
  { "move_column", { 1, 1 }, "$3=2A1+2e3A1", "$3=2@1$2+2e3@1$2" },
  { "insert_column", { 1 }, "$2=$name+$PROP_x2+remote(X, $2) ::  $1 = 5", "$3=$name+$PROP_x2+remote(X, $2) ::  $2 = 5" },
}

T.test("the time left can be less than the usual limit", function()
  local rows = {}
  for index = 1, 3000 do rows[index] = "| " .. index .. " |  |" end
  local source = { unit = 3600, constant = function() end, table = function() end }
  assert(tblfm.calculate(rows, "#+TBLFM: $2=$1*2+1", source))
  local result, problem = tblfm.calculate(rows, "#+TBLFM: $2=$1*2+1", source, { seconds = 0 })
  T.eq({ nil, "$2=$1*2+1: the formulas need more than 0 seconds, so nothing was changed" }, { result, problem })
end)

T.test("formulas follow the rows and columns", function()
  local tables = require("straps-org.table")
  for _, case in ipairs(MOVES) do
    local model = tables.read({ "| a | b | c |", "| d | e | f |", "| g | h | i |", "| j | k | l |", "#+TBLFM: " .. case[3], "text" })
    tblfm.follow(model, function() tables[case[1]](model, unpack(case[2])) end)
    T.eq(case[4] and { "#+TBLFM: " .. case[4], "text" } or { "text" }, model.after)
  end
end)

T.test("a formula line that becomes empty stays while others follow", function()
  local tables = require("straps-org.table")
  local function after(texts)
    local model = tables.read(vim.list_extend({ "| a | b |", "| c | d |" }, texts))
    tblfm.follow(model, function() tables.delete_row(model, 2) end)
    return model.after
  end
  T.eq({ "#+TBLFM:", "#+TBLFM: $2=$1" }, after({ "#+TBLFM: @2$1=7", "#+TBLFM: $2=$1" }))
  T.eq({ "text", "#+TBLFM: $2=$1" }, after({ "#+TBLFM: @2$1=7", "text", "#+TBLFM: $2=$1" }))
  T.eq({ "#+TBLFM: $2=$1" }, after({ "#+TBLFM: $2=$1", "#+TBLFM: @2$1=7" }))
  local problem, result = calculate("| 1 | 2 |", "")
  T.eq({ "the line has no formula", nil }, { problem, result })
  T.eq({ true, false, false }, vim.tbl_map(tblfm.is_empty, { "  #+tblfm: ", "#+TBLFM: $1=2", "#+NAME:" }))
end)

T.test("the values of names can be other names, and no other references", function()
  local rows = "| | 5 | |\n| $ | w=$k | k=4 |\n| $ | a=$b | b=$a |\n| $ | r=$2+1 | m=me@home |\n| # | 1 | |"
  T.eq(" 9 |", (calculate(rows, "$3=$w+5")):sub(-4))
  T.eq(" me@home |", (calculate(rows, '$3="$m"')):sub(-10))
  T.eq("$3=$r: the value of $r holds a reference. Write the reference in the formula", (calculate(rows, "$3=$r")))
  T.eq("$3=$a: the value of $a holds a reference. Write the reference in the formula", (calculate(rows, "$3=$a")))
  T.eq('$3="$nix": $nix is not known. Names come from the marked rows of the table, #+CONSTANTS and properties ($PROP_Name)',
    (calculate(rows, '$3="$nix"')))
end)

T.test("the used cells are found inside quotes and beside wrong parts, up to a limit", function()
  local rows = { "| 1 | 2 | 3 |", "|---|", "| 4 | 5 | 6 |" }
  T.eq({ { 1, 1 }, { 3, 2 }, { 3, 2 } }, tblfm.cells_used(rows, 'if("x @1$1"=="a",$2,$9)+$who+$2..;%.2f$3', 3, 3, 300))
  T.eq({ { 1, 1 }, { 1, 2 }, { 1, 3 } }, tblfm.cells_used(rows, "vsum(@1$1..@2$3)+$1", 3, 3, 3))
  T.eq({}, tblfm.cells_used(rows, "remote(T,@1$1)+@#", 3, 3, 300))
end)

T.test("a single changed row follows the same rule for marks as the whole table", function()
  local function changed(text, line) return (calculate(text, "$3=$2+1", nil, { line = line })) end
  T.eq("| # | t | x |\n| | 2 | |", changed("| # | t | x |\n| | 2 | |", 1))
  T.eq("| # | 1 | 2 |\n| # | 2 | |", changed("| # | 1 | x |\n| # | 2 | |", 1))
  T.eq("| # | 1 | 2 |", changed("| # | 1 | |", 1))
end)

T.test("a table of 1,000 rows with 5 formulas is calculated within 200 ms", function()
  local rows = {}
  for index = 1, 1000 do rows[index] = ("| %d | %d.5 | | | | | |"):format(index, index % 17) end
  local best = math.huge
  for _ = 1, 3 do
    local started = vim.uv.hrtime()
    local result = tblfm.calculate(rows, "#+TBLFM: $3=$1*$2::$4=$3/7;%.2f::$5=if($1>500,$3,0)::$6=vsum($1..$3)::$7=round($2,0)+@1$1", source_of())
    best = math.min(best, (vim.uv.hrtime() - started) / 1e6)
    T.eq(5000, result.fields)
  end
  if vim.env.SHOW then print("1000 rows: " .. best .. " ms") end
  assert(best < 200, best)
end)
