local chars = require("straps-org.chars")
local names, tables = require("straps-org.names"), require("straps-org.table")

local M = { extension = "txt", names = { ascii = true, text = true, txt = true }, between = "\n\n", about = "plain text" }
local WIDTH = 78

local function filled(text, width)
  local out = {}
  for _, part in ipairs(vim.split(text, "\2", { plain = true })) do
    local line, used = {}, 0
    for word in part:gmatch("[^ \t\n]+") do
      local size = chars.width(word)
      if used > 0 and used + 1 + size > width then
        out[#out + 1], line, used = table.concat(line, " "), {}, 0
      end
      line[#line + 1], used = word, used + size + (used > 0 and 1 or 0)
    end
    out[#out + 1] = table.concat(line, " ")
  end
  return table.concat(out, "\n")
end

local function indented(text, by)
  return (text:gsub("\n([^\n])", function(char) return "\n" .. (" "):rep(by) .. char end))
end

function M.text(text, keeps_lines) return keeps_lines and text:gsub("\n", "\2") or text end

local MARKS = { bold = "*", italic = "/", underline = "_", strike = "+" }

function M.emphasis(kind, inner) return MARKS[kind] .. inner .. MARKS[kind] end
function M.verbatim(text) return "`" .. text .. "'" end
function M.entity(node) return node.symbol end
function M.script(up, inner) return (up and "^" or "_") .. (#inner > 1 and "{" .. inner .. "}" or inner) end
function M.math(text) return text end
function M.math_block(lines) return table.concat(lines, "\n") end
function M.line_break() return "\2" end
function M.date(text) return text end
function M.target(_, inner) return inner end

function M.link(target, inner, described)
  if not described or target:sub(1, 1) == "#" or inner == target then return inner end
  return inner .. " <" .. target .. ">"
end

function M.image(target, _, caption) return "[" .. (caption or "image") .. ": " .. target .. "]" end
function M.note(number) return "[" .. number .. "]" end
function M.paragraph(inner) return filled(inner, WIDTH) end
function M.figure(inner) return inner end

local BOXES = { on = "[X] ", off = "[ ] ", part = "[-] " }

function M.list(kind, items)
  local out, number, loose = {}, 0, false
  for _, item in ipairs(items) do
    number = tonumber(item.counter) or number + 1
    local mark = kind == "ordered" and number .. ". " or "- "
    out[#out + 1] = mark .. (BOXES[item.box] or "") .. (item.tag and item.tag .. ": " or "") .. indented(item.text, #mark)
    loose = loose or item.text:find("\n\n", 1, true) ~= nil
  end
  return table.concat(out, loose and "\n\n" or "\n")
end

function M.table(rows, sides, extra)
  local widths, out, before = vim.tbl_map(function() return 1 end, sides), {}, nil
  for _, row in ipairs(rows) do
    for column, cell in ipairs(row.cells) do widths[column] = math.max(widths[column], chars.width(cell)) end
  end
  local total = 2 * (#widths - 1)
  for _, width in ipairs(widths) do total = total + width end
  for _, row in ipairs(rows) do
    if before and (before.group ~= row.group) then out[#out + 1] = ("─"):rep(total) end
    local cells = {}
    for column, cell in ipairs(row.cells) do cells[column] = tables.padded(cell, widths[column], sides[column]) end
    out[#out + 1] = (table.concat(cells, "  "):gsub("%s+$", ""))
    before = row
  end
  return (extra.caption and extra.caption .. "\n\n" or "") .. table.concat(out, "\n")
end

local function set_in(lines) return table.concat(vim.tbl_map(function(line) return line == "" and "" or "    " .. line end, lines),
  "\n") end

function M.code(_, lines, extra) return (extra.caption and extra.caption .. "\n\n" or "") .. set_in(lines) end
function M.example(lines, extra) return M.code(nil, lines, extra) end
function M.quote(inner) return "  " .. indented(inner, 2) end
function M.center(inner)
  return (inner:gsub("[^\n]+", function(line) return (" "):rep(math.max(0, math.floor((WIDTH - chars.width(line)) / 2))) .. line end))
end
function M.verse_line(indent, inner) return (" "):rep(indent) .. inner end
function M.verse(lines) return "  " .. indented(table.concat(lines, "\n"), 2) end
function M.rule() return (" "):rep(math.floor((WIDTH - 7) / 2)) .. "∘──∘──∘" end
function M.special(name, inner, extra)
  return extra.title == false and inner or "[" .. (extra.title or name) .. "]\n\n  " .. indented(inner, 2)
end

local function heading_line(facts)
  local parts = { facts.number or false, facts.state or false, facts.priority and "[" .. facts.priority .. "]" or false, facts.title }
  local text = table.concat(vim.tbl_filter(function(part) return part end, parts), " ")
  return #facts.tags > 0 and text .. "  :" .. table.concat(facts.tags, ":") .. ":" or text
end

local LINES = { "═", "─", "┄" }

function M.section(facts, body, below)
  local line = heading_line(facts)
  local mark = LINES[facts.level]
  local out = { mark and line .. "\n" .. mark:rep(math.min(WIDTH, chars.width(line))) or line }
  for _, part in ipairs({ body, below }) do if part ~= "" then out[#out + 1] = part end end
  return table.concat(out, "\n\n")
end

function M.deep(facts, body, below)
  local out = { "- " .. heading_line(facts) }
  for _, part in ipairs({ body, below }) do if part ~= "" then out[#out + 1] = "  " .. indented(part, 2) end end
  return table.concat(out, "\n\n")
end

function M.toc(entries, title)
  return (title or "Contents") .. "\n\n" .. table.concat(vim.tbl_map(function(each)
    return ("  "):rep(each.level) .. (each.number and each.number .. " " or "") .. each.title
  end, entries), "\n")
end

function M.page(page)
  local out, top = {}, {}
  for _, each in ipairs({ page.title or false, page.subtitle or false, page.author or false, page.email or false, page.date or false }) do
    if each then top[#top + 1] = each end
  end
  if #top > 0 then out[1] = M.center(table.concat(top, "\n")) end
  if page.contents then out[#out + 1] = M.toc(page.contents, names.of("contents", page.doc.language)) end
  for _, part in ipairs({ page.first, page.body }) do if part ~= "" then out[#out + 1] = part end end
  for _, note in ipairs(page.notes) do out[#out + 1] = ("[%d] %s"):format(note.number, indented(note.text, 4)) end
  return (table.concat(out, "\n\n"):gsub("\2", "\n")) .. "\n"
end

return M
