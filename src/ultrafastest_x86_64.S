#include "oracle.inc"

#define SYS_WRITE      1
#define SYS_WRITEV     20
#define SYS_EXIT_GROUP 231
#define IOV_BATCH      256
#define IOV_SIZE       16
#define PAGE_SIZE      4096
#define CALL_SPACE     64

#define SAW_PATH    1
#define EMITTED     2
#define SMALL_AGAIN 4

#define ARGC        [rsp]
#define ARGV(index) [rsp + 8 + (index) * 8]
#define FLAGS       qword ptr [rsp - 48]

#define ARG_NEXT  rbx
#define ORACLE    r12
#define ARG_END   r13
#define IOV_COUNT r14
#define IOV_LIMIT r15
#define IOV       rbp

    .intel_syntax noprefix

/*
 * The kernel maps up to 16 cached pages around a faulting address, within
 * one 64 KiB-aligned window. src/linux.ld puts the general path and its
 * tables first, then the answer text, which this process never reads, and
 * starts the fast path on a new 64 KiB boundary. The fast path's first
 * fault then maps only its own page.
 */
    .section .text.suite, "a"
suite:
    .incbin "suite.bin"

    .text
    .globl _start
_start:
#ifndef NO_FAST_PATH
    cmp qword ptr ARGC, FAST_ARGC
    jne .Lgeneral
    mov rsi, ARGV(1)
    mov rax, ARGV(FAST_ARGC - 1)
    sub rax, rsi
    cmp rax, FAST_LAST_OFF
    jne .Lgeneral

    lea rdi, [rip + argv_blob]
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
    lea rsi, [rip + suite]
    mov edx, SUITE_LEN
    syscall
    mov eax, SYS_EXIT_GROUP
    mov edi, 1
    syscall
#else
    jmp .Lgeneral
#endif

    .p2align 4
argv_blob:
    .incbin "argv.bin"

    .section .text.general, "ax"
    .p2align 4
oracle:
    .incbin "oracle.bin"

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

/*
 * The page that holds the stack pointer is already mapped. The first two
 * batches of iovecs use the free part of it, so a short output adds no page
 * fault. Later batches use IOV_BATCH entries below that page.
 */
.Lno_option:
    lea rax, [rsp - CALL_SPACE]
    mov IOV, rsp
    and IOV, -PAGE_SIZE
    mov IOV_LIMIT, rax
    sub IOV_LIMIT, IOV
    sar IOV_LIMIT, 4
    sub IOV_LIMIT, 1
    jg .Lsmall_batch
    and rax, -16
    lea IOV, [rax - IOV_BATCH * IOV_SIZE]
    mov IOV_LIMIT, IOV_BATCH - 1
.Lsmall_batch:
    xor IOV_COUNT, IOV_COUNT
    mov FLAGS, 0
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

    /* Linux packs the argument strings one after another. */
    cmp ARG_NEXT, ARG_END
    jae .Llast_argument
    mov rdi, [ARG_NEXT]
    dec rdi
    jmp .Lfound_end
.Llast_argument:
    mov rdi, rsi
.Lfind_end:
    cmp byte ptr [rdi], 0
    je .Lfound_end
    inc rdi
    jmp .Lfind_end
.Lfound_end:
    mov r8, rsi
    call find_file
    test r11, r11
    jz .Lfind_basename

    /*
     * The names are stored in order, each followed by a NUL, just as Linux
     * stores the arguments. Later arguments that name the next files in
     * order match those bytes, so one comparison covers the whole run. It
     * stops before the last argument, whose end the stack may not cover.
     */
    mov r8, r11
    lea rax, [ARG_NEXT + 8]
    cmp rax, ARG_END
    jae .Lrun_done
    lea rax, [ORACLE + FILES_OFF + FILES_LEN - (1 << FILE_SHIFT)]
    cmp r11, rax
    jae .Lrun_done
    mov rcx, [ARG_NEXT]
    mov rax, [ARG_NEXT + 8]
    sub rax, rcx
    dec rax
    movzx r10d, word ptr [r11 + (1 << FILE_SHIFT) + FILE_NAME_LEN]
    cmp rax, r10
    jne .Lrun_done
    mov eax, [r11 + (1 << FILE_SHIFT) + FILE_NAME]
    lea r10, [rip + argv_blob]
    mov rax, [r10 + rax]
    cmp rax, [rcx]
    jne .Lrun_done
    mov rcx, [ARG_END - 8]
    sub rcx, rsi
    mov eax, [r11 + FILE_NAME]
    lea r9, [rip + argv_blob]
    add r9, rax
    lea rax, [rip + argv_blob + ARGV_LEN]
    sub rax, r9
    cmp rcx, rax
    cmova rcx, rax
    cmp rcx, 16
    jl .Lrun_done
    xor eax, eax
.Lrun_chunk:
    lea r10, [rax + 16]
    cmp r10, rcx
    ja .Lrun_tail
    movdqu xmm0, [rsi + rax]
    movdqu xmm1, [r9 + rax]
    pcmpeqb xmm0, xmm1
    pmovmskb r10d, xmm0
    cmp r10d, 0xffff
    jne .Lrun_mismatch
    add rax, 16
    jmp .Lrun_chunk
.Lrun_tail:
    lea rax, [rcx - 16]
    movdqu xmm0, [rsi + rax]
    movdqu xmm1, [r9 + rax]
    pcmpeqb xmm0, xmm1
    pmovmskb r10d, xmm0
    cmp r10d, 0xffff
    je .Lrun_matched_all
.Lrun_mismatch:
    not r10d
    bsf r10d, r10d
    add rax, r10
    jmp .Lrun_count
.Lrun_matched_all:
    mov rax, rcx
.Lrun_count:
    lea rcx, [rsi + rax]
.Lrun_next:
    lea rdx, [ARG_NEXT + 8]
    cmp rdx, ARG_END
    jae .Lrun_done
    mov rdx, [ARG_NEXT + 8]
    dec rdx
    cmp rdx, rcx
    jae .Lrun_done
    add ARG_NEXT, 8
    add r8, 1 << FILE_SHIFT
    jmp .Lrun_next
.Lrun_done:
    mov eax, [r11 + FILE_SLICE]
    mov ecx, [r8 + FILE_SLICE]
    add ecx, [r8 + FILE_SLICE_LEN]
    sub ecx, eax
    jz .Lnext_argument
    or FLAGS, EMITTED
    lea rdx, [rip + suite]
    add rdx, rax
    call queue_slice
    jmp .Lnext_argument

.Lfind_basename:
    mov r8, rdi
.Lfind_slash:
    cmp r8, rsi
    je .Lnext_argument
    cmp byte ptr [r8 - 1], '/'
    je .Lfound_slash
    dec r8
    jmp .Lfind_slash
.Lfound_slash:
    call find_file
    test r11, r11
    jz .Lnext_argument
    movzx r10d, word ptr [r11 + FILE_COUNT]
    test r10d, r10d
    jz .Lnext_argument
    or FLAGS, EMITTED

.Lprefixed:
    mov rcx, rdi
    sub rcx, rsi
    mov eax, [r11 + FILE_SUFFIX]
    lea r8, [rip + suite]
    add r8, rax
    mov eax, [r11 + FILE_LENS]
    lea r9, [ORACLE + rax]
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
    add IOV_COUNT, 2
    cmp IOV_COUNT, IOV_LIMIT
    jb .Lqueued_line
    call flush
.Lqueued_line:
    dec r10d
    jnz .Lqueue_line
    jmp .Lnext_argument

.Ldot:
    or FLAGS, EMITTED
    call queue_suite
    jmp .Lnext_argument

.Lfinished:
    test FLAGS, SAW_PATH
    jnz .Lflush_rest
    or FLAGS, EMITTED
    call queue_suite
.Lflush_rest:
    test IOV_COUNT, IOV_COUNT
    jz .Lexit
    call flush
.Lexit:
    mov rdi, FLAGS
    shr rdi, 1
    and edi, 1
    mov eax, SYS_EXIT_GROUP
    syscall

/* Sets r11 to the FILES entry named by [r8, rdi), or to 0. Sets rdx to the length. */
find_file:
    xor r11d, r11d
    mov rdx, rdi
    sub rdx, r8
    lea rax, [rdx - MIN_NAME_LEN]
    cmp rax, MAX_NAME_LEN - MIN_NAME_LEN
    ja .Lfind_file_done
    mov r9, [ORACLE + HASH_PARAMS_OFF + 8]
    mov r10, [ORACLE + HASH_PARAMS_OFF]
    xor r10, [r8]
    imul r10, r9
    xor r10, [r8 + 8]
    imul r10, r9
    xor r10, [rdi - 16]
    imul r10, r9
    xor r10, [rdi - 8]
    xor r10, rdx
    imul r10, r9
    shr r10, HASH_SHIFT
    movzx eax, byte ptr [ORACLE + SLOTS_OFF + r10]
    test eax, eax
    jz .Lfind_file_done
    shl eax, FILE_SHIFT
    lea rcx, [ORACLE + FILES_OFF - (1 << FILE_SHIFT) + rax]
    movzx eax, word ptr [rcx + FILE_NAME_LEN]
    cmp rax, rdx
    jne .Lfind_file_done
    mov eax, [rcx + FILE_NAME]
    lea r9, [rip + argv_blob]
    add r9, rax
    lea r10, [rdx - 16]
    mov eax, 16
    cmp r10, rax
    cmovb rax, r10
    movdqu xmm0, [r8]
    movdqu xmm1, [r9]
    pcmpeqb xmm0, xmm1
    movdqu xmm1, [r8 + rax]
    movdqu xmm2, [r9 + rax]
    pcmpeqb xmm1, xmm2
    pand xmm0, xmm1
    movdqu xmm1, [r8 + r10]
    movdqu xmm2, [r9 + r10]
    pcmpeqb xmm1, xmm2
    pand xmm0, xmm1
    pmovmskb eax, xmm0
    cmp eax, 0xffff
    jne .Lfind_file_done
    mov r11, rcx
.Lfind_file_done:
    ret

queue_suite:
    lea rdx, [rip + suite]
    mov ecx, SUITE_LEN

/* Adjacent pieces of the answer text become one iovec. */
queue_slice:
    mov rax, IOV_COUNT
    shl rax, 4
    jz .Lnew_iovec
    mov rdi, [IOV + rax - 16]
    add rdi, [IOV + rax - 8]
    cmp rdi, rdx
    jne .Lnew_iovec
    add [IOV + rax - 8], rcx
    ret
.Lnew_iovec:
    mov [IOV + rax], rdx
    mov [IOV + rax + 8], rcx
    inc IOV_COUNT
    cmp IOV_COUNT, IOV_LIMIT
    jae flush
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
    cmp IOV_LIMIT, IOV_BATCH - 1
    je .Lflushed
    /* flush always runs one call below the main code, with three pushes. */
    test qword ptr [rsp + 32 - 48], SMALL_AGAIN
    jnz .Lbig_batch
    or qword ptr [rsp + 32 - 48], SMALL_AGAIN
    jmp .Lflushed
.Lbig_batch:
    sub IOV, IOV_BATCH * IOV_SIZE
    mov IOV_LIMIT, IOV_BATCH - 1
.Lflushed:
    pop rdx
    pop rsi
    pop rcx
    ret
