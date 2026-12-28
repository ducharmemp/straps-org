local address = require("straps-org.address")
local parse = require("straps-org.parse")

local M = {}
local api = vim.api

local NS = api.nvim_create_namespace("straps-org-marks")

M.ANYWHERE = { first = 0, last = math.huge }

local loaded = {}

local function text_of(buf)
  if loaded[buf] then return loaded[buf] end
  local function start() loaded[buf] = { marks = {} } end
  local function changed(_, _, _, first, last, new_last)
    for _, mark in pairs(loaded[buf].marks) do mark.note(first, last, new_last) end
  end
  local function stop() loaded[buf] = nil end
  if api.nvim_buf_attach(buf, false, { on_lines = changed, on_reload = start, on_detach = stop }) then start() end
  return loaded[buf]
end

local function follow(loss, first, last, new_last)
  local by = new_last - last
  if first >= loss.stop then return end
  if last <= loss.first then
    loss.first, loss.stop = loss.first + by, loss.stop + by
    return
  end
  if first < loss.first or last > loss.stop then loss.starts_here = false end
  loss.first, loss.stop = math.min(loss.first, first), math.max(loss.stop, last) + by
end

local function set(buf, first, last, is_heading)
  local text = text_of(buf)
  local id = api.nvim_buf_set_extmark(buf, NS, first, 0, { end_row = last + 1, end_col = 0, invalidate = true, strict = false })
  local mark, row, loss, is_gone = { is_heading = is_heading }, first, nil, false

  local function position()
    if is_gone then return nil end
    local found = api.nvim_buf_get_extmark_by_id(buf, NS, id, { details = true })
    if not found[3].invalid then return found[1], found[3].end_row - 1 end
  end

  text.marks[id] = mark

  function mark.note(changed_first, changed_last, new_last)
    local now = position()
    if now then
      row, loss = now, nil
    elseif loss then
      follow(loss, changed_first, changed_last, new_last)
    elseif not is_gone then
      loss = { first = changed_first, stop = new_last, starts_here = changed_first == row, count = changed_last - changed_first }
    end
  end

  function mark.rows()
    if not api.nvim_buf_is_loaded(buf) or loaded[buf] ~= text then return nil end
    local here, final = position()
    if here then return { first = here, last = final } end
    if not loss then return nil end
    return nil, { first = loss.first, last = loss.stop - 1, starts_here = loss.starts_here, count = loss.count }
  end

  function mark.place(new_first, new_last)
    api.nvim_buf_set_extmark(buf, NS, new_first, 0, { id = id, end_row = new_last + 1, end_col = 0, invalidate = true, strict = false })
    row, loss, is_gone = new_first, nil, false
  end

  function mark.lose() loss, is_gone = nil, true end

  function mark.state()
    local here, final = position()
    return { first = here, last = final, loss = vim.deepcopy(loss) }
  end

  function mark.put_back(state)
    if state.first then return mark.place(state.first, state.last) end
    loss, is_gone = vim.deepcopy(state.loss), true
  end

  function mark.was_reloaded() return loaded[buf] ~= text end

  function mark.drop()
    text.marks[id] = nil
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_del_extmark(buf, NS, id) end
  end

  return mark
end

function M.hold(buf)
  local text, held, out = loaded[buf], {}, {}
  for _, mark in pairs(text and text.marks or {}) do held[mark] = mark.state() end

  local function each(visit)
    if loaded[buf] ~= text then return end
    for _, mark in pairs(text and text.marks or {}) do if held[mark] then visit(mark, held[mark]) end end
  end

  function out.put_back() each(function(mark, state) mark.put_back(state) end) end

  function out.follow(rows, old, new)
    if not next(held) or vim.deep_equal(old, new) then return end
    each(function(mark, state)
      if not mark.is_heading or rows and not state.first then return end
      local row = rows and rows[state.first]
      if row then mark.place(row, row) else mark.lose() end
    end)
  end

  return out
end

local function same_section(old, heading, new, other)
  for _, part in ipairs({ "metadata", "body" }) do
    if address.revision(old, heading, part) ~= address.revision(new, other, part) then return false end
  end
  return true
end

local function in_place(old, heading, new, replaced, may_differ)
  if not replaced.starts_here or replaced.count > heading.section_end - heading.row then return nil end
  local first, after = parse.at(new, replaced.first), parse.at(new, replaced.last)
  if replaced.last < replaced.first or first ~= after or not first or first.row ~= replaced.first then return nil end
  local is_same = first.level == heading.level and vim.deep_equal(address.path(first), address.path(heading))
  return is_same and (may_differ or same_section(old, heading, new, first)) and first or nil
end

local function by_path(old, heading, new, replaced, may_differ)
  local found = replaced and in_place(old, heading, new, replaced, may_differ)
  if found then return found end
  local path = address.path(heading)
  local function matching(outline, accepts)
    return vim.tbl_filter(function(each) return each.level == heading.level and accepts(each) end, address.with_path(outline, path))
  end
  local function is_replacement(each) return each.row >= replaced.first and each.row <= replaced.last end
  local function any() return true end
  if may_differ and replaced == M.ANYWHERE and #matching(old, any) == 1 then
    local only = matching(new, any)
    if #only == 1 then return only[1] end
  end
  local before = matching(old, function(each) return same_section(old, heading, old, each) end)
  local after = matching(new, function(each) return same_section(old, heading, new, each) end)
  if #before ~= 1 or #after ~= 1 then return nil end
  if not replaced or is_replacement(after[1]) then return after[1] end
  local was_deleted, has_text = replaced.last < replaced.first, heading.section_end > heading.row + 1
  return was_deleted and has_text and after[1] or nil
end

function M.find_again(old, heading, new, replaced, may_differ)
  if old.lines == new.lines or vim.deep_equal(old.lines, new.lines) then return parse.at(new, heading.row) end
  local wanted = address.of(old, heading)
  local ok, found = address.find(new, wanted)
  if wanted.id then
    if ok then return found end
    return nil, "the heading changed meanwhile: " .. found.message
  end
  local same = by_path(old, heading, new, replaced, may_differ)
  if same then return same end
  if #address.with_path(new, address.path(heading)) == 0 then return nil, "the heading changed meanwhile: " .. found.message end
  return nil, ('the heading "%s" changed meanwhile, so nothing was written'):format(address.title(heading))
end

function M.heading(buf, outline, heading)
  local mark = buf and set(buf, heading.row, heading.row, true)
  local out = {}

  function out.find(new, may_differ)
    local rows, replaced = nil, nil
    if mark then rows, replaced = mark.rows() end
    local here = rows and parse.at(new, rows.first)
    if here and here.row == rows.first then return here end
    if rows then replaced = { first = rows.first, last = rows.first - 1 } end
    return M.find_again(outline, heading, new, replaced, may_differ)
  end

  function out.drop() if mark then mark.drop() end end

  return out
end

function M.lines(buf, first, last)
  local mark, before = set(buf, first, last), api.nvim_buf_get_lines(buf, first, last + 1, false)
  local out = { drop = mark.drop, was_reloaded = mark.was_reloaded }

  function out.find()
    local rows = mark.rows()
    if not rows then return nil, false end
    return rows.first, vim.deep_equal(before, api.nvim_buf_get_lines(buf, rows.first, rows.last + 1, false))
  end

  return out
end

return M
