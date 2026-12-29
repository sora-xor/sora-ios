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


def migration_result(plugins, details, *, finished):
    # The simctl snapshot can still show running or pending rows at Finished.
    # Only the current migrator's completion events establish their outcome.
    allowed = {"success", "running", "pending"} if finished else {"success"}
    names = {name for name, status in plugins if status in allowed}
    completed = re.findall(r"completed migration for (\S+) .*? with success (\d+)", details)
    counters = re.findall(r"pluginCrashCount (\d+) pluginWatchdogCount (\d+) pluginReturnedFalseCount (\d+)", details)
    if not (
        names and len(names) == len(plugins) == len(completed)
        and names == {name for name, ok in completed if ok == "1"}
        and re.findall(r"Gathered (\d+) migration plugins", details) == [str(len(names))]
        and counters == [("0", "0", "0")]
    ):
        return "failed"

    # Duo 27.1 can report Finished even though the progress window failed.
    failures = re.findall(r"Reporting migration failure.*", details)
    screens = set(re.findall(r"Unsupported screen class.*", details))
    if (screens == {"Unsupported screen class -1"}
            and failures == ["Reporting migration failure due to migration progress window incident"]):
        return "progress-window-failed"
    if finished and not screens and not failures:
        return "finished"
    return "failed"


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
    finished = (terminal == [BOOT_FINISHED] and "Data Migration Failed" not in text
                and bool(re.search(r"^\s*Finished\s*$", text, re.MULTILINE)))
    failed = terminal == [MIGRATION_FAILED] and "Data Migration Failed" in text
    if (finished or failed) and plugins and len(plugins) == text.count("status: "):
        details = migration_details(device, output, started)
        result = migration_result(plugins, details, finished=finished)
    report = {"result": result, "terminalStatus": terminal, "plugins": len(plugins)}
    (output / "boot.json").write_text(json.dumps(report, indent=2) + "\n")
    if result == "progress-window-failed" and not require_clean:
        print(f"CoreSimulator progress window failed. All {len(plugins)} migration plug-ins "
              f"succeeded. Running display checks only. See {log}", flush=True)
    elif result != "finished":
        raise RuntimeError(f"Simulator boot did not finish ({result}). See {log}")
