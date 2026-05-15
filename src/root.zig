const std = @import("std");
const assert = std.debug.assert;

pub const parser = @import("parser.zig");
pub const format = @import("format.zig");
pub const characters = @import("characters.zig");

pub const Quantifier = struct {
    min: usize = 1,
    max: ?usize = 1,
    greedy: bool = true,

    pub fn exact(n: usize) Quantifier {
        return .{ .min = n, .max = n };
    }
    pub fn range(min: usize, max: usize) Quantifier {
        return .{ .min = min, .max = max };
    }
    pub const one: Quantifier = .exact(1);
    pub const maybe: Quantifier = .{ .min = 0, .max = 1, .greedy = true }; // regex ?
    pub const some: Quantifier = .{ .min = 1, .max = null, .greedy = true }; // regex +
    pub const many: Quantifier = .{ .min = 0, .max = null, .greedy = true }; // regex *
};

pub fn ParserFmt(comptime T: type, comptime fmt: []const u8) type {
    return struct {
        value: T,
        const Self = @This();
        pub fn parse(r: *std.Io.Reader) parser.Error!Self {
            var out: T = undefined;
            _ = try format.readFmt(r, fmt, &out);
            return .{ .value = out };
        }
    };
}

test "basic usage" {
    const Chars = characters.Chars;
    const Ident = Chars("{alpha}{word:+}");
    const Tag = struct {
        name: Ident,
        inner: []u8,

        pub const parse = ParserFmt(@This(), "<{[name]f}>{[inner]s}</{[name]f}>").parse;
    };

    const string = "<div>hello123</div>";
    const tag = try Tag.parse(.fixed(string));

    std.testing.expectEqualSlices(u8, "div", tag.value.name.value);
    std.testing.expectEqualSlices(u8, "hello123", tag.value.inner);
}
