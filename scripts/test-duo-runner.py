"""Exercise the Duo runner without launching Xcode or creating a simulator."""
import importlib.util
import json
import plistlib
import runpy
import sys
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

import simulator_boot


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

CLEAN = """Gathered 1 migration plugins
... completed migration for com.apple.example (1 s) with success 1
Telemetry: duration 1 pluginCrashCount 0 pluginWatchdogCount 0 pluginReturnedFalseCount 0"""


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
                mock.patch.object(simulator_boot, "simctl", return_value=diagnostic) as logs:
            self.logs = logs
            simulator_boot.boot_device(DEVICE, self.output, require_clean=require_clean)
        return json.loads((self.output / "boot.json").read_text())

    def test_finished_with_complete_current_migration(self):
        result = self.boot("Status=2, isTerminal=NO\n" + FINISHED + "Data migration details:\n" + PLUGINS, CLEAN)
        self.assertEqual(result["result"], "finished")
        self.assertIn(CLEAN, (self.output / "migration.log").read_text())

    def test_current_completion_can_resolve_an_in_progress_snapshot(self):
        for state in ("running", "pending"):
            with self.subTest(state=state):
                self.assertEqual(simulator_boot.migration_result(
                    [("com.apple.example", state)], CLEAN, finished=True
                ), "finished")

    def test_finished_cannot_hide_duo_window_failure_in_strict_mode(self):
        with self.assertRaisesRegex(RuntimeError, "progress-window-failed"):
            self.boot(FINISHED + PLUGINS.replace("success", "pending"), WINDOW, require_clean=True)
        report = json.loads((self.output / "boot.json").read_text())
        self.assertEqual(report["terminalStatus"], ["4294967295"])
        self.assertEqual(report["result"], "progress-window-failed")

    def test_finished_with_window_failure_only_allows_display_checks(self):
        report = self.boot(FINISHED + PLUGINS.replace("success", "running"), WINDOW)
        self.assertEqual(report["result"], "progress-window-failed")

    def test_finished_requires_current_migration_evidence(self):
        with self.assertRaisesRegex(RuntimeError, r"\(failed\)"):
            self.boot(FINISHED + PLUGINS)

    def test_finished_rejects_partial_or_conflicting_diagnostics(self):
        for details in (
            CLEAN.replace("success 1", "success 0"),
            CLEAN.replace("CrashCount 0", "CrashCount 1"),
            CLEAN + "\nReporting migration failure due to plug-in failure",
            CLEAN + "\nUnsupported screen class -1",
            CLEAN + "\n" + CLEAN,
            WINDOW.replace("class -1", "class -10"),
            WINDOW + "\nReporting migration failure due to plug-in failure",
        ):
            with self.subTest(details=details):
                self.assertEqual(simulator_boot.migration_result(
                    [("com.apple.example", "success")], details, finished=True
                ), "failed")

    def test_failed_terminal_never_accepts_pending_rows(self):
        with self.assertRaisesRegex(RuntimeError, r"\(failed\)"):
            self.boot(FAILED + PLUGINS.replace("success", "pending"), WINDOW)

    def test_window_only_stays_distinct_from_success(self):
        result = self.boot(FAILED + PLUGINS, WINDOW)
        self.assertEqual(result, {"result": "progress-window-failed", "terminalStatus": ["3"], "plugins": 1})
        self.assertEqual((self.output / "boot.log").read_text(), FAILED + PLUGINS)
        self.assertIn(WINDOW, (self.output / "migration.log").read_text())

    def test_log_query_excludes_earlier_boot_evidence(self):
        with mock.patch.object(simulator_boot, "datetime") as clock:
            clock.now.return_value.strftime.return_value = "2026-12-27 16:13:00+0000"
            self.boot(FAILED + PLUGINS, WINDOW)
        command = self.logs.call_args.args
        self.assertEqual(command[:4], ("spawn", DEVICE, "log", "show"))
        self.assertNotIn("--last", command)
        self.assertEqual(command[command.index("--start") + 1], "2026-12-27 16:13:00+0000")

    def test_inherited_status_without_current_events_stops_display_checks(self):
        with self.assertRaisesRegex(RuntimeError, r"\(failed\)"):
            self.boot(FAILED + PLUGINS, "Timestamp  Ty Process[PID:TID]")
        self.assertEqual(json.loads((self.output / "boot.json").read_text())["result"], "failed")

    def test_finished_code_without_terminal_message_stops_boot(self):
        with self.assertRaises(RuntimeError):
            self.boot(FINISHED.splitlines()[0] + "\n" + PLUGINS, CLEAN)

    def test_unparsed_plugin_failure_stops_boot(self):
        with self.assertRaises(RuntimeError):
            self.boot(FINISHED + "unknown plugin format, status: failure\n")

    def test_matrix_default_requires_clean_boot_even_with_zero_exit_code(self):
        def failed(command, *, stdout, **options):
            stdout.write(FAILED + PLUGINS)
            return subprocess.CompletedProcess(command, 0)

        with mock.patch.object(subprocess, "run", side_effect=failed), \
                mock.patch.object(simulator_boot, "simctl", return_value=WINDOW):
            with self.assertRaisesRegex(RuntimeError, "progress-window-failed"):
                simulator_boot.boot_device(DEVICE, self.output)

    def test_interrupted_simctl_never_promotes_partial_success(self):
        for error in (subprocess.TimeoutExpired("simctl", 600),
                      subprocess.CalledProcessError(1, "simctl")):
            with self.subTest(error=error), tempfile.TemporaryDirectory() as folder:
                def interrupted(command, *, stdout, **options):
                    stdout.write(FINISHED)
                    raise error

                with mock.patch.object(subprocess, "run", side_effect=interrupted):
                    with self.assertRaises(type(error)):
                        simulator_boot.boot_device(DEVICE, Path(folder))
                result = json.loads((Path(folder) / "boot.json").read_text())
                self.assertEqual(result, {"result": "failed", "error": type(error).__name__})

    def test_erase_failure_is_recorded_before_reinstall(self):
        script = Path(__file__).with_name("run-simulator-upgrade-matrix.py")
        run = self.output / "test.xctestrun"
        run.write_bytes(plistlib.dumps({"SoraPassportTests": {"TestHostPath": "Sora.app"}}))
        docs = self.output / "Documents"
        docs.mkdir()
        (docs / "simulator-public-fixtures-only.marker").write_text(DEVICE)
        device = {"udid": DEVICE, "isAvailable": True, "name": "SORA-Codex-SimulatorMatrix"}
        args = [str(script), "--udid", DEVICE, "--xctestrun", str(run),
                "--output", str(self.output), "--cases", "erase-restore"]

        def query(command, **options):
            if command[2] == "list":
                return json.dumps({"devices": {"runtime": [device]}})
            self.assertEqual(command[2], "get_app_container")
            return str(self.output)

        def command(args, **options):
            if args[2] == "bootstatus":
                options["stdout"].write(FAILED + PLUGINS)
            return subprocess.CompletedProcess(args, 0)

        with mock.patch.object(sys, "argv", args), \
                mock.patch.object(subprocess, "check_output", side_effect=query), \
                mock.patch.object(subprocess, "Popen") as xcode, \
                mock.patch.object(subprocess, "run", side_effect=command) as calls, \
                mock.patch.object(simulator_boot, "simctl", return_value=WINDOW):
            xcode.return_value.wait.return_value = 0
            with self.assertRaisesRegex(RuntimeError, "progress-window-failed"):
                runpy.run_path(str(script), run_name="__main__")
        self.assertEqual([c.args[0][2] for c in calls.call_args_list],
                         ["terminate", "shutdown", "erase", "bootstatus"])
        record, = json.loads((self.output / "matrix-results.json").read_text())
        self.assertEqual(record["stages"]["prepare"]["exitCode"], 0)
        self.assertEqual(record["stages"]["restoreBoot"]["exitCode"], 1)
        report = json.loads(Path(record["restoreBootReport"]).read_text())
        self.assertEqual(report["result"], "progress-window-failed")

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
                self.assertEqual(simulator_boot.migration_result(
                    [("com.apple.example", "success")], WINDOW.replace(old, new), finished=False
                ), "failed")

    def test_duplicate_plugin_rows_cannot_pass(self):
        with self.assertRaises(RuntimeError):
            self.boot(FAILED + PLUGINS * 2, WINDOW)

    def test_failed_plugin_cannot_pass(self):
        with self.assertRaises(RuntimeError):
            self.boot(FAILED + PLUGINS.replace("success", "failure"), WINDOW)

    def test_finished_with_a_failed_plugin_cannot_pass(self):
        with self.assertRaises(RuntimeError):
            self.boot(FINISHED + PLUGINS.replace("success", "failure"), CLEAN)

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
