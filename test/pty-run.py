#!/usr/bin/env python3
"""Run a command on a pseudo-terminal and type keys at it.

  pty-run.py <keys> <command> [args...]

<keys> is typed once the command has had a moment to draw, one key at a time.
Escapes are spelled out: \\e is Esc, \\r is Enter. What the command printed is
written to stdout, and its exit status is this script's.
"""
import os, pty, select, sys, time

keys = sys.argv[1].replace("\\e", "\x1b").replace("\\r", "\r").encode()
pid, fd = pty.fork()
if pid == 0:
    os.environ["TERM"] = "xterm"
    os.environ["COLUMNS"] = "120"
    os.execvp(sys.argv[2], sys.argv[2:])

out = b""
def drain(wait):
    global out
    end = time.time() + wait
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if fd in r:
            try:
                data = os.read(fd, 4096)
            except OSError:
                return False
            if not data:
                return False
            out += data
    return True

alive = drain(0.6)
i = 0
while alive and i < len(keys):
    # An arrow key goes as one write, the way a terminal sends it
    step = 3 if keys[i:i+1] == b"\x1b" and keys[i+1:i+2] in (b"[", b"O") else 1
    os.write(fd, keys[i:i+step])
    i += step
    alive = drain(0.25)
# A command still waiting for input after the keys are used up is stopped, so
# that a test of it fails instead of never ending.
deadline = time.time() + 20
while alive and time.time() < deadline:
    alive = drain(0.3)
if alive:
    import signal
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    sys.stdout.buffer.write(out)
    sys.stderr.write("pty-run: the command was still waiting for input after the keys ran out\n")
    sys.exit(124)
_, status = os.waitpid(pid, 0)
sys.stdout.buffer.write(out)
sys.exit(os.waitstatus_to_exitcode(status) if hasattr(os, "waitstatus_to_exitcode") else status >> 8)
