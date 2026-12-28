local M = {}
local fn, uv = vim.fn, vim.uv

M.OS_RELEASE = { "/etc/os-release", "/usr/lib/os-release" }
M.ASK, M.SPARE = 2000, 50

local SERVICE, OBJECT = "org.freedesktop.Notifications", "/org/freedesktop/Notifications"
local BUS = { "busctl", "--user", "--", "call", "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus" }
local CAPABILITIES = { "busctl", "--user", "--", "call", SERVICE, OBJECT, SERVICE, "GetCapabilities" }
local SYSTEMS = { debian = "apt install libnotify-bin", ubuntu = "apt install libnotify-bin", fedora = "dnf install libnotify",
  arch = "pacman -S libnotify", opensuse = "zypper install libnotify-tools", suse = "zypper install libnotify-tools",
  alpine = "apk add libnotify" }
local NO_DISPLAY = "No program that displays notifications runs in this session. A desktop has one. With a small window manager, "
  .. "start one, for example dunst or mako"

local function read_system()
  local out = {}
  for _, path in ipairs(M.OS_RELEASE) do
    local file = io.open(path, "rb")
    if file then
      for line in file:lines() do
        local name, value = line:match("^([%u_]+)=[\"']?(.-)[\"']?%s*$")
        if name then out[name] = value end
      end
      file:close()
      return out
    end
  end
  return out
end

function M.install_text()
  local system = read_system()
  local names = vim.list_extend({ system.ID or "" }, vim.split(system.ID_LIKE or "", "%s+", { trimempty = true }))
  for _, name in ipairs(names) do
    if name == "nixos" then return "Add pkgs.libnotify to environment.systemPackages to install notify-send" end
    if SYSTEMS[name] then return ("Run %s as root to install notify-send"):format(SYSTEMS[name]) end
  end
  return "Install the package that has notify-send. Its name is often libnotify"
end

function M.missing() return "neither notify-send nor busctl was found, so the timer cannot tell you anything. " .. M.install_text() end

local function escaped(text) return (text:gsub("[&<>]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" })) end

function M.bus_command(title, text)
  return { "busctl", "--user", "--quiet", "--", "call", SERVICE, OBJECT, SERVICE, "Notify", "susssasa{sv}i", "straps-org", "0", "",
    title, text, "0", "0", "-1" }
end

local function usual_command(title, text) return require("straps-org.remind").desktop_command(title, text, true) end

function M.program()
  local usual = usual_command("", "")
  return usual and usual[1] or fn.executable("busctl") == 1 and "busctl" or nil
end

local function ask_bus(...)
  local ok, result = pcall(function(...)
    return vim.system(vim.list_extend(vim.list_slice(BUS), { ... }), { text = true, timeout = M.ASK }):wait()
  end, ...)
  return ok and result.code == 0 and result.stdout or nil
end

function M.display_problem()
  if fn.executable("busctl") == 0 then return nil end
  local owned = ask_bus("NameHasOwner", "s", SERVICE)
  if not owned then return "The session bus of the desktop did not answer, so it is not known whether notifications are displayed" end
  if owned:find("true", 1, true) then return nil end
  local names = ask_bus("ListActivatableNames")
  if names and names:find('"' .. SERVICE .. '"', 1, true) then return nil end
  return NO_DISPLAY
end

local function failure(argv, result)
  local text = vim.trim(result.stderr or "")
  if text:find("not provided by any", 1, true) or text:find("not activatable", 1, true) then text = text .. ". " .. NO_DISPLAY end
  if text:find("Failed to connect", 1, true) then text = text .. ". The session bus of the desktop cannot be reached" end
  return ("%s ended with code %d: %s"):format(argv[1], result.code, text ~= "" and text or "no text")
end

local function run(argv, limit, done)
  local began = uv.hrtime()
  local started, problem = pcall(vim.system, argv, { text = true, timeout = limit }, vim.schedule_wrap(function(result)
    local is_late = result.code == 124 or result.code ~= 0 and (uv.hrtime() - began) / 1e6 + M.SPARE >= limit
    if is_late then return done("late", ("%s did not end within %g seconds"):format(argv[1], limit / 1000)) end
    if result.code ~= 0 then return done("failed", failure(argv, result)) end
    done("shown", result.stdout)
  end))
  if not started then done("failed", tostring(problem)) end
end

function M.send(title, text, limit, done)
  local usual = usual_command(title, text)
  if usual then return run(usual, limit, done) end
  if fn.executable("busctl") == 0 then return done("failed", M.missing()) end
  run(CAPABILITIES, limit, function(result, said)
    if result ~= "shown" then return done("failed", said) end
    local has_markup = (said or ""):find('"body-markup"', 1, true) ~= nil
    run(M.bus_command(title, has_markup and escaped(text) or text), limit, done)
  end)
end

return M
