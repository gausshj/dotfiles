#!/usr/bin/env bash
# Run only inside a disposable Ubuntu CI container with sshd and real zsh.
set -euo pipefail
[[ -e /.dockerenv && "$(id -u)" == 0 ]] || exit 2
tmp="$(mktemp -d)"
trap 'if [[ -s "$tmp/pid" ]]; then kill "$(cat "$tmp/pid")" || true; fi; rm -rf "$tmp"' EXIT
useradd -m -s /bin/bash shelltest
# A non-root account uses normal chsh/PAM, with an ephemeral password.
export TEST_PASSWORD
TEST_PASSWORD="$(head -c 30 /dev/urandom | base64)"
printf 'shelltest:%s\n' "$TEST_PASSWORD" | chpasswd
cp -R . ~shelltest/.dotfiles
chown -R shelltest:shelltest ~shelltest/.dotfiles
export DOTFILES_NO_PROMPT=1 DOTFILES_INSTALL_PACKAGES=0 DOTFILES_INSTALL_TMUX_STACK=0
export DOTFILES_DEPLOY_TMUX=0 DOTFILES_DEPLOY_GIT=0 DOTFILES_DEPLOY_NVIM=0
export DOTFILES_INSTALL_TMUX_PLUGINS=0 DOTFILES_INSTALL_NVIM_PLUGINS=0 DOTFILES_START_ZSH=0
export DOTFILES_USE_SYMLINKS=0
# Run the managed zsh install, including its normal framework readiness gate.
/usr/bin/python3 - <<'PY'
import os
import sys
import pexpect

child = pexpect.spawn("runuser", ["-u", "shelltest", "--", "env", "HOME=/home/shelltest",
                     "SHELL=/usr/bin/zsh", "bash", "/home/shelltest/.dotfiles/bootstrap.sh"],
                     encoding="utf-8", timeout=210)
child.logfile_read = sys.stdout
while child.expect([r"(?i)password:", pexpect.EOF]) == 0:
    child.sendline(os.environ["TEST_PASSWORD"])
child.close()
sys.exit(child.exitstatus if child.exitstatus is not None else 1)
PY
unset TEST_PASSWORD
[[ "$(getent passwd shelltest | cut -d: -f7)" -ef /usr/bin/zsh ]]
mkdir -p /run/sshd
ssh-keygen -q -t ed25519 -N '' -f "$tmp/host"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/client"
install -d -m 700 -o shelltest -g shelltest ~shelltest/.ssh
install -m 600 -o shelltest -g shelltest "$tmp/client.pub" ~shelltest/.ssh/authorized_keys
printf '[127.0.0.1]:2222 %s\n' "$(cat "$tmp/host.pub")" > "$tmp/known"
/usr/sbin/sshd -f /dev/null -h "$tmp/host" -o ListenAddress=127.0.0.1 -p 2222 \
    -o PidFile="$tmp/pid" -o PasswordAuthentication=no -o AllowUsers=shelltest
# No remote command or forced shell: sshd starts the account's login shell.
output="$(ssh -T -p 2222 -i "$tmp/client" -o IdentitiesOnly=yes -o BatchMode=yes \
    -o UserKnownHostsFile="$tmp/known" -o StrictHostKeyChecking=yes shelltest@127.0.0.1 \
    <<'LOGIN'
[[ -o login && -n "$ZSH_VERSION" ]] && print -r -- "fresh SSH login: zsh $ZSH_VERSION"
LOGIN
)"
grep -Fx "fresh SSH login: zsh $(zsh -fc 'print -r -- "$ZSH_VERSION"')" <<< "$output"
