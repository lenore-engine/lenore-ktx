#include "lenore_bc.h"

#include "bc7enc.h"

#include <algorithm>
#include <cstddef>
#include <mutex>

namespace {

// bc7enc builds lookup tables on first use and says nothing about being called
// from two threads before it has. The rows below are handed to a pool, so the
// tables are built once before any of them run.
std::once_flag encoder_init_flag;

void initialize_encoder()
{
    bc7enc_compress_block_init();
}

// One 4x4 block, gathered out of the image.
//
// An image whose width or height is not a multiple of four leaves the last
// block partly outside it. The edge texel is repeated rather than the block
// being padded with anything: a constant would pull the block's endpoints
// toward it and bleed into the texels that are real.
void gather_block(uint8_t *block, const uint8_t *rgba, uint32_t width,
    uint32_t height, uint32_t stride, uint32_t block_x, uint32_t block_y)
{
    for (uint32_t y = 0; y < 4; ++y) {
        const uint32_t source_y = std::min(block_y * 4 + y, height - 1);
        for (uint32_t x = 0; x < 4; ++x) {
            const uint32_t source_x = std::min(block_x * 4 + x, width - 1);
            const uint8_t *source = rgba + source_y * stride + source_x * 4;
            uint8_t *destination = block + (y * 4 + x) * 4;
            destination[0] = source[0];
            destination[1] = source[1];
            destination[2] = source[2];
            destination[3] = source[3];
        }
    }
}

} // namespace

extern "C" void
lenore_encode_bc7_rows(uint8_t *dst, const uint8_t *rgba, uint32_t width,
    uint32_t height, uint32_t stride, uint32_t row_begin, uint32_t row_end,
    bool perceptual, uint32_t uber_level)
{
    std::call_once(encoder_init_flag, initialize_encoder);

    bc7enc_compress_block_params params;
    bc7enc_compress_block_params_init(&params);
    params.m_uber_level =
        std::min(uber_level, static_cast<uint32_t>(BC7ENC_MAX_UBER_LEVEL));
    // The default weights are perceptual. Data that merely lives in colour
    // channels, a metallic-roughness map or an occlusion map, is not read as
    // colour and wants the error spread evenly instead.
    if (!perceptual)
        bc7enc_compress_block_params_init_linear_weights(&params);

    const uint32_t blocks_x = (width + 3) / 4;
    dst += static_cast<size_t>(row_begin) * blocks_x * BC7ENC_BLOCK_SIZE;

    uint8_t block[4 * 4 * 4];
    for (uint32_t y = row_begin; y < row_end; ++y) {
        for (uint32_t x = 0; x < blocks_x; ++x) {
            gather_block(block, rgba, width, height, stride, x, y);
            bc7enc_compress_block(dst, block, &params);
            dst += BC7ENC_BLOCK_SIZE;
        }
    }
}
