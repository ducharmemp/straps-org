local disk = require("straps-org.disk")
local messages = require("straps-org.messages")
local notifier = require("straps-org.notifier")
local schedule = require("straps-org.schedule")

local M = {}
local api, fn, uv = vim.api, vim.fn, vim.uv

M.LIMIT, M.OUTER, M.OUTER_RUN, M.PROGRAM = 60, 120, 190 * 60, 10000
M.SETUP, M.STEP, M.TRIES, M.NOTIFY = 5000, 50, 20, 5000
function M.program_path() return vim.v.progpath end
function M.system_name() return uv.os_uname().sysname end
function M.user() return uv.getuid() end

local MINUTES = 10
local LATE = (2 * MINUTES + 5) * 60
local LONGEST_CRON, LARGEST_WRAPPER = 990, 1048576
local STORE_FOLDER = "/nix/store/[%w%.%+%-_%?=]+/bin"
local MARKER = "Written by straps-org. :Org schedule off removes this file."
local NAME, RUN = "straps-org", "straps-org-run"
local KEPT = { "PATH", "NVIM_APPNAME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "TZ" }
local WATCH = '"$0" "$@" & n=$!; i=0; while kill -0 $n 2>/dev/null; do [ $i -ge %d ] && kill -9 $n; i=$((i+1)); sleep 1; done; wait $n'
local BEGAN = "lua local d = vim.fn.stdpath('state') .. '/straps-org' vim.fn.mkdir(d, 'p') "
  .. "vim.fn.writefile({ tostring(os.time()) }, d .. '/%s.began')"
local CALL = "lua local ok, problem = pcall(function() require('straps-org.%s').%s() end) "
  .. "if not ok then io.stderr:write(tostring(problem)) vim.cmd('cquit') end"

local function shown(path) return fn.fnamemodify(path, ":~") end
local function say(text, level) messages.show("Org: " .. text, level) end
local function kept_at(name) return vim.fs.joinpath(fn.stdpath("state"), "straps-org", name) end
local function time_text(time) return os.date("%Y-%m-%d %H:%M", time) end
local function words(argv) return table.concat(argv, " ") end

local function read(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  return text
end

local function write(path, text)
  if not pcall(fn.mkdir, vim.fs.dirname(path), "p") then return nil, vim.fs.dirname(path) .. " cannot be made" end
  local beside = ("%s.%d"):format(path, uv.os_getpid())
  local file, problem = io.open(beside, "wb")
  if not file then return nil, problem end
  local written, reason = file:write(text)
  local closed, late = file:close()
  if written and closed then written, reason = uv.fs_rename(beside, path) else reason = reason or late end
  if written and closed then return true end
  uv.fs_unlink(beside)
  return nil, reason
end

local function call(argv)
  local ok, result = pcall(function() return vim.system(argv, { text = true, timeout = M.PROGRAM }):wait() end)
  if not ok then return { code = -1, text = tostring(result) } end
  local text = vim.trim((result.stderr or "") .. "\n" .. (result.stdout or ""))
  if result.code == 124 and result.signal ~= 0 then text = ("no answer in %d seconds"):format(M.PROGRAM / 1000) end
  return { code = result.code, text = text, out = result.stdout or "" }
end

local function failure(argv, result)
  return ("%s ended with code %d: %s"):format(words(argv), result.code, result.text ~= "" and result.text or "no text")
end

local function lasting_path()
  local folders = vim.split(vim.env.PATH or "", ":", { plain = true, trimempty = true })
  local lasting = vim.tbl_filter(function(folder) return not vim.startswith(folder, "/nix/store/") end, folders)
  return table.concat(#lasting > 0 and lasting or folders, ":")
end

local function follow(program, found)
  found = found or { folders = "", text = "", paths = {} }
  local path = uv.fs_realpath(program)
  local stat = path and uv.fs_stat(path)
  if not stat or stat.size > LARGEST_WRAPPER or found.paths[path] then return found end
  local text = read(path) or ""
  found.paths[path], found.text = true, found.text .. text
  for folder in text:gmatch(STORE_FOLDER) do found.folders = found.folders .. ":" .. folder end
  for _, name in ipairs({ "/nvim", "/%.nvim%-wrapped" }) do
    for inner in text:gmatch("/[%w%.%+%-_%?=/]+" .. name) do follow(inner, found) end
  end
  return found
end

local function leads_to(program, other)
  local first, second = uv.fs_realpath(program), uv.fs_realpath(other)
  return first == second or second ~= nil and follow(program).paths[second] == true
end

function M.this_neovim()
  local program, manifest = M.program_path(), vim.env.NVIM_SYSTEM_RPLUGIN_MANIFEST or ""
  local wrapper = vim.fs.joinpath(vim.fs.dirname(manifest), "bin", "nvim")
  return manifest ~= "" and follow(wrapper).text:find(program, 1, true) and wrapper or program
end

local function own_image()
  local image, folder = vim.env.APPIMAGE, vim.env.APPDIR
  if not image or not folder or folder == "" or not vim.startswith(M.this_neovim(), folder .. "/") then return nil end
  return vim.startswith(image, "/") and fn.executable(image) == 1 and image or nil
end

local function in_path(name)
  local stored
  for _, folder in ipairs(vim.split(vim.env.PATH or "", ":", { plain = true, trimempty = true })) do
    local path = vim.fs.joinpath(folder, name)
    if vim.startswith(path, "/") and fn.executable(path) == 1 then
      if not vim.startswith(path, "/nix/store/") then return path end
      stored = stored or path
    end
  end
  return nil, stored
end

function M.nvim()
  local lasting, stored = in_path("nvim")
  return lasting or stored or own_image() or M.this_neovim()
end

local function command_for(mark, module, name)
  return { M.nvim(), "--headless", "-n", "-i", "NONE", "--cmd", BEGAN:format(mark), "-c", "setfiletype org",
    "-c", CALL:format(module, name) }
end

function M.command() return command_for("timer", "schedule", "check") end
function M.run_command() return command_for("run", "unattended", "run") end

local function kept_environment(names)
  return vim.tbl_map(function(name) return { name, name == "PATH" and lasting_path() or vim.env[name] } end,
    vim.tbl_filter(function(name) return vim.env[name] ~= nil and vim.env[name] ~= "" end, names))
end

local function in_unit(text) return '"' .. text:gsub('[\\"]', "\\%0"):gsub("%%", "%%%%") .. '"' end
local function in_plist(text) return (text:gsub("[&<>]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" })) end
local function in_shell(text) return "'" .. text:gsub("'", "'\\''") .. "'" end

local function service(description, argv, limit)
  local lines = { "# " .. MARKER, "[Unit]", "Description=" .. description, "", "[Service]", "Type=oneshot" }
  for _, each in ipairs(kept_environment(KEPT)) do lines[#lines + 1] = "Environment=" .. in_unit(each[1] .. "=" .. each[2]) end
  argv[1] = ":" .. argv[1]
  lines[#lines + 1] = "ExecStart=" .. table.concat(vim.tbl_map(in_unit, argv), " ")
  vim.list_extend(lines, { "TimeoutStartSec=" .. limit, "TimeoutStopSec=10", "" })
  return table.concat(lines, "\n")
end

local TIMER = table.concat({ "# " .. MARKER, "[Unit]", "Description=Look for scheduled tasks of straps-org every 10 minutes", "", "[Timer]",
  "OnCalendar=*:0/" .. MINUTES, "", "[Install]", "WantedBy=timers.target", "" }, "\n")

local function watched(argv, limit) return vim.list_extend({ "/bin/sh", "-c", WATCH:format(limit or M.OUTER) }, argv) end

local function plist(name, argv)
  local lines = { '<?xml version="1.0" encoding="UTF-8"?>', "<!-- " .. MARKER .. " -->",
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">', '<plist version="1.0">',
    "<dict>", "  <key>Label</key>", "  <string>" .. name .. "</string>", "  <key>ProgramArguments</key>", "  <array>" }
  for _, each in ipairs(argv) do lines[#lines + 1] = "    <string>" .. in_plist(each) .. "</string>" end
  vim.list_extend(lines, { "  </array>", "  <key>EnvironmentVariables</key>", "  <dict>" })
  for _, each in ipairs(kept_environment(KEPT)) do
    vim.list_extend(lines, { "    <key>" .. each[1] .. "</key>", "    <string>" .. in_plist(each[2]) .. "</string>" })
  end
  lines[#lines + 1] = "  </dict>"
  if name == NAME then
    vim.list_extend(lines, { "  <key>StartCalendarInterval</key>", "  <array>" })
    for minute = 0, 59, MINUTES do lines[#lines + 1] = ("    <dict><key>Minute</key><integer>%d</integer></dict>"):format(minute) end
    lines[#lines + 1] = "  </array>"
  end
  vim.list_extend(lines, { "</dict>", "</plist>", "" })
  return table.concat(lines, "\n")
end

function M.cron_line()
  local names = vim.list_extend(vim.list_slice(KEPT), { "DBUS_SESSION_BUS_ADDRESS" })
  local set = vim.tbl_map(function(each) return in_shell(each[1] .. "=" .. each[2]) end, kept_environment(names))
  local limit = in_path("timeout")
  local argv = limit and vim.list_extend({ limit, "-k", "10", tostring(M.OUTER) }, M.command()) or watched(M.command())
  local line = table.concat(vim.list_extend(vim.list_extend({ "env" }, set), vim.tbl_map(in_shell, argv)), " ")
  return ("*/%d * * * * %s"):format(MINUTES, (line:gsub("%%", "\\%%")))
end

local function home() return vim.fs.normalize("~") end

local function unit_folders()
  local own = vim.env.XDG_CONFIG_HOME
  local usual = vim.fs.joinpath(home(), ".config", "systemd", "user")
  local other = own and vim.startswith(own, "/") and vim.fs.joinpath(vim.fs.normalize(own), "systemd", "user") or usual
  return other ~= usual and { other, usual } or { usual }
end

local function unit_paths(folder)
  return vim.tbl_map(function(name) return vim.fs.joinpath(folder, name) end, { NAME .. ".service", NAME .. ".timer", RUN .. ".service" })
end

local function plist_path(name) return vim.fs.joinpath(home(), "Library", "LaunchAgents", name .. ".plist") end
local function domain() return "gui/" .. M.user() end
local function is_mac() return M.system_name() == "Darwin" end

local function is_own(path) return (read(path) or ""):find(MARKER, 1, true) ~= nil end

local function places()
  if is_mac() then return { plist_path(NAME), plist_path(RUN) } end
  local out = {}
  for _, folder in ipairs(unit_folders()) do vim.list_extend(out, unit_paths(folder)) end
  return out
end

local function own_files() return vim.tbl_filter(is_own, places()) end

local function is_for_run(path) return vim.startswith(vim.fs.basename(path), RUN) end

local function has_check_files(files)
  return #vim.tbl_filter(function(path) return not is_for_run(path) end, files) >= (is_mac() and 1 or 2)
end

function M.starts_runs()
  local files = own_files()
  return has_check_files(files) and vim.iter(files):any(is_for_run)
end

function M.is_possible() return fn.executable(is_mac() and "launchctl" or "systemctl") == 1 end

local function in_store(path)
  while not uv.fs_lstat(path) and vim.fs.dirname(path) ~= path do path = vim.fs.dirname(path) end
  return vim.startswith(uv.fs_realpath(path) or path, "/nix/store/")
end

local function refusal(path)
  local link = uv.fs_readlink(path)
  if in_store(path) then return shown(path) .. " leads into the Nix store, so Nix manages it. Nothing was changed" end
  if link then return ("%s is a link to %s. straps-org does not change links, so nothing was changed"):format(shown(path), link) end
  if uv.fs_lstat(path) and not is_own(path) then
    return shown(path) .. " is there already, and straps-org did not write it. Nothing was changed"
  end
end

local ASKED = { "systemctl", "--user", "show", "--property=Version", "--property=UnitPath" }
local MANAGER = { "systemctl", "--user", "show-environment" }

local function manager_folder()
  local result = call(MANAGER)
  if result.code ~= 0 then return nil end
  local own = ("\n" .. result.out):match("\nXDG_CONFIG_HOME=([^\n]*)")
  if not own or own == "" then return unit_folders()[#unit_folders()] end
  return vim.startswith(own, "/") and vim.fs.joinpath(vim.fs.normalize(own, { expand_env = false }), "systemd", "user") or nil
end

local function missing_folder(folders)
  local own = manager_folder()
  if own and not vim.tbl_contains(folders, own) then
    return nil, ("systemd reads its units from %s, and this Neovim has another XDG_CONFIG_HOME"):format(shown(own))
  end
  own = own or folders[#folders]
  if uv.fs_stat(own) then return nil, "systemd reads no units from " .. shown(own) end
  return own, nil, (". systemd did not list the folder %s, so it can have another XDG_CONFIG_HOME than this Neovim"):format(shown(own))
end

local function unit_folder()
  if fn.executable("systemctl") == 0 then return nil, "systemctl was not found" end
  local result = call(ASKED)
  if result.code ~= 0 then return nil, failure(ASKED, result) end
  local read_by = " " .. (result.out:match("UnitPath=([^\n]*)") or "") .. " "
  local folders = unit_folders()
  local found = vim.iter(folders):find(function(folder) return read_by:find(" " .. folder .. " ", 1, true) ~= nil end)
  if found then return found end
  return missing_folder(folders)
end

local function loaded(name) return { "launchctl", "print", domain() .. "/" .. name } end
local function remove(name) return { "launchctl", "bootout", domain() .. "/" .. name } end
local ENABLE = { "systemctl", "--user", "enable", "--now", NAME .. ".timer" }
local DISABLE = { "systemctl", "--user", "disable", "--now", NAME .. ".timer" }
local RELOAD = { "systemctl", "--user", "daemon-reload" }
local RESET = { "systemctl", "--user", "reset-failed", NAME .. ".service", RUN .. ".service" }
local RUN_STATE = { "systemctl", "--user", "show", RUN .. ".service", "--property=ActiveState" }

local function is_loaded(name) return call(loaded(name or NAME)).code == 0 end

local function is_at_work()
  if is_mac() then return (call(loaded(RUN)).out or ""):find("state = running", 1, true) ~= nil end
  local out = call(RUN_STATE).out or ""
  return out:find("ActiveState=activating", 1, true) ~= nil or out:find("ActiveState=active", 1, true) ~= nil
end

local function start_run()
  return is_mac() and { "launchctl", "kickstart", domain() .. "/" .. RUN }
    or { "systemctl", "--user", "start", "--no-block", RUN .. ".service" }
end

local function plan_for()
  if is_mac() then
    if fn.executable("launchctl") == 0 then return nil, "launchctl was not found" end
    local commands, files = {}, { { path = plist_path(NAME), text = plist(NAME, watched(M.command())) },
      { path = plist_path(RUN), text = plist(RUN, watched(M.run_command(), M.OUTER_RUN)) } }
    if is_at_work() then return nil, nil, "an unattended run works now. Run this command again when it has ended" end
    for position, name in ipairs({ NAME, RUN }) do
      if is_loaded(name) then commands[#commands + 1] = remove(name) end
      commands[#commands + 1] = { "launchctl", "bootstrap", domain(), files[position].path }
    end
    commands[#commands + 1] = { "launchctl", "kickstart", domain() .. "/" .. NAME }
    return { files = files, commands = commands }
  end
  local folder, problem, hint = unit_folder()
  if not folder then return nil, problem end
  local paths = unit_paths(folder)
  local check = service("Look for scheduled tasks of straps-org that are due", M.command(), M.OUTER)
  local run = service("Run a scheduled task of straps-org that the user approved", M.run_command(), M.OUTER_RUN)
  return { hint = hint, files = { { path = paths[1], text = check }, { path = paths[2], text = TIMER }, { path = paths[3], text = run } },
    commands = { RELOAD, ENABLE, { "systemctl", "--user", "start", "--no-block", NAME .. ".service" } } }
end

local function unfit()
  for _, each in ipairs(kept_environment(KEPT)) do
    if each[2]:find("%c") then return each[1] .. " has a line break or another control character, so it cannot be written into a file" end
  end
end

local function state_now()
  local files = own_files()
  if #files == 0 then return { files = files, is_on = false } end
  if is_mac() then return { files = files, is_on = is_loaded() } end
  local argv = { "systemctl", "--user", "show", NAME .. ".timer", "--property=ActiveState" }
  local result = call(argv)
  if result.code ~= 0 then return { files = files, is_on = false, problem = failure(argv, result) } end
  return { files = files, is_on = result.out:find("ActiveState=active", 1, true) ~= nil }
end

local function what_is_there()
  local now = state_now()
  if #now.files == 0 then return "No file of the timer is there" end
  local timer = now.is_on and "the timer runs" or now.problem and "it is not known whether the timer runs" or "the timer does not run"
  return ("Now there: %s, and %s. :Org schedule off removes this"):format(table.concat(vim.tbl_map(shown, now.files), " and "), timer)
end

local function run_command(argv)
  local result = call(argv)
  if argv[2] == "bootstrap" then
    for _ = 1, M.TRIES do
      if result.code == 0 then break end
      vim.wait(M.STEP * 5)
      result = call(argv)
    end
  end
  if argv[2] == "bootout" and result.code ~= 0 then
    for _ = 1, M.TRIES do
      if not is_loaded(vim.fs.basename(argv[3])) then return true end
      vim.wait(M.STEP * 5)
    end
  end
  return result.code == 0 or nil, failure(argv, result)
end

local function turn_on(plan)
  local function half(problem)
    say(("the timer was not turned on completely. %s%s. %s"):format(problem, plan.hint or "", what_is_there()), vim.log.levels.ERROR)
  end
  for _, file in ipairs(plan.files) do
    local problem = refusal(file.path)
    if problem then return say(problem) end
  end
  for _, file in ipairs(plan.files) do
    local done, problem = write(file.path, file.text)
    if not done then return half(("%s could not be written: %s"):format(shown(file.path), tostring(problem))) end
  end
  for _, argv in ipairs(plan.commands) do
    local done, problem = run_command(argv)
    if not done then return half(problem) end
  end
  say(("the timer is on and looks every %d minutes. The first check runs now. :Org schedule status shows its result"):format(MINUTES),
    vim.log.levels.INFO)
end

function M.notice()
  local usual = vim.env.PATH
  vim.env.PATH = lasting_path() .. follow(M.nvim()).folders
  local ok, program, problem = pcall(function() return notifier.program(), notifier.display_problem() end)
  vim.env.PATH = usual
  if not ok then return nil, "It is not known which program shows notifications: " .. tostring(program) end
  if not program then return nil, (notifier.missing():gsub("^n", "N")) end
  return "Notifications go through " .. program .. (program == "busctl" and ", which is part of systemd." or "."), problem
end

local function warnings(warning)
  local rows, this, found = {}, M.this_neovim(), M.nvim()
  local is_packed = vim.env.APPIMAGE ~= nil or vim.env.SNAP ~= nil
  if not is_packed and not leads_to(found, this) then
    rows[#rows + 1] = warning(("The timer starts %s. This Neovim runs from %s"):format(found, this))
  end
  if vim.startswith(found, "/nix/store/") then
    rows[#rows + 1] = warning("The timer starts Neovim from the Nix store, because PATH has no other nvim. An update or a cleanup of the "
      .. "store can remove this Neovim. Then run :Org schedule on again")
  end
  local notice, problem = M.notice()
  if problem then rows[#rows + 1] = warning(problem) end
  if notice then rows[#rows + 1] = { { " " .. notice } } end
  return rows
end

local function rows_of(plan, warning)
  local rows = warnings(warning)
  for _, file in ipairs(plan.files) do
    rows[#rows + 1] = { { (uv.fs_lstat(file.path) and " Replaces " or " Writes ") .. file.path, "StrapsOrgTitle" } }
    for _, line in ipairs(vim.split(vim.trim(file.text), "\n")) do rows[#rows + 1] = { { "   " .. line } } end
  end
  rows[#rows + 1] = { { " Runs", "StrapsOrgTitle" } }
  for _, argv in ipairs(plan.commands) do rows[#rows + 1] = { { "   " .. words(argv) } } end
  return rows
end

local function show_cron(steps, reason)
  local line = M.cron_line()
  local rows = vim.list_extend({ steps.warning(reason) }, warnings(steps.warning))
  if line:find("DBUS_SESSION_BUS_ADDRESS=", 1, true) then
    rows[#rows + 1] = steps.warning("The line holds the address of your desktop session. If notifications fail after a new login, "
      .. "run :Org schedule on again and replace the line")
  end
  if #line > LONGEST_CRON then
    rows[#rows + 1] = steps.warning("Some versions of cron refuse lines with 1000 characters or more. Then write the part from env on "
      .. "into a script, with % in place of \\%, and name the script in the crontab")
  end
  rows[#rows + 1] = { { "   " .. line } }
  steps.ask(rows, { title = "Timer for scheduled tasks",
    does = "Nothing is written here. To use cron, run crontab -e and add this line. To turn it off, remove the line",
    keys = { { "c", "copy the line" } }, on_answer = steps.guarded(function(key)
      if key ~= "c" then return end
      fn.setreg('"', line)
      if fn.has("clipboard") == 1 then pcall(fn.setreg, "+", line) end
      say("the line for crontab -e is copied. p puts it into a buffer", vim.log.levels.INFO)
    end) })
end

function M.on()
  if not require("straps-org.sessions").available() then return say("Straps is missing or too old, so no scheduled task can start") end
  local problem = unfit()
  if problem then return say(problem) end
  local steps = require("straps-org.agents").steps
  local plan, reason, refused = plan_for()
  if refused then return say(refused) end
  if not plan then return show_cron(steps, reason) end
  for _, file in ipairs(plan.files) do
    problem = refusal(file.path)
    if problem then return say(problem) end
  end
  steps.ask(rows_of(plan, steps.warning), { title = "Timer for scheduled tasks",
    does = ("Yes writes these files and runs these commands. Then the system looks every %d minutes for tasks that are due. "
      .. "It tells you, and it starts an agent only for a heading that you approved for unattended runs"):format(MINUTES),
    keys = { { "y", "yes", whole = true }, { "n", "no" } },
    on_answer = steps.guarded(function(key) if key == "y" then turn_on(plan) end end) })
end

local function commands_off(files, works)
  if is_mac() then
    local names = vim.tbl_filter(function(name) return not (works and name == RUN) and is_loaded(name) end, { NAME, RUN })
    return vim.tbl_map(remove, names)
  end
  return vim.iter(files):any(function(path) return vim.endswith(path, ".timer") end) and { DISABLE } or {}
end

function M.off()
  local files = own_files()
  local others = vim.tbl_filter(function(path) return uv.fs_lstat(path) ~= nil and not is_own(path) end, places())
  local left = #others > 0 and (". Not from straps-org, so left as it is: " .. table.concat(vim.tbl_map(shown, others), ", ")) or ""
  if #files == 0 then
    return say("no timer of straps-org is here" .. left .. ". A line for cron is removed with crontab -e", vim.log.levels.INFO)
  end
  for _, path in ipairs(files) do
    if uv.fs_readlink(path) or in_store(path) then return say(refusal(path)) end
  end
  local works = vim.iter(files):any(is_for_run) and is_at_work()
  for _, argv in ipairs(commands_off(files, works)) do
    local done, problem = run_command(argv)
    if not done then
      return say(("the timer could not be turned off. %s. %s. See :help straps-org-timer-remove"):format(problem, what_is_there()),
        vim.log.levels.ERROR)
    end
  end
  local kept = vim.tbl_filter(function(path) return works and is_for_run(path) end, files)
  files = vim.tbl_filter(function(path) return not vim.list_contains(kept, path) end, files)
  for _, path in ipairs(files) do
    local done, problem = uv.fs_unlink(path)
    if not done then
      return say(("%s could not be removed: %s. %s"):format(shown(path), problem, what_is_there()), vim.log.levels.ERROR)
    end
  end
  for _, name in ipairs({ "timer.json", "timer.began", "run.json", "run.began" }) do
    if not (works and name == "run.began") then uv.fs_unlink(kept_at(name)) end
  end
  local reload = not is_mac() and call(RELOAD) or { code = 0 }
  if reload.code ~= 0 then left = left .. ". " .. failure(RELOAD, reload) end
  if not is_mac() then call(RESET) end
  if works then
    left = (". The unattended run that works now goes on to its end, so %s stays. Run :Org schedule off again after the run to remove it")
      :format(table.concat(vim.tbl_map(shown, kept), ", ")) .. left
  end
  say("the timer is off" .. (#files > 0 and ". Removed: " .. table.concat(vim.tbl_map(shown, files), ", ") or "") .. left,
    vim.log.levels.INFO)
end

local function last_of(name)
  local value = disk.read_json(kept_at(name .. ".json"))
  return value and type(value.at) == "number" and value or nil, tonumber(vim.trim(read(kept_at(name .. ".began")) or ""))
end

local function unit_result(name)
  if is_mac() then return "" end
  local result = call({ "systemctl", "--user", "show", (name or NAME) .. ".service", "--property=Result", "--property=ExecMainStatus" })
  if result.code ~= 0 then return "" end
  return " systemd says: " .. table.concat(vim.split(vim.trim(result.out), "\n"), ", ") .. "."
end

local function count(number, one, many) return ("%d %s"):format(number or 0, number == 1 and one or many) end

local function add_runs(lines, problems, now, time)
  if now.is_on and has_check_files(now.files) and not vim.iter(now.files):any(is_for_run) then
    problems[#problems + 1] = "The file for unattended runs is missing, so a heading with AUTOSTART: unattended counts like ask. "
      .. ":Org schedule on writes it."
  end
  local last, began = last_of("run")
  if began and began > (last and last.at or 0) then
    if time - began <= M.OUTER_RUN + 10 then
      lines[#lines + 1] = ("The process for unattended runs began at %s and works, or it was stopped."):format(time_text(began))
    else
      problems[#problems + 1] = ("The process for unattended runs that began at %s did not end.%s"):format(time_text(began),
        unit_result(RUN))
    end
  elseif last then
    lines[#lines + 1] = ("Last process for unattended runs: %s. %s."):format(time_text(last.at),
      last.title and ('It worked on "%s"'):format(last.title) or "It started no agent")
    for _, each in ipairs(type(last.problems) == "table" and last.problems or {}) do
      problems[#problems + 1] = "In the last process for unattended runs: " .. each .. "."
    end
  end
end

function M.report(is_whole)
  local lines, problems, now, time = {}, {}, state_now(), os.time()
  local last, began = last_of("timer")
  if #now.files == 0 then
    lines[1] = last and "No timer of straps-org is on. The check was started by cron, by hand or by an earlier timer."
      or "The timer is off. :Org schedule on turns it on."
  elseif not vim.iter(now.files):any(function(path) return not is_for_run(path) end) then
    lines[1] = ("The timer is off. %s is left from an unattended run. Run :Org schedule off after the run to remove it."):format(
      table.concat(vim.tbl_map(shown, now.files), ", "))
  elseif now.is_on and has_check_files(now.files) then
    lines[1] = ("The timer is on and looks every %d minutes."):format(MINUTES)
  else
    problems[1] = "The timer does not run, although these files are there: " .. table.concat(vim.tbl_map(shown, now.files), ", ") .. "."
      .. (now.problem and " " .. now.problem .. "." or "") .. " :Org schedule on repairs it, and :Org schedule off removes them."
  end
  if last then
    lines[#lines + 1] = ("Last check: %s. It read %s with %s, and %s."):format(time_text(last.at),
      count(last.files, "Org file", "Org files"), count(last.tasks, "open AUTOSTART heading", "open AUTOSTART headings"),
      count(last.due, "is due", "are due"))
    if (last.unusable or 0) > 0 then
      lines[#lines + 1] = ("%s an AUTOSTART line that starts nothing. :checkhealth straps-org names %s."):format(
        count(last.unusable, "more open heading has", "more open headings have"), last.unusable == 1 and "it" or "them")
    end
    if last.told then lines[#lines + 1] = last.told .. "." end
    for _, each in ipairs(type(last.problems) == "table" and last.problems or {}) do
      problems[#problems + 1] = "In the last check: " .. each .. "."
    end
  end
  if began and began > (last and last.at or 0) then
    if time - began <= M.OUTER + 10 then lines[#lines + 1] = "A check runs now." else
      problems[#problems + 1] = ("The check that began at %s did not end. Your configuration waits for a key or stops with an error, "
        .. "or straps-org was not found.%s To see it, run in a terminal: %s"):format(time_text(began), unit_result(),
        words(vim.tbl_map(in_shell, M.command())))
    end
  elseif now.is_on and not last then
    local stat = uv.fs_stat(now.files[1])
    if stat and time - stat.mtime.sec > LATE then
      problems[#problems + 1] = "No check began since the timer was turned on." .. unit_result() .. " :Org schedule on writes it again."
    else
      lines[#lines + 1] = "No check ended yet."
    end
  elseif now.is_on and time - last.at > LATE then
    problems[#problems + 1] = "The last check is older than it should be. This is normal for some minutes after the computer slept."
      .. unit_result() .. " If it stays so, run :Org schedule on again."
  end
  add_runs(lines, problems, now, time)
  if is_whole or last or #now.files > 0 then
    local notice, problem = M.notice()
    lines[#lines + 1] = notice
    local list = (last or #now.files > 0) and problems or lines
    list[#list + 1] = problem and problem .. "."
  end
  return lines, problems
end

function M.status()
  local lines, problems = M.report()
  local level = #problems > 0 and vim.log.levels.WARN or vim.log.levels.INFO
  messages.answer("Org: " .. table.concat(vim.list_extend(lines, problems), "\n"), level)
end

M.commands = { on = M.on, off = M.off, status = M.status }

function M.complete(lead)
  return vim.tbl_filter(function(name) return vim.startswith(name, lead) end, { "off", "on", "status" })
end

function M.keep_run(result) return write(kept_at("run.json"), vim.json.encode(result)) end

local function leave(result)
  local done, problem = write(kept_at("timer.json"), vim.json.encode(result))
  if done then return vim.cmd("noautocmd qall!") end
  io.stderr:write(("straps-org: the result of the check could not be written: %s\n"):format(tostring(problem)))
  vim.cmd("noautocmd cquit 1")
end

function M.when_ready(guarded, finish, begin)
  local function wait_for_setup(left)
    local org = require("straps-org")
    if org.is_ready() then return begin() end
    local refused = org.refused()
    if not refused and left > 0 then return vim.defer_fn(guarded(function() wait_for_setup(left - M.STEP) end), M.STEP) end
    local error_text = vim.trim(vim.v.errmsg)
    finish("the setup of straps-org " .. (refused and "failed: " .. refused or "did not run in this check, so your files are not known")
      .. (not refused and error_text ~= "" and ". The last error at the start of Neovim: " .. error_text or ""))
  end
  local start = vim.schedule_wrap(guarded(function() wait_for_setup(M.SETUP) end))
  if vim.v.vim_did_enter == 1 then return start() end
  api.nvim_create_autocmd("VimEnter", { once = true, callback = function() start() end })
end

local function start_runs()
  local runs, argv = schedule.runs(), start_run()
  if #runs == 0 or is_mac() and is_at_work() then return end
  local result = call(argv)
  if result.code == 0 then return end
  local problem = failure(argv, result)
  require("straps-org.unattended").tell(runs[1], "unit", "The unattended run could not be started: " .. problem)
  return "the unattended run could not be started: " .. problem
end

function M.check()
  local result, is_over, is_read = { problems = {}, files = 0, tasks = 0, due = 0 }, false, false
  local function finish(problem)
    if is_over then return end
    is_over, result.at = true, os.time()
    result.problems[#result.problems + 1] = problem
    if not is_read then return leave(result) end
    local ok, reason = pcall(start_runs)
    result.problems[#result.problems + 1] = reason and (ok and reason or tostring(reason)) or nil
    require("straps-org.unattended").when_told(function() leave(result) end)
  end
  local function guarded(run)
    return function(...)
      if is_over then return end
      local ok, problem = pcall(run, ...)
      if not ok then finish(tostring(problem)) end
    end
  end

  local function send(list)
    local title, text = schedule.outside_text(list)
    notifier.send(title, text, M.NOTIFY, guarded(function(ended, problem)
      if ended == "late" then
        return finish(("%s, so it is not known whether you saw the notification for %s. It is not sent again")
          :format(problem, count(#list, "task", "tasks")))
      end
      if ended == "failed" then
        schedule.give_back(list)
        return finish("no notification could be shown: " .. problem)
      end
      schedule.confirm_told(list)
      result.told = ("A notification was shown for %s"):format(count(#list, "task", "tasks"))
      finish()
    end))
  end

  local function look(status)
    if status.failure then return finish("the Org files could not be read: " .. status.failure) end
    for _, each in ipairs(status.problems) do
      result.problems[#result.problems + 1] = ("%s was not read (%s)"):format(shown(each.path), each.message)
    end
    result.files, result.tasks, result.unusable = status.total, schedule.count(), schedule.count_unusable()
    if result.files == 0 and #status.problems == 0 then result.problems[1] = "your options name no Org files" end
    is_read = true
    require("straps-org.unattended").repair()
    require("straps-org.unattended").end_changed()
    local due = schedule.due()
    result.due = #due
    if #due == 0 then return finish() end
    if schedule.is_neovim_open() then
      result.told = "A Neovim is open and tells you itself"
      return finish()
    end
    local unknown = #schedule.unknown(due)
    local list, problem = schedule.take_untold(due)
    if not list then return finish("nothing was shown, because this could not be noted: " .. tostring(problem)) end
    if unknown > 0 then
      result.problems[#result.problems + 1] = ("an earlier check did not learn whether you saw the notification for %s. "
        .. "It is not sent again"):format(count(unknown, "task", "tasks"))
    end
    if #list > 0 then return send(list) end
    if unknown < #due then result.told = "The notification was sent before" end
    finish()
  end

  local function begin()
    if not require("straps-org.sessions").available() then return finish("Straps is missing or too old, so no scheduled task can start") end
    require("straps-org.index").refresh(guarded(look))
  end

  vim.defer_fn(function() finish(("it took longer than %d seconds"):format(M.LIMIT)) end, M.LIMIT * 1000)
  M.when_ready(guarded, finish, begin)
end

return M
