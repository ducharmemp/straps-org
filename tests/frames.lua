local T = ...
local frames = require("straps-org.frames")
local cinch = require("straps-org.cinch")
local strap = require("straps-org.strap")

local FIGURE = { { "⟦", "F" }, { "•", "F" }, { "╸", "F" }, { "•", "F" }, { "⟧", "F" }, { "▤", "F" } }

local function text_of(cells) return table.concat(vim.tbl_map(function(cell) return cell[1] end, cells)) end

local function made(width, marks, figure)
  local places = {}
  strap.band("You", "━", 0, width, width, marks, figure, places)
  return places.strap
end

T.test("a band writes down its cells, its stitches and its figure", function()
  local places = {}
  local chunks = strap.band("Cinch", "═", 0, 30, 30, { "done", "open", "done" }, FIGURE, places)
  T.eq(text_of(chunks), text_of(places.strap.cells))
  T.eq({ 30, 3 }, { places.strap.width, #places.strap.marks })
  T.eq("╪∘╪", table.concat(vim.tbl_map(function(at) return places.strap.cells[at + 1][1] end, places.strap.marks)))
  local figure = places.strap.figure
  T.eq("⟦•╸•⟧▤", text_of(vim.list_slice(places.strap.cells, figure.at + 1, figure.at + figure.width)))
end)

T.test("every frame is as wide as its part, and the last one is the drawing", function()
  for width = 1, 200 do
    for _, figure in ipairs({ false, FIGURE }) do
      if not figure or width >= 10 then
        local part = made(width, { "done", "open" }, figure or nil)
        for _, name in ipairs({ "done", "again", "closed", "failed", "assigned", "sewn" }) do
          for step = 0, 20 do
            local cells = frames.strap(name, part, step / 20)
            T.eq(width, #cells)
            T.eq(width, vim.fn.strdisplaywidth(text_of(cells)))
            for _, cell in ipairs(cells) do T.eq("string", type(cell[2])) end
          end
          T.eq(part.cells, frames.strap(name, part, 1))
        end
      end
    end
  end
end)

T.test("a frame leaves the drawn cells as they are", function()
  local part = made(40, { "done", "done" }, FIGURE)
  local before = vim.deepcopy(part)
  for _, name in ipairs({ "done", "again", "closed", "failed", "assigned" }) do
    for step = 0, 10 do frames.strap(name, part, step / 10) end
  end
  frames.figure(part, true)
  T.eq(before, part)
end)

T.test("the strap is pulled tight and Cinch cheers", function()
  local part = made(41, {}, nil)
  T.eq(true, text_of(frames.strap("done", part, 0)):find("⟦═ +═⟧") ~= nil)
  T.eq(("━"):rep(18) .. "⟦═══⟧" .. ("━"):rep(18), text_of(frames.strap("done", part, 0.49)))
  for index = 0, 50 do
    local cheering = made(20 + math.floor(index / 2), {}, vim.list_slice(FIGURE, 1, 5 + index % 2))
    T.eq(true, text_of(frames.strap("done", cheering, 0.7)):find("⟦^╹^⟧", 1, true) ~= nil)
    for step = 0, 9 do
      local shown = text_of(frames.strap("done", cheering, step / 20))
      T.eq({ 2, 2 }, { select(2, shown:gsub("⟦", "")), select(2, shown:gsub("⟧", "")) })
    end
  end
end)

T.test("the stitches light up one after the other", function()
  local part = made(40, { "done", "done", "done" }, nil)
  local function lit(at)
    return #vim.tbl_filter(function(cell) return cell[2] == "StrapsOrgTitle" end, frames.strap("closed", part, at))
  end
  T.eq({ 0, 1, 2, 3 }, { lit(0), lit(0.25), lit(0.45), lit(0.7) })
end)

T.test("Cinch walks to their place", function()
  local part = made(40, {}, FIGURE)
  local last = 40
  for step = 0, 9 do
    local at = vim.fn.stridx(text_of(frames.strap("assigned", part, step / 10)), "⟦•╸•⟧▤")
    T.eq(true, at >= 0)
    local column = vim.fn.strchars(text_of(frames.strap("assigned", part, step / 10)):sub(1, at))
    T.eq(true, column <= last)
    last = column
  end
  T.eq(part.figure.at, last)
end)

T.test("a failure parts the strap and mends it", function()
  local part = made(40, {}, FIGURE)
  T.eq(true, text_of(frames.strap("failed", part, 0.2)):find("⟧!  ", 1, true) ~= nil)
  T.eq(true, text_of(frames.strap("failed", part, 0.8)):find("⟧!╳", 1, true) ~= nil)
end)

T.test("each working pose has a second one of the same width", function()
  for _, work in ipairs({ "read", "net", "edit", "delete", "exec", "lua", "define", "spawn", "agent_tool", "none" }) do
    local cells = cinch.figure({ phase = "running", work = work, children = 2 }, "running", 40)
    local first = text_of(cells)
    local second = cinch.second(first)
    T.eq(true, second ~= nil and second ~= first)
    T.eq(vim.fn.strdisplaywidth(first), vim.fn.strdisplaywidth(second))
    T.eq(first:match("%(•%).*"), second:match("%(•%).*"))
  end
  T.eq(nil, cinch.second("⟦°╹°⟧!"))
end)

T.test("a sign keeps its character at level 1", function()
  T.eq("⟦", frames.sign("done", { cells = { { "⟦", "A" } } }, 0.1)[1][1])
  T.eq("◌", frames.sign("done", { cells = { { "╪", "A" } } }, 0.1)[1][1])
  T.eq({ { "╪", "A" } }, frames.sign("done", { cells = { { "╪", "A" } } }, 1))
end)

T.test("Cinch sews the torn strap with a needle, then cheers", function()
  for _, figure in ipairs({ FIGURE, false }) do
    local part = made(40, {}, figure or nil)
    local shown = {}
    for step = 0, 20 do shown[step] = text_of(frames.strap("sewn", part, step / 20)) end
    T.eq({ true, false }, { shown[0]:find("╳", 1, true) ~= nil, shown[0]:find("╫", 1, true) ~= nil })
    local needles = table.concat(vim.list_slice(shown, 1, 11))
    T.eq({ true, true, true }, { needles:find("╱╳", 1, true) ~= nil, needles:find("╳╲", 1, true) ~= nil, needles:find("⟦•╸•⟧", 1, true) ~= nil })
    T.eq({ false, true, true }, { shown[15]:find("╳", 1, true) ~= nil, shown[15]:find("╫", 1, true) ~= nil, shown[15]:find("⟦^╹^⟧", 1, true) ~= nil })
  end
  local short = made(9, {}, FIGURE)
  T.eq({ true, false }, { text_of(frames.strap("sewn", short, 0.3)):find("⟦•╸•⟧", 1, true) ~= nil,
    text_of(frames.strap("sewn", short, 0.3)):find("⟦^╹^⟧", 1, true) ~= nil })
  local sign = { cells = { { "╫", "G" } } }
  local seen = {}
  for step = 0, 6 do seen[step + 1] = frames.sign("sewn", sign, (step + 0.5) / 7)[1][1] end
  T.eq("╳╱╳╲╫╫╫", table.concat(seen))
end)

local hole = require("straps-org.hole")

T.test("the hole begins with the text, swallows all of it and keeps its size", function()
  for height = 1, 8 do
    for _, width in ipairs({ 20, 21, 80, 200 }) do
      local rows = {}
      for row = 1, height do
        rows[row] = {}
        for col = 1, width do rows[row][col] = ({ "a", " ", "漢", "", "─" })[(col - 1) % 5 + 1] end
        if width % 5 == 3 then rows[row][width] = " " end
      end
      local bodies = hole.bodies(rows, width)
      local before = {}
      for step = 0, 40 do
        local cells = hole.frame(bodies, width, height, step / 40)
        T.eq(height, #cells)
        local left = 0
        for row, line in ipairs(cells) do
          T.eq({ width, width }, { #line, vim.fn.strdisplaywidth(text_of(line)) })
          for _, cell in ipairs(line) do left = left + (vim.tbl_contains({ "a", "─", "漢", "·" }, cell[1]) and 1 or 0) end
          if step == 0 then T.eq(table.concat(rows[row]), text_of(line)) end
        end
        before[step] = left
      end
      T.eq({ true, 0 }, { before[0] > before[24], before[36] })
      T.eq(true, text_of(hole.frame(bodies, width, height, 0.9)[math.ceil(height / 2)]):find("⟦═══⟧", 1, true) ~= nil)
    end
  end
end)
