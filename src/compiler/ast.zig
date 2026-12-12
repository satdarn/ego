//! Abstract syntax tree for Ego 0.1.
//!
//! Nodes are allocated in a compilation arena and are never freed
//! individually. Semantic passes annotate expression nodes in place with types
//! and resolution information used by the code generator.

const std = @import("std");
const types = @import("types.zig");

/// A parsed module.
pub const Program = struct {
    imports: []Import = &.{},
    decls: []*Decl = &.{},
};

/// `import "path" [as alias];`
pub const Import = struct {
    path: []const u8,
    alias: ?[]const u8,
    line: u32,
    column: u32,
};

/// A top-level declaration.
pub const Decl = struct {
    pub_: bool = false,
    name: []const u8,
    line: u32,
    column: u32,
    kind: Kind,

    /// Index assigned by the checker (function/global/type tables).
    decl_index: u32 = 0,
    /// Constant value for `const` declarations and enum variants.
    const_value: i64 = 0,
    /// True once a `const` declaration has been evaluated.
    const_ready: bool = false,
    /// Resolved type for declarations that introduce a type or value.
    resolved_type: ?*const types.Type = null,
    /// Assembly symbol for functions and globals.
    symbol_name: []const u8 = "",

    pub const Kind = union(enum) {
        const_: struct { ty: *TypeExpr, value: *Expr },
        type_alias: *TypeExpr,
        struct_: StructDecl,
        enum_: EnumDecl,
        fn_: FnDecl,
        global: GlobalDecl,
    };
};

pub const StructDecl = struct {
    fields: []FieldDecl = &.{},
};

pub const FieldDecl = struct {
    name: []const u8,
    ty: *TypeExpr,
    line: u32,
    column: u32,
};

pub const EnumDecl = struct {
    variants: []EnumVariant = &.{},
};

pub const EnumVariant = struct {
    name: []const u8,
    value: ?*Expr,
    line: u32,
    column: u32,
};

pub const Param = struct {
    name: []const u8,
    ty: *TypeExpr,
    line: u32,
    column: u32,
    resolved_type: ?*const types.Type = null,
};

pub const Local = struct {
    name: []const u8,
    ty: *const types.Type,
    mutable: bool,
    slot: u32 = 0,
    line: u32 = 0,
    column: u32 = 0,
};

pub const FnDecl = struct {
    params: []Param = &.{},
    ret: ?*TypeExpr = null,
    body: ?*Stmt = null,
    is_extern: bool = false,

    /// All locals and parameters, in declaration order.
    locals: []Local = &.{},
    /// Resolved return type (null means void).
    ret_type: ?*const types.Type = null,
    /// Resolved function type.
    func_type: ?*const types.Type = null,
};

pub const GlobalDecl = struct {
    mutable: bool,
    ty: *TypeExpr,
    init: ?*Expr,

    resolved_type: ?*const types.Type = null,
    symbol_name: []const u8 = "",
};

/// A syntactic type expression.
pub const TypeExpr = struct {
    kind: Kind,
    line: u32,
    column: u32,

    pub const Kind = union(enum) {
        primitive: types.Prim,
        named: []const []const u8,
        pointer: *TypeExpr,
        array: struct { len: *Expr, elem: *TypeExpr },
        func: struct { params: []*TypeExpr, ret: ?*TypeExpr },
    };
};

/// How a path or field expression resolved.
pub const Resolved = enum {
    none,
    local,
    global,
    function,
    constant,
    enum_variant,
    type_name,
    module,
    field,
};

/// An expression node, annotated by the checker.
pub const Expr = struct {
    kind: Kind,
    line: u32,
    column: u32,

    /// Inferred type, filled in by the checker.
    ty: ?*const types.Type = null,
    /// Resolution of an identifier or field expression.
    resolved: Resolved = .none,
    /// Index into the relevant table for the resolution.
    resolved_index: u32 = 0,
    /// Declaration a path resolved to, when applicable.
    resolved_decl: ?*Decl = null,
    /// Constant value for literal or const-folded expressions.
    const_value: i64 = 0,
    /// True when `const_value` is valid.
    const_known: bool = false,
    /// True when this integer literal has not yet been coerced to a concrete
    /// integer type.
    untyped: bool = false,
    /// True for a `null` literal whose pointer type is not yet known.
    untyped_null: bool = false,
    /// True when the checker knows this expression is an lvalue.
    is_lvalue: bool = false,
    /// Assembly symbol for functions and globals reached through a module path.
    symbol_name: []const u8 = "",
    /// Label of an interned string literal.
    string_label: []const u8 = "",
    /// Frame slot assigned by the code generator (positive distance below fp).
    temp: u32 = 0,

    pub const Kind = union(enum) {
        int_lit: i64,
        char_lit: u8,
        string_lit: []const u8,
        bool_lit: bool,
        null_lit,
        ident: []const u8,
        unary: struct { op: UnaryOp, operand: *Expr },
        binary: struct { op: BinaryOp, lhs: *Expr, rhs: *Expr },
        assign: struct { op: AssignOp, lhs: *Expr, rhs: *Expr },
        cast: struct { operand: *Expr, ty: *TypeExpr },
        call: struct { callee: *Expr, args: []*Expr },
        index: struct { base: *Expr, index: *Expr },
        field: struct { base: *Expr, name: []const u8, arrow: bool },
        deref: *Expr,
        addr_of: *Expr,
        sizeof: struct { ty: ?*TypeExpr, operand: ?*Expr },
        alignof: struct { ty: ?*TypeExpr, operand: ?*Expr },
        struct_lit: struct { path: []const []const u8, fields: []FieldInit },
    };
};

pub const FieldInit = struct {
    name: []const u8,
    value: *Expr,
    line: u32,
    column: u32,
};

pub const UnaryOp = enum { neg, not, bit_not };

pub const BinaryOp = enum {
    add,
    sub,
    mul,
    div,
    mod,
    shl,
    shr,
    lt,
    le,
    gt,
    ge,
    eq,
    ne,
    bit_and,
    bit_xor,
    bit_or,
    logical_and,
    logical_or,
};

pub const AssignOp = enum {
    assign,
    add,
    sub,
    mul,
    div,
    mod,
    bit_and,
    bit_or,
    bit_xor,
    shl,
    shr,
};

/// A statement node.
pub const Stmt = struct {
    kind: Kind,
    line: u32,
    column: u32,

    /// Local slot index for a `let` declaration.
    local_index: u32 = 0,

    pub const Kind = union(enum) {
        block: []*Stmt,
        let: struct { name: []const u8, mutable: bool, ty: ?*TypeExpr, init: ?*Expr },
        expr: *Expr,
        if_: struct { cond: *Expr, then: *Stmt, else_: ?*Stmt },
        while_: struct { cond: *Expr, body: *Stmt },
        for_: struct { init: ?*Stmt, cond: ?*Expr, step: ?*Expr, body: *Stmt },
        match: struct { value: *Expr, arms: []MatchArm },
        return_: ?*Expr,
        break_,
        continue_,
    };
};

pub const MatchArm = struct {
    /// Empty when this is the `else` arm.
    patterns: []*Expr,
    is_else: bool,
    body: *Stmt,
    line: u32,
    column: u32,
};

test "ast nodes are constructible" {
    var expr = Expr{ .kind = .{ .int_lit = 42 }, .line = 1, .column = 1 };
    try std.testing.expectEqual(@as(i64, 42), expr.kind.int_lit);
    expr.ty = &types.i32_type;
    try std.testing.expect(@as(*const types.Type, &types.i32_type) == expr.ty.?);
}
