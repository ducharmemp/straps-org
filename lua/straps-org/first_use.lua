return function(name)
  return setmetatable({}, { __index = function(_, key) return require("straps-org." .. name)[key] end })
end
