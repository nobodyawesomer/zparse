const std = @import("std");
const assert = std.debug.assert;

// Export Modules
pub const parsing = @import("parsing.zig");
pub const format = @import("format.zig");
pub const characters = @import("characters.zig");
pub const streams = @import("streams.zig");

// Export Types
pub const Parser = parsing.Parser;
pub const Matcher = parsing.Matcher;
pub const MatcherWith = parsing.MatcherWith;
pub const Chars = characters.Chars;
pub const Int = characters.Int;
pub const Stream = streams.Stream;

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
    const alloc = std.testing.allocator;
    const Rgb = struct {
        r: u8,
        g: u8,
        b: u8,

        const Self = @This();
        pub fn parse(p: *Parser) parsing.ParseError!Self {
            // try p.choice(.{
            //     parseShort,
            //     parseLong,
            // });
            return if (p.captureWith(Self, parseLong)) |ok| ok // chain
            else |_| if (p.captureWith(Self, parseShort)) |ok| ok // chain
            else |e| e;
        }
        pub fn parseShort(p: *Parser) parsing.ParseError!Self {
            var out: Self = undefined;
            try p.expect('#');
            out.r = try p.capture(Int(u8, .hexWidth(1)));
            out.g = try p.capture(Int(u8, .hexWidth(1)));
            out.b = try p.capture(Int(u8, .hexWidth(1)));
            return out;
        }
        pub fn parseLong(p: *Parser) parsing.ParseError!Self {
            var out: Self = undefined;
            try p.expect('#');
            out.r = try p.capture(Int(u8, .hexWidth(2)));
            out.g = try p.capture(Int(u8, .hexWidth(2)));
            out.b = try p.capture(Int(u8, .hexWidth(2)));
            return out;
        }
    };

    { // test 2 digits
        const expected: Rgb = .{ .r = 0x10, .g = 0x20, .b = 0x30 };
        const buf = try std.fmt.allocPrint(alloc, "#{[r]x:2}{[g]x:2}{[b]x:2}", expected);
        defer alloc.free(buf);
        try std.testing.expectEqualSlices(u8, "#102030", buf); // sanity: expected is good

        var p: Parser = .from(buf);
        // const actual: Rgb = try p.capture(Rgb); // failing rn, FIXME
        const actual: Rgb = try p.captureWith(Rgb, &Rgb.parse);

        try std.testing.expectEqualDeep(expected, actual);
    }

    {
        const expected: Rgb = .{ .r = 0xa, .g = 0xb, .b = 0xc };
        const buf = try std.fmt.allocPrint(alloc, "#{[r]x:1}{[g]x:1}{[b]x:1}", expected);
        defer alloc.free(buf);

        try std.testing.expectEqualSlices(u8, "#abc", buf); // sanity: expected is good

        var p: Parser = .from(buf);
        // const actual: Rgb = try p.capture(Rgb); // failing rn, FIXME
        const actual: Rgb = try p.captureWith(Rgb, &Rgb.parse);

        try std.testing.expectEqualDeep(expected, actual);
    }
}
