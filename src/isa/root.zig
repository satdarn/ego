//! Public API for the Ego ISA 0.1 module.

pub const reg = @import("reg.zig");
pub const opcode = @import("opcode.zig");
pub const csr = @import("csr.zig");
pub const memory = @import("memory.zig");
pub const instruction = @import("instruction.zig");

pub const Reg = reg.Reg;
pub const Opcode = opcode.Opcode;
pub const Csr = csr.Csr;
pub const Cause = csr.Cause;
pub const Instruction = instruction.Instruction;
pub const DecodeError = @import("decode.zig").DecodeError;
pub const EncodeError = @import("encode.zig").EncodeError;
pub const decode = @import("decode.zig").decode;
pub const encode = @import("encode.zig").encode;

test {
    _ = @import("reg.zig");
    _ = @import("opcode.zig");
    _ = @import("csr.zig");
    _ = @import("memory.zig");
    _ = @import("instruction.zig");
    _ = @import("decode.zig");
    _ = @import("encode.zig");
    _ = @import("tests.zig");
}
