"""Run as a fresh, dedicated user in CI with the two pinned plugin checkouts."""
import os
import pty
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

repo = Path(__file__).resolve().parents[1]
home = Path.home()
plugins = home / ".tmux/plugins"
plugins.mkdir(parents=True, exist_ok=False)
(home / ".tmux.conf").symlink_to(repo / "tmux/.tmux.conf")
(home / ".config/tmux").mkdir(parents=True)
(home / ".config/tmux/scripts").symlink_to(repo / "tmux/.config/tmux/scripts")
override = home / ".tmux.local.conf"
hook = f"#({plugins}/tmux-continuum/scripts/continuum_save.sh)"


def tmux(server, *args):
    return subprocess.check_output(["tmux", "-L", server, *args], text=True, timeout=15).strip()


def start(server):
    tmux(server, "-f", str(home / ".tmux.conf"), "new-session", "-d", "-s", "test")
    # A startup config can finish after new-session returns.
    for _ in range(100):
        if tmux(server, "show", "-gqv", "@fixture-ready") == "yes":
            return
        time.sleep(.1)
    raise RuntimeError(f"{server}: configuration did not finish")


def local_config(text):
    override.write_text(text + '\nset -g @fixture-ready yes\n')


def check_toggle(server, expected):
    leader, follower = pty.openpty()
    proc = subprocess.Popen(["tmux", "-L", server, "attach", "-t", "test"],
                            stdin=follower, stdout=follower, stderr=follower,
                            env=dict(os.environ, TERM="xterm-256color"))
    os.close(follower)
    try:
        for _ in range(100):
            if tmux(server, "list-clients"):
                break
            time.sleep(.05)
        assert tmux(server, "list-clients"), "test client did not attach"
        for mode in ("off", "on"):
            tmux(server, "run-shell", f"bash ~/.config/tmux/scripts/status_toggle.sh {mode}")
            right = tmux(server, "show", "-qv", "-t", "test", "status-right")
            assert right.count(hook) == expected, (server, mode, right)
            assert ("status_info.sh" in right) == (mode == "on"), (mode, right)
    finally:
        tmux(server, "detach-client", "-s", "test")
        os.close(leader)
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def check_global(server, count):
    right = tmux(server, "show", "-gqv", "status-right")
    assert right.count(hook) == count, (server, right)


with tempfile.TemporaryDirectory() as sockets:
    os.environ["TMUX_TMPDIR"] = sockets
    try:
        local_config('set -g status-right ""')
        start("missing")
        check_global("missing", 0)
        check_toggle("missing", 0)
        tmux("missing", "kill-server")

        for src in sys.argv[1:]:
            path = Path(src).resolve()
            shutil.copytree(path, plugins / path.name)
        local_config("")
        start("primary")
        check_global("primary", 1)
        assert tmux("primary", "show", "-gqv", "@continuum-save-last-timestamp").isdigit()
        for replacement in ('""', '"custom"'):
            local_config(f"set -g status-right {replacement}")
            tmux("primary", "source-file", str(home / ".tmux.conf"))
            check_global("primary", 1)
            check_toggle("primary", 1)

        # A new server must let continuum decide for itself.
        start("secondary")
        check_global("secondary", 0)
        assert not tmux("secondary", "show", "-sqv", "@dotfiles_continuum_hook")
        check_toggle("secondary", 0)
        tmux("secondary", "kill-server")

        local_config("set -g @continuum-save-interval 0")
        tmux("primary", "source-file", str(home / ".tmux.conf"))
        check_global("primary", 0)
        check_toggle("primary", 0)
        print("Missing plugin, primary and secondary startup, legacy overrides, reload, off/on, disabled: passed")
    finally:
        for name in ("missing", "secondary", "primary"):
            subprocess.run(["tmux", "-L", name, "kill-server"], stderr=subprocess.DEVNULL)
