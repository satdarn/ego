//! General-purpose registers for Ego ISA 0.1.

const std = @import("std");

/// A general-purpose register. `r0` is a normal enum value here; the ISA
/// hardwires it to zero at execution time.
pub const Reg = enum(u4) {
    r0 = 0,
    r1,
    r2,
    r3,
    r4,
    r5,
    r6,
    r7,
    r8,
    r9,
    r10,
    r11,
    r12,
    r13,
    r14,
    r15,

    /// The 4-bit encoding of this register.
    pub fn bits(self: Reg) u4 {
        return @backingInt(self);
    }

    /// The numeric name, `"r0"` through `"r15"`.
    pub fn name(self: Reg) []const u8 {
        return @tagName(self);
    }

    /// The ABI name, such as `"zero"`, `"ra"`, or `"sp"`.
    pub fn abiName(self: Reg) []const u8 {
        return abi_names[@backingInt(self)];
    }

    /// Parse a register name. Accepts numeric names (`"r5"`) and ABI names
    /// (`"a0"`). Returns `null` for anything else.
    pub fn parse(text: []const u8) ?Reg {
        if (text.len >= 2 and text[0] == 'r') {
            const value = std.fmt.parseInt(u8, text[1..], 10) catch null;
            if (value) |v| {
                if (v < 16) return @fromBackingInt(@as(u4, @intCast(v)));
            }
        }
        for (abi_names, 0..) |abi, i| {
            if (std.mem.eql(u8, text, abi)) {
                return @fromBackingInt(@as(u4, @intCast(i)));
            }
        }
        return null;
    }
};

/// ABI names indexed by register number.
pub const abi_names = [_][]const u8{
    "zero", "ra", "sp", "fp", "s0", "a0", "a1", "a2",
    "a3",   "a4", "a5", "t0", "t1", "t2", "s1", "s2",
};

test "numeric names" {
    try std.testing.expectEqualStrings("r0", Reg.r0.name());
    try std.testing.expectEqualStrings("r15", Reg.r15.name());
}

test "abi names" {
    try std.testing.expectEqualStrings("zero", Reg.r0.abiName());
    try std.testing.expectEqualStrings("ra", Reg.r1.abiName());
    try std.testing.expectEqualStrings("sp", Reg.r2.abiName());
    try std.testing.expectEqualStrings("s2", Reg.r15.abiName());
}

test "bits" {
    try std.testing.expectEqual(@as(u4, 0), Reg.r0.bits());
    try std.testing.expectEqual(@as(u4, 15), Reg.r15.bits());
}

test "parse numeric and abi names" {
    try std.testing.expectEqual(Reg.r0, Reg.parse("r0").?);
    try std.testing.expectEqual(Reg.r15, Reg.parse("r15").?);
    try std.testing.expectEqual(Reg.r5, Reg.parse("a0").?);
    try std.testing.expectEqual(Reg.r11, Reg.parse("t0").?);
    try std.testing.expectEqual(Reg.r1, Reg.parse("ra").?);
}

test "parse rejects bad input" {
    try std.testing.expect(Reg.parse("r16") == null);
    try std.testing.expect(Reg.parse("r") == null);
    try std.testing.expect(Reg.parse("") == null);
    try std.testing.expect(Reg.parse("nope") == null);
    try std.testing.expect(Reg.parse("R5") == null);
}
