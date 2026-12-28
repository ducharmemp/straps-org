local complete = require("straps-org.complete")

local Source = {}
Source.__index = Source

function Source.new() return setmetatable({}, Source) end

function Source.is_available() return vim.bo.filetype == "org" end

function Source.get_position_encoding_kind() return "utf-8" end

function Source.get_trigger_characters() return complete.triggers end

function Source.complete(_, params, done)
  local cursor = params.context.cursor
  done({ items = complete.edits(params.context.bufnr, cursor.row - 1, cursor.col - 1), isIncomplete = true })
end

return Source
