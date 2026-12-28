local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
vim.opt.runtimepath = vim.tbl_filter(function(path) return not path:find("orgmode", 1, true) end, vim.opt.runtimepath:get())
vim.opt.runtimepath:prepend(root)
package.path = root .. "/lua/?.lua;" .. package.path
local address, config, edit = require("straps-org.address"), require("straps-org.config"), require("straps-org.edit")
local parse, save = require("straps-org.parse"), require("straps-org.save")
local api = vim.api

local total, seed = tonumber(arg[1]) or 300, tonumber(arg[2]) or os.time() % 100000
math.randomseed(seed)
package.loaded["straps.protected_paths"] = { match = function() end }
vim.notify = function() end
local folder = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/random"
config.setup({ files = { folder }, notebooks = folder .. "/notes" })
save.setup()
vim.o.swapfile = false

local USER, AGENT = { kind = "user" }, { kind = "agent", session = 1 }
local function one(list) return list[math.random(#list)] end
local function put(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
end
local function get(path)
  local file = io.open(path, "rb")
  if not file then return "" end
  local text = file:read("*a")
  file:close()
  return text
end
local function buffer(path)
  local buf = vim.fn.bufnr("^" .. path .. "$")
  return buf > 0 and api.nvim_buf_is_loaded(buf) and buf or nil
end
local function text_of(path)
  local buf = buffer(path)
  return buf and api.nvim_buf_get_lines(buf, 0, -1, false) or vim.split((get(path):gsub("\n$", "")), "\n", { plain = true })
end
local function revisions(path, title)
  local lines = text_of(path)
  local outline = parse.outline(lines, config.for_lines(lines, path))
  local ok, heading = address.find(outline, { path = { title } })
  return ok and heading and address.revisions(outline, heading) or {}
end

local results, wrong = {}, 0
local function request(actor, path, more)
  local out
  edit.apply(vim.tbl_extend("force", { actor = actor, file = path, timeout = 0, create = true }, more), function(result) out = result end)
  vim.wait(500, function() return out ~= nil end, 5)
  local key = out and (out.ok and "accepted" or out.reason) or "no result"
  results[key] = (results[key] or 0) + 1
  if out == nil or key == "error" then
    wrong = wrong + 1
    print("bad result", vim.inspect(out))
  end
  return out
end
local function in_buffer(path, command)
  local buf = buffer(path)
  if buf then api.nvim_buf_call(buf, function() pcall(vim.cmd, "silent " .. command) end) end
end

local ACTIONS = {}
function ACTIONS.refile(files)
  local holding = vim.tbl_filter(function(path) return vim.tbl_contains(text_of(path), "* A") end, files)
  local source, destination = one(#holding > 0 and holding or files), one(files)
  local by_key = buffer(source) and math.random(3) == 1
  if by_key then vim.cmd("silent buffer " .. buffer(source)) end
  local actor = by_key and USER or one({ USER, AGENT })
  local origin = actor == USER and (by_key and "buffer" or "agenda") or nil
  local transfer = { op = "refile", at = { path = { "A" } }, file = destination, revisions = revisions(source, "A") }
  if math.random(4) == 1 then transfer = { op = "archive", at = transfer.at, revisions = transfer.revisions } end
  return request(actor, source, { transfer = transfer, origin = origin, save_modified = math.random(2) == 1 })
end
local last_source
function ACTIONS.key_move(files)
  local holding = vim.tbl_filter(function(path) return vim.tbl_contains(text_of(path), "* A") end, files)
  local source, destination = one(#holding > 0 and holding or files), one(files)
  for _, path in ipairs({ destination, source }) do pcall(vim.cmd, "silent " .. (buffer(path) and "buffer " .. buffer(path) or "edit " .. path)) end
  if not buffer(source) or buffer(source) ~= api.nvim_get_current_buf() then return end
  last_source = source
  local transfer = { op = "refile", at = { path = { "A" } }, file = destination, revisions = revisions(source, "A") }
  return request(USER, source, { transfer = transfer, origin = "buffer" })
end
function ACTIONS.agent_edit(files)
  local path = vim.tbl_contains(files, last_source) and math.random(2) == 1 and last_source or one(files)
  local value = "note " .. math.random(1000)
  return request(AGENT, path, {
    operations = { { op = "body", at = { path = { "Keep" } }, revisions = revisions(path, "Keep"), lines = { value } } },
    save_modified = math.random(4) > 1,
  })
end
function ACTIONS.open(files)
  pcall(vim.cmd, "silent edit " .. one(files))
  if math.random(2) == 1 then vim.cmd("silent enew") end
end
function ACTIONS.type(files)
  local buf = buffer(one(files))
  if buf then pcall(api.nvim_buf_set_lines, buf, -1, -1, false, { "typed" }) end
end
function ACTIONS.type_inside(files)
  local buf = buffer(one(files))
  local at = buf and vim.fn.index(api.nvim_buf_get_lines(buf, 0, -1, false), "* A")
  if at and at >= 0 then pcall(api.nvim_buf_set_lines, buf, at + 1, at + 1, false, { "inside" }) end
end
function ACTIONS.reload(files) in_buffer(one(files), "edit!") end
local undone = {}
function ACTIONS.undo(files)
  local path = one(files)
  local had = vim.tbl_contains(text_of(path), "* A")
  in_buffer(path, "undo")
  undone[path] = undone[path] or had and not vim.tbl_contains(text_of(path), "* A")
end
function ACTIONS.redo(files) in_buffer(one(files), "redo") end
function ACTIONS.close(files)
  local buf = buffer(one(files))
  if buf then api.nvim_buf_delete(buf, { force = true }) end
end
function ACTIONS.external(files)
  local path = one(files)
  if not vim.uv.fs_stat(path) or vim.uv.fs_access(path, "W") then put(path, get(path) .. "* Other\n") end
end
function ACTIONS.lock(files) vim.uv.fs_chmod(one(files), 292) end
function ACTIONS.unlock(files) for _, path in ipairs(files) do vim.uv.fs_chmod(path, 420) end end
function ACTIONS.user_save(files) in_buffer(one(files), "write!") end

local names = vim.tbl_keys(ACTIONS)
table.sort(names)
vim.list_extend(names, { "refile", "refile", "refile", "agent_edit", "agent_edit", "agent_edit", "agent_edit", "undo", "type", "open", "key_move", "key_move", "key_move" })

for round = 1, total do
  local place = one({ "", "/notes", "/notes" })
  local files = {}
  for index = 1, 3 do files[index] = ("%s%s/%d-%d.org"):format(folder, place, round, index) end
  local line_break = one({ "\n", "\n", "\r\n" })
  vim.o.fileformats = one({ "unix", "unix,dos" })
  put(files[1], (("* Keep\nx\n* A\nthe text\n" .. one({ "", "\n" }) .. "* End\n"):gsub("\n", line_break)))
  put(files[2], one({ "* Keep\ny\n", "* Keep\ny", "* Keep\n\228\n" }))
  if math.random(4) == 1 then
    files[4] = files[1]:gsub("%.org$", "-link.org")
    vim.uv.fs_link(files[1], files[4])
  end
  if math.random(2) == 1 then put(files[3], "* Keep\nz\n") end
  local all = vim.list_extend(vim.tbl_map(function(path) return path .. "_archive" end, files), files)
  local function has_text(path) return get(path):gsub("\r", ""):find("%* A\n.-the text") ~= nil end
  local function on_disk() return vim.iter(all):any(has_text) end
  local history = {}
  for _, path in ipairs(files) do
    if math.random(2) == 1 then
      vim.cmd("silent edit " .. path)
      if math.random(2) == 1 then ACTIONS.type({ path }) end
      vim.cmd("silent enew")
    end
  end
  for _ = 1, math.random(3, 12) do
    local name, before = one(names), on_disk()
    local holders = vim.tbl_filter(has_text, all)
    local taken_back = #holders == 1 and undone[holders[1]]
    local result = ACTIONS[name](files)
    history[#history + 1] = name .. (type(result) == "table" and vim.inspect(result, { newline = " ", indent = "" }) or "")
    if before and not on_disk() and name ~= "user_save" and not taken_back then
      wrong = wrong + 1
      print(("%d: the text is on disk nowhere after\n%s"):format(round, table.concat(history, "\n")))
      break
    end
  end
  vim.cmd("silent! %bwipeout!")
end
local counts = {}
for name, number in vim.spairs(results) do counts[#counts + 1] = number .. " " .. name end
print(("seed %d: %s, %d wrong"):format(seed, table.concat(counts, ", "), wrong))
os.exit(wrong == 0 and 0 or 1)
