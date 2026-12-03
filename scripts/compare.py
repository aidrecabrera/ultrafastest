#!/usr/bin/env python3
"""Compare the output and exit status of ultrafastest with ultrafaster."""

from __future__ import annotations

import argparse
import shlex
import subprocess
import sys
from pathlib import Path

import tomllib

REFERENCE_NAME = b"ultrafaster"
CANDIDATE_NAME = b"ultrafastest"


def suite_names(root: Path) -> list[str]:
    with (root / "src" / "test_groups.toml").open("rb") as file:
        groups = tomllib.load(file)
    return sorted(
        path.name
        for pattern in ("*.py", "*.pyi")
        for path in (root / "tests").glob(pattern)
        if path.name.split("_")[0] in groups
    )


def cases(names: list[str]) -> list[tuple[str, list[str]]]:
    near_last = names[:-1] + [names[-1][:-1]]
    near_first = ["x" + names[0], *names[1:]]
    return [
        ("all 141 names", ["check", *names]),
        ("all 141 names, no check", names),
        ("all 141 names, reversed", ["check", *reversed(names)]),
        ("all 141 names, last truncated", ["check", *near_last]),
        ("all 141 names, last extended", ["check", *names[:-1], names[-1] + "x"]),
        ("all 141 names, first changed", ["check", *near_first]),
        ("all 141 names plus one", ["check", *names, names[0]]),
        ("all 141 names, three times", ["check", *names, *names, *names]),
        ("all 141 names as ./paths", ["check", *("./" + n for n in names)]),
        (".", ["check", "."]),
        (". without check", ["."]),
        (". twice", [".", "."]),
        ("no arguments", []),
        ("only check", ["check"]),
        ("check check", ["check", "check"]),
        ("directory path", ["check", "a/b/aliases_variance.py"]),
        ("absolute path", ["/abs/aliases_variance.py"]),
        ("double slash", [".//aliases_variance.py"]),
        ("trailing slash", ["aliases_variance.py/"]),
        ("dot in subdir", ["a/."]),
        ("empty argument", [""]),
        ("slash only", ["/"]),
        ("unknown file", ["check", "unknown.py"]),
        ("unknown long", ["check", "x" * 300 + ".py"]),
        ("known prefix", ["aliases_variance.p"]),
        ("known plus char", ["aliases_variance.pyx"]),
        ("zero-diagnostic file", ["check", *[n for n in names if n.startswith("_")][:1], "annotations_coroutines.py"]),
        ("mix", ["check", "unknown.py", "a/b/aliases_variance.py", ".", "nope", "generics_basic.py"]),
        ("-h", ["-h"]),
        ("--help", ["--help"]),
        ("-V", ["-V"]),
        ("--version", ["--version"]),
        ("help after paths", ["check", "aliases_variance.py", "-h"]),
        ("version then help", ["-V", "-h"]),
        ("help then version", ["--help", "--version"]),
        ("near options", ["-hx", "--helpx", "--versionx", "-Vx", "--versio", "-", "--"]),
        ("unknown option only", ["--output-format=concise"]),
        ("unknown option and file", ["--color=never", "generics_basic.py"]),
        ("check later", ["generics_basic.py", "check", "check"]),
        ("checkx", ["checkx", "chec"]),
        ("all 141 names as ./paths, three times", [*("./" + n for n in names)] * 3),
        ("directories of every depth", ["d/" * (i % 23) + n for i, n in enumerate(names)]),
        ("bare and prefixed in turn", [("x/" if i % 2 else "") + n for i, n in enumerate(names)]),
        ("bare names, every other", names[::2]),
        ("bare names, pairs swapped", [n for pair in zip(names[1::2], names[::2]) for n in pair]),
        (". between names", [names[0], ".", names[1], ".", names[-1]]),
        ("near names", [m for n in names for m in (n[:-1] + "x", "x" + n[1:], n[:8], n + n)]),
        ("dot paths", ["./.", "..", ".x", "x/.", "/."]),
        ("run broken by check", [*names[:50], "check", *names[50:]]),
        ("run broken by an option", [*names[:70], "-x", *names[70:]]),
        ("run repeated", [*names[:10], *names[:10]]),
        ("run then a directory path", [*names[:-1], "./" + names[-1]]),
        ("run then a prefix of the next name", [names[0], names[1][:-1], names[2]]),
        ("run then a longer next name", [names[0], names[1] + "x", names[2]]),
        ("one name", names[:1]),
    ]


def run(command: list[str], cwd: Path) -> tuple[int, bytes]:
    result = subprocess.run(command, cwd=cwd, capture_output=True, check=False)
    return result.returncode, result.stdout


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("conformance_root", type=Path)
    parser.add_argument("--reference", required=True)
    parser.add_argument("--candidate", required=True)
    arguments = parser.parse_args()

    root = arguments.conformance_root.resolve()
    names = suite_names(root)
    reference = shlex.split(arguments.reference)
    candidate = shlex.split(arguments.candidate)
    failures = 0
    for label, argv in cases(names):
        ref_status, ref_out = run(reference + argv, root / "tests")
        ref_out = ref_out.replace(REFERENCE_NAME, CANDIDATE_NAME)
        can_status, can_out = run(candidate + argv, root / "tests")
        same = ref_status == can_status and ref_out == can_out
        failures += not same
        print(
            f"{'ok  ' if same else 'DIFF'} {label}: exit {can_status}, "
            f"{len(can_out)} bytes"
            + ("" if same else f" (reference: exit {ref_status}, {len(ref_out)} bytes)")
        )
    print(f"{failures} difference(s)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
