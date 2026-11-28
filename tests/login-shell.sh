#!/usr/bin/env bash
# Exercise the normal installer entry point with isolated account records.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" STATE="$tmp/account" WRITES="$tmp/writes"
mkdir -p "$HOME" "$tmp/bin"
export DOTFILES_NO_PROMPT=1 DOTFILES_CHANGE_SHELL=1 DOTFILES_START_ZSH=0
export DOTFILES_INSTALL_PACKAGES=0 DOTFILES_INSTALL_ZSH_STACK=0 DOTFILES_INSTALL_TMUX_STACK=0
export DOTFILES_DEPLOY_ZSH=0 DOTFILES_DEPLOY_TMUX=0 DOTFILES_DEPLOY_GIT=0 DOTFILES_DEPLOY_NVIM=0
export DOTFILES_COPY_TEMPLATES=0 DOTFILES_USE_SYMLINKS=0 DOTFILES_INSTALL_TMUX_PLUGINS=0
export DOTFILES_INSTALL_NVIM_PLUGINS=0
zsh_path="$(type -P zsh)"
ln -s "$zsh_path" "$tmp/same-zsh"
cat > "$tmp/bin/getent" <<'SH'
#!/bin/sh
[ "$1" = passwd ] && [ "$2" = "$(id -un)" ] && [ -s "$STATE" ] || exit 1
printf '%s:x:1000:1000::/home/test:%s\n' "$2" "$(cat "$STATE")"
SH
cat > "$tmp/bin/chsh" <<'SH'
#!/bin/sh
[ "$1" = -s ] && [ "$3" = "$(id -un)" ] || exit 1
echo called >> "$WRITES"
case "$WRITE_MODE" in
    fail) exit 1 ;;
    noop) exit 0 ;;
    write) echo "$2" > "$STATE" ;;
esac
SH
printf '#!/bin/sh\necho Linux\n' > "$tmp/bin/uname"
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" WRITE_MODE=write
install() { bash "$root/bootstrap.sh" > "$tmp/output" 2>&1; }
expect_failure() {
    if install; then echo "unexpected installer success" >&2; exit 1; fi
    grep -q 'setup incomplete' "$tmp/output"
}
export SHELL="$zsh_path"
echo /bin/bash > "$STATE"
install
[[ "$(cat "$STATE")" == "$zsh_path" && "$(wc -l < "$WRITES")" -eq 1 ]]
export SHELL=/bin/bash
echo "$tmp/same-zsh" > "$STATE"
install
[[ "$(wc -l < "$WRITES")" -eq 1 ]]
grep -q 'Verified login shell:' "$tmp/output"
echo /bin/bash > "$STATE"
for WRITE_MODE in noop fail; do
    expect_failure
    grep -q 'chsh -s' "$tmp/output"
done
: > "$STATE"
expect_failure
[[ "$(wc -l < "$WRITES")" -eq 3 ]]
DOTFILES_CHANGE_SHELL=0 install
[[ "$(wc -l < "$WRITES")" -eq 3 ]]
# Even if the persistent change fails, a user who asked for an interactive
# session should get real zsh on the same terminal, then the installer fails.
cat > "$HOME/.zshrc" <<'ZSH'
[[ -o interactive && -t 0 ]] && print -r -- "$ZSH_VERSION" > "$HOME/entered-zsh"
exit 0
ZSH
echo /bin/bash > "$STATE"
DOTFILES_START_ZSH=1 python3 - "$root/bootstrap.sh" <<'PYTEST'
import os
from pathlib import Path
import pty
import subprocess
import sys

marker = Path.home() / "entered-zsh"
for mode in ("fail", "noop"):
    marker.unlink(missing_ok=True)
    master, slave = pty.openpty()
    try:
        result = subprocess.run(["bash", sys.argv[1]], stdin=slave, capture_output=True,
                                env=dict(os.environ, WRITE_MODE=mode), timeout=15)
    finally:
        os.close(slave)
        os.close(master)
    assert marker.exists() and marker.read_text().strip(), f"{mode}: zsh was skipped"
    assert result.returncode == 1 and b"setup incomplete" in result.stdout
PYTEST
echo "Login shell regression checks passed"
