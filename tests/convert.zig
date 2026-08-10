const std = @import("std");
const ktx = @import("lenore-ktx");

const testing = std.testing;

// Structure rather than a flat colour, so a level that was never written is
// distinguishable from one that was.
fn checkerboard(allocator: std.mem.Allocator, width: u32, height: u32) ![]u8 {
    const pixels = try allocator.alloc(u8, @as(usize, width) * height * 4);
    for (0..height) |y| {
        for (0..width) |x| {
            const at = (y * width + x) * 4;
            const bright: u8 = if ((x / 2 + y / 2) % 2 == 0) 230 else 25;
            pixels[at + 0] = bright;
            pixels[at + 1] = @intCast((x * 200) / @max(width - 1, 1));
            pixels[at + 2] = @intCast((y * 200) / @max(height - 1, 1));
            pixels[at + 3] = 255;
        }
    }
    return pixels;
}

fn threadedIo(threaded: *std.Io.Threaded, allocator: std.mem.Allocator) std.Io {
    threaded.* = .init(allocator, .{});
    return threaded.io();
}

test "a converted image is a file our own reader would accept" {
    const allocator = testing.allocator;
    var threaded: std.Io.Threaded = undefined;
    const io = threadedIo(&threaded, allocator);
    defer threaded.deinit();

    const pixels = try checkerboard(allocator, 16, 8);
    defer allocator.free(pixels);

    const file = try ktx.convert(allocator, io, pixels, 16, 8, .{ .semantic = .colour });
    defer allocator.free(file);

    try testing.expectEqualSlices(u8, &ktx.identifier, file[0..12]);
    try testing.expectEqual(@as(u32, 146), std.mem.readInt(u32, file[12..16], .little));
    try testing.expectEqual(@as(u32, 16), std.mem.readInt(u32, file[20..24], .little));
    try testing.expectEqual(@as(u32, 8), std.mem.readInt(u32, file[24..28], .little));
    // The full chain, which is what a 2D texture is refused without.
    try testing.expectEqual(@as(u32, 5), std.mem.readInt(u32, file[40..44], .little));

    // Every level's bytes are inside the file and none of them is the zeroed
    // allocation a level nobody compressed would be.
    var all_zero = true;
    for (0..5) |level| {
        const entry = 80 + level * 24;
        const offset = std.mem.readInt(u64, file[entry..][0..8], .little);
        const length = std.mem.readInt(u64, file[entry + 8 ..][0..8], .little);
        try testing.expect(offset + length <= file.len);
        for (file[offset..][0..length]) |byte| {
            if (byte != 0) all_zero = false;
        }
    }
    try testing.expect(!all_zero);
}

test "the size is the chain's arithmetic and nothing else" {
    const allocator = testing.allocator;
    var threaded: std.Io.Threaded = undefined;
    const io = threadedIo(&threaded, allocator);
    defer threaded.deinit();

    const pixels = try checkerboard(allocator, 64, 64);
    defer allocator.free(pixels);

    const file = try ktx.convert(allocator, io, pixels, 64, 64, .{ .semantic = .data });
    defer allocator.free(file);

    // 64 square is 4096 bytes for the base and a third again for the levels
    // under it. The uncompressed source is 16384, so the ratio is a little
    // under four to one even with the chain, which is the whole point.
    var payload: usize = 0;
    for (0..ktx.levelCount(64, 64)) |level| {
        const extent = ktx.levelExtent(64, 64, level);
        payload += ktx.encodedSize(extent[0], extent[1]);
    }
    try testing.expectEqual(@as(usize, 5488), payload);
    try testing.expect(file.len < pixels.len / 2);
}

test "splitting the work does not change the artifact" {
    const allocator = testing.allocator;
    var threaded: std.Io.Threaded = undefined;
    const io = threadedIo(&threaded, allocator);
    defer threaded.deinit();

    // Tall enough that the base level has block rows to spread, and a count
    // that does not divide them evenly: ranges rounded independently would
    // leave a row nobody compressed.
    const pixels = try checkerboard(allocator, 32, 40);
    defer allocator.free(pixels);

    const serial = try ktx.convert(allocator, io, pixels, 32, 40, .{ .semantic = .colour });
    defer allocator.free(serial);

    for ([_]usize{ 2, 3, 7, 64 }) |workers| {
        const spread = try ktx.convert(allocator, io, pixels, 32, 40, .{
            .semantic = .colour,
            .workers = workers,
        });
        defer allocator.free(spread);
        try testing.expectEqualSlices(u8, serial, spread);
    }
}

test "more workers than rows is not more ranges than rows" {
    const allocator = testing.allocator;
    var threaded: std.Io.Threaded = undefined;
    const io = threadedIo(&threaded, allocator);
    defer threaded.deinit();

    // One block row at the base and levels below it that have fewer. A split
    // that ignored the row count would ask for empty ranges or index past the
    // end of the level.
    const pixels = try checkerboard(allocator, 4, 4);
    defer allocator.free(pixels);

    const file = try ktx.convert(allocator, io, pixels, 4, 4, .{
        .semantic = .data,
        .workers = 32,
    });
    defer allocator.free(file);
    try testing.expectEqual(@as(u32, 3), std.mem.readInt(u32, file[40..44], .little));
}

test "an image with no extent is refused before any work" {
    const allocator = testing.allocator;
    var threaded: std.Io.Threaded = undefined;
    const io = threadedIo(&threaded, allocator);
    defer threaded.deinit();

    try testing.expectError(
        error.ZeroExtent,
        ktx.convert(allocator, io, &.{}, 0, 4, .{ .semantic = .data }),
    );
}

test "the automatic split is bounded and never zero" {
    const workers = ktx.automaticWorkers();
    try testing.expect(workers >= 1 and workers <= 8);
}

test "the semantic reaches the encoder and not only the header" {
    const allocator = testing.allocator;
    var threaded: std.Io.Threaded = undefined;
    const io = threadedIo(&threaded, allocator);
    defer threaded.deinit();

    const width: u32 = 8;
    const height: u32 = 8;
    const pixels = try checkerboard(allocator, width, height);
    defer allocator.free(pixels);

    const file = try ktx.convert(allocator, io, pixels, width, height, .{ .semantic = .data });
    defer allocator.free(file);

    // The base level of the file, against the same pixels compressed directly
    // with the weighting `data` calls for. A conversion that wrote the right
    // format code and handed the encoder the other weighting produces a file
    // that loads, looks plausible, and is not what was asked for.
    const offset = std.mem.readInt(u64, file[80..88], .little);
    const length = std.mem.readInt(u64, file[88..96], .little);

    const expected = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(expected);
    try ktx.encode(expected, pixels, width, height, width * 4, .linear);
    try testing.expectEqualSlices(u8, expected, file[offset..][0..length]);

    // And the other weighting is not the same bytes, so the check above is
    // discriminating rather than true of both.
    const perceptual = try allocator.alloc(u8, ktx.encodedSize(width, height));
    defer allocator.free(perceptual);
    try ktx.encode(perceptual, pixels, width, height, width * 4, .perceptual);
    try testing.expect(!std.mem.eql(u8, expected, perceptual));
}
