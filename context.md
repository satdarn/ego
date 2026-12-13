# Context — Ego handoff

_2026-12-12 · branch `main` · commit `accad87`_

Short brief for an agent picking this up on another machine. The deep
specifications are in `docs/` and win over this file. The long Milestone-3
handoff (compiler internals, Zig 0.17 quirks, full history) is preserved in
[`context-milestone-3.md`](context-milestone-3.md).

## What this is

Ego is a from-scratch computing stack, built bottom-up and vertically:

1. **ISA** — custom 32-bit RISC, 16 GPRs, `docs/isa.md`.
2. **Emulator** (`ego-emu`) and **assembler/linker** (`ego-asm`).
3. **Language** — compiled by a stage-0 compiler (`ego-cc`) written in Zig.
4. **OS** — a minimal hybrid kernel, in progress.

Public repo: <https://github.com/satdarn/ego> (MIT).

## State right now

- Milestones 0–3 are **done**: ISA, emulator, assembler/linker, compiler, and
  the conformance corpus in `lang/tests/`. `zig build test` is green.
- Days 1–3 of the 23-day OS plan **shipped**: public repo, MIT license, CI
  (`.github/workflows/ci.yml`), `os/` skeleton, milestones M1–M5, issues #1–#5.
- Day 3 wired the toolchain: `ego-cc --no-start` and repeatable
  `--link-asm <file>`, plus `zig build os` and `zig build run-os`.
  `zig build test` also builds the kernel image.
- `zig build run-os` boots `os/boot.s` + `os/kmain.ego` and prints
  `Ego OS 0.1`.
- Two facts worth knowing:
  - `os/boot.s` supplies `_start` and calls `main`; `--no-start` suppresses the
    compiler's generated stub but keeps the root-`main` check.
  - The kernel entry is `main`, not the `kmain` sketched in `docs/os.md`,
    because `main` is the stage-0 compiler's reachability root.

## Toolchain

Zig **0.17.0** is required (`build.zig.zon` pins it).

```sh
zig build test                                   # full suite (green)
zig fmt --check build.zig build.zig.zon src lang os
zig build                                        # ego-emu, ego-asm, ego-cc
zig build run-os                                 # boot the kernel

./zig-out/bin/ego-cc lang/tests/hello.ego -o /tmp/hello.ego.exe
./zig-out/bin/ego-emu /tmp/hello.ego.exe
```

Do not use `Build.args` (removed in 0.17). Do not replace the manual
`-Doptimize` handling in `build.zig` with `standardOptimizeOption`.

## Next task: Day 4 — traps

**Goal:** take a trap, dispatch it in Ego, and return with `eret` (issue #3).

1. `os/trap.s` — direct-mode vector installed by `boot.s`. Save the caller
   state, call an Ego dispatcher, restore, `eret`. Keep `ecall` from user mode
   as the first supported cause.
2. `os/kmain.ego` — add the dispatcher: read `mcause`/`mepc`, handle `ecall`
   (syscall number in `t0`, arguments in `a0`–`a5`, return in `a0`), advance
   `mepc` by 4, and log unknown traps.
3. Add an emulator/compiler test that executes `ecall` and returns to the
   instruction after it; keep `zig build test` green.
4. Update `os/README.md` status, `os/DEVLOG.md`, and this file; close issue #3.

Do not start the scheduler or syscall table yet — Day 4 is only the trap
round trip.

## Hard constraints

- **Do not change the ISA** without updating `docs/isa.md` first.
- The OS is **hybrid**: assembly for `_start`, traps, and context switch; Ego
  for kernel logic. Never claim it is fully written in Ego.
- Single address space, **no MMU, no `fork`**; `spawn` is the only primitive.
- Compiler gaps to design around: no `i64`/`u64` codegen, no aggregate
  returns, no aggregate/global-pointer static initializers. Use `u32`,
  out-pointers, runtime initialization.
- `EGOEXE` has **no relocations**; initialise address-dependent globals at
  runtime with `la`.
- Keep compiler output deterministic (stable source order, no hash-map
  iteration in codegen).
- Zig 0.17: `@backingInt`/`@fromBackingInt`, `@splat` (not `**`),
  `std.ArrayList` is unmanaged, CLIs use `std.process.Init` and `std.Io`.

## Where things live

| Path | Contents |
|---|---|
| `docs/isa.md` | ISA, encodings, traps, CSRs, memory map, asm syntax |
| `docs/abi.md` | Calling convention, stack frames, syscall ABI |
| `docs/executable-format.md` | `EGOEXE` layout, loading, position independence |
| `docs/language.md` | Language, compiler pipeline, bootstrap plan |
| `docs/os.md` | Kernel architecture, processes, scheduler, VFS, userland |
| `src/compiler/` | `driver.zig`, `codegen.zig`, `main.zig`, `tests.zig` |
| `os/boot.s` | Hand-written `_start` and trap-vector stub |
| `os/kmain.ego` | Kernel entry, banner |
| `os/README.md` | Locked kernel decisions, memory map, v0.1 syscall subset |
| `os/DEVLOG.md` | Daily log (Days 0–3) |
| `plan/` | Local planning notes, git-ignored on purpose |

## Checkpoints

CP1 (boot + trap + input) is due **2026-12-16**; the minimum shippable shell
demo is **2026-12-27**; launch is **2027-01-06**. Never cut tests, README, the
public repo, or the demo capture.
