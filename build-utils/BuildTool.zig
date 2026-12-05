//! Runner behind the build steps that used to be custom steps, which Zig 0.17 no longer supports.
//!
//! Usage:
//!   build-tool cdb <frags-dir> <build-root> <out-file> [<copy-dir>]
//!   build-tool badge <coverage-dir> <curl-exe> <out-svg>
//!   build-tool rmdir <path>
//!   build-tool cloc <root> <list-file>
//!   build-tool checked-run <version> <exe> <arg>...
//!
//! This file must stay self-contained: consumers compile it from an embedded copy.
const std = @import("std");
const Io = std.Io;

pub const cdb_filename = "compile_commands.json";

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 2) usage();

    const command = args[1];
    const rest = args[2..];
    if (std.mem.eql(u8, command, "cdb")) {
        if (rest.len != 3 and rest.len != 4) usage();
        try generateCdb(gpa, io, rest[0], rest[1], rest[2], if (rest.len == 4) rest[3] else null);
    } else if (std.mem.eql(u8, command, "badge")) {
        if (rest.len != 3) usage();
        try coverageBadge(gpa, io, rest[0], rest[1], rest[2]);
    } else if (std.mem.eql(u8, command, "rmdir")) {
        if (rest.len != 1) usage();
        Io.Dir.cwd().deleteTree(io, rest[0]) catch |err|
            std.process.fatal("unable to recursively delete path '{s}': {t}", .{ rest[0], err });
    } else if (std.mem.eql(u8, command, "cloc")) {
        if (rest.len != 2) usage();
        try countLines(gpa, io, rest[0], rest[1]);
    } else if (std.mem.eql(u8, command, "checked-run")) {
        if (rest.len < 2) usage();
        try checkedRun(gpa, io, rest[0], rest[1], rest[2..]);
    } else usage();
}

/// Runs `exe` with `args` only if its `--version` output contains `version`
fn checkedRun(gpa: std.mem.Allocator, io: Io, version: []const u8, exe: []const u8, args: []const []const u8) !void {
    const probe = try std.process.run(gpa, io, .{ .argv = &.{ exe, "--version" } });
    if (std.mem.indexOf(u8, probe.stdout, version) == null) {
        std.process.fatal("{s} v{s} is required, but found: {s}", .{
            std.fs.path.basename(exe), version, std.mem.trimEnd(u8, probe.stdout, "\r\n"),
        });
    }

    const argv = try gpa.alloc([]const u8, args.len + 1);
    argv[0] = exe;
    @memcpy(argv[1..], args);
    var child = try std.process.spawn(io, .{ .argv = argv });
    const term = try child.wait(io);
    switch (term) {
        .exited => |code| if (code != 0) std.process.exit(code),
        else => std.process.fatal("{s} terminated abnormally", .{exe}),
    }
}

fn usage() noreturn {
    std.process.fatal(
        \\usage:
        \\  build-tool cdb <frags-dir> <build-root> <out-file> [<copy-dir>]
        \\  build-tool badge <coverage-dir> <curl-exe> <out-svg>
        \\  build-tool rmdir <path>
        \\  build-tool cloc <root> <list-file>
        \\  build-tool checked-run <version> <exe> <arg>...
    , .{});
}

const FragInfo = struct {
    name: []const u8,
    mtime: i128,
};

/// Merges the newest clang `-gen-cdb-fragment-path` fragment of each source into one database
fn generateCdb(
    gpa: std.mem.Allocator,
    io: Io,
    frags_path: []const u8,
    build_root: []const u8,
    out_path: []const u8,
    copy_dir: ?[]const u8,
) !void {
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, frags_path);
    var dir = try cwd.openDir(io, frags_path, .{ .iterate = true });
    defer dir.close(io);

    var newest_frags: std.StringArrayHashMapUnmanaged(FragInfo) = .empty;
    // The frags balloon like crazy so cleaning up proactively is needed
    var old_frags: std.ArrayList([]const u8) = .empty;

    var dir_iter = dir.iterate();
    while (try dir_iter.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const entry_name = try gpa.dupe(u8, entry.name);
        const stat = try dir.statFile(io, entry_name, .{});

        const contents = try dir.readFileAlloc(io, entry_name, gpa, .unlimited);
        const trimmed = std.mem.trimEnd(u8, contents, ",\n\r\t");
        const parsed = std.json.parseFromSlice(
            struct { file: []const u8 },
            gpa,
            trimmed,
            .{ .ignore_unknown_fields = true },
        ) catch continue;
        const ref_path = parsed.value.file;
        const absolute_ref_path = if (std.fs.path.isAbsolute(ref_path))
            ref_path
        else
            try std.fs.path.join(gpa, &.{ build_root, ref_path });

        // Orphaned files should be removed too
        cwd.access(io, absolute_ref_path, .{}) catch {
            try old_frags.append(gpa, entry_name);
            continue;
        };

        const mtime: i128 = stat.mtime.nanoseconds;
        const gop = try newest_frags.getOrPut(gpa, absolute_ref_path);
        if (!gop.found_existing) {
            gop.value_ptr.* = .{ .name = entry_name, .mtime = mtime };
        } else if (mtime > gop.value_ptr.mtime) {
            try old_frags.append(gpa, gop.value_ptr.name);
            gop.value_ptr.* = .{ .name = entry_name, .mtime = mtime };
        } else {
            try old_frags.append(gpa, entry_name);
        }
    }

    for (old_frags.items) |old| dir.deleteFile(io, old) catch continue;

    var cdb: std.Io.Writer.Allocating = .init(gpa);
    const writer = &cdb.writer;
    try writer.writeAll("[");
    for (newest_frags.values(), 0..) |info, i| {
        if (i != 0) try writer.writeAll(",\n");
        const contents = try dir.readFileAlloc(io, info.name, gpa, .unlimited);
        try writer.writeAll(std.mem.trimEnd(u8, contents, ",\n\r\t"));
    }
    try writer.writeAll("]");

    try cwd.writeFile(io, .{ .sub_path = out_path, .data = cdb.written() });
    if (copy_dir) |copy| {
        try cwd.createDirPath(io, copy);
        const copy_path = try std.fs.path.join(gpa, &.{ copy, cdb_filename });
        try cwd.writeFile(io, .{ .sub_path = copy_path, .data = cdb.written() });
    }
}

/// Reads kcov's merged report and downloads a matching shields.io badge with curl
fn coverageBadge(gpa: std.mem.Allocator, io: Io, report_dir: []const u8, curl: []const u8, out_svg: []const u8) !void {
    const json_path = try std.fs.path.join(gpa, &.{ report_dir, "kcov-merged", "coverage.json" });
    const contents = try Io.Dir.cwd().readFileAlloc(io, json_path, gpa, .unlimited);
    const parsed = try std.json.parseFromSlice(
        struct { percent_covered: []const u8 },
        gpa,
        contents,
        .{ .ignore_unknown_fields = true },
    );

    const precise = parsed.value.percent_covered;
    const percentage = if (std.mem.lastIndexOfScalar(u8, precise, '.')) |dot| precise[0..dot] else precise;
    std.log.info("Test Coverage: {s}%", .{percentage});

    const url = try std.fmt.allocPrint(gpa, "https://img.shields.io/badge/Coverage-{s}%25-pink", .{percentage});
    const result = try std.process.run(gpa, io, .{ .argv = &.{ curl, "-o", out_svg, "-s", url } });
    if (result.term != .exited or result.term.exited != 0) {
        std.process.fatal("curl failed to download the coverage badge:\n{s}", .{result.stderr});
    }
}

const LOCResult = struct {
    const Count = struct { line_count: usize, frequency: usize };

    counts: std.StringArrayHashMapUnmanaged(Count) = .empty,
    total_line_count: usize = 0,
    file_count: usize = 0,

    /// Adds a file to the counts, grouping by un-dotted extension
    fn logFile(self: *LOCResult, gpa: std.mem.Allocator, file_path: []const u8, line_count: usize) !void {
        const dotted = std.fs.path.extension(file_path);
        const ext = if (dotted.len > 0) dotted[1..] else dotted;
        const gop = try self.counts.getOrPut(gpa, ext);
        if (gop.found_existing) {
            gop.value_ptr.line_count += line_count;
            gop.value_ptr.frequency += 1;
        } else {
            gop.value_ptr.* = .{ .line_count = line_count, .frequency = 1 };
        }
        self.file_count += 1;
        self.total_line_count += line_count;
    }

    fn print(self: *const LOCResult, io: Io) !void {
        var stdout_buf: [1024]u8 = undefined;
        var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
        const stdout = &stdout_writer.interface;

        try stdout.print("Scanned {d} total files:\n", .{self.file_count});
        for (self.counts.keys(), self.counts.values()) |ext, count| {
            try stdout.print("  {d} total {s} files: {d} LOC\n", .{ count.frequency, ext, count.line_count });
        }
        try stdout.print("Total: {d} LOC\n", .{self.total_line_count});
        try stdout.flush();
    }
};

/// Counts lines in each file of `list_path` (one path per line, relative to `root_path`)
fn countLines(gpa: std.mem.Allocator, io: Io, root_path: []const u8, list_path: []const u8) !void {
    const list = try Io.Dir.cwd().readFileAlloc(io, list_path, gpa, .unlimited);
    var root = try Io.Dir.cwd().openDir(io, root_path, .{});
    defer root.close(io);

    var result: LOCResult = .{};
    var files = std.mem.tokenizeAny(u8, list, "\r\n");
    while (files.next()) |file| {
        const contents = try root.readFileAlloc(io, file, gpa, .unlimited);
        var it = std.mem.tokenizeAny(u8, contents, "\r\n");
        var lines: usize = 0;
        while (it.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t\n\r");
            if (trimmed.len > 0 and !std.mem.startsWith(u8, trimmed, "//")) lines += 1;
        }
        try result.logFile(gpa, file, lines);
    }
    try result.print(io);
}
