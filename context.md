# Context — Ego handoff

_2026-12-12 · branch `main` · commit `9b69588`_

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
- Day 1 of the 23-day OS plan **shipped**: public repo, MIT license, CI
  (`.github/workflows/ci.yml`), `os/` skeleton, milestones M1–M5, issues #1–#5.
- **No kernel code builds yet.** `os/` contains the written contract and
  stubs; it is not wired into `zig build`.
- Two facts worth knowing:
  - `os/kmain.ego` already compiles today and prints `Ego OS 0.1` using the
    compiler's generated `_start`.
  - Manually concatenating `os/boot.s` with `ego-cc --emit-asm` output (minus
    the generated `_start`) assembles and boots. The Day 3 fallback is proven.
  - Both are recorded in `os/DEVLOG.md`.

## Toolchain

Zig **0.17.0** is required (`build.zig.zon` pins it).

```sh
zig build test                                   # full suite (green)
zig fmt --check build.zig build.zig.zon src lang os
zig build                                        # ego-emu, ego-asm, ego-cc

./zig-out/bin/ego-cc lang/tests/hello.ego -o /tmp/hello.ego.exe
./zig-out/bin/ego-emu /tmp/hello.ego.exe
```

Do not use `Build.args` (removed in 0.17). Do not replace the manual
`-Doptimize` handling in `build.zig` with `standardOptimizeOption`.

## Next task: Day 3 — toolchain + first boot

**Goal:** `zig build run-os` prints `Ego OS 0.1` and exits 0.

1. `src/compiler/codegen.zig` — split `emitStart()`: keep the
   "root module must define 'main'" check, but skip emitting `_start` when
   `no_start` is set. Thread a `GenerateOptions` through `generate()`.
2. `src/compiler/driver.zig` — add to `Options`:
   `no_start: bool = false` and `link_asm: []const []const u8 = &.{}`
   (assembly **text**, not paths). `compileToAssembly` concatenates the
   `link_asm` blocks before the generated text. Leave `writeImage` alone.
3. `src/compiler/main.zig` — parse `--no-start` and repeatable
   `--link-asm <file>`; read the files with the existing `io`. Clean error +
   exit 1 on a missing file.
4. `src/compiler/tests.zig` — use the existing `compile()`/`run()` helpers to
   assert a `no_start` + `link_asm` image runs and produces the expected UART
   output; add a duplicate-`_start` negative case.
5. `build.zig` — add `os` (`mkdir -p os/build`, then
   `ego-cc --no-start --link-asm os/boot.s os/kmain.ego -o os/build/kernel.ego.exe`)
   and `run-os` (run `ego-emu` on that image). Add `os` to the `test` step.
6. Update `README.md` status, `os/README.md` status table, `os/DEVLOG.md`;
   close issues #1 and #2.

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
| `os/README.md` | Locked kernel decisions, memory map, v0.1 syscall subset |
| `os/DEVLOG.md` | Daily log, including the proven Day 3 fallback |
| `plan/` | Local planning notes, git-ignored on purpose |

## Checkpoints

CP1 (boot + trap + input) is due **2026-12-16**; the minimum shippable shell
demo is **2026-12-27**; launch is **2027-01-06**. Never cut tests, README, the
public repo, or the demo capture.
