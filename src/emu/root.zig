//! Public API for the Ego emulator.

const isa = @import("ego_isa");

pub const cpu = @import("cpu.zig");
pub const bus = @import("bus.zig");
pub const devices = @import("devices.zig");
pub const machine = @import("machine.zig");
pub const image = @import("image.zig");

pub const Cpu = cpu.Cpu;
pub const Bus = bus.Bus;
pub const Machine = machine.Machine;
pub const Privilege = cpu.Privilege;
pub const memory = isa.memory;
pub const default_ram_size: usize = isa.memory.ram_size;

test {
    _ = @import("cpu.zig");
    _ = @import("bus.zig");
    _ = @import("devices.zig");
    _ = @import("machine.zig");
    _ = @import("image.zig");
    _ = @import("tests.zig");
}
