const std = @import("std");
const assert = std.debug.assert;
const fmt = std.fmt;

const DottedIdentifier = std.ArrayList([]const u8);

pub const Key = union(enum) {
    None,
    DottedIdent: DottedIdentifier,
    Ident: []const u8,

    pub fn deinit(key: *Key, allocator: std.mem.Allocator) void {
        if (key.* == .DottedIdent) {
            key.DottedIdent.deinit(allocator);
        }
    }
};

pub const DynamicArray = std.ArrayList(Value);
pub const TableArray = std.ArrayList(*Table);

pub const Value = union(enum) {
    None,
    String: []const u8,
    Boolean: bool,
    Integer: i64,
    Float: f64,
    Array: DynamicArray,
    Table: *Table,
    ManyTables: TableArray,

    pub fn isTable(self: Value) bool {
        return self == .Table;
    }

    pub fn isManyTables(self: Value) bool {
        return self == .ManyTables;
    }

    pub fn deinit(self: *Value, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .Array => |*array| {
                for (array.items) |*item| {
                    item.deinit(allocator);
                }
                array.deinit(allocator);
            },
            .Table => |table| {
                table.deinit();
            },
            .ManyTables => |*tables| {
                for (tables.items) |table| {
                    table.deinit();
                }
                tables.deinit(allocator);
            },
            else => {},
        }
    }
};

pub const Table = struct {
    const Self = @This();

    const Error = error{ table_is_one, key_already_exists, expected_table_of_one, invalid_key };
    const KeyMap = std.StringHashMap(Value);

    keys: KeyMap,
    name: []const u8,

    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, name: []const u8) Self {
        return Self{
            .keys = KeyMap.init(allocator),
            .name = name,
            .allocator = allocator,
        };
    }

    pub fn create(allocator: std.mem.Allocator, name: []const u8) !*Self {
        const result = try allocator.create(Table);
        result.* = Table.init(allocator, name);
        return result;
    }

    /// Cleans up the table's keys and its children
    pub fn deinit(self: *Self) void {
        var it = self.keys.iterator();
        while (it.next()) |node| {
            node.value_ptr.*.deinit(self.allocator);
        }
        self.keys.deinit();
        self.allocator.destroy(self);
    }

    pub fn addKey(self: *Self, key: Key, value: Value) !void {
        switch (key) {
            Key.None => return,
            Key.Ident => |name| {
                const result = try self.keys.getOrPut(name);
                if (result.found_existing) {
                    return Self.Error.key_already_exists;
                }
                result.value_ptr.* = value;
            },
            Key.DottedIdent => |dotted| {
                if (dotted.items.len == 0) {
                    return Self.Error.invalid_key;
                }

                var current_table: *Table = self;
                for (dotted.items[0 .. dotted.items.len - 1]) |name| {
                    const result = try current_table.keys.getOrPut(name);
                    if (result.found_existing) {
                        switch (result.value_ptr.*) {
                            .Table => |table| current_table = table,
                            else => return Self.Error.expected_table_of_one,
                        }
                    } else {
                        const table = Table.create(self.allocator, name) catch |err| {
                            current_table.keys.removeByPtr(result.key_ptr);
                            return err;
                        };
                        result.value_ptr.* = Value{ .Table = table };
                        current_table = table;
                    }
                }

                const result = try current_table.keys.getOrPut(dotted.items[dotted.items.len - 1]);
                if (result.found_existing) {
                    return Self.Error.key_already_exists;
                }
                result.value_ptr.* = value;
            },
        }
    }

    pub fn addTable(self: *Self, table: *Table) !void {
        const result = try self.keys.getOrPut(table.name);
        if (result.found_existing) {
            return Self.Error.key_already_exists;
        }
        result.value_ptr.* = Value{ .Table = table };
    }

    pub fn addManyTable(self: *Self, table: *Table) !void {
        const result = try self.keys.getOrPut(table.name);
        if (result.found_existing) {
            switch (result.value_ptr.*) {
                .ManyTables => |*tables| try tables.append(self.allocator, table),
                else => return Self.Error.table_is_one,
            }
            return;
        }

        var tables: TableArray = .empty;
        tables.append(self.allocator, table) catch |err| {
            self.keys.removeByPtr(result.key_ptr);
            return err;
        };
        result.value_ptr.* = Value{ .ManyTables = tables };
    }

    pub fn addNewTable(self: *Self, name: []const u8) !*Table {
        const table = try Table.create(self.allocator, name);
        errdefer table.deinit();
        try self.addTable(table);
        return table;
    }
};

fn isEof(c: u8) bool {
    return c == 0;
}

fn isIdentifier(c: u8) bool {
    return (c >= 65 and c <= 90) or (c >= 48 and c <= 57) or (c >= 97 and c <= 122) or c == '-' or c == '_';
}

fn isQuote(c: u8) bool {
    return c == '"' or c == '\'';
}

fn isWhitespace(c: u8) bool {
    return c == '\n' or c == '\t' or c == ' ' or c == '\r';
}

/// denotes whitespace that is allowed between a key and its value
fn isPairWhitespace(c: u8) bool {
    return c == '\t' or c == ' ';
}

fn isDecimalPrefix(word: []const u8) bool {
    if (word.len == 0) {
        return false;
    }

    var i: usize = 0;
    if (word[i] == '-' or word[i] == '+') {
        i += 1;
    }

    var has_digit = false;
    while (i < word.len) : (i += 1) {
        const c = word[i];
        if (c >= '0' and c <= '9') {
            has_digit = true;
        } else if (c != '_' or !has_digit or i + 1 >= word.len or word[i + 1] < '0' or word[i + 1] > '9') {
            return false;
        }
    }
    return has_digit;
}

pub const Parser = struct {
    const Error = error{
        unexpected_eof,
        expected_identifier,
        expected_equals,
        expected_newline,
        expected_closing_brace,
        malformed_table,
        expected_comma,
        invalid_value,
        unexpected_newline,
    };

    const Pair = struct {
        key: Key,
        value: Value,
    };

    allocator: std.mem.Allocator,
    global_table: *Table,
    // denotes if contents have been heap allocated (from a file)
    allocated: bool,
    filename: []const u8,
    contents: []const u8,
    line: usize,
    column: usize,
    index: usize,

    pub fn initWithFile(allocator: std.mem.Allocator, filename: []const u8) !Parser {
        const contents = try std.Io.Dir.cwd().readFileAlloc(
            std.Io.Threaded.global_single_threaded.io(),
            filename,
            allocator,
            .unlimited,
        );
        errdefer allocator.free(contents);
        var parser = try Parser.initWithString(allocator, contents);
        parser.filename = filename;
        parser.allocated = true;
        return parser;
    }

    pub fn initWithString(allocator: std.mem.Allocator, str: []const u8) !Parser {
        return Parser{
            .allocator = allocator,
            .global_table = try Table.create(allocator, ""),
            .allocated = false,
            .filename = "",
            .contents = str,
            .line = 1,
            .column = 0,
            .index = 0,
        };
    }

    pub fn deinit(self: *Parser) void {
        if (self.allocated) {
            self.allocator.free(self.contents);
        }
    }

    fn rawNextChar(self: *Parser) u8 {
        if (self.index >= self.contents.len) {
            return 0;
        }

        const c = self.contents[self.index];
        if (c == '\n') {
            self.line += 1;
            self.column = 0;
        }
        self.index += 1;
        self.column += 1;
        return c;
    }

    fn nextChar(self: *Parser) u8 {
        var c = self.rawNextChar();
        // Skip any comments
        while (c == '#') {
            c = self.rawNextChar();
            while (!isEof(c)) {
                if (c == '\n') {
                    break;
                }
                c = self.rawNextChar();
            }

            if (isEof(c)) {
                return 0;
            }
        }

        return c;
    }

    fn curChar(self: Parser) u8 {
        if (self.index == 0) {
            return self.contents[self.index];
        } else if (self.index >= self.contents.len) {
            return self.contents[self.contents.len - 1];
        } else {
            return self.contents[self.index - 1];
        }
    }

    fn peekChar(self: Parser) u8 {
        if (self.index >= self.contents.len) {
            return 0;
        }

        return self.contents[self.index];
    }

    fn getIndex(self: Parser) usize {
        if (self.index == 0) {
            return 0;
        }
        return self.index - 1;
    }

    fn nextCharIgnoreWhitespace(self: *Parser) u8 {
        var c = self.nextChar();
        while (isWhitespace(c)) {
            c = self.nextChar();
        }
        return c;
    }

    fn ignoreWhitespace(self: *Parser) u8 {
        var c = self.curChar();
        while (isWhitespace(c)) {
            c = self.nextChar();
        }
        return c;
    }

    fn isNewline(self: *Parser, c: u8) bool {
        var n = c;
        if (n == '\r') {
            n = self.peekChar();
        }
        if (n == '\n') {
            return true;
        }
        return false;
    }

    fn validateTableHeaderEnd(self: Parser) !void {
        var index = self.index;
        while (index < self.contents.len and isPairWhitespace(self.contents[index])) index += 1;
        if (index < self.contents.len and self.contents[index] == '#') {
            while (index < self.contents.len and self.contents[index] != '\n' and self.contents[index] != '\r') index += 1;
        }
        if (index == self.contents.len) return;

        switch (self.contents[index]) {
            '\n' => {},
            '\r' => if (index + 1 >= self.contents.len or self.contents[index + 1] != '\n') {
                return Parser.Error.expected_newline;
            },
            else => return Parser.Error.expected_newline,
        }
    }

    // parses `contents` and returns the global table
    pub fn parse(self: *Parser) !*Table {
        errdefer self.global_table.deinit();
        try self.parseTable(self.global_table);
        return self.global_table;
    }

    fn parseTable(self: *Parser, table: *Table) anyerror!void {
        var has_newline = true;
        var c = self.nextChar();
        while (!isEof(c)) {
            c = self.ignoreWhitespace();

            if (!has_newline) {
                return Parser.Error.expected_newline;
            }
            has_newline = false;

            // parse table
            if (c == '[') {
                var is_array = false;
                if (self.peekChar() == '[') {
                    c = self.nextChar();
                    is_array = true;
                }
                c = self.nextChar();

                var table_key = try self.parseKeyIdentifier();
                defer table_key.deinit(self.allocator);
                c = self.curChar();

                if (c != ']') {
                    return Parser.Error.expected_closing_brace;
                }
                if (is_array) {
                    c = self.nextChar();
                    if (c != ']') {
                        return Parser.Error.expected_closing_brace;
                    }
                }
                try self.validateTableHeaderEnd();

                var table_name: []const u8 = undefined;
                var current_table = self.global_table;
                switch (table_key) {
                    Key.None => {
                        return Parser.Error.malformed_table;
                    },
                    Key.Ident => |ident| {
                        table_name = ident;
                    },
                    Key.DottedIdent => |dotted| {
                        // iterate through the identifiers and create any missing tables along the way
                        for (dotted.items[0 .. dotted.items.len - 1]) |ident| {
                            const result = try current_table.keys.getOrPut(ident);
                            if (result.found_existing) {
                                switch (result.value_ptr.*) {
                                    .Table => |existing| current_table = existing,
                                    else => return Parser.Error.malformed_table,
                                }
                            } else {
                                const existing = Table.create(self.allocator, ident) catch |err| {
                                    current_table.keys.removeByPtr(result.key_ptr);
                                    return err;
                                };
                                result.value_ptr.* = Value{ .Table = existing };
                                current_table = existing;
                            }
                        }
                        table_name = dotted.items[dotted.items.len - 1];
                    },
                }

                const new_table = try Table.create(self.allocator, table_name);
                // add before parsing so then if adding returns an error we get the proper line/column
                {
                    errdefer new_table.deinit();
                    if (is_array) {
                        try current_table.addManyTable(new_table);
                    } else {
                        try current_table.addTable(new_table);
                    }
                }
                try self.parseTable(new_table);

                // If there's a new table then this table can't have any more pairs
                // Even if this break was removed no pairs would be parsed and we would end up with an error from parsePair
                break;
            } else {

                // if is eof after table declaration then stop parsing table
                if (isEof(c)) {
                    break;
                }
                var pair = try self.parsePair();
                defer pair.key.deinit(self.allocator);
                {
                    errdefer pair.value.deinit(self.allocator);
                    try table.addKey(pair.key, pair.value);
                }

                c = self.curChar();
                // ignore whitespace after pair
                while (isPairWhitespace(c)) {
                    c = self.nextChar();
                }

                if (self.isNewline(c)) {
                    has_newline = true;
                }
            }
            c = self.nextChar();
        }
    }

    fn parsePair(self: *Parser) !Pair {
        var c = self.curChar();
        if (isEof(c)) {
            return Parser.Error.expected_identifier;
        }

        var key = try self.parseKeyIdentifier();
        errdefer key.deinit(self.allocator);

        // ignore whitespace before equals
        c = self.curChar();
        while (isPairWhitespace(c)) {
            c = self.nextChar();
        }

        if (c != '=') {
            return Parser.Error.expected_equals;
        }

        c = self.nextChar();
        // ignore whitespace after equals
        while (isPairWhitespace(c)) {
            c = self.nextChar();
        }

        const value = try self.parseValue();

        return Pair{
            .key = key,
            .value = value,
        };
    }

    fn convertIdentifierToValue(word: []const u8) !Value {
        if (std.mem.eql(u8, word, "true")) {
            return Value{ .Boolean = true };
        }
        if (std.mem.eql(u8, word, "false")) {
            return Value{ .Boolean = false };
        }
        if (std.mem.findScalar(u8, word, '.') != null) {
            const float = fmt.parseFloat(f64, word) catch return Parser.Error.invalid_value;
            return Value{ .Float = float };
        }

        const integer = fmt.parseInt(i64, word, 0) catch return Parser.Error.invalid_value;
        return Value{ .Integer = integer };
    }

    fn parseValue(self: *Parser) anyerror!Value {
        const c = self.curChar();
        if (isQuote(c)) {
            return Value{ .String = try self.parseString(c) };
        }

        // array
        if (c == '[') {
            return try self.parseArray();
        }

        // inline table
        if (c == '{') {
            return try self.parseInlineTable();
        }

        const ident = try self.parseIdentifier();
        return try Parser.convertIdentifierToValue(ident);
    }

    fn parseArray(self: *Parser) anyerror!Value {
        var result: DynamicArray = .empty;
        errdefer {
            for (result.items) |*value| value.deinit(self.allocator);
            result.deinit(self.allocator);
        }
        var c = self.nextChar();

        var has_comma = true;
        while (c != ']' and !isEof(c)) {
            if (!has_comma) {
                return Parser.Error.expected_comma;
            }
            has_comma = false;

            c = self.ignoreWhitespace();

            {
                var value = try self.parseValue();
                errdefer value.deinit(self.allocator);
                try result.append(self.allocator, value);
            }

            c = self.ignoreWhitespace();
            if (c == ',') {
                c = self.nextCharIgnoreWhitespace();
                has_comma = true;
            } else if (c != ']') {
                return Parser.Error.expected_closing_brace;
            }
        }

        if (isEof(c)) {
            return Parser.Error.unexpected_eof;
        }

        // eat the ]
        _ = self.nextChar();

        return Value{ .Array = result };
    }

    fn parseInlineTable(self: *Parser) anyerror!Value {
        const result = try Table.create(self.allocator, "");
        errdefer result.deinit();

        var c = self.nextChar();

        var has_comma = true;
        while (c != '}' and !isEof(c)) {
            if (!has_comma) {
                return Parser.Error.expected_comma;
            }
            has_comma = false;

            if (self.isNewline(c)) {
                return Parser.Error.unexpected_newline;
            }

            while (isPairWhitespace(c)) {
                c = self.nextChar();
            }

            var pair = try self.parsePair();
            defer pair.key.deinit(self.allocator);
            {
                errdefer pair.value.deinit(self.allocator);
                try result.addKey(pair.key, pair.value);
            }

            c = self.curChar();
            // ignore all whitespace that is allowed after a pair
            // then check for a newline
            while (isPairWhitespace(c)) {
                c = self.nextChar();
            }

            if (self.isNewline(c)) {
                return Parser.Error.unexpected_newline;
            }

            if (c == ',') {
                // grab the next char ignoring any pair whitespace
                c = self.nextChar();
                while (isPairWhitespace(c)) {
                    c = self.nextChar();
                }
                if (c == '}') {
                    return Parser.Error.expected_identifier;
                }
                has_comma = true;
            }
        }

        if (isEof(c)) {
            return Parser.Error.unexpected_eof;
        }

        _ = self.nextChar();

        return Value{ .Table = result };
    }

    fn parseWord(self: *Parser) ![]const u8 {
        const c = self.curChar();
        if (isQuote(c)) {
            return try self.parseString(c);
        }
        if (isIdentifier(c)) {
            return try self.parseIdentifier();
        }
        return Parser.Error.expected_identifier;
    }

    fn parseKeyIdentifier(self: *Parser) !Key {
        const keyValue = try self.parseWord();

        const c = self.curChar();
        if (c == '.') {
            var result: DottedIdentifier = .empty;
            errdefer result.deinit(self.allocator);
            try result.append(self.allocator, keyValue);
            try self.parseDottedIdentifier(&result);
            return Key{ .DottedIdent = result };
        } else {
            return Key{ .Ident = keyValue };
        }
    }

    // expects self.curChar() to be a .
    fn parseDottedIdentifier(self: *Parser, result: *DottedIdentifier) !void {
        var c = self.curChar();
        while (c == '.') {
            var ident: []const u8 = undefined;
            c = self.nextChar();
            if (isQuote(c)) {
                ident = try self.parseString(c);
            } else {
                ident = try self.parseIdentifier();
            }

            try result.append(self.allocator, ident);
            c = self.curChar();
        }
    }

    fn parseString(self: *Parser, opening: u8) ![]const u8 {
        const start = self.index;
        const ending = std.mem.findScalarPos(u8, self.contents, start, opening) orelse {
            while (self.index < self.contents.len) _ = self.rawNextChar();
            return Parser.Error.unexpected_eof;
        };

        if (std.mem.findScalarPos(u8, self.contents[start..ending], 0, '\n')) |newline| {
            while (self.index <= start + newline) _ = self.rawNextChar();
            return Parser.Error.unexpected_newline;
        }

        self.column += ending + 1 - self.index;
        self.index = ending + 1;
        _ = self.nextChar();

        return self.contents[start..ending];
    }

    fn parseIdentifier(self: *Parser) ![]const u8 {
        const start = self.getIndex();
        var end = self.index;
        while (end < self.contents.len) {
            const c = self.contents[end];
            if (isIdentifier(c)) {
                end += 1;
                continue;
            }
            // a '.' is part of the word only if it continues a float, e.g. "3.14"
            if (c == '.' and isDecimalPrefix(self.contents[start..end])) {
                end += 1;
                continue;
            }
            break;
        }

        const word = self.contents[start..end];
        self.column += end - self.index;
        self.index = end;
        if (end < self.contents.len) _ = self.nextChar();
        return word;
    }
};

/// Wrapper around Parser.initWithFile
pub fn parseFile(allocator: std.mem.Allocator, filename: []const u8) !Parser {
    return try Parser.initWithFile(allocator, filename);
}

/// Wrapper around Parser.initwithString
pub fn parseContents(allocator: std.mem.Allocator, contents: []const u8) !Parser {
    // TODO: time values
    return try Parser.initWithString(allocator, contents);
}

test "test.toml file" {
    const filename = "test/test.toml";
    const allocator = std.testing.allocator;

    var parser = try parseFile(allocator, filename);
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();
}

test "basic.toml file" {
    const filename = "test/basic.toml";
    const allocator = std.testing.allocator;

    var parser = try parseFile(allocator, filename);
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("foo") != null);
    if (table.keys.get("foo")) |foo| {
        assert(foo == .Table);
        assert(foo.Table.keys.get("hi") != null);
        if (foo.Table.keys.get("hi")) |value| {
            assert(std.mem.eql(u8, value.String, "there"));
        }
    }
}

test "comment before newline" {
    var parser = try parseContents(std.testing.allocator,
        \\foo="test" # foo
        \\[bar]
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const foo = table.keys.get("foo").?;
    assert(std.mem.eql(u8, foo.String, "test"));
}

test "whitespace before table" {
    var parser = try parseContents(std.testing.allocator,
        \\      [foo.hi]
        \\
        \\        bar    =       1234       # derp
        \\
        \\  [bar]
        \\
        \\    test = true
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const foo = table.keys.get("foo").?;
    const hi = foo.Table.keys.get("hi").?;
    const bar = hi.Table.keys.get("bar").?;
    assert(bar.Integer == 1234);
}

test "multiple key identifiers" {
    var parser = try parseContents(std.testing.allocator,
        \\ [foo.bar.foobar]
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();
}

test "multi-line arrays" {
    var parser = try parseContents(std.testing.allocator,
        \\ array = [
        \\ "]",
        \\ # inner comment
        \\ ]
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();
}

test "key value pair" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo="hello"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("foo") != null);
    if (table.keys.get("foo")) |value| {
        assert(std.mem.eql(u8, value.String, "hello"));
    }
}

test "table" {
    var parser = try parseContents(std.testing.allocator,
        \\ [foo]
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("foo") != null);
}

test "comment" {
    var parser = try parseContents(std.testing.allocator,
        \\ # [foo]
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("foo") == null);
}

test "comment inside array" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=[ # hello there
        \\ 123, 456
        \\ ]
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Array.items.len == 2);
        assert(foo.Array.items[0].Integer == 123);
        assert(foo.Array.items[1].Integer == 456);
    }
}

test "table key value pair" {
    var parser = try parseContents(std.testing.allocator,
        \\ [foo]
        \\ key = "bar"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("foo") != null);
    if (table.keys.get("foo")) |foo| {
        assert(foo.Table.keys.get("key") != null);
        if (foo.Table.keys.get("key")) |value| {
            assert(std.mem.eql(u8, value.String, "bar"));
        }
    }
}

test "dotted key with string" {
    var parser = try parseContents(std.testing.allocator,
        \\ key."ziglang.org" = "bar"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("key") != null);
    if (table.keys.get("key")) |value| {
        if (value.Table.keys.get("ziglang.org")) |zig| {
            assert(std.mem.eql(u8, zig.String, "bar"));
        }
    }
}

test "multiple tables" {
    var parser = try parseContents(std.testing.allocator,
        \\ [foo]
        \\ key="bar"
        \\ [derp]
        \\ another="foobar"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("foo") != null);
    if (table.keys.get("foo")) |foo| {
        assert(foo.Table.keys.get("key") != null);
        if (foo.Table.keys.get("key")) |value| {
            assert(std.mem.eql(u8, value.String, "bar"));
        }
    }

    assert(table.keys.get("derp") != null);
    if (table.keys.get("derp")) |foo| {
        assert(foo.Table.keys.get("another") != null);
        if (foo.Table.keys.get("another")) |value| {
            assert(std.mem.eql(u8, value.String, "foobar"));
        }
    }
}

test "key value pair with string key" {
    var parser = try parseContents(std.testing.allocator,
        \\ "foo"="hello"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const keyValue = table.keys.get("foo");
    assert(keyValue != null);
    if (keyValue) |value| {
        assert(std.mem.eql(u8, value.String, "hello"));
    }
}

test "dotted key value pair" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo.bar="hello"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooTable = table.keys.get("foo");
    assert(fooTable != null);
    if (fooTable) |foo| {
        const barKey = foo.Table.keys.get("bar");
        assert(barKey != null);
        if (barKey) |value| {
            assert(std.mem.eql(u8, value.String, "hello"));
        }
    }
}

test "dotted key value pair within table" {
    var parser = try parseContents(std.testing.allocator,
        \\ [foobar]
        \\ foo.bar="hello"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooBarTable = table.keys.get("foobar");
    if (fooBarTable) |foobar| {
        const fooTable = foobar.Table.keys.get("foo");
        assert(fooTable != null);
        if (fooTable) |foo| {
            const barKey = foo.Table.keys.get("bar");
            assert(barKey != null);
            if (barKey) |value| {
                assert(std.mem.eql(u8, value.String, "hello"));
            }
        }
    }
}

test "key value pair boolean true" {
    var parser = try parseContents(std.testing.allocator,
        \\foo=true
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Boolean == true);
    }
}

test "key value pair boolean false" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=false
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Boolean == false);
    }
}

test "key value pair float 1" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=12.34
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Float == 12.34);
    }
}

test "key value pair float 2" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=.1234
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Float == 0.1234);
    }
}

test "multiple float key value pairs" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=12.34
        \\ bar=43.314
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Float == 12.34);
    }

    const barKey = table.keys.get("bar");
    assert(barKey != null);
    if (barKey) |bar| {
        assert(bar.Float == 43.314);
    }
}

test "key value pair integer" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=1234
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Integer == 1234);
    }
}

test "key value pair integer with digit group separator" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=1_1234_3_4
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Integer == 1123434);
    }
}

test "key value pair negative integer" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=-1234
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Integer == -1234);
    }
}

test "key value pair positive integer" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=+1234
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Integer == 1234);
    }
}

test "key value pair octal integer" {
    const alloc = std.testing.allocator;
    var parser = try parseContents(alloc, "foo=0o100");
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);

    if (fooKey) |foo| {
        assert(foo.Integer == 64);
    }
}

test "key value pair binary integer" {
    const alloc = std.testing.allocator;
    var parser = try parseContents(alloc, "foo=0b100");
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);

    if (fooKey) |foo| {
        assert(foo.Integer == 4);
    }
}

test "key value pair hexidecimal integer" {
    const alloc = std.testing.allocator;
    var parser = try parseContents(alloc, "foo=0xFF");
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);

    if (fooKey) |foo| {
        assert(foo.Integer == 255);
    }
}

test "multiple key value pair" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=1234
        \\ bar=4321
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Integer == 1234);
    }

    const barKey = table.keys.get("bar");
    assert(barKey != null);
    if (barKey) |bar| {
        assert(bar.Integer == 4321);
    }
}

test "key value simple array" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=[]
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    assert(fooKey.? == .Array);
}

test "key value multiple element array" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=[ 1234, 5678, true, false, "hello" ]
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        assert(foo.Array.items.len == 5);
        assert(std.mem.eql(u8, foo.Array.items[4].String, "hello"));
        assert(foo.Array.items[3].Boolean == false);
        assert(foo.Array.items[2].Boolean == true);
        assert(foo.Array.items[1].Integer == 5678);
        assert(foo.Array.items[0].Integer == 1234);
    }
}

test "key value array in array" {
    var parser = try parseContents(std.testing.allocator,
        \\ foo=[[[[[1234]], 57789, [1234, 578]]]]
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooKey = table.keys.get("foo");
    assert(fooKey != null);
    if (fooKey) |foo| {
        const items = foo.Array.items;
        assert(foo.Array.items.len == 1);
        const array1 = items[0];
        assert(array1.Array.items.len == 1);
        const array2 = array1.Array.items[0];
        assert(array2.Array.items.len == 3);
        assert(array2.Array.items[1].Integer == 57789);
        const array3 = array2.Array.items[0];
        assert(array3.Array.items.len == 1);
        const array4 = array3.Array.items[0];
        assert(array3.Array.items.len == 1);
        assert(array4.Array.items[0].Integer == 1234);
    }
}

test "key with string first" {
    var parser = try parseContents(std.testing.allocator,
        \\ "foo".bar = "foobar"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const fooTable = table.keys.get("foo").?;
    const barKey = fooTable.Table.keys.get("bar").?;
    assert(std.mem.eql(u8, barKey.String, "foobar"));
}

test "table with dotted identifier" {
    var parser = try parseContents(std.testing.allocator,
        \\ [foo.bar]
        \\ testKey = "hello"
        \\
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const foo = table.keys.get("foo").?;
    const bar = foo.Table.keys.get("bar").?;
    const testKey = bar.Table.keys.get("testKey").?;
    assert(std.mem.eql(u8, testKey.String, "hello"));
}

test "window line endings" {
    var parser = try parseContents(std.testing.allocator, "foo=1234\r\nbar=5789\r\n");
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("foo") != null);
    assert(table.keys.get("bar") != null);
}

test "empty inline table" {
    var parser = try parseContents(std.testing.allocator,
        \\foo = {}
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    assert(table.keys.get("foo") != null);
    assert(table.keys.get("foo").? == .Table);
}

test "inline table with keys" {
    var parser = try parseContents(std.testing.allocator,
        \\foo = { bar = 1234, foobar = "test string" }
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const foo = table.keys.get("foo").?.Table;
    const bar = foo.keys.get("bar").?.Integer;
    assert(bar == 1234);

    const foobar = foo.keys.get("foobar").?.String;
    assert(std.mem.eql(u8, foobar, "test string"));
}

test "inline table with inline table" {
    var parser = try parseContents(std.testing.allocator,
        \\foo = { bar = { foobar = "test string" } }
    );
    defer parser.deinit();

    const table = try parser.parse();
    defer table.deinit();

    const foo = table.keys.get("foo").?.Table;
    const bar = foo.keys.get("bar").?.Table;
    const foobar = bar.keys.get("foobar").?.String;
    assert(std.mem.eql(u8, foobar, "test string"));
}
