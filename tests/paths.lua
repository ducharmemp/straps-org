local T = ...
local config = require("straps-org.config")
local paths = require("straps-org.paths")
local uv = vim.uv
local USER, AGENT = { kind = "user" }, { kind = "agent", session = 7 }

local function sandbox(body)
  local top = assert(uv.fs_realpath(assert(uv.fs_mkdtemp(vim.fs.joinpath(uv.os_tmpdir(), "straps-org-XXXXXX")))))
  local function put(name, text)
    local path = top .. "/" .. name
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local file = assert(io.open(path, "w"))
    file:write(text or "")
    file:close()
    return path
  end
  local directory = vim.fn.getcwd()
  local ok, err = xpcall(body, debug.traceback, top, put)
  if vim.fn.getcwd() ~= directory then vim.cmd.cd(vim.fn.fnameescape(directory)) end
  config.setup()
  paths.detach(7)
  vim.fn.delete(top, "rf")
  if not ok then error(err, 0) end
end

vim.opt.runtimepath:append(vim.env.STRAPS or vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0])))), "straps"))

local NAME = "straps.protected_paths"
local function with_straps(module, body)
  local loaded, preload = package.loaded[NAME], package.preload[NAME]
  package.loaded[NAME], package.preload[NAME] = module, function() error("absent") end
  local ok, err = xpcall(body, debug.traceback)
  package.loaded[NAME], package.preload[NAME] = loaded, preload
  if not ok then error(err, 0) end
end
local EMPTY = { match = function() end }
local function each_list(body)
  with_straps(nil, function() body({ USER }) end)
  with_straps(EMPTY, function() body({ USER, AGENT }) end)
end

local function decide(path, actor) return paths.writable(path, actor).decision end

T.test("paths resolve through links, missing parts and parent steps", function()
  sandbox(function(top, put)
    put("real/a.org")
    uv.fs_symlink(top .. "/real", top .. "/link")
    uv.fs_symlink("../gone/b.org", top .. "/real/dangling")
    uv.fs_symlink("loop", top .. "/loop")
    T.eq(top .. "/real/a.org", paths.resolve(top .. "/link/a.org"))
    T.eq(top .. "/real/new/x.org", paths.resolve(top .. "/link/new/x.org"))
    T.eq(top .. "/gone/b.org", paths.resolve(top .. "/link/dangling"))
    T.eq(top .. "/x.org", paths.resolve(top .. "/link/new/../../x.org"))
    T.eq(top .. "/real", paths.resolve(top .. "/link/"))
    T.eq({ nil, nil, nil, nil, nil }, { paths.resolve(top .. "/loop"), paths.resolve(top .. "/real/a.org/b"), paths.resolve("https://a.b/c"), paths.resolve("a\0b"), paths.resolve("") })
    T.eq("/", paths.resolve("/"))
  end)
end)

T.test("an agent writes only to Org files, notebooks and attached files", function()
  sandbox(function(top, put)
    put("org/a.org")
    put("other/b.org")
    config.setup({ files = { top .. "/org", top .. "/globs/**/*.org", top .. "/one.org" }, notebooks = top .. "/notebooks" })
    T.eq({ "allow", "allow", "allow", "allow", "allow" }, {
      decide(top .. "/org/a.org", AGENT), decide(top .. "/org/new/x.txt", AGENT), decide(top .. "/globs/x/y/z.org", AGENT), decide(top .. "/one.org", AGENT),
      decide(top .. "/notebooks/n.org", AGENT),
    })
    T.eq({ "refuse", "refuse", "refuse", "refuse", "refuse" }, {
      decide(top .. "/other/b.org", AGENT), decide(top .. "/globs/x/y/z.lua", AGENT), decide(top .. "/org-other/a.org", AGENT), decide(top .. "/org/../other/b.org", AGENT),
      decide(top .. "/org/a.org/b", AGENT),
    })
    T.eq({ "allow", "allow" }, { decide(top .. "/other/b.org", USER), decide(top .. "/globs/x/y/z.lua", USER) })
  end)
end)

T.test("a link out of the Org files does not widen what an agent can write", function()
  sandbox(function(top, put)
    put("org/a.org")
    put("other/b.org")
    uv.fs_symlink(top .. "/other", top .. "/org/out")
    uv.fs_symlink(top .. "/other/new.org", top .. "/org/new.org")
    uv.fs_symlink(top .. "/org", top .. "/alias")
    config.setup({ files = { top .. "/alias" } })
    T.eq({ "refuse", "refuse", "allow" }, { decide(top .. "/org/out/b.org", AGENT), decide(top .. "/org/new.org", AGENT), decide(top .. "/org/a.org", AGENT) })
  end)
end)

T.test("a directory whose name has pattern characters is a directory", function()
  sandbox(function(top, put)
    put("[a]/x.org")
    config.setup({ files = { top .. "/[a]" } })
    T.eq({ "allow", "refuse" }, { decide(top .. "/[a]/x.org", AGENT), decide(top .. "/a", AGENT) })
  end)
end)

T.test("attached files belong to one session until they are detached", function()
  sandbox(function(top, put)
    local file = put("other/b.org")
    uv.fs_symlink(file, top .. "/link.org")
    paths.attach(7, top .. "/link.org")
    T.eq({ "allow", "refuse", "refuse" }, { decide(file, AGENT), decide(file, { kind = "agent", session = 8 }), decide(top .. "/other/c.org", AGENT) })
    paths.detach(7, file)
    T.eq("refuse", decide(file, AGENT))
    paths.attach(7, file)
    paths.detach(7)
    T.eq("refuse", decide(file, AGENT))
    T.eq(false, (pcall(paths.writable, file, { kind = "agent" })))
    T.eq(false, (pcall(paths.writable, file, { kind = "robot", session = 1 })))
  end)
end)

T.test("protected paths ask, for the user and for agents", function()
  each_list(function(actors) sandbox(function(top, put)
    put("org/.git/config")
    uv.fs_symlink(top .. "/org/.git", top .. "/org/hidden")
    config.setup({ files = { top .. "/org" } })
    for _, actor in ipairs(actors) do
      T.eq({ "ask", "ask", "ask", "allow" }, {
        decide(top .. "/org/.git/config", actor), decide(top .. "/org/hidden/x", actor), decide(top .. "/org/.envrc", actor), decide(top .. "/org/a.envrc", actor),
      })
    end
    T.eq({ "ask", "inside the Neovim config directory" }, { decide(vim.fn.stdpath("config") .. "/init.lua", USER), (paths.protected(vim.fn.stdpath("config") .. "/init.lua")) })
    for _, name in ipairs({ ".git/x", ".jj/x", ".straps.lua", ".nvim.lua", ".nvimrc", ".exrc", ".envrc" }) do T.eq({ name, "ask" }, { name, decide(top .. "/org/" .. name, USER) }) end
    T.eq({ "the straps trust store", "inside the straps session tool store", "inside the straps credential directory" }, {
      (paths.protected(vim.fn.stdpath("data") .. "/straps/trusted.json")), (paths.protected(vim.fn.stdpath("state") .. "/straps/session-tools/a.lua")),
      (paths.protected(vim.fs.dirname(vim.fn.stdpath("config")) .. "/straps/key")),
    })
    T.eq({ "ask", "the straps-org trust store" }, { decide(vim.fn.stdpath("state") .. "/straps-org/trusted.json", USER),
      (paths.protected(vim.fn.stdpath("state") .. "/straps-org/trusted.json")) })
    T.eq("inside the Neovim data site directory", (paths.protected(vim.fn.stdpath("data") .. "/site/x")))
  end) end)
end)

T.test("a configuration file that is a link elsewhere is still protected", function()
  each_list(function() sandbox(function(top, put)
    local xdg = vim.env.XDG_CONFIG_HOME
    uv.fs_symlink(put("dotfiles/init.lua"), top .. "/init.lua")
    vim.fn.mkdir(top .. "/xdg", "p")
    uv.fs_symlink(top .. "/dotfiles", top .. "/xdg/" .. (vim.env.NVIM_APPNAME or "nvim"))
    vim.env.XDG_CONFIG_HOME = top .. "/xdg"
    local found = { decide(vim.fn.stdpath("config") .. "/init.lua", USER), decide(top .. "/dotfiles/init.lua", USER) }
    uv.fs_unlink(vim.fn.stdpath("config"))
    vim.fn.mkdir(vim.fn.stdpath("config"), "p")
    uv.fs_symlink(top .. "/dotfiles/init.lua", vim.fn.stdpath("config") .. "/init.lua")
    found[3] = decide(vim.fn.stdpath("config") .. "/init.lua", USER)
    uv.fs_symlink(top .. "/xdg", top .. "/xdg-link")
    vim.env.XDG_CONFIG_HOME = top .. "/xdg-link"
    found[4] = decide(vim.fn.stdpath("config") .. "/init.lua", USER)
    vim.env.XDG_CONFIG_HOME = xdg
    T.eq({ "ask", "ask", "ask", "ask" }, found)
  end) end)
end)

T.test("Straps' own list is used when Straps is present", function()
  local seen = {}
  local reason, other
  local list = { match = function(path) seen[#seen + 1] = path return path:find("secret") and "secret" or nil end }
  with_straps(list, function() reason, other = (paths.protected("/n/secret")), (paths.protected("/n/.git/x")) end)
  T.eq({ "secret", "inside a .git directory", "/n/secret" }, { reason, other, seen[1] })
end)

T.test("includes read the Org files and the file's own project", function()
  sandbox(function(top, put)
    put("project/.git/config")
    local from = put("project/docs/a.org")
    local near, far = put("project/setup.org"), put("elsewhere/s.org")
    T.eq({ true, false, false, false }, { (paths.includable(near, from)), (paths.includable(far, from)), (paths.includable(near, nil)), (paths.includable(top .. "/project/.git/config", from)) })
    config.setup({ files = { top .. "/elsewhere" } })
    T.eq({ true, true }, { (paths.includable(far, from)), (paths.includable(far, nil)) })
    uv.fs_symlink("/etc/hostname", top .. "/project/link.org")
    T.eq(false, (paths.includable(top .. "/project/link.org", from)))
  end)
end)

T.test("a repository in the home directory does not open the whole home directory", function()
  sandbox(function(top, put)
    local home = vim.env.HOME
    put(".git/config")
    put(".secret")
    put("notes/s.org")
    vim.env.HOME = top
    local found = { (paths.includable(top .. "/.secret", top .. "/a.org")), (paths.includable(top .. "/.secret", top .. "/notes/a.org")), (paths.includable(top .. "/notes/s.org", top .. "/notes/a.org")) }
    vim.env.HOME = home
    T.eq({ false, false, true }, found)
  end)
end)

T.test("setup files outside the allowed places are not read", function()
  sandbox(function(top, put)
    local from = put("project/a.org")
    put("s.org", "#+TODO: X | Y\n")
    local settings = config.for_lines({ "#+SETUPFILE: ../s.org" }, from)
    T.eq({ "TODO", false, "outside the Org files and the file's project" }, { settings.sequences[1][1].name, settings.setup_files[1].found, settings.setup_files[1].refused })
    put("project/inner/s.org", "#+SETUPFILE: ../../s.org\n#+SETUPFILE: ../t.org\n")
    put("project/t.org", "#+TODO: P | Q\n")
    local nested = config.for_lines({ "#+SETUPFILE: inner/s.org" }, from)
    T.eq({ "P", true, false, true }, { nested.sequences[1][1].name, nested.setup_files[1].found, nested.setup_files[2].found, nested.setup_files[3].found })
    config.setup({ files = { top } })
    T.eq("X", config.for_lines({ "#+SETUPFILE: ../s.org" }, from).sequences[1][1].name)
    vim.system({ "mkfifo", top .. "/pipe" }):wait()
    T.eq(false, config.for_lines({ "#+SETUPFILE: ../pipe" }, from).setup_files[1].found)
  end)
end)

T.test("a protected file is recognised through every link on the way to it", function()
  sandbox(function(top, put)
    local xdg = vim.env.XDG_CONFIG_HOME
    put("org/dotfiles/init.lua")
    put("org/envrc")
    vim.env.XDG_CONFIG_HOME = top .. "/xdg"
    vim.fn.mkdir(vim.fn.stdpath("config"), "p")
    uv.fs_symlink(top .. "/org/dotfiles/init.lua", vim.fn.stdpath("config") .. "/init.lua")
    uv.fs_symlink(vim.fn.stdpath("config"), top .. "/org/cfg")
    uv.fs_symlink(vim.fn.stdpath("config") .. "/init.lua", top .. "/org/viacfg.lua")
    uv.fs_symlink("envrc", top .. "/org/.envrc")
    uv.fs_symlink(".envrc", top .. "/org/e2")
    config.setup({ files = { top .. "/org" } })
    local found = {}
    each_list(function(actors)
      for _, actor in ipairs(actors) do
        for _, name in ipairs({ "cfg/init.lua", "viacfg.lua", ".envrc", "e2" }) do found[#found + 1] = decide(top .. "/org/" .. name, actor) end
      end
    end)
    vim.env.XDG_CONFIG_HOME = xdg
    T.eq(vim.split(("ask "):rep(12, ""), " ", { trimempty = true }), found)
  end)
end)

T.test("an agent is refused when Straps' list is missing or fails", function()
  sandbox(function(top)
    config.setup({ files = { top } })
    local file = top .. "/a.org"
    with_straps(nil, function() T.eq({ "refuse", "allow" }, { decide(file, AGENT), decide(file, USER) }) end)
    with_straps({ match = function() error("broken") end }, function() T.eq({ "refuse", "allow" }, { decide(file, AGENT), decide(file, USER) }) end)
    with_straps(EMPTY, function() T.eq({ "allow", "files" }, { decide(file, AGENT), paths.writable(file, AGENT).rule }) end)
  end)
end)

T.test("Straps' list sees every link on the way", function()
  sandbox(function(top, put)
    put("a")
    uv.fs_symlink("a", top .. "/b")
    uv.fs_symlink("b", top .. "/c")
    local seen = {}
    with_straps({ match = function(path) seen[#seen + 1] = path end }, function() paths.protected(top .. "/c") end)
    T.eq({ top .. "/c", top .. "/b", top .. "/a" }, seen)
    seen = {}
    put("real/x")
    uv.fs_symlink("real", top .. "/dir")
    with_straps({ match = function(path) seen[#seen + 1] = path end }, function() paths.protected(top .. "/dir/x") end)
    T.eq({ top .. "/dir", top .. "/real/x" }, seen)
  end)
end)

T.test("entries are checked and made absolute when they are set", function()
  sandbox(function(top, put)
    put("out/b.org")
    local function message(files) return select(2, pcall(config.setup, { files = files })) end
    for _, bad in ipairs({ "", "a\0b", "https://a.b/c" }) do T.eq(("straps-org: files: %q cannot be used as a path"):format(bad), message({ bad })) end
    T.eq(false, (pcall(config.setup, { notebooks = "a\0b" })))
    for _, bad in ipairs({ "/x/**.org", "/x/[a", "/x/{a", "/x/***" }) do T.eq("straps-org: files: " .. bad .. " is not a valid pattern", message({ bad })) end
    local before = vim.fn.getcwd()
    vim.cmd.cd(top)
    config.setup({ files = { "in" }, notebooks = "books" })
    vim.cmd.cd(top .. "/out")
    local found = { decide(top .. "/out/b.org", AGENT), decide(top .. "/in/b.org", AGENT), decide(top .. "/out/in/b.org", AGENT), decide(top .. "/books/b.org", AGENT) }
    vim.cmd.cd(before)
    T.eq({ "refuse", "allow", "refuse", "allow" }, found)
  end)
end)

T.test("entries through links, a missing file, and the root directory", function()
  sandbox(function(top, put)
    put("real/a.org")
    uv.fs_symlink(top .. "/real", top .. "/link")
    config.setup({ files = { top .. "/link/*.org" }, notebooks = top .. "/link/books" })
    T.eq({ "allow", "allow", "refuse" }, { decide(top .. "/real/a.org", AGENT), decide(top .. "/real/books/n.org", AGENT), decide(top .. "/real/a.lua", AGENT) })
    config.setup({ files = { top .. "/one.org" } })
    T.eq({ "allow", "refuse" }, { decide(top .. "/one.org", AGENT), decide(top .. "/one.org/x", AGENT) })
    config.setup({ files = { "/" } })
    T.eq("allow", decide(top .. "/any", AGENT))
    local first = top:match("^/([^/]+)/")
    config.setup({ files = { "/" .. first:sub(1, 1) .. "*/**/*.org" } })
    T.eq({ "allow", "refuse" }, { decide(top .. "/any.org", AGENT), decide("/" .. first:sub(2) .. "/any.org", AGENT) })
    config.setup({ files = { "/**/*.org" } })
    T.eq({ "allow", "refuse" }, { decide(top .. "/any.org", AGENT), decide(top .. "/any", AGENT) })
  end)
end)

T.test("detaching through a link, single dots, long paths and unreadable includes", function()
  sandbox(function(top, put)
    local file = put("other/b.org")
    uv.fs_symlink(file, top .. "/link.org")
    paths.attach(7, file)
    paths.detach(7, top .. "/link.org")
    T.eq("refuse", decide(file, AGENT))
    T.eq(top .. "/gone/x", paths.resolve(top .. "/gone/./x"))
    T.eq({ nil, false }, { paths.resolve("/" .. ("a/"):rep(20000)), (paths.includable(top .. "/other/b.org/x", file)) })
    put("jj/.jj/x")
    put("jj/s.org")
    T.eq(true, (paths.includable(top .. "/jj/s.org", put("jj/docs/a.org"))))
  end)
end)

T.test("steps through a file or an unreadable directory are refused", function()
  sandbox(function(top, put)
    put("a.org")
    put("closed/x")
    uv.fs_chmod(top .. "/closed", 0)
    local found = { paths.resolve(top .. "/closed/x") or false, paths.resolve(top .. "/a.org/../b") or false }
    uv.fs_chmod(top .. "/closed", 448)
    T.eq({ false, false }, found)
  end)
end)

T.test("resolution of existing paths agrees with the system", function()
  sandbox(function(top)
    math.randomseed(11)
    local names, made = { "a", "b", "c", "d" }, { top }
    for _ = 1, 40 do
      local path = made[math.random(#made)] .. "/" .. names[math.random(#names)]
      if math.random() < 0.5 then
        if uv.fs_mkdir(path, 448) then made[#made + 1] = path end
      else
        uv.fs_symlink(math.random() < 0.5 and made[math.random(#made)] or ({ "..", "../b", "./a/c", "d/../a", "../../c" })[math.random(5)], path)
      end
    end
    local agreed = 0
    for _ = 1, 4000 do
      local path = top
      for _ = 1, math.random(5) do path = path .. "/" .. ({ "a", "b", "c", "d", "..", "." })[math.random(6)] end
      local real = uv.fs_realpath(path)
      if real then
        T.eq({ path, real }, { path, (paths.resolve(path)) })
        agreed = agreed + 1
      end
    end
    T.eq(true, agreed > 500)
  end)
end)

T.test("the way a path is written does not hide a protected link", function()
  sandbox(function(top, put)
    put("org/g/config")
    uv.fs_symlink("g", top .. "/org/.git")
    config.setup({ files = { top .. "/org" } })
    local before, home = vim.fn.getcwd(), vim.env.HOME
    vim.cmd.cd(top .. "/org")
    vim.env.HOME = top .. "/org"
    local found = {}
    with_straps(EMPTY, function()
      for _, path in ipairs({ top .. "/org/.git/config", top .. "/org/./.git/config", top .. "/org/.git/./config", top .. "/org/g/../.git/config", ".git/config", "./.git/config", "~/.git/config", "~/./.git/config" }) do
        found[#found + 1] = decide(path, AGENT)
        T.eq({ path, false }, { path, (paths.includable(path, top .. "/org/a.org")) })
      end
      found[#found + 1] = decide("a.org", AGENT)
    end)
    vim.env.HOME = home
    vim.cmd.cd(before)
    T.eq({ "ask", "ask", "ask", "ask", "ask", "ask", "ask", "ask", "allow" }, found)
  end)
end)

T.test("a relative path is refused when the working directory is gone", function()
  sandbox(function(top)
    local before = vim.fn.getcwd()
    vim.fn.mkdir(top .. "/gone")
    vim.cmd.cd(top .. "/gone")
    vim.fn.delete(top .. "/gone", "d")
    local found = paths.resolve("a.org")
    vim.cmd.cd(before)
    T.eq(nil, found)
  end)
end)

T.test("a path is never expanded as a pattern or a command", function()
  sandbox(function(top)
    local before, home = vim.fn.getcwd(), vim.env.HOME
    vim.cmd.cd(top)
    vim.env.HOME = top .. "/home"
    local found = {}
    for _, path in ipairs({ "~`touch ran`/a", "~*/a", "~$HOME/a", "$HOME/a", "~", "~/a" }) do found[#found + 1] = paths.resolve(path) or "none" end
    vim.env.HOME = home
    vim.cmd.cd(before)
    T.eq({ top .. "/~`touch ran`/a", top .. "/~*/a", top .. "/~$HOME/a", top .. "/$HOME/a", top .. "/home", top .. "/home/a" }, found)
    T.eq(nil, (uv.fs_stat(top .. "/ran")))
  end)
end)

T.test("links inside the credential directory are recognised", function()
  sandbox(function(top, put)
    local xdg, app = vim.env.XDG_CONFIG_HOME, vim.env.NVIM_APPNAME
    put("org/key")
    put("dots/nvim/x")
    vim.fn.mkdir(top .. "/xdg/straps", "p")
    uv.fs_symlink(top .. "/dots/nvim", top .. "/xdg/nvim")
    uv.fs_symlink(top .. "/org/key", top .. "/xdg/straps/cred")
    uv.fs_symlink(top .. "/xdg/straps/cred", top .. "/org/viakey")
    config.setup({ files = { top .. "/org" } })
    vim.env.XDG_CONFIG_HOME = top .. "/xdg"
    local found = {}
    each_list(function(actors)
      for _, name in ipairs({ "nvim", "group/nvim" }) do
        vim.env.NVIM_APPNAME = name
        for _, actor in ipairs(actors) do
          vim.list_extend(found, { decide(top .. "/xdg/straps/cred", actor), decide(top .. "/org/viakey", actor) })
        end
      end
    end)
    vim.env.NVIM_APPNAME, vim.env.XDG_CONFIG_HOME = app, "relative"
    local home = vim.env.HOME
    vim.env.HOME = top
    with_straps(nil, function() found[#found + 1] = decide(top .. "/.config/straps/key", USER) end)
    vim.env.HOME, vim.env.XDG_CONFIG_HOME = home, xdg
    T.eq(vim.split(("ask "):rep(13), " ", { trimempty = true }), found)
  end)
end)

T.test("a pattern stays a pattern, and a literal name stays literal", function()
  sandbox(function(top, put)
    put("s/a.org")
    vim.fn.mkdir(top .. "/w/[a", "p")
    config.setup({ files = { top .. "/s/*.org", top .. "/w/[a" } })
    put("s/*.org")
    vim.fn.delete(top .. "/w/[a", "d")
    T.eq({ "allow", "allow", "refuse" }, { decide(top .. "/s/a.org", AGENT), decide(top .. "/w/[a/x", AGENT), decide(top .. "/other", AGENT) })
  end)
end)

T.test("the nearest project counts, whichever marker it has", function()
  sandbox(function(top, put)
    put("outer/.git/x")
    put("outer/inner/.jj/x")
    local from = put("outer/inner/a.org")
    T.eq({ false, true }, { (paths.includable(put("outer/secret"), from)), (paths.includable(put("outer/inner/s.org"), from)) })
  end)
end)

T.test("limits on links and length, and values that are not paths", function()
  sandbox(function(top, put)
    put("l0")
    for i = 1, 41 do uv.fs_symlink("l" .. (i - 1), top .. "/l" .. i) end
    T.eq({ top .. "/l0", nil }, { (paths.resolve(top .. "/l40")), (paths.resolve(top .. "/l41")) })
    T.eq({ nil, nil, nil }, { (paths.resolve(nil)), (paths.resolve({})), (paths.resolve(top .. ("/."):rep(3000))) })
    T.eq({ "a path that cannot be resolved", false }, { paths.protected(top .. "/l41") })
    T.eq(false, (pcall(paths.attach, 7, top .. "/l41")))
  end)
end)

T.test("a setup file is read at the place that was checked", function()
  sandbox(function(top, put)
    local from = put("a.org")
    put("real/s.org")
    uv.fs_symlink(top .. "/real/s.org", top .. "/link.org")
    vim.fn.mkdir(top .. "/far/away", "p")
    uv.fs_symlink(top .. "/far/away", top .. "/dir")
    put("t.org")
    local reads = {}
    config.for_lines({ "#+SETUPFILE: link.org", "#+SETUPFILE: dir/../t.org" }, from, function(path) reads[#reads + 1] = path end)
    T.eq({ top .. "/real/s.org", top .. "/t.org" }, reads)
  end)
end)

T.test("a protected link without a target is recognised however the path ends", function()
  sandbox(function(top)
    vim.fn.mkdir(top .. "/org")
    uv.fs_symlink("real.org", top .. "/org/.envrc")
    uv.fs_symlink(".envrc/.", top .. "/org/e2")
    config.setup({ files = { top .. "/org" } })
    each_list(function(actors)
      for _, actor in ipairs(actors) do
        for _, name in ipairs({ ".envrc", ".envrc/.", ".envrc//.", ".envrc/./", ".envrc/x/..", "e2" }) do T.eq({ name, "ask" }, { name, decide(top .. "/org/" .. name, actor) }) end
      end
    end)
  end)
end)

T.test("steps back out of a protected link do not hide it", function()
  sandbox(function(top, put)
    local xdg = vim.env.XDG_CONFIG_HOME
    put("org/store/config")
    put("org/store/d/e/x")
    uv.fs_symlink("store", top .. "/org/.git")
    uv.fs_symlink("d/e", top .. "/org/store/up")
    put("org/p/shared/hooks/pre-commit")
    put("org/p/.git/x")
    uv.fs_symlink("../shared/hooks", top .. "/org/p/.git/hooks")
    put("org/l/d/e/x")
    put("org/l/mod.lua")
    uv.fs_symlink("d/e", top .. "/org/l/up")
    vim.env.XDG_CONFIG_HOME = top .. "/xdg"
    vim.fn.mkdir(vim.fn.stdpath("config"), "p")
    uv.fs_symlink(top .. "/org/l", vim.fn.stdpath("config") .. "/lua")
    config.setup({ files = { top .. "/org" } })
    local found = {}
    each_list(function(actors)
      for _, path in ipairs({ "/org/.git/up/../../config", "/org/p/.git/hooks/../../shared/hooks/pre-commit" }) do
        found[#found + 1] = decide(top .. path, actors[#actors])
        T.eq({ path, false }, { path, (paths.includable(top .. path, top .. "/org/a.org")) })
      end
      found[#found + 1] = decide(vim.fn.stdpath("config") .. "/lua/up/../../../l/mod.lua", actors[#actors])
    end)
    vim.env.XDG_CONFIG_HOME = xdg
    T.eq({ "ask", "ask", "ask", "ask", "ask", "ask" }, found)
  end)
end)

T.test("only the text of an entry holds a pattern, not the directory it starts from", function()
  sandbox(function(top)
    local before, home = vim.fn.getcwd(), vim.env.HOME
    vim.fn.mkdir(top .. "/w/[a]", "p")
    vim.cmd.cd({ args = { vim.fn.fnameescape(top .. "/w/[a]") } })
    vim.env.HOME = top .. "/w/[a]"
    config.setup({ files = { "new.org", "~/later", "./*.txt", "~/n*/x" }, notebooks = "books" })
    vim.env.HOME = home
    vim.cmd.cd(before)
    local found = {}
    for _, name in ipairs({ "[a]/new.org", "[a]/later/x", "[a]/q.txt", "[a]/nn/x", "[a]/books/x", "a/new.org", "a/later/x", "a/q.txt", "[a]/other" }) do found[#found + 1] = decide(top .. "/w/" .. name, AGENT) end
    T.eq({ "allow", "allow", "allow", "allow", "allow", "refuse", "refuse", "refuse", "refuse" }, found)
    config.setup({ notebooks = top .. "/my {notes}*" })
    T.eq({ "allow", "refuse" }, { decide(top .. "/my {notes}*/x", AGENT), decide(top .. "/my notes/x", AGENT) })
  end)
end)

T.test("a project directory named like a variable is taken literally", function()
  sandbox(function(top, put)
    vim.env.STRAPS_ORG_WHO = "robin"
    put("e/$STRAPS_ORG_WHO/.git/x")
    local from = put("e/$STRAPS_ORG_WHO/a.org")
    local found = { (paths.includable(put("e/robin/secret.org"), from)), (paths.includable(put("e/$STRAPS_ORG_WHO/s.org"), from)) }
    vim.env.STRAPS_ORG_WHO = nil
    T.eq({ false, true }, found)
  end)
end)

T.test("every spelling of a path gets the same answer", function()
  sandbox(function(top)
    math.randomseed(23)
    local names = { "a", "b", ".git", ".envrc", "c.org" }
    local function pick(list) return list[math.random(#list)] end
    for round = 1, 12 do
      local org = top .. "/r" .. round .. "/org"
      vim.fn.mkdir(org, "p")
      local made = { "" }
      for _ = 1, 14 do
        local path = pick(made) .. "/" .. pick(names)
        if math.random() < 0.5 then
          if uv.fs_mkdir(org .. path, 448) then made[#made + 1] = path end
        else
          uv.fs_symlink(pick({ "a", "../b", ".git", "gone", org .. pick(made), "../../out", ".envrc" }), org .. path)
        end
      end
      config.setup({ files = { org } })
      vim.cmd.cd(org)
      with_straps(EMPTY, function()
        for _ = 1, 150 do
          local plain, spelled = "", ""
          for _ = 1, math.random(3) do
            local name = pick(names)
            plain = plain .. "/" .. name
            spelled = spelled .. pick({ "/", "//", "/./", "/" }) .. name
          end
          local expected = decide(org .. plain, AGENT)
          local forms = { org .. spelled, spelled:gsub("^/+", ""), "./" .. spelled, "../org/" .. spelled }
          for _, form in ipairs(forms) do T.eq({ plain, form, expected }, { plain, form, decide(form, AGENT) }) end
          local ending = decide(org .. plain .. "/.", AGENT)
          if ending ~= "refuse" then T.eq({ plain, expected }, { plain, ending }) end
        end
      end)
    end
    vim.cmd.cd(top)
  end)
end)

T.test("a setup file is read once, whatever path leads to it", function()
  sandbox(function(top, put)
    local from = put("a.org")
    put("s.org", "#+SETUPFILE: d/s.org\n#+SETUPFILE: e/s.org\n#+SETUPFILE: a.org\n#+TODO: X | Y\n")
    uv.fs_symlink(".", top .. "/d")
    uv.fs_symlink(".", top .. "/e")
    T.eq({ { path = top .. "/s.org", found = true } }, config.for_lines({ "#+SETUPFILE: s.org" }, from).setup_files)
    local many = {}
    for i = 1, 80 do many[i] = "#+SETUPFILE: n" .. i .. ".org" end
    T.eq(50, #config.for_lines(many, from).setup_files)
    vim.env.STRAPS_ORG_TEST = "x"
    put("$STRAPS_ORG_TEST.org")
    T.eq(true, config.for_lines({ "#+SETUPFILE: $STRAPS_ORG_TEST.org" }, from).setup_files[1].found)
  end)
end)

T.test("without a home directory a file outside any project still opens only its own directory", function()
  sandbox(function(top, put)
    local home, from, far = vim.env.HOME, put("p/a.org"), put("q/s.org")
    local near = put("p/s.org")
    vim.env.HOME = nil
    local found = { (paths.includable(near, from)), (paths.includable(far, from)) }
    vim.env.HOME = home
    T.eq({ true, false }, found)
  end)
end)
