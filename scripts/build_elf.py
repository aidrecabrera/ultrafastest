#!/usr/bin/env python3
"""Write the segment of a linked ultrafastest binary into a hand-built ELF file."""

from __future__ import annotations

import argparse
import os
import struct
from pathlib import Path
from typing import NamedTuple

PT_LOAD = 1
PT_GNU_STACK = 0x6474E551
PF_X, PF_W, PF_R = 1, 2, 4
ET_EXEC = 2
EV_CURRENT = 1
ELFCLASS64, ELFDATA2LSB, ELFOSABI_SYSV = 2, 1, 0
PAYLOAD_ALIGN = 16
BASE = 0x400000
EHDR = struct.Struct("<16sHHIQQQIHHHHHH")
PHDR = struct.Struct("<IIQQQQQQ")


class Segment(NamedTuple):
    machine: int
    payload: bytes
    entry_offset: int


def read_segment(path: Path) -> Segment:
    data = path.read_bytes()
    if data[:4] != b"\x7fELF" or data[4] != ELFCLASS64 or data[5] != ELFDATA2LSB:
        raise SystemExit(f"{path}: not a little-endian ELF64 file")
    (_, _, machine, _, entry, phoff, _, _, _, phentsize, phnum, *_) = EHDR.unpack_from(
        data
    )
    loads = []
    for index in range(phnum):
        p_type, p_flags, p_offset, p_vaddr, _, p_filesz, p_memsz, _ = PHDR.unpack_from(
            data, phoff + index * phentsize
        )
        if p_type == PT_LOAD:
            loads.append((p_flags, p_offset, p_vaddr, p_filesz, p_memsz))
    if len(loads) != 1:
        raise SystemExit(f"{path}: expected exactly one PT_LOAD, found {len(loads)}")
    flags, offset, vaddr, filesz, memsz = loads[0]
    if flags & PF_W or filesz != memsz:
        raise SystemExit(f"{path}: the segment must be read-only with no .bss")
    if not vaddr <= entry < vaddr + filesz:
        raise SystemExit(f"{path}: entry point outside the segment")
    if vaddr % PAYLOAD_ALIGN:
        raise SystemExit(f"{path}: segment start is not {PAYLOAD_ALIGN}-byte aligned")
    return Segment(machine, data[offset : offset + filesz], entry - vaddr)


def build(machine: int, payload: bytes, entry_offset: int, gnu_stack: bool) -> bytes:
    phnum = 2 if gnu_stack else 1
    header_size = EHDR.size + phnum * PHDR.size
    payload_offset = -(-header_size // PAYLOAD_ALIGN) * PAYLOAD_ALIGN
    total = payload_offset + len(payload)

    ident = b"\x7fELF" + bytes([ELFCLASS64, ELFDATA2LSB, EV_CURRENT, ELFOSABI_SYSV])
    e_entry = BASE + payload_offset + entry_offset
    e_phoff = EHDR.size
    e_shoff = e_flags = e_shentsize = e_shnum = e_shstrndx = 0
    ehdr = EHDR.pack(
        ident.ljust(16, b"\0"),
        ET_EXEC,
        machine,
        EV_CURRENT,
        e_entry,
        e_phoff,
        e_shoff,
        e_flags,
        EHDR.size,
        PHDR.size,
        phnum,
        e_shentsize,
        e_shnum,
        e_shstrndx,
    )
    phdrs = PHDR.pack(PT_LOAD, PF_R | PF_X, 0, BASE, BASE, total, total, 0x1000)
    if gnu_stack:
        phdrs += PHDR.pack(PT_GNU_STACK, PF_R | PF_W, 0, 0, 0, 0, 0, 16)
    image = ehdr + phdrs
    image += bytes(payload_offset - len(image))
    image += payload
    assert len(image) == total
    return image


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("linked", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument(
        "--no-gnu-stack",
        action="store_true",
        help="omit PT_GNU_STACK (saves 56 bytes; the stack may become executable)",
    )
    arguments = parser.parse_args()

    machine, payload, entry_offset = read_segment(arguments.linked)
    image = build(machine, payload, entry_offset, not arguments.no_gnu_stack)
    arguments.output.write_bytes(image)
    os.chmod(arguments.output, 0o755)
    print(f"Wrote {arguments.output}: {len(image)} bytes")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
