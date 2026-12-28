local M = {}

function M.start(child)
  local R = { waits = {} }
  child.lua([[
    vim.cmd("filetype plugin on")
    vim.notify = function(message)
      table.insert(_G.notices, message)
      if not _G.is_quiet then vim.api.nvim_echo({ { message } }, true, {}) end
    end
  ]])

  local function mode() return vim.rpcrequest(child.channel, "nvim_get_mode") end
  local function pass_prompt()
    for _ = 1, 20 do
      if not mode().mode:find("^r") then return end
      R.waits[#R.waits + 1] = R.heading
      vim.rpcrequest(child.channel, "nvim_input", "<CR>")
      vim.wait(50)
    end
    error("Neovim waits for more than Enter")
  end
  R.pass_prompt = pass_prompt
  local function look()
    R.view = {}
    local lines = child.lua([[
      vim.cmd("redraw")
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local buf, is_float = vim.api.nvim_win_get_buf(win), vim.api.nvim_win_get_config(win).relative ~= ""
        if not is_float and vim.fs.basename(vim.api.nvim_buf_get_name(buf)) == "tutorial.org" then
          local lines = {}
          for row = vim.fn.line("w0", win), vim.fn.line("w$", win) do
            if vim.fn.screenpos(win, row, 1).row > 0 then lines[#lines + 1] = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] end
          end
          return lines
        end
      end
      error("no window shows the tutorial")
    ]])
    for _, line in ipairs(lines) do R.view[line] = true end
  end
  local function need_in_view(key, lines, place)
    if not R.is_watched then return end
    look()
    local holds_key = vim.tbl_filter(function(line) return line:find("~" .. key .. "~", 1, true) ~= nil end, lines)
    local screen = table.concat(child.screen(), "\n")
    local is_in_view = vim.iter(holds_key):any(function(line) return R.view[line] == true end) or screen:find(key .. " allow", 1, true) ~= nil
    local problem = ("%s of %s is not in view before %s:\n"):format(place, R.heading, key)
    assert(#holds_key == 0 or is_in_view, problem .. screen)
    if #holds_key > 0 then R.pressed[place .. " " .. key] = true end
  end
  function R.press(key, time)
    pass_prompt()
    if R.number then need_in_view(key, R.lines[R.number], "step " .. R.number) end
    if key:find("^<C%-c>") then
      child.lua("vim.api.nvim_feedkeys(vim.keycode(...), 'mt', false)", key)
    else
      vim.rpcrequest(child.channel, "nvim_input", key)
    end
    vim.wait(time or 150)
    pass_prompt()
  end
  function R.wait(what, check, time)
    for _ = 1, (time or 4000) / 40 do
      pass_prompt()
      if check() then return end
      vim.wait(40)
    end
    error(what .. " did not come:\n" .. table.concat(child.screen(), "\n") .. "\n" .. child.text(), 2)
  end
  function R.shows(text)
    R.wait(text, function() return table.concat(child.screen(), "\n"):find(text, 1, true) ~= nil end)
  end
  function R.here() return child.lines()[child.cursor()[1]] end
  function R.to(title)
    child.lua([[
      for row, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
        if line:find("^%*+ ") and line:find(..., 1, true) then return vim.fn.cursor(row, 1) end
      end
      error("there is no heading " .. ...)
    ]], title)
    child.settle()
  end
  function R.section(title)
    local out, inside = {}, false
    for _, line in ipairs(child.lines()) do
      if line:find("^%* ") then inside = line:find(title, 1, true) ~= nil end
      if inside then out[#out + 1] = line end
    end
    return table.concat(out, "\n")
  end
  function R.has(text) R.wait(text, function() return R.section(R.heading):find(text, 1, true) ~= nil end) end
  function R.read(title)
    R.heading, R.steps, R.lines, R.pressed, R.number = title, {}, {}, {}, nil
    local open = false
    for _, line in ipairs(vim.split(R.section(title), "\n")) do
      open = line:find("^%d%. ") ~= nil or open and line:find("^   %S") ~= nil
      if line:find("^%d%. ") then
        R.steps[#R.steps + 1] = line
        R.lines[#R.steps] = { line }
      elseif open then
        R.steps[#R.steps] = R.steps[#R.steps] .. " " .. vim.trim(line)
        table.insert(R.lines[#R.steps], line)
      end
    end
  end
  function R.follow(title)
    R.to(title)
    R.read(title)
  end
  function R.named(...)
    local text = R.section(R.heading)
    for _, key in ipairs({ ... }) do
      assert(text:find("~" .. key .. "~", 1, true), "the text of " .. R.heading .. " does not name " .. key)
    end
    R.number = nil
    for _, key in ipairs({ ... }) do
      need_in_view(key, vim.split(text, "\n"), "the text")
      R.press(key)
    end
  end
  function R.keys(number)
    local out = {}
    R.number = number
    for key in R.steps[number]:gmatch("~([^~]+)~") do out[#out + 1] = key end
    assert(#out > 0, "the step names no key: " .. R.steps[number])
    return out
  end
  function R.step(number, time)
    for _ = 1, R.steps[number]:find("twice", 1, true) and 2 or 1 do
      for _, key in ipairs(R.keys(number)) do R.press(key, time) end
    end
  end
  function R.question()
    return child.lua([[
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local config = vim.api.nvim_win_get_config(win)
        if config.relative ~= "" and config.zindex == 70 then return vim.inspect(config.footer or "") end
      end
      return false
    ]])
  end
  function R.question_is_ready()
    R.wait("the keys of the question", function()
      local footer = R.question()
      return not footer or not footer:find("in a moment", 1, true)
    end)
  end
  function R.answer(key)
    for _ = 1, 40 do
      R.question_is_ready()
      if not R.question() then return end
      R.press(key, 700)
    end
    error("the question does not close")
  end
  local function end_watch()
    if not R.is_watched then return end
    R.is_watched = false
    for number = 1, #R.steps do
      for _, key in ipairs(R.keys(number)) do
        assert(R.pressed["step " .. number .. " " .. key], ("the test did not press %s of step %d"):format(key, number))
      end
    end
  end
  function R.finish()
    end_watch()
    assert(R.here():find("^%* TODO " .. vim.pesc(R.heading)), "the keys lead to " .. R.here())
    R.press("t")
    assert(R.here():find("^%* DONE " .. vim.pesc(R.heading)), R.here())
  end
  function R.next()
    local before = R.here()
    R.press("][") R.press("zt")
    assert(R.here() ~= before and R.here():find("^%* "), "no next heading after " .. before)
    local row = child.lua("return vim.fn.winline()")
    assert(row <= 2, "the heading is not at the top of the window")
  end
  return R
end

return M
