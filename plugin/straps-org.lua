if vim.g.straps_org_disabled then return end
vim.api.nvim_create_user_command("Org", function(command)
  local actions = require("straps-org.actions")
  local function refuse(message) require("straps-org.messages").answer("Org: " .. message) end
  local agenda = require("straps-org.agenda")
  local for_timer = command.fargs[1] == "schedule" and #command.fargs == 2 and require("straps-org.timer").commands[command.fargs[2]]
  if for_timer then return for_timer() end
  local found = agenda.commands[command.fargs[1] or vim.bo.filetype ~= "org" and "menu"]
  if found then return found(command.args:match("^%S+%s+(.*%S)")) end
  if vim.bo.filetype ~= "org" then return actions.run_anywhere(command.fargs[1], command.args:match("^%S+%s+(.*%S)")) end
  if command.fargs[1] == "table" then return actions.table_from_lines(command.line1, command.line2) end
  if command.range > 0 then
    if command.line1 ~= command.line2 then return refuse((command.fargs[1] or "the menu") .. " works on one line") end
    if command.line1 ~= vim.api.nvim_win_get_cursor(0)[1] then vim.api.nvim_win_set_cursor(0, { command.line1, 0 }) end
  end
  if #command.fargs == 0 then return require("straps-org.menu").open() end
  local rest = command.args:match("^%S+%s+(.*%S)")
  actions.run(command.fargs[1], rest)
end, {
  nargs = "*",
  range = true,
  desc = "Run an Org action",
  complete = function(lead, line)
    if line:find("^%S*Org%s+agenda%s") then return require("straps-org.agenda").complete(lead) end
    if line:find("^%S*Org%s+schedule%s+%S*$") then return require("straps-org.timer").complete(lead) end
    if line:find("^%S*Org%s+%S+%s") then return {} end
    local names = vim.tbl_map(function(action) return action.name end, require("straps-org.actions").list)
    vim.list_extend(names, { "table", "tasks", "match", "search", "tutorial" })
    table.sort(names)
    return vim.tbl_filter(function(name) return vim.startswith(name, lead) end, names)
  end,
})

vim.api.nvim_create_autocmd("SessionLoadPost", {
  group = vim.api.nvim_create_augroup("StrapsOrgSession", { clear = true }),
  nested = true,
  callback = function()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      local name = vim.api.nvim_buf_get_name(buf)
      local file = name:match("^org://columns/%d+/(.+)$")
      if (file or name == "org://agenda") and vim.bo[buf].buftype == "" and not vim.bo[buf].modified then
        local same = vim.tbl_filter(function(each)
          return each ~= buf and vim.bo[each].buflisted and vim.fs.basename(vim.api.nvim_buf_get_name(each)) == file
        end, vim.api.nvim_list_bufs())
        for _, win in ipairs(vim.fn.win_findbuf(buf)) do
          vim.api.nvim_win_call(win, function() vim.cmd(#same == 1 and "buffer " .. same[1] or "enew") end)
        end
        vim.api.nvim_buf_delete(buf, {})
      end
    end
  end,
})

local group = vim.api.nvim_create_augroup("StrapsOrgGuard", { clear = true })
local function set_guard()
  if package.loaded["straps.registry"] then require("straps-org").guard_sessions() end
end
set_guard()
vim.api.nvim_create_autocmd("VimEnter", { group = group, once = true, callback = set_guard })
vim.api.nvim_create_autocmd("FileType", { group = group, pattern = "straps", callback = function()
  return require("straps-org").guard_sessions()
end })
