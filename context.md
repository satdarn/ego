# Context: Milestone 3 complete — stage-0 Ego compiler runs in the emulator

This file is a handoff for the next agent working on the Ego project. It records
what exists today, the decisions and quirks discovered while building it, and
the intended next steps. The specifications in `docs/` remain the source of
truth; if this file and the docs disagree, the docs win until deliberately
revised.

## 1. Project snapshot

- The repository contains a working Zig build and four implemented layers:
  - `src/isa` — Ego ISA 0.1 encode/decode library.
  - `src/emu` — emulator, devices, `EGOEXE` loader, and `ego-emu` CLI.
  - `src/asm` — assembler/linker, `EGOEXE` writer, disassembler, `ego-asm` CLI.
  - `src/compiler` — stage-0 Ego compiler and `ego-cc` CLI.
- Milestone 3 acceptance is implemented. The programs in `lang/tests/` compile
  through `ego-cc`, load in `ego-emu`, and produce the expected UART output and
  exit status:
  - `hello.ego` — strings and console output.
  - `factorial.ego` — recursion, loops, calls, and formatted printing.
  - `structs.ego` — structs, pointers, linked-list traversal.
  - `enums.ego` — enums and `match`.
  - `arrays.ego` — fixed arrays and pointer indexing.
- There is still no kernel, OS, `libego`, syscall layer, or self-hosted Ego
  compiler.
- Host toolchain: **Zig 0.17.0**, installed at `/home/josep/.zvm/bin/zig`.
- `zig build test` passes in the default (`ReleaseSafe`), explicit
  `-Doptimize=ReleaseSafe`, `-Doptimize=Debug`, `--release=fast`, and
  `--release=safe` configurations. `zig fmt --check` reports no changes.
- The ISA was **not** changed for the compiler. The compiler consumes
  `ego_asm` (and transitively `ego_isa`) instead of reimplementing encoding or
  image writing.
- No external dependencies.

## 2. Repository layout (current)

```text
ego/
├─ build.zig
├─ build.zig.zon
├─ context.md
├─ README.md
├─ docs/
│  ├─ abi.md
│  ├─ executable-format.md
│  ├─ isa.md
│  ├─ language.md
│  └─ os.md
├─ lang/
│  ├─ std/
│  │  ├─ core.ego
│  │  ├─ io.ego
│  │  ├─ mem.ego
│  │  ├─ string.ego
│  │  └─ embedded.zig      # embeds the .ego sources for the compiler
│  └─ tests/
│     ├─ hello.ego
│     ├─ factorial.ego
│     ├─ structs.ego
│     ├─ enums.ego
│     ├─ arrays.ego
│     └─ embedded.zig      # embeds conformance sources for tests
└─ src/
   ├─ isa/
   ├─ emu/
   ├─ asm/
   └─ compiler/
      ├─ root.zig
      ├─ lexer.zig
      ├─ ast.zig
      ├─ parser.zig
      ├─ types.zig
      ├─ check.zig
      ├─ codegen.zig
      ├─ diagnostics.zig
      ├─ driver.zig
      ├─ main.zig          # ego-cc
      └─ tests.zig         # end-to-end compiler tests
```

The README's planned `src/tools/`, `images/`, `os/`, and `lang/compiler/`
directories do not exist yet.

## 3. Toolchain and commands

```sh
zig version        # must print 0.17.0
zig build test     # default optimize is ReleaseSafe
zig build test -Doptimize=ReleaseSafe
zig build test -Doptimize=Debug
zig build test --release=fast   # or --release=safe / --release=small
zig build                       # builds ego-emu, ego-asm, and ego-cc
zig fmt --check build.zig build.zig.zon src lang
```

Run the CLIs directly; the `run` build step does not forward user arguments
because Zig 0.17 removed `Build.args`.

```sh
# Compile and run the acceptance programs
./zig-out/bin/ego-cc lang/tests/hello.ego -o /tmp/hello.ego.exe
./zig-out/bin/ego-emu /tmp/hello.ego.exe

# Emit assembly for debugging or golden tests
./zig-out/bin/ego-cc --emit-asm lang/tests/factorial.ego -o /tmp/factorial.s

# CLI options
./zig-out/bin/ego-cc program.ego -o program.ego.exe
./zig-out/bin/ego-cc --emit-asm program.ego -o program.s
./zig-out/bin/ego-cc --user program.ego -o program.ego.exe
./zig-out/bin/ego-cc --no-symbols program.ego -o program.ego.exe
./zig-out/bin/ego-cc --entry _start program.ego -o program.ego.exe
./zig-out/bin/ego-cc --stdlib lang program.ego -o program.ego.exe
./zig-out/bin/ego-cc --help
```

`--stdlib` selects an on-disk standard-library root containing `std/`.
Otherwise the compiler uses the embedded sources from `lang/std`.

## 4. Compiler architecture (actual)

The stage-0 compiler is deliberately simpler than the target pipeline in
`docs/language.md` section 12:

1. **Lexing** — `lexer.zig` produces tokens with line/column locations and
   decodes string, char, and numeric literals.
2. **Parsing** — `parser.zig` is recursive descent. It reports diagnostics and
   recovers at declaration boundaries.
3. **Import resolution** — `driver.zig` loads modules depth-first, detects
   cycles, and assigns each module a prefix (`path/to/file.ego` ->
   `path.to.file`). Standard-library imports use the embedded sources unless
   `Options.stdlib_dir` is set.
4. **Name resolution, type checking, constant evaluation** — `check.zig`
   performs all three in one pass per module after its imports are checked. It
   annotates AST expressions in place: resolved kind, declaration, symbol name,
   type, constness, and lvalue status.
5. **Code generation** — `codegen.zig` walks the typed AST directly and emits
   Ego assembly text. There is no separate IR, optimizer, or register allocator.
   Every AST expression gets a dedicated stack slot; locals and temporaries live
   below `fp`. A small set of scratch registers holds operands temporarily.
6. **Assembly and image writing** — `driver.zig` calls `ego_asm.assemble` and
   `ego_asm.writeEgoxe`, then returns the `EGOEXE` image.

The direct backend is an intentional milestone-3 decision: correctness,
determinism, and a complete vertical slice matter more than generated-code
quality. If later work needs an IR, introduce it as an internal refactor without
changing observable compiler output first.

### 4.1 Startup and ABI

For milestone 3 the compiler emits freestanding **kernel** images:

```asm
_start:
    li a0, 0
    li a1, 0
    li a2, 0
    call main
    halt
```

- `main` is called as `main(0, null, null)`.
- `halt` in kernel mode sets the emulator exit status to `a0 & 0xFF`.
- `std/io.ego` writes directly to UART MMIO (`0xFFFF0000 + 0x04`), so no
  syscalls are required.
- `--user` sets the `EXEC` flag and the emulator starts in user mode. It works
  for self-contained programs in the current emulator, but there is no kernel
  and no real `argv`/`envp`, so it is not a supported OS interface yet.
- Scalar arguments use `a0`..`a5`; additional arguments are pushed at `sp`.
  Scalar returns use `a0`. Sixteen-byte-aligned frames and the canonical
  prologue/epilogue from `docs/abi.md` are used.
- The code generator marks functions reachable from the root `main` and emits
  only those. This keeps unused standard-library functions (including the
  currently unsupported `print_i64`) out of the image.

### 4.2 Supported language surface

Implemented and exercised:

- Primitive integer types (8-, 16-, and 32-bit code generation), `bool`,
  `char`, `usize`, `isize`, `void`.
- Pointers, arrays, structs, enums, type aliases, function types and function
  pointers.
- `const`, `let`, `var`, globals, local variables, assignment, compound
  assignment.
- Arithmetic, bitwise, comparison, logical operators, unary operators, casts,
  `sizeof`, `alignof`.
- `if`, `while`, `for`, `break`, `continue`, `return`, `match`, blocks.
- Calls, recursion, direct and indirect calls, import aliases, string literals.
- Struct literals, field access (`p.x`, `p->x`), array indexing, address-of,
  pointer arithmetic and pointer difference.
- Constant folding for integer/char/bool expressions, enum values, array
  lengths, global initializers, and `sizeof`/`alignof`.

### 4.3 Known compiler limitations

These are deliberate stage-0 gaps, not hidden successes:

- **No 64-bit code generation.** `i64` and `u64` are represented and checked,
  but loading/storing an 8-byte value produces
  `unsupported by stage-0 code generator: 8-byte value of type 'i64'` instead of
  a crash. Implement pairs of 32-bit operations before using 64-bit values.
- **No IR, optimizer, or register allocator.** See section 4.
- **Aggregates are restricted at ABI boundaries.** Aggregate arguments must be
  passed by pointer; aggregate return types are rejected by the checker.
- **Aggregate globals cannot have initializers.** They may be zero-initialized
  in `.bss`; use runtime initialization for non-zero contents.
- **Global pointers cannot have static initializers** because `EGOEXE` has no
  relocations. Initialize them at runtime.
- **Large/non-constant global initializers are not emitted.** The data emitter
  supports scalar initializers up to 4 bytes. Struct literals inside functions
  are supported.
- **`std/io.ego` includes `print_i64`, which cannot be compiled yet.** It is
  unreachable from the acceptance programs and therefore not emitted. If a
  program calls it, the compiler emits the 8-byte diagnostic above.
- **No self-hosted compiler source yet.** `lang/compiler/` does not exist.
- **No kernel or syscall layer.** Program startup is the temporary `_start`
  above, not `libego`.

## 5. Diagnostics and determinism

Diagnostics use the documented format:

```text
file.ego:line:column: error: message
```

- Parsing, checking, and code generation accumulate independent errors where
  practical.
- `driver.compileToAssembly` returns `null` if diagnostics contain errors.
- Unsupported code generation calls `errAt` before returning `error.Unsupported`,
  so users see an error rather than an empty diagnostic list.
- The compiler exits nonzero on errors and prints diagnostics to stderr.
- Compilation is deterministic: module traversal is depth-first in source order,
  symbol/string emission follows stable module and declaration order, and string
  labels use a deterministic counter.
- `src/compiler/tests.zig` compiles the same source twice and compares the
  resulting `EGOEXE` bytes. Assembly emission is also stable by construction.

## 6. Tests present

ISA tests (unchanged) cover golden vectors in both directions, every instruction
variant and funct, boundaries, invalid encodings, and a deterministic
100,000-word PRNG round-trip test.

Emulator tests cover ALU operations, loads/stores, branches, UART, timer
interrupts, traps, CSRs, `ecall`/`ebreak`, block-device DMA, poweroff, RAM
endianness, access faults, and device/status behavior.

Assembler tests cover every instruction, directive, pseudo-instruction, local
numeric label, expression form, `EGOEXE` header/flag/symbol behavior, malformed
inputs, disassembly round-trips, and an end-to-end UART program.

Compiler tests (`src/compiler/tests.zig`) cover:

- The full conformance corpus from `lang/tests/` compiled, assembled, loaded in
  `ego_emu.Machine`, and checked for UART output and exit status.
- Imports, aliases, type aliases, constants, and globals across modules.
- Control flow, casts, `sizeof`, function pointers, pointer subtraction,
  compound assignment, and arrays.
- Deterministic image output.
- Multiple independent diagnostics and documented diagnostic formatting.
- Invalid struct literals and field access without panics.
- Unsupported 64-bit values producing a diagnostic.

`zig build test` runs all test artifacts and compiles all three CLIs.

## 7. Constraints and conventions

- No external dependencies.
- No ISA changes without updating `docs/isa.md` first.
- Keep public APIs documented with `///`.
- Run `zig fmt` on every file.
- Prefer explicit shifts/masks over `@bitCast` for field packing.
- Never use `unreachable` on untrusted input in `decode`.
- Keep `encode`/`decode` endianness-agnostic; they operate on `u32` words.
- Do not leak emulator/assembler concepts into `src/isa`.
- Preserve device side-effect order. MMIO accesses and DMA must not be reordered.
- Keep compiler output deterministic. Avoid hash-map iteration order in code
  generation; use stable source/declaration order.
- Keep generated code correct before making it smaller.

## 8. Zig 0.17 quirks discovered

- `standardOptimizeOption(.{ .preferred_optimize_mode = ... })` in 0.17 registers
  a `-Drelease` boolean, not `-Doptimize`, and returns `.debug` unless
  `--release`/`-Drelease` is passed. `build.zig` registers `-Doptimize` manually
  and defaults to `ReleaseSafe`.
- Zig 0.17 renamed enum builtins: `@intFromEnum` -> `@backingInt` and
  `@enumFromInt` -> `@fromBackingInt`. `zig fmt` migrates the old names
  automatically.
- Array repetition with `**` is rejected by the 0.17 parser/formatter. Use
  `@splat`, for example `regs: [16]u32 = @splat(0)`.
- `asm` is a Zig keyword. Do not name variables, constants, or parameters `asm`.
  `build.zig` uses `asm_mod`; `src/asm/main.zig` imports the module as `ego`.
- `align` is a keyword. The directive union field in `assembler.zig` is named
  `align_`.
- Recursive functions with inferred error sets need explicit `anyerror` return
  types to avoid "dependency loop" compile errors.
- `@truncate` and `@intCast` often need an explicit result type, especially in
  generic/`anytype` contexts such as `std.testing.expectEqual`.
- Zig 0.17 uses the new `std.Io` API. CLIs use `pub fn main(init:
  std.process.Init) !u8`, `init.gpa`, `init.io`, `init.minimal.args`, and
  `std.Io.File`/`std.Io.Dir`. `std.posix.write` and `Build.args` are not
  available; use `File.writeStreamingAll` and pass CLI arguments directly.
- `std.ArrayList(T)` is unmanaged in 0.17: `.empty`, `append(allocator, item)`,
  `appendSlice(allocator, items)`, `toOwnedSlice(allocator)`,
  `deinit(allocator)`.
- `std.StringHashMap(V)` is managed: `.init(allocator)`, `.put`, `.get`,
  `.contains`, `.deinit()`.
- Tests use `std.testing.io`; temp directories use `std.testing.tmpDir(.{})`.
- `Reg` enum tags are `r0`..`r15`; ABI names are only available through
  `abiName()`/`parse()`. Use `.r5`/`.r2`/`.r1` or `Reg.parse(...)`.
- If a mechanical rename touches `.ra`, it will also corrupt `.random`. Prefer
  targeted edits over broad `sed` substitutions.
- `@embedFile` cannot escape a module's package path. The conformance programs
  are exposed to tests through `lang/tests/embedded.zig` and the
  `ego_lang_tests` module in `build.zig`.

## 9. `build.zig` integration

`build.zig` defines modules for `ego_isa`, `ego_emu`, `ego_asm`, `ego_std`,
`ego_compiler`, and `ego_lang_tests`. The compiler module imports `ego_isa`,
`ego_asm`, `ego_emu`, `ego_std`, and `ego_lang_tests`. It builds:

- `zig-out/bin/ego-emu`
- `zig-out/bin/ego-asm`
- `zig-out/bin/ego-cc`
- ISA, emulator, assembler, and compiler test artifacts

The `test` step depends on every test run and on all three executable compile
steps. `ego_std` embeds `lang/std/*.ego`; `ego_lang_tests` embeds
`lang/tests/*.ego`.

## 10. Milestone 3 acceptance (completed)

- [x] `src/compiler/` contains lexer, AST, parser, types, checker, code
      generator, diagnostics, driver, CLI, and end-to-end tests.
- [x] Imports and the embedded standard library resolve; cycles are diagnosed.
- [x] The checker covers declarations, expressions, statements, structs, enums,
      arrays, pointers, casts, `sizeof`, `alignof`, and `match`.
- [x] The code generator emits working assembly for the documented examples.
- [x] A generated `_start` calls `main(0, null, null)` and halts with its return
      value.
- [x] Hello world, factorial, structs/pointers, enums/`match`, and arrays run in
      `ego-emu` with expected output or exit status.
- [x] `ego-cc` supports `-o`, `--emit-asm`, `--entry`, `--user`,
      `--no-symbols`, and `--stdlib`.
- [x] Deterministic output is checked by recompiling and comparing bytes.
- [x] Invalid programs produce diagnostics rather than panics.
- [x] `zig build test` passes in default, `ReleaseSafe`, `Debug`,
      `--release=fast`, and `--release=safe`.
- [x] `zig fmt --check build.zig build.zig.zon src lang` reports no changes.
- [x] `README.md` and this file describe the compiler's actual state.

## 11. Next mission: Milestone 4 — self-hosting

**Ordering update (2026-12-12):** the next delivery is Milestone 5, the kernel
(`os/README.md`). Self-hosting remains the design below, but it is deferred
until the OS boots: the kernel exercises the toolchain in a way the compiler
alone cannot, and it is the stronger vertical slice.

The next milestone is to write the Ego compiler in Ego and prove the bootstrap
fixed point described in `docs/language.md` section 13. Before that is realistic,
close the gaps that self-hosted compiler code will need:

1. Decide whether the Ego compiler source needs 64-bit integers. If it does,
   implement `i64`/`u64` loads, stores, arithmetic, comparisons, calls, and
   returns before milestone 4. If not, remove or gate `print_i64` so the
   standard library does not imply support the backend lacks.
2. Add any missing language features the compiler source needs, with tests.
   Likely candidates: more aggregate global initialization, static function
   pointer tables (requires relocations or runtime initialization), and better
   diagnostics for unsupported constructs.
3. Add file I/O and string-building facilities for the self-hosted compiler,
   probably behind a small host abstraction or `std/sys.ego` once the syscall
   ABI exists.
4. Port the compiler to `lang/compiler/`, compile it with `ego-cc`, and compare
   stage1/stage2 compiler images and outputs byte-for-byte.
5. Keep `lang/tests/` as the shared conformance suite. Every compiler bug fixed
   during bootstrap should get a regression case.

After self-hosting, milestones 5–7 introduce the kernel, userland, syscalls,
VFS, scheduler, and a POSIX subset. That is where real user-mode `EGOEXE`
loading, `libego` startup, `argv`/`envp` construction, and host I/O arrive.

## 12. Handoff notes

- Use `/home/josep/.zvm/bin/zig`. Zig 0.17 is required.
- `-Doptimize` works because `build.zig` registers it manually; do not replace
  it with `standardOptimizeOption(.{ .preferred_optimize_mode = ... })`.
- Write `@backingInt`/`@fromBackingInt`, not the old names.
- Use `@splat` for repeated array initialization; `**` is rejected by 0.17.
- Register enum tags are numeric (`r0`..`r15`). Use `Reg.parse` for ABI names.
- The emulator consumes `ego_isa` through `@import("ego_isa")`. Keep that API
  stable and avoid leaking execution concepts into `src/isa`.
- The compiler consumes `ego_asm`; do not reimplement instruction encoding or
  `EGOEXE` writing inside `src/compiler`.
- `EGOEXE` has no relocations. Do not emit absolute addresses in initialized
  data. Use `la` at runtime and initialize address-dependent globals at runtime.
- `ego-emu` auto-detects `EGOEXE`; do not assume flat binaries.
- `ego-emu` does not feed stdin into UART RX. Use `Uart.pushRx` from tests or add
  a host input pump when interactive I/O is needed.
- The emulator's user-image support is intentionally minimal: no kernel, no
  syscalls, `argc = 0`. Target kernel images until `libego` exists.
- The compiler emits only functions reachable from `main`. If you add an entry
  point other than `main`, extend reachability roots in `codegen.zig`.
- Keep `lang/tests/*.ego` and `lang/tests/embedded.zig` in sync when adding
  conformance programs.
- If you discover another ISA ambiguity, record it in `docs/isa.md` and this
  file before choosing a new encoding. Do not silently extend the ISA.
