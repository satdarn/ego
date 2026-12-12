//! Source diagnostics shared by every compiler pass.

const std = @import("std");

/// Whether a diagnostic is an error or a warning.
pub const Severity = enum {
    err,
    warning,

    pub fn label(self: Severity) []const u8 {
        return switch (self) {
            .err => "error",
            .warning => "warning",
        };
    }
};

/// One diagnostic, reported in `file:line:column: severity: message` form.
pub const Diagnostic = struct {
    file: []const u8,
    line: u32,
    column: u32,
    message: []const u8,
    severity: Severity,
};

/// An ordered collection of diagnostics. Error formatting allocates messages
/// in the arena that backs the diagnostics.
pub const Diagnostics = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayList(Diagnostic) = .empty,
    error_count: u32 = 0,

    pub fn init(allocator: std.mem.Allocator) Diagnostics {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Diagnostics) void {
        self.items.deinit(self.allocator);
    }

    pub fn hasErrors(self: Diagnostics) bool {
        return self.error_count > 0;
    }

    /// Add a preformatted diagnostic.
    pub fn add(
        self: *Diagnostics,
        severity: Severity,
        file: []const u8,
        line: u32,
        column: u32,
        message: []const u8,
    ) !void {
        try self.items.append(self.allocator, .{
            .file = file,
            .line = line,
            .column = column,
            .message = message,
            .severity = severity,
        });
        if (severity == .err) self.error_count += 1;
    }

    /// Add a formatted error diagnostic.
    pub fn err(
        self: *Diagnostics,
        file: []const u8,
        line: u32,
        column: u32,
        comptime fmt: []const u8,
        args: anytype,
    ) !void {
        const message = try std.fmt.allocPrint(self.allocator, fmt, args);
        try self.add(.err, file, line, column, message);
    }

    /// Add a formatted warning diagnostic.
    pub fn warning(
        self: *Diagnostics,
        file: []const u8,
        line: u32,
        column: u32,
        comptime fmt: []const u8,
        args: anytype,
    ) !void {
        const message = try std.fmt.allocPrint(self.allocator, fmt, args);
        try self.add(.warning, file, line, column, message);
    }

    /// Render all diagnostics as newline-terminated text.
    pub fn render(self: Diagnostics, allocator: std.mem.Allocator) ![]u8 {
        var out = std.ArrayList(u8).empty;
        errdefer out.deinit(allocator);
        for (self.items.items) |item| {
            const line = try std.fmt.allocPrint(
                allocator,
                "{s}:{d}:{d}: {s}: {s}\n",
                .{ item.file, item.line, item.column, item.severity.label(), item.message },
            );
            defer allocator.free(line);
            try out.appendSlice(allocator, line);
        }
        return out.toOwnedSlice(allocator);
    }
};

test "diagnostics render the documented format" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag = Diagnostics.init(arena.allocator());
    try diag.err("a.ego", 3, 7, "unknown name '{s}'", .{"foo"});
    try std.testing.expect(diag.hasErrors());
    const text = try diag.render(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("a.ego:3:7: error: unknown name 'foo'\n", text);
}
