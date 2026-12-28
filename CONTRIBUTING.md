# Contributing to straps-org

## Run the tests

The tests need Neovim 0.12 or newer. The suites `agents`, `checks`, `paths`, `plan`, `plan_random`, `run_blocks`, `sessions`, `setup`, `share`, `share_model`, `tools` and `tutorial_agents` also need a Straps checkout: they use the sibling folder `straps`, or the folder that `STRAPS` names. `save`, `save_random` and `save_sequence` use it if it is there, and pass without it. No suite needs a Neovim in which Straps is installed. No test sends a request.

1. Run one suite from the repository root. Each file in `tests/` that `tests/run.lua` lists is a suite:

   ```sh
   nvim --headless -u NONE -l tests/run.lua agenda
   ```

2. Run a part of a suite by words from the names of its tests:

   ```sh
   ONLY="repeats" nvim --headless -u NONE -l tests/run.lua agenda
   ```

3. Run all suites with `nvim --headless -u NONE -l tests/run.lua`. The last line reads `N passed, 0 failed`, and the command exits 0.

The export tests use pandoc, pdflatex, pdftotext and unzip, and leave out what is not installed. `speed`, one test of `plan` and some tests of `checks` measure times, so run them on an idle computer.

All suites pass on Neovim 0.12.6 and 0.13.0. Run a change that draws on the screen on both: they wrap lines with hidden text at different columns.

`tests/run.lua` sets private data, state, cache and config folders for the tests. Neovim makes an empty state folder before that. Set `HOME` and the `XDG_*_HOME` variables to a temporary folder to keep that out of yours.

## Flake checks

`nix flake check path:. --no-write-lock-file` builds the plugin, evaluates the Nixvim module, and runs the suites that need no Straps, no export programs and no timing. `.github/workflows/ci.yml` runs `nix flake check` on each push and pull request.

The `nixvim-module` check evaluates the module with a small set of options. It does not evaluate a complete Nixvim configuration.

## Documentation

Behavior changes go in `doc/straps-org.txt` in the same change. `tests/docs.lua` compares the help file with the code: options and defaults, actions, keys, views, export formats, tools, functions, events, highlight groups, the kinds for `TOOLS`, the words of `#+STARTUP` and the fields of capture templates. It also looks up each key and each option such as `agenda.span` that the text and `README.md` name, and gives the options in their examples to the check of `setup()`. It fails if a name is missing on one side, or if a default, a key or its text differs. It does not check the other sentences, so read them again.

Change `README.md` only when the change alters the description, the requirements, the install steps, the quick start, the feature list or a data disclosure.
