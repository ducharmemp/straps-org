local M = {}

function M.start(T, width, height)
  local child = dofile(vim.fs.dirname(vim.fs.abspath(arg[0])) .. "/child.lua").start(width or 100, height or 40)
  local H = { child = child }

  function H.test(name, body)
    T.test(name, function()
      child.notices()
      local ok, err = xpcall(body, debug.traceback)
      child.keys("<C-\\><C-n>")
      child.lua([[
        vim.ui.input, vim.ui.select = _G.old_input or vim.ui.input, _G.old_select or vim.ui.select
        vim.fn.getcharstr, vim.o.timeoutlen = _G.old_getcharstr or vim.fn.getcharstr, 1000
        for _, mode in ipairs({ "n", "i", "o" }) do
          for _, each in ipairs(vim.api.nvim_get_keymap(mode)) do
            if each.desc == "test" then vim.keymap.del(mode, each.lhs) end
          end
        end
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_get_config(win).relative ~= "" then pcall(vim.api.nvim_win_close, win, true) end
        end
        vim.cmd("silent! only!")
        vim.cmd("silent! %bwipeout!")
      ]])
      if not ok then error(err, 0) end
    end)
  end

  function H.path(name) return H.folder .. "/" .. name end
  function H.put(name, lines)
    vim.fn.mkdir(vim.fs.dirname(H.path(name)), "p")
    vim.fn.writefile(type(lines) == "string" and vim.split(lines, "\n") or lines, H.path(name))
  end
  function H.get(name) return table.concat(vim.fn.readfile(H.path(name)), "\n") end

  function H.begin(files, options)
    H.folder = vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. vim.fs.basename(vim.fn.tempname())
    vim.fn.mkdir(H.folder .. "/books", "p")
    for name, lines in pairs(files) do H.put(name, lines) end
    child.lua([[
      local folder, options = ...
      vim.cmd("cd " .. folder)
      _G.old_input, _G.old_select = _G.old_input or vim.ui.input, _G.old_select or vim.ui.select
      options = loadstring("return " .. options)()
      require("straps-org").setup(vim.tbl_extend("force", { files = { folder }, notebooks = folder .. "/books", prefix = "," }, options))
      _G.ready = false
      require("straps-org.index").refresh(function() _G.ready = true end)
      vim.wait(3000, function() return _G.ready end, 1)
    ]], H.folder, options or "{}")
  end

  function H.edit(name, line, col)
    child.lua([[
      vim.cmd("silent edit " .. vim.fn.fnameescape((...)))
      vim.bo.filetype = "org"
      require("straps-org.view").attach(0)
    ]], H.path(name))
    child.settle()
    child.at(line or 1, col or 0)
  end
  function H.keys(...) for _, each in ipairs({ ... }) do child.keys(each) end end
  function H.map(mode, keys, to) child.lua("local mode, keys, to = ... vim.keymap.set(mode, keys, to, { desc = 'test' })", mode, keys, to) end
  function H.keys_after_timeout(...)
    child.lua("vim.o.timeoutlen = 20")
    for _, each in ipairs({ ... }) do child.type(each, 80) end
    local waiting_mode = vim.rpcrequest(child.channel, "nvim_get_mode")
    local is_waiting = waiting_mode.blocking or waiting_mode.mode:find("^r") ~= nil
    if is_waiting then child.type("<Esc>") end
    child.lua("vim.o.timeoutlen = 1000")
    if is_waiting then error("Neovim still waits for a key after " .. table.concat({ ... }), 2) end
  end
  function H.settle(time) child.lua("vim.wait(...)", time or 60) end
  function H.answer(...)
    child.lua([[
      local answers = { ... }
      _G.asked = {}
      vim.ui.input = function(options, done) table.insert(_G.asked, options.prompt) done(table.remove(answers, 1)) end
      vim.ui.select = function(list, options, done) table.insert(_G.asked, table.concat(list, ",")) done(table.remove(answers, 1)) end
    ]], ...)
  end
  function H.asked() return child.lua("return _G.asked") end
  function H.has(text) return child.text():find(text, 1, true) ~= nil end
  function H.shown(text) return table.concat(child.screen(), "\n"):find(text, 1, true) ~= nil end
  function H.name() return child.lua("return vim.fs.basename(vim.api.nvim_buf_get_name(0))") end
  return H
end

return M
