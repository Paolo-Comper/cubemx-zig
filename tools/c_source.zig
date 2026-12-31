const std = @import("std");

pub const Scan = struct {
    body: []const u8,
    init_calls: []const []const u8,
};

pub fn scanMain(alloc: std.mem.Allocator, source: []const u8) !Scan {
    const body = try extractInitBody(source);
    const calls = try findInitCalls(alloc, body);
    return .{ .body = body, .init_calls = calls };
}

pub fn extractInitBody(main_c: []const u8) ![]const u8 {
    const main_start = std.mem.indexOf(u8, main_c, "int main(") orelse return error.NoMain;
    const State = enum { normal, line_comment, block_comment, string, char };
    var state: State = .normal;
    var body_open: ?usize = null;
    var brace_depth: usize = 0;
    var paren_depth: usize = 0;
    var bracket_depth: usize = 0;
    var i: usize = main_start;
    while (i < main_c.len) {
        const ch = main_c[i];
        switch (state) {
            .normal => {
                if (ch == '/' and i + 1 < main_c.len and main_c[i + 1] == '/') {
                    state = .line_comment;
                    i += 2;
                    continue;
                }
                if (ch == '/' and i + 1 < main_c.len and main_c[i + 1] == '*') {
                    state = .block_comment;
                    i += 2;
                    continue;
                }
                if (ch == '"') {
                    state = .string;
                    i += 1;
                    continue;
                }
                if (ch == '\'') {
                    state = .char;
                    i += 1;
                    continue;
                }
                if (body_open == null) {
                    if (ch == '{') {
                        body_open = i;
                        brace_depth = 1;
                    }
                    i += 1;
                    continue;
                }
                if (brace_depth == 1 and paren_depth == 0 and bracket_depth == 0 and matchWhileOne(main_c, i)) {
                    return main_c[body_open.? + 1 .. i];
                }
                switch (ch) {
                    '{' => brace_depth += 1,
                    '}' => brace_depth -= 1,
                    '(' => paren_depth += 1,
                    ')' => if (paren_depth > 0) {
                        paren_depth -= 1;
                    },
                    '[' => bracket_depth += 1,
                    ']' => if (bracket_depth > 0) {
                        bracket_depth -= 1;
                    },
                    else => {},
                }
                i += 1;
            },
            .line_comment => {
                if (ch == '\n') state = .normal;
                i += 1;
            },
            .block_comment => {
                if (ch == '*' and i + 1 < main_c.len and main_c[i + 1] == '/') {
                    state = .normal;
                    i += 2;
                } else {
                    i += 1;
                }
            },
            .string => {
                if (ch == '\\') {
                    i += 2;
                } else {
                    if (ch == '"') state = .normal;
                    i += 1;
                }
            },
            .char => {
                if (ch == '\\') {
                    i += 2;
                } else {
                    if (ch == '\'') state = .normal;
                    i += 1;
                }
            },
        }
    }
    return if (body_open == null) error.NoMainBody else error.NoMainLoop;
}

pub fn findInitCalls(alloc: std.mem.Allocator, body: []const u8) ![]const []const u8 {
    const State = enum { normal, line_comment, block_comment, string, char };
    var state: State = .normal;
    var calls: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < body.len) {
        const ch = body[i];
        switch (state) {
            .normal => {
                if (ch == '/' and i + 1 < body.len and body[i + 1] == '/') {
                    state = .line_comment;
                    i += 2;
                    continue;
                }
                if (ch == '/' and i + 1 < body.len and body[i + 1] == '*') {
                    state = .block_comment;
                    i += 2;
                    continue;
                }
                if (ch == '"') {
                    state = .string;
                    i += 1;
                    continue;
                }
                if (ch == '\'') {
                    state = .char;
                    i += 1;
                    continue;
                }
                if (isIdentStart(ch)) {
                    const start = i;
                    i += 1;
                    while (i < body.len and isIdentChar(body[i])) i += 1;
                    const name = body[start..i];
                    if (std.mem.startsWith(u8, name, "MX_") and std.mem.endsWith(u8, name, "_Init")) {
                        var j = i;
                        while (j < body.len and isSpace(body[j])) j += 1;
                        if (j < body.len and body[j] == '(') {
                            try calls.append(alloc, try alloc.dupe(u8, name));
                        }
                    }
                    continue;
                }
                i += 1;
            },
            .line_comment => {
                if (ch == '\n') state = .normal;
                i += 1;
            },
            .block_comment => {
                if (ch == '*' and i + 1 < body.len and body[i + 1] == '/') {
                    state = .normal;
                    i += 2;
                } else {
                    i += 1;
                }
            },
            .string => {
                if (ch == '\\') {
                    i += 2;
                } else {
                    if (ch == '"') state = .normal;
                    i += 1;
                }
            },
            .char => {
                if (ch == '\\') {
                    i += 2;
                } else {
                    if (ch == '\'') state = .normal;
                    i += 1;
                }
            },
        }
    }
    return try calls.toOwnedSlice(alloc);
}

pub fn hasInitPrefix(calls: []const []const u8, peripheral: []const u8) bool {
    for (calls) |call| {
        if (call.len <= 3 + peripheral.len + 1) continue;
        if (!std.mem.startsWith(u8, call, "MX_")) continue;
        if (!std.mem.startsWith(u8, call[3..], peripheral)) continue;
        if (call[3 + peripheral.len] != '_') continue;
        return true;
    }
    return false;
}

fn matchWhileOne(data: []const u8, start: usize) bool {
    if (!std.mem.startsWith(u8, data[start..], "while")) return false;
    if (start > 0 and isIdentChar(data[start - 1])) return false;
    var j = start + "while".len;
    if (j < data.len and isIdentChar(data[j])) return false;
    while (j < data.len and isSpace(data[j])) j += 1;
    if (j >= data.len or data[j] != '(') return false;
    j += 1;
    while (j < data.len and isSpace(data[j])) j += 1;
    if (j >= data.len) return false;
    if (data[j] == '1') {
        j += 1;
    } else if (std.mem.startsWith(u8, data[j..], "true")) {
        j += "true".len;
    } else {
        return false;
    }
    while (j < data.len and isSpace(data[j])) j += 1;
    return j < data.len and data[j] == ')';
}

fn isIdentStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_';
}

fn isIdentChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

test "extract body ignores comments and strings and preserves raw statements" {
    const source =
        \\void f(void) { while (1) {} }
        \\int main(void)
        \\{
        \\  /* while (1) inside comment */
        \\  const char *s = "while (1)";
        \\  HAL_Init();
        \\  if (1) {
        \\    nested();
        \\  }
        \\  MX_USART1_UART_Init(
        \\  );
        \\  while (1)
        \\  {
        \\    loop();
        \\  }
        \\}
    ;
    const body = try extractInitBody(source);
    try std.testing.expect(std.mem.indexOf(u8, body, "nested();") != null);
    try std.testing.expect(std.mem.indexOf(u8, body, "MX_USART1_UART_Init(") != null);
    try std.testing.expect(std.mem.indexOf(u8, body, "loop();") == null);
    try std.testing.expect(std.mem.indexOf(u8, body, "/* while (1) inside comment */") != null);
}

test "extract body errors without main or loop" {
    try std.testing.expectError(error.NoMain, extractInitBody("int other(void) {}"));
    try std.testing.expectError(error.NoMainBody, extractInitBody("int main(void) ;"));
    try std.testing.expectError(error.NoMainLoop, extractInitBody(
        "int main(void) {\n/* while (1) */\nwhile (0) {}\n}",
    ));
}

test "init calls exclude comments and handle multi-line calls" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        \\int main(void)
        \\{
        \\  /* MX_ADC1_Init(); */
        \\  const char *s = "MX_SPI1_Init();";
        \\  MX_GPIO_Init();
        \\  MX_USART1_UART_Init(
        \\  );
        \\  while (1) {}
        \\}
    ;
    const scan = try scanMain(arena.allocator(), source);
    try std.testing.expect(hasInitPrefix(scan.init_calls, "USART1"));
    try std.testing.expect(hasInitPrefix(scan.init_calls, "GPIO"));
    try std.testing.expect(!hasInitPrefix(scan.init_calls, "ADC1"));
    try std.testing.expect(!hasInitPrefix(scan.init_calls, "SPI1"));
}
