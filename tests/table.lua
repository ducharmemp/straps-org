local T = ...
local grid, tables = require("straps-org.grid"), require("straps-org.table")

local function lines(text) return vim.split(vim.trim(text), "\n") end
local function change(text, body)
  local model = tables.read(lines(text))
  local result = body(model)
  return table.concat(tables.write(model), "\n"), result
end
local function drawn(text, width, selected)
  local layout = grid.lay(lines(text), width)
  if not layout then return nil end
  local out = {}
  local function add(chunks) out[#out + 1] = table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks)) end
  add(grid.top(layout))
  for index in ipairs(layout.model.rows) do for _, line in ipairs(grid.row(layout, index, selected)) do add(line) end end
  add(grid.bottom(layout))
  return table.concat(out, "\n"), layout
end

T.test("writing a table aligns it", function()
  T.eq("| a   |  n |\n|-----+----|\n| bcd | 10 |\n| é   |  2 |", (change("|a|n|\n|-\n|bcd|10\n| é | 2 |", function() end)))
  T.eq("  | x |\n  #+TBLFM: $1=2", table.concat(tables.write(tables.read({ "  |x|", "  #+TBLFM: $1=2" })), "\n"))
  T.eq("| <r> |\n|   a |", (change("|<r>|\n|a|", function() end)))
  T.eq("| <c> |\n|  a  |", (change("|<c>|\n|a|", function() end)))
  T.eq("| <l> |\n| 1   |", (change("|<l>|\n|1|", function() end)))
  T.eq("|   |", (change("|", function() end)))
end)

T.test("cells know their columns", function()
  local cells = tables.read({ " | ab |  | c" }).rows[1].cells
  T.eq({ { "ab", 3, 5 }, { "", 8, 8 }, { "c", 11, 12 } }, vim.tbl_map(function(cell) return { cell.text, cell.first, cell.last } end, cells))
end)

T.test("a cell with a bar is written as an entity", function()
  local text = change("| a | b |", function(model) tables.set(model, 1, 2, " x | y\nz ") end)
  T.eq("| a | x \\vert{} y z |", text)
  T.eq("x | y z", tables.shown("x \\vert{} y z"))
  T.eq("\\vertical", tables.shown("\\vertical"))
  T.eq("| a |   | c |\n| 1 | 2 | 3 |", (change("| a |\n| 1 | 2 | 3 |", function(model) tables.set(model, 1, 3, "c") end)))
end)

T.test("rows and columns are added, moved and deleted", function()
  local text = "| a | b |\n|---+---|\n| c | d |"
  T.eq("| a | b |\n|---+---|\n|   |   |\n| c | d |", (change(text, function(model) tables.insert_row(model, 3) end)))
  T.eq("| a | b |\n|---+---|", (change(text, function(model) tables.delete_row(model, 3) end)))
  T.eq("|---+---|\n| a | b |\n| c | d |", (change(text, function(model) tables.move_row(model, 1, 1) end)))
  T.eq("| a |   | b |\n|---+---+---|\n| c |   | d |", (change(text, function(model) tables.insert_column(model, 2) end)))
  T.eq("| b |\n|---|\n| d |", (change(text, function(model) tables.delete_column(model, 1) end)))
  T.eq("| b | a |\n|---+---|\n| d | c |", (change(text, function(model) tables.move_column(model, 1, 1) end)))
  T.eq({ text, false }, { change(text, function(model) return tables.move_column(model, 1, -1) end) })
  T.eq({ text, false }, { change(text, function(model) return tables.move_row(model, 3, 1) end) })
  T.eq({ "| a |", false }, { change("| a |", function(model) return tables.delete_column(model, 1) end) })
end)

T.test("sorting stays between two rules", function()
  local text = "| z |\n|---|\n| b10 |\n| 9 |\n| 10 |\n| a |\n|---|\n| 0 |"
  T.eq("|   z |\n|-----|\n|   9 |\n|  10 |\n|   a |\n| b10 |\n|-----|\n|   0 |", (change(text, function(model) tables.sort(model, 4, 1) end)))
  T.eq("|   z |\n|-----|\n| b10 |\n|   a |\n|  10 |\n|   9 |\n|-----|\n|   0 |", (change(text, function(model) tables.sort(model, 4, 1, true) end)))
  local same = "| x | 1 |\n| y | 1 |\n| z | 1 |"
  T.eq(same, (change(same, function(model) tables.sort(model, 1, 2) end)))
  T.eq(same, (change(same, function(model) tables.sort(model, 1, 2, true) end)))
  T.eq("| 0:50 |\n| 1:10 |", (change("| 1:10 |\n| 0:50 |", function(model) tables.sort(model, 1, 1) end)))
  T.eq(false, select(2, change(text, function(model) return tables.sort(model, 2, 1) end)))
end)

T.test("text becomes a table", function()
  T.eq({ "| a | b, c | \" |", "| 1 |      |   |" }, tables.from_text({ 'a,"b, c",""""', "1" }))
  T.eq({ "| a |   | c |" }, tables.from_text({ "a\t\tc" }))
  T.eq({ "| Hello, world | two |", "| foo          | bar |" }, tables.from_text({ "Hello, world   two", "foo   bar" }))
  T.eq({ "| one two | three |" }, tables.from_text({ "one two   three" }))
  T.eq({ '| "a | b |' }, tables.from_text({ '"a   b' }))
  T.eq({ "| a \\vert{} b |" }, tables.from_text({ "a | b" }))
  T.eq({ "|   |   |", "|---+---|", "|   |   |" }, tables.new(2, 2))
end)

T.test("numbers, times and words sort apart", function()
  local function sorted(...)
    local model = tables.read(vim.tbl_map(function(text) return "| " .. text .. " |" end, { ... }))
    tables.sort(model, 1, 1)
    return table.concat(vim.tbl_map(function(row) return row.cells[1].text end, model.rows), " ")
  end
  T.eq("0 1 2 3 4 5 inf nan nan", sorted("3", "nan", "1", "inf", "2", "0", "5", "nan", "4"))
  T.eq("-1:30 0:00:30 1:30:00 9:00 10:00:00", sorted("10:00:00", "1:30:00", "9:00", "-1:30", "0:00:30"))
  T.eq("-2.5 .5 +1 1e2 1,000 0x10", sorted("0x10", "1,000", "1e2", "+1", ".5", "-2.5"))
end)

T.test("separators are told apart", function()
  T.eq({ "| 1,5 | 2,5 |", "| 3,1 | 4,2 |" }, tables.from_text({ "1,5;2,5", "3,1;4,2" }))
  T.eq({ "| a | b, c |" }, tables.from_text({ 'a, "b, c"' }))
  T.eq({ "| a; b | c |", "| d    | e |" }, tables.from_text({ "a; b,c", "d,e" }))
  T.eq({ "| a   | b |", "| ccc | d |" }, tables.from_text({ "| a | b |", "|ccc|d|" }))
end)

T.test("characters of several code points stay whole", function()
  T.eq("┌────┐\n│ é  │\n│ 👍🏽 │\n└────┘", (drawn("| é |\n| 👍🏽 |", 40)))
end)

T.test("text with an open quote is kept", function()
  T.eq({ '| "a | b |' }, tables.from_text({ '"a,b' }))
end)

T.test("a drawn table fits the window", function()
  T.eq("┌───┬────┐\n│ a │  n │\n├───┼────┤\n│ b │ 10 │\n└───┴────┘", (drawn("| a | n |\n|-\n| b | 10 |", 40)))
  local text, layout = drawn("| word another | x |", 14)
  T.eq("┌─────────┬───┐\n│ word    │ x │\n│ another │   │\n└─────────┴───┘", (drawn("| word another | x |", 15)))
  T.eq(true, layout.width <= 14)
  T.eq(true, vim.iter(vim.gsplit(text, "\n")):all(function(line) return vim.fn.strdisplaywidth(line) == layout.width end))
  T.eq(nil, (drawn("| a | b | c |", 12)))
  T.eq("┌────┐\n│ 漢 │\n│ 字 │\n└────┘", (drawn("| 漢字 |", 6)))
end)

T.test("markup in a cell is drawn without its marks", function()
  T.eq("┌───────────┐\n│ bold x|y² │\n└───────────┘", (drawn("| *bold* x\\vert{}y^2 |", 40)))
  local layout = grid.lay({ "| *b* |" }, 40)
  T.eq({ "b", { "StrapsOrgBold", "Visual" } }, grid.row(layout, 1, 1)[1][3])
end)

T.test("positions in a drawn table", function()
  local layout = grid.lay({ "| abc | d |", "|-----+---|" }, 40)
  T.eq({ 2, 8 }, { grid.column_start(layout, 1), grid.column_start(layout, 2) })
  T.eq({ 1, 1, 2, 2 }, vim.tbl_map(function(x) return grid.column_at(layout, x) end, { 0, 6, 7, 30 }))
  T.eq({ 1, 1, 2, 2 }, vim.tbl_map(function(col) return grid.cell_at(layout, 1, col) end, { 0, 6, 7, 20 }))
  T.eq(1, grid.cell_at(layout, 2, 8))
end)

T.test("header rows end at the first rule with rows below it", function()
  T.eq({ 1, 0, 0, 2 }, vim.tbl_map(function(text) return tables.header_rows(tables.read(lines(text))) end,
    { "|a|\n|-\n|b|", "|a|\n|b|", "|a|\n|-", "|a|\n|b|\n|-\n|c|" }))
end)
