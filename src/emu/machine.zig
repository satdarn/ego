//! The Ego machine: CPU, bus, instruction execution, traps, and run loop.

const std = @import("std");
const isa = @import("ego_isa");
const cpu_mod = @import("cpu.zig");
const bus_mod = @import("bus.zig");
const image_mod = @import("image.zig");

pub const Cpu = cpu_mod.Cpu;
pub const Bus = bus_mod.Bus;
pub const Privilege = cpu_mod.Privilege;

/// Errors returned by the run loop.
pub const RunError = error{StepLimit};

/// Machine construction options.
pub const Options = struct {
    /// Size of RAM in bytes. The default matches the ISA specification.
    ram_size: usize = isa.memory.ram_size,
    /// Optional block-device backing store. It is borrowed, not owned.
    disk: []u8 = &.{},
};

/// A complete Ego machine.
pub const Machine = struct {
    cpu: Cpu = .{},
    bus: Bus,
    stopped: bool = false,
    exit_code: u8 = 0,

    pub fn init(allocator: std.mem.Allocator, options: Options) !Machine {
        var bus = try Bus.init(allocator, options.ram_size);
        bus.block.backing = options.disk;
        var machine = Machine{ .bus = bus };
        machine.reset();
        return machine;
    }

    pub fn deinit(self: *Machine) void {
        self.bus.deinit();
    }

    /// Reset the CPU and devices to the architectural reset state.
    pub fn reset(self: *Machine) void {
        self.cpu.reset(self.bus.ramTop());
        self.bus.resetDevices();
        self.stopped = false;
        self.exit_code = 0;
    }

    /// Copy a flat boot image into RAM at `base`.
    pub fn loadImage(self: *Machine, base: u32, bytes: []const u8) !void {
        const end = @as(u64, base) + bytes.len;
        if (end > self.bus.ram.len) return error.ImageTooLarge;
        const start: usize = @intCast(base);
        @memcpy(self.bus.ram[start..][0..bytes.len], bytes);
    }

    /// Validate and load an EGOEXE image at base zero. Returns the entry point.
    pub fn loadExecutable(self: *Machine, bytes: []const u8) !u32 {
        const header = try image_mod.parse(bytes);
        const layout = try image_mod.layout(header);
        if (layout.image_end > self.bus.ram.len) return error.ImageTooLarge;
        if (@as(u64, layout.image_end) + header.stack_size > self.bus.ram.len) {
            return error.ImageTooLarge;
        }
        if (header.entry >= header.text_size) return error.InvalidEntry;

        const text = bytes[header.text_offset..][0..header.text_size];
        const data = bytes[header.data_offset..][0..header.data_size];
        @memcpy(self.bus.ram[0..text.len], text);
        const data_start: usize = layout.data_start;
        @memcpy(self.bus.ram[data_start..][0..data.len], data);
        const bss_start: usize = layout.bss_start;
        const bss_end: usize = layout.image_end;
        @memset(self.bus.ram[bss_start..bss_end], 0);

        self.stopped = false;
        self.exit_code = 0;
        self.cpu.pc = header.entry;

        if ((header.flags & image_mod.flag_kernel) != 0) {
            self.cpu.regs[2] = self.bus.ramTop();
            self.cpu.mstatus = 0;
        } else {
            const stack_top = self.bus.ramTop() & ~@as(u32, 15);
            const sp = stack_top - 16;
            self.cpu.regs[2] = sp;
            self.cpu.mstatus = 0x3;
            const sp_index: usize = @intCast(sp);
            std.mem.writeInt(u32, self.bus.ram[sp_index..][0..4], 0, .little);
            std.mem.writeInt(u32, self.bus.ram[sp_index + 4 ..][0..4], 0, .little);
            std.mem.writeInt(u32, self.bus.ram[sp_index + 8 ..][0..4], 0, .little);
        }

        return header.entry;
    }

    /// Run until halt, poweroff, or the optional step limit.
    pub fn run(self: *Machine, max_steps: ?u64) RunError!void {
        var steps: u64 = 0;
        while (!self.stopped) {
            if (max_steps) |limit| {
                if (steps >= limit) return error.StepLimit;
            }
            self.step();
            steps += 1;
        }
    }

    /// Execute one instruction or take one pending interrupt.
    pub fn step(self: *Machine) void {
        if (self.stopped) return;

        self.tickDevices();
        if (self.pendingInterrupt()) |cause| {
            self.cpu.mip &= ~(@as(u32, 1) << @backingInt(cause));
            self.bus.ackInterrupt(cause);
            self.takeTrap(cause, 0, self.cpu.pc);
            return;
        }

        const instr_pc = self.cpu.pc;
        if ((instr_pc & 3) != 0) {
            self.takeTrap(.instruction_misaligned, instr_pc, instr_pc);
            return;
        }

        const word = self.bus.fetch(instr_pc) catch {
            self.takeTrap(.access_fault, instr_pc, instr_pc);
            return;
        };

        const instr = isa.decode(word) catch {
            self.takeTrap(.illegal_instruction, word, instr_pc);
            return;
        };

        self.cpu.pc = instr_pc +% 4;
        self.execute(instr, instr_pc);

        if (self.bus.poweroff_requested) {
            self.stopped = true;
            self.exit_code = 0;
        }
    }

    fn tickDevices(self: *Machine) void {
        self.bus.tick();
        self.cpu.mip = (self.cpu.mip & ~@as(u32, 0b111)) | self.bus.devicePending();
    }

    fn pendingInterrupt(self: *Machine) ?isa.Cause {
        if (!self.cpu.interruptEnabled()) return null;
        const pending = self.cpu.mip & self.cpu.mie & 0xF;
        if (pending == 0) return null;
        const index: u5 = @intCast(@ctz(pending));
        return @fromBackingInt(index);
    }

    fn trapVector(self: *Machine, cause: isa.Cause) u32 {
        const base = self.cpu.mtvec & ~@as(u32, 3);
        const mode = self.cpu.mtvec & 3;
        return switch (mode) {
            0 => base,
            1 => base +% (@as(u32, @backingInt(cause)) *% 4),
            else => base,
        };
    }

    fn takeTrap(self: *Machine, cause: isa.Cause, tval: u32, trap_pc: u32) void {
        const status = self.cpu.mstatus;
        const ie = status & 1;
        const priv = (status >> 1) & 1;
        self.cpu.mstatus = (status & ~@as(u32, 0xF)) | (ie << 2) | (priv << 3);
        self.cpu.mepc = trap_pc;
        self.cpu.mcause = @as(u32, @backingInt(cause));
        self.cpu.mtval = tval;
        self.cpu.pc = self.trapVector(cause);
    }

    fn readReg(self: *Machine, reg: isa.Reg) u32 {
        if (reg == .r0) return 0;
        return self.cpu.regs[@as(usize, @backingInt(reg))];
    }

    fn writeReg(self: *Machine, reg: isa.Reg, value: u32) void {
        if (reg == .r0) return;
        self.cpu.regs[@as(usize, @backingInt(reg))] = value;
    }

    fn execute(self: *Machine, instr: isa.Instruction, instr_pc: u32) void {
        switch (instr) {
            .alu_r => |i| self.execAluR(i, instr_pc),
            .alu_i => |i| self.execAluI(i),
            .shift_i => |i| self.execShiftI(i),
            .load => |i| self.execLoad(i, instr_pc),
            .store => |i| self.execStore(i, instr_pc),
            .branch => |i| self.execBranch(i, instr_pc),
            .jal => |i| self.execJal(i, instr_pc),
            .jalr => |i| self.execJalr(i, instr_pc),
            .lui => |i| self.writeReg(i.rd, @as(u32, i.imm20) << 12),
            .auipc => |i| self.writeReg(i.rd, instr_pc +% (@as(u32, i.imm20) << 12)),
            .system => |i| self.execSystem(i, instr_pc),
            .csr => |i| self.execCsr(i, instr_pc),
        }
    }

    fn execAluR(self: *Machine, i: isa.instruction.AluRInstr, instr_pc: u32) void {
        const a = self.readReg(i.rs1);
        const b = self.readReg(i.rs2);
        const result: u32 = switch (i.op) {
            .add => a +% b,
            .sub => a -% b,
            .and_ => a & b,
            .or_ => a | b,
            .xor_ => a ^ b,
            .slt => if (@as(i32, @bitCast(a)) < @as(i32, @bitCast(b))) 1 else 0,
            .sltu => if (a < b) 1 else 0,
            .mul => a *% b,
            .div => blk: {
                if (b == 0) {
                    self.takeTrap(.arithmetic, 0, instr_pc);
                    return;
                }
                break :blk divSigned(a, b);
            },
            .divu => blk: {
                if (b == 0) {
                    self.takeTrap(.arithmetic, 0, instr_pc);
                    return;
                }
                break :blk a / b;
            },
            .rem => blk: {
                if (b == 0) {
                    self.takeTrap(.arithmetic, 0, instr_pc);
                    return;
                }
                break :blk remSigned(a, b);
            },
            .remu => blk: {
                if (b == 0) {
                    self.takeTrap(.arithmetic, 0, instr_pc);
                    return;
                }
                break :blk a % b;
            },
            .sll => a << @as(u5, @intCast(b & 31)),
            .srl => a >> @as(u5, @intCast(b & 31)),
            .sra => @bitCast(@as(i32, @bitCast(a)) >> @as(u5, @intCast(b & 31))),
        };
        self.writeReg(i.rd, result);
    }

    fn execAluI(self: *Machine, i: isa.instruction.AluIInstr) void {
        const a = self.readReg(i.rs1);
        const imm: i32 = i.imm;
        const imm_bits: u32 = @bitCast(imm);
        const result: u32 = switch (i.op) {
            .addi => a +% imm_bits,
            .andi => a & imm_bits,
            .ori => a | imm_bits,
            .xori => a ^ imm_bits,
            .slti => if (@as(i32, @bitCast(a)) < imm) 1 else 0,
            .sltiu => if (a < imm_bits) 1 else 0,
            .shifti => 0,
        };
        self.writeReg(i.rd, result);
    }

    fn execShiftI(self: *Machine, i: isa.instruction.ShiftIInstr) void {
        const a = self.readReg(i.rs1);
        const result: u32 = switch (i.op) {
            .sll => a << i.shamt,
            .srl => a >> i.shamt,
            .sra => @bitCast(@as(i32, @bitCast(a)) >> i.shamt),
        };
        self.writeReg(i.rd, result);
    }

    fn execLoad(self: *Machine, i: isa.instruction.LoadInstr, instr_pc: u32) void {
        const addr = self.readReg(i.rs1) +% @as(u32, @bitCast(@as(i32, i.imm)));
        const width: u8 = switch (i.op) {
            .lb, .lbu => 1,
            .lh, .lhu => 2,
            .lw => 4,
        };
        if ((width == 2 and (addr & 1) != 0) or (width == 4 and (addr & 3) != 0)) {
            self.takeTrap(.load_misaligned, addr, instr_pc);
            return;
        }
        const raw = self.bus.read(addr, width) catch {
            self.takeTrap(.access_fault, addr, instr_pc);
            return;
        };
        const value: u32 = switch (i.op) {
            .lb => signExtend8(raw),
            .lbu => raw & 0xFF,
            .lh => signExtend16(raw),
            .lhu => raw & 0xFFFF,
            .lw => raw,
        };
        self.writeReg(i.rd, value);
    }

    fn execStore(self: *Machine, i: isa.instruction.StoreInstr, instr_pc: u32) void {
        const addr = self.readReg(i.rs1) +% @as(u32, @bitCast(@as(i32, i.imm)));
        const width: u8 = switch (i.op) {
            .sb => 1,
            .sh => 2,
            .sw => 4,
        };
        if ((width == 2 and (addr & 1) != 0) or (width == 4 and (addr & 3) != 0)) {
            self.takeTrap(.store_misaligned, addr, instr_pc);
            return;
        }
        self.bus.write(addr, width, self.readReg(i.rs2)) catch {
            self.takeTrap(.access_fault, addr, instr_pc);
            return;
        };
    }

    fn execBranch(self: *Machine, i: isa.instruction.BranchInstr, instr_pc: u32) void {
        const a = self.readReg(i.rs1);
        const b = self.readReg(i.rs2);
        const taken = switch (i.op) {
            .beq => a == b,
            .bne => a != b,
            .blt => @as(i32, @bitCast(a)) < @as(i32, @bitCast(b)),
            .bge => @as(i32, @bitCast(a)) >= @as(i32, @bitCast(b)),
            .bltu => a < b,
            .bgeu => a >= b,
        };
        if (taken) {
            self.cpu.pc = instr_pc +% @as(u32, @bitCast(i.offset));
        }
    }

    fn execJal(self: *Machine, i: isa.instruction.JalInstr, instr_pc: u32) void {
        self.writeReg(i.rd, instr_pc +% 4);
        self.cpu.pc = instr_pc +% @as(u32, @bitCast(i.offset));
    }

    fn execJalr(self: *Machine, i: isa.instruction.JalrInstr, instr_pc: u32) void {
        const base = self.readReg(i.rs1);
        const target = (base +% @as(u32, @bitCast(@as(i32, i.imm)))) & ~@as(u32, 3);
        self.writeReg(i.rd, instr_pc +% 4);
        self.cpu.pc = target;
    }

    fn execSystem(self: *Machine, i: isa.instruction.SystemInstr, instr_pc: u32) void {
        switch (i.op) {
            .ecall => {
                const cause: isa.Cause = if (self.cpu.privilege() == .user)
                    .ecall_user
                else
                    .ecall_kernel;
                self.takeTrap(cause, 0, instr_pc);
            },
            .ebreak => self.takeTrap(.breakpoint, 0, instr_pc),
            .eret => {
                if (self.cpu.privilege() == .user) {
                    self.takeTrap(.access_fault, 0, instr_pc);
                    return;
                }
                const status = self.cpu.mstatus;
                const pie = (status >> 2) & 1;
                const ppriv = (status >> 3) & 1;
                self.cpu.mstatus = (status & ~@as(u32, 0xF)) |
                    pie |
                    (ppriv << 1) |
                    (1 << 2);
                self.cpu.pc = self.cpu.mepc;
            },
            .halt => {
                if (self.cpu.privilege() == .user) {
                    self.takeTrap(.access_fault, 0, instr_pc);
                    return;
                }
                self.stopped = true;
                self.exit_code = @truncate(self.readReg(.r5));
            },
        }
    }

    fn execCsr(self: *Machine, i: isa.instruction.CsrInstr, instr_pc: u32) void {
        if (self.cpu.privilege() == .user) {
            self.takeTrap(.access_fault, 0, instr_pc);
            return;
        }
        const old = self.cpu.readCsr(i.csr);
        const source = self.readReg(i.rs1);
        const new_value = switch (i.op) {
            .rw => source,
            .rs => old | source,
            .rc => old & ~source,
        };
        if (i.rs1 != .r0) self.cpu.writeCsr(i.csr, new_value);
        self.writeReg(i.rd, old);
    }
};

fn divSigned(a: u32, b: u32) u32 {
    const sa: i32 = @bitCast(a);
    const sb: i32 = @bitCast(b);
    if (sa == std.math.minInt(i32) and sb == -1) return a;
    return @bitCast(@divTrunc(sa, sb));
}

fn remSigned(a: u32, b: u32) u32 {
    const sa: i32 = @bitCast(a);
    const sb: i32 = @bitCast(b);
    if (sa == std.math.minInt(i32) and sb == -1) return 0;
    return @bitCast(@rem(sa, sb));
}

fn signExtend8(value: u32) u32 {
    const byte: u8 = @truncate(value);
    return @bitCast(@as(i32, @as(i8, @bitCast(byte))));
}

fn signExtend16(value: u32) u32 {
    const half: u16 = @truncate(value);
    return @bitCast(@as(i32, @as(i16, @bitCast(half))));
}
