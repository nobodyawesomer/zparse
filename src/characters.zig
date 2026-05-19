//! Parser primitives based on ascii characters

const std = @import("std");
const Reader = std.Io.Reader;
const assert = std.debug.assert;

const format = @import("format.zig");
const Parser = @import("parsing.zig").Parser;

/// Generate a Parser based on a certain format-string. Parses to `[]u8`.
pub fn Chars(comptime fmt: []const u8) type {
    return struct {
        value: []u8,

        pub const Self = @This();
        pub fn bytes(self: Self) []u8 {
            return self.value;
        }
        pub fn parse(r: *Reader) Parser.Error!Self {
            return .{ .value = try format.readFmt(r, fmt, .{}) };
        }
    };
}

pub const IntOptions = struct {
    base: usize = 10,
    digits: []const u8 = "0123456789",
    min_width: ?usize = 1,
    max_width: ?usize = null,

    pub const default: IntOptions = .{};
    pub const hex: IntOptions = .{
        .base = 16,
        .digits = "0123456789abcdef",
    };
    pub const hex_upper: IntOptions = .{
        .base = 16,
        .digits = "0123456789ABCDEF",
    };

    pub fn width(comptime N: usize) IntOptions {
        return IntOptions.default
            .set(.min_width, N)
            .set(.max_width, N);
    }

    pub fn hexWidth(comptime N: usize) IntOptions {
        return IntOptions.hex
            .set(.min_width, N)
            .set(.max_width, N);
    }

    fn set(comptime self: IntOptions, opt: @EnumLiteral(), val: anytype) IntOptions {
        comptime {
            var out = self;
            @field(out, @tagName(opt)) = val;
            return out;
        }
    }
};

pub fn Int(comptime I: type, comptime options: IntOptions) type {
    const int = switch (@typeInfo(I)) {
        .int => |i| i,
        else => @compileError("I must be an int"),
    };
    comptime assert(int.signedness == .unsigned); // NOT YET IMPLEMENTED

    comptime assert(options.digits.len == options.base);
    const max_width = options.max_width orelse
        std.math.log(usize, options.base, std.math.maxInt(I) + 1); // do we just clamp max_width?
    comptime assert(std.math.pow(usize, options.base, max_width) - 1 <= std.math.maxInt(I)); // width not representable in I!
    return struct {
        pub const Result = I;
        pub fn parse(p: *Parser) Parser.Error!I {
            var out: I = 0;
            var width: usize = 0; // num digits parsed
            while (p.captureWith(u8, parseDigit)) |digit| {
                out += digit;
                width += 1;
                if (width >= max_width) break; // stop when hit max
                out *= options.base;
            } else |err| {
                if (options.min_width) |min|
                    if (width < min) return err; // not long enough before fail!
            }
            return out;
        }

        fn parseDigit(p: *Parser) Parser.Error!I {
            const c = try p.r.takeByte();
            comptime assert(options.base <= std.math.maxInt(I));
            return if (std.mem.findScalar(u8, options.digits, c)) |i|
                @as(I, @intCast(i)) // max(i) == digits.len aka base, must fit in I
            else
                Parser.Error.NoMatchFound;
        }
    };
}

// TODO[OPT] change to table-of-bitflags based.

pub fn Any(comptime of: anytype) type {
    const s = @typeInfo(@TypeOf(of)).@"struct";
    return struct {
        pub inline fn has(char: u8) bool {
            inline for (s.fields) |field| {
                comptime assert(field.type == type);
                comptime assert(std.meta.hasFn(field.type, "has"));
                if (!@field(of, field.name).has(char)) return false;
                // TODO add comptime []const u8
            }
            return true;
        }
    };
}

pub const AlphaLower = struct {
    pub inline fn has(char: u8) bool {
        return (char >= 'a' and char <= 'z');
    }
};

pub const AlphaUpper = struct {
    pub inline fn has(char: u8) bool {
        return (char >= 'A' and char <= 'Z');
    }
};

// pub const Alpha = struct {
//     pub inline fn has(char: u8) bool {
//         return AlphaLower.has(char) or AlphaUpper.has(char);
//     }
// };
pub const Alpha = Any(.{ AlphaLower, AlphaUpper });

pub const Num = struct {
    pub inline fn has(char: u8) bool {
        return (char >= '0' and char <= '9');
    }
};
pub const Digit = Num;

// pub const Alphanum = struct {
//     pub inline fn has(char: u8) bool {
//         return Num.has(char) or Alpha.has(char);
//     }
// };
pub const Alphanum = Any(.{ Alpha, Num });

pub const Word = struct {
    pub inline fn has(char: u8) bool {
        return Alphanum.has(char) or char == '_';
    }
};
