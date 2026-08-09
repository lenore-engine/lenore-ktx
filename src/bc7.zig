const std = @import("std");

// BC7 block compression, through the vendored encoder.
//
// One block covers four texels by four and occupies sixteen bytes whatever mode
// the encoder picks, so the size of a compressed image is arithmetic and not a
// result: an encoder of a different quality produces the same number of bytes.
// That is what makes a bandwidth measurement independent of how good the
// encoder is.

pub const block_size: usize = 16;

// What the error is weighted by.
//
// Perceptual weights it the way the eye reads it, which is right for anything
// that is looked at. A map that merely stores numbers in colour channels, a
// metallic-roughness or an occlusion map, is not read as colour: weighting its
// error perceptually spends precision on green because the eye is sensitive to
// green, which means nothing to a roughness value.
pub const Weighting = enum { perceptual, linear };

// How hard the encoder looks for a better fit. bc7enc.h states the range as 0
// through BC7ENC_MAX_UBER_LEVEL, which is 4, and that higher is slower and
// better. One is the reference's choice and the same one here, so that a
// comparison against it is not also a comparison of encoder settings.
pub const uber_level: u32 = 1;

pub const Error = error{
    ZeroExtent,
    SourceTooSmall,
    DestinationTooSmall,
    RowRangeOutOfBounds,
};

extern fn lenore_encode_bc7_rows(
    dst: [*]u8,
    rgba: [*]const u8,
    width: u32,
    height: u32,
    stride: u32,
    row_begin: u32,
    row_end: u32,
    perceptual: bool,
    uber: u32,
) void;

// Blocks across and down, rounded up: an image whose extent is not a multiple of
// four still ends in a whole block, and the encoder repeats the edge texel into
// the part that lies outside.
pub fn blocksWide(width: u32) u32 {
    return (width + 3) / 4;
}

pub fn blocksHigh(height: u32) u32 {
    return (height + 3) / 4;
}

pub fn encodedSize(width: u32, height: u32) usize {
    return @as(usize, blocksWide(width)) * blocksHigh(height) * block_size;
}

// Compresses the block rows in `[row_begin, row_end)` into `destination`, which
// is the whole image's block array rather than the range's.
//
// The rows are independent, so a caller may hand disjoint ranges to different
// threads and the result is the same as one call over all of them. That is the
// property `tests/bc7.zig` holds, and it is the only reason this takes a range
// at all.
pub fn encodeRows(
    destination: []u8,
    rgba: []const u8,
    width: u32,
    height: u32,
    stride: u32,
    row_begin: u32,
    row_end: u32,
    weighting: Weighting,
) Error!void {
    if (width == 0 or height == 0) return error.ZeroExtent;
    if (stride < width * 4) return error.SourceTooSmall;
    if (rgba.len < @as(usize, stride) * height) return error.SourceTooSmall;
    if (destination.len < encodedSize(width, height)) return error.DestinationTooSmall;

    const rows = blocksHigh(height);
    if (row_begin > row_end or row_end > rows) return error.RowRangeOutOfBounds;

    lenore_encode_bc7_rows(
        destination.ptr,
        rgba.ptr,
        width,
        height,
        stride,
        row_begin,
        row_end,
        weighting == .perceptual,
        uber_level,
    );
}

// The whole image, in one call.
pub fn encode(
    destination: []u8,
    rgba: []const u8,
    width: u32,
    height: u32,
    stride: u32,
    weighting: Weighting,
) Error!void {
    return encodeRows(destination, rgba, width, height, stride, 0, blocksHigh(height), weighting);
}
