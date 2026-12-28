local M = { extension = "md", names = { md = true, markdown = true, html = true }, between = "\n\n", about = "Markdown" }

local function fenced(text)
  local longest = 0
  for run in text:gmatch("`+") do longest = math.max(longest, #run) end
  return longest
end

local function indented(text, by)
  return (text:gsub("\n([^\n])", function(char) return "\n" .. (" "):rep(by) .. char end))
end

function M.text(text, keeps_lines)
  text = text:gsub("[\\`*_%[%]<>~$]", "\\%0"):gsub("&(#?%w+;)", "\\&%1"):gsub(":([%a+-][%w_+-]*:)", "\\:%1")
  text = ("\n" .. text):gsub("\n([ \t]*)([#+-])([ \t#])", "\n%1\\%2%3"):gsub("\n([ \t]*%d+)([.)])([ \t])", "\n%1\\%2%3"):sub(2)
  text = ("\n" .. text .. "\n"):gsub("\n([ \t]*)([-=:|][-=:| \t]*)%f[\n]", "\n%1\\%2"):sub(2, -2)
  return keeps_lines and text:gsub("\n", "\\\n") or text
end

local MARKS = { bold = "**", italic = "*", strike = "~~" }

function M.emphasis(kind, inner) return kind == "underline" and "<u>" .. inner .. "</u>" or MARKS[kind] .. inner .. MARKS[kind] end

function M.verbatim(text)
  local mark = ("`"):rep(fenced(text) + 1)
  local gap = (text:find("^`") or text:find("`$")) and " " or ""
  return mark .. gap .. text .. gap .. mark
end

function M.entity(node) return M.text(node.symbol) end
function M.script(up, inner) return up and "<sup>" .. inner .. "</sup>" or "<sub>" .. inner .. "</sub>" end

function M.math(text, is_display)
  local inner = text:gsub("^%$%$?", ""):gsub("%$%$?$", ""):gsub("^\\[(%[]", ""):gsub("\\[)%]]$", "")
  if is_display then return "$$" .. inner:gsub("%$%$+", "\\$\\$"):gsub("\n[ \t]*%f[\n]", "") .. "$$" end
  return "$" .. inner:gsub("\\?%$", "\\$") .. "$"
end

function M.math_block(lines)
  local kept = vim.tbl_filter(function(line) return line:find("%S") ~= nil end, lines)
  return "$$\n" .. table.concat(kept, "\n"):gsub("%$%$+", "\\$\\$") .. "\n$$"
end
function M.line_break() return "\\" end
function M.date(text) return M.text(text) end
local function anchor(id) return ('<a id="%s"></a>'):format((id:gsub("[&<>\"]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;",
  ['"'] = "&quot;" }))) end

function M.target(id, inner) return anchor(id) .. inner end
function M.named(id, text) return anchor(id) .. "\n\n" .. text end

local function address(target)
  target = target:gsub("[%c <>\\]", function(char) return ("%%%02X"):format(char:byte()) end):gsub("&(#?%w+;)", "&amp;%1")
  return target:find("[()]") and "<" .. target .. ">" or target
end

function M.link(target, inner, described)
  if not described and target:find("^https?://[^%c <>\\]+$") and not target:find("&#?%w+;") then return "<" .. target .. ">" end
  return ("[%s](%s)"):format(inner, address(target))
end

function M.image(target, _, caption) return ("![%s](%s)"):format(caption or "", address(target)) end
function M.note(number) return ("[^%d]"):format(number) end
function M.paragraph(inner) return inner end
function M.figure(inner) return inner end

local BOXES = { on = "[x] ", off = "[ ] ", partial = "[-] " }

function M.list(kind, items, _, alternate)
  local out, number, loose = {}, 0, false
  for _, item in ipairs(items) do
    number = tonumber(item.counter) or number + 1
    local mark = kind == "ordered" and number .. (alternate and ") " or ". ") or alternate and "* " or "- "
    local text = (BOXES[item.box] or "") .. (item.tag and "**" .. item.tag .. "**" .. (item.text ~= "" and ": " or "") or "") .. item.text
    loose = loose or text:find("\n\n", 1, true) ~= nil
    out[#out + 1] = mark .. indented(text, #mark)
  end
  return table.concat(out, loose and "\n\n" or "\n")
end

local RULES = { left = "---", right = "--:", center = ":-:" }

function M.table(rows, sides, extra)
  local out = {}
  local function row_text(cells) return "| "
    .. table.concat(vim.tbl_map(function(cell) return (cell:gsub("\\?|", "\\|"):gsub("\n", " ")) end,
    cells), " | ") .. " |" end
  local empty = vim.tbl_map(function() return "" end, sides)
  local heads = vim.tbl_filter(function(row) return row.head end, rows)
  out[1] = row_text(heads[1] and heads[1].cells or empty)
  out[2] = "|" .. table.concat(vim.tbl_map(function(side) return " " .. RULES[side] .. " |" end, sides))
  for at, row in ipairs(rows) do if not row.head or at > 1 then out[#out + 1] = row_text(row.cells) end end
  return (extra.caption and "*" .. extra.caption .. "*\n\n" or "") .. table.concat(out, "\n")
end

function M.code(language, lines, extra)
  local text = table.concat(lines, "\n")
  local mark = ("`"):rep(math.max(3, fenced(text) + 1))
  return (extra.caption and "*" .. extra.caption .. "*\n\n" or "") .. mark .. (language or ""):gsub("[^%w_+#.-]", "") .. "\n" .. text
    .. "\n" .. mark
end

function M.example(lines, extra) return M.code(nil, lines, extra) end
function M.quote(inner) return "> " .. inner:gsub("\n", "\n> "):gsub("\n> \n", "\n>\n") end
function M.center(inner) return inner end
function M.verse_line(indent, inner) return ("&nbsp;"):rep(indent) .. inner end
function M.verse(lines) return table.concat(lines, "\\\n") end
function M.rule() return "---" end

local ALERTS = { note = "NOTE", tip = "TIP", important = "IMPORTANT", warning = "WARNING", caution = "CAUTION" }

function M.special(name, inner, extra)
  if extra and extra.title == false then return inner end
  local alert = ALERTS[name:lower()]
  return M.quote((alert and "[!" .. alert .. "]\n" or "**" .. M.text(extra and extra.title or name) .. "**\n\n") .. inner)
end

local function heading_line(facts)
  local state = facts.state and M.text(facts.state):gsub("[%^{]", "\\%0")
  local parts = { facts.number ~= "" and facts.number or nil, state, facts.priority and "\\[#" .. facts.priority .. "\\]", facts.title }
  local out = {}
  for at = 1, 4 do if parts[at] then out[#out + 1] = parts[at] end end
  for _, tag in ipairs(facts.tags) do out[#out + 1] = "`" .. tag .. "`" end
  return table.concat(out, " ")
end

function M.section(facts, body, below)
  local out = { anchor(facts.id), ("#"):rep(math.min(6, facts.level + 1)) .. " " .. heading_line(facts) }
  for _, part in ipairs({ body, below }) do if part ~= "" then out[#out + 1] = part end end
  return table.concat(out, "\n\n")
end

function M.deep(facts, body, below, mark)
  local line = heading_line(facts)
  local out = { "- " .. (mark or anchor(facts.id)) .. (line:find("*", 1, true) and line or "**" .. line .. "**") }
  for _, part in ipairs({ body, below }) do if part ~= "" then out[#out + 1] = "  " .. indented(part, 2) end end
  return table.concat(out, "\n\n")
end

function M.toc(entries)
  return table.concat(vim.tbl_map(function(each)
    return ("  "):rep(each.level - 1) .. ("- [%s%s](#%s)"):format(each.number and each.number .. " " or "", each.title, each.id)
  end, entries), "\n")
end

function M.page(page)
  local out = {}
  if page.title then out[1] = "# " .. page.title end
  local about = {}
  local email = page.email and M.text(page.email) or false
  for _, each in ipairs({ page.author or false, email, page.date or false }) do if each then about[#about + 1] = each end end
  if page.subtitle then out[#out + 1] = "*" .. page.subtitle .. "*" end
  if #about > 0 then out[#out + 1] = table.concat(about, " · ") end
  if page.contents then out[#out + 1] = M.toc(page.contents) end
  for _, part in ipairs({ page.first, page.body }) do if part ~= "" then out[#out + 1] = part end end
  for _, note in ipairs(page.notes) do out[#out + 1] = ("[^%d]: %s"):format(note.number, indented(note.text, 4)) end
  return table.concat(out, "\n\n") .. "\n"
end

return M
