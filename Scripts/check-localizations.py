#!/usr/bin/env python3
"""Check the XLIFF files in Xcode's localization export without printing translated text."""

import argparse
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

# Keep argument indexes so translators can reorder substitutions with %2$@.
FORMAT_TOKEN = re.compile(r"%%|%(?:(\d+)\$)?((?:ll|l|z)?[diouxXfFeEgGcs@])")


def arguments(value):
    tokens = []
    for match in FORMAT_TOKEN.finditer(value):
        if match[0] != "%%":
            index, kind = match.groups()
            tokens.append((int(index) if index else len(tokens) + 1, kind))
    return sorted(tokens)


def check_export(path):
    checked = 0
    issues = []
    for file in ET.parse(path).getroot().findall("{*}file"):
        resource = file.get("original", path.name)
        for unit in file.findall(".//{*}trans-unit"):
            if unit.get("translate") == "no":
                continue
            checked += 1
            source_element = unit.find("{*}source")
            target_element = unit.find("{*}target")
            source = "".join(source_element.itertext()) if source_element is not None else ""
            target = "".join(target_element.itertext()) if target_element is not None else ""
            reason = None
            if not target.strip():
                reason = "missing translation"
            elif arguments(source) != arguments(target):
                reason = "format arguments differ"
            if reason:
                issues.append(f"{resource} / {unit.get('id')}: {reason}")
    return checked, issues


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export", type=Path, help="directory containing Xcode .xcloc packages")
    args = parser.parse_args()
    exports = sorted(args.export.rglob("*.xliff"))
    if not exports:
        parser.error(f"no XLIFF files found in {args.export}")

    failed = False
    for path in exports:
        checked, issues = check_export(path)
        print(f"{path.stem}: {checked - len(issues)}/{checked} passed", flush=True)
        for issue in issues:
            print(f"  {issue}", file=sys.stderr)
        failed |= not checked or bool(issues)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
