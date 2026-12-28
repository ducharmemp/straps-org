local latex = require("straps-org.latex")
local disk, markdown, paths = require("straps-org.disk"), require("straps-org.markdown"), require("straps-org.paths")
local formula, inline = require("straps-org.formula"), require("straps-org.inline")
local names, parse, place = require("straps-org.names"), require("straps-org.parse"), require("straps-org.place")

local M = {}

M.reader = "gfm+tex_math_dollars+bracketed_spans+attributes+subscript+superscript+raw_attribute"
  .. "-raw_html-autolink_bare_uris-emoji-yaml_metadata_block"

local HOLDS_IMAGES = { docx = true, odt = true, epub = true, pptx = true }
local MOST_IMAGE_BYTES = 50 * 1024 * 1024
local KINDS = { png = "png", jpg = "jpeg", jpeg = "jpeg", gif = "gif", webp = "webp", bmp = "bmp", svg = "svg+xml", tiff = "tiff" }

local RAW = { tex = "latex", pdf = "latex", rst = "rst" }
local IN_PDF = { png = "\137PNG\r\n\26\n", jpg = "\255\216\255", jpeg = "\255\216\255", pdf = "%PDF-" }
local PAPER = { page = { code = 62, share = 1 }, column = { code = 32, share = 32 / 62 }, slide = { code = 50, share = 0.8 } }
local SHORTEST_LINE, TAB = 20, 4
local SIZES = { { "", 69, 2.4, 40 }, { "\\small", 75, 2.6, 44 }, { "\\footnotesize\\setlength{\\tabcolsep}{4pt}", 81, 1.9, 50 },
  { "\\scriptsize\\setlength{\\tabcolsep}{2pt}", 86, 1, 58 }, { "\\tiny\\setlength{\\tabcolsep}{2pt}", 101, 1.2, 80 } }
local MOST_LINES, LINES_IN_PART, LOSS = 20, 12, 1.1
local LINK_MARK = "%[\2([^\2]*)\2([^\3]*)\3%]%b()"
local ACCENTS = { b = 1, c = 1, d = 1, H = 1, k = 1, r = 1, t = 2, u = 1, v = 1 }
local WEB = { "^https?://[^%c <>{}\\]+$", "^ftp://[^%c <>{}\\]+$", "^mailto:[^%c <>{}\\]+$" }

local WORDS, KEY, LENGTH = "^[^\\^%%#$&_{}%[%]]*$", "^[%w%s:_.,+/-]+$", "^%-?%d*%.?%d+%s*%a%a$"
local HARMLESS = { textbf = WORDS, textit = WORDS, emph = WORDS, texttt = WORDS, underline = WORDS, ref = KEY, eqref = KEY, pageref = KEY,
  label = KEY, cite = KEY, vspace = LENGTH, hspace = LENGTH }
for name in ([[newpage clearpage cleardoublepage pagebreak nopagebreak linebreak nolinebreak newline par LaTeX TeX LaTeXe noindent indent
  hfill vfill dotfill hrulefill hrule bigskip medskip smallskip centering raggedright raggedleft appendix today qed tableofcontents
  listoffigures listoftables aa AA ae AE oe OE o O l L ss i j S P dag ddag copyright pounds dots ldots textbackslash tiny scriptsize footnotesize
  small normalsize large Large LARGE huge Huge bfseries mdseries itshape slshape scshape upshape rmfamily sffamily ttfamily
  normalfont]]):gmatch("%a+") do
  HARMLESS[name] = false
end
local IN_ROWS = { align = true, gather = true, eqnarray = true, flalign = true, alignat = true }
local LABELED = vim.tbl_extend("error", { equation = true, multline = true, subequations = true }, IN_ROWS)

function M.text(text, keeps_lines) return markdown.text((text:gsub("[%^{]", "\1%0")), keeps_lines):gsub("\1", "\\") end

function M.entity(node) return M.text(node.symbol) end
function M.date(text) return M.text(text) end

local function marked(kind, inner) return "[" .. inner .. "]{.straps-org-" .. kind .. "}" end

function M.script(up, inner) return marked(up and "superscript" or "subscript", inner) end
M.emphasis = marked
function M.verbatim(text) return marked("code", markdown.verbatim(text)) end

local function name_of(id, more) return "{#" .. place.valid(id) .. (more or "") .. "}" end

function M.target(id, inner) return "[" .. inner .. "]" .. name_of(id) end
function M.named(id, text) return "[]" .. name_of(id) .. "\n\n" .. text end

local NOTE = "%[,?%d+%]{%.straps%-org%-note}"
function M.note(number, _, follows) return marked("note", (follows and "," or "") .. number) end

local function lines_for_filter(text) return "```{=strapsorg}\n" .. text .. "\n```" end
local function between_marks(kind, inner)
  return lines_for_filter("open " .. kind) .. "\n\n" .. inner .. "\n\n" .. lines_for_filter("close")
end

function M.link(target, inner, described)
  return markdown.link(target:sub(1, 1) == "#" and "#" .. place.valid(target:sub(2)) or target, inner, described)
end

function M.toc(entries)
  return markdown.toc(vim.tbl_map(function(each) return { level = each.level, number = each.number, title = each.title, id = place.valid(each.id) } end,
    entries))
end

local function placed(class, text)
  return "`" .. text:gsub(".", function(char) return ("%02x"):format(char:byte()) end) .. "`{.straps-org-" .. class .. "}"
end

local PLACED = "`(%x*)`{%.straps%-org%-%l+}"
local function bytes_of(hex) return (hex:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end)) end

function M.math(text, is_display)
  local inner = text:gsub("^%$%$?", ""):gsub("%$%$?$", ""):gsub("^\\[(%[]", ""):gsub("\\[)%]]$", "")
  return placed(is_display and "display" or "math", (inner:gsub("\n[ \t]*%f[\n]", "")))
end

function M.math_block(lines)
  local text = table.concat(vim.tbl_filter(function(line) return line:find("%S") ~= nil end, lines), "\n")
  return placed(formula.is_outer(formula.environment(text)) and "environment" or "display", text)
end

local function sized(image, given)
  local out = {}
  for _, name in ipairs({ "width", "height" }) do
    local value = given and given[name] or ""
    local share = value:match("^([%d.]*)\\%a+width$") or value:match("^([%d.]+)%%$")
    if share then
      local number = share == "" and 1 or tonumber(share)
      out[#out + 1] = number and ("%s=%g%%"):format(name, value:find("%%$") and number or number * 100) or nil
    elseif value:find("^%d*%.?%d+%s*[cmi][mn]$") or value:find("^%d*%.?%d+%s*p[xt]$") then
      out[#out + 1] = name .. "=" .. value:gsub("%s", "")
    end
  end
  return #out > 0 and image .. "{" .. table.concat(out, " ") .. "}" or image
end

function M.image(target, given, caption)
  if target:find("^%a[%w+.-]*:") then return M.link(target, M.text(target), true) end
  return sized(markdown.image(target, given, caption and caption:gsub(NOTE, "")), given)
end

function M.section(facts, body, below)
  local line = markdown.section(vim.tbl_extend("force", facts, { level = facts.level - 1 }), body, below):gsub("^.-\n\n", "", 1)
  local first, rest = line:match("^([^\n]*)(.*)$")
  return first .. " " .. name_of(facts.id, facts.slide_options) .. rest
end

function M.deep(facts, body, below, before) return markdown.deep(facts, body, below, (before or "") .. "[]" .. name_of(facts.id)) end

function M.list(kind, items, extra, alternate)
  local out, from, number = {}, 1, 0
  for at, item in ipairs(items) do
    local given = kind == "ordered" and tonumber(item.counter)
    if given and at > 1 and given ~= number + 1 then
      out[#out + 1], from = markdown.list(kind, vim.list_slice(items, from, at - 1), extra, alternate), at
    end
    number = given or number + 1
  end
  out[#out + 1] = markdown.list(kind, vim.list_slice(items, from), extra, alternate)
  return table.concat(out, "\n\n```{=none}\n```\n\n")
end

function M.page(page)
  local facts = { title = page.title, subtitle = page.subtitle, author = page.author, date = page.date, lang = M.text(page.doc.language) }
  local out = {}
  for name, text in vim.spairs(facts) do out[#out + 1] = ("# %s {#straps-org-%s}"):format(text, name) end
  out[#out + 1] = "# x {#straps-org-end}"
  local rest = vim.tbl_extend("force", page, { doc = page.doc, notes = {} })
  for name in pairs(facts) do rest[name] = nil end
  out[#out + 1] = markdown.page(rest)
  if #page.notes > 0 then out[#out + 1] = between_marks("note title", M.text(names.of("footnotes", page.doc.language))) end
  for _, note in ipairs(page.notes) do out[#out + 1] = between_marks("note " .. note.number, note.text) end
  return table.concat(out, "\n\n") .. "\n"
end

local function raw_with(name)
  local function lines_of(lines)
    local text, mark = table.concat(lines, "\n"), "```"
    while text:find(mark, 1, true) do mark = mark .. "`" end
    return mark .. "{=" .. name .. "}\n" .. text .. "\n" .. mark
  end
  local function words_of(text) return markdown.verbatim(text) .. "{=" .. name .. "}" end
  return lines_of, words_of
end

local function image_file(doc, target, kinds)
  local name = target:find("^[/~]") and target or vim.fs.joinpath(doc.folder, target)
  local allowed, reason, real = paths.includable(name, doc.path)
  if not allowed then return nil, reason end
  local ending = (target:match("%.(%w+)$") or ""):lower()
  local kind = kinds[ending]
  if not kind then return nil, "this kind of image is not supported" end
  local stat = vim.uv.fs_stat(real)
  if not stat or stat.type ~= "file" then return nil, "there is no such file" end
  if stat.size > MOST_IMAGE_BYTES then return nil, "the file is too large" end
  return real, kind, ending
end

local function image_data(doc, target)
  local path, kind = image_file(doc, target, KINDS)
  if not path then return nil, kind end
  local bytes = disk.read(path)
  if not bytes then return nil, "the file cannot be read" end
  return "data:image/" .. kind .. ";base64," .. vim.base64.encode(bytes)
end

local function image_copy(doc, target)
  local path, reason, ending = image_file(doc, target, IN_PDF)
  if not path then return nil, reason end
  if doc.broken[path] or not vim.startswith(disk.read(path) or "", IN_PDF[ending]) then return nil, "the file is damaged" end
  doc.copies = doc.copies or {}
  local name = "image-" .. vim.fn.sha256(path):sub(1, 16) .. "." .. ending
  doc.copies[name] = path
  return name
end

local function embedded(doc, address_of)
  return function(target, given, caption)
    if target:find("^%a[%w+.-]*:") then return M.image(target, given, caption) end
    local data, reason = address_of(doc, target)
    if data then return sized(markdown.image(data, given, caption and caption:gsub(NOTE, "")), given) end
    doc.problems[#doc.problems + 1] = ("the image %s is left out: %s"):format(target, reason)
    return M.text(target)
  end
end

function M.figure(inner, extra) return extra.caption and inner .. "\n\n*" .. extra.caption .. "*" or inner end

local function is_harmless(name, raw)
  local wanted, rest = HARMLESS[name], raw:match("^\\%a+(.*)$")
  if wanted == nil then return false end
  if not wanted then return rest == "" or rest == "{}" end
  if wanted == LENGTH then rest = rest:gsub("^%*", "") end
  if name == "cite" then rest = rest:gsub("^%[[^\\^%%#$&_{}%[%]]*%]", "") end
  local inner = rest:match("^{([^{}]*)}$")
  return inner ~= nil and inner:find(wanted) ~= nil
end

local function only_command(text)
  if text:sub(1, 1) ~= "\\" then return nil end
  local node = inline.parse(text)[1]
  return node and node.type == "command" and node.first == 0 and node.last == #text and node.name or nil
end

local DEFINES = { "\\[%a]*newcommand%*?%s*{?%s*\\(%a+)", "\\providecommand%*?%s*{?%s*\\(%a+)", "\\[egx]?def%s*\\(%a+)", "\\let%s*\\(%a+)",
  "\\DeclareMathOperator%*?%s*{?%s*\\(%a+)", "\\DeclareRobustCommand%*?%s*{?%s*\\(%a+)", "\\%a+DocumentCommand%s*{?%s*\\(%a+)" }
local QUOTING = { src = true, example = true, comment = true, export = true }

local function meaning_at(text, at)
  local same = text:match("^%s*=?%s*(\\%a+)", at)
  if same then return same end
  local first = text:match("^%s*}?()", at)
  local last = first
  while true do
    local after = text:match("^%s*%b{}()", last) or text:match("^%s*%b[]()", last) or text:match("^%s*#%d()", last)
    if not after then return last > first and text:sub(first, last - 1) or "" end
    last = after
  end
end

local function defined_names(doc)
  local out, inside, lines = {}, nil, {}
  for _, line in ipairs(doc.lines) do
    local block, kind = line:lower():match("^%s*#%+begin_(%S+)%s*(%S*)")
    if inside then
      if line:lower():find("^%s*#%+end_" .. vim.pesc(inside)) then inside = nil end
    elseif QUOTING[block] and not (block == "export" and doc.latex_names[kind]) then
      inside = block
    end
    if not inside and not line:find("^%s*: ") then
      for _, pattern in ipairs(DEFINES) do for name in line:gmatch(pattern) do out[name] = out[name] or {} end end
      lines[#lines + 1] = line:gsub("^%s*#%+[%w_]+:%s?", "")
    end
  end
  local text = formula.without_comments(table.concat(lines, "\n") .. "\n"):gsub("\\([\\{}])",
    { ["{"] = "  ", ["}"] = "  ", ["\\"] = "\\\\" })
  for _, pattern in ipairs(DEFINES) do
    for name, at in text:gmatch(pattern .. "()") do
      if out[name] then table.insert(out[name], meaning_at(text, at)) end
    end
  end
  return out
end

local THEMES = { theorem = true, lemma = true, corollary = true, definition = true, definitions = true, example = true, examples = true,
  fact = true, proof = true }
local BLOCKS = vim.tbl_extend("error", { block = "title", alertblock = "title", exampleblock = "title", quote = false, quotation = false,
  verse = false, structureenv = false }, THEMES)
local SLIDES = { frame = true, fullframe = true, againframe = true, columns = true, columnsgroup = true }
local SLIDE_OPTIONS = { allowframebreaks = true, allowdisplaybreaks = true, b = true, c = true, t = true, s = true, plain = true, shrink = true,
  containsverbatim = true, squeeze = true, standout = true, noframenumbering = true, fragile = true, label = "", environment = "" }
local NOT_USED = { "BEAMER_ACT", "BEAMER_REF", "BEAMER_SUBTITLE" }
local OVERLAY = "%%straps%-org%-overlay:([^\n]*)\n%s*(\\begin{%l+})"
local IN_FRAME = {}
for name in ([[item tightlist begin end begingroup endgroup protect phantomsection label textbf emph textit texttt underline textsuperscript
  textsubscript ul uline sout st
  textless textgreater textbackslash textasciitilde textasciicircum textquotesingle textbar textquotedblleft
  textquotedblright ldots dots slash
  href url hyperref hyperlink hypertarget nolinkurl ref def labelenumi labelenumii labelenumiii labelenumiv arabic alph roman setcounter
  enumi enumii enumiii enumiv
  toprule midrule bottomrule noalign endhead endfirsthead endlastfoot endfoot LTcaptype raggedright raggedleft centering
  arraybackslash linewidth
  columnwidth tabcolsep real strut noindent par setlength hline cline multicolumn small footnotesize scriptsize tiny normalsize nopagebreak
  ifcsname endcsname else newcounter refstepcounter figurename tablename thefigure thetable fi thestrapsorglisting strapsorglabel strapsorgmark
  square boxtimes
  frametitle contentsname tableofcontents hspace parbox pandocbounded framebreak]]):gmatch("%a+") do
  IN_FRAME[name] = true
end
for name in pairs(HARMLESS) do IN_FRAME[name] = true end
local FRAME_PARTS = {}
for name in ("itemize enumerate description longtable minipage strapsorgnote quote quotation center tabular"):gmatch("%a+") do
  FRAME_PARTS[name] = true
end
local CLASS_LEVELS = { "chapter", "section", "subsection", "subsubsection", "paragraph", "subparagraph" }
local FRONT = { frontmatter = true, mainmatter = true, backmatter = true }
local CAPTIONS = { "\\captionsetup%f[%A]",
  "\\usepackage%s*%[%s*[^%]%s][^%]]*%]%s*{[^{}]*%f[%w]caption%f[%W]",
  "\\setkomafont%s*{caption", "\\addtokomafont%s*{caption" }
local ALREADY = { center = "^t$", booktabs = "", environment = "^longtable$", placement = "^%[[tbp!]*[hH][hHtbp!]*%]$", float = "^[ntf]%l*$" }
local FRAME_OUT, FRAME_IN = "%straps-org-frame-out", "%straps-org-frame-in"

local function is_accent(name, argument)
  return ACCENTS[name] ~= nil and (argument:find("^\\[ij]$") or argument:find("^%a+$") and #argument == ACCENTS[name]) and true or false
end

local function web_link(text)
  local target, rest = text:match("^\\url{([^{}]*)}(.*)$")
  local words = target
  if not target then target, words, rest = text:match("^\\href{([^{}]*)}{([^{}]*)}(.*)$") end
  if rest ~= "" then return nil end
  target = target:gsub("\\([%%#_&~])", "%1")
  if not vim.iter(WEB):any(function(pattern) return target:find(pattern) ~= nil end) then return nil end
  if words:find("[\\$]") and text:find("^\\href") then return nil end
  return target, text:find("^\\href") and words or target
end

local function labeled(text, name, label)
  local start = text:match("^%s*\\begin{%a+}()")
  if name == "alignat" then start = text:match("^%s*%b{}()", start) or start end
  if not IN_ROWS[name] then return text:sub(1, start - 1) .. "\\label{" .. label .. "}" .. text:sub(start) end
  local at, depth, row, is_numbered = start, 0, start, true
  while at <= #text do
    local command, after = text:match("^\\(%a+)()", at)
    local sign = text:sub(at, at)
    if command == "nonumber" or command == "notag" then
      is_numbered = false
    elseif command == "begin" or command == "end" then
      if depth == 0 and command == "end" then break end
      depth = depth + (command == "begin" and 1 or -1)
    elseif sign == "\\" and text:sub(at + 1, at + 1) == "\\" and depth == 0 then
      if is_numbered then break end
      row, is_numbered = at + 2, true
      row = text:match("^%s*%[[^%]]*%]()", row) or row
    elseif sign == "{" or sign == "}" then
      depth = depth + (sign == "{" and 1 or -1)
    end
    at = after or at + (sign == "\\" and 2 or 1)
  end
  if not is_numbered then return nil end
  return text:sub(1, row - 1) .. "\\label{" .. label .. "}" .. text:sub(row)
end

local function label_of(name) return name:find(KEY) and name or "straps-org-" .. place.valid(name) end

local function holds(doc, pattern) return vim.iter(doc.lines):any(function(line) return line:find(pattern) ~= nil end) end

local function own_code(own, doc, extension)
  local lines_of, words_of = raw_with("latex")
  doc.own_code, doc.formulas, doc.latex_names = doc.own_code or {}, {}, own.names
  local defined = defined_names(doc)
  if doc.is_beamer then defined.pause = {} end
  doc.defined, doc.own_raw = defined, {}
  local function used(text)
    if text:find("%S") and not vim.list_contains(doc.own_code, text) then doc.own_code[#doc.own_code + 1] = text end
    return not doc.leaves_code
  end
  local function keep_raw(text)
    if text:find("\\", 1, true) then doc.own_raw[#doc.own_raw + 1] = vim.trim(text) end
  end
  function own.raw(lines)
    local text = table.concat(lines, "\n")
    if not used(text) then return "" end
    keep_raw(text)
    if not doc.is_beamer then return lines_of(lines) end
    local out = vim.list_slice(lines)
    if text:find("\\begin{frame}", 1, true) or text:find("\\frame%f[%A]") then table.insert(out, 1, FRAME_OUT) end
    if text:find("\\end{frame}", 1, true) or text:find("\\frame%f[%A]") then out[#out + 1] = FRAME_IN end
    return lines_of(out)
  end
  function own.raw_words(text)
    keep_raw(text)
    return used(text) and words_of(text) or ""
  end
  local function add_problem(problem)
    if not vim.list_contains(doc.problems, problem) then doc.problems[#doc.problems + 1] = problem end
  end
  local function is_whole(text)
    if formula.is_even(text) then return true end
    add_problem("a formula has a { or a } too many, so it is printed as typed" .. place.in_org(doc, text))
    return false
  end
  function own.math(typed, is_display)
    local text = formula.without_comments(typed)
    if not is_whole(text) then return M.text(typed) end
    if not formula.is_known(text) and not used(text) and extension == "pdf" then return M.text(text) end
    doc.formulas[#doc.formulas + 1] = text
    return M.math(text, is_display)
  end
  function own.math_block(lines, extra)
    local text = table.concat(lines, "\n")
    local name = formula.environment(text)
    if not formula.is_formula(name) then return own.raw(lines) end
    text = formula.without_comments(text)
    if not is_whole(text) then return markdown.code(nil, lines, {}) end
    if not formula.is_known(text) and not used(text) and extension == "pdf" then return markdown.code(nil, lines, {}) end
    doc.formulas[#doc.formulas + 1] = text
    if LABELED[name] and extra.id and not text:find("^%s*\\begin{%a+%*}") then
      local label = text:match("\\label{([^{}]*)}")
      local with_label = not label and labeled(text, name, label_of(extra.name))
      doc.labels[extra.id], text = label or with_label and label_of(extra.name), with_label or text
    end
    return M.math_block(vim.split(text, "\n", { plain = true }))
  end
  local function numbered(kind, extra)
    local label, listed = "", ""
    if extra.id then
      doc.labels[extra.id] = label_of(extra.name)
      label = "\\label{" .. doc.labels[extra.id] .. "}"
    end
    if extra.caption and holds(doc, "\\listof" .. kind .. "s%f[%A]") then
      listed = words_of(("\\addcontentsline{%s}{%s}{\\protect\\numberline{\\the%s}"):format(kind == "table" and "lot" or "lof", kind, kind))
        .. extra.caption:gsub(NOTE, "") .. words_of("}")
    end
    return "*" .. words_of(("\\ifcsname c@%s\\endcsname\\refstepcounter{%s}\\%sname~\\the%s%s%s\\fi{}"):format(kind, kind, kind, kind,
      label, extra.caption and ": " or "")) .. listed .. (extra.caption or "") .. "*"
  end
  function own.figure(inner, extra)
    if not extra.caption and not extra.name then return inner end
    return inner .. "\n\n" .. lines_of({ "\\nopagebreak" }) .. "\n\n" .. numbered("figure", extra)
  end
  local function room_for(lines)
    return doc.is_beamer and "" or lines_of({ ("\\strapsorgroom{%d}"):format(math.ceil(lines) + 4) }) .. "\n\n"
  end
  local plain_code = own.code
  function own.code(language, lines, extra)
    if not extra.caption then return plain_code(language, lines, extra) end
    local label = ""
    if extra.id then
      doc.labels[extra.id] = label_of(extra.name)
      label = "\\label{" .. doc.labels[extra.id] .. "}"
    end
    local caption = "*" .. words_of("\\refstepcounter{strapsorglisting}" .. label) .. M.text(names.of("listing", doc.language)) .. " "
      .. words_of("\\thestrapsorglisting{}") .. ": " .. extra.caption .. "*"
    return room_for(math.min(#lines, 6) + #extra.caption / 60) .. caption .. "\n\n" .. lines_of({ "\\nopagebreak" }) .. "\n\n"
      .. plain_code(language, lines, vim.tbl_extend("force", extra, { caption = false }))
  end
  function own.example(lines, extra) return own.code(nil, lines, extra) end
  local own_theorems = {}
  for _, line in ipairs(doc.leaves_code and {} or doc.lines) do
    for name in line:gmatch("\\newtheorem%*?%s*{(%a+)}") do own_theorems[name:lower()] = name end
  end
  function own.special(name, inner, extra)
    local kind = name:lower()
    if kind == "abstract" then
      local made = lines_of({ "\\begin{abstract}" }) .. "\n\n" .. inner .. "\n\n" .. lines_of({ "\\end{abstract}" })
      return doc.is_beamer and made or between_marks("abstract", made)
    end
    if doc.is_beamer and kind == "notes" then return between_marks("notes", inner) end
    if not THEMES[kind] and not own_theorems[kind] then return markdown.special(name, inner, extra) end
    local options = extra.attributes.options or ""
    if not options:find("^%[[^%c\\^%%#$&_{}%[%]]*%]$") and not (options:find("^%[.*%]$") and used(options)) then options = "" end
    if extra.id then doc.labels[extra.id] = label_of(extra.name) end
    if not own_theorems[kind] and not doc.is_beamer then doc.theorems[kind] = names.of(kind, doc.language) end
    kind = own_theorems[kind] or kind
    return lines_of({ "\\begin{" .. kind .. "}" .. options .. (extra.id and "\\label{" .. doc.labels[extra.id] .. "}" or "") }) .. "\n\n"
      .. inner .. "\n\n" .. lines_of({ "\\end{" .. kind .. "}" })
  end
  local plain_table = own.table or markdown.table
  function own.table(rows, sides, extra)
    if not extra.caption and not extra.name then
      local text, lines = plain_table(rows, sides, extra)
      return room_for(lines or 2) .. text
    end
    local made, height = plain_table(rows, sides, vim.tbl_extend("force", extra, { caption = false }))
    return room_for((height or 2) + #(extra.caption or "") / 60) .. numbered("table", extra) .. "\n\n" .. made
  end
  function own.paragraph(inner, extra)
    local hex, rest = inner:match("^`(%x*)`{%.straps%-org%-display}(.*)$")
    if hex and extra.id and (rest == "" or rest:find("^%s")) then
      doc.labels[extra.id] = label_of(extra.name)
      return M.math_block({ "\\begin{equation}\\label{" .. doc.labels[extra.id] .. "}", bytes_of(hex), "\\end{equation}" }) .. rest
    end
    if inner == M.text("$$") or inner == M.text("\\[") then
      add_problem(("a %s stands alone, so Org prints it as typed. %s"):format(inner == M.text("$$") and "$$" or "\\[",
        "Put \\begin{equation*} and \\end{equation*} around the formula instead"))
    end
    return markdown.paragraph(inner)
  end
  function own.center(inner) return lines_of({ "\\begin{center}" }) .. "\n\n" .. inner .. "\n\n" .. lines_of({ "\\end{center}" }) end
  local has_references = holds(doc, "\\%a*ref%f[%A]")
  local headings, options_at = {}, {}
  for heading, id in pairs(doc.anchors or {}) do headings[id] = heading end
  local function without_effect(name, value)
    add_problem(("the setting :%s: %s has no effect"):format(name, value))
  end
  local function slide_options(facts, is_slide)
    if not doc.is_beamer then return nil end
    local properties, used_options = parse.properties(doc.outline, headings[facts.id]), {}
    for _, name in ipairs(NOT_USED) do
      local value = parse.property(properties, name)
      if value and value ~= "" then without_effect(name, value) end
    end
    local given = vim.trim(parse.property(properties, "BEAMER_OPT") or ""):gsub("^%[(.*)%]$", "%1")
    for option in given:gmatch("[^,%s]+") do
      local name, value = option:match("^(%l+)=([%w:._-]+)$")
      local known = SLIDE_OPTIONS[name or option]
      if is_slide and known and (known == true or value) then
        used_options[#used_options + 1] = option
      else
        without_effect("BEAMER_OPT", option)
      end
    end
    if #used_options == 0 then return nil end
    options_at[#options_at + 1] = { level = facts.level, options = used_options }
    return (' frameoptions="%s"'):format(table.concat(used_options, ","))
  end
  if holds(doc, "^%s*#%+[Cc][Aa][Pp][Tt][Ii][Oo][Nn]") and vim.iter(CAPTIONS):any(function(pattern)
    return formula.without_comments((doc.header or "") .. "\n"):find(pattern) ~= nil
  end) then
    add_problem("the settings for captions (\\captionsetup, the package caption, \\setkomafont) "
      .. "have no effect on the captions of #+caption")
  end
  function own.page(page)
    local slide_level = doc.slide_level or doc.deepest or 1
    for _, each in ipairs(options_at) do
      if each.level ~= slide_level then without_effect("BEAMER_OPT", table.concat(each.options, ",")) end
    end
    return M.page(page)
  end
  local plain_list = own.list or M.list
  function own.list(kind, items, extra, alternate)
    local text, overlay = plain_list(kind, items, extra, alternate), (extra.attributes.overlay or ""):gsub("^%[(.*)%]$", "%1")
    if not doc.is_beamer or not own.has_effect("list", "overlay", overlay) then return text end
    local mark = lines_of({ "%straps-org-overlay:" .. (overlay:find("^<") and overlay or "<" .. overlay .. ">") }) .. "\n\n"
    return mark .. text:gsub("\n\n```{=none}\n```\n\n", function(between) return between .. mark end)
  end
  function own.has_effect(kind, setting, value, name)
    if setting == "center" and kind == "image" then return value == "nil" end
    if ALREADY[setting] and value:find(ALREADY[setting]) then return true end
    if kind == "image" then return sized("", { [setting] = value }) ~= "" end
    if kind == "list" then return doc.is_beamer and setting == "overlay" and value:find("^%[?<?[%d+][%w+.,|@:() -]*>?%]?$") ~= nil end
    return setting == "options" and name ~= nil and (THEMES[name:lower()] or own_theorems[name:lower()]) ~= nil
  end
  local function changed(facts)
    return vim.tbl_extend("force", facts, { number = doc.is_beamer and "" or facts.number, tags = vim.tbl_filter(function(tag)
      return not tag:find("^B_") and tag ~= "BMCOL"
    end, facts.tags) })
  end
  local first_level = doc.has_chapters and 1 or 2
  local lowest = math.min(doc.options.H or 0, #CLASS_LEVELS - first_level + 1)
  doc.above_deep = CLASS_LEVELS[lowest + first_level - 1]
  if lowest < 1 then doc.above_deep = nil end
  local function no_number(facts)
    if not has_references or doc.is_beamer then return "" end
    return "\\strapsorgnumber{\\protect\\strapsorgnonumber{" .. place.valid(facts.id) .. "}}"
  end
  local function step_of(facts)
    if doc.is_beamer or not facts.number then return "" end
    local step, level = facts.level - lowest, facts.level - (doc.has_chapters and 1 or 0)
    doc.deep_steps = math.max(doc.deep_steps or 0, step)
    facts.number = words_of(("\\strapsorgdeep{%d}{%d}"):format(step, level))
    return ("\\strapsorgstep{%d}{%d}"):format(step, level)
  end
  local function on_slide(facts, body, below)
    if not doc.is_beamer then return nil end
    local properties, tags = parse.properties(doc.outline, headings[facts.id]), headings[facts.id].tags
    local function given(name, pattern)
      local value = parse.property(properties, name)
      return value and vim.trim(value) or vim.iter(tags):map(function(tag) return tag:match(pattern) end):next()
    end
    local kind = (given("BEAMER_ENV", "^B_(.+)$") or ""):lower()
    local width = parse.property(properties, "BEAMER_COL")
    local inside = table.concat(vim.tbl_filter(function(part) return part ~= "" end, { body, below }), "\n\n")
    local is_block = BLOCKS[kind] ~= nil and facts.level > doc.options.H
    if is_block then
      local before, after = BLOCKS[kind] == "title" and "{" or "[{", BLOCKS[kind] == "title" and "}" or "}]"
      local start = "\\begin{" .. kind .. "}"
      local first = (BLOCKS[kind] == false or facts.title == "" and BLOCKS[kind] ~= "title") and lines_of({ start })
        or words_of(start .. before) .. facts.title .. words_of(after)
      inside = first .. "\n\n" .. inside .. "\n\n" .. lines_of({ "\\end{" .. kind .. "}" })
    end
    if kind == "ignoreheading" then return inside end
    if kind == "note" or kind == "notenh" then
      if kind == "note" then inside = marked("bold", facts.title) .. "\n\n" .. inside end
      return between_marks("notes", inside)
    end
    if (kind == "columns" or kind == "columnsgroup") and below ~= "" then
      return facts.level > doc.options.H and inside or nil
    end
    if width or kind == "column" or vim.list_contains(tags, "BMCOL") then
      if kind ~= "" and kind ~= "column" and not is_block then inside = marked("bold", facts.title) .. "\n\n" .. inside end
      return between_marks("column " .. (tonumber((width or ""):match("[%d.]+")) or ""), inside)
    end
    if is_block then return inside end
    if kind ~= "" and not SLIDES[kind] and facts.level > doc.options.H then
      add_problem(("the slide block %s is not known here, so its title is printed as a list item"):format(kind))
    end
  end
  local function deep(facts, body, below)
    local command = no_number(facts) .. step_of(facts)
    return on_slide(facts, body, below) or M.deep(facts, body, below, command ~= "" and words_of(command) or nil)
  end
  function own.section(facts, body, below)
    facts = changed(facts)
    if not doc.is_beamer and facts.level > lowest then return deep(facts, body, below) end
    local part = on_slide(facts, body, below)
    facts.slide_options = slide_options(facts, not part)
    if part then return part end
    doc.deepest = math.max(doc.deepest or 1, facts.level)
    if body:find("%S") or below:find("open column", 1, true) then doc.slide_level = math.max(doc.slide_level or 1, facts.level) end
    local command = no_number(facts)
    if not doc.is_beamer then
      facts.number, facts.slide_options = nil, facts.unlisted and " .unlisted .unnumbered" or facts.unnumbered and " .unnumbered" or nil
    end
    return (command ~= "" and lines_of({ command }) .. "\n\n" or "") .. M.section(facts, body, below)
  end
  function own.deep(facts, body, below)
    facts = changed(facts)
    slide_options(facts, false)
    doc.slide_level = doc.options.H
    return deep(facts, body, below)
  end
  local list_count = 0
  function own.toc(entries, title, wanted)
    if doc.is_beamer then return M.toc(entries) end
    if #entries == 0 then return "" end
    doc.lists_contents = true
    local depth, below_chapter = wanted.depth or doc.options.H, doc.has_chapters and 1 or 0
    if not wanted.part then return lines_of({ ("\\strapsorglist{%d}"):format(depth - below_chapter) }) end
    list_count = list_count + 1
    local level = wanted.part.level - below_chapter
    return lines_of({ ("\\strapsorglocal{%d}{%d}{%d}"):format(list_count, level + depth, level) })
  end
  local before, is_path
  function own.text(text, keeps_lines)
    local name, attached = only_command(text), before and before:find("[:/\\]$")
    before, is_path = text, name and (attached or is_path)
    local has_braces = name and text:find("{", 1, true)
    if (name == "url" or name == "href") and has_braces then
      local target, words = web_link(text)
      if target then return M.link(target, M.text(words), name == "href") end
    end
    if has_braces and #name == 1 and not defined[name] then
      local argument = text:match("^\\%a{([^{}]*)}$")
      return argument and is_accent(name, argument) and words_of(text) or M.text(text, keeps_lines)
    end
    if name and not (attached and not has_braces) then
      if is_harmless(name, text) or doc.has_front and FRONT[name] and not has_braces then
        if latex.defined[name] then doc.formulas[#doc.formulas + 1] = "\\" .. name end
        return words_of(has_braces and text or text .. "{}")
      end
      if (has_braces or defined[name]) and used(text) then
        keep_raw(text)
        return words_of(text)
      end
      if not has_braces and not defined[name] and not is_path and #name > 1 then
        add_problem("the command \\" .. name .. " is printed as typed" .. place.of_command(doc, "\\" .. name))
      end
    end
    return M.text(text, keeps_lines)
  end
  for name, write in pairs(vim.tbl_extend("keep", own, M, markdown)) do
    if name ~= "text" and vim.is_callable(write) then own[name] = function(...)
      before, is_path = nil, nil
      return write(...)
    end end
  end
end

function M.with_note_texts(text) return (("\n" .. text):gsub("\n%.%. %[(%d+)%]\n%.%.\n\n", "\n.. [%1]\n"):sub(2)) end

local function is_plain_raw(raw, doc)
  local text, at = vim.trim(formula.without_comments(raw .. "\n")), 1
  while at <= #text do
    local name, after = text:match("^\\(%a+)%*?()", at)
    if not name then return false end
    while true do
      local stop = text:match("^%b[]()", after) or text:match("^%b{}()", after)
      if not stop then break end
      after = stop
    end
    local command = text:sub(at, after - 1)
    local is_plain = doc.defined[name] or is_harmless(name, command) or command:find("^\\framebreak%f[%A]%[?%d?%]?$")
    if not is_plain then return false end
    at = text:match("^%s*()", after)
  end
  return true
end

local function not_plain(text, doc, is_free, seen)
  for name, after in text:gmatch("\\(%a+)()") do
    local meanings = doc.defined[name]
    if name == "begin" then
      local part = text:match("^{(%a+%*?)}", after) or ""
      if not FRAME_PARTS[part] and not (is_free and formula.is_formula((part:gsub("%*", "")))) then return "\\begin{" .. part .. "}" end
    elseif meanings and not seen[name] then
      local inner = vim.tbl_extend("force", seen, { [name] = true })
      local is_plain = #meanings > 0 and vim.iter(meanings):all(function(meaning)
        return meaning ~= "" and not meaning:find("[<@]") and not meaning:find("^^", 1, true)
          and not not_plain(meaning, doc, true, inner)
      end)
      if not is_plain then return "\\" .. name end
    elseif not meanings and not IN_FRAME[name] and name ~= "end" and not (is_free and formula.is_known("\\" .. name .. "{red}")) then
      return "\\" .. name
    end
  end
end

local function reason_against_breaks(shown, doc)
  if (doc.header or ""):find("\\beamerdefaultoverlayspecification", 1, true) then return "\\beamerdefaultoverlayspecification" end
  local rest, reason = ("\n" .. shown):gsub("\\begin{verbatim}.-\\end{verbatim}", ""), nil
  rest = rest:gsub("\\begin{Shaded}.-\\end{Shaded}", ""):gsub("\\footnote<\\value{beamerpauses}%->%[frame%]", "")
    :gsub("\\footnote<%.%->%[frame%]", "")
  local kept = rest
  rest = formula.without_comments(rest .. "\n")
  local function look_in_formula(inside)
    reason = reason or inside:match("(\\%a+)%*?<[%d+.][^<>]*>") or not_plain(inside, doc, true, {})
    return ""
  end
  rest = rest:gsub("\\%(.-\\%)", look_in_formula):gsub("\\%[.-\\%]", look_in_formula)
  for name in pairs(LABELED) do
    for _, star in ipairs({ "", "%*" }) do
      rest = rest:gsub("\\begin{" .. name .. star .. "}.-\\end{" .. name .. star .. "}", look_in_formula)
    end
  end
  rest = rest:gsub("\\\\", " ")
  reason = reason or not_plain(rest, doc, false, {})
  if reason then return reason end
  if rest:find("<", 1, true) then
    return rest:match("\\%a+%*?%b{}%[?<[^<>\n]*>%]?") or rest:match("\\%a+%*?%[?<[^<>\n]*>%]?") or "<"
  end
  for _, raw in ipairs(doc.own_raw) do
    if kept:find(vim.pesc(raw) .. (raw:find("%a$") and "%f[%A]" or "")) and not is_plain_raw(raw, doc) then
      return vim.fn.strcharpart(raw:match("^[^\n]*"), 0, 40)
    end
  end
end

local function without_breaks(text, doc)
  return (text:gsub("\n\\begin{frame}(%b[])(.-)\n\\end{frame}", function(options, rest)
    local reason = options:find("allowframebreaks", 1, true) and reason_against_breaks(rest, doc)
    if not reason then return nil end
    local title = (rest:match("^(%b{})") or ""):gsub("\\footnote<.-%[frame%]%b{}", ""):gsub("\\strapsorgmark[^{]*%b{}", "")
    title = title:gsub("\\%a+%s*", ""):gsub("[\\{}]", ""):gsub("%s+", " ")
    doc.problems[#doc.problems + 1] = "the setting :BEAMER_OPT: allowframebreaks is left out, because the slide "
      .. vim.trim(title) .. " holds " .. reason .. ", and LaTeX could lose some of its text"
    options = options:sub(2, -2):gsub("allowframebreaks[^,]*,?", ""):gsub(",$", "")
    return "\n\\begin{frame}" .. (options ~= "" and "[" .. options .. "]" or "") .. rest .. "\n\\end{frame}"
  end))
end

local function with_places_between(text, key)
  local mark = "^(.-)\\strapsorgabove%[" .. key .. "(%+?)%]{(.-)}}$"
  local out, at = {}, 1
  local lines = vim.split(text, "\n", { plain = true })
  while at <= #lines do
    local start, keeps_slide, id = lines[at]:match(mark)
    if id then
      while out[#out] == "" do out[#out] = nil end
      if start == "" then out[#out] = out[#out] .. "}" end
      local stop = at + 1
      while lines[stop] == "" do stop = stop + 1 end
      if lines[stop] == "\\end{frame}" then
        at = stop
        if keeps_slide == "" and out[#out]:find("^\\begin{frame}%[?[^{}]*$") then out[#out] = nil else out[#out + 1] = "\\end{frame}" end
      end
      vim.list_extend(out, { "", "\\mode<all>{\\strapsorgabove{" .. id .. "}}" })
    else
      out[#out + 1] = lines[at]
    end
    at = at + 1
  end
  return table.concat(out, "\n")
end

function M.with_frames(text, doc, key)
  local start = "\\begin{frame}%[?[^%[%]{}\n]*%]?%b{}\n"
  local empty, untitled = start .. "\\protect\\phantomsection\\label%b{}\n%s*\\end{frame}\n", start .. "%s*\\end{frame}\n"
  text = with_places_between(text, key)
  text = text:gsub("(\\begin{frame}%[allowframebreaks%]\n)(%s*\\setcounter{tocdepth})", "%1  \\frametitle{\\contentsname}\n%2", 1)
  text = text:gsub("\\begin{frame}%[?[^%[%]{}\n]*%]?\n(\\note{.-)\n\\end{frame}", function(inside)
    local rest = inside:gsub("\\([{}])", { ["{"] = "\4", ["}"] = "\5" }):gsub("\\note%b{}", "")
    return not rest:find("%S") and inside or nil
  end)
  text = ("\n" .. text):gsub("\n" .. vim.pesc(FRAME_OUT) .. "\n", "\n\\end{frame}\n\1"):gsub("\n" .. vim.pesc(FRAME_IN) .. "\n",
    "\n\\begin{frame}[fragile]\n")
  text = without_breaks(text:gsub(OVERLAY, "%2[%1]"), doc)
  return (text:gsub(empty .. "\1", ""):gsub(untitled .. "\1", ""):gsub("\1", "")
    :gsub("\n\\begin{frame}%[fragile%]\n%s*\\end{frame}", ""):sub(2))
end

local function pieces(line, width)
  local text_of_tabs = function(before) return before .. (" "):rep(TAB - vim.fn.strdisplaywidth(before) % TAB) end
  while line:find("\t", 1, true) do line = line:gsub("^([^\t]*)\t", text_of_tabs) end
  local out, prefix, rest = {}, "", line
  local again = (" "):rep(math.min(#line:match("^ *"), math.floor(width / 2))) .. "↪ "
  while vim.fn.strdisplaywidth(prefix .. rest) > width do
    local room = width - vim.fn.strdisplaywidth(prefix)
    local count = room
    while count > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(rest, 0, count, true)) > room do count = count - 1 end
    local start = vim.fn.strcharpart(rest, 0, count, true)
    local at = start:match(".*[ ,;]()")
    if at and at - 1 > #start:match("^ *") + SHORTEST_LINE / 2 and at - 1 > SHORTEST_LINE / 2 then start = start:sub(1, at - 1) end
    if start:find("%S") then out[#out + 1] = prefix .. start:gsub("%s+$", "") end
    prefix, rest = again, rest:sub(#start + 1)
  end
  if rest:find("%S") or #out == 0 then out[#out + 1] = prefix .. rest end
  return out
end

local function shown(cell)
  return (cell:gsub(PLACED, function(hex) return (bytes_of(hex):gsub("\\%a+", "x"):gsub("[{}%[%]%s\\]", "")) end)
    :gsub("\2[^\2]*\2", ""):gsub("\\([%[%]])", { ["["] = "\4", ["]"] = "\5" }):gsub("%]%b()", "]")
    :gsub("%]%b{}", ""):gsub("[%[%]\\*`]", ""):gsub("[\4\5]", { ["\4"] = "[", ["\5"] = "]" }))
end

local function printed_width(text)
  local function count(set) return select(2, text:gsub(set, "")) end
  return 1.03 * vim.fn.strdisplaywidth(text) + 0.47 * count("[mwMW@%%]") + 0.39 * count("[A-HJ-LN-VX-Z]") - 0.45 * count("[iljtf.,;:'|! ]")
    - 0.25 * count("[rs]")
end

local function sum(list) return vim.iter(list):fold(0, function(total, value) return total + value end) end

local function most_for_words(word, page, free)
  local long = {}
  for _, width in ipairs(word) do if width > 0.3 * page then long[#long + 1] = width end end
  if #long == 0 then return page end
  return math.min(page / 2, math.max(0.3 * page, (free - (sum(word) - sum(long))) / #long))
end

local function table_layout(rows, columns, share)
  local widest, word = {}, {}
  for column = 1, columns do
    widest[column], word[column] = 1, 1
    for _, row in ipairs(rows) do
      local text = shown(row.cells[column] or "")
      widest[column] = math.max(widest[column], printed_width(text))
      for each in text:gmatch("%S+") do word[column] = math.max(word[column], printed_width(each)) end
    end
  end
  local size, free, most, held, lines
  for _, each in ipairs(SIZES) do
    size, lines, free = each[1], each[4], each[2] * share - (columns - 1) * each[3]
    if sum(widest) <= free then return size end
    most = most_for_words(word, each[2] * share, free)
    held = vim.tbl_map(function(width) return math.min(width, most) end, word)
    if sum(held) <= free then break end
  end
  local left, wanted, parts = math.max(0, free - sum(held)), 0, {}
  for column = 1, columns do wanted = wanted + math.sqrt(widest[column] - held[column]) end
  for column = 1, columns do
    parts[column] = held[column] + (wanted > 0 and left * math.sqrt(widest[column] - held[column]) / wanted or 0)
  end
  return size, vim.tbl_map(function(part) return part / free end, parts), parts, lines
end

local function parts_of(cell, most)
  local out, from, word, at, width, depth = {}, 1, 1, 1, 0, 0
  local function skip(patterns)
    for _, pattern in ipairs(patterns) do at = cell:match(pattern, at) or at end
  end
  while at <= #cell do
    local char = cell:sub(at, at)
    if char == "\\" then
      at = at + 2
    elseif char == "`" then
      local run = cell:match("^`+", at)
      local _, stop = cell:find("%f[`]" .. run .. "%f[^`]", at + #run)
      at = (stop or at + #run - 1) + 1
      skip({ "^%b{}()" })
    elseif char == "[" or char == "]" then
      depth, at = depth + (char == "[" and 1 or -1), at + 1
      if char == "]" then skip({ "^%b()()", "^%b{}()" }) end
    elseif char == " " then
      width = width + printed_width(shown(cell:sub(word, at)))
      if width >= most and depth == 0 then
        out[#out + 1], from, width = cell:sub(from, at - 1), at + 1, 0
      end
      at, word = at + 1, at + 1
    else
      at = at + 1
    end
  end
  if from <= #cell or #out == 0 then out[#out + 1] = cell:sub(from) end
  return out
end

local function divided(rows, widths, too_high)
  local out = {}
  local function lines_in(text, column) return LOSS * printed_width(shown(text)) / widths[column] end
  for _, row in ipairs(rows) do
    local columns, count = {}, 1
    for column, cell in ipairs(row.cells) do
      local is_long = #cell > MOST_LINES * widths[column] / 2 and lines_in(cell, column) > MOST_LINES
      columns[column] = is_long and not row.head and parts_of(cell, LINES_IN_PART * widths[column] / LOSS) or { cell }
      count = math.max(count, #columns[column])
      if is_long then for _, part in ipairs(columns[column]) do too_high(part, lines_in(part, column)) end end
    end
    for at = 1, count do
      out[#out + 1] = count == 1 and row
        or vim.tbl_extend("force", row, { cells = vim.tbl_map(function(parts) return parts[at] or "" end, columns) })
    end
  end
  return out
end

local BREAK = "\226\128\139"

local function with_rules(rows)
  local before
  return vim.tbl_map(function(row)
    local has_rule = before and not before.head and before.group ~= row.group
    before = row
    if not has_rule then return row end
    local cells = vim.list_slice(row.cells)
    cells[1] = markdown.verbatim("\\midrule\\noalign{}") .. "{=latex} " .. cells[1]
    return vim.tbl_extend("force", row, { cells = cells })
  end, rows)
end

local function with_breaks(cell, width)
  return (cell:gsub("%S+", function(word)
    if printed_width(shown(word)) <= width or word:find("[`<>%[%](){}*$|&]") then return nil end
    local out, count = {}, 0
    for char in word:gsub("\\(%p)", "\1%1"):gmatch("\1?[%z\2-\127\194-\244][\128-\191]*") do
      out[#out + 1], count = char:gsub("\1", "\\"), count + 1
      if char:find("[/._?&=,;:%-]") and count > 3 or count == 8 then out[#out + 1], count = BREAK, 0 end
    end
    return table.concat(out)
  end))
end

local function with_links(own, doc)
  doc.labels = {}
  function own.link(target, inner, described)
    if described or target:sub(1, 1) ~= "#" then return M.link(target, inner, described) end
    return M.link(target, "\2" .. target:sub(2) .. "\2" .. inner .. "\3", true)
  end
  local page_of = own.page or M.page
  function own.page(page)
    local titles, _, words_of = {}, raw_with("latex")
    local function add(parts)
      for _, part in ipairs(parts) do
        titles[part.id] = part.shown
        add(part.children)
      end
    end
    add(doc.sections)
    local function shown_links(text)
      return text and (text:gsub(LINK_MARK, function(id, inner)
        return doc.labels[id] and words_of("\\ref{" .. doc.labels[id] .. "}") or M.link("#" .. id, titles[id] or inner, true)
      end))
    end
    page = vim.tbl_extend("force", page, { notes = vim.tbl_map(function(note)
      return { number = note.number, text = shown_links(note.text) }
    end, page.notes) })
    for _, name in ipairs({ "title", "subtitle", "author", "date", "first", "body" }) do page[name] = shown_links(page[name]) end
    return page_of(page)
  end
end

local function height_of(rows, widths)
  local height = 0
  for at = 1, math.min(2, #rows) do
    local most = 1
    for column, cell in ipairs(rows[at].cells) do
      most = math.max(most, widths and math.ceil(LOSS * printed_width(shown(cell)) / widths[column]) or 1)
    end
    height = height + most
  end
  return math.min(height, MOST_LINES)
end

local function for_paper(own, doc, extension)
  if extension == "pdf" then own.image = embedded(doc, image_copy) end
  doc.tables, doc.theorems = {}, {}
  local paper = PAPER[doc.is_beamer and "slide" or doc.has_columns and "column" or "page"]
  function own.code(language, lines, extra)
    local out = {}
    for _, line in ipairs(lines) do vim.list_extend(out, pieces(line, paper.code)) end
    return markdown.code(language, out, extra)
  end
  function own.example(lines, extra) return own.code(nil, lines, extra) end
  function own.table(rows, sides, extra)
    local size, parts, widths, page_lines = table_layout(rows, #sides, paper.share)
    if parts then
      rows = vim.tbl_map(function(row)
        local cells = {}
        for at, cell in ipairs(row.cells) do cells[at] = with_breaks(cell, widths[at]) end
        return vim.tbl_extend("force", row, { cells = cells })
      end, rows)
    end
    if parts and not doc.is_beamer then
      rows = divided(rows, widths, function(part, count)
        if count > page_lines then
          doc.problems[#doc.problems + 1] = "a table cell is higher than the page, so its end is missing" .. place.in_org(doc, shown(part))
        end
      end)
    end
    local text = markdown.table(with_rules(rows), sides, extra)
    if size == "" and not parts then return text, height_of(rows) end
    doc.tables[#doc.tables + 1] = { parts = parts, sides = sides }
    local lines_of = raw_with("latex")
    local before = lines_of({ "\\begingroup" .. size, "%straps-org-table:" .. #doc.tables })
    return before .. "\n\n" .. text .. "\n\n" .. lines_of({ "\\endgroup" }), height_of(rows, widths)
  end
end

local ALIGNED = { left = "\\raggedright", right = "\\raggedleft", center = "\\centering" }

function M.with_columns(text, tables)
  return (text:gsub("(%%straps%-org%-table:(%d+)\n.-\\begin{longtable}%[%]{@{})([lcr]+)(@{}})", function(before, number, _, after)
    local each = tables[tonumber(number)]
    if not each or not each.parts then return nil end
    local out = {}
    for at, part in ipairs(each.parts) do
      out[at] = (">{%s\\arraybackslash}p{(\\linewidth - %d\\tabcolsep) * \\real{%.4f}}"):format(ALIGNED[each.sides[at]],
        2 * (#each.parts - 1), part)
    end
    return before .. table.concat(out) .. after
  end))
end

function M.for_format(extension, doc)
  local own, name = { extension = extension, names = {} }, RAW[extension]
  if HOLDS_IMAGES[extension] then own.image = embedded(doc, image_data) end
  if name then
    own.names = { [name] = true, [extension] = true, beamer = doc.is_beamer or nil }
    own.raw, own.raw_words = raw_with(name)
  end
  if extension == "rst" then
    function own.text(text, keeps_lines) return (M.text(text, keeps_lines):gsub("%.%. ", "`\\..`{=rst} ")) end
  end
  if name == "latex" then
    for_paper(own, doc, extension)
    own_code(own, doc, extension)
  end
  with_links(own, doc)
  return setmetatable(own, { __index = function(_, key) return M[key] or markdown[key] end })
end

return M
