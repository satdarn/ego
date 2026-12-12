# Ego ISA Specification

**Version:** 0.1 (draft)  
**Status:** normative for the emulator and assembler

## 1. Overview

Ego is a 32-bit, little-endian, load/store RISC architecture. It has 16 general-purpose registers, fixed 32-bit instructions, and a small privileged trap interface. The design favors simple decoding and straightforward emulation over high performance.

Key properties:

- 32-bit address space and 32-bit integer datapath.
- 16 general-purpose registers; `r0` is hardwired to zero.
- Fixed 32-bit instructions, 4-byte aligned.
- Load/store memory model; arithmetic operates on registers.
- PC-relative branches and calls; position-independent code is the default.
- Two privilege levels: kernel (0) and user (1).
- Timer, UART, and block-device interrupts.
- No caches, no MMU, no floating point in v0.1.
- Single hart (hardware thread). A future SMP extension will add memory ordering instructions.

The architecture is intentionally close to a classic RISC design. It is not binary-compatible with any existing ISA.

## 2. Registers

### 2.1 General-purpose registers

| Register | ABI name | Role | Saved by |
|----------|----------|------|----------|
| `r0` | `zero` | Hardwired zero; writes ignored | — |
| `r1` | `ra` | Return address | Caller |
| `r2` | `sp` | Stack pointer | Callee (restored) |
| `r3` | `fp` | Frame pointer | Callee |
| `r4` | `s0` | Callee-saved general register | Callee |
| `r5` | `a0` | Argument 0 / return value 0 | Caller |
| `r6` | `a1` | Argument 1 / return value 1 | Caller |
| `r7` | `a2` | Argument 2 | Caller |
| `r8` | `a3` | Argument 3 | Caller |
| `r9` | `a4` | Argument 4 | Caller |
| `r10` | `a5` | Argument 5 | Caller |
| `r11` | `t0` | Temporary; syscall number by ABI | Caller |
| `r12` | `t1` | Temporary | Caller |
| `r13` | `t2` | Temporary | Caller |
| `r14` | `s1` | Callee-saved general register | Callee |
| `r15` | `s2` | Callee-saved general register | Callee |

All registers are 32 bits wide. There is no dedicated flags register; comparisons are performed by branch and `slt`/`sltu` instructions.

The register roles above are an ABI convention, not a hardware restriction. The full calling convention is in [abi.md](abi.md).

### 2.2 Program counter

The program counter (`pc`) is a 32-bit byte address. Every instruction is 4 bytes and must be 4-byte aligned. A misaligned instruction address raises an instruction-address-misaligned exception.

### 2.3 Control and status registers

Control and status registers (CSRs) are separate from the general-purpose registers and are accessed with the `csrrw`, `csrrs`, and `csrrc` instructions.

| Address | Name | Description |
|---------|------|-------------|
| `0x000` | `mstatus` | Privilege and interrupt state |
| `0x001` | `mepc` | Exception program counter |
| `0x002` | `mcause` | Trap cause |
| `0x003` | `mtvec` | Trap vector base and mode |
| `0x004` | `mie` | Interrupt enable mask |
| `0x005` | `mip` | Interrupt pending mask |
| `0x006` | `mtval` | Trap value |
| `0x007` | `mscratch` | Scratch register for trap handlers |

Addresses outside this table are reserved and read as zero; writes are ignored. Software must not depend on reserved CSRs.

## 3. Instruction encoding

All instructions are 32 bits, stored little-endian. The major opcode is always bits `[31:26]`.

### 3.1 R-type

Used by register-register ALU operations.

| Bits | Field | Width |
|------|-------|-------|
| `[31:26]` | `opcode` | 6 |
| `[25:22]` | `rd` | 4 |
| `[21:18]` | `rs1` | 4 |
| `[17:14]` | `rs2` | 4 |
| `[13:10]` | `funct` | 4 |
| `[9:5]` | `shamt` | 5 |
| `[4:0]` | reserved | 5 |

For register-register shifts, the shift amount is `rs2[4:0]`; `shamt` must be zero. For all other R-type instructions, `shamt` must be zero.

### 3.2 I-type

Used by immediate ALU operations, loads, stores, `jalr`, and system instructions.

| Bits | Field | Width |
|------|-------|-------|
| `[31:26]` | `opcode` | 6 |
| `[25:22]` | `rd` (or `rs2` for stores) | 4 |
| `[21:18]` | `rs1` | 4 |
| `[17:15]` | `funct3` | 3 |
| `[14:0]` | `imm15` | 15 |

`imm15` is a signed two's-complement value unless an instruction says otherwise. Stores use the `rd` field as the source register `rs2`; the field is called `rs2` in store encodings.

### 3.3 B-type

Used by conditional branches.

| Bits | Field | Width |
|------|-------|-------|
| `[31:26]` | `opcode` | 6 |
| `[25:22]` | `rs1` | 4 |
| `[21:18]` | `rs2` | 4 |
| `[17:15]` | `funct3` | 3 |
| `[14:0]` | `imm15` | 15 |

The branch offset is `sign_extend(imm15) << 2`, giving a range of `-65536` to `+65532` bytes. The offset is always a multiple of 4.

### 3.4 J-type

Used by `jal`.

| Bits | Field | Width |
|------|-------|-------|
| `[31:26]` | `opcode` | 6 |
| `[25:22]` | `rd` | 4 |
| `[21:0]` | `imm22` | 22 |

The jump offset is `sign_extend(imm22) << 2`, giving a range of `-8388608` to `+8388604` bytes. The offset is always a multiple of 4.

### 3.5 U-type

Used by `lui` and `auipc`.

| Bits | Field | Width |
|------|-------|-------|
| `[31:26]` | `opcode` | 6 |
| `[25:22]` | `rd` | 4 |
| `[21:2]` | `imm20` | 20 |
| `[1:0]` | reserved | 2 |

`imm20` is unsigned in the instruction word; its use differs between `lui` and `auipc`.

## 4. Opcode map

| Opcode | Mnemonic group | Format | Description |
|--------|----------------|--------|-------------|
| `0x00` | ALU | R | Register-register arithmetic and logic |
| `0x01` | ALU immediate | I | Immediate arithmetic and logic |
| `0x02` | LOAD | I | Load from memory |
| `0x03` | STORE | I | Store to memory |
| `0x04` | BRANCH | B | Conditional branch |
| `0x05` | JAL | J | Jump and link |
| `0x06` | JALR | I | Jump and link register |
| `0x07` | LUI | U | Load upper immediate |
| `0x08` | AUIPC | U | Add upper immediate to PC |
| `0x09` | SYSTEM | I | Trap, return, halt, CSR access |
| `0x0A`–`0x3F` | — | — | Reserved |

Executing a reserved opcode raises an illegal-instruction exception.

## 5. Instruction set

### 5.1 Register-register ALU (`opcode 0x00`)

`funct` selects the operation. Operands are `rs1` and `rs2`; the result is written to `rd`.

| `funct` | Mnemonic | Semantics |
|---------|----------|-----------|
| `0` | `add rd, rs1, rs2` | `rd = rs1 + rs2` |
| `1` | `sub rd, rs1, rs2` | `rd = rs1 - rs2` |
| `2` | `and rd, rs1, rs2` | `rd = rs1 & rs2` |
| `3` | `or rd, rs1, rs2` | `rd = rs1 \| rs2` |
| `4` | `xor rd, rs1, rs2` | `rd = rs1 ^ rs2` |
| `5` | `slt rd, rs1, rs2` | `rd = (rs1 < rs2) ? 1 : 0` (signed) |
| `6` | `sltu rd, rs1, rs2` | `rd = (rs1 < rs2) ? 1 : 0` (unsigned) |
| `7` | `mul rd, rs1, rs2` | Low 32 bits of signed product |
| `8` | `div rd, rs1, rs2` | Signed division; truncates toward zero |
| `9` | `divu rd, rs1, rs2` | Unsigned division |
| `10` | `rem rd, rs1, rs2` | Signed remainder; sign follows dividend |
| `11` | `remu rd, rs1, rs2` | Unsigned remainder |
| `12` | `sll rd, rs1, rs2` | `rd = rs1 << (rs2 & 31)` |
| `13` | `srl rd, rs1, rs2` | `rd = rs1 >> (rs2 & 31)` (logical) |
| `14` | `sra rd, rs1, rs2` | `rd = rs1 >> (rs2 & 31)` (arithmetic) |
| `15` | reserved | Illegal instruction |

Division by zero raises an arithmetic exception (cause 26). Signed division overflow (`INT32_MIN / -1`) returns `INT32_MIN`; the corresponding remainder returns 0.

`mul`, `div`, `divu`, `rem`, and `remu` are required in the emulator. They are optional in a minimal hardware implementation; if omitted, executing them raises an illegal-instruction exception and software provides a fallback.

### 5.2 Immediate ALU (`opcode 0x01`)

`funct3` selects the operation. `imm15` is sign-extended to 32 bits except for the shift-immediate encoding.

| `funct3` | Mnemonic | Semantics |
|----------|----------|-----------|
| `0` | `addi rd, rs1, imm` | `rd = rs1 + sign_extend(imm15)` |
| `1` | `andi rd, rs1, imm` | `rd = rs1 & sign_extend(imm15)` |
| `2` | `ori rd, rs1, imm` | `rd = rs1 \| sign_extend(imm15)` |
| `3` | `xori rd, rs1, imm` | `rd = rs1 ^ sign_extend(imm15)` |
| `4` | `slti rd, rs1, imm` | `rd = (rs1 < sign_extend(imm15)) ? 1 : 0` (signed) |
| `5` | `sltiu rd, rs1, imm` | `rd = (rs1 < sign_extend(imm15)) ? 1 : 0` (unsigned) |
| `6` | `shifti rd, rs1, imm` | Shift immediate; see below |
| `7` | reserved | Illegal instruction |

Shift-immediate encoding (`funct3 = 6`):

- `imm15[4:0]` is the shift amount.
- `imm15[6:5]` selects the operation: `0` = `slli`, `1` = `srli`, `2` = `srai`.
- `imm15[14:7]` must be zero.

Mnemonic forms: `slli rd, rs1, shamt`, `srli rd, rs1, shamt`, `srai rd, rs1, shamt`.

### 5.3 Loads (`opcode 0x02`)

`funct3` selects the width and sign extension. The address is `rs1 + sign_extend(imm15)`. The result is written to `rd`.

| `funct3` | Mnemonic | Semantics |
|----------|----------|-----------|
| `0` | `lb rd, imm(rs1)` | Load byte, sign-extend to 32 bits |
| `1` | `lh rd, imm(rs1)` | Load halfword, sign-extend to 32 bits |
| `2` | `lw rd, imm(rs1)` | Load word |
| `3` | `lbu rd, imm(rs1)` | Load byte, zero-extend |
| `4` | `lhu rd, imm(rs1)` | Load halfword, zero-extend |
| `5`–`7` | reserved | Illegal instruction |

`lh`/`lhu` require a 2-byte-aligned address; `lw` requires a 4-byte-aligned address. A misaligned load raises a load-address-misaligned exception (cause 17) and writes `mtval` with the faulting address.

### 5.4 Stores (`opcode 0x03`)

`funct3` selects the width. The address is `rs1 + sign_extend(imm15)`. The source is the `rs2` field (`[25:22]`).

| `funct3` | Mnemonic | Semantics |
|----------|----------|-----------|
| `0` | `sb rs2, imm(rs1)` | Store low byte |
| `1` | `sh rs2, imm(rs1)` | Store low halfword |
| `2` | `sw rs2, imm(rs1)` | Store word |
| `3`–`7` | reserved | Illegal instruction |

`sh` requires a 2-byte-aligned address; `sw` requires a 4-byte-aligned address. A misaligned store raises a store-address-misaligned exception (cause 18) and writes `mtval` with the faulting address.

### 5.5 Branches (`opcode 0x04`)

`funct3` selects the condition. The offset is `sign_extend(imm15) << 2`; the target is `pc + offset`.

| `funct3` | Mnemonic | Semantics |
|----------|----------|-----------|
| `0` | `beq rs1, rs2, label` | Branch if `rs1 == rs2` |
| `1` | `bne rs1, rs2, label` | Branch if `rs1 != rs2` |
| `2` | `blt rs1, rs2, label` | Branch if `rs1 < rs2` (signed) |
| `3` | `bge rs1, rs2, label` | Branch if `rs1 >= rs2` (signed) |
| `4` | `bltu rs1, rs2, label` | Branch if `rs1 < rs2` (unsigned) |
| `5` | `bgeu rs1, rs2, label` | Branch if `rs1 >= rs2` (unsigned) |
| `6`–`7` | reserved | Illegal instruction |

Branch targets are always 4-byte aligned because the offset is shifted left by 2.

### 5.6 Jumps

**JAL** (`opcode 0x05`, J-type):

```
jal rd, label
rd = pc + 4
pc = pc + (sign_extend(imm22) << 2)
```

The return address is written before the jump. `jal zero, label` is an unconditional jump.

**JALR** (`opcode 0x06`, I-type):

```
jalr rd, imm(rs1)
target = (rs1 + sign_extend(imm15)) & ~3
rd = pc + 4
pc = target
```

The target is computed before `rd` is written, so `jalr ra, 0(ra)` returns to the caller. The low two bits of the target are cleared.

### 5.7 Upper immediates

**LUI** (`opcode 0x07`, U-type):

```
lui rd, imm20
rd = imm20 << 12
```

`imm20` is zero-extended. The assembler accepts a 20-bit value or a full 32-bit value whose low 12 bits are zero.

**AUIPC** (`opcode 0x08`, U-type):

```
auipc rd, imm20
rd = pc + (imm20 << 12)
```

`imm20` is zero-extended before being added to `pc`. `auipc` plus an `addi` forms a PC-relative address calculation.

### 5.8 System (`opcode 0x09`)

`funct3` selects the operation. `imm15` carries the CSR address for CSR instructions.

| `funct3` | Mnemonic | Semantics |
|----------|----------|-----------|
| `0` | `ecall` | Environment call; raises a trap |
| `1` | `ebreak` | Breakpoint; raises a trap |
| `2` | `eret` | Return from trap |
| `3` | `halt` | Stop the machine |
| `4` | `csrrw rd, csr, rs1` | Read CSR, then write |
| `5` | `csrrs rd, csr, rs1` | Read CSR, then set bits |
| `6` | `csrrc rd, csr, rs1` | Read CSR, then clear bits |
| `7` | reserved | Illegal instruction |

**ECALL** raises cause 19 when executed in kernel mode and cause 20 when executed in user mode. `mepc` is set to the address of the `ecall` instruction. The handler must add 4 to `mepc` before returning if it wants to resume after the call.

**EBREAK** raises cause 21. `mepc` is set to the address of the `ebreak`.

**ERET** restores the previous privilege and interrupt state and sets `pc = mepc`:

```
mstatus.IE    = mstatus.PIE
mstatus.PRIV  = mstatus.PPRIV
mstatus.PIE   = 1
mstatus.PPRIV = 0
pc = mepc
```

`eret` is privileged. Executing it in user mode raises an access-fault/privilege exception (cause 23).

**HALT** stops the emulator. The emulator exits with status `a0 & 0xFF`. `halt` is privileged; executing it in user mode raises cause 23.

**CSR instructions** use `imm15[11:0]` as the CSR address. `imm15[14:12]` must be zero. `rs1` is the source, `rd` is the destination.

| Instruction | Read | Write |
|-------------|------|-------|
| `csrrw rd, csr, rs1` | `rd = csr` | `csr = rs1` |
| `csrrs rd, csr, rs1` | `rd = csr` | `csr = csr \| rs1` |
| `csrrc rd, csr, rs1` | `rd = csr` | `csr = csr & ~rs1` |

If `rs1 == r0`, no write occurs. If `rd == r0`, the read value is discarded. CSR instructions are privileged; user-mode CSR access raises cause 23.

## 6. Traps, exceptions, and interrupts

### 6.1 Trap entry

When a trap occurs, hardware performs:

```
mstatus.PIE   = mstatus.IE
mstatus.PPRIV = mstatus.PRIV
mstatus.IE    = 0
mstatus.PRIV  = 0
mepc          = trap_pc
mcause        = cause
mtval         = trap_value
pc            = trap_vector
```

`trap_pc` is the address of the faulting instruction for exceptions, and the address of the next instruction to execute for interrupts. `trap_value` is defined per cause.

### 6.2 Trap vector

`mtvec` holds the trap vector base and mode:

- Bits `[1:0]` are the mode.
- Mode `0` (direct): `pc = mtvec & ~3` for every trap.
- Mode `1` (vectored): `pc = (mtvec & ~3) + 4 * cause`.
- Modes `2` and `3` are reserved.

The kernel uses direct mode in v0.1. Vectored mode is optional in hardware and emulators.

### 6.3 Cause values

| Cause | Type | Name | `mtval` |
|-------|------|------|---------|
| `0` | Interrupt | Timer | 0 |
| `1` | Interrupt | UART receive | 0 |
| `2` | Interrupt | Block device | 0 |
| `3` | Interrupt | Software | 0 |
| `4`–`15` | Interrupt | Reserved | — |
| `16` | Exception | Illegal instruction | Instruction word |
| `17` | Exception | Load address misaligned | Faulting address |
| `18` | Exception | Store address misaligned | Faulting address |
| `19` | Exception | `ecall` from kernel | 0 |
| `20` | Exception | `ecall` from user | 0 |
| `21` | Exception | Breakpoint (`ebreak`) | 0 |
| `22` | Exception | Instruction address misaligned | Faulting address |
| `23` | Exception | Access fault / privilege violation | Faulting address, or 0 |
| `24` | Exception | Page fault (reserved) | — |
| `25` | Exception | Reserved | — |
| `26` | Exception | Arithmetic exception (division by zero) | 0 |
| `27`–`31` | Exception | Reserved | — |

Interrupt causes are `0`–`15`; exception causes are `16`–`31`.

### 6.4 Interrupt enable and pending

`mie` and `mip` use the same bit assignments:

| Bit | Interrupt |
|-----|-----------|
| `0` | Timer |
| `1` | UART receive |
| `2` | Block device |
| `3` | Software |
| `4`–`31` | Reserved |

An interrupt is taken when:

```
mstatus.IE == 1
AND (mip & mie) != 0
```

The lowest-numbered pending enabled interrupt is taken. The corresponding `mip` bit is cleared when the interrupt is acknowledged, unless the device still asserts it.

### 6.5 `mstatus`

| Bit | Name | Meaning |
|-----|------|---------|
| `0` | `IE` | Global interrupt enable |
| `1` | `PRIV` | Current privilege: 0 = kernel, 1 = user |
| `2` | `PIE` | Previous interrupt enable |
| `3` | `PPRIV` | Previous privilege |
| `4`–`31` | — | Reserved |

Reset value: `0x0000_0004` (`IE = 0`, `PRIV = 0`, `PIE = 1`, `PPRIV = 0`).

## 7. Memory model and map

Ego v0.1 is a single-hart, in-order machine with no caches. Memory accesses appear in program order. MMIO reads and writes have side effects and must not be reordered by software. Future SMP or cached implementations must add explicit ordering instructions before relaxing this model.

### 7.1 Physical memory map

| Range | Size | Use |
|-------|------|-----|
| `0x0000_0000`–`0x03FF_FFFF` | 64 MiB | RAM (default configuration) |
| `0x0400_0000`–`0xEFFF_FFFF` | — | Reserved |
| `0xFFFF_0000`–`0xFFFF_00FF` | 256 B | UART |
| `0xFFFF_0100`–`0xFFFF_01FF` | 256 B | Timer |
| `0xFFFF_0200`–`0xFFFF_02FF` | 256 B | Block device |
| `0xFFFF_0300`–`0xFFFF_0FFB` | — | Reserved |
| `0xFFFF_0FFC`–`0xFFFF_0FFF` | 4 B | Poweroff |
| `0xFFFF_1000`–`0xFFFF_FFFF` | — | Reserved |

The RAM size is configurable in the emulator. The default is 64 MiB. The boot image is loaded at address `0x0000_0000`. The initial stack pointer is set to the top of RAM (`0x0400_0000` in the default configuration).

Accesses to reserved or unmapped physical addresses raise an access-fault exception (cause 23).

### 7.2 UART

| Offset | Name | Access | Description |
|--------|------|--------|-------------|
| `0x00` | `UART_RX` | R | Received byte in bits `[7:0]`; reading pops the byte |
| `0x04` | `UART_TX` | W | Transmit byte in bits `[7:0]` |
| `0x08` | `UART_STATUS` | R | Bit 0: RX ready; bit 1: TX ready; bit 2: RX overrun |
| `0x0C` | `UART_CTRL` | R/W | Bit 0: RX interrupt enable; bits 1–31 reserved |

Writing `UART_TX` when the transmitter is busy is allowed; the byte is queued by the emulator. The kernel polls `TX ready` or uses a transmit queue.

### 7.3 Timer

| Offset | Name | Access | Description |
|--------|------|--------|-------------|
| `0x00` | `TIMER_COUNT` | R | Free-running 32-bit counter |
| `0x04` | `TIMER_COMPARE` | R/W | Compare value |
| `0x08` | `TIMER_CTRL` | R/W | Bit 0: enable; bit 1: periodic; bit 2: interrupt enable |
| `0x0C` | `TIMER_STATUS` | R/W | Bit 0: match; write 1 to clear |

The counter increments every CPU cycle by default. When enabled and `TIMER_COUNT == TIMER_COMPARE`, `TIMER_STATUS.MATCH` is set. If `TIMER_CTRL.IRQ_ENABLE` is set, the timer interrupt becomes pending. In periodic mode, `TIMER_COMPARE` advances by the previous interval after a match; in one-shot mode, the timer disables itself after a match.

Software should write `TIMER_COMPARE` and clear `TIMER_STATUS` before enabling interrupts.

### 7.4 Block device

| Offset | Name | Access | Description |
|--------|------|--------|-------------|
| `0x00` | `BLK_STATUS` | R | Bit 0: busy; bit 1: error; bit 2: done |
| `0x04` | `BLK_SECTOR` | R/W | Starting logical block address (LBA) |
| `0x08` | `BLK_COUNT` | R/W | Number of 512-byte sectors |
| `0x0C` | `BLK_ADDR` | R/W | Physical DMA buffer address |
| `0x10` | `BLK_CMD` | W | 0 = read, 1 = write; writing starts the operation |
| `0x14` | `BLK_IRQ_ENABLE` | R/W | Bit 0: completion interrupt enable |
| `0x18` | `BLK_CAPACITY` | R | Device capacity in sectors |

The operation is asynchronous. On completion, `BLK_STATUS.DONE` is set. If `BLK_IRQ_ENABLE` is set, the block-device interrupt becomes pending. Writing `BLK_CMD` while `BLK_STATUS.BUSY` is set has undefined behavior; software must wait.

### 7.5 Poweroff

Writing `0x1` to `0xFFFF_0FFC` stops the emulator with exit status 0. Other values are reserved.

## 8. Reset state

After reset:

- `pc = 0x0000_0000`.
- All general-purpose registers are zero, except `sp = ram_top` (default `0x0400_0000`).
- `mstatus = 0x0000_0004`.
- All other CSRs are zero.
- The machine starts in kernel mode with interrupts disabled.
- Devices are disabled until software configures them.

The boot image at address 0 is responsible for initializing the kernel.

## 9. Assembly syntax

The Ego assembler is a two-pass assembler. It accepts a textual form of the ISA plus directives and pseudo-instructions.

### 9.1 Lexical rules

- One instruction or directive per line.
- Comments begin with `;` and extend to the end of the line.
- Labels are identifiers followed by `:`. A label may appear on its own line or at the start of an instruction line.
- Local numeric labels (`1:`, `2:`, ...) are supported and referenced as `1b` (backward) or `1f` (forward).
- Identifiers contain letters, digits, `_`, and `.`.
- Integer literals: decimal (`123`), hexadecimal (`0x7F`), binary (`0b1010`), and character literals (`'A'`).
- Strings use double quotes and support `\n`, `\t`, `\r`, `\\`, `\"`, `\0`, and `\xNN`.

### 9.2 Registers

Both numeric names (`r0`–`r15`) and ABI names (`zero`, `ra`, `sp`, `fp`, `s0`, `a0`–`a5`, `t0`–`t2`, `s1`, `s2`) are accepted.

### 9.3 Directives

| Directive | Description |
|-----------|-------------|
| `.text` | Switch to the text section |
| `.data` | Switch to the initialized data section |
| `.bss` | Switch to the zero-initialized data section |
| `.section name` | Switch to a named section |
| `.globl symbol` | Export a symbol |
| `.local symbol` | Keep a symbol local |
| `.align n` | Align the current location to `2^n` bytes |
| `.byte v[, ...]` | Emit bytes |
| `.half v[, ...]` | Emit 16-bit values |
| `.word v[, ...]` | Emit 32-bit values |
| `.ascii "..."` | Emit bytes without a terminator |
| `.asciz "..."` | Emit bytes with a NUL terminator |
| `.space n` | Emit `n` zero bytes |
| `.equ name, value` | Define a constant |
| `.org address` | Set the current location counter |
| `.include "file"` | Include another source file |

### 9.4 Pseudo-instructions

| Pseudo | Expansion | Notes |
|--------|-----------|-------|
| `nop` | `addi zero, zero, 0` | — |
| `li rd, imm` | `lui` + `addi` | 32-bit immediate |
| `mv rd, rs` | `addi rd, rs, 0` | — |
| `not rd, rs` | `xori rd, rs, -1` | — |
| `neg rd, rs` | `sub rd, zero, rs` | — |
| `j label` | `jal zero, label` | — |
| `call label` | `jal ra, label` | — |
| `ret` | `jalr zero, 0(ra)` | — |
| `beqz rs, label` | `beq rs, zero, label` | — |
| `bnez rs, label` | `bne rs, zero, label` | — |
| `blez rs, label` | `bge zero, rs, label` | — |
| `bgez rs, label` | `bge rs, zero, label` | — |
| `bltz rs, label` | `blt rs, zero, label` | — |
| `bgtz rs, label` | `blt zero, rs, label` | — |
| `la rd, symbol` | `auipc rd, %pcrel_hi(symbol)` + `addi rd, rd, %pcrel_lo(symbol)` | PC-relative address |
| `lla rd, symbol` | Same as `la` | Explicit local address |
| `csrr rd, csr` | `csrrs rd, csr, zero` | CSR read |
| `csrw csr, rs` | `csrrw zero, csr, rs` | CSR write |
| `csrs csr, rs` | `csrrs zero, csr, rs` | CSR set bits |
| `csrc csr, rs` | `csrrc zero, csr, rs` | CSR clear bits |

`li` with an immediate that fits in 15 bits emits a single `addi`. `la` uses PC-relative relocation and is valid for any symbol within ±2 GiB of the instruction.

### 9.5 Operand syntax

```
add   rd, rs1, rs2
addi  rd, rs1, imm
lw    rd, imm(rs1)
sw    rs2, imm(rs1)
beq   rs1, rs2, label
jal   rd, label
jalr  rd, imm(rs1)
lui   rd, imm
auipc rd, imm
csrrw rd, csr, rs1
ecall
ebreak
eret
halt
```

`imm` may be a constant expression using `+`, `-`, `*`, `/`, `%`, `&`, `|`, `^`, `<<`, `>>`, parentheses, and symbol differences. The assembler resolves expressions that do not depend on a relocation.

## 10. Example

```asm
; Write "Hi\n" to the UART, then halt.
        .text
        .globl _start

_start:
        la      a0, message
        li      a1, 3
        call    uart_write
        li      a0, 0
        halt

; a0 = pointer, a1 = length
uart_write:
        li      t0, 0xFFFF0000      ; UART base
1:      beqz    a1, 2f
        lbu     t1, 0(a0)
        sb      t1, 4(t0)           ; UART_TX
        addi    a0, a0, 1
        addi    a1, a1, -1
        j       1b
2:      ret

        .data
message:
        .ascii  "Hi\n"
```

Assembled with the Ego assembler, `la` expands to a PC-relative `auipc`/`addi` pair, and `call`/`ret` use `jal`/`jalr`.

## 11. Compatibility and future work

- Floating point, atomics, and vector instructions are not part of v0.1.
- A future `fence` instruction will define memory ordering for cached or multi-hart implementations.
- A future base/limit segmentation extension may provide basic per-process isolation without paging. This is not part of the no-MMU v0.1 OS.
- Instruction encodings marked reserved must not be used by software. They may be assigned in later versions.

## 12. Design notes

- **16 registers** keep decoding and the emulator simple while providing enough registers for a small compiler.
- **15-bit immediates** give useful constant ranges and leave a clean 3-bit `funct3`.
- **PC-relative addressing** makes user programs position-independent without a global base register or relocations.
- **No flags register** avoids hidden state and simplifies context switching.
- **Trap causes and CSRs** are intentionally close to familiar RISC designs so the kernel code is easy to reason about.
- **No MMU** keeps the first OS small; isolation is deferred to a later hardware extension.
