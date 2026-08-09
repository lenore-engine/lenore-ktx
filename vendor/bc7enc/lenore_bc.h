// The C surface Zig calls. bc7enc is C++ and compresses one block at a time;
// this is the row-at-a-time shim over it, so the crossing happens once per
// block row rather than once per block.
#ifndef LENORE_BC_H
#define LENORE_BC_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Compresses block rows [row_begin, row_end) of an RGBA8 image into `dst`,
// which is the whole image's block array. Rows are independent, so a caller may
// hand disjoint ranges to different threads.
//
// `perceptual` weights the error by how the eye reads it, which is what colour
// wants and what data written into colour channels does not.
void lenore_encode_bc7_rows(uint8_t *dst, const uint8_t *rgba, uint32_t width,
    uint32_t height, uint32_t stride, uint32_t row_begin, uint32_t row_end,
    bool perceptual, uint32_t uber_level);

#ifdef __cplusplus
}
#endif

#endif
