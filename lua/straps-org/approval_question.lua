local approval = require("straps-org.approval")
local classifier = require("straps-org.classifier")
local limits = require("straps-org.limits")
local schedule = require("straps-org.schedule")
local sessions = require("straps-org.sessions")

local M = {}

local JUDGED_BYTES = 2000

local UNCHECKED = { "spawn", "spawn_wait", "send_message" }

local function tool_warnings(view, fact, warning)
  local held, rows = view.limits, {}
  if limits.includes(held, "exec") or limits.includes(held, "lua") then
    rows[1] = warning("Commands and Lua can change everything that you can change. The classifier reads their text before they run, and "
      .. "nothing checks what they do after that")
  end
  if held.tools and held.tools.lua == true then
    rows[#rows + 1] = warning("lua also covers definitions for the session (registry_define). The classifier asks about them")
  end
  local unchecked = vim.tbl_filter(function(name) return limits.permits(held, name) end, UNCHECKED)
  if #unchecked > 0 then
    rows[#rows + 1] = warning(("The classifier does not check calls of %s"):format(table.concat(unchecked, ", ")))
  end
  if not limits.permits(held, "read_file") then
    rows[#rows + 1] = warning("TOOLS does not allow read_file, so the agent cannot read other files")
  end
  if limits.permits(held, "org_read") then
    rows[#rows + 1] = fact("Notes", "later runs are told to read the notes in the log of this heading, also those of earlier runs")
  else
    rows[#rows + 1] = warning("TOOLS does not allow org_read, so the agent cannot read the notes of earlier runs")
  end
  return rows
end

function M.why_not()
  local timer = require("straps-org.timer")
  if timer.starts_runs() then return nil end
  return timer.is_possible() and "The timer for unattended runs is off, so nothing starts by itself until :Org schedule on"
    or "Unattended runs are not possible on this system, because neither systemd nor launchd was found"
end

local function judge_words(judge, second)
  return ("%s checks the calls of the agent before they run%s. %s the call, your messages in the session, files that the agent wrote, "
    .. "and rules from AGENTS.md and CLAUDE.md"):format(judge, second and (", and %s checks the risky ones"):format(second) or "",
    second and "Both see" or "It sees")
end

function M.rows(view, fact, warning)
  local about, rows = view.scheduled, {}
  if about.approval_ended then rows[1] = warning("The approval ended, because " .. about.approval_ended) end
  if view.approval_problem then
    rows[#rows + 1] = warning("This heading cannot be approved for unattended runs: " .. view.approval_problem)
    return rows
  end
  local unattended, why_not = require("straps-org.unattended"), M.why_not()
  local count, has_phone = schedule.runs_in_a_week(about), sessions.has_phone()
  local judge, second = classifier.judges()
  rows[#rows + 1] = why_not and warning(why_not) or fact("Starts", schedule.next_start(about))
  rows[#rows + 1] = fact("Per week", ("at most %d %s with %d tokens each"):format(count, count == 1 and "run" or "runs",
    view.limits.budget))
  rows[#rows + 1] = fact("Longest", ("%d minutes of work"):format(unattended.WORK / 60)
    .. (has_phone and (", and %d hours of waiting for your answers"):format(unattended.WAIT / 3600) or ""))
  rows[#rows + 1] = fact("Phone", has_phone and "paired. It gets the questions of the run"
    or "none is paired. What needs a yes from you is declined")
  if has_phone and classifier.keeps_objections_from_phone() then
    rows[#rows + 1] = warning('Objections of the classifier do not reach the phone, because best_effort.objections is "agent"')
  end
  if judge then rows[#rows + 1] = fact(second and "Judges" or "Judge", judge_words(judge, second)) end
  local unfit = classifier.unfit()
  if unfit then rows[#rows + 1] = warning("No run would start now, because " .. unfit) end
  rows[#rows + 1] = warning("The agent works in this folder itself and not in a copy. The classifier can be wrong")
  vim.list_extend(rows, tool_warnings(view, fact, warning))
  if view.judged_bytes > JUDGED_BYTES then
    rows[#rows + 1] = warning(("The classifier reads only the first %d bytes of the request, and the text of this heading ends at byte "
      .. "%d. Put limits such as \"do not push\" at its start"):format(JUDGED_BYTES, view.judged_bytes))
  end
  local folder, problem = approval.folder(view.directory)
  rows[#rows + 1] = folder and fact("Ends", "if one of these is different on its date: this text, its limits, whether its notes go into the "
    .. "usual drawer, its file, its ID, the instruction files of the folder, or its .straps.lua. A new file counts too"
    .. (#folder.files > 0 and ". Now there: " .. table.concat(folder.files, ", ") or "")) or warning(problem)
  return rows
end

function M.keys(view)
  if not view.is_unattended or view.approval_problem then return nil end
  local about = view.scheduled
  local is_approved, asks = about.is_approved, about.is_due and not about.starts_alone
  local first = is_approved and { "w", "withdraw" } or { "a", "approve", whole = true }
  local keys = { first, { "s", "start now", whole = true }, { "n", "no" } }
  if asks then keys[#keys + 1] = { "l", "later" } end
  return { title = is_approved and "Approved for unattended runs" or "Approve for unattended runs", keys = keys,
    does = (is_approved and "This heading is approved. w withdraws the approval. "
      or "a lets this agent start by itself on its dates, also while nobody is here. ")
      .. "s starts it now, and you answer its questions here. " .. (asks and schedule.no_or_later(about) or "n changes nothing") }
end

return M
