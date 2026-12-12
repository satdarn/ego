//! Emulator integration tests.

const std = @import("std");
const isa = @import("ego_isa");
const machine_mod = @import("machine.zig");

const Machine = machine_mod.Machine;

const test_ram_size = 64 * 1024;

fn newMachine(allocator: std.mem.Allocator) !Machine {
    return Machine.init(allocator, .{ .ram_size = test_ram_size });
}

fn loadInstrs(machine: *Machine, base: u32, instructions: []const isa.Instruction) !void {
    for (instructions, 0..) |instruction, index| {
        const word = try isa.encode(instruction);
        try machine.bus.write(base + @as(u32, @intCast(index * 4)), 4, word);
    }
}

fn loadWords(machine: *Machine, base: u32, words: []const u32) !void {
    for (words, 0..) |word, index| {
        try machine.bus.write(base + @as(u32, @intCast(index * 4)), 4, word);
    }
}

const Collector = struct {
    bytes: [64]u8 = undefined,
    len: usize = 0,

    fn sink(context: ?*anyopaque, byte: u8) void {
        const self: *Collector = @ptrCast(@alignCast(context.?));
        if (self.len < self.bytes.len) {
            self.bytes[self.len] = byte;
            self.len += 1;
        }
    }
};

test "alu operations and halt exit status" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .alu_i = .{ .rd = .r6, .rs1 = .r0, .imm = 2, .op = .addi } },
        .{ .alu_r = .{ .rd = .r7, .rs1 = .r5, .rs2 = .r6, .op = .add } },
        .{ .alu_r = .{ .rd = .r8, .rs1 = .r6, .rs2 = .r5, .op = .sub } },
        .{ .alu_r = .{ .rd = .r9, .rs1 = .r5, .rs2 = .r6, .op = .slt } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u32, 3), machine.cpu.regs[7]);
    try std.testing.expectEqual(@as(u32, 1), machine.cpu.regs[8]);
    try std.testing.expectEqual(@as(u32, 1), machine.cpu.regs[9]);
    try std.testing.expectEqual(@as(u8, 1), machine.exit_code);
}

test "immediate shifts and sign extension" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = -8, .op = .addi } },
        .{ .shift_i = .{ .rd = .r6, .rs1 = .r5, .shamt = 1, .op = .sra } },
        .{ .shift_i = .{ .rd = .r7, .rs1 = .r5, .shamt = 1, .op = .srl } },
        .{ .shift_i = .{ .rd = .r8, .rs1 = .r5, .shamt = 2, .op = .sll } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u32, @bitCast(@as(i32, -4))), machine.cpu.regs[6]);
    try std.testing.expectEqual(@as(u32, 0x7FFF_FFFC), machine.cpu.regs[7]);
    try std.testing.expectEqual(@as(u32, @bitCast(@as(i32, -32))), machine.cpu.regs[8]);
}

test "loads and stores" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r0, .imm = 0x100, .op = .addi } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 0x1234, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 0, .op = .sw } },
        .{ .load = .{ .rd = .r5, .rs1 = .r11, .imm = 0, .op = .lb } },
        .{ .load = .{ .rd = .r6, .rs1 = .r11, .imm = 0, .op = .lbu } },
        .{ .load = .{ .rd = .r7, .rs1 = .r11, .imm = 0, .op = .lh } },
        .{ .load = .{ .rd = .r8, .rs1 = .r11, .imm = 0, .op = .lw } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u32, 0x34), machine.cpu.regs[5]);
    try std.testing.expectEqual(@as(u32, 0x34), machine.cpu.regs[6]);
    try std.testing.expectEqual(@as(u32, 0x1234), machine.cpu.regs[7]);
    try std.testing.expectEqual(@as(u32, 0x1234), machine.cpu.regs[8]);
}

test "jal and jalr" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .jal = .{ .rd = .r1, .offset = 12 } },
        .{ .system = .{ .op = .halt } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 99, .op = .addi } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 5, .op = .addi } },
        .{ .jalr = .{ .rd = .r0, .rs1 = .r1, .imm = 0 } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u32, 5), machine.cpu.regs[5]);
    try std.testing.expectEqual(@as(u32, 4), machine.cpu.regs[1]);
    try std.testing.expect(machine.stopped);
}

test "branch taken and not taken" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 0, .op = .addi } },
        .{ .alu_i = .{ .rd = .r6, .rs1 = .r0, .imm = 0, .op = .addi } },
        .{ .branch = .{ .rs1 = .r5, .rs2 = .r6, .offset = 8, .op = .beq } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .alu_i = .{ .rd = .r7, .rs1 = .r0, .imm = 7, .op = .addi } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u32, 0), machine.cpu.regs[5]);
    try std.testing.expectEqual(@as(u32, 7), machine.cpu.regs[7]);
}

test "uart transmits bytes" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    var collector = Collector{};
    machine.bus.uart.tx_sink = .{
        .context = &collector,
        .writeFn = Collector.sink,
    };

    const program = [_]isa.Instruction{
        .{ .lui = .{ .rd = .r11, .imm20 = 0xFFFF0 } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 'H', .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 4, .op = .sb } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 'i', .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 4, .op = .sb } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = '\n', .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 4, .op = .sb } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqualStrings("Hi\n", collector.bytes[0..collector.len]);
}

test "timer interrupt, trap entry, and eret" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const main = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r0, .imm = 0x40, .op = .addi } },
        .{ .csr = .{ .rd = .r0, .rs1 = .r11, .csr = .mtvec, .op = .rw } },
        .{ .alu_i = .{ .rd = .r8, .rs1 = .r0, .imm = 0, .op = .addi } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 7, .op = .addi } },
        .{ .branch = .{ .rs1 = .r8, .rs2 = .r0, .offset = 0, .op = .beq } },
        .{ .system = .{ .op = .halt } },
    };
    const handler = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r8, .rs1 = .r8, .imm = 1, .op = .addi } },
        .{ .lui = .{ .rd = .r11, .imm20 = 0xFFFF0 } },
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r11, .imm = 0x10C, .op = .addi } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 0, .op = .sw } },
        .{ .system = .{ .op = .eret } },
    };
    try loadInstrs(&machine, 0, &main);
    try loadInstrs(&machine, 0x40, &handler);

    machine.cpu.mstatus = 0x5;
    machine.bus.timer.setCompare(10);
    machine.bus.timer.ctrl = 0x5;

    machine.cpu.mie = 0x1;

    try machine.run(200);

    try std.testing.expect(machine.stopped);
    try std.testing.expectEqual(@as(u32, 1), machine.cpu.regs[8]);
    try std.testing.expectEqual(@as(u8, 7), machine.exit_code);
    try std.testing.expectEqual(@as(u32, 0), machine.bus.timer.status);
    try std.testing.expectEqual(@as(u32, 0), machine.cpu.mcause);
    try std.testing.expect(machine.cpu.interruptEnabled());
}

test "instruction address misaligned" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    machine.cpu.pc = 2;
    machine.step();

    try std.testing.expectEqual(@as(u32, 22), machine.cpu.mcause);
    try std.testing.expectEqual(@as(u32, 2), machine.cpu.mepc);
    try std.testing.expectEqual(@as(u32, 2), machine.cpu.mtval);
}

test "load address misaligned" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r0, .imm = 20, .op = .addi } },
        .{ .csr = .{ .rd = .r0, .rs1 = .r11, .csr = .mtvec, .op = .rw } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 2, .op = .addi } },
        .{ .load = .{ .rd = .r6, .rs1 = .r5, .imm = 0, .op = .lw } },
        .{ .system = .{ .op = .halt } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 9, .op = .addi } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expect(machine.stopped);
    try std.testing.expectEqual(@as(u32, 17), machine.cpu.mcause);
    try std.testing.expectEqual(@as(u32, 12), machine.cpu.mepc);
    try std.testing.expectEqual(@as(u32, 2), machine.cpu.mtval);
}

test "store address misaligned" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r0, .imm = 20, .op = .addi } },
        .{ .csr = .{ .rd = .r0, .rs1 = .r11, .csr = .mtvec, .op = .rw } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 2, .op = .addi } },
        .{ .store = .{ .rs2 = .r6, .rs1 = .r5, .imm = 0, .op = .sw } },
        .{ .system = .{ .op = .halt } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 9, .op = .addi } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expect(machine.stopped);
    try std.testing.expectEqual(@as(u32, 18), machine.cpu.mcause);
    try std.testing.expectEqual(@as(u32, 12), machine.cpu.mepc);
    try std.testing.expectEqual(@as(u32, 2), machine.cpu.mtval);
}

test "illegal instruction and access fault" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const handler = [_]isa.Instruction{
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0x20, &handler);
    machine.cpu.mtvec = 0x20;

    const illegal: u32 = 0x0A << 26;
    try loadWords(&machine, 0, &[_]u32{illegal});
    try machine.run(10);
    try std.testing.expectEqual(@as(u32, 16), machine.cpu.mcause);
    try std.testing.expectEqual(illegal, machine.cpu.mtval);
    try std.testing.expectEqual(@as(u32, 0), machine.cpu.mepc);

    var fault_machine = try newMachine(std.testing.allocator);
    defer fault_machine.deinit();
    try loadInstrs(&fault_machine, 0x20, &handler);
    fault_machine.cpu.mtvec = 0x20;
    const fault_program = [_]isa.Instruction{
        .{ .lui = .{ .rd = .r5, .imm20 = 0x10000 } },
        .{ .load = .{ .rd = .r6, .rs1 = .r5, .imm = 0, .op = .lw } },
    };
    try loadInstrs(&fault_machine, 0, &fault_program);
    try fault_machine.run(10);
    try std.testing.expectEqual(@as(u32, 23), fault_machine.cpu.mcause);
    try std.testing.expectEqual(@as(u32, 0x1000_0000), fault_machine.cpu.mtval);
    try std.testing.expectEqual(@as(u32, 4), fault_machine.cpu.mepc);
}

test "division by zero traps" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r0, .imm = 20, .op = .addi } },
        .{ .csr = .{ .rd = .r0, .rs1 = .r11, .csr = .mtvec, .op = .rw } },
        .{ .alu_i = .{ .rd = .r5, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .alu_i = .{ .rd = .r6, .rs1 = .r0, .imm = 0, .op = .addi } },
        .{ .alu_r = .{ .rd = .r7, .rs1 = .r5, .rs2 = .r6, .op = .div } },
        .{ .system = .{ .op = .halt } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expect(machine.stopped);
    try std.testing.expectEqual(@as(u32, 26), machine.cpu.mcause);
    try std.testing.expectEqual(@as(u32, 0), machine.cpu.mtval);
    try std.testing.expectEqual(@as(u32, 16), machine.cpu.mepc);
}

test "csr read and write" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r0, .imm = 0x123, .op = .addi } },
        .{ .csr = .{ .rd = .r0, .rs1 = .r11, .csr = .mscratch, .op = .rw } },
        .{ .csr = .{ .rd = .r5, .rs1 = .r0, .csr = .mscratch, .op = .rs } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u32, 0x123), machine.cpu.regs[5]);
    try std.testing.expectEqual(@as(u32, 0x123), machine.cpu.mscratch);
}

test "ecall and ebreak causes" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const handler = [_]isa.Instruction{
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0x20, &handler);
    machine.cpu.mtvec = 0x20;

    const program = [_]isa.Instruction{
        .{ .system = .{ .op = .ecall } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(10);
    try std.testing.expectEqual(@as(u32, 19), machine.cpu.mcause);
    try std.testing.expectEqual(@as(u32, 0), machine.cpu.mepc);

    var break_machine = try newMachine(std.testing.allocator);
    defer break_machine.deinit();
    try loadInstrs(&break_machine, 0x20, &handler);
    break_machine.cpu.mtvec = 0x20;
    const break_program = [_]isa.Instruction{
        .{ .system = .{ .op = .ebreak } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&break_machine, 0, &break_program);
    try break_machine.run(10);
    try std.testing.expectEqual(@as(u32, 21), break_machine.cpu.mcause);
}

test "privileged instructions fault in user mode" {
    const handler = [_]isa.Instruction{
        .{ .system = .{ .op = .halt } },
    };

    var eret_machine = try newMachine(std.testing.allocator);
    defer eret_machine.deinit();
    try loadInstrs(&eret_machine, 0x20, &handler);
    eret_machine.cpu.mtvec = 0x20;
    eret_machine.cpu.mstatus = 0x2;
    const eret_program = [_]isa.Instruction{
        .{ .system = .{ .op = .eret } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&eret_machine, 0, &eret_program);
    try eret_machine.run(10);
    try std.testing.expectEqual(@as(u32, 23), eret_machine.cpu.mcause);
    try std.testing.expectEqual(@as(u32, 0), eret_machine.cpu.mepc);

    var halt_machine = try newMachine(std.testing.allocator);
    defer halt_machine.deinit();
    try loadInstrs(&halt_machine, 0x20, &handler);
    halt_machine.cpu.mtvec = 0x20;
    halt_machine.cpu.mstatus = 0x2;
    const halt_program = [_]isa.Instruction{
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&halt_machine, 0, &halt_program);
    try halt_machine.run(10);
    try std.testing.expectEqual(@as(u32, 23), halt_machine.cpu.mcause);

    var csr_machine = try newMachine(std.testing.allocator);
    defer csr_machine.deinit();
    try loadInstrs(&csr_machine, 0x20, &handler);
    csr_machine.cpu.mtvec = 0x20;
    csr_machine.cpu.mstatus = 0x2;
    const csr_program = [_]isa.Instruction{
        .{ .csr = .{ .rd = .r5, .rs1 = .r0, .csr = .mstatus, .op = .rs } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&csr_machine, 0, &csr_program);
    try csr_machine.run(10);
    try std.testing.expectEqual(@as(u32, 23), csr_machine.cpu.mcause);
}

test "block device dma read and write" {
    var backing: [1024]u8 = undefined;
    for (&backing, 0..) |*byte, index| byte.* = @truncate(index);

    var machine = try Machine.init(std.testing.allocator, .{
        .ram_size = test_ram_size,
        .disk = &backing,
    });
    defer machine.deinit();

    const read_program = [_]isa.Instruction{
        .{ .lui = .{ .rd = .r11, .imm20 = 0xFFFF0 } },
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r11, .imm = 0x200, .op = .addi } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 0, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 4, .op = .sw } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 8, .op = .sw } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 0x100, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 12, .op = .sw } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 0, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 16, .op = .sw } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &read_program);
    try machine.run(100);

    try std.testing.expect((machine.bus.block.status & 4) != 0);
    try std.testing.expectEqualSlices(
        u8,
        backing[0..512],
        machine.bus.ram[0x100..][0..512],
    );

    const write_program = [_]isa.Instruction{
        .{ .lui = .{ .rd = .r11, .imm20 = 0xFFFF0 } },
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r11, .imm = 0x200, .op = .addi } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 4, .op = .sw } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 8, .op = .sw } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 0x100, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 12, .op = .sw } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 16, .op = .sw } },
        .{ .system = .{ .op = .halt } },
    };
    machine.reset();
    try machine.bus.write(0x100, 1, 0xA5);
    try loadInstrs(&machine, 0, &write_program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u8, 0xA5), backing[512]);
    try std.testing.expect((machine.bus.block.status & 4) != 0);
}

test "poweroff stops with status zero" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .lui = .{ .rd = .r11, .imm20 = 0xFFFF0 } },
        .{ .alu_i = .{ .rd = .r11, .rs1 = .r11, .imm = 0xFFC, .op = .addi } },
        .{ .alu_i = .{ .rd = .r12, .rs1 = .r0, .imm = 1, .op = .addi } },
        .{ .store = .{ .rs2 = .r12, .rs1 = .r11, .imm = 0, .op = .sw } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expect(machine.stopped);
    try std.testing.expect(machine.bus.poweroff_requested);
    try std.testing.expectEqual(@as(u8, 0), machine.exit_code);
}

test "r0 is hardwired to zero" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .alu_i = .{ .rd = .r0, .rs1 = .r0, .imm = 5, .op = .addi } },
        .{ .alu_r = .{ .rd = .r5, .rs1 = .r0, .rs2 = .r0, .op = .add } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u32, 0), machine.cpu.regs[0]);
    try std.testing.expectEqual(@as(u32, 0), machine.cpu.regs[5]);
}

test "signed division overflow and remainder" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const program = [_]isa.Instruction{
        .{ .lui = .{ .rd = .r5, .imm20 = 0x80000 } },
        .{ .alu_i = .{ .rd = .r6, .rs1 = .r0, .imm = -1, .op = .addi } },
        .{ .alu_r = .{ .rd = .r7, .rs1 = .r5, .rs2 = .r6, .op = .div } },
        .{ .alu_r = .{ .rd = .r8, .rs1 = .r5, .rs2 = .r6, .op = .rem } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(100);

    try std.testing.expectEqual(@as(u32, 0x8000_0000), machine.cpu.regs[7]);
    try std.testing.expectEqual(@as(u32, 0), machine.cpu.regs[8]);
}

test "ecall from user mode" {
    var machine = try newMachine(std.testing.allocator);
    defer machine.deinit();

    const handler = [_]isa.Instruction{
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0x20, &handler);
    machine.cpu.mtvec = 0x20;
    machine.cpu.mstatus = 0x2;

    const program = [_]isa.Instruction{
        .{ .system = .{ .op = .ecall } },
        .{ .system = .{ .op = .halt } },
    };
    try loadInstrs(&machine, 0, &program);
    try machine.run(10);

    try std.testing.expectEqual(@as(u32, 20), machine.cpu.mcause);
    try std.testing.expectEqual(@as(u32, 0), machine.cpu.mepc);
}
