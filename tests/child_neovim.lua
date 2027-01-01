local T = ...
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))

T.test("no plugin file starts another Neovim", function()
  local found, count = {}, 0
  for _, folder in ipairs({ "lua", "plugin", "ftplugin", "scripts" }) do
    for _, path in ipairs(vim.fn.globpath(root .. "/" .. folder, "**/*", true, true)) do
      if vim.fn.isdirectory(path) == 0 then
        count = count + 1
        if table.concat(vim.fn.readfile(path, "b"), "\n"):find("progpath", 1, true) then found[#found + 1] = path:sub(#root + 2) end
      end
    end
  end
  T.eq(true, count > 50)
  T.eq({ "lua/straps-org/timer.lua" }, found)
end)
