const std = @import("std");
const toml = @import("toml");

test "parse basic.toml fixture" {
    var parser = try toml.parseFile(std.testing.allocator, "test/basic.toml");
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const foo = table.keys.get("foo").?;
    try std.testing.expect(foo == .Table);

    const hi = foo.Table.keys.get("hi").?;
    try std.testing.expectEqualStrings("there", hi.String);
}

test "parse test.toml fixture" {
    var parser = try toml.parseFile(std.testing.allocator, "test/test.toml");
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const title = table.keys.get("title").?;
    try std.testing.expectEqualStrings("toml.zig test fixture", title.String);

    const owner = table.keys.get("owner").?.Table;
    try std.testing.expectEqualStrings("Tom", owner.keys.get("name").?.String);
    try std.testing.expectEqual(42, owner.keys.get("age").?.Integer);

    const database = table.keys.get("database").?.Table;
    const ports = database.keys.get("ports").?.Array;
    try std.testing.expectEqual(@as(usize, 3), ports.items.len);
    try std.testing.expectEqual(8000, ports.items[0].Integer);
    try std.testing.expectEqual(8001, ports.items[1].Integer);
    try std.testing.expectEqual(8002, ports.items[2].Integer);
    try std.testing.expect(database.keys.get("enabled").?.Boolean);
    try std.testing.expectApproxEqAbs(3.14159, database.keys.get("pi").?.Float, 1e-9);

    const products = table.keys.get("products").?;
    try std.testing.expect(products.isManyTables());
    try std.testing.expectEqual(@as(usize, 2), products.ManyTables.items.len);

    const hammer = products.ManyTables.items[0];
    try std.testing.expectEqualStrings("Hammer", hammer.keys.get("name").?.String);
    try std.testing.expectEqual(738594937, hammer.keys.get("sku").?.Integer);

    const nail = products.ManyTables.items[1];
    try std.testing.expectEqualStrings("Nail", nail.keys.get("name").?.String);
    try std.testing.expectEqualStrings("gray", nail.keys.get("color").?.String);
}

test "parse example.toml fixture" {
    var parser = try toml.parseFile(std.testing.allocator, "test/example.toml");
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    try std.testing.expectEqual(42, table.keys.get("int").?.Integer);
    try std.testing.expectEqual(-17, table.keys.get("negint").?.Integer);
    try std.testing.expectEqual(0xDEADBEEF, table.keys.get("hex").?.Integer);
    try std.testing.expectEqual(0o755, table.keys.get("oct").?.Integer);
    try std.testing.expectEqual(0b1010, table.keys.get("bin").?.Integer);
    try std.testing.expectApproxEqAbs(6.28, table.keys.get("float").?.Float, 1e-9);
    try std.testing.expect(table.keys.get("bool_t").?.Boolean);
    try std.testing.expect(!table.keys.get("bool_f").?.Boolean);
    try std.testing.expectEqualStrings("hello", table.keys.get("string").?.String);

    const array = table.keys.get("array").?.Array;
    try std.testing.expectEqual(@as(usize, 3), array.items.len);

    const c = table.keys.get("a").?.Table.keys.get("b").?.Table.keys.get("c").?.Table;
    try std.testing.expectEqualStrings("deep", c.keys.get("dotted").?.Table.keys.get("value").?.String);

    const fruit = table.keys.get("fruit").?;
    try std.testing.expect(fruit.isManyTables());
    try std.testing.expectEqual(@as(usize, 2), fruit.ManyTables.items.len);
    try std.testing.expectEqualStrings("apple", fruit.ManyTables.items[0].keys.get("name").?.String);
    try std.testing.expectEqualStrings("banana", fruit.ManyTables.items[1].keys.get("name").?.String);

    const point = table.keys.get("inline").?.Table.keys.get("point").?.Table;
    try std.testing.expectEqual(1, point.keys.get("x").?.Integer);
    try std.testing.expectEqual(2, point.keys.get("y").?.Integer);
}

fn expectParseError(expected: anyerror, contents: []const u8) !void {
    var parser = try toml.parseContents(std.testing.allocator, contents);
    defer parser.deinit();

    const table = parser.parse() catch |err| {
        try std.testing.expectEqual(expected, err);
        return;
    };
    defer table.deinit();
    return error.expected_parse_failure;
}

test "duplicate key is rejected" {
    try expectParseError(error.key_already_exists, "foo=1\nfoo=2\n");
}

test "missing equals is rejected" {
    try expectParseError(error.expected_equals, "foo 123\n");
}

test "unclosed string is rejected" {
    try expectParseError(error.unexpected_eof, "foo=\"bar\n");
}

test "scalar values can be followed immediately by comments" {
    var parser = try toml.parseContents(std.testing.allocator,
        \\foo=1# integer
        \\bar=true# boolean
        \\baz=1.5# float
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    try std.testing.expectEqual(1, table.keys.get("foo").?.Integer);
    try std.testing.expect(table.keys.get("bar").?.Boolean);
    try std.testing.expectApproxEqAbs(1.5, table.keys.get("baz").?.Float, 1e-9);
}

test "integer bounds are parsed without overflow" {
    var parser = try toml.parseContents(std.testing.allocator,
        \\min=-9223372036854775808
        \\max=9223372036854775807
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    try std.testing.expectEqual(std.math.minInt(i64), table.keys.get("min").?.Integer);
    try std.testing.expectEqual(std.math.maxInt(i64), table.keys.get("max").?.Integer);
}

test "out-of-range integers are rejected" {
    try expectParseError(error.invalid_value, "foo=9223372036854775808\n");
    try expectParseError(error.invalid_value, "foo=-9223372036854775809\n");
}

test "malformed floats are rejected" {
    try expectParseError(error.invalid_value, "foo=.\n");
    try expectParseError(error.expected_newline, "foo=3..14\n");
    try expectParseError(error.expected_newline, "foo=3.14.15\n");
}

test "literal newlines in strings are rejected" {
    try expectParseError(error.unexpected_newline, "foo=\"bar\nbaz\"\n");
}

test "value and table type conflicts return errors" {
    try expectParseError(error.expected_table_of_one, "foo=1\nfoo.bar=2\n");
    try expectParseError(error.malformed_table, "foo=1\n[foo.bar]\n");
}

test "table headers require a line ending" {
    try expectParseError(error.expected_newline, "[foo] bar=1\n");
    try expectParseError(error.expected_newline, "[[foo]] bar=1\n");

    var parser = try toml.parseContents(std.testing.allocator, "[foo] # comment\r\nbar=1\r\n");
    defer parser.deinit();
    const table = try parser.parse();
    defer table.deinit();
    try std.testing.expectEqual(1, table.keys.get("foo").?.Table.keys.get("bar").?.Integer);
}

test "inline tables reject trailing commas" {
    try expectParseError(error.expected_identifier, "foo={bar=1,}\n");
}

test "failed nested values release all allocations" {
    try expectParseError(error.expected_closing_brace, "foo=[{bar=1}, {baz=2}\n");
    try expectParseError(error.key_already_exists, "foo={bar=1, bar=2}\n");
    try expectParseError(error.expected_equals, "foo.bar 1\n");
}

test "duplicate insertion preserves the original value" {
    const table = try toml.Table.create(std.testing.allocator, "");
    defer table.deinit();

    try table.addKey(.{ .Ident = "foo" }, .{ .Integer = 1 });
    try std.testing.expectError(error.key_already_exists, table.addKey(.{ .Ident = "foo" }, .{ .Integer = 2 }));
    try std.testing.expectEqual(1, table.keys.get("foo").?.Integer);

    var empty_key = toml.Key{ .DottedIdent = .empty };
    defer empty_key.deinit(std.testing.allocator);
    try std.testing.expectError(error.invalid_key, table.addKey(empty_key, .{ .Integer = 3 }));
}

test "array of tables via string" {
    var parser = try toml.parseContents(std.testing.allocator,
        \\[[foo]]
        \\bar = "hi"
        \\[[foo]]
        \\bar = "test"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const foo = table.keys.get("foo").?;
    try std.testing.expect(foo.isManyTables());
    try std.testing.expectEqual(@as(usize, 2), foo.ManyTables.items.len);

    const one = foo.ManyTables.items[0];
    try std.testing.expectEqualStrings("hi", one.keys.get("bar").?.String);

    const two = foo.ManyTables.items[1];
    try std.testing.expectEqualStrings("test", two.keys.get("bar").?.String);
}
