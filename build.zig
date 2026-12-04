const std = @import("std");

const bitcpy_version = std.SemanticVersion{ .major = 0, .minor = 0, .patch = 0 };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const output_exe = b.option(bool, "outputexe", "output an executable") orelse true;
    const output_dylib = b.option(bool, "outputdylib", "output a dynamic library") orelse false;

    const mod = b.addModule("bitcpy", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });
    const run_mod_tests = b.addRunArtifact(b.addTest(.{
        .root_module = mod,
    }));

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);

    if (output_exe) {
        const exe = b.addExecutable(.{
            .name = "bitcpy",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/main.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "bitcpy", .module = mod },
                },
            }),
        });
        exe.root_module.addOptions("metadata", getMetadata(b));
        b.installArtifact(exe);

        const run_step = b.step("run", "Run the app");
        const run_cmd = b.addRunArtifact(exe);
        run_step.dependOn(&run_cmd.step);
        run_cmd.step.dependOn(b.getInstallStep());
        run_cmd.addPassthruArgs();

        const run_exe_tests = b.addRunArtifact(b.addTest(.{
            .root_module = exe.root_module,
        }));
        test_step.dependOn(&run_exe_tests.step);
    }

    if (output_dylib) {
        const dylib = b.addLibrary(.{
            .name = "bitcpy",
            .linkage = .dynamic,
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/dylib.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "bitcpy", .module = mod },
                },
                .link_libc = true,
            }),
        });
        b.installArtifact(dylib);

        const run_dylib_tests = b.addRunArtifact(b.addTest(.{
            .root_module = dylib.root_module,
        }));
        test_step.dependOn(&run_dylib_tests.step);
    }
}

fn getMetadata(b: *std.Build) *std.Build.Step.Options {
    const git_result = b.runFallible(&.{ "git", "rev-parse", "HEAD" }, .{});
    const git_commit_hash: ?[]const u8 = switch (git_result) {
        .success => |stdout| s: {
            b.dependOnFileContents(b.path(".git/logs/HEAD"));
            break :s std.mem.trim(u8, stdout, "\t\n\r ");
        },
        else => null,
    };

    var metadata = b.addOptions();
    metadata.addOption(std.SemanticVersion, "version", bitcpy_version);
    metadata.addOption(?[]const u8, "git_commit_hash", git_commit_hash);
    return metadata;
}
