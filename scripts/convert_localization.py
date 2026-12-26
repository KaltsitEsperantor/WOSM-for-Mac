#!/usr/bin/env python3
"""Convert WOSM WPF localization XAML resource dictionaries to JSON.

Usage: convert_localization.py <source Localization dir> <output dir>

Produces one <language>.json per Strings.<language>.xaml with a flat
{"key": "value"} object, preserving the keys and format placeholders.
"""
import json
import os
import sys
import xml.etree.ElementTree as ET

SYS_NS = "clr-namespace:System;assembly=mscorlib"
X_NS = "http://schemas.microsoft.com/winfx/2006/xaml"


def convert(xaml_path):
    tree = ET.parse(xaml_path)
    root = tree.getroot()
    strings = {}
    for child in root:
        if child.tag == "{%s}String" % SYS_NS:
            key = child.get("{%s}Key" % X_NS)
            if key is None:
                continue
            strings[key] = child.text or ""
    return strings


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 1
    src_dir, out_dir = sys.argv[1], sys.argv[2]
    os.makedirs(out_dir, exist_ok=True)
    for name in sorted(os.listdir(src_dir)):
        if not (name.startswith("Strings.") and name.endswith(".xaml")):
            continue
        lang = name[len("Strings."):-len(".xaml")]
        strings = convert(os.path.join(src_dir, name))
        out_path = os.path.join(out_dir, lang + ".json")
        with open(out_path, "w", encoding="utf-8") as fh:
            json.dump(strings, fh, ensure_ascii=False, indent=1, sort_keys=True)
            fh.write("\n")
        print("%-10s %4d keys -> %s" % (lang, len(strings), out_path))
    return 0


if __name__ == "__main__":
    sys.exit(main())
