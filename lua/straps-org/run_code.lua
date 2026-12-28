local config = require("straps-org.config")
local parse = require("straps-org.parse")
local source = require("straps-org.source")
local tables = require("straps-org.table")

local M = {}
local fn = vim.fn

M.MOST_BYTES = 100000

local function refuse(message, ...) error({ message = select("#", ...) > 0 and message:format(...) or message }, 0) end

M.refuse = refuse

function M.attempt(item, run)
  local ok, problem = pcall(run)
  if not ok then item.problem = type(problem) == "table" and problem.message or error(problem, 0) end
  return item
end

local NAMES = { shell = "bash", py = "python", javascript = "js", ["c++"] = "cpp", ["emacs-lisp"] = "elisp", ["common-lisp"] = "lisp" }
local SHELLS = { sh = true, bash = true, zsh = true, fish = true }
local COMPILED = { c = true, cpp = true }

local PROGRAMS = {
  sh = { "sh", "{file}" }, bash = { "bash", "{file}" }, zsh = { "zsh", "{file}" }, fish = { "fish", "{file}" },
  python = { "python3", "-" }, js = { "node", "-" }, ruby = { "ruby", "-I", "{folder}", "{file}" },
  perl = { "perl", "-I", "{folder}", "{file}" }, lua = { "lua", "{file}" }, r = { "Rscript", "{file}" }, awk = { "awk", "-f", "{file}" },
  go = { "go", "run", "{file}" }, c = { compile = { "cc", "-I", "{folder}", "{file}", "-o", "{program}" }, run = { "{program}" } },
  cpp = { compile = { "c++", "-I", "{folder}", "{file}", "-o", "{program}" }, run = { "{program}" } },
  rust = { compile = { "rustc", "{file}", "-o", "{program}" }, run = { "{program}" } },
}

local FILES = { python = { "python3", "{file}" }, js = { "node", "{file}" } }

local WRAPPED = {
  python = { "python3", "-c", [[
import ast, json, os, sys
def text(value, deep=0):
    if value is None: return None
    if isinstance(value, (list, tuple)) and deep < 2: return [text(each, deep + 1) for each in value]
    return str(value)
tree, block = ast.parse("def main(): pass"), ast.parse(READ, "block")
tree.body[0].body = block.body or tree.body[0].body
scope = {"__name__": "__main__"}
exec(compile(tree, "block", "exec"), scope)
value = json.dumps(text(scope["main"]()))
os.fdopen(3, "w").write(value)]], { stdin = "sys.stdin.read()", file = "open(sys.argv.pop(1), encoding=\"utf-8\").read()" } },
  js = { "node", "-e", [[
const text = (value, deep = 0) => value == null ? null
  : Array.isArray(value) && deep < 2 ? value.map((each) => text(each, deep + 1))
  : typeof value === "object" ? require("util").inspect(value) : String(value)
const code = require("fs").readFileSync(READ, "utf8")
const block = require("vm").compileFunction(code, ["require"], { filename: "block" })
Promise.resolve(block(require)).then((value) => require("fs").writeFileSync(3, JSON.stringify(text(value))))]],
    { stdin = "0", file = "process.argv[1]" } },
  perl = { "perl", "-e", [[
use JSON::PP;
sub bytes { my $text = shift; utf8::encode($text) if utf8::is_utf8($text); $text }
sub text { my ($value, $deep) = @_; defined $value && ref $value eq "ARRAY" && $deep < 2 ? [map { text($_, $deep + 1) } @$value]
  : defined $value ? bytes("$value") : undef }
open(my $file, "<", shift) or die $!;
my $code = do { local $/; <$file> };
my @value = eval "sub {\n#line 1 \"block\"\n$code\n}->()";
die $@ if $@;
open(my $out, ">&=", 3) or die $!;
print $out JSON::PP->new->allow_nonref->encode(@value == 1 ? text($value[0], 0) : text(\@value, 0));]] },
}

function M.language(name)
  local lower = (name or ""):lower()
  return NAMES[lower] or lower
end

function M.is_shell(language) return SHELLS[language] == true end

local function quote(text) return "'" .. text:gsub("'", "'\\''") .. "'" end

M.quote = quote

local function words(text)
  local out, current, at = {}, nil, 1
  while at <= #text do
    local char = text:sub(at, at)
    if char:find("%s") then
      if current then out[#out + 1], current = current, nil end
    elseif char == '"' or char == "'" then
      local stop = at + 1
      local held = {}
      while stop <= #text and text:sub(stop, stop) ~= char do
        if char == '"' and text:sub(stop, stop) == "\\" and text:sub(stop + 1, stop + 1):find('["\\]') then stop = stop + 1 end
        held[#held + 1] = text:sub(stop, stop)
        stop = stop + 1
      end
      if stop > #text then refuse("the text %s has an open quote", text) end
      current, at = (current or "") .. table.concat(held), stop
    elseif char == "\\" and at < #text then
      current, at = (current or "") .. text:sub(at + 1, at + 1), at + 1
    else
      current = (current or "") .. char
    end
    at = at + 1
  end
  if current then out[#out + 1] = current end
  return out
end

M.words = words

local ESCAPED = { ["\n"] = "\\n", ["\t"] = "\\t", ['"'] = '\\"', ["\\"] = "\\\\" }

local function double_quoted(text, format)
  return '"' .. text:gsub('[%c"\\\127]', function(char) return ESCAPED[char] or format:format(char:byte()) end) .. '"'
end

local function single_quoted(text) return "'" .. text:gsub("['\\]", "\\%0") .. "'" end

local function listed(open, close)
  return function(items, literal) return open .. table.concat(vim.tbl_map(literal, items), ", ") .. close end
end

local LITERALS = {
  python = { assign = "%s = %s", text = function(text) return double_quoted(text, "\\x%02x") end, list = listed("[", "]"), rule = "None" },
  js = { assign = "var %s = %s;", text = function(text) return double_quoted(text, "\\x%02x") end, list = listed("[", "]"), rule = "null" },
  ruby = { assign = "%s = %s", text = single_quoted, list = listed("[", "]"), rule = "nil" },
  perl = { assign = "my $%s = %s;", text = single_quoted, list = listed("[", "]"), rule = "undef" },
  lua = { assign = "local %s = %s", text = function(text) return double_quoted(text, "\\%03d") end, list = listed("{", "}"),
    rule = "false" },
}

local function plain_items(value)
  local out = {}
  for _, item in ipairs(value.items) do
    if item.kind == "list" then vim.list_extend(out, plain_items(item)) elseif item.kind ~= "rule" then out[#out + 1] = item.text end
  end
  return out
end

local function is_table(value) return value.kind == "list" and value.items[1] ~= nil and value.items[1].kind == "list" end

local function tabbed(value)
  if value.kind ~= "list" then return value.text end
  local rows = {}
  for _, item in ipairs(value.items) do
    if item.kind ~= "rule" then rows[#rows + 1] = item.kind == "list" and table.concat(plain_items(item), "\t") or item.text end
  end
  return table.concat(rows, "\n")
end

local function bash_value(name, value)
  if not value.items then return ("%s=%s"):format(name, quote(value.text)) end
  if not is_table(value) then
    return ("declare -a %s=( %s )"):format(name, table.concat(vim.tbl_map(quote, plain_items(value)), " "))
  end
  local parts = {}
  for _, row in ipairs(value.items) do
    if row.kind == "list" then
      local cells = plain_items(row)
      parts[#parts + 1] = ("[%s]=%s"):format(quote(cells[1] ~= "" and cells[1] or " "), quote(table.concat(cells, " ", 2)))
    end
  end
  return ("declare -A %s=( %s )"):format(name, table.concat(parts, " "))
end

local function r_text(text) return double_quoted(text, "\\x%02x") end

local function r_vector(items)
  local is_number = vim.iter(items):all(function(item) return item.kind == "number" end)
  return "c(" .. table.concat(vim.tbl_map(function(item) return is_number and item.text or r_text(item.text) end, items), ", ") .. ")"
end

local function r_value(value)
  if value.kind == "number" then return value.text end
  if value.kind ~= "list" then return r_text(value.text) end
  if not is_table(value) then return r_vector(value.items) end
  local rows, columns = vim.tbl_filter(function(row) return row.kind == "list" end, value.items), {}
  for column = 1, #rows[1].items do
    local items = vim.tbl_map(function(row) return row.items[column] or { kind = "text", text = "" } end, rows)
    columns[column] = ("%s = %s"):format(r_text(value.header and value.header[column] or "V" .. column), r_vector(items))
  end
  return ("data.frame(%s, check.names = FALSE, stringsAsFactors = FALSE)"):format(table.concat(columns, ", "))
end

local function assignment(language, name, value)
  if language == "bash" then return bash_value(name, value) end
  if language == "sh" or language == "zsh" then return ("%s=%s"):format(name, quote(tabbed(value))) end
  if language == "fish" then return ("set %s %s"):format(name, single_quoted(tabbed(value))) end
  if language == "r" then return ("%s <- %s"):format(name, r_value(value)) end
  local rules = LITERALS[language]
  local function literal(item)
    if item.kind == "rule" then return rules.rule end
    if item.kind == "number" then return (item.text:gsub("^(-?)%.", "%10.")) end
    if item.kind == "text" then return rules.text(item.text) end
    return rules.list(item.items, literal)
  end
  return rules.assign:format(name, literal(value))
end

local function has_rule(language) return LITERALS[language] ~= nil or SHELLS[language] or language == "r" end

local function as_item(text)
  local whole, rest = text:match("^-?(%d*)(.*)$")
  local fraction = rest:match("^(%.?%d*)[eE][+-]?%d+$") or rest
  local is_number = (whole:find("^[1-9]") or #whole < 2) and (fraction:find("^%.%d+$") or fraction == "" and whole ~= "")
  return { kind = is_number and "number" or "text", text = text }
end

local function split_vars(text)
  local out, depth, quoted, escaped, from = {}, 0, false, false, 1
  for at = 1, #text do
    local char = text:sub(at, at)
    if quoted then
      if char == '"' and not escaped then quoted = false end
      escaped = char == "\\" and not escaped
    elseif char == '"' then
      quoted = true
    elseif char:find("[%(%[{]") then
      depth = depth + 1
    elseif char:find("[%)%]}]") then
      depth = depth - 1
    elseif depth == 0 and char:find("%s") and text:find("^%s+[%a_][%w_]*%s*=", at) then
      out[#out + 1] = text:sub(from, at - 1)
      from = at
    end
  end
  out[#out + 1] = text:sub(from)
  return vim.tbl_filter(function(part) return part:find("%S") ~= nil end, out)
end

local function results_line(line) return line:match("^[ \t]*#%+[Rr][Ee][Ss][Uu][Ll][Tt][Ss]%[?[^%]:]*%]?:[ \t]*(.-)[ \t]*$") end

M.results_line = results_line

local AFFILIATED = { caption = true, name = true, header = true, headers = true, plot = true }

function M.is_affiliated(line)
  local key = line and line:match("^[ \t]*#%+([%w_]+)%[?[^%]:]*%]?:")
  return key ~= nil and (AFFILIATED[key:lower()] or key:lower():find("^attr_") ~= nil)
end

function M.nodes(outline, heading)
  local out = {}
  source.each_node(parse.section(outline, heading).elements, function(node) out[#out + 1] = node end)
  return out
end

function M.element_after(outline, row, nodes)
  local first = row + 1
  while M.is_affiliated(outline.lines[first + 1]) do first = first + 1 end
  nodes = nodes or M.nodes(outline, parse.at(outline, row))
  for _, node in ipairs(nodes) do if node.row == first and node.type ~= "item" and node.type ~= "keyword" then return node, first end end
  return nil, first
end

function M.end_of(outline, node)
  for row = node.row + 1, node.type == "list" and node.end_row - 1 or 0 do
    if not outline.lines[row + 1]:find("%S") then return row end
  end
  return node.end_row
end

function M.inside_result(outline, row)
  for index = row, 1, -1 do
    if outline.lines[index]:find("^%*+ ") then return false end
    if results_line(outline.lines[index]) then
      local node = M.element_after(outline, index - 1)
      if node and row >= node.row and row < node.end_row then return true end
    end
  end
  return false
end

local function lines_of(outline, node) return vim.list_slice(outline.lines, node.row + 1, node.end_row) end

local function value_of(outline, node, is_result)
  if node.type == "table" then
    local rows = {}
    for _, row in ipairs(tables.read(lines_of(outline, node)).rows) do
      if row.rule then
        rows[#rows + 1] = { kind = "rule" }
      elseif not row.cookies then
        rows[#rows + 1] = { kind = "list", items = vim.tbl_map(function(cell) return as_item(tables.shown(cell.text)) end, row.cells) }
      end
    end
    return { kind = "list", items = rows, is_table = true }
  end
  if node.type == "list" then
    local items = {}
    local last = is_result and M.end_of(outline, node) or node.end_row
    for _, item in ipairs(vim.tbl_filter(function(each) return each.row < last end, node.children)) do
      items[#items + 1] = as_item(vim.trim(outline.lines[item.row + 1]:sub((item.content or 0) + 1)))
    end
    return { kind = "list", items = items }
  end
  if node.type == "fixed" then
    local lines = vim.tbl_map(function(line) return (line:gsub("^[ \t]*: ?", "")) end, lines_of(outline, node))
    if #lines == 1 then return as_item(lines[1]) end
    return { kind = "text", text = table.concat(lines, "\n") }
  end
  if node.type == "example" or node.type == "src" or node.type == "export" then
    local body = source.body(vim.list_slice(outline.lines, node.row + 2, node.end_row - 1))
    return { kind = "text", text = table.concat(body, "\n") .. "\n" }
  end
  if node.type == "drawer" and #(node.children or {}) == 1 then return value_of(outline, node.children[1]) end
  if node.type == "paragraph" or node.type == "drawer" then
    local lines = lines_of(outline, node)
    if node.type == "drawer" then lines = vim.list_slice(lines, 2, #lines - 1) end
    if #lines == 1 then return as_item(vim.trim(lines[1])) end
    return { kind = "text", text = table.concat(lines, "\n") }
  end
end

local function named(outline, wanted)
  local results, element
  local function look(heading)
    for _, node in ipairs(M.nodes(outline, heading)) do
      for row = node.affiliated_row or node.row, node.row do
        local line = outline.lines[row + 1]
        if row < node.row and line:match("^[ \t]*#%+[Nn][Aa][Mm][Ee]:[ \t]*(.-)[ \t]*$") == wanted then element = element or node end
        local is_named = not results and node.type ~= "keyword" and results_line(line) == wanted
        if is_named and not M.inside_result(outline, row) then results = node end
      end
    end
  end
  look(nil)
  for _, heading in ipairs(outline.headings) do look(heading) end
  return element, results
end

local function bounds(text, count, whole)
  if text == "" or text == "*" then return 0, count - 1 end
  local first, last = text:match("^(-?%d+)$"), nil
  if first then last = first else first, last = text:match("^(-?%d*):(-?%d*)$") end
  if not first then refuse("the place %s cannot be read", whole) end
  local function place(number, usual)
    if number == "" then return usual end
    local at = tonumber(number)
    return at < 0 and at + count or at
  end
  first, last = place(first, 0), place(last, count - 1)
  if first < 0 or last >= count or first > last then refuse("the place %s is outside the table", whole) end
  return first, last, text:find(":", 1, true) == nil
end

local function indexed(value, text)
  if value.kind ~= "list" then refuse("the place %s needs a table or list", text) end
  local rows_text, columns_text = text:match("^%[([^,]*),?([^,]*)%]$")
  if not rows_text then refuse("the place %s cannot be read", text) end
  rows_text, columns_text = vim.trim(rows_text), vim.trim(columns_text)
  local first, last, one = bounds(rows_text, #value.items, text)
  local rows = vim.list_slice(value.items, first + 1, last + 1)
  if text:find(",", 1, true) then
    if not value.is_table then refuse("the place %s needs a table", text) end
    rows = vim.tbl_map(function(row)
      if row.kind == "rule" then return row end
      local from, to, single = bounds(columns_text, #row.items, text)
      if single then return row.items[from + 1] end
      return { kind = "list", items = vim.list_slice(row.items, from + 1, to + 1) }
    end, rows)
  end
  if one then
    if rows[1].kind == "rule" then refuse("the place %s is a rule line", text) end
    return rows[1]
  end
  return { kind = "list", items = rows, is_table = value.is_table }
end

local function without_rules(value, headers)
  if not value.is_table then return value end
  local rows, header = value.items, nil
  if headers.colnames ~= "no" and #rows > 2 and rows[1].kind ~= "rule" and rows[2].kind == "rule" then
    header = rows[1].items and vim.tbl_map(function(item) return item.text end, rows[1].items) or { rows[1].text }
    rows = vim.list_slice(rows, 3)
  elseif headers.colnames == "yes" and #rows > 1 and rows[1].items then
    header, rows = vim.tbl_map(function(item) return item.text end, rows[1].items), vim.list_slice(rows, 2)
  end
  if headers.hlines ~= "yes" then rows = vim.tbl_filter(function(row) return row.kind ~= "rule" end, rows) end
  return { kind = "list", items = rows, header = header }
end

local function referred(name, outline, state)
  local base, place = name:match("^([^%[]+)(%[.*%])$")
  base = base or name
  if name:find("^'?%(") or name:find("^`") then refuse("Emacs Lisp does not run here: %s", name) end
  if base:find("%(") then refuse("the call %s is not run. Name a block whose result is in the file", name) end
  local element, results = named(outline, base)
  if element and element.type == "src" then
    if not results then
      state.missing = base
      refuse("run %s first. Its result is not in the file", base)
    end
    element = results
  end
  element = element or results
  if not element then refuse("nothing here has the name %s", base) end
  local value = value_of(outline, element, element == results)
  if not value then refuse("%s is not a table, list or text", base) end
  return place and indexed(value, place) or value
end

local function values(block, outline, state)
  local by_name, order = {}, {}
  for _, given in ipairs(block.headers.var or {}) do
    for _, part in ipairs(split_vars(given)) do
      local name, text = part:match("^%s*([^%s=]+)%s*=%s*(.-)%s*$")
      if not name then refuse("the variable %s has no value", vim.trim(part)) end
      if not name:find("^[%a_][%w_]*$") then refuse("%s is not a name for a variable", name) end
      if by_name[name] == nil then order[#order + 1] = name end
      by_name[name] = text
    end
  end
  local out = {}
  for index, name in ipairs(order) do
    local text = by_name[name]
    local quoted = text:match('^"(.*)"$')
    if quoted then
      out[index] = { name, { kind = "text", text = (quoted:gsub("\\(.)", { n = "\n", t = "\t", ['"'] = '"', ["\\"] = "\\" })) } }
    elseif text == "" then
      refuse("the variable %s has no value", name)
    elseif as_item(text).kind == "number" or text:find("^-?[%d.]+$") then
      out[index] = { name, as_item(text) }
    else
      local value = without_rules(referred(text, outline, state), block.headers)
      state.header = state.header or value.header
      out[index] = { name, value }
    end
  end
  return out
end

local function around(text) return text and vim.split((text:gsub("\\n", "\n"):gsub('\\"', '"')), "\n", { plain = true }) or {} end

local function has_main(lines)
  local text = table.concat(lines, "\n"):gsub("\\.", ""):gsub("'\"'", ""):gsub('"[^"\n]*"', ""):gsub("/%*.-%*/", ""):gsub("//[^\n]*", "")
  return text:find("%f[%w_]main%s*%(") ~= nil
end

function M.complete_c(lines, headers)
  local before, body = {}, vim.list_slice(lines)
  for _, name in ipairs(words(headers.includes or "")) do
    before[#before + 1] = "#include " .. (name:find('^[<"]') and name or '"' .. name .. '"')
  end
  if (headers.defines or "") ~= "" then before[#before + 1] = "#define " .. headers.defines end
  if headers.main ~= "no" and not has_main(lines) then
    while body[1] and (body[1]:find("^%s*#") or not body[1]:find("%S")) do before[#before + 1] = table.remove(body, 1) end
    table.insert(body, 1, "int main() {")
    vim.list_extend(body, { "return 0;", "}" })
  end
  return vim.list_extend(before, body)
end

local OWN_PROGRAM = { "python", "ruby", "perl", "cmd", "compiler", "interpreter" }
local QUIET = { tangle = true, mkdirp = true, padline = true, comments = true, exports = true, ["tangle-mode"] = true, ["noweb-ref"] = true,
  ["noweb-sep"] = true, ["noweb-prefix"] = true }
local USED = { "results", "var", "noweb", "prologue", "epilogue", "dir", "cmdline", "stdin", "file", "file-ext", "file-desc", "file-mode",
  "output-dir", "sep", "wrap", "colnames", "hlines", "eval" }
for _, name in ipairs(USED) do QUIET[name] = true end

local EVAL = { yes = true, query = true, ["never-export"] = true, ["no-export"] = true, ["query-export"] = true, ["strip-export"] = true }

local function check_headers(block, language)
  local headers = block.headers
  if (headers.eval or "") ~= "" and not EVAL[headers.eval:lower()] then refuse(":eval %s stops this block", headers.eval) end
  if headers.session and headers.session ~= "none" then
    refuse("sessions are not supported. Share code with :noweb or :prologue, or set :session none")
  end
  if headers.cache and headers.cache ~= "no" then refuse(":cache is not supported. Set :cache no") end
  if headers.post and headers.post ~= "" then refuse(":post is not supported") end
  if headers.rownames and headers.rownames ~= "no" then refuse(":rownames is not supported") end
  for _, name in ipairs(OWN_PROGRAM) do
    if headers[name] then refuse("a file cannot choose the program (:%s). Name it in the option source.run", name) end
  end
  for name, value in pairs(headers) do
    local is_lisp = name ~= "var" and name ~= "prologue" and name ~= "epilogue" and value:find("^'?%(")
    if is_lisp then refuse("Emacs Lisp does not run here: :%s %s", name, value) end
  end
  local unused = {}
  for name in pairs(headers) do
    local is_used = QUIET[name] or COMPILED[language] and vim.list_contains({ "includes", "defines", "flags", "libs", "main" }, name)
      or name == "session" or name == "cache" or name == "post" or name == "rownames"
    if not is_used then unused[#unused + 1] = ":" .. name end
  end
  table.sort(unused)
  return unused
end

local function program_for(block, language, wants_value, has_input)
  local given = config.options().source.run
  local own = given[block.language:lower()] or given[language]
  if language == "elisp" then refuse("Emacs Lisp does not run here") end
  local entry = own or PROGRAMS[language]
  if not entry then refuse("no program is known for %s. Name one in the option source.run", block.language) end
  if wants_value and not SHELLS[language] then
    if own then refuse(":results value needs the usual program of %s, and source.run replaces it", block.language) end
    if not WRAPPED[language] then refuse(":results value is not known for %s. Use :results output", block.language) end
  end
  if has_input and not own and FILES[language] then entry = FILES[language] end
  local run = entry.run or entry
  if language == "lua" and not own and fn.executable("lua") == 0 and fn.executable("luajit") == 1 then run = { "luajit", "{file}" } end
  return run, entry.compile, own ~= nil
end

local function found(name)
  local path = fn.exepath(name)
  if path == "" or not path:find("^/") then refuse("the program %s is not installed", name) end
  return path
end

local function heredoc(target, lines, word)
  for _, line in ipairs(lines) do if line == word then refuse("the block holds the end word of the plugin. Run it again") end end
  return { { ("%s <<'%s'"):format(target, word) }, { table.concat(lines, "\n"), "code" }, { word } }
end

function M.names()
  local hex = ""
  for byte in vim.uv.random(12):gmatch(".") do hex = hex .. ("%02x"):format(byte:byte()) end
  return { folder = vim.fs.joinpath(vim.uv.fs_realpath(vim.uv.os_tmpdir()) or "/tmp", "straps-org-" .. hex), marker = "straps-org-" .. hex,
    word = "END-" .. hex }
end

function M.folder(block, path)
  local dir = block.headers.dir
  if not dir or dir == "" then return vim.fs.dirname(path) end
  if dir:find("^/[%w%-]+:") then refuse(":dir %s is on another computer", dir) end
  if not dir:find("^[/~]") then dir = vim.fs.joinpath(vim.fs.dirname(path), dir) end
  return vim.fs.normalize(dir, { expand_env = false })
end

local function made_folder(item, name)
  local stat = vim.uv.fs_stat(name)
  if stat and stat.type == "directory" then return end
  item.missing_folder = name
  if stat or item.block.headers.mkdirp ~= "yes" and item.block.headers.mkdirp ~= "t" then
    refuse("the folder %s does not exist. Add :mkdirp yes to make it", name)
  end
  item.made[#item.made + 1] = name
end

function M.build(block, blocks, outline, path, names)
  local language, headers, state = M.language(block.language), block.headers, {}
  local item = { block = block, language = language, words = source.result_words(headers.results), state = state,
    timeout = config.options().source.timeout, made = {} }
  return M.attempt(item, function()
    if not block.language then refuse("the block names no language") end
    item.unused = check_headers(block, language)
    local wants_value, has_input = item.words.collection == "value", (headers.stdin or "") ~= ""
    local is_wrapped = wants_value and not SHELLS[language]
    local run, compile, is_own = program_for(block, language, wants_value, has_input)
    item.is_wrapped = is_wrapped
    item.folder = M.folder(block, path)
    made_folder(item, item.folder)
    local output = headers["output-dir"]
    if output and output ~= "" and (headers.file or headers["file-ext"]) then
      if not output:find("^[/~]") then output = vim.fs.joinpath(item.folder, output) end
      item.output_folder = vim.fs.normalize(output, { expand_env = false })
      if item.output_folder ~= item.made[1] then made_folder(item, item.output_folder) end
    end
    local code = around(headers.prologue)
    local variables = values(block, outline, state)
    if #variables > 0 and not has_rule(language) then refuse(":var is not known for %s", block.language) end
    for _, each in ipairs(variables) do
      vim.list_extend(code, vim.split(assignment(language, each[1], each[2]), "\n", { plain = true }))
    end
    vim.list_extend(code, source.expanded(block, blocks, nil, "run"))
    vim.list_extend(code, around(headers.epilogue))
    if COMPILED[language] then code = M.complete_c(code, headers) end
    local parts = { { ("builtin printf '%%s\\n' %s; builtin printf '%%s\\n' %s >&2"):format(names.marker, names.marker) } }
    for _, name in ipairs(item.made) do parts[#parts + 1] = { ("command mkdir -p -- %s || exit 126"):format(quote(name)) } end
    parts[#parts + 1] = { ("builtin cd -- %s || exit 126"):format(quote(item.folder)) }
    local extension = source.extension(block.language):gsub("[^%w]", "")
    if COMPILED[language] then extension = language end
    local places = { file = ("%s/block.%s"):format(names.folder, extension), folder = item.folder, program = names.folder .. "/program" }
    local function filled(command)
      return vim.tbl_map(function(word) return (word:gsub("{(%a+)}", places)) end, command)
    end
    local function line(command, more)
      local list = filled(command)
      if command[1] ~= "{program}" then list[1] = found(list[1]) end
      return table.concat(vim.tbl_map(quote, vim.list_extend(list, more or {})), " ")
    end
    local all_words = vim.list_extend(vim.list_slice(run), compile or {})
    local needs_file = vim.iter(all_words):any(function(word) return word:find("{file}", 1, true) ~= nil end)
    if is_wrapped then
      local wrapper = WRAPPED[language]
      needs_file = has_input or language == "perl"
      run = { wrapper[1], wrapper[2], (wrapper[3]:gsub("READ", wrapper[4] and wrapper[4][needs_file and "file" or "stdin"] or "READ")) }
      if language == "js" then vim.list_extend(run, { "--", "-" }) end
      if needs_file then run[language == "js" and 5 or 4] = places.file end
    end
    if has_input and not needs_file then refuse("source.run gives the code of %s on stdin, so :stdin cannot be used", block.language) end
    if needs_file then vim.list_extend(parts, heredoc("command cat > " .. quote(places.file), code, names.word)) end
    if compile then
      local flags, libs = words(headers.flags or ""), words(headers.libs or "")
      parts[#parts + 1] = { line(compile, vim.list_extend(flags, libs)) .. " || exit $?" }
      item.programs = { found(compile[1]) }
    end
    local input = "/dev/null"
    if has_input then
      input = names.folder .. "/input"
      local value = referred(headers.stdin, outline, state)
      local lines = vim.split((tabbed(value):gsub("\n$", "")), "\n", { plain = true })
      vim.list_extend(parts, heredoc("command cat > " .. quote(input), lines, names.word))
    end
    local arguments = words(headers.cmdline or "")
    local program = line(run, arguments) .. (is_wrapped and " 3>&1 1>&2" or "")
    if needs_file then
      parts[#parts + 1] = { program .. " < " .. quote(input) }
    else
      local pieces = heredoc("command cat", code, names.word)
      pieces[1][1] = pieces[1][1] .. " | " .. program
      vim.list_extend(parts, pieces)
      parts[#parts + 1] = { "(exit ${PIPESTATUS[1]})" }
    end
    item.programs = item.programs or { run[1] == "{program}" and places.program or found(run[1]) }
    item.is_own, item.has_input, item.names, item.parts = is_own, has_input, names, parts
    item.command = table.concat(vim.tbl_map(function(part) return part[1] end, parts), "\n")
    if item.command:find("%z") then refuse("the block holds a NUL byte") end
    if #item.command > M.MOST_BYTES then
      refuse("the block with its input and variables has %d bytes. At most %d can run", #item.command, M.MOST_BYTES)
    end
  end)
end

return M
