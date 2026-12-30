local T = ...
local config, parse, source = require("straps-org.config"), require("straps-org.parse"), require("straps-org.source")
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T)
local child, test = H.child, H.test

local function read(text)
  local lines = vim.split(text, "\n", { plain = true })
  local settings = config.for_lines(lines)
  return parse.outline(lines, settings), settings
end

local function blocks(text)
  local outline, settings = read(text)
  return source.blocks(outline, settings)
end

local function targets(text, wanted)
  local outline, settings = read(text)
  local ok, out, notes = pcall(source.targets, outline, settings, "/x/notes.org", wanted)
  if not ok then return out.message end
  local files = {}
  for _, file in ipairs(out) do if file.problem then return file.problem end end
  for _, file in ipairs(out) do files[file.path] = table.concat(file.lines, "\n") end
  return files, notes, out
end

T.test("header arguments are read with quotes and brackets", function()
  T.eq({ tangle = "a b.lua", mkdirp = "yes", results = "output silent" }, source.arguments(' -n :tangle "a b.lua" :mkdirp yes :results output silent'))
  T.eq({ var = { "x=(list 1 :a 2)", 'y="p :q"' }, noweb = "" }, source.arguments(':var x=(list 1 :a 2) :var y="p :q" :noweb'))
  T.eq({}, source.arguments("a:b c"))
end)

T.test("header arguments come from the file, the headings and the block", function()
  local found = blocks([[
#+PROPERTY: header-args :tangle a :eval no
#+PROPERTY: header-args:lua :tangle b
* A
:PROPERTIES:
:header-args: :mkdirp yes
:header-args:lua+: :padline no
:END:
#+HEADER: :noweb yes
#+NAME: one
#+begin_src lua -n :shebang #!/bin/lua
x
#+end_src
#+begin_src c
y
#+end_src
** B
:PROPERTIES:
:header-args:lua: :tangle c
:END:
#+begin_src lua
z
#+end_src
* COMMENT C
#+begin_src lua
no
#+end_src]])
  T.eq({ false, false, false, true }, vim.tbl_map(function(each) return each.resting end, found))
  T.eq({ tangle = "b", mkdirp = "yes", padline = "no", noweb = "yes", shebang = "#!/bin/lua" }, found[1].headers)
  T.eq({ "one", "lua", " -n " }, { found[1].name, found[1].language, found[1].switches })
  T.eq({ tangle = "no", mkdirp = "yes", noweb = "no" }, found[2].headers)
  T.eq({ tangle = "c", mkdirp = "yes", noweb = "no" }, found[3].headers)
end)

T.test("the body loses its indentation and its commas", function()
  local found = blocks("#+begin_src c\n    a\n\n      ,* b\n    ,,#+c\n#+end_src\n#+begin_src c -i\n  a\n#+end_src")
  T.eq({ "a", "", "  * b", ",#+c" }, found[1].lines)
  T.eq({ "  a" }, found[2].lines)
end)

T.test("blocks go to their files", function()
  local files, _, list = targets("#+begin_src python :tangle yes\na\n#+end_src\n#+begin_src python :tangle yes\nb\n#+end_src\n"
    .. "#+begin_src sh :tangle sub/run.sh :shebang #!/bin/sh :mkdirp yes\nc\n#+end_src\n#+begin_src sh :tangle sub/run.sh :padline no\nd\n#+end_src\n"
    .. "#+begin_src c\nno\n#+end_src\n#+begin_src conf :tangle /etc/x :tangle-mode (identity #o600)\ne\n#+end_src")
  T.eq({ ["/x/notes.py"] = "a\n\nb", ["/x/sub/run.sh"] = "#!/bin/sh\nc\nd", ["/etc/x"] = "e" }, files)
  T.eq({ tonumber("755", 8), tonumber("600", 8), true }, { list[2].mode, list[3].mode, list[2].makes_folder })
  T.eq({ ":comments", ":var" }, select(2, targets("#+begin_src c :tangle yes :comments link :var x=1\na\n#+end_src")))
  T.eq(":tangle-mode rwx is not a mode such as o755", targets("#+begin_src c :tangle yes :tangle-mode rwx\na\n#+end_src"))
end)

T.test("names in angle brackets are filled in", function()
  local rest = "\n#+NAME: a\n#+begin_src c\none\n\ntwo\n#+end_src\n#+begin_src c :noweb-ref many\nm1\n#+end_src\n#+begin_src c :noweb-ref many\nm2\n#+end_src\n"
    .. "#+NAME: deep\n#+begin_src c :noweb yes\n<<a>>;\n#+end_src\n#+NAME: loop\n#+begin_src c :noweb yes\n<<loop>>\n#+end_src\n"
    .. "#+begin_src c :noweb-ref joined :noweb-sep \", \"\nj1\n#+end_src\n#+begin_src c :noweb-ref joined :noweb-sep \", \"\nj2\n#+end_src"
  local function made(line, mode)
    local files = targets("#+begin_src c :tangle o.c :noweb " .. (mode or "yes") .. "\n" .. line .. "\n#+end_src" .. rest)
    return type(files) == "table" and files["/x/o.c"] or files
  end
  T.eq("// one\n\n// two end", made("// <<a>> end"))
  T.eq("m1\nm2", made("<<many>>"))
  T.eq("one\n\ntwo;", made("<<deep>>"))
  T.eq("f(j1, j2)", made("f(<<joined>>)"))
  T.eq("1 << 2 >> 3", made("1 << 2 >> 3"))
  T.eq("<<a>>", made("<<a>>", "no"))
  T.eq("x", made("x <<a>>", "strip-tangle"))
  T.eq("the noweb references of loop form a loop", made("<<loop>>"))
  T.eq("there is no block with the name zed", made("<<zed>>"))
end)

T.test("references that multiply are stopped", function()
  local text = "#+NAME: n0\n#+begin_src c\nx\n#+end_src\n"
  for level = 1, 30 do
    text = text .. ("#+NAME: n%d\n#+begin_src c :noweb yes%s\n<<n%d>>\n<<n%d>>\n#+end_src\n"):format(level, level == 30 and " :tangle o" or "", level - 1, level - 1)
  end
  T.eq("the noweb references give more than 200000 lines", targets(text))
end)

local CODE = "* A\n  #+NAME: x\n  #+begin_src lua\n    local a = 1\n    ,* b\n  #+end_src\nafter"

local function begin(options, text)
  H.begin({ ["a.org"] = text or CODE }, options)
  child.lua("_G.asked = {} vim.fn.confirm = function(text) table.insert(_G.asked, text) return _G.confirm or 1 end")
  H.edit("a.org", 4, 10)
end

test("a block is edited in its language and written back", function()
  begin()
  child.keys(",'")
  T.eq({ { "local a = 1", "* b" }, "lua", { 1, 6 }, 2 }, { child.lines(), child.lua("return vim.bo.filetype"), child.cursor(), child.lua("return #vim.api.nvim_list_wins()") })
  child.keys("onew<CR><CR>#+x<Esc>")
  child.keys(":w<CR>")
  T.eq(false, child.lua("return vim.bo.modified"))
  child.keys("ggdd")
  child.keys("<C-c>'")
  T.eq({ "* A\n  #+NAME: x\n  #+begin_src lua\n    new\n\n    ,#+x\n    ,* b\n  #+end_src\nafter", 1 }, { child.text(), child.lua("return #vim.api.nvim_list_wins()") })
  child.keys("u")
  child.keys("u")
  T.eq(CODE, child.text())
end)

test("the keys of a block window work after a pause between them", function()
  for _, enter in ipairs({ "", "i" }) do
    for second, first_line in pairs({ ["<C-k>"] = "    local a = 1", ["<C-c>"] = "    new", ["'"] = "    new" }) do
      begin()
      H.map("n", "<C-k>", "<C-w><C-k>")
      child.keys(",'")
      child.keys("ccnew<Esc>" .. enter)
      H.keys_after_timeout("<C-c>", second)
      T.eq({ enter, second, 1, "n", first_line }, { enter, second, child.lua("return #vim.api.nvim_list_wins()"),
        child.lua("return vim.api.nvim_get_mode().mode"), child.lines()[4] })
    end
  end
end)

test("a changed block is not overwritten, and closing without writing says so", function()
  begin()
  child.keys(",'")
  child.keys("Oadded<Esc>")
  child.lua("local org = vim.fn.bufnr('a.org') vim.api.nvim_buf_set_lines(org, 0, 0, false, { 'first' })")
  child.keys(":w<CR>")
  T.eq({}, vim.tbl_filter(function(text) return text:find("changed") end, child.notices()))
  child.lua("local org = vim.fn.bufnr('a.org') vim.api.nvim_buf_set_lines(org, 5, 6, false, { 'other' })")
  child.keys("Omore<Esc>")
  child.keys(":w<CR>")
  T.eq({ true, true }, { child.notices()[1]:find("the block changed in the Org file meanwhile", 1, true) ~= nil, child.lua("return vim.bo.modified") })
  child.keys("<C-c><C-k>")
  T.eq({ "Org: the changes to the block were dropped" }, child.notices())
  T.eq({ "first", "    other" }, { child.lines()[1], "    " .. child.lines()[6] })
end)

test("the same block opens once, and other windows work", function()
  for window, wins in pairs({ split = 2, vsplit = 2, current = 1 }) do
    begin(('{ source = { window = "%s", languages = { lua = "luau" } } }'):format(window))
    child.keys(",'")
    T.eq({ window, wins, "luau" }, { window, child.lua("return #vim.api.nvim_list_wins()"), child.lua("return vim.bo.filetype") })
    if wins == 2 then
      child.lua("vim.cmd('wincmd p')")
      child.keys(",'")
      T.eq({ window, wins }, { window, child.lua("return #vim.api.nvim_list_wins()") })
    end
    child.keys("ccnew<Esc><C-c><C-c>")
    T.eq({ window, 1, "    new" }, { window, child.lua("return #vim.api.nvim_list_wins()"), child.lines()[4] })
  end
end)

test("tangling asks once and writes only what changed", function()
  H.begin({ ["t.org"] = "* A\n#+begin_src lua :tangle out/x.lua :mkdirp yes\nreturn 1\n#+end_src\n#+begin_src sh :tangle run :shebang #!/bin/sh\necho\n#+end_src\n"
    .. "#+begin_src c :tangle no/such.c\nx\n#+end_src\n* B\n#+begin_src c :tangle b.c\nb\n#+end_src" })
  child.lua("_G.asked = {} vim.fn.confirm = function(text) table.insert(_G.asked, text) return _G.confirm or 1 end")
  H.edit("t.org", 1)
  child.lua("_G.confirm = 2")
  child.keys(",vt")
  T.eq({ { "Org: nothing was written" }, true }, { child.notices(), vim.uv.fs_stat(H.path("run")) == nil })
  child.lua("_G.confirm = 1")
  child.keys(",vb")
  local notice = child.notices()[1]
  T.eq({ true, true }, { notice:find("wrote 2 files", 1, true) ~= nil, notice:find("its folder does not exist", 1, true) ~= nil })
  T.eq({ "return 1", "#!/bin/sh\necho", true, true }, { H.get("out/x.lua"), H.get("run"), vim.uv.fs_access(H.path("run"), "X"), vim.uv.fs_stat(H.path("b.c")) == nil })
  child.keys(",vt")
  T.eq({ "b", 3 }, { H.get("b.c"), child.lua("return #_G.asked") })
  child.notices()
  child.keys(",vt")
  T.eq(3, child.lua("return #_G.asked"))
end)

T.test("a bad block stops its own file only", function()
  local _, _, list = targets("#+begin_src c :tangle a\nx\n#+end_src")
  T.eq({ "x" }, list[1].lines)
  local outline, settings = read("#+begin_src c :tangle a :noweb yes\n<<zed>>\n#+end_src\n#+begin_src c :tangle b\nok\n#+end_src\n#+begin_src c :tangle (concat \"o\")\nx\n#+end_src\n#+begin_src c :tangle sub/\nx\n#+end_src")
  T.eq({ "there is no block with the name zed", vim.NIL, "Emacs Lisp does not run here", "the target names a folder" },
    vim.tbl_map(function(file) return file.problem or vim.NIL end, (source.targets(outline, settings, "/x/n.org"))))
end)

T.test("modes, shebang, labels, prefixes and resting blocks", function()
  local function mode(text)
    local _, _, list = targets("#+begin_src c :tangle a :tangle-mode " .. text .. "\nx\n#+end_src")
    return ("%o"):format(list[1].mode)
  end
  T.eq({ "755", "640", "744", "600", "666" }, { mode("o755"), mode("rw-r-----"), mode("u+x"), mode("go-r"), mode("a=rw") })
  T.eq("#!/bin/sh\na\n\nb", targets("#+begin_src sh :tangle o\na\n#+end_src\n#+begin_src sh :tangle o :shebang #!/bin/sh\nb\n#+end_src")["/x/o"])
  T.eq("a\nb (ref:y z", targets("#+begin_src c -n -r :tangle o\na  (ref:x)\nb (ref:y z\n#+end_src")["/x/o"])
  T.eq("a (ref:x)", targets("#+begin_src c :tangle o\na (ref:x)\n#+end_src")["/x/o"])
  T.eq("a", targets("#+begin_src c -r -l \"/*%s*/\" :tangle o\na /*x*/\n#+end_src")["/x/o"])
  local two = "\n#+name: t\n#+begin_src c\n1\n2\n#+end_src"
  T.eq("// 1\n2", targets("#+begin_src c :tangle o :noweb yes :noweb-prefix no\n// <<t>>\n#+end_src" .. two)["/x/o"])
  T.eq("b  c", targets("#+begin_src c :tangle o :noweb strip-tangle\nb <<t>> c\n#+end_src" .. two)["/x/o"])
  T.eq({}, (targets("* A :ARCHIVE:\n** B\n#+begin_src c :tangle o\nx\n#+end_src\n* COMMENT C\n#+begin_src c :tangle o\nx\n#+end_src")))
  T.eq("x", targets("#+header: :tangle p\n#+begin_src c :tangle o\nx\n#+end_src")["/x/p"])
end)

test("the Org file is never a target", function()
  H.begin({ ["a.org"] = "* notes\n#+begin_src org :tangle a.org\nx\n#+end_src\n#+begin_src org :tangle b.org\nx\n#+end_src" })
  vim.uv.fs_symlink(H.path("a.org"), H.path("b.org"))
  child.lua("_G.asked = 0 vim.fn.confirm = function() _G.asked = _G.asked + 1 return 1 end")
  H.edit("a.org", 1)
  child.keys(",vt")
  T.eq({ 0, true, 7 }, { child.lua("return _G.asked"), child.notices()[1]:find("it is the Org file itself", 1, true) ~= nil, #child.lines() })
end)

test("an edited block survives :bd, :e! and a look without a change", function()
  begin()
  child.keys(",'")
  child.keys(":bd<CR>")
  child.at(4)
  child.keys(",'")
  T.eq({ { "local a = 1", "* b" }, "lua" }, { child.lines(), child.lua("return vim.bo.filetype") })
  child.keys("Onew<Esc>:e!<CR>")
  T.eq({ { "local a = 1", "* b" }, false }, { child.lines(), child.lua("return vim.bo.modified") })
  child.keys("<C-c>'")
  T.eq(CODE, child.text())
  child.at(4)
  child.keys(",'")
  child.keys(":q<CR>")
  child.at(4)
  child.keys("ccCHANGED<Esc>")
  child.keys(",'")
  T.eq({ "CHANGED", "    * b" }, { child.lines()[1], "    " .. vim.trim(child.lines()[2]):gsub("^,", "") })
  child.keys(":q<CR>")
  H.begin({ ["a.org"] = "#+begin_src c\n#+end_src\n#+begin_example\n  #+x\n#+end_example" })
  H.edit("a.org", 1)
  for _, line in ipairs({ 1, 3 }) do
    child.at(line)
    child.keys(",'")
    child.keys("<C-c>'")
  end
  T.eq({ false, 5 }, { child.lua("return vim.bo.modified"), #child.lines() })
end)

test("a block of an odd language opens, and nohidden does not unload the Org file", function()
  begin(nil, "* A\n#+begin_src f#\nx\n#+end_src")
  child.at(3)
  child.keys(",'")
  child.keys("ccnew<Esc><C-c><C-c>")
  T.eq("* A\n#+begin_src f#\nnew\n#+end_src", child.text())
  begin("{ source = { window = 'current' } }")
  child.lua("vim.o.hidden = false")
  child.keys("Aa<Esc>,'")
  child.keys("ccnew<Esc><C-c><C-c>")
  T.eq({ true, "" }, { child.text():find("a\n    ,* b", 1, true) == nil and child.text():find("    new\n", 1, true) ~= nil, child.lua("return vim.bo.bufhidden") })
  child.keys(":w<CR>,'")
  child.keys("ccsecond<Esc><C-c><C-c>")
  T.eq(true, child.text():find("    second\n", 1, true) ~= nil)
  T.eq({}, child.notices())
  child.lua("vim.o.hidden = true")
end)

test("a stale block asks which text stays", function()
  for answer, wanted in ipairs({ "mine", "other", "other" }) do
    begin()
    child.keys(",'")
    child.keys("ggdGimine<Esc>")
    child.lua("local org = vim.fn.bufnr('a.org') vim.api.nvim_buf_set_lines(org, 3, 5, false, { '    other' })")
    child.notices()
    child.keys(":w<CR>")
    T.eq(true, child.notices()[1]:find("Open the block again", 1, true) ~= nil)
    child.lua("local answer = ... vim.fn.confirm = function() return answer end vim.cmd('wincmd p')", answer)
    child.keys(",'")
    if answer < 3 then child.keys("<C-c><C-c>") else child.lua("vim.cmd('wincmd p')") child.keys("<C-c><C-k>") end
    T.eq({ answer, "    " .. wanted }, { answer, child.lines()[4] })
  end
end)

test(":w saves an Org file that was saved before, and the cursor returns to its window", function()
  begin()
  child.lua("vim.cmd('split')")
  child.keys(",'")
  local from = child.lua("return vim.fn.winnr('#')")
  child.keys("ccnew<Esc>:wa<CR>")
  T.eq({ true, false }, { H.get("a.org"):find("    new\n", 1, true) ~= nil, child.lua("return vim.bo[vim.fn.bufnr('a.org')].modified") })
  child.keys("<C-c><C-c>")
  T.eq(from, child.lua("return vim.fn.winnr()"))
end)

test("targets with an unsaved buffer behind a link are refused, and text before the headings is one part", function()
  begin(nil, "#+begin_src lua :tangle x.lua\nnew\n#+end_src\n* B\n#+begin_src lua :tangle y.lua\ny\n#+end_src")
  H.put("x.lua", "old")
  child.lua("vim.uv.fs_symlink('x.lua', 'l.lua') vim.cmd('split l.lua') vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'typed' }) vim.cmd('wincmd p') vim.fn.confirm = function(text) _G.asked = text return 1 end")
  child.at(1)
  child.keys("O<Esc>,vb")
  T.eq({ "old", true, false }, { vim.trim(H.get("x.lua")), table.concat(child.notices()):find("unsaved changes", 1, true) ~= nil, child.lua("return vim.uv.fs_stat('y.lua') ~= nil") })
end)

local NOTES = "{ notes = 'n.org', capture = { n = { about = 'n', template = '* %?' }, s = { about = 's', template = '* N\\n#+begin_src c\\nold\\n#+end_src' } } }"

test("a note is never lost through one of its blocks", function()
  begin(NOTES)
  child.keys(",cs")
  child.keys("ggjj")
  child.keys(",'")
  child.keys("ccTYPED<Esc>:wqa<CR>")
  local mode = vim.rpcrequest(child.channel, "nvim_get_mode")
  T.eq({ 1, false }, { #vim.tbl_filter(function(each) return each end, child.lua("return vim.tbl_map(function(buf) return vim.b[buf].straps_org_capture and vim.bo[buf].modified or false end, vim.api.nvim_list_bufs())")),
    mode.blocking or mode.mode:find("^r") ~= nil })
  T.eq({ "Org: the block is in its note now. Keep the note with C-c C-c, or use :wqa again" }, child.notices())
  child.keys("<C-c><C-c>")
  child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.b[vim.api.nvim_win_get_buf(win)].straps_org_capture then vim.api.nvim_set_current_win(win) end end")
  T.eq("* N\n#+begin_src c\nTYPED\n#+end_src", child.text())
  child.keys(",'")
  child.keys("ccAGAIN<Esc>")
  child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.b[vim.api.nvim_win_get_buf(win)].straps_org_capture then vim.api.nvim_set_current_win(win) end end")
  child.notices()
  child.keys("<C-c><C-k>")
  T.eq({ "Org: an open block of this note has changes. Write or drop it first" }, child.notices())
  child.keys(":wa<CR>")
  child.keys("<C-c><C-c>")
  T.eq(1, child.lua("return #vim.api.nvim_list_wins()"))
  T.eq({ true, true }, { H.get("n.org"):find("AGAIN", 1, true) ~= nil, child.lua("return #vim.tbl_filter(function(buf) return vim.api.nvim_buf_get_name(buf):find('%[c ') ~= nil end, vim.api.nvim_list_bufs()) == 0") })
end)

test(":w of a block runs the write events of the Org file", function()
  begin()
  child.lua([[vim.api.nvim_create_autocmd("BufWritePre", { group = vim.api.nvim_create_augroup("trim", {}), pattern = "*.org", callback = function() vim.cmd("%s/\\s\\+$//e") end })]])
  child.keys(",'")
  child.keys("ccnew  <Esc>:w<CR>")
  T.eq(true, H.get("a.org"):find("    new\n", 1, true) ~= nil)
  child.keys("ccmore<Esc>:w<CR>")
  T.eq({ true, {} }, { H.get("a.org"):find("    more\n", 1, true) ~= nil, child.notices() })
  child.lua("vim.api.nvim_del_augroup_by_name('trim')")
end)

test("a dropped block closes with nohidden too", function()
  begin("{ source = { window = 'current' } }")
  child.lua("vim.o.hidden = false")
  child.keys(",'")
  child.keys("ccnew<Esc><C-c><C-k>")
  T.eq({ CODE, "", 1 }, { child.text(), child.lua("return vim.bo.bufhidden"), child.cursor()[1] > 0 and 1 })
  child.keys(",'")
  child.keys(":bd!<CR>")
  T.eq("", child.lua("return vim.bo[vim.fn.bufnr('a.org')].bufhidden"))
  child.lua("vim.o.hidden = true")
end)

test("a moved block is found again and keeps the typed text", function()
  begin()
  child.keys(",'")
  child.keys("ccnew<Esc><C-w>p")
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, {}) vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(..., '\\n'))", "intro\n" .. CODE)
  child.at(5)
  child.keys(",'")
  T.eq({ { "new", "* b" }, 2 }, { child.lines(), child.lua("return #vim.api.nvim_list_wins()") })
  child.keys("<C-c><C-c>")
  T.eq(true, child.text():find("^intro\n.*    new\n    ,%* b\n") ~= nil)
end)

test("quitting keeps blocks whose target is not saved yet", function()
  begin(NOTES)
  H.put("f.txt", "x")
  child.lua("vim.cmd('edit f.txt') vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'changed' }) vim.api.nvim_create_autocmd('BufWritePre', { group = vim.api.nvim_create_augroup('waits', {}), pattern = '*.txt', callback = function() vim.wait(30, function() end) end })")
  child.keys(",cs")
  child.keys("ggjj")
  child.keys(",'")
  child.keys("ccTYPED<Esc>:wqa<CR>")
  vim.wait(2000, function() return #child.notices() > 0 end, 20)
  T.eq({ "changed", "TYPED" }, { vim.trim(H.get("f.txt")), child.text() })
  child.lua("vim.api.nvim_del_augroup_by_name('waits')")
  child.keys(":wa<CR>")
  child.notices()
  begin(nil, "* A\n#+begin_src org\n,#+begin_src c\nx\n,#+end_src\n#+end_src")
  child.at(4)
  child.lua("vim.cmd('filetype plugin on')")
  child.keys(",'")
  child.at(2)
  child.lua("vim.bo.filetype = 'org' require('straps-org.actions').run('edit_block')")
  T.eq({ "#+begin_src c\nx\n#+end_src", { "Org: this window holds a block already. Edit the inner block here, as text" } }, { child.text(), child.notices() })
  child.lua("vim.cmd('filetype plugin off')")
end)

test("two :wqa keep a note with an open block and leave", function()
  local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T)
  local child = H.child
  H.begin({ ["a.org"] = "* A" }, NOTES)
  H.edit("a.org", 1)
  child.keys(",cs")
  child.keys("ggjj")
  child.keys(",'")
  child.keys("ccTYPED<Esc>:wqa<CR>")
  H.settle(60)
  T.eq({ "Org: the block is in its note now. Keep the note with C-c C-c, or use :wqa again" }, child.notices())
  pcall(child.keys, ":wqa<CR>")
  vim.wait(1000, function() return not pcall(vim.rpcrequest, child.channel, "nvim_get_mode") end, 20)
  T.eq({ false, true }, { (pcall(vim.rpcrequest, child.channel, "nvim_get_mode")), H.get("n.org"):find("TYPED", 1, true) ~= nil })
end)

test("an end line that moved down is a change of the block", function()
  begin(nil, "* A\n#+begin_src c\nold\n#+end_src\npara")
  child.at(3)
  child.keys(",'")
  child.keys("ccTYPED<Esc><C-w>p")
  child.at(4)
  child.keys("ddp<C-w>p")
  child.notices()
  child.keys(":w<CR>")
  T.eq({ 1, "* A\n#+begin_src c\nold\npara\n#+end_src" }, { #child.notices(), child.lua("return table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr('a.org'), 0, -1, false), '\\n')") })
end)

test("text that another program wrote into a block is asked about", function()
  for _, name in ipairs({ "#+name: n\n", "" }) do
    begin(nil, "* A\n" .. name .. "#+begin_src c\nold\n#+end_src")
    child.at(name == "" and 3 or 4)
    child.keys(",'")
    child.keys("ccTYPED<Esc><C-w>p")
    H.put("a.org", "* A\n" .. name .. "#+begin_src c\npulled 1\npulled 2\n#+end_src")
    child.lua("vim.cmd('silent edit!') _G.asked = {} vim.fn.confirm = function(text) table.insert(_G.asked, text) return #_G.asked end")
    child.at(name == "" and 3 or 4)
    child.keys(",'")
    T.eq({ name, "pulled 1\npulled 2", 2 }, { name, child.text(), child.lua("return #_G.asked") })
  end
end)

test("a write that failed is tried again", function()
  begin(nil, "* A\n#+begin_src c\nold\n#+end_src")
  child.at(3)
  child.lua("_G.tries = 0 vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = 0, callback = function() _G.tries = _G.tries + 1 end })")
  child.keys(",'")
  child.keys("ccTYPED<Esc>:w<CR>")
  child.keys(":w<CR>")
  T.eq({ 2, true, 2 }, { child.lua("return _G.tries"), child.lua("return vim.bo.modified"), #child.notices() })
end)

test("each lost block is named in its own question", function()
  local two = "* A\n#+name: n\n#+begin_src c\nold\n#+end_src\n* B\n#+name: n\n#+begin_src c\nold\n#+end_src"
  begin(nil, two)
  child.at(4)
  child.keys(",'")
  child.keys("ccTYPED1<Esc><C-w>p")
  child.at(9)
  child.keys(",'")
  child.keys("ccTYPED2<Esc><C-w>p")
  child.lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, { "" })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split("* A\n- i\n  #+name: n\n  #+begin_src c\n  old\n  #+end_src", "\n"))
    _G.asked = {} vim.fn.confirm = function(text) table.insert(_G.asked, text) return text:find("TYPED2", 1, true) and 1 or 2 end]])
  child.at(5)
  child.keys(",'")
  T.eq({ "TYPED2", 2 }, { child.text(), child.lua("return #_G.asked") })
  child.keys("<C-c>'")
  T.eq("* A\n- i\n  #+name: n\n  #+begin_src c\n  TYPED2\n  #+end_src", child.text())
end)

test("typed text never enters another block without a question", function()
  local two = "* A\n#+begin_src c\nsame\n#+end_src\n* B\n#+begin_src c\nsame\n#+end_src"
  begin(nil, two)
  child.at(3)
  child.keys(",'")
  child.keys("ccFOR_A<Esc><C-w>p")
  child.lua("vim.api.nvim_buf_set_lines(0, 2, 3, false, { 'other' }) _G.asked = {}")
  child.at(7)
  child.keys(",'")
  T.eq({ "same", {} }, { child.text(), child.lua("return _G.asked") })
  begin(nil, two)
  child.at(3)
  child.keys(",'")
  child.keys("ccFOR_A<Esc><C-w>p")
  child.lua("vim.api.nvim_buf_set_lines(0, 0, 4, false, {}) vim.fn.confirm = function(text) table.insert(_G.asked, text) return 2 end _G.asked = {}")
  child.at(3)
  child.keys(",'")
  T.eq({ "same", 1 }, { child.text(), child.lua("return #_G.asked") })
end)

test("a line added above the end is a change of the block", function()
  begin()
  child.keys(",'")
  child.keys("ccnew<Esc>")
  child.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('a.org'), 5, 5, false, { '    added' })")
  child.keys(":w<CR>")
  T.eq(true, child.notices()[1]:find("changed in the Org file meanwhile", 1, true) ~= nil)
end)

test("text in an empty block starts below its begin line", function()
  begin(nil, "- a\n  #+begin_src c\n  #+end_src\n\nlong enough")
  child.at(2)
  child.keys(",'")
  child.keys("ix<Esc><C-c><C-c>")
  T.eq("- a\n  #+begin_src c\n  x\n  #+end_src\n\nlong enough", child.text())
end)

test(":wqa writes the block and its Org file", function()
  begin()
  child.keys(",'")
  child.keys("Onew<Esc>")
  child.lua("vim.api.nvim_create_autocmd('ExitPre', { callback = function() vim.cmd('vsplit | enew') vim.bo.buftype = 'acwrite' vim.api.nvim_buf_set_name(0, 'stays') vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'x' }) end })")
  child.keys(":wqa<CR>")
  T.eq("* A\n  #+NAME: x\n  #+begin_src lua\n    new\n    local a = 1\n    ,* b\n  #+end_src\nafter", (H.get("a.org"):gsub("\n$", "")))
end)

local function to_block() child.lua("for _, win in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_buf(win) ~= vim.fn.bufnr('a.org') then vim.api.nvim_set_current_win(win) end end") end

test("a block saves no other changes after a failed write", function()
  for _, is_saved in ipairs({ true, false }) do
    begin(nil, "* A\n#+begin_src c\nold\n#+end_src\n* B\nkeep")
    child.at(3)
    child.keys(",'")
    child.keys("ccONE<Esc>")
    child.lua("vim.api.nvim_create_autocmd('BufWritePre', { once = true, buffer = vim.fn.bufnr('a.org'), callback = function() error('formatter') end })")
    child.keys(":w<CR>")
    child.keys("<C-w>p")
    if is_saved then child.keys(":w<CR>") end
    child.at(6)
    child.keys("ccDRAFT<Esc>")
    to_block()
    child.keys("ccTWO<Esc>:w<CR>")
    T.eq({ false, is_saved }, { H.get("a.org"):find("DRAFT", 1, true) ~= nil, H.get("a.org"):find("ONE", 1, true) ~= nil })
    T.eq("* A\n#+begin_src c\nTWO\n#+end_src\n* B\nDRAFT", child.lua("return table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr('a.org'), 0, -1, false), '\\n')"))
  end
end)

test("a cancelled choice leaves the open block as it was", function()
  begin(nil, "- x\n  #+name: n\n  #+begin_src c\n  old\n  #+end_src\n\n* B\n#+name: n\n#+begin_src c\nother\n#+end_src")
  child.at(4)
  child.keys(",'")
  child.keys("ccTYPED<Esc><C-w>p")
  child.at(2)
  child.keys("4dd")
  child.lua("_G.answers = { 1, 3 } vim.fn.confirm = function() return table.remove(_G.answers, 1) end vim.fn.search('other')")
  child.keys(",'")
  T.eq(0, child.lua("return #_G.answers"))
  child.keys("u")
  to_block()
  child.keys(":w<CR>")
  T.eq("- x\n  #+name: n\n  #+begin_src c\n  TYPED\n  #+end_src", child.lua("return table.concat(vim.api.nvim_buf_get_lines(vim.fn.bufnr('a.org'), 0, 5, false), '\\n')"))
end)

test("a failed write is tried again from every block of the file, and says when it is not", function()
  begin(nil, "* A\n#+begin_src c\none\n#+end_src\n* B\n#+begin_src c\ntwo\n#+end_src\nkeep")
  child.at(3)
  child.keys(",'")
  child.keys("ccONE<Esc>")
  child.lua("vim.api.nvim_create_autocmd('BufWritePre', { once = true, buffer = vim.fn.bufnr('a.org'), callback = function() error('formatter') end })")
  child.keys(":w<CR>")
  child.keys("<C-w>p")
  child.at(7)
  child.keys(",'")
  child.notices()
  child.keys("ccTWO<Esc>:w<CR>")
  T.eq({ "* A\n#+begin_src c\nONE\n#+end_src\n* B\n#+begin_src c\nTWO\n#+end_src\nkeep", {} }, { vim.trim(H.get("a.org")), child.notices() })
  child.lua("vim.api.nvim_create_autocmd('BufWritePre', { once = true, buffer = vim.fn.bufnr('a.org'), callback = function() error('formatter') end })")
  child.keys("ccTWO2<Esc>:w<CR>")
  child.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('a.org'), -2, -1, false, { 'DRAFT' })")
  child.notices()
  child.keys("ccTWO3<Esc>:w<CR>")
  T.eq({ true, false }, { (child.notices()[1] or ""):find("which has other unsaved changes", 1, true) ~= nil, H.get("a.org"):find("TWO3", 1, true) ~= nil })
end)
