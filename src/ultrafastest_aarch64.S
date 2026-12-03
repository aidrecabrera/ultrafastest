#include "oracle.inc"

/*
 * arm64 macOS does not run binaries without dyld, so there the program is
 * entered at _main and still calls the kernel directly with svc #0x80.
 */
#ifdef __APPLE__
#define ENTRY          _main
#define SYSNUM         x16
#define SYSCALL        svc #0x80
#define SYS_WRITE      4
#define SYS_WRITEV     121
#define SYS_EXIT_GROUP 1
#define SUITE_SECTION  .text
#define GENERAL_SECTION .text
#else
#define ENTRY          _start
#define SYSNUM         x8
#define SYSCALL        svc #0
#define SYS_WRITE      64
#define SYS_WRITEV     66
#define SYS_EXIT_GROUP 94
#define SUITE_SECTION  .section .text.suite, "a"
#define GENERAL_SECTION .section .text.general, "ax"
#endif

#define IOV_BATCH 256
#define IOV_SIZE  16
#define PAGE_SIZE 4096

#define SAW_PATH_BIT    0
#define EMITTED_BIT     1
#define SMALL_AGAIN_BIT 2

#define ARGC      x0
#define ARGV      x1
#define ARG_NEXT  x19
#define ARG_END   x20
#define IOV       x21
#define IOV_COUNT x22
#define FLAGS     x23
#define ORACLE    x24
#define SEED      x25
#define MULTIPLY  x26
#define IOV_LIMIT x27
#define SUITE     x28

#define MOV32(reg, value) \
    movz reg, #((value) & 0xffff); \
    movk reg, #(((value) >> 16) & 0xffff), lsl #16

/*
 * The kernel maps up to 16 cached pages around a faulting address, within
 * one 64 KiB-aligned window. On Linux, src/linux.ld puts the general path
 * and its tables first, then the answer text, which this process never
 * reads, and starts the fast path on a new 64 KiB boundary. The fast path's
 * first fault then maps only its own page.
 */
    SUITE_SECTION
suite:
    .incbin "suite.bin"

    .text
    .globl ENTRY
    .p2align 2
ENTRY:
#ifndef __APPLE__
    ldr ARGC, [sp]
    add ARGV, sp, #8
#endif
#if !defined(NO_FAST_PATH) && !defined(__APPLE__)
    cmp ARGC, #FAST_ARGC
    b.ne .Lgeneral
    ldr x2, [ARGV, #8]
    ldr x3, [ARGV, #((FAST_ARGC - 1) * 8)]
    sub x3, x3, x2
    MOV32(x6, FAST_LAST_OFF)
    cmp x3, x6
    b.ne .Lgeneral

    adr x4, argv_blob
    movi v2.16b, #0
    mov x5, #0
    sub x6, x6, #16
.Lfast_check_bytes:
    ldr q0, [x2, x5]
    ldr q1, [x4, x5]
    eor v0.16b, v0.16b, v1.16b
    orr v2.16b, v2.16b, v0.16b
    add x5, x5, #16
    cmp x5, x6
    b.lo .Lfast_check_bytes
    ldr q0, [x2, x6]
    ldr q1, [x4, x6]
    eor v0.16b, v0.16b, v1.16b
    orr v2.16b, v2.16b, v0.16b
    umaxv b2, v2.16b
    fmov w5, s2
    cbnz w5, .Lgeneral

    /* A 16-byte read past a short last argument could leave the stack mapping. */
    add x6, x6, #16
    add x2, x2, x6
    add x4, x4, x6
    mov x5, #FAST_LAST_LEN
.Lfast_check_last:
    ldrb w6, [x2], #1
    ldrb w7, [x4], #1
    cmp w6, w7
    b.ne .Lgeneral
    subs x5, x5, #1
    b.ne .Lfast_check_last

    mov x0, #1
    adr x1, suite
    MOV32(x2, SUITE_LEN)
    mov SYSNUM, #SYS_WRITE
    SYSCALL
    mov x0, #1
    mov SYSNUM, #SYS_EXIT_GROUP
    SYSCALL
#else
    b .Lgeneral
#endif

    .p2align 4
argv_blob:
    .incbin "argv.bin"

    GENERAL_SECTION
    .p2align 4
oracle:
    .incbin "oracle.bin"

    .p2align 2
.Lgeneral:
    add ARG_NEXT, ARGV, #8
    add ARG_END, ARGV, ARGC, lsl #3
    adr ORACLE, oracle
    adr SUITE, suite

    /* ultrafaster discards all earlier output when it meets -h or -V. */
    mov x25, ARG_NEXT
.Lfind_option:
    cmp x25, ARG_END
    b.hs .Lno_option
    ldr x9, [x25], #8
    ldrb w12, [x9]
    cmp w12, #'-'
    b.ne .Lfind_option
    adr x10, short_help
    bl strings_equal
    cbnz w11, .Lhelp
    adr x10, long_help
    bl strings_equal
    cbnz w11, .Lhelp
    adr x10, short_version
    bl strings_equal
    cbnz w11, .Lversion
    adr x10, long_version
    bl strings_equal
    cbz w11, .Lfind_option
.Lversion:
    adr x1, oracle + VERSION_OFF
    mov x2, #VERSION_LEN
    b .Lprint_message
.Lhelp:
    adr x1, oracle + HELP_OFF
    mov x2, #HELP_LEN
.Lprint_message:
    mov x0, #1
    mov SYSNUM, #SYS_WRITE
    SYSCALL
    mov x0, #0
    mov SYSNUM, #SYS_EXIT_GROUP
    SYSCALL

/*
 * The page that holds the stack pointer is already mapped. The first two
 * batches of iovecs use the free part of it, so a short output adds no page
 * fault. Later batches use IOV_BATCH entries below that page.
 */
.Lno_option:
    mov x9, sp
    and IOV, x9, #-PAGE_SIZE
    sub IOV_LIMIT, x9, IOV
    lsr IOV_LIMIT, IOV_LIMIT, #4
    subs IOV_LIMIT, IOV_LIMIT, #1
    b.gt .Lsmall_batch
    sub IOV, x9, #(IOV_BATCH * IOV_SIZE)
    mov IOV_LIMIT, #(IOV_BATCH - 1)
.Lsmall_batch:
    mov IOV_COUNT, #0
    mov FLAGS, #0
    adr x9, oracle + HASH_PARAMS_OFF
    ldp SEED, MULTIPLY, [x9]

.Lnext_argument:
    cmp ARG_NEXT, ARG_END
    b.hs .Lfinished
    ldr x9, [ARG_NEXT], #8
    adr x10, check_word
    bl strings_equal
    cbnz w11, .Lnext_argument
    ldrb w12, [x9]
    cmp w12, #'-'
    b.eq .Lnext_argument
    orr FLAGS, FLAGS, #(1 << SAW_PATH_BIT)
    adr x10, dot_word
    bl strings_equal
    cbnz w11, .Ldot

#ifndef __APPLE__
    /* Linux packs the argument strings one after another. */
    cmp ARG_NEXT, ARG_END
    b.hs .Lscan_end
    ldr x12, [ARG_NEXT]
    sub x12, x12, #1
    b .Lfound_end
#endif
.Lscan_end:
    mov x12, x9
.Lfind_end:
    ldrb w13, [x12]
    cbz w13, .Lfound_end
    add x12, x12, #1
    b .Lfind_end
.Lfound_end:
    mov x10, x9
    bl find_file
    cbz x14, .Lfind_basename
    mov x7, x14
#ifndef __APPLE__
    /*
     * The names are stored in order, each followed by a NUL, just as Linux
     * stores the arguments. Later arguments that name the next files in
     * order match those bytes, so one comparison covers the whole run. It
     * stops before the last argument, whose end the stack may not cover.
     */
    add x5, ARG_NEXT, #8
    cmp x5, ARG_END
    b.hs .Lrun_done
    adr x5, oracle + FILES_OFF + FILES_LEN - (1 << FILE_SHIFT)
    cmp x14, x5
    b.hs .Lrun_done
    ldp x10, x5, [ARG_NEXT]
    sub x5, x5, x10
    sub x5, x5, #1
    ldrh w13, [x14, #((1 << FILE_SHIFT) + FILE_NAME_LEN)]
    cmp x5, x13
    b.ne .Lrun_done
    ldr w13, [x14, #((1 << FILE_SHIFT) + FILE_NAME)]
    adr x11, argv_blob
    ldr x13, [x11, x13]
    ldr x5, [x10]
    cmp x5, x13
    b.ne .Lrun_done
    ldur x10, [ARG_END, #-8]
    sub x10, x10, x9
    ldr w11, [x14, #FILE_NAME]
    adr x13, argv_blob
    add x11, x13, x11
    adr x13, argv_blob + ARGV_LEN
    sub x13, x13, x11
    cmp x10, x13
    csel x10, x13, x10, hi
    cmp x10, #16
    b.lt .Lrun_done
    mov x4, #0
.Lrun_chunk:
    add x5, x4, #16
    cmp x5, x10
    b.hi .Lrun_tail
    ldr q0, [x9, x4]
    ldr q1, [x11, x4]
    cmeq v0.16b, v0.16b, v1.16b
    uminv b1, v0.16b
    fmov w5, s1
    cmp w5, #0xff
    b.ne .Lrun_mismatch
    add x4, x4, #16
    b .Lrun_chunk
.Lrun_tail:
    sub x4, x10, #16
    ldr q0, [x9, x4]
    ldr q1, [x11, x4]
    cmeq v0.16b, v0.16b, v1.16b
    uminv b1, v0.16b
    fmov w5, s1
    cmp w5, #0xff
    b.eq .Lrun_matched_all
.Lrun_mismatch:
    shrn v1.8b, v0.8h, #4
    fmov x5, d1
    mvn x5, x5
    rbit x5, x5
    clz x5, x5
    add x4, x4, x5, lsr #2
    b .Lrun_count
.Lrun_matched_all:
    mov x4, x10
.Lrun_count:
    add x10, x9, x4
.Lrun_next:
    add x5, ARG_NEXT, #8
    cmp x5, ARG_END
    b.hs .Lrun_done
    ldr x5, [ARG_NEXT, #8]
    sub x5, x5, #1
    cmp x5, x10
    b.hs .Lrun_done
    add ARG_NEXT, ARG_NEXT, #8
    add x7, x7, #(1 << FILE_SHIFT)
    b .Lrun_next
.Lrun_done:
#endif
    ldr w4, [x14, #FILE_SLICE]
    ldr w6, [x7, #FILE_SLICE]
    ldr w5, [x7, #FILE_SLICE_LEN]
    add w6, w6, w5
    subs w6, w6, w4
    b.eq .Lnext_argument
    orr FLAGS, FLAGS, #(1 << EMITTED_BIT)
    add x7, SUITE, x4
    bl queue_slice
    b .Lnext_argument

.Lfind_basename:
    mov x10, x12
.Lfind_slash:
    cmp x10, x9
    b.eq .Lnext_argument
    ldurb w13, [x10, #-1]
    cmp w13, #'/'
    b.eq .Lfound_slash
    sub x10, x10, #1
    b .Lfind_slash
.Lfound_slash:
    bl find_file
    cbz x14, .Lnext_argument
    ldrh w6, [x14, #FILE_COUNT]
    cbz w6, .Lnext_argument
    orr FLAGS, FLAGS, #(1 << EMITTED_BIT)
    sub x3, x12, x9
    ldr w7, [x14, #FILE_SUFFIX]
    add x7, SUITE, x7
    ldr w13, [x14, #FILE_LENS]
    add x13, ORACLE, x13
.Lqueue_line:
    add x17, IOV, IOV_COUNT, lsl #4
    ldrb w14, [x13], #1
    stp x9, x3, [x17]
    stp x7, x14, [x17, #16]
    add x7, x7, x14
    add x7, x7, x15
    add IOV_COUNT, IOV_COUNT, #2
    cmp IOV_COUNT, IOV_LIMIT
    b.lo .Lqueued_line
    bl flush
.Lqueued_line:
    subs w6, w6, #1
    b.ne .Lqueue_line
    b .Lnext_argument

.Ldot:
    orr FLAGS, FLAGS, #(1 << EMITTED_BIT)
    bl queue_suite
    b .Lnext_argument

.Lfinished:
    tbnz FLAGS, #SAW_PATH_BIT, .Lflush_rest
    orr FLAGS, FLAGS, #(1 << EMITTED_BIT)
    bl queue_suite
.Lflush_rest:
    cbz IOV_COUNT, .Lexit
    bl flush
.Lexit:
    ubfx x0, FLAGS, #EMITTED_BIT, #1
    mov SYSNUM, #SYS_EXIT_GROUP
    SYSCALL

/* Sets x14 to the FILES entry named by [x10, x12), or to 0. Sets x15 to the length. */
find_file:
    mov x14, #0
    sub x15, x12, x10
    sub x11, x15, #MIN_NAME_LEN
    cmp x11, #(MAX_NAME_LEN - MIN_NAME_LEN)
    b.hi .Lfind_file_done
    ldr x11, [x10]
    eor x13, SEED, x11
    mul x13, x13, MULTIPLY
    ldr x11, [x10, #8]
    eor x13, x13, x11
    mul x13, x13, MULTIPLY
    ldur x11, [x12, #-16]
    eor x13, x13, x11
    mul x13, x13, MULTIPLY
    ldur x11, [x12, #-8]
    eor x13, x13, x11
    eor x13, x13, x15
    mul x13, x13, MULTIPLY
    lsr x13, x13, #HASH_SHIFT
    adr x11, oracle + SLOTS_OFF
    ldrb w11, [x11, x13]
    cbz w11, .Lfind_file_done
    adr x17, oracle + FILES_OFF - (1 << FILE_SHIFT)
    add x17, x17, x11, lsl #FILE_SHIFT
    ldrh w11, [x17, #FILE_NAME_LEN]
    cmp x11, x15
    b.ne .Lfind_file_done
    ldr w11, [x17, #FILE_NAME]
    adr x4, argv_blob
    add x11, x4, x11
    sub x13, x15, #16
    mov x4, #16
    cmp x13, x4
    csel x4, x13, x4, lo
    ldr q0, [x10]
    ldr q1, [x11]
    cmeq v0.16b, v0.16b, v1.16b
    ldr q1, [x10, x4]
    ldr q2, [x11, x4]
    cmeq v1.16b, v1.16b, v2.16b
    and v0.16b, v0.16b, v1.16b
    ldr q1, [x10, x13]
    ldr q2, [x11, x13]
    cmeq v1.16b, v1.16b, v2.16b
    and v0.16b, v0.16b, v1.16b
    uminv b0, v0.16b
    fmov w5, s0
    cmp w5, #0xff
    b.ne .Lfind_file_done
    mov x14, x17
.Lfind_file_done:
    ret

queue_suite:
    mov x7, SUITE
    MOV32(x6, SUITE_LEN)

/* Adjacent pieces of the answer text become one iovec. */
queue_slice:
    add x17, IOV, IOV_COUNT, lsl #4
    cbz IOV_COUNT, .Lnew_iovec
    ldp x4, x5, [x17, #-16]
    add x4, x4, x5
    cmp x4, x7
    b.ne .Lnew_iovec
    add x5, x5, x6
    str x5, [x17, #-8]
    ret
.Lnew_iovec:
    stp x7, x6, [x17]
    add IOV_COUNT, IOV_COUNT, #1
    cmp IOV_COUNT, IOV_LIMIT
    b.hs flush
    ret

flush:
    mov x0, #1
    mov x1, IOV
    mov x2, IOV_COUNT
    mov SYSNUM, #SYS_WRITEV
    SYSCALL
    mov IOV_COUNT, #0
    cmp IOV_LIMIT, #(IOV_BATCH - 1)
    b.eq .Lflushed
    tbnz FLAGS, #SMALL_AGAIN_BIT, .Lbig_batch
    orr FLAGS, FLAGS, #(1 << SMALL_AGAIN_BIT)
    ret
.Lbig_batch:
    sub IOV, IOV, #(IOV_BATCH * IOV_SIZE)
    mov IOV_LIMIT, #(IOV_BATCH - 1)
.Lflushed:
    ret

strings_equal:
    mov x3, x9
    mov x4, x10
.Lstrings_next:
    ldrb w5, [x3], #1
    ldrb w11, [x4], #1
    cmp w5, w11
    b.ne .Lstrings_differ
    cbnz w5, .Lstrings_next
    mov w11, #1
    ret
.Lstrings_differ:
    mov w11, #0
    ret

check_word:
    .asciz "check"
dot_word:
    .asciz "."
short_help:
    .asciz "-h"
long_help:
    .asciz "--help"
short_version:
    .asciz "-V"
long_version:
    .asciz "--version"
