const std = @import("std");
const build_opts = @import("build_opts");
const testing = std.testing;

extern "c" fn launch(c_int, [*c][*c]u8) c_int;
extern "c" fn atexit(func: *const fn () callconv(.c) void) c_int;

var instrumentor: Instrumentor = undefined;
var instrumentor_active = false;

// True once `instrumentor` holds a live, initialized value
var instrumentor_ready = false;
var launch_result: u8 = 0;

// When true, atexitReport bases the leak verdict on test_leaked
var per_test_detection_used = false;

threadlocal var test_start_nodes: u64 = 0;
threadlocal var test_start_bytes: u64 = 0;
var test_leaked: std.atomic.Value(bool) = .init(false);

// Accumulate only the deltas that came from instrumented test windows
var test_leaked_nodes: std.atomic.Value(u64) = .init(0);
var test_leaked_bytes: std.atomic.Value(u64) = .init(0);

export fn harness_begin_test() callconv(.c) void {
    per_test_detection_used = true;
    test_start_nodes = instrumentor.node_counter.load(.acquire);
    test_start_bytes = instrumentor.byte_counter.load(.acquire);
}

export fn harness_pause_tracking() callconv(.c) void {
    instrumentor_active = false;
}
export fn harness_resume_tracking() callconv(.c) void {
    instrumentor_active = true;
}
export fn harness_is_tracking_active() callconv(.c) bool {
    return instrumentor_active;
}

export fn harness_end_test(test_name: [*:0]const u8) callconv(.c) void {
    const current_nodes = instrumentor.node_counter.load(.acquire);
    if (current_nodes > test_start_nodes) {
        const leaked_nodes = current_nodes - test_start_nodes;
        const current_bytes = instrumentor.byte_counter.load(.acquire);
        const leaked_bytes = if (current_bytes > test_start_bytes) current_bytes - test_start_bytes else 0;
        _ = test_leaked_nodes.fetchAdd(leaked_nodes, .acq_rel);
        _ = test_leaked_bytes.fetchAdd(leaked_bytes, .acq_rel);
        test_leaked.store(true, .seq_cst);
        std.log.warn("LEAK: {d} allocation(s) not freed by test '{s}'", .{ leaked_nodes, test_name });
    }
}

fn atexitReport() callconv(.c) void {
    if (per_test_detection_used) {
        // Report only allocations that leaked within test windows
        instrumentor.reportOverride(
            test_leaked_nodes.load(.acquire),
            test_leaked_bytes.load(.acquire),
        );
    } else {
        instrumentor.report();
    }
    const per_test_leak = test_leaked.load(.acquire);
    const process_leak = !per_test_detection_used and instrumentor.node_counter.load(.acquire) > 0;
    instrumentor.deinit();
    if (build_opts.fail_on_leak) {
        const leak_bit: u8 = @intFromBool(per_test_leak or process_leak);
        std.c._exit(@intCast(launch_result | leak_bit));
    } else {
        if (per_test_leak or process_leak) {
            std.log.warn("leaks were detected but were ignored in exit code", .{});
        }
        std.c._exit(@intCast(launch_result));
    }
}

pub fn main(init: std.process.Init) !void {
    instrumentor = .init(init.io, if (build_opts.track_live_allocations) .table else .headers);
    _ = atexit(atexitReport);

    const args = try instrumentor.getCArgs(init.minimal.args);
    std.log.info("{s}", .{args.argv[0]});

    const proc: c_int = launch(args.argc, args.argv);
    launch_result = @truncate(@as(c_uint, @bitCast(proc)));
    std.c.exit(@intCast(launch_result));
}

const Instrumentor = struct {
    const internal_allocator = std.heap.c_allocator;

    const AllocHeader = extern struct {
        size: usize,
        offset: usize,
        requested: usize,
        magic: usize,

        pub fn valid(self: *const AllocHeader) bool {
            return self.offset < self.size and (self.magic == counted_magic or self.magic == uncounted_magic);
        }

        fn of(key: usize) *AllocHeader {
            return @ptrFromInt(key - header_size);
        }
    };

    // A block the counters include, one made while tracking was off, and one already freed
    const counted_magic = 0xDEADBEEF;
    const uncounted_magic = 0xDEADBEA7;
    const freed_magic = 0xDEADF4EE;
    const header_size = @sizeOf(AllocHeader);
    const alignment = @max(16, @alignOf(std.c.max_align_t));

    /// How a free is known to be of a counted block
    const LiveTracking = enum {
        /// By the block's own header, with no shared state
        headers,
        /// By a locked table of live addresses, which never reads the header of a foreign pointer
        table,
    };

    io: std.Io,
    tracking: LiveTracking,

    args: ?struct {
        zig_conv: std.ArrayList([:0]u8) = .empty,
        c_conv: [][*c]u8,
    } = null,

    total_nodes: std.atomic.Value(u64) = .init(0),
    total_alloc: std.atomic.Value(u64) = .init(0),
    node_counter: std.atomic.Value(u64) = .init(0),
    byte_counter: std.atomic.Value(u64) = .init(0),

    // A plain atomic spinlock for pre-init locking, taken only under table tracking
    live_lock: std.atomic.Mutex = .unlocked,
    live_allocations: std.AutoHashMap(usize, void),

    // Upper bound on tombstones in live_allocations
    live_tombstones: usize = 0,
    const max_tombstone_fraction = 8;

    pub fn init(io: std.Io, tracking: LiveTracking) Instrumentor {
        instrumentor_active = true;
        instrumentor_ready = true;
        return .{
            .io = io,
            .tracking = tracking,
            .live_allocations = .init(internal_allocator),
        };
    }

    pub fn deinit(self: *Instrumentor) void {
        instrumentor_active = false;
        instrumentor_ready = false;
        self.live_allocations.deinit();
        if (self.args) |*args| {
            freeArgs(internal_allocator, &args.zig_conv);
            internal_allocator.free(args.c_conv);
        }
    }

    fn freeArgs(allocator: std.mem.Allocator, args: *std.ArrayList([:0]u8)) void {
        for (args.items) |arg| {
            allocator.free(arg);
        }
        args.deinit(allocator);
        args.* = .empty;
    }

    pub fn getCArgs(
        self: *Instrumentor,
        args: std.process.Args,
    ) !struct { argc: c_int, argv: [*c][*c]u8 } {
        var args_iter = try args.iterateAllocator(internal_allocator);
        defer args_iter.deinit();

        var zig_args: std.ArrayList([:0]u8) = try .initCapacity(internal_allocator, 2);
        errdefer freeArgs(internal_allocator, &zig_args);

        while (args_iter.next()) |arg| {
            const mut_arg = try internal_allocator.dupeSentinel(u8, arg, 0);
            try zig_args.append(internal_allocator, mut_arg);
        }

        const c_args = try internal_allocator.alloc([*c]u8, zig_args.items.len);
        for (zig_args.items, 0..) |arg, i| {
            c_args[i] = arg.ptr;
        }

        self.args = .{ .zig_conv = zig_args, .c_conv = c_args };
        return .{ .argc = @intCast(c_args.len), .argv = c_args.ptr };
    }

    const AllocError = error{ AllocationFailed, PtrStoreFailed };

    // A block with its header in front, stamped with `magic`
    fn rawAlloc(size: usize, magic: usize) ?usize {
        const total = size + alignment + header_size;
        const mem = internal_allocator.alloc(u8, total) catch return null;
        const base_ptr = @intFromPtr(mem.ptr);
        const aligned_ptr = std.mem.alignForward(usize, base_ptr + header_size, alignment);
        AllocHeader.of(aligned_ptr).* = .{
            .size = total,
            .offset = aligned_ptr - base_ptr,
            .requested = size,
            .magic = magic,
        };
        return aligned_ptr;
    }

    // Marks the block freed so a second free of it has a chance of being caught
    fn rawFree(key: usize) void {
        const header = AllocHeader.of(key);
        const slice = @as([*]u8, @ptrFromInt(key - header.offset))[0..header.size];
        header.magic = freed_magic;
        internal_allocator.free(slice);
    }

    fn alloc(self: *Instrumentor, size: usize) AllocError!*anyopaque {
        const key = rawAlloc(size, counted_magic) orelse {
            std.log.err("harness: underlying allocation of {d} bytes failed", .{size});
            return error.AllocationFailed;
        };
        if (self.tracking == .table and self.putKey(key) == null) {
            rawFree(key);
            return error.PtrStoreFailed;
        }

        _ = self.total_nodes.fetchAdd(1, .monotonic);
        _ = self.total_alloc.fetchAdd(AllocHeader.of(key).size, .monotonic);
        _ = self.node_counter.fetchAdd(1, .acq_rel);
        _ = self.byte_counter.fetchAdd(size, .acq_rel);
        return @ptrFromInt(key);
    }

    const DeallocError = error{ InvalidFree, HeapCorruption };

    fn dealloc(self: *Instrumentor, ptr: ?*anyopaque) DeallocError!void {
        const key = @intFromPtr(ptr orelse return);
        if (self.tracking == .headers) {
            return self.release(key);
        }

        // Locks are manual here to prevent two lock/unlock cycles in one function
        self.lockLive();
        defer self.live_lock.unlock();

        if (!self.containsKey(key)) {
            return error.InvalidFree;
        }
        try self.release(key);
        _ = self.removeKey(key);
    }

    // Frees a counted block, leaving any other for the caller to judge
    fn release(self: *Instrumentor, key: usize) DeallocError!void {
        const header = AllocHeader.of(key);
        if (header.magic == uncounted_magic or header.magic == freed_magic) {
            return error.InvalidFree;
        }
        if (!header.valid()) {
            return error.HeapCorruption;
        }

        _ = self.byte_counter.fetchSub(header.requested, .acq_rel);
        _ = self.node_counter.fetchSub(1, .acq_rel);
        rawFree(key);
    }

    fn lockLive(self: *Instrumentor) void {
        while (!self.live_lock.tryLock()) {
            std.atomic.spinLoopHint();
        }
    }

    // Handles the locks itself
    pub fn putKey(self: *Instrumentor, key: usize) ?usize {
        self.lockLive();
        defer self.live_lock.unlock();

        if (self.live_allocations.contains(key)) {
            std.log.err("harness: address 0x{x} already tracked as live (live={d})", .{
                key,
                self.live_allocations.count(),
            });
            return null;
        }

        const prev_capacity = self.live_allocations.capacity();
        self.live_allocations.put(key, {}) catch |err| {
            std.log.err("harness: failed to track 0x{x}: {s} (live={d})", .{
                key,
                @errorName(err),
                self.live_allocations.count(),
            });
            return null;
        };

        // A grow rebuilds the table without tombstones
        if (self.live_allocations.capacity() != prev_capacity) {
            self.live_tombstones = 0;
        }
        return key;
    }

    // Does not handle the locks itself!
    pub fn containsKey(self: *Instrumentor, key: usize) bool {
        return self.live_allocations.contains(key);
    }

    // Does not handle the locks itself!
    pub fn removeKey(self: *Instrumentor, key: usize) bool {
        if (!self.live_allocations.remove(key)) return false;

        self.live_tombstones += 1;
        if (self.live_tombstones > self.live_allocations.capacity() / max_tombstone_fraction) {
            self.live_allocations.rehash();
            self.live_tombstones = 0;
        }
        return true;
    }

    pub fn report(self: *Instrumentor) void {
        self.reportOverride(
            self.node_counter.load(.acquire),
            self.byte_counter.load(.acquire),
        );
    }

    pub fn reportOverride(self: *Instrumentor, leaked_nodes: u64, leaked_bytes: u64) void {
        const allocated, const alloc_unit = formatBytes(self.total_alloc.load(.acquire));
        const remaining, const rem_unit = formatBytes(leaked_bytes);

        std.log.info("{d} nodes malloced for {d:.3} {s}", .{
            self.total_nodes.load(.acquire),
            allocated,
            alloc_unit,
        });
        std.log.info("{d} leak(s) for {d:.3} total leaked {s}\n", .{
            leaked_nodes,
            remaining,
            rem_unit,
        });
    }

    fn formatBytes(bytes: u64) struct { f64, []const u8 } {
        const float_bytes: f64 = @floatFromInt(bytes);
        if (bytes >= 1_000_000_000) return .{ float_bytes / 1_000_000_000.0, "GB" };
        if (bytes >= 1_000_000) return .{ float_bytes / 1_000_000.0, "MB" };
        if (bytes >= 1_000) return .{ float_bytes / 1_000.0, "KB" };
        return .{ float_bytes, "bytes" };
    }

    test formatBytes {
        try testing.expectEqual(.{ 500.0, "bytes" }, formatBytes(500));
        try testing.expectEqual(.{ 2.5, "KB" }, formatBytes(2500));
        try testing.expectEqual(.{ 5.5, "MB" }, formatBytes(5_500_000));
        try testing.expectEqual(.{ 3.7, "GB" }, formatBytes(3_700_000_000));
        try testing.expectEqual(.{ 1.0, "KB" }, formatBytes(1000));
        try testing.expectEqual(.{ 1.0, "MB" }, formatBytes(1_000_000));
        try testing.expectEqual(.{ 1.0, "GB" }, formatBytes(1_000_000_000));
    }
};

export fn alloc(size: usize) callconv(.c) ?*anyopaque {
    if (!instrumentor_active) {
        @branchHint(.unlikely);

        // Always allocate with a header so a free can read it backwards
        const key = Instrumentor.rawAlloc(size, Instrumentor.uncounted_magic) orelse return null;
        return @ptrFromInt(key);
    }
    return instrumentor.alloc(size) catch null;
}

fn deallocInternal(ptr: *anyopaque) void {
    const key = @intFromPtr(ptr);
    if (key >= Instrumentor.header_size and Instrumentor.AllocHeader.of(key).valid()) {
        return Instrumentor.rawFree(key);
    }

    @panic("Heap corruption, double free or invalid uninstrumented free detected");
}

export fn dealloc(ptr: ?*anyopaque) callconv(.c) void {
    if (!instrumentor_ready) {
        @branchHint(.unlikely);
        const p = ptr orelse return;
        return deallocInternal(p);
    }

    // Always consult the tracker here even while tracking is paused
    instrumentor.dealloc(ptr) catch |err| switch (err) {
        error.InvalidFree => deallocInternal(ptr.?),
        error.HeapCorruption => @panic("Heap corruption detected: allocated block has malformed header"),
    };
}

test "Args freeing" {
    const allocator = testing.allocator;
    var args: std.ArrayList([:0]u8) = .empty;
    errdefer args.deinit(allocator);

    for (0..10) |i| {
        try args.append(
            allocator,
            try std.fmt.allocPrintSentinel(allocator, "{d}", .{i}, 0),
        );
    }

    Instrumentor.freeArgs(allocator, &args);
    try std.testing.expect(std.meta.eql(args, std.ArrayList([:0]u8).empty));
}

test "Exposed alloc/dealloc pre-init" {
    const mem = alloc(8);
    try std.testing.expect(mem != null);
    dealloc(mem);
}

test "Active flag (re)setting" {
    var inst: Instrumentor = .init(testing.io, .headers);
    errdefer inst.deinit();
    try std.testing.expect(instrumentor_active);
    inst.deinit();
    try std.testing.expect(!instrumentor_active);
}

test "Exposed alloc/dealloc post-init" {
    instrumentor = .init(testing.io, .headers);
    defer instrumentor.deinit();

    const mem = alloc(8);
    try std.testing.expect(mem != null);
    dealloc(mem);
}

fn checkAllocationPipeline(tracking: Instrumentor.LiveTracking) !void {
    var inst: Instrumentor = .init(testing.io, tracking);
    defer inst.deinit();

    for ([_]usize{ 1, 4, 16, 31, 65, 1024 }) |size| {
        const ptr = try inst.alloc(size);
        defer inst.dealloc(ptr) catch {};

        // Verify header and alignment
        const addr = @intFromPtr(ptr);
        try testing.expectEqual(addr % 16, 0);

        const header_ptr = @as(*Instrumentor.AllocHeader, @ptrFromInt(addr - Instrumentor.header_size));
        try testing.expectEqual(Instrumentor.counted_magic, header_ptr.magic);
        try testing.expectEqual(size, header_ptr.requested);
        try testing.expect(header_ptr.offset >= Instrumentor.header_size);

        // The pointer should be rw
        const user_slice = @as([*]u8, @ptrFromInt(addr))[0..size];
        @memset(user_slice, 0xAA);
        for (user_slice) |byte| {
            try testing.expectEqual(byte, 0xAA);
        }
    }
}

test "Detect double free" {
    var inst: Instrumentor = .init(testing.io, .table);
    defer inst.deinit();

    const ptr = try inst.alloc(32);
    try inst.dealloc(ptr);
    try testing.expectError(error.InvalidFree, inst.dealloc(ptr));
}

test "Detect invalid free" {
    var inst: Instrumentor = .init(testing.io, .table);
    defer inst.deinit();

    const ptr = try testing.allocator.alloc(u8, 32);
    defer testing.allocator.free(ptr);
    try testing.expectError(error.InvalidFree, inst.dealloc(@ptrCast(ptr)));
}

fn checkHeaderCorruption(tracking: Instrumentor.LiveTracking) !void {
    var inst: Instrumentor = .init(testing.io, tracking);
    defer inst.deinit();
    const ptr = try inst.alloc(32);

    const addr = @intFromPtr(ptr);
    const header_ptr = @as(*Instrumentor.AllocHeader, @ptrFromInt(addr - Instrumentor.header_size));
    header_ptr.magic = 0xBADF00D;
    try testing.expectError(error.HeapCorruption, inst.dealloc(ptr));

    header_ptr.magic = Instrumentor.counted_magic;
    try inst.dealloc(ptr);
}

test "Tracking churn rehashes tombstones" {
    var inst: Instrumentor = .init(testing.io, .table);
    defer inst.deinit();

    // Hold the live count just under the 80% grow threshold so only rehashing clears tombstones
    const live = 800;
    var ring: [live]*anyopaque = undefined;
    for (&ring) |*p| p.* = try inst.alloc(8);

    const capacity = inst.live_allocations.capacity();
    for (0..20 * capacity) |i| {
        const slot = i % live;
        try inst.dealloc(ring[slot]);
        ring[slot] = try inst.alloc(8);
        try testing.expect(inst.live_tombstones <= capacity / Instrumentor.max_tombstone_fraction);
    }
    try testing.expectEqual(capacity, inst.live_allocations.capacity());
    try testing.expectEqual(live, inst.live_allocations.count());

    for (ring) |p| {
        try testing.expect(inst.containsKey(@intFromPtr(p)));
        try inst.dealloc(p);
    }
    try testing.expectEqual(0, inst.live_allocations.count());
    try testing.expectEqual(0, inst.node_counter.load(.acquire));
}

fn checkConcurrentStress(tracking: Instrumentor.LiveTracking) !void {
    var inst: Instrumentor = .init(testing.io, tracking);
    defer inst.deinit();
    var threads: [4]std.Thread = undefined;

    const Runner = struct {
        const ops_per_thread = 1000;
        const allocator = testing.allocator;

        fn run(mock: *Instrumentor) !void {
            var ptrs: std.ArrayList(*anyopaque) = .empty;
            defer {
                for (ptrs.items) |p| {
                    mock.dealloc(p) catch {};
                }
                ptrs.deinit(allocator);
            }

            for (0..ops_per_thread) |_| {
                try ptrs.append(allocator, try mock.alloc(8));
            }
        }
    };

    for (&threads) |*t| {
        t.* = try .spawn(.{}, Runner.run, .{&inst});
    }
    for (threads) |t| t.join();

    try testing.expectEqual(0, inst.node_counter.load(.acquire));
    try testing.expectEqual(0, inst.byte_counter.load(.acquire));
}

const both_trackings = [_]Instrumentor.LiveTracking{ .headers, .table };

test "Correct allocation pipeline" {
    for (both_trackings) |tracking| try checkAllocationPipeline(tracking);
}

test "Detect header corruption" {
    for (both_trackings) |tracking| try checkHeaderCorruption(tracking);
}

test "Concurrent allocation stress" {
    for (both_trackings) |tracking| try checkConcurrentStress(tracking);
}

test "Header tracking counts without a table" {
    var inst: Instrumentor = .init(testing.io, .headers);
    defer inst.deinit();

    const ptr = try inst.alloc(24);
    try testing.expectEqual(0, inst.live_allocations.count());
    try testing.expectEqual(1, inst.node_counter.load(.acquire));
    try testing.expectEqual(24, inst.byte_counter.load(.acquire));

    try inst.dealloc(ptr);
    try testing.expectEqual(0, inst.node_counter.load(.acquire));
    try testing.expectEqual(0, inst.byte_counter.load(.acquire));
    try testing.expectEqual(1, inst.total_nodes.load(.acquire));
}

test "A block made while tracking is off is never counted" {
    for (both_trackings) |tracking| {
        instrumentor = .init(testing.io, tracking);
        defer instrumentor.deinit();

        harness_pause_tracking();
        const mem = alloc(8);
        harness_resume_tracking();
        try testing.expect(mem != null);
        try testing.expectEqual(0, instrumentor.node_counter.load(.acquire));

        const counted = alloc(8);
        try testing.expectError(error.InvalidFree, instrumentor.dealloc(mem));
        dealloc(mem);
        try testing.expectEqual(1, instrumentor.node_counter.load(.acquire));
        dealloc(counted);
        try testing.expectEqual(0, instrumentor.node_counter.load(.acquire));
    }
}
