//! EGOEXE executable image writer and validator.

const std = @import("std");
const assembler = @import("assembler.zig");
const symbol = @import("symbol.zig");

/// The eight-byte EGOEXE magic, `"EGOEXE\0\0"`.
pub const magic = [_]u8{ 'E', 'G', 'O', 'E', 'X', 'E', 0, 0 };

/// Current EGOEXE format version.
pub const version: u32 = 1;

/// Header size in bytes.
pub const header_size: u32 = 64;

/// Symbol entry size in bytes.
pub const symbol_entry_size: u32 = 16;

/// Image flags.
pub const flag_exec: u32 = 1 << 0;
pub const flag_debug: u32 = 1 << 1;
pub const flag_kernel: u32 = 1 << 2;
pub const flag_static: u32 = 1 << 3;

/// A validated EGOEXE header.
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

/// Options for writing an EGOEXE image.
pub const WriteOptions = struct {
    /// Emit a kernel image instead of a user executable.
    kernel: bool = true,
    /// Include the symbol and string tables and set the DEBUG flag.
    include_symbols: bool = true,
    /// Minimum stack size requested by the image.
    stack_size: u32 = 4096,
};

/// Errors produced while parsing an EGOEXE image.
pub const ParseError = error{InvalidImage};

/// Whether `bytes` begins with the EGOEXE magic.
pub fn isEgoxe(bytes: []const u8) bool {
    if (bytes.len < magic.len) return false;
    return std.mem.eql(u8, bytes[0..magic.len], &magic);
}

/// Validate an EGOEXE image and return its header.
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
        const entries_size = @as(u64, header.sym_count) * symbol_entry_size;
        if (entries_size > header.sym_size) return error.InvalidImage;
    } else if (header.sym_size != 0) {
        return error.InvalidImage;
    }

    return header;
}

/// Serialize an assembled program as an EGOEXE image.
pub fn write(
    allocator: std.mem.Allocator,
    assembly: *const assembler.Assembly,
    options: WriteOptions,
) ![]u8 {
    const text_size: u32 = @intCast(assembly.text.len);
    const data_size: u32 = @intCast(assembly.data.len);
    const bss_size = assembly.bss_size;

    var name_offsets = std.ArrayList(u32).empty;
    defer name_offsets.deinit(allocator);
    var string_table = std.ArrayList(u8).empty;
    defer string_table.deinit(allocator);

    const include_symbols = options.include_symbols and assembly.symbols.len > 0;
    if (include_symbols) {
        for (assembly.symbols) |sym| {
            try name_offsets.append(allocator, @intCast(string_table.items.len));
            try string_table.appendSlice(allocator, sym.name);
            try string_table.append(allocator, 0);
        }
    }

    const sym_count: u32 = if (include_symbols) @intCast(assembly.symbols.len) else 0;
    const entries_size: u32 = sym_count * symbol_entry_size;
    const sym_size: u32 = if (include_symbols) entries_size + @as(u32, @intCast(string_table.items.len)) else 0;

    const text_offset: u32 = header_size;
    const data_offset = try alignUp(@as(u64, text_offset) + text_size, 8);
    const sym_offset: u32 = if (include_symbols) try alignUp(@as(u64, data_offset) + data_size, 8) else 0;
    const total: u32 = if (include_symbols) sym_offset + sym_size else data_offset + data_size;

    const bytes = try allocator.alloc(u8, total);
    @memset(bytes, 0);

    @memcpy(bytes[0..magic.len], &magic);
    writeU32(bytes, 8, version);
    var flags: u32 = flag_static;
    flags |= if (options.kernel) flag_kernel else flag_exec;
    if (include_symbols) flags |= flag_debug;
    writeU32(bytes, 12, flags);
    writeU32(bytes, 16, assembly.entry);
    writeU32(bytes, 20, text_offset);
    writeU32(bytes, 24, text_size);
    writeU32(bytes, 28, data_offset);
    writeU32(bytes, 32, data_size);
    writeU32(bytes, 36, bss_size);
    writeU32(bytes, 40, options.stack_size);
    writeU32(bytes, 44, sym_offset);
    writeU32(bytes, 48, sym_size);
    writeU32(bytes, 52, sym_count);
    // Bytes 56..64 are reserved and remain zero.

    @memcpy(bytes[text_offset..][0..assembly.text.len], assembly.text);
    @memcpy(bytes[data_offset..][0..assembly.data.len], assembly.data);

    if (include_symbols) {
        const table_start = sym_offset + entries_size;
        for (assembly.symbols, 0..) |sym, i| {
            const entry = sym_offset + @as(u32, @intCast(i * symbol_entry_size));
            writeU32(bytes, entry + 0, name_offsets.items[i]);
            writeU32(bytes, entry + 4, sym.value);
            writeU32(bytes, entry + 8, sym.size);
            writeU16(bytes, entry + 12, @as(u16, @backingInt(sym.type)));
            const sym_flags: u16 = if (sym.global) 1 else 2;
            writeU16(bytes, entry + 14, sym_flags);
        }
        @memcpy(bytes[table_start..][0..string_table.items.len], string_table.items);
    }

    return bytes;
}

fn alignUp(value: u64, alignment: u64) !u32 {
    const remainder = value % alignment;
    const aligned = if (remainder == 0) value else value + (alignment - remainder);
    if (aligned > std.math.maxInt(u32)) return error.ImageTooLarge;
    return @intCast(aligned);
}

fn rangeWithin(offset: u32, size: u32, limit: usize) bool {
    const end = @as(u64, offset) + size;
    return end <= limit;
}

fn readU32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn writeU32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn writeU16(bytes: []u8, offset: usize, value: u16) void {
    std.mem.writeInt(u16, bytes[offset..][0..2], value, .little);
}

test "parse rejects short and malformed images" {
    try std.testing.expectError(error.InvalidImage, parse("EGO"));
    var bytes: [64]u8 = @splat(0);
    @memcpy(bytes[0..magic.len], &magic);
    try std.testing.expectError(error.InvalidImage, parse(&bytes));
}

test "symbol type enum matches the format" {
    try std.testing.expectEqual(@as(u16, 0), @as(u16, @backingInt(symbol.SymbolType.none)));
    try std.testing.expectEqual(@as(u16, 1), @as(u16, @backingInt(symbol.SymbolType.func)));
    try std.testing.expectEqual(@as(u16, 2), @as(u16, @backingInt(symbol.SymbolType.object)));
    try std.testing.expectEqual(@as(u16, 3), @as(u16, @backingInt(symbol.SymbolType.section)));
}
