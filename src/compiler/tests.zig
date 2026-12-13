//! Compiler integration tests.
//!
//! These tests exercise the full pipeline: parse, check, generate assembly,
//! assemble it with `ego_asm`, write an EGOEXE image, load it in `ego_emu`, and
//! inspect the UART output and exit status.
//!
//! The conformance cases live in `lang/tests` and mirror the examples in
//! `docs/language.md` section 14.

const std = @import("std");
const emu = @import("ego_emu");
const driver = @import("driver.zig");
const diagnostics = @import("diagnostics.zig");
const lang_tests = @import("ego_lang_tests");

const hello_source = lang_tests.hello;
const factorial_source = lang_tests.factorial;
const structs_source = lang_tests.structs;
const enums_source = lang_tests.enums;
const arrays_source = lang_tests.arrays;

const factorial_output =
    \\0! = 1
    \\1! = 1
    \\2! = 2
    \\3! = 6
    \\4! = 24
    \\5! = 120
    \\6! = 720
    \\7! = 5040
    \\8! = 40320
    \\9! = 362880
    \\10! = 3628800
    \\
;

const Sink = struct {
    buffer: [8192]u8 = undefined,
    len: usize = 0,

    fn write(context: ?*anyopaque, byte: u8) void {
        const self: *Sink = @ptrCast(@alignCast(context.?));
        if (self.len < self.buffer.len) {
            self.buffer[self.len] = byte;
            self.len += 1;
        }
    }
};

const Expected = struct {
    output: []const u8 = "",
    exit_code: u8 = 0,
};

const ConformanceCase = struct {
    name: []const u8,
    source: []const u8,
    expected: Expected,
};

const conformance_cases = [_]ConformanceCase{
    .{ .name = "hello.ego", .source = hello_source, .expected = .{ .output = "hello, ego\n" } },
    .{ .name = "factorial.ego", .source = factorial_source, .expected = .{ .output = factorial_output } },
    .{ .name = "structs.ego", .source = structs_source, .expected = .{ .exit_code = 6 } },
    .{ .name = "enums.ego", .source = enums_source, .expected = .{ .output = "number\n" } },
    .{ .name = "arrays.ego", .source = arrays_source, .expected = .{ .exit_code = 7 } },
};

const MapFile = struct {
    path: []const u8,
    text: []const u8,
};

const MapLoader = struct {
    files: []const MapFile,

    fn loader(self: *MapLoader) driver.Loader {
        return .{ .context = @ptrCast(self), .load = load };
    }

    fn load(context: ?*anyopaque, allocator: std.mem.Allocator, path: []const u8) anyerror![]const u8 {
        _ = allocator;
        const self: *MapLoader = @ptrCast(@alignCast(context.?));
        for (self.files) |file| {
            if (std.mem.eql(u8, file.path, path)) return file.text;
        }
        return error.FileNotFound;
    }
};

fn compile(
    allocator: std.mem.Allocator,
    diag: *diagnostics.Diagnostics,
    source: []const u8,
    options: driver.Options,
) ![]u8 {
    const compilation = try driver.compileToAssembly(allocator, diag, "test.ego", source, options);
    if (compilation == null) return error.CompilationFailed;
    const image = try driver.writeImage(allocator, diag, &compilation.?, options);
    if (image == null) return error.ImageFailed;
    return image.?;
}

fn run(
    allocator: std.mem.Allocator,
    image: []const u8,
    expected: Expected,
) !void {
    var machine = try emu.Machine.init(allocator, .{});
    defer machine.deinit();
    var sink = Sink{};
    machine.bus.uart.tx_sink = .{ .context = &sink, .writeFn = Sink.write };
    _ = try machine.loadExecutable(image);
    try machine.run(1_000_000);
    try std.testing.expectEqualStrings(expected.output, sink.buffer[0..sink.len]);
    try std.testing.expectEqual(expected.exit_code, machine.exit_code);
}

fn compileAndRun(source: []const u8, expected: Expected) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);
    defer diag.deinit();
    const image = compile(allocator, &diag, source, .{}) catch |err| {
        if (err == error.CompilationFailed or err == error.ImageFailed) {
            const text = diag.render(allocator) catch "";
            std.debug.print("compiler diagnostics:\n{s}\n", .{text});
            return err;
        }
        return err;
    };
    try run(allocator, image, expected);
}

test "language conformance corpus" {
    for (conformance_cases) |case| {
        compileAndRun(case.source, case.expected) catch |err| {
            std.debug.print("conformance case failed: {s}\n", .{case.name});
            return err;
        };
    }
}

test "imports, type aliases, constants, and globals" {
    const files = [_]MapFile{
        .{
            .path = "./util.ego",
            .text =
            \\pub const MAGIC: i32 = 40;
            \\pub type Word = u32;
            \\pub fn twice(x: Word) -> Word { return x * 2; }
            \\
            ,
        },
    };
    var loader = MapLoader{ .files = &files };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);
    defer diag.deinit();

    const source =
        \\import "util.ego" as u;
        \\
        \\let GLOBAL: i32 = 2;
        \\
        \\pub fn main() -> i32 {
        \\    return u.MAGIC + u.twice(1) as i32 + GLOBAL;
        \\}
    ;
    const image = try compile(allocator, &diag, source, .{
        .loader = loader.loader(),
    });
    try run(allocator, image, .{ .exit_code = 44 });
}

test "control flow, casts, sizeof, function pointers, and pointer subtraction" {
    try compileAndRun(
        \\type Byte = u8;
        \\
        \\let BYTE: u8 = 7;
        \\let HALF: u16 = 300;
        \\var GLOBAL: i32 = 5;
        \\
        \\fn inc(x: i32) -> i32 { return x + 1; }
        \\
        \\fn apply(f: fn(i32) -> i32, x: i32) -> i32 {
        \\    return f(x);
        \\}
        \\
        \\pub fn main() -> i32 {
        \\    var arr: [4]i32;
        \\    var i: usize = 0;
        \\    for (i = 0; i < 4; i += 1) {
        \\        arr[i] = i as i32;
        \\    }
        \\    var p: *i32 = &arr[0];
        \\    var q: *i32 = &arr[3];
        \\    var d: isize = q - p;
        \\    var total: i32 = 0;
        \\    while (i > 0) {
        \\        i -= 1;
        \\        if (i == 2) { continue; }
        \\        total += arr[i];
        \\    }
        \\    return total + d as i32 + BYTE as i32 + HALF as i32 % 10
        \\        + apply(inc, GLOBAL) + sizeof(i32) as i32 + alignof(u8) as i32;
        \\}
    , .{ .exit_code = 25 });
}

test "unreachable functions with unsupported code are not emitted" {
    try compileAndRun(
        \\fn unused() -> i32 {
        \\    var value: i64 = 1;
        \\    return value as i32;
        \\}
        \\
        \\pub fn main() -> i32 {
        \\    return 7;
        \\}
    , .{ .exit_code = 7 });
}

test "indirect calls through local function pointers" {
    try compileAndRun(
        \\fn double(x: i32) -> i32 { return x * 2; }
        \\
        \\pub fn main() -> i32 {
        \\    var f: fn(i32) -> i32 = double;
        \\    return f(21);
        \\}
    , .{ .exit_code = 42 });
}

test "deterministic output" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);
    var other_diag = diagnostics.Diagnostics.init(allocator);

    const source =
        \\import "std/io.ego";
        \\pub fn main() -> i32 {
        \\    io.println("deterministic");
        \\    return 3;
        \\}
    ;

    const first = try compile(allocator, &diag, source, .{});
    const second = try compile(allocator, &other_diag, source, .{});
    try std.testing.expectEqualSlices(u8, first, second);
}

test "no_start with linked assembly boots" {
    const boot_asm =
        \\.text
        \\        .globl _start
        \\_start:
        \\        call    main
        \\        halt
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);
    defer diag.deinit();

    const source =
        \\import "std/io.ego";
        \\pub fn main() -> i32 {
        \\    io.print("linked\n");
        \\    return 0;
        \\}
    ;
    const image = try compile(allocator, &diag, source, .{
        .no_start = true,
        .link_asm = &.{boot_asm},
    });
    try run(allocator, image, .{ .output = "linked\n" });

    const again = try compile(allocator, &diag, source, .{
        .no_start = true,
        .link_asm = &.{boot_asm},
    });
    try std.testing.expectEqualSlices(u8, image, again);
}

test "linked assembly preserves block order" {
    const first_asm =
        \\.text
        \\        .globl first_symbol
        \\first_symbol:
        \\        ret
        \\
    ;
    const second_asm =
        \\.text
        \\        .globl second_symbol
        \\second_symbol:
        \\        ret
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);
    defer diag.deinit();

    const source =
        \\pub fn main() -> i32 {
        \\    return 0;
        \\}
    ;
    const compilation = try driver.compileToAssembly(allocator, &diag, "test.ego", source, .{
        .no_start = true,
        .link_asm = &.{ first_asm, second_asm },
    });
    try std.testing.expect(compilation != null);

    const assembly = compilation.?.assembly;
    const first_at = std.mem.indexOf(u8, assembly, ".globl first_symbol").?;
    const second_at = std.mem.indexOf(u8, assembly, ".globl second_symbol").?;
    try std.testing.expect(first_at < second_at);
    try std.testing.expect(first_at < std.mem.indexOf(u8, assembly, "main:").?);
}

test "linked assembly with duplicate _start is rejected" {
    const boot_asm =
        \\.text
        \\        .globl _start
        \\_start:
        \\        call    main
        \\        halt
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);
    defer diag.deinit();

    const source =
        \\pub fn main() -> i32 {
        \\    return 0;
        \\}
    ;
    const compilation = try driver.compileToAssembly(allocator, &diag, "test.ego", source, .{
        .link_asm = &.{boot_asm},
    });
    try std.testing.expect(compilation != null);

    const image = try driver.writeImage(allocator, &diag, &compilation.?, .{});
    try std.testing.expect(image == null);

    const text = try diag.render(allocator);
    try std.testing.expect(std.mem.indexOf(u8, text, "DuplicateSymbol") != null);
}

test "multiple independent diagnostics" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);

    const source =
        \\pub fn main() -> i32 {
        \\    let a: i32 = missing_a;
        \\    let b: i32 = missing_b;
        \\    return a + b;
        \\}
    ;

    const result = try driver.compileToAssembly(allocator, &diag, "test.ego", source, .{});
    try std.testing.expect(result == null or diag.hasErrors());
    const text = try diag.render(allocator);
    try std.testing.expect(std.mem.indexOf(u8, text, "missing_a") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "missing_b") != null);
}

test "invalid program is diagnosed without panicking" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);

    const source =
        \\pub struct Point { x: i32, y: i32 }
        \\
        \\pub fn main() -> i32 {
        \\    var p: Point = Point { x: 1 };
        \\    return p.z;
        \\}
    ;

    const result = try driver.compileToAssembly(allocator, &diag, "test.ego", source, .{});
    try std.testing.expect(result == null);
    const text = try diag.render(allocator);
    try std.testing.expect(std.mem.indexOf(u8, text, "missing field 'y'") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "struct has no field 'z'") != null);
}

test "unsupported 64-bit values produce a diagnostic" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var diag = diagnostics.Diagnostics.init(allocator);

    const source =
        \\pub fn main() -> i32 {
        \\    var value: i64 = 5;
        \\    return value as i32;
        \\}
    ;

    const result = try driver.compileToAssembly(allocator, &diag, "test.ego", source, .{});
    try std.testing.expect(result == null);
    const text = try diag.render(allocator);
    try std.testing.expect(std.mem.indexOf(u8, text, "unsupported by stage-0 code generator") != null);
}
