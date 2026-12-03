#include "oracle.inc"

#define SYS_WRITE      1
#define SYS_WRITEV     20
#define SYS_EXIT_GROUP 231
#define IOV_BATCH      64
#define IOV_SIZE       16
#define LINE_IOVS      2

#define SAW_PATH 1
#define EMITTED  2

#define ARGC        [rsp]
#define ARGV(index) [rsp + 8 + (index) * 8]

#define ARG_NEXT  rbx
#define ORACLE    r12
#define ARG_END   r13
#define IOV_COUNT r14
#define FLAGS     r15
#define IOV       rbp

    .intel_syntax noprefix
    .text
    .globl _start
_start:
#ifndef NO_FAST_PATH
    cmp qword ptr ARGC, FAST_ARGC
    jne .Lgeneral

    mov rsi, ARGV(1)
    lea rdi, [rip + oracle + ARGOFFS_OFF]
    mov ecx, 2
.Lfast_check_pointers:
    mov rax, [rsp + 8 + rcx * 8]
    sub rax, rsi
    movzx edx, word ptr [rdi + rcx * 2 - 2]
    cmp rax, rdx
    jne .Lgeneral
    inc ecx
    cmp ecx, FAST_ARGC
    jb .Lfast_check_pointers

    lea rdi, [rip + oracle + ARGV_OFF]
    pxor xmm2, xmm2
    xor eax, eax
.Lfast_check_bytes:
    movdqu xmm0, [rsi + rax]
    movdqu xmm1, [rdi + rax]
    pxor xmm0, xmm1
    por xmm2, xmm0
    add eax, 16
    cmp eax, FAST_LAST_OFF - 16
    jb .Lfast_check_bytes
    movdqu xmm0, [rsi + FAST_LAST_OFF - 16]
    movdqu xmm1, [rdi + FAST_LAST_OFF - 16]
    pxor xmm0, xmm1
    por xmm2, xmm0
    pxor xmm1, xmm1
    pcmpeqb xmm2, xmm1
    pmovmskb eax, xmm2
    cmp eax, 0xffff
    jne .Lgeneral

    /* A 16-byte read past a short last argument could leave the stack mapping. */
    add rsi, FAST_LAST_OFF
    add rdi, FAST_LAST_OFF
    mov ecx, FAST_LAST_LEN
.Lfast_check_last:
    mov al, [rsi]
    cmp al, [rdi]
    jne .Lgeneral
    inc rsi
    inc rdi
    dec ecx
    jnz .Lfast_check_last

    mov eax, SYS_WRITE
    mov edi, 1
    lea rsi, [rip + oracle + SUITE_OFF]
    mov edx, SUITE_LEN
    syscall
    mov eax, SYS_EXIT_GROUP
    mov edi, 1
    syscall
#endif

/*
 * Linux stores the remaining arguments, the environment, the program path
 * and an 8-byte zero marker above each argument string, so an 8-byte read
 * from the start of any argument stays inside the stack mapping.
 */
.Lgeneral:
    mov rax, ARGC
    lea ARG_NEXT, ARGV(1)
    lea ARG_END, [rsp + 8 + rax * 8]

    /* ultrafaster discards all earlier output when it meets -h or -V. */
    mov r8, ARG_NEXT
.Lfind_option:
    cmp r8, ARG_END
    jae .Lno_option
    mov rsi, [r8]
    add r8, 8
    cmp byte ptr [rsi], '-'
    jne .Lfind_option
    mov rax, [rsi]
    mov edx, eax
    and edx, WORD_SHORT_HELP_MASK
    cmp edx, WORD_SHORT_HELP
    je .Lhelp
    cmp edx, WORD_SHORT_VERSION
    je .Lversion
    mov rdx, WORD_LONG_HELP_MASK
    and rdx, rax
    mov rcx, WORD_LONG_HELP
    cmp rdx, rcx
    je .Lhelp
    mov rcx, WORD_LONG_VERSION_HEAD
    cmp rax, rcx
    jne .Lfind_option
    cmp word ptr [rsi + 8], WORD_LONG_VERSION_TAIL
    jne .Lfind_option
.Lversion:
    lea rsi, [rip + oracle + VERSION_OFF]
    mov edx, VERSION_LEN
    jmp .Lprint_message
.Lhelp:
    lea rsi, [rip + oracle + HELP_OFF]
    mov edx, HELP_LEN
.Lprint_message:
    mov eax, SYS_WRITE
    mov edi, 1
    syscall
    mov eax, SYS_EXIT_GROUP
    xor edi, edi
    syscall

.Lno_option:
    sub rsp, IOV_BATCH * IOV_SIZE
    mov IOV, rsp
    xor IOV_COUNT, IOV_COUNT
    xor FLAGS, FLAGS
    lea ORACLE, [rip + oracle]

.Lnext_argument:
    cmp ARG_NEXT, ARG_END
    jae .Lfinished
    mov rsi, [ARG_NEXT]
    add ARG_NEXT, 8
    mov rax, [rsi]
    mov rdx, WORD_CHECK_MASK
    and rdx, rax
    mov rcx, WORD_CHECK
    cmp rdx, rcx
    je .Lnext_argument
    cmp al, '-'
    je .Lnext_argument
    or FLAGS, SAW_PATH
    cmp ax, WORD_DOT
    je .Ldot

    mov r9, [ORACLE + HASH_PARAMS_OFF + 8]
    mov r10, [ORACLE + HASH_PARAMS_OFF]
    mov rdi, rsi
    mov r8, r10
    mov rcx, rsi
.Lhash_byte:
    movzx eax, byte ptr [rcx]
    test eax, eax
    jz .Lhashed
    inc rcx
    cmp eax, '/'
    je .Lrestart_basename
    xor r8, rax
    imul r8, r9
    jmp .Lhash_byte
.Lrestart_basename:
    mov rdi, rcx
    mov r8, r10
    jmp .Lhash_byte

.Lhashed:
    shr r8, HASH_SHIFT
    movzx eax, byte ptr [ORACLE + SLOTS_OFF + r8]
    test eax, eax
    jz .Lnext_argument
    shl eax, 4
    lea r11, [ORACLE + FILES_OFF - 16 + rax]
    movzx edx, word ptr [r11 + FILE_NAME_LEN]
    mov rax, rcx
    sub rax, rdi
    cmp rax, rdx
    jne .Lnext_argument
    mov eax, [r11 + FILE_NAME]
    lea r9, [ORACLE + rax]
    xor eax, eax
.Lcompare_name:
    movzx r10d, byte ptr [rdi + rax]
    cmp r10b, [r9 + rax]
    jne .Lnext_argument
    inc eax
    cmp eax, edx
    jb .Lcompare_name

    movzx r10d, word ptr [r11 + FILE_COUNT]
    test r10d, r10d
    jz .Lnext_argument
    or FLAGS, EMITTED
    mov eax, [r11 + FILE_SUFFIX]
    lea r8, [ORACLE + rax]
    mov eax, [r11 + FILE_LENS]
    lea r9, [ORACLE + rax]
    sub rcx, rsi
.Lqueue_line:
    mov rax, IOV_COUNT
    shl rax, 4
    mov [IOV + rax], rsi
    mov [IOV + rax + 8], rcx
    movzx r11d, byte ptr [r9]
    inc r9
    mov [IOV + rax + 16], r8
    mov [IOV + rax + 24], r11
    add r8, r11
    add r8, rdx
    add IOV_COUNT, LINE_IOVS
    cmp IOV_COUNT, IOV_BATCH
    jb .Lqueued_line
    call flush
.Lqueued_line:
    dec r10d
    jnz .Lqueue_line
    jmp .Lnext_argument

.Ldot:
    call queue_suite
    jmp .Lnext_argument

.Lfinished:
    test FLAGS, SAW_PATH
    jnz .Lflush_rest
    call queue_suite
.Lflush_rest:
    test IOV_COUNT, IOV_COUNT
    jz .Lexit
    call flush
.Lexit:
    mov rdi, FLAGS
    shr rdi, 1
    mov eax, SYS_EXIT_GROUP
    syscall

queue_suite:
    or FLAGS, EMITTED
    mov rax, IOV_COUNT
    shl rax, 4
    lea rdx, [ORACLE + SUITE_OFF]
    mov [IOV + rax], rdx
    mov qword ptr [IOV + rax + 8], SUITE_LEN
    inc IOV_COUNT
    cmp IOV_COUNT, IOV_BATCH - LINE_IOVS
    ja flush
    ret

flush:
    push rcx
    push rsi
    push rdx
    mov eax, SYS_WRITEV
    mov edi, 1
    mov rsi, IOV
    mov rdx, IOV_COUNT
    syscall
    xor IOV_COUNT, IOV_COUNT
    pop rdx
    pop rsi
    pop rcx
    ret

    .p2align 4
oracle:
    .incbin "oracle.bin"
