# SPDX-License-Identifier: Apache-2.0
"""Stage the unit tests' public inputs before signing the test bundle."""
import os
import shutil
from pathlib import Path


def stage(root: Path, output: Path) -> None:
    if output.name != "RepositoryFixtures" or output.parent.name != "SoraPassportTests.xctest":
        raise ValueError("Expected a fixture directory in the unit test bundle")
    if output.exists():
        # A removed locale or dependency must not survive an incremental build.
        shutil.rmtree(output)
    output.mkdir(parents=True)

    def copy(relative: str) -> None:
        source = root / relative
        if source.resolve(strict=True) != source or not source.is_file():
            raise ValueError(f"Expected a regular fixture in the checkout: {relative}")
        destination = output / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)

    for path in (
        "Fixtures/Modernization/sora2-metadata-spec130.scale",
        "Fixtures/Modernization/sora2-metadata-spec133.scale",
        "Fixtures/Modernization/polkamarkt-market-storage-v130.json",
        "Fixtures/Modernization/polkamarkt-runtime-v130.json",
        "Fixtures/Modernization/wallet-derivation-v1.json",
        "VendorPackages/NexusTransferCodec/Tests/NexusTransferCodecTests/faucet-prepared.json",
        "SoraPassport/Common/Model/NexusWalletService.swift",
        "SoraPassport/SoraPassport.entitlements",
        "SoraPassport.xcodeproj/project.pbxproj",
        "SoraPassport.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
    ):
        copy(path)

    # The copy tests inspect the exact spelling and duplication of keys, which
    # are lost when Xcode compiles the app's catalogs into binary plists.
    for locale in root.glob("SoraPassport/SoraLocalizable/*.lproj"):
        copy(str(locale.relative_to(root) / "Localizable.strings"))

    # Mirror only the presence of these artifacts. Never package their contents.
    for name in ("Podfile", "Podfile.lock", "Pods", "SoraPassport.xcworkspace"):
        if (root / name).exists():
            (output / name).touch()


if __name__ == "__main__":
    stage(Path(os.environ["PROJECT_DIR"]).resolve(), Path(os.environ["SCRIPT_OUTPUT_FILE_0"]))
