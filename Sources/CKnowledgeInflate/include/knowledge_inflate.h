// Raw DEFLATE decoding for folder knowledge's zip reader (.docx, .xlsx, .pptx), on the vendored
// zlib. The header exposes no zlib types, so Swift imports only this function.
#ifndef KNOWLEDGE_INFLATE_H
#define KNOWLEDGE_INFLATE_H

#include <stddef.h>
#include <stdint.h>

/// Inflates raw DEFLATE data (zip method 8) into `output`. Returns 0 when the stream ended,
/// 1 when `output` filled before the end (the caller's size cap), negative on corrupt data.
/// `written` receives the bytes written.
int knowledge_inflate_raw(const uint8_t *input, size_t input_length,
                          uint8_t *output, size_t output_capacity, size_t *written);

/// Raw DEFLATE encoding, for tests and fixtures that build Office files. Returns the bytes
/// written, or 0 when `output` is too small.
size_t knowledge_deflate_raw(const uint8_t *input, size_t input_length, uint8_t *output, size_t output_capacity);

#endif
