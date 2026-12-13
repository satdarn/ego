//! End-to-end compilation: source files -> checked modules -> assembly -> image.
//!
//! The driver owns module discovery and import resolution. The checker requires
//! imported modules to be fully checked before their importer, so modules are
//! loaded and checked in post-order (depth first, dependencies first).
//!
//! For milestone 3 the compiler targets freestanding kernel images: a generated
//! `_start` calls `main(0, null, null)` and then executes `halt`.

const std = @import("std");
const ast = @import("ast.zig");
const lexer = @import("lexer.zig");
const parser = @import("parser.zig");
const check = @import("check.zig");
const codegen = @import("codegen.zig");
const diagnostics = @import("diagnostics.zig");
const ego_asm = @import("ego_asm");
const std_sources = @import("ego_std");

pub const CompileError = error{OutOfMemory};

/// User-provided source loader for imports that are not part of the embedded
/// standard library.
pub const Loader = struct {
    context: ?*anyopaque = null,
    load: *const fn (context: ?*anyopaque, allocator: std.mem.Allocator, path: []const u8) anyerror![]const u8,
};

/// Filesystem-backed loader used by the `ego-cc` CLI.
pub const FileLoader = struct {
    io: std.Io,

    pub fn loader(self: *FileLoader) Loader {
        return .{ .context = @ptrCast(self), .load = load };
    }

    fn load(context: ?*anyopaque, allocator: std.mem.Allocator, path: []const u8) anyerror![]const u8 {
        const self: *FileLoader = @ptrCast(@alignCast(context.?));
        return std.Io.Dir.cwd().readFileAlloc(
            self.io,
            path,
            allocator,
            .limited(16 * 1024 * 1024),
        );
    }
};

/// Compilation options.
pub const Options = struct {
    /// Source loader for relative imports. The embedded standard library is used
    /// for `std/...` paths unless `stdlib_dir` is set.
    loader: ?Loader = null,
    /// Directory used to resolve imports from the root file.
    base_dir: []const u8 = "",
    /// Optional on-disk standard-library root containing `std/`.
    stdlib_dir: ?[]const u8 = null,
    /// Entry symbol for the produced image.
    entry: []const u8 = "_start",
    /// Emit a kernel image rather than a user executable.
    kernel: bool = true,
    /// Include debug symbols in the produced image.
    include_symbols: bool = true,
    /// Skip _start emission; the root module must still define 'main'
    no_start: bool = false,
    /// Assembly text prepended before generated assembly, in order
    link_asm: []const []const u8 = &.{},
};

/// The result of generating assembly for a module graph.
pub const Compilation = struct {
    root: *check.Module,
    modules: []*check.Module,
    assembly: []u8,
};

const embedded_std = [_]struct { path: []const u8, text: []const u8 }{
    .{ .path = "std/core.ego", .text = std_sources.core },
    .{ .path = "std/io.ego", .text = std_sources.io },
    .{ .path = "std/mem.ego", .text = std_sources.mem },
    .{ .path = "std/string.ego", .text = std_sources.string },
};

const Status = enum { loading, loaded };

const Entry = struct {
    module: *check.Module,
    status: Status,
};

const Context = struct {
    allocator: std.mem.Allocator,
    diag: *diagnostics.Diagnostics,
    options: Options,
    modules: std.ArrayListUnmanaged(*check.Module) = .empty,
    registry: std.StringHashMapUnmanaged(Entry) = .empty,
    next_id: u32 = 0,

    fn loadModule(
        self: *Context,
        key: []const u8,
        dir: []const u8,
        prefix: []const u8,
        source: []const u8,
        is_root: bool,
        line: u32,
        column: u32,
    ) CompileError!?*check.Module {
        if (self.registry.get(key)) |entry| {
            if (entry.status == .loading) {
                self.diag.err(key, line, column, "circular import of '{s}'", .{key}) catch {};
                return null;
            }
            return entry.module;
        }

        const file = key;
        const tokens = lexer.tokenize(self.allocator, source) catch |err| {
            self.diag.err(file, 1, 1, "lexing failed: {s}", .{@errorName(err)}) catch {};
            return null;
        };

        var p = parser.Parser.init(self.allocator, file, tokens, self.diag);
        const program = p.parseProgram() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ParseError => {
                self.diag.err(file, 1, 1, "parsing failed", .{}) catch {};
                return null;
            },
        };

        const module = try self.allocator.create(check.Module);
        module.* = check.Module.init(
            self.allocator,
            file,
            key,
            if (is_root) "" else prefix,
            is_root,
            self.next_id,
            program,
        );
        self.next_id += 1;
        try self.modules.append(self.allocator, module);
        try self.registry.put(self.allocator, key, .{ .module = module, .status = .loading });

        for (program.imports) |imp| {
            const child = try self.loadImport(module, dir, imp);
            if (child) |c| try self.bindImport(module, imp, c);
        }

        var checker = check.Checker.init(self.allocator, self.diag, module);
        try checker.check();

        if (self.registry.getPtr(key)) |entry| entry.status = .loaded;
        return module;
    }

    fn loadImport(
        self: *Context,
        parent: *check.Module,
        parent_dir: []const u8,
        imp: ast.Import,
    ) CompileError!?*check.Module {
        if (std.mem.startsWith(u8, imp.path, "std/")) {
            if (self.options.stdlib_dir) |root| {
                const full = try std.fs.path.join(self.allocator, &.{ root, imp.path });
                const source = self.readImport(parent.file, imp, full) orelse return null;
                const dir = std.fs.path.dirname(full) orelse "";
                const prefix = try modulePrefix(self.allocator, imp.path);
                return self.loadModule(full, dir, prefix, source, false, imp.line, imp.column);
            }
            const source = embeddedStd(imp.path) orelse {
                self.diag.err(parent.file, imp.line, imp.column, "unknown standard-library module '{s}'", .{imp.path}) catch {};
                return null;
            };
            const dir = std.fs.path.dirname(imp.path) orelse "";
            const prefix = try modulePrefix(self.allocator, imp.path);
            return self.loadModule(imp.path, dir, prefix, source, false, imp.line, imp.column);
        }

        const dir = if (parent_dir.len != 0) parent_dir else ".";
        const full = try std.fs.path.join(self.allocator, &.{ dir, imp.path });
        const source = self.readImport(parent.file, imp, full) orelse return null;
        const child_dir = std.fs.path.dirname(full) orelse "";
        const prefix = try modulePrefix(self.allocator, imp.path);
        return self.loadModule(full, child_dir, prefix, source, false, imp.line, imp.column);
    }

    fn readImport(
        self: *Context,
        importer_file: []const u8,
        imp: ast.Import,
        path: []const u8,
    ) ?[]const u8 {
        const loader = self.options.loader orelse {
            self.diag.err(importer_file, imp.line, imp.column, "no loader configured for '{s}'", .{path}) catch {};
            return null;
        };
        return loader.load(loader.context, self.allocator, path) catch |err| {
            self.diag.err(importer_file, imp.line, imp.column, "cannot read '{s}': {s}", .{ path, @errorName(err) }) catch {};
            return null;
        };
    }

    fn bindImport(self: *Context, module: *check.Module, imp: ast.Import, child: *check.Module) CompileError!void {
        const alias = imp.alias orelse moduleBaseName(imp.path);
        if (module.symbols.contains(alias)) {
            self.diag.err(module.file, imp.line, imp.column, "duplicate module alias '{s}'", .{alias}) catch {};
            return;
        }
        try module.symbols.put(self.allocator, alias, .{ .kind = .module, .module = child });
        try module.imports.append(self.allocator, .{ .alias = alias, .module = child });
    }
};

/// Compile a root source string to assembly text.
///
/// Returns `null` when diagnostics were produced. A non-null result owns the
/// assembly text in `allocator`.
pub fn compileToAssembly(
    allocator: std.mem.Allocator,
    diag: *diagnostics.Diagnostics,
    root_path: []const u8,
    root_source: []const u8,
    options: Options,
) CompileError!?Compilation {
    var ctx = Context{
        .allocator = allocator,
        .diag = diag,
        .options = options,
    };

    const base_dir = if (options.base_dir.len != 0)
        options.base_dir
    else
        (std.fs.path.dirname(root_path) orelse "");

    const root = try ctx.loadModule(root_path, base_dir, "", root_source, true, 1, 1) orelse return null;

    if (diag.hasErrors()) return null;

    const gen_options: codegen.GeneratorOptions = .{ .no_start = options.no_start };
    const generated = codegen.generate(allocator, diag, ctx.modules.items, root, gen_options) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unsupported => return null,
    };
    if (diag.hasErrors()) return null;

    var text: std.ArrayListUnmanaged(u8) = .empty;
    for (options.link_asm) |block| {
        try text.appendSlice(allocator, block);
        if (block.len == 0 or block[block.len - 1] != '\n') try text.append(allocator, '\n');
    }
    try text.appendSlice(allocator, generated);

    const modules = try ctx.modules.toOwnedSlice(allocator);
    return .{
        .root = root,
        .modules = modules,
        .assembly = try text.toOwnedSlice(allocator),
    };
}

/// Assemble a compilation into an EGOEXE image.
pub fn writeImage(
    allocator: std.mem.Allocator,
    diag: *diagnostics.Diagnostics,
    compilation: *const Compilation,
    options: Options,
) CompileError!?[]u8 {
    var assembly = ego_asm.assemble(allocator, compilation.assembly, .{
        .entry_symbol = options.entry,
    }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        diag.err(compilation.root.file, 1, 1, "assembly failed: {s}", .{@errorName(err)}) catch {};
        return null;
    };
    defer assembly.deinit();

    const image = ego_asm.writeEgoxe(allocator, &assembly, .{
        .kernel = options.kernel,
        .include_symbols = options.include_symbols,
    }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        diag.err(compilation.root.file, 1, 1, "image generation failed: {s}", .{@errorName(err)}) catch {};
        return null;
    };
    return image;
}

fn embeddedStd(path: []const u8) ?[]const u8 {
    inline for (embedded_std) |item| {
        if (std.mem.eql(u8, item.path, path)) return item.text;
    }
    return null;
}

fn moduleBaseName(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    if (std.mem.endsWith(u8, base, ".ego")) return base[0 .. base.len - 4];
    return base;
}

fn modulePrefix(allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    const stem = if (std.mem.endsWith(u8, path, ".ego")) path[0 .. path.len - 4] else path;
    const trimmed = if (std.mem.startsWith(u8, stem, "./")) stem[2..] else stem;
    const prefix = try allocator.dupe(u8, trimmed);
    for (prefix) |*byte| {
        if (byte.* == '/') byte.* = '.';
    }
    return prefix;
}

const Sink = struct {
    buffer: [256]u8 = undefined,
    len: usize = 0,

    fn write(context: ?*anyopaque, byte: u8) void {
        const self: *Sink = @ptrCast(@alignCast(context.?));
        if (self.len < self.buffer.len) {
            self.buffer[self.len] = byte;
            self.len += 1;
        }
    }
};

test "compile and run a hello world program" {
    const emu = @import("ego_emu");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var diag = diagnostics.Diagnostics.init(a);
    const source =
        \\import "std/io.ego";
        \\
        \\pub fn main(argc: i32, argv: **u8, envp: **u8) -> i32 {
        \\    io.println("hello, ego");
        \\    return 0;
        \\}
    ;

    var machine = try emu.Machine.init(a, .{});
    defer machine.deinit();
    var sink = Sink{};
    machine.bus.uart.tx_sink = .{ .context = &sink, .writeFn = Sink.write };

    const compilation = (try compileToAssembly(a, &diag, "hello.ego", source, .{})).?;
    const image = (try writeImage(a, &diag, &compilation, .{})).?;
    _ = try machine.loadExecutable(image);
    try machine.run(null);

    try std.testing.expectEqualStrings("hello, ego\n", sink.buffer[0..sink.len]);
    try std.testing.expectEqual(@as(u8, 0), machine.exit_code);
}
