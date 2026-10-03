const std = @import("std");
const ktx = @import("lenore-ktx");

const testing = std.testing;

fn solid(allocator: std.mem.Allocator, width: u32, height: u32, texel: [4]u8) ![]u8 {
    const pixels = try allocator.alloc(u8, @as(usize, width) * height * 4);
    var at: usize = 0;
    while (at < pixels.len) : (at += 4) @memcpy(pixels[at..][0..4], &texel);
    return pixels;
}

test "a colour mip averages the light, not the stored bytes" {
    const allocator = testing.allocator;

    // Black beside white. Averaged as stored bytes this is 128, which is 21.6%
    // of the pair's light and reads as a mip chain that darkens as it goes.
    // Averaged as light it is the byte that encodes half the light, 188.
    var source = [_]u8{
        0, 0, 0, 255, 255, 255, 255, 255,
        0, 0, 0, 255, 255, 255, 255, 255,
    };
    var destination: [4]u8 = undefined;
    try ktx.halve(&destination, &source, 2, 2, .colour);

    try testing.expectEqual(@as(u8, 188), destination[0]);
    try testing.expectEqual(@as(u8, 188), destination[1]);
    try testing.expectEqual(@as(u8, 188), destination[2]);
    // Alpha is coverage and carries no transfer, so it is averaged where it is
    // stored. Both texels are opaque here.
    try testing.expectEqual(@as(u8, 255), destination[3]);

    _ = allocator;
}

test "a data mip averages the numbers it stores" {
    // The same pair as data is 128, because a roughness of zero beside a
    // roughness of one is a roughness of a half and no transfer is involved.
    var source = [_]u8{
        0, 0, 0, 0, 255, 255, 255, 255,
        0, 0, 0, 0, 255, 255, 255, 255,
    };
    var destination: [4]u8 = undefined;
    try ktx.halve(&destination, &source, 2, 2, .data);
    for (destination) |channel| try testing.expectEqual(@as(u8, 128), channel);
}

test "rounding does not drift downward level after level" {
    // Three of one value and one of the next. Truncating gives 100, rounding
    // gives 101, and eleven levels of truncation is a visible drift.
    var source = [_]u8{
        100, 100, 100, 100, 100, 100, 100, 100,
        100, 100, 100, 100, 105, 105, 105, 105,
    };
    var destination: [4]u8 = undefined;
    try ktx.halve(&destination, &source, 2, 2, .data);
    for (destination) |channel| try testing.expectEqual(@as(u8, 101), channel);
}

test "an odd extent averages the texels that exist" {
    const allocator = testing.allocator;

    // Three wide: the child covers two parents, then one. Dividing the second
    // by four instead of one would darken the last column to a quarter.
    const source = try solid(allocator, 3, 1, .{ 200, 200, 200, 255 });
    defer allocator.free(source);

    // Three halves to one, and the single child takes all three parents. A
    // filter that took the first two would drop a third of the image.
    var destination: [4]u8 = undefined;
    try ktx.halve(&destination, source, 3, 1, .data);
    try testing.expectEqual(@as(u8, 200), destination[0]);
    try testing.expectEqual(@as(u8, 200), destination[2]);
    try testing.expectEqual(@as(u8, 255), destination[3]);
}

test "a chain runs to one texel and each level halves" {
    const allocator = testing.allocator;

    // Not square, so a chain that took its length from one axis stops early.
    const source = try solid(allocator, 8, 2, .{ 40, 80, 120, 255 });
    defer allocator.free(source);

    const levels = try ktx.buildMips(allocator, source, 8, 2, .data);
    defer ktx.freeMips(allocator, levels);

    try testing.expectEqual(@as(usize, 4), levels.len);
    for (levels, 0..) |level, index| {
        const extent = ktx.levelExtent(8, 2, index);
        try testing.expectEqual(@as(usize, extent[0]) * extent[1] * 4, level.len);
        // A solid image stays that colour all the way down, whatever the
        // filter does at the edges.
        try testing.expectEqual(@as(u8, 40), level[0]);
        try testing.expectEqual(@as(u8, 80), level[1]);
        try testing.expectEqual(@as(u8, 120), level[2]);
    }
    try testing.expectEqual(@as(usize, 4), levels[levels.len - 1].len);
}

test "level zero is a copy, so the source may be released" {
    const allocator = testing.allocator;

    const source = try solid(allocator, 4, 4, .{ 1, 2, 3, 4 });
    const levels = try ktx.buildMips(allocator, source, 4, 4, .data);
    defer ktx.freeMips(allocator, levels);
    // The chain owns everything in it, which is what lets a caller decode into
    // a buffer, build a chain and free the buffer.
    allocator.free(source);

    try testing.expectEqual(@as(u8, 1), levels[0][0]);
    try testing.expectEqual(@as(u8, 4), levels[0][3]);
}

test "an image with no extent is refused" {
    const allocator = testing.allocator;
    try testing.expectError(error.ZeroExtent, ktx.buildMips(allocator, &.{}, 0, 4, .data));
    try testing.expectError(error.ZeroExtent, ktx.buildMips(allocator, &.{}, 4, 0, .data));
}

test "the odd column is averaged in rather than dropped" {
    // Three wide, and the third texel is the only bright one. Two taps give 0
    // and lose it entirely; three give 85. A solid image cannot tell the two
    // apart, which is why this one is not solid.
    var source = [_]u8{
        0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255, 255,
    };
    var destination: [4]u8 = undefined;
    try ktx.halve(&destination, &source, 3, 1, .data);
    try testing.expectEqual(@as(u8, 85), destination[0]);
}

test "both axes odd meets at a corner of nine parents" {
    // 3x3 halves to 1x1, so the single child covers every texel. Eight are
    // zero and one is 9, which averages to 1: a filter that took four would
    // give 2 and one that overran its buffer would not get here at all.
    var source: [3 * 3 * 4]u8 = @splat(0);
    source[(2 * 3 + 2) * 4] = 9;
    var destination: [4]u8 = undefined;
    try ktx.halve(&destination, &source, 3, 3, .data);
    try testing.expectEqual(@as(u8, 1), destination[0]);
}

test "the transfer is undone at a value that is not a fixed point" {
    // Black beside mid grey. Zero and 255 survive the transfer unchanged, so a
    // filter that skipped the decode and kept the encode agrees with a correct
    // one on them; 128 is where the two part company, at 92 against 137.
    var source = [_]u8{
        0, 0, 0, 255, 128, 128, 128, 255,
    };
    var destination: [4]u8 = undefined;
    try ktx.halve(&destination, &source, 2, 1, .colour);
    try testing.expectEqual(@as(u8, 92), destination[0]);
    try testing.expectEqual(@as(u8, 92), destination[2]);
}

test "alpha is coverage and carries no transfer" {
    // Two texels differing only in alpha. Averaged where it is stored this is
    // 64; put through the colour transfer with the rest it would be 28.
    var source = [_]u8{
        10, 10, 10, 0, 10, 10, 10, 128,
    };
    var destination: [4]u8 = undefined;
    try ktx.halve(&destination, &source, 2, 1, .colour);
    try testing.expectEqual(@as(u8, 64), destination[3]);
}

test "a chain descends when the tall axis is the long one" {
    const allocator = testing.allocator;

    // Taller than wide, so the width reaches one first and every level after
    // that halves only the height. A width that was allowed to reach zero
    // would produce a level with no texels in it.
    const source = try solid(allocator, 2, 8, .{ 7, 7, 7, 255 });
    defer allocator.free(source);

    const levels = try ktx.buildMips(allocator, source, 2, 8, .data);
    defer ktx.freeMips(allocator, levels);

    try testing.expectEqual(@as(usize, 4), levels.len);
    for (levels, 0..) |level, index| {
        const extent = ktx.levelExtent(2, 8, index);
        try testing.expect(extent[0] >= 1 and extent[1] >= 1);
        try testing.expectEqual(@as(usize, extent[0]) * extent[1] * 4, level.len);
        try testing.expectEqual(@as(u8, 7), level[0]);
    }
}
