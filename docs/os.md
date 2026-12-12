# Ego OS Specification

**Version:** 0.1 (draft)  
**Target:** Ego ISA 0.1, Ego ABI 0.1, EGOEXE 1, Ego language 0.1

Ego OS is a monolithic, single-address-space, POSIX-like operating system written in the Ego language. It is designed for the Ego CPU and runs on the Ego emulator.

## 1. Goals and non-goals

### Goals

- A small, understandable kernel written almost entirely in Ego.
- Preemptive multitasking with a timer interrupt.
- A POSIX-like process and file API, adapted to a no-MMU machine.
- A virtual filesystem with ramfs and a simple on-disk filesystem.
- A usable shell and core utilities.
- Deterministic, scriptable boot tests in the emulator.

### Non-goals for v0.1

- Virtual memory, demand paging, or memory protection between processes.
- `fork` (see section 5.6 for the rationale and the `spawn` alternative).
- Multi-user support, permissions enforcement, or login.
- Networking.
- SMP.
- Dynamic linking or shared libraries.
- Full POSIX conformance.
- Job control, signals with handlers, or terminal modes beyond basic canonical input.

## 2. Boot sequence

1. The emulator loads the kernel EGOEXE image at physical address `0x0000_0000`.
2. The emulator sets `pc` to the kernel entry point, `sp` to the top of RAM, kernel mode, and interrupts disabled.
3. The kernel entry stub (assembly) sets up the trap vector and calls `kmain`.
4. `kmain`:
   1. Initializes the UART and prints a boot banner.
   2. Initializes the frame allocator and kernel heap.
   3. Initializes the trap and interrupt subsystem.
   4. Initializes the timer.
   5. Initializes the VFS and mounts the root ramfs at `/`.
   6. Unpacks the embedded initramfs into the root ramfs.
   7. Mounts `devfs` at `/dev`.
   8. Initializes the block device and mounts `egofs` at `/disk` if a disk is present.
   9. Creates the `init` process from `/init` with PID 1.
   10. Enables timer interrupts and enters the scheduler.
5. The scheduler returns to user mode in the `init` process.
6. `init` starts the shell on `/dev/console` and reaps orphaned children.

The kernel image contains the initramfs as a read-only data blob. The emulator may also attach a block device backed by a host file.

## 3. Memory layout

The default machine has 64 MiB of RAM.

| Range | Size | Use |
|-------|------|-----|
| `0x0000_0000`–`0x007F_FFFF` | 8 MiB | Kernel image, kernel stacks, kernel heap |
| `0x0080_0000`–`0x037F_FFFF` | 48 MiB | Process slots (48 slots of 1 MiB) |
| `0x0380_0000`–`0x03FF_FFFF` | 8 MiB | Reserved |
| `0xFFFF_0000`–`0xFFFF_FFFF` | 64 KiB | MMIO (UART, timer, block, poweroff) |

The kernel region contains:

- Kernel text, read-only data, initialized data, and BSS.
- Kernel heap, which grows upward from the end of the kernel image.
- Per-process kernel stacks (16 KiB each), allocated from the kernel heap.
- Kernel data structures: PCBs, page/frame metadata, VFS objects.

The process-slot region is managed by a slot bitmap. Each slot is 1 MiB and 1 MiB-aligned. A slot contains the process's text, data, BSS, heap, and user stack as described in [executable-format.md](executable-format.md).

The reserved region is not used in v0.1. It is available for future kernel growth or a larger slot area.

### 3.1 Frame allocator

Physical memory is managed in 4 KiB frames. The frame allocator tracks which frames are free. It is used for:

- Kernel heap growth.
- Per-process kernel stacks.
- Large kernel allocations.

The frame allocator does not manage process slots directly; slots are managed by the slot bitmap.

### 3.2 Kernel heap

The kernel heap is a free-list allocator over frames obtained from the frame allocator. It provides:

```
fn kmalloc(size: usize) -> *void;
fn kfree(ptr: *void);
fn krealloc(ptr: *void, size: usize) -> *void;
```

Allocations are 8-byte aligned. The kernel heap is not exposed to user code. Kernel allocation failure is a fatal panic in v0.1.

### 3.3 User heap

Each process has a heap that starts at the end of its BSS and grows upward. The `sbrk` syscall adjusts the process break:

```
fn sbrk(increment: isize) -> *u8;
```

- `sbrk(0)` returns the current break.
- A positive increment grows the heap; a negative increment shrinks it, but not below the initial break.
- The kernel checks that the new break does not collide with the user stack.
- On failure, `sbrk` returns `-ENOMEM` cast to a pointer; callers must check.

`libego` implements `malloc` and `free` on top of `sbrk` using a free-list allocator with block headers.

## 4. Kernel architecture

The kernel is monolithic. All kernel code runs in kernel mode in the single address space. The main subsystems are:

| Subsystem | Responsibility |
|-----------|----------------|
| Trap handling | Trap entry/exit, exception dispatch, interrupt dispatch |
| Scheduler | Ready queue, timeslices, context switching |
| Process management | PCBs, slots, spawn/exec/wait/exit, signals |
| Memory management | Frame allocator, kernel heap, slot bitmap, `sbrk` |
| VFS | Inodes, dentries, files, file descriptors, mounts, pipes |
| Drivers | UART/console, timer, block device |
| Syscall layer | Argument validation, dispatch, error codes |
| Initramfs | Unpacking the embedded archive into ramfs |

The kernel is written in Ego with a small assembly entry stub and context-switch routine. It uses the same ABI as user code, except that it may use privileged instructions and CSRs.

### 4.1 Kernel stacks

Each process has a 16 KiB kernel stack. The kernel stack is used for:

- Trap handling.
- Syscall execution.
- Kernel calls made on behalf of the process.

The scheduler runs on the current process's kernel stack. The idle loop runs on a dedicated idle stack.

### 4.2 Panics

A kernel panic prints a message, the current process, the trap cause, the PC, and a symbol name if the kernel image has a symbol table. It then halts the machine with a nonzero exit status. Panics are not recoverable.

## 5. Process model

### 5.1 Process control block

Each process has a PCB:

```ego
pub struct Pcb {
    pid: i32,
    ppid: i32,
    state: ProcState,
    slot_base: u32,
    slot_size: u32,
    heap_start: u32,
    brk: u32,
    stack_top: u32,
    entry: u32,
    kstack_top: u32,
    frame: TrapFrame,
    fds: [64]*File,
    cwd: *Inode,
    exit_status: i32,
    sleep_until: u32,
    next: *Pcb,
}
```

The exact layout is an implementation detail, but it must contain at least the fields above.

### 5.2 States

| State | Meaning |
|-------|---------|
| `UNUSED` | Slot is free |
| `READY` | Runnable, waiting in the ready queue |
| `RUNNING` | Currently executing |
| `BLOCKED` | Waiting for I/O, a child, or a timer |
| `ZOMBIE` | Exited, waiting to be reaped by its parent |

### 5.3 PIDs

- PID 1 is `init`.
- PIDs are positive integers.
- PID 0 is reserved for the idle process.
- PIDs are allocated by scanning for a free slot; the PCB index is not necessarily the PID.
- PID reuse is allowed after a process is reaped.

### 5.4 Process slots

A process slot is 1 MiB and 1 MiB-aligned. The kernel loads an EGOEXE image into a free slot. The slot contains:

```
base + 0:                 text
base + align8(text_size): data
base + ...:               bss
base + ...:               heap (grows up)
base + slot_size:         user stack top (grows down)
```

The slot bitmap tracks free and used slots. A slot is freed when the process exits; the PCB remains as a zombie until it is reaped.

### 5.5 Process creation: `spawn`

The primary process-creation primitive is `spawn`:

```
fn spawn(path: *u8, argv: **u8, envp: **u8) -> i32;
```

- The kernel resolves `path`, reads the EGOEXE, allocates a slot, loads the image, and builds the initial stack.
- File descriptors 0, 1, and 2 are inherited from the parent.
- The new process starts in `READY` state.
- On success, `spawn` returns the child's PID.
- On failure, it returns a negative errno.

`spawn` is similar to `fork` followed immediately by `exec`, but it does not duplicate the parent's address space. It is the supported way to create processes in v0.1.

### 5.6 Why there is no `fork`

Ego OS v0.1 has a single address space and no MMU. A process's stack and heap contain absolute pointers. Copying a process into a different slot would require relocating every pointer, which the kernel cannot do without type information. Copying into the same slot would require the parent to stop, which defeats the purpose.

Therefore:

- `fork` is not supported in v0.1.
- `spawn` is the supported creation primitive.
- A future base/limit segmentation extension or a real MMU will make `fork` possible.
- `vfork`-style semantics (parent blocks until the child execs or exits) may be added later if needed for compatibility.

POSIX programs that require `fork` must be adapted to use `spawn` and `exec`.

### 5.7 `exec`

```
fn exec(path: *u8, argv: **u8, envp: **u8) -> i32;
```

- `exec` replaces the current process image in its existing slot.
- File descriptors are preserved.
- The current working directory is preserved.
- The process's heap and stack are reset.
- On success, `exec` does not return; execution begins at the new image's entry point.
- On failure, it returns a negative errno and the old image remains.

### 5.8 `wait`

```
fn wait(status: *i32) -> i32;
```

- Blocks until a child exits.
- Returns the child's PID and stores its exit status in `*status`.
- Reaps the child and frees its PCB.
- Returns `-ECHILD` if there are no children.

### 5.9 `exit`

```
fn exit(status: i32) -> !;
```

- Closes all file descriptors.
- Frees the process's heap and slot.
- Marks the PCB as `ZOMBIE` with the exit status.
- Reparents children to `init`.
- Wakes the parent if it is waiting.
- Never returns.

`init` reaps orphaned zombies.

### 5.10 Signals

v0.1 supports a minimal signal model:

- `SIGKILL` (9): terminates the target immediately.
- `SIGTERM` (15): terminates the target.
- `SIGINT` (2): sent by the console on Ctrl-C; terminates the foreground process.
- `SIGCHLD` (17): reserved; not delivered in v0.1.

There are no signal handlers, no signal masks, and no `sigaction`. `kill` returns `-EINVAL` for unsupported signals.

### 5.11 Orphans and zombies

- When a process exits, its children are reparented to `init`.
- A zombie remains until its parent calls `wait`.
- `init` periodically calls `wait` to reap orphans.
- If a parent exits before its child, the child is reparented; `init` reaps it.

## 6. Scheduler

### 6.1 Policy

- Round-robin over a FIFO ready queue.
- Default timeslice: 10 ms (one timer tick per millisecond).
- No priorities in v0.1.
- `yield` voluntarily gives up the CPU and moves the process to the back of the ready queue.
- A process that blocks is removed from the ready queue and placed on the appropriate wait queue.

### 6.2 Timer tick

The timer interrupt fires every millisecond. On each tick:

1. Increment the system uptime.
2. Decrement the current process's remaining quantum.
3. Wake processes whose sleep deadline has passed.
4. If the quantum reaches zero, preempt the current process and schedule another.
5. If a higher-priority event is pending, handle it first.

The idle process runs when the ready queue is empty. It enables interrupts and executes a low-power loop (`halt` is not used because the emulator has no wait-for-interrupt instruction in v0.1).

### 6.3 Context switching

The scheduler is invoked from the trap handler. It saves the current `TrapFrame` and selects the next process. The low-level switch:

1. Saves the current kernel stack pointer in the current PCB.
2. Loads the next PCB's kernel stack pointer.
3. Restores the next process's `TrapFrame`.
4. Executes `eret`.

Because the `TrapFrame` contains all general-purpose registers and the interrupted PC, the switch is complete. The kernel stack is per-process, so kernel execution in progress is also switched correctly.

The switch routine is written in assembly because it manipulates `sp` and `mstatus` directly. It follows the same `TrapFrame` layout as [abi.md](abi.md).

### 6.4 Blocking

A process blocks by:

1. Setting its state to `BLOCKED`.
2. Adding itself to a wait queue (pipe, child, timer, block device).
3. Calling the scheduler.

When the event occurs, the waker moves the process to `READY`.

### 6.5 Idle

The idle process has PID 0 and runs on a dedicated stack. It repeatedly enables interrupts and loops. If there are no runnable processes and no pending interrupts, the emulator may be configured to halt until the next timer interrupt to save host CPU.

## 7. Traps and syscalls

### 7.1 Trap entry

On a trap from user mode:

1. Hardware switches to kernel mode and clears `mstatus.IE`.
2. The trap stub reads the current process's kernel stack top from `mscratch`, saves the user stack pointer, and switches to the kernel stack.
3. It allocates a `TrapFrame` and saves `r1`–`r15`, `pc`, and `mstatus`.
4. It calls `trap_dispatch(frame)`.

On a trap from kernel mode:

1. The trap stub uses the current kernel stack.
2. It saves the `TrapFrame`.
3. It calls `trap_dispatch(frame)`.
4. Kernel-mode exceptions are fatal panics, except for `ecall` from kernel, which is also a panic (the kernel does not make syscalls).

### 7.2 Trap dispatch

`trap_dispatch` reads `mcause`:

- Interrupt 0 (timer): call `timer_tick`.
- Interrupt 1 (UART): call `uart_interrupt`.
- Interrupt 2 (block): call `block_interrupt`.
- Interrupt 3 (software): reserved.
- Any other interrupt: panic.
- Exception 19 (`ecall` from kernel): panic.
- Exception 20 (`ecall` from user): call `syscall_dispatch(frame)`.
- Exception 16 (illegal instruction), 17/18 (misaligned), 22 (instruction misaligned), 23 (access fault): terminate the current user process with a signal.
- Exception 21 (breakpoint): terminate the current user process; a future debugger may handle it.
- Exception 26 (arithmetic): terminate the current user process with `SIGKILL`.
- Any other exception: panic.

After handling, the dispatcher restores the frame and executes `eret`, unless the scheduler switched to another process.

### 7.3 Syscall dispatch

The syscall number is in `t0` (`r11`), and arguments are in `a0`–`a5`. The dispatcher:

1. Validates the syscall number.
2. Validates user pointers with `user_check(ptr, len)`.
3. Calls the handler.
4. Stores the result in `frame.r[5]` (`a0`) and, for two-value returns, `frame.r[6]` (`a1`).
5. Advances `frame.pc` by 4.

`user_check` verifies that the range `[ptr, ptr + len)` lies entirely within the current process's slot and does not overlap the kernel region. It returns `false` on overflow or out-of-range access. Because there is no MMU, this is the only protection against a process passing a kernel pointer to a syscall.

String arguments are copied with `copyin_string`, which enforces a maximum length (256 bytes for paths, 4096 bytes for other strings) and checks the slot bounds.

### 7.4 Syscall table

Syscall numbers are Ego-specific; they are not the Linux or POSIX numbers.

| Number | Name | Signature | Returns |
|--------|------|-----------|---------|
| 0 | `exit` | `exit(status: i32) -> !` | Does not return |
| 1 | `read` | `read(fd: i32, buf: *u8, count: usize) -> isize` | Bytes read, 0 at EOF, or negative errno |
| 2 | `write` | `write(fd: i32, buf: *u8, count: usize) -> isize` | Bytes written or negative errno |
| 3 | `open` | `open(path: *u8, flags: i32, mode: i32) -> i32` | File descriptor or negative errno |
| 4 | `close` | `close(fd: i32) -> i32` | 0 or negative errno |
| 5 | `lseek` | `lseek(fd: i32, offset: i32, whence: i32) -> i32` | New offset or negative errno |
| 6 | `stat` | `stat(path: *u8, buf: *Stat) -> i32` | 0 or negative errno |
| 7 | `mkdir` | `mkdir(path: *u8, mode: i32) -> i32` | 0 or negative errno |
| 8 | `unlink` | `unlink(path: *u8) -> i32` | 0 or negative errno |
| 9 | `getpid` | `getpid() -> i32` | Process ID |
| 10 | `sleep` | `sleep(ms: u32) -> i32` | 0 or negative errno |
| 11 | `sbrk` | `sbrk(increment: isize) -> *u8` | Previous break or `(-ENOMEM) as *u8` |
| 12 | `pipe` | `pipe(fds: *[2]i32) -> i32` | 0 or negative errno; fds in `fds[0]`, `fds[1]` |
| 13 | `dup` | `dup(fd: i32) -> i32` | New fd or negative errno |
| 14 | `dup2` | `dup2(oldfd: i32, newfd: i32) -> i32` | New fd or negative errno |
| 15 | `spawn` | `spawn(path: *u8, argv: **u8, envp: **u8) -> i32` | Child PID or negative errno |
| 16 | `wait` | `wait(status: *i32) -> i32` | Child PID or negative errno |
| 17 | `exec` | `exec(path: *u8, argv: **u8, envp: **u8) -> i32` | Only returns on error |
| 18 | `chdir` | `chdir(path: *u8) -> i32` | 0 or negative errno |
| 19 | `getcwd` | `getcwd(buf: *u8, size: usize) -> i32` | 0 or negative errno |
| 20 | `ioctl` | `ioctl(fd: i32, request: u32, arg: *void) -> i32` | 0 or negative errno |
| 21 | `yield` | `yield() -> i32` | 0 |
| 22 | `kill` | `kill(pid: i32, sig: i32) -> i32` | 0 or negative errno |
| 23 | `time` | `time() -> u32` | Seconds since boot |
| 24 | `getppid` | `getppid() -> i32` | Parent PID |
| 25 | `brk` | `brk(addr: *u8) -> *u8` | New break or `(-ENOMEM) as *u8` |

Unimplemented numbers return `-ENOSYS`.

### 7.5 `open` flags

| Flag | Value | Meaning |
|------|-------|---------|
| `O_RDONLY` | `0x0000` | Read-only |
| `O_WRONLY` | `0x0001` | Write-only |
| `O_RDWR` | `0x0002` | Read and write |
| `O_CREAT` | `0x0040` | Create if it does not exist |
| `O_EXCL` | `0x0080` | Fail if it already exists (with `O_CREAT`) |
| `O_TRUNC` | `0x0200` | Truncate to zero length |
| `O_APPEND` | `0x0400` | Append writes to the end |
| `O_DIRECTORY` | `0x8000` | Fail unless the path is a directory |

`mode` is stored in the inode. Permissions are not enforced in v0.1.

### 7.6 `lseek` whence values

| Name | Value |
|------|-------|
| `SEEK_SET` | 0 |
| `SEEK_CUR` | 1 |
| `SEEK_END` | 2 |

`lseek` returns the new offset or `-EINVAL`/`-ESPIPE`.

### 7.7 `Stat`

```ego
pub struct Stat {
    ino: u32,
    mode: u32,
    size: u32,
    mtime: u32,
    nlink: u32,
    uid: u32,
    gid: u32,
}
```

`mode` uses these type bits:

| Bit mask | Type |
|----------|------|
| `0x8000` | Regular file |
| `0x4000` | Directory |
| `0x2000` | Character device |
| `0x6000` | Block device |
| `0x1000` | FIFO (pipe) |

The low 12 bits are permission bits (`0777` plus setuid/setgid/sticky). They are stored but not enforced. `uid` and `gid` are always 0 in v0.1.

### 7.8 Error codes

Syscalls return negative errno values. `libego` converts these into `-1` plus a per-process `errno` for POSIX-like APIs. The table is repeated from [abi.md](abi.md):

| Value | Name | Value | Name |
|-------|------|-------|------|
| 1 | `EPERM` | 2 | `ENOENT` |
| 3 | `ESRCH` | 4 | `EINTR` |
| 5 | `EIO` | 6 | `ENXIO` |
| 7 | `E2BIG` | 8 | `ENOEXEC` |
| 9 | `EBADF` | 10 | `ECHILD` |
| 11 | `EAGAIN` | 12 | `ENOMEM` |
| 13 | `EACCES` | 14 | `EFAULT` |
| 16 | `EBUSY` | 17 | `EEXIST` |
| 18 | `EXDEV` | 19 | `ENODEV` |
| 20 | `ENOTDIR` | 21 | `EISDIR` |
| 22 | `EINVAL` | 23 | `ENFILE` |
| 24 | `EMFILE` | 25 | `ENOTTY` |
| 27 | `EFBIG` | 28 | `ENOSPC` |
| 29 | `ESPIPE` | 30 | `EROFS` |
| 32 | `EPIPE` | 34 | `ERANGE` |
| 38 | `ENOSYS` | 39 | `ENOTEMPTY` |

## 8. Virtual filesystem

### 8.1 Objects

The VFS has four core object types:

- **Inode** — a file, directory, device, or FIFO. Contains metadata, size, type, and a pointer to filesystem-specific data.
- **Dentry** — a name-to-inode mapping in a directory. Dentries are not cached separately in v0.1; directories store entries directly.
- **File** — an open file description: inode, offset, flags, and reference count.
- **File descriptor** — an index into a process's descriptor table, pointing to a `File`.

### 8.2 Inode interface

```ego
pub struct InodeOps {
    lookup: fn(dir: *Inode, name: *u8) -> *Inode,
    create: fn(dir: *Inode, name: *u8, mode: u32) -> *Inode,
    mkdir: fn(dir: *Inode, name: *u8, mode: u32) -> *Inode,
    unlink: fn(dir: *Inode, name: *u8) -> i32,
    read: fn(inode: *Inode, offset: u32, buf: *u8, count: usize) -> isize,
    write: fn(inode: *Inode, offset: u32, buf: *u8, count: usize) -> isize,
    truncate: fn(inode: *Inode, size: u32) -> i32,
    stat: fn(inode: *Inode, out: *Stat) -> i32,
}
```

Filesystem implementations provide these operations. The VFS layer handles path resolution, mount points, and descriptor tables.

### 8.3 Path resolution

- Paths may be absolute (`/a/b`) or relative (`a/b`).
- Components are separated by `/`.
- `.` refers to the current directory; `..` refers to the parent.
- The maximum path length is 256 bytes, including the NUL terminator.
- Each component is at most 27 bytes.
- Symlinks are not supported.
- Mount points are resolved during path traversal.
- A trailing slash requires the final component to be a directory.

### 8.4 File descriptors

- Each process has a fixed table of 64 descriptors.
- Descriptors 0, 1, and 2 are the controlling terminal.
- `open` returns the lowest unused descriptor.
- `dup` creates a new descriptor referring to the same `File`; the file offset is shared.
- `dup2` duplicates onto a specific descriptor, closing the previous occupant if necessary.
- `close` decrements the `File` reference count and frees it at zero.
- Reads and writes update the shared offset unless `O_APPEND` is set.

### 8.5 Pipes

- A pipe is an in-memory ring buffer with a 4 KiB capacity.
- `pipe(fds)` returns two descriptors: `fds[0]` for reading and `fds[1]` for writing.
- Reads block when the pipe is empty and at least one writer is open.
- Writes block when the pipe is full.
- When all writers close, readers see EOF.
- Writing with no readers returns `-EPIPE`.
- Pipes are not seekable; `lseek` returns `-ESPIPE`.

### 8.6 ramfs

- The root filesystem and initramfs use ramfs.
- Inodes and file data are allocated from the kernel heap.
- Directories are dynamic arrays of `{ name, inode }` entries.
- ramfs is read-write and supports create, mkdir, unlink, read, write, and truncate.
- ramfs contents are lost on reboot.

### 8.7 devfs

`devfs` is mounted at `/dev` and provides device nodes:

| Path | Type | Description |
|------|------|-------------|
| `/dev/console` | Character | System console (UART) |
| `/dev/tty` | Character | Alias for the controlling terminal |
| `/dev/null` | Character | Discards writes, reads EOF |
| `/dev/zero` | Character | Reads zero bytes |
| `/dev/timer` | Character | Reads the current uptime in binary |
| `/dev/blk0` | Block | Raw block device |

Device nodes dispatch to driver operations. `ioctl` requests are device-specific.

### 8.8 egofs (on-disk filesystem)

`egofs` is a simple block filesystem for the emulated disk. It is optional in the first OS milestone; ramfs is enough to boot.

- Block size: 512 bytes.
- Superblock at LBA 0.
- Inode table at a superblock-specified LBA.
- A block bitmap tracks free data blocks.
- Each inode is 128 bytes and contains:
  - Type, mode, size, mtime, nlink.
  - 12 direct block pointers.
  - 1 single-indirect block pointer.
- Directories use fixed 32-byte entries: `{ ino: u32, name: [28]u8 }`.
- Maximum file size: `(12 + 128) * 512` bytes = 71,680 bytes.
- The filesystem is mounted read-write at `/disk` if a disk image is attached.
- There is no journaling, no checksums beyond the superblock magic, and no fsck in v0.1.

The exact on-disk layout will be specified in a separate `docs/egofs.md` before the block-device milestone.

## 9. Drivers

### 9.1 UART and console

- The UART is the system console and the backing device for `/dev/console` and `/dev/tty`.
- Output is synchronous: the kernel waits for TX-ready before writing each byte, or uses a small queue with interrupts.
- Input is line-buffered by default:
  - Printable characters are echoed.
  - Backspace removes the previous character.
  - Enter terminates the line.
  - Ctrl-D at the start of a line signals EOF.
  - Ctrl-C sends `SIGINT` to the foreground process.
- `read` on the console returns one line at a time in canonical mode.
- Raw mode and `termios` are future work.

### 9.2 Timer

- The timer is programmed to interrupt every millisecond.
- The kernel maintains a 32-bit uptime in milliseconds and seconds.
- `sleep(ms)` blocks the process until the deadline.
- The scheduler uses the same tick for timeslices.
- Timer interrupts are acknowledged by clearing the timer match status.

### 9.3 Block device

- The block device exposes 512-byte sectors via MMIO and DMA.
- v0.1 supports one outstanding request.
- The driver maintains a request queue and a completion wait queue.
- Reads and writes copy between the DMA buffer and the caller's buffer.
- The block device is used by `egofs` and by `/dev/blk0`.
- A disk image can be attached to the emulator from a host file.

## 10. Userland

### 10.1 `libego`

`libego` is the user-space runtime and C-like library:

- `_start`: reads `argc`, `argv`, and `envp`, calls `main`, and calls `exit`.
- Raw syscall wrappers.
- POSIX-like wrappers that set `errno` and return `-1` on error.
- `malloc`, `free`, `realloc` over `sbrk`.
- String and memory functions.
- Console output helpers: `print`, `println`, `print_i32`, `print_u32`, `print_hex`.
- File I/O helpers: `fopen`-like wrappers are future work; use `open`/`read`/`write` directly.
- `assert` and `panic`.

`libego` is statically linked into every user program. There is no shared library.

### 10.2 `init`

- PID 1.
- Mounts are already performed by the kernel; `init` verifies `/dev/console` and `/`.
- Starts the shell on the console.
- Reaps orphaned children in a loop.
- Restarts the shell if it exits, unless the system is shutting down.

### 10.3 Shell

`sh` is a small command interpreter:

- Reads a line from the console.
- Supports built-ins: `cd`, `pwd`, `exit`, `help`.
- Supports external commands from `/bin`.
- Supports input redirection `<`, output redirection `>` and `>>`.
- Supports pipelines `|`.
- Supports background execution `&` (basic; no job control).
- Does not support variables, globbing, quoting beyond simple whitespace splitting, or scripting in v0.1.

### 10.4 Core utilities

| Command | Description |
|---------|-------------|
| `ls` | List directory contents |
| `cat` | Concatenate files to standard output |
| `echo` | Print arguments |
| `mkdir` | Create directories |
| `rm` | Remove files |
| `mv` | Rename files |
| `cp` | Copy files |
| `pwd` | Print the working directory |
| `ps` | List processes |
| `wc` | Count lines, words, and bytes |
| `head` | Print the first lines of a file |
| `sleep` | Sleep for a number of seconds |
| `true`, `false` | Exit with status 0 or 1 |
| `kill` | Send a signal to a process |
| `date` | Print uptime in seconds |
| `init` | PID 1 |

All utilities are written in Ego and use `libego`.

## 11. Initramfs

The kernel image embeds an initramfs archive containing `/init`, `/bin/*`, and `/etc/motd`. The archive format is `EGOARC`:

```
magic[8]      = "EGOARC\0\0"
version       = u32 (1)
count         = u32
entries[count]:
    name_len  = u16
    mode      = u16
    size      = u32
    name      = name_len bytes (no NUL)
    data      = size bytes, padded to 4-byte alignment
```

The kernel unpacks the archive into ramfs before starting `init`. Directories are created implicitly from entry names. A leading `/` in names is optional and stripped. Paths must be relative, must not contain `..`, and must be at most 256 bytes.

The initramfs is read-only in the sense that it is populated at boot from the kernel image; once unpacked, the files are ordinary ramfs files and may be modified.

## 12. POSIX subset

Ego OS is POSIX-like, not POSIX-conformant. The following table summarizes the differences.

| Area | Supported | Not supported |
|------|-----------|---------------|
| Process creation | `spawn`, `exec`, `wait` | `fork`, `vfork` |
| File I/O | `open`, `read`, `write`, `close`, `lseek`, `stat` | `mmap`, `pread`, `pwrite`, `fcntl` |
| Directories | `mkdir`, `unlink`, `chdir`, `getcwd` | `link`, `symlink`, `readlink`, `rename` |
| Pipes | `pipe`, `dup`, `dup2` | `select`, `poll`, `epoll` |
| Signals | `kill` for `SIGKILL`, `SIGTERM`, `SIGINT` | handlers, masks, `sigaction` |
| Time | `sleep`, `time` (uptime) | wall-clock time, `nanosleep` |
| Users | none | UIDs, GIDs, permissions, login |
| Memory | `sbrk` | `mmap`, `mprotect`, shared memory |
| Threads | none | pthreads |
| Networking | none | sockets |
| Terminal | canonical console | `termios`, raw mode, job control |

Programs written for Ego OS should use the `libego` wrappers rather than assuming Linux syscall numbers or semantics.

## 13. Testing

### 13.1 Unit tests

- Frame allocator: allocate/free, exhaustion, alignment.
- Kernel heap: allocate/free, coalescing, stress.
- Slot allocator: allocate/free, bounds.
- VFS: path resolution, create/unlink, directories, mount points.
- Pipes: ring buffer, blocking, EOF, `EPIPE`.
- ramfs: read/write/truncate, large files.
- Scheduler: ready queue, timeslices, blocking/waking.
- Syscall argument validation: bad pointers, overflow, kernel addresses.

### 13.2 Boot tests

The test harness starts the emulator with a kernel image and an initramfs containing a test script. It captures the console output and compares it to an expected transcript. Tests cover:

- Boot banner and `init` startup.
- Shell built-ins and external commands.
- File creation, reading, writing, and deletion.
- Pipes and redirection.
- Multiple processes and `wait`.
- Error paths: missing files, invalid fds, malformed executables, out-of-memory.
- Killing processes and reaping zombies.

### 13.3 Conformance programs

Small user programs exercise each syscall and print `PASS` or `FAIL` with a reason. These are run by the boot harness and by the host-side test runner.

### 13.4 Determinism

The emulator provides a deterministic clock option for tests. With it, timer ticks and sleep wakeups are driven by instruction count rather than wall-clock time, so transcripts are reproducible.

### 13.5 Fuzzing

The EGOEXE loader and path resolver are fuzzed with malformed inputs. The goal is to ensure that malformed images or paths return errors rather than panicking the kernel.

## 14. Future work

- Base/limit segmentation or paging for process isolation and `fork`.
- Signals with handlers and masks.
- `termios`, raw mode, and job control.
- `link`, `rename`, and symlinks.
- `mmap` and shared memory.
- A real-time clock and wall-clock time.
- Users, groups, and permission enforcement.
- Networking stack.
- SMP support.
- Dynamic linking.
- A package format and installer.
- A debugger protocol over the UART.
