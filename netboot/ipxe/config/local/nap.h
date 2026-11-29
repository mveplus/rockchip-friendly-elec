/* U-Boot runs EFI applications with interrupts disabled, so iPXE's default
 * EFI nap (cpu_halt = "wfi" on ARM) never wakes up: iPXE freezes in its
 * first idle loop (the "Press Ctrl-B" prompt, `sleep`, DHCP...). Poll
 * instead. This tree's config/nap.h reads only config/local/nap.h. */
#undef NAP_EFI
#define NAP_NULL
