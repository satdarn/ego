//! Shared round-trip, boundary, and randomized tests for the ISA module.

const std = @import("std");
const reg = @import("reg.zig");
const opcode = @import("opcode.zig");
const instruction = @import("instruction.zig");
const encode_mod = @import("encode.zig");
const decode_mod = @import("decode.zig");

const Instruction = instruction.Instruction;
const AluI = opcode.AluI;
const AluR = opcode.AluR;
const BranchOp = opcode.BranchOp;
const CsrOp = opcode.CsrOp;
const LoadOp = opcode.LoadOp;
const ShiftOp = opcode.ShiftOp;
const StoreOp = opcode.StoreOp;
const SystemOp = opcode.SystemOp;

const encode = encode_mod.encode;
const decode = decode_mod.decode;

fn expectRoundTrip(instr: Instruction) !void {
    const word = try encode(instr);
    const decoded = try decode(word);
    try std.testing.expectEqualDeep(instr, decoded);
    try std.testing.expectEqual(word, try encode(decoded));
}

test "round trip every register-register ALU operation" {
    for (std.meta.tags(AluR)) |op| {
        try expectRoundTrip(.{ .alu_r = .{
            .rd = .r1,
            .rs1 = .r2,
            .rs2 = .r3,
            .op = op,
        } });
    }
}

test "round trip every immediate ALU operation" {
    for (std.meta.tags(AluI)) |op| {
        if (op == .shifti) continue;
        try expectRoundTrip(.{ .alu_i = .{
            .rd = .r1,
            .rs1 = .r2,
            .imm = -1234,
            .op = op,
        } });
    }
}

test "round trip every shift-immediate operation" {
    for (std.meta.tags(ShiftOp)) |op| {
        try expectRoundTrip(.{ .shift_i = .{
            .rd = .r1,
            .rs1 = .r2,
            .shamt = 17,
            .op = op,
        } });
    }
}

test "round trip every load operation" {
    for (std.meta.tags(LoadOp)) |op| {
        try expectRoundTrip(.{ .load = .{
            .rd = .r1,
            .rs1 = .r2,
            .imm = -100,
            .op = op,
        } });
    }
}

test "round trip every store operation" {
    for (std.meta.tags(StoreOp)) |op| {
        try expectRoundTrip(.{ .store = .{
            .rs2 = .r1,
            .rs1 = .r2,
            .imm = 100,
            .op = op,
        } });
    }
}

test "round trip every branch operation" {
    for (std.meta.tags(BranchOp)) |op| {
        try expectRoundTrip(.{ .branch = .{
            .rs1 = .r1,
            .rs2 = .r2,
            .offset = -400,
            .op = op,
        } });
    }
}

test "round trip every system operation" {
    for (std.meta.tags(SystemOp)) |op| {
        try expectRoundTrip(.{ .system = .{ .op = op } });
    }
}

test "round trip every CSR operation" {
    for (std.meta.tags(CsrOp)) |op| {
        try expectRoundTrip(.{ .csr = .{
            .rd = .r1,
            .rs1 = .r2,
            .csr = .mstatus,
            .op = op,
        } });
    }
}

test "round trip jumps and upper immediates" {
    try expectRoundTrip(.{ .jal = .{ .rd = .r1, .offset = 12 } });
    try expectRoundTrip(.{ .jalr = .{ .rd = .r1, .rs1 = .r2, .imm = 12 } });
    try expectRoundTrip(.{ .lui = .{ .rd = .r5, .imm20 = 0xABCDE } });
    try expectRoundTrip(.{ .auipc = .{ .rd = .r5, .imm20 = 0xABCDE } });
}

test "immediate boundaries" {
    try expectRoundTrip(.{ .alu_i = .{ .rd = .r5, .rs1 = .r6, .imm = -16384, .op = .addi } });
    try expectRoundTrip(.{ .alu_i = .{ .rd = .r5, .rs1 = .r6, .imm = 16383, .op = .addi } });
    try expectRoundTrip(.{ .load = .{ .rd = .r5, .rs1 = .r6, .imm = -16384, .op = .lw } });
    try expectRoundTrip(.{ .load = .{ .rd = .r5, .rs1 = .r6, .imm = 16383, .op = .lw } });
    try expectRoundTrip(.{ .store = .{ .rs2 = .r5, .rs1 = .r6, .imm = -16384, .op = .sw } });
    try expectRoundTrip(.{ .store = .{ .rs2 = .r5, .rs1 = .r6, .imm = 16383, .op = .sw } });
    try expectRoundTrip(.{ .jalr = .{ .rd = .r5, .rs1 = .r6, .imm = -16384 } });
    try expectRoundTrip(.{ .jalr = .{ .rd = .r5, .rs1 = .r6, .imm = 16383 } });
}

test "branch offset boundaries" {
    try expectRoundTrip(.{ .branch = .{ .rs1 = .r5, .rs2 = .r6, .offset = -65536, .op = .beq } });
    try expectRoundTrip(.{ .branch = .{ .rs1 = .r5, .rs2 = .r6, .offset = 65532, .op = .beq } });
}

test "jal offset boundaries" {
    try expectRoundTrip(.{ .jal = .{ .rd = .r1, .offset = -8388608 } });
    try expectRoundTrip(.{ .jal = .{ .rd = .r1, .offset = 8388604 } });
}

test "shift amount boundaries" {
    for (std.meta.tags(ShiftOp)) |op| {
        for ([_]u5{ 0, 31 }) |shamt| {
            try expectRoundTrip(.{ .shift_i = .{
                .rd = .r5,
                .rs1 = .r6,
                .shamt = shamt,
                .op = op,
            } });
        }
    }
}

test "csr address boundaries including reserved addresses" {
    for ([_]u12{ 0x000, 0x007, 0xFFF }) |addr| {
        try expectRoundTrip(.{ .csr = .{
            .rd = .r5,
            .rs1 = .r6,
            .csr = @fromBackingInt(@intCast(addr)),
            .op = .rw,
        } });
    }
}

test "upper immediate boundaries" {
    for ([_]u20{ 0, 0xFFFFF }) |value| {
        try expectRoundTrip(.{ .lui = .{ .rd = .r5, .imm20 = value } });
        try expectRoundTrip(.{ .auipc = .{ .rd = .r5, .imm20 = value } });
    }
}

test "r0 as destination and sources" {
    try expectRoundTrip(.{ .alu_r = .{ .rd = .r0, .rs1 = .r0, .rs2 = .r0, .op = .add } });
    try expectRoundTrip(.{ .alu_i = .{ .rd = .r0, .rs1 = .r0, .imm = 1, .op = .addi } });
    try expectRoundTrip(.{ .load = .{ .rd = .r0, .rs1 = .r0, .imm = 0, .op = .lw } });
    try expectRoundTrip(.{ .store = .{ .rs2 = .r0, .rs1 = .r0, .imm = 0, .op = .sw } });
    try expectRoundTrip(.{ .csr = .{ .rd = .r0, .rs1 = .r0, .csr = .mstatus, .op = .rw } });
}

test "random words decode and re-encode exactly" {
    var prng = std.Random.DefaultPrng.init(0x0123_4567_89AB_CDEF);
    const rand = prng.random();

    var i: usize = 0;
    while (i < 100_000) : (i += 1) {
        const word = rand.int(u32);
        if (decode(word)) |instr| {
            try std.testing.expectEqual(word, try encode(instr));
        } else |_| {}
    }
}
