// Sevo's C interface to whisper.cpp (hand-written, MPL 2.0 like the rest of Sevo). Swift sees only
// this header, so ggml's types never reach Swift: the app's llama module already exports ggml's
// headers, and two copies of them in one Swift context would clash.
#ifndef SEVO_WHISPER_H
#define SEVO_WHISPER_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct sevo_whisper sevo_whisper;

/// Loads a ggml Whisper model. NULL if the file is missing or not a Whisper model.
sevo_whisper * sevo_whisper_load(const char * model_path, bool use_gpu);

/// Transcribes 16 kHz mono float samples. `language` is an ISO code ("en"). `vad_model_path` may be
/// NULL; when set, Silero VAD drops silence before decoding. `n_threads` <= 0 picks a default.
/// Writes UTF-8 text (NUL-terminated, cut to fit) into `out` and returns the full text length in
/// bytes, or -1 on failure.
int sevo_whisper_transcribe(sevo_whisper * w, const float * samples, int n_samples, const char * language,
                            const char * vad_model_path, const char * initial_prompt, int n_threads,
                            char * out, int out_capacity);

void sevo_whisper_free(sevo_whisper * w);

/// whisper.cpp's build and CPU features, for diagnostics.
const char * sevo_whisper_system_info(void);

#ifdef __cplusplus
}
#endif

#endif
