const std = @import("std");
const Reader = std.Io.Reader;
const assert = std.debug.assert;

const characters = @import("characters.zig");
const Quantifier = @import("root.zig").Quantifier;

pub const Error = error{
    /// Parser did not find a match
    NoMatchFound,
};

pub const Parser = struct {
    r: *Reader,

    pub fn from(r: *Reader) Parser {
        return .{ .r = r }; // TODO assert fixed, or use alloc
    }
};

/// Matches the reader to the `exact` expected text. If a match is found, returns a slice into the reader's buffer.
pub fn readExact(r: *Reader, exact: []const u8) Error![]u8 {
    const mark = r.seek;
    const actual = try r.peek(exact.len);
    if (!std.mem.eql(u8, exact, actual))
        return error.NoMatchFound;
    r.toss(exact.len);
    return r.buffer[mark..r.seek];
}

pub fn readMatch(r: *Reader, comptime Match: type, comptime amount: Quantifier) Error![]u8 {
    comptime assert(std.meta.hasFn(Match, "has") and @FieldType(Match, "has") == fn (u8) bool);
    const mark = r.seek;
    const scan = if (amount.greedy) try r.peekGreedy(amount.min) else try r.peek(amount.min);
    const max = amount.max orelse scan.len;
    const matched = for (0..max) |i| blk: {
        if (!Match.has(scan[i])) break :blk i;
    }; // else max; // FIXME does this work? do I need else?
    if (matched < amount.min) return error.NoMatchFound;
    r.toss(matched);
    return r.buffer[mark..r.seek];
}

/// Parses from reader into the `expected` struct `T` by iterating across fields in order of definition and returning
/// only if all fields succeeded in sequence.
pub fn readStruct(r: *Reader, comptime T: type, expected: *T) Error![]u8 {
    const s = @typeInfo(T).@"struct";
    const mark = r.seek;
    errdefer r.seek = mark; // backtrack
    const saveBuf = r.buffer; // for safety
    inline for (s.fields) |field| {
        if (readAny(r, field.type, &@field(expected.*, field.name))) |_| {
            assert(r.buffer == saveBuf); // must not realloc/invalidate
        } else |_| {
            return error.NoMatchFound;
        }
    }
    return r.buffer[mark..r.seek];
}

/// Parses from reader into the `expected` union `T` by iterating across fields in order of definition and
/// returning with the first successful match. Returns the slice that was consumed.
pub fn readUnion(r: *Reader, comptime T: type, expected: *T) Error![]u8 {
    const u = @typeInfo(T).@"union";
    const mark = r.seek;
    const saveBuf = r.buffer; // for safety
    defer assert(r.buffer == saveBuf); // must not realloc/invalidate
    inline for (u.fields) |field| {
        if (readAny(r, field.type, @as(field.type, expected))) |found| {
            return found;
        } else |_| {
            r.seek = mark; // backtrack
        }
    }
    return error.NoMatchFound;
}

/// Parses from reader into the `expected` value of type `T`. Returns the slice that was consumed from the reader.
pub fn readAny(r: *Reader, comptime T: type, expected: *T) Error![]u8 {
    const info = @typeInfo(T);
    if (std.meta.hasFn(T, "parse") and @TypeOf(T.parse) == fn (*Reader) Error!T) {
        const seek = r.seek;
        expected.* = try T.parse(r);
        return &r.buffer[seek..r.seek];
    }
    return switch (info) {
        .@"struct" => try readStruct(r, T, expected),
        .@"union" => try readUnion(r, T, expected),
        .pointer => |ptr| switch (ptr.size) {
            // .slice => try readSlice(r, T, expected), // TODO
            else => @panic("unsupported pointer type " ++ @tagName(ptr.size)),
        },
        else => @panic("unsupported type " ++ @tagName(info)),
    };
}
