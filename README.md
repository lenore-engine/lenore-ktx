# lenore-ktx

An uncompressed RGBA8 texture costs four bytes per texel every time the GPU samples it. On an integrated GPU, those bytes cross the same memory bus the CPU is using. BC7 stores sixteen texels in sixteen bytes, a quarter of that, and the texture unit decodes it as it samples. `lenore-ktx` converts decoded pixels into BC7 with a full mip chain, and writes the result into a KTX2 container.

It is part of [Lenore](https://github.com/lenore-engine/lenore). It takes bytes and returns bytes: no device, no filesystem, no sibling module. When the conversion runs and where its output goes is the caller's decision, so the same call serves a cook step, a tool and a test.

---

## One call

```zig
const ktx = @import("lenore-ktx");

const file = try ktx.convert(allocator, io, rgba, width, height, .{
    .semantic = .colour,                  // or .data
    .workers = ktx.automaticWorkers(),
});
defer allocator.free(file);
```

`convert` builds the mip chain, compresses every level and writes the container. Decoding the source image is not part of it. The caller already has a decoder for whatever format it started from, and this module would otherwise have to carry an image library for a step it does not perform.

---

## Colour and data are different numbers

`semantic` is the one decision the caller has to make, and it changes three things.

**Mips.** sRGB is not a linear scale, so averaging stored bytes does not average the light they represent. Two texels at 0 and 255 average to 128 as bytes, which is 21.6% of the light of the pair, and a mip chain built that way comes out visibly dark. For `.colour` the transfer function is undone, the light averaged, and the transfer reapplied. For `.data` the bytes are averaged as they stand, because there they are the values.

**Error weighting.** For `.colour` the encoder weights error the way the eye perceives it. A metallic-roughness or occlusion map is not seen as colour, and perceptual weighting would spend precision on green only because the eye is sensitive to green, which means nothing to a roughness value. `.data` weights the channels evenly.

**Format.** The container declares `BC7_SRGB` for `.colour` and `BC7_UNORM` for `.data`, so the sampler undoes the transfer function only where there is one.

The filter is a two-by-two box. It is what an import step can afford, and its result is predictable. A wider filter belongs to a tool that decides how an asset should look, not to one that makes it loadable.

---

## Size is arithmetic

A BC7 block is sixteen bytes whatever mode the encoder chooses, so the size of a compressed image is known before encoding. A better or worse encoder produces exactly the same number of bytes. That makes a bandwidth measurement independent of encoder quality, which is why `encodedSize`, `blocksWide` and `blocksHigh` are public.

Compression is where the time goes. A 2048-pixel square base level is a quarter of a million blocks, and the levels below it add about a third again. `workers` splits each level into ranges run through `std.Io`. `automaticWorkers()` uses the CPU count, capped at eight.

---

## Lower-level pieces

| Function | Does |
| --- | --- |
| `buildMips`, `freeMips`, `halve` | the mip chain alone, in the right space for the semantic |
| `encode`, `encodeRows` | BC7 for one level, or a range of block rows of it |
| `writeContainer`, `levelCount`, `levelExtent` | the KTX2 container around levels already compressed |

The container follows the KTX File Format Specification v2 and the Khronos Data Format Specification v1.3. Where the specification allows a choice, the file is written the way Lenore's own reader accepts it.

---

## Building

Zig 0.17.1. The encoder is C++ and links libc++.

```sh
zig build test
```

As a dependency:

```sh
zig fetch --save git+https://github.com/lenore-engine/lenore-ktx
```

```zig
const ktx = b.dependency("lenore_ktx", .{ .target = target, .optimize = optimize });
module.addImport("lenore-ktx", ktx.module("lenore-ktx"));
```

## Licence

BSD-3-Clause; see [`LICENSE`](LICENSE). The vendored BC7 encoder, `bc7enc` by Richard Geldreich, Jr., is MIT or public domain; see [`NOTICE.md`](NOTICE.md).
