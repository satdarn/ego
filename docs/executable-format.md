# EGOEXE Executable Format

**Version:** 1  
**Applies to:** Ego ISA 0.1, Ego ABI 0.1

EGOEXE is the executable and kernel-image format for the Ego platform. It is a simple, statically linked, position-independent container. It has no dynamic linker, no relocation table, and no shared libraries.

## 1. Design goals

- Trivial to parse in a small kernel.
- No relocations: images can be loaded at any 4-byte-aligned base address.
- Separate text, data, and BSS sizes.
- Optional symbol table for debugging and kernel diagnostics.
- Usable for both user programs and the kernel image.

## 2. Byte order and alignment

All header fields are little-endian 32-bit unsigned integers unless stated otherwise. All file offsets are relative to the start of the file. All memory addresses in the symbol table and entry point are relative to the load base.

The file layout is:

```
+--------------------------+  offset 0
| header (64 bytes)        |
+--------------------------+  text_offset
| text                     |
+--------------------------+  data_offset
| initialized data         |
+--------------------------+  sym_offset
| symbol table             |
+--------------------------+
| string table             |
+--------------------------+
```

Sections may have padding between them. The loader uses the header offsets and does not assume a fixed layout.

## 3. Header

The header is exactly 64 bytes.

| Offset | Size | Field | Description |
|--------|------|-------|-------------|
| `0` | 8 | `magic` | `45 47 4F 45 58 45 00 00` (`"EGOEXE\0\0"`) |
| `8` | 4 | `version` | Format version; `1` for this document |
| `12` | 4 | `flags` | Image flags (section 3.1) |
| `16` | 4 | `entry` | Entry point, offset from load base; must be 4-byte aligned |
| `20` | 4 | `text_offset` | File offset of text |
| `24` | 4 | `text_size` | Size of text in bytes |
| `28` | 4 | `data_offset` | File offset of initialized data |
| `32` | 4 | `data_size` | Size of initialized data in bytes |
| `36` | 4 | `bss_size` | Size of zero-initialized data in bytes |
| `40` | 4 | `stack_size` | Minimum stack size requested by the image, in bytes |
| `44` | 4 | `sym_offset` | File offset of the symbol table; 0 if absent |
| `48` | 4 | `sym_size` | Total size of symbol table plus string table; 0 if absent |
| `52` | 4 | `sym_count` | Number of symbol entries; 0 if absent |
| `56` | 8 | `reserved` | Must be zero |

### 3.1 Flags

| Bit | Name | Meaning |
|-----|------|---------|
| `0` | `EXEC` | Image is executable; must be set |
| `1` | `DEBUG` | Symbol table is present and valid |
| `2` | `KERNEL` | Image is a kernel image, loaded in kernel mode |
| `3` | `STATIC` | Image has no external dependencies; must be set in v1 |
| `4`–`31` | — | Reserved; must be zero |

At least one of `EXEC` or `KERNEL` must be set. A `KERNEL` image is loaded at address 0 and starts in kernel mode. A user image is loaded at the kernel-chosen slot base and starts in user mode.

## 4. Memory layout

Given a load base `B`, the loader places the image as follows:

```
text_start   = B
data_start   = B + align_up(text_size, 8)
bss_start    = data_start + align_up(data_size, 8)
image_end    = bss_start + align_up(bss_size, 8)
heap_start   = image_end
stack_top    = B + slot_size
```

`slot_size` is chosen by the kernel. For user processes the default is 1 MiB. The image must satisfy:

```
image_end + stack_size <= stack_top
```

The heap grows upward from `heap_start`; the stack grows downward from `stack_top`. The kernel must leave enough room between them for the program to run. The loader may reject an image whose minimum requirements do not fit the slot.

The text section is loaded at `B` exactly as stored in the file. The data section is loaded at `data_start`. The BSS region is zeroed. File offsets and memory offsets are independent; the file may contain padding.

### 4.1 Alignment requirements

- `entry` must be a multiple of 4.
- `text_size` should be a multiple of 4; the loader rounds the data start up to 8 bytes.
- `data_size` and `bss_size` may be any size; the loader rounds them up to 8 bytes.
- The load base `B` must be a multiple of 4. The kernel uses 1 MiB-aligned slots.

### 4.2 Static initializers

Because the load base is unknown at link time, the file cannot contain absolute addresses in initialized data. Initialized data may contain integers, bytes, and other non-address constants. Addresses of functions or globals must be initialized at runtime by the program or by a compiler-generated startup routine.

This restriction is a consequence of the no-relocation design. It is enforced by the compiler: only constant expressions that do not depend on addresses may appear in static initializers.

## 5. Symbol table

If `DEBUG` is set, `sym_offset` points to `sym_count` symbol entries, followed immediately by a NUL-terminated string table. `sym_size` covers both the entries and the string table.

Each symbol entry is 16 bytes:

| Offset | Size | Field | Description |
|--------|------|-------|-------------|
| `0` | 4 | `name` | Offset into the string table |
| `4` | 4 | `value` | Address relative to the load base |
| `8` | 4 | `size` | Size of the symbol in bytes |
| `12` | 2 | `type` | Symbol type (section 5.1) |
| `14` | 2 | `flags` | Symbol flags (section 5.2) |

### 5.1 Symbol types

| Value | Name | Meaning |
|-------|------|---------|
| `0` | `NONE` | Unknown or unspecified |
| `1` | `FUNC` | Function |
| `2` | `OBJECT` | Data object |
| `3` | `SECTION` | Section marker |
| `4`–`15` | — | Reserved |

### 5.2 Symbol flags

| Bit | Name | Meaning |
|-----|------|---------|
| `0` | `GLOBAL` | Visible outside the image |
| `1` | `LOCAL` | Local to the image |
| `2`–`15` | — | Reserved; must be zero |

The symbol table is optional. The kernel must ignore it when `DEBUG` is clear. A debugger or the kernel's panic handler may use it to print symbol names.

## 6. Loading algorithm

The loader performs these steps. All arithmetic must be checked for overflow.

1. Read and validate the 64-byte header.
2. Verify `magic == "EGOEXE\0\0"` and `version == 1`.
3. Verify `flags & EXEC` or `flags & KERNEL` is set.
4. Verify reserved bits are zero.
5. Verify `entry % 4 == 0`.
6. Verify `text_offset + text_size <= file_size`, `data_offset + data_size <= file_size`, and `sym_offset + sym_size <= file_size`.
7. Verify `text_size > 0`.
8. Compute `data_start`, `bss_start`, and `image_end` using checked arithmetic.
9. Verify the image fits in the target slot and that `image_end + stack_size <= stack_top`.
10. Copy text to `B` and data to `data_start`.
11. Zero the BSS region.
12. If the image is a user image, build the initial stack (section 7).
13. Set the initial register state (section 8).
14. Transfer control to `B + entry`.

If any check fails, the kernel returns `-ENOEXEC` to the caller. A malformed kernel image is a fatal boot error.

## 7. Initial user stack

For a user image, the loader builds the argument block at the top of the stack. It writes the argument and environment strings first, then the pointer arrays, then `argc`.

From `sp` upward:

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

`sp` is 16-byte aligned. The strings are placed below `sp` and may be in any order; the pointer arrays are contiguous. The loader must ensure that the strings do not overlap the stack area reserved for the program.

The kernel also opens file descriptors 0, 1, and 2 on the controlling terminal before starting the process.

## 8. Initial register state

For a user image:

| Register | Value |
|----------|-------|
| `pc` | `B + entry` |
| `sp` | stack pointer from section 7 |
| `fp` | 0 |
| `s0` | 0 |
| `s1` | 0 |
| `s2` | 0 |
| `ra` | 0 |
| `a0`–`a5` | 0 |
| `t0`–`t2` | 0 |
| `mstatus.PRIV` | 1 (user) |
| `mstatus.IE` | 1 |

For a kernel image:

| Register | Value |
|----------|-------|
| `pc` | `entry` (base is 0) |
| `sp` | top of RAM |
| `fp`, `s0`, `s1`, `s2`, `ra` | 0 |
| `mstatus.PRIV` | 0 (kernel) |
| `mstatus.IE` | 0 |

The kernel image is responsible for enabling interrupts when it is ready.

## 9. Example header

A minimal user image containing only text and a symbol table might have:

| Field | Value |
|-------|-------|
| `magic` | `"EGOEXE\0\0"` |
| `version` | 1 |
| `flags` | `EXEC \| DEBUG \| STATIC` = `0x0000000B` |
| `entry` | 0 |
| `text_offset` | 64 |
| `text_size` | 32 |
| `data_offset` | 96 |
| `data_size` | 0 |
| `bss_size` | 0 |
| `stack_size` | 4096 |
| `sym_offset` | 96 |
| `sym_size` | 32 |
| `sym_count` | 1 |
| `reserved` | 0 |

The corresponding file is 128 bytes: a 64-byte header, 32 bytes of text, and a 32-byte symbol table containing one 16-byte entry followed by a 16-byte string table holding `"_start\0"`.

## 10. Relationship to the assembler and linker

- The assembler and linker produce EGOEXE directly. Intermediate object files, if any, are implementation-defined and are not part of the platform ABI.
- The linker lays out text and data, resolves PC-relative references, and emits symbols when requested.
- The linker must reject programs that require relocations that cannot be resolved at link time. Because all code and data references are PC-relative and all images are position-independent, a correctly compiled Ego program needs no runtime relocations.
- The kernel image is linked at base 0 for layout purposes but is still position-independent. Its `entry` is relative to 0.

## 11. Validation limits

Implementations may impose limits, but must document them:

- Maximum image file size.
- Maximum text, data, and BSS sizes.
- Maximum number of symbols.
- Maximum argument and environment string sizes.
- Maximum process slot size.

The reference implementation uses a 1 MiB default user slot and a 64 MiB default RAM size. The kernel image must fit in the kernel region below the first process slot.

## 12. Versioning

- `version` changes only for incompatible header or layout changes.
- Adding new symbol types or flags is compatible if older loaders can ignore them.
- Removing or reinterpreting fields is incompatible.
- EGOEXE version 1 is expected to freeze before the self-hosting milestone.
