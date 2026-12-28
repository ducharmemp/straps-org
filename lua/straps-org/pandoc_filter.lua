local NAMES = { title = true, subtitle = true, author = true, date = true, lang = true }
local IS_LATEX = FORMAT:find("^latex") ~= nil or FORMAT:find("^beamer") ~= nil
local MARKS = { underline = pandoc.Underline, bold = pandoc.Strong, italic = pandoc.Emph, strike = pandoc.Strikeout,
  superscript = pandoc.Superscript, subscript = pandoc.Subscript }

local function marked(span)
  local kind = (span.classes[1] or ""):match("^straps%-org%-(%l+)$")
  if kind == "code" then return span.content end
  return MARKS[kind] and MARKS[kind](span.content) or nil
end

local MATHS = { ["straps-org-math"] = "InlineMath", ["straps-org-display"] = "DisplayMath" }

local function formula(code)
  local class = code.classes[1]
  if class ~= "straps-org-environment" and not MATHS[class] then return nil end
  local text = code.text:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end)
  if class == "straps-org-environment" then return IS_LATEX and pandoc.RawInline("latex", text) or pandoc.Math("DisplayMath", text) end
  if FORMAT:find("^rst") and class == "straps-org-math" then text = text:gsub("`", "'"):gsub("%s+", " ") end
  return pandoc.Math(MATHS[class], text)
end

local function without_empty_head(made)
  local row = made.head.rows[1]
  if not row then return nil end
  for _, cell in ipairs(row.cells) do if #cell.contents > 0 then return nil end end
  made.head = pandoc.TableHead()
  return made
end

local function code_as_lines(block)
  local out = pandoc.Inlines({})
  for line in (block.text .. "\n"):gmatch("([^\n]*)\n") do
    if #out > 0 then out:insert(pandoc.LineBreak()) end
    out:insert(pandoc.Code((line:gsub("^ +", function(gap) return ("\194\160"):rep(#gap) end))))
  end
  return pandoc.Para(out)
end

local function without_code_blocks(blocks) return pandoc.Div(blocks):walk({ CodeBlock = code_as_lines }).content end

local function part_of(kind, blocks)
  local name, value = kind:match("^(%S+) ?(.*)$")
  if name == "notes" then return pandoc.Div(without_code_blocks(blocks), { class = "notes" }) end
  if name == "column" then return pandoc.Div(blocks, { class = "column", width = value ~= "" and value or nil }) end
  return pandoc.Div(blocks, { class = "straps-org-" .. name, value = value })
end

local function with_shared_width(columns)
  local free, without = 1, 0
  for _, column in ipairs(columns) do
    local width = tonumber(column.attributes.width)
    free, without = free - (width or 0), without + (width and 0 or 1)
  end
  for _, column in ipairs(columns) do
    local width = tonumber(column.attributes.width) or math.max(0.1, free / without)
    column.attributes.width = ("%g%%"):format(100 * width)
  end
  return pandoc.Div(columns, { class = "columns" })
end

local function with_columns(blocks)
  local out, columns = pandoc.Blocks({}), pandoc.Blocks({})
  local function close()
    if #columns > 0 then out:insert(with_shared_width(columns)) end
    columns = pandoc.Blocks({})
  end
  for _, block in ipairs(blocks) do
    if block.t == "Div" and block.classes:includes("column") then
      columns:insert(block)
    else
      close()
      out:insert(block)
    end
  end
  close()
  return out
end

local function with_parts(blocks)
  local out, stack, is_changed = pandoc.Blocks({}), {}, false
  for _, block in ipairs(blocks) do
    local text = block.t == "RawBlock" and block.format == "strapsorg" and block.text or ""
    local kind = text:match("^open (.-)%s*$")
    if kind then
      stack[#stack + 1], out, is_changed = { kind = kind, before = out }, pandoc.Blocks({}), true
    elseif #stack > 0 and text:find("^close") then
      local open = table.remove(stack)
      local part = part_of(open.kind, with_columns(out))
      out = open.before
      out:insert(part)
    else
      out:insert(block)
    end
  end
  return is_changed and with_columns(out) or nil
end

local texts, numbers, is_set, count = {}, {}, {}, 0

local function mark_of(span)
  if span.classes[1] ~= "straps-org-note" then return nil end
  local comma, name = pandoc.utils.stringify(span.content):match("^(,?)(%d+)$")
  return name, comma
end

local function marks_in(part)
  local out = {}
  part:walk({ Span = function(span) out[#out + 1] = (mark_of(span)) end })
  return out
end

local function add_all(list, more) for _, each in ipairs(more) do list[#list + 1] = each end end

local function raw(text) return pandoc.RawInline("latex", text) end
local function raw_lines(text) return pandoc.RawBlock("latex", text) end

local function number_notes(part, is_deep)
  for _, name in ipairs(marks_in(part)) do
    if not numbers[name] then
      count = count + 1
      numbers[name] = count
      if is_deep and texts[name] then number_notes(texts[name], true) end
    end
  end
end

local function each_mark(part, change)
  return part:walk({ Span = function(span)
    local name, comma = mark_of(span)
    return name and change(name, comma) or nil
  end })
end

local function superscript(name, comma) return pandoc.Superscript((comma or "") .. numbers[name]) end
local function latex_mark(name, comma)
  return raw("\\strapsorgmark" .. (comma == "," and "[,]" or "") .. "{" .. numbers[name] .. "}")
end

local function starting_with(start, blocks)
  local out, first = pandoc.Blocks(blocks), blocks[1]
  local is_text = first and (first.t == "Para" or first.t == "Plain")
  if is_text and first.content[1] and first.content[1].t ~= "Image" then
    local content = pandoc.Inlines(start)
    content:extend(first.content)
    out[1] = pandoc.Para(content)
  else
    out:insert(1, pandoc.Para(start))
  end
  return out
end

local function plain_notes(names, change)
  local out = pandoc.Blocks({})
  for _, name in ipairs(names) do
    if not is_set[name] then
      is_set[name] = true
      local text = texts[name] or pandoc.Blocks({})
      out:extend(starting_with({ superscript(name), pandoc.Space() }, each_mark(text, change)))
      out:extend(plain_notes(marks_in(text), change))
    end
  end
  return out
end

local function notes_at_foot(names)
  local out = pandoc.Blocks({})
  for _, name in ipairs(names) do
    if not is_set[name] then
      is_set[name] = true
      local text = texts[name] or pandoc.Blocks({})
      out:insert(raw_lines("\\begin{strapsorgnote}"))
      out:extend(starting_with({ raw("\\strapsorglabel{" .. numbers[name] .. "}") }, each_mark(text, latex_mark)))
      out:insert(raw_lines("\\end{strapsorgnote}"))
      out:extend(notes_at_foot(marks_in(text)))
    end
  end
  return out
end

local function with_latex_marks(block)
  if block.t ~= "Header" then return each_mark(pandoc.Blocks({ block }), latex_mark) end
  return each_mark(pandoc.Blocks({ block }), function(name, comma) return pandoc.Note(pandoc.Plain(latex_mark(name, comma))) end)
end

local function with_notes_set(blocks)
  local out, waiting = pandoc.Blocks({}), {}
  for at, block in ipairs(blocks) do
    local kind, following = block.t, blocks[at + 1]
    if kind == "Div" and block.classes:includes("notes") then
      local names = marks_in(block)
      block = each_mark(block, superscript)
      block.content:extend(without_code_blocks(plain_notes(names, superscript)))
      out:insert(block)
    elseif kind == "Div" or kind == "BlockQuote" then
      block.content = with_notes_set(block.content)
      out:insert(block)
    elseif kind == "BulletList" or kind == "OrderedList" then
      local items = {}
      for number, item in ipairs(block.content) do items[number] = with_notes_set(item) end
      block.content = items
      out:insert(block)
    else
      local names = marks_in(pandoc.Blocks({ block }))
      out:extend(with_latex_marks(block))
      local is_above = FORMAT:find("^beamer") and kind == "Header" and block.level < (PANDOC_WRITER_OPTIONS.slide_level or 1)
        and following and following.t == "Header"
      add_all(waiting, names)
      if not is_above then
        out:extend(notes_at_foot(waiting))
        waiting = {}
      end
    end
  end
  return out
end

local function with_room_before_headings(blocks)
  local out = pandoc.Blocks({})
  for _, block in ipairs(blocks) do
    local lines = block.t == "RawBlock" and block.text:match("^\\strapsorgroom{(%d+)}%s*$")
    local at, headings = #out, 0
    while lines and at > 0 do
      local before = out[at]
      if before.t == "Header" then
        headings = headings + 1
      elseif not (before.t == "RawBlock" and before.text:find("^\\strapsorgnumber")
        or before.t == "Para" and #before.content == 1 and before.content[1].t == "Span" and #before.content[1].content == 0) then
        break
      end
      at = at - 1
    end
    if headings > 0 then
      out:insert(at + 1, raw_lines(("\\strapsorgroom{%d}"):format(lines + 3 * headings)))
    else
      out:insert(block)
    end
  end
  return out
end

local function footnote_section(names, change)
  local out = plain_notes(names, change)
  if #out > 0 then out:insert(1, pandoc.Header(1, texts.title or "Footnotes", { class = "unnumbered" })) end
  return out
end

local ORDER = { "title", "subtitle", "author", "date" }

local function each_fact(meta, change)
  for _, name in ipairs(ORDER) do
    local value = meta[name]
    if value and name == "author" then
      meta[name] = { change(value[1]) }
    elseif value then
      meta[name] = change(value)
    end
  end
end

local function names_without_text_set()
  local out = {}
  for name in pairs(texts) do if name ~= "title" and not is_set[name] then out[#out + 1] = name end end
  table.sort(out, function(one, other) return tonumber(one) < tonumber(other) end)
  for _, name in ipairs(out) do
    if not numbers[name] then
      count = count + 1
      numbers[name] = count
    end
  end
  table.sort(out, function(one, other) return numbers[one] < numbers[other] end)
  return out
end

local function running_head(header)
  local content = each_mark(header.content, function() return {} end)
  content = content:walk({ Image = function() return {} end })
  content:insert(1, raw("\\strapsorghead{" .. header.level .. "}{"))
  content:insert(raw("}"))
  return pandoc.Plain(content)
end

local function for_latex(document)
  local blocks, before = pandoc.Blocks({}), pandoc.Blocks({})
  local is_first = not FORMAT:find("^beamer")
  for _, block in ipairs(with_room_before_headings(document.blocks)) do
    is_first = is_first and block.t ~= "Header"
    local list = is_first and block.t == "Div" and block.classes:includes("straps-org-abstract") and before or blocks
    list:insert(block)
    if block.t == "Header" and block.classes:includes("unnumbered") and not FORMAT:find("^beamer") then list:insert(running_head(block)) end
  end
  local at_title = {}
  each_fact(document.meta, function(content)
    number_notes(content, true)
    add_all(at_title, marks_in(content))
    return each_mark(content, latex_mark)
  end)
  number_notes(before, true)
  number_notes(blocks, true)
  local key = pandoc.utils.stringify(document.meta["straps-org-key"] or "")
  local set = notes_at_foot(at_title)
  if #set > 0 then
    set:insert(1, raw_lines("%straps-org-title " .. key))
    set:insert(raw_lines("%straps-org-title-end " .. key))
  end
  set:extend(with_notes_set(before))
  if #set > 0 then document.meta["include-before"] = pandoc.MetaBlocks(set) end
  document.blocks = with_notes_set(blocks)
  document.blocks:extend(footnote_section(names_without_text_set(), latex_mark))
end

local TITLE_HOLDS_NOTES = not FORMAT:find("^epub")

local function for_rst(document)
  local function mark(name) return pandoc.RawInline("rst", "\\ [" .. numbers[name] .. "]_") end
  each_fact(document.meta, function(content)
    number_notes(content, true)
    return each_mark(content, mark)
  end)
  number_notes(document.blocks, true)
  document.blocks = each_mark(document.blocks, mark)
  for _, name in ipairs(names_without_text_set()) do
    document.blocks:insert(pandoc.RawBlock("rst", ".. [" .. numbers[name] .. "]"))
    document.blocks:insert(pandoc.BlockQuote(each_mark(texts[name], mark)))
  end
end

local function for_others(document)
  local at_title = {}
  each_fact(document.meta, function(content)
    add_all(at_title, marks_in(content))
    if TITLE_HOLDS_NOTES then number_notes(content) end
    return content
  end)
  number_notes(document.blocks)
  local last_native = count
  for _, name in ipairs(at_title) do
    if not numbers[name] then
      count = count + 1
      numbers[name] = count
    end
  end
  for at = 1, last_native do
    for name, number in pairs(numbers) do if number == at and texts[name] then number_notes(texts[name], true) end end
  end
  local function outside_note(text) return TITLE_HOLDS_NOTES and pandoc.Superscript(text) or pandoc.RawInline("html", "<sup>" .. text .. "</sup>") end
  local function change(name, comma)
    if numbers[name] > last_native or is_set[name] then return outside_note(comma .. numbers[name]) end
    is_set[name] = true
    local note = pandoc.Note(each_mark(texts[name] or pandoc.Blocks({}), superscript))
    return comma == "," and { outside_note(","), note } or note
  end
  each_fact(document.meta, function(content) return each_mark(content, change) end)
  document.blocks = each_mark(document.blocks, change)
  document.blocks:extend(footnote_section(names_without_text_set(), superscript))
end

local function with_facts(document)
  while document.blocks[1] and document.blocks[1].t == "Header" do
    local name = document.blocks[1].identifier:match("^straps%-org%-(%l+)$")
    if name == "end" then
      document.blocks:remove(1)
      break
    end
    if not NAMES[name] then break end
    local content = document.blocks:remove(1).content
    document.meta[name] = name == "lang" and pandoc.utils.stringify(content) or name == "author" and { pandoc.MetaInlines(content) }
      or pandoc.MetaInlines(content)
  end
  document.blocks = document.blocks:filter(function(block)
    if block.t ~= "Div" or not block.classes:includes("straps-org-note") then return true end
    local name = block.attributes.value
    texts[name] = name == "title" and pandoc.utils.stringify(block.content) or block.content
    return false
  end)
  local change = IS_LATEX and for_latex or FORMAT:find("^rst") and for_rst or for_others
  change(document)
  return document
end

local PLAIN = { Str = true, Space = true, SoftBreak = true, LineBreak = true }

local function apart(mark)
  local out, held = pandoc.Inlines({}), pandoc.Inlines({})
  local function close()
    local after = pandoc.Inlines({})
    while #held > 0 and held[#held].t ~= "Str" do after:insert(1, held:remove()) end
    while #held > 0 and held[1].t ~= "Str" do out:insert(held:remove(1)) end
    if #held > 0 then out:insert(pandoc[mark.t](held)) end
    out:extend(after)
    held = pandoc.Inlines({})
  end
  for _, part in ipairs(mark.content) do
    if PLAIN[part.t] then
      held:insert(part)
    else
      close()
      out:insert(part)
    end
  end
  close()
  return out
end

local MARKS_APART = {}
for _, name in ipairs({ "Strong", "Emph", "Strikeout", "Superscript", "Subscript", "Underline" }) do MARKS_APART[name] = apart end

local COUNTS_TABLES = IS_LATEX
  and not pandoc.write(pandoc.read("a | b\n--|--\nc | d\n", "markdown"), "latex"):find("\\def\\LTcaptype{none}", 1, true)
local NOT_COUNTED = "{\\def\\LTcaptype{none}\\ifcsname c@none\\endcsname\\else\\newcounter{none}\\fi"

local function without_count(made) return { raw_lines(NOT_COUNTED), made, raw_lines("}") } end

local SLIDE_LEVEL = FORMAT:find("^beamer") and PANDOC_WRITER_OPTIONS.slide_level or 1

local function holds_heading(part)
  local found = false
  part:walk({ Header = function() found = true end })
  return found
end

local function with_places_above(document)
  local out, key = pandoc.Blocks({}), pandoc.utils.stringify(document.meta["straps-org-key"] or "")
  for _, block in ipairs(document.blocks) do
    if block.t == "Header" and block.level < SLIDE_LEVEL and block.identifier ~= "" then
      local before = out[#out]
      local has_notes = before and before.t == "Div" and before.classes:includes("notes") and not holds_heading(before)
      local content = has_notes and before.content or pandoc.Blocks({})
      local keeps_slide = before and before.t == "HorizontalRule" and "+" or ""
      content:insert(raw_lines("\\strapsorgabove[" .. key .. keeps_slide .. "]{" .. block.identifier .. "}"))
      out[has_notes and #out or #out + 1] = pandoc.Div(content, { class = "notes" })
    end
    out:insert(block)
  end
  document.blocks = out
  return document
end

return { { Span = marked, Code = formula, Table = without_empty_head }, { Blocks = with_parts }, { Pandoc = with_facts },
  FORMAT:find("^rst") and MARKS_APART or COUNTS_TABLES and { Table = without_count } or {},
  { Pandoc = with_places_above } }
