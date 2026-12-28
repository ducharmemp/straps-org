#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
count=${1:-3000}
seed=${2:-$RANDOM}
work=$(mktemp -d)
trap 'rm -rf -- "${work:?}"' EXIT
emacs=${EMACS:-$(nix build --no-link --print-out-paths nixpkgs#emacs-nox)/bin/emacs}
echo "seed $seed"
nvim --headless -u NONE -l "$here/compare.lua" generate "$work" "$count" "$seed"
nvim --headless -u NONE -l "$here/inline_compare.lua" generate "$work/text.inline" "$count" "$seed"
STRAPS_ORG_COMPARE=$work "$emacs" -Q --batch -l "$here/emacs.el"
STRAPS_ORG_COMPARE=$work "$emacs" -Q --batch -l "$here/inline.el"
nvim --headless -u NONE -l "$here/compare.lua" check "$work" 5
echo
nvim --headless -u NONE -l "$here/inline_compare.lua" check "$work/text.inline" 5
echo
