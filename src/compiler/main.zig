//! Command-line Ego compiler: compile a source file to an EGOEXE image or
//! emit the intermediate assembly text.

const std = @import("std");
const ego = @import("ego_compiler");

const usage =
    \\Usage: ego-cc [options] <input.ego>
    \\
    \\Options:
    \\  -o, --output <path>   Write output to <path>
    \\      --emit-asm        Emit assembly text instead of an image
    \\      --entry <symbol>  Entry-point symbol (default: _start)
    \\      --user            Produce a user executable instead of a kernel image
    \\      --no-symbols      Omit the debug symbol table
    \\      --stdlib <dir>    Use an on-disk standard library root
    \\      --no-start        Do not emit the generated _start stub
    \\      --link-asm <file> Prepend assembly from <file> (repeatable)
    \\  -h, --help            Show this help
    \\
    \\The default output is the input stem plus `.ego.exe`, or `.s` with
    \\`--emit-asm`.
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
    var entry_symbol: []const u8 = "_start";
    var kernel = true;
    var include_symbols = true;
    var emit_asm = false;
    var stdlib_dir: ?[]const u8 = null;
    var no_start = false;
    var link_asm_paths: std.ArrayListUnmanaged([]const u8) = .empty;
    defer link_asm_paths.deinit(gpa);

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            try writeStdout(io, usage);
            return 0;
        } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            output_path = args.next() orelse {
                try writeStderr(io, "ego-cc: --output requires a path\n");
                return 1;
            };
        } else if (std.mem.eql(u8, arg, "--entry")) {
            entry_symbol = args.next() orelse {
                try writeStderr(io, "ego-cc: --entry requires a symbol\n");
                return 1;
            };
        } else if (std.mem.eql(u8, arg, "--user")) {
            kernel = false;
        } else if (std.mem.eql(u8, arg, "--no-symbols")) {
            include_symbols = false;
        } else if (std.mem.eql(u8, arg, "--emit-asm")) {
            emit_asm = true;
        } else if (std.mem.eql(u8, arg, "--stdlib")) {
            stdlib_dir = args.next() orelse {
                try writeStderr(io, "ego-cc: --stdlib requires a path\n");
                return 1;
            };
        } else if (std.mem.eql(u8, arg, "--no-start")) {
            no_start = true;
        } else if (std.mem.eql(u8, arg, "--link-asm")) {
            const path = args.next() orelse {
                try writeStderr(io, "ego-cc: --link-asm requires a path\n");
                return 1;
            };
            link_asm_paths.append(gpa, path) catch {
                try writeStderr(io, "ego-cc: out of memory\n");
                return 1;
            };
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try writeStderr(io, "ego-cc: unknown option\n");
            return 1;
        } else if (input_path == null) {
            input_path = arg;
        } else {
            try writeStderr(io, "ego-cc: only one input file may be given\n");
            return 1;
        }
    }

    const input = input_path orelse {
        try writeStderr(io, usage);
        return 1;
    };

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const allocator = arena.allocator();

    const source = std.Io.Dir.cwd().readFileAlloc(io, input, allocator, .limited(16 * 1024 * 1024)) catch {
        try writeStderr(io, "ego-cc: failed to read input\n");
        return 1;
    };

    var link_asm: std.ArrayListUnmanaged([]const u8) = .empty;
    for (link_asm_paths.items) |path| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 * 1024 * 1024)) catch {
            const message = std.fmt.allocPrint(
                allocator,
                "ego-cc: failed to read --link-asm file '{s}'\n",
                .{path},
            ) catch "ego-cc: failed to read --link-asm file\n";
            try writeStderr(io, message);
            return 1;
        };
        link_asm.append(allocator, text) catch {
            try writeStderr(io, "ego-cc: out of memory\n");
            return 1;
        };
    }

    var loader = ego.driver.FileLoader{ .io = io };
    const options = ego.driver.Options{
        .loader = loader.loader(),
        .base_dir = std.fs.path.dirname(input) orelse "",
        .stdlib_dir = stdlib_dir,
        .entry = entry_symbol,
        .kernel = kernel,
        .include_symbols = include_symbols,
        .no_start = no_start,
        .link_asm = link_asm.items,
    };

    var diag = ego.Diagnostics.init(allocator);
    defer diag.deinit();

    const compilation = ego.driver.compileToAssembly(allocator, &diag, input, source, options) catch {
        try writeStderr(io, "ego-cc: compilation failed\n");
        return 1;
    };
    if (compilation == null) {
        try renderDiagnostics(io, &diag, allocator);
        return 1;
    }
    const comp = compilation.?;

    var owned_output: ?[]u8 = null;
    defer if (owned_output) |path| allocator.free(path);
    const output = output_path orelse blk: {
        owned_output = defaultOutputPath(allocator, input, emit_asm) catch {
            try writeStderr(io, "ego-cc: failed to choose output path\n");
            return 1;
        };
        break :blk owned_output.?;
    };

    if (emit_asm) {
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = comp.assembly }) catch {
            try writeStderr(io, "ego-cc: failed to write assembly\n");
            return 1;
        };
        return 0;
    }

    const image = ego.driver.writeImage(allocator, &diag, &comp, options) catch {
        try writeStderr(io, "ego-cc: image generation failed\n");
        return 1;
    };
    if (image == null) {
        try renderDiagnostics(io, &diag, allocator);
        return 1;
    }
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = image.? }) catch {
        try writeStderr(io, "ego-cc: failed to write output\n");
        return 1;
    };
    return 0;
}

fn renderDiagnostics(io: std.Io, diag: *ego.Diagnostics, allocator: std.mem.Allocator) !void {
    const text = diag.render(allocator) catch {
        try writeStderr(io, "ego-cc: failed to render diagnostics\n");
        return;
    };
    try writeStderr(io, text);
}

fn defaultOutputPath(allocator: std.mem.Allocator, input: []const u8, emit_asm: bool) ![]u8 {
    const dot = std.mem.lastIndexOfScalar(u8, input, '.');
    const stem = if (dot) |index| input[0..index] else input;
    if (emit_asm) return std.fmt.allocPrint(allocator, "{s}.s", .{stem});
    return std.fmt.allocPrint(allocator, "{s}.ego.exe", .{stem});
}

fn writeStdout(io: std.Io, text: []const u8) !void {
    try std.Io.File.stdout().writeStreamingAll(io, text);
}

fn writeStderr(io: std.Io, text: []const u8) !void {
    std.Io.File.stderr().writeStreamingAll(io, text) catch {};
}
