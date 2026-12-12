//! Constant-expression AST and parser for the Ego assembler.

const std = @import("std");
const lexer = @import("lexer.zig");

const Token = lexer.Token;

/// Binary operators accepted in assembly expressions.
pub const BinaryOp = enum {
    add,
    sub,
    mul,
    div,
    rem,
    and_,
    or_,
    xor_,
    shl,
    shr,
};

/// A parsed constant expression. Nodes are allocated from the assembler arena.
pub const Expr = union(enum) {
    integer: i64,
    symbol: []const u8,
    local_ref: struct { number: u8, forward: bool },
    unary_neg: *Expr,
    binary: struct { op: BinaryOp, lhs: *Expr, rhs: *Expr },
};

/// Errors produced while parsing an expression.
pub const ParseError = error{
    OutOfMemory,
    UnexpectedToken,
    InvalidExpression,
    InvalidNumber,
};

/// A recursive-descent expression parser over a token slice.
pub const Parser = struct {
    allocator: std.mem.Allocator,
    tokens: []const Token,
    index: *usize,

    /// Parse one expression starting at `index`.
    pub fn parse(self: *Parser) ParseError!*Expr {
        return self.parseBinary(0);
    }

    fn peek(self: *Parser) Token {
        return self.tokens[self.index.*];
    }

    fn advance(self: *Parser) Token {
        const token = self.tokens[self.index.*];
        if (token.kind != .eof) self.index.* += 1;
        return token;
    }

    fn make(self: *Parser, value: Expr) ParseError!*Expr {
        const node = try self.allocator.create(Expr);
        node.* = value;
        return node;
    }

    fn parseBinary(self: *Parser, min_precedence: u8) ParseError!*Expr {
        var lhs = try self.parseUnary();
        while (true) {
            const token = self.peek();
            const precedence = precedenceOf(token.kind) orelse break;
            if (precedence < min_precedence) break;
            const op = binaryOp(token.kind) orelse break;
            _ = self.advance();
            const rhs = try self.parseBinary(precedence + 1);
            lhs = try self.make(.{ .binary = .{ .op = op, .lhs = lhs, .rhs = rhs } });
        }
        return lhs;
    }

    fn parseUnary(self: *Parser) ParseError!*Expr {
        const token = self.peek();
        switch (token.kind) {
            .minus => {
                _ = self.advance();
                const operand = try self.parseUnary();
                return self.make(.{ .unary_neg = operand });
            },
            .plus => {
                _ = self.advance();
                return self.parseUnary();
            },
            else => return self.parsePrimary(),
        }
    }

    fn parsePrimary(self: *Parser) ParseError!*Expr {
        const token = self.advance();
        return switch (token.kind) {
            .integer, .char => self.make(.{ .integer = token.value }),
            .identifier => self.make(.{ .symbol = token.text }),
            .local_ref => self.make(.{ .local_ref = .{
                .number = @intCast(token.value),
                .forward = token.forward,
            } }),
            .lparen => blk: {
                const inner = try self.parseBinary(0);
                if (self.peek().kind != .rparen) return error.InvalidExpression;
                _ = self.advance();
                break :blk inner;
            },
            else => error.UnexpectedToken,
        };
    }
};

fn precedenceOf(kind: lexer.Kind) ?u8 {
    return switch (kind) {
        .pipe => 1,
        .caret => 2,
        .amp => 3,
        .shl, .shr => 4,
        .plus, .minus => 5,
        .star, .slash, .percent => 6,
        else => null,
    };
}

fn binaryOp(kind: lexer.Kind) ?BinaryOp {
    return switch (kind) {
        .pipe => .or_,
        .caret => .xor_,
        .amp => .and_,
        .shl => .shl,
        .shr => .shr,
        .plus => .add,
        .minus => .sub,
        .star => .mul,
        .slash => .div,
        .percent => .rem,
        else => null,
    };
}

test "parse precedence" {
    const tokens = try lexer.tokenize(std.testing.allocator, "1 + 2 * 3\n");
    defer std.testing.allocator.free(tokens);
    var index: usize = 0;
    var parser = Parser{
        .allocator = std.testing.allocator,
        .tokens = tokens,
        .index = &index,
    };
    const tree = try parser.parse();
    defer freeTree(std.testing.allocator, tree);

    try std.testing.expect(tree.* == .binary);
    try std.testing.expectEqual(BinaryOp.add, tree.binary.op);
    try std.testing.expectEqual(@as(i64, 1), tree.binary.lhs.integer);
    try std.testing.expectEqual(BinaryOp.mul, tree.binary.rhs.binary.op);
}

fn freeTree(allocator: std.mem.Allocator, node: *Expr) void {
    switch (node.*) {
        .unary_neg => |inner| freeTree(allocator, inner),
        .binary => |b| {
            freeTree(allocator, b.lhs);
            freeTree(allocator, b.rhs);
        },
        else => {},
    }
    allocator.destroy(node);
}
