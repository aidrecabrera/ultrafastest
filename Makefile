#   make            build ./ultrafastest for this machine
#   make cross      build all Linux targets, linked and hand-built, in build/
#   make oracle     regenerate src/oracle.bin and src/oracle.inc
#   make verify     run ultrafaster's conformance verifier
#   make compare    compare output and exit status with ultrafaster
#   make benchmark  time ultrafast, ultrafaster, ultrafastest and an empty program
#   make spawnbench compare the linked and hand-built binaries with an empty program

CONFORMANCE ?= ../typing/conformance
ULTRAFAST   ?= ../ultrafast
ULTRAFASTER ?= ../ultrafaster
PYTHON      ?= python3

# ultrafaster runs only on ARM64. Elsewhere, run it under qemu:
#   make compare REFERENCE="qemu-aarch64-static -L /usr/aarch64-linux-gnu path/to/ultrafaster"
REFERENCE ?= $(ULTRAFASTER)/ultrafaster

UNAME_S := $(shell uname -s)
UNAME_M := $(shell uname -m)

X86_AS   ?= gcc
X86_LD   ?= ld
ARM_AS   ?= $(if $(filter aarch64 arm64,$(UNAME_M)),gcc,aarch64-linux-gnu-gcc)
ARM_LD   ?= $(if $(filter aarch64 arm64,$(UNAME_M)),ld,aarch64-linux-gnu-ld)

LDFLAGS_FLOOR  = -static -nostdlib -n --no-dynamic-linker -z noexecstack --build-id=none -s
LDFLAGS_STATIC = $(LDFLAGS_FLOOR) -T src/linux.ld

SHIPPED_STAGE ?= A

ifeq ($(UNAME_S),Darwin)
NATIVE := build/ultrafastest-macos-arm64
else ifneq ($(filter aarch64 arm64,$(UNAME_M)),)
NATIVE := build/ultrafastest-aarch64-stage$(SHIPPED_STAGE)
else
NATIVE := build/ultrafastest-x86_64-stage$(SHIPPED_STAGE)
endif

.PHONY: all cross oracle verify compare benchmark spawnbench baseline clean

all: ultrafastest

ultrafastest: $(NATIVE)
	cp $< $@

cross: build/ultrafastest-x86_64-stageA build/ultrafastest-x86_64-stageB \
       build/ultrafastest-aarch64-stageA build/ultrafastest-aarch64-stageB

build:
	mkdir -p build

build/x86_64.o: src/ultrafastest_x86_64.S src/oracle.inc src/oracle.bin src/argv.bin src/suite.bin | build
	$(X86_AS) -c -Isrc -o $@ $<

build/ultrafastest-x86_64-stageA: build/x86_64.o src/linux.ld
	$(X86_LD) $(LDFLAGS_STATIC) -o $@ $<

build/ultrafastest-x86_64-stageB: build/ultrafastest-x86_64-stageA scripts/build_elf.py
	$(PYTHON) scripts/build_elf.py $< $@

build/aarch64.o: src/ultrafastest_aarch64.S src/oracle.inc src/oracle.bin src/argv.bin src/suite.bin | build
	$(ARM_AS) -c -Isrc -o $@ $<

build/ultrafastest-aarch64-stageA: build/aarch64.o src/linux.ld
	$(ARM_LD) $(LDFLAGS_STATIC) -o $@ $<

build/ultrafastest-aarch64-stageB: build/ultrafastest-aarch64-stageA scripts/build_elf.py
	$(PYTHON) scripts/build_elf.py $< $@

build/ultrafastest-macos-arm64: src/ultrafastest_aarch64.S src/oracle.inc src/oracle.bin src/argv.bin src/suite.bin | build
	clang -arch arm64 -Isrc -nostdlib -lSystem -e _main \
	    -Wl,-dead_strip -Wl,-x -o $@ $<

oracle:
	$(PYTHON) scripts/generate_oracle.py --conformance-root $(CONFORMANCE) \
	    --ultrafast-oracle $(ULTRAFAST)/src/ultrafast/_known.py

verify: ultrafastest
	$(PYTHON) $(ULTRAFASTER)/scripts/verify_conformance.py $(CONFORMANCE) ./ultrafastest

compare: ultrafastest
	$(PYTHON) scripts/compare.py $(CONFORMANCE) --reference "$(REFERENCE)" \
	    --candidate "$(CURDIR)/ultrafastest"

baseline: build/ultrafaster-x86_64-port build/floor-static build/floor-libc

build/known.inc: | build
	$(PYTHON) $(ULTRAFASTER)/scripts/generate_oracle.py \
	    --conformance-root $(CONFORMANCE) --output $@

build/ultrafaster-x86_64-port: baseline/ultrafaster_x86_64.S build/known.inc
	clang -O3 -Ibuild -o $@ $<

build/floor-static: bench/floor_$(UNAME_M).S | build
	$(CC) -c -o build/floor.o $<
	$(LD) $(LDFLAGS_FLOOR) -o $@ build/floor.o

build/floor-macos: bench/floor_macos_arm64.S | build
	clang -arch arm64 -nostdlib -lSystem -e _main -Wl,-dead_strip -Wl,-x -o $@ $<

build/floor-libc: bench/floor_libc.c | build
	clang -O2 -o $@ $<

ifneq ($(filter aarch64 arm64,$(UNAME_M)),)
BENCH_ULTRAFASTER ?= $(ULTRAFASTER)/ultrafaster
BENCH_DEPS =
else
BENCH_ULTRAFASTER ?= build/ultrafaster-x86_64-port
BENCH_DEPS = build/ultrafaster-x86_64-port
endif
ifneq ($(UNAME_S),Darwin)
BENCH_FLOOR = floor=build/floor-static
BENCH_DEPS += build/floor-static
else
BENCH_FLOOR = floor=build/floor-macos
BENCH_DEPS += build/floor-macos
endif

benchmark: ultrafastest $(BENCH_DEPS)
	$(PYTHON) scripts/benchmark.py $(CONFORMANCE) $(ULTRAFAST) \
	    ultrafaster=$(BENCH_ULTRAFASTER) ultrafastest=./ultrafastest \
	    $(if $(BENCH_FLOOR),$(BENCH_FLOOR):0)
	$(PYTHON) scripts/hyperfine.py $(CONFORMANCE) \
	    ultrafaster=$(BENCH_ULTRAFASTER) ultrafastest=./ultrafastest $(BENCH_FLOOR)

spawnbench: cross build/floor-static
	$(CC) -O2 -o build/spawnbench bench/spawnbench.c -lm
	$(PYTHON) scripts/hyperfine.py --print-args $(CONFORMANCE) > build/benchargs.txt
	cd $(CONFORMANCE)/tests && $(CURDIR)/build/spawnbench 20000 20 $(CURDIR)/build/benchargs.txt \
	    stageA=$(CURDIR)/build/ultrafastest-$(UNAME_M)-stageA \
	    stageB=$(CURDIR)/build/ultrafastest-$(UNAME_M)-stageB \
	    floor=$(CURDIR)/build/floor-static

clean:
	rm -rf build ultrafastest
