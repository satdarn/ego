//! Tokenizer for Ego assembly source.

const std = @import("std");

/// Kinds of lexical tokens produced by the assembler lexer.
pub const Kind = enum {
    identifier,
    integer,
    string,
    char,
    local_ref,
    comma,
    lparen,
    rparen,
    colon,
    plus,
    minus,
    star,
    slash,
    percent,
    amp,
    pipe,
    caret,
    shl,
    shr,
    newline,
    eof,
};

/// A single lexical token.
pub const Token = struct {
    kind: Kind,
    /// Token text. For strings and characters this is the raw inner text,
    /// without the surrounding quotes. For all other tokens it points at the
    /// source bytes.
    text: []const u8 = "",
    /// Numeric value for integers and characters. For local references this is
    /// the numeric label identifier.
    value: i64 = 0,
    /// True for a forward local reference such as `1f`.
    forward: bool = false,
    line: u32 = 1,
    column: u32 = 1,
};

/// Errors produced by the lexer.
pub const LexError = error{
    OutOfMemory,
    InvalidCharacter,
    InvalidNumber,
    UnterminatedString,
    InvalidEscape,
    InvalidCharLiteral,
};

/// Tokenize an entire source string. The returned slice is owned by `allocator`.
pub fn tokenize(allocator: std.mem.Allocator, source: []const u8) LexError![]Token {
    var lexer = Lexer{
        .allocator = allocator,
        .source = source,
    };
    return lexer.run();
}

/// Streaming lexer for Ego assembly source.
pub const Lexer = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    index: usize = 0,
    line: u32 = 1,
    column: u32 = 1,

    fn run(self: *Lexer) LexError![]Token {
        var tokens = std.ArrayList(Token).empty;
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
                    const newline_token = self.token(.newline);
                    self.advance();
                    self.line += 1;
                    self.column = 1;
                    return newline_token;
                },
                ';' => {
                    while (self.index < self.source.len and self.source[self.index] != '\n') {
                        self.advance();
                    }
                },
                else => return self.lexToken(c),
            }
        }
        return self.token(.eof);
    }

    fn lexToken(self: *Lexer, c: u8) LexError!Token {
        return switch (c) {
            ',' => self.single(.comma),
            '(' => self.single(.lparen),
            ')' => self.single(.rparen),
            ':' => self.single(.colon),
            '+' => self.single(.plus),
            '-' => self.single(.minus),
            '*' => self.single(.star),
            '/' => self.single(.slash),
            '%' => self.single(.percent),
            '&' => self.single(.amp),
            '|' => self.single(.pipe),
            '^' => self.single(.caret),
            '<' => self.angle(.shl),
            '>' => self.angle(.shr),
            '"' => self.string(),
            '\'' => self.char(),
            else => {
                if (isIdentStart(c)) return self.identifier();
                if (std.ascii.isDigit(c)) return self.number();
                return error.InvalidCharacter;
            },
        };
    }

    fn token(self: *Lexer, kind: Kind) Token {
        return .{
            .kind = kind,
            .line = self.line,
            .column = self.column,
        };
    }

    fn single(self: *Lexer, kind: Kind) Token {
        const result = self.token(kind);
        self.advance();
        return result;
    }

    fn angle(self: *Lexer, doubled: Kind) LexError!Token {
        const start_line = self.line;
        const start_column = self.column;
        const first = self.source[self.index];
        self.advance();
        if (self.index >= self.source.len or self.source[self.index] != first) {
            return error.InvalidCharacter;
        }
        self.advance();
        return .{
            .kind = doubled,
            .line = start_line,
            .column = start_column,
        };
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
        while (self.index < self.source.len and isDigitForBase(self.source[self.index], base)) {
            self.advance();
        }
        if (self.index == digits_start) return error.InvalidNumber;

        // A decimal literal followed by `b` or `f` (and nothing else that could
        // continue an identifier) is a local label reference.
        if (base == 10 and self.index < self.source.len) {
            const suffix = self.source[self.index];
            if (suffix == 'b' or suffix == 'f') {
                const after = self.index + 1;
                if (after >= self.source.len or !isIdentContinue(self.source[after])) {
                    const label_number = std.fmt.parseInt(u8, self.source[start..self.index], 10) catch
                        return error.InvalidNumber;
                    self.advance();
                    return .{
                        .kind = .local_ref,
                        .text = self.source[start..self.index],
                        .value = label_number,
                        .forward = suffix == 'f',
                        .line = start_line,
                        .column = start_column,
                    };
                }
            }
        }

        const digits = self.source[digits_start..self.index];
        const value = std.fmt.parseInt(u64, digits, base) catch return error.InvalidNumber;
        if (value > std.math.maxInt(u32)) return error.InvalidNumber;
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
        self.advance(); // opening quote
        const inner_start = self.index;
        while (self.index < self.source.len) {
            const c = self.source[self.index];
            if (c == '\\') {
                self.advance();
                if (self.index >= self.source.len) return error.UnterminatedString;
                self.advance();
                continue;
            }
            if (c == '"') break;
            if (c == '\n') return error.UnterminatedString;
            self.advance();
        }
        if (self.index >= self.source.len) return error.UnterminatedString;
        const raw = self.source[inner_start..self.index];
        self.advance(); // closing quote
        return .{
            .kind = .string,
            .text = raw,
            .line = start_line,
            .column = start_column,
        };
    }

    fn char(self: *Lexer) LexError!Token {
        const start_line = self.line;
        const start_column = self.column;
        self.advance(); // opening quote
        const inner_start = self.index;
        while (self.index < self.source.len) {
            const c = self.source[self.index];
            if (c == '\\') {
                self.advance();
                if (self.index >= self.source.len) return error.UnterminatedString;
                self.advance();
                continue;
            }
            if (c == '\'') break;
            if (c == '\n') return error.UnterminatedString;
            self.advance();
        }
        if (self.index >= self.source.len) return error.UnterminatedString;
        const raw = self.source[inner_start..self.index];
        self.advance(); // closing quote

        return .{
            .kind = .char,
            .text = raw,
            .value = try decodeCharValue(raw),
            .line = start_line,
            .column = start_column,
        };
    }

    fn advance(self: *Lexer) void {
        self.index += 1;
        self.column += 1;
    }
};

fn isIdentStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_' or c == '.';
}

fn isIdentContinue(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.';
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

fn decodeCharValue(raw: []const u8) LexError!u8 {
    if (raw.len == 0) return error.InvalidCharLiteral;
    if (raw[0] != '\\') {
        if (raw.len != 1) return error.InvalidCharLiteral;
        return raw[0];
    }
    if (raw.len < 2) return error.InvalidEscape;
    return switch (raw[1]) {
        'n' => if (raw.len == 2) '\n' else error.InvalidCharLiteral,
        't' => if (raw.len == 2) '\t' else error.InvalidCharLiteral,
        'r' => if (raw.len == 2) '\r' else error.InvalidCharLiteral,
        '\\' => if (raw.len == 2) '\\' else error.InvalidCharLiteral,
        '"' => if (raw.len == 2) '"' else error.InvalidCharLiteral,
        '\'' => if (raw.len == 2) '\'' else error.InvalidCharLiteral,
        '0' => if (raw.len == 2) 0 else error.InvalidCharLiteral,
        'x' => blk: {
            if (raw.len != 4) return error.InvalidCharLiteral;
            const high = hexValue(raw[2]) orelse return error.InvalidEscape;
            const low = hexValue(raw[3]) orelse return error.InvalidEscape;
            break :blk (high << 4) | low;
        },
        else => error.InvalidEscape,
    };
}

/// Decode the escape sequences allowed inside strings and character literals.
pub fn decodeEscapes(allocator: std.mem.Allocator, raw: []const u8) LexError![]u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < raw.len) {
        const c = raw[i];
        if (c != '\\') {
            try out.append(allocator, c);
            i += 1;
            continue;
        }
        i += 1;
        if (i >= raw.len) return error.InvalidEscape;
        const escape = raw[i];
        switch (escape) {
            'n' => {
                try out.append(allocator, '\n');
                i += 1;
            },
            't' => {
                try out.append(allocator, '\t');
                i += 1;
            },
            'r' => {
                try out.append(allocator, '\r');
                i += 1;
            },
            '\\' => {
                try out.append(allocator, '\\');
                i += 1;
            },
            '"' => {
                try out.append(allocator, '"');
                i += 1;
            },
            '\'' => {
                try out.append(allocator, '\'');
                i += 1;
            },
            '0' => {
                try out.append(allocator, 0);
                i += 1;
            },
            'x' => {
                if (i + 2 >= raw.len) return error.InvalidEscape;
                const high = hexValue(raw[i + 1]) orelse return error.InvalidEscape;
                const low = hexValue(raw[i + 2]) orelse return error.InvalidEscape;
                try out.append(allocator, (high << 4) | low);
                i += 3;
            },
            else => return error.InvalidEscape,
        }
    }
    return out.toOwnedSlice(allocator);
}

test "tokenize a simple instruction line" {
    const tokens = try tokenize(std.testing.allocator, "addi a0, a1, -4 ; comment\n");
    defer std.testing.allocator.free(tokens);
    try std.testing.expectEqual(Kind.identifier, tokens[0].kind);
    try std.testing.expectEqualStrings("addi", tokens[0].text);
    try std.testing.expectEqual(Kind.identifier, tokens[1].kind);
    try std.testing.expectEqualStrings("a0", tokens[1].text);
    try std.testing.expectEqual(Kind.comma, tokens[2].kind);
    try std.testing.expectEqual(Kind.minus, tokens[5].kind);
    try std.testing.expectEqual(Kind.integer, tokens[6].kind);
    try std.testing.expectEqual(@as(i64, 4), tokens[6].value);
    try std.testing.expectEqual(Kind.newline, tokens[7].kind);
    try std.testing.expectEqual(Kind.eof, tokens[8].kind);
}

test "tokenize literals and local references" {
    const tokens = try tokenize(
        std.testing.allocator,
        "0x7F 0b1010 'A' 1b 2f \"hi\\n\"\n",
    );
    defer std.testing.allocator.free(tokens);
    try std.testing.expectEqual(@as(i64, 0x7F), tokens[0].value);
    try std.testing.expectEqual(@as(i64, 10), tokens[1].value);
    try std.testing.expectEqual(Kind.char, tokens[2].kind);
    try std.testing.expectEqual(@as(i64, 'A'), tokens[2].value);
    try std.testing.expectEqual(Kind.local_ref, tokens[3].kind);
    try std.testing.expect(!tokens[3].forward);
    try std.testing.expectEqual(Kind.local_ref, tokens[4].kind);
    try std.testing.expect(tokens[4].forward);
    try std.testing.expectEqual(Kind.string, tokens[5].kind);
    try std.testing.expectEqualStrings("hi\\n", tokens[5].text);
}

test "decode escapes" {
    const decoded = try decodeEscapes(std.testing.allocator, "a\\n\\x41\\0");
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, "a\nA\x00", decoded);
}

test "reject unterminated string" {
    try std.testing.expectError(error.UnterminatedString, tokenize(std.testing.allocator, "\"abc"));
}
