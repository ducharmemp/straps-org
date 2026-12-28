local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = root .. "/lua/?.lua;" .. package.path
local inline = require("straps-org.inline")
local mode, file, count, seed = arg[1], arg[2], tonumber(arg[3] or "2000"), tonumber(arg[4] or "1")

local FRAGMENTS = {
  "word", "two words", " ", " ", " ", " ", "\n", ".", ",", "(", ")", "-", "'", '"', ":", "é", "*", "/", "_", "+", "=", "~", "*bold*", "/it/", "_un_", "+st+",
  "=v=", "~c~", "*b /i/ b*", "* ", " *", "[[https://a.b/c][desc]]", "[[file:x.org::*H]]", "[[id:abc][*b*]]", "[[plain]]", "[[#cid]]", "[[*Head]]", "[[", "]]", "][",
  "https://example.com/a_(b)", "https://x.y/z.", "mailto:a@b.c", "<https://q.r>", "file:x", "nolink:x", "[fn:1]", "[fn:a:inline *b*]", "[fn::anon]", "[1/3]", "[50%]", "[/]",
  "[cite:@k]", "[cite/t:see @a p. 1; *b* @b-c <2026-01-05 Mon>]", "[cite:", "[cite/a/b-c: ", "[CITE:@x]", "[cite: no]", "[cite:[a] @q [b]]", "@key", ";", "[cite/:@k]", "[cite/é:@é]",
  "[%]", "<2026-01-05 Mon>", "[2026-01-05 Mon 10:00]", "<2026-01-05 Mon>--<2026-01-06 Tue>", "<<target>>", "<<<radio>>>", "\\alpha", "\\alpha{}", "\\foo{x}", "\\foo*[a]{b}", "\\frac12", "\\to", "\\(x\\)",
  "\\[y\\]", "$z$", "$$w$$", "$", "\\\\\n", "a_1", "a^2", "x_{a b}", "x^{*b*}", "x_(q)", "a_b_c", "{{{m(a,b)}}}", "{{{n}}}", "@@html:<b>@@", "src_sh{echo}", "src_sh[:x 1]{e}",
  "call_f(x)", "[", "]", "{", "}", "1", "?", "!",
  "\226\128\139*b*\226\128\139", "\194\160", "“", "”", "日", "。", "…", "é", "\\_  ", "*b*é", "https://a.b/ü", "$q$”", "*a\\\\*",
}

if mode == "generate" then
  math.randomseed(seed)
  local texts = {}
  while #texts < count do
    local parts = { math.random(4) > 1 and "w" or "" }
    for _ = 1, math.random(1, 9) do parts[#parts + 1] = FRAGMENTS[math.random(#FRAGMENTS)] end
    local text = table.concat(parts)
    if text:find("^%S") and not text:find("^%*+ ") and not text:find("\n%s*\n") and not text:find("\n$") and not text:find("%%\n") then texts[#texts + 1] = text end
  end
  local out = assert(io.open(file, "wb"))
  out:write(table.concat(texts, "\n%%\n"))
  out:close()
  return
end

local function read(path)
  local input = assert(io.open(path, "rb"))
  local text = input:read("*a")
  input:close()
  return text
end
local texts = vim.split(read(file), "\n%%\n", { plain = true })
local expected = vim.split(read(file .. ".emacs"), "%%\n", { plain = true })
table.remove(expected, 1)
local EMACS_TYPE = { heading = "fuzzy" }
local different, shown = 0, tonumber(arg[3] or "10")
for index, text in ipairs(texts) do
  local out = {}
  local function walk(nodes, depth)
    for _, node in ipairs(nodes) do
      local raw = text:sub(node.first + 1, node.last):gsub("[ \t]*\n", "|")
      if node.type == "break" and text:sub(node.last + 1, node.last + 1) == "\n" then raw = raw .. "|" end
      out[#out + 1] = ("%d %s %s%s\n"):format(depth, node.type, raw, node.type == "link" and " " .. (EMACS_TYPE[node.link_type] or node.link_type) or "")
      walk(node.children or {}, depth + 1)
    end
  end
  local ok, err = pcall(function() walk(inline.parse(text), 0) end)
  local actual = ok and table.concat(out) or err
  if actual ~= expected[index] then
    different = different + 1
    if different <= shown then print(("%s\n  emacs %s\n  ours  %s"):format(vim.inspect(text), vim.inspect(expected[index]), vim.inspect(actual))) end
  end
end
print(("%d texts, %d results, %d different"):format(#texts, #expected, different))
os.exit(different == 0 and #texts == #expected and 0 or 1)
