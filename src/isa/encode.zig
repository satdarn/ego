//! Encode an `Instruction` into a 32-bit Ego instruction word.

const std = @import("std");
const reg = @import("reg.zig");
const opcode = @import("opcode.zig");
const instruction = @import("instruction.zig");

const Reg = reg.Reg;
const Opcode = opcode.Opcode;
const Instruction = instruction.Instruction;

/// Errors produced by `encode`.
pub const EncodeError = error{
    ImmediateOutOfRange,
    MisalignedOffset,
};

/// Encode `instr` as a little-endian-independent 32-bit instruction word.
/// Callers are responsible for storing the word in little-endian byte order.
pub fn encode(instr: Instruction) EncodeError!u32 {
    return switch (instr) {
        .alu_r => |i| encodeAluR(i),
        .alu_i => |i| encodeAluI(i),
        .shift_i => |i| encodeShiftI(i),
        .load => |i| encodeLoad(i),
        .store => |i| encodeStore(i),
        .branch => |i| encodeBranch(i),
        .jal => |i| encodeJal(i),
        .jalr => |i| encodeJalr(i),
        .lui => |i| encodeU(.lui, i),
        .auipc => |i| encodeU(.auipc, i),
        .system => |i| encodeSystem(i),
        .csr => |i| encodeCsr(i),
    };
}

fn regBits(r: Reg) u32 {
    return @backingInt(r);
}

fn opBits(op: Opcode) u32 {
    return @backingInt(op);
}

/// Validate and mask a signed 15-bit immediate.
fn imm15(imm: i16) EncodeError!u32 {
    if (imm < -16384 or imm > 16383) return error.ImmediateOutOfRange;
    return @as(u16, @bitCast(imm)) & 0x7FFF;
}

fn encodeAluR(i: instruction.AluRInstr) u32 {
    return (opBits(.alu_r) << 26) |
        (regBits(i.rd) << 22) |
        (regBits(i.rs1) << 18) |
        (regBits(i.rs2) << 14) |
        (@as(u32, @backingInt(i.op)) << 10);
}

fn encodeAluI(i: instruction.AluIInstr) EncodeError!u32 {
    const imm = try imm15(i.imm);
    return (opBits(.alu_i) << 26) |
        (regBits(i.rd) << 22) |
        (regBits(i.rs1) << 18) |
        (@as(u32, @backingInt(i.op)) << 15) |
        imm;
}

fn encodeShiftI(i: instruction.ShiftIInstr) u32 {
    const imm = @as(u32, i.shamt) | (@as(u32, @backingInt(i.op)) << 5);
    return (opBits(.alu_i) << 26) |
        (regBits(i.rd) << 22) |
        (regBits(i.rs1) << 18) |
        (@as(u32, @backingInt(opcode.AluI.shifti)) << 15) |
        imm;
}

fn encodeLoad(i: instruction.LoadInstr) EncodeError!u32 {
    const imm = try imm15(i.imm);
    return (opBits(.load) << 26) |
        (regBits(i.rd) << 22) |
        (regBits(i.rs1) << 18) |
        (@as(u32, @backingInt(i.op)) << 15) |
        imm;
}

fn encodeStore(i: instruction.StoreInstr) EncodeError!u32 {
    const imm = try imm15(i.imm);
    return (opBits(.store) << 26) |
        (regBits(i.rs2) << 22) |
        (regBits(i.rs1) << 18) |
        (@as(u32, @backingInt(i.op)) << 15) |
        imm;
}

/// Validate a branch byte offset and return its 15-bit word encoding.
fn branchOffset(offset: i32) EncodeError!u32 {
    if (@rem(offset, 4) != 0) return error.MisalignedOffset;
    if (offset < -65536 or offset > 65532) return error.ImmediateOutOfRange;
    const words = @divTrunc(offset, 4);
    return @as(u32, @bitCast(words)) & 0x7FFF;
}

/// Validate a JAL byte offset and return its 22-bit word encoding.
fn jalOffset(offset: i32) EncodeError!u32 {
    if (@rem(offset, 4) != 0) return error.MisalignedOffset;
    if (offset < -8388608 or offset > 8388604) return error.ImmediateOutOfRange;
    const words = @divTrunc(offset, 4);
    return @as(u32, @bitCast(words)) & 0x3FFFFF;
}

fn encodeBranch(i: instruction.BranchInstr) EncodeError!u32 {
    const imm = try branchOffset(i.offset);
    return (opBits(.branch) << 26) |
        (regBits(i.rs1) << 22) |
        (regBits(i.rs2) << 18) |
        (@as(u32, @backingInt(i.op)) << 15) |
        imm;
}

fn encodeJal(i: instruction.JalInstr) EncodeError!u32 {
    const imm = try jalOffset(i.offset);
    return (opBits(.jal) << 26) |
        (regBits(i.rd) << 22) |
        imm;
}

fn encodeJalr(i: instruction.JalrInstr) EncodeError!u32 {
    const imm = try imm15(i.imm);
    return (opBits(.jalr) << 26) |
        (regBits(i.rd) << 22) |
        (regBits(i.rs1) << 18) |
        imm;
}

fn encodeU(op: Opcode, i: instruction.UInstr) u32 {
    return (opBits(op) << 26) |
        (regBits(i.rd) << 22) |
        ((@as(u32, i.imm20) & 0xFFFFF) << 2);
}

fn encodeSystem(i: instruction.SystemInstr) u32 {
    return (opBits(.system) << 26) |
        (@as(u32, @backingInt(i.op)) << 15);
}

fn encodeCsr(i: instruction.CsrInstr) u32 {
    return (opBits(.system) << 26) |
        (regBits(i.rd) << 22) |
        (regBits(i.rs1) << 18) |
        (@as(u32, @backingInt(i.op)) << 15) |
        (@as(u32, @backingInt(i.csr)) & 0xFFF);
}

test "golden encodings" {
    try std.testing.expectEqual(@as(u32, 0x04887FF0), try encode(.{ .alu_i = .{
        .rd = .r2,
        .rs1 = .r2,
        .imm = -16,
        .op = .addi,
    } }));
    try std.testing.expectEqual(@as(u32, 0x0159C000), try encode(.{ .alu_r = .{
        .rd = .r5,
        .rs1 = .r6,
        .rs2 = .r7,
        .op = .add,
    } }));
    try std.testing.expectEqual(@as(u32, 0x09490008), try encode(.{ .load = .{
        .rd = .r5,
        .rs1 = .r2,
        .imm = 8,
        .op = .lw,
    } }));
    try std.testing.expectEqual(@as(u32, 0x0D490008), try encode(.{ .store = .{
        .rs2 = .r5,
        .rs1 = .r2,
        .imm = 8,
        .op = .sw,
    } }));
    try std.testing.expectEqual(@as(u32, 0x11580002), try encode(.{ .branch = .{
        .rs1 = .r5,
        .rs2 = .r6,
        .offset = 8,
        .op = .beq,
    } }));
    try std.testing.expectEqual(@as(u32, 0x14400002), try encode(.{ .jal = .{
        .rd = .r1,
        .offset = 8,
    } }));
    try std.testing.expectEqual(@as(u32, 0x1D448D14), try encode(.{ .lui = .{
        .rd = .r5,
        .imm20 = 0x12345,
    } }));
    try std.testing.expectEqual(@as(u32, 0x21448D14), try encode(.{ .auipc = .{
        .rd = .r5,
        .imm20 = 0x12345,
    } }));
    try std.testing.expectEqual(@as(u32, 0x24000000), try encode(.{ .system = .{
        .op = .ecall,
    } }));
    try std.testing.expectEqual(@as(u32, 0x255A0000), try encode(.{ .csr = .{
        .rd = .r5,
        .rs1 = .r6,
        .csr = .mstatus,
        .op = .rw,
    } }));
    try std.testing.expectEqual(@as(u32, 0x055B0003), try encode(.{ .shift_i = .{
        .rd = .r5,
        .rs1 = .r6,
        .shamt = 3,
        .op = .sll,
    } }));
    try std.testing.expectEqual(@as(u32, 0x055B0043), try encode(.{ .shift_i = .{
        .rd = .r5,
        .rs1 = .r6,
        .shamt = 3,
        .op = .sra,
    } }));
    try std.testing.expectEqual(@as(u32, 0x18480008), try encode(.{ .jalr = .{
        .rd = .r1,
        .rs1 = .r2,
        .imm = 8,
    } }));
}

test "encode rejects out-of-range immediates" {
    try std.testing.expectError(error.ImmediateOutOfRange, encode(.{ .alu_i = .{
        .rd = .r5,
        .rs1 = .r6,
        .imm = 16384,
        .op = .addi,
    } }));
    try std.testing.expectError(error.ImmediateOutOfRange, encode(.{ .load = .{
        .rd = .r5,
        .rs1 = .r6,
        .imm = -16385,
        .op = .lw,
    } }));
    try std.testing.expectError(error.ImmediateOutOfRange, encode(.{ .store = .{
        .rs2 = .r5,
        .rs1 = .r6,
        .imm = 16384,
        .op = .sw,
    } }));
    try std.testing.expectError(error.ImmediateOutOfRange, encode(.{ .jalr = .{
        .rd = .r5,
        .rs1 = .r6,
        .imm = -16385,
    } }));
}

test "encode rejects bad branch and jal offsets" {
    try std.testing.expectError(error.MisalignedOffset, encode(.{ .branch = .{
        .rs1 = .r5,
        .rs2 = .r6,
        .offset = 2,
        .op = .beq,
    } }));
    try std.testing.expectError(error.ImmediateOutOfRange, encode(.{ .branch = .{
        .rs1 = .r5,
        .rs2 = .r6,
        .offset = 65536,
        .op = .beq,
    } }));
    try std.testing.expectError(error.MisalignedOffset, encode(.{ .jal = .{
        .rd = .r1,
        .offset = 2,
    } }));
    try std.testing.expectError(error.ImmediateOutOfRange, encode(.{ .jal = .{
        .rd = .r1,
        .offset = 8388608,
    } }));
}
