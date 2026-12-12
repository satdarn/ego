//! Tokenizer for Ego source files.
//!
//! The lexer produces a flat token stream with source locations. String and
//! character literals are decoded here, so the parser never sees escape
//! sequences.

const std = @import("std");

/// Lexical token kinds.
pub const Kind = enum {
    eof,
    identifier,
    integer,
    char_lit,
    string_lit,

    lparen,
    rparen,
    lbrace,
    rbrace,
    lbracket,
    rbracket,

    comma,
    semicolon,
    colon,
    dot,
    arrow,
    fat_arrow,

    assign,
    plus,
    minus,
    star,
    slash,
    percent,
    amp,
    pipe,
    caret,
    tilde,
    bang,
    shl,
    shr,

    lt,
    le,
    gt,
    ge,
    eq,
    ne,
    and_and,
    or_or,

    plus_eq,
    minus_eq,
    star_eq,
    slash_eq,
    percent_eq,
    amp_eq,
    pipe_eq,
    caret_eq,
    shl_eq,
    shr_eq,
};

/// A single lexical token.
pub const Token = struct {
    kind: Kind,
    /// Identifier text, or decoded string bytes for `string_lit`.
    text: []const u8 = "",
    /// Integer value for `integer` and `char_lit`.
    value: i64 = 0,
    line: u32 = 1,
    column: u32 = 1,
};

/// Errors produced by the lexer.
pub const LexError = error{
    OutOfMemory,
    InvalidCharacter,
    InvalidNumber,
    UnterminatedString,
    UnterminatedComment,
    InvalidEscape,
    InvalidCharLiteral,
};

/// Keywords of Ego 0.1, including primitive type names.
pub const keywords = [_][]const u8{
    "as",    "break", "const", "continue", "else",   "enum",    "extern",
    "false", "fn",    "for",   "if",       "import", "isize",   "let",
    "match", "null",  "pub",   "return",   "sizeof", "alignof", "struct",
    "true",  "type",  "usize", "var",      "void",   "while",   "i8",
    "i16",   "i32",   "i64",   "u8",       "u16",    "u32",     "u64",
    "bool",  "char",
};

/// Whether `text` is a reserved word.
pub fn isKeyword(text: []const u8) bool {
    inline for (keywords) |kw| {
        if (std.mem.eql(u8, text, kw)) return true;
    }
    return false;
}

/// A streaming lexer. Call `tokenize` for a complete stream.
pub const Lexer = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    index: usize = 0,
    line: u32 = 1,
    column: u32 = 1,

    pub fn run(self: *Lexer) LexError![]Token {
        var tokens = std.ArrayList(Token).empty;
        errdefer tokens.deinit(self.allocator);
        while (true) {
            const tok = try self.next();
            try tokens.append(self.allocator, tok);
            if (tok.kind == .eof) break;
        }
        return tokens.toOwnedSlice(self.allocator);
    }

    fn next(self: *Lexer) LexError!Token {
        while (self.index < self.source.len) {
            const c = self.source[self.index];
            switch (c) {
                ' ', '\t', '\r' => self.advance(),
                '\n' => {
                    self.advance();
                    self.line += 1;
                    self.column = 1;
                },
                '/' => {
                    if (self.peekAt(1) == '/') {
                        self.skipLineComment();
                        continue;
                    }
                    if (self.peekAt(1) == '*') {
                        try self.skipBlockComment();
                        continue;
                    }
                    return self.lexToken();
                },
                else => return self.lexToken(),
            }
        }
        return .{ .kind = .eof, .line = self.line, .column = self.column };
    }

    fn peekAt(self: *Lexer, offset: usize) u8 {
        const at = self.index + offset;
        if (at >= self.source.len) return 0;
        return self.source[at];
    }

    fn skipLineComment(self: *Lexer) void {
        while (self.index < self.source.len and self.source[self.index] != '\n') {
            self.advance();
        }
    }

    fn skipBlockComment(self: *Lexer) LexError!void {
        self.advance();
        self.advance();
        while (self.index < self.source.len) {
            if (self.source[self.index] == '*' and self.peekAt(1) == '/') {
                self.advance();
                self.advance();
                return;
            }
            if (self.source[self.index] == '\n') {
                self.advance();
                self.line += 1;
                self.column = 1;
            } else {
                self.advance();
            }
        }
        return error.UnterminatedComment;
    }

    fn lexToken(self: *Lexer) LexError!Token {
        const c = self.source[self.index];
        if (isIdentStart(c)) return self.identifier();
        if (std.ascii.isDigit(c)) return self.number();
        if (c == '"') return self.string();
        if (c == '\'') return self.charLiteral();
        return self.punctuation();
    }

    fn token(self: *Lexer, kind: Kind) Token {
        return .{ .kind = kind, .line = self.line, .column = self.column };
    }

    fn single(self: *Lexer, kind: Kind) Token {
        const result = self.token(kind);
        self.advance();
        return result;
    }

    fn punctuation(self: *Lexer) LexError!Token {
        const start_line = self.line;
        const start_column = self.column;
        const c = self.source[self.index];
        const c1 = self.peekAt(1);
        const c2 = self.peekAt(2);

        var kind: Kind = undefined;
        var width: usize = 1;
        switch (c) {
            '(' => kind = .lparen,
            ')' => kind = .rparen,
            '{' => kind = .lbrace,
            '}' => kind = .rbrace,
            '[' => kind = .lbracket,
            ']' => kind = .rbracket,
            ',' => kind = .comma,
            ';' => kind = .semicolon,
            ':' => kind = .colon,
            '~' => kind = .tilde,
            '.' => kind = .dot,
            '-' => if (c1 == '>') {
                kind = .arrow;
                width = 2;
            } else if (c1 == '=') {
                kind = .minus_eq;
                width = 2;
            } else {
                kind = .minus;
            },
            '+' => if (c1 == '=') {
                kind = .plus_eq;
                width = 2;
            } else {
                kind = .plus;
            },
            '*' => if (c1 == '=') {
                kind = .star_eq;
                width = 2;
            } else {
                kind = .star;
            },
            '/' => if (c1 == '=') {
                kind = .slash_eq;
                width = 2;
            } else {
                kind = .slash;
            },
            '%' => if (c1 == '=') {
                kind = .percent_eq;
                width = 2;
            } else {
                kind = .percent;
            },
            '&' => if (c1 == '&') {
                kind = .and_and;
                width = 2;
            } else if (c1 == '=') {
                kind = .amp_eq;
                width = 2;
            } else {
                kind = .amp;
            },
            '|' => if (c1 == '|') {
                kind = .or_or;
                width = 2;
            } else if (c1 == '=') {
                kind = .pipe_eq;
                width = 2;
            } else {
                kind = .pipe;
            },
            '^' => if (c1 == '=') {
                kind = .caret_eq;
                width = 2;
            } else {
                kind = .caret;
            },
            '!' => if (c1 == '=') {
                kind = .ne;
                width = 2;
            } else {
                kind = .bang;
            },
            '=' => if (c1 == '=') {
                kind = .eq;
                width = 2;
            } else if (c1 == '>') {
                kind = .fat_arrow;
                width = 2;
            } else {
                kind = .assign;
            },
            '<' => if (c1 == '<' and c2 == '=') {
                kind = .shl_eq;
                width = 3;
            } else if (c1 == '<') {
                kind = .shl;
                width = 2;
            } else if (c1 == '=') {
                kind = .le;
                width = 2;
            } else {
                kind = .lt;
            },
            '>' => if (c1 == '>' and c2 == '=') {
                kind = .shr_eq;
                width = 3;
            } else if (c1 == '>') {
                kind = .shr;
                width = 2;
            } else if (c1 == '=') {
                kind = .ge;
                width = 2;
            } else {
                kind = .gt;
            },
            else => return error.InvalidCharacter,
        }

        var i: usize = 0;
        while (i < width) : (i += 1) self.advance();
        return .{ .kind = kind, .line = start_line, .column = start_column };
    }

    fn identifier(self: *Lexer) Token {
        const start_line = self.line;
        const start_column = self.column;
        const start = self.index;
        while (self.index < self.source.len and isIdentContinue(self.source[self.index])) {
            self.advance();
        }
        return .{
            .kind = .identifier,
            .text = self.source[start..self.index],
            .line = start_line,
            .column = start_column,
        };
    }

    fn number(self: *Lexer) LexError!Token {
        const start_line = self.line;
        const start_column = self.column;
        const start = self.index;

        var base: u8 = 10;
        if (self.source[self.index] == '0' and self.index + 1 < self.source.len) {
            const prefix = self.source[self.index + 1];
            if (prefix == 'x' or prefix == 'X') {
                base = 16;
                self.advance();
                self.advance();
            } else if (prefix == 'b' or prefix == 'B') {
                base = 2;
                self.advance();
                self.advance();
            }
        }

        const digits_start = self.index;
        var digits = std.ArrayList(u8).empty;
        defer digits.deinit(self.allocator);
        while (self.index < self.source.len) {
            const c = self.source[self.index];
            if (c == '_') {
                self.advance();
                continue;
            }
            if (!isDigitForBase(c, base)) break;
            try digits.append(self.allocator, c);
            self.advance();
        }
        if (digits.items.len == 0) return error.InvalidNumber;

        const value = std.fmt.parseInt(u64, digits.items, base) catch return error.InvalidNumber;
        if (value > std.math.maxInt(u32)) return error.InvalidNumber;
        _ = digits_start;
        return .{
            .kind = .integer,
            .text = self.source[start..self.index],
            .value = @intCast(value),
            .line = start_line,
            .column = start_column,
        };
    }

    fn string(self: *Lexer) LexError!Token {
        const start_line = self.line;
        const start_column = self.column;
        self.advance();
        var out = std.ArrayList(u8).empty;
        errdefer out.deinit(self.allocator);
        while (self.index < self.source.len) {
            const c = self.source[self.index];
            if (c == '"') {
                self.advance();
                return .{
                    .kind = .string_lit,
                    .text = try out.toOwnedSlice(self.allocator),
                    .line = start_line,
                    .column = start_column,
                };
            }
            if (c == '\n') return error.UnterminatedString;
            if (c == '\\') {
                try self.decodeEscape(&out);
                continue;
            }
            try out.append(self.allocator, c);
            self.advance();
        }
        return error.UnterminatedString;
    }

    fn charLiteral(self: *Lexer) LexError!Token {
        const start_line = self.line;
        const start_column = self.column;
        self.advance();
        if (self.index >= self.source.len) return error.UnterminatedString;
        var value: u8 = 0;
        if (self.source[self.index] == '\\') {
            var out = std.ArrayList(u8).empty;
            defer out.deinit(self.allocator);
            try self.decodeEscape(&out);
            if (out.items.len != 1) return error.InvalidCharLiteral;
            value = out.items[0];
        } else {
            value = self.source[self.index];
            if (value == '\'' or value == '\n') return error.InvalidCharLiteral;
            self.advance();
        }
        if (self.index >= self.source.len or self.source[self.index] != '\'') {
            return error.InvalidCharLiteral;
        }
        self.advance();
        return .{
            .kind = .char_lit,
            .value = value,
            .line = start_line,
            .column = start_column,
        };
    }

    fn decodeEscape(self: *Lexer, out: *std.ArrayList(u8)) LexError!void {
        // self.index points at the backslash.
        self.advance();
        if (self.index >= self.source.len) return error.InvalidEscape;
        const escape = self.source[self.index];
        switch (escape) {
            'n' => {
                try out.append(self.allocator, '\n');
                self.advance();
            },
            't' => {
                try out.append(self.allocator, '\t');
                self.advance();
            },
            'r' => {
                try out.append(self.allocator, '\r');
                self.advance();
            },
            '\\' => {
                try out.append(self.allocator, '\\');
                self.advance();
            },
            '"' => {
                try out.append(self.allocator, '"');
                self.advance();
            },
            '\'' => {
                try out.append(self.allocator, '\'');
                self.advance();
            },
            '0' => {
                try out.append(self.allocator, 0);
                self.advance();
            },
            'x' => {
                if (self.index + 2 >= self.source.len) return error.InvalidEscape;
                const high = hexValue(self.source[self.index + 1]) orelse return error.InvalidEscape;
                const low = hexValue(self.source[self.index + 2]) orelse return error.InvalidEscape;
                try out.append(self.allocator, (high << 4) | low);
                self.advance();
                self.advance();
                self.advance();
            },
            else => return error.InvalidEscape,
        }
    }

    fn advance(self: *Lexer) void {
        self.index += 1;
        self.column += 1;
    }
};

/// Tokenize a whole source string. Tokens and decoded literals are owned by
/// `allocator`.
pub fn tokenize(allocator: std.mem.Allocator, source: []const u8) LexError![]Token {
    var lexer = Lexer{ .allocator = allocator, .source = source };
    return lexer.run();
}

fn isIdentStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_';
}

fn isIdentContinue(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isDigitForBase(c: u8, base: u8) bool {
    return switch (base) {
        2 => c == '0' or c == '1',
        10 => std.ascii.isDigit(c),
        16 => std.ascii.isHex(c),
        else => false,
    };
}

fn hexValue(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

test "tokenize keywords, literals, and operators" {
    const tokens = try tokenize(
        std.testing.allocator,
        "fn main() { var x: i32 = 0x1F; x <<= 2; return x; } // done\n",
    );
    defer {
        for (tokens) |t| {
            if (t.kind == .string_lit) std.testing.allocator.free(t.text);
        }
        std.testing.allocator.free(tokens);
    }
    try std.testing.expectEqual(Kind.identifier, tokens[0].kind);
    try std.testing.expectEqualStrings("fn", tokens[0].text);
    try std.testing.expectEqualStrings("main", tokens[1].text);
}

test "strings and chars decode escapes" {
    const tokens = try tokenize(std.testing.allocator, "\"a\\n\\x41\" '\\x42'\n");
    defer {
        for (tokens) |t| {
            if (t.kind == .string_lit) std.testing.allocator.free(t.text);
        }
        std.testing.allocator.free(tokens);
    }
    try std.testing.expectEqual(Kind.string_lit, tokens[0].kind);
    try std.testing.expectEqualSlices(u8, "a\nA", tokens[0].text);
    try std.testing.expectEqual(Kind.char_lit, tokens[1].kind);
    try std.testing.expectEqual(@as(i64, 'B'), tokens[1].value);
}

test "block comments do not nest but are skipped" {
    const tokens = try tokenize(std.testing.allocator, "/* a /* b */ 1\n");
    defer std.testing.allocator.free(tokens);
    try std.testing.expectEqual(Kind.integer, tokens[0].kind);
}
