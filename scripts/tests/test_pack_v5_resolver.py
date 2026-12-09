import base64
import hashlib
import importlib.util
import json
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "pack_v5_resolver", Path(__file__).parents[1] / "pack_v5_resolver.py"
)
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)


class PackV5ResolverTest(unittest.TestCase):
    def test_feed_preserves_exact_constants_and_digest(self):
        feed = pack.build_feed()
        package_bytes = base64.b64decode(feed["body"])
        self.assertEqual(
            feed["digest"], "sha256:" + hashlib.sha256(package_bytes).hexdigest()
        )
        self.assertEqual(feed["version"], "0.0.0")
        package = json.loads(package_bytes)
        self.assertEqual(package["schema"], 3)
        self.assertEqual(package["version"], "0.0.0")
        self.assertEqual(package["playback"], ["openhongguo"])
        resolver = package["resolver"]
        constants = base64.b64decode(resolver["body"])
        self.assertEqual(constants, pack.CONSTANTS.read_bytes())
        self.assertEqual(
            resolver["digest"], "sha256:" + hashlib.sha256(constants).hexdigest()
        )
        self.assertEqual(
            resolver["version"], pack.VERSION_FILE.read_text(encoding="utf-8").strip()
        )
        self.assertEqual(resolver["version"], "1.0.0")

    def test_rejects_a_mutated_table(self):
        raw = json.loads(pack.CONSTANTS.read_bytes())
        raw["hashTable"] = raw["hashTable"][:-1]
        with self.assertRaises(SystemExit):
            pack.package_bytes(
                json.dumps(raw).encode("utf-8"),
                "1.0.1",
            )

    def test_rejects_a_non_semver(self):
        with self.assertRaises(SystemExit):
            pack.package_bytes(pack.CONSTANTS.read_bytes(), "v1.0.1")


if __name__ == "__main__":
    unittest.main()
