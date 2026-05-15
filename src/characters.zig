const std = @import("std");
const Reader = std.Io.Reader;
const assert = std.debug.assert;

const format = @import("format.zig");
const ParseError = @import("parser.zig").Error;

/// Generate a Parser based on a certain format-string. Parses to `[]u8`.
pub fn Chars(comptime fmt: []const u8) type {
    return struct {
        value: []u8,

        pub const Self = @This();
        pub fn bytes(self: Self) []u8 {
            return self.value;
        }
        pub fn parse(r: *Reader) ParseError!Self {
            return .{ .value = try format.readFmt(r, fmt, .{}) };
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
