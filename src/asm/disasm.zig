//! Disassembler for Ego instruction words and EGOEXE images.

const std = @import("std");
const isa = @import("ego_isa");
const egoxe = @import("egoxe.zig");

/// Format a single instruction word as assembly source. `pc` is the address of
/// the instruction and is used to render branch and jump targets as absolute
/// addresses, which reassemble to the same offsets.
pub fn formatInstruction(allocator: std.mem.Allocator, word: u32, pc: u32) ![]u8 {
    const instr = isa.decode(word) catch {
        return std.fmt.allocPrint(allocator, ".word 0x{X:0>8}", .{word});
    };
    return switch (instr) {
        .alu_r => |i| std.fmt.allocPrint(allocator, "{s} {s}, {s}, {s}", .{
            aluRName(i.op),
            i.rd.name(),
            i.rs1.name(),
            i.rs2.name(),
        }),
        .alu_i => |i| std.fmt.allocPrint(allocator, "{s} {s}, {s}, {d}", .{
            aluIName(i.op),
            i.rd.name(),
            i.rs1.name(),
            i.imm,
        }),
        .shift_i => |i| std.fmt.allocPrint(allocator, "{s} {s}, {s}, {d}", .{
            shiftName(i.op),
            i.rd.name(),
            i.rs1.name(),
            i.shamt,
        }),
        .load => |i| std.fmt.allocPrint(allocator, "{s} {s}, {d}({s})", .{
            loadName(i.op),
            i.rd.name(),
            i.imm,
            i.rs1.name(),
        }),
        .store => |i| std.fmt.allocPrint(allocator, "{s} {s}, {d}({s})", .{
            storeName(i.op),
            i.rs2.name(),
            i.imm,
            i.rs1.name(),
        }),
        .branch => |i| blk: {
            const target = pc +% @as(u32, @bitCast(i.offset));
            if (i.offset < 0) {
                break :blk std.fmt.allocPrint(allocator, "{s} {s}, {s}, 0x{X} + ({d})", .{
                    branchName(i.op),
                    i.rs1.name(),
                    i.rs2.name(),
                    pc,
                    i.offset,
                });
            }
            break :blk std.fmt.allocPrint(allocator, "{s} {s}, {s}, 0x{X:0>8}", .{
                branchName(i.op),
                i.rs1.name(),
                i.rs2.name(),
                target,
            });
        },
        .jal => |i| blk: {
            const target = pc +% @as(u32, @bitCast(i.offset));
            if (i.offset < 0) {
                break :blk std.fmt.allocPrint(allocator, "jal {s}, 0x{X} + ({d})", .{
                    i.rd.name(),
                    pc,
                    i.offset,
                });
            }
            break :blk std.fmt.allocPrint(allocator, "jal {s}, 0x{X:0>8}", .{
                i.rd.name(),
                target,
            });
        },
        .jalr => |i| std.fmt.allocPrint(allocator, "jalr {s}, {d}({s})", .{
            i.rd.name(),
            i.imm,
            i.rs1.name(),
        }),
        .lui => |i| std.fmt.allocPrint(allocator, "lui {s}, 0x{X}", .{
            i.rd.name(),
            i.imm20,
        }),
        .auipc => |i| std.fmt.allocPrint(allocator, "auipc {s}, 0x{X}", .{
            i.rd.name(),
            i.imm20,
        }),
        .system => |i| std.fmt.allocPrint(allocator, "{s}", .{systemName(i.op)}),
        .csr => |i| blk: {
            var buffer: [16]u8 = undefined;
            const csr = try csrText(&buffer, i.csr);
            break :blk std.fmt.allocPrint(allocator, "{s} {s}, {s}, {s}", .{
                csrName(i.op),
                i.rd.name(),
                csr,
                i.rs1.name(),
            });
        },
    };
}

/// Disassemble a byte slice as instruction words at `base`. Invalid words are
/// emitted as `.word` directives.
pub fn disassemble(allocator: std.mem.Allocator, bytes: []const u8, base: u32) ![]u8 {
    var out = std.ArrayList(u8).empty;
    var offset: usize = 0;
    while (offset + 4 <= bytes.len) : (offset += 4) {
        const word = std.mem.readInt(u32, bytes[offset..][0..4], .little);
        const line = try formatInstruction(allocator, word, base + @as(u32, @intCast(offset)));
        defer allocator.free(line);
        try out.appendSlice(allocator, line);
        try out.append(allocator, '\n');
    }
    while (offset < bytes.len) : (offset += 1) {
        const line = try std.fmt.allocPrint(allocator, ".byte 0x{X:0>2}", .{bytes[offset]});
        defer allocator.free(line);
        try out.appendSlice(allocator, line);
        try out.append(allocator, '\n');
    }
    return out.toOwnedSlice(allocator);
}

/// Disassemble a complete EGOEXE image into text, data, and bss directives.
pub fn disassembleImage(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const header = try egoxe.parse(bytes);
    var out = std.ArrayList(u8).empty;

    try out.appendSlice(allocator, ".text\n");
    const text = bytes[header.text_offset..][0..header.text_size];
    const text_lines = try disassemble(allocator, text, 0);
    defer allocator.free(text_lines);
    try out.appendSlice(allocator, text_lines);

    if (header.data_size > 0) {
        try out.appendSlice(allocator, ".data\n");
        const data = bytes[header.data_offset..][0..header.data_size];
        var offset: usize = 0;
        while (offset + 4 <= data.len) : (offset += 4) {
            const word = std.mem.readInt(u32, data[offset..][0..4], .little);
            const line = try std.fmt.allocPrint(allocator, ".word 0x{X:0>8}", .{word});
            defer allocator.free(line);
            try out.appendSlice(allocator, line);
            try out.append(allocator, '\n');
        }
        while (offset < data.len) : (offset += 1) {
            const line = try std.fmt.allocPrint(allocator, ".byte 0x{X:0>2}", .{data[offset]});
            defer allocator.free(line);
            try out.appendSlice(allocator, line);
            try out.append(allocator, '\n');
        }
    }

    if (header.bss_size > 0) {
        const line = try std.fmt.allocPrint(allocator, ".bss\n.space {d}\n", .{header.bss_size});
        defer allocator.free(line);
        try out.appendSlice(allocator, line);
    }

    return out.toOwnedSlice(allocator);
}

fn aluRName(op: isa.opcode.AluR) []const u8 {
    return switch (op) {
        .add => "add",
        .sub => "sub",
        .and_ => "and",
        .or_ => "or",
        .xor_ => "xor",
        .slt => "slt",
        .sltu => "sltu",
        .mul => "mul",
        .div => "div",
        .divu => "divu",
        .rem => "rem",
        .remu => "remu",
        .sll => "sll",
        .srl => "srl",
        .sra => "sra",
    };
}

fn aluIName(op: isa.opcode.AluI) []const u8 {
    return switch (op) {
        .addi => "addi",
        .andi => "andi",
        .ori => "ori",
        .xori => "xori",
        .slti => "slti",
        .sltiu => "sltiu",
        .shifti => "shifti",
    };
}

fn shiftName(op: isa.opcode.ShiftOp) []const u8 {
    return switch (op) {
        .sll => "slli",
        .srl => "srli",
        .sra => "srai",
    };
}

fn loadName(op: isa.opcode.LoadOp) []const u8 {
    return switch (op) {
        .lb => "lb",
        .lh => "lh",
        .lw => "lw",
        .lbu => "lbu",
        .lhu => "lhu",
    };
}

fn storeName(op: isa.opcode.StoreOp) []const u8 {
    return switch (op) {
        .sb => "sb",
        .sh => "sh",
        .sw => "sw",
    };
}

fn branchName(op: isa.opcode.BranchOp) []const u8 {
    return switch (op) {
        .beq => "beq",
        .bne => "bne",
        .blt => "blt",
        .bge => "bge",
        .bltu => "bltu",
        .bgeu => "bgeu",
    };
}

fn systemName(op: isa.opcode.SystemOp) []const u8 {
    return switch (op) {
        .ecall => "ecall",
        .ebreak => "ebreak",
        .eret => "eret",
        .halt => "halt",
    };
}

fn csrName(op: isa.opcode.CsrOp) []const u8 {
    return switch (op) {
        .rw => "csrrw",
        .rs => "csrrs",
        .rc => "csrrc",
    };
}

fn csrText(buffer: []u8, csr: isa.Csr) ![]const u8 {
    return switch (csr) {
        .mstatus => "mstatus",
        .mepc => "mepc",
        .mcause => "mcause",
        .mtvec => "mtvec",
        .mie => "mie",
        .mip => "mip",
        .mtval => "mtval",
        .mscratch => "mscratch",
        else => std.fmt.bufPrint(buffer, "0x{X}", .{@as(u12, @backingInt(csr))}),
    };
}

test "format a few instructions" {
    const allocator = std.testing.allocator;

    const line = try formatInstruction(allocator, 0x0159C000, 0);
    defer allocator.free(line);
    try std.testing.expectEqualStrings("add r5, r6, r7", line);

    const branch = try formatInstruction(allocator, 0x11580002, 0x1000);
    defer allocator.free(branch);
    try std.testing.expectEqualStrings("beq r5, r6, 0x00001008", branch);

    const invalid = try formatInstruction(allocator, 0x0A << 26, 0);
    defer allocator.free(invalid);
    try std.testing.expectEqualStrings(".word 0x28000000", invalid);
}
