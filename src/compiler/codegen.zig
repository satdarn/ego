//! Direct typed-AST to Ego assembly code generation.
//!
//! The generator uses a simple, deterministic strategy: every expression is
//! evaluated into a dedicated stack slot allocated for that AST node. Locals
//! and temporaries live below `fp`; the outgoing argument area sits at the
//! bottom of the frame at `sp`.

const std = @import("std");
const ast = @import("ast.zig");
const types = @import("types.zig");
const check = @import("check.zig");
const diagnostics = @import("diagnostics.zig");

const Module = check.Module;

/// Errors produced by code generation.
pub const GenError = error{
    OutOfMemory,
    Unsupported,
};

/// Generate assembly source for all reachable modules.
pub fn generate(
    allocator: std.mem.Allocator,
    diag: *diagnostics.Diagnostics,
    modules: []*Module,
    root: *Module,
    options: GeneratorOptions,
) GenError![]u8 {
    var gen = Generator{
        .allocator = allocator,
        .diag = diag,
        .modules = modules,
        .root = root,
        .options = options,
    };
    try gen.emitProgram();
    return gen.text.toOwnedSlice(allocator);
}

const Loop = struct {
    continue_label: []const u8,
    break_label: []const u8,
};

const Frame = struct {
    next_off: u32 = 8,
    frame_size: u32 = 16,
    out_size: u32 = 0,
    return_label: []const u8 = "",
    fn_decl: *ast.Decl = undefined,
    fn_: *ast.FnDecl = undefined,
    symbol: []const u8 = "",

    fn alloc(self: *Frame, size: u32, alignment: u32) u32 {
        const aligned = alignUp(self.next_off, alignment);
        self.next_off = aligned + size;
        return self.next_off;
    }
};

pub const GeneratorOptions = struct {
    no_start: bool = false,
};
const Generator = struct {
    allocator: std.mem.Allocator,
    diag: *diagnostics.Diagnostics,
    modules: []*Module,
    root: *Module,
    options: GeneratorOptions,
    text: std.ArrayListUnmanaged(u8) = .empty,
    label_counter: u32 = 0,
    frame: Frame = .{},
    loops: std.ArrayListUnmanaged(Loop) = .empty,
    reachable: std.AutoHashMapUnmanaged(*ast.Decl, void) = .empty,
    file: []const u8 = "",

    fn emit(self: *Generator, comptime fmt: []const u8, args: anytype) GenError!void {
        const line = try std.fmt.allocPrint(self.allocator, fmt, args);
        try self.text.appendSlice(self.allocator, line);
    }

    fn nextLabel(self: *Generator) ![]const u8 {
        const label = try std.fmt.allocPrint(self.allocator, "__L{d}", .{self.label_counter});
        self.label_counter += 1;
        return label;
    }

    fn errAt(self: *Generator, line: u32, column: u32, comptime fmt: []const u8, args: anytype) void {
        const file = if (self.file.len != 0) self.file else "<codegen>";
        self.diag.err(file, line, column, fmt, args) catch {};
    }

    fn emitProgram(self: *Generator) GenError!void {
        try self.prepareReachability();
        try self.emit(".text\n", .{});
        self.file = self.root.file;
        try self.emitStart();
        for (self.modules) |module| {
            self.file = module.file;
            for (module.program.decls) |decl| {
                switch (decl.kind) {
                    .fn_ => |*fd| {
                        if (!fd.is_extern and self.reachable.contains(decl)) try self.emitFunction(decl, fd);
                    },
                    else => {},
                }
            }
        }
        try self.emitData();
    }

    /// Mark functions reachable from the root `main` so unused library code is
    /// not emitted. The checker has already resolved direct calls and function
    /// values to their declarations.
    fn prepareReachability(self: *Generator) GenError!void {
        const main_sym = self.root.symbols.get("main") orelse return;
        if (main_sym.kind != .function) return;
        const decl = main_sym.decl orelse return;
        try self.markFunction(decl);
    }

    fn markFunction(self: *Generator, decl: *ast.Decl) GenError!void {
        if (self.reachable.contains(decl)) return;
        switch (decl.kind) {
            .fn_ => |*fd| {
                try self.reachable.put(self.allocator, decl, {});
                if (fd.is_extern) return;
                if (fd.body) |body| try self.markStmt(body);
            },
            else => {},
        }
    }

    fn markStmt(self: *Generator, stmt: *ast.Stmt) GenError!void {
        switch (stmt.kind) {
            .block => |stmts| for (stmts) |child| try self.markStmt(child),
            .let => |let| if (let.init) |init| try self.markExpr(init),
            .expr => |expr| try self.markExpr(expr),
            .if_ => |if_| {
                try self.markExpr(if_.cond);
                try self.markStmt(if_.then);
                if (if_.else_) |else_stmt| try self.markStmt(else_stmt);
            },
            .while_ => |w| {
                try self.markExpr(w.cond);
                try self.markStmt(w.body);
            },
            .for_ => |f| {
                if (f.init) |init| try self.markStmt(init);
                if (f.cond) |cond| try self.markExpr(cond);
                if (f.step) |step| try self.markExpr(step);
                try self.markStmt(f.body);
            },
            .match => |m| {
                try self.markExpr(m.value);
                for (m.arms) |arm| {
                    for (arm.patterns) |pattern| try self.markExpr(pattern);
                    try self.markStmt(arm.body);
                }
            },
            .return_ => |value| if (value) |expr| try self.markExpr(expr),
            .break_, .continue_ => {},
        }
    }

    fn markExpr(self: *Generator, expr: *ast.Expr) GenError!void {
        if (expr.resolved == .function) {
            if (expr.resolved_decl) |decl| try self.markFunction(decl);
        }
        switch (expr.kind) {
            .unary => |u| try self.markExpr(u.operand),
            .binary => |b| {
                try self.markExpr(b.lhs);
                try self.markExpr(b.rhs);
            },
            .assign => |a| {
                try self.markExpr(a.lhs);
                try self.markExpr(a.rhs);
            },
            .cast => |c| try self.markExpr(c.operand),
            .call => |c| {
                try self.markExpr(c.callee);
                for (c.args) |arg| try self.markExpr(arg);
            },
            .index => |i| {
                try self.markExpr(i.base);
                try self.markExpr(i.index);
            },
            .field => |f| try self.markExpr(f.base),
            .deref => |inner| try self.markExpr(inner),
            .addr_of => |inner| try self.markExpr(inner),
            .sizeof => |s| if (s.operand) |inner| try self.markExpr(inner),
            .alignof => |a| if (a.operand) |inner| try self.markExpr(inner),
            .struct_lit => |lit| for (lit.fields) |field| try self.markExpr(field.value),
            else => {},
        }
    }

    fn emitStart(self: *Generator) GenError!void {
        const has_main = blk: {
            const sym = self.root.symbols.get("main") orelse break :blk false;
            break :blk sym.kind == .function;
        };
        if (!has_main) {
            self.diag.err(self.root.file, 1, 1, "root module must define 'main'", .{}) catch {};
        }
        if (self.options.no_start) return;
        try self.emit(
            \\.globl _start
            \\_start:
            \\        li      a0, 0
            \\        li      a1, 0
            \\        li      a2, 0
            \\        call    main
            \\        halt
            \\
        , .{});
    }

    // ------------------------------------------------------------------
    // Functions
    // ------------------------------------------------------------------

    fn emitFunction(self: *Generator, decl: *ast.Decl, fd: *ast.FnDecl) GenError!void {
        if (fd.func_type == null or fd.func_type.?.kind != .func) return;
        self.frame = .{};
        self.frame.fn_decl = decl;
        self.frame.fn_ = fd;
        self.frame.symbol = decl.symbol_name;
        self.frame.return_label = try std.fmt.allocPrint(self.allocator, "{s}_ret", .{decl.symbol_name});
        self.loops.clearRetainingCapacity();

        self.setupFrame();
        self.frame.frame_size = alignUp(self.frame.next_off + self.frame.out_size, 16);
        if (self.frame.frame_size < 16) self.frame.frame_size = 16;

        const frame_size = self.frame.frame_size;
        try self.emit(
            \\
            \\{s}:
        , .{self.frame.symbol});
        try self.emitAddSp(-@as(i32, @intCast(frame_size)));
        try self.saveRegAt("ra", frame_size - 4);
        try self.saveRegAt("fp", frame_size - 8);
        try self.addRegImm("fp", "sp", frame_size);

        for (fd.params, 0..) |_, i| {
            if (i >= fd.locals.len) break;
            const local = fd.locals[i];
            if (i < 6) {
                const reg = argReg(i);
                try self.storeSlot(reg, local.slot);
            } else {
                try self.emit("        lw      t1, {d}(fp)\n", .{(i - 6) * 4});
                try self.storeSlot("t1", local.slot);
            }
        }

        if (fd.body) |body| try self.emitStmt(body);
        try self.emit("{s}:\n", .{self.frame.return_label});
        try self.subRegImm("sp", "fp", frame_size);
        try self.loadRegFromSp("ra", frame_size - 4);
        try self.loadRegFromSp("fp", frame_size - 8);
        try self.addRegImm("sp", "sp", frame_size);
        try self.emit("        ret\n", .{});
    }

    fn setupFrame(self: *Generator) void {
        const fd = self.frame.fn_;
        for (fd.locals) |*local| {
            const size = localSize(local.ty);
            const alignment = localAlignment(local.ty);
            local.slot = self.frame.alloc(size, alignment);
        }
        self.frame.out_size = self.computeOutgoing(fd.body);
        if (fd.body) |body| self.assignTemps(body);
    }

    fn localSize(ty: *const types.Type) u32 {
        if (types.isScalar(ty)) return 4;
        return @max(ty.size, 4);
    }

    fn localAlignment(ty: *const types.Type) u32 {
        if (types.isScalar(ty)) return 4;
        return @max(ty.alignment, 4);
    }

    fn computeOutgoing(self: *Generator, body: ?*ast.Stmt) u32 {
        _ = self;
        var max: u32 = 0;
        if (body) |stmt| scanStmtOutgoing(stmt, &max);
        return alignUp(max, 8);
    }

    fn assignTemps(self: *Generator, stmt: *ast.Stmt) void {
        switch (stmt.kind) {
            .block => |stmts| for (stmts) |s| self.assignTemps(s),
            .let => |let| if (let.init) |expr| self.assignExpr(expr),
            .expr => |expr| self.assignExpr(expr),
            .if_ => |if_| {
                self.assignExpr(if_.cond);
                self.assignTemps(if_.then);
                if (if_.else_) |e| self.assignTemps(e);
            },
            .while_ => |w| {
                self.assignExpr(w.cond);
                self.assignTemps(w.body);
            },
            .for_ => |f| {
                if (f.init) |i| self.assignTemps(i);
                if (f.cond) |c| self.assignExpr(c);
                if (f.step) |s| self.assignExpr(s);
                self.assignTemps(f.body);
            },
            .match => |m| {
                self.assignExpr(m.value);
                for (m.arms) |arm| {
                    for (arm.patterns) |p| self.assignExpr(p);
                    self.assignTemps(arm.body);
                }
            },
            .return_ => |v| if (v) |expr| self.assignExpr(expr),
            .break_, .continue_ => {},
        }
    }

    fn assignExpr(self: *Generator, expr: *ast.Expr) void {
        switch (expr.kind) {
            .unary => |u| self.assignExpr(u.operand),
            .binary => |b| {
                self.assignExpr(b.lhs);
                self.assignExpr(b.rhs);
            },
            .assign => |a| {
                self.assignExpr(a.lhs);
                self.assignExpr(a.rhs);
            },
            .cast => |c| self.assignExpr(c.operand),
            .call => |c| {
                self.assignExpr(c.callee);
                for (c.args) |arg| self.assignExpr(arg);
            },
            .index => |i| {
                self.assignExpr(i.base);
                self.assignExpr(i.index);
            },
            .field => |f| self.assignExpr(f.base),
            .deref => |inner| self.assignExpr(inner),
            .addr_of => |inner| self.assignExpr(inner),
            .sizeof => |s| if (s.operand) |inner| self.assignExpr(inner),
            .alignof => |a| if (a.operand) |inner| self.assignExpr(inner),
            .struct_lit => |lit| for (lit.fields) |field| self.assignExpr(field.value),
            else => {},
        }
        const ty = expr.ty orelse &types.i32_type;
        const size: u32 = if (types.isAggregate(ty)) @max(ty.size, 4) else 4;
        const alignment: u32 = if (types.isAggregate(ty)) @max(ty.alignment, 4) else 4;
        expr.temp = self.frame.alloc(size, alignment);
    }

    // ------------------------------------------------------------------
    // Statements
    // ------------------------------------------------------------------

    fn emitStmt(self: *Generator, stmt: *ast.Stmt) GenError!void {
        switch (stmt.kind) {
            .block => |stmts| for (stmts) |s| try self.emitStmt(s),
            .let => |let| {
                const fd = self.frame.fn_;
                if (stmt.local_index >= fd.locals.len) return;
                const local = fd.locals[stmt.local_index];
                if (let.init) |init| {
                    try self.evalExpr(init);
                    if (types.isAggregate(local.ty)) {
                        try self.copySlotToSlot(local.slot, init.temp, local.ty.size);
                    } else {
                        try self.loadSlot("t1", init.temp);
                        try self.storeLocal("t1", local.slot, local.ty);
                    }
                } else {
                    try self.zeroSlot(local.slot, localSize(local.ty));
                }
            },
            .expr => |expr| {
                switch (expr.kind) {
                    .assign => try self.assign(expr),
                    else => try self.evalExpr(expr),
                }
            },
            .if_ => |if_| {
                const else_label = try self.nextLabel();
                const end_label = try self.nextLabel();
                try self.evalExpr(if_.cond);
                try self.loadSlot("t1", if_.cond.temp);
                try self.emit("        beqz    t1, {s}\n", .{else_label});
                try self.emitStmt(if_.then);
                try self.emit("        j       {s}\n", .{end_label});
                try self.emit("{s}:\n", .{else_label});
                if (if_.else_) |else_stmt| try self.emitStmt(else_stmt);
                try self.emit("{s}:\n", .{end_label});
            },
            .while_ => |w| {
                const cond_label = try self.nextLabel();
                const body_label = try self.nextLabel();
                const end_label = try self.nextLabel();
                try self.emit("        j       {s}\n", .{cond_label});
                try self.emit("{s}:\n", .{body_label});
                try self.loops.append(self.allocator, .{
                    .continue_label = cond_label,
                    .break_label = end_label,
                });
                try self.emitStmt(w.body);
                _ = self.loops.pop();
                try self.emit("{s}:\n", .{cond_label});
                try self.evalExpr(w.cond);
                try self.loadSlot("t1", w.cond.temp);
                try self.emit("        bnez    t1, {s}\n", .{body_label});
                try self.emit("{s}:\n", .{end_label});
            },
            .for_ => |f| {
                const cond_label = try self.nextLabel();
                const body_label = try self.nextLabel();
                const step_label = try self.nextLabel();
                const end_label = try self.nextLabel();
                if (f.init) |init| try self.emitStmt(init);
                try self.emit("        j       {s}\n", .{cond_label});
                try self.emit("{s}:\n", .{body_label});
                try self.loops.append(self.allocator, .{
                    .continue_label = step_label,
                    .break_label = end_label,
                });
                try self.emitStmt(f.body);
                _ = self.loops.pop();
                try self.emit("{s}:\n", .{step_label});
                if (f.step) |step| {
                    switch (step.kind) {
                        .assign => try self.assign(step),
                        else => try self.evalExpr(step),
                    }
                }
                try self.emit("{s}:\n", .{cond_label});
                if (f.cond) |cond| {
                    try self.evalExpr(cond);
                    try self.loadSlot("t1", cond.temp);
                    try self.emit("        bnez    t1, {s}\n", .{body_label});
                } else {
                    try self.emit("        j       {s}\n", .{body_label});
                }
                try self.emit("{s}:\n", .{end_label});
            },
            .match => |m| {
                try self.evalExpr(m.value);
                const end_label = try self.nextLabel();
                for (m.arms) |arm| {
                    if (arm.is_else) {
                        // The checker guarantees this is the final arm; control
                        // falls through into it when no pattern matched.
                        try self.emitStmt(arm.body);
                        continue;
                    }
                    const arm_label = try self.nextLabel();
                    const skip_label = try self.nextLabel();
                    for (arm.patterns) |pattern| {
                        try self.loadSlot("t1", m.value.temp);
                        try self.emit("        li      t2, {d}\n", .{pattern.const_value});
                        try self.emit("        beq     t1, t2, {s}\n", .{arm_label});
                    }
                    try self.emit("        j       {s}\n", .{skip_label});
                    try self.emit("{s}:\n", .{arm_label});
                    try self.emitStmt(arm.body);
                    try self.emit("        j       {s}\n", .{end_label});
                    try self.emit("{s}:\n", .{skip_label});
                }
                try self.emit("{s}:\n", .{end_label});
            },
            .return_ => |value| {
                if (value) |v| {
                    try self.evalExpr(v);
                    try self.loadSlot("a0", v.temp);
                }
                try self.emit("        j       {s}\n", .{self.frame.return_label});
            },
            .break_ => {
                if (self.loops.items.len > 0) {
                    const loop = self.loops.items[self.loops.items.len - 1];
                    try self.emit("        j       {s}\n", .{loop.break_label});
                }
            },
            .continue_ => {
                if (self.loops.items.len > 0) {
                    const loop = self.loops.items[self.loops.items.len - 1];
                    try self.emit("        j       {s}\n", .{loop.continue_label});
                }
            },
        }
    }

    fn assign(self: *Generator, expr: *ast.Expr) GenError!void {
        const a = expr.kind.assign;
        const ty = a.lhs.ty orelse &types.i32_type;
        try self.genAddr(a.lhs);
        if (a.op == .assign) {
            try self.evalExpr(a.rhs);
            if (types.isAggregate(ty)) {
                try self.copySlotToRegAddr(a.lhs.temp, a.rhs.temp, ty.size);
            } else {
                try self.loadSlot("t1", a.rhs.temp);
                try self.loadSlot("t0", a.lhs.temp);
                try self.storeScalar("t1", "t0", 0, ty);
            }
            return;
        }

        // Compound assignment: preserve the old value across RHS evaluation.
        try self.loadSlot("t0", a.lhs.temp);
        try self.loadScalar("t1", "t0", 0, ty);
        try self.storeSlot("t1", expr.temp);
        try self.evalExpr(a.rhs);

        if (ty.kind == .pointer) {
            try self.loadSlot("t1", expr.temp);
            try self.loadSlot("t2", a.rhs.temp);
            const elem = ty.elem orelse return self.unsupported(expr, "pointer arithmetic");
            try self.scaleReg("t2", elem.size);
            switch (a.op) {
                .add => try self.emit("        add     t1, t1, t2\n", .{}),
                .sub => try self.emit("        sub     t1, t1, t2\n", .{}),
                else => return self.unsupported(expr, "pointer compound assignment"),
            }
        } else {
            try self.loadSlot("t1", expr.temp);
            try self.loadSlot("t2", a.rhs.temp);
            try self.emitBinaryOp(expr, a.op, ty, ty);
        }
        try self.loadSlot("t0", a.lhs.temp);
        try self.storeScalar("t1", "t0", 0, ty);
        try self.storeSlot("t1", expr.temp);
    }

    // ------------------------------------------------------------------
    // Expressions
    // ------------------------------------------------------------------

    fn evalExpr(self: *Generator, expr: *ast.Expr) GenError!void {
        if (expr.ty != null) {
            const ty = expr.ty.?;
            if (expr.const_known and !types.isAggregate(ty) and ty.kind != .void) {
                try self.storeImm(expr.temp, expr.const_value);
                return;
            }
        }
        switch (expr.kind) {
            .string_lit => {
                if (expr.string_label.len == 0) return self.unsupported(expr, "string literal");
                try self.emit("        la      t1, {s}\n", .{expr.string_label});
                try self.storeSlot("t1", expr.temp);
            },
            .ident => try self.evalIdent(expr),
            .unary => |u| {
                try self.evalExpr(u.operand);
                try self.loadSlot("t1", u.operand.temp);
                switch (u.op) {
                    .neg => try self.emit("        sub     t1, zero, t1\n", .{}),
                    .not => try self.emit("        xori    t1, t1, 1\n", .{}),
                    .bit_not => try self.emit("        xori    t1, t1, -1\n", .{}),
                }
                try self.storeSlot("t1", expr.temp);
            },
            .binary => |b| try self.binary(expr, b.op, b.lhs, b.rhs),
            .cast => |c| {
                try self.evalExpr(c.operand);
                try self.loadSlot("t1", c.operand.temp);
                const to = expr.ty.?;
                if (isIntLike(to)) try self.extendReg("t1", to);
                try self.storeSlot("t1", expr.temp);
            },
            .call => |c| try self.call(expr, c.callee, c.args),
            .index, .field, .deref => {
                const ty = expr.ty orelse &types.i32_type;
                try self.genAddr(expr);
                if (types.isAggregate(ty)) {
                    // The address currently lives in `expr.temp`; copy the
                    // pointed-to aggregate into the same slot.
                    try self.copyFromRegAddrToSlot(expr.temp, expr.temp, ty.size);
                } else {
                    try self.loadSlot("t0", expr.temp);
                    try self.loadScalar("t1", "t0", 0, ty);
                    try self.storeSlot("t1", expr.temp);
                }
            },
            .addr_of => |operand| {
                try self.genAddr(operand);
                try self.loadSlot("t1", operand.temp);
                try self.storeSlot("t1", expr.temp);
            },
            .struct_lit => |lit| try self.structLiteral(expr, lit),
            .assign => {
                try self.assign(expr);
            },
            else => {
                // Literals are handled by the constant shortcut above.
                try self.storeImm(expr.temp, expr.const_value);
            },
        }
    }

    fn evalIdent(self: *Generator, expr: *ast.Expr) GenError!void {
        switch (expr.resolved) {
            .local => {
                const fd = self.frame.fn_;
                if (expr.resolved_index >= fd.locals.len) return;
                const local = fd.locals[expr.resolved_index];
                if (types.isAggregate(local.ty)) {
                    try self.copySlotToSlot(expr.temp, local.slot, local.ty.size);
                } else {
                    try self.loadLocal("t1", local.slot, local.ty);
                    try self.storeSlot("t1", expr.temp);
                }
            },
            .global => {
                if (expr.symbol_name.len == 0) return self.unsupported(expr, "global");
                const ty = expr.ty orelse &types.i32_type;
                if (types.isAggregate(ty)) {
                    return self.unsupported(expr, "aggregate global value");
                }
                try self.emit("        la      t0, {s}\n", .{expr.symbol_name});
                try self.loadScalar("t1", "t0", 0, ty);
                try self.storeSlot("t1", expr.temp);
            },
            .function => {
                if (expr.symbol_name.len == 0) return self.unsupported(expr, "function value");
                try self.emit("        la      t1, {s}\n", .{expr.symbol_name});
                try self.storeSlot("t1", expr.temp);
            },
            else => return self.unsupported(expr, "identifier"),
        }
    }

    fn binary(self: *Generator, expr: *ast.Expr, op: ast.BinaryOp, lhs: *ast.Expr, rhs: *ast.Expr) GenError!void {
        if (op == .logical_and or op == .logical_or) {
            try self.logical(expr, op, lhs, rhs);
            return;
        }
        try self.evalExpr(lhs);
        try self.evalExpr(rhs);

        const lt = lhs.ty orelse &types.i32_type;
        const rt = rhs.ty orelse &types.i32_type;

        if (op == .eq or op == .ne or op == .lt or op == .le or op == .gt or op == .ge) {
            try self.loadSlot("t1", lhs.temp);
            try self.loadSlot("t2", rhs.temp);
            const unsigned = isUnsignedForCompare(lt);
            switch (op) {
                .eq => {
                    try self.emit("        xor     t1, t1, t2\n", .{});
                    try self.emit("        sltiu   t1, t1, 1\n", .{});
                },
                .ne => {
                    try self.emit("        xor     t1, t1, t2\n", .{});
                    try self.emit("        sltu    t1, zero, t1\n", .{});
                },
                .lt => try self.emit("        {s}     t1, t1, t2\n", .{if (unsigned) "sltu" else "slt"}),
                .gt => try self.emit("        {s}     t1, t2, t1\n", .{if (unsigned) "sltu" else "slt"}),
                .le => {
                    try self.emit("        {s}     t1, t2, t1\n", .{if (unsigned) "sltu" else "slt"});
                    try self.emit("        xori    t1, t1, 1\n", .{});
                },
                .ge => {
                    try self.emit("        {s}     t1, t1, t2\n", .{if (unsigned) "sltu" else "slt"});
                    try self.emit("        xori    t1, t1, 1\n", .{});
                },
                else => unreachable,
            }
            try self.storeSlot("t1", expr.temp);
            return;
        }

        // Pointer arithmetic.
        if (lt.kind == .pointer and rt.kind == .pointer) {
            try self.loadSlot("t1", lhs.temp);
            try self.loadSlot("t2", rhs.temp);
            try self.emit("        sub     t1, t1, t2\n", .{});
            const elem = lt.elem orelse return self.unsupported(expr, "pointer subtraction");
            if (elem.size != 1) {
                try self.emit("        li      t0, {d}\n", .{elem.size});
                try self.emit("        div     t1, t1, t0\n", .{});
            }
            try self.storeSlot("t1", expr.temp);
            return;
        }
        if (lt.kind == .pointer or rt.kind == .pointer) {
            try self.loadSlot("t1", lhs.temp);
            try self.loadSlot("t2", rhs.temp);
            if (lt.kind == .pointer) {
                const elem = lt.elem orelse return self.unsupported(expr, "pointer arithmetic");
                try self.scaleReg("t2", elem.size);
                try self.emit("        {s}     t1, t1, t2\n", .{if (op == .sub) "sub" else "add"});
            } else {
                const elem = rt.elem orelse return self.unsupported(expr, "pointer arithmetic");
                try self.scaleReg("t1", elem.size);
                try self.emit("        add     t1, t2, t1\n", .{});
            }
            try self.storeSlot("t1", expr.temp);
            return;
        }

        try self.loadSlot("t1", lhs.temp);
        try self.loadSlot("t2", rhs.temp);
        try self.emitBinaryOp(expr, op, lt, rt);
        try self.storeSlot("t1", expr.temp);
    }

    fn emitBinaryOp(self: *Generator, expr: *ast.Expr, op: anytype, lt: *const types.Type, rt: *const types.Type) GenError!void {
        _ = rt;
        const signed = isSignedForOp(lt);
        switch (op) {
            .add => try self.emit("        add     t1, t1, t2\n", .{}),
            .sub => try self.emit("        sub     t1, t1, t2\n", .{}),
            .mul => try self.emit("        mul     t1, t1, t2\n", .{}),
            .div => try self.emit("        {s}     t1, t1, t2\n", .{if (signed) "div" else "divu"}),
            .mod => try self.emit("        {s}     t1, t1, t2\n", .{if (signed) "rem" else "remu"}),
            .bit_and => try self.emit("        and     t1, t1, t2\n", .{}),
            .bit_or => try self.emit("        or      t1, t1, t2\n", .{}),
            .bit_xor => try self.emit("        xor     t1, t1, t2\n", .{}),
            .shl => try self.emit("        sll     t1, t1, t2\n", .{}),
            .shr => try self.emit("        {s}     t1, t1, t2\n", .{if (signed) "sra" else "srl"}),
            else => return self.unsupported(expr, "binary operator"),
        }
    }

    fn logical(self: *Generator, expr: *ast.Expr, op: ast.BinaryOp, lhs: *ast.Expr, rhs: *ast.Expr) GenError!void {
        const short_label = try self.nextLabel();
        const end_label = try self.nextLabel();
        try self.evalExpr(lhs);
        try self.loadSlot("t1", lhs.temp);
        if (op == .logical_and) {
            try self.emit("        beqz    t1, {s}\n", .{short_label});
            try self.evalExpr(rhs);
            try self.loadSlot("t1", rhs.temp);
            try self.emit("        beqz    t1, {s}\n", .{short_label});
            try self.emit("        li      t1, 1\n", .{});
            try self.emit("        j       {s}\n", .{end_label});
            try self.emit("{s}:\n", .{short_label});
            try self.emit("        li      t1, 0\n", .{});
        } else {
            try self.emit("        bnez    t1, {s}\n", .{short_label});
            try self.evalExpr(rhs);
            try self.loadSlot("t1", rhs.temp);
            try self.emit("        bnez    t1, {s}\n", .{short_label});
            try self.emit("        li      t1, 0\n", .{});
            try self.emit("        j       {s}\n", .{end_label});
            try self.emit("{s}:\n", .{short_label});
            try self.emit("        li      t1, 1\n", .{});
        }
        try self.emit("{s}:\n", .{end_label});
        try self.storeSlot("t1", expr.temp);
    }

    fn call(self: *Generator, expr: *ast.Expr, callee: *ast.Expr, args: []*ast.Expr) GenError!void {
        const direct = callee.resolved == .function and callee.symbol_name.len > 0;
        if (!direct) try self.evalExpr(callee);
        for (args) |arg| try self.evalExpr(arg);

        for (args, 0..) |arg, i| {
            if (i < 6) {
                try self.loadSlot(argReg(i), arg.temp);
            } else {
                try self.loadSlot("t1", arg.temp);
                try self.emit("        sw      t1, {d}(sp)\n", .{(i - 6) * 4});
            }
        }
        if (direct) {
            try self.emit("        call    {s}\n", .{callee.symbol_name});
        } else {
            try self.loadSlot("t1", callee.temp);
            try self.emit("        jalr    ra, 0(t1)\n", .{});
        }
        const ret = expr.ty orelse &types.void_type;
        if (ret.kind != .void) {
            try self.storeSlot("a0", expr.temp);
        }
    }

    fn structLiteral(self: *Generator, expr: *ast.Expr, lit: anytype) GenError!void {
        const ty = expr.ty orelse return self.unsupported(expr, "struct literal");
        if (ty.kind != .struct_) return self.unsupported(expr, "struct literal");

        // Zero the destination first so padding bytes are deterministic.
        try self.zeroSlot(expr.temp, ty.size);

        for (ty.fields) |field| {
            var value: ?*ast.Expr = null;
            for (lit.fields) |field_init| {
                if (std.mem.eql(u8, field_init.name, field.name)) {
                    value = field_init.value;
                    break;
                }
            }
            const init = value orelse continue;
            try self.evalExpr(init);
            if (types.isAggregate(field.ty)) {
                try self.copySlotToSlotAt(expr.temp, field.offset, init.temp, field.ty.size);
            } else {
                try self.loadSlot("t1", init.temp);
                try self.slotAddr("t0", expr.temp);
                try self.storeScalar("t1", "t0", field.offset, field.ty);
            }
        }
    }

    // ------------------------------------------------------------------
    // Address generation
    // ------------------------------------------------------------------

    fn genAddr(self: *Generator, expr: *ast.Expr) GenError!void {
        switch (expr.resolved) {
            .local => {
                const fd = self.frame.fn_;
                if (expr.resolved_index >= fd.locals.len) return;
                const local = fd.locals[expr.resolved_index];
                try self.slotAddr("t1", local.slot);
                try self.storeSlot("t1", expr.temp);
                return;
            },
            .global => {
                if (expr.symbol_name.len == 0) return self.unsupported(expr, "global address");
                try self.emit("        la      t1, {s}\n", .{expr.symbol_name});
                try self.storeSlot("t1", expr.temp);
                return;
            },
            else => {},
        }

        switch (expr.kind) {
            .ident => return self.unsupported(expr, "address of identifier"),
            .field => |field| {
                var struct_ty: *const types.Type = undefined;
                if (field.arrow) {
                    try self.evalExpr(field.base);
                    try self.loadSlot("t1", field.base.temp);
                    const ptr_ty = field.base.ty orelse return self.unsupported(expr, "field base");
                    if (ptr_ty.kind != .pointer) return self.unsupported(expr, "field base");
                    struct_ty = ptr_ty.elem orelse return self.unsupported(expr, "field base");
                } else {
                    try self.genAddr(field.base);
                    try self.loadSlot("t1", field.base.temp);
                    struct_ty = field.base.ty orelse return self.unsupported(expr, "field base");
                }
                const fields = struct_ty.fields;
                if (expr.resolved_index >= fields.len) return self.unsupported(expr, "field index");
                const offset = fields[expr.resolved_index].offset;
                if (offset != 0) {
                    try self.emit("        li      t0, {d}\n", .{offset});
                    try self.emit("        add     t1, t1, t0\n", .{});
                }
                try self.storeSlot("t1", expr.temp);
            },
            .index => |index| {
                const base_ty = index.base.ty orelse &types.i32_type;
                if (base_ty.kind == .pointer) {
                    try self.evalExpr(index.base);
                    try self.evalExpr(index.index);
                    try self.loadSlot("t1", index.base.temp);
                    try self.loadSlot("t2", index.index.temp);
                    const elem = base_ty.elem orelse return self.unsupported(expr, "index");
                    try self.scaleReg("t2", elem.size);
                    try self.emit("        add     t1, t1, t2\n", .{});
                    try self.storeSlot("t1", expr.temp);
                } else if (base_ty.kind == .array) {
                    try self.genAddr(index.base);
                    try self.evalExpr(index.index);
                    try self.loadSlot("t1", index.base.temp);
                    try self.loadSlot("t2", index.index.temp);
                    try self.scaleReg("t2", base_ty.elem.?.size);
                    try self.emit("        add     t1, t1, t2\n", .{});
                    try self.storeSlot("t1", expr.temp);
                } else {
                    return self.unsupported(expr, "index address");
                }
            },
            .deref => |operand| {
                try self.evalExpr(operand);
                try self.loadSlot("t1", operand.temp);
                try self.storeSlot("t1", expr.temp);
            },
            .struct_lit => return self.unsupported(expr, "address of struct literal"),
            else => return self.unsupported(expr, "lvalue address"),
        }
    }

    // ------------------------------------------------------------------
    // Data section
    // ------------------------------------------------------------------

    fn emitData(self: *Generator) GenError!void {
        for (self.modules) |module| {
            for (module.program.decls) |decl| {
                switch (decl.kind) {
                    .global => |gd| {
                        const ty = gd.resolved_type orelse continue;
                        if (decl.symbol_name.len == 0) continue;
                        if (gd.init) |init| {
                            if (ty.size > 4 or types.isAggregate(ty)) {
                                return self.unsupported(init, "large global initializer");
                            }
                            try self.emit(".data\n", .{});
                            try self.emit(".align {d}\n", .{log2Align(ty.alignment)});
                            try self.emit("{s}:\n", .{decl.symbol_name});
                            try self.emit(".word {d}\n", .{init.const_value});
                        } else {
                            try self.emit(".bss\n", .{});
                            try self.emit(".align {d}\n", .{log2Align(ty.alignment)});
                            try self.emit("{s}:\n", .{decl.symbol_name});
                            try self.emit(".space {d}\n", .{ty.size});
                        }
                    },
                    else => {},
                }
            }
        }
        for (self.modules) |module| {
            for (module.strings.items) |string| {
                try self.emit(".data\n", .{});
                try self.emit(".align 0\n", .{});
                try self.emit("{s}:\n", .{string.label});
                try self.emit(".byte ", .{});
                for (string.bytes, 0..) |byte, i| {
                    if (i != 0) try self.emit(",", .{});
                    try self.emit("{d}", .{byte});
                }
                if (string.bytes.len != 0) try self.emit(",", .{});
                try self.emit("0\n", .{});
            }
        }
    }

    // ------------------------------------------------------------------
    // Low-level helpers
    // ------------------------------------------------------------------

    fn unsupported(self: *Generator, expr: *ast.Expr, what: []const u8) GenError {
        self.errAt(expr.line, expr.column, "unsupported by stage-0 code generator: {s}", .{what});
        return error.Unsupported;
    }

    fn storeSlot(self: *Generator, reg: []const u8, slot: u32) GenError!void {
        try self.slotAddr("t0", slot);
        try self.emit("        sw      {s}, 0(t0)\n", .{reg});
    }

    fn loadSlot(self: *Generator, reg: []const u8, slot: u32) GenError!void {
        try self.slotAddr("t0", slot);
        try self.emit("        lw      {s}, 0(t0)\n", .{reg});
    }

    fn storeImm(self: *Generator, slot: u32, value: i64) GenError!void {
        try self.slotAddr("t0", slot);
        try self.emit("        li      t1, {d}\n", .{value});
        try self.emit("        sw      t1, 0(t0)\n", .{});
    }

    fn slotAddr(self: *Generator, reg: []const u8, slot: u32) GenError!void {
        if (slot <= 2000) {
            try self.emit("        addi    {s}, fp, -{d}\n", .{ reg, slot });
        } else {
            try self.emit("        li      {s}, {d}\n", .{ reg, slot });
            try self.emit("        sub     {s}, fp, {s}\n", .{ reg, reg });
        }
    }

    fn storeLocal(self: *Generator, reg: []const u8, slot: u32, ty: *const types.Type) GenError!void {
        try self.slotAddr("t0", slot);
        try self.storeScalar(reg, "t0", 0, ty);
    }

    fn loadLocal(self: *Generator, reg: []const u8, slot: u32, ty: *const types.Type) GenError!void {
        try self.slotAddr("t0", slot);
        try self.loadScalar(reg, "t0", 0, ty);
    }

    fn loadScalar(self: *Generator, reg: []const u8, base: []const u8, offset: u32, ty: *const types.Type) GenError!void {
        const mnemonic = switch (ty.size) {
            1 => if (isSignedForOp(ty)) "lb" else "lbu",
            2 => if (isSignedForOp(ty)) "lh" else "lhu",
            4 => "lw",
            else => return self.unsupportedSize(ty),
        };
        try self.emitMem(mnemonic, reg, base, offset);
    }

    fn storeScalar(self: *Generator, reg: []const u8, base: []const u8, offset: u32, ty: *const types.Type) GenError!void {
        const mnemonic = switch (ty.size) {
            1 => "sb",
            2 => "sh",
            4 => "sw",
            else => return self.unsupportedSize(ty),
        };
        try self.emitMem(mnemonic, reg, base, offset);
    }

    fn emitMem(self: *Generator, mnemonic: []const u8, reg: []const u8, base: []const u8, offset: u32) GenError!void {
        if (offset <= 2000) {
            try self.emit("        {s}      {s}, {d}({s})\n", .{ mnemonic, reg, offset, base });
        } else {
            const scratch = pickScratch(reg, base);
            try self.emit("        li      {s}, {d}\n", .{ scratch, offset });
            try self.emit("        add     {s}, {s}, {s}\n", .{ scratch, base, scratch });
            try self.emit("        {s}      {s}, 0({s})\n", .{ mnemonic, reg, scratch });
        }
    }

    fn extendReg(self: *Generator, reg: []const u8, ty: *const types.Type) GenError!void {
        const bits = intBits(ty);
        if (bits >= 32) return;
        const amount = 32 - bits;
        try self.emit("        slli    {s}, {s}, {d}\n", .{ reg, reg, amount });
        try self.emit("        {s}     {s}, {s}, {d}\n", .{ if (isSignedForOp(ty)) "srai" else "srli", reg, reg, amount });
    }

    fn scaleReg(self: *Generator, reg: []const u8, size: u32) GenError!void {
        switch (size) {
            1 => {},
            2 => try self.emit("        slli    {s}, {s}, 1\n", .{ reg, reg }),
            4 => try self.emit("        slli    {s}, {s}, 2\n", .{ reg, reg }),
            8 => try self.emit("        slli    {s}, {s}, 3\n", .{ reg, reg }),
            else => {
                try self.emit("        li      t0, {d}\n", .{size});
                try self.emit("        mul     {s}, {s}, t0\n", .{ reg, reg });
            },
        }
    }

    fn emitAddSp(self: *Generator, amount: i32) GenError!void {
        if (amount >= -2000 and amount <= 2000) {
            try self.emit("        addi    sp, sp, {d}\n", .{amount});
        } else {
            try self.emit("        li      t0, {d}\n", .{amount});
            try self.emit("        add     sp, sp, t0\n", .{});
        }
    }

    fn addRegImm(self: *Generator, dst: []const u8, src: []const u8, amount: u32) GenError!void {
        if (amount <= 2000) {
            try self.emit("        addi    {s}, {s}, {d}\n", .{ dst, src, amount });
        } else {
            try self.emit("        li      t0, {d}\n", .{amount});
            try self.emit("        add     {s}, {s}, t0\n", .{ dst, src });
        }
    }

    fn subRegImm(self: *Generator, dst: []const u8, src: []const u8, amount: u32) GenError!void {
        if (amount <= 2000) {
            try self.emit("        addi    {s}, {s}, -{d}\n", .{ dst, src, amount });
        } else {
            try self.emit("        li      t0, {d}\n", .{amount});
            try self.emit("        sub     {s}, {s}, t0\n", .{ dst, src });
        }
    }

    fn saveRegAt(self: *Generator, reg: []const u8, offset: u32) GenError!void {
        try self.frameAddr(offset);
        try self.emit("        sw      {s}, 0(t0)\n", .{reg});
    }

    fn loadRegFromSp(self: *Generator, reg: []const u8, offset: u32) GenError!void {
        try self.frameAddr(offset);
        try self.emit("        lw      {s}, 0(t0)\n", .{reg});
    }

    fn frameAddr(self: *Generator, offset: u32) GenError!void {
        if (offset <= 2000) {
            try self.emit("        addi    t0, sp, {d}\n", .{offset});
        } else {
            try self.emit("        li      t0, {d}\n", .{offset});
            try self.emit("        add     t0, sp, t0\n", .{});
        }
    }

    fn copySlotToSlot(self: *Generator, dst_slot: u32, src_slot: u32, size: u32) GenError!void {
        if (size == 0) return;
        try self.slotAddr("t0", dst_slot);
        try self.slotAddr("t1", src_slot);
        try self.copyRegs(size, 0);
    }

    fn copySlotToSlotAt(self: *Generator, dst_slot: u32, dst_off: u32, src_slot: u32, size: u32) GenError!void {
        if (size == 0) return;
        try self.slotAddr("t0", dst_slot);
        try self.slotAddr("t1", src_slot);
        try self.copyRegs(size, dst_off);
    }

    fn copySlotToRegAddr(self: *Generator, dst_addr_slot: u32, src_slot: u32, size: u32) GenError!void {
        if (size == 0) return;
        try self.loadSlot("t0", dst_addr_slot);
        try self.slotAddr("t1", src_slot);
        try self.copyRegs(size, 0);
    }

    fn copyFromRegAddrToSlot(self: *Generator, dst_slot: u32, src_addr_slot: u32, size: u32) GenError!void {
        if (size == 0) return;
        try self.loadSlot("t1", src_addr_slot);
        try self.slotAddr("t0", dst_slot);
        try self.copyRegs(size, 0);
    }

    fn copyRegs(self: *Generator, size: u32, dst_off: u32) GenError!void {
        var offset: u32 = 0;
        while (offset + 4 <= size) : (offset += 4) {
            try self.emitMem("lw", "t2", "t1", offset);
            try self.emitMem("sw", "t2", "t0", dst_off + offset);
        }
        while (offset < size) : (offset += 1) {
            try self.emitMem("lbu", "t2", "t1", offset);
            try self.emitMem("sb", "t2", "t0", dst_off + offset);
        }
    }

    fn zeroSlot(self: *Generator, slot: u32, size: u32) GenError!void {
        if (size == 0) return;
        try self.slotAddr("t0", slot);
        var offset: u32 = 0;
        while (offset + 4 <= size) : (offset += 4) {
            try self.emitMem("sw", "zero", "t0", offset);
        }
        while (offset < size) : (offset += 1) {
            try self.emitMem("sb", "zero", "t0", offset);
        }
    }

    fn unsupportedSize(self: *Generator, ty: *const types.Type) GenError {
        self.errAt(1, 1, "unsupported by stage-0 code generator: {d}-byte value of type '{s}'", .{
            ty.size,
            if (ty.name.len != 0) ty.name else "<anonymous>",
        });
        return error.Unsupported;
    }
};

fn pickScratch(reg: []const u8, base: []const u8) []const u8 {
    const candidates = [_][]const u8{ "t3", "t4", "t5" };
    for (candidates) |candidate| {
        if (!std.mem.eql(u8, candidate, reg) and !std.mem.eql(u8, candidate, base)) return candidate;
    }
    return "t5";
}

fn argReg(index: usize) []const u8 {
    return switch (index) {
        0 => "a0",
        1 => "a1",
        2 => "a2",
        3 => "a3",
        4 => "a4",
        5 => "a5",
        else => "t1",
    };
}

fn scanStmtOutgoing(stmt: *ast.Stmt, max: *u32) void {
    switch (stmt.kind) {
        .block => |stmts| for (stmts) |s| scanStmtOutgoing(s, max),
        .let => |let| if (let.init) |e| scanExprOutgoing(e, max),
        .expr => |e| scanExprOutgoing(e, max),
        .if_ => |if_| {
            scanExprOutgoing(if_.cond, max);
            scanStmtOutgoing(if_.then, max);
            if (if_.else_) |e| scanStmtOutgoing(e, max);
        },
        .while_ => |w| {
            scanExprOutgoing(w.cond, max);
            scanStmtOutgoing(w.body, max);
        },
        .for_ => |f| {
            if (f.init) |i| scanStmtOutgoing(i, max);
            if (f.cond) |c| scanExprOutgoing(c, max);
            if (f.step) |s| scanExprOutgoing(s, max);
            scanStmtOutgoing(f.body, max);
        },
        .match => |m| {
            scanExprOutgoing(m.value, max);
            for (m.arms) |arm| {
                for (arm.patterns) |p| scanExprOutgoing(p, max);
                scanStmtOutgoing(arm.body, max);
            }
        },
        .return_ => |v| if (v) |e| scanExprOutgoing(e, max),
        else => {},
    }
}

fn scanExprOutgoing(expr: *ast.Expr, max: *u32) void {
    switch (expr.kind) {
        .call => |call| {
            scanExprOutgoing(call.callee, max);
            if (call.args.len > 6) {
                const bytes: u32 = @intCast((call.args.len - 6) * 4);
                if (bytes > max.*) max.* = bytes;
            }
            for (call.args) |arg| scanExprOutgoing(arg, max);
        },
        .unary => |u| scanExprOutgoing(u.operand, max),
        .binary => |b| {
            scanExprOutgoing(b.lhs, max);
            scanExprOutgoing(b.rhs, max);
        },
        .assign => |a| {
            scanExprOutgoing(a.lhs, max);
            scanExprOutgoing(a.rhs, max);
        },
        .cast => |c| scanExprOutgoing(c.operand, max),
        .index => |i| {
            scanExprOutgoing(i.base, max);
            scanExprOutgoing(i.index, max);
        },
        .field => |f| scanExprOutgoing(f.base, max),
        .deref => |inner| scanExprOutgoing(inner, max),
        .addr_of => |inner| scanExprOutgoing(inner, max),
        .sizeof => |s| if (s.operand) |inner| scanExprOutgoing(inner, max),
        .alignof => |a| if (a.operand) |inner| scanExprOutgoing(inner, max),
        .struct_lit => |lit| for (lit.fields) |field| scanExprOutgoing(field.value, max),
        else => {},
    }
}

fn alignUp(value: u32, alignment: u32) u32 {
    if (alignment <= 1) return value;
    const remainder = value % alignment;
    if (remainder == 0) return value;
    return value + (alignment - remainder);
}

fn log2Align(alignment: u32) u32 {
    var value = alignment;
    var exponent: u32 = 0;
    while (value > 1) : (value >>= 1) exponent += 1;
    return exponent;
}

fn isIntLike(ty: *const types.Type) bool {
    return ty.kind == .int or ty.kind == .char or ty.kind == .enum_;
}

fn isSignedForOp(ty: *const types.Type) bool {
    return switch (ty.kind) {
        .char, .bool => false,
        .enum_ => true,
        .int => ty.signed,
        else => false,
    };
}

fn isUnsignedForCompare(ty: *const types.Type) bool {
    return switch (ty.kind) {
        .pointer, .func, .char, .bool => true,
        .enum_ => false,
        .int => !ty.signed,
        else => true,
    };
}

fn intBits(ty: *const types.Type) u8 {
    const bits: u32 = switch (ty.kind) {
        .char, .bool => 8,
        .enum_ => 32,
        else => ty.bits,
    };
    return if (bits == 0) 8 else @intCast(bits);
}
