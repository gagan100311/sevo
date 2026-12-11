// Hand-written (MPL 2.0). whisper.cpp's ANEForge encoder dlopen()s a library named by the
// ANEFORGE_DYLIB environment variable and runs a program named by ANEFORGE_ENCODER. Sevo must not
// load code chosen by an environment variable, so it builds the stub that upstream uses on
// platforms without the Neural Engine: the encoder is never available and ggml (Metal) runs it.
#include "aneforge/whisper-aneforge.h"

struct whisper_aneforge_context {};

struct whisper_aneforge_context * whisper_aneforge_init(const char *) {
    return nullptr;
}

void whisper_aneforge_encode(struct whisper_aneforge_context *, int64_t, int64_t, const float *, float *) {
}

void whisper_aneforge_free(struct whisper_aneforge_context *) {
}
