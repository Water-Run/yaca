#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-10
# File: package_release.py
# Description: Packages the audited executable and its accompanying documents for distribution.

import re
import stat
import tempfile
import zipfile
from pathlib import Path


# Assemble the portable ZIP after the build has audited the executable.
#@param root Path Repository root containing the user documents and build/out/yaca.exe.
#@return Path Completed ZIP in build/out, named for the version in both README titles.
#@effect Replaces the destination only after all five files have been archived and closed.
#@error Raises ValueError for an invalid or inconsistent README title and propagates I/O errors.
def package_release(root):
    output = root / "build" / "out"
    files = [output / "yaca.exe", root / "README.txt", root / "README-zh.txt",
             root / "LICENSE", root / "THIRD_PARTY_NOTICES.txt"]
    for path in files:
        if not path.is_file():
            raise FileNotFoundError(f"missing distribution file: {path}")
    with (root / "README.txt").open(encoding="utf-8") as english:
        title = english.readline().rstrip("\r\n")
    version = re.fullmatch(r"yaca ([0-9]+\.[0-9]+\.[0-9]+)", title)
    if version is None:
        raise ValueError("expected 'yaca x.y.z' on the first line of README.txt")
    with (root / "README-zh.txt").open(encoding="utf-8") as chinese:
        if chinese.readline().rstrip("\r\n") != title:
            raise ValueError("README versions differ")

    destination = output / f"yaca-{version.group(1)}-win32.zip"
    with tempfile.TemporaryDirectory(dir=output) as staging:
        archive = Path(staging) / destination.name
        with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
            for path in files:
                entry = zipfile.ZipInfo.from_file(path, path.name)
                # Cygwin unzip restores execute permission only for Unix entries.
                entry.create_system = 3
                mode = 0o755 if path.name == "yaca.exe" else 0o644
                entry.external_attr = (stat.S_IFREG | mode) << 16
                bundle.writestr(entry, path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED)
        archive.replace(destination)
    return destination


if __name__ == "__main__":
    print(package_release(Path(__file__).resolve().parents[1]))
