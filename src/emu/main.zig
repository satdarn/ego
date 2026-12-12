//! Command-line emulator: load a flat image or EGOEXE at address 0 and run it.

const std = @import("std");
const emu = @import("ego_emu");

const usage =
    \\Usage: ego-emu <image> [--disk <path>] [--max-steps <n>]
    \\
    \\Loads a flat binary or EGOEXE image at address 0, sets sp to the top of
    \\RAM, and runs until halt or poweroff. The process exits with the value of
    \\a0 & 0xFF.
    \\
;

const Output = struct {
    io: std.Io,
    file: std.Io.File,
    buffer: [4096]u8 = undefined,
    len: usize = 0,
    failed: bool = false,

    fn sink(context: ?*anyopaque, byte: u8) void {
        const self: *Output = @ptrCast(@alignCast(context.?));
        if (self.failed) return;
        if (self.len == self.buffer.len) self.flush();
        self.buffer[self.len] = byte;
        self.len += 1;
    }

    fn flush(self: *Output) void {
        if (self.len == 0) return;
        self.file.writeStreamingAll(self.io, self.buffer[0..self.len]) catch {
            self.failed = true;
        };
        self.len = 0;
    }
};

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;

    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.next();

    var image_path: ?[]const u8 = null;
    var disk_path: ?[]const u8 = null;
    var max_steps: ?u64 = null;

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            try writeStderr(io, usage);
            return 0;
        } else if (std.mem.eql(u8, arg, "--disk")) {
            disk_path = args.next() orelse {
                try writeStderr(io, "ego-emu: --disk requires a path\n");
                return 1;
            };
        } else if (std.mem.eql(u8, arg, "--max-steps")) {
            const text = args.next() orelse {
                try writeStderr(io, "ego-emu: --max-steps requires a number\n");
                return 1;
            };
            max_steps = std.fmt.parseInt(u64, text, 10) catch {
                try writeStderr(io, "ego-emu: invalid --max-steps value\n");
                return 1;
            };
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try writeStderr(io, "ego-emu: unknown option\n");
            return 1;
        } else if (image_path == null) {
            image_path = arg;
        } else {
            try writeStderr(io, "ego-emu: only one image may be given\n");
            return 1;
        }
    }

    const path = image_path orelse {
        try writeStderr(io, usage);
        return 1;
    };

    const image = std.Io.Dir.cwd().readFileAlloc(
        io,
        path,
        gpa,
        .limited(emu.default_ram_size + 1024 * 1024),
    ) catch |err| {
        try writeStderr(io, "ego-emu: failed to read image\n");
        return err;
    };
    defer gpa.free(image);

    var disk_owned: ?[]u8 = null;
    defer if (disk_owned) |disk| gpa.free(disk);
    if (disk_path) |disk_file| {
        disk_owned = std.Io.Dir.cwd().readFileAlloc(
            io,
            disk_file,
            gpa,
            .limited(64 * 1024 * 1024),
        ) catch |err| {
            try writeStderr(io, "ego-emu: failed to read disk image\n");
            return err;
        };
    }

    var machine = try emu.Machine.init(gpa, .{
        .ram_size = emu.default_ram_size,
        .disk = if (disk_owned) |disk| disk else &.{},
    });
    defer machine.deinit();

    if (emu.image.isEgoxe(image)) {
        _ = machine.loadExecutable(image) catch {
            try writeStderr(io, "ego-emu: invalid or oversized EGOEXE image\n");
            return 1;
        };
    } else {
        machine.loadImage(0, image) catch {
            try writeStderr(io, "ego-emu: image does not fit in RAM\n");
            return 1;
        };
    }

    var output = Output{
        .io = io,
        .file = std.Io.File.stdout(),
    };
    machine.bus.uart.tx_sink = .{
        .context = &output,
        .writeFn = Output.sink,
    };

    const run_result = machine.run(max_steps);
    output.flush();

    if (run_result) |_| {} else |err| switch (err) {
        error.StepLimit => {
            try writeStderr(io, "ego-emu: step limit reached\n");
            return 1;
        },
    }

    if (output.failed) {
        try writeStderr(io, "ego-emu: failed to write output\n");
        return 1;
    }

    return machine.exit_code;
}

fn writeStderr(io: std.Io, text: []const u8) !void {
    std.Io.File.stderr().writeStreamingAll(io, text) catch {};
}
