#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "${work:?}"' EXIT
emacs=${EMACS:-$(nix build --no-link --print-out-paths nixpkgs#emacs-nox)/bin/emacs}
nvim --headless -u NONE -i NONE -l "$here/run_compare.lua" generate "$work"
STRAPS_ORG_COMPARE=$work "$emacs" -Q --batch -l "$here/run_blocks.el"
nvim --headless -u NONE -i NONE -l "$here/run_compare.lua" check "$work"
