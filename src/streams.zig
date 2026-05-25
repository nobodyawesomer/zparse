//! Typed streaming interface, wrapping around `std.Io.Reader`.
//!

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Reader = std.Io.Reader;
const Writer = std.Io.Writer;
const Limit = std.Io.Limit;

pub fn Stream(comptime T: type) type {
    return struct {
        reader: Reader,

        pub const Item = T;
        pub const Error = Reader.Error;
        pub const InitError = Allocator.Error;
        pub const WriteError = Allocator.Error || Writer.Error;

        const Self = @This();

        /// Initializes the Stream with an empty cache/buffer.
        pub fn init(alloc: Allocator) InitError!Self {
            return try initCapacity(alloc, 0);
        }

        /// Initializes the Stream with a pre-allocated `buffer` and no data. Use `commit` to indicate the number of already-valid items.
        ///
        /// If the buffer contains enough space for all future writes, then `alloc` is not used and `deinit` should not be called.
        pub fn initBuf(alloc: Allocator, buffer: []const Item) Self {
            return .{
                .reader = initReader(@constCast(buffer), 0), // will not modify!
                .alloc = alloc,
            };
        }

        /// Initializes the Stream with a cache/buffer of capacity `num` and no data.
        pub fn initCapacity(alloc: Allocator, num: usize) InitError!Self {
            const cache = try std.ArrayList(Item).initCapacity(alloc, num);
            return .{
                .reader = initReader(cache.allocatedSlice(), 0),
                .alloc = alloc,
            };
        }

        /// Free the underlying memory.
        pub fn deinit(self: *Self) void {
            self.alloc.free(self.reader.buffer);
            self.* = undefined;
        }

        //**************************
        //      Reader API
        //**************************

        /// Takes `n` items. Equivalent to `peek` followed by `toss`.
        pub fn take(self: *Self, n: usize) Error![]Item {
            return asItems(try self.reader.take(n * @sizeOf(Item)));
        }

        /// Takes items up to, but not including, delimeter `delim`. Returns a slice of the matched items, or `null` if there is no match.
        pub fn takeUntil(self: *Self, delim: Item) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            const idx = std.mem.findScalar(Item, buf, delim) orelse return null;
            self.pass(idx);
            return buf[0..idx];
        }

        /// Takes items up to, but not including, delimeter-sequence `delim`. Returns a slice of the matched items, or `null` if there is no match.
        pub fn takeUntilSeq(self: *Self, delim: []const Item) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            const idx = std.mem.find(Item, buf, delim) orelse return null;
            self.pass(idx);
            return buf[0..idx];
        }

        /// Takes items as long as `pred` returns true. Returns a slice of the matched items, or `null` if there is no match.
        pub fn takeWhile(self: *Self, comptime pred: fn (Item) bool) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            var i: usize = 0;
            while (pred(buf[i])) : (i += 1) {}
            if (i == 0) return Error.ReadFailed;
            return try self.take(i);
        }

        /// Takes items as long as `pred` returns true. Returns a slice of the matched items, or `null` if there is no match.
        pub fn takeWhilePointer(self: *Self, comptime pred: fn (*Item) bool) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            var i: usize = 0;
            while (pred(&buf[i])) : (i += 1) {}
            if (i == 0) return Error.ReadFailed;
            return try self.take(i);
        }

        /// Peeks `n` items. Often followed by `pass`.
        pub fn peek(self: *Self, n: usize) Error![]Item {
            return asItems(try self.reader.peek(n * @sizeOf(Item)));
        }

        /// Peeks `n` items greedily, filling buffer from Queue. Often followed by `pass`.
        pub fn peekGreedy(self: *Self, n: usize) Error![]Item {
            return asItems(try self.reader.peekGreedy(n * @sizeOf(Item)));
        }

        /// Tosses `n` items into the cache, advancing the position in the stream.
        pub fn pass(self: *Self, n: usize) void {
            self.reader.toss(n * @sizeOf(Item));
        }

        /// Returns the current position in the stream. May be used to restore stream state with `restore`.
        pub fn mark(self: *Self) usize {
            return self.reader.seek / @sizeOf(Item);
        }

        /// Sets the position in the stream back to `pos`.
        pub fn restore(self: *Self, pos: usize) void {
            self.reader.seek = pos * @sizeOf(Item);
        }

        //**************************
        //      Writer API
        //**************************

        /// Gets a writable slice of `n` items, all `undefined`. Follow by `commit` to mark as readable from the buffer.
        pub fn reserve(self: *Self, n: usize) WriteError![]Item {
            return try self.toOwnedCache()
                .addManyAsSliceBounded(n);
        }

        /// Gets a writable slice of `n` items, all `undefined`. Follow by `commit` to mark as readable from the buffer.
        ///
        /// Reallocates the buffer using `alloc` as needed.
        pub fn reserveAlloc(self: *Self, alloc: Allocator, n: usize) WriteError![]Item {
            var cache = self.toOwnedCache();
            const slice = try cache.addManyAsSlice(alloc, n);
            self.reader.buffer = @ptrCast(cache.allocatedSlice());
            return slice;
        }

        /// Commits `n` previously reserved items.
        ///
        /// Asserts that there's enough capacity left in the cache.
        pub fn commit(self: *Self, n: usize) void {
            const nBytes = n * @sizeOf(Item);
            assert(n <= self.toOwnedCache().capacity);
            self.reader.end += nBytes;
        }

        //**************************
        //      Cache & Misc
        //**************************

        /// Gets a slice of the cache, including both passed items and currently un-processed items.
        pub fn getCached(self: *Self) []Item {
            return asItems(self.reader.buffer[0..self.reader.end]);
        }

        /// Gets the cache as an owned ArrayList, allocated by `alloc`.
        ///
        /// Appending to or reallocating this invalidates the `Stream`. To restore the stream after
        /// modifying, use `restoreCache`.
        ///
        pub fn toOwnedCache(self: *Self) std.ArrayList(Item) {
            return .{
                .items = self.getCached(),
                .capacity = (self.reader.buffer.len - self.reader.end) / @sizeOf(Item),
            };
        }

        /// Sets the stream's underlying buffer to `cache`. Does not modify stream position / `reader.seek`.
        ///
        /// `cache` MUST have been created from `toOwnedCache`.
        pub fn restoreCache(self: *Self, cache: std.ArrayList(Item)) void {
            self.reader.buffer = @ptrCast(cache.allocatedSlice());
            self.reader.end = cache.items.len;
        }

        /// Constructs a `std.Io.Reader` wrapping around `buffer`, with `valid` many usable items.
        /// Is equivalent to `.fixed(@ptrCast(buffer))` when `valid == buffer.len`.
        pub fn initReader(buffer: []Item, valid: usize) Reader {
            var r: Reader = .fixed(@ptrCast(buffer));
            r.end = valid * @sizeOf(Item);
            return r;
        }
        // pub fn readerStream(r: *Reader, w: *std.Io.Writer, limit: Limit) Reader.StreamError!usize {
        //     const self: *Self = @alignCast(@fieldParentPtr("reader", r));
        //     _ = self;
        //     _ = w;
        //     _ = limit;
        //     @panic("todo");
        // }

        fn asItems(bytes: []u8) []Item {
            if (@sizeOf(Item) > 1) assert(bytes.len % @sizeOf(Item) == 0);
            return @ptrCast(@alignCast(bytes)); // do not need packed/extern so long as items are internal
        }
    };
}

test "basic stream consume" {
    const alloc = std.testing.allocator;
    const expectEqual = std.testing.expectEqual;
    const expectEqualSlices = std.testing.expectEqualSlices;

    const Diary = struct {
        alloc: std.mem.Allocator,
        entries: std.ArrayList(Entry),

        pub const Entry = struct {
            date: u64,
            text: []const u8,
        };

        pub fn receiveFrom(self: *@This(), s: *Stream(Entry)) void {
            while (s.peek(7)) |week| { // process week-by-week
                self.entries.appendSlice(self.alloc, week) catch @panic("OOM");
                s.pass(7);
            } else |_| return; // disregard errors
        }
    };

    var diary = Diary{
        .alloc = alloc,
        .entries = .empty,
    };
    defer diary.entries.deinit(alloc);

    var streamBuf: [20]Diary.Entry = undefined;
    var stream: Stream(Diary.Entry) = .initBuf(alloc, &streamBuf);
    // defer stream.deinit(); // <- not used in case of sufficient provided buf

    const day = std.time.s_per_day;
    const source = [_]Diary.Entry{
        .{ .date = 0, .text = "Jan 1" },
        .{ .date = day, .text = "Jan 2" },
        .{ .date = day * 3, .text = "Jan 3" },
        .{ .date = day * 4, .text = "Jan 4" },
        .{ .date = day * 5, .text = "Jan 5" },
        .{ .date = day * 6, .text = "Jan 6" },
        .{ .date = day * 7, .text = "Jan 7" },
    };
    const dest = try stream.reserve(7);
    @memcpy(dest, &source);
    stream.commit(7);
    try expectEqual(7 * @sizeOf(Diary.Entry), stream.reader.end);
    const cached = stream.getCached();
    try expectEqualSlices(u8, source[0].text, cached[0].text);
    try expectEqual(source[1].date, cached[1].date);

    diary.receiveFrom(&stream);
    try expectEqual(7 * @sizeOf(Diary.Entry), stream.reader.seek);
    try expectEqualSlices(Diary.Entry, source[0..], diary.entries.items[0..7]);
}
