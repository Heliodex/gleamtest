#!/usr/bin/env python3
"""Check that no comment sentence is hard-wrapped over several lines. A following comment line is allowed after a full stop, a semicolon, or a colon, and after a blank comment line. Any other continuation is reported. Run with no arguments to check the app sources, or pass explicit files to check instead."""

import re
import sys
from pathlib import Path

GLEAM = re.compile(r"^(\s*)(////|///|//) ?(.*)$")
SHELL = re.compile(r"^(\s*)(#) ?(.*)$")


def comment_lines(path, lines):
    pattern = SHELL if path.suffix == ".sh" else GLEAM
    for number, line in enumerate(lines, start=1):
        if number == 1 and line.startswith("#!"):
            continue
        match = pattern.match(line)
        if match:
            yield number, match.group(1), match.group(2), match.group(3)


def check(path):
    problems = []
    previous = None
    for number, indent, marker, content in comment_lines(
        path, path.read_text().splitlines()
    ):
        text = content.strip()
        if previous is not None and text:
            prev_number, prev_indent, prev_marker, prev_text = previous
            same_block = indent == prev_indent and marker == prev_marker
            if same_block and prev_text and not prev_text.endswith((".", ";", ":")):
                problems.append((prev_number, path))
        previous = (number, indent, marker, text) if text else None
    return problems


def main(argv):
    if len(argv) > 1:
        files = [Path(arg) for arg in argv[1:]]
    else:
        # Default roots are relative to this script, so the checker runs from any working directory.
        app_root = Path(__file__).resolve().parent.parent
        files = []
        for root in ("client", "shared", "server"):
            base = app_root / root
            for folder in ("src", "test"):
                files.extend(sorted((base / folder).glob("*.gleam")))
        files.extend([app_root / "dev.sh", app_root / "all.sh"])

    problems = []
    for path in files:
        if path.is_file():
            problems.extend(check(path))

    for number, path in problems:
        print(f"{path}:{number}: comment sentence is hard-wrapped")
    if problems:
        return 1
    print("No hard-wrapped comment sentences found")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
