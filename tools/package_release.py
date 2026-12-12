#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: package_release.py
# Description: Render the optional offline manuals. Delegate legacy staging invocations to the Lua build host.

import argparse
import subprocess
import re
import shutil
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
    if args.manual:
        print(manual(repository))
    else:
        subprocess.check_call([str(repository / "build/host/lua.exe"), "tools/package_release.lua"], cwd=str(repository))
