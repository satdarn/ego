# Ego

Ego is a complete computing stack built from scratch:

1. **Ego CPU** — a custom 32-bit RISC instruction set with 16 general-purpose registers.
2. **Ego language** — a small, statically typed systems language, compiled today by a stage-0 compiler written in Zig. Self-hosting is Milestone 4.
3. **Ego OS** (in progress) — a minimal, POSIX-like kernel and shell. Assembly handles entry, traps, and context switching; kernel logic is Ego.

The project is intentionally vertical: every layer is designed to run the layer above it, and every milestone ends with something executing on the emulator.

## Status

_2026-12-12._

**Milestone 3 complete.** The ISA, emulator, assembler/linker, and the stage-0
Ego compiler are implemented. The compiler turns Ego source into Ego assembly,
assembles it, and writes an `EGOEXE` image that runs on `ego-emu`. The
acceptance programs — hello world/strings, factorial, structs/pointers, enums
with `match`, and arrays — live in [`lang/tests/`](lang/tests/) and run in the
test suite.

**Current work: Milestone 5, the kernel** (see [`os/`](os/)). The plan boots a
hybrid kernel with traps, syscalls, preemptive scheduling, a ramfs, and a
shell. Self-hosting (Milestone 4) is deliberately deferred until the OS
exists, because the kernel is the stronger vertical slice.

The kernel's first boot landed on 2026-12-12: `zig build run-os` links the
hand-written entry stub with the Ego kernel and prints `Ego OS 0.1` in
`ego-emu`. Traps, syscalls, and userland are next. The specifications in
[`docs/`](docs/) are the source of truth.

## Try it

The kernel boots today; the browser demo is still to come:

- `zig build run-os` — build `os/build/kernel.ego.exe` and boot it in
  `ego-emu`; prints `Ego OS 0.1`.
- **Browser demo** — the emulator compiled to WebAssembly plus an xterm.js
  front end, in the stretch phase (Days 14–17).

## Quick start

Requires Zig 0.17.0.

```sh
zig build test                                   # full test suite
zig build                                        # ego-emu, ego-asm, ego-cc
zig build run-os                                 # boot the kernel

./zig-out/bin/ego-cc lang/tests/hello.ego -o /tmp/hello.ego.exe
./zig-out/bin/ego-emu /tmp/hello.ego.exe
```

## Architecture

<!-- TODO(2026-12-24): replace with docs/architecture.png or a Mermaid diagram. -->

```
Ego source ──ego-cc──▶ Ego assembly ──ego-asm──▶ EGOEXE ──ego-emu──▶ Ego CPU
```

## Documentation

| Document | Contents |
|----------|----------|
| [docs/isa.md](docs/isa.md) | Instruction set, encodings, registers, traps, CSRs, memory map, assembly syntax |
| [docs/abi.md](docs/abi.md) | Register roles, calling convention, stack frames, syscall ABI, process startup |
| [docs/executable-format.md](docs/executable-format.md) | `EGOEXE` binary format, loading, position independence, symbols |
| [docs/language.md](docs/language.md) | Ego language syntax, types, semantics, modules, compiler pipeline, bootstrap plan |
| [docs/os.md](docs/os.md) | Kernel architecture, process model, scheduler, syscalls, VFS, drivers, userland |

## Toolchain

The host-side tools — emulator, assembler, bootstrap compiler, and image tools — are written in **Zig** and built with `zig build`. Zig is only the host implementation language; the Ego language and the Ego OS are separate. The reference toolchain targets Zig 0.17.x, and the version is pinned in `build.zig.zon`.

## Repository layout

```
ego/
├─ build.zig                  # Zig build orchestration
├─ build.zig.zon              # Zig package manifest
├─ docs/                      # specifications
├─ os/                        # kernel, boot, DEVLOG (Day 3 onward)
├─ src/
│  ├─ isa/                    # opcodes, encode/decode, disassembler
│  ├─ emu/                    # CPU, bus, UART, timer, block device, CLI
│  ├─ asm/                    # assembler and linker
│  └─ compiler/               # stage-0 compiler in Zig
└─ lang/
│  ├─ std/                    # Ego standard library
│  └─ tests/                  # Ego conformance programs
```

The self-hosted compiler (`lang/compiler/`), image tooling (`src/tools/`,
`images/`), and top-level integration suite (`tests/`) are planned but not
present yet. `os/` builds through `zig build os` and boots with
`zig build run-os`.

## Using the compiler

```sh
zig build
./zig-out/bin/ego-cc lang/tests/hello.ego -o hello.ego.exe
./zig-out/bin/ego-emu hello.ego.exe

./zig-out/bin/ego-cc --emit-asm lang/tests/factorial.ego -o factorial.s
./zig-out/bin/ego-cc --user --no-symbols program.ego -o program.ego.exe
./zig-out/bin/ego-cc --entry _start program.ego -o program.ego.exe

./zig-out/bin/ego-cc --no-start --link-asm os/boot.s os/kmain.ego \
    -o os/build/kernel.ego.exe
```

The compiler targets freestanding kernel images for now: by default a generated
`_start` calls `main(0, null, null)` and then executes `halt`. `--no-start`
suppresses that stub so a hand-written entry point can be supplied, and
`--link-asm <file>` (repeatable) prepends assembly text before compiler output.
There is no kernel or `libego` yet, so `--user` images only work for programs
that do not use syscalls.

## Milestones

| # | Milestone | Acceptance | Status |
|---|-----------|------------|--------|
| 0 | Scaffolding | Workspace builds; docs and test commands defined | done |
| 1 | Emulator + ISA | Assembled program prints over UART; timer and traps tested | done |
| 2 | Assembler/linker | Full ISA encodable; disassembler round-trips; `EGOEXE` produced | done |
| 3 | Language + Zig compiler | Factorial, strings, structs, and pointers run in the emulator | done |
| 4 | Self-hosting | Ego compiler passes the suite; stage1/stage2 outputs are identical | deferred |
| 5 | Kernel core | Boots, console, timer, scheduler, syscalls, ramfs | in progress |
| 6 | Userland | Shell runs; files, pipes, and multiple processes work | planned |
| 7 | POSIX subset | Conformance scripts pass; optional HDL/FPGA work | planned |

## Design principles

- **Vertical slices over layer completion.** Each milestone produces a running system.
- **Freeze the ISA early.** Instructions are added only when a real program needs them.
- **Keep the language small enough to self-host.** No generics, closures, exceptions, or GC in v1.
- **Specify ABIs and formats before implementing them.**
- **No MMU in the first OS.** User programs are position-independent; process isolation is a later hardware feature.
- **Everything is testable.** Golden encoding tests, language conformance tests, boot tests, and bootstrap fixed-point tests.

## License

MIT. See [LICENSE](LICENSE).
