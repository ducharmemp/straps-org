local address = require("straps-org.address")
local index = require("straps-org.index")
local jump = require("straps-org.jump")
local messages = require("straps-org.messages")
local pick = require("straps-org.pick")
local targets = require("straps-org.targets")
local tutorial = require("straps-org.tutorial")

local M = {}
local MOST_RECENT = 5

M.recent = {}

local function key_of(item) return item.path .. "\0" .. (item.heading and table.concat(address.path(item.heading), "\0") or "") end

function M.remember(item)
  local key = key_of(item)
  M.recent = vim.tbl_filter(function(each) return each ~= key end, M.recent)
  table.insert(M.recent, 1, key)
  M.recent[MOST_RECENT + 1] = nil
end

function M.choose(title, keep, on_target, on_cancel, from)
  local items, unread = targets.all({ files = true, keep = keep })
  if unread then messages.answer("Org: " .. unread) end
  local own, inside = tutorial.file(), tutorial.holds(from)
  items = vim.tbl_filter(function(item) return (item.path == own) == inside end, items)
  local rank = {}
  for position, key in ipairs(M.recent) do rank[key] = position end
  local first, rest = {}, {}
  for _, item in ipairs(items) do
    local position = rank[key_of(item)]
    if position then first[#first + 1] = { position, item } else rest[#rest + 1] = item end
  end
  table.sort(first, function(a, b) return a[1] < b[1] end)
  items = vim.tbl_map(function(each) return each[2] end, first)
  vim.list_extend(items, rest)
  pick.open({ title = title, items = items, on_cancel = on_cancel }, function(item)
    if not inside then M.remember(item) end
    local title = item.heading and address.title(item.heading)
    on_target({ path = item.path, address = item.heading and item.address(), level = item.heading and item.heading.level,
      titles = item.heading and address.path(item.heading),
      name = title and (title ~= "" and title or "(no title)") or targets.name(item.path) })
  end)
end

function M.now(target)
  local entry = index.fresh(target.path)
  if not entry then return nil, "the file is gone" end
  if not target.address then return nil, nil, entry end
  local ok, heading = address.find(entry.outline, target.address)
  if not ok then return nil, ('"%s" changed meanwhile: %s'):format(target.name, heading.message) end
  if not target.address.id and heading.level ~= target.level then
    return nil, ('"%s" changed meanwhile: a heading of another level has this name now'):format(target.name)
  end
  return heading, nil, entry
end

function M.define(kit)
  local function move(ctx, target)
    local heading, problem, entry = M.now(target)
    if problem then kit.stop(problem) end
    local title = address.title(ctx.heading)
    kit.request(ctx, { transfer = { op = "refile", at = kit.at(ctx, ctx.heading), file = target.path,
      to = heading and address.of(entry.outline, heading) or nil, place = heading and "last" or nil } }, function()
      kit.say(('"%s" moved to %s'):format(title, target.name), vim.log.levels.INFO)
    end)
  end

  kit.define("refile", { "r" }, "move the heading below another one", function(ctx, target)
    if ctx.buf and require("straps-org.capture").is_open(ctx.buf) then return require("straps-org.capture").move(ctx.buf) end
    local heading, path = kit.need_heading(ctx), kit.path(ctx)
    if type(target) == "table" then return move(ctx, target) end
    local held = kit.hold(ctx)
    M.choose("Move to", function(entry, each)
      return entry.path ~= path or each.row < heading.row or each.row >= heading.subtree_end
    end, function(chosen)
      kit.guard(function()
        local now, problem = held.now("refile")
        move(now or kit.stop(problem), chosen)
      end)
    end, held.drop, path)
  end)

  kit.define("find", { "f" }, "find a heading", function()
    local items, unread = targets.all({ files = true })
    if #items == 0 then kit.stop(unread or index.nothing("no Org file is known, see the option files")) end
    unread = unread or index.unreadable()
    if unread then kit.say(unread) end
    pick.open({ title = "Headings", items = items }, function(item)
      jump.to(item.path, item.address and item.address() or { row = 0 })
    end)
  end)

  kit.define("find_tag", { "F" }, "find a tag", function()
    local unread, counts = index.unread(), {}
    for _, entry in ipairs(index.entries("files")) do
      for _, heading in ipairs(entry.outline.headings) do
        for _, tag in ipairs(heading.tags) do
          counts[tag] = counts[tag] or { count = 0, titles = {} }
          counts[tag].count = counts[tag].count + 1
          if #counts[tag].titles < 40 then table.insert(counts[tag].titles, entry.outline.lines[heading.row + 1]) end
        end
      end
    end
    local items = {}
    for tag, found in vim.spairs(counts) do
      items[#items + 1] = { parts = { { tag, "StrapsOrgTag" }, { ("  %d"):format(found.count), "StrapsOrgDim" } }, tag = tag,
        preview = function() return found.titles, true end }
    end
    if #items == 0 then kit.stop(unread or index.nothing("there are no tags")) end
    unread = unread or index.unreadable()
    if unread then kit.say(unread) end
    pick.open({ title = "Tags", items = items }, function(item) require("straps-org.agenda").commands.match(item.tag) end)
  end)
end

return M
