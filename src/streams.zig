//! Typed streaming interface, wrapping around `std.Io.Reader`.
//!

const std = @import("std");
const mem = std.mem;
const assert = std.debug.assert;
const testing = std.testing;
const Allocator = mem.Allocator;
const Reader = std.Io.Reader;
const Writer = std.Io.Writer;
const Limit = std.Io.Limit;

/// Typed streaming interface wrapping around `std.Io.Reader`.
pub fn Stream(comptime T: type) type {
    return struct {
        reader: Reader,

        pub const Item = T;
        pub const Error = Reader.Error;
        pub const InitError = Allocator.Error;
        pub const WriteError = Allocator.Error;

        const Self = @This();

        /// Initializes the Stream with an empty cache/buffer. Use `reserveAlloc` to resize.
        pub fn init() Self {
            return .{
                .reader = comptime initReader(&.{}, 0),
            };
        }

        /// Initializes the Stream with a pre-allocated `buffer` and no data. Use `commit` to indicate the number of already-valid items.
        ///
        /// If the buffer contains enough space for all future writes, then `alloc` is not used and `deinit` should not be called.
        pub fn initBuf(buffer: []Item) Self {
            return .{
                .reader = initReader(buffer, 0),
            };
        }

        /// Initializes the Stream with a cache/buffer of capacity `num` and no data.
        pub fn initCapacity(alloc: Allocator, num: usize) InitError!Self {
            const cache = try std.ArrayList(Item).initCapacity(alloc, num);
            return .{
                .reader = initReader(cache.allocatedSlice(), 0),
            };
        }

        /// Free the underlying memory using `alloc`.
        pub fn deinit(self: *Self, alloc: Allocator) void {
            alloc.free(self.reader.buffer);
            self.* = undefined;
        }

        //**************************
        //      Reader API
        //**************************

        /// Wrapper around `takeExact`, `takeAny` (nested), and `takeSeq`.
        pub fn take(self: *Self, cond: anytype) Error!?[]Item {
            _ = self;
            _ = cond;
            // TODO comptime dispatch
            return null;
        }

        /// Takes exactly the `expect` item. Returns true and tosses it if matching, or false otherwise.
        pub fn takeExact(self: *Self, expect: Item) Error!bool {
            const buf = try self.peek(1);
            if (buf[0] != expect) return false;
            self.toss(1);
            return true;
        }

        /// Takes exactly the `expect` slice. Returns true and tosses it if matching, or false otherwise.
        pub fn takeExactSeq(self: *Self, expect: []const Item) Error!bool {
            const buf = try self.peek(expect.len);
            if (!mem.startsWith(Item, buf, expect)) return false;
            self.toss(expect.len);
            return true;
        }

        /// Takes an item within the `allow` list, returning the matched Item or `null` otherwise.
        pub fn takeAny(self: *Self, allow: []const Item) Error!?Item {
            const buf = try self.peek(1);
            return if (mem.findScalar(Item, allow, buf[0])) |_| buf[0] else null;
        }

        /// Takes items equal to the matching sequence `match`, stopping on a differing Item. Returns the number of items matched.
        pub fn takeSeq(self: *Self, match: []const Item) Error!usize {
            const buf = try self.peekGreedy(1);
            const diff = mem.findDiff(Item, buf, match) orelse @min(buf.len, match.len);
            self.toss(diff);
            return diff;
        }

        /// Takes `n` items. Equivalent to `peek` followed by `toss`.
        pub fn takeN(self: *Self, n: usize) Error![]Item {
            return asItems(try self.reader.take(n * @sizeOf(Item)));
        }

        /// Wrapper around `takeDelim`, `takeDelimSeq`
        pub fn takeUntil(self: *Self, cond: anytype) Error!?[]Item {
            _ = self;
            _ = cond;
            // TODO comptime dispatch
            return null;
        }

        /// Takes items up to delimeter `delim`, advancing the stream past it. Returns a slice of the matched items, not including `delim`, or `null` if there is no match.
        pub fn takeDelim(self: *Self, delim: Item) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            const idx = mem.findScalar(Item, buf, delim) orelse return null;
            self.toss(idx + 1);
            return buf[0..idx];
        }
        /// Takes items up to and including delimeter `delim`, advancing the stream past it. Returns a slice of the matched items, or `null` if there is no match.
        pub fn takeDelimIncl(self: *Self, delim: Item) Error!?[:delim]Item {
            const buf = try self.peekGreedy(1);
            const idx = mem.findScalar(Item, buf, delim) orelse return null;
            self.toss(idx + 1);
            return buf[0..idx :delim];
        }

        /// Takes items up to any delimeter of `delims`, advancing the stream past it. Returns a slice of the matched items, not including the delimiter, or `null` if there is no match.
        pub fn takeDelimAny(self: *Self, delims: []const Item) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            const idx = mem.findAny(Item, buf, delims) orelse return null;
            self.toss(idx + 1);
            return buf[0..idx];
        }
        /// Takes items up to and including any delimeter of `delims` and returns it, or `null` if there is no match.
        pub fn takeDelimAnyIncl(self: *Self, delims: []const Item) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            const idx = mem.findAny(Item, buf, delims) orelse return null;
            self.toss(idx + 1);
            return buf[0..(idx + 1)];
        }

        /// Takes items up to, but not including, delimeter-sequence `delim`. Returns a slice of the matched items, or `null` if there is no match.
        pub fn takeDelimSeq(self: *Self, delim: []const Item) Error!?[]Item {
            const buf = try self.peekGreedy(delim.len);
            const idx = mem.find(Item, buf, delim) orelse return null;
            self.toss(idx);
            return buf[0..idx];
        }

        /// Takes items as long as `pred` returns true. Returns a slice of the matched items, or `null` if there is no match.
        pub fn takeWhile(self: *Self, comptime pred: fn (Item) bool) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            var i: usize = 0;
            while (pred(buf[i])) : (i += 1) {}
            if (i == 0) return Error.ReadFailed;
            return try self.takeN(i);
        }

        /// Takes items as long as `pred` returns true. Returns a slice of the matched items, or `null` if there is no match.
        pub fn takeWhilePointer(self: *Self, comptime pred: fn (*Item) bool) Error!?[]Item {
            const buf = try self.peekGreedy(1);
            var i: usize = 0;
            while (pred(&buf[i])) : (i += 1) {}
            if (i == 0) return Error.ReadFailed;
            return try self.takeN(i);
        }

        /// Peeks the next buffered items, ensuring there are `n` items. Often followed by `toss`.
        pub fn peek(self: *Self, n: usize) Error![]Item {
            return asItems(try self.reader.peek(n * @sizeOf(Item)));
        }

        /// Peeks the next buffered items, ensuring there are at least `n` items. Often followed by `toss`.
        pub fn peekGreedy(self: *Self, n: usize) Error![]Item {
            return asItems(try self.reader.peekGreedy(n * @sizeOf(Item)));
        }

        /// Tosses `n` items into the cache, advancing the position in the stream.
        pub fn toss(self: *Self, n: usize) void {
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
        ///
        /// If the buffer lacks unused capacity for the additional items, returns `error.OutOfMemory`.
        pub fn reserve(self: *Self, n: usize) WriteError![]Item {
            var cache = self.toOwnedCache();
            return try cache.addManyAsSliceBounded(n);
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
            assert(self.reader.end + nBytes <= self.reader.buffer.len);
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
                .capacity = self.reader.buffer.len / @sizeOf(Item),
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
        alloc: mem.Allocator, // if needs alloc inside consume, must store here!
        entries: std.ArrayList(Entry),

        pub const Entry = struct {
            date: u64,
            text: []const u8,
        };

        pub fn deinit(self: *@This()) void {
            for (self.entries.items) |ent| self.alloc.free(ent.text);
            self.entries.deinit(self.alloc);
            self.* = undefined;
        }

        pub fn consume(self: *@This(), s: *Stream(Entry)) (Allocator.Error || Writer.Error)!void {
            while (s.peekGreedy(1)) |entries| {
                const date = entries[0].date;
                var text = Writer.Allocating.init(self.alloc);
                defer text.deinit();
                try text.writer.writeAll(entries[0].text);
                var i: usize = 1;
                while (i < entries.len and entries[i].date == date) : (i += 1) // Concat all text from same date
                    try text.writer.print("\n{s}", .{entries[i].text});
                try self.entries.append(self.alloc, .{
                    .date = date,
                    .text = try text.toOwnedSlice(),
                });
                s.toss(i);
            } else |_| return; // end upon full consume
        }
    };

    var diary = Diary{
        .alloc = alloc,
        .entries = .empty,
    };
    defer diary.deinit();

    var streamBuf: [20]Diary.Entry = undefined;
    var stream: Stream(Diary.Entry) = .initBuf(&streamBuf);
    // defer stream.deinit(alloc); // <- not used in case of stack buf without reserveAlloc

    const day = std.time.s_per_day;
    const source = [_]Diary.Entry{
        .{ .date = 0, .text = "Jan 1" },
        .{ .date = 0, .text = "First entry!" },
        .{ .date = 0, .text = "Third line." },
        .{ .date = day, .text = "Jan 2" },
        .{ .date = day, .text = "Second entry..." },
        .{ .date = day * 2, .text = "Jan 3" },
        .{ .date = day * 3, .text = "Jan 4" },
        .{ .date = day * 4, .text = "Jan 5" },
        .{ .date = day * 5, .text = "Jan 6" },
        .{ .date = day * 6, .text = "Jan 7" },
    };
    const dest = try stream.reserve(source.len);
    @memcpy(dest, &source);
    stream.commit(source.len);
    try expectEqual(source.len * @sizeOf(Diary.Entry), stream.reader.end); // buffered all
    const cached = stream.getCached();
    try expectEqualSlices(u8, source[0].text, cached[0].text);
    try expectEqual(source[1].date, cached[1].date);

    try diary.consume(&stream);
    try expectEqual(7, diary.entries.items.len); // consumed 7 days

    const day0 = std.fmt.comptimePrint("{s}\n{s}\n{s}", .{ source[0].text, source[1].text, source[2].text });
    try expectEqualSlices(u8, day0, diary.entries.items[0].text);

    const day1 = std.fmt.comptimePrint("{s}\n{s}", .{ source[3].text, source[4].text });
    try expectEqualSlices(u8, day1, diary.entries.items[1].text);

    for (5..source.len) |i| {
        try expectEqualSlices(u8, source[i].text, diary.entries.items[i - 3].text);
    }
}

test "matching parens" {
    const alloc = std.testing.allocator;
    const expectEqual = std.testing.expectEqual;
    const expectEqualSlices = std.testing.expectEqualSlices;

    const Parens = struct {
        /// List of slices indicating content surrounded by matching parens
        matching: std.ArrayList([]const u8),
        alloc: mem.Allocator,

        const Self = @This();
        pub fn parse(self: *Self, s: *Stream(u8)) !void {
            const pre = try s.takeDelim('(') orelse return;
            if (mem.findScalar(u8, pre, ')')) return error.UnmatchedRight;
        }
    };
}
