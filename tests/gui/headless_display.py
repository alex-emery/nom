#!/usr/bin/env python3
"""Run one command on a private headless compositor, never the caller's.

The GTK test root maps real toplevels, so it may only run on a display the
tests own: this launcher starts a private sway on the headless backend
(the rig's machinery, guardian included), points the command at that
compositor alone, with a dead bus address and a private home and XDG
dirs under the same private root, and takes the compositor and its
runtime dir down on every path: a normal exit, a command that dies of a
signal (the launcher dies of it too, so the parent sees the signal), and
a stop signal to the launcher itself. The command resolves fonts through
the rig's fixture config, never the caller's own (the build step's
relative font root carries its own copy). The command's stdin, stdout and stderr are the launcher's own, so zig's
test protocol (`--listen=-`) passes through untouched; the launcher
itself never writes to stdout.

With --with-rex the launcher also starts two throwaway rex hosts
(tools/throwaway_rex.sh) under the same private root, owned by the same
guardian: it names the first's socket to the command in NOM_GUI_TEST_REX,
and the second's TCP address, for the first's host list, in
NOM_GUI_TEST_REX2. A rex that is missing or never answers fails the run.
It also makes a throwaway CA under the private root, which the command
trusts through SSL_CERT_FILE, and a localhost certificate the CA signed,
named in NOM_GUI_TEST_TLS_CERT and NOM_GUI_TEST_TLS_KEY, for a TLS front
(tls_proxy.py); NOM_GUI_TEST_HELPERS names this directory, where the
proxies are (tls_proxy.py, and cut_proxy.py, whose links a test cuts).

The command finds this directory's bin first on PATH, so the ssh and ssh-add
it or its children start are the stubs there, never the real ones, its
SSH_AUTH_SOCK is under the private root, never the caller's agent, and the
launcher runs nothing whose home or XDG dirs lead outside the run's own:
rex's ssh helper keeps what it learns of a host there. A rex that ssh started
is stopped too. The rex hosts find it first as well, so one holding an audio
block runs the stub pactl there, never the real one.

Usage: python3 -I -B headless_display.py [--with-rex] -- <command> [args...]
"""
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from rig import (FIXTURE_FONTCONFIG, Rig, build_input_helper, caller_environment,
                 sway_config)

# The marker the command's tests gate on: it names the private runtime dir
# the compositor's socket lives in, so no other display can pass for it.
MARKER = "NOM_GUI_TEST_HEADLESS"
POINTER = "NOM_GUI_TEST_POINTER"
KEYBOARD = "NOM_GUI_TEST_KEYBOARD"
REX = "NOM_GUI_TEST_REX"
REX2 = "NOM_GUI_TEST_REX2"
TLS_CERT = "NOM_GUI_TEST_TLS_CERT"
TLS_KEY = "NOM_GUI_TEST_TLS_KEY"
HELPERS = "NOM_GUI_TEST_HELPERS"
STUBS = Path(__file__).resolve().parent / "bin"
THROWAWAY_REX = Path(__file__).resolve().parents[2] / "tools" / "throwaway_rex.sh"
DEBUG = "HEADLESS_DISPLAY_DEBUG"

CALLER_HOME_DIRS = (("HOME", "home"), ("XDG_CONFIG_HOME", "config"),
                    ("XDG_CACHE_HOME", "cache"), ("XDG_STATE_HOME", "state"),
                    ("XDG_DATA_HOME", "data"))


class HeadlessDisplayError(RuntimeError):
    """The private headless display could not be provided."""


def stop_from_signal(signum, frame):
    sys.exit(128 + signum)


def command_environment(root, wayland_display, swaysock, pointer, keyboard):
    """The caller's environment, aimed at the private compositor alone.

    The run step's relative home and XDG dirs (the private font root) and
    the launcher's own working directory reach the command unchanged; an
    absolute or unset HOME or XDG dir becomes a private directory under
    the root, the caller's display and override variables do not reach
    it (the compositor's own IPC socket and the pointer helper's path
    stand in for the caller's), the session bus is always a dead address under the private root,
    and GSettings keeps its values in memory, so a direct run reads and
    writes none of the caller's files or settings.
    """
    env = caller_environment()
    home = env.get("HOME")
    build_step_font_root = (bool(home) and not os.path.isabs(home)
                            and env.get("FONTCONFIG_FILE", "").startswith("~/"))
    for name, leaf in CALLER_HOME_DIRS:
        value = env.get(name)
        if not value or os.path.isabs(value):
            private = root / leaf
            private.mkdir(exist_ok=True)
            env[name] = str(private)
    if not build_step_font_root:
        env["FONTCONFIG_FILE"] = FIXTURE_FONTCONFIG
    env.update(XDG_RUNTIME_DIR=str(root), WAYLAND_DISPLAY=wayland_display,
               GDK_BACKEND="wayland", SWAYSOCK=str(swaysock))
    env[POINTER] = str(pointer)
    env[KEYBOARD] = str(keyboard)
    env["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=" + str(root / "bus")
    env["GSETTINGS_BACKEND"] = "memory"
    env["SSH_AUTH_SOCK"] = str(root / "agent.sock")
    env["LC_ALL"] = "C.UTF-8"
    env["TZ"] = "UTC"
    env[MARKER] = str(root)
    env["PATH"] = f"{STUBS}{os.pathsep}{env.get('PATH', os.defpath)}"
    for program in ("ssh", "ssh-add"):
        found = shutil.which(program, path=env["PATH"])
        if found != str(STUBS / program):
            raise HeadlessDisplayError(f"the command would run {found}, not the stub {program} in {STUBS}")
    own = [root.resolve()] + ([Path.cwd()] if build_step_font_root else [])
    for name in ("XDG_RUNTIME_DIR", *(name for name, _ in CALLER_HOME_DIRS)):
        if not any(Path(env[name]).resolve().is_relative_to(held) for held in own):
            raise HeadlessDisplayError(f"the command's {name} is outside the private run")
    return env


DEFAULT_NODE = None
RENDER_NODE = "WLR_RENDER_DRM_DEVICE"


def render_nodes():
    return sorted(str(p) for p in Path("/dev/dri").glob("renderD*"))


def node_choices(nodes):
    """The render nodes to try, in order: the caller's own if it names one,
    else wlroots' default first (a machine with one GPU never gets
    anything else), then each render node by name. A box with several
    GPUs can have a default whose EGL fails (the NVIDIA node, say) while
    another node renders."""
    if os.environ.get(RENDER_NODE):
        return [os.environ[RENDER_NODE]]
    return [DEFAULT_NODE] + list(nodes)


def bring_up(root, output, node):
    display_rig = Rig(root, output)
    if node:
        display_rig.env[RENDER_NODE] = node
    try:
        config = root / "sway.conf"
        config.write_text(sway_config(display_rig.output_resolution))
        display_rig.sway = display_rig.start(["sway", "-c", str(config)], "sway")
        display_rig.wait(lambda: [p for p in root.glob("wayland-*") if p.is_socket()]
                         and [p for p in root.glob("sway-ipc.*.sock") if p.is_socket()],
                         "private compositor")
    except AssertionError as error:
        display_rig.close()
        for leftover in (*root.glob("wayland-*"), *root.glob("sway-ipc.*.sock")):
            leftover.unlink(missing_ok=True)
        raise HeadlessDisplayError(f"{error}\n{sway_log_tail(output)}") from error
    except BaseException:
        display_rig.close()
        raise
    return display_rig


def start_compositor(root, output, nodes=None):
    if not shutil.which("sway"):
        raise HeadlessDisplayError(
            "sway is not on PATH; the headless display needs it, and there "
            "is no fallback to the caller's display")
    failures = []
    for node in node_choices(render_nodes() if nodes is None else nodes):
        try:
            display_rig = bring_up(root, output, node)
        except HeadlessDisplayError as error:
            failures.append(f"render node {node or 'wlroots default'}: {error}")
            continue
        try:
            build_input_helper("pointer", root)
            build_input_helper("keyboard", root)
        except BaseException:
            display_rig.close()
            raise
        return (display_rig, next(p.name for p in root.glob("wayland-*") if p.is_socket()),
                next(p for p in root.glob("sway-ipc.*.sock") if p.is_socket()),
                root / "pointer", root / "keyboard", node)
    raise HeadlessDisplayError("no render node brought the private compositor up; "
                               "tried " + str(len(failures)) + ":\n" + "\n".join(failures))


def sway_log_tail(output, lines=12):
    try:
        log = (output / "sway.log").read_text(errors="replace").splitlines()
    except OSError:
        return "no sway log was written"
    return "sway log tail:\n" + "\n".join(log[-lines:])


def rex_environment(root, name="rex", tcp_port=None):
    env = caller_environment()
    env["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=" + str(root / "bus")
    env["NOM_REX_ROOT"] = str(root / name)
    env["PATH"] = f"{STUBS}{os.pathsep}{env.get('PATH', os.defpath)}"
    if tcp_port is not None:
        env.update(NOM_REX_TCP="1", NOM_REX_TCP_PORT=str(tcp_port))
    return env


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def start_rex(display_rig, root, name="rex", tcp_port=None):
    if not shutil.which("rex"):
        raise HeadlessDisplayError("rex is not on PATH; --with-rex needs it")
    env = rex_environment(root, name, tcp_port)
    proc = display_rig.start(["sh", str(THROWAWAY_REX), "run"], name, env=env)
    try:
        subprocess.run(["sh", str(THROWAWAY_REX), "wait"], env=env, check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30)
        if tcp_port is not None:
            return f"127.0.0.1:{tcp_port}", env, proc
        return subprocess.run(["sh", str(THROWAWAY_REX), "sock"], env=env, check=True,
                              capture_output=True, text=True).stdout.strip(), env, proc
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        raise HeadlessDisplayError(f"the throwaway rex never answered: {error}") from error


def make_test_ca(root):
    if not shutil.which("openssl"):
        raise HeadlessDisplayError("openssl is not on PATH; --with-rex needs it for the test CA")
    tls = root / "tls"
    tls.mkdir()
    ext = tls / "server.ext"
    ext.write_text("subjectAltName=DNS:localhost\nbasicConstraints=CA:FALSE\n"
                   "keyUsage=digitalSignature\nextendedKeyUsage=serverAuth\n")
    ec = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes"]
    steps = [
        ["req", "-x509", *ec, "-keyout", tls / "ca.key", "-out", tls / "ca.pem", "-days", "2",
         "-subj", "/CN=nom test CA", "-addext", "basicConstraints=critical,CA:TRUE",
         "-addext", "keyUsage=critical,keyCertSign"],
        ["req", *ec, "-keyout", tls / "server.key", "-out", tls / "server.csr", "-subj", "/CN=localhost"],
        ["x509", "-req", "-in", tls / "server.csr", "-CA", tls / "ca.pem", "-CAkey", tls / "ca.key",
         "-CAcreateserial", "-out", tls / "server.pem", "-days", "2", "-extfile", ext],
    ]
    try:
        for step in steps:
            subprocess.run(["openssl", *map(str, step)], check=True, capture_output=True, timeout=30)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        raise HeadlessDisplayError(f"the test CA wasn't made: {error}") from error
    return tls / "ca.pem", tls / "server.pem", tls / "server.key"


def stop_rex(env):
    """Asks the throwaway rex to stop, so its terminals end with it; the
    rig's close takes down whatever is left."""
    subprocess.run(["sh", str(THROWAWAY_REX), "stop"], env=env, check=False,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10)


def exit_on_stop_signals():
    for signum in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, stop_from_signal)


class PrivateDisplay:
    def __init__(self, root, output):
        self.root = root
        self.rig, wayland_display, swaysock, pointer, keyboard, node = start_compositor(root, output)
        if os.environ.get(DEBUG):
            print(f"headless display: runtime dir {root}, wayland socket "
                  f"{root / wayland_display}, sway pid {self.rig.sway.pid}, "
                  f"render node {node or 'wlroots default'}",
                  file=sys.stderr)
        self.hosts = {}
        self.rex_envs = {}
        try:
            self.env = command_environment(root, wayland_display, swaysock, pointer, keyboard)
        except BaseException:
            self.rig.close()
            raise

    def start_rex(self, name, tcp_port=None):
        address, self.rex_envs[name], self.hosts[name] = start_rex(self.rig, self.root, name, tcp_port)
        return address

    def __enter__(self):
        return self

    def __exit__(self, kind, error, trace):
        try:
            for rex_env in self.rex_envs.values():
                stop_rex(rex_env)
            for sock in self.root.glob("**/run/rex.sock"):
                if sock.parents[1] not in [self.root / name for name in self.hosts]:
                    stop_rex(rex_environment(self.root, sock.parents[1]))
        finally:
            cleanup = self.rig.close()
        if kind is None and (cleanup["errors"] or not cleanup["processes_reaped"]):
            raise HeadlessDisplayError(f"cleanup left processes behind: {cleanup}")


def run(command, with_rex=False):
    # The build runner stops a run with SIGTERM (a test timeout, a
    # cancelled build), and Python runs no finally block on a plain signal
    # death: the stop signals become exits here, so the private display and
    # its runtime dir come down on every path.
    exit_on_stop_signals()
    with tempfile.TemporaryDirectory(prefix="nom-headless-display-") as temporary:
        output = Path(temporary) / "output"
        output.mkdir()
        death_signal = None
        with PrivateDisplay(Path(temporary) / "rig", output) as display:
            env = display.env
            if with_rex:
                env[REX] = display.start_rex("rex")
                env[REX2] = display.start_rex("rex2", free_port())
                ca, cert, key = make_test_ca(display.root)
                env.update(SSL_CERT_FILE=str(ca), **{TLS_CERT: str(cert), TLS_KEY: str(key),
                                                     HELPERS: str(Path(__file__).resolve().parent)})
            # The command is guardian-owned with the compositor, so a killed
            # launcher takes it down with the display it runs on.
            try:
                proc = display.rig.own(subprocess.Popen(command, env=env))
            except OSError as error:
                raise HeadlessDisplayError(f"cannot start the command: {error}") from error
            status = proc.wait()
            if status < 0:
                print(f"headless display: the command died from signal {-status}",
                      file=sys.stderr)
                death_signal = -status
    # The private dir is down; a command that died of a signal now kills
    # the launcher with it, so the parent sees the signal itself, not an
    # exit code standing in for it. The launcher's own stop-signal handler
    # is out of the way by then.
    if death_signal is not None:
        signal.signal(death_signal, signal.SIG_DFL)
        os.kill(os.getpid(), death_signal)
    return status


def main(argv):
    with_rex = bool(argv) and argv[0] == "--with-rex"
    if with_rex:
        argv = argv[1:]
    if not argv or argv[0] != "--" or len(argv) < 2:
        print("usage: headless_display.py [--with-rex] -- <command> [args...]", file=sys.stderr)
        return 2
    try:
        return run(argv[1:], with_rex)
    except HeadlessDisplayError as error:
        print(f"headless display: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
