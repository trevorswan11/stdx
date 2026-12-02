const std = @import("std");

const utils = @import("utils.zig");

pub const cdb_filename = "compile_commands.json";
pub const cdb_frags_dirname = "cdb-frags";

const Self = @This();

step: *std.Build.Step,
cdb_step: *std.Build.Step,
cdb_path: std.Build.LazyPath,

pub fn init(b: *std.Build) *Self {
    const self = b.allocator.create(Self) catch @panic("OOM");
    const run = b.addRunArtifact(utils.buildTool(b));
    run.setName("generate-cdb");
    // The fragments change whenever any C++ compile reruns, which the cache can't see
    run.has_side_effects = true;
    run.addArgs(&.{ "cdb", fragsPath(b), utils.buildRootPath(b) });
    const cdb_path = run.addOutputFileArg(cdb_filename);
    // Editors expect the database at a stable location
    run.addDirectoryArg(.cache_root);

    const cdb_step = b.step("cdb", "Generate " ++ cdb_filename);
    self.* = .{
        .step = &run.step,
        .cdb_step = cdb_step,
        .cdb_path = cdb_path,
    };

    cdb_step.dependOn(self.step);
    b.getInstallStep().dependOn(self.step);
    return self;
}

pub fn getCdbPath(self: *const Self) std.Build.LazyPath {
    return self.cdb_path;
}

/// Compile flags are plain strings, so the fragments live at a fixed spot under the build root
fn fragsPath(b: *std.Build) []const u8 {
    return b.pathJoin(&.{ utils.buildRootPath(b), ".zig-cache", cdb_frags_dirname });
}

pub fn addCdbFlags(b: *std.Build, flags: *std.ArrayList([]const u8)) void {
    flags.appendSlice(b.allocator, &.{ "-gen-cdb-fragment-path", fragsPath(b) }) catch @panic("OOM");
}
