"""Tests for bin/whisper-control.py, the remote switch the Mac uses. Standard library only;
whisper-ui.py (systemd, Ollama) is never run."""
try:  # first: the tests' temporary files go in one folder (tests/scratch.py)
    import scratch  # noqa: F401
except ModuleNotFoundError:  # run as tests.<module> from the repository
    from tests import scratch  # noqa: F401
import importlib.util
import json
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "control", Path(__file__).resolve().parent.parent / "bin/whisper-control.py")
C = importlib.util.module_from_spec(spec)
spec.loader.exec_module(C)


class Desktop:
    """Stands in for whisper-ui.py: remembers whether Whisper is on."""

    def __init__(self):
        self.active = False
        self.calls = []
        self.stop_error = None      # stopping works, then complains
        self.start_error = None     # starting does not work at all

    def helper(self, *args, timeout=120):
        self.calls.append(args)
        if args == ("status",):
            return json.dumps({"active": self.active, "polish": self.active})
        if args[0] == "all":
            if args[1] == "on" and self.start_error:
                raise RuntimeError(self.start_error)
            self.active = args[1] == "on"
            if not self.active and self.stop_error:
                raise RuntimeError(self.stop_error)
            return ""
        raise AssertionError(args)


class RemoteSwitchTests(unittest.TestCase):
    def setUp(self):
        self.desktop = Desktop()
        patcher = patch.object(C, "helper", self.desktop.helper)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.start()

    def start(self, tailnet_only=False, token="t0ken"):
        self.srv = C.make_server("127.0.0.1", 0, tailnet_only, token=token)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.addCleanup(self.srv.server_close)
        self.addCleanup(self.srv.shutdown)
        self.url = f"http://127.0.0.1:{self.srv.server_address[1]}"

    def ask(self, path, body=None, token="t0ken"):
        req = urllib.request.Request(self.url + path, data=body,
                                     headers={"Authorization": f"Bearer {token}"})
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            with e:
                return e.code, json.loads(e.read())

    def test_state_says_whether_whisper_is_on(self):
        code, body = self.ask("/state")
        self.assertEqual((code, body["active"]), (200, False))
        self.assertTrue(body["host"])

    def test_the_mac_switches_whisper_on_and_off(self):
        code, body = self.ask("/power", b'{"on": true}')
        self.assertEqual((code, body["active"]), (200, True))
        code, body = self.ask("/power", b'{"on": false}')
        self.assertEqual((code, body["active"]), (200, False))
        switches = [c for c in self.desktop.calls if c[0] == "all"]
        self.assertEqual(switches, [("all", "on"), ("all", "off")])

    def test_the_token_is_required_for_everything(self):
        self.assertEqual(self.ask("/state", token="wrong")[0], 401)
        self.assertEqual(self.ask("/power", b'{"on": true}', token="wrong")[0], 401)
        self.assertEqual(self.ask("/power", b'{"on": true}', token="")[0], 401)
        self.assertEqual(self.desktop.calls, [])

    # An empty server_token in config.json must not make "Bearer " a valid login.
    def test_an_empty_configured_token_lets_nobody_in(self):
        self.start(token=None)
        with patch.object(C, "load_config", return_value={"server_token": ""}):
            self.assertEqual(self.ask("/state", token="")[0], 401)
        with patch.object(C, "load_config", return_value={"server_token": "fresh"}):
            self.assertEqual(self.ask("/state", token="fresh")[0], 200)

    def test_only_true_and_false_are_switch_positions(self):
        for body in (b'{"on": "yes"}', b'{"on": 1}', b'{}', b'not json', b'["on"]',
                     b'{"on": true, "pad": "' + b"x" * 2000 + b'"}'):
            self.assertEqual(self.ask("/power", body)[0], 400, body[:20])
        self.assertEqual([c for c in self.desktop.calls if c[0] == "all"], [])

    def test_nothing_else_is_served(self):
        self.assertEqual(self.ask("/health")[0], 404)
        self.assertEqual(self.ask("/state", b'{"on": true}')[0], 404)       # a POST to /state
        self.assertEqual(self.desktop.calls, [])

    # Stopping can succeed while unloading the cleanup model fails (Ollama not running).
    def test_a_stop_that_worked_but_complained_is_still_off(self):
        self.desktop.active = True
        self.desktop.stop_error = "cleanup model could not be unloaded"
        code, body = self.ask("/power", b'{"on": false}')
        self.assertEqual((code, body["active"]), (200, False))
        self.assertIn("could not be unloaded", body["note"])

    def test_a_switch_that_did_not_take_is_an_error(self):
        self.desktop.start_error = "Unit not found"
        code, body = self.ask("/power", b'{"on": true}')
        self.assertEqual(code, 500)
        self.assertIn("Unit not found", body["error"])
        self.assertFalse(body["active"])

    # Bound to the Tailscale address, Linux still answers a LAN machine that routes that
    # address its way; only peers with a tailnet address of their own may ask.
    def test_peers_outside_the_tailnet_are_refused(self):
        self.start(tailnet_only=True)
        self.assertEqual(self.ask("/state")[0], 403)
        self.assertEqual(self.desktop.calls, [])

    def test_tailnet_addresses(self):
        for inside in ("100.64.0.1", "100.101.102.103", "100.127.255.254",
                       "fd7a:115c:a1e0::1", "::ffff:100.100.1.1"):
            self.assertTrue(C.from_tailnet(inside), inside)
        for outside in ("192.168.1.20", "127.0.0.1", "100.128.0.1", "100.63.255.255",
                        "8.8.8.8", "::1", "fd00::1", "nonsense"):
            self.assertFalse(C.from_tailnet(outside), outside)

    def test_the_port_is_one_above_the_transcription_server(self):
        self.assertEqual(C.control_port({}), 8766)
        self.assertEqual(C.control_port({"server_port": 9000}), 9001)
        self.assertEqual(C.control_port({"server_port": 9000, "control_port": 9100}), 9100)
        # A setting that is no port must not stop the switch from starting.
        self.assertEqual(C.control_port({"control_port": "abc", "server_port": "x"}), 8766)
        self.assertEqual(C.control_port({"control_port": None, "server_port": 9000}), 9001)


class FollowsItsSettings(unittest.TestCase):
    """The switch keeps in step with the settings window and Tailscale by itself."""

    def run_watch(self, started, configs, bound="100.64.0.5", addresses=()):
        """Runs watch() over a sequence of settings files; returns why it started over."""
        configs, addresses = list(configs), list(addresses)
        why, stamps = [], iter(range(1000))

        def sleep(_):
            if not configs:
                raise StopIteration
        def load():
            return configs.pop(0)
        with patch.object(C, "start_over", side_effect=lambda reason: why.append(reason)), \
                patch.object(C, "load_config", side_effect=load), \
                patch.object(C, "config_stamp", side_effect=lambda: next(stamps)), \
                patch.object(C, "tailscale_ip", side_effect=lambda: addresses.pop(0) if addresses else bound), \
                patch.object(C, "TAILSCALE_SECONDS", 0):
            try:
                C.watch(started, bound, sleep=sleep)
            except StopIteration:
                pass
        return why

    ON = {"server": True, "server_token": "t" * 30, "server_port": 8765}

    def test_what_the_settings_ask_for(self):
        self.assertEqual(C.wanted(self.ON), ("tailscale", 8766))
        self.assertIsNone(C.wanted({**self.ON, "server": False}))
        self.assertIsNone(C.wanted({**self.ON, "server_control": False}))
        self.assertIsNone(C.wanted({**self.ON, "server_token": ""}))
        self.assertEqual(C.wanted({**self.ON, "control_port": 9000}), ("tailscale", 9000))

    # BUG: switched off at start, it exited, and switching it on in the settings did nothing.
    def test_switched_off_it_waits_and_comes_on_when_switched_on(self):
        why = self.run_watch(None, [{**self.ON, "server": False}, self.ON])
        self.assertEqual(why, ["the settings changed"])

    def test_a_new_port_or_switching_off_starts_it_over_and_other_changes_do_not(self):
        started = C.wanted(self.ON)
        self.assertEqual(self.run_watch(started, [{**self.ON, "model": "small"}]), [])
        self.assertEqual(self.run_watch(started, [{**self.ON, "server_port": 9100}]), ["the settings changed"])
        self.assertEqual(self.run_watch(started, [{**self.ON, "server_control": False}]), ["the settings changed"])

    def test_a_new_tailscale_address_starts_it_over(self):
        started = C.wanted(self.ON)
        self.assertEqual(self.run_watch(started, [self.ON], addresses=["100.64.0.9"]),
                         ["Tailscale's address is now 100.64.0.9"])


class OneSwitchAtATime(unittest.TestCase):
    def test_the_lock_is_shared_and_never_waited_for_twice(self):
        import os, subprocess, sys, tempfile
        ui = Path(__file__).resolve().parent.parent / "bin" / "whisper-ui.py"
        runtime = tempfile.mkdtemp()
        lock = open(os.path.join(runtime, "whisper-ptt-switch.lock"), "a")
        import fcntl
        fcntl.flock(lock, fcntl.LOCK_EX)              # held, as a pedal press would
        probe = ("import importlib.util,sys,os;s=importlib.util.spec_from_file_location('u',sys.argv[1]);"
                 "m=importlib.util.module_from_spec(s);s.loader.exec_module(m);m.one_at_a_time();print('got it')")
        env = {**os.environ, "XDG_RUNTIME_DIR": runtime}
        env.pop("WHISPER_PTT_LOCKED", None)
        waiting = subprocess.Popen([sys.executable, "-c", probe, str(ui)], env=env, stdout=subprocess.PIPE, text=True)
        with self.assertRaises(subprocess.TimeoutExpired):
            waiting.communicate(timeout=0.5)            # it waits for the lock
        fcntl.flock(lock, fcntl.LOCK_UN)
        self.assertEqual(waiting.communicate(timeout=5)[0].strip(), "got it")
        fcntl.flock(lock, fcntl.LOCK_EX)
        inside = subprocess.run([sys.executable, "-c", probe, str(ui)], env={**env, "WHISPER_PTT_LOCKED": "1"},
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(inside.stdout.strip(), "got it", "a command run under the lock waited for it")


if __name__ == "__main__":
    unittest.main()
