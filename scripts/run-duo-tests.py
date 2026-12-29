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
import subprocess
import tempfile
import time
import uuid

from simulator_boot import boot_device, simctl


FOLD = "testLiveDuoWindows"
PRIVACY = "testLiveDuoSecretOnDisplayChange"
STEPS = (
    ("DUO waiting-closed-draft ", "closed"),
    ("DUO waiting-half-open-pin-loading ", "partial"),
    ("DUO waiting-open-pin-loading ", "open"),
    ("DUO waiting-closed-again ", "closed"),
)
DUO = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"


def create_device(name, runtime):
    # With no runtime argument simctl selects the newest installed runtime
    # compatible with the Duo. The regular 27.2 runtime lacks this model.
    args = ["create", "Sora Duo " + name, DUO]
    if runtime:
        args.append(runtime)
    return str(uuid.UUID(simctl(*args))).upper()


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
            boot_device(device, output, require_clean=args.require_clean_boot)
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
