#!/usr/bin/env python3
"""Hold one rig's process pidfds and kill them once the rig driver is gone.

The driver keeps this process's stdin open for its whole lifetime. EOF on that
pipe means the driver died or finished, so the incarnations recorded here must
not outlive the test that started them.
"""
import os
import select
import signal
import sys


def acknowledge(message):
    try:
        sys.stdout.write(message + "\n")
        sys.stdout.flush()
    except BrokenPipeError:
        pass  # A dead driver is handled by the stdin EOF below.


def main():
    # The driver may die from a harness-wide signal; this
    # process must reach the EOF path instead of dying with it.
    for name in ("SIGHUP", "SIGINT", "SIGPIPE", "SIGTERM"):
        signal.signal(getattr(signal, name), signal.SIG_IGN)
    owned = []
    while True:
        line = sys.stdin.readline()
        if not line:
            break
        try:
            pid = int(line.strip())
            fd = os.pidfd_open(pid)
        except (ValueError, OSError) as error:
            acknowledge("err " + str(error))
            continue
        try:
            leads_group = os.getpgid(pid) == pid
        except OSError:
            leads_group = False
        owned.append((pid, fd, leads_group))
        acknowledge("ok")
    for pid, fd, leads_group in owned:
        if not select.select([fd], [], [], 0)[0]:
            try:
                if leads_group:
                    # Group members such as swaybg follow their leader down.
                    os.killpg(pid, signal.SIGKILL)
                else:
                    signal.pidfd_send_signal(fd, signal.SIGKILL)
            except OSError:
                pass
        os.close(fd)
    return 0


if __name__ == "__main__":
    sys.exit(main())
