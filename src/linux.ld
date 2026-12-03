ENTRY(_start)
SECTIONS
{
    . = 0x400000 + SIZEOF_HEADERS;
    .text : {
        *(.text.suite)
        . = ALIGN(0x10000);
        *(.text)
    }
    /DISCARD/ : { *(.note*) *(.comment) *(.data) *(.bss) }
}
