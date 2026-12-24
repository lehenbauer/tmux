#!/bin/sh
# Exercise changes that PTY byte counts and final geometry alone miss.
set -eu
export TEST_TMUX=${TEST_TMUX:-../tmux}
python3 - <<'PY'
import json, os, subprocess, tempfile, time
from pathlib import Path

binary = str(Path(os.environ["TEST_TMUX"]).resolve())
with tempfile.TemporaryDirectory(dir="/tmp") as root:
    def tm(*args):
        return subprocess.check_output([binary, "-f", "/dev/null", "-S", root+"/sock", *args],
            env=dict(HOME=root, PATH="/bin:/usr/bin", SHELL="/bin/sh", TERM="xterm"), timeout=5)

    def revision(pane):
        rev, status = tm("display", "-pt", pane,
            "#{whisp_pane_screen_revision} #{whisp_pane_status_json}").split(b" ", 1)
        assert int(rev) == json.loads(status)["screen_revision"] > 0
        return int(rev)

    def frame():
        return tuple(tm("capturep", "-pt", a, *flags) for flags in (["-e"], ["-eN"], ["-J"]))

    def changed(*args):
        old = revision(a)
        tm(*args)
        assert revision(a) > old, args[0]

    def write(pane, data):
        # The pane command reads exactly one payload per FIFO open.
        marker = str(time.monotonic_ns())
        with open(root+"/"+pane, "wb") as f:
            f.write(data + b"\033]2;" + marker.encode() + b"\007")
        for _ in range(200):
            if tm("display", "-pt", pane, "#{pane_title}").strip() == marker.encode():
                return
            time.sleep(.01)
        raise AssertionError("PTY did not drain")

    def write_exact(data):
        # No title marker here. It would make this a mixed write.
        count = lambda: int(tm("display", "-pt", a, "#{pane_output_bytes}"))
        end = count() + len(data)
        with open(root+"/"+a, "wb") as f:
            f.write(data)
        for _ in range(200):
            if count() >= end:
                return
            time.sleep(.01)
        raise AssertionError("mode write did not drain")

    def reader(pane):
        os.mkfifo(root+"/"+pane)
        return "while :; do cat "+root+"/"+pane+"; done"

    a, b = "%0", "%1"
    tm("new", "-ds", "lab", "-x40", "-y8", reader(a))
    try:
        assert int(tm("display", "-p", "#{whisp_tmux_protocol_version}")) >= 10
        tm("neww", "-d", reader(b))
        modes = b"\033[?2004h\033[>4;2m"
        write(a, b"hello\033[?2004l")
        assert tm("display", "-pt", a, "#{bracket_paste_flag}").strip() == b"0"
        old, before = revision(a), frame()
        for _ in range(3):
            write_exact(modes)
            assert revision(a) == old and frame() == before
        assert tm("display", "-pt", a, "#{bracket_paste_flag}").strip() == b"1"
        # No exemption for siblings containing text, incomplete control
        # sequences, or a partial UTF-8 character at the previous boundary.
        for prefix, data in ((b"", modes + b"x"), (b"", b"y" + modes),
                             (b"\033[", modes), (b"\xc3", modes)):
            if prefix:
                write_exact(prefix)
            old = revision(a)
            write_exact(data)
            assert revision(a) > old
        write_exact(b"z")  # Flush any partial UTF-8 before testing copy mode.
        tm("copy-mode", "-t", a)
        old = revision(a)
        write_exact(modes)
        assert revision(a) == old
        tm("send-keys", "-t", a, "-X", "cancel")
        other = revision(b)
        for data in (b"x"*100, b"\r\033[31mRED", b"\nrow"*40, b"\033[?1049hfull",
                     b"\033[?1049l", b"\033c", b"\033[2Jidle\033[H"):
            old = revision(a)
            write(a, data)
            assert revision(a) > old
        assert revision(b) == other
        old, before = revision(a), frame()
        assert frame() == before and revision(a) == old
        changed("whisp-reset-pane", "-t", a)
        assert frame() != before
        write(a, b"long text "*100)
        changed("resizew", "-t", a, "-x28")
        changed("resizew", "-t", a, "-x40")
        changed("resizep", "-Tt", a)
        changed("clearhist", "-t", a)
        tm("copy-mode", "-t", a)
        old = revision(a)
        write(a, b"while in copy mode")
        assert revision(a) > old
        tm("send-keys", "-t", a, "-X", "cancel")
        write(a, b"\033]8;;https://example.org/a\007link\033]8;;\007")
        before, old = frame(), revision(a)
        assert b"example.org" in before[0]
        write(b, b"\033]8;;https://example.org/b\007\033]8;;\007"*5001)
        assert b"example.org" not in frame()[0] and revision(a) > old
        changed("clearhist", "-Ht", a)
        changed("respawn-pane", "-kt", a, "sleep 20")
        print("PASS revision and status, write, resize, reset, history, copy, eviction and respawn")
    finally:
        tm("kill-server")
PY
