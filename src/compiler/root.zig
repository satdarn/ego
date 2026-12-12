//! Ego compiler public API.

const std = @import("std");

pub const diagnostics = @import("diagnostics.zig");
pub const lexer = @import("lexer.zig");
pub const ast = @import("ast.zig");
pub const parser = @import("parser.zig");
pub const types = @import("types.zig");
pub const check = @import("check.zig");
pub const codegen = @import("codegen.zig");
pub const driver = @import("driver.zig");

pub const Diagnostic = diagnostics.Diagnostic;
pub const Diagnostics = diagnostics.Diagnostics;

test {
    _ = diagnostics;
    _ = lexer;
    _ = ast;
    _ = parser;
    _ = types;
    _ = check;
    _ = codegen;
    _ = driver;
    _ = @import("tests.zig");
}
