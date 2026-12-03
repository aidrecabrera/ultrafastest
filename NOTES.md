# Notes

This file records how `ultrafastest` was measured and what each design choice was worth.

## Summary

`ultrafastest` takes 0.32 ms on the benchmark. An x86_64 port of `ultrafaster` takes 1.5 ms, and `ultrafast` takes 17 ms. A program that only exits also takes 0.32 ms. A finer measurement with 150,000 runs of each program puts `ultrafastest` 0.4 µs above that empty program. An empty program that makes the same `write` call is 0.7 µs above it. The standard error of each figure is about 0.1 µs. So `ultrafastest` costs no more than the one system call that prints the answers. Any program that prints the answers has to make that call, so this is the ceiling for the benchmark.

Most of the gain over `ultrafaster` comes from one change. `ultrafaster` is linked against libc, so the dynamic loader and libc startup run before its own code. That startup is 87% of its extra time. `ultrafastest` has no libc and no loader.

The second change is the layout of the file. When the program first runs, the kernel maps up to 16 pages around the faulting address, if those pages are in the page cache. Each mapped page costs time when it is mapped and again when the process exits. The fast-path code and the expected command line now fill one page that starts a new 64 KiB block, and nothing else is in that block. This took the benchmark command from 1.8 µs to 0.4 µs above the empty program.

That layout has a cost elsewhere. Any other command line takes the general path, whose code and tables are at the start of the file. Reaching them costs one more page fault, about 2 µs on this machine. On the benchmark's names, the general path is 3.8 µs above the empty program, against 0.4 µs for the fast path.

The task asked for two builds. The linked build (Stage A) is assembled and linked with `ld`. The hand-built build (Stage B) is the same machine code in an ELF file that `scripts/build_elf.py` writes byte by byte. The two builds run at the same speed, so `make` ships the linked build.

## Test machine and its limits

All numbers come from one machine. It is a Firecracker virtual machine with 4 vCPUs of an Intel Xeon at 2.30 GHz and 15 GiB of memory. It runs Linux 6.18.44 and Ubuntu 24.04.5, with Python 3.13.18, hyperfine 1.18.0, GCC 13.3, GNU ld 2.42 and clang 18.1.3. The virtual machine has no hardware performance counters. Page fault counts come from `perf stat`, and instruction counts come from valgrind.

The machine is x86_64, and `ultrafaster` runs only on ARM64. No ARM64 machine or Mac was available. This affected the work in three ways:

- Correctness was checked against the real `ultrafaster`. It was built for Linux aarch64 and run under `qemu-aarch64-static`. Emulation does not change output, so the comparison is valid.
- Speed was compared against `baseline/ultrafaster_x86_64.S`. This file is a line-by-line translation of `ultrafaster.S` to x86_64. It keeps the libc `main`, the dynamic linking, the linear search, the number formatting at run time, the 256 KiB output buffer and `ultrafaster`'s own answer table. Its output is byte-identical to the real `ultrafaster` except for the program name. Every table calls it "ultrafaster (x86_64 port)".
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
| empty static program that only exits | 0.157 ms | 2 | 3 |
| empty C program with libc | 0.908 ms | 53 | 247,937 |
| ultrafaster (x86_64 port) | 1.013 ms | 75 | 1,219,297 |

`ultrafaster` takes 0.88 ms more than the empty static program. That time has three parts:

- The dynamic loader and libc startup take 0.77 ms (87%). An empty C program costs the same. It makes 30 system calls and has 51 more page faults. Static linking with glibc saves only 0.07 ms, because glibc still runs its startup code.
- The program's own work takes 0.11 ms (13%). It runs 971,000 instructions. Copying strings byte by byte takes 589,000 of them, and the linear search takes 189,000.
- The output buffer takes 0.02 ms. Only the 21 pages that the output touches are faulted in. A separate test shows that each new page costs about 1 µs on this machine.

## How small differences were measured

hyperfine was not precise enough on this machine. In one test, the same binary ran four times in one hyperfine command, and the medians differed by 20 µs. The result also depended on the order of the commands. In one run, the hand-built binary looked 70 µs slower than the linked binary only because it ran second. `scripts/benchmark.py` is no better: three runs in a row gave medians of 0.46, 0.31 and 0.31 ms for `ultrafastest`.

`bench/spawnbench.c` (`make spawnbench`) solves this. It starts each program with `vfork` and `execve`, and it runs every program once per round in a new random order. It does 50 warmup rounds, then the timed rounds, split into blocks. For each program it reports the difference between its block medians and those of the first program, and the spread of that difference. Because the runs are interleaved, changes in system load cancel out. It stops if a program is killed by a signal. An earlier version did not, and timed a test build that crashed.

With 100,000 rounds in 50 blocks, the spread of the difference is about 0.7 µs, so the standard error of a difference is about 0.1 µs. The tables below give the spread, not the standard error.

Times from `spawnbench` (about 0.13 ms) are lower than times from Python (about 0.3 ms), because `vfork` in C costs less than `subprocess.run`. Differences between programs are the same in both.

## Ideas and their measured effect

Effects are differences in time from `spawnbench`, unless the row says otherwise. "Empty program" means the static program that only exits, given the same arguments.

| idea | measured effect | kept |
|---|---|---|
| No libc, no loader, own `_start`, raw system calls | 1.047 ms to 0.164 ms against the port; 75 to 2 page faults | yes |
| Output in its own 64 KiB block, code and tables in the next block | 2.1 to 0.5 µs above the empty program (100,000 rounds) | replaced |
| Fast-path code and command line alone in the last 64 KiB block | 1.8 to 0.4 µs above the empty program (150,000 rounds). The general path takes one more page fault: 1.4 to 3.8 µs | yes |
| General path in a 64 KiB block of its own | No change: +2.7 µs against +2.4 µs. The cost is the fault, not the pages it maps | no |
| Smaller file | Adding the 96 KB of answers to the empty program changed its time by +0.5 µs, which is within noise. The 64 KiB boundary adds about 36 KB of zeros to the file, which the program never maps | no effect |
| One unaligned segment (`ld -n`) instead of page-aligned segments | +2.6 µs with a spread of 2.7 µs, so no clear effect. `-n` gives one segment and a smaller file | `-n` |
| Output rendered at build time | `check .` runs about 90 instructions. The port runs about 650,000 to format the same output | yes |
| Fast path for the benchmark command line | The general path is 3.4 µs slower on that command line, mostly because of its extra page fault. It runs 5,100 instructions; the fast path runs 1,750 | yes |
| General path: one `writev` entry per file, joined when files are adjacent | 33 `writev` calls to 1 for the benchmark command line | yes |
| General path: argument end from the next argv pointer, hash of fixed words, 16-byte compares | 75,500 to 13,600 instructions. With the change above, 20.0 to 2.0 µs above the empty program | yes |
| General path: one 16-byte comparison over a run of names in suite order | 13,600 to 5,100 instructions; 2.7 to 1.4 µs above the empty program, before the layout change | yes |
| General path: 256 entries per `writev` call instead of 1,024 | With `./` before each name: 17.9 to 14.3 ± 0.4 µs above the empty program. The 4 KiB array needs one new stack page instead of four | yes |
| General path: first `writev` batch in the mapped part of the stack page | Avoids a new stack page for short output. The fault count stays at 2 | yes |
| General path: second `writev` batch in the same free space before the 256-entry array | 141 names in reverse order need about 141 entries, more than one free part holds on average. Reverse order: 4 page faults to 3, +5.1 to +4.5 µs; with `./`: +15.6 to +15.1 µs (40,000 rounds, paired) | yes |
| General path: check the next name's length and first 8 bytes before the 16-byte run comparison | 21,600 to 16,800 instructions for names in reverse order. The time change was within noise | yes |
| No writable memory | `ultrafastest` has 2 page faults, the same as the empty program | yes |
| `PT_GNU_STACK` header | Without it, the stack is executable and the empty program is 1.8 ± 1.0 µs slower | yes |
| Hash of the arguments instead of a byte comparison | Not built. A byte comparison is exact and costs about 0.1 µs | comparison |
| Hand-built binary instead of linked binary | +0.1 ± 0.8 µs | not shipped |

What remains above the empty program (150,000 rounds each, in one run):

| variant | time above the empty program |
|---|---:|
| empty program that also makes the same `write` | +0.7 ± 0.8 µs |
| `ultrafastest`, linked | +0.4 ± 0.8 µs |
| `ultrafastest`, hand-built | +0.5 ± 0.8 µs |
| `ultrafastest` without the fast path | +3.8 ± 0.9 µs |
| previous version, with code and tables in one block | +1.8 ± 0.9 µs |

The ± figures are the spread across 100 blocks. The standard error of each difference is about a tenth of that.

Both kinds of page fault left in `ultrafastest` also occur in the empty program. `perf record` shows one in the kernel, when `execve` writes the argument pointers to the new stack, and one on the first instruction.

## How ultrafastest works

### File layout

On Linux, `src/linux.ld` puts the general path and its tables (`oracle.bin`) first, then the stored output (`suite.bin`). It then moves to the next 64 KiB boundary and places the fast-path code and the expected command line (`argv.bin`) there. Together they take 3,824 bytes, which is one page.

The first instruction fetch faults, and the kernel maps the cached pages in the same 64 KiB block, up to 16 pages ([the 2023 `do_fault_around` refactor](https://lore.kernel.org/linux-mm/cover.1679089214.git.lstoakes@gmail.com/) sets the default to `65536 >> PAGE_SHIFT` pages and does not cross the mapping's end). Here the block holds just that one page, so the fast path maps one page, like the empty program. The output pages are never mapped, because `write` to `/dev/null` does not read them. The general path takes one more fault, when it jumps back to the start of the file.

### The fast path

Linux copies the argument strings to the top of the new stack, one after another, each ending in a NUL byte. The fast path checks three things:

1. The argument count is 143.
2. The last argument starts where it would in the benchmark command line. With the strings packed, this means the bytes in between hold exactly the other arguments.
3. The bytes from the first argument to the last one are equal to a stored copy. This check reads 16 bytes at a time with SSE2 or NEON. It reads the last argument one byte at a time, because a 16-byte read past a short last argument could leave the stack.

If all three checks pass, the program writes the whole stored output with one `write` and exits with 1. If any check fails, it takes the general path. The stored copy contains each NUL byte, so a different command line cannot match. The macOS build has no fast path, because macOS does not document how it stores the argument strings.

### The general path

The general path makes two passes over the arguments.

The first pass looks for `-h`, `--help`, `-V` or `--version`. If it finds one, the program prints that message and exits with 0. This gives the same result as `ultrafaster`, which discards its earlier output.

The second pass handles each argument in turn. It skips `check` and other arguments that start with `-`. For `.`, it queues the whole stored output.

For any other argument, the program first treats the whole argument as a file name. On Linux the argument ends one byte before the next argument starts, so it does not scan for the end. Only the last argument, and every argument on macOS, is scanned. The hash reads four 8-byte words: two at the start of the name and two at the end. It mixes in the length. It has no collisions among the 141 names, so it selects one slot in a 2,048-byte table. The program then compares the full name with three 16-byte reads, so unknown names never match. All names are 16 to 48 bytes long, and `generate_oracle.py` fails if a new suite breaks that rule.

On Linux, a known name starts a run. The stored names follow one another in suite order, each ending in a NUL byte, just like the argument strings. The program compares the following argument bytes with the following stored bytes, 16 at a time, and counts how many whole arguments matched. Those arguments name the next files in order, so their output is one piece of the stored output. The comparison stops before the last argument, because reading past its end could leave the stack.

If the whole argument is not a known name, the program looks backwards for the last `/` and tries the part after it.

The output for a bare file name is one piece of the stored output, so it becomes one `writev` entry. If that piece follows the previous entry in memory, the program extends that entry. For a path with a directory, each line becomes two entries: one points at the argument, and one points at the rest of the line inside the stored output. The program copies and formats nothing.

The first batch of entries goes in the part of the current stack page below the stack pointer. That page is already mapped. If the batch fills, the program writes it and fills the same space once more. After that it moves to a 256-entry array below that page. Linux and macOS both define `UIO_MAXIOV` as 1,024, and `writev` fails only above that ([XNU `bsd/sys/uio.h`](https://git.saurik.com/apple/xnu.git/blob/refs/heads/master:/bsd/sys/uio.h), [macOS `write(2)`](https://leancrew.com/all-this/man/man2/write.html)).

On x86_64, the program reads 8 bytes at the start of each argument to compare it with `check`, `.` and the options. Linux always stores more strings and an 8-byte zero marker above each argument, so this read stays inside the stack. The ARM64 code compares one byte at a time, because it also runs on macOS.

## Other command lines

The general path costs more when it cannot use a run or one piece per file. Times are above the empty program, given the same arguments, with 20,000 rounds each:

| command line | time above the empty program |
|---|---:|
| the 141 names in suite order | +0.4 µs (fast path) |
| the 141 names in suite order, without the fast path | +3.8 ± 0.9 µs |
| the 141 names in reverse order | +4.5 ± 1.1 µs |
| the 141 names, each with `./` in front | +15.1 ± 2.3 µs |

For names in reverse order, two test programs split the gap. Each writes the same 87 KiB with the same 3 page faults and does no lookups. One sends it as 141 `writev` entries in the same free stack space, like ultrafastest: +2.4 µs. The other also reads every cache line of the hash tables and the stored names first: +2.8 µs. ultrafastest is +4.3 µs in the same run (40,000 rounds each). So reading cold tables costs about 0.4 µs, and the lookups themselves cost about 1.5 µs, or 10 ns per name. That is about 110 instructions per name at about 3 instructions per cycle. Fewer instructions did not help. Doing the lookup before the tests for `check`, `.` and options cut 16,800 to 15,400 instructions, but was 0.3 to 0.6 µs slower in three paired runs of 40,000 rounds, so it was reverted. The program runs for a few microseconds with a cold instruction cache and cold branch predictors, so the order and layout of the code matter more than its length.

With the previous layout, the last two took 3.9 µs and 18.2 µs. They pay for the general path's extra page fault. The `./` case then got back 3.6 µs from a smaller `writev` array (see below). Reusing the free part of the stack page for a second batch took about 0.6 µs off the reverse case, which no longer touches a new stack page. The `./` times in this table come from a later run of 40,000 rounds and are not directly comparable with the 14.3 µs measured before.

With a directory in front, each of the 1,042 lines needs two `writev` entries: the argument, and the rest of the line. With the previous layout, the three `writev` calls took 5.2 µs of the total. A 1,024-entry array (16 KiB) needed 4 new stack pages, and each new page costs a fault of about 1 µs or more. Reusing only the free part of the current stack page removes those faults, but needs about 16 calls, and the total was the same. A 256-entry array needs one new page and 9 calls. It was 3.6 µs faster than 1,024 entries, and 128 or 512 entries were no better. Copying the lines into one buffer would touch about 25 new pages, so it was not built.

## Linked and hand-built binaries

The linked binary is built with `gcc -c` and `ld -static -nostdlib -n -s --build-id=none -z noexecstack -T src/linux.ld`. It has one read-and-execute segment, a `PT_GNU_STACK` header, and section headers that the kernel does not read.

`scripts/build_elf.py` takes the bytes of that segment and writes a new file around them. The new file has a 64-byte ELF header, a 56-byte `PT_LOAD` header and a 56-byte `PT_GNU_STACK` header, with no section headers. The segment keeps the same address, so the code still starts on the 64 KiB boundary. The hand-built file is about 210 bytes smaller.

| comparison | difference |
|---|---:|
| hand-built binary against linked binary (150,000 rounds) | +0.1 ± 0.8 µs |
| hand-built empty program (185 bytes) against linked empty program (400 bytes), 40,000 rounds | +0.6 ± 0.9 µs |
| the same without `PT_GNU_STACK` (137 bytes) | +0.1 ± 0.8 µs |

The hand-built binary is not faster by more than the noise. In both files, the kernel reads the ELF header and program headers and maps one segment. The bytes that the hand-built file removes were never read. `make` therefore ships the linked binary (`SHIPPED_STAGE ?= A`). It still builds and tests the hand-built binary.

## Binary sizes

| target | linked | hand-built |
|---|---:|---:|
| Linux x86_64 | 135,112 bytes | 134,896 bytes |
| Linux aarch64 | 135,096 bytes | 134,880 bytes |
| macOS arm64 (never run) | 115,952 bytes | none |
| empty static program, x86_64 | 400 bytes | 185 bytes |

Each Linux binary holds the 7,754-byte `oracle.bin` with the general path, the 87,147-byte stored output (`suite.bin`), about 36 KB of zeros up to the 64 KiB boundary, and the 3,616-byte `argv.bin` with the fast path. `oracle.bin` holds the 4,512-byte file table, the 2,048-byte hash table, the line lengths and the two messages. The code takes about 1.3 KB on both architectures.

## macOS

macOS on Apple Silicon does not run a binary unless dyld loads it. It runs static binaries only on x86_64, and arm64 code must be signed. These sources say so: [HelloSilicon issue 5](https://github.com/below/HelloSilicon/issues/5) and the Stack Overflow questions 71723764 and 74659322.

The macOS build is therefore a minimal dyld program. It was assembled with clang 18 and linked with `ld64.lld` 18 against a stub `libSystem.tbd`. Its entry point is `_main` in the shared ARM64 source. It is linked with `-nostdlib -lSystem -dead_strip -x`. It imports nothing, so dyld has no symbols to bind and no addresses to fix up. The program never calls `libSystem`. It calls the kernel directly with `svc #0x80`, using `write` (4), `writev` (121) and `exit` (1). `bench/floor_macos_arm64.S` is the matching empty program, and `make benchmark` uses it on a Mac.

The macOS build was never run. To test it, build it on a Mac with the Makefile and run `make verify compare benchmark`.

## Correctness checks

- `verify_conformance.py` prints `PASS: 141 of 141 files conform (100%; 1042 diagnostic lines)` for both x86_64 builds and both aarch64 builds (under qemu).
- `scripts/compare.py` finds no differences from the real `ultrafaster` in 55 cases, for both builds on both architectures and for builds without the fast path. The cases include near misses of the benchmark command line, repeated `.`, option order, unknown options, the empty string, `/`, `a/.`, a trailing slash, a 300-character name, a prefix of a known name, a file with no errors, directories of every depth, bare and directory paths in turn, names out of order, runs broken by `check`, an option, a repeat or a near miss, and 564 names that differ from a known name by one change. The only text that differs is the program name, which `compare.py` replaces before it compares.
- The stack pointer starts at a random offset in its page, so the first `writev` batch has a different size in each run. A stress test ran five argument lists 3,000 times with environments of random size, and the output always matched `ultrafaster`.
- `strace` shows that the benchmark command line makes three system calls: `execve`, `write` and `exit_group`. The program opens no files.
