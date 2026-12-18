#!/usr/bin/env python3
"""Check that sibling Gleam packages pin shared dependencies identically.

Constraints for the same dependency name must match exactly across every source gleam.toml under apps/ and packages/, so sibling packages cannot drift onto different library versions. Path dependencies are skipped, as they carry no version, and build directories are never read.
"""

import re
import sys
from collections import defaultdict
from pathlib import Path

CONSTRAINT = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*) = "([^"]+)"')


def package_files(root):
    files = set()
    files.update(root.glob("apps/*/gleam.toml"))
    files.update(root.glob("apps/*/*/gleam.toml"))
    files.update(root.glob("packages/*/gleam.toml"))
    return sorted(files)


def dependencies_of(toml):
    section = ""
    for line in toml.read_text().splitlines():
        stripped = line.strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            section = stripped.strip("[]")
            continue
        if section in ("dependencies", "dev_dependencies"):
            match = CONSTRAINT.match(stripped)
            if match:
                yield match.group(1), match.group(2)


def collect(root):
    by_name = defaultdict(dict)
    for toml in package_files(root):
        for name, constraint in dependencies_of(toml):
            by_name[name].setdefault(constraint, []).append(str(toml))
    return by_name


def main():
    root = Path(__file__).resolve().parent.parent
    problems = []
    for name, variants in sorted(collect(root).items()):
        if len(variants) > 1:
            problems.append(name)
            print(f"{name}: conflicting constraints")
            for constraint, files in sorted(variants.items()):
                print(f"  {constraint} ({len(files)} files)")
    if problems:
        return 1
    print("All shared dependency constraints match")
    return 0


if __name__ == "__main__":
    sys.exit(main())
