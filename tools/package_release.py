#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-10
# File: package_release.py
# Description: Packages the audited executable and its accompanying documents for distribution. The reStructuredText documents ship as CRLF .txt files so that Notepad on every supported Windows opens them.

import re
import stat
import tempfile
import zipfile
from pathlib import Path


# Repository documents and the names they carry inside the ZIP.
DOCUMENTS = {"README.rst": "README.txt", "README-zh.rst": "README-zh.txt",
             "THIRD_PARTY_NOTICES.rst": "THIRD_PARTY_NOTICES.txt", "LICENSE": "LICENSE"}


# Prepare one document for the ZIP: point cross-references at the shipped names and use CRLF.
#@param path Path Repository document from DOCUMENTS.
#@return bytes UTF-8 text with Windows line endings.
#@error Propagates I/O and UTF-8 decoding failures.
def document_bytes(path):
    text = path.read_text(encoding="utf-8")
    for source, shipped in DOCUMENTS.items():
        text = text.replace(source, shipped)
    return text.replace("\r\n", "\n").replace("\n", "\r\n").encode("utf-8")


# Read the version from a README title line of the form "yaca x.y.z".
#@param path Path README in reStructuredText.
#@return str|None Version, or None when the first line has another form.
#@error Propagates I/O and UTF-8 decoding failures.
def readme_version(path):
    with path.open(encoding="utf-8") as readme:
        title = readme.readline().rstrip("\r\n")
    match = re.fullmatch(r"yaca ([0-9]+\.[0-9]+\.[0-9]+)", title)
    return match.group(1) if match else None


# Assemble the portable ZIP after the build has audited the executable.
#@param root Path Repository root containing the user documents and build/out/yaca.exe.
#@return Path Completed ZIP in build/out, named for the version in both README titles.
#@effect Replaces the destination only after all five files have been archived and closed.
#@error Raises ValueError for an invalid or inconsistent README title and propagates I/O errors.
def package_release(root):
    output = root / "build" / "out"
    exe = output / "yaca.exe"
    for path in [exe] + [root / name for name in DOCUMENTS]:
        if not path.is_file():
            raise FileNotFoundError(f"missing distribution file: {path}")
    version = readme_version(root / "README.rst")
    if version is None:
        raise ValueError("expected 'yaca x.y.z' on the first line of README.rst")
    if readme_version(root / "README-zh.rst") != version:
        raise ValueError("README versions differ")

    members = [(exe, "yaca.exe", exe.read_bytes())]
    members += [(root / name, shipped, document_bytes(root / name)) for name, shipped in DOCUMENTS.items()]
    destination = output / f"yaca-{version}-win32.zip"
    with tempfile.TemporaryDirectory(dir=output) as staging:
        archive = Path(staging) / destination.name
        with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
            for path, name, data in members:
                entry = zipfile.ZipInfo.from_file(path, name)
                # Cygwin unzip restores execute permission only for Unix entries.
                entry.create_system = 3
                mode = 0o755 if name == "yaca.exe" else 0o644
                entry.external_attr = (stat.S_IFREG | mode) << 16
                bundle.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED)
        archive.replace(destination)
    return destination


if __name__ == "__main__":
    print(package_release(Path(__file__).resolve().parents[1]))
