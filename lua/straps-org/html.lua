local code = require("straps-org.code")

local M = { extension = "html", has_code_lines = true, names = { html = true }, between = "\n", about = "HTML" }

local STYLE = [[
:root { color-scheme: light dark; --fg: #26231f; --dim: #6d665c; --bg: #fbf9f5; --panel: #f1ede4; --edge: #d9d1c2; --accent: #8a4b1f;
  --brass: #b0802a; --open: #2b62a8; --done: #3f7a3a; --high: #b3372f; --string: #3f7a3a; --word: #8a3f8a; --number: #a8541b; }
@media screen and (prefers-color-scheme: dark) { :root { --fg: #e6e0d6; --dim: #a39b8e; --bg: #1c1a18; --panel: #272421; --edge: #433d36;
  --accent: #e0a06c; --brass: #d9ae5f; --open: #8db8ee; --done: #9ccc8f; --high: #ef8d84; --string: #9ccc8f; --word: #d6a0d6; --number: #e8ad7e; } }
* { box-sizing: border-box; }
body { margin: 0 auto; padding: 3rem 1.25rem 4rem; max-width: 46rem; background: var(--bg); color: var(--fg);
  font: 1.0625rem/1.6 Charter, "Bitstream Charter", Cambria, Georgia, serif; overflow-wrap: break-word; }
h1, h2, h3, h4, h5, h6, .state, .tag, nav, th, figcaption, .number { font-family: system-ui, sans-serif; }
h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 2.2em 0 .6em; }
header h1 { font-size: 2.1rem; margin: 0; }
header { margin-bottom: 2.5rem; padding-bottom: 1rem; border-bottom: 3px solid var(--brass); }
header p { margin: .4rem 0 0; color: var(--dim); }
h2 { font-size: 1.5rem; padding-bottom: .2em; border-bottom: 1px solid var(--edge); }
h3 { font-size: 1.2rem; } h4, h5, h6 { font-size: 1rem; }
a { color: var(--accent); text-underline-offset: .15em; }
.number { color: var(--dim); font-weight: 400; margin-right: .5em; font-variant-numeric: tabular-nums; }
.state { font-size: .7em; font-weight: 700; letter-spacing: .04em; padding: .15em .5em; margin-right: .5em; border: 1.5px solid; border-radius: .3em;
  color: var(--open); vertical-align: .12em; }
.state.done { color: var(--done); } .priority { color: var(--high); font-size: .8em; margin-right: .4em; }
.tag { font-size: .68em; font-weight: 400; color: var(--dim); background: var(--panel); border-radius: 1em; padding: .15em .7em; margin-left: .5em; }
nav { background: var(--panel); border-left: 3px solid var(--brass); padding: .8rem 1.2rem; margin: 2rem 0; font-size: .92rem; }
nav ul { list-style: none; margin: 0; padding-left: 1.1em; } nav > ul { padding-left: 0; } nav a { text-decoration: none; }
pre { overflow-x: auto; background: var(--panel); border-radius: .4rem; padding: .9rem 1.1rem; font-size: .86rem; line-height: 1.5; }
div.math { white-space: pre-wrap; }
code, pre, .date, .math { font-family: ui-monospace, "SF Mono", Menlo, Consolas, monospace; }
code { background: var(--panel); padding: .1em .3em; border-radius: .25em; font-size: .88em; } pre code { padding: 0; background: none; font-size: 1em; }
pre .line::before { content: attr(data-n); display: inline-block; width: 2.5em; margin-right: 1em; text-align: right; color: var(--dim); }
.date { font-size: .84em; color: var(--dim); }
blockquote { margin: 1.4em 0; padding: .1em 1.2em; border-left: 3px solid var(--edge); color: var(--dim); }
.verse { white-space: normal; font-style: italic; } .center { text-align: center; }
.special { border: 1px solid var(--edge); border-radius: .4rem; padding: .2rem 1.1rem; margin: 1.4em 0; }
.special > .name { font: 700 .72rem system-ui, sans-serif; letter-spacing: .05em; color: var(--brass); margin: .8rem 0 0; }
.wide { overflow-x: auto; } table { border-collapse: collapse; margin: 1.4em 0; font-variant-numeric: tabular-nums; }
th, td { padding: .35em .8em; text-align: left; border-bottom: 1px solid var(--edge); } th { font-size: .85em; border-bottom: 2px solid var(--brass); }
tbody + tbody { border-top: 2px solid var(--edge); } .right { text-align: right; } .middle { text-align: center; }
caption, figcaption { color: var(--dim); font-size: .85rem; padding: .4em 0; text-align: left; }
figure { margin: 1.6em 0; } img { max-width: 100%; height: auto; }
dt { font-weight: 700; } dd { margin: 0 0 .7em 1.4em; } li > p { margin: .3em 0; }
li.box { list-style: none; } li.box > input { margin: 0 .5em 0 -1.5em; }
.notes { border-top: 1px solid var(--edge); margin-top: 3rem; font-size: .92rem; }
hr, footer { border: 0; text-align: center; color: var(--brass); margin: 2.4em 0; } hr::before, footer::before { content: "∘──∘──∘"; letter-spacing: .1em; }
.k { color: var(--word); } .s { color: var(--string); } .n { color: var(--number); } .c { color: var(--dim); font-style: italic; } .f { color: var(--open); }
@media print { body { max-width: none; } nav { break-inside: avoid; } pre { white-space: pre-wrap; } h1, h2, h3, h4, h5, h6 { break-after: avoid; } .wide { overflow: visible; } th, td { overflow-wrap: anywhere; }
  figure, tr { break-inside: avoid; } }
]]

local function escaped(text) return (text:gsub("[&<>\"]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" })) end

local function attributes(extra, class)
  local out, given = {}, extra and extra.attributes or {}
  if extra and extra.id then out[#out + 1] = (' id="%s"'):format(escaped(extra.id)) end
  local classes = table.concat(vim.tbl_filter(function(word) return word and word ~= "" end, { class or "", given.class or "" }), " ")
  if classes ~= "" then out[#out + 1] = (' class="%s"'):format(escaped(classes)) end
  for _, name in ipairs(vim.fn.sort(vim.tbl_keys(given))) do
    if name ~= "class" and name ~= "id" and name:find("^[%w-]+$") then out[#out + 1] = (' %s="%s"'):format(name, escaped(given[name])) end
  end
  return table.concat(out)
end

function M.text(text, keeps_lines)
  text = escaped(text)
  return keeps_lines and text:gsub("\n", "<br>\n") or text
end

local TAGS = { bold = "strong", italic = "em", underline = "u", strike = "del" }

function M.emphasis(kind, inner) return ("<%s>%s</%s>"):format(TAGS[kind], inner, TAGS[kind]) end
function M.verbatim(text) return "<code>" .. escaped(text) .. "</code>" end
function M.entity(node) return escaped(node.symbol) end
function M.script(up, inner) return up and "<sup>" .. inner .. "</sup>" or "<sub>" .. inner .. "</sub>" end
function M.math(text)
  text = text:gsub("^%$%$(.*)%$%$$", "\\[%1\\]"):gsub("^%$(.*)%$$", "\\(%1\\)")
  return '<span class="math">' .. escaped(text) .. "</span>"
end
function M.math_block(lines, extra) return ("<div%s>%s</div>"):format(attributes(extra, "math"), escaped(table.concat(lines, "\n"))) end
function M.line_break() return "<br>" end
function M.date(text) return '<span class="date">' .. escaped(text) .. "</span>" end
function M.target(id, inner) return ('<span id="%s">%s</span>'):format(escaped(id), inner) end
function M.link(target, inner) return ('<a href="%s">%s</a>'):format(escaped((target:gsub(" ", "%%20"))), inner) end

local function plain_of(text)
  return (text:gsub("<[^>]*>", ""):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&amp;", "&"))
end

function M.image(target, given, caption)
  local extra = { attributes = vim.tbl_extend("force", { alt = caption and plain_of(caption) or vim.fs.basename(target) }, given
    or {}) }
  extra.attributes.src = nil
  return ('<img src="%s"%s>'):format(escaped((target:gsub(" ", "%%20"))), attributes(extra))
end

function M.note(number, is_first, follows)
  return (follows and "<sup>,</sup>" or "") .. ('<sup><a%s href="#note-%d">%d</a></sup>'):format(is_first and (' id="note-of-%d"'):format(number) or "", number, number)
end

function M.paragraph(inner, extra, owner)
  if owner and owner.type == "item" and not owner.loose and not next(extra.attributes) and not extra.id then return inner end
  return ("<p%s>%s</p>"):format(attributes(extra), inner)
end

function M.figure(inner, extra)
  local caption = extra.caption and "<figcaption>" .. extra.caption .. "</figcaption>" or ""
  return ("<figure%s>%s%s</figure>"):format(attributes({ attributes = {}, id = extra.id }), inner, caption)
end

local BOXES = { on = " checked", part = "", off = "" }

function M.list(kind, items, extra)
  local out = {}
  for _, item in ipairs(items) do
    local box = item.box == "partial" and "[-] " or item.box and ('<input type="checkbox" disabled%s> '):format(BOXES[item.box] or "") or ""
    if kind == "tagged" then
      out[#out + 1] = ("<dt>%s</dt>\n<dd>%s</dd>"):format(box .. (item.tag or ""), item.text)
    else
      local value = kind == "ordered" and item.counter and (' value="%s"'):format(escaped(tostring(item.counter))) or ""
      local tag = item.tag and "<strong>" .. item.tag .. "</strong>: " or ""
      out[#out + 1] = ("<li%s%s>%s%s</li>"):format(item.box and ' class="box"' or "", value, box .. tag, item.text)
    end
  end
  local tag = kind == "tagged" and "dl" or kind == "ordered" and "ol" or "ul"
  return ("<%s%s>\n%s\n</%s>"):format(tag, attributes(extra), table.concat(out, "\n"), tag)
end

local SIDES = { right = ' class="right"', center = ' class="middle"', left = "" }

function M.table(rows, sides, extra)
  local out, open, group = {}, nil, nil
  for _, row in ipairs(rows) do
    local wanted = row.head and "thead" or "tbody"
    if wanted ~= open or not row.head and group ~= row.group then
      if open then out[#out + 1] = "</" .. open .. ">" end
      out[#out + 1], open, group = "<" .. wanted .. ">", wanted, row.group
    end
    local cells = {}
    for column, cell in ipairs(row.cells) do
      local tag = row.head and "th" or "td"
      cells[column] = ("<%s%s>%s</%s>"):format(tag, SIDES[sides[column]] or "", cell, tag)
    end
    out[#out + 1] = "<tr>" .. table.concat(cells) .. "</tr>"
  end
  if open then out[#out + 1] = "</" .. open .. ">" end
  local caption = extra.caption and "<caption>" .. extra.caption .. "</caption>\n" or ""
  return ('<div class="wide"><table%s>\n%s%s\n</table></div>'):format(attributes(extra), caption, table.concat(out, "\n"))
end

local CLASSES = { { "^@comment", "c" }, { "^@string", "s" }, { "^@character", "s" }, { "^@number", "n" }, { "^@boolean", "n" },
  { "^@constant", "n" },
  { "^@keyword", "k" }, { "^@conditional", "k" }, { "^@repeat", "k" }, { "^@function", "f" }, { "^@method", "f" }, { "^@type", "f" } }

local function class_of(group)
  for _, each in ipairs(CLASSES) do if group:find(each[1]) then return each[2] end end
end

local function colored(line, spans)
  local at_byte = {}
  for _, span in ipairs(spans or {}) do
    for byte = span[1] + 1, span[2] do at_byte[byte] = class_of(span[3]) or at_byte[byte] end
  end
  local out, from, class = {}, 1, at_byte[1]
  for byte = 2, #line + 1 do
    if at_byte[byte] ~= class or byte == #line + 1 then
      local piece = escaped(line:sub(from, byte - 1))
      out[#out + 1] = class and ('<span class="%s">%s</span>'):format(class, piece) or piece
      from, class = byte, at_byte[byte]
    end
  end
  return table.concat(out)
end

function M.code(language, lines, extra, number, marks)
  local rows = language and #lines > 0 and code.rows(language, lines, 1, #lines) or {}
  local out = {}
  for at, line in ipairs(lines) do
    out[at] = colored(line, rows[at - 1])
    if number then out[at] = ('<span class="line" data-n="%d">%s</span>'):format(number + at - 1, out[at]) end
    if marks and marks[at] then out[at] = ('<span id="%s">%s</span>'):format(escaped(marks[at]), out[at]) end
  end
  local inner = ("<pre%s><code%s>%s</code></pre>"):format(attributes(extra, "src"), language
    and (' class="language-%s"'):format(escaped(language)) or "",
    table.concat(out, "\n"))
  return extra.caption and "<figure>" .. inner .. "<figcaption>" .. extra.caption .. "</figcaption></figure>" or inner
end

function M.example(lines, extra) return ("<pre%s>%s</pre>"):format(attributes(extra, "example"), escaped(table.concat(lines, "\n"))) end
function M.quote(inner, extra) return ("<blockquote%s>\n%s\n</blockquote>"):format(attributes(extra), inner) end
function M.center(inner, extra) return ("<div%s>\n%s\n</div>"):format(attributes(extra, "center"), inner) end
function M.verse_line(indent, inner) return ("&nbsp;"):rep(indent) .. inner end
function M.verse(lines, extra) return ("<p%s>\n%s\n</p>"):format(attributes(extra, "verse"), table.concat(lines, "<br>\n")) end
function M.rule() return "<hr>" end

function M.special(name, inner, extra)
  local title = extra.title == false and "" or ('<p class="name">%s</p>\n'):format(escaped(extra.title or name))
  return ('<div%s>\n%s%s\n</div>'):format(attributes(extra, "special " .. name:gsub("[^%w_-]", "")), title, inner)
end

local function heading_line(facts)
  local parts = {}
  if facts.number then parts[#parts + 1] = '<span class="number">' .. facts.number .. "</span>" end
  if facts.state then parts[#parts + 1] = ('<span class="state%s">%s</span>'):format(facts.done and " done" or "", escaped(facts.state)) end
  if facts.priority then parts[#parts + 1] = '<span class="priority">' .. escaped(facts.priority) .. "</span>" end
  parts[#parts + 1] = facts.title
  for _, tag in ipairs(facts.tags) do parts[#parts + 1] = '<span class="tag">' .. escaped(tag) .. "</span>" end
  return table.concat(parts)
end

function M.section(facts, body, below)
  local tag = "h" .. math.min(6, facts.level + 1)
  return ('<section id="%s">\n<%s>%s</%s>\n%s\n</section>'):format(escaped(facts.id), tag, heading_line(facts), tag,
    vim.trim(body .. "\n" .. below))
end

function M.deep(facts, body, below)
  return ('<ul><li id="%s"><strong>%s</strong>\n%s\n</li></ul>'):format(escaped(facts.id), heading_line(facts),
    vim.trim(body .. "\n" .. below))
end

function M.toc(entries)
  local out, level = {}, 0
  for _, each in ipairs(entries) do
    while level < each.level do
      out[#out + 1], level = "<ul>", level + 1
      if level < each.level then out[#out + 1] = "<li>" end
    end
    while level > each.level do out[#out + 1], level = "</li></ul>", level - 1 end
    local number = each.number and '<span class="number">' .. each.number .. "</span>" or ""
    out[#out + 1] = ('</li><li><a href="#%s">%s%s</a>'):format(escaped(each.id), number, (each.title:gsub("</?a[^>]*>", "")))
  end
  for _ = 1, level do out[#out + 1] = "</li></ul>" end
  return "<nav>\n" .. table.concat(out, "\n"):gsub("<ul>\n</li>", "<ul>\n") .. "\n</nav>"
end

function M.page(page)
  local doc, setup = page.doc, page.doc.setup or {}
  local out = { "<!DOCTYPE html>", ('<html lang="%s">'):format(escaped(doc.language)), "<head>", '<meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width, initial-scale=1">', "<title>"
      .. (page.title or escaped(page.plain_title)):gsub("<[^>]*>", "") .. "</title>" }
  local function meta(name, text) if text then out[#out + 1] = ('<meta name="%s" content="%s">'):format(name, escaped(text)) end end
  meta("author", doc.author)
  meta("description", doc.description)
  meta("keywords", doc.words)
  if setup.style then out[#out + 1] = ('<link rel="stylesheet" href="%s">'):format(escaped(setup.style)) else out[#out + 1] = "<style>\n"
    .. STYLE .. "</style>" end
  if setup.math then out[#out + 1] = ('<script async src="%s"></script>'):format(escaped(setup.math)) end
  vim.list_extend(out, doc.keywords.HTML_HEAD or {})
  vim.list_extend(out, doc.keywords.HTML_HEAD_EXTRA or {})
  vim.list_extend(out, { "</head>", "<body>" })
  local about = {}
  for _, each in ipairs({ page.author or false, page.email and escaped(page.email) or false, page.date
    or false }) do if each then about[#about + 1] = each end end
  if page.title or #about > 0 then
    out[#out + 1] = "<header>"
    if page.title then out[#out + 1] = "<h1>" .. page.title .. "</h1>" end
    if page.subtitle then out[#out + 1] = "<p>" .. page.subtitle .. "</p>" end
    if #about > 0 then out[#out + 1] = "<p>" .. table.concat(about, " · ") .. "</p>" end
    out[#out + 1] = "</header>"
  end
  if page.contents then out[#out + 1] = M.toc(page.contents) end
  out[#out + 1] = "<main>"
  if page.first ~= "" then out[#out + 1] = page.first end
  if page.body ~= "" then out[#out + 1] = page.body end
  out[#out + 1] = "</main>"
  if #page.notes > 0 then
    out[#out + 1] = '<section class="notes">\n<ol>'
    for _, note in ipairs(page.notes) do
      out[#out + 1] = ('<li id="note-%d">%s <a href="#note-of-%d">↩</a></li>'):format(note.number, note.text, note.number)
    end
    out[#out + 1] = "</ol>\n</section>"
  end
  vim.list_extend(out, { "<footer></footer>", "</body>", "</html>" })
  return table.concat(out, "\n") .. "\n"
end

return M
