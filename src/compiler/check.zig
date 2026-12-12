//! Name resolution, type checking, and constant evaluation for Ego 0.1.
//!
//! Each module is checked once, in dependency order. Imported modules must
//! already have been checked so their exported declarations have resolved
//! types and constant values. The checker annotates AST expression nodes in
//! place; code generation consumes only the annotated tree.

const std = @import("std");
const ast = @import("ast.zig");
const types = @import("types.zig");
const diagnostics = @import("diagnostics.zig");

/// A string literal interned by the checker and emitted by code generation.
pub const StringLiteral = struct {
    label: []const u8,
    bytes: []const u8,
};

/// What a module-level name refers to.
pub const SymbolKind = enum {
    function,
    global,
    constant,
    type_name,
    module,
};

/// A module-level binding.
pub const Symbol = struct {
    kind: SymbolKind,
    decl: ?*ast.Decl = null,
    ty: ?*const types.Type = null,
    module: ?*Module = null,
};

/// An imported module bound to a local alias.
pub const ImportBinding = struct {
    alias: []const u8,
    module: *Module,
};

/// A checked module.
pub const Module = struct {
    allocator: std.mem.Allocator,
    file: []const u8,
    path: []const u8,
    prefix: []const u8,
    is_root: bool,
    id: u32,
    program: *ast.Program,
    imports: std.ArrayListUnmanaged(ImportBinding) = .empty,
    symbols: std.StringHashMapUnmanaged(Symbol) = .empty,
    strings: std.ArrayListUnmanaged(StringLiteral) = .empty,
    string_map: std.StringHashMapUnmanaged(usize) = .empty,

    pub fn init(
        allocator: std.mem.Allocator,
        file: []const u8,
        path: []const u8,
        prefix: []const u8,
        is_root: bool,
        id: u32,
        program: *ast.Program,
    ) Module {
        return .{
            .allocator = allocator,
            .file = file,
            .path = path,
            .prefix = prefix,
            .is_root = is_root,
            .id = id,
            .program = program,
        };
    }

    pub fn lookup(self: *Module, name: []const u8) ?Symbol {
        return self.symbols.get(name);
    }

    /// Intern a string literal, returning a deterministic label.
    pub fn internString(self: *Module, bytes: []const u8) ![]const u8 {
        if (self.string_map.get(bytes)) |index| return self.strings.items[index].label;
        const label = try std.fmt.allocPrint(
            self.allocator,
            "__str_{d}_{d}",
            .{ self.id, self.strings.items.len },
        );
        try self.strings.append(self.allocator, .{ .label = label, .bytes = bytes });
        try self.string_map.put(self.allocator, bytes, self.strings.items.len - 1);
        return label;
    }
};

const poisoned_type = types.Type{ .kind = .void, .name = "<error>" };
const alias_pending = types.Type{ .kind = .void, .name = "<alias>" };

fn isPoison(ty: *const types.Type) bool {
    return ty == &poisoned_type;
}

/// Check errors; semantic failures are reported through diagnostics and
/// represented by the poison type so later checks can continue.
pub const CheckError = error{OutOfMemory};

/// The checker for one module.
pub const Checker = struct {
    allocator: std.mem.Allocator,
    diag: *diagnostics.Diagnostics,
    module: *Module,

    scopes: std.ArrayListUnmanaged(usize) = .empty,
    bindings: std.ArrayListUnmanaged(Binding) = .empty,
    fn_locals: std.ArrayListUnmanaged(ast.Local) = .empty,
    current_fn: ?*ast.Decl = null,
    loop_depth: u32 = 0,

    const_evaluating: std.AutoHashMapUnmanaged(*ast.Decl, void) = .empty,
    alias_evaluating: std.AutoHashMapUnmanaged(*ast.Decl, void) = .empty,
    resolving_structs: std.StringHashMapUnmanaged(void) = .empty,

    const Binding = struct {
        name: []const u8,
        index: u32,
    };

    pub fn init(
        allocator: std.mem.Allocator,
        diag: *diagnostics.Diagnostics,
        module: *Module,
    ) Checker {
        return .{
            .allocator = allocator,
            .diag = diag,
            .module = module,
        };
    }

    pub fn check(self: *Checker) CheckError!void {
        try self.declareTypes();
        try self.resolveDeclaredTypes();
        try self.declareValues();
        try self.evaluateConstants();
        try self.checkGlobals();
        try self.checkFunctions();
    }

    // ------------------------------------------------------------------
    // Diagnostics
    // ------------------------------------------------------------------

    fn errAt(self: *Checker, line: u32, column: u32, comptime fmt: []const u8, args: anytype) void {
        self.diag.err(self.module.file, line, column, fmt, args) catch {};
    }

    // ------------------------------------------------------------------
    // Scopes and symbols
    // ------------------------------------------------------------------

    fn pushScope(self: *Checker) !void {
        try self.scopes.append(self.allocator, self.bindings.items.len);
    }

    fn popScope(self: *Checker) void {
        if (self.scopes.pop()) |start| {
            self.bindings.shrinkRetainingCapacity(start);
        }
    }

    fn bindLocal(
        self: *Checker,
        name: []const u8,
        ty: *const types.Type,
        mutable: bool,
        line: u32,
        column: u32,
    ) !u32 {
        const index: u32 = @intCast(self.fn_locals.items.len);
        try self.fn_locals.append(self.allocator, .{
            .name = name,
            .ty = ty,
            .mutable = mutable,
            .line = line,
            .column = column,
        });
        try self.bindings.append(self.allocator, .{ .name = name, .index = index });
        return index;
    }

    fn lookupLocal(self: *Checker, name: []const u8) ?u32 {
        var i = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            const binding = self.bindings.items[i];
            if (std.mem.eql(u8, binding.name, name)) return binding.index;
        }
        return null;
    }

    fn define(self: *Checker, decl: *ast.Decl, sym: Symbol) !void {
        if (self.module.symbols.contains(decl.name)) {
            self.errAt(decl.line, decl.column, "duplicate declaration of '{s}'", .{decl.name});
            return;
        }
        try self.module.symbols.put(self.allocator, decl.name, sym);
    }

    fn symbolName(self: *Checker, name: []const u8) ![]const u8 {
        if (self.module.is_root) return name;
        return std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ self.module.prefix, name });
    }

    // ------------------------------------------------------------------
    // Declaration passes
    // ------------------------------------------------------------------

    fn declareTypes(self: *Checker) !void {
        for (self.module.program.decls) |decl| {
            switch (decl.kind) {
                .struct_ => {
                    const ty = try self.allocator.create(types.Type);
                    ty.* = .{ .kind = .struct_, .size = 0, .alignment = 1, .name = decl.name };
                    decl.resolved_type = ty;
                    try self.define(decl, .{ .kind = .type_name, .decl = decl, .ty = ty });
                },
                .enum_ => {
                    const ty = try self.allocator.create(types.Type);
                    ty.* = .{
                        .kind = .enum_,
                        .size = 4,
                        .alignment = 4,
                        .bits = 32,
                        .signed = true,
                        .name = decl.name,
                    };
                    decl.resolved_type = ty;
                    try self.define(decl, .{ .kind = .type_name, .decl = decl, .ty = ty });
                },
                .type_alias => {
                    try self.define(decl, .{ .kind = .type_name, .decl = decl, .ty = &alias_pending });
                },
                else => {},
            }
        }
    }

    fn resolveDeclaredTypes(self: *Checker) !void {
        for (self.module.program.decls) |decl| {
            switch (decl.kind) {
                .struct_ => |*sd| try self.resolveStruct(decl, sd),
                .enum_ => |*ed| try self.resolveEnum(decl, ed),
                .type_alias => |tx| {
                    if (decl.resolved_type == null) {
                        decl.resolved_type = try self.resolveTypeAlias(decl, tx);
                    }
                },
                else => {},
            }
        }
    }

    fn resolveStruct(self: *Checker, decl: *ast.Decl, sd: *ast.StructDecl) !void {
        const ty = @constCast(decl.resolved_type.?);
        if (self.resolving_structs.contains(decl.name)) return;
        try self.resolving_structs.put(self.allocator, decl.name, {});

        const fields = try self.allocator.alloc(types.Field, sd.fields.len);
        for (sd.fields, 0..) |field_decl, i| {
            const field_ty = try self.resolveType(field_decl.ty);
            if (!isPoison(field_ty)) {
                if (field_ty.kind == .void) {
                    self.errAt(field_decl.line, field_decl.column, "struct field cannot have type 'void'", .{});
                }
                if (containsByValue(field_ty, ty)) {
                    self.errAt(
                        field_decl.line,
                        field_decl.column,
                        "struct '{s}' recursively contains itself by value",
                        .{decl.name},
                    );
                }
            }
            fields[i] = .{ .name = field_decl.name, .ty = field_ty };
            var j: usize = 0;
            while (j < i) : (j += 1) {
                if (std.mem.eql(u8, fields[j].name, field_decl.name)) {
                    self.errAt(field_decl.line, field_decl.column, "duplicate field '{s}'", .{field_decl.name});
                }
            }
        }
        types.layoutStruct(fields);
        const info = types.structSizeAlign(fields);
        ty.fields = fields;
        ty.size = info.size;
        ty.alignment = info.alignment;
        _ = self.resolving_structs.remove(decl.name);
    }

    fn resolveEnum(self: *Checker, decl: *ast.Decl, ed: *ast.EnumDecl) !void {
        const ty = @constCast(decl.resolved_type.?);
        const variants = try self.allocator.alloc(types.Variant, ed.variants.len);
        var next: i64 = 0;
        for (ed.variants, 0..) |variant, i| {
            var value = next;
            if (variant.value) |expr| {
                const vt = try self.checkExpr(expr, &types.i32_type);
                if (!isPoison(vt) and expr.const_known) {
                    value = normalize(expr.const_value, &types.i32_type);
                } else {
                    self.errAt(
                        variant.line,
                        variant.column,
                        "enum value must be a constant integer expression",
                        .{},
                    );
                }
            }
            variants[i] = .{ .name = variant.name, .value = value };
            next = value +% 1;
            var j: usize = 0;
            while (j < i) : (j += 1) {
                if (std.mem.eql(u8, variants[j].name, variant.name)) {
                    self.errAt(variant.line, variant.column, "duplicate variant '{s}'", .{variant.name});
                }
            }
        }
        ty.variants = variants;
    }

    fn resolveTypeAlias(self: *Checker, decl: *ast.Decl, tx: *ast.TypeExpr) CheckError!*const types.Type {
        if (self.alias_evaluating.contains(decl)) {
            self.errAt(decl.line, decl.column, "type alias '{s}' is cyclic", .{decl.name});
            return &poisoned_type;
        }
        try self.alias_evaluating.put(self.allocator, decl, {});
        const resolved = try self.resolveType(tx);
        _ = self.alias_evaluating.remove(decl);
        return resolved;
    }

    fn declareValues(self: *Checker) !void {
        for (self.module.program.decls) |decl| {
            switch (decl.kind) {
                .const_ => |*cd| {
                    const ty = try self.resolveType(cd.ty);
                    if (isPoison(ty)) continue;
                    if (ty.kind == .void) {
                        self.errAt(decl.line, decl.column, "constant cannot have type 'void'", .{});
                    }
                    decl.resolved_type = ty;
                    try self.define(decl, .{ .kind = .constant, .decl = decl, .ty = ty });
                },
                .global => |*gd| {
                    const ty = try self.resolveType(gd.ty);
                    if (isPoison(ty)) continue;
                    if (ty.kind == .void or ty.kind == .func) {
                        self.errAt(decl.line, decl.column, "global cannot have this type", .{});
                    }
                    const symbol = try self.symbolName(decl.name);
                    gd.resolved_type = ty;
                    gd.symbol_name = symbol;
                    decl.resolved_type = ty;
                    decl.symbol_name = symbol;
                    try self.define(decl, .{ .kind = .global, .decl = decl, .ty = ty });
                },
                .fn_ => |*fd| {
                    try self.declareFunction(decl, fd);
                },
                else => {},
            }
        }
    }

    fn declareFunction(self: *Checker, decl: *ast.Decl, fd: *ast.FnDecl) !void {
        var param_types = try self.allocator.alloc(*const types.Type, fd.params.len);
        for (fd.params, 0..) |*param, i| {
            const ty = try self.resolveType(param.ty);
            param.resolved_type = ty;
            if (!isPoison(ty)) {
                if (ty.kind == .void) {
                    self.errAt(param.line, param.column, "parameter cannot have type 'void'", .{});
                } else if (types.isAggregate(ty)) {
                    self.errAt(
                        param.line,
                        param.column,
                        "aggregate parameters must be passed by pointer",
                        .{},
                    );
                }
            }
            param_types[i] = ty;
            var j: usize = 0;
            while (j < i) : (j += 1) {
                if (std.mem.eql(u8, fd.params[j].name, param.name)) {
                    self.errAt(param.line, param.column, "duplicate parameter '{s}'", .{param.name});
                }
            }
        }

        var ret_type: ?*const types.Type = null;
        if (fd.ret) |ret_tx| {
            const ty = try self.resolveType(ret_tx);
            if (!isPoison(ty)) {
                if (types.isAggregate(ty)) {
                    self.errAt(ret_tx.line, ret_tx.column, "aggregate return types are not supported", .{});
                } else if (ty.kind != .void) {
                    ret_type = ty;
                }
            }
        }
        fd.ret_type = ret_type;
        const func_ty = try types.function(self.allocator, param_types, ret_type);
        fd.func_type = func_ty;

        const symbol = if (fd.is_extern) decl.name else try self.symbolName(decl.name);
        decl.symbol_name = symbol;
        decl.resolved_type = func_ty;
        try self.define(decl, .{ .kind = .function, .decl = decl, .ty = func_ty });
    }

    fn evaluateConstants(self: *Checker) !void {
        for (self.module.program.decls) |decl| {
            switch (decl.kind) {
                .const_ => _ = try self.ensureConst(decl),
                else => {},
            }
        }
    }

    fn ensureConst(self: *Checker, decl: *ast.Decl) !i64 {
        if (decl.const_ready) return decl.const_value;
        if (self.const_evaluating.contains(decl)) {
            self.errAt(decl.line, decl.column, "constant '{s}' is cyclic", .{decl.name});
            return 0;
        }
        try self.const_evaluating.put(self.allocator, decl, {});
        const cd = decl.kind.const_;
        const ty = decl.resolved_type orelse &poisoned_type;
        const vt = try self.checkExpr(cd.value, ty);
        if (!isPoison(vt) and cd.value.const_known and isIntLike(ty)) {
            decl.const_value = normalize(cd.value.const_value, ty);
        } else if (!isPoison(vt)) {
            self.errAt(
                decl.line,
                decl.column,
                "constant initializer must be a constant integer expression",
                .{},
            );
        }
        decl.const_ready = true;
        _ = self.const_evaluating.remove(decl);
        return decl.const_value;
    }

    fn checkGlobals(self: *Checker) !void {
        for (self.module.program.decls) |decl| {
            switch (decl.kind) {
                .global => |*gd| {
                    const ty = gd.resolved_type orelse continue;
                    if (gd.init) |init_expr| {
                        if (types.isAggregate(ty)) {
                            self.errAt(decl.line, decl.column, "aggregate globals cannot have initializers", .{});
                            _ = try self.checkExpr(init_expr, ty);
                            continue;
                        }
                        if (ty.kind == .pointer) {
                            self.errAt(
                                decl.line,
                                decl.column,
                                "global pointers must be initialized at runtime",
                                .{},
                            );
                            _ = try self.checkExpr(init_expr, ty);
                            continue;
                        }
                        const vt = try self.checkExpr(init_expr, ty);
                        if (isPoison(vt)) continue;
                        if (!init_expr.const_known) {
                            self.errAt(
                                decl.line,
                                decl.column,
                                "global initializer must be a constant expression",
                                .{},
                            );
                        } else {
                            init_expr.const_value = normalize(init_expr.const_value, ty);
                        }
                    }
                },
                else => {},
            }
        }
    }

    fn checkFunctions(self: *Checker) !void {
        for (self.module.program.decls) |decl| {
            switch (decl.kind) {
                .fn_ => |*fd| {
                    if (!fd.is_extern) try self.checkFunction(decl, fd);
                },
                else => {},
            }
        }
    }

    fn checkFunction(self: *Checker, decl: *ast.Decl, fd: *ast.FnDecl) !void {
        self.current_fn = decl;
        self.fn_locals.clearRetainingCapacity();
        self.bindings.clearRetainingCapacity();
        self.scopes.clearRetainingCapacity();
        try self.pushScope();

        for (fd.params) |param| {
            const ty = param.resolved_type orelse &poisoned_type;
            _ = try self.bindLocal(param.name, ty, true, param.line, param.column);
        }

        if (fd.body) |body| {
            try self.checkStmt(body);
            if (fd.ret_type != null and !stmtAlwaysReturns(body)) {
                self.errAt(decl.line, decl.column, "non-void function '{s}' may fall off the end", .{decl.name});
            }
        }

        self.popScope();
        fd.locals = try self.fn_locals.toOwnedSlice(self.allocator);
        self.current_fn = null;
    }

    // ------------------------------------------------------------------
    // Type resolution
    // ------------------------------------------------------------------

    fn resolveType(self: *Checker, tx: *ast.TypeExpr) CheckError!*const types.Type {
        return switch (tx.kind) {
            .primitive => |prim| primType(prim),
            .named => |parts| self.resolveTypePath(parts, tx.line, tx.column),
            .pointer => |inner| blk: {
                const elem = try self.resolveType(inner);
                if (isPoison(elem)) break :blk elem;
                break :blk try types.pointer(self.allocator, elem);
            },
            .array => |arr| blk: {
                const elem = try self.resolveType(arr.elem);
                if (isPoison(elem)) break :blk elem;
                const len_ty = try self.checkExpr(arr.len, null);
                if (isPoison(len_ty)) break :blk &poisoned_type;
                if (!arr.len.const_known or !isIntLike(len_ty)) {
                    self.errAt(tx.line, tx.column, "array length must be a constant integer", .{});
                    break :blk &poisoned_type;
                }
                if (arr.len.const_value <= 0) {
                    self.errAt(tx.line, tx.column, "array length must be greater than zero", .{});
                    break :blk &poisoned_type;
                }
                if (elem.size == 0) {
                    self.errAt(tx.line, tx.column, "array element cannot have size zero", .{});
                    break :blk &poisoned_type;
                }
                const len: u32 = @intCast(arr.len.const_value);
                break :blk try types.array(self.allocator, elem, len);
            },
            .func => |f| blk: {
                var params = try self.allocator.alloc(*const types.Type, f.params.len);
                for (f.params, 0..) |param_tx, i| {
                    params[i] = try self.resolveType(param_tx);
                }
                var ret: ?*const types.Type = null;
                if (f.ret) |ret_tx| {
                    const ty = try self.resolveType(ret_tx);
                    if (ty.kind != .void) ret = ty;
                }
                break :blk try types.function(self.allocator, params, ret);
            },
        };
    }

    fn resolveTypePath(self: *Checker, parts: []const []const u8, line: u32, column: u32) CheckError!*const types.Type {
        if (parts.len == 0) return &poisoned_type;
        if (parts.len == 1) {
            const sym = self.module.symbols.get(parts[0]) orelse {
                self.errAt(line, column, "unknown type '{s}'", .{parts[0]});
                return &poisoned_type;
            };
            return self.resolveTypeSymbol(sym, line, column);
        }
        if (parts.len == 2) {
            const base = self.module.symbols.get(parts[0]) orelse {
                self.errAt(line, column, "unknown module '{s}'", .{parts[0]});
                return &poisoned_type;
            };
            if (base.kind != .module) {
                self.errAt(line, column, "'{s}' is not a module", .{parts[0]});
                return &poisoned_type;
            }
            const target = base.module.?;
            const sym = target.symbols.get(parts[1]) orelse {
                self.errAt(line, column, "unknown type '{s}.{s}'", .{ parts[0], parts[1] });
                return &poisoned_type;
            };
            if (!isVisible(self.module, target, sym)) {
                self.errAt(line, column, "type '{s}.{s}' is private", .{ parts[0], parts[1] });
                return &poisoned_type;
            }
            return self.resolveTypeSymbol(sym, line, column);
        }
        self.errAt(line, column, "invalid type path", .{});
        return &poisoned_type;
    }

    fn resolveTypeSymbol(self: *Checker, sym: Symbol, line: u32, column: u32) CheckError!*const types.Type {
        if (sym.kind != .type_name or sym.decl == null) {
            self.errAt(line, column, "name is not a type", .{});
            return &poisoned_type;
        }
        const decl = sym.decl.?;
        return switch (decl.kind) {
            .struct_, .enum_ => decl.resolved_type orelse &poisoned_type,
            .type_alias => |tx| blk: {
                if (decl.resolved_type) |resolved| break :blk resolved;
                const resolved = try self.resolveTypeAlias(decl, tx);
                decl.resolved_type = resolved;
                break :blk resolved;
            },
            else => &poisoned_type,
        };
    }

    // ------------------------------------------------------------------
    // Statements
    // ------------------------------------------------------------------

    fn checkStmt(self: *Checker, stmt: *ast.Stmt) CheckError!void {
        switch (stmt.kind) {
            .block => |stmts| {
                try self.pushScope();
                for (stmts) |child| try self.checkStmt(child);
                self.popScope();
            },
            .let => |*let| {
                var declared: ?*const types.Type = null;
                if (let.ty) |tx| declared = try self.resolveType(tx);
                if (declared != null and isPoison(declared.?)) declared = null;

                var init_expr: ?*ast.Expr = null;
                var init_ty: ?*const types.Type = null;
                if (let.init) |value| {
                    init_expr = value;
                    init_ty = try self.checkExpr(value, declared);
                }
                var ty: *const types.Type = undefined;
                if (declared) |d| {
                    ty = d;
                    if (init_expr) |value| _ = try self.coerce(value, d);
                } else if (init_ty) |t| {
                    if (isPoison(t)) return;
                    if (init_expr.?.untyped_null) {
                        self.errAt(stmt.line, stmt.column, "cannot infer type from null", .{});
                        return;
                    }
                    if (init_expr.?.untyped) {
                        init_expr.?.untyped = false;
                    }
                    ty = t;
                } else {
                    self.errAt(stmt.line, stmt.column, "variable declaration requires a type or initializer", .{});
                    return;
                }
                if (ty.kind == .void) {
                    self.errAt(stmt.line, stmt.column, "variable cannot have type 'void'", .{});
                    return;
                }
                stmt.local_index = try self.bindLocal(let.name, ty, let.mutable, stmt.line, stmt.column);
            },
            .expr => |expr| {
                switch (expr.kind) {
                    .assign => try self.checkAssign(expr),
                    else => _ = try self.checkExpr(expr, null),
                }
            },
            .if_ => |if_| {
                const cond_ty = try self.checkExpr(if_.cond, &types.bool_type);
                try self.expectBool(cond_ty, if_.cond);
                try self.checkStmt(if_.then);
                if (if_.else_) |else_stmt| try self.checkStmt(else_stmt);
            },
            .while_ => |while_| {
                const cond_ty = try self.checkExpr(while_.cond, &types.bool_type);
                try self.expectBool(cond_ty, while_.cond);
                self.loop_depth += 1;
                try self.checkStmt(while_.body);
                self.loop_depth -= 1;
            },
            .for_ => |for_| {
                try self.pushScope();
                if (for_.init) |init_stmt| try self.checkStmt(init_stmt);
                if (for_.cond) |cond| {
                    const cond_ty = try self.checkExpr(cond, &types.bool_type);
                    try self.expectBool(cond_ty, cond);
                }
                if (for_.step) |step| {
                    switch (step.kind) {
                        .assign => try self.checkAssign(step),
                        else => _ = try self.checkExpr(step, null),
                    }
                }
                self.loop_depth += 1;
                try self.checkStmt(for_.body);
                self.loop_depth -= 1;
                self.popScope();
            },
            .match => |match| {
                const value_ty = try self.checkExpr(match.value, null);
                if (!isPoison(value_ty) and !isIntLike(value_ty)) {
                    self.errAt(stmt.line, stmt.column, "match value must be an integer or enum", .{});
                }
                var has_else = false;
                for (match.arms, 0..) |arm, arm_index| {
                    if (arm.is_else) {
                        if (has_else) {
                            self.errAt(arm.line, arm.column, "duplicate 'else' arm", .{});
                        }
                        if (arm_index + 1 != match.arms.len) {
                            self.errAt(arm.line, arm.column, "the 'else' arm must be last", .{});
                        }
                        has_else = true;
                    } else {
                        if (arm.patterns.len == 0) {
                            self.errAt(arm.line, arm.column, "match arm requires a pattern", .{});
                        }
                        for (arm.patterns) |pattern| {
                            const pt = try self.checkExpr(pattern, value_ty);
                            if (!isPoison(value_ty) and !isPoison(pt)) _ = try self.coerce(pattern, value_ty);
                            if (!pattern.const_known) {
                                self.errAt(pattern.line, pattern.column, "match pattern must be constant", .{});
                            }
                        }
                    }
                    try self.checkStmt(arm.body);
                }
                if (!has_else) {
                    self.errAt(stmt.line, stmt.column, "match requires an 'else' arm", .{});
                }
            },
            .return_ => |value| {
                const ret = if (self.current_fn) |decl| decl.kind.fn_.ret_type else null;
                if (ret == null) {
                    if (value) |v| {
                        self.errAt(stmt.line, stmt.column, "void function cannot return a value", .{});
                        _ = try self.checkExpr(v, null);
                    }
                } else {
                    if (value) |v| {
                        const vt = try self.checkExpr(v, ret);
                        _ = try self.coerce(v, ret.?);
                        if (!isPoison(vt) and types.isAggregate(vt)) {
                            self.errAt(v.line, v.column, "aggregate values cannot be returned by value", .{});
                        }
                    } else {
                        self.errAt(stmt.line, stmt.column, "non-void function must return a value", .{});
                    }
                }
            },
            .break_ => {
                if (self.loop_depth == 0) {
                    self.errAt(stmt.line, stmt.column, "'break' outside of a loop", .{});
                }
            },
            .continue_ => {
                if (self.loop_depth == 0) {
                    self.errAt(stmt.line, stmt.column, "'continue' outside of a loop", .{});
                }
            },
        }
    }

    fn expectBool(self: *Checker, ty: *const types.Type, expr: *ast.Expr) !void {
        if (isPoison(ty)) return;
        if (ty.kind != .bool) {
            self.errAt(expr.line, expr.column, "expected 'bool', found '{s}'", .{typeName(ty)});
        }
    }

    fn checkAssign(self: *Checker, expr: *ast.Expr) !void {
        const assign = expr.kind.assign;
        const lhs_ty = try self.checkExpr(assign.lhs, null);
        if (!isPoison(lhs_ty)) {
            if (!assign.lhs.is_lvalue) {
                self.errAt(assign.lhs.line, assign.lhs.column, "left side of assignment is not assignable", .{});
            } else {
                self.checkMutable(assign.lhs);
            }
        }
        if (assign.op == .assign) {
            const rhs_ty = try self.checkExpr(assign.rhs, lhs_ty);
            if (!isPoison(rhs_ty)) _ = try self.coerce(assign.rhs, lhs_ty);
        } else {
            const rhs_ty = try self.checkExpr(assign.rhs, null);
            if (isPoison(lhs_ty) or isPoison(rhs_ty)) {
                expr.ty = if (isPoison(lhs_ty)) lhs_ty else lhs_ty;
                return;
            }
            if (lhs_ty.kind == .pointer) {
                if (assign.op != .add and assign.op != .sub) {
                    self.errAt(expr.line, expr.column, "invalid pointer compound assignment", .{});
                }
                if (!isIntLike(rhs_ty)) {
                    self.errAt(assign.rhs.line, assign.rhs.column, "pointer arithmetic requires an integer operand", .{});
                }
            } else if (!isIntLike(lhs_ty)) {
                self.errAt(expr.line, expr.column, "compound assignment requires an integer type", .{});
            } else if (!isIntLike(rhs_ty)) {
                self.errAt(assign.rhs.line, assign.rhs.column, "compound assignment requires an integer operand", .{});
            } else {
                _ = try self.reconcile(assign.rhs, lhs_ty);
            }
        }
        expr.ty = lhs_ty;
        expr.is_lvalue = false;
    }

    fn checkMutable(self: *Checker, lhs: *ast.Expr) void {
        switch (lhs.resolved) {
            .local => {
                if (lhs.resolved_index < self.fn_locals.items.len) {
                    if (!self.fn_locals.items[lhs.resolved_index].mutable) {
                        self.errAt(lhs.line, lhs.column, "cannot assign to immutable binding", .{});
                    }
                }
            },
            .global => {
                if (lhs.resolved_decl) |decl| {
                    switch (decl.kind) {
                        .global => |gd| {
                            if (!gd.mutable) {
                                self.errAt(lhs.line, lhs.column, "cannot assign to immutable global", .{});
                            }
                        },
                        else => {},
                    }
                }
            },
            else => {},
        }
    }

    // ------------------------------------------------------------------
    // Expressions
    // ------------------------------------------------------------------

    fn checkExpr(self: *Checker, expr: *ast.Expr, expected: ?*const types.Type) CheckError!*const types.Type {
        const ty = try self.checkExprInner(expr, expected);
        expr.ty = ty;
        return ty;
    }

    fn checkExprInner(self: *Checker, expr: *ast.Expr, expected: ?*const types.Type) CheckError!*const types.Type {
        switch (expr.kind) {
            .int_lit => |value| {
                expr.const_known = true;
                expr.const_value = value;
                if (expected) |want| {
                    if (want.kind == .int) {
                        if (!fitsInt(value, want)) {
                            self.errAt(expr.line, expr.column, "integer literal out of range for '{s}'", .{typeName(want)});
                            return &poisoned_type;
                        }
                        expr.const_value = normalize(value, want);
                        return want;
                    }
                    if (want.kind == .char) {
                        if (value < 0 or value > 255) {
                            self.errAt(expr.line, expr.column, "character value out of range", .{});
                            return &poisoned_type;
                        }
                        expr.const_value = value;
                        return &types.char_type;
                    }
                }
                expr.untyped = true;
                if (value >= std.math.minInt(i32) and value <= std.math.maxInt(i32)) {
                    return &types.i32_type;
                }
                if (value >= 0 and value <= std.math.maxInt(u32)) {
                    return &types.u32_type;
                }
                self.errAt(expr.line, expr.column, "integer literal is too large for a 32-bit type", .{});
                return &poisoned_type;
            },
            .char_lit => |value| {
                expr.const_known = true;
                expr.const_value = value;
                return &types.char_type;
            },
            .bool_lit => |value| {
                expr.const_known = true;
                expr.const_value = if (value) 1 else 0;
                return &types.bool_type;
            },
            .string_lit => |bytes| {
                const label = try self.module.internString(bytes);
                expr.string_label = label;
                return try types.pointer(self.allocator, &types.u8_type);
            },
            .null_lit => {
                expr.const_known = true;
                expr.const_value = 0;
                if (expected) |want| {
                    if (want.kind == .pointer or want.kind == .func) return want;
                }
                expr.untyped_null = true;
                return &types.void_type;
            },
            .ident => |name| return self.checkIdent(expr, name),
            .unary => |unary| return self.checkUnary(expr, unary.op, unary.operand, expected),
            .binary => |binary| return self.checkBinary(expr, binary.op, binary.lhs, binary.rhs, expected),
            .assign => {
                try self.checkAssign(expr);
                return expr.ty orelse &poisoned_type;
            },
            .cast => |cast| return self.checkCast(expr, cast.operand, cast.ty),
            .call => |call| return self.checkCall(expr, call.callee, call.args),
            .index => |index| return self.checkIndex(expr, index.base, index.index),
            .field => return self.checkField(expr),
            .deref => |operand| {
                const ptr_ty = try self.checkExpr(operand, null);
                if (isPoison(ptr_ty)) return ptr_ty;
                if (ptr_ty.kind != .pointer) {
                    self.errAt(expr.line, expr.column, "cannot dereference non-pointer type '{s}'", .{typeName(ptr_ty)});
                    return &poisoned_type;
                }
                expr.is_lvalue = true;
                return ptr_ty.elem.?;
            },
            .addr_of => |operand| {
                const operand_ty = try self.checkExpr(operand, null);
                if (isPoison(operand_ty)) return operand_ty;
                if (!operand.is_lvalue) {
                    self.errAt(expr.line, expr.column, "cannot take the address of a non-lvalue", .{});
                }
                return try types.pointer(self.allocator, operand_ty);
            },
            .sizeof => |info| return self.checkSizeof(expr, info.ty, info.operand, false),
            .alignof => |info| return self.checkSizeof(expr, info.ty, info.operand, true),
            .struct_lit => |lit| return self.checkStructLit(expr, lit.path, lit.fields),
        }
    }

    fn checkIdent(self: *Checker, expr: *ast.Expr, name: []const u8) !*const types.Type {
        if (self.lookupLocal(name)) |index| {
            const local = self.fn_locals.items[index];
            expr.resolved = .local;
            expr.resolved_index = index;
            expr.is_lvalue = true;
            return local.ty;
        }
        const sym = self.module.symbols.get(name) orelse {
            self.errAt(expr.line, expr.column, "unknown name '{s}'", .{name});
            return &poisoned_type;
        };
        return self.applySymbol(expr, sym);
    }

    fn applySymbol(self: *Checker, expr: *ast.Expr, sym: Symbol) !*const types.Type {
        expr.resolved_decl = sym.decl;
        switch (sym.kind) {
            .function => {
                expr.resolved = .function;
                expr.symbol_name = if (sym.decl) |d| d.symbol_name else "";
                return sym.ty orelse &poisoned_type;
            },
            .global => {
                expr.resolved = .global;
                expr.symbol_name = if (sym.decl) |d| d.symbol_name else "";
                expr.is_lvalue = true;
                return sym.ty orelse &poisoned_type;
            },
            .constant => {
                expr.resolved = .constant;
                const decl = sym.decl orelse return &poisoned_type;
                expr.const_value = try self.ensureConst(decl);
                expr.const_known = true;
                return sym.ty orelse &poisoned_type;
            },
            .type_name => {
                expr.resolved = .type_name;
                self.errAt(expr.line, expr.column, "type name cannot be used as a value", .{});
                return &poisoned_type;
            },
            .module => {
                self.errAt(expr.line, expr.column, "module name cannot be used as a value", .{});
                return &poisoned_type;
            },
        }
    }

    const Static = union(enum) {
        none,
        module: *Module,
        symbol: Symbol,
        variant: struct { ty: *const types.Type, value: i64 },
    };

    fn staticResolve(self: *Checker, expr: *ast.Expr) !Static {
        switch (expr.kind) {
            .ident => |name| {
                if (self.lookupLocal(name) != null) return .none;
                const sym = self.module.symbols.get(name) orelse return .none;
                return switch (sym.kind) {
                    .module => .{ .module = sym.module.? },
                    .type_name => .{ .symbol = sym },
                    else => .none,
                };
            },
            .field => |field| {
                const base = try self.staticResolve(field.base);
                switch (base) {
                    .module => |module| {
                        const sym = module.symbols.get(field.name) orelse {
                            self.errAt(field.base.line, field.base.column, "module has no member '{s}'", .{field.name});
                            return .none;
                        };
                        if (!isVisible(self.module, module, sym)) {
                            self.errAt(field.base.line, field.base.column, "member '{s}' is private", .{field.name});
                            return .none;
                        }
                        if (sym.kind == .module) return .{ .module = sym.module.? };
                        return .{ .symbol = sym };
                    },
                    .symbol => |sym| {
                        if (sym.ty != null and sym.ty.?.kind == .enum_) {
                            for (sym.ty.?.variants) |variant| {
                                if (std.mem.eql(u8, variant.name, field.name)) {
                                    return .{ .variant = .{ .ty = sym.ty.?, .value = variant.value } };
                                }
                            }
                            self.errAt(field.base.line, field.base.column, "enum has no variant '{s}'", .{field.name});
                        }
                        return .none;
                    },
                    else => return .none,
                }
            },
            else => return .none,
        }
    }

    fn checkField(self: *Checker, expr: *ast.Expr) !*const types.Type {
        const resolved = try self.staticResolve(expr);
        switch (resolved) {
            .none => {},
            .variant => |variant| {
                expr.resolved = .enum_variant;
                expr.const_value = variant.value;
                expr.const_known = true;
                return variant.ty;
            },
            .symbol => |sym| return self.applySymbol(expr, sym),
            .module => {
                self.errAt(expr.line, expr.column, "module name cannot be used as a value", .{});
                return &poisoned_type;
            },
        }

        const field = expr.kind.field;
        const base_ty = try self.checkExpr(field.base, null);
        if (isPoison(base_ty)) return base_ty;
        var struct_ty = base_ty;
        var lvalue = field.base.is_lvalue;
        if (field.arrow) {
            if (base_ty.kind != .pointer) {
                self.errAt(field.base.line, field.base.column, "'->' requires a pointer, found '{s}'", .{typeName(base_ty)});
                return &poisoned_type;
            }
            struct_ty = base_ty.elem.?;
            lvalue = true;
        }
        if (struct_ty.kind != .struct_) {
            self.errAt(expr.line, expr.column, "field access requires a struct, found '{s}'", .{typeName(struct_ty)});
            return &poisoned_type;
        }
        for (struct_ty.fields, 0..) |candidate, i| {
            if (std.mem.eql(u8, candidate.name, field.name)) {
                expr.resolved = .field;
                expr.resolved_index = @intCast(i);
                expr.is_lvalue = lvalue;
                return candidate.ty;
            }
        }
        self.errAt(expr.line, expr.column, "struct has no field '{s}'", .{field.name});
        return &poisoned_type;
    }

    fn checkIndex(self: *Checker, expr: *ast.Expr, base: *ast.Expr, index: *ast.Expr) !*const types.Type {
        const base_ty = try self.checkExpr(base, null);
        if (isPoison(base_ty)) return base_ty;
        const index_ty = try self.checkExpr(index, null);
        if (!isPoison(index_ty) and !isIntLike(index_ty)) {
            self.errAt(index.line, index.column, "index must be an integer", .{});
        }
        switch (base_ty.kind) {
            .array => {
                expr.is_lvalue = base.is_lvalue;
                return base_ty.elem.?;
            },
            .pointer => {
                expr.is_lvalue = true;
                return base_ty.elem.?;
            },
            else => {
                self.errAt(expr.line, expr.column, "cannot index type '{s}'", .{typeName(base_ty)});
                return &poisoned_type;
            },
        }
    }

    fn checkUnary(
        self: *Checker,
        expr: *ast.Expr,
        op: ast.UnaryOp,
        operand: *ast.Expr,
        expected: ?*const types.Type,
    ) !*const types.Type {
        const operand_ty = try self.checkExpr(operand, switch (op) {
            .neg => expected,
            .not => &types.bool_type,
            .bit_not => null,
        });
        if (isPoison(operand_ty)) return operand_ty;
        switch (op) {
            .neg => {
                if (!isIntLike(operand_ty)) {
                    self.errAt(expr.line, expr.column, "unary '-' requires an integer", .{});
                    return &poisoned_type;
                }
                expr.untyped = operand.untyped;
                if (operand.const_known) {
                    expr.const_known = true;
                    expr.const_value = normalize(-%operand.const_value, operand_ty);
                }
                return operand_ty;
            },
            .not => {
                if (operand_ty.kind != .bool) {
                    self.errAt(expr.line, expr.column, "'!' requires a bool", .{});
                    return &poisoned_type;
                }
                if (operand.const_known) {
                    expr.const_known = true;
                    expr.const_value = if (operand.const_value == 0) 1 else 0;
                }
                return &types.bool_type;
            },
            .bit_not => {
                if (!isIntLike(operand_ty)) {
                    self.errAt(expr.line, expr.column, "'~' requires an integer", .{});
                    return &poisoned_type;
                }
                expr.untyped = operand.untyped;
                if (operand.const_known) {
                    expr.const_known = true;
                    expr.const_value = normalize(~operand.const_value, operand_ty);
                }
                return operand_ty;
            },
        }
    }

    fn checkBinary(
        self: *Checker,
        expr: *ast.Expr,
        op: ast.BinaryOp,
        lhs: *ast.Expr,
        rhs: *ast.Expr,
        expected: ?*const types.Type,
    ) !*const types.Type {
        switch (op) {
            .logical_and, .logical_or => {
                const lt = try self.checkExpr(lhs, &types.bool_type);
                const rt = try self.checkExpr(rhs, &types.bool_type);
                try self.expectBool(lt, lhs);
                try self.expectBool(rt, rhs);
                if (isPoison(lt) or isPoison(rt)) return &poisoned_type;
                if (lhs.const_known and rhs.const_known) {
                    expr.const_known = true;
                    const lv = lhs.const_value != 0;
                    const rv = rhs.const_value != 0;
                    expr.const_value = if (op == .logical_and)
                        (if (lv and rv) 1 else 0)
                    else
                        (if (lv or rv) 1 else 0);
                }
                return &types.bool_type;
            },
            .eq, .ne, .lt, .le, .gt, .ge => {
                return self.checkComparison(expr, op, lhs, rhs);
            },
            .add, .sub, .mul, .div, .mod => {
                return self.checkArithmetic(expr, op, lhs, rhs, expected);
            },
            .bit_and, .bit_xor, .bit_or => {
                const lt = try self.checkExpr(lhs, expectedInt(expected));
                const rt = try self.checkExpr(rhs, if (isIntLike(lt)) lt else null);
                if (isPoison(lt) or isPoison(rt)) return &poisoned_type;
                const common = try self.reconcileBoth(lhs, rhs);
                if (!isIntLike(common)) {
                    self.errAt(expr.line, expr.column, "bitwise operator requires integer operands", .{});
                    return &poisoned_type;
                }
                if (!types.same(lhs.ty.?, rhs.ty.?)) {
                    self.errAt(expr.line, expr.column, "bitwise operands must have the same type", .{});
                    return &poisoned_type;
                }
                self.foldIfConst(expr, op, lhs, rhs, common);
                return common;
            },
            .shl, .shr => {
                const lt = try self.checkExpr(lhs, expectedInt(expected));
                const rt = try self.checkExpr(rhs, null);
                if (isPoison(lt) or isPoison(rt)) return &poisoned_type;
                if (!isIntLike(lt)) {
                    self.errAt(lhs.line, lhs.column, "shift requires an integer", .{});
                    return &poisoned_type;
                }
                if (!isIntLike(rt)) {
                    self.errAt(rhs.line, rhs.column, "shift count must be an integer", .{});
                    return &poisoned_type;
                }
                self.foldIfConst(expr, op, lhs, rhs, lt);
                return lt;
            },
        }
    }

    fn checkComparison(
        self: *Checker,
        expr: *ast.Expr,
        op: ast.BinaryOp,
        lhs: *ast.Expr,
        rhs: *ast.Expr,
    ) !*const types.Type {
        const lt = try self.checkExpr(lhs, null);
        const rt = try self.checkExpr(rhs, if (lhs.untyped_null) null else lt);
        if (isPoison(lt) or isPoison(rt)) return &poisoned_type;

        if (lhs.untyped_null and rhs.untyped_null) {
            self.errAt(expr.line, expr.column, "cannot compare two null literals", .{});
            return &poisoned_type;
        }
        if (lhs.untyped_null and rt.kind == .pointer) {
            lhs.ty = rt;
            lhs.untyped_null = false;
        } else if (rhs.untyped_null and lt.kind == .pointer) {
            rhs.ty = lt;
            rhs.untyped_null = false;
        } else if (lhs.untyped and !rhs.untyped) {
            _ = try self.coerce(lhs, rt);
        } else if (rhs.untyped and !lhs.untyped) {
            _ = try self.coerce(rhs, lt);
        } else if (lhs.untyped and rhs.untyped) {
            _ = try self.coerce(rhs, lt);
        }

        const common = lhs.ty orelse lt;
        if (!isPoison(common) and !types.same(common, rhs.ty orelse rt)) {
            self.errAt(expr.line, expr.column, "comparison operands must have the same type", .{});
            return &poisoned_type;
        }
        if (op != .eq and op != .ne) {
            if (!isIntLike(common) and common.kind != .pointer) {
                self.errAt(expr.line, expr.column, "relational comparison requires integers or pointers", .{});
            }
        }
        if (lhs.const_known and rhs.const_known) {
            expr.const_known = true;
            const a = lhs.const_value;
            const b = rhs.const_value;
            const result = switch (op) {
                .eq => a == b,
                .ne => a != b,
                .lt => a < b,
                .le => a <= b,
                .gt => a > b,
                .ge => a >= b,
                else => false,
            };
            expr.const_value = if (result) 1 else 0;
        }
        return &types.bool_type;
    }

    fn checkArithmetic(
        self: *Checker,
        expr: *ast.Expr,
        op: ast.BinaryOp,
        lhs: *ast.Expr,
        rhs: *ast.Expr,
        expected: ?*const types.Type,
    ) !*const types.Type {
        const lt = try self.checkExpr(lhs, expectedInt(expected));
        const rt = try self.checkExpr(rhs, if (isIntLike(lt)) lt else null);
        if (isPoison(lt) or isPoison(rt)) return &poisoned_type;

        if (lt.kind == .pointer or rt.kind == .pointer) {
            const lhs_ptr = lt.kind == .pointer;
            const rhs_ptr = rt.kind == .pointer;
            if (lhs_ptr and rhs_ptr) {
                if (op != .sub) {
                    self.errAt(expr.line, expr.column, "only subtraction is allowed between pointers", .{});
                    return &poisoned_type;
                }
                if (!types.same(lt, rt)) {
                    self.errAt(expr.line, expr.column, "pointer operands must have the same type", .{});
                    return &poisoned_type;
                }
                return &types.isize_type;
            }
            if (!isIntLike(if (lhs_ptr) rt else lt)) {
                self.errAt(expr.line, expr.column, "pointer arithmetic requires an integer operand", .{});
                return &poisoned_type;
            }
            if (!lhs_ptr and op != .add) {
                self.errAt(expr.line, expr.column, "invalid pointer arithmetic", .{});
                return &poisoned_type;
            }
            return if (lhs_ptr) lt else rt;
        }

        const common = try self.reconcileBoth(lhs, rhs);
        if (!isIntLike(common)) {
            self.errAt(expr.line, expr.column, "arithmetic requires integer operands", .{});
            return &poisoned_type;
        }
        if (!types.same(lhs.ty.?, rhs.ty.?)) {
            self.errAt(expr.line, expr.column, "arithmetic operands must have the same type", .{});
            return &poisoned_type;
        }
        if ((op == .div or op == .mod) and rhs.const_known and rhs.const_value == 0) {
            self.errAt(rhs.line, rhs.column, "division by zero in constant expression", .{});
            return &poisoned_type;
        }
        self.foldIfConst(expr, op, lhs, rhs, common);
        return common;
    }

    fn foldIfConst(
        self: *Checker,
        expr: *ast.Expr,
        op: ast.BinaryOp,
        lhs: *ast.Expr,
        rhs: *ast.Expr,
        result_ty: *const types.Type,
    ) void {
        _ = self;
        if (!lhs.const_known or !rhs.const_known) return;
        const a = lhs.const_value;
        const b = rhs.const_value;
        const value: i64 = switch (op) {
            .add => a +% b,
            .sub => a -% b,
            .mul => a *% b,
            .div => if (b == 0) 0 else @divTrunc(a, b),
            .mod => if (b == 0) 0 else @rem(a, b),
            .bit_and => a & b,
            .bit_or => a | b,
            .bit_xor => a ^ b,
            .shl => shiftLeft(a, b),
            .shr => shiftRight(a, b, result_ty.signed),
            else => 0,
        };
        expr.const_known = true;
        expr.const_value = normalize(value, result_ty);
    }

    fn reconcileBoth(self: *Checker, lhs: *ast.Expr, rhs: *ast.Expr) !*const types.Type {
        const lt = lhs.ty orelse return &poisoned_type;
        const rt = rhs.ty orelse return &poisoned_type;
        if (lhs.untyped and !rhs.untyped) {
            _ = try self.coerce(lhs, rt);
            return rt;
        }
        if (rhs.untyped and !lhs.untyped) {
            _ = try self.coerce(rhs, lt);
            return lt;
        }
        if (lhs.untyped and rhs.untyped) {
            _ = try self.coerce(rhs, lt);
            return lt;
        }
        return lt;
    }

    fn reconcile(self: *Checker, expr: *ast.Expr, target: *const types.Type) !*const types.Type {
        return self.coerce(expr, target);
    }

    fn coerce(self: *Checker, expr: *ast.Expr, target: *const types.Type) !*const types.Type {
        const from = expr.ty orelse return target;
        if (isPoison(from) or isPoison(target)) return target;
        if (expr.untyped and target.kind == .int) {
            if (!fitsInt(expr.const_value, target)) {
                self.errAt(expr.line, expr.column, "integer literal out of range for '{s}'", .{typeName(target)});
                return target;
            }
            expr.ty = target;
            expr.untyped = false;
            expr.const_value = normalize(expr.const_value, target);
            expr.const_known = true;
            return target;
        }
        if (expr.untyped_null) {
            if (target.kind == .pointer or target.kind == .func) {
                expr.ty = target;
                expr.untyped_null = false;
                return target;
            }
            self.errAt(expr.line, expr.column, "null is not assignable to '{s}'", .{typeName(target)});
            return target;
        }
        if (!types.assignable(from, target)) {
            self.errAt(
                expr.line,
                expr.column,
                "cannot convert '{s}' to '{s}'",
                .{ typeName(from), typeName(target) },
            );
        }
        return target;
    }

    fn checkCast(self: *Checker, expr: *ast.Expr, operand: *ast.Expr, target_tx: *ast.TypeExpr) !*const types.Type {
        const from = try self.checkExpr(operand, null);
        const to = try self.resolveType(target_tx);
        if (isPoison(from) or isPoison(to)) return &poisoned_type;
        const from_ok = isIntLike(from) or from.kind == .pointer or from.kind == .func;
        const to_ok = isIntLike(to) or to.kind == .pointer or to.kind == .func;
        if (!from_ok or !to_ok) {
            self.errAt(expr.line, expr.column, "invalid cast from '{s}' to '{s}'", .{ typeName(from), typeName(to) });
            return &poisoned_type;
        }
        if (operand.const_known and isIntLike(to)) {
            expr.const_known = true;
            expr.const_value = normalize(operand.const_value, to);
        }
        return to;
    }

    fn checkCall(self: *Checker, expr: *ast.Expr, callee: *ast.Expr, args: []*ast.Expr) !*const types.Type {
        const callee_ty = try self.checkExpr(callee, null);
        if (isPoison(callee_ty)) {
            for (args) |arg| _ = try self.checkExpr(arg, null);
            return &poisoned_type;
        }
        var func_ty = callee_ty;
        if (callee_ty.kind == .pointer and callee_ty.elem.?.kind == .func) {
            func_ty = callee_ty.elem.?;
        }
        if (func_ty.kind != .func) {
            self.errAt(expr.line, expr.column, "cannot call value of type '{s}'", .{typeName(callee_ty)});
            for (args) |arg| _ = try self.checkExpr(arg, null);
            return &poisoned_type;
        }
        if (args.len != func_ty.params.len) {
            self.errAt(
                expr.line,
                expr.column,
                "expected {d} arguments, found {d}",
                .{ func_ty.params.len, args.len },
            );
        }
        for (args, 0..) |arg, i| {
            const expected = if (i < func_ty.params.len) func_ty.params[i] else null;
            const arg_ty = try self.checkExpr(arg, expected);
            if (expected) |want| {
                _ = try self.coerce(arg, want);
                if (!isPoison(arg_ty) and types.isAggregate(arg_ty)) {
                    self.errAt(arg.line, arg.column, "aggregate arguments must be passed by pointer", .{});
                }
            }
        }
        return func_ty.ret orelse &types.void_type;
    }

    fn checkSizeof(
        self: *Checker,
        expr: *ast.Expr,
        type_expr: ?*ast.TypeExpr,
        operand: ?*ast.Expr,
        is_align: bool,
    ) !*const types.Type {
        var ty: ?*const types.Type = null;
        if (type_expr) |tx| {
            ty = try self.resolveType(tx);
        } else if (operand) |value| {
            ty = try self.checkExpr(value, null);
        }
        if (ty == null or isPoison(ty.?)) return &poisoned_type;
        if (ty.?.kind == .void) {
            self.errAt(expr.line, expr.column, "cannot query the size of 'void'", .{});
            return &poisoned_type;
        }
        expr.const_known = true;
        expr.const_value = if (is_align) ty.?.alignment else ty.?.size;
        return &types.usize_type;
    }

    fn checkStructLit(self: *Checker, expr: *ast.Expr, path: []const []const u8, fields: []ast.FieldInit) !*const types.Type {
        const ty = try self.resolveTypePath(path, expr.line, expr.column);
        if (isPoison(ty)) return ty;
        if (ty.kind != .struct_) {
            self.errAt(expr.line, expr.column, "struct literal requires a struct type", .{});
            return &poisoned_type;
        }
        const seen = try self.allocator.alloc(bool, ty.fields.len);
        @memset(seen, false);
        for (fields) |field_init| {
            var found = false;
            for (ty.fields, 0..) |field, i| {
                if (std.mem.eql(u8, field.name, field_init.name)) {
                    found = true;
                    if (seen[i]) {
                        self.errAt(field_init.line, field_init.column, "field '{s}' initialized more than once", .{field_init.name});
                    }
                    seen[i] = true;
                    _ = try self.checkExpr(field_init.value, field.ty);
                    _ = try self.coerce(field_init.value, field.ty);
                    break;
                }
            }
            if (!found) {
                self.errAt(field_init.line, field_init.column, "struct has no field '{s}'", .{field_init.name});
                _ = try self.checkExpr(field_init.value, null);
            }
        }
        for (ty.fields, 0..) |field, i| {
            if (!seen[i]) {
                self.errAt(expr.line, expr.column, "missing field '{s}' in struct literal", .{field.name});
            }
        }
        return ty;
    }
};

fn isVisible(importer: *Module, owner: *Module, sym: Symbol) bool {
    if (importer == owner) return true;
    if (sym.decl) |decl| return decl.pub_;
    return false;
}

fn primType(prim: types.Prim) *const types.Type {
    return switch (prim) {
        .void => &types.void_type,
        .bool => &types.bool_type,
        .char => &types.char_type,
        .i8 => &types.i8_type,
        .i16 => &types.i16_type,
        .i32 => &types.i32_type,
        .i64 => &types.i64_type,
        .u8 => &types.u8_type,
        .u16 => &types.u16_type,
        .u32 => &types.u32_type,
        .u64 => &types.u64_type,
        .usize => &types.usize_type,
        .isize => &types.isize_type,
    };
}

fn isIntLike(ty: *const types.Type) bool {
    return ty.kind == .int or ty.kind == .char or ty.kind == .enum_;
}

fn expectedInt(expected: ?*const types.Type) ?*const types.Type {
    if (expected) |ty| {
        if (ty.kind == .int) return ty;
    }
    return null;
}

fn typeName(ty: *const types.Type) []const u8 {
    return if (ty.name.len > 0) ty.name else "value";
}

fn intBits(ty: *const types.Type) u8 {
    const bits: u32 = switch (ty.kind) {
        .char, .bool => 8,
        .enum_ => 32,
        else => ty.bits,
    };
    return if (bits == 0) 8 else @intCast(bits);
}

fn isSigned(ty: *const types.Type) bool {
    return switch (ty.kind) {
        .char, .bool => false,
        .enum_ => true,
        else => ty.signed,
    };
}

fn fitsInt(value: i64, ty: *const types.Type) bool {
    const bits = intBits(ty);
    if (bits >= 64) {
        if (isSigned(ty)) return true;
        return value >= 0;
    }
    if (isSigned(ty)) {
        const limit: i64 = @as(i64, 1) << @intCast(bits - 1);
        return value >= -limit and value < limit;
    }
    const max: u64 = (@as(u64, 1) << @intCast(bits)) - 1;
    return value >= 0 and @as(u64, @intCast(value)) <= max;
}

fn normalize(value: i64, ty: *const types.Type) i64 {
    if (!isIntLike(ty) and ty.kind != .bool) return value;
    const bits = intBits(ty);
    if (bits >= 64) return value;
    const wide = @as(u64, @bitCast(value));
    const mask: u64 = (@as(u64, 1) << @intCast(bits)) - 1;
    const truncated = wide & mask;
    if (isSigned(ty)) {
        const sign_bit: u64 = @as(u64, 1) << @intCast(bits - 1);
        if (truncated & sign_bit != 0) {
            return @bitCast(truncated | ~mask);
        }
        return @bitCast(truncated);
    }
    return @intCast(truncated);
}

fn shiftLeft(value: i64, amount: i64) i64 {
    if (amount < 0 or amount >= 64) return 0;
    return value << @intCast(amount);
}

fn shiftRight(value: i64, amount: i64, signed: bool) i64 {
    if (amount < 0 or amount >= 64) return 0;
    if (signed) return value >> @intCast(amount);
    const unsigned: u64 = @bitCast(value);
    return @bitCast(unsigned >> @intCast(amount));
}

fn containsByValue(ty: *const types.Type, target: *const types.Type) bool {
    if (ty == target) return true;
    if (ty.kind == .array) return containsByValue(ty.elem.?, target);
    return false;
}

fn stmtAlwaysReturns(stmt: *ast.Stmt) bool {
    return switch (stmt.kind) {
        .return_ => true,
        .block => |stmts| blk: {
            for (stmts) |child| {
                if (stmtAlwaysReturns(child)) break :blk true;
            }
            break :blk false;
        },
        .if_ => |if_| blk: {
            if (if_.else_ == null) break :blk false;
            break :blk stmtAlwaysReturns(if_.then) and stmtAlwaysReturns(if_.else_.?);
        },
        .match => |match| blk: {
            if (match.arms.len == 0) break :blk false;
            var has_else = false;
            for (match.arms) |arm| {
                if (arm.is_else) has_else = true;
                if (!stmtAlwaysReturns(arm.body)) break :blk false;
            }
            break :blk has_else;
        },
        else => false,
    };
}

test "check a small module and fold constants" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag = diagnostics.Diagnostics.init(a);
    const source =
        \\const N: i32 = 2 + 3 * 4;
        \\fn add(a: i32, b: i32) -> i32 { return a + b; }
        \\fn main() -> i32 { return add(N, 1); }
    ;
    const tokens = try @import("lexer.zig").tokenize(a, source);
    var parser = @import("parser.zig").Parser.init(a, "test.ego", tokens, &diag);
    const program = try parser.parseProgram();
    var module = Module.init(a, "test.ego", "test", "", true, 0, program);
    var checker = Checker.init(a, &diag, &module);
    try checker.check();
    try std.testing.expect(!diag.hasErrors());
    try std.testing.expect(module.symbols.get("N").?.decl.?.const_ready);
    try std.testing.expectEqual(@as(i64, 14), module.symbols.get("N").?.decl.?.const_value);
}
