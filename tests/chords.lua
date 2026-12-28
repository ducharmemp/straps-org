local T = ...
local H = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/org.lua").start(T)
local child, test = H.child, H.test

local TEXT = "* One\n** Sub\nlink [[file:other.org][l]] and more\n** Next\n* Two\n| aa bb | c |\n| d     | e |\nword more rest\nlast\n* Three\n* Four"

local function pressed(keys, line, col, pause)
  child.open(TEXT)
  child.at(line, col)
  child.lua("vim.o.timeoutlen = ...", pause and 20 or 1000)
  for _, key in ipairs(keys) do child.type(key, pause and 60 or 5) end
  vim.wait(60)
  local mode = vim.rpcrequest(child.channel, "nvim_get_mode")
  if mode.blocking then child.type("<Esc>") end
  child.lua("vim.o.timeoutlen = 1000")
  local out = { mode = mode, cursor = child.cursor(), text = child.text(), name = H.name(), wins = child.lua("return #vim.api.nvim_list_wins()") }
  child.type("<Esc>")
  child.type("<Esc>")
  child.lua("for _, w in ipairs(vim.api.nvim_list_wins()) do if vim.api.nvim_win_get_config(w).relative ~= '' then pcall(vim.api.nvim_win_close, w, true) end end vim.cmd('silent! only! | %bwipeout!')")
  return out
end

local function is_same(name, keys, line, col)
  local fast, slow = pressed(keys, line, col, false), pressed(keys, line, col, true)
  fast.name, slow.name = fast.name:gsub("^%d+%.org$", "file"), slow.name:gsub("^%d+%.org$", "file")
  T.eq({ name, fast }, { name, slow })
  return slow
end

test("cc and cw replace the cell after a pause, and other changes keep their use", function()
  H.begin({}, "{}")
  for _, name in ipairs({ "cc", "cw" }) do
    local keys = vim.list_extend(vim.split(name, ""), { "n", "<Esc>", "<Esc>" })
    T.eq({ name, true }, { name, is_same(name, keys, 6, 2).text:find("\n| n +| c |\n") ~= nil })
    keys = vim.list_extend(vim.split(name, ""), { "n", "<Esc>" })
    T.eq({ name, name == "cc" and "n" or "n more rest" }, { name, vim.split(is_same(name, keys, 8, 0).text, "\n")[8] })
  end
  T.eq("n rest", vim.split(is_same("2cw", { "2", "c", "w", "n", "<Esc>" }, 8, 0).text, "\n")[8])
  T.eq("n n rest", vim.split(is_same("ciw.", { "c", "i", "w", "n", "<Esc>", "w", "." }, 8, 0).text, "\n")[8])
  T.eq("rest", vim.split(is_same("dw.", { "d", "w", "." }, 8, 0).text, "\n")[8])
  for name, line in pairs({ c2w = "| aX | c |", cvw = "| aXa bb | c |" }) do
    local found = vim.split(pressed(vim.list_extend(vim.split(name, ""), { "X", "<Esc>" }), 6, 3, false).text, "\n")[6]
    T.eq({ name, line }, { name, found })
  end
  T.eq("| bb | c |", vim.split(is_same("dw in a cell", { "d", "w" }, 6, 2).text, "\n")[6])
end)

test("a second key of several bytes keeps the keys after it", function()
  H.begin({ ["inbox.org"] = "* Tasks" }, "{ capture = { t = { about = 'task', template = '* %?', file = vim.fn.getcwd() .. '/inbox.org' } } }")
  child.keys(",ct")
  H.settle()
  child.keys("mine")
  H.keys_after_timeout("<C-c>", "\209\128", "A", "Q")
  T.eq({ "* mineQ", "i" }, { child.lines()[1], child.lua("return vim.api.nvim_get_mode().mode") })
  child.lua("vim.g.ran = 0")
  H.map("n", "\209\128", "<Cmd>let g:ran = 1<CR>")
  H.keys_after_timeout("<C-c>", "\209\128")
  T.eq({ 1, "n" }, { child.lua("return vim.g.ran"), child.lua("return vim.api.nvim_get_mode().mode") })
end)

test("a mapping of the user for two keys runs once after a pause and in Replace mode", function()
  H.begin({ ["inbox.org"] = "* Tasks" }, "{ capture = { t = { about = 'task', template = '* %?', file = vim.fn.getcwd() .. '/inbox.org' } } }")
  H.map("i", "<C-c><C-x>", "ZZ")
  H.map("n", "<C-c>x", "<Cmd>let g:ran = 1<CR>")
  child.lua([[
    _G.reads, _G.old_getcharstr = 0, vim.fn.getcharstr
    vim.fn.getcharstr = function(...)
      _G.reads = _G.reads + 1
      return _G.reads > 5 and "\27" or _G.old_getcharstr(...)
    end
  ]])
  child.keys(",ct")
  H.settle()
  child.lua("_G.reads = 0")
  H.keys_after_timeout("<C-c>", "<C-x>")
  local after_pause = { child.lines()[1], child.lua("local reads = _G.reads _G.reads = 0 return reads") }
  child.type("<Esc>")
  child.type("0")
  H.keys_after_timeout("R", "z", "<C-c>", "x")
  local in_replace = { child.lines()[1], child.lua("return _G.reads"), child.lua("return vim.api.nvim_get_mode().mode") }
  T.eq({ { "* ZZ", 1 }, { " ZZ", 1, "n" } }, { after_pause, in_replace })
end)

test("a second key does nothing if the agenda closes during the wait", function()
  H.begin({ ["a.org"] = "* One\n* Two" }, "{}")
  for _, keys in ipairs({ "vd", "vJ" }) do
    H.edit("a.org", 1)
    child.keys(":Org agenda day<CR>")
    H.settle()
    child.lua("vim.o.timeoutlen = 20")
    child.type(keys:sub(1, 1), 80)
    child.lua("vim.api.nvim_buf_delete(0, { force = true })")
    child.type(keys:sub(2), 80)
    child.lua("vim.o.timeoutlen = 1000")
    local mode = vim.rpcrequest(child.channel, "nvim_get_mode")
    if mode.blocking then child.type("<Esc>") end
    T.eq({ keys, "a.org", "* One\n* Two", { mode = "n", blocking = false } }, { keys, H.name(), child.text(), mode })
  end
end)

test("a global mapping of the first key stays in use in the agenda", function()
  H.begin({ ["a.org"] = "* One" }, "{}")
  H.map("n", "v", "V")
  child.keys(":Org agenda day<CR>")
  H.settle()
  H.keys_after_timeout("v", "j")
  T.eq("V", child.lua("return vim.api.nvim_get_mode().mode"))
end)

test("a global mapping after an operator stays in use", function()
  H.map("o", "w", "iw")
  H.begin({}, "{}")
  local text = pressed({ "d", "w" }, 8, 2, false).text
  T.eq(" more rest", vim.split(text, "\n")[8])
end)

test("other keys after v in the agenda keep their use, with a count", function()
  H.begin({ ["a.org"] = "* One\n* Two" }, "{}")
  child.keys(":Org agenda 7<CR>")
  H.settle()
  for _, keys in ipairs({ { "v", "j" }, { "3", "v", "j" }, { "v", "<Esc>" } }) do
    local found = {}
    for position, wait in ipairs({ 1000, 20 }) do
      child.at(2, 0)
      child.lua("vim.o.timeoutlen = ...", wait)
      for _, key in ipairs(keys) do child.type(key, wait == 20 and 60 or 5) end
      vim.wait(40)
      found[position] = { child.lua("return vim.api.nvim_get_mode().mode"), child.cursor() }
      child.type("<Esc>")
    end
    child.lua("vim.o.timeoutlen = 1000")
    T.eq({ keys, found[1] }, { keys, found[2] })
    T.eq({ keys, keys[#keys] == "j" and { "v", 3 } or { "n", 2 } }, { keys, { found[2][1], found[2][2][1] } })
  end
  child.at(2, 0)
  H.keys_after_timeout("3", "v", "j")
  T.eq({ 3, 2 }, child.cursor())
end)

local function open_agenda()
  H.begin({ ["a.org"] = "* One\n* Two" }, "{}")
  child.keys(":Org agenda 7<CR>")
  H.settle()
  child.lua("vim.g.got = ''")
end

test("a mapping of two keys that starts with v gets the count and the register", function()
  open_agenda()
  H.map("n", "vx", ":<C-u>let g:got = v:count . v:register<CR>")
  H.keys_after_timeout('"', "a", "3", "v", "x")
  T.eq("3a", child.lua("return vim.g.got"))
end)

test("an expr mapping of two keys that starts with v is evaluated", function()
  open_agenda()
  child.lua("vim.keymap.set('n', 'vx', function() return ':<C-u>let g:got = 5<CR>' end, { expr = true, desc = 'test' })")
  H.keys_after_timeout("v", "x")
  T.eq(5, child.lua("return vim.g.got"))
end)

test("Tab and C-i after v are two keys", function()
  open_agenda()
  H.map("n", "v<Tab>", "<Cmd>let g:got = 'tab'<CR>")
  H.map("n", "v<C-i>", "<Cmd>let g:got = 'control i'<CR>")
  H.keys_after_timeout("v", "<C-i>")
  T.eq("control i", child.lua("return vim.g.got"))
end)

test("a message waits until the second key", function()
  open_agenda()
  child.lua("vim.o.timeoutlen = 20")
  child.type("v", 80)
  child.notices()
  child.lua("require('straps-org.messages').show('hello')")
  local during = child.notices()
  child.type("d", 80)
  T.eq({}, during)
end)

test("cc outside a table keeps its register after a pause", function()
  H.begin({}, "{}")
  child.open("word more rest")
  child.lua("vim.fn.setreg('a', 'old')")
  H.keys_after_timeout('"', "a", "c", "c", "X", "<Esc>")
  T.eq("word more rest\n", child.lua("return vim.fn.getreg('a')"))
end)
