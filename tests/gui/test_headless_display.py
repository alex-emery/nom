"""The launcher's choice of render node, on a stand-in sway that comes up
only on the node it likes, and its throwaway rex, on a stand-in rex. Run: python3 -I -B -m unittest discover -s tests/gui -p 'test_*.py'"""
import contextlib
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import headless_display as hd
from rig import SHADER_CACHE

FAKE_SWAY = """#!/usr/bin/env python3
import os, socket, sys, time
if os.environ.get("WLR_RENDER_DRM_DEVICE", "") != os.environ["GOOD"]:
    print("[ERROR] [render/egl.c] eglCreateContext failed on " + str(os.environ.get("WLR_RENDER_DRM_DEVICE")), file=sys.stderr)
    sys.exit(1)
run = os.environ["XDG_RUNTIME_DIR"]
keep = [socket.socket(socket.AF_UNIX) for _ in range(2)]
keep[0].bind(run + "/wayland-1")
keep[1].bind(run + "/sway-ipc.1.2.sock")
time.sleep(30)
"""

FAKE_REX = """#!/usr/bin/env python3
import os, socket, sys, time
args = sys.argv[1:]
if args[:2] == ["server", "run"]:
    keep = socket.socket(socket.AF_UNIX)
    listen = args[args.index("--listen") + 1][len("unix://"):]
    if os.path.exists(listen):
        os.unlink(listen)
    keep.bind(listen)
    time.sleep(30)
sock = args[args.index("-S") + 1][len("unix://"):]
if "stop" in args:
    with open(os.environ["STOPPED"], "a") as stopped:
        stopped.write(os.environ.get("NOM_REX_TCP_PORT", "-") + "\\n")
sys.exit(0 if os.path.exists(sock) else 1)
"""


def fake_bin(tmp, **programs):
    bin_dir = tmp / "bin"
    bin_dir.mkdir()
    for name, text in programs.items():
        (bin_dir / name).write_text(text)
        (bin_dir / name).chmod(0o755)
    return bin_dir


class RenderNodeChoice(unittest.TestCase):
    def run_launcher(self, nodes, good, env=None):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            bin_dir = fake_bin(tmp, sway=FAKE_SWAY)
            output = tmp / "output"
            output.mkdir()
            environ = {"PATH": f"{bin_dir}:{os.environ['PATH']}", "GOOD": good,
                       **(env or {})}
            with mock.patch.dict(os.environ, environ):
                if env is None:
                    os.environ.pop(hd.RENDER_NODE, None)
                try:
                    result = hd.start_compositor(tmp / "rig", output, nodes)
                except hd.HeadlessDisplayError as error:
                    return error
                result[0].close()
                return result

    def test_default_node_that_works_is_kept(self):
        result = self.run_launcher(["/dev/dri/renderD128"], good="")
        self.assertIsNone(result[-1])

    def test_a_working_node_is_found_after_the_default_fails(self):
        result = self.run_launcher(["/dev/dri/renderD128", "/dev/dri/renderD129"],
                                   good="/dev/dri/renderD129")
        self.assertEqual(result[-1], "/dev/dri/renderD129")

    def test_no_working_node_names_each_one_tried(self):
        error = self.run_launcher(["/dev/dri/renderD128", "/dev/dri/renderD129"], good="none")
        self.assertIsInstance(error, hd.HeadlessDisplayError)
        for name in ("wlroots default", "renderD128", "renderD129", "eglCreateContext"):
            self.assertIn(name, str(error))

    def test_a_caller_named_node_is_the_only_one_tried(self):
        error = self.run_launcher(["/dev/dri/renderD129"], good="/dev/dri/renderD129",
                                  env={hd.RENDER_NODE: "/dev/dri/renderD128"})
        self.assertIsInstance(error, hd.HeadlessDisplayError)
        self.assertIn("renderD128", str(error))
        self.assertNotIn("renderD129:", str(error))



class ShaderCache(unittest.TestCase):
    def environment(self, **given):
        with mock.patch.dict(os.environ, given):
            if not given:
                os.environ.pop(SHADER_CACHE, None)
            return hd.caller_environment()

    def test_a_named_cache_is_the_one_both_drivers_write_to(self):
        env = self.environment(**{SHADER_CACHE: "/cache/shaders"})
        self.assertEqual(env["__GL_SHADER_DISK_CACHE_PATH"], "/cache/shaders")
        self.assertEqual(env["MESA_SHADER_CACHE_DIR"], "/cache/shaders")

    def test_a_named_cache_is_capped(self):
        env = self.environment(**{SHADER_CACHE: "/cache/shaders"})
        self.assertEqual(env["__GL_SHADER_DISK_CACHE_SIZE"], str(64 * 1024 * 1024))
        self.assertEqual(env["MESA_SHADER_CACHE_MAX_SIZE"], "64M")

    def test_no_named_cache_leaves_the_drivers_on_the_private_one(self):
        env = self.environment()
        for name in ("__GL_SHADER_DISK_CACHE_PATH", "MESA_SHADER_CACHE_DIR"):
            self.assertNotIn(name, env)


class WithRex(unittest.TestCase):
    @contextlib.contextmanager
    def fakes(self, tmp, **programs):
        bin_dir = fake_bin(tmp, sway=FAKE_SWAY, **programs)
        environ = {"PATH": f"{bin_dir}:{os.environ['PATH']}", "GOOD": "",
                   "STOPPED": str(tmp / "stopped")}
        with mock.patch.dict(os.environ, environ):
            os.environ.pop(hd.RENDER_NODE, None)
            yield

    def run_with_rex(self, tmp, **programs):
        seen = tmp / "seen"
        with self.fakes(tmp, **programs):
            status = hd.run(["sh", "-c", f'printf "%s\\n" "$NOM_GUI_TEST_REX" "$NOM_GUI_TEST_REX2" > {seen}'], with_rex=True)
        return status, seen

    def test_the_command_is_told_the_throwaway_rex_hosts_which_stop_after_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            status, seen = self.run_with_rex(tmp, rex=FAKE_REX)
            self.assertEqual(status, 0)
            first, second = seen.read_text().splitlines()
            self.assertRegex(first, r"^unix:///.*/rig/rex/run/rex\.sock$")
            self.assertRegex(second, r"^127\.0\.0\.1:\d+$")
            self.assertEqual((tmp / "stopped").read_text().splitlines(), ["-", second.split(":")[1]])

    def test_a_host_started_again_on_a_held_display_stops_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            output = tmp / "output"
            output.mkdir()
            port = hd.free_port()
            with self.fakes(tmp, rex=FAKE_REX), hd.PrivateDisplay(tmp / "held", output) as display:
                self.assertEqual(display.env[hd.MARKER], str(tmp / "held"))
                first = display.start_rex("b", port)
                display.hosts["b"].kill()
                display.hosts["b"].wait()
                self.assertEqual(display.start_rex("b", port), first)
            self.assertEqual((tmp / "stopped").read_text().splitlines(), [str(port)])

    def test_a_rex_the_command_started_is_stopped_with_the_display(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            output = tmp / "output"
            output.mkdir()
            with self.fakes(tmp, rex=FAKE_REX), hd.PrivateDisplay(tmp / "held", output):
                for root in ("idle", "rex/run/idle"):
                    (tmp / "held" / root / "run").mkdir(parents=True)
                    (tmp / "held" / root / "run" / "rex.sock").touch()
            self.assertEqual((tmp / "stopped").read_text().splitlines(), ["-", "-"])

    def test_the_command_finds_the_stub_ssh_tools_and_no_other_nor_the_callers_agent(self):
        agent_dirs = ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "GEMINI_CLI_HOME",
                      "OPENCODE_CONFIG_DIR", "PI_CODING_AGENT_DIR")
        caller_agent = {"SSH_AUTH_SOCK": "/nom-test/caller.sock", "SSH_AGENT_PID": "1",
                        **{name: "/nom-test/caller-agent" for name in agent_dirs}}
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            with self.fakes(tmp, **{"ssh": "#!/bin/sh\n", "ssh-add": "#!/bin/sh\n"}), \
                    mock.patch.dict(os.environ, caller_agent):
                env = hd.command_environment(tmp, "wayland-1", tmp / "sway", "pointer", "keyboard")
                for program in ("ssh", "ssh-add"):
                    self.assertEqual(hd.shutil.which(program, path=env["PATH"]), str(hd.STUBS / program))
                for host in (env, hd.rex_environment(tmp)):
                    self.assertEqual(hd.shutil.which("pactl", path=host["PATH"]), str(hd.STUBS / "pactl"))
                self.assertEqual(env["SSH_AUTH_SOCK"], str(tmp / "agent.sock"))
                self.assertFalse("SSH_AGENT_PID" in env, "the caller's agent pid reached the command")
                self.assertFalse("SSH_AUTH_SOCK" in hd.rex_environment(tmp), "the caller's agent reached rex")
                for name in agent_dirs:
                    self.assertFalse(name in env, name + " of the caller's reached the command")
                    self.assertFalse(name in hd.rex_environment(tmp), name + " of the caller's reached rex")
                with mock.patch.object(hd, "STUBS", tmp / "none"), \
                        self.assertRaisesRegex(hd.HeadlessDisplayError, "not the stub ssh "):
                    hd.command_environment(tmp, "wayland-1", tmp / "sway", "pointer", "keyboard")
                ssh_only = tmp / "ssh-only"
                ssh_only.mkdir()
                (ssh_only / "ssh").symlink_to(hd.STUBS / "ssh")
                with mock.patch.object(hd, "STUBS", ssh_only), \
                        self.assertRaisesRegex(hd.HeadlessDisplayError, "not the stub ssh-add"):
                    hd.command_environment(tmp, "wayland-1", tmp / "sway", "pointer", "keyboard")
                with mock.patch.dict(os.environ, HOME="..", FONTCONFIG_FILE="~/fonts.conf"), \
                        self.assertRaisesRegex(hd.HeadlessDisplayError, "HOME is outside the private run"):
                    hd.command_environment(tmp, "wayland-1", tmp / "sway", "pointer", "keyboard")

    def test_a_root_too_long_for_the_window_tests_fails_the_run_before_the_command(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            deep = tmp / ("d" * hd.LONGEST_ROOT)
            deep.mkdir()
            with mock.patch.object(tempfile, "tempdir", str(deep)), \
                    self.assertRaisesRegex(hd.HeadlessDisplayError, "set TMPDIR to a shorter folder"):
                self.run_with_rex(tmp, rex=FAKE_REX)
            self.assertFalse((tmp / "seen").exists())

    def test_no_rex_fails_the_run_before_the_command(self):
        real_which = hd.shutil.which
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(hd.shutil, "which", lambda name, **where: None if name == "rex" else real_which(name, **where)):
            tmp = Path(tmp)
            with self.assertRaisesRegex(hd.HeadlessDisplayError, "rex is not on PATH"):
                self.run_with_rex(tmp)
            self.assertFalse((tmp / "seen").exists())
