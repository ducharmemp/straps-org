# Contributing to straps-org

## Run the tests

The tests need Neovim 0.12 or newer. The suites `agents`, `approval`, `checks`, `paths`, `plan`, `run_blocks`, `schedule`, `schedule_run`, `schedule_system`, `sessions`, `setup`, `share`, `share_model`, `tools` and `tutorial_agents` also need a Straps checkout: they use the sibling folder `straps`, or the folder that `STRAPS` names. `save` uses it if it is there, and passes without it. Seven tests of `run_blocks` about a guard that waits or asks fail with a Straps that lacks `pipeline.observe_command_on_confirm`, and so do the three tests with straps-classifier in which an objection still asks. Twelve tests of `run_blocks` and four of `checks` use the modules of the real straps-classifier with a stand-in for its judge. They need the sibling folder `straps-classifier`, or the folder that `STRAPS_CLASSIFIER` names, and are left out without it. No suite needs a Neovim in which Straps is installed. No test sends a request.

1. Run one suite from the repository root. Each file in `tests/` that `tests/run.lua` lists is a suite:

   ```sh
   nvim --headless -u NONE -l tests/run.lua agenda
   ```

2. Run a part of a suite by words from the names of its tests:

   ```sh
   ONLY="repeats" nvim --headless -u NONE -l tests/run.lua agenda
   ```

3. Run all suites with `nvim --headless -u NONE -l tests/run.lua`. The last line reads `N passed, 0 failed`, and the command exits 0. A test that cannot run on your computer prints `LEFT OUT` with the reason, and the last line then also counts these tests.

4. `tests/save_sequence.lua` and the `tests/*_random.lua` files, `tests/plan_random.lua` and `tests/save_random.lua` among them, are standalone scripts. `tests/run.lua` does not list them, so step 3 does not run them. Run each one with `nvim --headless -u NONE -l`; the two optional arguments are a count and a seed:

   ```sh
   nvim --headless -u NONE -l tests/plan_random.lua 2000 1
   ```

   `plan_random` needs the Straps checkout. `save_random` and `save_sequence` use it if it is there.

The export tests use pandoc, pdflatex, pdftotext and unzip, and leave out what is not installed. `speed`, one test of `plan` and some tests of `checks` measure times, so run them on an idle computer.

All suites pass on Neovim 0.12.6 and 0.13.0. Run a change that draws on the screen on both: they wrap lines with hidden text at different columns.

`tests/run.lua` sets private data, state, cache and config folders for the tests. Neovim makes an empty state folder before that. Set `HOME` and the `XDG_*_HOME` variables to a temporary folder to keep that out of yours.

`schedule_system` puts its own stand-ins for `systemctl`, `launchctl`, `notify-send` and `busctl` into a private `PATH`, and checks this before each test. So it does not show that systemd or launchd accepts the files, or that a desktop shows a notification. Try `:Org schedule on`, `status`, `off` and one unattended run by hand after a change in `lua/straps-org/timer.lua` or `lua/straps-org/notifier.lua`.

`schedule_run` starts the process of an unattended run with a stand-in for the provider and for straps-classifier, in private folders. Two of its tests use the modules of the real straps-classifier with a stand-in for its judge. They need the sibling folder `straps-classifier`, or the folder that `STRAPS_CLASSIFIER` names, and are left out without it.

## Scripts

The files in `scripts/` make or check stored data. No suite and no flake check runs them. Run each from the repository root.

- `scripts/decimal.js` writes the cases of `tests/decimal.txt` to standard output, and `scripts/functions.js` writes those of `tests/functions.txt`. Both need Node.js. The arguments are a seed and a count; for `functions.js` the count applies to each function. These commands print the stored files:

  ```sh
  node scripts/decimal.js 1 1800
  node scripts/functions.js 1 40
  ```

  To verify, pipe each into `cmp - tests/decimal.txt` or `cmp - tests/functions.txt`; `cmp` prints nothing and exits 0. The `decimal` suite reads another file when `DECIMALS` or `FUNCTIONS` names it.

- `scripts/formulas.el` and `scripts/columns.el` need Emacs with Org. Each computes every case of `tests/formulas.jsonl` or `tests/columns.jsonl` in Org and compares the result with the `emacs` field stored in the case:

  ```sh
  emacs --batch -l scripts/formulas.el tests/formulas.jsonl
  emacs --batch -l scripts/columns.el tests/columns.jsonl
  ```

  Each prints the cases that differ and exits 1 if a case differs. The last line of `formulas.el` has the form `Org 9.8.7: 2965 formulas, 0 with another result than the stored one`; `columns.el` prints the same line with `views` in place of `formulas`. The one case of `tests/columns.jsonl` with `CLOCKSUM_T` holds clocks of 2026-12-27, so `columns.el` and `tests/columns.lua` both compute "today" as 2026-12-27. A second argument to `columns.el`, of any value, makes it print each case with a new `emacs` field in place of the comparison.

- `scripts/entities.lua` writes `lua/straps-org/entities.lua` from `unicode.xml` of https://github.com/w3c/xml-entities:

  ```sh
  nvim --headless -u NONE -l scripts/entities.lua unicode.xml lua/straps-org/entities.lua
  ```

  The header of the written file carries the date of the run. To verify, run the `inline` and `complete` suites, which read this table.

## Flake checks

`nix flake check path:. --no-write-lock-file` builds the plugin, evaluates the Nixvim module, and runs the suites that `tests/run.lua` lists, except `speed` and the suites that use a Straps checkout, `save` included. The check provides Neovim and none of the export programs. `.github/workflows/ci.yml` runs `nix flake check` on each push and pull request.

The `tests-nightly` check runs the same tests on the Neovim nightly that `flake.lock` pins, on every system except `x86_64-darwin`. A weekly CI run uses the newest nightly.

The `nixvim-module` check evaluates the module with a small set of options. It does not evaluate a complete Nixvim configuration.

## Documentation

Behavior changes go in `doc/straps-org.txt` in the same change. `tests/docs.lua` compares the help file with the code: options and defaults, actions, keys, views, export formats, tools, functions, events, highlight groups, the kinds for `TOOLS`, the words of `#+STARTUP` and the fields of capture templates. It also looks up each key and each option such as `agenda.span` that the text and `README.md` name, and gives the options in their examples to the check of `setup()`. It fails if a name is missing on one side, or if a default, a key or its text differs. It does not check the other sentences, so read them again.

Change `README.md` only when the change alters the description, the requirements, the install steps, the quick start, the feature list or a data disclosure.
