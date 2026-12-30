# straps-org

Org files in Neovim, drawn as straps, with headings that agents can work on. An extension for [Straps](https://github.com/ducharmemp/straps) that also runs without it.

Org is the outline format of Emacs Org mode. The file holds plain text:

```text
* TODO [#A] Send the invoice                                   :work:
DEADLINE: <2027-03-12 Fri>
- [X] Check the hours
- [ ] Write the letter
```

In the window, each heading is a strap with its title in the buckle and its state, tags and progress on the strap. Tables have borders, dates are short, and drawers and markup signs are hidden. The drawing never changes the text, so the file stays valid Org and copying gives the source.

- **Plan:** states, dates, repeats, priorities, tags, properties and check boxes, with a view of properties in columns, an agenda, searches, reminders, a clock and clock tables.
- **Write:** tables that you edit by cell and calculate with formulas, source blocks that you edit in their own buffer, run, and write to files, links with backlinks and rename, new IDs for headings that you copy, notes from anywhere.
- **Export:** HTML, Markdown, plain text and calendar files. With pandoc also Word, OpenDocument, EPUB, LaTeX and reStructuredText, and with pdflatex PDF.
- **Work with agents:** give a heading to an agent. The heading shows what the agent does, what it asks, and the time and tokens it used. You allow or deny its requests there. Properties limit its tools, model and tokens. With straps-exoskeleton, sessions also share notebooks with you: see `:help straps-org-notebooks`.

straps-org makes no network requests of its own. A heading that you give to an agent goes to your session's provider, and so does what an agent reads from your Org files with the `org_*` tools. Every Straps session, not only the agent of a heading, gets tools that read and change the files in `files` and in the folder `notebooks`. When a notebook is saved, its changes go to the providers of the sessions that get notices, and can start runs. Straps keeps a transcript of each session on your computer. With Straps and straps-classifier, the command of a source block that you run, and of a check that a plan runs, goes to the providers of the classifier's judges before it runs, unless a rule or a code check of the classifier decides first; the request also holds the working folder, facts about the files that the command names, sentences of the instruction files for agents (such as `AGENTS.md`) that limit an action, and the classifier's settings `operator_scope` and `environment`. See `:help straps-org-data`.

## Requirements

- Neovim 0.12 or newer.
- Straps, for the work with agents, with an API key or a login for a provider (see its README).
- Optional: [pandoc](https://pandoc.org/installing.html) for Word, OpenDocument, EPUB, LaTeX and reStructuredText files, and with [pdflatex](https://www.latex-project.org/get/) PDF.

Remove orgmode.nvim first, because both plugins set keys and folds in Org files. `:help straps-org-orgmode` compares the options.

## Install

Call `setup()` at each start, after the setup of Straps and before you open the first session. After a restart, an old session of a heading asks about its limits before it runs. If the guard for limits came too late, one message says so, and a heading with limits gets no agent. Keep your Straps spec with its `setup()` call.

lazy.nvim:

```lua
{
  'ducharmemp/straps',
  lazy = false,
  config = function() require('straps').setup() end,
},
{
  'ducharmemp/straps-org',
  lazy = false,
  dependencies = { 'ducharmemp/straps' },
  opts = { files = { '~/org' }, notes = '~/org/notes.org' },
}
```

vim.pack:

```lua
vim.pack.add({ 'https://github.com/ducharmemp/straps', 'https://github.com/ducharmemp/straps-org' })
require('straps').setup()
require('straps-org').setup({ files = { '~/org' }, notes = '~/org/notes.org' })
```

Leave Straps and its `setup()` call out of either example if you do not use agents.

Nixvim: add the input `inputs.straps-org.url = "github:ducharmemp/straps-org";`, then:

```nix
{
  imports = [ inputs.straps-org.nixvimModules.default ];
  plugins."straps-org" = {
    enable = true;
    settings = { files = [ "~/org" ]; notes = "~/org/notes.org"; };
    exportPrograms = true;
  };
}
```

If you use agents, also import the module of Straps and set `plugins.straps.enable = true`. `exportPrograms` adds pandoc and a LaTeX with pdflatex, which is a large download. It is off by default. On Linux, the module adds `notify-send`.

### Notifications on Linux

`notify-send` is optional. The timer for scheduled tasks (`:Org schedule on`) and the reminders command for cron use it to show notifications while no Neovim is open. Without it, the timer uses `busctl`, which is part of systemd, and the reminders command prints its text. If neither program is there, `:Org schedule on` says so.

| System | Install `notify-send` |
|---|---|
| Debian, Ubuntu | `sudo apt install libnotify-bin` |
| Fedora | `sudo dnf install libnotify` |
| Arch | `sudo pacman -S libnotify` |
| openSUSE | `sudo zypper install libnotify-tools` |
| Alpine | `apk add libnotify` as root |
| NixOS | `environment.systemPackages = [ pkgs.libnotify ];` |

The Nixvim modules of straps-org and straps-suite bring it. If you use the overlay or the package, add `extraPackages = [ pkgs.libnotify ];` to `programs.neovim` of Home Manager, or use the line for NixOS.

A desktop such as GNOME or KDE displays the notifications. With a small window manager, start a program that displays them, for example dunst or mako.

Run `:checkhealth straps-org` afterwards. It names what is missing and the next step.

## Quick start

`:Org tutorial` opens a file with exercises to work through in Neovim. Or begin with a file of your own:

1. Make the folder `~/org`. Open `~/org/first.org` and write `* TODO Buy paper`. Leave Insert mode and save with `:w`.
2. Press `<Leader>o` for a menu of all actions. `<Leader>od` on the heading sets a deadline: type `fri` or `+3d`.
3. Press `<Leader>oa` and then `a` for the agenda of this week, with the deadline. `g?` there shows its keys, and `q` closes it.
4. Press `t` on the heading to change its state. After `TODO` comes `DONE`, then no state, then `TODO` again.
5. Press `<Leader>oc` and then `t` in any buffer to write a new task. `<C-c><C-c>` keeps it. Without a date it is not in the agenda: `:Org tasks` lists it, and `<Leader>oC` goes to it.
6. With Straps, save the file and press `<Leader>oma` on a heading to give it to an agent. A window shows the text of the first message, and `y` starts the agent.

## Calculate tables

```text
| item  | price | count |   sum |
|-------+-------+-------+-------|
| paper |  4.50 |     3 | 13.50 |
| ink   | 12.00 |     2 | 24.00 |
#+TBLFM: $4=$2*$3;%.2f
```

Type `=$2*$3;%.2f` in a cell of the last column. The formula fills the column and goes into the `#+TBLFM` line, and `<Leader>ou` calculates it again. Formulas are written as in Emacs, without Emacs Lisp: `:help straps-org-formula-emacs` lists the differences. `<Leader>oK` shows the headings as rows with their properties as columns and sums, see `:help straps-org-column-view`.

## Run source blocks

```text
#+begin_src python :results value
return [["paper", 4], ["ink", 2]]
#+end_src
```

Press `<Leader>ovv` on the block. A question shows the whole text that bash gets, with the program and the folder, and `y` runs it. The result goes below the block, here as a table. `<Leader>ovk` stops a running block, and `<Leader>ovr` removes a result. Shells, Python, JavaScript, Ruby, Perl, Lua, R, awk, Go, C, C++ and Rust run with the programs on your computer. After `y`, the code can do everything that you can do. No tool for agents runs a block; a plan runs the checks that you accepted. Sessions and calls of Emacs do not work. See `:help straps-org-run`.

## Limits for agents

```text
* TODO Check the changelog
:PROPERTIES:
:TOOLS: read org_update
:BUDGET: 200000
:END:
```

The agent of this heading may use tools that read, and `org_update`. It stops after the answer that crosses 200,000 tokens, counted from the moment when you start or continue it. The tools of Straps that edit files cannot change these lines. These limits are not a sandbox: if `exec` or `lua` is allowed, a shell command or Lua code can get around them. See `:help straps-org-agent-limits`.

## Plans

```text
#+PROPERTY: BUDGET 200000
* TODO Fix the parser
* TODO Write the release notes
:PROPERTIES:
:DEPENDS: previous
:END:
```

`<Leader>omp` shows these headings and all texts in one question. After `y`, their agents start one after the other: the second one starts when the first has set its heading to DONE. If a step fails, the plan pauses, and the heading shows the reason and the key that helps.

An agent can add steps with `DEPENDS` through `org_insert`. They start only after your `y` to a new question, and each needs a `BUDGET` that you set.

A step can have a check. Write `:CHECK: tests` into the drawer below the heading and a source block with `#+NAME: tests` below a heading of its own:

```org
#+PROPERTY: BUDGET 200000
* TODO Fix the parser
:PROPERTIES:
:CHECK: tests
:END:
Dates such as 31.02. are accepted. Refuse them.
* TODO Write the release notes
:PROPERTIES:
:DEPENDS: previous
:END:
* Checks
#+NAME: tests
#+begin_src sh :dir ~/code/parser
make test
#+end_src
```

When the agent has set DONE, the plan runs this block, and the next step starts only if it ends with exit code 0. The question shows the whole text of the check first. After your yes, the check runs without another question and with your rights, and `TOOLS` does not limit it. A guard of Straps can still refuse the check or ask about it. Your yes also answers an objection of straps-classifier to this exact text. The classifier still asks about a text that names a control of the editor or of the classifier, and about a text that it could not finish checking. A passed check says only what its command tests: an agent that may edit files can change the tests that the block calls. See `:help straps-org-plans` and `:help straps-org-plan-checks`.

## Scheduled tasks

```org
* TODO Summarize the week
SCHEDULED: <2027-01-01 Fri 16:00 ++1w>
:PROPERTIES:
:TOOLS: read org_update
:BUDGET: 50000
:AUTOSTART: ask
:END:
Read the notes of this week in ~/org and write five lines.
```

On Friday at 16:00, an open Neovim shows one message. `<Leader>omd` opens the question with the whole text, and `y` starts the agent. When the agent sets DONE, the date moves to the next Friday. With `ask`, nothing starts without your yes. See `:help straps-org-scheduled`.

`:Org schedule on` lets systemd or launchd look every 10 minutes, so that a notification of the desktop tells you while no Neovim is open. It shows the files that it writes and asks first. The part for macOS was not tried on a Mac yet. See `:help straps-org-timer`.

With `:AUTOSTART: unattended`, the timer starts the agent without you. This needs straps-classifier in auto mode, which checks the calls of the agent except `spawn`, `spawn_wait` and `send_message`, and your approval: press `<Leader>oma` at the heading and then `a`. If the text is different when the task is due, the approval ends. The agent works in the folder itself and not in a copy, so write rules such as "do not push" at the start of the text. The agenda shows under "Ran without you" what happened. Read `:help straps-org-unattended` first, because it names the limits.

## Documentation

`:help straps-org` covers every option, key, command and event, the Lua functions and the known limits.

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md) for the tests.

## License

MIT, see `LICENSE`. `LICENSE-W3C` covers the symbol table in `lua/straps-org/entities.lua`.
