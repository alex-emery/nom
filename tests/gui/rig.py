"""An owned private headless sway compositor with real Wayland input."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import time


# The caller's display and bus variables, stripped from every private
# environment: a leaked desktop, sway socket, wayland socket or inherited
# bus would aim a child at a display it does not own.
CALLER_DISPLAY_AND_BUS = ("WAYLAND_DISPLAY", "WAYLAND_SOCKET", "SWAYSOCK",
                           "DISPLAY", "DBUS_STARTER_ADDRESS",
                           "DBUS_STARTER_BUS_TYPE", "AT_SPI_BUS_ADDRESS")
CALLER_SSH_AGENT = ("SSH_AUTH_SOCK", "SSH_AGENT_PID")
CALLER_AGENT_CONFIG_DIRS = ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "GEMINI_CLI_HOME",
                            "OPENCODE_CONFIG_DIR", "PI_CODING_AGENT_DIR")

FIXTURE_FONTCONFIG = str(Path(__file__).resolve().with_name("fonts.conf"))

SHADER_CACHE = "RIG_SHADER_CACHE"
SHADER_CACHE_BYTES = 64 * 1024 * 1024

GUARDIAN = Path(__file__).with_name("rig_guardian.py")


def caller_environment():
    env = {name: value for name, value in os.environ.items()
           if not name.startswith(("REX_", "NOM_"))}
    for name in CALLER_DISPLAY_AND_BUS + CALLER_SSH_AGENT + CALLER_AGENT_CONFIG_DIRS:
        env.pop(name, None)
    shader_cache = env.get(SHADER_CACHE)
    if shader_cache:
        env.update({"__GL_SHADER_DISK_CACHE_PATH": shader_cache,
                    "__GL_SHADER_DISK_CACHE_SIZE": str(SHADER_CACHE_BYTES),
                    "MESA_SHADER_CACHE_DIR": shader_cache,
                    "MESA_SHADER_CACHE_MAX_SIZE": "64M"})
    return env


def sway_config(resolution):
    """The config every rig-owned headless compositor runs: one output, at a
    refresh rate GDK reports for its monitor (sway gives a headless output
    none unless set), 50 Hz rather than GDK's own 1/60 s, so a pane's frame
    shows which it read; no borders and every window floating, so client
    windows keep their own size."""
    return (f"output HEADLESS-1 resolution {resolution}@50Hz scale 1\n"
            "seat seat0 fallback true\n"
            "xwayland disable\n"
            "default_border none\n"
            "floating_minimum_size 1 x 1\n"
            "floating_maximum_size -1 x -1\n"
            'for_window [app_id=".*"] floating enable\n')


def build_input_helper(helper, destination):
    sources = Path(__file__).resolve().parent
    for kind, suffix in (("client-header", "h"), ("private-code", "c")):
        subprocess.run(["wayland-scanner", kind,
                        str(sources / ("virtual-" + helper + ".xml")),
                        str(destination / ("virtual-" + helper + "." + suffix))],
                       check=True, timeout=15)
    flags = shlex.split(subprocess.check_output(
        ["pkg-config", "--cflags", "--libs", "wayland-client", "xkbcommon"],
        text=True, timeout=10))
    subprocess.run(["cc", "-O2", "-I" + str(destination),
                    str(sources / (helper + ".c")),
                    str(destination / ("virtual-" + helper + ".c")),
                    "-o", str(destination / helper), *flags], check=True, timeout=30)



class Rig:
    watched = ("sway", "keyboard", "pointer")

    def __init__(self, root, output):
        self.root, self.output = Path(root), Path(output)
        self.clock = time.monotonic
        self._owned = []
        self._guardian = None
        self.output_resolution = "1600x1000"
        self.root.mkdir(parents=True, exist_ok=True)
        # XDG_RUNTIME_DIR and its consumers reject a directory others can read.
        os.chmod(self.root, 0o700)
        # Leaked host overrides or a caller display/bus would aim this rig's
        # children at the user's desktop, or rex host.
        env = caller_environment()
        # GL-rendered sway: pixman advertises no dmabuf, and without it client
        # EGL only gets the output's 10-bit configs, which GTK's 8-bit config
        # search rejects. gles2 keeps clients rendering through llvmpipe.
        env.update(SHELL="/bin/sh", HOME=str(self.root), XDG_DATA_HOME=str(self.root / "data"),
                   XDG_CACHE_HOME=str(self.root / "cache"), XDG_CONFIG_HOME=str(self.root / "config"),
                   XDG_STATE_HOME=str(self.root / "state"), XDG_RUNTIME_DIR=str(self.root),
                   WLR_BACKENDS="headless", WLR_RENDERER="gles2",
                   WLR_HEADLESS_OUTPUTS="1", LIBSEAT_BACKEND="noop",
                   FONTCONFIG_FILE=FIXTURE_FONTCONFIG,
                   GDK_BACKEND="wayland")
        # Point children at this rig's own bus, so one started before the bus
        # exists fails to connect instead of reaching the caller's bus.
        env["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=" + str(self.root / "bus")
        self.env = env

    def _start_guardian(self):
        if self._guardian is None:
            # The guardian must outlive a SIGKILLed driver.
            self._guardian = subprocess.Popen(
                [sys.executable, "-I", str(GUARDIAN)],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                cwd="/", start_new_session=True,
                env={"PATH": os.environ.get("PATH", "")})
        return self._guardian

    def own_pid(self, pid):
        guardian = self._start_guardian()
        guardian.stdin.write(str(pid).encode() + b"\n")
        guardian.stdin.flush()
        reply = b""
        while b"\n" not in reply:
            chunk = os.read(guardian.stdout.fileno(), 1024)
            if not chunk:
                raise AssertionError("rig guardian exited while acknowledging pid " + str(pid))
            reply += chunk
        status = reply.strip().decode()
        if status != "ok":
            raise AssertionError(f"rig guardian refused pid {pid}: {status}")

    def own(self, proc):
        """Register one started process before anything can reap it."""
        self._owned.append(proc)
        self.own_pid(proc.pid)
        return proc

    def start(self, argv, name, *, pipes=False, env=None):
        with (self.output / (name + ".log")).open("wb") as log:
            proc = subprocess.Popen(argv, cwd=self.root, env=self.env if env is None else env,
                                    stdin=subprocess.PIPE if pipes else subprocess.DEVNULL,
                                    stdout=subprocess.PIPE if pipes else log, stderr=log,
                                    start_new_session=True)
        return self.own(proc)

    def wait(self, predicate, description, timeout=10):
        # The waited-for client gets `timeout` seconds of wall clock. Checking
        # may cost more than that on a busy machine: each grim() can take
        # seconds. So the wait fails only after two evaluations that began
        # past the deadline: a state the client reached in time is still
        # observed, and a client that never reaches it fails two checks
        # after its budget, not later.
        start = self.clock()
        deadline = start + timeout
        readiness_error = None
        late = 0
        while late < 2:
            late += self.clock() >= deadline
            try:
                result = predicate()
            except (FileNotFoundError, json.JSONDecodeError) as error:
                readiness_error = str(error)
                result = None
            if result:
                return result
            for name in self.watched:
                proc = getattr(self, name, None)
                if proc and proc.poll() is not None:
                    raise AssertionError(f"{name} exited ({proc.returncode}): see {self.output}")
            time.sleep(.02)
        raise AssertionError("timed out waiting for " + description +
                             (": " + readiness_error if readiness_error else "") +
                             f" ({self.clock() - start:.1f} s elapsed, budget {timeout} s)")

    def close(self):
        errors = []
        for proc in reversed(self._owned):
            try:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait()
                for stream in (proc.stdin, proc.stdout, proc.stderr):
                    if stream:
                        stream.close()
            except Exception as error:
                errors.append(str(error))
        guardian = self._guardian
        if guardian is not None:
            try:
                guardian.stdin.close()
                guardian.wait()
            except Exception as error:
                errors.append("rig guardian: " + str(error))
            finally:
                for stream in (guardian.stdin, guardian.stdout):
                    if stream:
                        stream.close()
        return {"errors": errors, "processes_reaped": all(p.poll() is not None
                                                        for p in self._owned)}
