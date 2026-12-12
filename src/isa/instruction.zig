//! Instruction representations for Ego ISA 0.1.

const std = @import("std");
const reg = @import("reg.zig");
const opcode = @import("opcode.zig");
const csr = @import("csr.zig");

pub const Reg = reg.Reg;
pub const AluR = opcode.AluR;
pub const AluI = opcode.AluI;
pub const LoadOp = opcode.LoadOp;
pub const StoreOp = opcode.StoreOp;
pub const BranchOp = opcode.BranchOp;
pub const SystemOp = opcode.SystemOp;
pub const ShiftOp = opcode.ShiftOp;
pub const CsrOp = opcode.CsrOp;
pub const Csr = csr.Csr;

/// Register-register ALU instruction.
pub const AluRInstr = struct { rd: Reg, rs1: Reg, rs2: Reg, op: AluR };

/// Immediate ALU instruction. `imm` is an `i16`; `encode` validates the
/// 15-bit range.
pub const AluIInstr = struct { rd: Reg, rs1: Reg, imm: i16, op: AluI };

/// Shift-immediate instruction.
pub const ShiftIInstr = struct { rd: Reg, rs1: Reg, shamt: u5, op: ShiftOp };

/// Load instruction.
pub const LoadInstr = struct { rd: Reg, rs1: Reg, imm: i16, op: LoadOp };

/// Store instruction.
pub const StoreInstr = struct { rs2: Reg, rs1: Reg, imm: i16, op: StoreOp };

/// Conditional branch instruction. `offset` is a byte offset.
pub const BranchInstr = struct { rs1: Reg, rs2: Reg, offset: i32, op: BranchOp };

/// Jump-and-link instruction. `offset` is a byte offset.
pub const JalInstr = struct { rd: Reg, offset: i32 };

/// Jump-and-link-register instruction.
pub const JalrInstr = struct { rd: Reg, rs1: Reg, imm: i16 };

/// Upper-immediate instruction shared by `lui` and `auipc`.
pub const UInstr = struct { rd: Reg, imm20: u20 };

/// Non-CSR system instruction.
pub const SystemInstr = struct { op: SystemOp };

/// CSR instruction.
pub const CsrInstr = struct { rd: Reg, rs1: Reg, csr: Csr, op: CsrOp };

/// A decoded Ego instruction.
pub const Instruction = union(enum) {
    alu_r: AluRInstr,
    alu_i: AluIInstr,
    shift_i: ShiftIInstr,
    load: LoadInstr,
    store: StoreInstr,
    branch: BranchInstr,
    jal: JalInstr,
    jalr: JalrInstr,
    lui: UInstr,
    auipc: UInstr,
    system: SystemInstr,
    csr: CsrInstr,
};

test "instruction variants can be constructed" {
    const instr: Instruction = .{ .alu_r = .{
        .rd = .r1,
        .rs1 = .r2,
        .rs2 = .r3,
        .op = .add,
    } };
    try std.testing.expectEqual(Instruction.alu_r, std.meta.activeTag(instr));
}
