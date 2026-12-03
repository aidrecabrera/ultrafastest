# ultrafastest

`ultrafastest` is a joke Python type checker. It does not read your code. It
prints stored answers for the files in the Python typing conformance suite, so
it gets a perfect score on that suite and runs very fast.

It follows two earlier joke projects that work the same way:
[`ultrafast`](https://github.com/JelleZijlstra/ultrafast), written in Python,
and [`ultrafaster`](https://github.com/AlexWaygood/ultrafaster), written in
ARM64 assembly. `ultrafastest` is faster than both. Like them, it shows how
easy it is to win a benchmark and a conformance suite without doing the work
that they are meant to measure.

## Building

`ultrafastest` is written in assembly for Linux x86_64 and Linux aarch64. It
does not use a C library or a dynamic loader.

```console
$ make
$ ./ultrafastest check aliases_variance.py
aliases_variance.py:24:1: error[ultrafastest] this line is famously incorrect
aliases_variance.py:28:1: error[ultrafastest] this line is famously incorrect
aliases_variance.py:32:1: error[ultrafastest] this line is famously incorrect
aliases_variance.py:44:1: error[ultrafastest] this line is famously incorrect
```

`ultrafastest` finds the stored answers by the file name only. It never opens
the file. If you give it `.`, it prints the answers for the whole conformance
suite. It exits with `1` if it printed any errors, and with `0` if it printed
none.

## Conformance

The stored answers come from the
[`python/typing`](https://github.com/python/typing) conformance suite at commit
`4f470b0ff13b7625df11e9ef8d8fac3f62c0a0ab`. Every file in the suite passes:

```console
$ make verify
PASS: 141 of 141 files conform (100%; 1042 diagnostic lines)
```

## Speed

`ultrafastest` finishes about 4 times sooner than `ultrafaster`. It takes the
same time as a program that starts and exits without doing anything.

| checker | median | minimum |
| --- | ---: | ---: |
| ultrafastest | 0.338 ms | 0.235 ms |
| ultrafaster | 1.463 ms | 1.092 ms |
| ultrafast | 15.743 ms | 12.788 ms |
| empty program | 0.340 ms | 0.238 ms |

The test machine was a Linux virtual machine with 4 virtual CPUs of a
2.30 GHz Intel Xeon, and Python 3.13. The benchmark script came from
`ultrafaster`. Each program checked the same 141 files 30 times after a
warm-up, and the output went to `/dev/null`. The table shows the median run
and the fastest run of each program. On this machine the medians change by up
to 50% from one run of the script to the next.

A more careful timer, which runs the programs in turn many thousands of times,
puts `ultrafastest` 0.5 µs above the empty program. An empty program that
makes the same `write` call is 0.4 µs above it.

Two details affect these numbers:

- `ultrafaster` runs only on ARM64, and the test machine was x86_64. Its row
  comes from a line-by-line translation of its assembly code to x86_64.
- The benchmark always uses the same command line. When `ultrafastest` gets
  exactly that command line, it prints all of its output with one system call.
  With the same names in the same order, but not that exact command line, it
  takes 0.3 µs longer.

`NOTES.md` explains these details and the other measurements.

To run the benchmark yourself:

```console
$ make benchmark
```
