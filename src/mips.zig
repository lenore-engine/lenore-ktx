const std = @import("std");
const container = @import("container.zig");

const Allocator = std.mem.Allocator;
const Semantic = container.Semantic;

// Halving an RGBA8 image, once per level, in the space the values actually
// live in.
//
// A box filter over two texels by two. It is the filter a chain generated at
// import can afford and the one whose result is predictable; anything wider
// belongs to a tool that is deciding how an asset should look rather than
// making it loadable.

pub const Error = error{ZeroExtent} || Allocator.Error;

// sRGB is not a scale factor, so an average of stored bytes is not the average
// of what they mean. Two texels at 0 and 255 average to 128 as bytes, which is
// 21.6% of the light of the pair, and the mip comes out visibly dark. The
// transfer is undone, the light is averaged, and the transfer is put back.
//
// IEC 61966-2-1, and the piecewise form as the Khronos Data Format
// Specification v1.3 states it in 15.1 under the sRGB transfer function.
fn srgbToLinear(value: u8) f32 {
    const v = @as(f32, @floatFromInt(value)) / 255.0;
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

fn linearToSrgb(value: f32) u8 {
    const v = std.math.clamp(value, 0, 1);
    const encoded = if (v <= 0.0031308)
        v * 12.92
    else
        1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
    return @intFromFloat(@round(std.math.clamp(encoded, 0, 1) * 255));
}

// The parent texels one child covers.
//
// Two by two, except at the far edge of an axis whose extent is odd. A level's
// extent is the parent's halved and rounded down, so an odd parent has one row
// or column that no pair reaches; the last child takes three instead of two
// rather than letting it fall out of the chain. Dropping it is what a plain box
// filter does, and at a width of three that is a third of the image.
//
// The count is returned rather than assumed for that reason and one more: an
// axis already at one texel supplies a single row, so a child of a 1xN image
// averages two texels and not four. The most it can be is nine, where both
// axes are odd and the corner child takes three by three.
fn parents(
    source: []const u8,
    width: u32,
    height: u32,
    x: u32,
    y: u32,
    out: *[9][]const u8,
) usize {
    const end_x = @min(x * 2 + 2 + @intFromBool(x * 2 + 3 == width), width);
    const end_y = @min(y * 2 + 2 + @intFromBool(y * 2 + 3 == height), height);

    var count: usize = 0;
    var sy = y * 2;
    while (sy < end_y) : (sy += 1) {
        var sx = x * 2;
        while (sx < end_x) : (sx += 1) {
            out[count] = source[(@as(usize, sy) * width + sx) * 4 ..][0..4];
            count += 1;
        }
    }
    return count;
}

// One level down, into `destination`, which is the caller's and must hold the
// halved extent.
pub fn halve(
    destination: []u8,
    source: []const u8,
    width: u32,
    height: u32,
    semantic: Semantic,
) Error!void {
    if (width == 0 or height == 0) return error.ZeroExtent;

    const next_width = @max(width / 2, 1);
    const next_height = @max(height / 2, 1);

    for (0..next_height) |y| {
        for (0..next_width) |x| {
            var group: [9][]const u8 = undefined;
            const count = parents(source, width, height, @intCast(x), @intCast(y), &group);
            const out = destination[(y * next_width + x) * 4 ..][0..4];

            switch (semantic) {
                .colour => {
                    var light = [3]f32{ 0, 0, 0 };
                    var alpha: f32 = 0;
                    for (group[0..count]) |texel| {
                        inline for (0..3) |channel| light[channel] += srgbToLinear(texel[channel]);
                        alpha += @floatFromInt(texel[3]);
                    }
                    const divisor: f32 = @floatFromInt(count);
                    inline for (0..3) |channel| out[channel] = linearToSrgb(light[channel] / divisor);
                    // Alpha is coverage rather than colour and carries no
                    // transfer, so it is averaged where it is stored.
                    out[3] = @intFromFloat(@round(alpha / divisor));
                },
                .data => {
                    var sums = [4]u32{ 0, 0, 0, 0 };
                    for (group[0..count]) |texel| {
                        inline for (0..4) |channel| sums[channel] += texel[channel];
                    }
                    // Rounded rather than truncated: truncation biases every
                    // level downward, and eleven levels of it is a visible
                    // drift in a roughness map.
                    inline for (0..4) |channel|
                        out[channel] = @intCast((sums[channel] + count / 2) / count);
                },
            }
        }
    }
}

// One image per level, largest first, each owned by the caller.
//
// The chain is complete: it runs to one texel by one, because this project's
// loader refuses a partial one for a 2D texture. Level zero is the source
// itself, copied, so the caller may free what it passed in and the whole chain
// has one owner.
pub fn build(
    allocator: Allocator,
    source: []const u8,
    width: u32,
    height: u32,
    semantic: Semantic,
) Error![][]u8 {
    if (width == 0 or height == 0) return error.ZeroExtent;

    const count = container.levelCount(width, height);
    const levels = try allocator.alloc([]u8, count);
    var built: usize = 0;
    errdefer {
        for (levels[0..built]) |level| allocator.free(level);
        allocator.free(levels);
    }

    levels[0] = try allocator.dupe(u8, source[0 .. @as(usize, width) * height * 4]);
    built = 1;

    var previous_width = width;
    var previous_height = height;
    for (1..count) |level| {
        const extent = container.levelExtent(width, height, level);
        levels[level] = try allocator.alloc(u8, @as(usize, extent[0]) * extent[1] * 4);
        built += 1;
        try halve(levels[level], levels[level - 1], previous_width, previous_height, semantic);
        previous_width = extent[0];
        previous_height = extent[1];
    }
    return levels;
}

pub fn free(allocator: Allocator, levels: [][]u8) void {
    for (levels) |level| allocator.free(level);
    allocator.free(levels);
}
