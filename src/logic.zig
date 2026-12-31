//! Pure application logic: vector (SIMD-style) math and comptime code.
//! Kept free of hardware so it can be tested on the host with `zig build test`.

pub const expected_check: u32 = blk: {
    var s: u32 = 0;
    for (0..8) |i| s += @intCast(i * i);
    break :blk s;
};

comptime {
    if (expected_check != 140) @compileError("comptime check drift");
}

pub fn computeCheck() u32 {
    const a: @Vector(4, i16) = .{ 1, 2, 3, 4 };
    const b: @Vector(4, i16) = .{ 5, 6, 7, 8 };
    const c = a * b + @as(@Vector(4, i16), @splat(3));
    var sum: u32 = 0;
    inline for (0..4) |i| {
        sum +%= @intCast(c[i]);
    }
    // 8+15+24+35 = 82; plus 140 from the comptime table.
    return sum + expected_check;
}

test "vector and comptime check is deterministic" {
    try @import("std").testing.expectEqual(@as(u32, 222), computeCheck());
}
