# Ego OS

A minimal kernel, shell, and userland for the Ego CPU/compiler stack.

This directory is the OS milestone. `zig build os` links `boot.s` with
`kmain.ego` into `os/build/kernel.ego.exe`, and `zig build run-os` boots that
image in `ego-emu`. The first boot prints `Ego OS 0.1` over UART.

Read [`../docs/os.md`](../docs/os.md) for the full design. This file records
the decisions that are *locked* and the subset that v0.1 will actually
implement; if the two disagree, `docs/os.md` is the source of truth for
semantics and this file is the source of truth for scope.

## Status

| Area | State |
|---|---|
| Boot + banner over UART | done — Day 3 |
| Trap entry, `ecall`, `eret` | planned — Day 4 |
| Process loader (EGOEXE) | planned — Day 6 |
| Syscalls | planned — Day 7 |
| Preemptive scheduler | planned — Day 8 |
| `spawn` / `wait` | planned — Day 9 |
| ramfs | planned — Day 10 |
| Shell | planned — Days 11–12 |
| Browser demo | stretch — Days 14–17 |

## Locked decisions

These are copied from the project schedule (§2) and are not reopened during the
kernel milestone.

1. **Kernel language split.** Trap entry, context switch, and `_start` are Ego
   assembly. Kernel logic, scheduler, syscalls, ramfs, and shell are Ego. This
   is a **hybrid stage-0 kernel**; the OS is not "fully written in Ego" and the
   README must not say it is.
2. **Address space.** Single address space, no MMU. Kernel at
   `0x0000_0000`, process slots at `0x0080_0000`, 1 MiB per slot, MMIO at
   `0xFFFF_0000`.
3. **Process creation.** `spawn` only. No `fork` — there is no MMU and no
   pointer relocation, so an address space cannot be copied.
4. **Scheduling.** Timer interrupt every 1 ms; 10-tick quantum; round-robin
   FIFO ready queue; one idle process.
5. **Syscall ABI.** Number in `t0`, arguments in `a0`–`a5`, return in `a0`,
   `ecall` from user mode, kernel advances `mepc` by 4.
6. **Filesystem.** ramfs only. No disk. The initial filesystem is embedded in
   the kernel image.
7. **Toolchain.** `ego-cc` gained `--no-start` and `--link-asm <file>` so
   hand-written assembly can be linked with compiler output. Kernel and user
   programs both use this path.
8. **Compiler gaps to avoid.** No `i64`/`u64` code generation, no aggregate
   returns, no static pointer/relocation initializers. Use `u32`,
   out-pointers, and runtime initialization.

## Memory map

64 MiB of RAM, matching [`../docs/isa.md`](../docs/isa.md) §7.1.

| Range | Size | Use |
|---|---|---|
| `0x0000_0000`–`0x007F_FFFF` | 8 MiB | Kernel image, kernel stacks, kernel heap |
| `0x0080_0000`–`0x037F_FFFF` | 48 MiB | Process slots (48 × 1 MiB) |
| `0x0380_0000`–`0x03FF_FFFF` | 8 MiB | Reserved |
| `0xFFFF_0000`–`0xFFFF_00FF` | 256 B | UART |
| `0xFFFF_0100`–`0xFFFF_01FF` | 256 B | Timer |
| `0xFFFF_0FFC`–`0xFFFF_0FFF` | 4 B | Poweroff (write `1` to stop) |

Reset state: `pc = 0`, all registers zero except `sp = 0x0400_0000`, so `_start`
does not need to set the stack.

## Syscall subset (v0.1)

Numbers are the stable Ego numbers from [`../docs/os.md`](../docs/os.md) §7.4.
Only this subset is implemented in v0.1; everything else returns `-ENOSYS`.

| # | Name | Notes |
|---:|---|---|
| 0 | `exit` | Does not return |
| 1 | `read` | fd, buf, count |
| 2 | `write` | fd, buf, count |
| 3 | `open` | path, flags, mode |
| 4 | `close` | fd |
| 5 | `lseek` | fd, offset, whence |
| 9 | `getpid` | |
| 15 | `spawn` | path, argv, envp — replaces `fork` |
| 16 | `wait` | status out-pointer |
| 21 | `yield` | |
| 24 | `getppid` | |

Not in v0.1: `stat`, `mkdir`, `unlink`, `sleep`, `sbrk`, `pipe`, `dup`,
`dup2`, `exec`, `chdir`, `getcwd`, `ioctl`, `kill`, `time`, `brk`. Paths are
flat for the first cut (no `mkdir`), which keeps ramfs small.

Error convention: `a0` holds a negative errno on failure (`-EINVAL`,
`-ENOENT`, `-ENOSYS`, ...). See `docs/os.md` §7.6.

## Build commands

```sh
zig build test      # full suite; also builds the kernel image
zig build os        # link os/boot.s + os/kmain.ego -> os/build/kernel.ego.exe
zig build run-os    # build and boot in ego-emu (prints "Ego OS 0.1")
```

The kernel image can also be built by hand:

```sh
./zig-out/bin/ego-cc --no-start --link-asm os/boot.s os/kmain.ego \
    -o os/build/kernel.ego.exe
./zig-out/bin/ego-emu os/build/kernel.ego.exe
```

`zig build user` (hello, counter, args, cat, ls, sh) is still future work.

## Non-goals

No MMU, virtual memory, `fork`, demand paging, networking, SMP, dynamic
linking, disk filesystem (`egofs`), full POSIX, job control, signal handlers,
GUI, or compiler self-hosting in this milestone.

The README should say **"POSIX-like, not POSIX"**.

## Layout

```
os/
├─ README.md    # this file: decisions, scope, memory map, syscalls
├─ DEVLOG.md    # one entry per working day
├─ boot.s       # _start + trap vector stub (Day 3/4)
└─ kmain.ego    # kernel entry, banner (Day 3)
```

`boot.s` calls `main`. The stage-0 compiler's reachability root is `main`, so
the kernel entry keeps that name rather than the `kmain` sketched in
[`../docs/os.md`](../docs/os.md).
