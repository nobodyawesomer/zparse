const std = @import("std");
const Reader = std.Io.Reader;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const characters = @import("characters.zig");
const formating = @import("format.zig");
const Stream = @import("streams.zig").Stream;
const Quantifier = @import("root.zig").Quantifier;

pub const ParseError = Reader.Error || std.mem.Allocator.Error || error{
    /// Parser did not find a match
    NoMatchFound,
};

pub const Parser = struct {
    r: Reader,

    pub const Error = ParseError;

    /// Construct a parser from a fixed buffer. Any references or objects constructed from this parser are invalidated
    /// by external changes to the buffer.
    pub fn from(buf: []const u8) Parser {
        return .{ .r = .fixed(buf) };
    }

    /// Indicates an expected match. Advances the parser head upon match.
    pub fn expect(self: *Parser, comptime val: anytype) Error!void {
        const info = @typeInfo(@TypeOf(val));
        switch (info) {
            .@"struct" => |s| {
                inline for (s.fields) |field| {
                    try @call(.always_tail, expect, .{ self, @field(val, field.name) });
                }
            },
            .comptime_int => {
                const char: u8 = @intCast(val);
                if ((try self.r.peekByte()) != char) return Error.NoMatchFound;
                self.r.toss(1);
            },
            .pointer => |ptr| switch (ptr.size) {
                .one => switch (@typeInfo(ptr.child)) {
                    .array => return (try readExact(&self.r, val)).len,
                    else => @compileError("unsupported pointer child type " ++ @typeName(ptr.child)),
                },
                else => @compileError("unsupported pointer type " ++ @tagName(ptr.size)),
            },
            else => try Pattern(val).discard(self),
        }
    }

    pub fn expectByte(self: *Parser, comptime byte: u8) Error!void {
        const char = try self.r.peekByte();
        if (char != byte) return Error.NoMatchFound;
        self.r.toss(1);
    }

    /// Extracts a zero-copy capture from the Parser. See `Pattern` for valid types.
    ///
    /// Objects returned are tied to the lifetime of the Parser's underlying buffer. For an allocating version, see `captureAlloc` and `captureAllocWith`.
    pub fn capture(self: *Parser, comptime T: anytype) Error!Capture(T) {
        return try self.captureWith(T, T);
    }

    /// Extracts a zero-copy capture of a `T` from `self` using parse function `Fn`.
    ///
    /// `Fn` should be a parsing function, with a signature such as `fn (*Parser) Error!T`.
    pub fn captureWith(self: *Parser, comptime T: type, comptime Fn: anytype) Error!T {
        const Pat = Pattern(Fn);
        comptime assert(Pat.Out == T);

        const mark = self.save();
        errdefer self.restore(mark);
        return try Pat.consume(self);
    }

    /// Capture into `val` of type `T` from `self` using a parseInto function `Fn`.
    ///
    /// `Fn` should have signature `fn (*Parser, *T) Error!void`.
    pub fn captureIntoWith(self: *Parser, comptime T: type, comptime Fn: anytype, val: *T) Error!void {
        const Pat = Pattern(Fn);
        comptime assert(Pat.Out == T);

        const mark = self.save();
        errdefer self.restore(mark);
        return try Pat.consumeInto(self, val);
    }

    pub fn takeWhile(self: *Parser, pred: *const fn (u8) bool) Error![]u8 {
        return try readPred(&self.r, pred);
    }

    /// Extracts an owned capture from the Parser. See `Pattern` for valid types.
    ///
    /// Objects returned are owned by the caller. However, this is a shallow copy; spans/slices may depend on the buffer.
    /// Use `captureAllocWith` for passing a custom `parseAlloc` function.
    pub fn captureAlloc(self: *Parser, comptime T: type, alloc: std.mem.Allocator) Error!Capture(T) {
        // const M = Matcher(T, undefined);
        // return try M.parseAlloc(self, alloc);
        return try @call(.always_inline, captureAllocWith, .{ self, T, undefined, alloc });
    }

    /// Extracts a capture of a `T` from `self` using parseAlloc function `Fn`.
    pub fn captureAllocWith(self: *Parser, comptime T: type, comptime Fn: anytype, alloc: std.mem.Allocator) Error!T {
        const Pat = Pattern(Fn);
        comptime assert(Pat.Out == T);

        const mark = self.save();
        errdefer self.restore(mark);
        return try Pat.consumeAlloc(self, alloc);
    }

    // TODO design... how to determine return type? input type? "captureChoice"?
    // or fold this into parsing as a straight union?
    pub fn choice(self: *Parser, comptime val: anytype) Error!void {
        _ = self;
        _ = val;
        @panic("todo");
    }

    /// Creates a parsing stream of bytes for utility methods. Is valid for the lifetime of the parser.
    pub fn stream(self: *Parser) *Stream(u8) {
        return self.streamOf(u8);
    }

    /// Creates a parsing stream working on the underlying buffer. Use with care,
    /// as the returned stream may modify the internal reader directly. Is valid for the lifetime of the parser.
    pub fn streamOf(self: *Parser, comptime T: type) *Stream(T) {
        return @ptrCast(&self.r);
    }

    /// Save the position before any sequence of fallible parsing operations.
    ///
    /// Usage:
    /// ```zig
    /// const mark = p.save();
    /// errdefer p.restore(mark);
    /// ```
    pub fn save(self: *Parser) usize {
        return self.r.seek;
    }
    /// Restore to a marked position.
    pub fn restore(self: *Parser, mark: usize) void {
        assert(mark <= self.r.seek);
        self.r.seek = mark;
    }
};

/// Creates a Span-type for capturing span data from parsing.
pub fn Span(comptime T: type) type {
    return struct {
        value: T,
        span: []u8,

        pub const Result = @This();
        pub fn parse(p: *Parser) ParseError!Result {
            comptime assert(std.meta.hasFn(T, "parse")); // TODO shortcut to Matcher
            const mark = p.save();
            const value = try p.capture(T);
            return .{
                .value = value,
                .span = &p.r.buffer[mark..p.r.seek],
            };
        }
    };
}

/// The return type of any `T` with its own `parse` / `MatcherFn`.
///
///  See `Matcher` and `MatcherFn` for more info.
pub fn Capture(comptime T: type) type {
    return Pattern(T).Out;
}

/// Adapter type for statically dispatching the `parse` function of any compatible `T`.
pub fn Pattern(comptime T: anytype) type {
    const Fn, const Output = if (getReturnTy(T)) |R| .{ T, R } else blk: {
        const parseDecl = findAnyDecl(T, &.{
            "parse",
            "deserialize",
            "read",
        }) orelse @compileError("type " ++ @typeName(T) ++ " is not Pattern-compatible. add a 'parse' function.");
        const Fn = @field(T, parseDecl);
        const R = getReturnTy(Fn) orelse @compileError("type " ++ @typeName(T) ++ " is not Pattern-compatible. 'parse' decl must be a function");
        break :blk .{ Fn, R };
    };
    // TODO handle *const fn.
    // TODO handle predicates with takeWhile.
    // TODO handle literals? no, use combinator...
    // TODO handle unions? with readUnion?
    return struct {
        const Out: type = Output;
        const Err: type = Parser.Error;

        /// Consumes from parser `p` and returns the object matched by this pattern.
        ///
        /// Is valid only if parse function of signature `fn (*Parser) Err!Out` is provided.
        pub fn consume(p: *Parser) Err!Out {
            return switch (@TypeOf(Fn)) { // static dispatch!
                fn (*Parser) Err!Out => try @call(.auto, Fn, .{p}),
                fn (*Reader) Err!Out => try @call(.auto, Fn, .{&p.r}),
                *const fn (*Parser) Err!Out => try @call(.auto, Fn, .{p}),
                *const fn (*Reader) Err!Out => try @call(.auto, Fn, .{&p.r}),
                else => @compileError("Fn type " ++ @typeName(Fn) ++ " is not a valid pattern for " ++ @typeName(T)),
            };
        }

        /// Consumes from parser `p` and matches the pattern into the provided `result`.
        ///
        /// Is valid if parseInto function of signature `fn (*Parser, *Out) Err!void` is provided, or if `consume` is valid.
        pub fn consumeInto(p: *Parser, result: *Out) Err!void {
            switch (@TypeOf(Fn)) { // static dispatch!
                fn (*Parser, *Out) Err!void => try @call(.auto, Fn, .{ p, result }),
                fn (*Reader, *Out) Err!void => try @call(.auto, Fn, .{ &p.r, result }),
                *const fn (*Parser, *Out) Err!void => try @call(.auto, Fn, .{ p, result }),
                *const fn (*Reader, *Out) Err!void => try @call(.auto, Fn, .{ &p.r, result }),
                // else => @compileError("Fn type " ++ @typeName(Fn) ++ " is not a valid pattern for " ++ @typeName(T)),
                else => result.* = try consume(p), // fallback to regular
            }
        }

        /// Consumes from parser `p` into an owned object allocated with `alloc`.
        ///
        /// Is valid if parseAlloc function of signature `fn (*Parser, Allocator) Err!*Out` is provided, or if `consumeInto` or `consume` are valid.
        pub fn consumeAlloc(p: *Parser, alloc: Allocator) Err!*Out {
            return switch (@TypeOf(Fn)) { // static dispatch!
                fn (*Parser, Allocator) Err!*Out => try @call(.auto, Fn, .{ p, alloc }),
                fn (*Reader, Allocator) Err!*Out => try @call(.auto, Fn, .{ &p.r, alloc }),
                *const fn (*Parser, Allocator) Err!*Out => try @call(.auto, Fn, .{ p, alloc }),
                *const fn (*Reader, Allocator) Err!*Out => try @call(.auto, Fn, .{ &p.r, alloc }),
                else => blk: {
                    const out = alloc.create(T);
                    try consumeInto(p, out); // fallback to consumeInto
                    break :blk out;
                },
            };
        }

        /// Consumes and discards an object from parser `p`. Is valid only if `consume` is valid.
        pub fn discard(p: *Parser) Err!void {
            _ = try consume(p);
        }

        // pub fn match(buf: []u8) ?Out {}

        /// Matches this one of this pattern from source parser `p` into destination `stream`.
        pub fn matchInto(p: *Parser, stream: *Stream(Out)) Err!void {
            switch (@TypeOf(Fn)) { // static dispatch!
                fn (*Stream(Out), *Parser) Err!void => try @call(.auto, Fn, .{ stream, p }),
                fn (*Stream(Out), *Reader) Err!void => try @call(.auto, Fn, .{ stream, &p.r }),
                *const fn (*Stream(Out), *Parser) Err!void => try @call(.auto, Fn, .{ stream, p }),
                *const fn (*Stream(Out), *Reader) Err!void => try @call(.auto, Fn, .{ stream, &p.r }),
                // else => @compileError("Fn type " ++ @typeName(Fn) ++ " is not a valid pattern for " ++ @typeName(T)),
                else => {
                    var out = stream.reserve(1);
                    out[0] = try consume(p);
                    stream.commit(1);
                }, // fallback to regular
            }
        }

        // TODO: matchMany? matchIntoN? matchIntoGreedy?
    };
}

/// Matches the reader to the `exact` expected text. If a match is found, returns a slice into the reader's buffer.
pub fn readExact(r: *Reader, exact: []const u8) ParseError![]u8 {
    const mark = r.seek;
    const actual = try r.peek(exact.len);
    if (!std.mem.eql(u8, exact, actual))
        return ParseError.NoMatchFound;
    r.toss(exact.len);
    return r.buffer[mark..r.seek];
}

/// Greedily matches the reader for as long as bytes satisfy `pred`.
pub fn readPred(r: *Reader, pred: *const fn (u8) bool) ParseError![]u8 {
    const buf = try r.peekGreedy(1);
    var i: usize = 0;
    while (pred(buf[i])) : (i += 1) {}
    if (i == 0) return ParseError.NoMatchFound;
    return try r.take(i);
}

pub fn readMatch(r: *Reader, comptime Match: type, comptime amount: Quantifier) ParseError![]u8 {
    comptime assert(std.meta.hasFn(Match, "has") and @FieldType(Match, "has") == fn (u8) bool);
    const mark = r.seek;
    const scan = if (amount.greedy) try r.peekGreedy(amount.min) else try r.peek(amount.min);
    const max = amount.max orelse scan.len;
    const matched = for (0..max) |i| blk: {
        if (!Match.has(scan[i])) break :blk i;
    }; // else max; // FIXME does this work? do I need else?
    if (matched < amount.min) return ParseError.NoMatchFound;
    r.toss(matched);
    return r.buffer[mark..r.seek];
}

/// Parses from reader into the `expected` struct `T` by iterating across fields in order of definition and returning
/// only if all fields succeeded parsing in sequence.
pub fn readStruct(r: *Reader, comptime T: type, expected: *T) ParseError![]u8 {
    const s = @typeInfo(T).@"struct";
    const mark = r.seek;
    errdefer r.seek = mark; // backtrack
    const saveBuf = r.buffer; // for safety
    inline for (s.fields) |field| {
        if (readAny(r, field.type, &@field(expected.*, field.name))) |_| {
            assert(r.buffer == saveBuf); // must not realloc/invalidate
        } else |_| {
            return ParseError.NoMatchFound;
        }
    }
    return r.buffer[mark..r.seek];
}

/// Parses from reader into the `expected` union `T` by iterating across fields in order of definition and
/// returning with the first successful match. Returns the slice that was consumed.
pub fn readUnion(r: *Reader, comptime T: type, expected: *T) ParseError![]u8 {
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
pub fn readAny(r: *Reader, comptime T: type, expected: *T) ParseError![]u8 {
    const info = @typeInfo(T);
    if (std.meta.hasFn(T, "parse") and @TypeOf(T.parse) == fn (*Reader) ParseError!T) {
        const seek = r.seek;
        expected.* = try T.parse(r);
        return &r.buffer[seek..r.seek];
    }
    return switch (info) {
        .@"struct" => try @call(.always_inline, readStruct, .{ r, T, expected }),
        .@"union" => try @call(.always_inline, readUnion, .{ r, T, expected }),
        // .int => try @call(.always_inline, readInt, .{ r, T, expected }),
        .pointer => |ptr| switch (ptr.size) {
            // .slice => try readSlice(r, T, expected), // TODO
            else => @compileError("unsupported pointer type " ++ @tagName(ptr.size)),
        },
        else => @compileError("unsupported type " ++ @tagName(info)),
    };
}

fn unionCast(comptime Union: type, comptime val: anytype) Union {
    const T = @TypeOf(val);
    inline for (@typeInfo(Union).@"union".fields) |field| {
        if (maybeAs(field.type, val)) |v| return @unionInit(Union, field.name, v);
        if (maybeAs(field.type, &val)) |v| return @unionInit(Union, field.name, v);
    }
    @compileError("cannot cast '" ++ @typeName(T) ++ "' to type '" ++ @typeName(Union) ++ "'");
}

fn findAnyDecl(comptime Container: type, comptime search: []const []const u8) ?[]const u8 {
    // const info = @typeInfo(Container);
    const decls = std.meta.declarations(Container);
    for (search) |want|
        for (decls) |have|
            if (std.mem.eql(u8, want, have.name))
                return comptime want;
    return null;
}

fn hasAnyFn(comptime Sig: type, comptime Container: type, comptime allowed_names: [][]const u8) ?Sig {
    for (allowed_names) |name| {
        if (maybeHas(name, Sig, Container)) |sig| return sig;
    }
    return null;
}

fn getReturnTy(comptime Sig: anytype) ?type {
    const T = @TypeOf(Sig);
    const info = @typeInfo(if (T == type) Sig else T);
    return switch (info) {
        .@"fn" => |func| if (func.return_type) |R| switch (@typeInfo(R)) {
            .error_union => |eu| eu.payload,
            else => R,
        } else void,
        .pointer => |ptr| getReturnTy(ptr.child),
        else => blk: {
            @compileLog("type '" ++ @typeName(Sig) ++ "' is a '" ++ @tagName(info) ++ "', not a function");
            break :blk null;
        },
    };
}

fn maybeHas(comptime name: []const u8, comptime Sig: type, comptime val: anytype) ?Sig {
    const info = @typeInfo(val);
    switch (info) {
        .@"struct", .@"enum", .@"opaque" => return if (@hasDecl(val, name)) maybeAs(Sig, @field(val, name)) else null,
        else => {
            @compileLog("testing if [ " ++ name ++ ": " ++ @typeName(Sig) ++ " ] within " ++ @typeName(val));
            return maybeHas(name, Sig, @TypeOf(val));
        },
    }
}

fn maybeAs(comptime Sig: type, comptime val: anytype) ?Sig {
    return if (@TypeOf(val) == Sig) @as(Sig, val) else null;
}
