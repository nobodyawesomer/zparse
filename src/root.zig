const std = @import("std");
const assert = std.debug.assert;

// Export Modules
pub const parser = @import("parser.zig");
pub const format = @import("format.zig");
pub const characters = @import("characters.zig");

// Export Types
pub const Parser = parser.Parser;
pub const Matcher = parser.Matcher;
pub const MatcherWith = parser.MatcherWith;
pub const Chars = characters.Chars;
pub const Int = characters.Int;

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

// test "basic usage with fmt" {
//     const Ident = Chars("{alpha}{word:+}");
//     const Tag = struct {
//         name: Ident,
//         inner: []u8,

//         pub const parse = MatcherWith(@This(), .fmt("<{[name]f}>{[inner]s}</{[name]f}>")).parse;
//     };

//     const string = "<div>hello123</div>";
//     var p: Parser = .from(string);
//     const tag = try Tag.parse(&p);

//     try std.testing.expectEqualSlices(u8, "div", tag.name.value);
//     try std.testing.expectEqualSlices(u8, "hello123", tag.inner);
// }

test "manual parse" {
    const Rgb = struct {
        r: u8,
        g: u8,
        b: u8,

        const Self = @This();
        pub fn parse(p: *Parser) parser.ParseError!Self {
            const out: Self = undefined;
            try p.choice(.{
                parseShort,
                parseLong,
            });
            return out;
        }
        pub fn parseShort(p: *Parser) parser.Error!Self {
            const out: Self = undefined;
            try p.expect('#');
            out.r = p.capture(Int(u8, .hexWidth(1)));
            out.g = p.capture(Int(u8, .hexWidth(1)));
            out.b = p.capture(Int(u8, .hexWidth(1)));
            return out;
        }
        pub fn parseLong(p: *Parser) parser.Error!Self {
            const out: Self = undefined;
            try p.expect('#');
            out.r = p.capture(Int(u8, .hexWidth(2)));
            out.g = p.capture(Int(u8, .hexWidth(2)));
            out.b = p.capture(Int(u8, .hexWidth(2)));
            return out;
        }
    };

    const expected: Rgb = .{ .r = 0x10, .g = 0x20, .b = 0x30 };
    const buf = try std.fmt.allocPrint(std.testing.allocator, "#{[r]x:2}{[g]x:2}{[b]x:2}", expected);

    try std.testing.expectEqualSlices(u8, "#102030", buf);

    var p: Parser = .from(buf);
    const actual: Rgb = p.capture(Rgb);

    try std.testing.expectEqualDeep(expected, actual);
}
