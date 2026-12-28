local calendar = require("straps-org.calendar")
local chars = require("straps-org.chars")
local look = require("straps-org.look")
local messages = require("straps-org.messages")
local strap = require("straps-org.strap")

local M = {}
local api, fn = vim.api, vim.fn
local NS = api.nvim_create_namespace("straps-org-pick")
local MOST, WIDE = 1000, 110

local function shape(count, has_preview)
  local columns, lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local width = math.min(columns - 4, 150)
  local side = has_preview and columns >= WIDE
  local list_width = side and math.floor(width * 0.5) or width
  local height = math.max(1, math.min(count, math.floor(lines * (side and 0.6 or 0.35))))
  local below = has_preview and not side and lines >= 24 and math.floor(lines * 0.35) or 0
  local full = side and math.floor(lines * 0.6) or height
  local top = math.max(0, math.floor((lines - full - below - 3) / 2))
  return { top = top, left = math.floor((columns - width) / 2), width = list_width,
    height = side and full or height, side = side, below = below,
    total = width }
end

local function parts_of(item)
  if vim.is_callable(item.parts) then item.parts = item.parts() end
  if not item.cleaned then
    item.parts = vim.tbl_map(function(part) return { (part[1]:gsub("%z", " ")), part[2] } end, item.parts)
    item.cleaned = true
  end
  return item.parts
end

local function row_chunks(item, positions, width)
  local groups, at, out = {}, 0, vim.list_slice(item.lead or {})
  for _, position in ipairs(positions or {}) do groups[position] = "StrapsOrgSoon" end
  local left = width - strap.width_of(out) - 1
  for _, part in ipairs(parts_of(item)) do
    for _, char in ipairs(chars.clusters(part[1])) do
      left = left - chars.width(char)
      if left < 1 then
        out[#out + 1] = { "…", "StrapsOrgDim" }
        return strap.merged(out)
      end
      out[#out + 1] = { char, groups[at] or part[2] }
      at = at + 1
    end
  end
  return strap.merged(out)
end

function M.text_of(parts)
  local out = {}
  for index, part in ipairs(parts) do out[index] = part[1] end
  return (table.concat(out):gsub("%z", " "))
end

local function positions_in(item, typed)
  if not typed:find("%S") then return nil end
  return fn.matchfuzzypos({ M.text_of(parts_of(item)) }, typed)[2][1]
end

local function found_items(items, texts, typed)
  if not typed:find("%S") then
    local out = {}
    for index = 1, math.min(#items, MOST) do out[index] = { item = items[index] } end
    return out, #items
  end
  local matches = fn.matchfuzzy(texts, typed, { key = "text", limit = MOST })
  local out = {}
  for index, match in ipairs(matches) do out[index] = { item = items[match.at] } end
  return out, #out
end

function M.open(options, on_choice)
  if fn.getcmdwintype() ~= "" then return messages.answer("Org: close the command-line window first") end
  look.setup()
  local items = options.items
  local texts = {}
  for index, item in ipairs(items) do
    item.text = (item.text or M.text_of(item.parts)):gsub("%z", " ")
    texts[index] = { text = item.text, at = index }
  end
  local back, was_insert = api.nvim_get_current_win(), api.nvim_get_mode().mode:find("^i") ~= nil
  local has_preview = vim.iter(items):any(function(item) return item.preview ~= nil end)
  local place = shape(math.max(#items, 1), has_preview)
  local list, line = api.nvim_create_buf(false, true), api.nvim_create_buf(false, true)
  vim.bo[list].bufhidden, vim.bo[line].bufhidden = "wipe", "wipe"
  local outer = { relative = "editor", style = "minimal", border = "none", zindex = 80 }
  local function float(buf, enter, where) return api.nvim_open_win(buf, enter, vim.tbl_extend("force", outer, where)) end
  local list_size = { row = place.top, col = place.left, width = place.width, height = place.height + 2, focusable = false }
  local list_win = float(list, false, list_size)
  local input = float(line, true, { row = place.top + 1, col = place.left + 2, width = place.width - 4, height = 1, zindex = 81 })
  vim.wo[input].wrap, vim.wo[input].winhighlight, vim.wo[list_win].wrap = false, "NormalFloat:StrapsOrgCode", false
  api.nvim_buf_set_lines(line, 0, -1, false, { (options.default or ""):gsub("[%z\n]", " ") .. "" })
  local shown_page, page_win, page = nil, nil, nil
  local function open_page()
    page_win, shown_page = nil, nil
    if not has_preview or not (place.side or place.below > 0) then return end
    page = api.nvim_create_buf(false, true)
    vim.bo[page].bufhidden = "wipe"
    local where = place.side and { row = place.top, col = place.left + place.width + 1, width = place.total - place.width - 1,
      height = place.height + 2 } or { row = place.top + place.height + 2, col = place.left, width = place.width, height = place.below }
    where.focusable = false
    page_win = float(page, false, where)
    vim.wo[page_win].winhighlight = "NormalFloat:StrapsOrgPanel"
  end
  open_page()
  local open, chosen, first, matches, count, searched = true, 1, 1, {}, 0, nil

  local function typed() return api.nvim_buf_get_lines(line, 0, 1, false)[1] or "" end

  local function show_page()
    if not page_win or not open then return end
    local item = matches[chosen] and matches[chosen].item
    if shown_page == item then return end
    shown_page = item
    local lines, is_org = { "" }, false
    if item and item.preview then lines, is_org = item.preview() end
    vim.bo[page].modifiable = true
    api.nvim_buf_set_lines(page, 0, -1, false, vim.list_slice(lines, 1, 200))
    if is_org then require("straps-org.view").attach(page) else require("straps-org.view").detach(page) end
    vim.wo[page_win].foldenable, vim.wo[page_win].number = false, false
    api.nvim_win_set_cursor(page_win, { 1, 0 })
  end

  local function show()
    if not open then return end
    if chosen < first then first = chosen elseif chosen >= first + place.height then first = chosen - place.height + 1 end
    local edge = look.gradient("You", 1)
    local title = { { "⟦ ", edge }, { options.title, "StrapsOrgTitle" }, { " ⟧", edge } }
    local tail = { { ("  %d"):format(count), "StrapsOrgDim" } }
    local used = strap.width_of(title)
    vim.list_extend(title, strap.band("You", "━", used, place.width - used - strap.width_of(tail) - 1, place.width))
    local rows = { vim.list_extend(title, tail), { { " " } } }
    for index = first, math.min(#matches, first + place.height - 1) do
      local match, here = matches[index], index == chosen
      local row = { { here and "▌ " or "  ", "StrapsOrgSoon" } }
      rows[#rows + 1] = vim.list_extend(row, row_chunks(match.item, positions_in(match.item, searched), place.width - 2))
    end
    if #matches == 0 then
      local text = options.free and "  ⏎ takes the text as it is" or "  ∘──∘──∘  nothing found"
      rows[3] = { { typed() == "" and options.hint and "  " .. options.hint or text, "StrapsOrgDim" } }
    end
    calendar.write(list, NS, rows)
    if #matches > 0 then
      api.nvim_buf_set_extmark(list, NS, chosen - first + 2, 0, { line_hl_group = "StrapsOrgPanel" })
    end
    vim.defer_fn(show_page, 40)
  end

  local function search()
    local wanted = typed()
    matches, count = found_items(items, texts, wanted)
    searched = wanted
    chosen, first = 1, 1
    show()
  end

  local function current() if typed() ~= searched then search() end end

  local function resize()
    if not open then return end
    place = shape(math.max(#items, 1), has_preview)
    local function size(win, row, col, width, height)
      api.nvim_win_set_config(win, { relative = "editor", row = row, col = col, width = width, height = height })
    end
    size(list_win, place.top, place.left, place.width, place.height + 2)
    size(input, place.top + 1, place.left + 2, place.width - 4, 1)
    if page_win then api.nvim_win_close(page_win, true) end
    open_page()
    show()
  end

  local function close(item, text)
    if not open then return end
    open = false
    local cursor = api.nvim_win_is_valid(back) and api.nvim_win_get_cursor(back)
    local mode = api.nvim_get_mode().mode
    if not was_insert and mode:find("^ni") then vim.cmd("stopinsert") end
    local leaves = not was_insert and mode:find("^i") ~= nil
    local function finish()
      if leaves and cursor and api.nvim_get_current_win() == back then pcall(api.nvim_win_set_cursor, back, cursor) end
      if item or text then require("straps-org.actions").guard(on_choice, item, text) elseif options.on_cancel then options.on_cancel() end
    end
    if leaves then
      api.nvim_create_autocmd("InsertLeave", { once = true, callback = vim.schedule_wrap(finish) })
      vim.cmd("stopinsert")
    end
    if api.nvim_win_is_valid(back) then api.nvim_set_current_win(back) end
    for _, win in pairs({ input, list_win, page_win or nil }) do if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end end
    if not leaves then vim.schedule(finish) end
  end

  local function move(by)
    return function()
      current()
      if #matches == 0 then return end
      chosen = (chosen - 1 + by) % #matches + 1
      show()
    end
  end

  local function map(keys, run)
    for _, key in ipairs(keys) do vim.keymap.set({ "i", "n" }, key, run, { buffer = line, nowait = true }) end
  end
  map({ "<Down>", "<C-n>", "<C-j>", "<Tab>" }, move(1))
  map({ "<Up>", "<C-p>", "<C-k>", "<S-Tab>" }, move(-1))
  map({ "<PageDown>" }, function() if #matches > 0 then chosen = math.min(#matches, chosen + place.height) show() end end)
  map({ "<PageUp>" }, function() if #matches > 0 then chosen = math.max(1, chosen - place.height) show() end end)
  map({ "<CR>" }, function()
    current()
    if matches[chosen] then return close(matches[chosen].item, typed()) end
    if options.free and typed():find("%S") then close(nil, typed()) end
  end)
  if options.free then map({ "<C-CR>", "<C-y>" }, function() if typed():find("%S") then close(nil, typed()) end end) end
  map({ "<Esc>", "<C-c>" }, function() close() end)
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { buffer = line, callback = search })
  local resized = api.nvim_create_autocmd("VimResized", { callback = resize })
  api.nvim_create_autocmd("BufWipeout", { buffer = line, once = true, callback = function() api.nvim_del_autocmd(resized) end })
  api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, { buffer = line, callback = function() vim.schedule(function() close() end) end })
  search()
  vim.cmd("startinsert!")
end

return M
