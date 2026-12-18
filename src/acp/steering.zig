//! Bounded steering text queued while a turn runs, shared by the ACP reader
//! and the prompt worker.

const std = @import("std");
const debug_trace = @import("../core/shared/debug_trace.zig");
const io_mod = @import("../core/shared/io.zig");
const jsonrpc = @import("jsonrpc.zig");
const text_utils = @import("../core/shared/text_utils.zig");

const Allocator = std.mem.Allocator;
const RequestId = jsonrpc.RequestId;

pub const max_message_bytes: usize = 64 * 1024;
pub const max_messages: usize = 64;
pub const max_queued_bytes: usize = 1024 * 1024;

pub const EnqueueError = Allocator.Error || error{
    EmptySteeringMessage,
    SteeringMessageTooLarge,
    SteeringQueueFull,
    SteeringNotActive,
};

const Entry = struct {
    text: []u8,
    /// The ACP `session/prompt` request that carried the text, answered when
    /// the turn that absorbed it ends.
    request_id: ?RequestId = null,
    /// The v2 session log id recorded when an ACP steer enters the queue.
    v2_input_id: ?u64 = null,
};

/// Steering drained at one boundary, allocated in the caller's allocator.
pub const Drained = struct {
    texts: [][]u8,
    request_ids: []?RequestId,
    v2_input_ids: []?u64 = &.{},
};

pub const QueuedRequest = struct {
    v2_input_id: ?u64 = null,
};

/// Requests to answer when a turn ends. Allocated in the caller's allocator.
pub const Finished = struct {
    /// Steering the turn delivered to the model.
    absorbed: []RequestId,
    /// Steering still queued when the turn stopped taking input.
    dropped: []RequestId,

    pub fn deinit(self: Finished, alloc: Allocator) void {
        freeRequestIds(alloc, self.absorbed);
        freeRequestIds(alloc, self.dropped);
    }
};

pub const Runtime = struct {
    mutex: std.Io.Mutex = .init,
    messages: std.ArrayList(Entry) = .empty,
    absorbed: std.ArrayList(RequestId) = .empty,
    queued_bytes: usize = 0,
    accepting: bool = false,

    pub fn open(self: *Runtime, alloc: Allocator) void {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        self.clearLocked(alloc, "new_turn");
        self.accepting = true;
    }

    pub fn findQueuedRequest(self: *Runtime, request_id: RequestId) ?QueuedRequest {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        for (self.messages.items) |entry| {
            const id = entry.request_id orelse continue;
            if (requestIdsEqual(id, request_id)) return .{ .v2_input_id = entry.v2_input_id };
        }
        return null;
    }

    pub fn withdrawRequest(self: *Runtime, alloc: Allocator, request_id: RequestId) bool {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        for (self.messages.items, 0..) |entry, index| {
            const id = entry.request_id orelse continue;
            if (!requestIdsEqual(id, request_id)) continue;
            const removed = self.messages.orderedRemove(index);
            self.queued_bytes -= removed.text.len;
            freeEntry(alloc, removed);
            return true;
        }
        return false;
    }

    pub fn collectV2InputIdsChunk(self: *Runtime, start_index: *usize, out: []u64) []const u64 {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        var count: usize = 0;
        while (start_index.* < self.messages.items.len and count < out.len) {
            const entry = self.messages.items[start_index.*];
            start_index.* += 1;
            if (entry.v2_input_id) |id| {
                out[count] = id;
                count += 1;
            }
        }
        return out[0..count];
    }

    pub fn validateEnqueue(self: *Runtime, text_len: usize) EnqueueError!void {
        if (text_len == 0) return error.EmptySteeringMessage;
        if (text_len > max_message_bytes) return error.SteeringMessageTooLarge;
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (!self.accepting) return error.SteeringNotActive;
        if (self.messages.items.len >= max_messages or
            self.queued_bytes > max_queued_bytes - text_len)
        {
            return error.SteeringQueueFull;
        }
    }

    /// Queues text for the running turn. A supplied request ID is copied and
    /// reported by `finishTurn`.
    pub fn enqueueRequestWithV2Id(
        self: *Runtime,
        alloc: Allocator,
        text: []const u8,
        request_id: ?RequestId,
        v2_input_id: ?u64,
    ) EnqueueError!void {
        if (text.len == 0) return error.EmptySteeringMessage;
        if (text.len > max_message_bytes) return error.SteeringMessageTooLarge;

        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (!self.accepting) return error.SteeringNotActive;
        if (self.messages.items.len >= max_messages or
            self.queued_bytes > max_queued_bytes - text.len)
        {
            return error.SteeringQueueFull;
        }
        try self.messages.ensureUnusedCapacity(alloc, 1);
        try self.absorbed.ensureTotalCapacity(alloc, self.absorbed.items.len + self.messages.items.len + 1);
        const owned = try alloc.dupe(u8, text);
        errdefer alloc.free(owned);
        const owned_id = if (request_id) |id| try dupeRequestId(alloc, id) else null;
        self.messages.appendAssumeCapacity(.{
            .text = owned,
            .request_id = owned_id,
            .v2_input_id = v2_input_id,
        });
        self.queued_bytes += owned.len;
    }

    /// Returns result-allocator-owned text and releases the queue-owned copies.
    pub fn takeAll(
        self: *Runtime,
        backing: Allocator,
        result_alloc: Allocator,
    ) Allocator.Error!Drained {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        if (self.messages.items.len == 0) return .{ .texts = &.{}, .request_ids = &.{} };

        const count = self.messages.items.len;
        const texts = try result_alloc.alloc([]u8, count);
        errdefer result_alloc.free(texts);
        const request_ids = try result_alloc.alloc(?RequestId, count);
        errdefer result_alloc.free(request_ids);
        const v2_input_ids = try result_alloc.alloc(?u64, count);
        errdefer result_alloc.free(v2_input_ids);
        var copied: usize = 0;
        errdefer for (0..copied) |index| {
            result_alloc.free(texts[index]);
            if (request_ids[index]) |id| freeRequestId(result_alloc, id);
        };
        for (self.messages.items, 0..) |entry, index| {
            texts[index] = try result_alloc.dupe(u8, entry.text);
            errdefer result_alloc.free(texts[index]);
            request_ids[index] = if (entry.request_id) |id| try dupeRequestId(result_alloc, id) else null;
            v2_input_ids[index] = entry.v2_input_id;
            copied += 1;
        }
        // Capacity for every queued request was reserved at enqueue.
        for (self.messages.items) |entry| {
            backing.free(entry.text);
            if (entry.request_id) |id| self.absorbed.appendAssumeCapacity(id);
        }
        self.messages.clearRetainingCapacity();
        self.queued_bytes = 0;
        return .{ .texts = texts, .request_ids = request_ids, .v2_input_ids = v2_input_ids };
    }

    /// Stops accepting steering for the finished turn and reports which
    /// requests it absorbed or dropped. Dropped text is released.
    pub fn finishTurn(
        self: *Runtime,
        backing: Allocator,
        result_alloc: Allocator,
        reason: []const u8,
    ) Allocator.Error!Finished {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        self.accepting = false;

        var dropped_count: usize = 0;
        for (self.messages.items) |entry| {
            if (entry.request_id != null) dropped_count += 1;
        }
        const absorbed = try result_alloc.alloc(RequestId, self.absorbed.items.len);
        errdefer result_alloc.free(absorbed);
        const dropped = try result_alloc.alloc(RequestId, dropped_count);
        errdefer result_alloc.free(dropped);
        var copied_absorbed: usize = 0;
        errdefer freeRequestIdItems(result_alloc, absorbed[0..copied_absorbed]);
        for (self.absorbed.items, 0..) |id, index| {
            absorbed[index] = try dupeRequestId(result_alloc, id);
            copied_absorbed += 1;
        }
        var copied_dropped: usize = 0;
        errdefer freeRequestIdItems(result_alloc, dropped[0..copied_dropped]);
        for (self.messages.items) |entry| {
            const id = entry.request_id orelse continue;
            dropped[copied_dropped] = try dupeRequestId(result_alloc, id);
            copied_dropped += 1;
        }
        self.clearLocked(backing, reason);
        return .{ .absorbed = absorbed, .dropped = dropped };
    }

    pub fn close(self: *Runtime, alloc: Allocator, reason: []const u8) void {
        self.mutex.lockUncancelable(io_mod.getIo());
        defer self.mutex.unlock(io_mod.getIo());
        self.accepting = false;
        self.clearLocked(alloc, reason);
    }

    fn clearLocked(self: *Runtime, alloc: Allocator, reason: []const u8) void {
        if (self.messages.items.len > 0) {
            debug_trace.logf(
                "acp",
                "dropped steering messages={d} bytes={d} reason={s}",
                .{ self.messages.items.len, self.queued_bytes, reason },
            );
        }
        for (self.messages.items) |entry| freeEntry(alloc, entry);
        self.messages.clearRetainingCapacity();
        freeRequestIdItems(alloc, self.absorbed.items);
        self.absorbed.clearRetainingCapacity();
        self.queued_bytes = 0;
    }

    pub fn deinit(self: *Runtime, alloc: Allocator) void {
        self.close(alloc, "runtime_deinit");
        self.messages.deinit(alloc);
        self.absorbed.deinit(alloc);
        self.* = .{};
    }
};

pub fn freeDrained(alloc: Allocator, drained: Drained) void {
    for (drained.texts) |text| alloc.free(text);
    if (drained.texts.len > 0) alloc.free(drained.texts);
    for (drained.request_ids) |maybe_id| if (maybe_id) |id| freeRequestId(alloc, id);
    if (drained.request_ids.len > 0) alloc.free(drained.request_ids);
    if (drained.v2_input_ids.len > 0) alloc.free(drained.v2_input_ids);
}

fn requestIdsEqual(lhs: RequestId, rhs: RequestId) bool {
    return switch (lhs) {
        .integer => |value| switch (rhs) {
            .integer => |other| value == other,
            else => false,
        },
        .string => |value| switch (rhs) {
            .string => |other| std.mem.eql(u8, value, other),
            else => false,
        },
        .null => rhs == .null,
    };
}

fn freeEntry(alloc: Allocator, entry: Entry) void {
    alloc.free(entry.text);
    if (entry.request_id) |id| freeRequestId(alloc, id);
}

fn dupeRequestId(alloc: Allocator, id: RequestId) Allocator.Error!RequestId {
    return switch (id) {
        .integer => |value| .{ .integer = value },
        .string => |value| .{ .string = try alloc.dupe(u8, value) },
        .null => .null,
    };
}

fn freeRequestId(alloc: Allocator, id: RequestId) void {
    switch (id) {
        .string => |value| alloc.free(value),
        .integer, .null => {},
    }
}

fn freeRequestIdItems(alloc: Allocator, ids: []const RequestId) void {
    for (ids) |id| freeRequestId(alloc, id);
}

fn freeRequestIds(alloc: Allocator, ids: []RequestId) void {
    freeRequestIdItems(alloc, ids);
    alloc.free(ids);
}

test "steering runtime preserves order and releases drained storage" {
    const alloc = std.testing.allocator;
    var runtime: Runtime = .{};
    defer runtime.deinit(alloc);
    runtime.open(alloc);

    try runtime.enqueueRequestWithV2Id(alloc, "first", null, null);
    try runtime.enqueueRequestWithV2Id(alloc, "second", null, null);
    const drained = try runtime.takeAll(alloc, alloc);
    defer freeDrained(alloc, drained);
    try std.testing.expectEqual(@as(usize, 2), drained.texts.len);
    try std.testing.expectEqualStrings("first", drained.texts[0]);
    try std.testing.expectEqualStrings("second", drained.texts[1]);
    try std.testing.expect(drained.request_ids[0] == null);
    try std.testing.expectEqual(@as(usize, 0), runtime.messages.items.len);
    try std.testing.expectEqual(@as(usize, 0), runtime.queued_bytes);
}

test "live steering v2 keeps the limits of ACP's steering queue" {
    // An ACP steer that fits this queue must fit the live steering state too,
    // so the two hosts refuse the same messages.
    const live_steering = @import("../core/live_steering/live_steering.zig");
    try std.testing.expectEqual(max_message_bytes, live_steering.max_message_bytes);
    try std.testing.expectEqual(max_messages, live_steering.max_inputs);
    try std.testing.expectEqual(max_queued_bytes, live_steering.max_queued_bytes);
}

test "steering runtime bounds each message and total queue" {
    const alloc = std.testing.allocator;
    var runtime: Runtime = .{};
    defer runtime.deinit(alloc);
    runtime.open(alloc);

    try std.testing.expectError(error.EmptySteeringMessage, runtime.enqueueRequestWithV2Id(alloc, "", null, null));
    const oversized = try alloc.alloc(u8, max_message_bytes + 1);
    defer alloc.free(oversized);
    @memset(oversized, 'x');
    try std.testing.expectError(error.SteeringMessageTooLarge, runtime.enqueueRequestWithV2Id(alloc, oversized, null, null));

    const message = text_utils.repeat("x", max_queued_bytes / max_messages);
    for (0..max_messages) |_| try runtime.enqueueRequestWithV2Id(alloc, message, null, null);
    try std.testing.expectError(error.SteeringQueueFull, runtime.enqueueRequestWithV2Id(alloc, "overflow", null, null));
    runtime.close(alloc, "test");
    try std.testing.expectEqual(@as(usize, 0), runtime.queued_bytes);
}

test "steering runtime reports absorbed and dropped prompt requests when a turn ends" {
    const alloc = std.testing.allocator;
    var runtime: Runtime = .{};
    defer runtime.deinit(alloc);

    try std.testing.expectError(error.SteeringNotActive, runtime.enqueueRequestWithV2Id(alloc, "early", .{ .integer = 1 }, null));
    runtime.open(alloc);
    try runtime.enqueueRequestWithV2Id(alloc, "the other tab", .{ .string = "steer-1" }, null);
    const drained = try runtime.takeAll(alloc, alloc);
    defer freeDrained(alloc, drained);
    try std.testing.expectEqualStrings("the other tab", drained.texts[0]);
    try std.testing.expectEqualStrings("steer-1", drained.request_ids[0].?.string);

    try runtime.enqueueRequestWithV2Id(alloc, "just summarize", .{ .integer = 7 }, null);
    const finished = try runtime.finishTurn(alloc, alloc, "test");
    defer finished.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), finished.absorbed.len);
    try std.testing.expectEqualStrings("steer-1", finished.absorbed[0].string);
    try std.testing.expectEqual(@as(usize, 1), finished.dropped.len);
    try std.testing.expectEqual(@as(i64, 7), finished.dropped[0].integer);
    try std.testing.expectError(error.SteeringNotActive, runtime.enqueueRequestWithV2Id(alloc, "late", .{ .integer = 8 }, null));
    try std.testing.expectEqual(@as(usize, 0), runtime.messages.items.len);
    try std.testing.expectEqual(@as(usize, 0), runtime.absorbed.items.len);
}

test "eb03: steering runtime carries v2_input_id, peeks ids, and withdraws request ids" {
    const alloc = std.testing.allocator;
    var runtime: Runtime = .{};
    defer runtime.deinit(alloc);
    runtime.open(alloc);

    try runtime.enqueueRequestWithV2Id(alloc, "first", .{ .integer = 11 }, 101);
    try runtime.enqueueRequestWithV2Id(alloc, "second", .{ .string = "req-2" }, 102);

    var chunk_buf: [1]u64 = undefined;
    var cursor: usize = 0;
    try std.testing.expectEqualSlices(u64, &.{101}, runtime.collectV2InputIdsChunk(&cursor, &chunk_buf));
    try std.testing.expectEqualSlices(u64, &.{102}, runtime.collectV2InputIdsChunk(&cursor, &chunk_buf));
    try std.testing.expectEqual(@as(usize, 0), runtime.collectV2InputIdsChunk(&cursor, &chunk_buf).len);

    try std.testing.expectEqual(@as(?u64, 101), runtime.findQueuedRequest(.{ .integer = 11 }).?.v2_input_id);
    try std.testing.expect(runtime.withdrawRequest(alloc, .{ .integer = 11 }));
    try std.testing.expect(!runtime.withdrawRequest(alloc, .{ .integer = 11 }));
    try std.testing.expect(runtime.findQueuedRequest(.{ .integer = 11 }) == null);

    const drained = try runtime.takeAll(alloc, alloc);
    defer freeDrained(alloc, drained);
    try std.testing.expectEqual(@as(usize, 1), drained.texts.len);
    try std.testing.expectEqualStrings("second", drained.texts[0]);
    try std.testing.expectEqual(@as(?u64, 102), drained.v2_input_ids[0]);
}
