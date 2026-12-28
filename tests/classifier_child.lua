return [[
  _G.entries, _G.review = require("straps_classifier.entries"), require("straps.permission_review")
  _G.approve_call = _G.approve_call or entries.approve_call
  _G.approved = {}
  function entries.approve_call(bufnr, name, input)
    _G.approved[#_G.approved + 1] = { bufnr, name, input }
    return _G.approve_call(bufnr, name, input)
  end
  function _G.allowances()
    local held = 0
    for _, each in ipairs(_G.approved) do
      local before = registry.set_active_scope(each[1])
      held = held + (entries.has_allowance(unpack(each)) and 1 or 0)
      registry.set_active_scope(before)
    end
    return { #_G.approved, held }
  end
]]
