if vim.fn.has("nvim-0.12") == 0 then
  io.stdout:write(("Neovim %s is too old. The straps-org tests need 0.12.\n"):format(tostring(vim.version())))
  os.exit(1)
end

local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local root = vim.fs.dirname(here)
vim.opt.runtimepath = vim.tbl_filter(function(path) return not path:find("orgmode", 1, true) end, vim.opt.runtimepath:get())
vim.opt.runtimepath:prepend(root)
package.path = root .. "/lua/?.lua;" .. package.path

local private = vim.fn.tempname()
for _, name in ipairs({ "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME" }) do vim.env[name] = private .. "/" .. name end
for _, name in ipairs({ "data", "state", "cache", "config" }) do
  assert(vim.startswith(vim.fn.stdpath(name), private), "the tests must not reach the folders of the user")
end

local names = arg[1] and { arg[1] } or { "config", "setup", "date", "inline", "parse", "paths", "change", "structure", "request", "lists", "logbook", "address", "batch", "transfer", "disk", "save", "edit", "refile", "links", "index", "table", "when", "draw", "view", "mirror", "query", "agenda", "clock", "capture", "follow", "source", "export", "complete", "remind", "api", "format", "server", "insert", "limits", "records", "docs", "sessions", "share", "share_model", "tools", "agents", "lanes", "run_blocks", "chords", "unread", "messages", "copies", "frames", "motion", "decimal", "tblfm", "formulas", "columns", "answers", "tutorial", "depends", "plan", "schedule", "schedule_system", "approval", "schedule_run", "checks", "tutorial_agents", "child_neovim", "speed" }
local passed, failed, left_out = 0, 0, 0

local T = {}
function T.eq(expected, actual)
  if not vim.deep_equal(expected, actual) then
    error(("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)), 2)
  end
end
function T.leave_out(reason) error({ left_out = reason }, 0) end
function T.test(name, body)
  if vim.env.ONLY and not name:find(vim.env.ONLY, 1, true) then return end
  local ok, err = xpcall(body, debug.traceback)
  if ok then
    passed = passed + 1
  elseif type(err) == "table" and err.left_out then
    left_out = left_out + 1
    io.stdout:write(("LEFT OUT %s: %s\n"):format(name, err.left_out))
  else
    failed = failed + 1
    io.stdout:write(("FAIL %s\n%s\n"):format(name, err))
  end
end

for _, name in ipairs(names) do assert(loadfile(vim.fs.joinpath(here, name .. ".lua")))(T) end
io.stdout:write(("%d passed, %d failed%s\n"):format(passed, failed, left_out > 0 and (", %d left out"):format(left_out) or ""))
os.exit(failed == 0 and passed > 0 and 0 or 1)
