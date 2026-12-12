//! Command-line assembler: turn Ego assembly into an EGOEXE image.

const std = @import("std");
const ego = @import("ego_asm");

const usage =
    \\Usage: ego-asm [options] <input.s>
    \\
    \\Options:
    \\  -o, --output <path>   Write the image to <path> (default: input with .ego)
    \\      --entry <symbol>  Entry-point symbol (default: _start)
    \\      --user            Produce a user executable instead of a kernel image
    \\      --no-symbols      Omit the debug symbol table
    \\      --disasm <path>   Disassemble an EGOEXE or raw binary
    \\  -h, --help            Show this help
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;

    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.next();

    var input_path: ?[]const u8 = null;
    var output_path: ?[]const u8 = null;
    var disasm_path: ?[]const u8 = null;
    var entry_symbol: []const u8 = "_start";
    var kernel = true;
    var include_symbols = true;

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            try writeStdout(io, usage);
            return 0;
        } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            output_path = args.next() orelse {
                try writeStderr(io, "ego-asm: --output requires a path\n");
                return 1;
            };
        } else if (std.mem.eql(u8, arg, "--entry")) {
            entry_symbol = args.next() orelse {
                try writeStderr(io, "ego-asm: --entry requires a symbol\n");
                return 1;
            };
        } else if (std.mem.eql(u8, arg, "--user")) {
            kernel = false;
        } else if (std.mem.eql(u8, arg, "--no-symbols")) {
            include_symbols = false;
        } else if (std.mem.eql(u8, arg, "--disasm")) {
            disasm_path = args.next() orelse {
                try writeStderr(io, "ego-asm: --disasm requires a path\n");
                return 1;
            };
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try writeStderr(io, "ego-asm: unknown option\n");
            return 1;
        } else if (input_path == null) {
            input_path = arg;
        } else {
            try writeStderr(io, "ego-asm: only one input file may be given\n");
            return 1;
        }
    }

    if (disasm_path) |path| {
        const image = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024)) catch {
            try writeStderr(io, "ego-asm: failed to read image\n");
            return 1;
        };
        defer gpa.free(image);

        const text = if (ego.egoxe.isEgoxe(image))
            ego.disassembleImage(gpa, image) catch {
                try writeStderr(io, "ego-asm: invalid EGOEXE image\n");
                return 1;
            }
        else
            ego.disassemble(gpa, image, 0) catch {
                try writeStderr(io, "ego-asm: failed to disassemble\n");
                return 1;
            };
        defer gpa.free(text);
        try writeStdout(io, text);
        return 0;
    }

    const input = input_path orelse {
        try writeStderr(io, usage);
        return 1;
    };

    const source = std.Io.Dir.cwd().readFileAlloc(io, input, gpa, .limited(16 * 1024 * 1024)) catch {
        try writeStderr(io, "ego-asm: failed to read input\n");
        return 1;
    };
    defer gpa.free(source);

    const base_dir = std.fs.path.dirname(input) orelse "";

    var assembly = ego.assemble(gpa, source, .{
        .io = io,
        .base_dir = base_dir,
        .entry_symbol = entry_symbol,
    }) catch |err| {
        try writeStderr(io, "ego-asm: assembly failed: ");
        try writeStderr(io, @errorName(err));
        try writeStderr(io, "\n");
        return 1;
    };
    defer assembly.deinit();

    const image = ego.egoxe.write(gpa, &assembly, .{
        .kernel = kernel,
        .include_symbols = include_symbols,
    }) catch {
        try writeStderr(io, "ego-asm: failed to build image\n");
        return 1;
    };
    defer gpa.free(image);

    var owned_output: ?[]u8 = null;
    defer if (owned_output) |path| gpa.free(path);
    const output = output_path orelse blk: {
        owned_output = defaultOutputPath(gpa, input) catch {
            try writeStderr(io, "ego-asm: failed to choose output path\n");
            return 1;
        };
        break :blk owned_output.?;
    };

    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = image }) catch {
        try writeStderr(io, "ego-asm: failed to write output\n");
        return 1;
    };

    return 0;
}

fn defaultOutputPath(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const dot = std.mem.lastIndexOfScalar(u8, input, '.');
    const stem = if (dot) |index| input[0..index] else input;
    return std.fmt.allocPrint(allocator, "{s}.ego", .{stem});
}

fn writeStdout(io: std.Io, text: []const u8) !void {
    try std.Io.File.stdout().writeStreamingAll(io, text);
}

fn writeStderr(io: std.Io, text: []const u8) !void {
    std.Io.File.stderr().writeStreamingAll(io, text) catch {};
}
