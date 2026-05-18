const std = @import("std");
const Reader = std.Io.Reader;
const assert = std.debug.assert;

const prs = @import("parsing.zig");
const ParseError = prs.ParseError;
const Quantifier = @import("root.zig").Quantifier;

pub const Placeholder = struct {
    capture: std.fmt.Specifier = .none,
    specifiers: []const u8,
    quantifier: Quantifier = .one,

    pub fn parse(comptime bytes: []const u8) Placeholder {
        var parser: std.fmt.Parser = .{ .bytes = bytes, .i = 0 };
        const capture = parser.specifier() catch |err| @compileError(@errorName(err));
        const specifiers = parser.until(':');
        if (parser.char()) |b| {
            if (b != ':') @compileError("expected : or }, found '" ++ &[1]u8{b} ++ "'");
        }

        const quantifier_spec = parser.specifier() catch |err| @compileError(@errorName(err));
        const quantifier: Quantifier = switch (quantifier_spec) {
            .none => .one, // default to exactly 1
            .number => |n| .exact{n},
            .named => |spec| blk: {
                if (spec.len == 1) {
                    if (spec[0] == '+') break :blk .some{ .greedy = true };
                    if (spec[0] == '*') break :blk .many{ .greedy = true };
                }
                // TODO
                @panic("todo!");
            },
        };

        return .{
            .capture = capture,
            .specifiers = specifiers,
            .quantifier = quantifier,
        };
    }
};

/// Read into a certain type based on a format-string. This is adapted from `std.Io.Writer.print` with a few important changes.
///
/// The format-string may contain placeholders of the format: `{[capture][specifier]:[quantifier]}`.
///
/// The `capture` must be either numeric or an `[identifier]` referring to a field name of `args`, in square brackets. If the argument is omitted,
/// then it will be parsed according to the specifier, but not captured.
///
/// The `specifier` determines how the capture is parsed. It has several options:
/// - `s`: for `[]u8`, allowing the parser to capture characters greedily. This corresponds to regex's `[^]`. May not be composed.
/// - In addition, when parsing a `[]u8`, there are special character-classes, found in the `characters` module.
/// - `f`: for a type T, delegates to a `parse` method of signature `fn(*std.Io.Reader) ParseError!T`. Must be a named capture, and may not be composed.
/// (TODO LATER)
/// - `?`: for optionals, include it only if
/// - `t`: for enums, initialize from tag name. for tagged unions...
pub fn readFmt(r: *Reader, comptime fmt: []const u8, args: anytype) ParseError![]u8 {
    const ArgsType = @TypeOf(args);
    const args_type_info = @typeInfo(ArgsType);
    if (args_type_info != .@"struct") {
        @compileError("expected tuple or struct argument, found " ++ @typeName(ArgsType));
    }

    const fields_info = args_type_info.@"struct".fields;
    const max_format_args = @typeInfo(std.fmt.ArgSetType).int.bits;
    if (fields_info.len > max_format_args) {
        @compileError("32 arguments max are supported per format call");
    }

    const mark = r.seek;
    errdefer r.seek = mark;

    @setEvalBranchQuota(@as(comptime_int, fmt.len) * 1000); // NOTE: We're upcasting as 16-bit usize overflows.
    comptime var arg_state: std.fmt.ArgState = .{ .args_len = fields_info.len };
    comptime var i = 0;
    comptime var literal: []const u8 = "";
    inline while (true) {
        const start_index = i;

        inline while (i < fmt.len) : (i += 1) {
            switch (fmt[i]) {
                '{', '}' => break,
                else => {},
            }
        }

        comptime var end_index = i;
        comptime var unescape_brace = false;

        // Handle {{ and }}, those are un-escaped as single braces
        if (i + 1 < fmt.len and fmt[i + 1] == fmt[i]) {
            unescape_brace = true;
            // Make the first brace part of the literal...
            end_index += 1;
            // ...and skip both
            i += 2;
        }

        literal = literal ++ fmt[start_index..end_index];

        // We've already skipped the other brace, restart the loop
        if (unescape_brace) continue;

        // Read in to match literal
        if (literal.len != 0) {
            // TODO allow for inf whitespace
            _ = try prs.readExact(r, literal); // <-- READ
            literal = "";
        }

        if (i >= fmt.len) break;

        if (fmt[i] == '}') {
            @compileError("missing opening {");
        }

        // Get past the {
        comptime assert(fmt[i] == '{');
        i += 1;

        const fmt_begin = i;
        // Find the closing brace
        inline while (i < fmt.len and fmt[i] != '}') : (i += 1) {}
        const fmt_end = i;

        if (i >= fmt.len) {
            @compileError("missing closing }");
        }

        // Get past the }
        comptime assert(fmt[i] == '}');
        i += 1;

        const placeholder_array = fmt[fmt_begin..fmt_end].*;
        const placeholder = comptime Placeholder.parse(&placeholder_array);
        const arg_pos = comptime switch (placeholder.arg) {
            .none => null, // TODO send to "discard" arg
            .number => |pos| pos,
            .named => |arg_name| std.meta.fieldIndex(ArgsType, arg_name) orelse
                @compileError("no argument with name '" ++ arg_name ++ "'"),
        };

        const arg_to_read = comptime arg_state.nextArg(arg_pos) orelse
            @compileError("too few arguments");

        _ = try readValue(
            r,
            placeholder,
            @field(args, fields_info[arg_to_read].name),
            std.options.fmt_max_depth,
        ); // <-- READ
    }

    if (comptime arg_state.hasUnusedArgs()) {
        const missing_count = arg_state.args_len - @popCount(arg_state.used_args);
        switch (missing_count) {
            0 => unreachable,
            1 => @compileError("unused argument in '" ++ fmt ++ "'"),
            else => @compileError(std.fmt.comptimePrint("{d}", .{missing_count}) ++ " unused arguments in '" ++ fmt ++ "'"),
        }
    }

    return r.buffer[mark..r.seek];
}

pub fn readValue(r: *std.Io.Reader, comptime placeholder: Placeholder, value: anytype, max_depth: usize) ParseError![]u8 {
    // TODO consider value... should it be a *anyopaque? Verify it's type *T?
    _ = r;
    _ = placeholder;
    _ = value;
    _ = max_depth;
    @panic("todo");
}
