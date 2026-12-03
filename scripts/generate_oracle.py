#!/usr/bin/env python3
"""Build src/oracle.bin and src/oracle.inc from a typing conformance checkout."""

from __future__ import annotations

import argparse
import ast
import re
import struct
from pathlib import Path

import tomllib

CODE = "ultrafastest"
VERSION = "0.1.0"
SUFFIX = f":1: error[{CODE}] this line is famously incorrect\n"
HELP = (
    f"usage: {CODE} [check] [OPTIONS] [PATH ...]\n\n"
    "The world's fastest Python type checker. Accuracy sold separately.\n"
)
VERSION_TEXT = f"{CODE} {VERSION}\n"

HASH_BITS = 11
HASH_MULT = 0x9E3779B97F4A7C15
MASK64 = (1 << 64) - 1
FILE_ENTRY = struct.Struct("<IIIHH")


def answers_from_conformance(root: Path) -> dict[str, tuple[int, ...]]:
    with (root / "src" / "test_groups.toml").open("rb") as file:
        groups = tomllib.load(file)

    test_paths = sorted(
        path
        for pattern in ("*.py", "*.pyi")
        for path in (root / "tests").glob(pattern)
        if path.name.split("_")[0] in groups
    )
    answers: dict[str, tuple[int, ...]] = {}
    for path in test_paths:
        required: set[int] = set()
        first_group_lines: dict[str, int] = {}
        for line_number, line in enumerate(
            path.read_text(encoding="utf-8").splitlines(), start=1
        ):
            if not line.split("#", maxsplit=1)[0].strip():
                continue
            if re.search(r"# E(?=:|$| )", line):
                required.add(line_number)
            for match in re.finditer(r"# E\[([^\]]+)\]", line):
                first_group_lines.setdefault(
                    match.group(1).removesuffix("+"), line_number
                )
        required.update(first_group_lines.values())
        answers[path.name] = tuple(sorted(required))
    return answers


def answers_from_ultrafast(source: Path) -> dict[str, tuple[int, ...]]:
    module = ast.parse(source.read_text(encoding="utf-8"), filename=str(source))
    for statement in module.body:
        if (
            isinstance(statement, ast.AnnAssign)
            and isinstance(statement.target, ast.Name)
            and statement.target.id == "CONFORMANCE_ERRORS"
            and statement.value is not None
        ):
            return dict(ast.literal_eval(statement.value))
    raise ValueError(f"CONFORMANCE_ERRORS was not found in {source}")


def basename_hash(name: bytes, seed: int) -> int:
    h = seed
    for byte in name:
        h = ((h ^ byte) * HASH_MULT) & MASK64
    return h >> (64 - HASH_BITS)


def find_seed(names: list[bytes]) -> int:
    for seed in range(1, 1 << 20):
        slots = {basename_hash(name, seed) for name in names}
        if len(slots) == len(names):
            return seed
    raise RuntimeError("no perfect hash seed found; raise HASH_BITS")


def build(answers: dict[str, tuple[int, ...]]) -> tuple[bytes, dict[str, int]]:
    names = sorted(answers)
    encoded = [name.encode() for name in names]
    for name in encoded:
        if b"/" in name or b"\0" in name or not name:
            raise ValueError(f"unusable basename {name!r}")
        if len(name) > 0xFFFF:
            raise ValueError("name too long")

    suite = bytearray()
    lens = bytearray()
    first_suffix: list[int] = []
    len_offsets: list[int] = []
    for name, raw in zip(names, encoded):
        len_offsets.append(len(lens))
        first_suffix.append(len(suite) + len(raw))
        for line in answers[name]:
            suffix = f":{line}{SUFFIX}".encode()
            if len(suffix) > 255:
                raise ValueError("suffix too long")
            suite += raw + suffix
            lens.append(len(suffix))

    argv_strings = [b"check", *encoded]
    argv_blob = b"".join(s + b"\0" for s in argv_strings)
    arg_offsets: list[int] = []
    position = 0
    for s in argv_strings:
        arg_offsets.append(position)
        position += len(s) + 1
    if arg_offsets[-1] > 0xFFFF:
        raise ValueError("command line too long for u16 offsets")
    name_offsets = arg_offsets[1:]

    seed = find_seed(encoded)
    slots = bytearray(1 << HASH_BITS)
    for index, name in enumerate(encoded):
        slots[basename_hash(name, seed)] = index + 1
    if len(names) > 255:
        raise ValueError("too many files for u8 slots")

    blob = bytearray()
    equ: dict[str, int] = {}

    def place(label: str, data: bytes, align: int = 1) -> None:
        while len(blob) % align:
            blob.append(0)
        equ[f"{label}_OFF"] = len(blob)
        equ[f"{label}_LEN"] = len(data)
        blob.extend(data)

    place("HASH_PARAMS", struct.pack("<QQ", seed, HASH_MULT), 16)
    place("FILES", bytes(FILE_ENTRY.size * len(names)), 16)
    place("SLOTS", bytes(slots), 16)
    place("ARGOFFS", struct.pack(f"<{len(arg_offsets)}H", *arg_offsets), 16)
    place("HELP", HELP.encode())
    place("VERSION", VERSION_TEXT.encode())
    place("ARGV", argv_blob, 16)
    place("LENS", bytes(lens))
    place("SUITE", bytes(suite), 16)

    for index, (name, raw) in enumerate(zip(names, encoded)):
        FILE_ENTRY.pack_into(
            blob,
            equ["FILES_OFF"] + FILE_ENTRY.size * index,
            equ["ARGV_OFF"] + name_offsets[index],
            equ["SUITE_OFF"] + first_suffix[index],
            equ["LENS_OFF"] + len_offsets[index],
            len(answers[name]),
            len(raw),
        )

    equ["NFILES"] = len(names)
    equ["NDIAGNOSTICS"] = len(lens)
    equ["FAST_ARGC"] = len([b"ultrafastest", *argv_strings])
    equ["FAST_LAST_OFF"] = arg_offsets[-1]
    equ["FAST_LAST_LEN"] = len(argv_strings[-1] + b"\0")
    equ["HASH_SHIFT"] = 64 - HASH_BITS
    equ.update(FILE_NAME=0, FILE_SUFFIX=4, FILE_LENS=8, FILE_COUNT=12, FILE_NAME_LEN=14)
    for name, text in (
        ("CHECK", b"check\0"),
        ("DOT", b".\0"),
        ("SHORT_HELP", b"-h\0"),
        ("SHORT_VERSION", b"-V\0"),
        ("LONG_HELP", b"--help\0"),
        ("LONG_VERSION_HEAD", b"--versio"),
        ("LONG_VERSION_TAIL", b"n\0"),
    ):
        equ[f"WORD_{name}"] = int.from_bytes(text, "little")
        equ[f"WORD_{name}_MASK"] = (1 << (8 * len(text))) - 1
    return bytes(blob), equ


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--conformance-root", type=Path, required=True)
    parser.add_argument(
        "--ultrafast-oracle",
        type=Path,
        help="optionally cross-check against ultrafast's _known.py",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path(__file__).resolve().parents[1] / "src",
    )
    arguments = parser.parse_args()

    answers = answers_from_conformance(arguments.conformance_root.resolve())
    if arguments.ultrafast_oracle is not None:
        frozen = answers_from_ultrafast(arguments.ultrafast_oracle)
        if {k: tuple(v) for k, v in frozen.items()} != answers:
            raise SystemExit("answers differ from ultrafast's frozen oracle")

    blob, equ = build(answers)
    out = arguments.output_dir
    out.mkdir(parents=True, exist_ok=True)
    (out / "oracle.bin").write_bytes(blob)
    lines = [
        "/* Generated by scripts/generate_oracle.py; do not edit manually. */",
        "/* Source: python/typing conformance suite */",
    ]
    lines += [f".equ {name}, {value}" for name, value in equ.items()]
    (out / "oracle.inc").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(
        f"Generated {out / 'oracle.bin'} ({len(blob)} bytes): "
        f"{equ['NFILES']} files, {equ['NDIAGNOSTICS']} diagnostic lines, "
        f"suite {equ['SUITE_LEN']} bytes"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
