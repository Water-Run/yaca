#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: package_release.py
# Description: Stage a single audited Win32 release asset and its GitHub description. The optional offline manual is built separately and is never uploaded as a program asset.

import argparse
import hashlib
import re
import shutil
import struct
import tempfile
from pathlib import Path


# Repository documents and the names they carry in the optional offline manual.
DOCUMENTS = {"README.rst": "README.txt", "README-zh.rst": "README-zh.txt",
             "THIRD_PARTY_NOTICES.rst": "THIRD_PARTY_NOTICES.txt", "LICENSE": "LICENSE"}


# Prepare one document for Notepad and point cross-references at the shipped names and use CRLF.
#@param path Path Repository document from DOCUMENTS.
#@return bytes UTF-8 text with Windows line endings.
#@error Propagates I/O and UTF-8 decoding failures.
def document_bytes(path):
    text = path.read_text(encoding="utf-8")
    text = re.sub(r"(?m)^\.\. image:: [^\n]*\n(?:   :[^\n]*\n)*\n?", "", text)
    text = re.sub(r"(?m)^\.\. contents:: [^\n]*\n(?:   :[^\n]*\n)*\n?", "", text)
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


# Reject a release whose embedded identifiers disagree with the user-visible version.
#@param root Path Source checkout.
#@return str Stable three-part version, without the Git tag prefix.
#@effect Reads version fields in both guides, component notices, resources and the application.
#@error Raises ValueError on an inconsistent version or unsupported numeric component.
def check_version(root):
    version = readme_version(root / "README.rst")
    if not version or readme_version(root / "README-zh.rst") != version:
        raise ValueError("Missing or inconsistent README version")
    if any(int(n) > 65535 or str(int(n)) != n for n in version.split(".")):
        raise ValueError("Version components must be canonical 16-bit decimal numbers")
    number = version.replace(".", ",") + ",0"
    checks = {
        "THIRD_PARTY_NOTICES.rst": ["yaca " + version + ": Third-Party Notices"],
        "src/yaca/app.lua": ['M.VERSION = "' + version + '"'],
        "src/yaca/http.lua": ['M.USER_AGENT = "yaca/' + version + '"'],
        "native/yaca.manifest": ['name="WaterRun.yaca" version="' + version + '.0"'],
        "native/yaca.rc": ["FILEVERSION " + number, "PRODUCTVERSION " + number,
                           '"FileVersion", "' + version + '"', '"ProductVersion", "' + version + '"'],
    }
    for filename, markers in checks.items():
        text = " ".join((root / filename).read_text(encoding="utf-8").split())
        if any(marker not in text for marker in markers):
            raise ValueError("Version mismatch in " + filename)
    return version


# Validate the PE type again and produce the stable GitHub asset plus a separate draft release body.
#@param root Path Repository root with an audited build/out/yaca.exe.
#@return Path Versioned directory's sole distributable file.
#@effect Stages temporary files before replacing the candidate and release text, preserving user folders.
#@error Raises on mismatched versions, malformed PE headers, unexpected assets or failed I/O.
def package_release(root):
    tag = "v" + check_version(root)
    exe = (root / "build/out/yaca.exe").read_bytes()
    pe = struct.unpack_from("<I", exe, 60)[0]
    if (exe[:2] != b"MZ" or exe[pe:pe+6] != b"PE\0\0\x4c\x01" or
            struct.unpack_from("<H", exe, pe + 24)[0] != 0x10B or
            struct.unpack_from("<H", exe, pe + 24 + 68)[0] != 2):
        raise ValueError("Expected a 32-bit Intel Windows GUI executable")
    destination = root / "build/release" / tag
    destination.mkdir(parents=True, exist_ok=True)
    if any(entry.name != "yaca.exe" for entry in destination.iterdir()):
        raise ValueError("Use a clean release directory. Only yaca.exe may be staged.")
    digest = hashlib.sha256(exe).hexdigest()
    home = "https://github.com/Water-Run/yaca/blob/" + tag + "/"
    notes = (f"# yaca {tag[1:]}\n\nWindows XP SP3 – Windows 11 · x86 (32-bit) · Portable\n\n"
             "下载 **yaca.exe**。升级前退出程序，备份并保留同目录下的 `__yaca__` 文件夹。\n\n"
             "Download **yaca.exe**. To upgrade, close yaca, back up the `__yaca__` folder "
             "and keep it beside the replacement program.\n\n"
             f"[简体中文]({home}README-zh.rst) · [English]({home}README.rst) · "
             f"[Notices]({home}THIRD_PARTY_NOTICES.rst) · [GPL-3.0]({home}LICENSE)\n\n"
             f"Artifact: yaca.exe  \nBytes: {len(exe)}  \nSHA-256: {digest}\n")
    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        program, body = Path(temp) / "yaca.exe", Path(temp) / (tag + ".md")
        program.write_bytes(exe)
        body.write_bytes(notes.encode("utf-8"))
        program.replace(destination / program.name)
        body.replace(destination.parent / body.name)
    return destination / "yaca.exe"


# Render offline bilingual HTML plus CRLF plain text without adding files to the public release.
#@param root Path Repository root containing the RST manuals and their real screenshots.
#@return Path Local manual directory.
#@effect Writes independent HTML and Notepad versions with local cross-links, license and illustrations.
#@error Propagates docutils warnings, missing illustration and filesystem errors.
def manual(root):
    from docutils.core import publish_string
    from make_icon import read_circles, render
    output = root / "build/manual/Manual"
    output.mkdir(parents=True, exist_ok=True)
    stylesheet = output / "guide.css"
    stylesheet.write_text("""body { margin: 2em auto; padding: 0 2em; max-width: 60em;
font: 16px/1.7 'Segoe UI','Microsoft YaHei',sans-serif; color: #161922; background: white }
a,h1,h2 { color: #152d8b } h1 { margin-top: 1.8em; border-bottom: 1px solid #dce0eb }
h1.title { margin-top: 0 } img { max-width: 100%; height: auto } img.align-right {float:right}
img.align-center {display:block; margin:1em auto; border:1px solid #dce0eb}
table { border-collapse:collapse; border:0; width:100% } td,th { padding:6px 10px; text-align:left;
border:0; border-bottom:1px solid #e1e4ed; vertical-align:top } pre,blockquote,th { background:#f3f5fa }
pre,blockquote { margin:1em 0; padding:12px 16px; border-left:3px solid #2441af; overflow:auto }
tt,pre {font-family:Consolas,monospace} tt { color:#006392 } .field-list {width:auto}
""", encoding="utf-8")
    render(read_circles((root / "logo.svg").read_text(encoding="utf-8")), 288).save(output / "logo.png")
    for name, shipped in DOCUMENTS.items():
        path = root / name
        (output / shipped).write_bytes(document_bytes(path))
        if not name.endswith(".rst"):
            continue
        rst = path.read_text(encoding="utf-8").replace("logo.svg", "logo.png")
        for target in DOCUMENTS:
            if target.endswith(".rst"):
                rst = rst.replace(target, target[:-4] + ".html")
        for image in re.findall(r"(?m)^\.\. image:: (docs/images/[\w/.-]+\.png)$", rst):
            (output / image).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(root / image, output / image)
        html = publish_string(rst, writer_name="html4css1", settings_overrides={
            "halt_level": 2, "file_insertion_enabled": False, "raw_enabled": False,
            "stylesheet_path": None, "stylesheet": "guide.css", "embed_stylesheet": False,
            "syntax_highlight": "none", "output_encoding": "utf-8"})
        (output / (name[:-4] + ".html")).write_bytes(html)
    return output


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--manual", action="store_true", help="make a separate illustrated reading copy")
    args = parser.parse_args()
    repository = Path(__file__).resolve().parents[1]
    print(manual(repository) if args.manual else package_release(repository))
