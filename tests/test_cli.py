"""bin/whisper-ptt as a foot pedal or a script runs it, against stand-ins for systemctl,
notify-send and curl, in a throwaway home folder: the real service and settings are never
touched. Each test is a breaking point that was found by using it."""
try:  # first: the tests' temporary files go in one folder (tests/scratch.py)
    import scratch  # noqa: F401
except ModuleNotFoundError:  # run as tests.<module> from the repository
    from tests import scratch  # noqa: F401
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

CLI = Path(__file__).resolve().parent.parent / "bin" / "whisper-ptt"


class Sandbox(unittest.TestCase):
    """A throwaway home folder and stand-ins for systemctl, notify-send and curl."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.home, fake = self.root / "home", self.root / "bin"
        (self.home / ".config/whisper-ptt").mkdir(parents=True)
        (self.home / ".local/state/whisper-ptt").mkdir(parents=True)
        fake.mkdir()
        (self.home / ".config/whisper-ptt/config.json").write_text(
            json.dumps({"ollama_url": "http://127.0.0.1:9", "polish_model": "test-model"}))
        self.log = self.root / "log"
        self.service = self.root / "service"
        for name, body in {
            "systemctl": f'state=$(cat {self.service}); [ "$2" = is-active ] && echo "$state"; [ "$state" = active ]',
            "notify-send": f'echo "notify $*" >> {self.log}',
            "curl": f'echo "warm $*" >> {self.log}',
        }.items():
            (fake / name).write_text(f"#!/bin/sh\n{body}\n")
            (fake / name).chmod(0o755)
        self.env = {**os.environ, "HOME": str(self.home), "PATH": f"{fake}:{os.environ['PATH']}"}
        self.env.pop("XDG_STATE_HOME", None)

    def run_cli(self, service, *args):
        self.service.write_text(service)
        self.log.write_text("")
        result = subprocess.run(["bash", str(CLI), *args], env=self.env, capture_output=True, text=True)
        time.sleep(0.2)                 # the model is warmed in the background
        return result, self.log.read_text()

    def setting(self):
        return (self.home / ".local/state/whisper-ptt/polish").read_text().strip()

    def set(self, value):
        (self.home / ".local/state/whisper-ptt/polish").write_text(value + "\n")



class PolishCommandTests(Sandbox):
    # BUG: the pedal turned Cleanup on with Whisper off, and loaded the model for nothing.
    def test_the_pedal_cannot_change_cleanup_while_whisper_is_off(self):
        for start in ("on", "off"):
            self.set(start)
            result, log = self.run_cli("inactive", "polish", "toggle")
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.setting(), start, "the setting changed with Whisper off")
            self.assertNotIn("warm", log, "the model was loaded with Whisper off")
            self.assertIn("Whisper is off", log, "nothing told him why the pedal did nothing")
            # BUG: the banner said "Cleanup stays ON" with Whisper off, as if it were working.
            self.assertNotIn(" ON", log)

    def test_the_pedal_flips_cleanup_while_whisper_is_on(self):
        self.set("off")
        result, log = self.run_cli("active", "polish", "toggle")
        self.assertEqual((result.returncode, self.setting()), (0, "on"))
        self.assertIn("warm", log)
        self.assertIn("Cleanup is on", log)
        result, log = self.run_cli("active", "polish", "toggle")
        self.assertEqual(self.setting(), "off")
        self.assertNotIn("warm", log)

    # The settings scripts may set it while Whisper is off; it must still not load the model.
    def test_setting_cleanup_while_whisper_is_off_loads_nothing(self):
        self.set("off")
        result, log = self.run_cli("inactive", "polish", "on", "--quiet")
        self.assertEqual((result.returncode, self.setting()), (0, "on"))
        self.assertEqual(log, "", "a model was loaded or a banner shown")

    def test_status_changes_nothing(self):
        self.set("on")
        result, log = self.run_cli("inactive", "polish", "status")
        self.assertEqual((result.stdout.strip(), self.setting(), log), ("polish: on", "on", ""))


class OnOffCommandTests(Sandbox):
    """The right pedal runs `whisper-ptt toggle --notify`."""

    def run_toggle(self, service, *extra):
        (self.root / "bin/systemctl").write_text(
            f'#!/bin/sh\ncase "$2" in is-active) cat {self.service}; [ "$(cat {self.service})" = active ];;\n'
            f'*) echo "systemctl $*" >> {self.log};; esac\n')
        return self.run_cli(service, "toggle", *extra)

    # BUG: turning Whisper off left the 9 GB cleanup model on the graphics card.
    def test_turning_whisper_off_unloads_the_cleanup_model(self):
        for command in ("toggle", "off"):
            result, log = self.run_toggle("active") if command == "toggle" else self.run_cli("active", "off")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('"keep_alive": 0', log, f"{command}: the cleanup model was left loaded")
            self.assertIn("test-model", log)

    def test_the_pedal_says_which_way_it_switched(self):
        result, log = self.run_toggle("active", "--notify")
        self.assertIn("Whisper is off", log)
        result, log = self.run_toggle("inactive", "--notify")
        self.assertIn("Whisper is on", log)
        self.assertNotIn("keep_alive", log, "turning on unloaded the model")
        result, log = self.run_toggle("inactive")
        self.assertNotIn("notify", log, "a banner without --notify")


class RestartingCountsAsOnTests(Sandbox):
    # BUG (review): during an automatic restart the pedal said "Whisper is off" while GNOME
    # showed it on and Cleanup clickable.
    def test_cleanup_can_be_switched_while_whisper_is_starting(self):
        self.set("off")
        result, log = self.run_cli("activating", "polish", "toggle")
        self.assertEqual((result.returncode, self.setting()), (0, "on"), result.stderr)


class ClearHistoryTests(Sandbox):
    def history(self):
        return self.home / ".local/state/whisper-ptt/history.jsonl"

    # BUG (review): Clear History left the file as it was and the last text in the menu.
    def test_with_whisper_off_the_command_clears_the_file_and_the_last_text(self):
        self.history().write_text('{"at": 1, "text": "private", "typed": true}\n')
        runtime = self.root / "runtime"
        (runtime / "whisper-ptt").mkdir(parents=True)
        (runtime / "whisper-ptt/status.json").write_text(json.dumps({"state": "idle", "last": "private", "last_at": 1}))
        self.env["XDG_RUNTIME_DIR"] = str(runtime)
        result, _ = self.run_cli("inactive", "history", "--clear")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.history().read_text(), "")
        self.assertEqual(os.stat(self.history()).st_mode & 0o777, 0o600)
        self.assertEqual(json.loads((runtime / "whisper-ptt/status.json").read_text())["last"], "")

    def test_with_whisper_on_the_service_is_asked_to_clear(self):
        self.service.write_text("active")
        request = self.home / ".local/state/whisper-ptt/history.clear"
        proc = subprocess.Popen(["bash", str(CLI), "history", "--clear"], env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        for _ in range(30):                     # the service would take it within a second
            if request.exists():
                request.unlink()
                break
            time.sleep(0.05)
        out, err = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 0, err)
        self.assertIn("cleared", out)


class HistoryCommandTests(unittest.TestCase):
    def test_it_lists_the_newest_last_and_marks_untyped_text(self):
        state = Path(tempfile.mkdtemp())
        (state / "whisper-ptt").mkdir()
        with open(state / "whisper-ptt/history.jsonl", "w") as f:
            for at, text, typed in ((1, "first", True), (2, "second", False), (3, "third", True)):
                f.write(json.dumps({"at": at, "text": text, "typed": typed}) + "\n")
        result = subprocess.run(["bash", str(CLI), "history", "2"], capture_output=True, text=True,
                                env={**os.environ, "XDG_STATE_HOME": str(state)})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("first", result.stdout)
        self.assertLess(result.stdout.index("second"), result.stdout.index("third"))
        self.assertIn("(not typed)", result.stdout)


class HistoryArgumentTests(unittest.TestCase):
    def test_zero_and_nonsense_are_refused(self):
        for bad in ("0", "x", "-3"):
            result = subprocess.run(["bash", str(CLI), "history", bad], capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, bad)


if __name__ == "__main__":
    unittest.main()
