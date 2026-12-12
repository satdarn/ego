//! Control and status registers and trap causes for Ego ISA 0.1.

const std = @import("std");

/// A CSR address. Non-exhaustive because reserved CSRs are readable (as zero)
/// and writable (ignored).
pub const Csr = enum(u12) {
    mstatus = 0x000,
    mepc = 0x001,
    mcause = 0x002,
    mtvec = 0x003,
    mie = 0x004,
    mip = 0x005,
    mtval = 0x006,
    mscratch = 0x007,
    _,
};

/// A trap cause. Non-exhaustive because reserved causes may be produced by
/// future hardware.
pub const Cause = enum(u5) {
    timer = 0,
    uart = 1,
    block = 2,
    software = 3,
    illegal_instruction = 16,
    load_misaligned = 17,
    store_misaligned = 18,
    ecall_kernel = 19,
    ecall_user = 20,
    breakpoint = 21,
    instruction_misaligned = 22,
    access_fault = 23,
    page_fault = 24,
    arithmetic = 26,
    _,
};

/// Whether `cause` is an interrupt (causes 0-15) rather than an exception.
pub fn isInterrupt(cause: Cause) bool {
    return @backingInt(cause) < 16;
}

test "isInterrupt distinguishes interrupts from exceptions" {
    try std.testing.expect(isInterrupt(.timer));
    try std.testing.expect(isInterrupt(.software));
    try std.testing.expect(!isInterrupt(.illegal_instruction));
    try std.testing.expect(!isInterrupt(.arithmetic));
}

test "reserved csr and cause addresses are representable" {
    const reserved_csr: Csr = @fromBackingInt(@intCast(0xFFF));
    try std.testing.expectEqual(@as(u12, 0xFFF), @backingInt(reserved_csr));

    const reserved_cause: Cause = @fromBackingInt(@intCast(31));
    try std.testing.expect(!isInterrupt(reserved_cause));
}
