# CWhisper: whisper.cpp for the voice core

whisper.cpp (MIT, `LICENSE`) compiled by SwiftPM against the ggml that the pinned llama.cpp
release already ships, so Sevo carries one ggml (docs/design/m14-voice-core.md; proven by the step 1
spike in `spikes/voice-ggml`). On the Mac, ggml comes from `llama.framework`; on Windows, from
`ggml.dll` and `ggml-base.dll`.

Upstream, unmodified:
- `whisper.cpp`, `whisper-arch.h`, `whisper-logging.h`, `whisper/whisper.h`: whisper.cpp commit
  45acbbae461c975622bdb6093176b6ddabd1b9ff (master, 2026-12-08, the first on ggml 1.2.0).
  WHISPER_COMMIT = "45acbbae461c975622bdb6093176b6ddabd1b9ff"
- `aneforge/whisper-aneforge.h`: from the same whisper.cpp commit.
- `ggml/*.h`: ggml's public headers from llama.cpp b13024, byte for byte the headers inside the
  release's `llama.framework` (plus `ggml-cpp.h` and `gguf.h`, which the framework omits).

Hand-written (MPL 2.0):
- `include/sevo_whisper.h` and `sevo_whisper.cpp`: a small C interface, so Swift never sees ggml's
  types (the llama module already exports them).
- `aneforge_off.cpp`: the stub of upstream's ANEForge encoder, which upstream builds off Apple Silicon.
  The real one `dlopen()`s a library named by the `ANEFORGE_DYLIB` environment variable, and Sevo
  doesn't load code chosen by the environment. The encoder runs on ggml (Metal) instead.

When llama.cpp is bumped, move to the whisper.cpp commit whose `ggml/` matches the new release and
replace these files together.
