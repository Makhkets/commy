"""Regression cases for the packaged APK and bundle manifest check."""

from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from zipfile import ZipFile

from check_android_manifest import check


class ManifestTest(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.package = Path(temporary.name) / "fixture.zip"

    def write(self, entry, contents):
        with ZipFile(self.package, "w") as archive:
            archive.writestr(entry, contents)
            # SDK references in DEX are distinct from registered components.
            archive.writestr("classes.dex", b"com.google.android.datatransport.")

    def test_scans_apk_and_bundle_string_encodings(self):
        for name, encoding in (
            ("AndroidManifest.xml", "utf-16le"),
            ("AndroidManifest.xml", "utf-8"),
            ("base/manifest/AndroidManifest.xml", "utf-8"),
        ):
            with self.subTest(name=name, encoding=encoding):
                text = "android.permission.BIND_VPN_SERVICE"
                self.write(name, text.encode(encoding))
                check(self.package)
                text += "\0backend:com.google.android.datatransport.cct.CctBackendFactory"
                self.write(name, text.encode(encoding))
                with self.assertRaisesRegex(ValueError, "DataTransport"):
                    check(self.package)

    def test_unknown_packaging_fails_closed(self):
        self.write("AndroidManifest.xml", b"")
        with self.assertRaisesRegex(ValueError, "unreadable manifest"):
            check(self.package)
        self.write("other.xml", b"android.permission.BIND_VPN_SERVICE")
        with self.assertRaisesRegex(ValueError, "expected one"):
            check(self.package)


if __name__ == "__main__":
    unittest.main()
