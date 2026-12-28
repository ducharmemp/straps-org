local M = {}

local LANGUAGES = {
  sh = "bash", shell = "bash", zsh = "bash", js = "javascript", ts = "typescript", py = "python", ["c++"] = "cpp", ["emacs-lisp"] = "elisp",
  viml = "vim", yml = "yaml", rs = "rust",
}
local INSTANT_LINES, MOST_LINES = 400, 5000

local cache, count = {}, 0

function M.language(name)
  name = LANGUAGES[name:lower()] or name:lower()
  return vim.treesitter.language.get_lang(name) or name
end

local function read(language, source)
  local query = vim.treesitter.query.get(language, "highlights")
  local tree = query and vim.treesitter.get_string_parser(source, language):parse()[1]
  local rows = {}
  if not tree then return rows end
  local lines = vim.split(source, "\n", { plain = true })
  for id, node in query:iter_captures(tree:root(), source) do
    local name = query.captures[id]
    if name:sub(1, 1) ~= "_" and name ~= "spell" and name ~= "nospell" then
      local top, first, bottom, last = node:range()
      for row = top, math.min(bottom, #lines - 1) do
        local from, to = row == top and first or 0, row == bottom and last or #lines[row + 1]
        if to > from then
          rows[row] = rows[row] or {}
          table.insert(rows[row], { from, to, "@" .. name .. "." .. language })
        end
      end
    end
  end
  return rows
end

function M.rows(name, lines, first, last, later)
  local size = last - first + 1
  if size > MOST_LINES or size < 1 then return nil end
  if later and size > INSTANT_LINES then
    later()
    return nil
  end
  local source = table.concat(lines, "\n", first, last)
  local language = M.language(name)
  local key = language .. "\n" .. source
  if cache[key] then return cache[key] end
  local ok, rows = pcall(read, language, source)
  if count >= 200 then cache, count = {}, 0 end
  cache[key], count = ok and rows or {}, count + 1
  return cache[key]
end

return M
