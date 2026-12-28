local complete = require("straps-org.complete")

local Source = {}
Source.__index = Source

function Source.new() return setmetatable({}, Source) end

function Source.enabled() return vim.bo.filetype == "org" end

function Source.get_trigger_characters() return complete.triggers end

function Source.get_completions(_, context, done)
  done({ items = complete.edits(context.bufnr, context.cursor[1] - 1, context.cursor[2]), is_incomplete_forward = true,
    is_incomplete_backward = true })
end

return Source
