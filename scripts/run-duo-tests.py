#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Drive both live Duo tests on a new disposable simulator with Xcode 27.2.

Build the SoraPassport scheme for testing first. Pass its Debug simulator
.xctestrun and a new output directory. Xcode must be able to write a temporary
specification next to the original so __TESTROOT__ keeps resolving correctly.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import time
import uuid


FOLD = "testLiveDuoWindows"
PRIVACY = "testLiveDuoSecretOnDisplayChange"
STEPS = (
    ("DUO waiting-closed-draft ", "closed"),
    ("DUO waiting-half-open-pin-loading ", "partial"),
    ("DUO waiting-open-pin-loading ", "open"),
    ("DUO waiting-closed-again ", "closed"),
)
DUO = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"
BOOT_FINISHED = str(0xFFFFFFFF)  # simctl prints the terminal status as an unsigned integer.
MIGRATION_FAILED = "3"


def simctl(*args):
    return subprocess.check_output(
        ["xcrun", "simctl", *args], text=True, timeout=120
    ).strip()


def create_device(name, runtime):
    # With no runtime argument simctl selects the newest installed runtime
    # compatible with the Duo. The regular 27.2 runtime lacks this model.
    args = ["create", "Sora Duo " + name, DUO]
    if runtime:
        args.append(runtime)
    return str(uuid.UUID(simctl(*args))).upper()


def migration_details(device, output):
    # Collect only boot events from the new device, before installing anything.
    predicate = (
        'process == "com.apple.datamigrator" AND subsystem == "com.apple.migration" AND '
        '(eventMessage CONTAINS "Reporting migration failure" OR '
        'eventMessage CONTAINS "Gathered " OR eventMessage CONTAINS "completed migration for " OR '
        'eventMessage CONTAINS "Unsupported screen class" OR '
        'eventMessage CONTAINS "Telemetry: duration")'
    )
    try:
        details = simctl("spawn", device, "log", "show", "--last", "10m", "--style",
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


def boot_device(device, output, require_clean=False):
    log = output / "boot.log"
    with log.open("x") as stream:
        subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b", "-d"],
                       stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=600)
    # simctl can exit zero with a terminal failure. Never report such a boot
    # as finished, even if the independent display checks can still run.
    text = log.read_text(errors="replace")
    terminal = re.findall(r"\bStatus=(\d+), isTerminal=YES\b", text)
    plugins = re.findall(r"^\s*(\S+)\s*: duration: [^,]+, status: (\S+)", text, re.MULTILINE)
    result = "failed"
    if (terminal == [BOOT_FINISHED] and "Data Migration Failed" not in text
            and all(status in {"pending", "running", "success"} for _, status in plugins)):
        result = "finished"
    elif (terminal == [MIGRATION_FAILED] and len(plugins) == text.count("status: ")
          and progress_window_only(plugins, migration_details(device, output))):
        result = "progress-window-failed"
    report = {"result": result, "terminalStatus": terminal, "plugins": len(plugins)}
    (output / "boot.json").write_text(json.dumps(report, indent=2) + "\n")
    if result == "progress-window-failed" and not require_clean:
        print(f"CoreSimulator progress window failed. All {len(plugins)} migration plug-ins "
              f"succeeded. Running display checks only. See {log}", flush=True)
    elif result != "finished":
        raise RuntimeError(f"Duo boot did not finish ({result}). See {log}")


def build_sensor(binary):
    sdk = subprocess.check_output(
        ["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], text=True
    ).strip()
    subprocess.run([
        "xcrun", "--sdk", "iphonesimulator", "clang", "-isysroot", sdk,
        "-target", "arm64-apple-ios27.1-simulator", "-fobjc-arc", "-Wall", "-Werror",
        str(Path(__file__).with_name("DuoPose.m")), "-framework", "Foundation",
        "-framework", "IOKit", "-o", str(binary),
    ], check=True, timeout=120)


def specification(path):
    spec = plistlib.loads(path.read_bytes())
    unit = spec.get("SoraPassportTests", {})
    if (unit.get("TestHostBundleIdentifier") != "co.jp.soramitsu.sora.dev"
            or "/Debug-iphonesimulator/" not in unit.get("TestHostPath", "")):
        raise ValueError("Expected SoraPassport Debug simulator test products")
    if unit.get("OnlyTestIdentifiers") or unit.get("SkipTestIdentifiers"):
        raise ValueError("Build the full scheme for testing without test filters")
    unit.setdefault("EnvironmentVariables", {}).update(
        SORA_DUO_TESTS="1", SORA_DUO_HINGE_MOVES="1"
    )
    return spec


def run_case(device, sensor, spec, folder, label, method, steps, finish):
    result = folder / (label + ".xcresult")
    log = folder / (label + ".log")
    command = [
        "xcodebuild", "test-without-building", "-xctestrun", str(spec),
        "-destination", "platform=iOS Simulator,id=" + device,
        "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
        "-only-testing:SoraPassportTests/WalletDisplayTests/" + method,
        "-resultBundlePath", str(result),
    ]
    # Wait for the actual checkpoints. A fixed sleep could move the hinge
    # before the PIN, overlay or synthetic preview has appeared.
    next_step = 0
    cursor = 0
    deadline = time.monotonic() + 240
    with log.open("x") as stream:
        process = subprocess.Popen(command, stdout=stream, stderr=subprocess.STDOUT)
        try:
            while process.poll() is None:
                if next_step < len(steps):
                    marker, pose = steps[next_step]
                    text = log.read_text(errors="replace")
                    index = text.find(marker, cursor)
                    if index >= 0:
                        cursor = index + len(marker)
                        print(f"{label} reached {marker.strip()}, requesting {pose}", flush=True)
                        simctl("spawn", device, str(sensor), device, pose)
                        next_step += 1
                        deadline = time.monotonic() + 90
                if time.monotonic() >= deadline:
                    missing = steps[next_step][0] if next_step < len(steps) else finish
                    raise TimeoutError(f"Waiting for {missing} in {log}")
                time.sleep(0.2)
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
    text = log.read_text(errors="replace")
    if process.returncode:
        raise RuntimeError(f"Xcode exited {process.returncode}. See {log}")
    summary = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)
    ]))
    (folder / (label + ".json")).write_text(json.dumps(summary, indent=2) + "\n")
    last = next((line for line in text[cursor:].splitlines() if line.startswith(finish)), "")
    if method == PRIVACY and not ("covered=true" in last and "concealObserved=true" in last and "size=" in last):
        raise RuntimeError(f"Missing preview concealment on the other display. See {log}")
    if (next_step != len(steps) or not last or summary["result"] != "Passed"
            or summary["passedTests"] != 1 or summary["skippedTests"] or summary["failedTests"]):
        raise RuntimeError(f"Missing live transition or test pass. See {log}")
    print(label, "passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xctestrun", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--runtime", help="Pin a simulator runtime instead of using the newest compatible one")
    parser.add_argument("--require-clean-boot", action="store_true",
                        help="Stop even for a confirmed simulator progress window failure")
    args = parser.parse_args()
    os.umask(0o077)
    product = args.xctestrun.resolve(strict=True)
    config = specification(product)
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory() as work, tempfile.NamedTemporaryFile(
        dir=product.parent, prefix="SoraDuo-", suffix=".xctestrun"
    ) as spec:
        sensor = Path(work) / "DuoPose"
        build_sensor(sensor)
        device = create_device(output.name, args.runtime)
        try:
            config["SoraPassportTests"]["EnvironmentVariables"]["SORA_DUO_UDID"] = device
            spec.write(plistlib.dumps(config))
            spec.flush()
            boot_device(device, output, args.require_clean_boot)
            run_case(device, sensor, spec.name, output, "fold", FOLD, STEPS, "DUO complete ")
            # Exercise the separate privacy case in both directions. Confirm
            # the starting pose so a missed display switch cannot look green.
            for label, initial, target in (("unfold", "closed", "open"), ("refold", "open", "closed")):
                marker = f"DUO-PRIVACY ready start={initial} "
                run_case(device, sensor, spec.name, output, label, PRIVACY,
                         [(marker, target)], f"DUO-PRIVACY end target={target} ")
        finally:
            # Only this invocation's disposable simulator is ever removed.
            try:
                simctl("shutdown", device)
            finally:
                simctl("delete", device)


if __name__ == "__main__":
    main()
