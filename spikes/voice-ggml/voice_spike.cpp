// Voice core step 1 spike: load llama.cpp and whisper.cpp in one process on one ggml, then
// transcribe a 16 kHz mono 16-bit WAV. Exit code 0 only if the transcript contains the expected
// phrase. Usage: voice-spike <model.bin> <clip.wav> "<expected phrase, lower case>"
#include "whisper.h"
#include "llama.h"
#include "ggml-backend.h"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

static bool read_wav(const char * path, std::vector<float> & out) {
    std::ifstream f(path, std::ios::binary);
    if (!f) return false;
    std::vector<char> b((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    if (b.size() < 44 || std::memcmp(b.data(), "RIFF", 4) != 0 || std::memcmp(b.data() + 8, "WAVE", 4) != 0) return false;
    size_t p = 12;
    uint16_t channels = 0, bits = 0; uint32_t rate = 0;
    while (p + 8 <= b.size()) {
        uint32_t len; std::memcpy(&len, b.data() + p + 4, 4);
        if (std::memcmp(b.data() + p, "fmt ", 4) == 0 && len >= 16) {
            std::memcpy(&channels, b.data() + p + 10, 2);
            std::memcpy(&rate, b.data() + p + 12, 4);
            std::memcpy(&bits, b.data() + p + 22, 2);
        } else if (std::memcmp(b.data() + p, "data", 4) == 0) {
            if (channels != 1 || bits != 16 || rate != WHISPER_SAMPLE_RATE) {
                std::fprintf(stderr, "need 16 kHz mono 16-bit, got %u Hz, %u ch, %u bit\n", rate, channels, bits);
                return false;
            }
            size_t n = std::min<size_t>(len, b.size() - p - 8) / 2;
            out.resize(n);
            for (size_t i = 0; i < n; ++i) {
                int16_t s; std::memcpy(&s, b.data() + p + 8 + 2 * i, 2);
                out[i] = s / 32768.0f;
            }
            return true;
        }
        p += 8 + len + (len & 1);
    }
    return false;
}

int main(int argc, char ** argv) {
    if (argc < 4) { std::fprintf(stderr, "usage: voice-spike model.bin clip.wav expected\n"); return 2; }

    // As the app does (LlamaRuntimeCheck): load the ggml backends once, then start llama.cpp.
    // The Windows release builds backends as separate DLLs (GGML_BACKEND_DL), so without this
    // there are no devices; the Mac framework has them built in and this is a no-op there.
    ggml_backend_load_all();
    llama_backend_init();
    if (ggml_backend_dev_count() == 0) { std::fprintf(stderr, "no ggml devices\n"); return 1; }
    std::printf("llama system info: %s\n", llama_print_system_info());
    for (size_t i = 0; i < ggml_backend_dev_count(); ++i) {
        ggml_backend_dev_t d = ggml_backend_dev_get(i);
        std::printf("ggml device %zu: %s (%s)\n", i, ggml_backend_dev_name(d), ggml_backend_dev_description(d));
    }
    std::printf("whisper system info: %s\n", whisper_print_system_info());

    std::vector<float> pcm;
    if (!read_wav(argv[2], pcm)) { std::fprintf(stderr, "could not read %s\n", argv[2]); return 1; }

    auto t0 = std::chrono::steady_clock::now();
    whisper_context_params cp = whisper_context_default_params();
    whisper_context * ctx = whisper_init_from_file_with_params(argv[1], cp);
    if (!ctx) { std::fprintf(stderr, "whisper could not load %s\n", argv[1]); return 1; }
    auto t1 = std::chrono::steady_clock::now();

    whisper_full_params wp = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    wp.language = "en";
    wp.print_progress = false;
    wp.print_realtime = false;
    wp.print_timestamps = false;
    if (whisper_full(ctx, wp, pcm.data(), (int) pcm.size()) != 0) { std::fprintf(stderr, "whisper_full failed\n"); return 1; }
    auto t2 = std::chrono::steady_clock::now();

    std::string text;
    for (int i = 0; i < whisper_full_n_segments(ctx); ++i) text += whisper_full_get_segment_text(ctx, i);
    whisper_free(ctx);
    llama_backend_free();

    auto ms = [](auto a, auto b) { return (long) std::chrono::duration_cast<std::chrono::milliseconds>(b - a).count(); };
    std::printf("transcript:%s\n", text.c_str());
    std::printf("load_ms=%ld decode_ms=%ld audio_ms=%ld\n", ms(t0, t1), ms(t1, t2), (long) (pcm.size() * 1000 / WHISPER_SAMPLE_RATE));

    std::string lower = text;
    std::transform(lower.begin(), lower.end(), lower.begin(), [](unsigned char c) { return (char) std::tolower(c); });
    if (lower.find(argv[3]) == std::string::npos) { std::fprintf(stderr, "expected \"%s\" in the transcript\n", argv[3]); return 1; }
    std::printf("PASS\n");
    return 0;
}
