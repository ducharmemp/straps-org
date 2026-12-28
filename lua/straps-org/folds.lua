local parse = require("straps-org.parse")

local M = {}
local api, fn = vim.api, vim.fn

local LEVELS = { overview = 0, fold = 0, content = 99, showall = 99, nofold = 99, showeverything = 99 }

local function close(row) if fn.foldclosed(row + 1) == -1 then pcall(vim.cmd, ("silent %dfoldclose"):format(row + 1)) end end

local function open(row) while fn.foldclosed(row + 1) ~= -1 and pcall(vim.cmd, ("silent %dfoldopen"):format(row + 1)) do end end

local function has_visibility(lines)
  for _, line in ipairs(lines) do if line:find(":%w+:") and line:upper():find("^[ \t]*:VISIBILITY:") then return true end end
  return false
end

local PROPERTY = {
  folded = function(heading) close(heading.row) end,
  children = function(heading)
    open(heading.row)
    for _, child in ipairs(heading.children) do close(child.row) end
  end,
  content = function(heading, outline)
    open(heading.row)
    for index = heading.index, #outline.headings do
      local each = outline.headings[index]
      if each.row >= heading.subtree_end then break end
      if #each.children == 0 then close(each.row) else open(each.row) end
    end
  end,
  all = function(heading) pcall(vim.cmd, ("silent %d,%dfoldopen!"):format(heading.row + 1, heading.subtree_end)) end,
}

function M.start(win)
  if not api.nvim_win_is_valid(win) then return end
  local buf = api.nvim_win_get_buf(win)
  if vim.bo[buf].filetype ~= "org" then return end
  local state = require("straps-org.draw").parsed(buf)
  local level, last
  for _, word in ipairs(state.settings.startup or {}) do
    local found = LEVELS[word] or tonumber(word:match("^show(%d)levels$"))
    if found then level, last = word:find("^show%d") and found - 1 or found, word end
  end
  local own = last ~= "showeverything" and has_visibility(state.outline.lines)
  if not level and not own then return end
  api.nvim_win_call(win, function()
    if level then vim.wo[win][0].foldlevel = level end
    for index = last == "content" and #state.outline.headings or 0, 1, -1 do
      local heading = state.outline.headings[index]
      if #heading.children == 0 then close(heading.row) end
    end
    for index = own and #state.outline.headings or 0, 1, -1 do
      local heading = state.outline.headings[index]
      local wanted = parse.property(parse.properties(state.outline, heading), "VISIBILITY")
      local apply = wanted and PROPERTY[wanted:lower()]
      if apply then apply(heading, state.outline) end
    end
    local line = fn.line(".")
    while fn.foldclosed(line) ~= -1 and fn.foldclosed(line) < line and pcall(vim.cmd, ("silent %dfoldopen"):format(line)) do end
  end)
  require("straps-org.draw").refresh(win)
end

return M
