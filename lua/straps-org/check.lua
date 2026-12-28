local parse = require("straps-org.parse")
local source = require("straps-org.source")

local M = {}
local api = vim.api

local MOST_LINES = 200
local MOST_BYTES = 10000
local RETRY = 200
local SENTENCE = 'After you set this heading to %s and your run has ended, the source block "%s" runs. %s counts only if it ends with '
  .. "exit code 0. Do not change this block."

local function runner() return require("straps-org.run") end

function M.name(outline, heading)
  local name = parse.property(parse.properties(outline, heading), "CHECK")
  return name and vim.trim(name) or nil
end

local function line_of_name(outline, heading)
  for _, property in ipairs(parse.properties(outline, heading).properties) do
    if property.name:upper():gsub("%+$", "") == "CHECK" then return property.row + 1 end
  end
  return heading.row + 1
end

local function problem_of(name, found, line_now)
  if name == "" then return "CHECK is empty. Write the name of a source block" end
  if #found == 0 then return ('no source block in this file has the name "%s"'):format(name) end
  if #found > 1 then
    local lines = vim.tbl_map(function(block) return line_now(block.row + 1) end, found)
    return ('the source blocks at lines %s have the name "%s". Only one can have it'):format(table.concat(lines, " and "), name)
  end
end

local function problem_of_block(block)
  local headers = block.headers
  if not vim.iter(block.lines):any(function(line) return line:find("%S") ~= nil end) then return "it is empty" end
  if block.resting then return "its heading is commented or archived" end
  if headers.file or headers["file-ext"] then return "a check writes no result, so remove :file and :file-ext" end
end

local function problem_of_item(item)
  if item.is_inside then return "a program wrote it as a result" end
  if item.missing_folder then return ("the folder %s does not exist. Make it before the plan starts"):format(item.missing_folder) end
  if item.problem then return item.problem end
  if item.is_wrapped then
    return ("with :results value, the exit code of %s does not follow the value that it returns. Add :results output"):format(item.language)
  end
end

function M.new_names() return require("straps-org.run_code").names() end

function M.blocks(entry) return source.blocks(entry.outline, entry.settings or entry.outline.settings) end

local function same_line(line) return line end

function M.read(entry, heading, names, given, line_now)
  line_now = line_now or same_line
  local outline = entry.outline
  local name = M.name(outline, heading)
  if not name then return nil end
  local blocks = given or M.blocks(entry)
  local found = vim.tbl_filter(function(block) return block.name == name end, blocks)
  local problem, line = problem_of(name, found, line_now), line_of_name(outline, heading)
  if problem then return { name = name, problem = problem, line = line } end
  local block = found[1]
  local function refused(text) return { name = name, line = block.row + 1, problem = ('the check "%s": %s'):format(name, text) } end
  problem = problem_of_block(block)
  if problem then return refused(problem) end
  local item = runner().prepare({ path = entry.path, outline = outline, blocks = blocks, is_check = true }, block.row, names)
  problem = problem_of_item(item)
  if problem then return refused(problem) end
  item.shown_label = ("%s (line %d)"):format(name, line_now(block.row + 1))
  return { name = name, item = item, signature = runner().signature(item) }
end

function M.is_same(accepted, entry, heading)
  local now = M.read(entry, heading, accepted and accepted.item.names or M.new_names())
  if not accepted or not now then return not accepted and not now end
  return now.name == accepted.name and now.signature == accepted.signature
end

function M.lines_for_agent(check, outline, heading, word)
  local block, out = check.item.block, { SENTENCE:format(word, check.name, word) }
  if block.row < heading.row or block.row >= heading.subtree_end then
    vim.list_extend(out, vim.list_slice(outline.lines, block.row + 1, block.end_row))
  end
  return out
end

function M.rows(check)
  return vim.list_extend({ { { " bash runs the text of the check, after your login profile" } } }, runner().shown(check.item))
end

function M.is_blocked(path) return runner().is_running(path) end

local function drop_buffer(buf)
  if api.nvim_buf_is_valid(buf) and not pcall(api.nvim_buf_delete, buf, { force = true }) then
    vim.defer_fn(function() drop_buffer(buf) end, RETRY)
  end
end

function M.start(check, on_end)
  local scope, own = api.nvim_create_buf(false, true), nil
  local function drop_scope() drop_buffer(scope) end
  local function on_run_end(ended)
    vim.schedule(drop_scope)
    ended.seconds = own.begun and math.floor((vim.uv.hrtime() - own.begun) / 1e9 + 0.5) or 0
    if ended.kind == "exit" and not ended.out.has_begun then
      ended = { kind = "refused", problem = "the login profile ended before the block began" }
    end
    on_end(ended)
  end
  local run, problem = runner().start(check.item, scope,
    { is_approved = true, on_ready = function(given) own = given end, on_end = on_run_end })
  if run then return { run = run, drop_scope = drop_scope } end
  drop_scope()
  on_end({ kind = "refused", problem = problem })
end

function M.seconds(started)
  local begun = started and started.run and started.run.begun
  return begun and math.floor((vim.uv.hrtime() - begun) / 1e9) or nil
end

function M.stop(started)
  runner().drop(started.run)
  vim.schedule(started.drop_scope)
end

function M.words_of_end(ended, check)
  if ended.kind == "exit" then return "failed", " with exit code " .. ended.exit, "failed, exit " .. ended.exit end
  if ended.kind == "time" then
    return ("took longer than %d s"):format(check.item.timeout), nil, ("took over %d s"):format(check.item.timeout)
  end
  if ended.kind == "size" then return "printed more than 16 MiB", nil, "printed > 16 MiB" end
  if ended.kind == "signal" then
    return "was ended by the signal " .. (ended.signal or "?"), nil, "got signal " .. (ended.signal or "?")
  end
  return "was stopped", nil, "was stopped"
end

function M.end_of_output(out)
  local text = out.stdout
  if out.stderr ~= "" then text = text .. ((text == "" or text:sub(-1) == "\n") and "" or "\n") .. out.stderr end
  local was_cut = #text > 4 * MOST_BYTES
  local lines = require("straps-org.run_result").lines(was_cut and text:sub(-4 * MOST_BYTES) or text)
  local kept, bytes = {}, 0
  for position = #lines, 1, -1 do
    local line = lines[position]
    bytes = bytes + #line + 1
    if #kept == MOST_LINES or bytes > MOST_BYTES then
      if #kept > 0 then return kept, true end
      local left_out = #line - MOST_BYTES
      return { left_out > 0 and line:sub(vim.str_utf_end(line, left_out) + left_out + 1) or line }, left_out > 0 or position > 1 or was_cut
    end
    table.insert(kept, 1, line)
  end
  return kept, was_cut
end

function M.request(result, runs_again)
  local word = result.state or "DONE"
  return ('The source block "%s" ran after this heading was last set to %s, and it did not pass. Correct the cause and set this heading '
    .. "to %s again.%s"):format(result.name, word, word, runs_again and " The block then runs again." or "")
end

function M.report(ended, check)
  local words, more = M.words_of_end(ended, check)
  local out = { ("It %s%s."):format(words, more or "") }
  if ended.kind ~= "exit" then
    out[1] = out[1] .. " Its output is not known."
    return out
  end
  local lines, was_cut = M.end_of_output(ended.out)
  out[1] = out[1] .. (#lines == 0 and " It printed nothing." or was_cut and " This is the end of its output:" or " This is its output:")
  return vim.list_extend(out, lines)
end

return M
