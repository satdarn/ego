//! Cross-module tests for the assembler, EGOEXE writer, disassembler, and
//! emulator integration.

const std = @import("std");
const isa = @import("ego_isa");
const emu = @import("ego_emu");
const assembler = @import("assembler.zig");
const egoxe = @import("egoxe.zig");
const disasm = @import("disasm.zig");

fn assemble(allocator: std.mem.Allocator, source: []const u8) !assembler.Assembly {
    return assembler.assemble(allocator, source, .{});
}

fn wordAt(assembly: *const assembler.Assembly, index: usize) u32 {
    return std.mem.readInt(u32, assembly.text[index * 4 ..][0..4], .little);
}

fn findSymbol(assembly: *const assembler.Assembly, name: []const u8) ?assembler.Symbol {
    for (assembly.symbols) |sym| {
        if (std.mem.eql(u8, sym.name, name)) return sym;
    }
    return null;
}

test "assembles basic instruction categories" {
    const allocator = std.testing.allocator;
    const source =
        \\_start:
        \\  add a0, a1, a2
        \\  addi a0, a0, -1
        \\  slli a1, a2, 3
        \\  lw a3, 4(sp)
        \\  sw a4, -8(sp)
        \\  beq a0, a1, done
        \\  jal ra, done
        \\  lui a5, 0x12345
        \\  auipc a5, 0x12345
        \\  ecall
        \\  ebreak
        \\  eret
        \\  halt
        \\done:
        \\  ret
    ;
    var assembly = try assemble(allocator, source);
    defer assembly.deinit();

    try std.testing.expectEqual(@as(u32, 14 * 4), @as(u32, @intCast(assembly.text.len)));
    try std.testing.expectEqual(@as(u32, 0), assembly.entry);

    try std.testing.expectEqual(isa.Instruction{ .alu_r = .{
        .rd = .r5,
        .rs1 = .r6,
        .rs2 = .r7,
        .op = .add,
    } }, isa.decode(wordAt(&assembly, 0)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .alu_i = .{
        .rd = .r5,
        .rs1 = .r5,
        .imm = -1,
        .op = .addi,
    } }, isa.decode(wordAt(&assembly, 1)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .shift_i = .{
        .rd = .r6,
        .rs1 = .r7,
        .shamt = 3,
        .op = .sll,
    } }, isa.decode(wordAt(&assembly, 2)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .load = .{
        .rd = .r8,
        .rs1 = .r2,
        .imm = 4,
        .op = .lw,
    } }, isa.decode(wordAt(&assembly, 3)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .store = .{
        .rs2 = .r9,
        .rs1 = .r2,
        .imm = -8,
        .op = .sw,
    } }, isa.decode(wordAt(&assembly, 4)) catch unreachable);

    const branch = switch (isa.decode(wordAt(&assembly, 5)) catch unreachable) {
        .branch => |i| i,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(i32, 32), branch.offset);
    try std.testing.expectEqual(isa.opcode.BranchOp.beq, branch.op);

    const jal = switch (isa.decode(wordAt(&assembly, 6)) catch unreachable) {
        .jal => |i| i,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(i32, 28), jal.offset);
    try std.testing.expectEqual(isa.Reg.r1, jal.rd);

    try std.testing.expectEqual(isa.Instruction{ .lui = .{
        .rd = .r10,
        .imm20 = 0x12345,
    } }, isa.decode(wordAt(&assembly, 7)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .auipc = .{
        .rd = .r10,
        .imm20 = 0x12345,
    } }, isa.decode(wordAt(&assembly, 8)) catch unreachable);

    try std.testing.expectEqual(isa.opcode.SystemOp.ecall, switch (isa.decode(wordAt(&assembly, 9)) catch unreachable) {
        .system => |i| i.op,
        else => return error.TestUnexpectedResult,
    });
    try std.testing.expectEqual(isa.opcode.SystemOp.ebreak, switch (isa.decode(wordAt(&assembly, 10)) catch unreachable) {
        .system => |i| i.op,
        else => return error.TestUnexpectedResult,
    });
    try std.testing.expectEqual(isa.opcode.SystemOp.eret, switch (isa.decode(wordAt(&assembly, 11)) catch unreachable) {
        .system => |i| i.op,
        else => return error.TestUnexpectedResult,
    });
    try std.testing.expectEqual(isa.opcode.SystemOp.halt, switch (isa.decode(wordAt(&assembly, 12)) catch unreachable) {
        .system => |i| i.op,
        else => return error.TestUnexpectedResult,
    });

    try std.testing.expectEqual(isa.Instruction{ .jalr = .{
        .rd = .r0,
        .rs1 = .r1,
        .imm = 0,
    } }, isa.decode(wordAt(&assembly, 13)) catch unreachable);
}

test "li expands to one or two instructions and la is PC-relative" {
    const allocator = std.testing.allocator;
    const source =
        \\_start:
        \\  li a0, 5
        \\  li a1, 0x12345678
        \\  la a2, target
        \\  halt
        \\target:
        \\  .word 0
    ;
    var assembly = try assemble(allocator, source);
    defer assembly.deinit();

    try std.testing.expectEqual(isa.Instruction{ .alu_i = .{
        .rd = .r5,
        .rs1 = .r0,
        .imm = 5,
        .op = .addi,
    } }, isa.decode(wordAt(&assembly, 0)) catch unreachable);

    try std.testing.expectEqual(isa.Instruction{ .lui = .{
        .rd = .r6,
        .imm20 = 0x12345,
    } }, isa.decode(wordAt(&assembly, 1)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .alu_i = .{
        .rd = .r6,
        .rs1 = .r6,
        .imm = 0x678,
        .op = .addi,
    } }, isa.decode(wordAt(&assembly, 2)) catch unreachable);

    const upper = switch (isa.decode(wordAt(&assembly, 3)) catch unreachable) {
        .auipc => |i| i,
        else => return error.TestUnexpectedResult,
    };
    const lower = switch (isa.decode(wordAt(&assembly, 4)) catch unreachable) {
        .alu_i => |i| i,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(u20, 0), upper.imm20);
    try std.testing.expectEqual(@as(i16, 12), lower.imm);
    try std.testing.expectEqual(@as(u32, 24), findSymbol(&assembly, "target").?.value);
}

test "directives, sections, alignment, and symbol values" {
    const allocator = std.testing.allocator;
    const source =
        \\.data
        \\.align 2
        \\buf: .byte 1, 2, 0xFF
        \\half: .half 0x1234
        \\word: .word 0xDEADBEEF
        \\str: .asciz "hi"
        \\.ascii "!"
        \\.bss
        \\.align 2
        \\space: .space 16
        \\.text
        \\_start:
        \\  halt
    ;
    var assembly = try assemble(allocator, source);
    defer assembly.deinit();

    try std.testing.expectEqual(@as(usize, 13), assembly.data.len);
    try std.testing.expectEqual(@as(u32, 16), assembly.bss_size);
    try std.testing.expectEqual(@as(u32, 4), @as(u32, @intCast(assembly.text.len)));

    const expected_data = [_]u8{
        0x01, 0x02, 0xFF, 0x34, 0x12, 0xEF, 0xBE, 0xAD,
        0xDE, 0x68, 0x69, 0x00, 0x21,
    };
    try std.testing.expectEqualSlices(u8, &expected_data, assembly.data);

    try std.testing.expectEqual(@as(u32, 8), findSymbol(&assembly, "buf").?.value);
    try std.testing.expectEqual(@as(u32, 11), findSymbol(&assembly, "half").?.value);
    try std.testing.expectEqual(@as(u32, 13), findSymbol(&assembly, "word").?.value);
    try std.testing.expectEqual(@as(u32, 17), findSymbol(&assembly, "str").?.value);
    try std.testing.expectEqual(@as(u32, 24), findSymbol(&assembly, "space").?.value);
    try std.testing.expectEqual(assembler.SymbolType.object, findSymbol(&assembly, "buf").?.type);
    try std.testing.expectEqual(assembler.SymbolType.func, findSymbol(&assembly, "_start").?.type);
}

test "local labels and constant expressions" {
    const allocator = std.testing.allocator;
    const source =
        \\_start:
        \\  li a0, 0
        \\1: addi a0, a0, 1
        \\  blt a0, a1, 1b
        \\  .equ N, 4
        \\  .word N + 2
    ;
    var assembly = try assemble(allocator, source);
    defer assembly.deinit();

    const branch = switch (isa.decode(wordAt(&assembly, 2)) catch unreachable) {
        .branch => |i| i,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(i32, -4), branch.offset);

    const word = std.mem.readInt(u32, assembly.text[12..][0..4], .little);
    try std.testing.expectEqual(@as(u32, 6), word);
    try std.testing.expectEqual(@as(u32, 4), findSymbol(&assembly, "N").?.value);
}

test "include directive resolves relative paths" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "included.s",
        .data = ".data\nincluded_value: .word 42\n",
    });

    const base_dir = try std.fs.path.join(allocator, &.{ ".zig-cache/tmp", &tmp.sub_path });
    defer allocator.free(base_dir);

    const source =
        \\.include "included.s"
        \\.text
        \\_start:
        \\  halt
    ;
    var assembly = try assembler.assemble(allocator, source, .{
        .io = std.testing.io,
        .base_dir = base_dir,
    });
    defer assembly.deinit();

    try std.testing.expectEqual(@as(usize, 4), assembly.data.len);
    try std.testing.expectEqual(@as(u32, 42), std.mem.readInt(u32, assembly.data[0..4], .little));
    try std.testing.expectEqual(@as(u32, 8), findSymbol(&assembly, "included_value").?.value);
}

test "assembler reports invalid programs" {
    const allocator = std.testing.allocator;

    try std.testing.expectError(error.DuplicateSymbol, assemble(allocator,
        \\_start:
        \\_start:
        \\  halt
    ));
    try std.testing.expectError(error.UndefinedSymbol, assemble(allocator,
        \\_start:
        \\  j missing
    ));
    try std.testing.expectError(error.InvalidRegister, assemble(allocator,
        \\_start:
        \\  add a0, a0, bogus
    ));
    try std.testing.expectError(error.ImmediateOutOfRange, assemble(allocator,
        \\_start:
        \\  addi a0, a0, 0x10000
    ));
    try std.testing.expectError(error.BssInitialized, assemble(allocator,
        \\.bss
        \\_start:
        \\  .word 1
    ));
    try std.testing.expectError(error.MisalignedOffset, assemble(allocator,
        \\_start:
        \\  beq a0, a1, odd
        \\  .byte 0
        \\odd:
        \\  halt
    ));
}

fn readEgoxeSymbolName(bytes: []const u8, header: egoxe.Header, index: usize) []const u8 {
    const entry = header.sym_offset + @as(u32, @intCast(index * egoxe.symbol_entry_size));
    const name_offset = std.mem.readInt(u32, bytes[entry..][0..4], .little);
    const table_start = header.sym_offset + header.sym_count * egoxe.symbol_entry_size;
    const start = table_start + name_offset;
    var end = start;
    while (bytes[end] != 0) end += 1;
    return bytes[start..end];
}

test "EGOEXE round trip preserves layout and symbols" {
    const allocator = std.testing.allocator;
    const source =
        \\.text
        \\.globl _start
        \\_start:
        \\  li a0, 0
        \\  halt
        \\.data
        \\msg: .asciz "ok"
    ;
    var assembly = try assemble(allocator, source);
    defer assembly.deinit();

    const image = try egoxe.write(allocator, &assembly, .{});
    defer allocator.free(image);

    try std.testing.expect(egoxe.isEgoxe(image));
    const header = try egoxe.parse(image);
    try std.testing.expectEqual(egoxe.version, header.version);
    try std.testing.expectEqual(@as(u32, 0), header.entry);
    try std.testing.expectEqual(@as(u32, 8), header.text_size);
    try std.testing.expectEqual(@as(u32, 3), header.data_size);
    try std.testing.expectEqual(@as(u32, 0), header.bss_size);
    try std.testing.expectEqual(@as(u32, 4096), header.stack_size);
    try std.testing.expect((header.flags & egoxe.flag_kernel) != 0);
    try std.testing.expect((header.flags & egoxe.flag_static) != 0);
    try std.testing.expect((header.flags & egoxe.flag_debug) != 0);
    try std.testing.expectEqual(@as(u32, 2), header.sym_count);

    try std.testing.expectEqualSlices(
        u8,
        assembly.text,
        image[header.text_offset..][0..header.text_size],
    );
    try std.testing.expectEqualSlices(
        u8,
        assembly.data,
        image[header.data_offset..][0..header.data_size],
    );

    var found_start = false;
    var found_msg = false;
    for (0..header.sym_count) |i| {
        const name = readEgoxeSymbolName(image, header, i);
        const entry = header.sym_offset + @as(u32, @intCast(i * egoxe.symbol_entry_size));
        const value = std.mem.readInt(u32, image[entry + 4 ..][0..4], .little);
        const sym_type = std.mem.readInt(u16, image[entry + 12 ..][0..2], .little);
        const flags = std.mem.readInt(u16, image[entry + 14 ..][0..2], .little);
        if (std.mem.eql(u8, name, "_start")) {
            found_start = true;
            try std.testing.expectEqual(@as(u32, 0), value);
            try std.testing.expectEqual(@as(u16, 1), sym_type);
            try std.testing.expectEqual(@as(u16, 1), flags);
        } else if (std.mem.eql(u8, name, "msg")) {
            found_msg = true;
            try std.testing.expectEqual(@as(u32, 8), value);
            try std.testing.expectEqual(@as(u16, 2), sym_type);
            try std.testing.expectEqual(@as(u16, 2), flags);
        }
    }
    try std.testing.expect(found_start);
    try std.testing.expect(found_msg);
}

test "EGOEXE validator rejects malformed headers" {
    const allocator = std.testing.allocator;
    var assembly = try assemble(allocator,
        \\_start:
        \\  halt
    );
    defer assembly.deinit();

    const image = try egoxe.write(allocator, &assembly, .{});
    defer allocator.free(image);

    try std.testing.expectError(error.InvalidImage, egoxe.parse(image[0..16]));

    var corrupt = try allocator.dupe(u8, image);
    defer allocator.free(corrupt);
    corrupt[8] = 2;
    try std.testing.expectError(error.InvalidImage, egoxe.parse(corrupt));

    corrupt[8] = 1;
    corrupt[16] = 2;
    try std.testing.expectError(error.InvalidImage, egoxe.parse(corrupt));

    corrupt[16] = 0;
    corrupt[12] = 0;
    try std.testing.expectError(error.InvalidImage, egoxe.parse(corrupt));

    corrupt[12] = egoxe.flag_kernel | egoxe.flag_static;
    corrupt[24] = 0;
    try std.testing.expectError(error.InvalidImage, egoxe.parse(corrupt));

    var reserved = try allocator.dupe(u8, image);
    defer allocator.free(reserved);
    reserved[56] = 1;
    try std.testing.expectError(error.InvalidImage, egoxe.parse(reserved));
}

test "disassembler output reassembles to the same words" {
    const allocator = std.testing.allocator;
    const samples = [_]u32{
        isa.encode(.{ .alu_r = .{ .rd = .r5, .rs1 = .r6, .rs2 = .r7, .op = .sub } }) catch unreachable,
        isa.encode(.{ .alu_i = .{ .rd = .r5, .rs1 = .r6, .imm = -3, .op = .addi } }) catch unreachable,
        isa.encode(.{ .shift_i = .{ .rd = .r5, .rs1 = .r6, .shamt = 3, .op = .sra } }) catch unreachable,
        isa.encode(.{ .load = .{ .rd = .r5, .rs1 = .r6, .imm = 4, .op = .lw } }) catch unreachable,
        isa.encode(.{ .store = .{ .rs2 = .r5, .rs1 = .r6, .imm = -8, .op = .sw } }) catch unreachable,
        isa.encode(.{ .branch = .{ .rs1 = .r5, .rs2 = .r6, .offset = 8, .op = .beq } }) catch unreachable,
        isa.encode(.{ .jal = .{ .rd = .r5, .offset = 12 } }) catch unreachable,
        isa.encode(.{ .jalr = .{ .rd = .r5, .rs1 = .r6, .imm = -4 } }) catch unreachable,
        isa.encode(.{ .lui = .{ .rd = .r5, .imm20 = 0x12345 } }) catch unreachable,
        isa.encode(.{ .auipc = .{ .rd = .r5, .imm20 = 0x12345 } }) catch unreachable,
        isa.encode(.{ .system = .{ .op = .halt } }) catch unreachable,
        isa.encode(.{ .csr = .{ .rd = .r5, .rs1 = .r6, .csr = .mstatus, .op = .rw } }) catch unreachable,
    };

    for (samples) |word| {
        const line = try disasm.formatInstruction(allocator, word, 0);
        defer allocator.free(line);

        const source = try std.fmt.allocPrint(allocator, "_start:\n  {s}\n", .{line});
        defer allocator.free(source);

        var assembly = try assemble(allocator, source);
        defer assembly.deinit();

        try std.testing.expectEqual(@as(usize, 4), assembly.text.len);
        try std.testing.expectEqual(word, wordAt(&assembly, 0));
    }
}

fn expectRoundTrip(allocator: std.mem.Allocator, instr: isa.Instruction) !void {
    const word = try isa.encode(instr);
    const line = try disasm.formatInstruction(allocator, word, 0);
    defer allocator.free(line);

    const source = try std.fmt.allocPrint(allocator, "_start:\n  {s}\n", .{line});
    defer allocator.free(source);

    var assembly = try assemble(allocator, source);
    defer assembly.deinit();

    try std.testing.expectEqual(@as(usize, 4), assembly.text.len);
    try std.testing.expectEqual(word, wordAt(&assembly, 0));
}

test "disassembler round-trips every instruction variant" {
    const allocator = std.testing.allocator;

    inline for (std.meta.tags(isa.opcode.AluR)) |op| {
        try expectRoundTrip(allocator, .{ .alu_r = .{
            .rd = .r5,
            .rs1 = .r6,
            .rs2 = .r7,
            .op = op,
        } });
    }

    inline for (std.meta.tags(isa.opcode.AluI)) |op| {
        if (op != .shifti) {
            try expectRoundTrip(allocator, .{ .alu_i = .{
                .rd = .r5,
                .rs1 = .r6,
                .imm = -3,
                .op = op,
            } });
        }
    }

    inline for (std.meta.tags(isa.opcode.ShiftOp)) |op| {
        try expectRoundTrip(allocator, .{ .shift_i = .{
            .rd = .r5,
            .rs1 = .r6,
            .shamt = 7,
            .op = op,
        } });
    }

    inline for (std.meta.tags(isa.opcode.LoadOp)) |op| {
        try expectRoundTrip(allocator, .{ .load = .{
            .rd = .r5,
            .rs1 = .r6,
            .imm = 4,
            .op = op,
        } });
    }

    inline for (std.meta.tags(isa.opcode.StoreOp)) |op| {
        try expectRoundTrip(allocator, .{ .store = .{
            .rs2 = .r5,
            .rs1 = .r6,
            .imm = -8,
            .op = op,
        } });
    }

    inline for (std.meta.tags(isa.opcode.BranchOp)) |op| {
        try expectRoundTrip(allocator, .{ .branch = .{
            .rs1 = .r5,
            .rs2 = .r6,
            .offset = 8,
            .op = op,
        } });
    }

    inline for (std.meta.tags(isa.opcode.SystemOp)) |op| {
        try expectRoundTrip(allocator, .{ .system = .{ .op = op } });
    }

    inline for (std.meta.tags(isa.opcode.CsrOp)) |op| {
        try expectRoundTrip(allocator, .{ .csr = .{
            .rd = .r5,
            .rs1 = .r6,
            .csr = .mstatus,
            .op = op,
        } });
    }

    try expectRoundTrip(allocator, .{ .jal = .{ .rd = .r5, .offset = 12 } });
    try expectRoundTrip(allocator, .{ .jalr = .{ .rd = .r5, .rs1 = .r6, .imm = -4 } });
    try expectRoundTrip(allocator, .{ .lui = .{ .rd = .r5, .imm20 = 0x12345 } });
    try expectRoundTrip(allocator, .{ .auipc = .{ .rd = .r5, .imm20 = 0x12345 } });
    try expectRoundTrip(allocator, .{ .csr = .{
        .rd = .r5,
        .rs1 = .r6,
        .csr = @fromBackingInt(@as(u12, 0x123)),
        .op = .rs,
    } });
}

test "all pseudo-instructions expand as specified" {
    const allocator = std.testing.allocator;
    const source =
        \\_start:
        \\  nop
        \\  mv a0, a1
        \\  not a0, a1
        \\  neg a0, a1
        \\  j next
        \\  call next
        \\  ret
        \\  beqz a0, next
        \\  bnez a0, next
        \\  blez a0, next
        \\  bgez a0, next
        \\  bltz a0, next
        \\  bgtz a0, next
        \\  la a0, next
        \\  lla a0, next
        \\  csrr a0, mstatus
        \\  csrw mstatus, a0
        \\  csrs mstatus, a0
        \\  csrc mstatus, a0
        \\next:
        \\  halt
    ;
    var assembly = try assemble(allocator, source);
    defer assembly.deinit();

    try std.testing.expectEqual(@as(u32, 84), findSymbol(&assembly, "next").?.value);

    try std.testing.expectEqual(isa.Instruction{ .alu_i = .{
        .rd = .r0,
        .rs1 = .r0,
        .imm = 0,
        .op = .addi,
    } }, isa.decode(wordAt(&assembly, 0)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .alu_i = .{
        .rd = .r5,
        .rs1 = .r6,
        .imm = 0,
        .op = .addi,
    } }, isa.decode(wordAt(&assembly, 1)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .alu_i = .{
        .rd = .r5,
        .rs1 = .r6,
        .imm = -1,
        .op = .xori,
    } }, isa.decode(wordAt(&assembly, 2)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .alu_r = .{
        .rd = .r5,
        .rs1 = .r0,
        .rs2 = .r6,
        .op = .sub,
    } }, isa.decode(wordAt(&assembly, 3)) catch unreachable);

    try std.testing.expectEqual(isa.Instruction{ .jal = .{
        .rd = .r0,
        .offset = 68,
    } }, isa.decode(wordAt(&assembly, 4)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .jal = .{
        .rd = .r1,
        .offset = 64,
    } }, isa.decode(wordAt(&assembly, 5)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .jalr = .{
        .rd = .r0,
        .rs1 = .r1,
        .imm = 0,
    } }, isa.decode(wordAt(&assembly, 6)) catch unreachable);

    try std.testing.expectEqual(isa.Instruction{ .branch = .{
        .rs1 = .r5,
        .rs2 = .r0,
        .offset = 56,
        .op = .beq,
    } }, isa.decode(wordAt(&assembly, 7)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .branch = .{
        .rs1 = .r5,
        .rs2 = .r0,
        .offset = 52,
        .op = .bne,
    } }, isa.decode(wordAt(&assembly, 8)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .branch = .{
        .rs1 = .r0,
        .rs2 = .r5,
        .offset = 48,
        .op = .bge,
    } }, isa.decode(wordAt(&assembly, 9)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .branch = .{
        .rs1 = .r5,
        .rs2 = .r0,
        .offset = 44,
        .op = .bge,
    } }, isa.decode(wordAt(&assembly, 10)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .branch = .{
        .rs1 = .r5,
        .rs2 = .r0,
        .offset = 40,
        .op = .blt,
    } }, isa.decode(wordAt(&assembly, 11)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .branch = .{
        .rs1 = .r0,
        .rs2 = .r5,
        .offset = 36,
        .op = .blt,
    } }, isa.decode(wordAt(&assembly, 12)) catch unreachable);

    const la_upper = switch (isa.decode(wordAt(&assembly, 13)) catch unreachable) {
        .auipc => |i| i,
        else => return error.TestUnexpectedResult,
    };
    const la_lower = switch (isa.decode(wordAt(&assembly, 14)) catch unreachable) {
        .alu_i => |i| i,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(u20, 0), la_upper.imm20);
    try std.testing.expectEqual(@as(i16, 32), la_lower.imm);
    const lla_upper = switch (isa.decode(wordAt(&assembly, 15)) catch unreachable) {
        .auipc => |i| i,
        else => return error.TestUnexpectedResult,
    };
    const lla_lower = switch (isa.decode(wordAt(&assembly, 16)) catch unreachable) {
        .alu_i => |i| i,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(u20, 0), lla_upper.imm20);
    try std.testing.expectEqual(@as(i16, 24), lla_lower.imm);

    try std.testing.expectEqual(isa.Instruction{ .csr = .{
        .rd = .r5,
        .rs1 = .r0,
        .csr = .mstatus,
        .op = .rs,
    } }, isa.decode(wordAt(&assembly, 17)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .csr = .{
        .rd = .r0,
        .rs1 = .r5,
        .csr = .mstatus,
        .op = .rw,
    } }, isa.decode(wordAt(&assembly, 18)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .csr = .{
        .rd = .r0,
        .rs1 = .r5,
        .csr = .mstatus,
        .op = .rs,
    } }, isa.decode(wordAt(&assembly, 19)) catch unreachable);
    try std.testing.expectEqual(isa.Instruction{ .csr = .{
        .rd = .r0,
        .rs1 = .r5,
        .csr = .mstatus,
        .op = .rc,
    } }, isa.decode(wordAt(&assembly, 20)) catch unreachable);
    try std.testing.expectEqual(isa.opcode.SystemOp.halt, switch (isa.decode(wordAt(&assembly, 21)) catch unreachable) {
        .system => |i| i.op,
        else => return error.TestUnexpectedResult,
    });
}

test "section, globl, local, and org directives" {
    const allocator = std.testing.allocator;
    const source =
        \\.section .data
        \\.globl exported
        \\exported: .word 1
        \\.local hidden
        \\hidden: .word 2
        \\.section .text
        \\_start:
        \\  .org 8
        \\  halt
    ;
    var assembly = try assemble(allocator, source);
    defer assembly.deinit();

    try std.testing.expectEqual(@as(usize, 8), assembly.data.len);
    try std.testing.expectEqual(@as(usize, 12), assembly.text.len);
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, assembly.data[0..4], .little));
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, assembly.data[4..8], .little));
    try std.testing.expectEqual(@as(u32, 0), findSymbol(&assembly, "_start").?.value);
    try std.testing.expectEqual(@as(u32, 16), findSymbol(&assembly, "exported").?.value);
    try std.testing.expectEqual(@as(u32, 20), findSymbol(&assembly, "hidden").?.value);
    try std.testing.expect(findSymbol(&assembly, "exported").?.global);
    try std.testing.expect(!findSymbol(&assembly, "hidden").?.global);

    const halt = switch (isa.decode(wordAt(&assembly, 2)) catch unreachable) {
        .system => |i| i.op,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(isa.opcode.SystemOp.halt, halt);
}

test "out-of-range branches are rejected" {
    const allocator = std.testing.allocator;
    try std.testing.expectError(error.ImmediateOutOfRange, assemble(allocator,
        \\_start:
        \\  beq a0, a1, far
        \\  .org 0x20000
        \\far:
        \\  halt
    ));
}

const Sink = struct {
    buffer: [64]u8 = undefined,
    len: usize = 0,

    fn write(context: ?*anyopaque, byte: u8) void {
        const self: *Sink = @ptrCast(@alignCast(context.?));
        if (self.len < self.buffer.len) {
            self.buffer[self.len] = byte;
            self.len += 1;
        }
    }
};

const hello_source =
    \\.text
    \\.globl _start
    \\_start:
    \\  la a0, message
    \\  li a1, 3
    \\  call uart_write
    \\  li a0, 7
    \\  halt
    \\uart_write:
    \\  li t0, 0xFFFF0000
    \\1: beqz a1, 2f
    \\  lbu t1, 0(a0)
    \\  sb t1, 4(t0)
    \\  addi a0, a0, 1
    \\  addi a1, a1, -1
    \\  j 1b
    \\2: ret
    \\.data
    \\message:
    \\  .ascii "Hi\n"
;

test "EGOEXE image loads and runs on the emulator" {
    const allocator = std.testing.allocator;
    var assembly = try assemble(allocator, hello_source);
    defer assembly.deinit();

    const image = try egoxe.write(allocator, &assembly, .{});
    defer allocator.free(image);

    var machine = try emu.Machine.init(allocator, .{ .ram_size = 64 * 1024 });
    defer machine.deinit();

    var sink = Sink{};
    machine.bus.uart.tx_sink = .{ .context = &sink, .writeFn = Sink.write };

    const entry = try machine.loadExecutable(image);
    try std.testing.expectEqual(@as(u32, 0), entry);
    try std.testing.expectEqual(@as(u32, 0), machine.cpu.pc);
    try std.testing.expectEqual(machine.bus.ramTop(), machine.cpu.regs[2]);

    try machine.run(null);
    try std.testing.expectEqual(@as(u8, 7), machine.exit_code);
    try std.testing.expectEqualStrings("Hi\n", sink.buffer[0..sink.len]);
}
