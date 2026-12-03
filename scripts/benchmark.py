#!/usr/bin/env python3
"""Time checkers with ultrafaster's benchmark method on the 141 conformance files."""

from __future__ import annotations

import argparse
import os
import statistics
import subprocess
import sys
import time
from pathlib import Path

import tomllib


def benchmark(
    command: list[str],
    *,
    directory: Path,
    environment: dict[str, str],
    warmups: int,
    runs: int,
    expected: int = 1,
) -> list[float]:
    def run_once() -> float:
        started = time.perf_counter_ns()
        result = subprocess.run(
            command,
            cwd=directory,
            env=environment,
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
        )
        elapsed_ms = (time.perf_counter_ns() - started) / 1_000_000
        if result.returncode != expected:
            raise RuntimeError(
                f"Expected exit status {expected}, got {result.returncode}: {result.stderr}"
            )
        return elapsed_ms

    for _ in range(warmups):
        run_once()
    return [run_once() for _ in range(runs)]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("conformance_root", type=Path)
    parser.add_argument("ultrafast_root", type=Path, help="ultrafast checkout, or - to skip it")
    parser.add_argument("executables", nargs="+", metavar="name=path[:status]")
    parser.add_argument("--runs", type=int, default=30)
    parser.add_argument("--warmups", type=int, default=5)
    arguments = parser.parse_args()

    root = arguments.conformance_root.resolve()
    with (root / "src" / "test_groups.toml").open("rb") as file:
        groups = tomllib.load(file)
    paths = sorted(
        path.name
        for pattern in ("*.py", "*.pyi")
        for path in (root / "tests").glob(pattern)
        if path.name.split("_")[0] in groups
    )

    results: list[tuple[str, list[float]]] = []
    if str(arguments.ultrafast_root) != "-":
        python_environment = os.environ.copy()
        python_environment["PYTHONPATH"] = str(arguments.ultrafast_root.resolve() / "src")
        results.append((
            "ultrafast",
            benchmark(
                [sys.executable, "-m", "ultrafast", "check", *paths],
                directory=root / "tests",
                environment=python_environment,
                warmups=arguments.warmups,
                runs=arguments.runs,
            ),
        ))
    for spec in arguments.executables:
        name, _, rest = spec.partition("=")
        path, _, status = rest.partition(":")
        results.append((
            name,
            benchmark(
                [str(Path(path).resolve()), "check", *paths],
                directory=root / "tests",
                environment=os.environ.copy(),
                warmups=arguments.warmups,
                runs=arguments.runs,
                expected=int(status or 1),
            ),
        ))

    width = max(len(name) for name, _ in results)
    for name, timings in results:
        print(
            f"{name + ':':<{width + 1}} {statistics.median(timings):8.3f} ms median "
            f"({min(timings):.3f} ms minimum)"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
