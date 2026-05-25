const std = @import("std");
const Reader = std.Io.Reader;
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
            else => @compileError("invalid Match type " ++ @typeName(val)),
        }
    }

    pub fn expectByte(self: *Parser, comptime byte: u8) Error!void {
        const char = try self.r.peekByte();
        if (char != byte) return Error.NoMatchFound;
        self.r.toss(1);
    }

    /// Extracts a zero-copy capture from the Parser. See `Matcher` for valid types.
    ///
    /// Objects returned are tied to the lifetime of the Parser's underlying buffer. For an allocating version, see `captureAlloc`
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
        const mark = self.save();
        errdefer self.restore(mark);
        return switch (@TypeOf(Fn)) { // static dispatch!
            fn (*Parser, *T) Error!void => try @call(.auto, Fn, .{ self, val }),
            fn (*Reader, *T) Error!void => try @call(.auto, Fn, .{ &self.r, val }),
            *const fn (*Parser, *T) Error!void => try @call(.auto, Fn, .{ self, val }),
            *const fn (*Reader, *T) Error!void => try @call(.auto, Fn, .{ &self.r, val }),
            else => @compileError("Fn type " ++ @typeName(Fn) ++ " is not a valid pattern for " ++ @typeName(T)),
        };
    }

    pub fn takeWhile(self: *Parser, pred: *const fn (u8) bool) Error![]u8 {
        return try readPred(&self.r, pred);
    }

    /// Creates an owned capture from the Parser. `Match` must be a type with a `parseAlloc` function.
    ///
    /// The `parseAlloc` function must match one of the following signatures:
    /// - `fn (*Parser, std.mem.Allocator) Error!Match`
    /// - `fn (*Reader, std.mem.Allocator) Error!Match`
    pub fn captureAlloc(self: *Parser, comptime T: type, alloc: std.mem.Allocator) Error!Capture(T) {
        // const M = Matcher(T, undefined);
        // return try M.parseAlloc(self, alloc);
        return try @call(.always_inline, captureAllocWith, .{ self, T, undefined, alloc });
    }

    /// Extracts a zero-copy capture of a `T` from `self` using parseAlloc function `Fn`.
    ///
    /// `Fn` must be coercible to `MatcherFn(T)` with a valid `parseAlloc`. See `MatcherFn` for more info.
    pub fn captureAllocWith(self: *Parser, comptime T: type, comptime Fn: anytype, alloc: std.mem.Allocator) Error!T {
        const M = Matcher(T, @as(MatcherFn(T), Fn));
        const mark = self.save();
        errdefer self.restore(mark);
        return try M.parseAlloc(self, alloc);
    }

    // TODO design... how to determine return type? input type? "captureChoice"?
    // or fold this into parsing as a straight union?
    pub fn choice(self: *Parser, comptime val: anytype) Error!void {
        _ = self;
        _ = val;
        @panic("todo");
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
        const parseDecl = findAnyDecl(T, .{
            "parse",
            "deserialize",
            "read",
        }) orelse break :blk null;
        const Fn = @field(T, parseDecl);
        const R = getReturnTy(Fn) orelse break :blk null;
        break :blk .{ Fn, R };
    } orelse @compileError("type " ++ @typeName(T) ++ " is not Pattern-compatible. add a 'parse' function.");
    // TODO handle *const fn.
    // TODO handle predicates with takeWhile.
    // TODO handle literals? no, use combinator...
    // TODO handle unions? with readUnion?
    return struct {
        const Out: type = Output;
        const Err: type = Parser.Error;

        pub fn consume(p: *Parser) Err!Out {
            return switch (@TypeOf(Fn)) { // static dispatch!
                fn (*Parser) Err!T => try @call(.auto, Fn, .{p}),
                fn (*Reader) Err!T => try @call(.auto, Fn, .{&p.r}),
                *const fn (*Parser) Err!T => try @call(.auto, Fn, .{p}),
                *const fn (*Reader) Err!T => try @call(.auto, Fn, .{&p.r}),
                else => @compileError("Fn type " ++ @typeName(Fn) ++ " is not a valid pattern for " ++ @typeName(T)),
            };
        }

        pub fn discard(p: *Parser) Err!void {
            _ = try consume(p);
        }

        // pub fn match(buf: []u8) ?Out {}

        pub fn matchInto(p: *Parser, stream: *Stream(Out)) Err!void {
            var out = stream.reserve(1);
            out[0] = try consume(p);
            stream.commit(1);
        }
    };
}

/// Adapter type for a `T` to achieve static dispatch from a single api.
///
/// Returns `T` itself if it is already a `Matcher`-compatible, or else searches using `MatcherFn(T).fromContainer`.
/// A `Matcher(T)` has two guaranteed fields for usage:
/// - a
///
/// See `MatcherFn(T).fromContainer` for all declaration checks.
pub fn Matcher(comptime T: type) type {
    if (maybeCaptures(T)) |_| return T;
    return MatcherWith(T, .fromContainer(T));
}

/// Returns `T.Result` if `T` is a valid `Matcher`.
pub fn maybeCaptures(comptime T: type) ?type {
    const Result = if (@hasDecl(T, "Result") and @TypeOf(T.Result) == type) T.Result else return null;
    const parseFn = if (@hasDecl(T, "parse")) @TypeOf(T.parse) else return null;
    if (parseFn != fn (*Parser) ParseError!Result) return null;
    return Result;
}

/// Adapter type for parsing an `Out` based on the provided `Fn`.
///
/// The `parse` function will have signature `fn(*Parser) ParseError!Out`.
///
/// `Fn` is typically a function such as `fn(*Parser) ParseError!T`. See `MatcherFn` for more options.
pub fn MatcherWith(comptime Out: type, comptime Fn: MatcherFn(Out)) type {
    if (std.meta.activeTag(Fn) == .pred and Out != []u8) @compileError("predicate matchers must output []u8");
    return struct {
        pub const Result = Out;
        pub inline fn parse(p: *Parser) ParseError!Result {
            switch (Fn) {
                .parse => |f| return try f.*(p),
                .parseInto => |f| {
                    const out: Result = undefined;
                    try f.*(p, &out);
                    return out;
                },
                .read => |f| return try f.*(&p.r),
                .readInto => |f| {
                    const out: Result = undefined;
                    try f.*(&p.r, &out);
                    return out;
                },
                .pred => |pred| return try readPred(&p.r, pred),
                .format => |str| {
                    const out: Result = undefined;
                    _ = try formating.readFmt(&p.r, str, &out);
                    return out;
                },
                else => |t| @compileError("cannot create parse function from MatcherFn type " ++ @tagName(t)),
            }
        }
        pub inline fn parseAlloc(p: *Parser, alloc: std.mem.Allocator) ParseError!*Result {
            switch (Fn) {
                .parseAlloc => |f| return try f.*(p, alloc),
                .readAlloc => |f| return try f.*(&p.r, alloc),
                .parseInto => |f| {
                    const out = try alloc.create(Result);
                    try f.*(p, out);
                    return out;
                },
                .readInto => |f| {
                    const out = try alloc.create(Result);
                    try f.*(&p.r, out);
                    return out;
                },
                .format => |str| {
                    const out = try alloc.create(Result);
                    _ = try formating.readFmt(&p.r, str, out);
                    return out;
                },
                else => |t| @compileError("cannot create parseAlloc function from MatcherFn type " ++ @tagName(t)),
            }
        }
    };
}

test Matcher {
    // TODO
}

/// Accepted methods of matching and parsing, for initializing a `Matcher`.
pub fn MatcherFn(comptime T: type) type {
    return union(enum) {
        /// Zero-copy parse and output a `T`, borrowing from the parse buffer.
        parse: *const fn (*Parser) ParseError!T,
        /// Parse into a provided `T`.
        parseInto: *const fn (*Parser, *T) ParseError!void,
        /// Zero-copy read and output a `T`, borrowing from the reader buffer.
        read: *const fn (*Reader) ParseError!T,
        /// Read into a provided `T`.
        readInto: *const fn (*Reader, *T) ParseError!void,
        /// Greedily match bytes as long as they satisfy the predicate. `T` must be `[]u8`.
        pred: *const fn (u8) bool,

        /// Parse and output an allocated `T`. Result is owned and must not be dependent on the parse buffer.
        parseAlloc: *const fn (*Parser, std.mem.Allocator) ParseError!*T,
        /// Read and output an allocated `T`. Result is owned and must not be dependent on the parse buffer.
        readAlloc: *const fn (*Reader, std.mem.Allocator) ParseError!*T,

        /// Matches according to this format. See `format.zig` module.
        format: []const u8,
        // /// Visitor pattern.
        // visitParser: *const fn(*T, *Parser) ParseError!void,
        // visitReader: *const fn(*T, *Reader) ParseError!void,

        pub const Self = @This();

        /// Wrap the value as a MatcherFn(T).
        pub fn from(comptime value: anytype) Self {
            return comptime unionCast(Self, value);
        }

        /// Find a `MatcherFn` from within the `Container`.
        pub fn fromContainer(comptime Container: type) Self {
            comptime {
                if (fromDecl(Container, "parse", .parse)) |r| return r;
                if (fromDecl(Container, "parseInto", .parseInto)) |r| return r;
                if (fromDecl(Container, "parse", .read)) |r| return r;
                if (fromDecl(Container, "parseInto", .readInto)) |r| return r;

                if (fromDecl(Container, "deserialize", .parse)) |r| return r;
                if (fromDecl(Container, "deserializeInto", .parseInto)) |r| return r;
                if (fromDecl(Container, "deserialize", .read)) |r| return r;
                if (fromDecl(Container, "deserializeInto", .readInto)) |r| return r;

                if (fromDecl(Container, "contains", .pred)) |r| return r;
                if (fromDecl(Container, "has", .pred)) |r| return r;
                if (fromDecl(Container, "allow", .pred)) |r| return r;
                if (fromDecl(Container, "pred", .pred)) |r| return r;
                if (fromDecl(Container, "predicate", .pred)) |r| return r;

                @compileError("no parsing method found for type " ++ @typeName(Container));
            }
        }

        /// Matcher for an exact sequence of bytes. Only valid for `T == []u8`.
        pub fn exact(comptime match: []const u8) Self {
            return ExactMatcherFn(match);
        }

        /// Creates a matcher according to this format. See `format.zig` module.
        pub fn fmt(comptime format: []const u8) Self {
            return .{ .format = format };
        }

        /// Attempts to create a `MatcherFn(T)` of type `tag` from a `Container`'s decl named `name`.
        pub fn fromDecl(comptime Container: type, comptime name: []const u8, comptime tag: @EnumLiteral()) ?Self {
            return if (maybeHas(name, @FieldType(Self, @tagName(tag)), Container)) |f|
                @unionInit(Self, @tagName(tag), &f)
            else
                null;
        }
    };
}

pub fn ExactMatcherFn(comptime match: []const u8) MatcherFn([]u8) {
    const M = struct {
        pub fn parse(p: *Parser) ParseError![]u8 {
            return try @call(.always_inline, readExact, .{ &p.r, match });
        }
    };
    return .{ .parse = &M.parse };
}

// pub fn readInt(r: *Reader, comptime T: type, expected: *T) Error![]u8 {
//     const int = @typeInfo(T).int;

// }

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
            if (want == have.name)
                return comptime want;
    return null;
}

fn hasAnyFn(comptime Sig: type, comptime Container: type, comptime allowed_names: [][]const u8) ?Sig {
    for (allowed_names) |name| {
        if (maybeHas(name, Sig, Container)) |sig| return sig;
    }
    return null;
}

fn getReturnTy(comptime Sig: type) ?type {
    const info = @typeInfo(Sig);
    return switch (info) {
        .@"fn" => |func| if (func.return_type) |R| switch (@typeInfo(R)) {
            .error_union => |eu| eu.payload,
            else => R,
        } else void,
        .pointer => |ptr| getReturnTy(ptr.child),
        else => null,
        // @compileError("type " ++ @typeName(Sig) ++ " is not a function"),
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
