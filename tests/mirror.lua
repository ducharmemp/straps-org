local T = ...
local draw, mirror, view = require("straps-org.draw"), require("straps-org.mirror"), require("straps-org.view")
local api = vim.api

local function fresh(text)
  vim.cmd("silent! only | enew!")
  api.nvim_buf_set_lines(0, 0, -1, false, vim.split(text, "\n"))
  view.attach(0)
  return api.nvim_get_current_buf()
end

local function same(buf, note)
  T.eq({ note, api.nvim_buf_get_lines(buf, 0, -1, false) }, { note, mirror.lines(buf) })
end

for _, folds in ipairs({ "expr", "manual" }) do T.test("the copy follows every kind of change with folds " .. folds, function()
  math.randomseed(7)
  local buf = fresh("* a\nb\nc\n* d\ne")
  vim.wo.foldmethod = folds
  local commands = { "normal! dd", "normal! yyp", "normal! J", "normal! x", "normal! ggVGp", "undo", "redo", "silent! 2,3move 0", "silent! %s/a/bb/g",
    "silent! g/b/normal! yyP", "silent! 1,2d", "normal! Onew", "normal! >>", "silent! sort", "%d", "undo", "undo", "normal! ggyG", "normal! P" }
  for step = 1, 600 do
    api.nvim_win_set_cursor(0, { math.random(api.nvim_buf_line_count(buf)), 0 })
    local command = commands[math.random(#commands)]
    vim.cmd("silent! " .. command)
    if api.nvim_buf_line_count(buf) > 200 then vim.cmd("silent! 20,$d") end
    if math.random(3) == 1 then vim.cmd("redraw") end
    if math.random(3) == 1 then
      same(buf, step .. " " .. command)
      T.eq({ step, api.nvim_buf_get_lines(buf, 0, -1, false) }, { step, draw.parsed(buf).outline.lines })
    end
  end
  same(buf, "end")
end) end

T.test("lines handed out before a change stay as they were", function()
  local buf = fresh("a\nb\nc")
  vim.wo.foldmethod = "manual"
  local before = mirror.lines(buf)
  api.nvim_buf_set_lines(buf, 1, 2, false, { "x", "y" })
  T.eq({ { "a", "b", "c" }, { "a", "x", "y", "c" } }, { before, mirror.lines(buf) })
end)

T.test("a copy read before the report of a change is not changed twice", function()
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "b", "c" })
  mirror.track(buf)
  mirror.lines(buf)
  api.nvim_buf_set_lines(buf, 1, 2, false, { "x", "y" })
  T.eq(true, mirror.pending(buf))
  mirror.lines(buf)
  mirror.change(buf, api.nvim_buf_get_changedtick(buf), 1, 2, 3)
  T.eq({ "a", "x", "y", "c" }, mirror.lines(buf))
  api.nvim_buf_set_lines(buf, 0, 1, false, { "early" })
  T.eq("early", mirror.lines(buf)[1])
  api.nvim_buf_set_lines(buf, 0, 1, false, { "later" })
  mirror.change(buf, 0, 0, 1, 1)
  T.eq("later", mirror.lines(buf)[1])
  api.nvim_buf_set_lines(buf, 0, 1, false, { "z" })
  mirror.change(buf, mirror.pending(buf) and 0 or -1, 0, 1, 1)
  T.eq({ "z", "x", "y", "c" }, mirror.lines(buf))
  mirror.forget(buf)
end)

T.test("a file read again from disk replaces the copy", function()
  local name = vim.fn.tempname() .. ".org"
  vim.fn.writefile({ "* a", "b" }, name)
  vim.cmd("silent edit " .. name)
  view.attach(0)
  local buf = api.nvim_get_current_buf()
  mirror.lines(buf)
  vim.fn.writefile({ "* c", "d" }, name)
  vim.cmd("silent edit!")
  same(buf, "edit!")
  api.nvim_buf_set_lines(buf, 0, 1, false, { "* e" })
  same(buf, "after")
  T.eq("* e", mirror.lines(buf)[1])
end)
