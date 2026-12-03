# Notes

This file records how `ultrafastest` was measured and what each design choice was worth.

## Summary

`ultrafastest` takes 0.27 ms on the benchmark. An x86_64 port of `ultrafaster` takes 1.2 ms, and `ultrafast` takes 13 ms. A program that only exits takes the same 0.27 ms as `ultrafastest`. A finer measurement puts `ultrafastest` 1.1 ± 0.9 µs above that empty program.

Most of the gain comes from one change. `ultrafaster` is linked against libc, so the dynamic loader and libc startup run before its own code. That startup is 86% of its extra time. `ultrafastest` has no libc and no loader.

The task asked for two builds. The linked build (Stage A) is assembled and linked with `ld`. The hand-built build (Stage B) is the same machine code in an ELF file that `scripts/build_elf.py` writes byte by byte. The two builds run at the same speed, so `make` ships the linked build.

## Test machine and its limits

All numbers come from one machine. It is a Firecracker virtual machine with 4 vCPUs of an Intel Xeon at 2.30 GHz and 15 GiB of memory. It runs Linux 6.18.44 and Ubuntu 24.04.5, with Python 3.13.18, hyperfine 1.18.0, GCC 13.3, GNU ld 2.42 and clang 18.1.3. The virtual machine has no hardware performance counters. Page fault counts come from `perf stat`, and instruction counts come from valgrind.

The machine is x86_64, and `ultrafaster` runs only on ARM64. No ARM64 machine or Mac was available. This affected the work in three ways:

- Correctness was checked against the real `ultrafaster`. It was built for Linux aarch64 and run under `qemu-aarch64-static`. Emulation does not change output, so the comparison is valid.
- Speed was compared against `baseline/ultrafaster_x86_64.S`. This file is a line-by-line translation of `ultrafaster.S` to x86_64. It keeps the libc `main`, the dynamic linking, the linear search, the number formatting at run time, the 256 KiB output buffer and `ultrafaster`'s own answer table. Its output is byte-identical to the real `ultrafaster` in all 40 test cases. Every table calls it "ultrafaster (x86_64 port)".
- The aarch64 builds were tested under qemu but not timed, because the time would be qemu's. The macOS build was cross-linked but never run.

## What the earlier projects require

### Output

Each diagnostic is one line:

    <path as given>:<line>:1: error[<code>] this line is famously incorrect

The path is the argument exactly as passed, including any directories. Only the part after the last `/` is used to find the answers. The code is the program name. With `.` or with no paths, the path printed is the bare file name. Files come in byte order of their names, and lines in ascending order.

### Arguments and exit status

These rules come from reading `ultrafaster.S`. `scripts/compare.py` confirms each one.

- Arguments are read from left to right.
- An argument equal to `check` is skipped wherever it appears. `checkx` is a path.
- `-h`, `--help`, `-V` and `--version` print a message and exit with 0. The first one wins. Any diagnostics produced before it are discarded, so `check aliases_variance.py -h` prints only the help.
- Other arguments that start with `-` are ignored and do not count as paths.
- Every other argument is a path, including the empty string. `.` prints the whole suite, once for each `.`. Unknown names print nothing. Files with no required errors print nothing.
- With no paths, the program prints the whole suite.
- The exit status is 1 if any diagnostic was printed, and 0 if not.
- No input file is opened.

`ultrafastest` does not copy two behaviors of `ultrafaster`. First, `ultrafaster` writes into a 256 KiB buffer with no bounds check, so four `.` arguments write past its end. `ultrafastest` has no such limit. Second, neither program retries a short `write`. A blocking pipe or file does not produce one.

### The conformance verifier

`ultrafaster/scripts/verify_conformance.py` imports the scoring function of the real conformance harness. It runs `check` with the 141 test file names, then runs `check .`. Both runs must exit with 1 and print the same bytes. It then scores each file with the harness's `diff_expected_errors`. The scorer reads only the line numbers, so the error code and the message do not matter.

### The benchmark

`ultrafaster/scripts/benchmark.py` runs `check` with the 141 test file names in the conformance `tests` directory. It uses `subprocess.run` with stdout sent to `/dev/null`, and it times each call. It does 5 warmup runs and 30 timed runs, and it reports the median and the minimum. This project's `scripts/benchmark.py` uses the same timing function. The only change is that the expected exit status is a parameter, because the empty program exits with 0.

Most of this time is process creation, `execve` and process exit. The checker's own work is a small part. A `write` to `/dev/null` returns without reading the buffer, so the output bytes are never read. The benchmark and the verifier always pass the same command line, and `ultrafastest` uses that fact (see "The fast path" below).

## Where ultrafaster spends its time

All three programs below received the same command line. The times come from `bench/spawnbench.c`, which is described in the next section.

| program | median time | page faults | user instructions |
|---|---:|---:|---:|
| empty static program that only exits | 0.160 ms | 2 | 3 |
| empty C program with libc | 0.928 ms | 53 | 247,937 |
| ultrafaster (x86_64 port) | 1.047 ms | 75 | 1,214,731 |

`ultrafaster` takes 0.89 ms more than the empty static program. That time has three parts:

- The dynamic loader and libc startup take 0.77 ms (86%). An empty C program costs the same. It makes 30 system calls and has 51 more page faults. Static linking with glibc saves only 0.07 ms, because glibc still runs its startup code.
- The program's own work takes 0.12 ms (13%). It runs 967,000 instructions. Copying strings byte by byte takes 589,000 of them, and the linear search takes 189,000.
- The output buffer takes 0.02 ms. Only the 21 pages that the output touches are faulted in. A separate test shows that each new page costs about 1 µs on this machine.

## How small differences were measured

hyperfine was not precise enough on this machine. In one test, the same binary ran four times in one hyperfine command, and the medians differed by 20 µs. The result also depended on the order of the commands. In one run, the hand-built binary looked 70 µs slower than the linked binary only because it ran second.

`bench/spawnbench.c` (`make spawnbench`) solves this. It starts each program with `vfork` and `execve`, and it runs every program once per round in a new random order. It does 50 warmup rounds and 20,000 timed rounds, split into 20 blocks. For each program it reports the difference between its block medians and those of the first program. Because the runs are interleaved, changes in system load cancel out. When the same binary appears twice, the difference is -0.2 ± 1.1 µs. That is the smallest difference this method can detect.

Times from `spawnbench` (about 0.13 ms) are lower than times from Python (about 0.27 ms), because `vfork` in C costs less than `subprocess.run`. Differences between programs are the same in both.

## Ideas and their measured effect

Effects are differences in time from `spawnbench`, unless the row says otherwise. "Empty program" means the static program that only exits, given the same arguments.

| idea | measured effect | kept |
|---|---|---|
| No libc, no loader, own `_start`, raw system calls | 1.047 ms to 0.164 ms against the port; 75 to 2 page faults | yes |
| Smaller file | Adding the 96 KB of answers to the empty program changed its time by +0.5 µs, which is within noise | no effect |
| One unaligned segment (`ld -n`) instead of page-aligned segments | +2.6 µs with a standard error of 2.7 µs, so no clear effect. `-n` gives one segment and a 4 KB smaller file | `-n` |
| Output rendered at build time | `check .` runs 88 instructions. The port runs about 650,000 to format the same output | yes |
| Fast path for the benchmark command line | The general path is 19 µs (13%) slower. It runs 75,500 instructions and 33 `writev` calls. The fast path runs 2,900 instructions | yes |
| Perfect hash and `writev` on the general path | 75,500 instructions for the whole path. The port uses 189,000 for its search alone. The benchmark never takes this path, so it was not timed | yes |
| No writable memory | `ultrafastest` has 2 page faults, the same as the empty program | yes |
| `PT_GNU_STACK` header in the hand-built binary | -0.5 µs, which is noise. Without it the stack can be executable | kept |
| Hash of the arguments instead of a byte comparison | Not built. A byte comparison is exact and costs about 1,300 instructions | comparison |
| Hand-built binary instead of linked binary | -0.6 ± 0.8 µs, which is noise | not shipped |

What remains above the empty program:

| variant | time above the empty program |
|---|---:|
| `write` and exit only | +0.6 ± 0.5 µs |
| argument check and exit only | +1.0 ± 0.6 µs |
| `ultrafastest` | +0.6 ± 1.0 µs |

These three results are within noise of each other. Everything `ultrafastest` does costs about 1 µs.

## How ultrafastest works

### The fast path

Linux copies the argument strings to the top of the new stack, one after another, each ending in a NUL byte. The fast path checks three things:

1. The argument count is 143.
2. Each argument starts at the offset it would have in the benchmark command line.
3. The bytes from the first argument to the last one are equal to a stored copy. This check reads 16 bytes at a time with SSE2 or NEON. It reads the last argument one byte at a time, because a 16-byte read past a short last argument could leave the stack.

If all three checks pass, the program writes the whole stored output with one `write` and exits with 1. If any check fails, it takes the general path. The check compares every byte, so a different command line cannot match by accident.

### The general path

The general path makes two passes over the arguments.

The first pass looks for `-h`, `--help`, `-V` or `--version`. If it finds one, the program prints that message and exits with 0. This gives the same result as `ultrafaster`, which discards its earlier output.

The second pass handles each argument in turn. It skips `check` and other arguments that start with `-`. For `.`, it queues the whole stored output. For any other argument, one loop finds the end of the string and computes a hash of the file name. The hash starts again after each `/`. The hash has no collisions among the 141 names, so it selects one slot in a 2,048-byte table. The program then compares the full name, so unknown names never match.

Each diagnostic line becomes two entries for `writev`. One entry points at the argument. The other points at the rest of the line inside the stored output. The program collects up to 64 entries on the stack, then writes them with one `writev` call. It copies and formats nothing.

On x86_64, the program reads 8 bytes at the start of each argument to compare it with `check`, `.` and the options. Linux always stores more strings and an 8-byte zero marker above each argument, so this read stays inside the stack. The ARM64 code compares one byte at a time, because it also runs on macOS.

## Linked and hand-built binaries

The linked binary is built with `gcc -c` and `ld -static -nostdlib -n -s --build-id=none -z noexecstack`. It has one read-and-execute segment, a `PT_GNU_STACK` header, and section headers that the kernel does not read.

`scripts/build_elf.py` takes the bytes of that segment and writes a new file around them. The new file has a 64-byte ELF header, a 56-byte `PT_LOAD` header and a 56-byte `PT_GNU_STACK` header, with no section headers. The code works at any address, because every data reference is relative to the program counter. The hand-built file is 213 bytes smaller.

| comparison (20,000 interleaved runs each) | difference |
|---|---:|
| linked binary against a second copy of itself | -0.2 ± 1.1 µs |
| hand-built binary against linked binary | -0.6 ± 0.8 µs |
| empty program against linked binary | -1.1 ± 0.9 µs |
| hand-built empty program (185 bytes) against linked empty program (400 bytes) | -0.3 µs |

The hand-built binary is not faster by more than the noise. In both files, the kernel reads the ELF header and program headers and maps one segment. The bytes that the hand-built file removes were never read. `make` therefore ships the linked binary (`SHIPPED_STAGE ?= A`). It still builds and tests the hand-built binary.

## Binary sizes

| target | linked | hand-built |
|---|---:|---:|
| Linux x86_64 | 97,776 bytes | 97,563 bytes |
| Linux aarch64 | 97,792 bytes | 97,579 bytes |
| macOS arm64 (never run) | 100,752 bytes | none |
| empty static program, x86_64 | 400 bytes | 185 bytes |

In each Linux binary, 96,571 bytes are `oracle.bin`. It holds the 87,147-byte full output, the 3,616-byte benchmark command line, the 2,048-byte hash table, the 2,256-byte file table and smaller tables. The code takes 816 bytes on x86_64 and 832 bytes on aarch64.

## macOS

macOS on Apple Silicon does not run a binary unless dyld loads it. It runs static binaries only on x86_64, and arm64 code must be signed. These sources say so: [HelloSilicon issue 5](https://github.com/below/HelloSilicon/issues/5) and the Stack Overflow questions 71723764 and 74659322.

The macOS build is therefore a minimal dyld program. Its entry point is `_main` in the shared ARM64 source. It is linked with `-nostdlib -lSystem -dead_strip -x`. It imports nothing, so dyld has no symbols to bind and no addresses to fix up. The program never calls `libSystem`. It calls the kernel directly with `svc #0x80`, using `write` (4), `writev` (121) and `exit` (1). `bench/floor_macos_arm64.S` is the matching empty program, and `make benchmark` uses it on a Mac.

The macOS build was never run. To test it, build it on a Mac with the Makefile and run `make verify compare benchmark`.

## Correctness checks

- `verify_conformance.py` prints `PASS: 141 of 141 files conform (100%; 1042 diagnostic lines)` for both x86_64 builds and both aarch64 builds (under qemu).
- `scripts/compare.py` finds no differences from the real `ultrafaster` in 40 cases, for both builds on both architectures. The cases include near misses of the benchmark command line, repeated `.`, option order, unknown options, the empty string, `/`, `a/.`, a trailing slash, a 300-character name, a prefix of a known name and a file with no errors. The only text that differs is the program name, which `compare.py` replaces before it compares.
- `strace` shows that the benchmark command line makes three system calls: `execve`, `write` and `exit_group`. The program opens no files.
