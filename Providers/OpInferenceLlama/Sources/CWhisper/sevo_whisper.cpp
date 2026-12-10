// Sevo's C interface to whisper.cpp (hand-written; see include/sevo_whisper.h).
#include "sevo_whisper.h"
#include "whisper.h"

#include <algorithm>
#include <cstring>
#include <string>
#include <thread>

struct sevo_whisper {
    whisper_context * ctx;
};

extern "C" sevo_whisper * sevo_whisper_load(const char * model_path, bool use_gpu) {
    whisper_context_params cp = whisper_context_default_params();
    cp.use_gpu = use_gpu;
    whisper_context * ctx = whisper_init_from_file_with_params(model_path, cp);
    if (!ctx) return nullptr;
    return new sevo_whisper{ctx};
}

extern "C" int sevo_whisper_transcribe(sevo_whisper * w, const float * samples, int n_samples, const char * language,
                                       const char * vad_model_path, const char * initial_prompt, int n_threads,
                                       char * out, int out_capacity) {
    if (!w || !samples || n_samples <= 0) return -1;
    whisper_full_params p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.language = language && *language ? language : "en";
    p.translate = false;
    p.no_context = true;        // each request stands alone
    p.print_special = false;
    p.print_progress = false;
    p.print_realtime = false;
    p.print_timestamps = false;
    p.suppress_blank = true;
    p.suppress_nst = true;      // no "[music]" or "(coughs)"
    if (initial_prompt && *initial_prompt) p.initial_prompt = initial_prompt;  // spelling hints, not instructions
    unsigned hw = std::thread::hardware_concurrency();
    p.n_threads = n_threads > 0 ? n_threads : (int) std::max(1u, std::min(8u, hw == 0 ? 4u : hw));
    if (vad_model_path && *vad_model_path) {
        p.vad = true;
        p.vad_model_path = vad_model_path;
    }
    if (whisper_full(w->ctx, p, samples, n_samples) != 0) return -1;

    std::string text;
    const int n = whisper_full_n_segments(w->ctx);
    for (int i = 0; i < n; ++i) {
        const char * s = whisper_full_get_segment_text(w->ctx, i);
        if (s) text += s;
    }
    const size_t first = text.find_first_not_of(" \t\n");
    text = first == std::string::npos ? std::string() : text.substr(first);
    if (out && out_capacity > 0) {
        const size_t copy = std::min(text.size(), (size_t) out_capacity - 1);
        std::memcpy(out, text.data(), copy);
        out[copy] = '\0';
    }
    return (int) text.size();
}

extern "C" void sevo_whisper_free(sevo_whisper * w) {
    if (!w) return;
    whisper_free(w->ctx);
    delete w;
}

extern "C" const char * sevo_whisper_system_info(void) {
    return whisper_print_system_info();
}
