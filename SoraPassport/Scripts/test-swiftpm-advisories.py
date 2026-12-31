#!/usr/bin/env python3
"""Regression tests for advisory scan coverage and fail-closed responses."""
import importlib.util
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

spec = importlib.util.spec_from_file_location(
    "audit", Path(__file__).with_name("audit-swiftpm-advisories.py")
)
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


class AdvisoryTests(unittest.TestCase):
    packages = [{"name": "example", "version": "1.0.0", "revision": "a" * 40}]

    def test_all_first_party_lockfiles_are_inventoried(self):
        root = audit.ROOT
        expected = {str(path.relative_to(root)) for path in (
            *root.glob("*.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"),
            *root.glob("VendorPackages/*/Package.resolved"),
        )}
        self.assertEqual({p["lockfile"] for p in audit.inventory(root)}, expected)

    def test_invalid_codec_lock_stops_the_audit(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            for relative in audit.LOCKFILES:
                path = root / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes((audit.ROOT / relative).read_bytes())
            codec = root / "VendorPackages/NexusTransferCodec/Package.resolved"
            for state in ({"revision": "main"}, {"revision": "b" * 40, "branch": "main"}):
                codec.write_text(json.dumps({"pins": [{"state": state}]}))
                with self.subTest(state=state), self.assertRaisesRegex(ValueError, "NexusTransferCodec"):
                    audit.inventory(root)
            codec.unlink()
            codec.symlink_to(root / audit.LOCKFILES[0])
            with self.assertRaisesRegex(ValueError, "NexusTransferCodec"):
                audit.inventory(root)

    def test_empty_result_is_clean(self):
        self.assertEqual(audit.scan(self.packages, lambda *_: {"results": [{}]}), [])

    def test_incomplete_batch_fails(self):
        for response in ([], {}, {"results": []}, {"results": {}},
                         {"error": "unavailable", "results": [{}]}):
            with self.subTest(response=response), self.assertRaises(ValueError):
                audit.scan(self.packages, lambda *_: response)

    def test_error_result_fails(self):
        with self.assertRaises(ValueError):
            audit.scan(self.packages, lambda *_: {"results": [{"error": "unavailable"}]})

    def test_invalid_advisory_fails(self):
        with self.assertRaises(ValueError):
            audit.scan(self.packages, lambda *_: {"results": [{"vulns": [{}]}]})

    def test_pagination_keeps_all_advisories(self):
        def request(endpoint, payload):
            if endpoint == "querybatch":
                return {"results": [{"vulns": [{"id": "A"}], "next_page_token": "page2"}]}
            self.assertEqual(payload, {"commit": "a" * 40, "page_token": "page2"})
            return {"vulns": [{"id": "B"}, {"id": "A"}]}
        self.assertEqual(audit.scan(self.packages, request)[0]["advisories"], ["A", "B"])

    def test_pagination_loop_fails(self):
        page = {"next_page_token": "again"}
        with self.assertRaises(ValueError):
            audit.scan(self.packages, lambda endpoint, _: {"results": [page]} if endpoint == "querybatch" else page)
        for token in (False, 0, [], {}):
            with self.subTest(token=token), self.assertRaises(ValueError):
                audit.scan(self.packages, lambda *_: {"results": [{"next_page_token": token}]})


if __name__ == "__main__":
    unittest.main()
