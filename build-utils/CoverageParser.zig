const std = @import("std");

const utils = @import("utils.zig");

const Self = @This();

step: *std.Build.Step,
badge: std.Build.LazyPath,

/// Downloads a coverage badge for kcov's merged report in `report`
pub fn init(
    b: *std.Build,
    report: std.Build.LazyPath,
    curl: *std.Build.Step.Compile,
) *Self {
    const self = b.allocator.create(Self) catch @panic("OOM");
    const run = b.addRunArtifact(utils.buildTool(b));
    run.setName("coverage-badge");
    run.has_side_effects = true;
    run.addArg("badge");
    run.addDirectoryArg(report);
    run.addArtifactArg(curl);
    const badge = run.addOutputFileArg("coverage.svg");
    self.* = .{ .step = &run.step, .badge = badge };
    return self;
}
