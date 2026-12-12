; Ego OS bootstrap.
;
; This is the Day 3 deliverable, not yet wired into `zig build`. It exists so
; the kernel entry contract is written down before the toolchain work that
; consumes it (`ego-cc --no-start --link-asm os/boot.s`).
;
; Contract with the emulator (docs/isa.md §8): after reset, pc = 0 and
; sp = ram_top, so _start must be placed at address 0 and must not rely on any
; other register being initialised.
;
; Day 4 adds the real trap entry in os/trap.s. Until then any trap halts with a
; non-zero status so a boot failure is loud rather than silent.

        .text
        .globl _start

_start:
        ; Install the direct-mode trap vector (mode 0 in bits [1:0]).
        la      t0, trap_entry
        csrw    mtvec, t0

        ; No kernel stack stays cached in mscratch until Day 4.
        li      t0, 0
        csrw    mscratch, t0

        call    main

        ; main is not expected to return; halt with its status if it does.
        halt

; Placeholder trap vector: replace on Day 4 with the TrapFrame save/restore
; stub described in docs/os.md §7.2.
trap_entry:
        li      a0, 1
        halt
