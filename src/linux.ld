ENTRY(_start)
SECTIONS
{
    . = 0x400000 + SIZEOF_HEADERS;
    .text : {
        *(.text.general)
        *(.text.suite)
        . = ALIGN(0x10000);
        *(.text)
    }
    /DISCARD/ : { *(.note*) *(.comment) *(.data) *(.bss) }
}
