local address = require("straps-org.address")
local config = require("straps-org.config")
local disk = require("straps-org.disk")
local document = require("straps-org.document")
local latex = require("straps-org.latex")
local names = require("straps-org.names")
local pandoc = require("straps-org.pandoc")
local paths = require("straps-org.paths")
local place = require("straps-org.place")
local trust = require("straps-org.trust")

local M = {}
local api, fn = vim.api, vim.fn

local WRITERS = { html = "html", md = "markdown", txt = "plain", ics = "ical" }
local WITH_PANDOC = { docx = "Word", odt = "OpenDocument", epub = "EPUB", tex = "LaTeX", rst = "reStructuredText" }
local PANDOC_NAMES = { tex = "latex" }
local KEYS = { html = "h", md = "m", txt = "t", ics = "i", docx = "d", odt = "o", epub = "u", tex = "l", rst = "r", pdf = "p" }

local function fail(message) error({ message = message }, 0) end

local PAGES = { pandoc = "https://pandoc.org/installing.html", pdflatex = "https://www.latex-project.org/get/" }

local function found(option)
  local name = vim.fs.normalize(config.options().export[option], { expand_env = false })
  local path = fn.exepath(name)
  return path ~= "" and path or nil
end

local function wrong_path(option)
  local given = config.options().export[option]
  return given ~= config.defaults.export[option] and not found(option)
    and ("the option export.%s names %s, which is not a program"):format(option, given) or nil
end

function M.programs()
  local out = { { name = "pandoc", option = "pandoc", used_for = "Word, OpenDocument, EPUB, LaTeX, reStructuredText and PDF" },
    { name = "pdflatex", option = "latex", used_for = "PDF" } }
  for _, each in ipairs(out) do each.path, each.page, each.wrong = found(each.option), PAGES[each.name], wrong_path(each.option) end
  if out[1].path then
    local ok, process = pcall(vim.system, { out[1].path, "--help" }, { timeout = 5000 })
    local help, cannot = ok and process:wait().stdout or "", latex.cannot_start(out[1].path)
    local lacks = not help:find("--sandbox", 1, true)
    out[1].trouble = cannot or lacks and "This pandoc is too old: it has no option --sandbox. Exports need it." or nil
  end
  return out
end

local function missing_for(format)
  local out = {}
  if (WITH_PANDOC[format] or format == "pdf") and not found("pandoc") then out[1] = "pandoc" end
  if format == "pdf" and not found("latex") then out[#out + 1] = "pdflatex" end
  return out
end

local function needs(format)
  local missing = missing_for(format)
  local pages, wrong = vim.tbl_map(function(name) return PAGES[name] end, missing), {}
  for _, name in ipairs(missing) do wrong[#wrong + 1] = wrong_path(name == "pandoc" and "pandoc" or "latex") end
  return ("%s needs %s, not found on this computer (%s)%s"):format(WITH_PANDOC[format] or "PDF", table.concat(missing, " and "),
    table.concat(pages, ", "), #wrong > 0 and ". Check: " .. table.concat(wrong, ", ") or "")
end

function M.formats()
  local out = {}
  for name, module in pairs(WRITERS) do out[#out + 1] = { name = name, keys = { KEYS[name] },
    about = require("straps-org." .. module).about } end
  local function add(name, about)
    local missing = missing_for(name)
    out[#out + 1] = { name = name, keys = { KEYS[name] }, missing = #missing > 0 or nil,
      about = about .. (#missing > 0 and ", needs " .. table.concat(missing, " and ") or "") }
  end
  for name, about in pairs(WITH_PANDOC) do add(name, about) end
  add("pdf", "PDF")
  for key, one in pairs(config.options().exporters) do
    out = vim.tbl_filter(function(each) return each.keys[1] ~= key end, out)
    out[#out + 1] = { name = one.name or key, keys = { key }, about = one.about, own = one }
  end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

function M.read(lines, path, find)
  local setup = config.options().export
  local doc = document.read(lines, path, { options = setup.options, author = setup.author or nil, email = setup.email or nil,
    language = setup.language, find = find })
  doc.setup = { style = setup.style, math = setup.math }
  return doc
end

local function target_of(doc, path, extension)
  local folder = config.options().export.folder
  local name = doc.file_name or fn.fnamemodify(path, ":t:r")
  name = name:gsub("%." .. vim.pesc(extension) .. "$", "") .. "." .. extension
  if name:find("^/") or name:find("^~/") then return vim.fs.normalize(name, { expand_env = false }) end
  local base = folder and vim.fs.normalize(folder) or vim.fs.dirname(path)
  if not base:find("^/") then base = vim.fs.joinpath(vim.fs.dirname(path), base) end
  return vim.fs.normalize(vim.fs.joinpath(base, name), { expand_env = false })
end

function M.place(doc, target)
  local folder = config.options().export.folder
  doc.folder = vim.fs.dirname(target)
  doc.folder_of = function(path)
    if not folder then return vim.fs.dirname(path) end
    local base = vim.fs.normalize(folder)
    return base:find("^/") and base or vim.fs.normalize(vim.fs.joinpath(vim.fs.dirname(path), base))
  end
end

function M.text(lines, path, format, find)
  local module = WRITERS[format] or fail("there is no export format " .. tostring(format))
  local back, doc = require("straps-org." .. module), M.read(lines, path, find)
  M.place(doc, target_of(doc, path, format))
  return back.write and back.write(doc) or document.write(doc, back), doc
end

local exported = {}

local function origin_of(job) return job.path .. (job.find and "\n" .. (job.title or "") or "") end

local function remember(real, bytes, job) exported[real] = { hash = fn.sha256(bytes), origin = origin_of(job) } end

local function allow(target, job)
  local answer = paths.writable(target, { kind = "user" })
  if answer.decision == "refuse" then fail(target .. " cannot be written: " .. answer.reason) end
  local real = answer.path
  local stat = vim.uv.fs_stat(real)
  if stat and stat.type ~= "file" then fail(target .. " is not a file") end
  local before = stat and disk.read(real)
  if stat and not before then fail(target .. " cannot be read") end
  local question = answer.decision == "ask" and ("%s is protected (%s). Write it?"):format(target, answer.reason)
    or before and not (exported[real] and exported[real].hash == fn.sha256(before) and exported[real].origin == origin_of(job))
      and target .. " exists already. Replace it?"
  if question and fn.confirm(question, "&Yes\n&No", 2) ~= 1 then fail("nothing was written") end
  if not stat then fn.mkdir(vim.fs.dirname(real), "p") end
  return real, before
end

local function put(target, bytes, job)
  local real, before = allow(target, job)
  if before ~= bytes then
    local ok, problem = disk.write(real, bytes, before, true)
    if not ok then fail(problem.message) end
  end
  remember(real, bytes, job)
end

local function run(command, input, cwd, deadline, done)
  local name = vim.fs.basename(command[1])
  local missing, left = latex.cannot_start(command[1]), deadline - vim.uv.now()
  if missing then return done(nil, missing) end
  if left <= 0 then return done(nil, "the export did not finish in time") end
  local ok, problem = pcall(vim.system, latex.limited(command, left / 1000), { stdin = input, cwd = cwd, timeout = left },
    vim.schedule_wrap(function(result)
    if result.code == 124 then return done(nil, ("%s did not finish in %d seconds"):format(name, latex.limits.seconds)) end
    if result.signal ~= 0 then return done(nil, ("%s was ended by the signal %d"):format(name, result.signal)) end
    if result.code == 0 then return done(result.stdout, nil, result.stderr) end
    local notes = vim.trim(result.stderr or "")
    done(nil, ("%s failed: %s"):format(name, notes ~= "" and notes or "code " .. result.code))
  end))
  if not ok then done(nil, ("%s cannot be started: %s"):format(name, tostring(problem))) end
end

local THEMES = { "", "color", "font", "inner", "outer" }
local WITH_CHAPTERS = { report = true, book = true, memoir = true, scrreprt = true, scrreport = true, scrbook = true, extreport = true,
  extbook = true, ["tufte-book"] = true, rapport1 = true, rapport3 = true, boek = true, boek3 = true }
local WITH_FRONT = { book = true, memoir = true, scrbook = true, extbook = true, ["tufte-book"] = true, boek = true, boek3 = true,
  amsbook = true }
local PLAIN_OPTIONS, WITH_SLIDES = "^[%w%s,=.-]*$", { beamer = true }

local function latex_facts(doc)
  local function all(name) return doc.keywords[name] or {} end
  local function last(name) return all(name)[#all(name)] end
  local out, own, class = {}, {}, last("LATEX_CLASS")
  doc.header = ""
  doc.is_beamer = WITH_SLIDES[class] and not doc.leaves_code or false
  doc.has_chapters, doc.has_front = WITH_CHAPTERS[class] or false, WITH_FRONT[class] or false
  if doc.has_chapters then vim.list_extend(out, { "--top-level-division", "chapter" }) end
  if WITH_SLIDES[class] then own[1] = "the class " .. class end
  if class and class:find("^[%w-]+$") and not (own[1] and doc.leaves_code) then
    vim.list_extend(out, { "--variable", "documentclass=" .. class })
  end
  local given = (last("LATEX_CLASS_OPTIONS") or ""):match("^%[(.*)%]$") or ""
  doc.has_columns = given:find("twocolumn", 1, true) ~= nil
  local is_plain = given:find(PLAIN_OPTIONS) ~= nil
  if not is_plain then own[#own + 1] = "[" .. given .. "]" end
  if given ~= "" and (is_plain or not doc.leaves_code) then vim.list_extend(out, { "--variable", "classoption=" .. given }) end
  local header = vim.list_extend(vim.list_slice(all("LATEX_HEADER")), all("LATEX_HEADER_EXTRA"))
  if WITH_SLIDES[class] then
    local themes = {}
    for _, kind in ipairs(THEMES) do
      local value = last("BEAMER_" .. (kind == "" and "THEME" or kind:upper() .. "_THEME"))
      local name, options = (value or ""):match("^([%w_-]+)%s*(%[?[^%[%]]*%]?)$")
      if name then
        themes[#themes + 1] = ("\\use%stheme%s{%s}"):format(kind, options, name)
      elseif value and value ~= "" then
        doc.problems[#doc.problems + 1] = ("the slide theme %s is not a name, so it is not used"):format(value)
      end
    end
    header = vim.list_extend(vim.list_extend(themes, header), all("BEAMER_HEADER"))
  end
  if #header > 0 and not doc.leaves_code then
    doc.header = table.concat(header, "\n")
    for _, each in ipairs(doc.names_language and {} or latex.packages(doc.header)) do
      if each.name == "babel" then doc.language = names.language_of(each.options) or doc.language end
    end
  end
  return out, vim.list_extend(own, header)
end

local function with_words(header, language)
  header = header:gsub("(\\usepackage%s*)(%b[])(%s*{babel})", function(before, options, after)
    return before .. options:gsub("%f[%w]AUTO%f[%W]", names.in_latex(language) or ""):gsub("%f[%w]hungarian%f[%W]", "magyar") .. after
  end)
  return (header:gsub("(\\usepackage%s*)(%b[])(%s*{inputenc})", function(before, options, after)
    return before .. options:gsub("%f[%w]AUTO%f[%W]", "utf8"):gsub("%f[%w]utf8x%f[%W]", "utf8") .. after
  end))
end

local ALL_LEVELS = 99

local function numbered_depth(doc)
  if doc.is_beamer then return nil end
  local depth = doc.options.num == true and ALL_LEVELS or tonumber(doc.options.num)
  return not depth and -10 or doc.has_chapters and depth - 1 or depth
end

local WITH_CONTENTS = { odt = true, docx = true, epub = true }

local function opened(job)
  local doc = M.read(job.lines, job.path, job.find)
  local target = target_of(doc, job.path, job.format)
  M.place(doc, target)
  return { broken = {}, doc = doc, target = target, contents = doc.options.toc, problems = doc.problems }
end

local function compose(job, state)
  local doc = state.doc
  for _, name in ipairs({ "notes", "note_numbers", "counts", "copies", "own_code" }) do doc[name] = {} end
  doc.macro_count, doc.macro_bytes, doc.slide_level, doc.deepest, doc.problems = 0, 0, nil, nil, vim.list_slice(state.problems)
  doc.deep_steps, doc.lists_contents = nil, nil
  doc.broken, doc.leaves_code = state.broken, state.leaves_code
  local made = { doc = doc, target = state.target, facts = {} }
  if job.format == "pdf" or job.format == "tex" then made.facts, doc.own_code = latex_facts(doc) end
  if state.no_language then doc.language = "en" end
  if doc.header then doc.header = with_words(doc.header, doc.language) end
  doc.options.toc = false
  made.text = document.write(doc, pandoc.for_format(job.format, doc))
  local slide_level = doc.is_beamer and math.min(6, doc.slide_level or doc.deepest or 1)
  if slide_level then vim.list_extend(made.facts, { "--slide-level", tostring(slide_level) }) end
  local contents = #doc.sections > 0 and slide_level ~= 1 and state.contents
  if contents and contents ~= 0 then
    local depth = type(contents) == "number" and contents or doc.options.H
    if WITH_CONTENTS[job.format] and names.of("contents", doc.language) ~= "Contents" then
      vim.list_extend(made.facts, { "--metadata", "toc-title=" .. names.of("contents", doc.language) })
    end
    vim.list_extend(made.facts, { "--toc", "--toc-depth", tostring(math.max(1, math.min(6, math.floor(depth)))) })
  end
  return made
end

local TRUST = "LaTeX will process the text of %s:\n\n%s\n\n%sA file from somebody else could contain text that makes LaTeX read "
  .. "files that you can read, and put them in the PDF. The answer \"Make the PDF\" is remembered for each file that is on disk."
local UNREADABLE = "The list of the files that you trust cannot be read, so no file is trusted. "

local function ask_for_trust(job, state)
  if job.format ~= "pdf" then return end
  local own = job.path ~= "" and paths.resolve(job.path) or nil
  local stat = own and vim.uv.fs_stat(own)
  local files = stat and stat.type == "file" and { own } or {}
  local unnamed = #files == 0 and (own or "text without a file")
  vim.list_extend(files, state.doc.included)
  for _, each in ipairs(state.doc.settings.setup_files) do
    if each.found then files[#files + 1] = paths.resolve(each.path) or each.path end
  end
  local new, is_damaged = trust.missing(vim.list.unique(files))
  if #new == 0 and not unnamed then return end
  if #api.nvim_list_uis() == 0 then
    fail("a PDF needs your answer to a question first, and there is no window to ask it in, so nothing was written. "
      .. "Make the PDF once in a Neovim with a window")
  end
  local shown = vim.tbl_map(fn.strtrans, vim.list_extend({ unnamed or nil }, new))
  local question = TRUST:format(#shown == 1 and "this file" or "these files", table.concat(shown, "\n"), is_damaged and UNREADABLE or "")
  if fn.confirm(question, "&Make the PDF\n&Cancel", 2) ~= 1 then fail("nothing was written") end
  state.problems[#state.problems + 1] = #new > 0 and trust.add(new) or nil
end

local accepted = {}

local QUESTION = "This file holds its own LaTeX code. It can read files that you can read, and put them in the PDF."

local function key_of(doc) return fn.sha256(table.concat(doc.own_code, "\0")) end

local function trusted(made, job, state)
  local doc = made.doc
  if job.format ~= "pdf" or #doc.own_code == 0 then return made end
  local key = key_of(doc)
  local answer = accepted[key] or fn.confirm(QUESTION, "&Run it\n&Leave it out\n&Cancel", 3)
  if answer ~= 1 and answer ~= 2 then fail("nothing was written") end
  accepted[key], state.key = answer, key
  if answer == 1 then return made end
  state.leaves_code = true
  local code = vim.tbl_map(function(text) return fn.strcharpart(vim.trim((text:gsub("%s+", " "))), 0, 40) end, doc.own_code)
  state.left_out = ("the file's own LaTeX code is not run, also in later exports until Neovim ends: %s%s"):format(
    table.concat(vim.list_slice(code, 1, 3), "; "), #code > 3 and (" and %d more"):format(#code - 3) or "")
  return compose(job, state)
end

local function composed_again(job, state)
  local made = compose(job, state)
  if job.format == "pdf" and #made.doc.own_code > 0 and key_of(made.doc) ~= state.key then
    fail("the file's own LaTeX code changed during the export, so nothing was written")
  end
  return made
end

local function run_pandoc(made, state, format, folder, done)
  local doc = made.doc
  local writer = doc.is_beamer and "beamer" or format == "pdf" and "latex" or PANDOC_NAMES[format] or format
  local command = { found("pandoc"), "--sandbox", "--standalone", "--from", pandoc.reader, "--to", writer,
    "--lua-filter", api.nvim_get_runtime_file("lua/straps-org/pandoc_filter.lua", false)[1] }
  local key = fn.sha256(vim.uv.random(32))
  if writer == "latex" or writer == "beamer" then vim.list_extend(command, { "--metadata", "straps-org-key=" .. key }) end
  vim.list_extend(command, made.facts)
  local file = folder .. "/pandoc.out"
  vim.list_extend(command, { "--output", file })
  vim.uv.fs_unlink(file)
  run(command, made.text, folder, state.deadline, function(_, problem, notes)
    if problem and problem:find("option", 1, true) and problem:find("--sandbox", 1, true) then
      problem = "this pandoc is too old: it has no option --sandbox. Install a newer one: " .. PAGES.pandoc
    end
    if problem then return done(nil, problem) end
    for note in (notes or ""):gmatch("%[WARNING%] ([^\n]+)") do doc.problems[#doc.problems + 1] = "pandoc: " .. note end
    local bytes = disk.read(file)
    if not bytes or bytes == "" then return done(nil, "pandoc made no file") end
    if writer == "rst" then bytes = pandoc.with_note_texts(bytes) end
    if doc.is_beamer then bytes = pandoc.with_frames(bytes, doc, key) end
    if writer == "latex" or writer == "beamer" then
      bytes = latex.with_header(pandoc.with_columns(bytes, doc.tables), doc.header, numbered_depth(doc), doc)
      bytes = latex.prepared(bytes, doc.formulas, key, doc.theorems,
        names.of("abstract", doc.language))
    end
    done(bytes)
  end)
end

local WIDE = { line = "a line is too wide for its place on the page", formula = "a formula is too wide for its place on the page",
  table = "a table is too wide for its place on the page" }

local function named_problems(found, text, doc)
  local out = {}
  local find = #found > 0 and place.finder(doc, text)
  local function add(problem) if not vim.list_contains(out, problem) then out[#out + 1] = problem end end
  for _, each in ipairs(found) do
    local is_placed = each.first or each.command or each.shown or each.count or each.id
    local where, kind = "", "line"
    if is_placed then where, kind = find(each) end
    if each.text then
      add(each.text .. where)
    elseif each.kind == "slide" then
      if doc.is_beamer then add("a slide holds more than fits on it" .. where) end
    elseif each.kind == "page" then
      add(("a %s is higher than the page, so its end is missing"):format(kind == "formula" and kind or "part") .. where)
    else
      add(WIDE[kind == "formula" and kind or each.kind] .. where)
    end
  end
  return out
end

local function make_pdf(made, state, folder, done)
  local doc = made.doc
  local copies = doc.copies
  for name, path in pairs(copies) do
    local ok, problem = vim.uv.fs_copyfile(path, folder .. "/" .. name)
    if not ok then return done(nil, problem) end
  end
  local text = made.latex
  local job = { program = found("latex"), folder = folder, text = text, images = copies, deadline = state.deadline }
  latex.make(job, function(result)
    local again = not result.bytes and not result.is_stopped and vim.iter(pairs(copies)):find(function(name)
      return result.log:find("pdfTeX error:[^\n]*" .. vim.pesc(name)) ~= nil
    end)
    if again then state.broken[copies[again]] = true end
    local lacks_language = result.log:find("babel Error", 1, true) or result.log:find("\\CYR%u") or not result.bytes
    if not again and lacks_language and not result.is_stopped and doc.language ~= "en" and not state.no_language
      and not (result.problem or ""):find("is not installed$") then
      state.no_language, state.first_problem, again = doc.language, result.problem, true
    end
    if again then return done(nil, nil, true) end
    vim.list_extend(doc.problems, named_problems(result.found, text, doc))
    if state.no_language and result.bytes then
      doc.problems[#doc.problems + 1] = ("LaTeX here cannot use the language %s, so words are divided as in English"):format(
        state.no_language)
    end
    done(result.bytes, not result.bytes and (state.first_problem or result.problem) or nil)
  end)
end

local function with_programs(job, done)
  if #missing_for(job.format) > 0 then fail(needs(job.format)) end
  local state = opened(job)
  ask_for_trust(job, state)
  local made = trusted(compose(job, state), job, state)
  local target = made.target
  local real, before = allow(target, job)
  local folder, is_finished = fn.tempname(), false
  fn.mkdir(folder, "p", "0700")
  state.deadline = latex.deadline()
  local function finish(bytes, problem)
    if is_finished then return end
    is_finished = true
    fn.delete(folder, "rf")
    local doc = made.doc
    if state.left_out then doc.problems[#doc.problems + 1] = state.left_out end
    if not bytes then return done(nil, problem, doc) end
    local ok, trouble = disk.write(real, bytes, before, true)
    if not ok then return done(nil, trouble.message, doc) end
    remember(real, bytes, job)
    done(target, nil, doc)
  end
  local function safely(step)
    return function(...)
      local ok, trouble = pcall(step, ...)
      if ok then return end
      if is_finished then error(trouble, 0) end
      finish(nil, type(trouble) == "table" and trouble.message or "the export failed: " .. tostring(trouble))
    end
  end
  local attempt
  attempt = safely(function()
    run_pandoc(made, state, job.format, folder, safely(function(bytes, problem)
      if not bytes or job.format ~= "pdf" then return finish(bytes, problem) end
      made.latex = bytes
      make_pdf(made, state, folder, safely(function(pdf, trouble, again)
        if not again then return finish(pdf, trouble) end
        made = composed_again(job, state)
        attempt()
      end))
    end))
  end)
  attempt()
end

function M.file(job, done)
  if WITH_PANDOC[job.format] or job.format == "pdf" then return with_programs(job, done) end
  local text, doc = M.text(job.lines, job.path, job.format, job.find)
  local target = target_of(doc, job.path, job.format)
  put(target, text, job)
  done(target, nil, doc)
end

function M.define(kit)
  local function finder(ctx, only_heading)
    if not only_heading then return nil end
    local path, position = address.path(ctx.heading), address.position(ctx.state.outline, ctx.heading)
    return function(outline) return address.nth(outline, path, position) or fail("the heading was not found in the text to export") end
  end

  local function report(target, problem, doc, opens, tell_user)
    if problem then return tell_user(problem) end
    local problems = vim.fn.uniq(vim.fn.sort(vim.list_slice(doc and doc.problems or {})))
    local more = #problems > 5 and (". %d problems:\n"):format(#problems) .. table.concat(problems, "\n")
      or #problems > 0 and ". " .. table.concat(problems, ", ") or ""
    tell_user("wrote " .. fn.fnamemodify(target, ":~") .. more, #problems == 0 and vim.log.levels.INFO or nil)
    if opens then
      local _, trouble = vim.ui.open(target)
      if trouble then tell_user(trouble) end
    end
  end

  local unfinished = {}

  local function without_window(key)
    if #api.nvim_list_uis() > 0 then return end
    if not next(unfinished) then
      api.nvim_create_autocmd("VimLeavePre", { group = api.nvim_create_augroup("straps-org-export", {}), callback = function()
        api.nvim_create_autocmd("VimLeave", { callback = function()
          if not next(unfinished) or #api.nvim_list_uis() > 0 then return end
          if vim.list_contains(vim.tbl_values(unfinished), "running") then
            io.stderr:write("\nOrg: Neovim ended before the export finished, so nothing was written\n")
          end
          if vim.v.exiting == 0 then vim.cmd("cquit 1") end
        end })
      end })
    end
    unfinished[key] = "stopped"
  end

  local function now(key, state) if unfinished[key] then unfinished[key] = state end end

  local function export(ctx, value, only_heading)
    local words, key = {}, kit.path(ctx) .. "\n" .. (value or "")
    without_window(key)
    for word in (value or ""):gmatch("%S+") do words[word] = true end
    local path, formats = kit.path(ctx), M.formats()
    if path == "" then kit.stop("save the file first. The export gets its name") end
    local chosen
    local has_window = #api.nvim_list_uis() > 0
    for _, each in ipairs(formats) do if words[each.name] then chosen = each.name end end
    if not chosen and (value or not has_window) then
      kit.stop((value and "" or "there is no window to choose a format in, so name it, as in :Org export html. ") .. "The formats are "
        .. table.concat(vim.tbl_map(function(each) return each.name end, formats), ", "))
    end
    if only_heading and not ctx.heading then kit.stop("there is no heading here") end
    local held = only_heading and kit.hold(ctx)
    chosen = chosen or require("straps-org.menu").read(nil, formats, only_heading and "Export the heading" or "Export")
    if held and not chosen then held.drop() end
    if not chosen then return end
    local one = vim.iter(formats):find(function(each) return each.name == chosen end)
    local opens = words.open or config.options().export.open
    if one.missing and (chosen ~= "pdf" or not has_window) then kit.stop(needs(chosen)) end
    if one.missing then
      local question = needs(chosen) .. ".\n\nWrite a web page instead and open it? The browser can print it to a PDF file."
      if fn.confirm(question, "&Yes\n&No", 1) ~= 1 then return end
      chosen, opens = "html", true
    end
    if only_heading then
      local present, trouble = held.now("export_heading")
      ctx = present or kit.stop(trouble)
    end
    if not api.nvim_buf_is_loaded(ctx.buf) then kit.stop("the buffer is gone") end
    local job = { lines = api.nvim_buf_get_lines(ctx.buf, 0, -1, false), path = path, format = chosen, find = finder(ctx, only_heading),
      title = only_heading and address.title(ctx.heading) or nil }
    local ok, problem = pcall(function()
      if one.own then
        local result, extension = one.own.run(M.read(job.lines, path, job.find),
          { html = function() return (M.text(job.lines, path, "html", job.find)) end,
          markdown = function() return (M.text(job.lines, path, "md", job.find)) end })
        if type(result) ~= "string" then return end
        local target = target_of(M.read(job.lines, path, job.find), path, extension or chosen)
        put(target, result, job)
        unfinished[key] = nil
        return report(target, nil, nil, opens, kit.say)
      end
      if words.buffer and WRITERS[chosen] then
        local text = M.text(job.lines, path, chosen, job.find)
        vim.cmd("belowright new")
        local buf = api.nvim_get_current_buf()
        api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text:gsub("\r", ""):gsub("\n$", ""), "\n", { plain = true }))
        vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].modified = "nofile", "wipe", false
        unfinished[key] = nil
        vim.bo[buf].filetype = ({ html = "html", md = "markdown", txt = "text", ics = "icalendar" })[chosen]
        return
      end
      now(key, "running")
      local is_at_once = true
      M.file(job, function(target, trouble, doc)
        now(key, not target and "stopped" or nil)
        report(target, trouble, doc, opens, is_at_once and kit.say or kit.show)
      end)
      is_at_once = false
    end)
    if not ok then
      now(key, "stopped")
      kit.stop(type(problem) == "table" and problem.message or tostring(problem))
    end
  end

  kit.define("export", { "e" }, "write the file in another format", function(ctx, value) export(ctx, value, false) end)
  kit.define("export_heading", { "E" }, "write this heading in another format", function(ctx, value) export(ctx, value, true) end)
end

return M
