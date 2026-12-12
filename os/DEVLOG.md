# Ego OS — development log

One entry per working day. Keep it terse: what moved, what is broken, what is
next. A red build is allowed as long as it is written down here.

```
Date:
Works:
Broken:
Next:
Time:
```

---

## Day 0 — Sat 2026-12-12 (pre-kernel baseline)

**Works**

- `zig version` → `0.17.0` (matches `build.zig.zon` `minimum_zig_version`).
- `zig build test` → exit 0, no output (Milestones 1–3: ISA, emulator,
  assembler, stage-0 compiler; all acceptance programs pass).
- `zig fmt --check build.zig build.zig.zon src lang` → exit 0.

**Broken**

- Nothing at the source level. Nothing exists yet at the OS level: no `os/`,
  no kernel, no `libego`, no syscalls, no self-hosted compiler.

**Next**

- Day 1: publish the repo (git init, CI, README honesty pass, `os/` skeleton,
  public GitHub repo, milestones).

**Time**

- Baseline: ~10 min.

## Day 1 — Sat 2026-12-12: Publish Ego

**Works**

- `git init -b main`, MIT `LICENSE`, `.gitignore`, CI workflow.
- Public repo: <https://github.com/satdarn/ego>. CI green on Zig 0.17.0
  (`zig build test` + `zig fmt --check`).
- Milestones M1–M5 and issues #1–#5 created; M1 Boot due 2026-12-16.
- `os/` skeleton: locked decisions, memory map, v0.1 syscall subset,
  `boot.s`, `kmain.ego`.
- `os/kmain.ego` compiles today with the default generated `_start` and prints
  `Ego OS 0.1` (exit 0). The Day 3 deliverable is therefore only the
  `--no-start --link-asm` plumbing, not the banner code.
- Day 3 fallback de-risked: `cat os/boot.s` + `ego-cc --emit-asm` output (minus
  the generated `_start`) assembles and prints `Ego OS 0.1` in `ego-emu`.
- `os/boot.s` parses; `ego-asm` fails only with `UndefinedSymbol` for `main`,
  which is expected until the two are linked.

**Broken**

- Nothing. `os/` is not in `zig build` yet, by design.

**Next**

- Day 2: portfolio pass, finish `os/README.md`, cut the syscall table.
- Day 3: add `--no-start` and `--link-asm` to `ego-cc`, wire `zig build os`
  and `zig build run-os`.

**Time**

- ~2 h (baseline, hygiene, docs, skeleton, CI).
