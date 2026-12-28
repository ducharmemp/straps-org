local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(root), "straps")
package.path = ("%s/lua/?.lua;%s/lua/?.lua;"):format(root, straps) .. package.path
vim.opt.runtimepath:prepend(straps)
local save = require("straps-org.save")
local api = vim.api
local count, seed = tonumber(arg[1] or "300"), tonumber(arg[2] or "1")
math.randomseed(seed)
local folder = vim.fn.tempname()
vim.fn.mkdir(folder, "p")
save.setup()
local group = api.nvim_create_augroup("StrapsOrgSaveSequence", {})

local function put(path, bytes)
  local file = assert(io.open(path, "wb"))
  file:write(bytes)
  file:close()
end
local function get(path)
  local file = io.open(path, "rb")
  local bytes = file and file:read("*a")
  if file then file:close() end
  return bytes
end
local number = 0
local function word()
  number = number + 1
  return "w" .. number
end
local function pick(list) return list[math.random(#list)] end

local wrong, saved, refused = 0, 0, 0
for file = 1, count do
  local path, trace = ("%s/%d.org"):format(folder, file), {}
  vim.o.autoread = math.random(2) == 1
  put(path, word() .. "\n")
  vim.cmd("silent edit! " .. path)
  local buf = api.nvim_get_current_buf()
  local known, outside_bytes = get(path), {}
  local function lines() return api.nvim_buf_get_lines(buf, 0, -1, false) end
  local function check(condition, what)
    if condition then return end
    wrong = wrong + 1
    if wrong <= 4 then print(what, vim.inspect(trace)) end
  end
  local function outside()
    local bytes = "outside " .. word() .. "\n"
    outside_bytes[bytes] = true
    put(path, bytes)
  end
  local armed = false
  for _ = 1, math.random(3, 12) do
    local step = pick({ "change", "change", "change", "type", "undo", "write", "quiet", "reload", "outside" })
    trace[#trace + 1] = step
    local before = get(path)
    if step == "type" then
      api.nvim_buf_set_lines(buf, 0, 0, false, { word() })
    elseif step == "undo" then
      vim.cmd("silent undo")
    elseif step == "write" or step == "quiet" then
      vim.cmd(step == "write" and "silent write!" or "silent noautocmd write!")
      known = get(path)
    elseif step == "reload" then
      vim.cmd("silent edit!")
      known = get(path)
    elseif step == "outside" then
      outside()
    else
      local during = math.random(5) == 1
      if during then
        armed = true
        api.nvim_buf_attach(buf, false, { on_lines = function()
          if armed then outside() end
          armed = false
          return true
        end })
      end
      local event = pick({ "BufWritePre", "BufWritePost", "BufWriteCmd" })
      api.nvim_create_autocmd(event, { group = group, buffer = buf, callback = function() check(false, "an autocommand ran") end })
      local text, modified, seen, new = lines(), vim.bo[buf].modified, vim.deepcopy(outside_bytes), { word(), word() }
      local options = { save_modified = math.random(2) == 1, save = math.random(6) > 1 }
      local ok, result, problem = pcall(save.change, buf, new, options)
      trace[#trace] = { during, options, result or problem, before = before, after = get(path), text = lines() }
      api.nvim_clear_autocmds({ group = group })
      armed = false
      local after = get(path)
      check(ok, "raised an error")
      if before ~= known then check(after == before or outside_bytes[after], "unread bytes were overwritten") end
      for bytes in pairs(outside_bytes) do
        if not seen[bytes] then check(after == bytes, "bytes written during the edit were lost") end
      end
      local changed = outside_bytes[after] and not seen[after]
      if ok and result then
        check(result.saved or after == before or changed, "an unsaved edit changed the file")
        if result.saved then
          saved = saved + 1
          local same = after == table.concat(new, "\n") .. "\n" and vim.deep_equal(lines(), new)
          check(same and not vim.bo[buf].modified, "file and buffer do not hold the text")
          known = after
        end
      elseif ok then
        refused = refused + 1
        check(vim.deep_equal(lines(), text) and vim.bo[buf].modified == modified, "a refusal changed the buffer")
        check(after == before or changed, "a refusal changed the file")
      end
    end
  end
  vim.cmd("silent edit!")
  local result = save.change(buf, { "last" })
  check(result and result.saved and get(path) == "last\n", "an edit after a reload was not saved")
  vim.cmd("silent bwipeout! " .. buf)
end
print(("seed %d: %d saved, %d refused, %d wrong"):format(seed, saved, refused, wrong))
os.exit(wrong == 0 and saved > 0 and refused > 0 and 0 or 1)
