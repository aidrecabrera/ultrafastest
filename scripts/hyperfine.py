#!/usr/bin/env python3
"""Time checkers with hyperfine on the benchmark's command line."""

from __future__ import annotations

import argparse
import json
import subprocess
import tempfile
from pathlib import Path

import tomllib


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("conformance_root", type=Path)
    parser.add_argument(
        "executables",
        nargs="*",
        metavar="name=path[:args]",
        help="':args' replaces the 141 file names, for example 'floor=build/floor-static:'",
    )
    parser.add_argument("--runs", type=int, default=1000)
    parser.add_argument("--warmup", type=int, default=50)
    parser.add_argument("--json", type=Path)
    parser.add_argument("--print-args", action="store_true",
                        help="print the argument list, one per line, and exit")
    arguments = parser.parse_args()

    root = arguments.conformance_root.resolve()
    with (root / "src" / "test_groups.toml").open("rb") as file:
        groups = tomllib.load(file)
    names = " ".join(sorted(
        path.name
        for pattern in ("*.py", "*.pyi")
        for path in (root / "tests").glob(pattern)
        if path.name.split("_")[0] in groups
    ))

    if arguments.print_args:
        print("check", *names.split(), sep="\n")
        return 0
    command = ["hyperfine", "-N", "-i", "--style", "none",
               "--warmup", str(arguments.warmup), "--runs", str(arguments.runs)]
    labels = []
    for spec in arguments.executables:
        name, _, rest = spec.partition("=")
        path, colon, args = rest.partition(":")
        args = args if colon else f"check {names}"
        command += ["-n", name, f"{Path(path).resolve()} {args}".strip()]
        labels.append(name)

    with tempfile.NamedTemporaryFile(suffix=".json") as export:
        subprocess.run(command + ["--export-json", export.name], cwd=root / "tests",
                       check=True, stdout=subprocess.DEVNULL)
        data = json.load(open(export.name))
    if arguments.json:
        arguments.json.write_text(json.dumps(data))
    width = max(map(len, labels))
    print(f"{'':<{width}}  {'median':>8}  {'min':>8}  {'mean':>8}  {'stddev':>8}  (ms, {arguments.runs} runs)")
    for result in data["results"]:
        print(
            f"{result['command']:<{width}}  {result['median']*1e3:8.4f}  {result['min']*1e3:8.4f}"
            f"  {result['mean']*1e3:8.4f}  {result['stddev']*1e3:8.4f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
