local M = {}

local function part(name)
  local ok, module = pcall(require, "straps_classifier" .. name)
  return ok and type(module) == "table" and module or nil
end

local function options()
  local classifier = package.loaded["straps_classifier"]
  if type(classifier) ~= "table" or not classifier.installed then return nil, nil end
  local ok, now = pcall(classifier.effective)
  return classifier, ok and type(now) == "table" and type(now.best_effort) == "table" and now.best_effort or {}
end

function M.missing()
  local classifier, now = options()
  if not classifier then return "straps-classifier is not installed" end
  if now.auto ~= true then return "straps-classifier is not in auto mode" end
end

function M.unfit()
  local missing = M.missing()
  if missing then return missing end
  local called, status = pcall(package.loaded["straps_classifier"].status)
  if not called or type(status) ~= "table" then return "the state of straps-classifier cannot be read: " .. tostring(status) end
  local judges = { { "the classifier", status }, { "the second judge of the classifier", status.second_judge } }
  for _, each in ipairs(judges) do
    local name, judge = each[1], each[2]
    if type(judge) == "table" then
      if not judge.model then return name .. " has no model" end
      if not judge.api_key then
        return ("%s has no API key%s. A key that is only in the environment of a shell is not known to the timer"):format(name,
          (judge.api_key_error or judge.error) and " (" .. tostring(judge.api_key_error or judge.error) .. ")" or "")
      end
    end
  end
  local review = require("straps.permission_review")
  if review.mode() ~= "deferred" then return 'the option permission_review of Straps is not "deferred"' end
  if not (part(".presence") and part(".entries")) then return "straps-classifier is too old, because it has no away mode" end
end

function M.keeps_objections_from_phone()
  local _, now = options()
  return now ~= nil and now.objections == "agent"
end

function M.set_away(session, is_away) part(".presence").set(session, is_away) end

function M.has_stopped(session)
  local entries = part(".entries")
  return entries ~= nil and entries.braked(session) == true
end

function M.approve_call(scope, input)
  local entries = options() and part(".entries")
  if not entries then return nil end
  local ok, remove = pcall(entries.approve_call, scope, "bash", input)
  if not ok then return nil end
  return function() pcall(remove) end
end

local function name_of(judge)
  return type(judge) == "table" and judge.model and ("%s (%s)"):format(judge.model, judge.adapter or judge.name) or nil
end

function M.judges()
  if M.missing() then return nil end
  local ok, status = pcall(package.loaded["straps_classifier"].status)
  if not ok or type(status) ~= "table" then return nil end
  return name_of(status), name_of(status.second_judge)
end

return M
