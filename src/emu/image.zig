//! EGOEXE header validation and memory layout.

const std = @import("std");

pub const magic = [_]u8{ 'E', 'G', 'O', 'E', 'X', 'E', 0, 0 };
pub const version: u32 = 1;
pub const header_size: u32 = 64;

pub const flag_exec: u32 = 1 << 0;
pub const flag_debug: u32 = 1 << 1;
pub const flag_kernel: u32 = 1 << 2;
pub const flag_static: u32 = 1 << 3;

pub const Header = struct {
    version: u32,
    flags: u32,
    entry: u32,
    text_offset: u32,
    text_size: u32,
    data_offset: u32,
    data_size: u32,
    bss_size: u32,
    stack_size: u32,
    sym_offset: u32,
    sym_size: u32,
    sym_count: u32,
};

/// Checked in-memory layout for a loaded image.
pub const Layout = struct {
    data_start: u32,
    bss_start: u32,
    image_end: u32,
};

pub const ParseError = error{InvalidImage};

pub fn isEgoxe(bytes: []const u8) bool {
    if (bytes.len < magic.len) return false;
    return std.mem.eql(u8, bytes[0..magic.len], &magic);
}

pub fn parse(bytes: []const u8) ParseError!Header {
    if (bytes.len < header_size) return error.InvalidImage;
    if (!std.mem.eql(u8, bytes[0..magic.len], &magic)) return error.InvalidImage;

    const header = Header{
        .version = readU32(bytes, 8),
        .flags = readU32(bytes, 12),
        .entry = readU32(bytes, 16),
        .text_offset = readU32(bytes, 20),
        .text_size = readU32(bytes, 24),
        .data_offset = readU32(bytes, 28),
        .data_size = readU32(bytes, 32),
        .bss_size = readU32(bytes, 36),
        .stack_size = readU32(bytes, 40),
        .sym_offset = readU32(bytes, 44),
        .sym_size = readU32(bytes, 48),
        .sym_count = readU32(bytes, 52),
    };

    for (bytes[56..64]) |byte| {
        if (byte != 0) return error.InvalidImage;
    }
    if (header.version != version) return error.InvalidImage;
    if ((header.flags & ~@as(u32, 0xF)) != 0) return error.InvalidImage;
    if ((header.flags & (flag_exec | flag_kernel)) == 0) return error.InvalidImage;
    if ((header.entry & 3) != 0) return error.InvalidImage;
    if (header.text_size == 0) return error.InvalidImage;

    if (!rangeWithin(header.text_offset, header.text_size, bytes.len)) return error.InvalidImage;
    if (!rangeWithin(header.data_offset, header.data_size, bytes.len)) return error.InvalidImage;

    if (header.sym_count != 0) {
        if (header.sym_offset == 0 or header.sym_size == 0) return error.InvalidImage;
        if (!rangeWithin(header.sym_offset, header.sym_size, bytes.len)) return error.InvalidImage;
        if (@as(u64, header.sym_count) * 16 > header.sym_size) return error.InvalidImage;
    } else if (header.sym_size != 0) {
        return error.InvalidImage;
    }

    return header;
}

/// Compute the memory layout for a load base of zero.
pub fn layout(header: Header) !Layout {
    const data_start = try alignUp(header.text_size, 8);
    const bss_start = try alignUp(@as(u64, data_start) + header.data_size, 8);
    const image_end = try alignUp(@as(u64, bss_start) + header.bss_size, 8);
    return .{
        .data_start = data_start,
        .bss_start = @intCast(bss_start),
        .image_end = @intCast(image_end),
    };
}

fn alignUp(value: u64, alignment: u64) !u32 {
    const remainder = value % alignment;
    const aligned = if (remainder == 0) value else value + (alignment - remainder);
    if (aligned > std.math.maxInt(u32)) return error.ImageTooLarge;
    return @intCast(aligned);
}

fn rangeWithin(offset: u32, size: u32, limit: usize) bool {
    return @as(u64, offset) + size <= limit;
}

fn readU32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

test "isEgoxe checks the magic" {
    try std.testing.expect(!isEgoxe("EGO"));
    try std.testing.expect(!isEgoxe("not an image"));
    var bytes: [64]u8 = @splat(0);
    @memcpy(bytes[0..magic.len], &magic);
    try std.testing.expect(isEgoxe(&bytes));
}
