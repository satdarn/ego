# Ego ABI Specification

**Version:** 0.1 (draft)  
**Applies to:** Ego ISA 0.1, EGOEXE 1, Ego language 0.1

This document defines the application binary interface used by compiled Ego code, the kernel, and assembly stubs. It is the contract between the compiler, the assembler, the runtime, and the operating system.

## 1. Registers

| Register | ABI name | Role | Saved by |
|----------|----------|------|----------|
| `r0` | `zero` | Hardwired zero | — |
| `r1` | `ra` | Return address | Caller |
| `r2` | `sp` | Stack pointer | Callee (restored) |
| `r3` | `fp` | Frame pointer | Callee |
| `r4` | `s0` | General callee-saved | Callee |
| `r5` | `a0` | Argument 0 / return value 0 | Caller |
| `r6` | `a1` | Argument 1 / return value 1 | Caller |
| `r7` | `a2` | Argument 2 | Caller |
| `r8` | `a3` | Argument 3 | Caller |
| `r9` | `a4` | Argument 4 | Caller |
| `r10` | `a5` | Argument 5 | Caller |
| `r11` | `t0` | Temporary; syscall number | Caller |
| `r12` | `t1` | Temporary | Caller |
| `r13` | `t2` | Temporary | Caller |
| `r14` | `s1` | General callee-saved | Callee |
| `r15` | `s2` | General callee-saved | Callee |

`ra` is listed as caller-saved because a caller that needs its own return address after a call must save it. A callee that makes calls must save `ra` in its own frame.

There is no global base register. Position independence is achieved with PC-relative `auipc`/`jal` sequences. See section 7.

## 2. Data representation

- All integer values are little-endian.
- `i8`, `u8`, `i16`, `u16`, `i32`, `u32`, `usize`, `isize`, and pointers occupy 4 bytes in registers and stack slots, except that sub-word values are extended to 32 bits when loaded.
- `i64` and `u64` occupy two 32-bit words. The low word is in the lower-numbered register or lower address; the high word follows.
- `bool` is 1 byte in memory and 0 or 1 in a register. Any nonzero value is true when converted.
- `char` is 1 byte in memory and a Unicode scalar value in a register. The runtime treats it as an unsigned 8-bit value unless the standard library provides UTF-8 helpers.
- Pointers are 32-bit byte addresses.
- Structures and arrays are laid out in declaration order. Each field is aligned to its natural alignment (1, 2, 4, or 8 bytes). The total size is rounded up to the strictest field alignment.
- `i64`/`u64` fields are 8-byte aligned; this may introduce padding on a 32-bit target.

The language specification defines the source-level types. This section defines their machine representation.

## 3. Calling convention

### 3.1 Arguments

- The first six scalar arguments are passed in `a0` through `a5`.
- A 64-bit argument consumes two consecutive argument registers. If only one register remains, the entire argument is passed on the stack.
- Additional arguments are passed on the stack in order, starting at the lowest address of the caller's outgoing argument area.
- Structures, arrays, and other aggregates are passed by pointer. In Ego v0.1 this is explicit in the source type; the compiler does not insert hidden copies. The caller is responsible for the lifetime of the pointed-to object for the duration of the call.
- The caller ensures that `sp` is 16-byte aligned before the call instruction.
- Stack arguments are 4-byte aligned unless their type requires 8-byte alignment.

### 3.2 Return values

- Scalar values up to 32 bits are returned in `a0`.
- 64-bit values are returned in `a0` (low word) and `a1` (high word).
- Ego v0.1 does not pass or return aggregates by value. Aggregate results are returned through an explicit out-pointer in the source program, so the hidden out-pointer convention is not used by Ego code. The ABI reserves the following convention for future use: an aggregate result is returned through a caller-provided out-pointer passed as `a0`, the remaining arguments shift by one register, and the function returns the out-pointer in `a0`.
- A function with no return value leaves `a0` unspecified.

### 3.3 Register preservation

- Callee-saved: `sp`, `fp`, `s0`, `s1`, `s2`.
- Caller-saved: `ra`, `a0`–`a5`, `t0`–`t2`.
- `zero` is never written.
- A callee that uses a callee-saved register must save and restore it.
- A callee that makes calls must save `ra` before the first call and restore it before returning.

### 3.4 Stack direction and alignment

The stack grows downward. `sp` points to the lowest address of the current frame. At every call boundary and at function entry, `sp` is 16-byte aligned. Every frame size is a multiple of 16 bytes.

### 3.5 Standard frame layout

A typical non-leaf function uses this layout:

```
higher addresses
+--------------------------+
| caller's frame           |
+--------------------------+
| incoming stack arguments |  <- caller's outgoing area
+--------------------------+
| ...                      |
| saved s2                 |
| saved s1                 |
| saved s0                 |
| saved fp                 |
| saved ra                 |
+--------------------------+  <- fp
| local variables          |
| ...                      |
+--------------------------+
| outgoing stack arguments |  <- sp (16-byte aligned)
+--------------------------+
lower addresses
```

The canonical prologue is:

```asm
addi    sp, sp, -FRAME_SIZE
sw      ra, FRAME_SIZE-4(sp)
sw      fp, FRAME_SIZE-8(sp)
sw      s0, FRAME_SIZE-12(sp)
sw      s1, FRAME_SIZE-16(sp)
sw      s2, FRAME_SIZE-20(sp)
addi    fp, sp, FRAME_SIZE
```

`FRAME_SIZE` is a multiple of 16 and at least 32 bytes when all callee-saved registers are saved. The compiler saves only the registers it uses.

The canonical epilogue is:

```asm
addi    sp, fp, -FRAME_SIZE
lw      s2, FRAME_SIZE-20(sp)
lw      s1, FRAME_SIZE-16(sp)
lw      s0, FRAME_SIZE-12(sp)
lw      fp, FRAME_SIZE-8(sp)
lw      ra, FRAME_SIZE-4(sp)
addi    sp, sp, FRAME_SIZE
jalr    zero, 0(ra)
```

Leaf functions may omit the frame entirely if they do not need locals or saved registers.

### 3.6 Call sequence

A call to a function with six or fewer scalar arguments:

```asm
; arguments already in a0..a5
call    callee
; result in a0 (and a1 for 64-bit values)
```

A call with stack arguments:

```asm
addi    sp, sp, -16          ; reserve outgoing area, keep alignment
sw      a6, 0(sp)            ; first stack argument
sw      a7, 4(sp)            ; second stack argument
call    callee
addi    sp, sp, 16
```

The caller may keep the outgoing area for the duration of the call and reuse it for later calls.

### 3.7 Examples

A simple leaf function:

```asm
; fn add(a: i32, b: i32) -> i32
add:
        add     a0, a0, a1
        ret
```

A function with a local variable and a call:

```asm
; fn twice(x: i32) -> i32 { return add(x, x); }
twice:
        addi    sp, sp, -16
        sw      ra, 12(sp)
        sw      fp, 8(sp)
        addi    fp, sp, 16
        mv      a1, a0
        call    add
        lw      fp, 8(sp)
        lw      ra, 12(sp)
        addi    sp, sp, 16
        ret
```

## 4. Syscall ABI

User code enters the kernel with the `ecall` instruction.

- Syscall number: `t0` (`r11`).
- Arguments: `a0`–`a5` (`r5`–`r10`), in the order listed in [os.md](os.md).
- Return value: `a0`.
- Two-value returns (for example `pipe`) use `a0` and `a1`.
- On error, `a0` contains a negative errno value (`-EINVAL`, `-ENOENT`, ...). On success, `a0` is nonnegative unless the syscall documents otherwise.
- The kernel preserves `sp`, `fp`, `s0`, `s1`, and `s2`. The kernel may clobber `ra`, `a0`–`a5`, and `t0`–`t2`, but the syscall return values are placed in `a0` and optionally `a1`.
- The kernel advances the saved `mepc` by 4 before `eret`, so execution resumes after `ecall`.

A user-mode syscall stub:

```asm
; write(fd, buf, count)
; a0 = fd, a1 = buf, a2 = count
write:
        li      t0, 2           ; SYS_write
        ecall
        ret
```

If the syscall fails, `a0` is negative. The standard library converts this into an error result.

### 4.1 Errno values

The syscall layer uses the following negative errno values. The full table is in [os.md](os.md).

| Value | Name |
|-------|------|
| 1 | `EPERM` |
| 2 | `ENOENT` |
| 3 | `ESRCH` |
| 4 | `EINTR` |
| 5 | `EIO` |
| 6 | `ENXIO` |
| 7 | `E2BIG` |
| 8 | `ENOEXEC` |
| 9 | `EBADF` |
| 10 | `ECHILD` |
| 11 | `EAGAIN` |
| 12 | `ENOMEM` |
| 13 | `EACCES` |
| 14 | `EFAULT` |
| 16 | `EBUSY` |
| 17 | `EEXIST` |
| 18 | `EXDEV` |
| 19 | `ENODEV` |
| 20 | `ENOTDIR` |
| 21 | `EISDIR` |
| 22 | `EINVAL` |
| 23 | `ENFILE` |
| 24 | `EMFILE` |
| 25 | `ENOTTY` |
| 27 | `EFBIG` |
| 28 | `ENOSPC` |
| 29 | `ESPIPE` |
| 30 | `EROFS` |
| 32 | `EPIPE` |
| 34 | `ERANGE` |
| 38 | `ENOSYS` |
| 39 | `ENOTEMPTY` |

## 5. Process startup

The kernel loads an EGOEXE image into a process slot and jumps to the image's entry point. The entry symbol is conventionally `_start`.

At entry:

- `pc` is the image entry point.
- `sp` points to the initial argument block at the top of the process stack.
- `fp`, `s0`, `s1`, and `s2` are zero.
- `ra` is zero.
- The process is in user mode with interrupts enabled.
- All other registers are zero.
- The image's text and initialized data are loaded; BSS is zeroed.
- File descriptors 0, 1, and 2 are already open on the controlling terminal.

The initial stack layout, from `sp` upward:

```
sp + 0:                  argc            (u32)
sp + 4:                  argv[0]         (u32 pointer)
sp + 8:                  argv[1]         (u32 pointer)
...
sp + 4 + 4*argc:         NULL            (u32)
sp + 8 + 4*argc:         envp[0]         (u32 pointer)
sp + 12 + 4*argc:        envp[1]         (u32 pointer)
...
                          NULL           (u32)
```

`argv` and `envp` strings live in the process slot below the argument block. The stack pointer itself is 16-byte aligned.

`_start` is provided by `libego`. It reads `argc`, `argv`, and `envp` from the stack and calls:

```
fn main(argc: i32, argv: **u8, envp: **u8) -> i32
```

The return value of `main` becomes the argument to `exit`.

## 6. Trap and context-switch ABI

### 6.1 Trap frame

The kernel's low-level trap entry saves the interrupted context in a `TrapFrame` on the kernel stack. The layout is fixed and shared between assembly and Ego:

```c
struct TrapFrame {
    u32 r[16];      // r0..r15; r0 is saved as zero
    u32 pc;         // interrupted pc
    u32 status;     // saved mstatus
};
```

Total size: 72 bytes. The kernel may align the frame to 16 bytes.

The trap entry sequence:

1. Switch to the kernel stack if the trap came from user mode.
2. Allocate a `TrapFrame`.
3. Save `r1`–`r15`, `pc`, and `mstatus`.
4. Clear `mstatus.IE` (hardware already does this on trap).
5. Call the Ego trap dispatcher with a pointer to the frame in `a0`.
6. Restore the frame and execute `eret`.

The dispatcher may modify `tf.r[5]` (the saved `a0`) to return a value from a syscall. It may modify `tf.pc` to change where execution resumes.

### 6.2 Context switch

A process context is exactly a `TrapFrame` plus the process's kernel stack pointer. The scheduler switches processes by saving the current frame and restoring another frame. Because all general-purpose registers and the interrupted PC are in the frame, no additional register state is required.

Floating-point or vector state is not part of v0.1. If such extensions are added, their state must be added to the context.

### 6.3 Interrupts

Interrupts are taken only when `mstatus.IE` is set and `(mip & mie) != 0`. The kernel normally runs with interrupts disabled in trap handlers and enables them only at controlled points. The scheduler may enable interrupts while returning to user mode.

## 7. Position independence

Ego user programs are position-independent:

- Code references are PC-relative (`jal`, branches).
- Addresses of functions and static data are computed at runtime with `auipc`/`addi` (`la`).
- There is no global offset table and no relocation table in EGOEXE.
- The loader may place an image at any 4-byte-aligned base address.
- Function pointers and data pointers are absolute runtime addresses. They are valid within the process that created them.
- `exec` replaces the image and recreates all pointers. There is no cross-process pointer sharing.

This model supports loading multiple processes at different slots in the single address space without relocations. It does not support `fork` into a different slot, because absolute stack and heap pointers would need relocation. See [os.md](os.md) for the process-spawn model.

## 8. Symbol naming

- Assembly symbols are plain identifiers.
- Ego module-level symbols are emitted as `module.symbol`, where `module` is the module path with `/` replaced by `.` and the `.ego` extension removed.
- The process entry symbol is `_start`.
- The kernel entry symbol is `_start` in the kernel image.
- Symbols marked `.local` are not visible outside their object file.
- There is no name mangling for overloading in v0.1; overloading is not supported.

## 9. Variadic functions

Variadic functions are not part of Ego language v0.1. The ABI reserves no register save area. A future version may add a `va_list` convention; until then, `extern` variadic C functions are not supported.

## 10. Compatibility

Any change to register roles, stack layout, argument passing, syscall numbers, or the `TrapFrame` layout is an ABI break and requires a version bump. The ABI is expected to freeze before the self-hosting milestone.
