local config = require("straps-org.config")

local M = {}
local api = vim.api

M.STEPS = 8

local GRADIENTS = {
  You = { "Function", "String" }, Cinch = { "DiagnosticWarn", "Constant" }, System = { "Comment", "Comment" }, Notice = { "Special",
    "Function" },
}
local SOURCES = {
  open = "Comment", running = "Function", waiting = "DiagnosticWarn", done = "DiagnosticOk", dropped = "Comment",
    failed = "DiagnosticError",
}
local EYECANDY = {
  open = "StrapsEyecandyMuted", running = "StrapsEyecandyWorkingFg", waiting = "StrapsEyecandyWait", done = "StrapsEyecandyEndOk",
  dropped = "StrapsEyecandyMuted", failed = "StrapsEyecandyFail",
}

local function channels(value) return math.floor(value / 65536), math.floor(value / 256) % 256, value % 256 end

local function mix(from, to, part)
  local a, b, c = channels(from)
  local x, y, z = channels(to)
  local function between(one, two) return math.floor(one + (two - one) * part + 0.5) end
  return between(a, x) * 65536 + between(b, y) * 256 + between(c, z)
end

local function luminance(value)
  local function linear(channel)
    channel = channel / 255
    return channel <= 0.03928 and channel / 12.92 or ((channel + 0.055) / 1.055) ^ 2.4
  end
  local r, g, b = channels(value)
  return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
end

function M.contrast(one, two)
  local a, b = luminance(one), luminance(two)
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05)
end

local function group_of(name) return api.nvim_get_hl(0, { name = name, link = false }) end

local function legible(color, normal, least)
  for step = 0, 10 do
    local tried = mix(color, normal.fg, step / 10)
    if M.contrast(tried, normal.bg) >= least then return tried end
  end
  return normal.fg
end

local function normal_colors()
  local normal, dark = group_of("Normal"), vim.o.background == "dark"
  return { fg = normal.fg or (dark and 0xe0e2ea or 0x14161b), bg = normal.bg or (dark and 0x14161b or 0xe0e2ea) }
end

local function exists(name) return next(api.nvim_get_hl(0, { name = name })) ~= nil end

function M.gradient(kind, step) return "StrapsOrg" .. kind .. step end

function M.state(look) return "StrapsOrgState" .. look end

local made = {}

function M.apply()
  local normal = normal_colors()
  local fg, bg = normal.fg, normal.bg
  local function set(name, value)
    name = "StrapsOrg" .. name
    if exists(name) and not vim.deep_equal(made[name], api.nvim_get_hl(0, { name = name })) then return end
    api.nvim_set_hl(0, name, value)
    made[name] = api.nvim_get_hl(0, { name = name })
  end
  local function shade(part) return legible(mix(bg, fg, part), normal, 3) end
  local function hue(name, least) return legible(group_of(name).fg or fg, normal, least or 3) end
  for kind, pair in pairs(GRADIENTS) do
    local from, to = group_of(pair[1]).fg or fg, group_of(pair[2]).fg or fg
    for step = 1, M.STEPS do
      local theirs = "StrapsEyecandy" .. kind .. step
      local color = legible(mix(from, to, (step - 1) / (M.STEPS - 1)), normal, 3)
      set(kind .. step, exists(theirs) and { link = theirs } or { fg = color, ctermfg = group_of(pair[1]).ctermfg })
    end
  end
  for look, source in pairs(SOURCES) do
    set("State" .. look, exists(EYECANDY[look]) and { link = EYECANDY[look] } or { fg = hue(source), ctermfg = group_of(source).ctermfg })
  end
  local panel, note, accent = mix(bg, fg, 0.055), mix(bg, hue("String"), 0.1), hue("Function", 4.5)
  local function on(back, front, more)
    return vim.tbl_extend("force", { bg = back, fg = front and legible(front, { fg = fg, bg = back }, 4.5) }, more or {})
  end
  set("Title", { fg = fg, bold = true })
  set("Title2", { fg = fg, bold = true })
  set("Title3", { fg = accent })
  set("Title4", { fg = accent, italic = true })
  set("TitleDone", { fg = legible(mix(bg, fg, 0.55), normal, 4.5) })
  set("Dim", { fg = legible(mix(bg, fg, 0.5), normal, 4.5) })
  set("Faint", { fg = shade(0.35) })
  set("Tag", { fg = hue("Special", 4.5), italic = true })
  set("High", { fg = hue("DiagnosticError"), bold = true })
  set("Soon", { fg = hue("DiagnosticWarn", 4.5), bold = true })
  set("Late", { fg = hue("DiagnosticError", 4.5), bold = true })
  set("Chosen", { fg = bg, bg = accent, bold = true })
  set("Link", { fg = accent, underline = true })
  set("Date", { fg = hue("Special", 4.5) })
  set("Code", on(mix(bg, fg, 0.09), hue("String")))
  set("Panel", { bg = panel })
  set("PanelDim", on(panel, mix(bg, fg, 0.5)))
  set("PanelName", on(panel, accent, { bold = true }))
  set("Note", { bg = note })
  set("NoteName", on(note, hue("String"), { bold = true }))
  local ask = mix(bg, hue("DiagnosticWarn"), 0.16)
  set("Ask", { bg = ask, ctermbg = vim.o.background == "dark" and 236 or 254 })
  set("AskText", { fg = legible(fg, { fg = fg, bg = ask }, 4.5) })
  set("AskDim", { fg = legible(mix(bg, fg, 0.6), { fg = fg, bg = ask }, 4.5) })
  set("Bold", { bold = true })
  set("Italic", { italic = true })
  set("Underline", { underline = true })
  set("Strike", { strikethrough = true })
  set("Entity", { fg = hue("Special", 4.5) })
end

local WORDS = {
  running = { "DOING", "STARTED", "RUNNING", "INPROGRESS", "IN-PROGRESS", "IN_PROGRESS", "NEXT", "ACTIVE" },
  waiting = { "WAIT", "WAITING", "HOLD", "BLOCKED", "ASK", "QUESTION", "REVIEW" },
  dropped = { "CANCELLED", "CANCELED", "CANCELL", "DROPPED", "WONTFIX", "OBSOLETE" },
  failed = { "FAILED", "FAIL", "ERROR" },
}
local LOOK_OF = {}
for look, words in pairs(WORDS) do
  for _, word in ipairs(words) do LOOK_OF[word] = look end
end

function M.of(heading)
  if not heading.state then return nil end
  return config.options().looks[heading.state] or LOOK_OF[heading.state:upper()] or (heading.done and "done" or "open")
end

function M.word(heading)
  local word = heading.state:lower():gsub("[_-]", " ")
  return word == "todo" and "to do" or word
end

function M.setup()
  M.apply()
  local group = api.nvim_create_augroup("StrapsOrgLook", {})
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = function()
    made = {}
    vim.schedule(M.apply)
  end })
  api.nvim_create_autocmd("OptionSet", { group = group, pattern = "background", callback = function() vim.schedule(M.apply) end })
end

return M
