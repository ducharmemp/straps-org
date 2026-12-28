local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))
package.path = ("%s/lua/?.lua;%s/lua/?.lua;"):format(root, vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(root), "straps")) .. package.path
vim.opt.runtimepath:prepend(vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(root), "straps"))
local save = require("straps-org.save")
local api = vim.api
local count, seed = tonumber(arg[1] or "500"), tonumber(arg[2] or "1")
math.randomseed(seed)
local folder = vim.fn.tempname()
vim.fn.mkdir(folder, "p")
save.setup()

local PIECES = { "a", "b", "", "é", "* h", "日", "\t x", "a\0b", "long line of text" }
local function pick(list) return list[math.random(#list)] end
local function make()
  local out = {}
  for _ = 1, math.random(0, 7) do out[#out + 1] = pick(PIECES) end
  return out
end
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

local group = api.nvim_create_augroup("StrapsOrgSaveRandom", {})
local wrong, saved, kept, refused, late, hooked = 0, 0, 0, 0, 0, 0
local function check(condition, what, details)
  if condition then return end
  wrong = wrong + 1
  if wrong <= 5 then print(what, vim.inspect(details)) end
end

for number = 1, count do
  local path = ("%s/%d.org"):format(folder, number)
  local line_break, bytes = pick({ "\n", "\n", "\r\n" }), nil
  if math.random(6) > 1 then
    bytes = pick({ "", "", "\239\187\191" }) .. table.concat(make(), line_break) .. pick({ line_break, line_break, "" })
    put(path, bytes)
  end
  vim.cmd("silent edit! " .. path)
  local buf = api.nvim_get_current_buf()
  if math.random(4) == 1 then vim.cmd("silent setlocal fileencoding=" .. pick({ "latin1", "utf-16", "euc-jp" }) .. " | silent! write!") end
  if math.random(4) == 1 then api.nvim_buf_set_lines(buf, 0, 0, false, { "mine" }) end
  local outside = math.random(4) == 1
  if outside then put(path, "outside\n") end
  api.nvim_create_autocmd(pick({ "BufWritePre", "BufWritePost", "BufWriteCmd" }), {
    group = group, buffer = buf, callback = function() hooked = hooked + 1 end,
  })
  local options = { save_modified = math.random(3) == 1, save = math.random(8) > 1 }
  local old, modified, disk, new = api.nvim_buf_get_lines(buf, 0, -1, false), vim.bo[buf].modified, get(path), make()
  local during = math.random(6) == 1 and "during\n" or nil
  if during then
    api.nvim_buf_attach(buf, false, { on_lines = function()
      put(path, during)
      return true
    end })
  end
  local undo = vim.fn.undotree(buf).seq_cur
  local ok, result, problem = pcall(save.change, buf, new, options)
  local details = { bytes = bytes, old = old, new = new, options = options, outside = outside, during = during, result = result, problem = problem }
  check(ok, "error", details)
  api.nvim_clear_autocmds({ group = group })
  if during and get(path) == during then disk, late = during, late + 1 end
  local now, text = get(path), api.nvim_buf_get_lines(buf, 0, -1, false)
  if ok and result then
    check(vim.deep_equal(text, #new > 0 and new or { "" }), "text", details)
    if result.saved then
      saved = saved + 1
      check(not vim.bo[buf].modified and not outside and now ~= during and (not modified or options.save_modified), "saved", details)
      vim.cmd("silent write!")
      check(get(path) == now, "bytes", details)
    else
      kept = kept + 1
      check(now == disk, "disk", details)
    end
    vim.cmd("silent undo")
    check(vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), old) or vim.deep_equal(new, old), "undo", details)
  elseif ok then
    refused = refused + 1
    check(vim.deep_equal(text, old) and vim.bo[buf].modified == modified and now == disk, "refusal changed something", details)
    check(vim.fn.undotree(buf).seq_cur == undo, "refusal changed the undo state", details)
  end
  vim.cmd("silent bwipeout! " .. buf)
end
local summary = "seed %d: %d saved, %d kept unsaved, %d refused, %d changed on disk during the edit, %d autocommands run, %d wrong"
print(summary:format(seed, saved, kept, refused, late, hooked, wrong))
os.exit(wrong == 0 and hooked == 0 and late > 0 and saved > 0 and kept > 0 and refused > 0 and 0 or 1)
