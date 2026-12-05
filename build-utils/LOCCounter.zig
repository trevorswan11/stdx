const std = @import("std");

const utils = @import("utils.zig");

const Self = @This();

step: *std.Build.Step,
cloc_step: *std.Build.Step,

pub fn init(b: *std.Build, options: struct {
    counted_files: []const []const u8,
}) *Self {
    const self = b.allocator.create(Self) catch @panic("OOM");
    const run = b.addRunArtifact(utils.buildTool(b));
    run.setName("cloc");
    run.has_side_effects = true;
    run.addArgs(&.{ "cloc", utils.buildRootPath(b) });

    const list = std.mem.join(b.allocator, "\n", options.counted_files) catch @panic("OOM");
    run.addFileArg(b.addWriteFiles().add("cloc-files.txt", list));

    const cloc_step = b.step("cloc", "Count lines of code across the project");
    cloc_step.dependOn(&run.step);
    self.* = .{ .step = &run.step, .cloc_step = cloc_step };
    return self;
}
