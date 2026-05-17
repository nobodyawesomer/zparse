# `zparse`: a zig parser

A comptime generated, typed PEG-style parser.

## Goals:

1. Easy composition of parsing types, to act as a parsing combinator.
2. Idiomatic helpers for deserialization / capturing one's types in custom formats.
3. Ability to create a general deserializer for all types, using PEG-style rules.
4. Flexible interface to be built upon by other types which need more rich parsing output-types (ie. DSLs, etc.).
