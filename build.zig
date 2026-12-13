const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    // Accept `-Doptimize=...` and `--release=...`, defaulting to ReleaseSafe so
    // bounds and overflow checks stay enabled for the reference toolchain.
    const optimize: std.builtin.Optimize = b.option(
        std.builtin.Optimize,
        "optimize",
        "Prioritize performance, safety, or binary size",
    ) orelse switch (b.graph.release_mode) {
        .off, .any => .ReleaseSafe,
        .fast => .fast,
        .safe => .safe,
        .small => .small,
    };

    const isa = b.addModule("ego_isa", .{
        .root_source_file = b.path("src/isa/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const emu = b.addModule("ego_emu", .{
        .root_source_file = b.path("src/emu/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    emu.addImport("ego_isa", isa);

    const isa_tests = b.addTest(.{
        .root_module = isa,
    });
    const run_isa_tests = b.addRunArtifact(isa_tests);

    const emu_tests = b.addTest(.{
        .root_module = emu,
    });
    const run_emu_tests = b.addRunArtifact(emu_tests);

    const asm_mod = b.addModule("ego_asm", .{
        .root_source_file = b.path("src/asm/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    asm_mod.addImport("ego_isa", isa);
    asm_mod.addImport("ego_emu", emu);

    const asm_tests = b.addTest(.{
        .root_module = asm_mod,
    });
    const run_asm_tests = b.addRunArtifact(asm_tests);

    const std_mod = b.addModule("ego_std", .{
        .root_source_file = b.path("lang/std/embedded.zig"),
        .target = target,
        .optimize = optimize,
    });

    const compiler_mod = b.addModule("ego_compiler", .{
        .root_source_file = b.path("src/compiler/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const lang_tests = b.addModule("ego_lang_tests", .{
        .root_source_file = b.path("lang/tests/embedded.zig"),
        .target = target,
        .optimize = optimize,
    });
    compiler_mod.addImport("ego_isa", isa);
    compiler_mod.addImport("ego_asm", asm_mod);
    compiler_mod.addImport("ego_emu", emu);
    compiler_mod.addImport("ego_std", std_mod);
    compiler_mod.addImport("ego_lang_tests", lang_tests);

    const compiler_tests = b.addTest(.{
        .root_module = compiler_mod,
    });
    const run_compiler_tests = b.addRunArtifact(compiler_tests);

    const exe = b.addExecutable(.{
        .name = "ego-emu",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/emu/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addImport("ego_emu", emu);
    b.installArtifact(exe);

    const asm_exe = b.addExecutable(.{
        .name = "ego-asm",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/asm/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    asm_exe.root_module.addImport("ego_asm", asm_mod);
    b.installArtifact(asm_exe);

    const cc_exe = b.addExecutable(.{
        .name = "ego-cc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/compiler/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    cc_exe.root_module.addImport("ego_compiler", compiler_mod);
    b.installArtifact(cc_exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the Ego emulator");
    run_step.dependOn(&run_cmd.step);

    const mkdir_os_build = b.addSystemCommand(&.{ "mkdir", "-p", "os/build" });
    mkdir_os_build.setCwd(b.path("."));

    const os_cmd = b.addRunArtifact(cc_exe);
    os_cmd.setCwd(b.path("."));
    os_cmd.addArgs(&.{ "--no-start", "--link-asm" });
    os_cmd.addFileArg(b.path("os/boot.s"));
    os_cmd.addFileArg(b.path("os/kmain.ego"));
    os_cmd.addArgs(&.{ "-o", "os/build/kernel.ego.exe" });
    os_cmd.step.dependOn(&mkdir_os_build.step);
    const os_step = b.step("os", "Build the Ego OS kernel image");
    os_step.dependOn(&os_cmd.step);

    const run_os_cmd = b.addRunArtifact(exe);
    run_os_cmd.setCwd(b.path("."));
    run_os_cmd.addArg("os/build/kernel.ego.exe");
    run_os_cmd.step.dependOn(&os_cmd.step);
    const run_os_step = b.step("run-os", "Build and boot the kernel in ego-emu");
    run_os_step.dependOn(&run_os_cmd.step);

    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_isa_tests.step);
    test_step.dependOn(&run_emu_tests.step);
    test_step.dependOn(&run_asm_tests.step);
    test_step.dependOn(&run_compiler_tests.step);
    test_step.dependOn(&exe.step);
    test_step.dependOn(&asm_exe.step);
    test_step.dependOn(&cc_exe.step);
    test_step.dependOn(&os_cmd.step);
}
