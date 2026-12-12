//! Physical memory-map constants from the Ego ISA specification.

const std = @import("std");

pub const ram_base: u32 = 0x0000_0000;
pub const ram_size: u32 = 64 * 1024 * 1024;
pub const ram_top: u32 = ram_base + ram_size;

pub const uart_base: u32 = 0xFFFF_0000;
pub const uart_rx: u32 = uart_base + 0x00;
pub const uart_tx: u32 = uart_base + 0x04;
pub const uart_status: u32 = uart_base + 0x08;
pub const uart_ctrl: u32 = uart_base + 0x0C;

pub const timer_base: u32 = 0xFFFF_0100;
pub const timer_count: u32 = timer_base + 0x00;
pub const timer_compare: u32 = timer_base + 0x04;
pub const timer_ctrl: u32 = timer_base + 0x08;
pub const timer_status: u32 = timer_base + 0x0C;

pub const block_base: u32 = 0xFFFF_0200;
pub const block_status: u32 = block_base + 0x00;
pub const block_sector: u32 = block_base + 0x04;
pub const block_count: u32 = block_base + 0x08;
pub const block_addr: u32 = block_base + 0x0C;
pub const block_cmd: u32 = block_base + 0x10;
pub const block_irq_enable: u32 = block_base + 0x14;
pub const block_capacity: u32 = block_base + 0x18;

pub const poweroff: u32 = 0xFFFF_0FFC;

test "ram bounds" {
    try std.testing.expectEqual(@as(u32, 0), ram_base);
    try std.testing.expectEqual(@as(u32, 0x0400_0000), ram_top);
}

test "device bases" {
    try std.testing.expectEqual(@as(u32, 0xFFFF_0000), uart_base);
    try std.testing.expectEqual(@as(u32, 0xFFFF_0100), timer_base);
    try std.testing.expectEqual(@as(u32, 0xFFFF_0200), block_base);
    try std.testing.expectEqual(@as(u32, 0xFFFF_0FFC), poweroff);
}
