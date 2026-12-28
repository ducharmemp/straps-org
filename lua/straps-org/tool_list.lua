local sessions = require("straps-org.sessions")

local M = {}
local has_notebooks = false

local FILE = { type = "string", description = "Path of the file, or its name if only one Org file has it." }
local AT = { type = "string", description = "Address of the heading, copied from org_read or org_search. An id: address needs no file." }
local REVISION = { type = "string", description = "Revision of the heading, copied from the same place as the address." }
local TARGET = { type = "string",
  description = "Address of the heading it goes below, or beside if a place says so. Default the top level of the file." }
local PLACE = { type = "string", enum = { "last", "first", "before", "after" },
  description = "last or first below the heading, or before or after it as its neighbour. Default last." }

local function schema(properties, required)
  if not next(properties) then properties = vim.empty_dict() end
  return { type = "object", properties = properties, required = required, additionalProperties = false }
end

local NAME = { type = "string", description = "Name of the notebook, without .org." }
local DIR = { type = "string", description = "Folder below the notebook folder, as a whole path. Default the notebook folder." }

local files = {
  org_read = {
    capability = "read",
    doc = "Read an Org file, or one heading with everything below it, with line numbers. Shows the address and the revision of each "
      .. "heading for the other org tools. Includes unsaved text. Without file and at it lists the Org files.",
    schema = schema({ file = FILE, at = AT, start_line = { type = "integer", description = "First line of the file to show." },
      end_line = { type = "integer", description = "Last line of the file to show." } }),
  },
  org_search = {
    capability = "read",
    doc = "Find headings in the Org files by tags, state, properties or words. Shows place, heading, address and revision. "
      .. "With only file it lists all headings of that file.",
    schema = schema({
      match = { type = "string", description = 'Org agenda match, such as work+urgent, -home, /TODO, /! for open tasks, '
        .. 'PRIORITY="A", DEADLINE<="<+7d>", EFFORT>10.' },
      text = { type = "string", description = "A phrase that the heading or its text holds. "
        .. "With + or - at the start it is a list of words: +one -two asks for one without two." },
      file = FILE, skip = { type = "integer", description = "Number of results to skip, to see the next ones." },
    }),
  },
  org_agenda = {
    capability = "read",
    doc = "Show the user's agenda: what is planned, due and late on each day. Each task has its place and address.",
    schema = schema({
      span = { type = "string", enum = { "day", "week", "month" },
        description = "Days to show from the first day on: one, seven, or as many as its month has. Default day." },
      day = { type = "string", description = "First day, such as 2026-12-31, tomorrow or +3d. Default today." },
      match = { type = "string", description = "Only tasks that fit this match, written as in org_search." },
    }),
  },
  org_edit = {
    capability = "edit",
    doc = "Replace exact text in an Org file and save it. org_update is safer for the state, tags, dates, properties or text of one heading.",
    schema = schema({
      file = FILE, old_string = { type = "string", description = "Exact text to replace, without the line numbers of org_read." },
      new_string = { type = "string", description = "The new text." },
      replace_all = { type = "boolean", description = "Replace every occurrence. Default false." },
    }, { "file", "old_string", "new_string" }),
  },
  org_patch = {
    capability = "edit",
    doc = "Replace ranges of lines in an Org file in one step and save it. Line numbers come from org_read and count before the change.",
    schema = schema({
      file = FILE, revision = { type = "string", description = "File revision from org_read. Needed if a hunk has no expected_old_text." },
      hunks = { type = "array", items = {
        type = "object", required = { "start_line", "end_line", "new_text" }, additionalProperties = false, properties = {
          start_line = { type = "integer" }, end_line = { type = "integer", description = "Last line to replace. start_line - 1 inserts." },
          new_text = { type = "string" }, expected_old_text = { type = "string", description = "Text that the lines hold now." },
        },
      } },
    }, { "file", "hunks" }),
  },
  org_update = {
    capability = "edit",
    doc = "Change one heading and save the file: state, title, tags, priority, dates, properties, note, text or list items. "
      .. "Give only what changes. Empty text removes a state, priority, date or property.",
    schema = schema({
      file = FILE, at = AT, revision = REVISION,
      state = { type = "string", description = "State word of this file, such as TODO or DONE." }, title = { type = "string" },
      tags = { type = "array", items = { type = "string" }, description = "All tags of the heading. Replaces the present ones." },
      priority = { type = "string", description = "One letter, such as A." },
      scheduled = { type = "string", description = "Start date, such as 2026-12-31 14:00 +1w or tomorrow. A time, repeater or "
        .. "warning that you leave out stays. An end time stays if it is after the start. "
        .. "To remove one, first give empty text, then the date in a second call. Only the user changes the dates of a heading with "
        .. "AUTOSTART. DONE moves a repeated date." },
      deadline = { type = "string", description = "Due date, written and kept the same way." },
      properties = { type = "object", additionalProperties = { type = "string" }, description = "Names and values to set." },
      note = { type = "string", description = "Note for the log of the heading, with the time." },
      text = { type = "string", description = "New text below the heading. Replaces the present text and keeps the headings below." },
      items = { type = "array", description = "Changes of list items in the text.", items = {
        type = "object", required = { "item", "action" }, additionalProperties = false, properties = {
          item = { type = "string", description = "Text of the item, copied from org_read." },
          action = { type = "string", enum = { "check", "uncheck", "partial", "delete", "add_before", "add_after", "add_below" } },
          new_text = { type = "string", description = "Text of the item to add. It may start with [ ] or [X]." },
        },
      } },
    }, { "at" }),
  },
  org_insert = {
    capability = "edit",
    doc = "Add one or more headings with their text, and with headings below them, to an Org file and save it. "
      .. "DEPENDS makes them steps of a plan, which only the user starts.",
    schema = schema({
      file = FILE, at = TARGET, place = PLACE,
      text = { type = "string", description = "Org text that starts with a heading, such as * TODO Title :tag:. "
        .. "The stars are fitted to the place. Planning and properties go on the lines after the heading. Steps of a plan have a state and "
        .. "stand beside each other:\n* TODO Build\n:PROPERTIES:\n:ID: step:build\n:END:\n* TODO Ship\n:PROPERTIES:\n"
        .. ":DEPENDS: step:build user\n:END:\nDEPENDS holds one or more words with spaces between them: step:NAME of a heading in this text "
        .. "or in steps, the ID of a heading in this file, previous (the nearest earlier heading beside it with a state), or user (asks "
        .. "the user again). You cannot change DEPENDS later. Only the user sets TOOLS, MODEL, CHECK, AUTOSTART and BUDGET, and each step "
        .. "needs a BUDGET, its own or one from above: tell the user which steps have none. A heading with a state that you add "
        .. "right before a step with previous pauses a running plan." },
      steps = { type = "object", additionalProperties = { type = "string" }, description = "NAME and address of each existing heading "
        .. 'that DEPENDS names as step:NAME, such as {"tests": "id:…"}. It gets an ID if it has none.' },
      create = { type = "boolean", description = "Make the file if it does not exist. Default false." },
    }, { "text" }),
  },
  org_move = {
    capability = "edit",
    doc = "Move a heading with everything below it to another place in its file or to another Org file, and save.",
    schema = schema({
      file = FILE, at = AT, revision = REVISION,
      to_file = { type = "string", description = "File to move it to. Default the same file." },
      to = TARGET, place = PLACE,
    }, { "at", "revision" }),
  },
  org_archive = {
    capability = "edit",
    doc = "Move a finished heading with everything below it to the archive of its file, and save.",
    schema = schema({ file = FILE, at = AT, revision = REVISION }, { "at", "revision" }),
  },
  org_capture = {
    capability = "edit",
    doc = "Write down a finding or a task as a new heading that links to this session. Goes to the user's notes file if no file is given.",
    schema = schema({
      title = { type = "string" }, text = { type = "string", description = "Text below the heading." },
      state = { type = "string", description = "State word, such as TODO, for a task. Default none." },
      tags = { type = "array", items = { type = "string" } }, file = FILE,
      at = TARGET,
    }, { "title" }),
  },
}

local notebooks = {
  org_open = {
    capability = "edit",
    doc = "Open the shared notebook with this name, or make it, show it, and get a notice when it is saved.",
    schema = schema({ name = NAME, dir = DIR }, { "name" }),
  },
  org_start = {
    capability = "edit",
    doc = "Make a new shared notebook, show it, and get a notice when it is saved. A name that is taken gets a number.",
    schema = schema({ name = NAME, dir = DIR }),
  },
  org_list = {
    capability = "read",
    doc = "List the shared notebooks and the sessions that get notices from them.",
    schema = schema({}),
  },
  org_subscribe = {
    capability = "read",
    doc = "Get a notice when this notebook is saved. The notice shows what changed.",
    schema = schema({ name = NAME, dir = DIR }, { "name" }),
  },
  org_unsubscribe = {
    capability = "read",
    doc = "Stop the notices of this notebook.",
    schema = schema({ name = NAME, dir = DIR }, { "name" }),
  },
}

local function define(set)
  for name, tool in vim.spairs(set) do
    local is_read = tool.capability == "read"
    local done, reason = sessions.define_tool({
      name = "tool." .. name, doc = tool.doc, input_schema = tool.schema, capability = tool.capability,
      read = is_read or nil, write = not is_read or nil,
      source = ("return function(input, ctx) return require('straps-org.tools').run(%q, input, ctx) end"):format(name),
    })
    if not done then return nil, reason end
  end
  return true
end

function M.of(name) return files[name] or notebooks[name] end

function M.has_notebooks() return has_notebooks end

function M.setup(options)
  local done, reason = define(files)
  if not done then return nil, reason end
  if not (options and options.notebooks) then return true end
  has_notebooks = true
  return define(notebooks)
end

return M
