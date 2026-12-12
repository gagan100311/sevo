#include "knowledge_inflate.h"
#include "zlib.h"

int knowledge_inflate_raw(const uint8_t *input, size_t input_length,
                          uint8_t *output, size_t output_capacity, size_t *written) {
    z_stream stream = {0};
    *written = 0;
    if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) return -1;
    int result = 0;
    size_t in_left = input_length, out_left = output_capacity;
    const uint8_t *in = input;
    uint8_t *out = output;
    for (;;) {
        // avail_in/avail_out are 32-bit: feed at most 1 GiB at a time.
        uInt in_step = in_left > (1u << 30) ? (1u << 30) : (uInt)in_left;
        uInt out_step = out_left > (1u << 30) ? (1u << 30) : (uInt)out_left;
        stream.next_in = (Bytef *)in;
        stream.avail_in = in_step;
        stream.next_out = out;
        stream.avail_out = out_step;
        int status = inflate(&stream, Z_NO_FLUSH);
        size_t used_in = in_step - stream.avail_in, used_out = out_step - stream.avail_out;
        in += used_in; in_left -= used_in;
        out += used_out; out_left -= used_out;
        *written += used_out;
        if (status == Z_STREAM_END) { result = 0; break; }
        if (status != Z_OK && status != Z_BUF_ERROR) { result = -2; break; }
        if (out_left == 0) { result = 1; break; }
        if (in_left == 0 && used_in == 0 && used_out == 0) { result = -3; break; }  // truncated
    }
    inflateEnd(&stream);
    return result;
}

size_t knowledge_deflate_raw(const uint8_t *input, size_t input_length, uint8_t *output, size_t output_capacity) {
    z_stream stream = {0};
    if (deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) return 0;
    if (input_length > (1u << 30) || output_capacity > (1u << 30)) { deflateEnd(&stream); return 0; }
    stream.next_in = (Bytef *)input;
    stream.avail_in = (uInt)input_length;
    stream.next_out = output;
    stream.avail_out = (uInt)output_capacity;
    int status = deflate(&stream, Z_FINISH);
    size_t written = output_capacity - stream.avail_out;
    deflateEnd(&stream);
    return status == Z_STREAM_END ? written : 0;
}
