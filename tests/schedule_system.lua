local T = ...
local here = vim.fs.dirname(vim.fs.abspath(arg[0]))
local made = dofile(here .. "/plan_child.lua")
local straps = vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(here)), "straps")
local TEXT_LIMIT, LONGEST = 15000, 18
local FORBIDDEN = { "systemctl", "launchctl", "crontab", "notify-send", "terminal-notifier", "osascript", "busctl" }
local FOLDERS = { HOME = "home", XDG_CONFIG_HOME = "config", XDG_DATA_HOME = "data", XDG_STATE_HOME = "state", XDG_CACHE_HOME = "cache",
  XDG_RUNTIME_DIR = "run", XDG_CONFIG_DIRS = "system/config", XDG_DATA_DIRS = "system/data" }

local STUB = [[#!SHELL
name=${0##*/}
printf '%s\n' "$name $*" >> "$STUBS/log"
key="$name $*"
[ "$name" = notify-send ] && [ -f "$STUBS/slow" ] && exec sleep 5
case "$key" in
  busctl*GetCapabilities) [ -f "$STUBS/slow-ask" ] && exec sleep 5;;
  busctl*" Notify "*) for each in "$@"; do printf '<%s>' "$each"; done > "$STUBS/sent"; [ -f "$STUBS/slow" ] && exec sleep 5;;
esac
if [ "$name" = launchctl ]; then
  case "$key" in
    *" print "*straps-org-run)
      if [ -f "$STUBS/run-works" ]; then echo "	state = running"; exit 0; fi
      if [ -f "$STUBS/run-loaded" ]; then echo "	state = not running"; exit 0; fi
      exit 113;;
    *" bootstrap "*straps-org-run.plist) : > "$STUBS/run-loaded"; exit 0;;
    *" bootout "*straps-org-run) mv "$STUBS/run-loaded" "$STUBS/run-gone"; exit 0;;
  esac
fi
if [ "$name $1" = "launchctl bootout" ] && [ -f "$STUBS/slow" ]; then
  mv "$STUBS/slow" "$STUBS/ending"
  echo "Boot-out failed: 36: Operation now in progress" >&2
  exit 36
fi
if [ "$name $1" = "launchctl print" ] && [ -f "$STUBS/ending" ]; then
  mv "$STUBS/ending" "$STUBS/used"
  mv "$STUBS/active" "$STUBS/inactive"
  exit 0
fi
for each in "$STUBS"/fail.*; do
  [ -f "$each" ] || continue
  { read -r code; read -r pattern; read -r text; } < "$each"
  case "$key" in *$pattern*)
    printf '%s\n' "$text" >&2
    [ -f "$STUBS/once.${each##*.}" ] && mv "$each" "$STUBS/used"
    exit "$code";;
  esac
done
case "$key" in
  "systemctl --user show --property=Version"*)
    if [ -f "$STUBS/omitted" ]; then own=; else own=" $XDG_CONFIG_HOME/systemd/user"; fi
    printf 'Version=262\nUnitPath=/etc/systemd/user%s\n' "$own";;
  "systemctl --user show-environment"*)
    printf 'LANG=C\n'
    if [ -f "$STUBS/manager" ]; then read -r own < "$STUBS/manager"; printf 'XDG_CONFIG_HOME=%s\n' "$own"; fi;;
  "systemctl --user enable"*) : > "$STUBS/active";;
  "systemctl --user disable"*) mv "$STUBS/active" "$STUBS/inactive";;
  "systemctl --user show straps-org.timer"*) if [ -f "$STUBS/active" ]; then echo ActiveState=active; else echo ActiveState=inactive; fi;;
  "systemctl --user show straps-org-run.service --property=ActiveState")
    if [ -f "$STUBS/run-works" ]; then echo ActiveState=activating; else echo ActiveState=inactive; fi;;
  "systemctl --user show straps-org"*.service*) printf 'Result=exit-code\nExecMainStatus=1\n';;
  busctl*" NameHasOwner "*) if [ -f "$STUBS/hidden" ]; then echo "b false"; else echo "b true"; fi;;
  busctl*ListActivatableNames)
    if [ -f "$STUBS/startable" ]; then echo 'as 1 "org.freedesktop.Notifications"'; else echo 'as 1 "org.freedesktop.DBus"'; fi;;
  busctl*GetCapabilities) if [ -f "$STUBS/markup" ]; then echo 'as 2 "body" "body-markup"'; else echo 'as 1 "body"'; fi;;
  "launchctl print"*) [ -f "$STUBS/active" ] || { echo "Could not find service" >&2; exit 113; };;
  "launchctl bootstrap"*) : > "$STUBS/active";;
  "launchctl bootout"*) mv "$STUBS/active" "$STUBS/inactive";;
esac
exit 0
]]

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
end

local function read(path)
  local file = io.open(path, "rb")
  local text = file and file:read("*a")
  if file then file:close() end
  return text
end

local function has(text, part) if not text or not text:find(part, 1, true) then error(("%q is not in %s"):format(part, tostring(text)), 2) end end
local function lacks(text, part) if text and text:find(part, 1, true) then error(("%q is in %s"):format(part, text), 2) end end

local function private(programs)
  local folder = vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/" .. vim.fs.basename(vim.fn.tempname())
  local P = { folder = folder, env = { PATH = folder .. "/bin", STUBS = folder .. "/stubs", TERM = "dumb" } }
  for name, place in pairs(FOLDERS) do
    P.env[name] = folder .. "/" .. place
    vim.fn.mkdir(P.env[name], "p", "0700")
  end
  for _, each in ipairs({ "bin", "stubs", "org", "state/nvim" }) do vim.fn.mkdir(folder .. "/" .. each, "p") end
  write(P.env.XDG_CONFIG_DIRS .. "/nvim/sysinit.vim", "")
  local shell = vim.fn.exepath("sh")
  for _, name in ipairs({ "sh", "sleep", "mv" }) do assert(vim.uv.fs_symlink(vim.fn.exepath(name), folder .. "/bin/" .. name)) end
  assert(vim.uv.fs_symlink(vim.v.progpath, folder .. "/bin/nvim"))
  function P.stub(name)
    write(folder .. "/bin/" .. name, (STUB:gsub("SHELL", function() return shell end)))
    vim.uv.fs_chmod(folder .. "/bin/" .. name, 493)
  end
  function P.without(name) vim.uv.fs_unlink(folder .. "/bin/" .. name) end
  function P.fails(name, code, pattern, text, is_once)
    write(folder .. "/stubs/fail." .. name, ("%d\n%s\n%s\n"):format(code, pattern, text))
    if is_once then write(folder .. "/stubs/once." .. name, "") end
  end
  function P.works(name) vim.uv.fs_unlink(folder .. "/stubs/fail." .. name) end
  function P.log()
    local text = read(folder .. "/stubs/log") or ""
    vim.uv.fs_unlink(folder .. "/stubs/log")
    return vim.split(vim.trim(text), "\n", { trimempty = true })
  end
  function P.safe()
    for name in pairs(FOLDERS) do assert(vim.startswith(P.env[name], folder .. "/"), name .. " is not private") end
    for _, name in ipairs(FORBIDDEN) do
      local path = folder .. "/bin/" .. name
      assert(P.env.PATH == folder .. "/bin" and (not vim.uv.fs_lstat(path) or not vim.uv.fs_readlink(path)), name .. " is not a stub")
    end
  end
  for _, name in ipairs(programs or { "systemctl", "notify-send" }) do P.stub(name) end
  P.safe()
  return P
end

local NOW

local function harness(programs)
  local P = private(programs)
  if NOW then NOW.clear() else
    NOW = made.begin()
    NOW.lua("_G.timer, _G.usual_name = require('straps-org.timer'), require('straps-org.timer').system_name")
  end
  local N = NOW
  N.lua([[
    local env, forbidden = ...
    for name, value in pairs(env) do vim.env[name] = value end
    for _, name in ipairs({ "NVIM_APPNAME", "TZ", "DBUS_SESSION_BUS_ADDRESS", "NVIM_SYSTEM_RPLUGIN_MANIFEST",
      "APPIMAGE", "APPDIR", "SNAP" }) do
      vim.env[name] = nil
    end
    for _, name in ipairs(forbidden) do
      local path = vim.fn.exepath(name)
      assert(path == "" or vim.startswith(path, env.PATH), name .. " is not private")
    end
    for _, name in ipairs({ "data", "state", "cache", "config" }) do assert(vim.startswith(vim.fn.stdpath(name), env.HOME:match("^(.*)/home$"))) end
    assert(vim.fs.normalize("~") == env.HOME, "HOME is not private")
    timer.system_name, timer.user, timer.STEP = function() return "Linux" end, function() return 501 end, 1
  ]], P.env, FORBIDDEN)
  function N.org(words) N.child.keys(":Org " .. words .. "<CR>") end
  function N.report() return N.lua("local lines, problems = timer.report() return { table.concat(lines, '\\n'), table.concat(problems, '\\n') }") end
  P.units = P.env.XDG_CONFIG_HOME .. "/systemd/user/"
  P.plist = P.env.HOME .. "/Library/LaunchAgents/straps-org.plist"
  return N, P
end

local function with_answer(N, words, key)
  N.org(words)
  if key == "y" then N.yes() else N.key(key) end
end

local ON = { "systemctl --user daemon-reload", "systemctl --user enable --now straps-org.timer",
  "systemctl --user start --no-block straps-org.service" }
local FIND = "systemctl --user show --property=Version --property=UnitPath"
local ACTIVE = "systemctl --user show straps-org.timer --property=ActiveState"

T.test("on shows the files and commands and writes them only after yes", function()
  local N, P = harness()
  N.org("schedule on")
  local text = N.question()
  has(text, "It tells you, and it starts an agent only for a heading that you approved for unattended runs")
  has(text, "Writes " .. P.units .. "straps-org.service")
  has(text, "Writes " .. P.units .. "straps-org.timer")
  has(text, "Writes " .. P.units .. "straps-org-run.service")
  for _, each in ipairs(ON) do has(text, "   " .. each) end
  N.key("n")
  for _, key in ipairs({ "q", "<Esc>" }) do with_answer(N, "schedule on", key) end
  N.org("schedule on")
  N.lua("vim.cmd('wincmd w') vim.wait(20)")
  T.eq({ FIND, FIND, FIND, FIND }, P.log())
  T.eq({ {}, false }, { N.notices(), vim.uv.fs_stat(P.units) ~= nil })
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on and looks every 10 minutes. The first check runs now")
  T.eq(vim.list_extend({ FIND }, ON), P.log())
  local service, timer = read(P.units .. "straps-org.service"), read(P.units .. "straps-org.timer")
  local inner = vim.tbl_map(function(line) return vim.trim(line) end, vim.split(text, "\n"))
  local run = read(P.units .. "straps-org-run.service")
  for _, file in ipairs({ service, timer, run }) do
    for _, line in ipairs(vim.split(vim.trim(file), "\n")) do T.eq({ line, true }, { line, vim.tbl_contains(inner, line) }) end
  end
  has(service, "# Written by straps-org.")
  has(service, "\nType=oneshot\n")
  has(service, '\nEnvironment="PATH=' .. P.env.PATH .. '"\n')
  has(service, '\nEnvironment="XDG_STATE_HOME=' .. P.env.XDG_STATE_HOME .. '"\n')
  has(service, '\nExecStart=":' .. P.folder .. '/bin/nvim" "--headless" "-n" "-i" "NONE" "--cmd" ')
  has(service, "\nTimeoutStartSec=120\n")
  has(run, "\nType=oneshot\n")
  has(run, "\nTimeoutStartSec=11400\n")
  has(run, "require('straps-org.unattended').run()")
  has(run, '\nEnvironment="XDG_STATE_HOME=' .. P.env.XDG_STATE_HOME .. '"\n')
  lacks(run, "straps-org.schedule')")
  lacks(service, "NVIM_APPNAME")
  has(timer, "\nOnCalendar=*:0/10\n")
  T.eq({ "straps-org-run.service", "straps-org.service", "straps-org.timer" }, vim.fn.sort(vim.fn.readdir(P.units)))
end)

T.test("values with special characters are escaped for each system", function()
  local N, P = harness()
  N.lua("vim.env.NVIM_APPNAME = [[a\"b\\c%d$e<&>'f]] vim.env.FIXTURE_API_KEY = 'secret'")
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  local service = read(P.units .. "straps-org.service")
  has(service, [[Environment="NVIM_APPNAME=a\"b\\c%%d$e<&>'f"]])
  lacks(service, "secret")
  local line = N.lua("return timer.cron_line()")
  has(line, [['NVIM_APPNAME=a"b\c\%d$e<&>'\''f']])
  vim.uv.fs_unlink(P.folder .. "/bin/nvim")
  write(P.folder .. "/bin/nvim", "#!" .. vim.fn.exepath("sh") .. "\nprintf '%s\\n' \"$NVIM_APPNAME\" \"$@\" > \"$STUBS/given\"\n")
  vim.uv.fs_chmod(P.folder .. "/bin/nvim", 493)
  local command = line:match("^%*/10 %* %* %* %* (.*)$"):gsub("\\%%", "%%")
  T.eq(0, vim.system({ vim.fn.exepath("sh"), "-c", command }, { env = { STUBS = P.env.STUBS } }):wait(TEXT_LIMIT).code)
  local given = vim.split(vim.trim(read(P.env.STUBS .. "/given")), "\n")
  T.eq(vim.list_extend({ [[a"b\c%d$e<&>'f]] }, vim.list_slice(N.lua("return timer.command()"), 2)), given)
  N.lua("_G.usual_path = vim.env.PATH vim.env.PATH = '/nix/store/no-such-package/bin:' .. usual_path")
  T.eq(P.env.PATH, N.lua("return timer.cron_line()"):match("'PATH=([^']*)'"))
  N.lua("vim.env.PATH = usual_path vim.env.NVIM_APPNAME = 'two\\nlines'")
  N.org("schedule on")
  N.saw("NVIM_APPNAME has a line break")
  T.eq(false, N.question())
end)

T.test("on and off change only files with the marker, and no links", function()
  local N, P = harness()
  write(P.units .. "straps-org.timer", "[Timer]\nOnCalendar=daily\n")
  N.org("schedule on")
  N.saw("straps-org.timer is there already, and straps-org did not write it. Nothing was changed")
  T.eq({ false, false }, { N.question(), vim.uv.fs_stat(P.units .. "straps-org.service") ~= nil })
  P.log()
  N.org("schedule off")
  N.saw("no timer of straps-org is here. Not from straps-org, so left as it is: ")
  T.eq({}, P.log())
  T.eq("[Timer]\nOnCalendar=daily\n", read(P.units .. "straps-org.timer"))
  vim.uv.fs_unlink(P.units .. "straps-org.timer")
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  write(P.units .. "straps-org.service", read(P.units .. "straps-org.service") .. "# older\n")
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  lacks(read(P.units .. "straps-org.service"), "# older")
  local moved = P.folder .. "/moved.service"
  assert(vim.uv.fs_rename(P.units .. "straps-org.service", moved))
  assert(vim.uv.fs_symlink(moved, P.units .. "straps-org.service"))
  N.org("schedule on")
  N.saw("straps-org.service is a link to " .. moved)
  N.org("schedule off")
  N.saw("straps-org.service is a link to " .. moved)
  has(read(moved), "Written by straps-org")
  T.eq(true, vim.uv.fs_stat(P.units .. "straps-org.timer") ~= nil)
end)

T.test("files that Nix manages are refused", function()
  if not vim.startswith(vim.uv.fs_realpath(vim.v.progpath), "/nix/store/") then T.leave_out("Neovim is not in the Nix store") end
  local N, P = harness()
  vim.fn.mkdir(P.env.XDG_CONFIG_HOME .. "/systemd", "p")
  assert(vim.uv.fs_symlink(vim.fs.dirname(vim.uv.fs_realpath(vim.v.progpath)), P.env.XDG_CONFIG_HOME .. "/systemd/user"))
  N.org("schedule on")
  N.saw("leads into the Nix store, so Nix manages it. Nothing was changed")
  T.eq(false, N.question())
end)

T.test("a file that appears after the question stops yes", function()
  local N, P = harness()
  N.org("schedule on")
  write(P.units .. "straps-org.timer", "mine\n")
  N.yes()
  N.saw("straps-org did not write it. Nothing was changed")
  T.eq({ FIND }, P.log())
  T.eq({ "straps-org.timer" }, vim.fn.readdir(P.units))
end)

T.test("an error of systemctl is shown in full, with what is there now, and off removes it", function()
  local N, P = harness()
  P.fails("enable", 1, "enable --now", "Failed to enable unit: Unit is masked")
  with_answer(N, "schedule on", "y")
  N.saw(("the timer was not turned on completely. systemctl --user enable --now straps-org.timer ended with code 1: "
    .. "Failed to enable unit: Unit is masked. Now there: %sstraps-org.service and %sstraps-org.timer and %sstraps-org-run.service, "
    .. "and the timer does not run. :Org schedule off removes this"):format(P.units, P.units, P.units))
  T.eq({ "straps-org-run.service", "straps-org.service", "straps-org.timer" }, vim.fn.sort(vim.fn.readdir(P.units)))
  has(N.report()[2], "The timer does not run, although these files are there")
  P.works("enable")
  P.fails("disable", 1, "disable --now", "Access denied")
  N.org("schedule off")
  N.saw("the timer could not be turned off. systemctl --user disable --now straps-org.timer ended with code 1: Access denied. Now there: ")
  T.eq(3, #vim.fn.readdir(P.units))
  P.works("disable")
  P.log()
  write(P.env.XDG_STATE_HOME .. "/nvim/straps-org/timer.json", "{}")
  N.org("schedule off")
  N.saw("the timer is off. Removed: ")
  T.eq({ "systemctl --user show straps-org-run.service --property=ActiveState", "systemctl --user disable --now straps-org.timer",
    "systemctl --user daemon-reload", "systemctl --user reset-failed straps-org.service straps-org-run.service" }, P.log())
  T.eq({ {}, false }, { vim.fn.readdir(P.units), vim.uv.fs_stat(P.env.XDG_STATE_HOME .. "/nvim/straps-org/timer.json") ~= nil })
  N.org("schedule status")
  N.saw("The timer is off. :Org schedule on turns it on.")
end)

T.test("a folder that cannot be written is named, and nothing is left behind", function()
  if vim.uv.getuid() == 0 then T.leave_out("root can write into every folder") end
  local N, P = harness()
  vim.fn.mkdir(P.units, "p")
  vim.uv.fs_chmod(P.units, 365)
  with_answer(N, "schedule on", "y")
  N.saw("straps-org.service could not be written: ")
  vim.uv.fs_chmod(P.units, 493)
  T.eq({ { FIND }, {} }, { P.log(), vim.fn.readdir(P.units) })
end)

T.test("without a systemd user manager and on other systems the line for cron is shown, and nothing is written", function()
  local N, P = harness()
  P.fails("bus", 1, "show --property=Version", "Failed to connect to bus: No medium found")
  N.org("schedule on")
  local text = N.question()
  has(text, "Failed to connect to bus: No medium found")
  has(text, "Nothing is written here. To use cron, run crontab -e and add this line")
  has(text, "   " .. N.lua("return timer.cron_line()"))
  N.key("c")
  N.saw("the line for crontab -e is copied")
  T.eq(N.lua("return timer.cron_line()"), N.lua("return vim.fn.getreg('\"')"))
  T.eq({ { FIND }, false }, { P.log(), vim.uv.fs_stat(P.units) ~= nil })
  P.without("systemctl")
  N.org("schedule on")
  text = N.question()
  has(text, "systemctl was not found")
  T.eq(#N.lua("return timer.cron_line()") > 990, text:find("1000 characters", 1, true) ~= nil)
  N.key("q")
  N.lua("_G.usual_path = vim.env.PATH vim.env.PATH = usual_path .. (':/no/such/folder'):rep(60)")
  N.org("schedule on")
  has(N.question(), "Some versions of cron refuse lines with 1000 characters or more")
  N.key("q")
  N.lua("vim.env.PATH = usual_path")
  N.org("schedule off")
  N.saw("no timer of straps-org is here. A line for cron is removed with crontab -e")
end)

T.test("a unit folder that is missing is used although systemd does not list it", function()
  local N, P = harness()
  write(P.env.STUBS .. "/omitted", "")
  local usual = P.env.HOME .. "/.config/systemd/user"
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  T.eq({ { "straps-org-run.service", "straps-org.service", "straps-org.timer" }, false }, { vim.fn.sort(vim.fn.readdir(usual)),
    vim.uv.fs_stat(P.units) ~= nil })
  N.org("schedule on")
  has(N.question(), "systemd reads no units from ~/.config/systemd/user")
  N.key("q")
  write(P.env.STUBS .. "/manager", "/somewhere/else\n")
  N.org("schedule on")
  has(N.question(), "systemd reads its units from /somewhere/else/systemd/user, and this Neovim has another XDG_CONFIG_HOME")
  N.key("q")
  write(P.env.STUBS .. "/manager", P.env.XDG_CONFIG_HOME .. "\n")
  N.org("schedule on")
  has(N.question(), "Writes " .. P.units .. "straps-org.service")
  N.key("n")
  vim.fn.delete(usual, "rf")
  P.fails("environment", 1, "show-environment", "no")
  P.fails("enable", 1, "enable --now", "Unit straps-org.timer does not exist")
  with_answer(N, "schedule on", "y")
  N.saw("Unit straps-org.timer does not exist. systemd did not list the folder ~/.config/systemd/user, so it can have another "
    .. "XDG_CONFIG_HOME than this Neovim. Now there: ")
end)

T.test("the question names another Neovim, a missing notify-send and an address that can change", function()
  local N, P = harness()
  N.lua("_G.usual_neovim, timer.this_neovim = timer.this_neovim, function() return '/opt/other/nvim' end")
  local other = "The timer starts " .. P.folder .. "/bin/nvim. This Neovim runs from /opt/other/nvim"
  local missing = "Neither notify-send nor busctl was found, so the timer cannot tell you anything"
  local address = "The line holds the address of your desktop session"
  N.org("schedule on")
  has(N.question(), other)
  lacks(N.question(), missing)
  N.key("n")
  for _, name in ipairs({ "APPIMAGE", "SNAP" }) do
    N.lua("vim.env[...] = '/somewhere'", name)
    N.org("schedule on")
    lacks(N.question(), "This Neovim runs from")
    N.key("n")
    N.lua("vim.env[...] = nil", name)
  end
  P.without("systemctl")
  P.without("notify-send")
  N.org("schedule on")
  for _, each in ipairs({ other, missing }) do has(N.question(), each) end
  lacks(N.question(), address)
  N.key("q")
  N.lua("local path = ... vim.env.DBUS_SESSION_BUS_ADDRESS = 'unix:path=/run/one' timer.this_neovim = function() return path end",
    P.folder .. "/bin/nvim")
  N.org("schedule on")
  has(N.question(), address)
  lacks(N.question(), "This Neovim runs from")
  N.key("q")
  N.lua("timer.this_neovim = usual_neovim")
end)

T.test("the line for cron does not name timeout from the Nix store", function()
  local N, P = harness()
  local function line_with(found)
    return N.lua([[
      local folder, usual, path = ..., vim.fn.executable, vim.env.PATH
      vim.fn.executable = function(name) return name == folder .. "/timeout" and 1 or usual(name) end
      vim.env.PATH = folder .. ":" .. path
      local line = timer.cron_line()
      vim.fn.executable, vim.env.PATH = usual, path
      return line
    ]], found)
  end
  has(line_with("/opt/tools"), "'/opt/tools/timeout' '-k' '10' '120' '" .. P.folder .. "/bin/nvim'")
  local stored = line_with("/nix/store/no-such-package/bin")
  lacks(stored, "/nix/store/")
  has(stored, "'/bin/sh' '-c'")
end)

T.test("on a Mac the timer is one file for launchd, and the unattended run is a second one without a time", function()
  local N, P = harness({ "launchctl", "osascript" })
  N.lua("timer.system_name = function() return 'Darwin' end vim.env.NVIM_APPNAME = 'a<&>b'")
  P.fails("bootstrap", 5, "launchctl bootstrap", "Bootstrap failed: 5: Input/output error", true)
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  local works, run_plist = "launchctl print gui/501/straps-org-run", P.plist:gsub("%.plist$", "-run.plist")
  T.eq({ works, "launchctl print gui/501/straps-org", works, "launchctl bootstrap gui/501 " .. P.plist,
    "launchctl bootstrap gui/501 " .. P.plist, "launchctl bootstrap gui/501 " .. run_plist, "launchctl kickstart gui/501/straps-org" },
      P.log())
  local run = read(run_plist)
  has(run, "<string>straps-org-run</string>")
  has(run, "require('straps-org.unattended').run()")
  has(run, "11400")
  lacks(run, "StartCalendarInterval")
  local text = read(P.plist)
  has(text, "<!-- Written by straps-org.")
  has(text, "<string>a&lt;&amp;&gt;b</string>")
  has(text, "<dict><key>Minute</key><integer>50</integer></dict>")
  has(text, "<string>" .. P.folder .. "/bin/nvim</string>\n    <string>--headless</string>")
  T.eq({ "The timer is on and looks every 10 minutes.\nNo check ended yet.\nNotifications go through osascript.", "" }, N.report())
  P.log()
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  T.eq({ works, "launchctl print gui/501/straps-org", works, "launchctl bootout gui/501/straps-org",
    "launchctl bootstrap gui/501 " .. P.plist, "launchctl bootout gui/501/straps-org-run", "launchctl bootstrap gui/501 " .. run_plist,
    "launchctl kickstart gui/501/straps-org" }, P.log())
  N.org("schedule off")
  N.saw("the timer is off")
  T.eq({ { works, "launchctl print gui/501/straps-org", works, "launchctl bootout gui/501/straps-org",
    "launchctl bootout gui/501/straps-org-run" },
    false, false }, { P.log(), vim.uv.fs_stat(P.plist) ~= nil, vim.uv.fs_stat(run_plist) ~= nil })
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  for _, words in ipairs({ "schedule on", "schedule off" }) do
    P.log()
    write(P.env.STUBS .. "/slow", "")
    if words == "schedule on" then with_answer(N, words, "y") else N.org(words) end
    N.saw(words == "schedule on" and "the timer is on" or "the timer is off")
    local log = vim.tbl_filter(function(line) return not line:find("straps-org-run", 1, true) end, P.log())
    T.eq({ "launchctl print gui/501/straps-org", "launchctl bootout gui/501/straps-org", "launchctl print gui/501/straps-org",
      "launchctl print gui/501/straps-org" }, vim.list_slice(log, 1, 4))
  end
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  write(P.env.STUBS .. "/run-works", "")
  N.org("schedule on")
  N.saw("an unattended run works now. Run this command again when it has ended")
  P.log()
  N.org("schedule off")
  N.saw("The unattended run that works now goes on to its end")
  lacks(table.concat(P.log(), "\n"), "bootout gui/501/straps-org-run")
  T.eq({ false, true }, { vim.uv.fs_stat(P.plist) ~= nil, vim.uv.fs_stat(run_plist) ~= nil })
  has(N.report()[1], "~/Library/LaunchAgents/straps-org-run.plist is left from an unattended run")
  vim.uv.fs_unlink(P.env.STUBS .. "/run-works")
  P.log()
  N.org("schedule off")
  N.saw("the timer is off. Removed: ~/Library/LaunchAgents/straps-org-run.plist")
  has(table.concat(P.log(), "\n"), "bootout gui/501/straps-org-run")
  T.eq(false, vim.uv.fs_stat(run_plist) ~= nil)
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  P.fails("bootout", 5, "launchctl bootout", "Boot-out failed: 5: Input/output error")
  N.org("schedule off")
  N.saw("the timer could not be turned off. launchctl bootout gui/501/straps-org ended with code 5: Boot-out failed: 5: Input/output error")
  T.eq(true, vim.uv.fs_stat(P.plist) ~= nil)
  P.works("bootout")
  N.org("schedule off")
  N.saw("the timer is off")
  P.fails("always", 5, "launchctl bootstrap", "Bootstrap failed: 5: Input/output error")
  with_answer(N, "schedule on", "y")
  N.saw("ended with code 5: Bootstrap failed: 5: Input/output error. Now there: ~/Library/LaunchAgents/straps-org.plist and "
    .. "~/Library/LaunchAgents/straps-org-run.plist, and the timer does not run")
  T.eq({ "osascript", "-e", "on run argv", "-e", "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run", "-T", "x" },
    N.lua("return require('straps-org.remind').desktop_command('-T', 'x', true)"))
  T.eq(true, N.lua("return require('straps-org.remind').desktop_command('-T', 'x') == nil"))
end)

T.test("the shell command for launchd ends a check that hangs and keeps the exit code", function()
  local N = harness()
  local text = N.lua("timer.OUTER = 1 local line = timer.cron_line() timer.OUTER = 120 return line"):gsub("\\%%", "%%")
  local script = text:match("'%-c' '(.-; wait %$n)'")
  local function run(body)
    local began = vim.uv.hrtime()
    local result = vim.system({ vim.fn.exepath("sh"), "-c", script, vim.fn.exepath("sh"), "-c", body }, { env = { PATH = vim.env.PATH } }):wait(TEXT_LIMIT)
    return result.code, (vim.uv.hrtime() - began) / 1e9
  end
  T.eq(3, (run("exit 3")))
  local code, seconds = run("trap '' TERM; n=0; while [ $n -lt 10 ]; do n=$((n+1)); sleep 1; done")
  T.eq({ 137, true }, { code, seconds < 8 })
end)

T.test("schedule with a date still sets the start date, and the words are completed", function()
  local N = harness()
  N.open("org/a.org", "* TODO Plain")
  N.org("schedule 2027-02-03")
  has(N.child.text(), "SCHEDULED: <2027-02-03 Wed>")
  T.eq({ { "off", "on", "status" }, { "status" }, {} }, N.lua([[
    return { vim.fn.getcompletion("Org schedule ", "cmdline"), vim.fn.getcompletion("Org schedule s", "cmdline"),
      vim.fn.getcompletion("Org deadline ", "cmdline") }
  ]]))
  N.lua("vim.cmd('silent! undo | silent write!')")
end)

local START = [[
vim.opt.runtimepath:prepend(%q)
vim.opt.runtimepath:prepend(%q)
require("straps").setup({ session_dir = %q, provider = "anthropic", model = "fixture", models = { { id = "fixture" } } })
]]
local SETUP = 'require("straps-org").setup({ files = { %q }, notes = %q, notebooks = %q, prefix = "," })\n'

local function start_text(P)
  return START:format(vim.fs.dirname(here), straps, P.folder .. "/sessions"),
    SETUP:format(P.folder .. "/org", P.folder .. "/org/notes.org", P.folder .. "/books")
end

local function config(P, text)
  local first, second = start_text(P)
  write(P.env.XDG_CONFIG_HOME .. "/nvim/init.lua", text or first .. second)
end

local TASK = "* TODO Summarize the week\nSCHEDULED: <2020-01-01 Wed 10:00>\n:PROPERTIES:\n:ID: week\n:TOOLS: read org_update\n:AUTOSTART: ask\n:END:\nText.\n"

local function command(N, more)
  local argv = N.lua("return timer.command()")
  for _, each in ipairs(more or {}) do table.insert(argv, 6, each) end
  return argv
end

local function limited(argv, seconds)
  local limit = vim.fn.exepath("timeout")
  return limit ~= "" and vim.list_extend({ limit, "-s", "KILL", tostring(seconds) }, argv) or argv
end

local function check(N, P, more, limit)
  P.safe()
  local seconds = limit or LONGEST
  local argv = vim.list_extend({ vim.fn.exepath("sh"), "-c", 'exec "$0" "$@" < /dev/null' }, command(N, more))
  local result = vim.system(limited(argv, seconds), { env = P.env, clear_env = true, text = true }):wait((seconds + 1) * 1000)
  local ended = result.signal == 0 and result.code ~= 137 and result.code ~= 124
  if not limit then T.eq({ "the check ends", true }, { "the check ends", ended }) end
  local text = read(P.env.XDG_STATE_HOME .. "/nvim/straps-org/timer.json")
  return text and vim.json.decode(text) or nil, result
end

local function files_of(folder)
  local out = {}
  for name, kind in vim.fs.dir(folder, { depth = 5 }) do
    if kind == "file" then out[#out + 1] = (name:gsub("^%x%x%x%x%x%x%x%x+%.", "KEY.")) end
  end
  table.sort(out)
  return out
end

local SAID = "notify-send --app-name=straps-org -- A scheduled task is due \"Summarize the week\""

T.test("the check tells once per occurrence, writes no Org file and starts no agent", function()
  local N, P = harness()
  local first, second = start_text(P)
  config(P, first .. second .. ("vim.api.nvim_create_autocmd('VimLeavePre', { callback = function() vim.fn.writefile({}, %q) end })\n"):format(P.folder .. "/left")
    .. ("vim.api.nvim_create_autocmd('VimEnter', { callback = function() "
      .. "vim.fn.writefile({ tostring(vim.o.updatecount), vim.o.shadafile }, %q) end })\n"):format(P.folder .. "/swap"))
  write(P.folder .. "/org/a.org", TASK .. "* TODO Later\nSCHEDULED: <2099-01-01 Thu 10:00>\n:PROPERTIES:\n:AUTOSTART: ask\n:END:\n")
  local before = vim.uv.fs_stat(P.folder .. "/org/a.org")
  local result, process = check(N, P)
  T.eq({ 0, {}, 1, 2, 1, "A notification was shown for 1 task" },
    { process.code, result.problems, result.files, result.tasks, result.due, result.told })
  T.eq({ SAID, "In Neovim, ,md shows the question" }, P.log())
  T.eq(nil, read(P.folder .. "/left"))
  T.eq("0\nNONE\n", read(P.folder .. "/swap"))
  T.eq({ "straps-org/schedule/KEY.told", "straps-org/timer.began", "straps-org/timer.json" }, vim.tbl_filter(function(name)
    return vim.startswith(name, "straps-org/") end, vim.tbl_map(function(name)
      return (name:gsub("schedule/%x+%.[%d.]+told", "schedule/KEY.told")) end, files_of(P.env.XDG_STATE_HOME .. "/nvim"))))
  result = check(N, P)
  T.eq({ {}, 1, "The notification was sent before" }, { P.log(), result.due, result.told })
  local after = vim.uv.fs_stat(P.folder .. "/org/a.org")
  T.eq({ before.mtime, before.ino, before.size }, { after.mtime, after.ino, after.size })
  T.eq({ {}, { "a.org" } }, { files_of(P.folder .. "/sessions"), files_of(P.folder .. "/org") })
  write(P.folder .. "/org/a.org", (TASK:gsub("2020%-01%-01 Wed", "2020-01-08 Wed")))
  check(N, P)
  T.eq(SAID, P.log()[1])
end)

T.test("several tasks give one notification", function()
  local N, P = harness()
  config(P)
  write(P.folder .. "/org/a.org", (TASK:gsub(":TOOLS:", ":AGENT: somewhere\n:TOOLS:")))
  check(N, P)
  T.eq({ SAID, "An agent that is not at work holds it. In Neovim, ,md goes there" }, P.log())
  local text = {}
  for number = 1, 5 do text[number] = (TASK:gsub("Summarize the week", "Task <" .. number .. ">"):gsub(":ID: week\n", "")) end
  write(P.folder .. "/org/a.org", table.concat(text))
  T.eq(5, check(N, P).due)
  T.eq({ 'notify-send --app-name=straps-org -- 5 scheduled tasks are due "Task &lt;1&gt;", "Task &lt;2&gt;", "Task &lt;3&gt;" and 2 more',
    "In Neovim, ,md shows the question" }, P.log())
  T.eq({ {}, {} }, { check(N, P).problems, P.log() })
end)

T.test("two dates under one key are told once each", function()
  local other = TASK:gsub("2020%-01%-01 Wed", "2020-01-06 Mon")
  local without = function(text) return (text:gsub(":ID: week\n", "")) end
  for _, files in ipairs({ { ["a.org"] = without(TASK) .. without(other) }, { ["a.org"] = TASK, ["b.org"] = other } }) do
    local N, P = harness()
    config(P)
    for name, text in pairs(files) do write(P.folder .. "/org/" .. name, text) end
    T.eq(2, check(N, P).due)
    has(P.log()[1], "2 scheduled tasks are due")
    local notes = P.env.XDG_STATE_HOME .. "/nvim/straps-org/schedule"
    local first = vim.fn.sort(vim.fn.readdir(notes))
    T.eq({ 2, 2, {} }, { #first, check(N, P).due, P.log() })
    write(P.folder .. "/org/a.org", (files["a.org"]:gsub("2020%-01%-01 Wed", "2020-01-08 Wed")))
    check(N, P)
    T.eq(SAID, P.log()[1])
    local second = vim.fn.sort(vim.fn.readdir(notes))
    T.eq({ 2, false }, { #second, vim.deep_equal(first, second) })
  end
end)

T.test("a mark counts while one of two clocks says that it is new", function()
  local N, P = harness()
  local open = P.env.XDG_STATE_HOME .. "/nvim/straps-org/open/"
  local own = N.lua("return { vim.uv.os_getpid(), vim.v.servername }")
  local function counts(at, awake, now, now_awake)
    write(open .. "1.json", vim.json.encode({ pid = own[1], server = own[2], awake = awake }))
    vim.uv.fs_utime(open .. "1.json", at, at)
    return N.lua([[
      local schedule, now, awake = require("straps-org.schedule"), ...
      local usual = schedule.clocks
      schedule.clocks = function() return now, awake end
      local is_open = schedule.is_neovim_open()
      schedule.clocks = usual
      return is_open
    ]], now, now_awake)
  end
  T.eq({ true, true, false }, { counts(1000, 50, 1150, 9000), counts(1000, 50, 90000, 200), counts(1000, 50, 1151, 201) })
  T.eq({ true, false, false }, { counts(1000, 50, 850, 49), counts(1000, 50, 90000, 49), counts(1000, nil, 90000, 60) })
end)

T.test("a Neovim is known by its process ID and start time, also with a network address", function()
  local N, P = harness()
  local ps = vim.fn.exepath("ps")
  if ps == "" or vim.system({ ps, "-o", "lstart=", "-p", tostring(vim.uv.os_getpid()) }):wait(TEXT_LIMIT).code ~= 0 then
    T.leave_out("ps is missing or does not know lstart")
  end
  assert(vim.uv.fs_symlink(ps, P.folder .. "/bin/ps"))
  local open = P.env.XDG_STATE_HOME .. "/nvim/straps-org/open/"
  local other = vim.system(limited({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-c",
    "call timer_start(12000, {-> execute('qall!')})" }, LONGEST), { env = P.env, clear_env = true })
  local ok, problem = pcall(function()
    for _, place in ipairs({ "/proc/%d/stat", "/no/such/folder/%d" }) do
      N.lua("require('straps-org.schedule').PROCESS_FILE = ...", place)
      local start = N.lua("return require('straps-org.schedule').start_of(...)", other.pid)
      T.eq({ place, "string", true }, { place, type(start), start ~= "" })
      local function counts(fields)
        write(open .. "1.json", vim.json.encode(vim.tbl_extend("force", { pid = other.pid, server = "127.0.0.1:6666" }, fields)))
        return { N.lua("return require('straps-org.schedule').is_neovim_open()"), #vim.fn.readdir(open) }
      end
      T.eq({ { true, 1 }, { false, 0 }, { false, 0 } }, { counts({ pid_start = start }), counts({ pid_start = start .. "1" }), counts({}) })
    end
  end)
  N.lua("require('straps-org.schedule').PROCESS_FILE = '/proc/%d/stat'")
  local own = N.lua("local schedule = require('straps-org.schedule') return { pid = vim.uv.os_getpid(), server = vim.v.servername, "
    .. "pid_start = schedule.start_of(vim.uv.os_getpid()) }")
  local function own_counts(start)
    write(open .. "1.json", vim.json.encode({ pid = own.pid, server = own.server, pid_start = start }))
    return N.lua("return require('straps-org.schedule').is_neovim_open()")
  end
  local by_own = { own_counts(own.pid_start), own_counts(own.pid_start .. "1"), own_counts(nil) }
  other:kill("sigterm")
  other:wait(TEXT_LIMIT)
  if not ok then error(problem, 0) end
  T.eq({ true, false, true }, by_own)
end)

T.test("a Neovim that is open tells itself, and the check tells when it is closed or killed before the answer", function()
  local N, P = harness()
  config(P)
  write(P.folder .. "/org/a.org", TASK)
  local other = made.begin({ folder = P.folder })
  other.lua([[
    for name, value in pairs((...)) do vim.env[name] = value end
    _G.schedule = require("straps-org.schedule")
    schedule.setup()
    index.refresh(function() schedule.look() end)
  ]], P.env)
  other.saw('"Summarize the week" is due')
  T.eq({ { "A Neovim is open and tells you itself", 1 }, {} }, { (function(result) return { result.told, result.due } end)(check(N, P)), P.log() })
  local marks = P.env.XDG_STATE_HOME .. "/nvim/straps-org/open"
  T.eq(1, #vim.fn.readdir(marks))
  local mark = marks .. "/" .. vim.fn.readdir(marks)[1]
  local old = os.time() - 151
  vim.uv.fs_utime(mark, old, old)
  T.eq({ "A Neovim is open and tells you itself", {} }, { check(N, P).told, P.log() })
  local fields = vim.json.decode(read(mark))
  fields.awake = fields.awake - 151
  write(mark, vim.json.encode(fields))
  vim.uv.fs_utime(mark, old, old)
  check(N, P)
  T.eq(SAID, P.log()[1])
  vim.uv.fs_utime(mark, os.time(), os.time())
  vim.uv.kill(other.lua("return vim.uv.os_getpid()"), "sigkill")
  other.child.stop()
  vim.fn.delete(P.env.XDG_STATE_HOME .. "/nvim/straps-org/schedule", "rf")
  check(N, P)
  T.eq({ SAID, 0 }, { P.log()[1], #vim.fn.readdir(marks) })
end)

T.test("a Neovim that quits or stops looking no longer counts as open", function()
  local N, P = harness()
  write(P.folder .. "/org/a.org", TASK)
  local other = made.begin({ folder = P.folder })
  local marks = P.env.XDG_STATE_HOME .. "/nvim/straps-org/open"
  local function look()
    other.lua([[
      for name, value in pairs((...)) do vim.env[name] = value end
      _G.schedule = require("straps-org.schedule")
      schedule.setup()
      _G.looked = false
      index.refresh(function() schedule.look() _G.looked = true end)
    ]], P.env)
    other.wait("return looked")
    return #vim.fn.readdir(marks)
  end
  T.eq(1, look())
  other.lua("schedule.stop()")
  T.eq(0, #vim.fn.readdir(marks))
  T.eq(1, look())
  other.lua("vim.api.nvim_exec_autocmds('VimLeavePre', {})")
  T.eq(0, #vim.fn.readdir(marks))
  other.child.stop()
end)

T.test("after later, the check tells once more when the hour is over", function()
  local N, P = harness()
  config(P)
  write(P.folder .. "/org/a.org", TASK)
  check(N, P)
  P.log()
  local key = vim.fn.sha256("id\nweek")
  local state = P.env.XDG_STATE_HOME .. "/nvim/straps-org/schedule/" .. key .. ".json"
  write(state, vim.json.encode({ later = os.time() + 600 }))
  T.eq({ 0, {} }, { check(N, P).due, P.log() })
  write(state, vim.json.encode({ later = os.time() - 1 }))
  check(N, P)
  T.eq(SAID, P.log()[1])
  check(N, P)
  T.eq({}, P.log())
end)

T.test("a notification that fails is reported and sent again by the next check", function()
  local N, P = harness()
  config(P)
  write(P.folder .. "/org/a.org", TASK)
  P.fails("bus", 1, "notify-send", "The name org.freedesktop.Notifications was not provided")
  T.eq({ "no notification could be shown: notify-send ended with code 1: The name org.freedesktop.Notifications was not provided" },
    check(N, P).problems)
  P.fails("bus", 1, "notify-send", "The name org.freedesktop.Notifications was not provided by any .service files")
  has(check(N, P).problems[1], "by any .service files. No program that displays notifications runs in this session.")
  P.fails("bus", 1, "notify-send", "The name is not activatable")
  has(check(N, P).problems[1], "The name is not activatable. No program that displays notifications runs in this session.")
  P.works("bus")
  P.without("notify-send")
  P.log()
  has(check(N, P).problems[1],
    "no notification could be shown: neither notify-send nor busctl was found, so the timer cannot tell you anything. ")
  N.org("schedule on")
  has(N.question(), "! Neither notify-send nor busctl was found, so the timer cannot tell you anything. ")
  N.key("n")
  P.stub("notify-send")
  P.log()
  T.eq({}, check(N, P).problems)
  T.eq(SAID, P.log()[1])
end)

local function sent(P) return vim.split((read(P.env.STUBS .. "/sent") or ""):sub(2, -2), "><", { plain = true }) end

T.test("without notify-send, busctl gets the text unchanged and without a shell", function()
  local N, P = harness({ "systemctl", "busctl" })
  config(P)
  local title = [[--x "%s" $HOME `id` \n 'q' <b>ü 日本</b> &amp;]]
  write(P.folder .. "/org/a.org", (TASK:gsub("Summarize the week", function() return title end)))
  local result = check(N, P)
  T.eq({ {}, "A notification was shown for 1 task" }, { result.problems, result.told })
  local given = sent(P)
  local text = given[14]
  T.eq({ "--user", "--quiet", "--", "call", "org.freedesktop.Notifications",
    "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
    "Notify", "susssasa{sv}i", "straps-org", "0", "", "A scheduled task is due", text, "0", "0", "-1" }, given)
  has(text, "\n")
  has(text, "In Neovim, ,md shows the question")
  has(text, title:sub(1, 30))
  P.log()
  check(N, P)
  T.eq({}, P.log())
  vim.fn.delete(P.env.XDG_STATE_HOME .. "/nvim/straps-org/schedule", "rf")
  write(P.env.STUBS .. "/markup", "")
  check(N, P)
  T.eq((text:gsub("[&<>]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" })), sent(P)[14])
  T.eq(true, N.lua("return require('straps-org.remind').desktop_command('a', 'b', true) == nil"))
end)

T.test("an error of busctl is reported and tried again, and a late answer is not", function()
  local N, P = harness({ "systemctl", "busctl" })
  config(P)
  write(P.folder .. "/org/a.org", TASK)
  local quick = { "lua package.preload['straps-org.timer'] = function() local it = "
    .. "dofile(vim.api.nvim_get_runtime_file('lua/straps-org/timer.lua', false)[1]) it.NOTIFY = 300 return it end", "-c" }
  P.fails("bus", 1, "GetCapabilities", "Failed to connect to user scope bus via local transport: No such file or directory")
  has(check(N, P).problems[1],
    "no notification could be shown: busctl ended with code 1: Failed to connect to user scope bus via local transport: "
    .. "No such file or directory. The session bus of the desktop cannot be reached")
  P.works("bus")
  P.fails("bus", 1, " Notify ", "Call failed: Access denied")
  T.eq({ "no notification could be shown: busctl ended with code 1: Call failed: Access denied" }, check(N, P).problems)
  P.works("bus")
  write(P.env.STUBS .. "/slow-ask", "")
  T.eq({ "no notification could be shown: busctl did not end within 0.3 seconds" }, check(N, P, quick).problems)
  vim.uv.fs_unlink(P.env.STUBS .. "/slow-ask")
  write(P.env.STUBS .. "/slow", "")
  T.eq({ "busctl did not end within 0.3 seconds, so it is not known whether you saw the notification for 1 task. It is not sent again" },
    check(N, P, quick).problems)
  vim.uv.fs_unlink(P.env.STUBS .. "/slow")
  P.log()
  check(N, P)
  T.eq({}, P.log())
end)

T.test("on, status and checkhealth name the program for notifications and say when nothing displays them", function()
  local N, P = harness({ "systemctl", "busctl" })
  local program = "Notifications go through busctl, which is part of systemd."
  local function seen()
    N.org("schedule on")
    local text = N.question()
    N.key("n")
    has(text, program)
    local lines, problems = unpack(N.lua("local a, b = timer.report(true) return { table.concat(a, '\\n'), table.concat(b, '\\n') }"))
    has(lines, program)
    return { on = text:find("! No program that displays notifications runs in this session", 1, true) ~= nil
      or text:find("! The session bus of the desktop did not answer", 1, true) ~= nil and "bus", status = problems }
  end
  T.eq({ on = false, status = "" }, seen())
  write(P.env.STUBS .. "/hidden", "")
  T.eq({ on = true, status = "" }, seen())
  has(N.lua("return table.concat((timer.report(true)), '\\n')"), "start one, for example dunst or mako.")
  local result = P.env.XDG_STATE_HOME .. "/nvim/straps-org/timer.json"
  write(result, vim.json.encode({ at = os.time() }))
  has(seen().status, "start one, for example dunst or mako.")
  vim.uv.fs_unlink(result)
  write(P.env.STUBS .. "/startable", "")
  T.eq({ on = false, status = "" }, seen())
  P.fails("bus", 1, "NameHasOwner", "Failed to connect")
  T.eq("bus", seen().on)
  for _, line in ipairs(P.log()) do lacks(line, "org.freedesktop.Notifications Notify") end
  T.eq("The timer is off. :Org schedule on turns it on.", N.report()[1])
  N.lua("vim.cmd('checkhealth straps-org')")
  has(N.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')"), program)
end)

T.test("the package for notify-send is named for the system", function()
  local N, P = harness()
  local place = P.folder .. "/os-release"
  local function advice(text)
    write(place, text)
    return N.lua([[
      local notifier, place = require("straps-org.notifier"), ...
      local usual = notifier.OS_RELEASE
      notifier.OS_RELEASE = { place .. ".missing", place }
      local text = notifier.install_text()
      notifier.OS_RELEASE = usual
      return text
    ]], place)
  end
  for text, expected in pairs({ ["ID=debian\n"] = "apt install libnotify-bin",
    ["ID=ubuntu\nID_LIKE=debian\n"] = "apt install libnotify-bin",
    ['ID="linuxmint"\nID_LIKE="ubuntu debian"\n'] = "apt install libnotify-bin", ["ID=fedora\n"] = "dnf install libnotify",
    ['ID="rocky"\nID_LIKE="rhel centos fedora"\n'] = "dnf install libnotify", ["NAME=x\nID=arch\n"] = "pacman -S libnotify",
    ['ID="opensuse-tumbleweed"\nID_LIKE="opensuse suse"\n'] = "zypper install libnotify-tools", ["ID=alpine\n"] = "apk add libnotify" }) do
    T.eq({ text, "Run " .. expected .. " as root to install notify-send" }, { text, advice(text) })
  end
  T.eq("Add pkgs.libnotify to environment.systemPackages to install notify-send", advice("ID=nixos\n"))
  for _, text in ipairs({ "", "ID=other\nID_LIKE=\n" }) do
    T.eq("Install the package that has notify-send. Its name is often libnotify", advice(text))
  end
end)

T.test("notify-send in the Nix store counts only if the nvim of the timer brings it", function()
  local N, P = harness({ "systemctl" })
  local store = "/nix/store/no-such-libnotify/bin"
  N.lua([[
    local store = ...
    _G.usual_executable, _G.usual_path = vim.fn.executable, vim.env.PATH
    vim.fn.executable = function(name)
      if name == "notify-send" then return vim.env.PATH:find(store, 1, true) and 1 or 0 end
      return usual_executable(name)
    end
  ]], store)
  local function program(text, path)
    vim.uv.fs_unlink(P.folder .. "/bin/nvim")
    write(P.folder .. "/bin/nvim", text)
    vim.uv.fs_chmod(P.folder .. "/bin/nvim", 493)
    N.org("schedule on")
    local shown = N.question()
    N.key("n")
    local notice = N.lua(
      "vim.env.PATH = usual_path .. ... local a = timer.notice() vim.env.PATH = usual_path return a or false", path or "")
    T.eq(notice == false, shown:find("Neither notify-send nor busctl was found", 1, true) ~= nil)
    return notice
  end
  local wrapper = "#!/bin/sh\nPATH='" .. store .. "'$PATH\nexec /nix/store/none/bin/nvim\n"
  write(P.folder .. "/inner/bin/nvim", wrapper)
  write(P.folder .. "/inner/bin/.nvim-wrapped", wrapper)
  T.eq("Notifications go through notify-send.", program(
    "#!/bin/sh\nexec -a \"$0\" \"" .. P.folder .. "/inner/bin/.nvim-wrapped\" \"$@\"\n"))
  T.eq({ "Notifications go through notify-send.", "Notifications go through notify-send.", false, false }, { program(wrapper),
    program("#!/bin/sh\nexec " .. P.folder .. "/inner/bin/nvim \"$@\"\n"), program("#!/bin/sh\nexec /none/bin/nvim\n"),
    program("#!/bin/sh\nexec /none/bin/nvim\n", ":" .. store) })
  N.lua("vim.fn.executable = usual_executable")
end)

T.test("the timer starts the wrapper or the AppImage of this Neovim, not the program inside", function()
  local N, P = harness()
  local inside, package = P.folder .. "/mount/usr/bin/nvim", P.folder .. "/package"
  N.lua("local inside = ... _G.usual_program, timer.program_path = timer.program_path, function() return inside end", inside)
  local function started(env)
    return N.lua([[
      local env = ...
      for name, value in pairs(env) do vim.env[name] = value end
      local path = vim.env.PATH
      vim.env.PATH = "/none"
      local out = timer.nvim()
      vim.env.PATH = path
      for name in pairs(env) do vim.env[name] = nil end
      return out
    ]], env)
  end
  for _, file in ipairs({ package .. "/bin/nvim", P.folder .. "/nvim.appimage" }) do
    write(file, "exec " .. inside .. "\n")
    vim.uv.fs_chmod(file, 493)
  end
  local manifest, image = { NVIM_SYSTEM_RPLUGIN_MANIFEST = package .. "/rplugin.vim" }, P.folder .. "/nvim.appimage"
  T.eq({ package .. "/bin/nvim", inside }, { started(manifest), started({ HOME = P.env.HOME }) })
  N.lua("vim.env.HOME = ...", P.env.HOME)
  T.eq({ image, inside, inside }, { started({ APPIMAGE = image, APPDIR = P.folder .. "/mount" }),
    started({ APPIMAGE = image, APPDIR = P.folder .. "/other" }), started({ APPIMAGE = image .. ".gone", APPDIR = P.folder .. "/mount" }) })
  N.lua("vim.env.NVIM_SYSTEM_RPLUGIN_MANIFEST = ...", manifest.NVIM_SYSTEM_RPLUGIN_MANIFEST)
  N.org("schedule on")
  has(N.question(), "This Neovim runs from " .. package .. "/bin/nvim")
  N.key("n")
  vim.fn.mkdir(P.folder .. "/outer/bin", "p")
  assert(vim.uv.fs_symlink(package .. "/bin/nvim", P.folder .. "/outer/bin/.nvim-wrapped"))
  vim.uv.fs_unlink(P.folder .. "/bin/nvim")
  write(P.folder .. "/bin/nvim", "#!/bin/sh\nexec " .. P.folder .. "/outer/bin/.nvim-wrapped\n")
  vim.uv.fs_chmod(P.folder .. "/bin/nvim", 493)
  N.org("schedule on")
  lacks(N.question(), "This Neovim runs from")
  N.key("n")
  write(package .. "/bin/nvim", "exec /another/nvim\n")
  T.eq(inside, N.lua("return timer.this_neovim()"))
  N.lua("vim.env.NVIM_SYSTEM_RPLUGIN_MANIFEST = nil timer.program_path = usual_program")
end)

T.test("a notification without an answer in time is reported and not sent again", function()
  local N, P = harness()
  config(P)
  write(P.folder .. "/org/a.org", TASK)
  write(P.env.STUBS .. "/slow", "")
  T.eq({ "notify-send did not end within 0.3 seconds, so it is not known whether you saw the notification for 1 task. "
    .. "It is not sent again" }, check(N, P, { "lua package.preload['straps-org.timer'] = function() local it = "
      .. "dofile(vim.api.nvim_get_runtime_file('lua/straps-org/timer.lua', false)[1]) it.NOTIFY = 300 return it end", "-c" }).problems)
  has(N.report()[2], "it is not known whether you saw the notification")
  P.log()
  vim.uv.fs_unlink(P.env.STUBS .. "/slow")
  local again = check(N, P)
  T.eq({ { "an earlier check did not learn whether you saw the notification for 1 task. It is not sent again" }, {} },
    { again.problems, P.log() })
  T.eq(nil, again.told)
  write(P.folder .. "/org/b.org", (TASK:gsub("ID: week", "ID: other")))
  local more = check(N, P)
  T.eq({ again.problems, "A notification was shown for 1 task", SAID }, { more.problems, more.told, P.log()[1] })
  local last = check(N, P)
  T.eq({ again.problems, "The notification was sent before", {} }, { last.problems, last.told, P.log() })
  write(P.folder .. "/org/a.org", (TASK:gsub("TODO", "DONE")))
  T.eq({}, check(N, P).problems)
end)

T.test("the check ends and says why when the configuration or the files are wrong", function()
  local N, P = harness()
  local first, second = start_text(P)
  write(P.folder .. "/org/a.org", TASK)
  config(P, first .. "error('broken on purpose')\n" .. second)
  has(check(N, P).problems[1], "the setup of straps-org did not run in this check, so your files are not known. The last error at the start of Neovim: ")
  has(check(N, P).problems[1], "broken on purpose")
  T.eq({}, P.log())
  config(P, first .. (second:gsub("prefix", "prefixx")))
  has(check(N, P).problems[1], "the setup of straps-org failed: ")
  config(P, first .. (second:gsub("/org\"", "/missing\"")))
  has(check(N, P).problems[1], "missing was not read (it does not exist)")
  config(P, ("vim.opt.runtimepath:prepend(%q)\n"):format(vim.fs.dirname(here)) .. second)
  has(check(N, P).problems[1], "Straps is missing or too old, so no scheduled task can start")
  config(P)
  T.eq({ "it took longer than 0 seconds" }, check(N, P, { "lua package.preload['straps-org.timer'] = function() local it = "
    .. "dofile(vim.api.nvim_get_runtime_file('lua/straps-org/timer.lua', false)[1]) it.LIMIT = 0 return it end", "-c" }).problems)
end)

T.test("a prompt, a swap file and a missing plugin do not hold the check, and status says that it did not end", function()
  local N, P = harness()
  local first, second = start_text(P)
  write(P.folder .. "/org/a.org", TASK)
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  T.eq({ "The timer is on and looks every 10 minutes.\nNo check ended yet.\nNotifications go through notify-send.", "" }, N.report())
  local began = P.env.XDG_STATE_HOME .. "/nvim/straps-org/timer.began"
  local function did_not_end()
    has(N.report()[1], "A check runs now.")
    write(began, tostring(os.time() - 131))
    has(N.report()[2], "did not end. Your configuration waits for a key or stops with an error, or straps-org was not found. "
      .. "systemd says: Result=exit-code, ExecMainStatus=1. To see it, run in a terminal: '" .. P.folder .. "/bin/nvim' '--headless'")
  end
  config(P, first .. "vim.fn.input('Name: ')\n" .. second)
  T.eq(nil, (check(N, P, nil, 3)))
  did_not_end()
  config(P, "-- nothing")
  local _, process = check(N, P)
  T.eq({ 1, true }, { process.code, process.stderr:find("module 'straps-org.schedule' not found", 1, true) ~= nil })
  did_not_end()
  local held = vim.system({ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-c", "edit " .. P.folder .. "/org/a.org",
    "-c", "call timer_start(12000, {-> execute('qall!')})", "-c", "call setline(1, '* changed')", "-c", "preserve" },
    { env = P.env, clear_env = true })
  local is_swapped = vim.wait(5000, function() return #files_of(P.env.XDG_STATE_HOME .. "/nvim/swap") > 0 end, 20)
  held:kill("sigkill")
  held:wait(TEXT_LIMIT)
  T.eq(true, is_swapped)
  config(P, first .. second .. "vim.cmd.edit(" .. ("%q"):format(P.folder .. "/org/a.org") .. ")\n")
  local result = check(N, P)
  T.eq({ {}, 1 }, { result.problems, result.due })
end)

T.test("the check finds a setup that waits for an Org file or for the end of the start", function()
  local N, P = harness()
  local first, second = start_text(P)
  write(P.folder .. "/org/a.org", TASK)
  local plugin, rest = first:match("^(vim%.opt[^\n]*\n)(.*)$")
  config(P, rest .. "vim.api.nvim_create_autocmd('FileType', { pattern = 'org', once = true, callback = function()\n" .. plugin .. second .. "end })\n")
  T.eq({ {}, 1 }, (function(result) return { result.problems, result.due } end)(check(N, P)))
  P.log()
  vim.fn.delete(P.env.XDG_STATE_HOME .. "/nvim/straps-org", "rf")
  config(P, first .. "vim.api.nvim_create_autocmd('VimEnter', { callback = function() vim.defer_fn(function()\n" .. second .. "end, 300) end })\n")
  T.eq({ {}, 1 }, (function(result) return { result.problems, result.due } end)(check(N, P)))
  T.eq(SAID, P.log()[1])
end)

T.test("status and checkhealth show the last check, and say when no check comes", function()
  local N, P = harness()
  config(P)
  write(P.folder .. "/org/a.org", TASK .. TASK:gsub("AUTOSTART: ask", "AUTOSTART: soon"):gsub(":ID: week\n", ""))
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  local at = check(N, P).at
  local report = N.report()
  has(report[1], "Last check: " .. os.date("%Y-%m-%d %H:%M", at))
  has(report[1], "It read 1 Org file with 1 open AUTOSTART heading, and 1 is due.\n"
    .. "1 more open heading has an AUTOSTART line that starts nothing. :checkhealth straps-org names it.\n"
    .. "A notification was shown for 1 task.")
  T.eq("", report[2])
  local state = P.env.XDG_STATE_HOME .. "/nvim/straps-org/"
  local last = vim.json.decode(read(state .. "timer.json"))
  last.at, last.problems = os.time() - 1501, { "something is wrong" }
  write(state .. "timer.json", vim.json.encode(last))
  write(state .. "timer.began", tostring(last.at))
  N.org("schedule status")
  N.saw("In the last check: something is wrong.\nThe last check is older than it should be.")
  N.lua("vim.cmd('checkhealth straps-org')")
  local health = N.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
  has(health, "In the last check: something is wrong.")
  has(health, "straps-org-timer")
  has(health, "Notifications go through notify-send.")
  N.lua("vim.cmd('bwipeout!')")
  P.without("notify-send")
  N.lua("require('straps-org.config').options().remind.notify = function() end vim.cmd('checkhealth straps-org')")
  health = N.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
  N.lua("require('straps-org.config').options().remind.notify = nil")
  has(health, "Your function remind.notify shows them.")
  has(health, "Neither notify-send nor busctl was found, so the timer cannot tell you anything. ")
  P.stub("notify-send")
  vim.uv.fs_unlink(state .. "timer.json")
  vim.uv.fs_unlink(state .. "timer.began")
  local old = os.time() - 1501
  for name in vim.fs.dir(P.units) do vim.uv.fs_utime(P.units .. name, old, old) end
  has(N.report()[2], "No check began since the timer was turned on.")
  write(state .. "timer.json", "[1")
  has(N.report()[2], "No check began since the timer was turned on.")
  vim.fn.delete(P.units, "rf")
  write(state .. "timer.json", vim.json.encode({ at = os.time() }))
  T.eq("", N.report()[2])
  has(N.report()[1], "No timer of straps-org is on. The check was started by cron, by hand or by an earlier timer.")
end)

T.test("off lets an unattended run finish, and status names the last run and a missing file for runs", function()
  local N, P = harness()
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  T.eq(true, N.lua("return timer.starts_runs()"))
  local state = P.env.XDG_STATE_HOME .. "/nvim/straps-org/"
  write(state .. "timer.json", vim.json.encode({ at = os.time(), files = 1, tasks = 1, due = 0 }))
  write(state .. "run.began", tostring(os.time() - 60))
  has(N.report()[1], "The process for unattended runs began at " .. os.date("%Y-%m-%d %H:%M", os.time() - 60)
    .. " and works, or it was stopped.")
  write(state .. "run.began", tostring(os.time() - 11500))
  has(N.report()[2], "did not end. systemd says: Result=exit-code, ExecMainStatus=1.")
  write(state .. "run.json", vim.json.encode({ at = os.time(), title = "Update", problems = { "something is wrong" } }))
  has(N.report()[1], 'Last process for unattended runs: ' .. os.date("%Y-%m-%d %H:%M") .. '. It worked on "Update".')
  has(N.report()[2], "In the last process for unattended runs: something is wrong.")
  write(P.env.STUBS .. "/run-works", "")
  N.org("schedule off")
  N.saw("The unattended run that works now goes on to its end, so ")
  lacks(table.concat(P.log(), "\n"), "stop straps-org-run")
  T.eq({ { "straps-org-run.service" }, true, false }, { vim.fn.readdir(P.units),
    vim.uv.fs_stat(state .. "run.began") ~= nil, vim.uv.fs_stat(state
    .. "run.json") ~= nil })
  has(N.report()[1], "straps-org-run.service is left from an unattended run. Run :Org schedule off after the run to remove it.")
  vim.uv.fs_unlink(P.env.STUBS .. "/run-works")
  N.org("schedule off")
  N.saw("the timer is off. Removed: ")
  T.eq({}, vim.fn.readdir(P.units))
  with_answer(N, "schedule on", "y")
  N.saw("the timer is on")
  vim.uv.fs_unlink(P.units .. "straps-org-run.service")
  T.eq(false, N.lua("return timer.starts_runs()"))
  has(N.report()[2], "The file for unattended runs is missing, so a heading with AUTOSTART: unattended counts like ask. :Org "
    .. "schedule on writes it.")
end)

T.test("two checks at the same time tell once", function()
  local N, P = harness()
  config(P)
  write(P.folder .. "/org/a.org", TASK)
  P.safe()
  local both = {}
  for index = 1, 2 do both[index] = vim.system(limited(command(N), LONGEST), { env = P.env, clear_env = true }) end
  for _, each in ipairs(both) do T.eq(0, each:wait((LONGEST + 1) * 1000).code) end
  T.eq({ SAID, "In Neovim, ,md shows the question" }, P.log())
end)

if NOW then NOW.child.stop() end
