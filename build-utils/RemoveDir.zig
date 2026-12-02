const std = @import("std");

const utils = @import("utils.zig");

const Self = @This();

step: *std.Build.Step,

pub fn init(b: *std.Build, doomed_path: std.Build.LazyPath) *Self {
    const self = b.allocator.create(Self) catch @panic("OOM");
    const run = b.addRunArtifact(utils.buildTool(b));
    run.setName(b.fmt("RemoveDir {s}", .{doomed_path.getDisplayName()}));
    run.has_side_effects = true;
    run.addArg("rmdir");
    run.addDirectoryArg(doomed_path);
    self.* = .{ .step = &run.step };
    return self;
}

/// A directory under the install prefix, which is only known when the build runs
pub fn installPath(sub_path: []const u8) std.Build.LazyPath {
    return .{ .relative = .{ .base = .install_prefix, .sub_path = sub_path } };
}
