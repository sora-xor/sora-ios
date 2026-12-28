"""Exercise the Duo runner without launching Xcode or creating a simulator."""
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock


spec = importlib.util.spec_from_file_location("duo", Path(__file__).with_name("run-duo-tests.py"))
duo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(duo)
DEVICE = "00000000-0000-4000-8000-000000000001"
FINISHED = "Status=4294967295, isTerminal=YES, Elapsed=00:27.\n\tFinished\n"
FAILED = "Status=3, isTerminal=YES, Elapsed=00:27.\n\tData Migration Failed\n"
PLUGINS = "com.apple.example : duration: 1, status: success\n"
WINDOW = """Gathered 1 migration plugins
Unsupported screen class -1
... completed migration for com.apple.example (1 s) with success 1
Telemetry: duration 1 pluginCrashCount 0 pluginWatchdogCount 0 pluginReturnedFalseCount 0
Reporting migration failure due to migration progress window incident"""


class DuoRunnerTests(unittest.TestCase):
    def test_default_uses_simctl_compatible_runtime_selection(self):
        with mock.patch.object(duo, "simctl", return_value=DEVICE) as create:
            self.assertEqual(duo.create_device("check", None), DEVICE)
            create.assert_called_once_with("create", "Sora Duo check", duo.DUO)

    def test_preserves_explicit_runtime(self):
        with mock.patch.object(duo, "simctl", return_value=DEVICE) as create:
            duo.create_device("check", "example-runtime")
            create.assert_called_once_with("create", "Sora Duo check", duo.DUO, "example-runtime")

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.output = Path(folder.name)

    def boot(self, status, diagnostic="", require_clean=False):
        def run(command, *, stdout, **options):
            self.assertEqual(command, ["xcrun", "simctl", "bootstatus", DEVICE, "-b", "-d"])
            self.assertTrue(options["check"])
            stdout.write(status)
            return subprocess.CompletedProcess(command, 0)

        with mock.patch.object(subprocess, "run", side_effect=run), \
                mock.patch.object(duo, "simctl", return_value=diagnostic):
            duo.boot_device(DEVICE, self.output, require_clean)
        return json.loads((self.output / "boot.json").read_text())

    def test_accepts_finished_with_plugin_details_after_terminal_line(self):
        result = self.boot("Status=2, isTerminal=NO\n" + FINISHED + "Data migration details:\n")
        self.assertEqual(result["result"], "finished")

    def test_window_only_stays_distinct_from_success(self):
        result = self.boot(FAILED + PLUGINS, WINDOW)
        self.assertEqual(result, {"result": "progress-window-failed", "terminalStatus": ["3"], "plugins": 1})
        self.assertEqual((self.output / "boot.log").read_text(), FAILED + PLUGINS)
        self.assertIn(WINDOW, (self.output / "migration.log").read_text())

    def test_require_clean_stops_even_for_window_only(self):
        with self.assertRaisesRegex(RuntimeError, "progress-window-failed"):
            self.boot(FAILED + PLUGINS, WINDOW, require_clean=True)

    def test_rejects_incomplete_or_contradictory_evidence(self):
        for old, new in [
            ("Gathered 1", "Gathered 2"),
            ("com.apple.example", "com.apple.different"),
            ("success 1", "success 0"),
            ("CrashCount 0", "CrashCount 1"),
            ("WatchdogCount 0", "WatchdogCount 1"),
            ("ReturnedFalseCount 0", "ReturnedFalseCount 1"),
            ("Unsupported screen class -1", ""),
            ("progress window incident", "plug-in failure"),
        ]:
            with self.subTest(old=old):
                self.assertFalse(duo.progress_window_only([("com.apple.example", "success")],
                                                         WINDOW.replace(old, new)))

    def test_duplicate_plugin_rows_cannot_pass(self):
        with self.assertRaises(RuntimeError):
            self.boot(FAILED + PLUGINS * 2, WINDOW)

    def test_failed_plugin_cannot_pass(self):
        with self.assertRaises(RuntimeError):
            self.boot(FAILED + PLUGINS.replace("success", "failure"), WINDOW)

    def test_finished_with_a_failed_plugin_cannot_pass(self):
        with self.assertRaises(RuntimeError):
            self.boot(FINISHED + PLUGINS.replace("success", "failure"))

    def test_rejects_unattributed_migration_failure(self):
        with self.assertRaisesRegex(RuntimeError, "did not finish"):
            self.boot("Status=3, isTerminal=YES\n", "pluginReturnedFalseCount 1")

    def test_rejects_truncated_log(self):
        with self.assertRaises(RuntimeError):
            self.boot("Status=2, isTerminal=NO\n")

    def test_later_status_cannot_overwrite_a_failed_boot(self):
        with self.assertRaises(RuntimeError):
            self.boot(FAILED + FINISHED)


if __name__ == "__main__":
    unittest.main()
