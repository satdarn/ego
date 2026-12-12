//! Public API for the Ego assembler and linker.

pub const lexer = @import("lexer.zig");
pub const expr = @import("expr.zig");
pub const symbol = @import("symbol.zig");
pub const assembler = @import("assembler.zig");
pub const egoxe = @import("egoxe.zig");
pub const disasm = @import("disasm.zig");

pub const Section = symbol.Section;
pub const SymbolType = symbol.SymbolType;
pub const Symbol = symbol.Symbol;
pub const Assembly = assembler.Assembly;
pub const Options = assembler.Options;
pub const assemble = assembler.assemble;

pub const EgoxeHeader = egoxe.Header;
pub const EgoxeWriteOptions = egoxe.WriteOptions;
pub const writeEgoxe = egoxe.write;
pub const parseEgoxe = egoxe.parse;
pub const disassemble = disasm.disassemble;
pub const disassembleImage = disasm.disassembleImage;
pub const formatInstruction = disasm.formatInstruction;

test {
    _ = @import("lexer.zig");
    _ = @import("expr.zig");
    _ = @import("symbol.zig");
    _ = @import("assembler.zig");
    _ = @import("egoxe.zig");
    _ = @import("disasm.zig");
    _ = @import("tests.zig");
}
