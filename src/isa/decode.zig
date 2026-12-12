//! Decode a 32-bit Ego instruction word into an `Instruction`.

const std = @import("std");
const reg = @import("reg.zig");
const opcode = @import("opcode.zig");
const csr = @import("csr.zig");
const instruction = @import("instruction.zig");

const Reg = reg.Reg;
const Opcode = opcode.Opcode;
const Instruction = instruction.Instruction;

/// Errors produced by `decode` on invalid instruction words.
pub const DecodeError = error{
    InvalidOpcode,
    InvalidFunct,
    ReservedField,
    InvalidShiftImmediate,
};

/// Decode a 32-bit instruction word. Never panics on arbitrary input.
pub fn decode(word: u32) DecodeError!Instruction {
    const op_bits: u6 = @intCast(word >> 26);
    const op = Opcode.fromBits(op_bits) orelse return error.InvalidOpcode;
    return switch (op) {
        .alu_r => decodeAluR(word),
        .alu_i => decodeAluI(word),
        .load => decodeLoad(word),
        .store => decodeStore(word),
        .branch => decodeBranch(word),
        .jal => decodeJal(word),
        .jalr => decodeJalr(word),
        .lui => decodeU(word, true),
        .auipc => decodeU(word, false),
        .system => decodeSystem(word),
    };
}

fn regFromBits(bits: u32) Reg {
    return @fromBackingInt(@as(u4, @intCast(bits & 0xF)));
}

/// Sign-extend a 15-bit value to `i32`.
fn sext15(value: u32) i32 {
    const v = value & 0x7FFF;
    return @as(i32, @bitCast(v << 17)) >> 17;
}

/// Sign-extend a 22-bit value to `i32`.
fn sext22(value: u32) i32 {
    const v = value & 0x3FFFFF;
    return @as(i32, @bitCast(v << 10)) >> 10;
}

fn decodeAluR(word: u32) DecodeError!Instruction {
    if ((word & 0x1F) != 0) return error.ReservedField;
    if (((word >> 5) & 0x1F) != 0) return error.ReservedField;

    const funct: u4 = @intCast((word >> 10) & 0xF);
    if (funct == 0xF) return error.InvalidFunct;

    return .{ .alu_r = .{
        .rd = regFromBits(word >> 22),
        .rs1 = regFromBits(word >> 18),
        .rs2 = regFromBits(word >> 14),
        .op = @fromBackingInt(@intCast(funct)),
    } };
}

fn decodeAluI(word: u32) DecodeError!Instruction {
    const funct3: u3 = @intCast((word >> 15) & 0x7);
    const rd = regFromBits(word >> 22);
    const rs1 = regFromBits(word >> 18);
    const imm = word & 0x7FFF;

    switch (funct3) {
        6 => {
            if ((imm & 0x7F80) != 0) return error.InvalidShiftImmediate;
            const shift_type: u2 = @intCast((imm >> 5) & 0x3);
            if (shift_type == 3) return error.InvalidShiftImmediate;
            return .{ .shift_i = .{
                .rd = rd,
                .rs1 = rs1,
                .shamt = @intCast(imm & 0x1F),
                .op = @fromBackingInt(@intCast(shift_type)),
            } };
        },
        7 => return error.InvalidFunct,
        else => return .{ .alu_i = .{
            .rd = rd,
            .rs1 = rs1,
            .imm = @intCast(sext15(imm)),
            .op = @fromBackingInt(@intCast(funct3)),
        } },
    }
}

fn decodeLoad(word: u32) DecodeError!Instruction {
    const funct3: u3 = @intCast((word >> 15) & 0x7);
    if (funct3 > 4) return error.InvalidFunct;
    return .{ .load = .{
        .rd = regFromBits(word >> 22),
        .rs1 = regFromBits(word >> 18),
        .imm = @intCast(sext15(word & 0x7FFF)),
        .op = @fromBackingInt(@intCast(funct3)),
    } };
}

fn decodeStore(word: u32) DecodeError!Instruction {
    const funct3: u3 = @intCast((word >> 15) & 0x7);
    if (funct3 > 2) return error.InvalidFunct;
    return .{ .store = .{
        .rs2 = regFromBits(word >> 22),
        .rs1 = regFromBits(word >> 18),
        .imm = @intCast(sext15(word & 0x7FFF)),
        .op = @fromBackingInt(@intCast(funct3)),
    } };
}

fn decodeBranch(word: u32) DecodeError!Instruction {
    const funct3: u3 = @intCast((word >> 15) & 0x7);
    if (funct3 > 5) return error.InvalidFunct;
    return .{ .branch = .{
        .rs1 = regFromBits(word >> 22),
        .rs2 = regFromBits(word >> 18),
        .offset = sext15(word & 0x7FFF) * 4,
        .op = @fromBackingInt(@intCast(funct3)),
    } };
}

fn decodeJal(word: u32) Instruction {
    return .{ .jal = .{
        .rd = regFromBits(word >> 22),
        .offset = sext22(word & 0x3FFFFF) * 4,
    } };
}

fn decodeJalr(word: u32) DecodeError!Instruction {
    if (((word >> 15) & 0x7) != 0) return error.ReservedField;
    return .{ .jalr = .{
        .rd = regFromBits(word >> 22),
        .rs1 = regFromBits(word >> 18),
        .imm = @intCast(sext15(word & 0x7FFF)),
    } };
}

fn decodeU(word: u32, is_lui: bool) DecodeError!Instruction {
    if ((word & 0x3) != 0) return error.ReservedField;
    const instr = instruction.UInstr{
        .rd = regFromBits(word >> 22),
        .imm20 = @intCast((word >> 2) & 0xFFFFF),
    };
    return if (is_lui) .{ .lui = instr } else .{ .auipc = instr };
}

fn decodeSystem(word: u32) DecodeError!Instruction {
    const funct3: u3 = @intCast((word >> 15) & 0x7);
    return switch (funct3) {
        0, 1, 2, 3 => {
            if ((word & 0x7FFF) != 0) return error.ReservedField;
            if (((word >> 18) & 0xFF) != 0) return error.ReservedField;
            return .{ .system = .{ .op = @fromBackingInt(@intCast(funct3)) } };
        },
        4, 5, 6 => {
            const imm = word & 0x7FFF;
            if ((imm & 0x7000) != 0) return error.ReservedField;
            return .{ .csr = .{
                .rd = regFromBits(word >> 22),
                .rs1 = regFromBits(word >> 18),
                .csr = @fromBackingInt(@as(u12, @intCast(imm & 0xFFF))),
                .op = @fromBackingInt(@intCast(funct3)),
            } };
        },
        else => return error.InvalidFunct,
    };
}

test "golden decodings" {
    try std.testing.expectEqualDeep(Instruction{ .alu_i = .{
        .rd = .r2,
        .rs1 = .r2,
        .imm = -16,
        .op = .addi,
    } }, try decode(0x04887FF0));
    try std.testing.expectEqualDeep(Instruction{ .alu_r = .{
        .rd = .r5,
        .rs1 = .r6,
        .rs2 = .r7,
        .op = .add,
    } }, try decode(0x0159C000));
    try std.testing.expectEqualDeep(Instruction{ .load = .{
        .rd = .r5,
        .rs1 = .r2,
        .imm = 8,
        .op = .lw,
    } }, try decode(0x09490008));
    try std.testing.expectEqualDeep(Instruction{ .store = .{
        .rs2 = .r5,
        .rs1 = .r2,
        .imm = 8,
        .op = .sw,
    } }, try decode(0x0D490008));
    try std.testing.expectEqualDeep(Instruction{ .branch = .{
        .rs1 = .r5,
        .rs2 = .r6,
        .offset = 8,
        .op = .beq,
    } }, try decode(0x11580002));
    try std.testing.expectEqualDeep(Instruction{ .jal = .{
        .rd = .r1,
        .offset = 8,
    } }, try decode(0x14400002));
    try std.testing.expectEqualDeep(Instruction{ .lui = .{
        .rd = .r5,
        .imm20 = 0x12345,
    } }, try decode(0x1D448D14));
    try std.testing.expectEqualDeep(Instruction{ .auipc = .{
        .rd = .r5,
        .imm20 = 0x12345,
    } }, try decode(0x21448D14));
    try std.testing.expectEqualDeep(Instruction{ .system = .{
        .op = .ecall,
    } }, try decode(0x24000000));
    try std.testing.expectEqualDeep(Instruction{ .csr = .{
        .rd = .r5,
        .rs1 = .r6,
        .csr = .mstatus,
        .op = .rw,
    } }, try decode(0x255A0000));
    try std.testing.expectEqualDeep(Instruction{ .shift_i = .{
        .rd = .r5,
        .rs1 = .r6,
        .shamt = 3,
        .op = .sll,
    } }, try decode(0x055B0003));
    try std.testing.expectEqualDeep(Instruction{ .shift_i = .{
        .rd = .r5,
        .rs1 = .r6,
        .shamt = 3,
        .op = .sra,
    } }, try decode(0x055B0043));
    try std.testing.expectEqualDeep(Instruction{ .jalr = .{
        .rd = .r1,
        .rs1 = .r2,
        .imm = 8,
    } }, try decode(0x18480008));
}

test "decode rejects reserved opcodes" {
    try std.testing.expectError(error.InvalidOpcode, decode(0x0A << 26));
    try std.testing.expectError(error.InvalidOpcode, decode(0x3F << 26));
}

test "decode rejects invalid funct values" {
    try std.testing.expectError(error.InvalidFunct, decode((0x00 << 26) | (0xF << 10)));
    try std.testing.expectError(error.InvalidFunct, decode((0x01 << 26) | (7 << 15)));
    try std.testing.expectError(error.InvalidFunct, decode((0x02 << 26) | (5 << 15)));
    try std.testing.expectError(error.InvalidFunct, decode((0x03 << 26) | (3 << 15)));
    try std.testing.expectError(error.InvalidFunct, decode((0x04 << 26) | (6 << 15)));
    try std.testing.expectError(error.InvalidFunct, decode((0x09 << 26) | (7 << 15)));
}

test "decode rejects reserved fields" {
    try std.testing.expectError(error.ReservedField, decode((0x00 << 26) | 1));
    try std.testing.expectError(error.ReservedField, decode((0x00 << 26) | (1 << 5)));
    try std.testing.expectError(error.ReservedField, decode((0x07 << 26) | 1));
    try std.testing.expectError(error.ReservedField, decode((0x08 << 26) | 2));
    try std.testing.expectError(error.ReservedField, decode((0x06 << 26) | (1 << 15)));
    try std.testing.expectError(error.ReservedField, decode((0x09 << 26) | 1));
    try std.testing.expectError(error.ReservedField, decode((0x09 << 26) | (1 << 22)));
}

test "decode rejects invalid shift immediates" {
    try std.testing.expectError(error.InvalidShiftImmediate, decode((0x01 << 26) | (6 << 15) | (1 << 7)));
    try std.testing.expectError(error.InvalidShiftImmediate, decode((0x01 << 26) | (6 << 15) | (3 << 5)));
}

test "decode rejects invalid csr high bits" {
    try std.testing.expectError(error.ReservedField, decode((0x09 << 26) | (4 << 15) | (1 << 12)));
}
