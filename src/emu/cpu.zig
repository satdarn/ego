//! Architectural state for the Ego CPU.

const std = @import("std");
const isa = @import("ego_isa");

/// Privilege levels defined by the ISA.
pub const Privilege = enum(u1) {
    kernel = 0,
    user = 1,
};

/// Reset value of `mstatus`: `IE = 0`, `PRIV = 0`, `PIE = 1`, `PPRIV = 0`.
pub const reset_mstatus: u32 = 0x0000_0004;

/// General-purpose registers, program counter, and control/status registers.
pub const Cpu = struct {
    regs: [16]u32 = @splat(0),
    pc: u32 = 0,

    mstatus: u32 = reset_mstatus,
    mepc: u32 = 0,
    mcause: u32 = 0,
    mtvec: u32 = 0,
    mie: u32 = 0,
    mip: u32 = 0,
    mtval: u32 = 0,
    mscratch: u32 = 0,

    pub fn reset(self: *Cpu, stack_pointer: u32) void {
        self.* = .{};
        self.regs[2] = stack_pointer;
    }

    pub fn privilege(self: Cpu) Privilege {
        return if ((self.mstatus & 0x2) != 0) .user else .kernel;
    }

    pub fn interruptEnabled(self: Cpu) bool {
        return (self.mstatus & 0x1) != 0;
    }

    pub fn readCsr(self: Cpu, csr: isa.Csr) u32 {
        return switch (csr) {
            .mstatus => self.mstatus & 0xF,
            .mepc => self.mepc,
            .mcause => self.mcause,
            .mtvec => self.mtvec,
            .mie => self.mie & 0xF,
            .mip => self.mip & 0xF,
            .mtval => self.mtval,
            .mscratch => self.mscratch,
            else => 0,
        };
    }

    pub fn writeCsr(self: *Cpu, csr: isa.Csr, value: u32) void {
        switch (csr) {
            .mstatus => self.mstatus = value & 0xF,
            .mepc => self.mepc = value,
            .mcause => self.mcause = value,
            .mtvec => self.mtvec = value,
            .mie => self.mie = value & 0xF,
            .mip => self.mip = value & 0xF,
            .mtval => self.mtval = value,
            .mscratch => self.mscratch = value,
            else => {},
        }
    }
};

test "reset state" {
    var cpu = Cpu{};
    cpu.reset(0x0400_0000);
    try std.testing.expectEqual(@as(u32, 0x0400_0000), cpu.regs[2]);
    try std.testing.expectEqual(@as(u32, 0), cpu.pc);
    try std.testing.expectEqual(reset_mstatus, cpu.mstatus);
    try std.testing.expectEqual(Privilege.kernel, cpu.privilege());
    try std.testing.expect(!cpu.interruptEnabled());
}

test "reserved csr reads zero and writes are ignored" {
    var cpu = Cpu{};
    const reserved: isa.Csr = @fromBackingInt(@as(u12, 0xFFF));
    cpu.writeCsr(reserved, 0xDEAD_BEEF);
    try std.testing.expectEqual(@as(u32, 0), cpu.readCsr(reserved));
}
