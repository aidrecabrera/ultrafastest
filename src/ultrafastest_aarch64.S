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
#else
#define ENTRY          _start
#define SYSNUM         x8
#define SYSCALL        svc #0
#define SYS_WRITE      64
#define SYS_WRITEV     66
#define SYS_EXIT_GROUP 94
#endif

#define IOV_BATCH 64
#define LINE_IOVS 2

#define SAW_PATH_BIT 0
#define EMITTED_BIT  1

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

#define MOV32(reg, value) \
    movz reg, #((value) & 0xffff); \
    movk reg, #(((value) >> 16) & 0xffff), lsl #16

    .text
    .globl ENTRY
    .p2align 2
ENTRY:
#ifndef __APPLE__
    ldr ARGC, [sp]
    add ARGV, sp, #8
#endif
#ifndef NO_FAST_PATH
    cmp ARGC, #FAST_ARGC
    b.ne .Lgeneral

    ldr x2, [ARGV, #8]
    adr x4, oracle + ARGOFFS_OFF
    mov x5, #2
.Lfast_check_pointers:
    ldr x6, [ARGV, x5, lsl #3]
    sub x6, x6, x2
    add x7, x4, x5, lsl #1
    ldurh w7, [x7, #-2]
    cmp x6, x7
    b.ne .Lgeneral
    add x5, x5, #1
    cmp x5, #FAST_ARGC
    b.lo .Lfast_check_pointers

    adr x4, oracle + ARGV_OFF
    movi v2.16b, #0
    mov x5, #0
    MOV32(x6, FAST_LAST_OFF - 16)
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
    MOV32(x5, FAST_LAST_OFF)
    add x2, x2, x5
    add x4, x4, x5
    mov x5, #FAST_LAST_LEN
.Lfast_check_last:
    ldrb w6, [x2], #1
    ldrb w7, [x4], #1
    cmp w6, w7
    b.ne .Lgeneral
    subs x5, x5, #1
    b.ne .Lfast_check_last

    mov x0, #1
    adr x1, oracle + SUITE_OFF
    MOV32(x2, SUITE_LEN)
    mov SYSNUM, #SYS_WRITE
    SYSCALL
    mov x0, #1
    mov SYSNUM, #SYS_EXIT_GROUP
    SYSCALL
#endif

/*
 * The layout of the strings above argv is not documented on macOS, so this
 * path compares arguments one byte at a time and never reads past a NUL.
 */
.Lgeneral:
    add ARG_NEXT, ARGV, #8
    add ARG_END, ARGV, ARGC, lsl #3
    adr ORACLE, oracle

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

.Lno_option:
    sub sp, sp, #(IOV_BATCH * 16)
    mov IOV, sp
    mov IOV_COUNT, #0
    mov FLAGS, #0
    ldp SEED, MULTIPLY, [ORACLE, #HASH_PARAMS_OFF]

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

    mov x10, x9
    mov x11, SEED
    mov x12, x9
.Lhash_byte:
    ldrb w13, [x12]
    cbz w13, .Lhashed
    add x12, x12, #1
    cmp w13, #'/'
    b.eq .Lrestart_basename
    eor x11, x11, x13
    mul x11, x11, MULTIPLY
    b .Lhash_byte
.Lrestart_basename:
    mov x10, x12
    mov x11, SEED
    b .Lhash_byte

.Lhashed:
    lsr x11, x11, #HASH_SHIFT
    adr x13, oracle + SLOTS_OFF
    ldrb w13, [x13, x11]
    cbz w13, .Lnext_argument
    adr x14, oracle + FILES_OFF - 16
    add x14, x14, x13, lsl #4
    ldrh w15, [x14, #FILE_NAME_LEN]
    sub x13, x12, x10
    cmp x13, x15
    b.ne .Lnext_argument
    ldr w13, [x14, #FILE_NAME]
    add x13, ORACLE, x13
    mov x17, #0
.Lcompare_name:
    ldrb w6, [x10, x17]
    ldrb w7, [x13, x17]
    cmp w6, w7
    b.ne .Lnext_argument
    add x17, x17, #1
    cmp x17, x15
    b.lo .Lcompare_name

    ldrh w6, [x14, #FILE_COUNT]
    cbz w6, .Lnext_argument
    orr FLAGS, FLAGS, #(1 << EMITTED_BIT)
    ldr w7, [x14, #FILE_SUFFIX]
    add x7, ORACLE, x7
    ldr w13, [x14, #FILE_LENS]
    add x13, ORACLE, x13
    sub x12, x12, x9
.Lqueue_line:
    add x17, IOV, IOV_COUNT, lsl #4
    ldrb w14, [x13], #1
    stp x9, x12, [x17]
    stp x7, x14, [x17, #16]
    add x7, x7, x14
    add x7, x7, x15
    add IOV_COUNT, IOV_COUNT, #LINE_IOVS
    cmp IOV_COUNT, #IOV_BATCH
    b.lo .Lqueued_line
    bl flush
.Lqueued_line:
    subs w6, w6, #1
    b.ne .Lqueue_line
    b .Lnext_argument

.Ldot:
    bl queue_suite
    b .Lnext_argument

.Lfinished:
    tbnz FLAGS, #SAW_PATH_BIT, .Lflush_rest
    bl queue_suite
.Lflush_rest:
    cbz IOV_COUNT, .Lexit
    bl flush
.Lexit:
    ubfx x0, FLAGS, #EMITTED_BIT, #1
    mov SYSNUM, #SYS_EXIT_GROUP
    SYSCALL

queue_suite:
    orr FLAGS, FLAGS, #(1 << EMITTED_BIT)
    add x17, IOV, IOV_COUNT, lsl #4
    adr x6, oracle + SUITE_OFF
    MOV32(x7, SUITE_LEN)
    stp x6, x7, [x17]
    add IOV_COUNT, IOV_COUNT, #1
    cmp IOV_COUNT, #(IOV_BATCH - LINE_IOVS)
    b.hi flush
    ret

flush:
    mov x0, #1
    mov x1, IOV
    mov x2, IOV_COUNT
    mov SYSNUM, #SYS_WRITEV
    SYSCALL
    mov IOV_COUNT, #0
    ret

strings_equal:
    mov x3, x9
    mov x4, x10
1:
    ldrb w5, [x3], #1
    ldrb w11, [x4], #1
    cmp w5, w11
    b.ne 2f
    cbnz w5, 1b
    mov w11, #1
    ret
2:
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

    .p2align 4
oracle:
    .incbin "oracle.bin"
