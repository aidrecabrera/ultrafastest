/*
 * Translated to x86_64 from src/ultrafaster.S in
 * https://github.com/AlexWaygood/ultrafaster, to time it on x86_64.
 * known.inc is ultrafaster's generated table; cpp strips its // comments.
 */
    .intel_syntax noprefix
    .text
    .globl main
main:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40

    mov r12d, edi
    mov r13, rsi
    mov ebx, 1
    xor r14d, r14d
    mov dword ptr [rbp - 48], 0
    lea r15, [rip + output_buffer]
    mov [rbp - 56], r15

.Largument_loop:
    cmp ebx, r12d
    jge .Larguments_finished
    mov rax, [r13 + rbx * 8]
    mov [rbp - 64], rax
    inc ebx

    mov rdi, rax
    lea rsi, [rip + check_word]
    call strings_equal
    test eax, eax
    jnz .Largument_loop

    mov rdi, [rbp - 64]
    cmp byte ptr [rdi], '-'
    jne .Lpath_argument

    lea rsi, [rip + short_help]
    call strings_equal
    test eax, eax
    jnz .Lshow_help
    mov rdi, [rbp - 64]
    lea rsi, [rip + long_help]
    call strings_equal
    test eax, eax
    jnz .Lshow_help
    mov rdi, [rbp - 64]
    lea rsi, [rip + short_version]
    call strings_equal
    test eax, eax
    jnz .Lshow_version
    mov rdi, [rbp - 64]
    lea rsi, [rip + long_version]
    call strings_equal
    test eax, eax
    jnz .Lshow_version
    jmp .Largument_loop

.Lpath_argument:
    mov dword ptr [rbp - 48], 1
    lea rsi, [rip + dot_word]
    call strings_equal
    test eax, eax
    jnz .Lemit_entire_suite

    mov rdi, [rbp - 64]
    call basename
    mov [rbp - 72], rax
    lea rax, [rip + known_files]
    mov [rbp - 80], rax
.Lfind_known_file:
    mov rax, [rbp - 80]
    mov rsi, [rax]
    test rsi, rsi
    jz .Largument_loop
    mov rdi, [rbp - 72]
    call strings_equal
    test eax, eax
    jnz .Lknown_file_found
    add qword ptr [rbp - 80], 24
    jmp .Lfind_known_file

.Lknown_file_found:
    mov rdi, [rbp - 64]
    mov rsi, [rbp - 80]
    call emit_entry
    jmp .Largument_loop

.Lemit_entire_suite:
    call emit_suite
    jmp .Largument_loop

.Larguments_finished:
    cmp dword ptr [rbp - 48], 0
    jne .Lflush_output
    call emit_suite
.Lflush_output:
    mov rsi, [rbp - 56]
    mov rdx, r15
    sub rdx, rsi
    jz .Lreturn_status
    mov edi, 1
    call write@PLT
.Lreturn_status:
    mov eax, r14d
    jmp .Lreturn

.Lshow_help:
    lea rdi, [rip + help_text]
    jmp .Lwrite_message
.Lshow_version:
    lea rdi, [rip + version_text]
.Lwrite_message:
    mov r15, [rbp - 56]
    call append_string
    mov edi, 1
    mov rsi, [rbp - 56]
    mov rdx, r15
    sub rdx, rsi
    call write@PLT
    xor eax, eax

.Lreturn:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

strings_equal:
    movzx eax, byte ptr [rdi]
    movzx ecx, byte ptr [rsi]
    inc rdi
    inc rsi
    cmp eax, ecx
    jne .Ldifferent_strings
    test eax, eax
    jnz strings_equal
    mov eax, 1
    ret
.Ldifferent_strings:
    xor eax, eax
    ret

basename:
    mov rax, rdi
.Lscan_basename:
    movzx ecx, byte ptr [rdi]
    inc rdi
    test ecx, ecx
    jz .Lbasename_finished
    cmp ecx, '/'
    cmove rax, rdi
    jmp .Lscan_basename
.Lbasename_finished:
    ret

append_string:
    movzx eax, byte ptr [rdi]
    inc rdi
    test eax, eax
    jz .Lappend_finished
    mov [r15], al
    inc r15
    jmp append_string
.Lappend_finished:
    ret

append_decimal:
    sub rsp, 32
    lea r9, [rsp + 32]
    mov r10d, 10
.Ldivide_decimal:
    xor edx, edx
    div r10
    add edx, '0'
    dec r9
    mov [r9], dl
    test rax, rax
    jnz .Ldivide_decimal
    lea r10, [rsp + 32]
.Lcopy_decimal:
    cmp r9, r10
    je .Ldecimal_finished
    movzx eax, byte ptr [r9]
    inc r9
    mov [r15], al
    inc r15
    jmp .Lcopy_decimal
.Ldecimal_finished:
    add rsp, 32
    ret

emit_entry:
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov [rbp - 8], rdi
    mov rax, [rsi + 8]
    mov [rbp - 16], rax
    mov rax, [rsi + 16]
    mov [rbp - 24], rax
.Lemit_next_diagnostic:
    cmp qword ptr [rbp - 24], 0
    je .Lentry_finished
    mov rdi, [rbp - 8]
    call append_string
    mov byte ptr [r15], ':'
    inc r15
    mov rcx, [rbp - 16]
    movzx eax, word ptr [rcx]
    add rcx, 2
    mov [rbp - 16], rcx
    call append_decimal
    lea rdi, [rip + diagnostic_suffix]
    call append_string
    mov r14d, 1
    dec qword ptr [rbp - 24]
    jmp .Lemit_next_diagnostic
.Lentry_finished:
    leave
    ret

emit_suite:
    push rbx
    lea rbx, [rip + known_files]
.Lemit_next_file:
    mov rdi, [rbx]
    test rdi, rdi
    jz .Lsuite_finished
    mov rsi, rbx
    call emit_entry
    add rbx, 24
    jmp .Lemit_next_file
.Lsuite_finished:
    pop rbx
    ret

    .data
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
version_text:
    .asciz "ultrafaster 0.1.0\n"
help_text:
    .asciz "usage: ultrafaster [check] [OPTIONS] [PATH ...]\n\nThe world's fastest Python type checker. Accuracy sold separately.\n"
diagnostic_suffix:
    .asciz ":1: error[ultrafaster] this line is famously incorrect\n"

#include "known.inc"

    .section .bss
    .p2align 4
output_buffer:
    .zero 262144

    .section .note.GNU-stack,"",@progbits
