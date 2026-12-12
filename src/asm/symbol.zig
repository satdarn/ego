//! Sections and symbol records shared by the assembler and EGOEXE writer.

const std = @import("std");

/// The three output sections produced by the assembler.
pub const Section = enum(u2) {
    text = 0,
    data = 1,
    bss = 2,

    /// A human-readable section name.
    pub fn name(self: Section) []const u8 {
        return switch (self) {
            .text => ".text",
            .data => ".data",
            .bss => ".bss",
        };
    }
};

/// Symbol types from the EGOEXE symbol table.
pub const SymbolType = enum(u16) {
    none = 0,
    func = 1,
    object = 2,
    section = 3,
};

/// A resolved symbol ready to be written to an EGOEXE symbol table.
pub const Symbol = struct {
    /// The symbol name, allocated by the assembler.
    name: []const u8,
    /// Address relative to the image load base.
    value: u32,
    /// Size in bytes, currently always zero.
    size: u32 = 0,
    /// Kind of symbol.
    type: SymbolType = .none,
    /// Whether the symbol was exported with `.globl`.
    global: bool = false,
};

test "section names" {
    try std.testing.expectEqualStrings(".text", Section.text.name());
    try std.testing.expectEqualStrings(".bss", Section.bss.name());
}
