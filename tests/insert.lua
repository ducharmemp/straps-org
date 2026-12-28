local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T, 100, 40)
local child, test = H.child, H.test

local function open(text, line, col)
  H.begin({ ["a.org"] = text })
  H.edit("a.org", line, col)
end

test("dates are written, changed and switched", function()
  open("* A\nmeet  soon", 2, 4)
  child.keys(",i.2026-03-04 10:00<CR>")
  H.settle()
  T.eq("meet <2026-03-04 Wed 10:00> soon", child.lines()[2])
  child.keys(",i~")
  T.eq("meet [2026-03-04 Wed 10:00] soon", child.lines()[2])
  child.keys(",i.<C-u>2026-03-05<CR>")
  H.settle()
  T.eq("meet [2026-03-05 Thu 10:00] soon", child.lines()[2])
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { '* A', '' })")
  child.at(2)
  child.lua("require('straps-org.actions').run('insert_inactive_date', '2026-01-02')")
  T.eq("[2026-01-02 Fri]", child.lines()[2])
  child.at(1, 2)
  child.keys(",i~")
  T.eq({ "Org: there is no date here" }, child.notices())
end)

test("a line becomes a heading and back", function()
  open("* A\n- [ ] do it\n- [X] did it\nplain\n| t |\n* B\n:PROPERTIES:\n:X: 1\n:END:", 2)
  for line = 2, 4 do
    child.at(line)
    child.keys(",*")
  end
  T.eq({ "** TODO do it", "*** DONE did it", "**** plain" }, vim.list_slice(child.lines(), 2, 4))
  child.keys(",*")
  T.eq("plain", child.lines()[4])
  for _, line in ipairs({ 1, 5, 6 }) do
    child.at(line)
    child.keys(",*")
  end
  T.eq({ "* A", "| t |", "* B" }, { child.lines()[1], child.lines()[5], child.lines()[6] })
  T.eq(3, #child.notices())
end)

test("text objects for headings", function()
  local text = "* A\none\n\n** B\ntwo\n*** C\nthree\n* D"
  for keys, expected in pairs({ dih = "* A\none\n\n** B\n*** C\nthree\n* D", dah = "* A\none\n\n*** C\nthree\n* D", dir = "* A\none\n\n** B\n* D", dar = "* A\none\n\n* D",
    d2ar = "* D", vihd = "* A\none\n\n** B\n*** C\nthree\n* D" }) do
    open(text, 5)
    child.keys(keys)
    T.eq({ keys, expected }, { keys, child.text() })
  end
end)

test("the file says how it starts", function()
  local text = "* A\none\n** B\ntwo\n*** C\nthree\n* D\nfour"
  local function closed() return child.lua("local out = {} for line = 1, vim.fn.line('$') do out[#out + 1] = vim.fn.foldclosed(line) end return out") end
  local no = -1
  for word, expected in pairs({ overview = { 1, 1, 1, 1, 1, 1, 7, 7, 7 }, show2levels = { no, no, 3, 3, 3, 3, no, no }, content = { no, no, no, no, 5, 5, 7, 7 }, showall = { no, no, no, no, no, no, no, no } }) do
    open(text .. "\n#+startup: " .. word)
    H.settle(80)
    local got = closed()
    T.eq({ word, expected }, { word, vim.list_slice(got, 1, #expected) })
  end
  open("* A\n:PROPERTIES:\n:VISIBILITY: folded\n:END:\none\n* B\ntwo")
  H.settle(80)
  T.eq({ 1, 1, 1, 1, 1, no, no }, closed())
end)

test("text objects are the same in a closed fold, and give up without a range", function()
  local text = "* A\none\n** B\ntwo\n* D"
  for keys, expected in pairs({ dih = "* A\n** B\ntwo\n* D", dah = "** B\ntwo\n* D", dir = "* A\n* D", dar = "* D", vihd = "* A\n** B\ntwo\n* D" }) do
    open(text, 1)
    child.keys("zc" .. keys)
    T.eq({ keys, expected }, { keys, child.text() })
  end
  open("before\n* D", 1)
  for line = 1, 2 do
    child.at(line)
    child.keys("cihzz<Esc>")
  end
  T.eq({ "before\n* D", "n" }, { child.text(), child.lua("return vim.fn.mode()") })
end)

test("a line keeps its words when it becomes a heading or text", function()
  for before, after in pairs({ ["* A\nYes. I agree"] = "** Yes. I agree", ["* A\n1. one"] = "** one", ["* A\n- b\n  more"] = "** more" }) do
    open(before, #vim.split(before, "\n"))
    child.keys(",*")
    T.eq(after, child.lines()[#child.lines()])
  end
  open("* TODO [#A] buy milk :shop:", 1)
  child.keys(",*")
  T.eq("TODO [#A] buy milk :shop:", child.text())
  for _, text in ipairs({ "* A\n- x\n  #+begin_src sh\n  echo\n  #+end_src", "* A\n- x\n  | a |\n  | b |", "* A\n* B\nCLOCK: [2026-01-01 Thu 10:00]" }) do
    open(text, text:find("* B", 1, true) and 2 or 4)
    child.keys(",*")
    T.eq({ text, 1 }, { child.text(), #child.notices() })
  end
end)

test("a date in a heading stays inside the title", function()
  local function put(text, col)
    open(text, 1, col)
    child.lua("require('straps-org.actions').run('insert_date', '2026-03-04')")
    return child.text()
  end
  T.eq("** <2026-03-04 Wed> B", put("** B", 0))
  T.eq("* TODO <2026-03-04 Wed> A", put("* TODO A", 0))
  T.eq("* A <2026-03-04 Wed> :t:", put("* A :t:", 6))
  T.eq("é <2026-03-04 Wed> b", put("é b", 0):gsub("  ", " "))
end)

test("a jump into a folded file shows the line", function()
  H.begin({ ["a.org"] = "[[file:b.org::*Deep]]", ["b.org"] = "#+startup: overview\n* A\n** Deep\ntext\n* B\nmore" })
  H.edit("a.org", 1)
  child.lua("vim.api.nvim_create_autocmd('BufReadPost', { pattern = '*.org', callback = function() vim.bo.filetype = 'org' require('straps-org.view').attach(0) end })")
  child.keys("gx")
  H.settle(80)
  T.eq({ 3, 3, 5 }, child.lua("return { vim.fn.line('.'), vim.fn.foldclosed(3), vim.fn.foldclosed(5) }"))
end)
