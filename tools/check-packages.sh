#!/bin/bash
# Verify that every package named in arch-install.sh exists in the Arch repos.
# Meant to run inside an archlinux container (see .github/workflows).
set -euo pipefail

script=${1:-arch-install.sh}

# Join backslash continuations, keep pacman/pacstrap install lines, then drop
# the command itself, options, paths, shell variables and quoting.
mapfile -t pkgs < <(
    sed -e ':a' -e '/\\$/N; s/\\\n//; ta' "$script" \
        | grep -E '(pacman -S |pacstrap )' \
        | grep -vE '^\s*#' \
        | sed -E 's/.*(pacman -S|pacstrap)//' \
        | tr -s ' ' '\n' \
        | grep -vE '^$|^-|^/|[$"{}()]|^\|\||^&&|^;' \
        | sort -u
)

echo "Checking ${#pkgs[@]} packages..."
# Enable multilib so lib32-* packages resolve
sed -i '/^#\[multilib\]/{s/^#//;n;s/^#//}' /etc/pacman.conf
pacman -Sy --noconfirm >/dev/null

missing=0
for p in "${pkgs[@]}"; do
    if ! pacman -Sp --print-format '%n' "$p" >/dev/null 2>&1; then
        echo "MISSING: $p"
        missing=1
    fi
done
((missing)) && exit 1
echo "All packages found."
