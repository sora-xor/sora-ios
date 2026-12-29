# SPDX-License-Identifier: Apache-2.0
"""Verify the terminal CoreSimulator result before running app tests."""
from datetime import datetime, timezone
import json
import re
import subprocess


BOOT_FINISHED = str(0xFFFFFFFF)  # simctl prints the terminal status as an unsigned integer.
MIGRATION_FAILED = "3"


def simctl(*args):
    return subprocess.check_output(
        ["xcrun", "simctl", *args], text=True, timeout=120
    ).strip()


def migration_details(device, output, started):
    # simctl clones and OS upgrades can retain logs from a previous boot.
    # Never use those events as proof of the current migration.
    predicate = (
        'process == "com.apple.datamigrator" AND subsystem == "com.apple.migration" AND '
        '(eventMessage CONTAINS "Reporting migration failure" OR '
        'eventMessage CONTAINS "Gathered " OR eventMessage CONTAINS "completed migration for " OR '
        'eventMessage CONTAINS "Unsupported screen class" OR '
        'eventMessage CONTAINS "Telemetry: duration")'
    )
    try:
        details = simctl("spawn", device, "log", "show", "--start", started, "--style",
                         "compact", "--info", "--predicate", predicate)
    except subprocess.SubprocessError:
        return ""
    (output / "migration.log").write_text(details + "\n")
    return details


def progress_window_only(plugins, details):
    # On Duo the migration UI can fail independently of all the plug-ins.
    # Require agreement between the boot report and this device's migrator.
    names = {name for name, status in plugins if status == "success"}
    completed = re.findall(r"completed migration for (\S+) .*? with success (\d+)", details)
    counters = re.findall(r"pluginCrashCount (\d+) pluginWatchdogCount (\d+) pluginReturnedFalseCount (\d+)", details)
    return (
        bool(names) and len(names) == len(plugins) == len(completed)
        and names == {name for name, ok in completed if ok == "1"}
        and re.findall(r"Gathered (\d+) migration plugins", details) == [str(len(names))]
        and counters == [("0", "0", "0")]
        and "Unsupported screen class -1" in details
        and re.findall(r"Reporting migration failure.*", details)
        == ["Reporting migration failure due to migration progress window incident"]
    )


def boot_device(device, output, *, require_clean=True):
    """Require a clean boot unless explicitly running display checks only."""
    started = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S%z")
    log = output / "boot.log"
    with log.open("x") as stream:
        try:
            subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b", "-d"],
                           stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=600)
        except (OSError, subprocess.SubprocessError) as error:
            # Partial output cannot establish a completed boot.
            report = {"result": "failed", "error": type(error).__name__}
            (output / "boot.json").write_text(json.dumps(report, indent=2) + "\n")
            raise
    # simctl can exit zero with a terminal failure. Never report such a boot
    # as finished, even if the independent display checks can still run.
    text = log.read_text(errors="replace")
    terminal = re.findall(r"\bStatus=(\d+), isTerminal=YES\b", text)
    plugins = re.findall(r"^\s*(\S+)\s*: duration: [^,]+, status: (\S+)", text, re.MULTILINE)
    result = "failed"
    complete_rows = len(plugins) == text.count("status: ")
    if (terminal == [BOOT_FINISHED] and complete_rows
            and re.search(r"^\s*Finished\s*$", text, re.MULTILINE)
            and "Data Migration Failed" not in text
            and all(status in {"pending", "running", "success"} for _, status in plugins)):
        result = "finished"
    elif (terminal == [MIGRATION_FAILED] and complete_rows and "Data Migration Failed" in text
          and progress_window_only(plugins, migration_details(device, output, started))):
        result = "progress-window-failed"
    report = {"result": result, "terminalStatus": terminal, "plugins": len(plugins)}
    (output / "boot.json").write_text(json.dumps(report, indent=2) + "\n")
    if result == "progress-window-failed" and not require_clean:
        print(f"CoreSimulator progress window failed. All {len(plugins)} migration plug-ins "
              f"succeeded. Running display checks only. See {log}", flush=True)
    elif result != "finished":
        raise RuntimeError(f"Simulator boot did not finish ({result}). See {log}")
