//! Memory-mapped devices for the Ego emulator.

const std = @import("std");

/// A callback that receives bytes transmitted by the UART.
pub const ByteSink = struct {
    context: ?*anyopaque = null,
    writeFn: *const fn (context: ?*anyopaque, byte: u8) void,

    pub fn write(self: ByteSink, byte: u8) void {
        self.writeFn(self.context, byte);
    }
};

/// UART model: a receive queue, a transmit sink, and the control/status bits.
pub const Uart = struct {
    pub const rx_capacity = 4096;

    rx_buffer: [rx_capacity]u8 = undefined,
    rx_head: usize = 0,
    rx_tail: usize = 0,
    rx_overrun: bool = false,
    ctrl: u32 = 0,
    tx_sink: ?ByteSink = null,

    pub fn reset(self: *Uart) void {
        self.rx_head = 0;
        self.rx_tail = 0;
        self.rx_overrun = false;
        self.ctrl = 0;
    }

    pub fn rxReady(self: Uart) bool {
        return self.rx_head != self.rx_tail;
    }

    pub fn pushRx(self: *Uart, byte: u8) void {
        const next = (self.rx_tail + 1) % rx_capacity;
        if (next == self.rx_head) {
            self.rx_overrun = true;
            return;
        }
        self.rx_buffer[self.rx_tail] = byte;
        self.rx_tail = next;
    }

    pub fn popRx(self: *Uart) ?u8 {
        if (self.rx_head == self.rx_tail) return null;
        const byte = self.rx_buffer[self.rx_head];
        self.rx_head = (self.rx_head + 1) % rx_capacity;
        return byte;
    }

    pub fn status(self: Uart) u32 {
        var value: u32 = 1 << 1; // TX is always ready.
        if (self.rxReady()) value |= 1 << 0;
        if (self.rx_overrun) value |= 1 << 2;
        return value;
    }

    pub fn transmit(self: Uart, byte: u8) void {
        if (self.tx_sink) |sink| sink.write(byte);
    }

    pub fn pending(self: Uart) bool {
        return (self.ctrl & 1) != 0 and self.rxReady();
    }
};

/// Free-running timer with compare/match and one-shot or periodic operation.
pub const Timer = struct {
    count: u32 = 0,
    compare: u32 = 0,
    ctrl: u32 = 0,
    status: u32 = 0,
    period: u32 = 0,

    pub fn reset(self: *Timer) void {
        self.* = .{};
    }

    pub fn setCompare(self: *Timer, value: u32) void {
        self.compare = value;
        self.period = value -% self.count;
    }

    pub fn tick(self: *Timer) void {
        if ((self.ctrl & 1) == 0) return;
        self.count +%= 1;
        if (self.count == self.compare) {
            self.status |= 1;
            if ((self.ctrl & 2) != 0) {
                self.compare +%= self.period;
            } else {
                self.ctrl &= ~@as(u32, 1);
            }
        }
    }

    pub fn pending(self: Timer) bool {
        return (self.ctrl & 4) != 0 and (self.status & 1) != 0;
    }
};

/// Block device backed by a byte slice of 512-byte sectors.
pub const BlockDevice = struct {
    pub const sector_size = 512;

    backing: []u8 = &.{},
    status: u32 = 0,
    sector: u32 = 0,
    count: u32 = 0,
    addr: u32 = 0,
    irq_enable: u32 = 0,
    irq_pending: bool = false,

    pub fn reset(self: *BlockDevice) void {
        self.status = 0;
        self.sector = 0;
        self.count = 0;
        self.addr = 0;
        self.irq_enable = 0;
        self.irq_pending = false;
    }

    pub fn capacity(self: BlockDevice) u32 {
        return @intCast(self.backing.len / sector_size);
    }

    pub fn pending(self: BlockDevice) bool {
        return self.irq_pending and (self.irq_enable & 1) != 0;
    }
};

test "uart receive queue and status" {
    var uart = Uart{};
    try std.testing.expect(!uart.rxReady());
    uart.pushRx('A');
    try std.testing.expect(uart.rxReady());
    try std.testing.expectEqual(@as(u32, 1 | 2), uart.status());
    try std.testing.expectEqual(@as(?u8, 'A'), uart.popRx());
    try std.testing.expect(!uart.rxReady());
}

test "timer one-shot match and pending" {
    var timer = Timer{};
    timer.setCompare(2);
    timer.ctrl = 1 | 4;
    timer.tick();
    try std.testing.expectEqual(@as(u32, 1), timer.count);
    try std.testing.expect(!timer.pending());
    timer.tick();
    try std.testing.expectEqual(@as(u32, 1), timer.status);
    try std.testing.expect(timer.pending());
    try std.testing.expectEqual(@as(u32, 4), timer.ctrl);
}
