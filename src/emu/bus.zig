//! Address bus, RAM, and memory-mapped device dispatch for the Ego emulator.

const std = @import("std");
const isa = @import("ego_isa");
const devices = @import("devices.zig");

/// Errors returned by bus accesses. The CPU turns these into access faults.
pub const AccessError = error{AccessFault};

/// The machine's physical address space.
pub const Bus = struct {
    allocator: std.mem.Allocator,
    ram: []u8,
    uart: devices.Uart = .{},
    timer: devices.Timer = .{},
    block: devices.BlockDevice = .{},
    poweroff_requested: bool = false,

    pub fn init(allocator: std.mem.Allocator, ram_size: usize) !Bus {
        const ram = try allocator.alloc(u8, ram_size);
        @memset(ram, 0);
        return .{
            .allocator = allocator,
            .ram = ram,
        };
    }

    pub fn deinit(self: *Bus) void {
        self.allocator.free(self.ram);
    }

    pub fn ramTop(self: Bus) u32 {
        return isa.memory.ram_base + @as(u32, @intCast(self.ram.len));
    }

    pub fn resetDevices(self: *Bus) void {
        self.uart.reset();
        self.timer.reset();
        self.block.reset();
        self.poweroff_requested = false;
    }

    pub fn tick(self: *Bus) void {
        self.timer.tick();
    }

    /// Interrupt bits currently asserted by devices (timer, UART, block).
    pub fn devicePending(self: Bus) u32 {
        var bits: u32 = 0;
        if (self.timer.pending()) bits |= 1 << 0;
        if (self.uart.pending()) bits |= 1 << 1;
        if (self.block.pending()) bits |= 1 << 2;
        return bits;
    }

    /// Called when the CPU acknowledges an interrupt. Edge-triggered devices
    /// clear their pending condition here; level-triggered devices keep
    /// asserting until software clears the underlying state.
    pub fn ackInterrupt(self: *Bus, cause: isa.Cause) void {
        switch (cause) {
            .block => self.block.irq_pending = false,
            else => {},
        }
    }

    /// Fetch one 32-bit instruction word. Instruction fetch is RAM-only.
    pub fn fetch(self: *Bus, addr: u32) AccessError!u32 {
        const end = @as(u64, addr) + 4;
        if (end > self.ram.len) return error.AccessFault;
        return loadLE(self.ram[@intCast(addr)..], 4);
    }

    pub fn read(self: *Bus, addr: u32, width: u8) AccessError!u32 {
        if (width == 0 or width > 4) return error.AccessFault;
        const end = @as(u64, addr) + width;
        if (end <= self.ram.len) {
            return loadLE(self.ram[@intCast(addr)..], width);
        }
        return self.readMmio(addr, width);
    }

    pub fn write(self: *Bus, addr: u32, width: u8, value: u32) AccessError!void {
        if (width == 0 or width > 4) return error.AccessFault;
        const end = @as(u64, addr) + width;
        if (end <= self.ram.len) {
            storeLE(self.ram[@intCast(addr)..], width, value);
            return;
        }
        return self.writeMmio(addr, width, value);
    }

    fn readMmio(self: *Bus, addr: u32, width: u8) AccessError!u32 {
        const m = isa.memory;
        if (addr >= m.uart_base and addr < m.uart_base + 0x100) {
            return self.readUart(addr - m.uart_base, width);
        }
        if (addr >= m.timer_base and addr < m.timer_base + 0x100) {
            return self.readTimer(addr - m.timer_base, width);
        }
        if (addr >= m.block_base and addr < m.block_base + 0x100) {
            return self.readBlock(addr - m.block_base, width);
        }
        if (addr >= m.poweroff and addr < m.poweroff + 4) {
            _ = registerAccess(addr - m.poweroff, width) orelse return error.AccessFault;
            return 0;
        }
        return error.AccessFault;
    }

    fn writeMmio(self: *Bus, addr: u32, width: u8, value: u32) AccessError!void {
        const m = isa.memory;
        if (addr >= m.uart_base and addr < m.uart_base + 0x100) {
            return self.writeUart(addr - m.uart_base, width, value);
        }
        if (addr >= m.timer_base and addr < m.timer_base + 0x100) {
            return self.writeTimer(addr - m.timer_base, width, value);
        }
        if (addr >= m.block_base and addr < m.block_base + 0x100) {
            return self.writeBlock(addr - m.block_base, width, value);
        }
        if (addr >= m.poweroff and addr < m.poweroff + 4) {
            const access = registerAccess(addr - m.poweroff, width) orelse return error.AccessFault;
            const written = merge(0, value, access.shift, width);
            if (written == 1) self.poweroff_requested = true;
            return;
        }
        return error.AccessFault;
    }

    fn readUart(self: *Bus, offset: u32, width: u8) AccessError!u32 {
        const access = registerAccess(offset, width) orelse return error.AccessFault;
        const full: u32 = switch (access.index) {
            0 => if (self.uart.popRx()) |byte| byte else 0,
            1 => 0,
            2 => self.uart.status(),
            3 => self.uart.ctrl,
            else => return error.AccessFault,
        };
        return extract(full, access.shift, width);
    }

    fn writeUart(self: *Bus, offset: u32, width: u8, value: u32) AccessError!void {
        const access = registerAccess(offset, width) orelse return error.AccessFault;
        switch (access.index) {
            0 => {},
            1 => self.uart.transmit(@truncate(value & 0xFF)),
            2 => {},
            3 => self.uart.ctrl = merge(self.uart.ctrl, value, access.shift, width) & 1,
            else => return error.AccessFault,
        }
    }

    fn readTimer(self: *Bus, offset: u32, width: u8) AccessError!u32 {
        const access = registerAccess(offset, width) orelse return error.AccessFault;
        const full: u32 = switch (access.index) {
            0 => self.timer.count,
            1 => self.timer.compare,
            2 => self.timer.ctrl,
            3 => self.timer.status,
            else => return error.AccessFault,
        };
        return extract(full, access.shift, width);
    }

    fn writeTimer(self: *Bus, offset: u32, width: u8, value: u32) AccessError!void {
        const access = registerAccess(offset, width) orelse return error.AccessFault;
        switch (access.index) {
            0 => {},
            1 => self.timer.setCompare(merge(self.timer.compare, value, access.shift, width)),
            2 => self.timer.ctrl = merge(self.timer.ctrl, value, access.shift, width) & 0x7,
            3 => {
                const bits = (value & widthMask(width)) << access.shift;
                self.timer.status &= ~(bits & 1);
            },
            else => return error.AccessFault,
        }
    }

    fn readBlock(self: *Bus, offset: u32, width: u8) AccessError!u32 {
        const access = registerAccess(offset, width) orelse return error.AccessFault;
        const full: u32 = switch (access.index) {
            0 => self.block.status,
            1 => self.block.sector,
            2 => self.block.count,
            3 => self.block.addr,
            4 => 0,
            5 => self.block.irq_enable,
            6 => self.block.capacity(),
            else => return error.AccessFault,
        };
        return extract(full, access.shift, width);
    }

    fn writeBlock(self: *Bus, offset: u32, width: u8, value: u32) AccessError!void {
        const access = registerAccess(offset, width) orelse return error.AccessFault;
        switch (access.index) {
            0 => {},
            1 => self.block.sector = merge(self.block.sector, value, access.shift, width),
            2 => self.block.count = merge(self.block.count, value, access.shift, width),
            3 => self.block.addr = merge(self.block.addr, value, access.shift, width),
            4 => self.startBlockCommand(value & 0xFF),
            5 => self.block.irq_enable = merge(self.block.irq_enable, value, access.shift, width) & 1,
            6 => {},
            else => return error.AccessFault,
        }
    }

    fn startBlockCommand(self: *Bus, command: u32) void {
        self.block.status = 0;
        if (command != 0 and command != 1) {
            self.block.status = (1 << 1) | (1 << 2);
            return;
        }

        const total64 = @as(u64, self.block.count) * devices.BlockDevice.sector_size;
        const offset64 = @as(u64, self.block.sector) * devices.BlockDevice.sector_size;
        const addr64 = @as(u64, self.block.addr);
        if (offset64 + total64 > self.block.backing.len or addr64 + total64 > self.ram.len) {
            self.block.status = (1 << 1) | (1 << 2);
            return;
        }

        const total: usize = @intCast(total64);
        const offset: usize = @intCast(offset64);
        const addr: usize = @intCast(addr64);
        if (command == 0) {
            @memcpy(self.ram[addr..][0..total], self.block.backing[offset..][0..total]);
        } else {
            @memcpy(self.block.backing[offset..][0..total], self.ram[addr..][0..total]);
        }
        self.block.status = 1 << 2;
        if ((self.block.irq_enable & 1) != 0) self.block.irq_pending = true;
    }
};

const RegisterAccess = struct {
    index: u32,
    shift: u5,
};

fn registerAccess(offset: u32, width: u8) ?RegisterAccess {
    if (width == 0 or width > 4) return null;
    const within = offset & 3;
    if (within + width > 4) return null;
    return .{
        .index = offset >> 2,
        .shift = @intCast(within * 8),
    };
}

fn widthMask(width: u8) u32 {
    return switch (width) {
        1 => 0xFF,
        2 => 0xFFFF,
        4 => 0xFFFF_FFFF,
        else => 0,
    };
}

fn extract(value: u32, shift: u5, width: u8) u32 {
    return (value >> shift) & widthMask(width);
}

fn merge(old: u32, value: u32, shift: u5, width: u8) u32 {
    const mask = widthMask(width) << shift;
    return (old & ~mask) | ((value & widthMask(width)) << shift);
}

fn loadLE(bytes: []const u8, width: u8) u32 {
    var value: u32 = 0;
    var i: u8 = 0;
    while (i < width) : (i += 1) {
        value |= @as(u32, bytes[i]) << @as(u5, @intCast(i * 8));
    }
    return value;
}

fn storeLE(bytes: []u8, width: u8, value: u32) void {
    var i: u8 = 0;
    while (i < width) : (i += 1) {
        bytes[i] = @truncate(value >> @as(u5, @intCast(i * 8)));
    }
}

test "ram load and store are little endian" {
    var bus = try Bus.init(std.testing.allocator, 1024);
    defer bus.deinit();
    try bus.write(0x10, 4, 0x1234_5678);
    try std.testing.expectEqual(@as(u32, 0x1234_5678), try bus.read(0x10, 4));
    try std.testing.expectEqual(@as(u32, 0x78), try bus.read(0x10, 1));
    try std.testing.expectEqual(@as(u32, 0x5678), try bus.read(0x10, 2));
}

test "unmapped access faults" {
    var bus = try Bus.init(std.testing.allocator, 1024);
    defer bus.deinit();
    try std.testing.expectError(error.AccessFault, bus.read(0x1000_0000, 4));
    try std.testing.expectError(error.AccessFault, bus.fetch(0x1000));
}
