local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
local M = {}

local BOOT = [[
local root = ...
vim.opt.runtimepath = vim.tbl_filter(function(path) return not path:find("orgmode", 1, true) end, vim.opt.runtimepath:get())
vim.opt.runtimepath:prepend(root)
vim.o.packpath = vim.env.VIMRUNTIME
vim.o.termguicolors, vim.o.laststatus, vim.o.ruler, vim.o.showcmd, vim.o.showmode, vim.o.swapfile = true, 0, false, false, false, false
vim.o.shortmess = vim.o.shortmess .. "I"
vim.cmd("runtime plugin/straps-org.lua")
_G.notices = {}
vim.notify = function(message) table.insert(_G.notices, message) end
]]

local LONGEST_WAIT = 30000

function M.start(width, height)
  local socket = vim.fn.tempname()
  local job = vim.fn.jobstart({ vim.v.progpath, "--listen", socket, "--cmd", "set background=dark nottyfast", "-u", "NONE", "-i", "NONE", "-n" },
    { pty = true, width = width or 80, height = height or 30, env = { TERM = "linux" } })
  local channel
  assert(vim.wait(LONGEST_WAIT, function()
    local ok, id = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
    channel = ok and id > 0 and id or nil
    return channel ~= nil
  end, 20), "Neovim did not start")
  local child, pid, server = { channel = channel }, vim.fn.jobpid(job), vim.rpcrequest(channel, "nvim_call_function", "getpid", {})
  local asked
  local watch = vim.uv.new_timer()
  watch:start(500, 500, function()
    vim.uv.update_time()
    if asked and vim.uv.now() - asked > LONGEST_WAIT then
      vim.uv.kill(server, "sigkill")
      vim.uv.kill(pid, "sigkill")
    end
  end)
  local function request(...)
    vim.uv.update_time()
    asked = vim.uv.now()
    local ok, result = pcall(vim.rpcrequest, channel, ...)
    asked = nil
    if not ok then error(result, 3) end
    return result
  end
  function child.lua(code, ...) return request("nvim_exec_lua", code, { ... }) end
  vim.wait(LONGEST_WAIT, function() return #vim.rpcrequest(channel, "nvim_list_uis") > 0 end, 5)
  vim.wait(LONGEST_WAIT, function() return child.lua("return vim.v.vim_did_enter") == 1 end, 5)
  child.lua(BOOT, root)
  function child.settle()
    for _ = 1, 3 do
      if request("nvim_get_mode").blocking then return end
      child.lua("vim.wait(4)")
    end
  end
  function child.keys(keys)
    if keys:find("^<C%-c>") then
      child.lua("vim.api.nvim_feedkeys(vim.keycode(...), 'mt', false)", keys)
    else
      request("nvim_input", keys)
    end
    child.settle()
    if request("nvim_get_mode").mode:find("^r") then
      request("nvim_input", "<CR>")
      vim.wait(50)
      error("Neovim waits after " .. keys .. ": " .. child.lua("return vim.api.nvim_exec2('messages', { output = true }).output"), 2)
    end
  end
  function child.open(text, name)
    name = name or child.lua("return vim.fn.tempname()") .. ".org"
    child.lua([[
      local name, text = ...
      vim.fn.writefile(vim.split(text, "\n"), name)
      vim.cmd("silent edit " .. vim.fn.fnameescape(name))
      vim.bo.filetype = "org"
      require("straps-org.view").attach(0)
    ]], name, text)
    child.settle()
    return name
  end
  function child.lines() return child.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)") end
  function child.text() return table.concat(child.lines(), "\n") end
  function child.cursor() return child.lua("return vim.api.nvim_win_get_cursor(0)") end
  function child.at(line, col) child.lua("vim.api.nvim_win_set_cursor(0, { ... }) vim.api.nvim_exec_autocmds('CursorMoved', { buffer = 0 })", line, col or 0) end
  function child.screen()
    local rows = child.lua([[
      vim.cmd("redraw")
      local out = {}
      for row = 1, vim.o.lines - vim.o.cmdheight do
        local cells = {}
        for col = 1, vim.o.columns do cells[col] = vim.fn.screenstring(row, col) end
        out[row] = (table.concat(cells):gsub("%s+$", ""))
      end
      return out
    ]])
    while rows[#rows] == "" do rows[#rows] = nil end
    return rows
  end
  function child.notices() return child.lua("local out = _G.notices _G.notices = {} return out") end
  function child.stop()
    watch:stop()
    vim.fn.jobstop(job)
  end
  return child
end

return M
