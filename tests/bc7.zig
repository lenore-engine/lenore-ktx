const std = @import("std");
const ktx = @import("lenore-ktx");

const testing = std.testing;

// An image with structure rather than a flat colour: a flat one compresses to
// the same block whatever the encoder does with its modes, so it cannot tell a
// working encoder from one that writes its endpoints and stops.
fn gradient(allocator: std.mem.Allocator, width: u32, height: u32) ![]u8 {
    const pixels = try allocator.alloc(u8, @as(usize, width) * height * 4);
    for (0..height) |y| {
        for (0..width) |x| {
            const at = (y * width + x) * 4;
            pixels[at + 0] = @intCast((x * 255) / @max(width - 1, 1));
            pixels[at + 1] = @intCast((y * 255) / @max(height - 1, 1));
            pixels[at + 2] = @intCast((x + y) % 256);
            pixels[at + 3] = 255;
        }
    }
    return pixels;
}

test "a compressed image is sixteen bytes for every four texels by four" {
    // Exact multiples and the awkward sizes either side of one, because an
    // image whose extent is not a multiple of four still ends in a whole block.
    try testing.expectEqual(@as(usize, 16), ktx.encodedSize(4, 4));
    try testing.expectEqual(@as(usize, 16), ktx.encodedSize(1, 1));
    try testing.expectEqual(@as(usize, 16), ktx.encodedSize(4, 1));
    try testing.expectEqual(@as(usize, 32), ktx.encodedSize(5, 4));
    try testing.expectEqual(@as(usize, 64), ktx.encodedSize(8, 8));
    // A 2048 square, which is what the corpus's larger textures measure: four
    // megabytes against sixteen uncompressed.
    try testing.expectEqual(@as(usize, 4 << 20), ktx.encodedSize(2048, 2048));

    try testing.expectEqual(@as(u32, 2), ktx.blocksWide(5));
    try testing.expectEqual(@as(u32, 2), ktx.blocksHigh(8));
}

test "the encoder reads its input and is deterministic" {
    const allocator = testing.allocator;
    const width: u32 = 16;
    const height: u32 = 12;

    const pixels = try gradient(allocator, width, height);
    defer allocator.free(pixels);

    const first = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(first);
    const second = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(second);

    try ktx.encode(first, pixels, width, height, width * 4, .perceptual);
    try ktx.encode(second, pixels, width, height, width * 4, .perceptual);
    // The same input twice, so a cook step run again produces the artifact it
    // produced before and a content-addressed store stays addressed.
    try testing.expectEqualSlices(u8, first, second);

    // And the output depends on the input, which a stub that wrote zeros or
    // copied its endpoints would not.
    const flat = try allocator.alloc(u8, pixels.len);
    defer allocator.free(flat);
    @memset(flat, 0x80);
    const other = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(other);
    try ktx.encode(other, flat, width, height, width * 4, .perceptual);
    try testing.expect(!std.mem.eql(u8, first, other));
}

test "block rows are independent, which is what lets them be spread" {
    const allocator = testing.allocator;
    const width: u32 = 16;
    const height: u32 = 16;

    const pixels = try gradient(allocator, width, height);
    defer allocator.free(pixels);

    const whole = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(whole);
    try ktx.encode(whole, pixels, width, height, width * 4, .perceptual);

    // The same image in three uneven ranges, out of order, which is what a pool
    // hands out. Equal ranges in order would pass for an encoder that ignored
    // the offset entirely.
    const split = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(split);
    @memset(split, 0);
    try ktx.encodeRows(split, pixels, width, height, width * 4, 2, 4, .perceptual);
    try ktx.encodeRows(split, pixels, width, height, width * 4, 0, 1, .perceptual);
    try ktx.encodeRows(split, pixels, width, height, width * 4, 1, 2, .perceptual);

    try testing.expectEqualSlices(u8, whole, split);
}

test "the two weightings are not the same encoder" {
    const allocator = testing.allocator;
    const width: u32 = 8;
    const height: u32 = 8;

    const pixels = try gradient(allocator, width, height);
    defer allocator.free(pixels);

    const perceptual = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(perceptual);
    const linear = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(linear);

    try ktx.encode(perceptual, pixels, width, height, width * 4, .perceptual);
    try ktx.encode(linear, pixels, width, height, width * 4, .linear);
    // A flag that reached nothing would make these identical, which is how a
    // switch that is wired to no one looks from outside.
    try testing.expect(!std.mem.eql(u8, perceptual, linear));
}

test "what the encoder cannot be asked to do is refused" {
    const allocator = testing.allocator;
    const pixels = try gradient(allocator, 8, 8);
    defer allocator.free(pixels);
    const destination = try allocator.alloc(u8, ktx.encodedSize(8, 8));
    defer allocator.free(destination);

    try testing.expectError(error.ZeroExtent, ktx.encode(destination, pixels, 0, 8, 0, .linear));
    try testing.expectError(error.ZeroExtent, ktx.encode(destination, pixels, 8, 0, 32, .linear));
    // A stride that does not span the row, and a buffer that does not span the
    // image: both would have the encoder read past what it was given.
    try testing.expectError(error.SourceTooSmall, ktx.encode(destination, pixels, 8, 8, 31, .linear));
    try testing.expectError(error.SourceTooSmall, ktx.encode(destination[0..0], pixels[0..64], 8, 8, 32, .linear));
    try testing.expectError(
        error.DestinationTooSmall,
        ktx.encode(destination[0 .. destination.len - 1], pixels, 8, 8, 32, .linear),
    );
    // Exactly one row past the last is out of range, which is the only place
    // the bound itself is observable.
    try testing.expectError(
        error.RowRangeOutOfBounds,
        ktx.encodeRows(destination, pixels, 8, 8, 32, 0, 3, .linear),
    );
    try testing.expectError(
        error.RowRangeOutOfBounds,
        ktx.encodeRows(destination, pixels, 8, 8, 32, 2, 1, .linear),
    );
}

test "an empty range writes nothing" {
    const allocator = testing.allocator;
    const pixels = try gradient(allocator, 8, 8);
    defer allocator.free(pixels);

    const destination = try allocator.alloc(u8, ktx.encodedSize(8, 8));
    defer allocator.free(destination);
    @memset(destination, 0xAB);

    // Both ends, including a range that begins one past the last row: a pool
    // handed more workers than there are rows asks for exactly this.
    try ktx.encodeRows(destination, pixels, 8, 8, 32, 0, 0, .linear);
    try ktx.encodeRows(destination, pixels, 8, 8, 32, 2, 2, .linear);
    for (destination) |byte| try testing.expectEqual(@as(u8, 0xAB), byte);
}
