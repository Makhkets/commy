#!/usr/bin/env python3
"""Reject Google DataTransport registrations in the packaged Android manifest.

Inspect the built artifact, since the registrations arrive from dependencies.
This is a guard for one specific delivery path, not a network traffic audit.
"""

import argparse
from pathlib import Path
from zipfile import BadZipFile, ZipFile


def check(package: Path) -> None:
    with ZipFile(package) as archive:
        manifests = [
            name
            for name in ("AndroidManifest.xml", "base/manifest/AndroidManifest.xml")
            if name in archive.namelist()
        ]
        if len(manifests) != 1:
            raise ValueError("expected one APK or base bundle manifest")
        manifest = archive.read(manifests[0])

    # AAPT's binary XML string pool uses UTF-8 or UTF-16LE. Bundle manifests
    # are protobuf with UTF-8 strings. Confirm a known permission is readable
    # so a packaging change cannot silently turn the check into a no-op.
    encodings = ("utf-8", "utf-16le")

    def contains(value: str) -> bool:
        return any(value.encode(encoding) in manifest for encoding in encodings)

    if not contains("android.permission.BIND_VPN_SERVICE"):
        raise ValueError("missing VPN service permission or unreadable manifest")
    if contains("com.google.android.datatransport."):
        raise ValueError("DataTransport registration in merged manifest (R1)")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("packages", nargs="+", type=Path)
    for package in parser.parse_args().packages:
        try:
            check(package)
        except (BadZipFile, OSError, ValueError) as error:
            parser.error(f"{package}: {error}")
        print(f"{package.name}: no DataTransport registrations")


if __name__ == "__main__":
    main()
