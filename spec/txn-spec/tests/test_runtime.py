"""Exercise the real TLC standard-library extractor, not only environment text."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
import subprocess
import unittest
import zipfile

from tools import bootstrap


class CheckerRuntimeTests(unittest.TestCase):
    def test_concurrent_standard_modules_have_distinct_complete_files(self):
        jar = Path.home() / ".quint/apalache-dist-0.56.1/apalache/lib/apalache.jar"
        with zipfile.ZipFile(jar) as archive:
            expected = hashlib.sha256(archive.read("tla2sany/StandardModules/TLC.tla")).hexdigest()

        def extract(_):
            with bootstrap.checker_env() as env:
                p = subprocess.run(["java", "--class-path", str(jar),
                                    str(bootstrap.ROOT / "tests/support/TlcLibraryProbe.java")],
                                   env=env, capture_output=True, text=True, timeout=30, check=True)
                filename, digest = p.stdout.strip().splitlines()
                return filename, digest

        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(extract, range(2)))
        self.assertEqual(len({filename for filename, _ in results}), 2)
        self.assertTrue(all(digest == expected for _, digest in results))


if __name__ == "__main__":
    unittest.main()
