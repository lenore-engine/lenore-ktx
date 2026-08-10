const std = @import("std");
const ktx = @import("lenore-ktx");

const testing = std.testing;

fn readU32(bytes: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, bytes[at..][0..4], .little);
}

fn readU64(bytes: []const u8, at: usize) u64 {
    return std.mem.readInt(u64, bytes[at..][0..8], .little);
}

// A full chain of empty-but-correctly-sized levels. What the container does
// with the bytes is copy them, so their contents matter only where a test says
// so; their lengths are what it computes with.
fn chain(allocator: std.mem.Allocator, width: u32, height: u32, fill: u8) ![][]u8 {
    const count = ktx.levelCount(width, height);
    const levels = try allocator.alloc([]u8, count);
    for (levels, 0..) |*level, index| {
        const extent = ktx.levelExtent(width, height, index);
        level.* = try allocator.alloc(u8, ktx.encodedSize(extent[0], extent[1]));
        @memset(level.*, fill +% @as(u8, @intCast(index)));
    }
    return levels;
}

fn freeChain(allocator: std.mem.Allocator, levels: [][]u8) void {
    for (levels) |level| allocator.free(level);
    allocator.free(levels);
}

test "a chain runs from the full extent down to one texel" {
    // Not square, so a count taken from the wrong axis is visible, and the
    // shorter axis reaches one before the longer one does.
    try testing.expectEqual(@as(usize, 1), ktx.levelCount(1, 1));
    try testing.expectEqual(@as(usize, 4), ktx.levelCount(8, 8));
    try testing.expectEqual(@as(usize, 4), ktx.levelCount(8, 2));
    try testing.expectEqual(@as(usize, 12), ktx.levelCount(2048, 2048));

    try testing.expectEqual([2]u32{ 8, 2 }, ktx.levelExtent(8, 2, 0));
    try testing.expectEqual([2]u32{ 4, 1 }, ktx.levelExtent(8, 2, 1));
    // The shorter axis stops at one and stays there while the longer descends.
    try testing.expectEqual([2]u32{ 2, 1 }, ktx.levelExtent(8, 2, 2));
    try testing.expectEqual([2]u32{ 1, 1 }, ktx.levelExtent(8, 2, 3));
}

test "the header says what the file is" {
    const allocator = testing.allocator;
    const levels = try chain(allocator, 16, 8, 0x10);
    defer freeChain(allocator, levels);

    const bytes = try ktx.writeContainer(allocator, 16, 8, .colour, levels);
    defer allocator.free(bytes);

    try testing.expectEqualSlices(u8, &ktx.identifier, bytes[0..12]);
    // VK_FORMAT_BC7_SRGB_BLOCK for colour, and the data format's own account of
    // the transfer function has to agree with it.
    try testing.expectEqual(@as(u32, 146), readU32(bytes, 12));
    try testing.expectEqual(@as(u32, 1), readU32(bytes, 16));
    try testing.expectEqual(@as(u32, 16), readU32(bytes, 20));
    try testing.expectEqual(@as(u32, 8), readU32(bytes, 24));
    // Depth zero is 2D, layers zero is non-array, one face is not a cube. All
    // three distinguish zero from one, so none may be left as the other.
    try testing.expectEqual(@as(u32, 0), readU32(bytes, 28));
    try testing.expectEqual(@as(u32, 0), readU32(bytes, 32));
    try testing.expectEqual(@as(u32, 1), readU32(bytes, 36));
    try testing.expectEqual(@as(u32, 5), readU32(bytes, 40));
    try testing.expectEqual(@as(u32, 0), readU32(bytes, 44));

    const linear = try ktx.writeContainer(allocator, 16, 8, .data, levels);
    defer allocator.free(linear);
    // VK_FORMAT_BC7_UNORM_BLOCK. Data read through an sRGB transfer is a
    // different number than was written, which no picture makes obvious.
    try testing.expectEqual(@as(u32, 145), readU32(linear, 12));
}

test "the data format block describes a BC7 block and its transfer" {
    const allocator = testing.allocator;
    const levels = try chain(allocator, 8, 8, 0x20);
    defer freeChain(allocator, levels);

    for ([_]ktx.Semantic{ .colour, .data }) |semantic| {
        const bytes = try ktx.writeContainer(allocator, 8, 8, semantic, levels);
        defer allocator.free(bytes);

        const offset = readU32(bytes, 48);
        const length = readU32(bytes, 52);
        const dfd = bytes[offset..][0..length];

        // dfdTotalSize counts itself, so the block that follows is four shorter.
        try testing.expectEqual(length, readU32(dfd, 0));
        try testing.expectEqual(@as(u16, 0), std.mem.readInt(u16, dfd[4..6], .little));
        try testing.expectEqual(@as(u16, 0), std.mem.readInt(u16, dfd[6..8], .little));
        try testing.expectEqual(@as(u16, 2), std.mem.readInt(u16, dfd[8..10], .little));
        try testing.expectEqual(
            @as(u16, @intCast(length - 4)),
            std.mem.readInt(u16, dfd[10..12], .little),
        );

        try testing.expectEqual(@as(u8, 134), dfd[12]); // KHR_DF_MODEL_BC7
        try testing.expectEqual(@as(u8, 1), dfd[13]); // KHR_DF_PRIMARIES_BT709
        try testing.expectEqual(
            @as(u8, if (semantic == .colour) 2 else 1),
            dfd[14],
        );
        try testing.expectEqual(@as(u8, 0), dfd[15]);
        // texelBlockDimension is the dimension minus one, and the dimensions a
        // 2D block does not have are zero rather than three.
        try testing.expectEqualSlices(u8, &.{ 3, 3, 0, 0 }, dfd[16..20]);
        try testing.expectEqual(@as(u8, 16), dfd[20]);

        // One sample covering the whole block, stated as its length minus one.
        try testing.expectEqual(@as(u8, 127), dfd[30]);
        try testing.expectEqual(@as(u8, 0), dfd[31]); // KHR_DF_CHANNEL_BC7_COLOR
        try testing.expectEqual(@as(u32, std.math.maxInt(u32)), readU32(dfd, 40));
    }
}

test "levels are indexed largest first and stored smallest first" {
    const allocator = testing.allocator;
    const levels = try chain(allocator, 16, 16, 0x40);
    defer freeChain(allocator, levels);

    const bytes = try ktx.writeContainer(allocator, 16, 16, .data, levels);
    defer allocator.free(bytes);

    const count = levels.len;
    var previous_offset: u64 = std.math.maxInt(u64);
    for (0..count) |mip| {
        const entry = 80 + mip * 24;
        const offset = readU64(bytes, entry);
        const length = readU64(bytes, entry + 8);

        // Entry zero is the base level, so lengths descend with the index.
        try testing.expectEqual(levels[mip].len, length);
        // Without supercompression the two lengths describe the same bytes.
        try testing.expectEqual(length, readU64(bytes, entry + 16));
        // Every level is aligned to the block size.
        try testing.expectEqual(@as(u64, 0), offset % 16);
        // And each level sits earlier in the file than the one before it in the
        // index, which is the specification's smallest-first packing. Indexing
        // and storage running the same way would pass a check on either alone.
        try testing.expect(offset < previous_offset);
        previous_offset = offset;

        // The bytes at that offset are the ones handed in, not a neighbour's.
        try testing.expectEqualSlices(u8, levels[mip], bytes[offset..][0..length]);
    }

    // The largest level is last and the file ends where it ends: a trailing pad
    // would be bytes no reader accounts for.
    const base_offset = readU64(bytes, 80);
    try testing.expectEqual(bytes.len, base_offset + levels[0].len);
}

test "a chain that is not the one the extent calls for is refused" {
    const allocator = testing.allocator;
    const levels = try chain(allocator, 16, 16, 0x50);
    defer freeChain(allocator, levels);

    // One short, which is the partial chain this project's reader refuses for a
    // 2D texture: sampling a minified texture without its small levels aliases.
    try testing.expectError(
        error.LevelCountMismatch,
        ktx.writeContainer(allocator, 16, 16, .data, levels[0 .. levels.len - 1]),
    );
    // And a chain for a different extent, which has the right shape and the
    // wrong sizes.
    try testing.expectError(
        error.LevelCountMismatch,
        ktx.writeContainer(allocator, 32, 32, .data, levels),
    );

    var wrong = try chain(allocator, 16, 16, 0x60);
    defer freeChain(allocator, wrong);
    allocator.free(wrong[1]);
    wrong[1] = try allocator.alloc(u8, 16);
    try testing.expectError(
        error.LevelSizeMismatch,
        ktx.writeContainer(allocator, 16, 16, .data, wrong),
    );

    try testing.expectError(
        error.ZeroExtent,
        ktx.writeContainer(allocator, 0, 16, .data, levels),
    );
}
