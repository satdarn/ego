//! Recursive-descent parser for Ego 0.1.
//!
//! The parser reports diagnostics and recovers at declaration boundaries so a
//! single bad declaration does not hide errors in the rest of the file.

const std = @import("std");
const lexer = @import("lexer.zig");
const ast = @import("ast.zig");
const types = @import("types.zig");
const diagnostics = @import("diagnostics.zig");

const Token = lexer.Token;
const Kind = lexer.Kind;

/// Errors produced while parsing.
pub const ParseError = error{
    OutOfMemory,
    ParseError,
};

/// A parser over one tokenized module.
pub const Parser = struct {
    allocator: std.mem.Allocator,
    file: []const u8,
    tokens: []const Token,
    index: usize = 0,
    diag: *diagnostics.Diagnostics,
    silent: u32 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        file: []const u8,
        tokens: []const Token,
        diag: *diagnostics.Diagnostics,
    ) Parser {
        return .{
            .allocator = allocator,
            .file = file,
            .tokens = tokens,
            .diag = diag,
        };
    }

    /// Parse an entire module. Recovers at declaration boundaries.
    pub fn parseProgram(self: *Parser) ParseError!*ast.Program {
        var imports = std.ArrayList(ast.Import).empty;
        var decls = std.ArrayList(*ast.Decl).empty;
        while (!self.atEof()) {
            if (self.atKeyword("import")) {
                const imp = self.parseImport() catch |err| switch (err) {
                    error.OutOfMemory => return err,
                    error.ParseError => {
                        self.recoverTopLevel();
                        continue;
                    },
                };
                try imports.append(self.allocator, imp);
                continue;
            }
            const decl = self.parseDecl() catch |err| switch (err) {
                error.OutOfMemory => return err,
                error.ParseError => {
                    self.recoverTopLevel();
                    continue;
                },
            };
            try decls.append(self.allocator, decl);
        }
        const program = try self.allocator.create(ast.Program);
        program.* = .{
            .imports = try imports.toOwnedSlice(self.allocator),
            .decls = try decls.toOwnedSlice(self.allocator),
        };
        return program;
    }

    // ------------------------------------------------------------------
    // Token helpers
    // ------------------------------------------------------------------

    fn current(self: *Parser) Token {
        return self.tokens[self.index];
    }

    fn peekKind(self: *Parser) Kind {
        return self.tokens[self.index].kind;
    }

    fn peekAt(self: *Parser, offset: usize) Token {
        const at = self.index + offset;
        if (at >= self.tokens.len) return self.tokens[self.tokens.len - 1];
        return self.tokens[at];
    }

    fn advance(self: *Parser) Token {
        const tok = self.tokens[self.index];
        if (tok.kind != .eof) self.index += 1;
        return tok;
    }

    fn atEof(self: *Parser) bool {
        return self.peekKind() == .eof;
    }

    fn check(self: *Parser, kind: Kind) bool {
        return self.peekKind() == kind;
    }

    fn match(self: *Parser, kind: Kind) bool {
        if (self.check(kind)) {
            _ = self.advance();
            return true;
        }
        return false;
    }

    fn atKeyword(self: *Parser, text: []const u8) bool {
        const tok = self.current();
        return tok.kind == .identifier and std.mem.eql(u8, tok.text, text);
    }

    fn matchKeyword(self: *Parser, text: []const u8) bool {
        if (self.atKeyword(text)) {
            _ = self.advance();
            return true;
        }
        return false;
    }

    fn expect(self: *Parser, kind: Kind, what: []const u8) ParseError!Token {
        if (!self.check(kind)) {
            const tok = self.current();
            return self.failAt(tok, "expected {s}", .{what});
        }
        return self.advance();
    }

    fn expectKeyword(self: *Parser, text: []const u8) ParseError!Token {
        if (!self.atKeyword(text)) {
            const tok = self.current();
            return self.failAt(tok, "expected '{s}'", .{text});
        }
        return self.advance();
    }

    fn ident(self: *Parser, what: []const u8) ParseError!Token {
        const tok = self.current();
        if (tok.kind != .identifier or lexer.isKeyword(tok.text)) {
            return self.failAt(tok, "expected {s}", .{what});
        }
        return self.advance();
    }

    fn failAt(self: *Parser, tok: Token, comptime fmt: []const u8, args: anytype) ParseError {
        if (self.silent == 0) {
            self.diag.err(self.file, tok.line, tok.column, fmt, args) catch {};
        }
        return error.ParseError;
    }

    fn recoverTopLevel(self: *Parser) void {
        var depth: i32 = 0;
        while (!self.atEof()) {
            const tok = self.current();
            switch (tok.kind) {
                .lbrace => {
                    depth += 1;
                    _ = self.advance();
                },
                .rbrace => {
                    _ = self.advance();
                    if (depth > 0) {
                        depth -= 1;
                        if (depth == 0) return;
                    } else return;
                },
                .semicolon => {
                    _ = self.advance();
                    if (depth == 0) return;
                },
                else => _ = self.advance(),
            }
        }
    }

    // ------------------------------------------------------------------
    // Node constructors
    // ------------------------------------------------------------------

    fn newExpr(self: *Parser, kind: ast.Expr.Kind, tok: Token) ParseError!*ast.Expr {
        const expr = try self.allocator.create(ast.Expr);
        expr.* = .{ .kind = kind, .line = tok.line, .column = tok.column };
        return expr;
    }

    fn newStmt(self: *Parser, kind: ast.Stmt.Kind, tok: Token) ParseError!*ast.Stmt {
        const stmt = try self.allocator.create(ast.Stmt);
        stmt.* = .{ .kind = kind, .line = tok.line, .column = tok.column };
        return stmt;
    }

    fn newTypeExpr(self: *Parser, kind: ast.TypeExpr.Kind, tok: Token) ParseError!*ast.TypeExpr {
        const node = try self.allocator.create(ast.TypeExpr);
        node.* = .{ .kind = kind, .line = tok.line, .column = tok.column };
        return node;
    }

    // ------------------------------------------------------------------
    // Imports and declarations
    // ------------------------------------------------------------------

    fn parseImport(self: *Parser) ParseError!ast.Import {
        const kw = self.advance();
        const path_tok = try self.expect(.string_lit, "import path string");
        var alias: ?[]const u8 = null;
        if (self.matchKeyword("as")) {
            alias = (try self.ident("import alias")).text;
        }
        _ = try self.expect(.semicolon, "';'");
        return .{
            .path = path_tok.text,
            .alias = alias,
            .line = kw.line,
            .column = kw.column,
        };
    }

    fn parseDecl(self: *Parser) ParseError!*ast.Decl {
        const start = self.current();
        const is_pub = self.matchKeyword("pub");
        const tok = self.current();
        if (tok.kind != .identifier) {
            return self.failAt(tok, "expected a declaration", .{});
        }

        const decl = try self.allocator.create(ast.Decl);
        if (self.matchKeyword("const")) {
            const name = (try self.ident("constant name")).text;
            _ = try self.expect(.colon, "':'");
            const ty = try self.parseType();
            _ = try self.expect(.assign, "'='");
            const value = try self.parseExpr();
            _ = try self.expect(.semicolon, "';'");
            decl.* = .{
                .pub_ = is_pub,
                .name = name,
                .line = start.line,
                .column = start.column,
                .kind = .{ .const_ = .{ .ty = ty, .value = value } },
            };
            return decl;
        }

        if (self.matchKeyword("type")) {
            const name = (try self.ident("type alias name")).text;
            _ = try self.expect(.assign, "'='");
            const ty = try self.parseType();
            _ = try self.expect(.semicolon, "';'");
            decl.* = .{
                .pub_ = is_pub,
                .name = name,
                .line = start.line,
                .column = start.column,
                .kind = .{ .type_alias = ty },
            };
            return decl;
        }

        if (self.matchKeyword("struct")) {
            const name = (try self.ident("struct name")).text;
            _ = try self.expect(.lbrace, "'{'");
            var fields = std.ArrayList(ast.FieldDecl).empty;
            while (!self.check(.rbrace) and !self.atEof()) {
                const field_tok = try self.ident("field name");
                _ = try self.expect(.colon, "':'");
                const ty = try self.parseType();
                try fields.append(self.allocator, .{
                    .name = field_tok.text,
                    .ty = ty,
                    .line = field_tok.line,
                    .column = field_tok.column,
                });
                if (!self.match(.comma)) break;
            }
            _ = try self.expect(.rbrace, "'}'");
            decl.* = .{
                .pub_ = is_pub,
                .name = name,
                .line = start.line,
                .column = start.column,
                .kind = .{ .struct_ = .{ .fields = try fields.toOwnedSlice(self.allocator) } },
            };
            return decl;
        }

        if (self.matchKeyword("enum")) {
            const name = (try self.ident("enum name")).text;
            _ = try self.expect(.lbrace, "'{'");
            var variants = std.ArrayList(ast.EnumVariant).empty;
            while (!self.check(.rbrace) and !self.atEof()) {
                const variant_tok = try self.ident("enum variant");
                var value: ?*ast.Expr = null;
                if (self.match(.assign)) value = try self.parseExpr();
                try variants.append(self.allocator, .{
                    .name = variant_tok.text,
                    .value = value,
                    .line = variant_tok.line,
                    .column = variant_tok.column,
                });
                if (!self.match(.comma)) break;
            }
            _ = try self.expect(.rbrace, "'}'");
            decl.* = .{
                .pub_ = is_pub,
                .name = name,
                .line = start.line,
                .column = start.column,
                .kind = .{ .enum_ = .{ .variants = try variants.toOwnedSlice(self.allocator) } },
            };
            return decl;
        }

        if (self.matchKeyword("extern")) {
            _ = try self.expectKeyword("fn");
            const fn_decl = try self.parseFnRest(start, true);
            decl.* = .{
                .pub_ = is_pub,
                .name = fn_decl.name,
                .line = start.line,
                .column = start.column,
                .kind = .{ .fn_ = fn_decl.decl },
            };
            return decl;
        }

        if (self.matchKeyword("fn")) {
            const fn_decl = try self.parseFnRest(start, false);
            decl.* = .{
                .pub_ = is_pub,
                .name = fn_decl.name,
                .line = start.line,
                .column = start.column,
                .kind = .{ .fn_ = fn_decl.decl },
            };
            return decl;
        }

        if (self.atKeyword("let") or self.atKeyword("var")) {
            const mutable = self.atKeyword("var");
            _ = self.advance();
            const name = (try self.ident("global name")).text;
            _ = try self.expect(.colon, "':'");
            const ty = try self.parseType();
            var init_expr: ?*ast.Expr = null;
            if (self.match(.assign)) init_expr = try self.parseExpr();
            _ = try self.expect(.semicolon, "';'");
            if (!mutable and init_expr == null) {
                return self.failAt(start, "'let' globals require an initializer", .{});
            }
            decl.* = .{
                .pub_ = is_pub,
                .name = name,
                .line = start.line,
                .column = start.column,
                .kind = .{ .global = .{ .mutable = mutable, .ty = ty, .init = init_expr } },
            };
            return decl;
        }

        return self.failAt(tok, "expected a declaration", .{});
    }

    const FnRest = struct { name: []const u8, decl: ast.FnDecl };

    fn parseFnRest(self: *Parser, start: Token, is_extern: bool) ParseError!FnRest {
        _ = start;
        const name_tok = try self.ident("function name");
        _ = try self.expect(.lparen, "'('");
        var params = std.ArrayList(ast.Param).empty;
        if (!self.check(.rparen)) {
            while (true) {
                const param_tok = try self.ident("parameter name");
                _ = try self.expect(.colon, "':'");
                const ty = try self.parseType();
                try params.append(self.allocator, .{
                    .name = param_tok.text,
                    .ty = ty,
                    .line = param_tok.line,
                    .column = param_tok.column,
                });
                if (!self.match(.comma)) break;
            }
        }
        _ = try self.expect(.rparen, "')'");
        var ret: ?*ast.TypeExpr = null;
        if (self.match(.arrow)) ret = try self.parseType();

        var body: ?*ast.Stmt = null;
        if (!is_extern) {
            body = try self.parseBlock();
        } else {
            _ = try self.expect(.semicolon, "';'");
        }
        return .{
            .name = name_tok.text,
            .decl = .{
                .params = try params.toOwnedSlice(self.allocator),
                .ret = ret,
                .body = body,
                .is_extern = is_extern,
            },
        };
    }

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    pub fn parseType(self: *Parser) ParseError!*ast.TypeExpr {
        const tok = self.current();
        if (self.match(.star)) {
            const inner = try self.parseType();
            return self.newTypeExpr(.{ .pointer = inner }, tok);
        }
        if (self.match(.lbracket)) {
            const len = try self.parseExpr();
            _ = try self.expect(.rbracket, "']'");
            const elem = try self.parseType();
            return self.newTypeExpr(.{ .array = .{ .len = len, .elem = elem } }, tok);
        }
        if (self.atKeyword("fn")) {
            _ = self.advance();
            _ = try self.expect(.lparen, "'('");
            var params = std.ArrayList(*ast.TypeExpr).empty;
            if (!self.check(.rparen)) {
                while (true) {
                    const param_ty = try self.parseType();
                    try params.append(self.allocator, param_ty);
                    if (!self.match(.comma)) break;
                }
            }
            _ = try self.expect(.rparen, "')'");
            var ret: ?*ast.TypeExpr = null;
            if (self.match(.arrow)) ret = try self.parseType();
            return self.newTypeExpr(.{
                .func = .{
                    .params = try params.toOwnedSlice(self.allocator),
                    .ret = ret,
                },
            }, tok);
        }
        if (self.match(.lparen)) {
            const inner = try self.parseType();
            _ = try self.expect(.rparen, "')'");
            return inner;
        }
        if (tok.kind == .identifier) {
            if (types.primitive(tok.text)) |_| {
                _ = self.advance();
                const prim = primFromText(tok.text).?;
                return self.newTypeExpr(.{ .primitive = prim }, tok);
            }
            if (!lexer.isKeyword(tok.text)) {
                var parts = std.ArrayList([]const u8).empty;
                try parts.append(self.allocator, (try self.ident("type name")).text);
                while (self.check(.dot)) {
                    _ = self.advance();
                    try parts.append(self.allocator, (try self.ident("type name")).text);
                }
                return self.newTypeExpr(.{ .named = try parts.toOwnedSlice(self.allocator) }, tok);
            }
        }
        return self.failAt(tok, "expected a type", .{});
    }

    // ------------------------------------------------------------------
    // Statements
    // ------------------------------------------------------------------

    fn parseBlock(self: *Parser) ParseError!*ast.Stmt {
        const start = try self.expect(.lbrace, "'{'");
        var stmts = std.ArrayList(*ast.Stmt).empty;
        while (!self.check(.rbrace) and !self.atEof()) {
            const stmt = try self.parseStatement();
            try stmts.append(self.allocator, stmt);
        }
        _ = try self.expect(.rbrace, "'}'");
        return self.newStmt(.{ .block = try stmts.toOwnedSlice(self.allocator) }, start);
    }

    fn parseStatement(self: *Parser) ParseError!*ast.Stmt {
        const tok = self.current();
        if (self.check(.lbrace)) return self.parseBlock();
        if (self.atKeyword("let") or self.atKeyword("var")) {
            const stmt = try self.parseLocalDecl();
            _ = try self.expect(.semicolon, "';'");
            return stmt;
        }
        if (self.atKeyword("if")) return self.parseIf();
        if (self.atKeyword("while")) return self.parseWhile();
        if (self.atKeyword("for")) return self.parseFor();
        if (self.atKeyword("match")) return self.parseMatch();
        if (self.atKeyword("return")) return self.parseReturn();
        if (self.matchKeyword("break")) {
            _ = try self.expect(.semicolon, "';'");
            return self.newStmt(.break_, tok);
        }
        if (self.matchKeyword("continue")) {
            _ = try self.expect(.semicolon, "';'");
            return self.newStmt(.continue_, tok);
        }
        const stmt = try self.parseSimpleStmt();
        _ = try self.expect(.semicolon, "';'");
        return stmt;
    }

    fn parseLocalDecl(self: *Parser) ParseError!*ast.Stmt {
        const tok = self.current();
        const mutable = self.atKeyword("var");
        if (self.matchKeyword("var")) {} else _ = try self.expectKeyword("let");
        const name = (try self.ident("variable name")).text;
        var ty: ?*ast.TypeExpr = null;
        if (self.match(.colon)) ty = try self.parseType();
        var init_expr: ?*ast.Expr = null;
        if (self.match(.assign)) init_expr = try self.parseExpr();
        if (!mutable and init_expr == null) {
            return self.failAt(tok, "'let' bindings require an initializer", .{});
        }
        return self.newStmt(.{ .let = .{
            .name = name,
            .mutable = mutable,
            .ty = ty,
            .init = init_expr,
        } }, tok);
    }

    fn parseIf(self: *Parser) ParseError!*ast.Stmt {
        const tok = self.advance();
        _ = try self.expect(.lparen, "'('");
        const cond = try self.parseExpr();
        _ = try self.expect(.rparen, "')'");
        const then = try self.parseStatement();
        var else_: ?*ast.Stmt = null;
        if (self.matchKeyword("else")) else_ = try self.parseStatement();
        return self.newStmt(.{ .if_ = .{ .cond = cond, .then = then, .else_ = else_ } }, tok);
    }

    fn parseWhile(self: *Parser) ParseError!*ast.Stmt {
        const tok = self.advance();
        _ = try self.expect(.lparen, "'('");
        const cond = try self.parseExpr();
        _ = try self.expect(.rparen, "')'");
        const body = try self.parseStatement();
        return self.newStmt(.{ .while_ = .{ .cond = cond, .body = body } }, tok);
    }

    fn parseFor(self: *Parser) ParseError!*ast.Stmt {
        const tok = self.advance();
        _ = try self.expect(.lparen, "'('");
        var initializer: ?*ast.Stmt = null;
        if (!self.check(.semicolon)) {
            if (self.atKeyword("let") or self.atKeyword("var")) {
                initializer = try self.parseLocalDecl();
            } else {
                initializer = try self.parseSimpleStmt();
            }
        }
        _ = try self.expect(.semicolon, "';'");
        var cond: ?*ast.Expr = null;
        if (!self.check(.semicolon)) cond = try self.parseExpr();
        _ = try self.expect(.semicolon, "';'");
        var step: ?*ast.Expr = null;
        if (!self.check(.rparen)) {
            const step_stmt = try self.parseSimpleStmt();
            step = switch (step_stmt.kind) {
                .expr => |expr| expr,
                else => return self.failAt(tok, "invalid for-loop step", .{}),
            };
        }
        _ = try self.expect(.rparen, "')'");
        const body = try self.parseStatement();
        return self.newStmt(.{ .for_ = .{
            .init = initializer,
            .cond = cond,
            .step = step,
            .body = body,
        } }, tok);
    }

    fn parseMatch(self: *Parser) ParseError!*ast.Stmt {
        const tok = self.advance();
        _ = try self.expect(.lparen, "'('");
        const value = try self.parseExpr();
        _ = try self.expect(.rparen, "')'");
        _ = try self.expect(.lbrace, "'{'");
        var arms = std.ArrayList(ast.MatchArm).empty;
        while (!self.check(.rbrace) and !self.atEof()) {
            const arm_tok = self.current();
            var is_else = false;
            var patterns = std.ArrayList(*ast.Expr).empty;
            if (self.matchKeyword("else")) {
                is_else = true;
            } else {
                while (true) {
                    const pat = try self.parseExpr();
                    try patterns.append(self.allocator, pat);
                    if (!self.match(.comma)) break;
                }
            }
            _ = try self.expect(.fat_arrow, "'=>'");
            const body = try self.parseStatement();
            try arms.append(self.allocator, .{
                .patterns = try patterns.toOwnedSlice(self.allocator),
                .is_else = is_else,
                .body = body,
                .line = arm_tok.line,
                .column = arm_tok.column,
            });
        }
        _ = try self.expect(.rbrace, "'}'");
        return self.newStmt(.{ .match = .{
            .value = value,
            .arms = try arms.toOwnedSlice(self.allocator),
        } }, tok);
    }

    fn parseReturn(self: *Parser) ParseError!*ast.Stmt {
        const tok = self.advance();
        var value: ?*ast.Expr = null;
        if (!self.check(.semicolon)) value = try self.parseExpr();
        _ = try self.expect(.semicolon, "';'");
        return self.newStmt(.{ .return_ = value }, tok);
    }

    /// Parse an expression or assignment without consuming a trailing `;`.
    fn parseSimpleStmt(self: *Parser) ParseError!*ast.Stmt {
        const tok = self.current();
        const lhs = try self.parseExpr();
        if (assignOp(self.peekKind())) |op| {
            _ = self.advance();
            const rhs = try self.parseExpr();
            const assign = try self.newExpr(.{ .assign = .{ .op = op, .lhs = lhs, .rhs = rhs } }, tok);
            return self.newStmt(.{ .expr = assign }, tok);
        }
        return self.newStmt(.{ .expr = lhs }, tok);
    }

    // ------------------------------------------------------------------
    // Expressions
    // ------------------------------------------------------------------

    pub fn parseExpr(self: *Parser) ParseError!*ast.Expr {
        return self.parseLogicalOr();
    }

    fn parseLogicalOr(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseLogicalAnd();
        while (self.match(.or_or)) {
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseLogicalAnd();
            lhs = try self.binary(.logical_or, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseLogicalAnd(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseBitOr();
        while (self.match(.and_and)) {
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseBitOr();
            lhs = try self.binary(.logical_and, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseBitOr(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseBitXor();
        while (self.match(.pipe)) {
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseBitXor();
            lhs = try self.binary(.bit_or, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseBitXor(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseBitAnd();
        while (self.match(.caret)) {
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseBitAnd();
            lhs = try self.binary(.bit_xor, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseBitAnd(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseEquality();
        while (self.match(.amp)) {
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseEquality();
            lhs = try self.binary(.bit_and, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseEquality(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseRelational();
        while (true) {
            const op: ast.BinaryOp = if (self.match(.eq))
                .eq
            else if (self.match(.ne))
                .ne
            else
                break;
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseRelational();
            lhs = try self.binary(op, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseRelational(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseShift();
        while (true) {
            const op: ast.BinaryOp = if (self.match(.lt))
                .lt
            else if (self.match(.le))
                .le
            else if (self.match(.gt))
                .gt
            else if (self.match(.ge))
                .ge
            else
                break;
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseShift();
            lhs = try self.binary(op, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseShift(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseAdditive();
        while (true) {
            const op: ast.BinaryOp = if (self.match(.shl))
                .shl
            else if (self.match(.shr))
                .shr
            else
                break;
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseAdditive();
            lhs = try self.binary(op, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseAdditive(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseMultiplicative();
        while (true) {
            const op: ast.BinaryOp = if (self.match(.plus))
                .add
            else if (self.match(.minus))
                .sub
            else
                break;
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseMultiplicative();
            lhs = try self.binary(op, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseMultiplicative(self: *Parser) ParseError!*ast.Expr {
        var lhs = try self.parseCast();
        while (true) {
            const op: ast.BinaryOp = if (self.match(.star))
                .mul
            else if (self.match(.slash))
                .div
            else if (self.match(.percent))
                .mod
            else
                break;
            const tok = self.tokens[self.index - 1];
            const rhs = try self.parseCast();
            lhs = try self.binary(op, lhs, rhs, tok);
        }
        return lhs;
    }

    fn parseCast(self: *Parser) ParseError!*ast.Expr {
        var expr = try self.parseUnary();
        while (self.matchKeyword("as")) {
            const tok = self.tokens[self.index - 1];
            const ty = try self.parseType();
            expr = try self.newExpr(.{ .cast = .{ .operand = expr, .ty = ty } }, tok);
        }
        return expr;
    }

    fn parseUnary(self: *Parser) ParseError!*ast.Expr {
        const tok = self.current();
        if (self.match(.minus)) {
            const operand = try self.parseUnary();
            return self.newExpr(.{ .unary = .{ .op = .neg, .operand = operand } }, tok);
        }
        if (self.match(.bang)) {
            const operand = try self.parseUnary();
            return self.newExpr(.{ .unary = .{ .op = .not, .operand = operand } }, tok);
        }
        if (self.match(.tilde)) {
            const operand = try self.parseUnary();
            return self.newExpr(.{ .unary = .{ .op = .bit_not, .operand = operand } }, tok);
        }
        if (self.match(.amp)) {
            const operand = try self.parseUnary();
            return self.newExpr(.{ .addr_of = operand }, tok);
        }
        if (self.match(.star)) {
            const operand = try self.parseUnary();
            return self.newExpr(.{ .deref = operand }, tok);
        }
        if (self.atKeyword("sizeof") or self.atKeyword("alignof")) {
            const is_sizeof = self.atKeyword("sizeof");
            _ = self.advance();
            return self.parseSizeof(tok, is_sizeof);
        }
        return self.parsePostfix();
    }

    fn parseSizeof(self: *Parser, tok: Token, is_sizeof: bool) ParseError!*ast.Expr {
        var ty: ?*ast.TypeExpr = null;
        var operand: ?*ast.Expr = null;
        if (self.check(.lparen)) {
            const saved = self.index;
            self.silent += 1;
            _ = self.advance();
            const attempt = self.parseType();
            const ok = blk: {
                if (attempt) |t| {
                    if (self.check(.rparen)) {
                        _ = self.advance();
                        ty = t;
                        break :blk true;
                    }
                } else |_| {}
                break :blk false;
            };
            self.silent -= 1;
            if (!ok) {
                self.index = saved;
                operand = try self.parseUnary();
            }
        } else {
            operand = try self.parseUnary();
        }
        if (is_sizeof) {
            return self.newExpr(.{ .sizeof = .{ .ty = ty, .operand = operand } }, tok);
        }
        return self.newExpr(.{ .alignof = .{ .ty = ty, .operand = operand } }, tok);
    }

    fn parsePostfix(self: *Parser) ParseError!*ast.Expr {
        var expr = try self.parsePrimary();
        while (true) {
            if (self.match(.lbracket)) {
                const tok = self.tokens[self.index - 1];
                const index = try self.parseExpr();
                _ = try self.expect(.rbracket, "']'");
                expr = try self.newExpr(.{ .index = .{ .base = expr, .index = index } }, tok);
            } else if (self.match(.dot)) {
                const tok = self.tokens[self.index - 1];
                const name = (try self.ident("field name")).text;
                expr = try self.newExpr(.{ .field = .{ .base = expr, .name = name, .arrow = false } }, tok);
            } else if (self.match(.arrow)) {
                const tok = self.tokens[self.index - 1];
                const name = (try self.ident("field name")).text;
                expr = try self.newExpr(.{ .field = .{ .base = expr, .name = name, .arrow = true } }, tok);
            } else if (self.match(.lparen)) {
                const tok = self.tokens[self.index - 1];
                var args = std.ArrayList(*ast.Expr).empty;
                if (!self.check(.rparen)) {
                    while (true) {
                        const arg = try self.parseExpr();
                        try args.append(self.allocator, arg);
                        if (!self.match(.comma)) break;
                    }
                }
                _ = try self.expect(.rparen, "')'");
                expr = try self.newExpr(.{ .call = .{
                    .callee = expr,
                    .args = try args.toOwnedSlice(self.allocator),
                } }, tok);
            } else break;
        }
        return expr;
    }

    fn parsePrimary(self: *Parser) ParseError!*ast.Expr {
        const tok = self.current();
        switch (tok.kind) {
            .integer => {
                _ = self.advance();
                return self.newExpr(.{ .int_lit = tok.value }, tok);
            },
            .char_lit => {
                _ = self.advance();
                return self.newExpr(.{ .char_lit = @intCast(tok.value) }, tok);
            },
            .string_lit => {
                _ = self.advance();
                return self.newExpr(.{ .string_lit = tok.text }, tok);
            },
            .lparen => {
                _ = self.advance();
                const expr = try self.parseExpr();
                _ = try self.expect(.rparen, "')'");
                return expr;
            },
            .identifier => {
                if (std.mem.eql(u8, tok.text, "true") or std.mem.eql(u8, tok.text, "false")) {
                    _ = self.advance();
                    return self.newExpr(.{ .bool_lit = std.mem.eql(u8, tok.text, "true") }, tok);
                }
                if (std.mem.eql(u8, tok.text, "null")) {
                    _ = self.advance();
                    return self.newExpr(.null_lit, tok);
                }
                if (lexer.isKeyword(tok.text)) {
                    return self.failAt(tok, "unexpected keyword '{s}'", .{tok.text});
                }
                if (self.looksLikeStructLiteral()) {
                    return self.parseStructLiteral();
                }
                _ = self.advance();
                return self.newExpr(.{ .ident = tok.text }, tok);
            },
            else => return self.failAt(tok, "expected an expression", .{}),
        }
    }

    fn looksLikeStructLiteral(self: *Parser) bool {
        var i = self.index;
        if (i >= self.tokens.len or self.tokens[i].kind != .identifier) return false;
        i += 1;
        while (i + 1 < self.tokens.len and
            self.tokens[i].kind == .dot and
            self.tokens[i + 1].kind == .identifier)
        {
            i += 2;
        }
        return i < self.tokens.len and self.tokens[i].kind == .lbrace;
    }

    fn parseStructLiteral(self: *Parser) ParseError!*ast.Expr {
        const tok = self.current();
        var parts = std.ArrayList([]const u8).empty;
        try parts.append(self.allocator, (try self.ident("type name")).text);
        while (self.check(.dot)) {
            _ = self.advance();
            try parts.append(self.allocator, (try self.ident("type name")).text);
        }
        _ = try self.expect(.lbrace, "'{'");
        var fields = std.ArrayList(ast.FieldInit).empty;
        if (!self.check(.rbrace)) {
            while (true) {
                const field_tok = try self.ident("field name");
                _ = try self.expect(.colon, "':'");
                const value = try self.parseExpr();
                try fields.append(self.allocator, .{
                    .name = field_tok.text,
                    .value = value,
                    .line = field_tok.line,
                    .column = field_tok.column,
                });
                if (!self.match(.comma)) break;
                if (self.check(.rbrace)) break;
            }
        }
        _ = try self.expect(.rbrace, "'}'");
        return self.newExpr(.{ .struct_lit = .{
            .path = try parts.toOwnedSlice(self.allocator),
            .fields = try fields.toOwnedSlice(self.allocator),
        } }, tok);
    }

    fn binary(
        self: *Parser,
        op: ast.BinaryOp,
        lhs: *ast.Expr,
        rhs: *ast.Expr,
        tok: Token,
    ) ParseError!*ast.Expr {
        return self.newExpr(.{ .binary = .{ .op = op, .lhs = lhs, .rhs = rhs } }, tok);
    }
};

fn assignOp(kind: Kind) ?ast.AssignOp {
    return switch (kind) {
        .assign => .assign,
        .plus_eq => .add,
        .minus_eq => .sub,
        .star_eq => .mul,
        .slash_eq => .div,
        .percent_eq => .mod,
        .amp_eq => .bit_and,
        .pipe_eq => .bit_or,
        .caret_eq => .bit_xor,
        .shl_eq => .shl,
        .shr_eq => .shr,
        else => null,
    };
}

fn primFromText(text: []const u8) ?types.Prim {
    if (std.mem.eql(u8, text, "void")) return .void;
    if (std.mem.eql(u8, text, "bool")) return .bool;
    if (std.mem.eql(u8, text, "char")) return .char;
    if (std.mem.eql(u8, text, "i8")) return .i8;
    if (std.mem.eql(u8, text, "i16")) return .i16;
    if (std.mem.eql(u8, text, "i32")) return .i32;
    if (std.mem.eql(u8, text, "i64")) return .i64;
    if (std.mem.eql(u8, text, "u8")) return .u8;
    if (std.mem.eql(u8, text, "u16")) return .u16;
    if (std.mem.eql(u8, text, "u32")) return .u32;
    if (std.mem.eql(u8, text, "u64")) return .u64;
    if (std.mem.eql(u8, text, "usize")) return .usize;
    if (std.mem.eql(u8, text, "isize")) return .isize;
    return null;
}

test "parse a simple function" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag = diagnostics.Diagnostics.init(arena.allocator());
    const tokens = try lexer.tokenize(arena.allocator(), "fn add(a: i32, b: i32) -> i32 { return a + b; }\n");
    var parser = Parser.init(arena.allocator(), "test.ego", tokens, &diag);
    const program = try parser.parseProgram();
    try std.testing.expectEqual(@as(usize, 1), program.decls.len);
    try std.testing.expectEqualStrings("add", program.decls[0].name);
    try std.testing.expect(!diag.hasErrors());
}
