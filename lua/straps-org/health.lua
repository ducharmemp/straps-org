local M = {}

local uv, health = vim.uv, vim.health

local function in_runtime(name) return vim.api.nvim_get_runtime_file(name, false)[1] end

local function shown(path) return vim.fn.fnamemodify(path, ":~") end

local function check_neovim()
  health.start("straps-org: Neovim and setup")
  local version = tostring(vim.version())
  if vim.fn.has("nvim-0.12") == 1 then health.ok("Neovim " .. version) else
    health.error("Neovim " .. version .. " is too old. straps-org needs 0.12.", { "Install Neovim 0.12 or newer" })
  end
  if vim.g.straps_org_disabled then
    return health.info("vim.g.straps_org_disabled is set, so Org files, keys and :Org are left alone.")
  end
  if require("straps-org").is_ready() then health.ok("The setup of straps-org ran.") else
    health.warn("The setup of straps-org did not run, so your options, the keys outside Org files and the agent tools are missing.",
      { 'Call require("straps-org").setup({ files = { "~/org" } }) in your configuration' })
  end
  local keys = require("straps-org.mappings").left_out()
  if #keys > 0 then
    health.warn("These keys had a mapping already, which stays: " .. table.concat(keys, ", "), { "Set another prefix in setup(), or use :Org" })
  end
end

local function check_orgmode()
  local other = require("straps-org").other_plugin()
  if other == "loaded" then
    health.warn("orgmode.nvim is loaded. Both plugins act on Org files.",
      { "Remove orgmode.nvim, then restart. See :help straps-org-orgmode" })
  elseif other then
    health.info("orgmode.nvim is installed and not loaded. Remove it, because both plugins act on Org files.")
  else
    health.ok("orgmode.nvim is not installed.")
  end
end

local function check_parsers()
  local missing = vim.tbl_filter(function(name)
    local ran, added = pcall(vim.treesitter.language.add, name)
    return not (ran and added) or not vim.treesitter.query.get(name, "highlights")
  end, { "lua", "bash", "python" })
  if #missing == 0 then return health.ok("Tree-sitter parsers for lua, bash and python found.") end
  health.info("No tree-sitter parser with highlights for " .. table.concat(missing, ", ")
    .. ". Source blocks in these languages have no syntax colors. Other languages were not checked.")
end

local function nearest_existing(path)
  while not uv.fs_stat(path) and vim.fs.dirname(path) ~= path do path = vim.fs.dirname(path) end
  return path
end

local function check_folder(about, path)
  local place = nearest_existing(path)
  local stat = uv.fs_stat(place)
  if place ~= path and stat.type ~= "directory" then
    return health.warn(("%s: %s cannot be made, because %s is not a folder."):format(about, shown(path), shown(place)),
      { "Change the option, or move the file" })
  end
  if not uv.fs_access(place, "W") then
    return health.warn(("%s: %s cannot be written."):format(about, shown(place)), { "Change its permissions, or choose another path" })
  end
  health.ok(("%s: %s%s"):format(about, shown(path), place ~= path and " (does not exist yet)" or ""))
end

local function check_files()
  health.start("straps-org: files")
  local options = require("straps-org.config").options()
  if #options.files == 0 then
    health.warn("The option files is empty, so the agenda and searches see only open Org files.",
      { 'Name your files or folders: files = { "~/org" }' })
  end
  for _, entry in ipairs(options.files) do
    if uv.fs_stat(entry.path) then check_folder("files", entry.path) else
      health.warn(("files: %s does not exist."):format(shown(entry.path)), { "Make it, or correct the option files" })
    end
  end
  if options.notes then check_folder("notes", options.notes) end
  check_folder("notebooks", options.notebooks.path)
  if options.export.folder and vim.startswith(vim.fs.normalize(options.export.folder), "/") then
    check_folder("export.folder", vim.fs.normalize(options.export.folder))
  end
end

local function check_programs()
  health.start("straps-org: programs for exports")
  health.info("HTML, Markdown, plain text and calendar files need no other program.")
  local export = require("straps-org.export")
  local used = vim.tbl_filter(function(each) return each.name ~= "pdflatex" or export.makes_pdf ~= false end, export.programs())
  for _, each in ipairs(used) do
    if each.path then
      health.ok(("%s found: %s"):format(each.name, each.path))
      if each.trouble then health.warn(each.trouble, { "Install a newer pandoc: " .. each.page }) end
    else
      local other = each.name == "pdflatex" and vim.iter({ "xelatex", "lualatex" }):find(function(name)
        return vim.fn.executable(name) == 1 end)
      local text = ("%s was not found. It is needed for %s."):format(each.name, each.used_for)
      if other then
        text = text .. (" %s is installed, and straps-org does not use it, because it can read files outside the export."):format(other)
      end
      if each.wrong then
        health.warn(("%s Now %s."):format(text, each.wrong), { ("Correct the option export.%s, or install %s: %s"):format(each.option,
          each.name, each.page) })
      else
        health.info(("%s To use these formats, install it from %s, or name its path in the option export.%s."):format(text, each.page,
          each.option))
      end
    end
  end
end

local function check_reminders()
  health.start("straps-org: reminders")
  local options = require("straps-org.config").options().remind
  health.info(options.active and "Reminders are shown while Neovim is open." or "Reminders are off. remind = true turns them on.")
  local program = vim.iter({ "notify-send", "terminal-notifier" }):find(function(name) return vim.fn.executable(name) == 1 end)
  if options.notify then health.ok("Your function remind.notify shows them.") elseif program then
    health.ok(("%s shows the reminders of the command for cron."):format(program))
  else
    health.info("Neither notify-send nor terminal-notifier was found, so the command for cron prints its reminders.")
  end
end

local function check_unattended()
  local schedule = require("straps-org.schedule")
  local approved, others = 0, 0
  for _, task in ipairs(schedule.tasks()) do
    local about = task.mode == "unattended" and task.is_open and schedule.of(task.outline, task.heading, task.path)
    if about and about.is_approved then approved = approved + 1 elseif about then others = others + 1 end
  end
  if approved + others == 0 then return end
  vim.health.info(("Approved for unattended runs: %d. Without a valid approval, so they count like ask: %d."):format(approved, others))
  local unfit, why_not = require("straps-org.classifier").unfit(), require("straps-org.approval_question").why_not()
  if approved > 0 and why_not then vim.health.warn(why_not .. ". Approved headings count like ask.") end
  if approved > 0 and unfit then
    vim.health.warn("In this Neovim no unattended run could start, because " .. unfit .. ".", { "See :help straps-org-unattended" })
  end
end

local function check_schedule()
  health.start("straps-org: scheduled tasks for agents")
  local unread = require("straps-org.index").unread()
  if unread then return health.warn("They are not known, because " .. unread .. ".", { "Run :checkhealth straps-org again" }) end
  local ready, without_date = 0, 0
  for _, task in ipairs(require("straps-org.schedule").tasks()) do
    if task.problem and not task.heading.done then
      health.warn(("%s:%d: %s. No date starts this heading."):format(shown(task.path), task.heading.row + 1, task.problem),
        { "Write :AUTOSTART: ask or :AUTOSTART: unattended and a date that can be due, or remove the line" })
    elseif task.mode and task.is_open and task.date and task.date.active then
      ready = ready + 1
    elseif task.mode and task.is_open then
      without_date = without_date + 1
    end
  end
  local help = require("straps-org.sessions").available()
    and "An open Neovim asks you when the date comes, except at headings that are approved for unattended runs."
    or "Nothing asks you, because Straps is missing or too old."
  health.info(("%d open %s AUTOSTART and a SCHEDULED date. %s"):format(ready, ready == 1 and "heading has" or "headings have", help))
  if without_date > 0 then
    health.info(("%d open %s AUTOSTART without an active SCHEDULED date, so nothing starts there."):format(without_date,
      without_date == 1 and "heading has" or "headings have"))
  end
  check_unattended()
end

local function check_timer()
  health.start("straps-org: timer for scheduled tasks")
  local lines, problems = require("straps-org.timer").report(true)
  for _, each in ipairs(lines) do health.info(each) end
  for _, each in ipairs(problems) do health.warn(each, { "See :help straps-org-timer" }) end
end

local function check_agents()
  health.start("straps-org: agents")
  local sessions = require("straps-org.sessions")
  local ready, missing = sessions.available()
  if not ready and not in_runtime("lua/straps/init.lua") then
    health.info("Straps is not installed. Everything except the work with agents runs without it.")
  elseif not ready then
    health.warn("Headings cannot be given to agents, because Straps is too old or damaged. Missing: " .. table.concat(missing, ", "),
      { "Update Straps, and restart Neovim" })
  elseif not require("straps.registry").get("fn.provider") then
    health.warn("Straps is installed, and its setup did not run, so headings cannot be given to agents.",
      { "Call require('straps').setup() in your configuration, before the setup of straps-org" })
  elseif sessions.guard_ready() then
    health.ok("Straps found. Headings with TOOLS or BUDGET can be given to agents.")
  else
    health.warn("The guard for TOOLS and BUDGET is missing, so headings with these properties cannot be given to agents.",
      { "Call the setup of straps-org before the first session of Straps opens." })
  end
end

function M.check()
  check_neovim()
  check_orgmode()
  check_parsers()
  check_files()
  check_programs()
  M.blocks()
  check_reminders()
  check_schedule()
  check_timer()
  check_agents()
end

local BLOCKS = { "bash", "python3", "node", "perl", "ruby", "lua", "Rscript", "go", "cc", "c++", "rustc" }

function M.blocks()
  local found, missing = {}, {}
  for _, name in ipairs(BLOCKS) do table.insert(vim.fn.executable(name) == 1 and found or missing, name) end
  vim.health.start("straps-org: programs for source blocks")
  if vim.fn.executable("bash") == 0 then vim.health.warn("bash was not found. No source block can run without it.",
    { "Install bash, and start Neovim with bash in its PATH" }) end
  vim.health.info("Found: " .. table.concat(found, ", "))
  if #missing > 0 then vim.health.info("Not found: " .. table.concat(missing, ", ") .. ". The option source.run names other programs.") end
end

return M
