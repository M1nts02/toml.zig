# toml.zig

A lightweight TOML parser written in Zig. It provides a zero-copy value tree for strings, numbers, booleans, arrays, tables, inline tables, and arrays of tables.

## Requirements

- Zig 0.17.1 or newer in the 0.17.x series

## Building

Build the static library:

```sh
zig build
```

Build an optimized library:

```sh
zig build -Doptimize=ReleaseFast
```

Run all unit and integration tests:

```sh
zig build test --summary all
```

## Adding the module to your project

To use the parser from a local checkout, create a module in your `build.zig` and import it into your executable:

```zig
const toml_module = b.createModule(.{
    .root_source_file = b.path("path/to/toml.zig/src/toml.zig"),
    .target = target,
    .optimize = optimize,
});

exe.root_module.addImport("toml", toml_module);
```

The source can then be imported with:

```zig
const toml = @import("toml");
```

## Parsing a string

```zig
const std = @import("std");
const toml = @import("toml");

pub fn main() !void {
    const allocator = std.heap.smp_allocator;
    const source =
        \\title = "example"
        \\
        \\[database]
        \\port = 5432
        \\enabled = true
    ;

    var parser = try toml.parseContents(allocator, source);
    defer parser.deinit();

    const root = try parser.parse();
    defer root.deinit();

    const database_value = root.keys.get("database") orelse return error.MissingDatabase;
    if (database_value != .Table) return error.InvalidDatabase;

    const port_value = database_value.Table.keys.get("port") orelse return error.MissingPort;
    if (port_value != .Integer) return error.InvalidPort;

    std.debug.print("database port: {d}\n", .{port_value.Integer});
}
```

## Parsing a file

```zig
var parser = try toml.parseFile(allocator, "config.toml");
defer parser.deinit();

const root = try parser.parse();
defer root.deinit();
```

`parseFile` loads the complete file into memory using the supplied allocator.

## Accessing values

Tables expose their entries through the public `keys` map. Values are represented by `toml.Value`, a tagged union with the following variants:

| Variant | Zig payload |
| --- | --- |
| `String` | `[]const u8` |
| `Boolean` | `bool` |
| `Integer` | `i64` |
| `Float` | `f64` |
| `Array` | `std.ArrayList(toml.Value)` |
| `Table` | `*toml.Table` |
| `ManyTables` | `std.ArrayList(*toml.Table)` |

Use `value.Array.items` to access array elements. For an array of tables declared with `[[products]]`, use `value.ManyTables.items`.

Always check the active union tag before accessing a payload:

```zig
if (root.keys.get("title")) |value| {
    if (value == .String) {
        std.debug.print("title: {s}\n", .{value.String});
    }
}
```

## Memory and lifetimes

- A successful `parse` transfers ownership of the returned root table to the caller. Call `root.deinit()` when the table is no longer needed.
- `Parser.deinit()` releases file contents allocated by `parseFile`.
- Keys and string values borrow slices from the parser input. Keep the input and parser alive while accessing the returned tree.
- When parsing a file, destroy the table before deinitializing the parser. The deferred calls in the examples run in this order.
- If parsing fails, partially constructed tables are released automatically; the caller still needs to call `Parser.deinit()`.

## Supported syntax

- Bare, quoted, and dotted keys
- Standard tables and arrays of tables
- Inline tables
- Boolean values
- Decimal, binary, octal, and hexadecimal integers, including digit separators
- Floating-point values containing a decimal point
- Single-line basic and literal strings
- Nested and multi-line arrays
- Comments and LF/CRLF line endings

Date/time values, string escape processing, and multi-line strings are not currently supported.

## Error handling

Parsing and insertion errors are returned as Zig errors. Examples include:

- `invalid_value`
- `unexpected_eof`
- `expected_equals`
- `expected_newline`
- `expected_closing_brace`
- `key_already_exists`
- `expected_table_of_one`

Allocation and file I/O errors are propagated to the caller.

## Project layout

- `src/toml.zig`: parser implementation and unit tests
- `test/root.zig`: integration and regression tests
- `test/*.toml`: test fixtures

## License

MIT. See [LICENSE](LICENSE).
