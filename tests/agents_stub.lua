local M = {}

local function heading(stars, state, title, id, more)
  local out = { ("%s %s %s"):format(stars, state, title), ":PROPERTIES:", ":ID: " .. id, ":AGENT: " .. title .. " 7k2m" }
  vim.list_extend(out, more or {})
  out[#out + 1] = ":END:"
  return out
end

M.files = { ["work.org"] = vim.iter({
  heading("*", "DOING", "Parser and edits", "run", { ":BUDGET: 200000" }), { "- [X] Hash each subtree", "- [-] Report the change", "- [ ] Retry once" },
  heading("*", "DOING", "Check the packaged build", "ask"), { "The check builds the grammar." },
  heading("**", "TODO", "Read the log", "sub"), { "Text of the child." },
  heading("*", "DOING", "Choose a name", "question"),
  heading("*", "REVIEW", "Split the module", "done"), { "- [X] Move the files", "- [X] Rename" },
  heading("*", "DONE", "Write the notes", "ended"),
  heading("*", "DOING", "Fetch the pages", "broken"),
  heading("*", "TODO", "Sort the list", "halted"),
  heading("*", "DOING", "Old work", "away", { ":AGENT_REQUESTS: 900", ":AGENT_INPUT_TOKENS: 40000", ":AGENT_OUTPUT_TOKENS: 1200" }),
  { "* TODO Your own heading" },
}):flatten():totable() }

M.live = [[{
  run = { session = 101, phase = "running", seconds = 2290, usage = { requests = 9, input = 110000, output = 8000 }, complete = false },
  ask = { session = 102, phase = "waiting", seconds = 130, usage = { requests = 3, input = 11000, output = 900 }, complete = true,
    request = { kind = "permission", id = 7, title = "Run a shell command", text = "nix flake check\n--print-build-logs", answerable = true } },
  sub = { session = 103, phase = "running", seconds = 12, usage = { requests = 1, input = 700, output = 20 }, complete = true },
  question = { session = 104, phase = "waiting", seconds = 60, usage = { requests = 1, input = 2000, output = 100 }, complete = true,
    request = { kind = "question", title = "The agent waits for an answer", text = "", answerable = false } },
  done = { session = 105, phase = "finished", usage = { requests = 12, input = 40000, output = 1600 }, complete = true },
  ended = { session = 106, phase = "finished", usage = { requests = 2, input = 3000, output = 160 }, complete = true },
  broken = { session = 107, phase = "failed", usage = { requests = 1, input = 900, output = 0 }, complete = false },
  halted = { session = 108, phase = "stopped", usage = { requests = 4, input = 9000, output = 400 }, complete = false },
}]]

function M.load(child, more)
  child.lua([==[
    _G.live = loadstring("return " .. ...)()
    _G.asked_for, _G.kids, _G.work = {}, { [101] = 3 }, { [101] = "edit" }
    local now = os.date("*t")
    local midnight = os.time({ year = now.year, month = now.month, day = now.day, hour = 0 })
    _G.ended_at = { done = midnight + 180, ended = midnight - 3 * 86400 + 3600, broken = midnight + 60, halted = midnight + 120 }
    local agents, sessions = require("straps-org.agents"), require("straps-org.sessions")
    local limits, records = require("straps-org.limits"), require("straps-org.records")
    agents.of = function(id)
      table.insert(_G.asked_for, id)
      local now, record = _G.live[id], records.of_id(id)
      return now and record and vim.tbl_extend("force", now, { name = record.name, file = record.file }) or now
    end
    agents.seen_by = function(is_seen) _G.is_seen = is_seen end
    sessions.children = function(session)
      local out = {}
      for index = 1, _G.kids[session] or 0 do out[index] = session * 10 + index end
      return out
    end
    sessions.running = function() return true end
    sessions.parent = function() return nil end
    sessions.work = function(session) return _G.work[session] end
    for _, record in ipairs(records.all()) do records.close(record.session) end
    for id, now in pairs(_G.live) do
      local file = vim.fn.getcwd() .. "/work.org"
      local path = vim.iter(require("straps-org.index").find_id(id)):find(function(place)
        return place.heading and vim.fs.dirname(place.path) == vim.fs.dirname(vim.uv.fs_realpath(file) or file)
      end)
      records.open({ session = now.session, id = id, name = (path and path.heading.title or id) .. " 7k2m", file = path and path.path or file, phase = now.phase,
        finished = _G.ended_at[id] })
    end
    local budget = { budget = 200000 }
    limits.set(101, budget)
    limits.spend(101, 118000)
    function _G.say(id, now)
      _G.live[id] = now
      vim.api.nvim_exec_autocmds("User", { pattern = "StrapsOrgAgent", modeline = false, data = { id = id } })
    end
  ]==], more or M.live)
  child.settle()
end

return M
