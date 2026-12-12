#!/usr/bin/env python3
# Author: WaterRun
# Date: 2026-12-12
# File: context_files.py
# Description: Read the portable Context tree independently of yaca using the standard XML library on Python 2.7 and 3.

import os
import xml.etree.ElementTree as ET


# Enumerate saved conversations while checking that no obsolete session files are produced.
#@param data str Absolute path of a fresh test data folder.
#@return list Sorted paths of all saved XML documents.
#@effect Reads the scratch data tree.
#@error Raises if a JSON file appears anywhere in the test data.
def files(data):
    result = []
    for folder, dirs, names in os.walk(data):
        for name in names:
            assert not name.lower().endswith(".json"), name
            if name.lower().endswith(".xml"):
                result.append(os.path.join(folder, name))
    return sorted(result)


# Parse the full transcript directly from disk, independently of the model's compacted view.
#@param path str XML file path.
#@return list Message roles, text and result identifiers in fact order.
#@effect Reads an XML file produced by the test program.
#@error Raises for an incorrect schema, sequence or invalid XML syntax.
def messages(path):
    root = ET.parse(path).getroot()
    assert root.tag == "YacaContext" and root.get("schemaVersion") == "1.0.0"
    result = []
    for item in root.find("Facts"):
        assert item.tag == "Message" and int(item.get("seq")) == len(result) + 1
        result.append({"role": item.get("role"), "content": item.findtext("Content") or "",
                       "tool_call_id": item.findtext("CallId")})
    return result


# Create a single-message history fixture in a test workspace's drive mirror.
#@param data str Scratch folder for application data.
#@param workspace str Local Windows working directory.
#@param title str File stem and initial message.
#@return None No return value.
#@effect Creates the test mirror and one XML file.
#@error Propagates directory and file errors.
def fixture(data, workspace, title):
    drive, tail = os.path.splitdrive(workspace)
    folder = os.path.join(data, "CONTEXT", drive[0].upper(), tail.lstrip("\\"))
    if not os.path.isdir(folder):
        os.makedirs(folder)
    root = ET.Element("YacaContext", schemaVersion="1.0.0", generation="1")
    header = ET.SubElement(root, "Header")
    for key in ("Name", "Title"):
        ET.SubElement(header, key).text = title
    for key in ("CreatedAt", "UpdatedAt"):
        ET.SubElement(header, key).text = "2026-12-01T12:00:00Z"
    ET.SubElement(root, "Session", input="0", output="0")
    first = ET.SubElement(ET.SubElement(root, "Facts"), "Message", role="user", seq="1")
    ET.SubElement(first, "Content").text = title
    ET.SubElement(root, "ModelView")
    ET.ElementTree(root).write(os.path.join(folder, title + ".xml"), encoding="UTF-8", xml_declaration=True)
