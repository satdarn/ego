//! Ego type representation and layout.
//!
//! Types are immutable once constructed. Primitive types are singletons;
//! aggregate, pointer, array, and function types are allocated in the
//! compilation arena. Pointer identity is used for named aggregates, while
//! `same` compares structural types.

const std = @import("std");

/// Kinds of Ego types.
pub const Kind = enum {
    void,
    bool,
    char,
    int,
    pointer,
    array,
    struct_,
    enum_,
    func,
};

/// Primitive type names.
pub const Prim = enum {
    i8,
    i16,
    i32,
    i64,
    u8,
    u16,
    u32,
    u64,
    usize,
    isize,
    bool,
    char,
    void,
};

/// A struct field after layout.
pub const Field = struct {
    name: []const u8,
    ty: *const Type,
    offset: u32 = 0,
};

/// An enum variant.
pub const Variant = struct {
    name: []const u8,
    value: i64,
};

/// A resolved Ego type.
pub const Type = struct {
    kind: Kind,
    /// Size in bytes.
    size: u32 = 0,
    /// Natural alignment in bytes.
    alignment: u32 = 1,
    /// Integer width in bits (ints only).
    bits: u16 = 0,
    /// Whether an integer type is signed.
    signed: bool = false,
    /// Pointee or array element type.
    elem: ?*const Type = null,
    /// Array length.
    array_len: u32 = 0,
    /// Struct fields in declaration order.
    fields: []Field = &.{},
    /// Function parameter types.
    params: []*const Type = &.{},
    /// Function return type (null means void).
    ret: ?*const Type = null,
    /// Enum variants.
    variants: []Variant = &.{},
    /// Source-level name for diagnostics.
    name: []const u8 = "",
};

pub const void_type = Type{ .kind = .void, .size = 0, .alignment = 1, .name = "void" };
pub const bool_type = Type{ .kind = .bool, .size = 1, .alignment = 1, .name = "bool" };
pub const char_type = Type{ .kind = .char, .size = 1, .alignment = 1, .name = "char" };
pub const i8_type = Type{ .kind = .int, .size = 1, .alignment = 1, .bits = 8, .signed = true, .name = "i8" };
pub const i16_type = Type{ .kind = .int, .size = 2, .alignment = 2, .bits = 16, .signed = true, .name = "i16" };
pub const i32_type = Type{ .kind = .int, .size = 4, .alignment = 4, .bits = 32, .signed = true, .name = "i32" };
pub const i64_type = Type{ .kind = .int, .size = 8, .alignment = 8, .bits = 64, .signed = true, .name = "i64" };
pub const u8_type = Type{ .kind = .int, .size = 1, .alignment = 1, .bits = 8, .signed = false, .name = "u8" };
pub const u16_type = Type{ .kind = .int, .size = 2, .alignment = 2, .bits = 16, .signed = false, .name = "u16" };
pub const u32_type = Type{ .kind = .int, .size = 4, .alignment = 4, .bits = 32, .signed = false, .name = "u32" };
pub const u64_type = Type{ .kind = .int, .size = 8, .alignment = 8, .bits = 64, .signed = false, .name = "u64" };
pub const usize_type = Type{ .kind = .int, .size = 4, .alignment = 4, .bits = 32, .signed = false, .name = "usize" };
pub const isize_type = Type{ .kind = .int, .size = 4, .alignment = 4, .bits = 32, .signed = true, .name = "isize" };

/// Resolve a primitive type name.
pub fn primitive(name: []const u8) ?*const Type {
    if (std.mem.eql(u8, name, "void")) return &void_type;
    if (std.mem.eql(u8, name, "bool")) return &bool_type;
    if (std.mem.eql(u8, name, "char")) return &char_type;
    if (std.mem.eql(u8, name, "i8")) return &i8_type;
    if (std.mem.eql(u8, name, "i16")) return &i16_type;
    if (std.mem.eql(u8, name, "i32")) return &i32_type;
    if (std.mem.eql(u8, name, "i64")) return &i64_type;
    if (std.mem.eql(u8, name, "u8")) return &u8_type;
    if (std.mem.eql(u8, name, "u16")) return &u16_type;
    if (std.mem.eql(u8, name, "u32")) return &u32_type;
    if (std.mem.eql(u8, name, "u64")) return &u64_type;
    if (std.mem.eql(u8, name, "usize")) return &usize_type;
    if (std.mem.eql(u8, name, "isize")) return &isize_type;
    return null;
}

/// Construct a pointer type.
pub fn pointer(allocator: std.mem.Allocator, elem: *const Type) !*const Type {
    const ty = try allocator.create(Type);
    ty.* = .{
        .kind = .pointer,
        .size = 4,
        .alignment = 4,
        .elem = elem,
        .name = "pointer",
    };
    return ty;
}

/// Construct an array type.
pub fn array(allocator: std.mem.Allocator, elem: *const Type, len: u32) !*const Type {
    const ty = try allocator.create(Type);
    ty.* = .{
        .kind = .array,
        .size = elem.size * len,
        .alignment = elem.alignment,
        .elem = elem,
        .array_len = len,
        .name = "array",
    };
    return ty;
}

/// Construct a function type.
pub fn function(
    allocator: std.mem.Allocator,
    params: []*const Type,
    ret: ?*const Type,
) !*const Type {
    const ty = try allocator.create(Type);
    ty.* = .{
        .kind = .func,
        .size = 4,
        .alignment = 4,
        .params = params,
        .ret = ret,
        .name = "function",
    };
    return ty;
}

/// Whether `ty` is a signed or unsigned integer.
pub fn isInteger(ty: *const Type) bool {
    return ty.kind == .int or ty.kind == .enum_;
}

/// Whether `ty` is a type that occupies a machine register (not an aggregate).
pub fn isScalar(ty: *const Type) bool {
    return switch (ty.kind) {
        .void, .array, .struct_ => false,
        else => true,
    };
}

/// Whether `ty` is an aggregate (struct or array).
pub fn isAggregate(ty: *const Type) bool {
    return ty.kind == .struct_ or ty.kind == .array;
}

/// Structural type equality.
pub fn same(a: *const Type, b: *const Type) bool {
    if (a == b) return true;
    if (a.kind != b.kind) return false;
    return switch (a.kind) {
        .void, .bool, .char => true,
        .int => a.bits == b.bits and a.signed == b.signed,
        .enum_ => a == b,
        .struct_ => a == b,
        .pointer => same(a.elem.?, b.elem.?),
        .array => a.array_len == b.array_len and same(a.elem.?, b.elem.?),
        .func => blk: {
            if (a.params.len != b.params.len) break :blk false;
            for (a.params, b.params) |x, y| {
                if (!same(x, y)) break :blk false;
            }
            if ((a.ret == null) != (b.ret == null)) break :blk false;
            if (a.ret) |r| {
                if (!same(r, b.ret.?)) break :blk false;
            }
            break :blk true;
        },
    };
}

/// Whether a value of type `from` may be used where `to` is expected without a
/// cast. Only exact matches and `*T -> *void` and `null` (handled separately)
/// are allowed; integer widening is handled at literal typing time.
pub fn assignable(from: *const Type, to: *const Type) bool {
    if (same(from, to)) return true;
    if (from.kind == .pointer and to.kind == .pointer) {
        if (to.elem.?.kind == .void) return true;
    }
    return false;
}

/// Round `value` up to the next multiple of `alignment`.
pub fn alignUp(value: u32, alignment: u32) u32 {
    if (alignment <= 1) return value;
    const remainder = value % alignment;
    if (remainder == 0) return value;
    return value + (alignment - remainder);
}

/// Assign offsets and size to a struct's fields. `fields` must be mutable.
pub fn layoutStruct(fields: []Field) void {
    var offset: u32 = 0;
    for (fields) |*field| {
        offset = alignUp(offset, field.ty.alignment);
        field.offset = offset;
        offset += field.ty.size;
    }
}

/// Compute the (size, alignment) of a struct from its laid-out fields.
pub fn structSizeAlign(fields: []const Field) struct { size: u32, alignment: u32 } {
    var offset: u32 = 0;
    var max_align: u32 = 1;
    for (fields) |field| {
        offset = alignUp(offset, field.ty.alignment);
        offset += field.ty.size;
        if (field.ty.alignment > max_align) max_align = field.ty.alignment;
    }
    return .{ .size = alignUp(offset, max_align), .alignment = max_align };
}

test "primitive sizes and alignment" {
    try std.testing.expectEqual(@as(u32, 4), i32_type.size);
    try std.testing.expectEqual(@as(u32, 8), i64_type.size);
    try std.testing.expectEqual(@as(u32, 1), u8_type.size);
    try std.testing.expect(same(&i32_type, &i32_type));
    try std.testing.expect(!same(&i32_type, &u32_type));
}

test "struct layout pads to natural alignment" {
    var fields = [_]Field{
        .{ .name = "a", .ty = &u8_type },
        .{ .name = "b", .ty = &i32_type },
    };
    layoutStruct(&fields);
    try std.testing.expectEqual(@as(u32, 0), fields[0].offset);
    try std.testing.expectEqual(@as(u32, 4), fields[1].offset);
    const info = structSizeAlign(&fields);
    try std.testing.expectEqual(@as(u32, 8), info.size);
    try std.testing.expectEqual(@as(u32, 4), info.alignment);
}
