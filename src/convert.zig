const std = @import("std");
const bc7 = @import("bc7.zig");
const container = @import("container.zig");
const mips = @import("mips.zig");

const Allocator = std.mem.Allocator;
const Semantic = container.Semantic;

// Decoded pixels to a finished artifact: the chain, the blocks, the container.
//
// Decoding is not here. An image arrives as pixels because the caller already
// has a decoder for whatever the source was, and taking one on would make this
// module carry an image library for a step it does not perform.

pub const Error = bc7.Error || container.Error || mips.Error;

pub const Options = struct {
    semantic: Semantic,

    // How many ranges the compression of one level is split into. One is
    // serial. More than the pool can run is not wrong: `Io.async` runs a task
    // inline once it is at its limit, so an over-split encode is the same work
    // in a different order.
    //
    // BC7 is where the time goes. At the corpus's 2048 squares the base level
    // alone is a quarter of a million blocks, and the levels under it add a
    // third again, so a serial conversion of one model is seconds and a spread
    // one is not.
    workers: usize = 1,
};

// A reasonable split for this host, bounded.
//
// Bounded because the work is memory-bound at the top end and the host shares
// its bandwidth with the integrated GPU, so past a point more workers buy
// nothing and cost power. The same reasoning that sets the decode window.
pub fn automaticWorkers() usize {
    return @min(std.Thread.getCpuCount() catch 1, 8);
}

// One image, from RGBA8 to the bytes of a KTX2 file.
//
// `stride` is the source's bytes per row, which is the width times four for a
// contiguous image. The chain and the compressed levels are freed here; what
// comes back is the file and nothing else.
pub fn convert(
    allocator: Allocator,
    io: std.Io,
    rgba: []const u8,
    width: u32,
    height: u32,
    options: Options,
) Error![]u8 {
    if (width == 0 or height == 0) return error.ZeroExtent;

    const chain = try mips.build(allocator, rgba, width, height, options.semantic);
    defer mips.free(allocator, chain);

    const compressed = try allocator.alloc([]u8, chain.len);
    var built: usize = 0;
    defer {
        for (compressed[0..built]) |level| allocator.free(level);
        allocator.free(compressed);
    }

    for (chain, 0..) |source, level| {
        const extent = container.levelExtent(width, height, level);
        compressed[level] = try allocator.alloc(u8, bc7.encodedSize(extent[0], extent[1]));
        built += 1;
        try compressLevel(
            io,
            compressed[level],
            source,
            extent[0],
            extent[1],
            options.semantic.weighting(),
            options.workers,
        );
    }

    return container.write(allocator, width, height, options.semantic, compressed);
}

// One level, split into row ranges run over `io`.
//
// The ranges are disjoint and each writes only its own blocks, which is what
// `tests/bc7.zig` holds: the same image split three ways out of order is the
// same bytes as one call over all of it. Without that property this would be a
// race that produced a plausible picture.
//
// The boundaries are computed once into `bounds` and every range reads two
// neighbouring entries. Deriving the inline range separately is what would let
// it overlap a future's, and two threads writing one block is undefined
// however identical the bytes they write happen to be.
fn compressLevel(
    io: std.Io,
    destination: []u8,
    source: []const u8,
    width: u32,
    height: u32,
    weighting: bc7.Weighting,
    workers: usize,
) Error!void {
    const rows = bc7.blocksHigh(height);
    const stride = width * 4;

    // Never more ranges than rows: empty ranges are futures that encode
    // nothing and still cost a task.
    const max_ranges = 16;
    const ranges: u32 = @intCast(@max(@min(@min(workers, rows), max_ranges), 1));

    if (ranges == 1) {
        return bc7.encodeRows(destination, source, width, height, stride, 0, rows, weighting);
    }

    var bounds: [max_ranges + 1]u32 = undefined;
    for (bounds[0 .. ranges + 1], 0..) |*bound, index| {
        // Proportional rather than a fixed step, so the rows a step leaves over
        // are spread across the ranges instead of landing on the last one.
        bound.* = @intCast(@as(u64, rows) * index / ranges);
    }

    const Future = std.Io.Future(bc7.Error!void);
    var futures: [max_ranges - 1]Future = undefined;

    // The last range runs on this thread rather than being handed out. A caller
    // that split into one range per worker would otherwise wait on a pool it
    // could have been part of.
    var started: usize = 0;
    defer for (futures[0..started]) |*future| {
        // Awaited whatever happened: a future whose task is still running owns
        // an allocation and possibly a thread, and a failure below must not
        // abandon the rest.
        _ = future.await(io) catch {};
    };

    for (0..ranges) |index| {
        const begin = bounds[index];
        const end = bounds[index + 1];
        // Every range names its bounds through the same two expressions,
        // including the one that runs here. Deriving the inline range
        // separately is what would let it overlap a future's, and two threads
        // writing one block is undefined however identical the bytes they
        // write happen to be. No test can see that: the encoder is
        // deterministic, so an overlap produces exactly the right file.
        if (index + 1 == ranges) {
            try bc7.encodeRows(destination, source, width, height, stride, begin, end, weighting);
            break;
        }
        futures[index] = io.async(bc7.encodeRows, .{
            destination, source, width, height, stride, begin, end, weighting,
        });
        started += 1;
    }

    for (futures[0..started]) |*future| try future.await(io);
    started = 0;
}
