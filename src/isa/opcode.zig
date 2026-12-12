//! Major opcodes and `funct` selectors for Ego ISA 0.1.

const std = @import("std");

/// The major opcode in bits `[31:26]` of every instruction word.
pub const Opcode = enum(u6) {
    alu_r = 0x00,
    alu_i = 0x01,
    load = 0x02,
    store = 0x03,
    branch = 0x04,
    jal = 0x05,
    jalr = 0x06,
    lui = 0x07,
    auipc = 0x08,
    system = 0x09,

    /// Convert a 6-bit opcode field to an `Opcode`, or `null` if reserved.
    pub fn fromBits(bits: u6) ?Opcode {
        return switch (bits) {
            0x00 => .alu_r,
            0x01 => .alu_i,
            0x02 => .load,
            0x03 => .store,
            0x04 => .branch,
            0x05 => .jal,
            0x06 => .jalr,
            0x07 => .lui,
            0x08 => .auipc,
            0x09 => .system,
            else => null,
        };
    }
};

/// Register-register ALU operations, selected by the 4-bit `funct` field.
pub const AluR = enum(u4) {
    add = 0,
    sub,
    and_,
    or_,
    xor_,
    slt,
    sltu,
    mul,
    div,
    divu,
    rem,
    remu,
    sll,
    srl,
    sra,
};

/// Immediate ALU operations, selected by `funct3`. `shifti` has its own
/// instruction variant.
pub const AluI = enum(u3) {
    addi = 0,
    andi,
    ori,
    xori,
    slti,
    sltiu,
    shifti,
};

/// Load widths and sign-extension modes, selected by `funct3`.
pub const LoadOp = enum(u3) { lb = 0, lh, lw, lbu, lhu };

/// Store widths, selected by `funct3`.
pub const StoreOp = enum(u3) { sb = 0, sh, sw };

/// Branch conditions, selected by `funct3`.
pub const BranchOp = enum(u3) { beq = 0, bne, blt, bge, bltu, bgeu };

/// Non-CSR system operations, selected by `funct3`.
pub const SystemOp = enum(u3) { ecall = 0, ebreak, eret, halt };

/// Shift-immediate operations, encoded in `imm15[6:5]`.
pub const ShiftOp = enum(u2) { sll = 0, srl, sra };

/// CSR operations, selected by `funct3`.
pub const CsrOp = enum(u3) { rw = 4, rs = 5, rc = 6 };

test "fromBits accepts defined opcodes" {
    try std.testing.expectEqual(Opcode.alu_r, Opcode.fromBits(0x00).?);
    try std.testing.expectEqual(Opcode.system, Opcode.fromBits(0x09).?);
}

test "fromBits rejects reserved opcodes" {
    try std.testing.expect(Opcode.fromBits(0x0A) == null);
    try std.testing.expect(Opcode.fromBits(0x3F) == null);
}
