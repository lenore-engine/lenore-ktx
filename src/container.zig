const std = @import("std");
const bc7 = @import("bc7.zig");

const Allocator = std.mem.Allocator;

// Writing a KTX2 file around already-compressed levels.
//
// The layout is the specification's and the reader that has to accept it is
// this project's own, so both are named where a field is decided. Where the two
// could disagree the reader wins: a file nothing here can load is not an
// artifact, whatever the specification permits.

// KTX File Format Specification v2, 3.1 identifier.
pub const identifier = [12]u8{ 0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A };

const header_size: usize = 80;
const level_index_entry_size: usize = 24;

// Khronos Data Format Specification v1.3, 3.1: the basic descriptor block is
// twenty-four bytes followed by sixteen per sample, and `dfdTotalSize` counts
// itself on top of that. BC7 is one sample covering the whole block.
const descriptor_block_size: usize = 24 + 16;
const dfd_size: usize = 4 + descriptor_block_size;

// KTX File Format Specification v2, 3.9 level index: level data is aligned to
// the least common multiple of the texel block size and four. Sixteen for every
// four-by-four block compressed format.
const level_alignment: usize = 16;

comptime {
    // Every level is a whole number of blocks and a block is exactly the
    // alignment, so the padding computed below is always zero for this format.
    // It is computed anyway: the alignment is the specification's rule and not
    // a property of BC7, and a format whose block is not the alignment would
    // otherwise be laid out by code that had quietly stopped stating it.
    //
    // This is also why mutating that padding away leaves every test passing.
    // The mutant is equivalent, and this is what says so.
    std.debug.assert(bc7.block_size == level_alignment);
}

// What a texture is for, which decides both the format it is stored in and how
// its error is weighted.
//
// The distinction is not decoration. A base colour is looked at, so its error
// belongs where the eye reads it least, and it is stored sRGB because that is
// what the sampler has to undo. A roughness map lives in the same eight bits
// per channel and is not a colour at all: weighting its error perceptually
// spends precision on green for a number that has no hue, and reading it
// through an sRGB transfer returns a different number than was written.
pub const Semantic = enum {
    colour,
    data,

    // Vulkan format codes, which is what the header carries. Named here rather
    // than imported: this module has no Vulkan dependency and two constants are
    // cheaper than one.
    pub fn vkFormat(self: Semantic) u32 {
        return switch (self) {
            // VK_FORMAT_BC7_SRGB_BLOCK
            .colour => 146,
            // VK_FORMAT_BC7_UNORM_BLOCK
            .data => 145,
        };
    }

    // Khronos Data Format Specification v1.3, 15.1 transfer functions.
    fn transferFunction(self: Semantic) u8 {
        return switch (self) {
            .colour => 2, // KHR_DF_TRANSFER_SRGB
            .data => 1, // KHR_DF_TRANSFER_LINEAR
        };
    }

    pub fn weighting(self: Semantic) bc7.Weighting {
        return switch (self) {
            .colour => .perceptual,
            .data => .linear,
        };
    }
};

pub const Error = error{
    ZeroExtent,
    LevelCountMismatch,
    LevelSizeMismatch,
    TooManyLevels,
} || Allocator.Error;

// KTX File Format Specification v2 permits a partial chain; this project's
// reader refuses one for a 2D texture, because sampling a minified texture
// without its small levels aliases. So a complete chain is not a choice here.
pub const max_levels: usize = 16;

pub fn levelCount(width: u32, height: u32) usize {
    return std.math.log2_int(u32, @max(width, height)) + 1;
}

pub fn levelExtent(width: u32, height: u32, level: usize) [2]u32 {
    const shift: u5 = @intCast(@min(level, 31));
    return .{ @max(width >> shift, 1), @max(height >> shift, 1) };
}

// The compressed bytes of one mip level, largest first.
pub const Levels = [][]const u8;

// Assembles a file from levels the caller has already compressed.
//
// The levels arrive largest first, which is the order they are generated in and
// the order the index states them in. They are stored in the opposite order:
// the specification packs the data smallest level first, so that a reader
// streaming a file has the small levels before the large ones.
pub fn write(
    allocator: Allocator,
    width: u32,
    height: u32,
    semantic: Semantic,
    levels: []const []const u8,
) Error![]u8 {
    if (width == 0 or height == 0) return error.ZeroExtent;
    if (levels.len > max_levels) return error.TooManyLevels;
    if (levels.len != levelCount(width, height)) return error.LevelCountMismatch;

    for (levels, 0..) |level, index| {
        const extent = levelExtent(width, height, index);
        if (level.len != bc7.encodedSize(extent[0], extent[1])) return error.LevelSizeMismatch;
    }

    const index_end = header_size + levels.len * level_index_entry_size;
    const dfd_offset = index_end;
    // The first level's data starts at the next alignment boundary past the
    // descriptor, and every level after it is packed against the previous one.
    var offset = std.mem.alignForward(usize, dfd_offset + dfd_size, level_alignment);

    var offsets: [max_levels]usize = undefined;
    // Smallest first, which is the order the bytes are laid out in.
    var level = levels.len;
    while (level > 0) {
        level -= 1;
        offsets[level] = offset;
        offset += std.mem.alignForward(usize, levels[level].len, level_alignment);
    }
    // The last level written is the largest, and nothing follows it, so the file
    // ends where its bytes end rather than at its padded length.
    const total = offsets[0] + levels[0].len;

    const bytes = try allocator.alloc(u8, total);
    errdefer allocator.free(bytes);
    @memset(bytes, 0);

    @memcpy(bytes[0..identifier.len], &identifier);
    writeU32(bytes, 12, semantic.vkFormat());
    // KTX File Format Specification v2, 3.2 typeSize: one for a block
    // compressed format, whose channels are not addressable.
    writeU32(bytes, 16, 1);
    writeU32(bytes, 20, width);
    writeU32(bytes, 24, height);
    // pixelDepth zero is a 2D image, layerCount zero is non-array, and one face
    // is not a cube map. All three distinguish zero from one.
    writeU32(bytes, 28, 0);
    writeU32(bytes, 32, 0);
    writeU32(bytes, 36, 1);
    writeU32(bytes, 40, @intCast(levels.len));
    // No supercompression. The point of this module is a format a device
    // samples directly, and a scheme here would put a transcoder in the way.
    writeU32(bytes, 44, 0);
    writeU32(bytes, 48, @intCast(dfd_offset));
    writeU32(bytes, 52, dfd_size);
    // No key/value data and no supercompression global data, which the
    // specification states as a zero offset and a zero length.
    writeU32(bytes, 56, 0);
    writeU32(bytes, 60, 0);
    writeU64(bytes, 64, 0);
    writeU64(bytes, 72, 0);

    for (levels, 0..) |source, mip| {
        const entry = header_size + mip * level_index_entry_size;
        writeU64(bytes, entry, offsets[mip]);
        writeU64(bytes, entry + 8, source.len);
        // Without supercompression the two lengths describe the same bytes.
        writeU64(bytes, entry + 16, source.len);
        @memcpy(bytes[offsets[mip]..][0..source.len], source);
    }

    writeDataFormat(bytes[dfd_offset..][0..dfd_size], semantic);
    return bytes;
}

// Khronos Data Format Specification v1.3, 3.1 basic descriptor block.
//
// Only the first twenty-one bytes are read by this project's own loader, but
// the block is written whole: a file is an artifact other tools open, and a
// descriptor truncated to what one reader checks is a file that only that
// reader accepts.
fn writeDataFormat(dfd: []u8, semantic: Semantic) void {
    // dfdTotalSize counts itself, so the block that follows is four shorter.
    writeU32(dfd, 0, @intCast(dfd.len));
    // vendorId zero is Khronos and descriptorType zero is the basic block.
    writeU16(dfd, 4, 0);
    writeU16(dfd, 6, 0);
    writeU16(dfd, 8, 2);
    writeU16(dfd, 10, descriptor_block_size);

    dfd[12] = 134; // KHR_DF_MODEL_BC7
    dfd[13] = 1; // KHR_DF_PRIMARIES_BT709
    dfd[14] = semantic.transferFunction();
    dfd[15] = 0; // KHR_DF_FLAG_ALPHA_STRAIGHT

    // texelBlockDimension is the dimension minus one, and the two dimensions a
    // 2D block does not have are zero.
    dfd[16] = 3;
    dfd[17] = 3;
    dfd[18] = 0;
    dfd[19] = 0;
    // bytesPlane0 is the block's own size; the seven other planes do not exist.
    dfd[20] = bc7.block_size;

    // One sample spanning the whole block. BC7 is not addressable by channel,
    // so the sample says only that the block is one opaque unit of colour.
    const sample = 28;
    writeU16(dfd, sample, 0); // bitOffset
    dfd[sample + 2] = 127; // bitLength, stored as the length minus one
    dfd[sample + 3] = 0; // KHR_DF_CHANNEL_BC7_COLOR
    // samplePosition, one byte per dimension, all at the block's origin.
    dfd[sample + 4] = 0;
    dfd[sample + 5] = 0;
    dfd[sample + 6] = 0;
    dfd[sample + 7] = 0;
    writeU32(dfd, sample + 8, 0); // sampleLower
    writeU32(dfd, sample + 12, std.math.maxInt(u32)); // sampleUpper
}

fn writeU16(bytes: []u8, at: usize, value: u16) void {
    std.mem.writeInt(u16, bytes[at..][0..2], value, .little);
}

fn writeU32(bytes: []u8, at: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[at..][0..4], value, .little);
}

fn writeU64(bytes: []u8, at: usize, value: u64) void {
    std.mem.writeInt(u64, bytes[at..][0..8], value, .little);
}
